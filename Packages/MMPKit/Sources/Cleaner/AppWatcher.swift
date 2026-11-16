import AppKit
import CoreServices
import Core

/// Следит за папками приложений: приложение пропало (его выкинули в Корзину сами) и больше нигде не установлено —
/// сообщает, чтобы предложить дочистить хвосты. Список приложений с их группами и значками — заранее:
/// после удаления пакет уже не прочитать.
final class AppWatcher {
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
        // Группы — из подписи, только для новых: codesign на каждое приложение не дёшев.
        let fresh = list.filter { old[$0.id] == nil }
        let groups = await Task.detached(priority: .utility) { () -> [String: Set<String>] in
            Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, Leftovers.appGroups($0.url)) })
        }.value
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

    static func installedElsewhere(_ id: String) -> Bool {
        let urls = (LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL]) ?? []
        return urls.contains { !$0.path.contains("/.Trash/") && FileManager.default.fileExists(atPath: $0.path) }
    }

    var debugCount: Int { known.count }
}
