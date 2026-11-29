import CoreServices
import Foundation

/// Установленное приложение.
nonisolated struct InstalledApp: Identifiable, Sendable, Hashable {
    let url: URL
    let bundleID: String
    let name: String
    let version: String?
    var size: Int64
    let lastUsed: Date?
    /// Из App Store (принадлежит системе — удаление спросит пароль администратора).
    let appStore: Bool
    var id: String { url.path }
}

/// Список приложений: /Applications и ~/Applications (с папками-наборами вроде «Adobe …» — на уровень глубже).
/// Системные (Apple) и само это приложение не показываются: их не удаляют.
nonisolated enum AppCatalog {
    static var roots: [URL] { [URL(fileURLWithPath: "/Applications"), SafePaths.home.appendingPathComponent("Applications")] }

    static func apps(sizes: Bool = true) -> [InstalledApp] {
        var out: [InstalledApp] = []
        var seen = Set<String>()
        let fm = FileManager.default
        for root in roots {
            for url in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
                if url.pathExtension == "app" {
                    if let a = app(url, sizes: sizes), seen.insert(a.bundleID).inserted { out.append(a) }
                } else if url.lastPathComponent != "Utilities" {
                    for inner in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                    where inner.pathExtension == "app" {
                        if let a = app(inner, sizes: sizes), seen.insert(a.bundleID).inserted { out.append(a) }
                    }
                }
            }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func app(_ url: URL, sizes: Bool = true) -> InstalledApp? {
        guard let b = Bundle(url: url), let id = b.bundleIdentifier, !protected(id, url) else { return nil }
        let name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let used = MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        let store = FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
        // Имя — как в Finder (имя пакета), а не внутреннее.
        let shown = url.deletingPathExtension().lastPathComponent
        return InstalledApp(url: url, bundleID: id, name: shown.isEmpty ? name : shown,
                            version: b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                            size: sizes ? Sizer.size(of: url) : 0, lastUsed: used, appStore: store)
    }

    /// Не удаляем: то, что живёт в /System (встроенные приложения), Safari и само это приложение.
    /// Xcode, Pages, iMovie и другие приложения Apple из App Store — обычные, их удалять можно.
    static func protected(_ id: String, _ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path.hasPrefix("/System/") || id == "com.apple.Safari" || SafePaths.ownBundles.contains(id)
    }
}

/// Хвост приложения: что, где, чьё.
nonisolated struct Leftover: Identifiable, Sendable, Hashable {
    enum Kind: Int, Sendable, CaseIterable {
        case app, data, caches, services

        var title: String {
            switch self {
            case .app: String(localized: "Приложение")
            case .data: String(localized: "Данные и настройки")
            case .caches: String(localized: "Кеши и журналы")
            case .services: String(localized: "Фоновые службы")
            }
        }
    }

    let url: URL
    let kind: Kind
    /// Найдено по точному идентификатору (отмечается сразу), а не по имени.
    let exact: Bool
    var size: Int64
    /// Чужая для пользователя папка (/Library, приложение из App Store) — macOS спросит пароль.
    let needsAdmin: Bool
    /// Данные в песочнице другого приложения: без полного доступа к диску не прочитать и не переместить.
    let locked: Bool
    var id: String { url.path }
}

/// Хвосты: строго по идентификатору (и его .plist, .savedState, .binarycookies), по группам приложения
/// из подписи и по точному имени приложения. Никаких «похожих» имён.
nonisolated enum Leftovers {
    /// Где искать (относительно дома) и что это.
    static let userRoots: [(String, Leftover.Kind)] = [
        ("Library/Application Support", .data), ("Library/Preferences", .data), ("Library/Preferences/ByHost", .data),
        ("Library/Containers", .data), ("Library/Group Containers", .data), ("Library/Saved Application State", .caches),
        ("Library/HTTPStorages", .caches), ("Library/Cookies", .data), ("Library/WebKit", .caches),
        ("Library/Application Scripts", .data), ("Library/Caches", .caches), ("Library/Logs", .caches),
        ("Library/LaunchAgents", .services),
    ]
    static let systemRoots: [(String, Leftover.Kind)] = [
        ("/Library/LaunchDaemons", .services), ("/Library/LaunchAgents", .services), ("/Library/Application Support", .data),
        ("/Library/Caches", .caches), ("/Library/Preferences", .data), ("/Library/Logs", .caches),
        ("/Library/PrivilegedHelperTools", .services),
    ]

    /// Все корни (для проверки путей перед удалением).
    static var allRoots: [String] {
        userRoots.map { SafePaths.home.appendingPathComponent($0.0).path } + systemRoots.map(\.0)
    }

    static func find(for app: InstalledApp, fullDiskAccess: Bool, groups known: Set<String>? = nil) -> [Leftover] {
        let groups = known ?? appGroups(app.url)
        let fm = FileManager.default
        var out = [Leftover(url: app.url, kind: .app, exact: true, size: app.size,
                            needsAdmin: !writable(app.url.deletingLastPathComponent()) || app.appStore, locked: false)]
        func scan(_ dir: URL, _ kind: Leftover.Kind, system: Bool) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            let sandboxed = dir.lastPathComponent == "Containers" || dir.lastPathComponent == "Group Containers"
            for n in names {
                guard let exact = matches(n, app: app, groups: groups, dir: dir.lastPathComponent) else { continue }
                let url = dir.appendingPathComponent(n)
                let locked = sandboxed && !fullDiskAccess
                // Внутрь чужой песочницы без полного доступа не заглядываем: macOS спросит про «данные других приложений».
                let size = locked ? 0 : Sizer.size(of: url)
                out.append(Leftover(url: url, kind: kind, exact: exact, size: size, needsAdmin: system && !writable(dir), locked: locked))
            }
        }
        for (rel, kind) in userRoots { scan(SafePaths.home.appendingPathComponent(rel), kind, system: false) }
        for (path, kind) in systemRoots { scan(URL(fileURLWithPath: path), kind, system: true) }
        return out
    }

    /// Подходит ли имя: true — по идентификатору (точно), false — по имени приложения, nil — не его.
    static func matches(_ n: String, app: InstalledApp, groups: Set<String>, dir: String) -> Bool? {
        let id = app.bundleID
        let low = n.lowercased(), lid = id.lowercased()
        if [lid, lid + ".plist", lid + ".savedstate", lid + ".binarycookies"].contains(low) { return true }
        // Настройки ByHost: <id>.<UUID>.plist
        if dir == "ByHost", low.hasPrefix(lid + "."), low.hasSuffix(".plist") { return true }
        // Службы: <id>.helper.plist, <id>.agent.plist — только в папках служб.
        if ["LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools"].contains(dir), low.hasPrefix(lid + ".") { return true }
        if groups.contains(n) { return true }
        // По имени — только там, где приложения так и называют свои папки.
        if ["Application Support", "Caches", "Logs"].contains(dir), n == app.name { return false }
        return nil
    }

    /// Группы приложения из подписи (com.apple.security.application-groups) — их папки в Group Containers.
    static func appGroups(_ url: URL) -> Set<String> {
        guard let d = Proc.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", url.path], timeout: 10),
              let plist = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              let groups = plist["com.apple.security.application-groups"] as? [String] else { return [] }
        // Группы Apple — общие системные, не этого приложения.
        return Set(groups.filter { !$0.lowercased().contains("com.apple.") })
    }

    static func writable(_ dir: URL) -> Bool { access(dir.path, W_OK) == 0 }
}

