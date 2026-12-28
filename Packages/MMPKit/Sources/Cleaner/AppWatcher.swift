import AppKit
import CoreServices
import Core

/// Следит за папками приложений: приложение пропало (его выкинули в Корзину сами) и больше нигде не установлено —
/// сообщает, чтобы предложить дочистить хвосты. Список приложений с их группами и значками — заранее:
/// после удаления пакет уже не прочитать.
final class AppWatcher {
    nonisolated deinit {}
    struct Known {
        let app: InstalledApp
        let groups: Set<String>
        let icon: NSImage
    }

    private var stream: FSEventStreamRef?
    private var known: [String: Known] = [:]
    private var pending: DispatchWorkItem?
    /// Эти приложения удаляем сами — не предлагать.
    private var ignored: [String: Date] = [:]
    var onGone: (Known) -> Void = { _ in }
    var log: (String) -> Void = { _ in }

    func start() {
        guard stream == nil else { return }
        Task { await refresh(report: false) }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            // Поток событий — на главной очереди.
            MainActor.assumeIsolated {
                Unmanaged<AppWatcher>.fromOpaque(info).takeUnretainedValue().changed()
            }
        }
        let paths = AppCatalog.roots.map(\.path) as CFArray
        guard let s = FSEventStreamCreate(nil, callback, &ctx, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        pending?.cancel()
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    func ignore(_ bundleID: String) { ignored[bundleID] = Date() }

    /// Изменения сыплются пачкой (копирование, обновление) — смотрим через 1,5 с после последнего.
    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { await self?.refresh(report: true) } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func refresh(report: Bool) async {
        let old = known
        let list = await Task.detached(priority: .utility) { AppCatalog.apps(sizes: false) }.value
        // Группы — из подписи (в процессе, без codesign), только для новых; между запусками — из кэша по дате пакета.
        let fresh = list.filter { old[$0.id] == nil }
        var groups: [String: Set<String>] = [:]
        if !fresh.isEmpty {
            groups = await Task.detached(priority: .utility) { GroupsCache.groups(for: fresh) }.value
        }
        var next: [String: Known] = [:]
        for a in list {
            next[a.id] = old[a.id] ?? Known(app: a, groups: groups[a.id] ?? [], icon: NSWorkspace.shared.icon(forFile: a.url.path))
        }
        known = next
        guard report else { return }
        let ids = Set(list.map(\.bundleID))
        for k in old.values where next[k.app.id] == nil && !ids.contains(k.app.bundleID) {
            if let t = ignored[k.app.bundleID], Date().timeIntervalSince(t) < 120 { continue }
            // Другая копия того же приложения где-то ещё (не в Корзине) — хвосты ещё нужны.
            if Self.installedElsewhere(k.app.bundleID) { continue }
            log("clean: приложение удалено вручную — \(k.app.name)")
            onGone(k)
        }
    }

    /// Есть копия с этим идентификатором (не в Корзине); except — удаляемый пакет, он не в счёт.
    nonisolated static func installedElsewhere(_ id: String, except: URL? = nil) -> Bool {
        Leftovers.otherCopy(id, except: except) != nil
    }

    var debugCount: Int { known.count }
}

/// Группы приложений из подписи, с кэшем в настройках: путь → отметка пакета и группы.
/// Подпись перечитывается только у новых и изменившихся пакетов.
nonisolated enum GroupsCache {
    private static let key = "clean.appGroupsCache"
    /// Одно чтение-изменение-запись кэша за раз: refresh могут идти параллельно.
    private static let lock = NSLock()

    static func groups(for apps: [InstalledApp]) -> [String: Set<String>] {
        lock.withLock { locked(apps) }
    }

    private static func locked(_ apps: [InstalledApp]) -> [String: Set<String>] {
        let d = UserDefaults.standard
        var cache = (d.dictionary(forKey: key) as? [String: [String: Any]]) ?? [:]
        var out: [String: Set<String>] = [:]
        var dirty = false
        for a in apps {
            let stamp = Self.stamp(a)
            if let stamp, let e = cache[a.id], e["s"] as? String == stamp, let g = e["g"] as? [String] {
                out[a.id] = Set(g)
                continue
            }
            let g = read(a.url)
            out[a.id] = g
            if let stamp { cache[a.id] = ["s": stamp, "g": Array(g)]; dirty = true }
        }
        // Пакеты, которых больше нет, — из кэша вон.
        let fm = FileManager.default
        for path in cache.keys where !fm.fileExists(atPath: path) { cache[path] = nil; dirty = true }
        if dirty { d.set(cache, forKey: key) }
        return out
    }

    /// Как Leftovers.appGroups, но без запуска codesign.
    private static func read(_ url: URL) -> Set<String> {
        guard let groups = Leftovers.entitlements(url)?["com.apple.security.application-groups"] as? [String] else { return [] }
        // Группы Apple — общие системные, не этого приложения.
        return Set(groups.filter { !$0.lowercased().contains("com.apple.") })
    }

    /// Отметка пакета: дата Info.plist и версия; обновление приложения её меняет.
    private static func stamp(_ a: InstalledApp) -> String? {
        let info = a.url.appendingPathComponent("Contents/Info.plist")
        guard let m = (try? info.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        return "\(m.timeIntervalSinceReferenceDate)|\(a.version ?? "")"
    }
}