/// Проверка перед удалением: путь — сам пакет приложения в папке приложений или хвост в одном из корней,
/// и его имя по-прежнему подходит этому приложению.
nonisolated enum UninstallGate {
    static func check(_ l: Leftover, app: InstalledApp, groups: Set<String>) throws -> URL {
        let url = l.url
        guard url.isFileURL, !url.pathComponents.contains(where: { $0 == ".." || $0 == "." }) else { throw SafePaths.Refusal.outside(url.path) }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let real = parent.appendingPathComponent(url.lastPathComponent)
        var st = stat()
        guard lstat(real.path, &st) == 0 else { throw SafePaths.Refusal.missing(real.path) }
        if l.kind == .app {
            let roots = AppCatalog.roots.map { $0.resolvingSymlinksInPath().path }
            guard real.pathExtension == "app", roots.contains(where: { real.path.hasPrefix($0 + "/") }),
                  Bundle(url: real)?.bundleIdentifier == app.bundleID, !AppCatalog.protected(app.bundleID, real) else {
                throw SafePaths.Refusal.outside(real.path)
            }
            return real
        }
        let roots = Leftovers.allRoots.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        guard roots.contains(parent.path),
              Leftovers.matches(real.lastPathComponent, app: app, groups: groups, dir: parent.lastPathComponent) != nil,
              !SafePaths.denied(real.lastPathComponent) || real.lastPathComponent.lowercased().contains(app.bundleID.lowercased()) else {
            throw SafePaths.Refusal.outside(real.path)
        }
        return real
    }
}

/// Удаление: всё, что можно, — в Корзину своими силами (с журналом и отменой); то, что принадлежит системе,
/// возвращается отдельно — его перемещает NSWorkspace, и macOS сама спрашивает пароль.
nonisolated enum Uninstall {
    struct Outcome: Sendable {
        var trash = TrashOutcome()
        /// Нужен пароль администратора.
        var admin: [URL] = []
    }

    static func run(_ list: [Leftover], app: InstalledApp, groups known: Set<String>? = nil) -> Outcome {
        var out = Outcome()
        let groups = known ?? Leftovers.appGroups(app.url)
        // Сначала хвосты, приложение — последним: пока оно на месте, его хвосты ещё можно найти заново.
        for l in list.sorted(by: { ($0.kind == .app ? 1 : 0) < ($1.kind == .app ? 1 : 0) }) where !l.locked {
            do {
                let real = try UninstallGate.check(l, app: app, groups: groups)
                if l.needsAdmin { out.admin.append(real); continue }
                let size = Sizer.size(of: real)
                var result: NSURL?
                do {
                    try FileManager.default.trashItem(at: real, resultingItemURL: &result)
                } catch let e as CocoaError where e.code == .fileWriteNoPermission {
                    out.admin.append(real)
                    continue
                }
                out.trash.moved.append(.init(original: SafePaths.short(real.path), trashed: SafePaths.short((result as URL?)?.path ?? ""), size: size))
            } catch {
                out.trash.failed.append((l.url.path, "\(error)"))
            }
        }
        return out
    }
}
