import Cocoa
import FinderSync
import os

/// Расширение Finder: пункты правого клика. Само ничего с файлами не делает — расширение живёт в песочнице.
/// Выбор пункта уходит основному приложению распределённым уведомлением; оттуда же приходят настройки меню.
@objc(FinderMenu)
final class FinderMenu: FIFinderSync {
    /// Идентификатор основного приложения: наш без «.FinderMenu» (у dev-копии и стабильной — свои).
    private let appID: String = {
        let me = Bundle.main.bundleIdentifier ?? "local.mymacperfection.app.FinderMenu"
        return me.hasSuffix(".FinderMenu") ? String(me.dropLast(".FinderMenu".count)) : me
    }()
    private var config: [String: Any] = [:]
    /// Что делает пункт: Finder сохраняет у пункта только заголовок, значок и тег — по тегу и находим.
    private var actions: [Int: [String: Any]] = [:]
    private static let configKey = "config"
    /// Значки приложений «Открыть в…» — заранее: искать приложение и грузить значок на каждый правый клик
    /// (в песочнице это запросы к системе) — это и была задержка в секунду перед нашими пунктами.
    private let icons = IconCache()
    private let log = Logger(subsystem: "local.mymacperfection.FinderMenu", category: "menu")

    override init() {
        super.init()
        // Пункты — везде: следим за всем диском.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
        if let s = UserDefaults.standard.string(forKey: Self.configKey) { config = Self.parse(s) }
        loadIcons()
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(gotConfig(_:)), name: Notification.Name(appID + ".finderConfig"), object: nil)
        // Попросить свежие настройки (приложение могло поменять их, пока расширение спало).
        dnc.postNotificationName(Notification.Name(appID + ".finderHello"), object: nil, userInfo: nil, deliverImmediately: true)
    }

    @objc private func gotConfig(_ n: Notification) {
        guard let s = n.object as? String else { return }
        config = Self.parse(s)
        UserDefaults.standard.set(s, forKey: Self.configKey)
        loadIcons()
    }

    /// Значки всех приложений из настроек меню — в фоне; меню берёт готовые.
    private func loadIcons() {
        let ids = (list("openIn") + list("openWith")).compactMap { $0["id"] }
        let cache = icons
        DispatchQueue.global(qos: .utility).async { cache.load(ids) }
    }

    private static func parse(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    // MARK: Меню

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        let t0 = Date()
        defer { log.notice("меню \(kind.rawValue): \(Int(Date().timeIntervalSince(t0) * 1000)) мс") }
        actions = [:]
        let menu = NSMenu(title: "")
        let ctl = FIFinderSyncController.default()
        let target = ctl.targetedURL()
        let selected = ctl.selectedItemURLs() ?? []
        switch kind {
        case .contextualMenuForItems:
            buildItems(menu, selected: selected, target: target)
        case .contextualMenuForContainer, .contextualMenuForSidebar:
            buildContainer(menu, target: target)
        default:
            return nil
        }
        return menu.items.isEmpty ? nil : menu
    }

    private func on(_ key: String) -> Bool { config[key] as? Bool ?? true }
    private func list(_ key: String) -> [[String: String]] { config[key] as? [[String: String]] ?? [] }

    /// Правый клик по файлам и папкам.
    private func buildItems(_ menu: NSMenu, selected: [URL], target: URL?) {
        guard !selected.isEmpty else { return }
        let paths = selected.map(\.path)
        let folders = selected.filter { $0.hasDirectoryPath }
        if on("copyPath") {
            let sub = NSMenu(title: "")
            add(sub, "Полный путь", "doc.on.clipboard", ["action": "copyPath", "arg": "full", "items": paths])
            add(sub, "Путь с ~", "house", ["action": "copyPath", "arg": "tilde", "items": paths])
            add(sub, "Только имя", "textformat", ["action": "copyPath", "arg": "name", "items": paths])
            add(sub, "Путь для Терминала", "terminal", ["action": "copyPath", "arg": "shell", "items": paths])
            submenu(menu, "Копировать путь", "doc.on.doc", sub)
        }
        if on("cut") {
            add(menu, "Вырезать", "scissors", ["action": "cut", "items": paths])
        }
        // «Открыть в» — выделена одна папка: в ней; иначе в папке, где лежат файлы.
        let dir = folders.count == 1 && selected.count == 1 ? folders[0] : (target ?? selected[0].deletingLastPathComponent())
        openIn(menu, dir: dir)
        let apps = list("openWith")
        if on("openWith"), !apps.isEmpty {
            let sub = NSMenu(title: "")
            for a in apps { add(sub, a["name"] ?? "", nil, ["action": "openWith", "arg": a["id"] ?? "", "items": paths], appID: a["id"]) }
            submenu(menu, "Открыть в приложении", "arrow.up.forward.app", sub)
        }
        if on("hidden") {
            let sub = NSMenu(title: "")
            add(sub, "Спрятать выделенное", "eye.slash", ["action": "hideItems", "items": paths])
            add(sub, "Показать выделенное", "eye", ["action": "unhideItems", "items": paths])
            submenu(menu, "Скрытые", "eye.slash", sub)
        }
        if on("folderIcon"), !folders.isEmpty {
            let sub = NSMenu(title: "")
            for i in list("folderIcons") {
                add(sub, i["title"] ?? "", i["symbol"], ["action": "folderIcon", "arg": i["id"] ?? "", "items": folders.map(\.path)])
            }
            sub.addItem(.separator())
            add(sub, "Своя картинка…", "photo", ["action": "folderIcon", "arg": "custom", "items": folders.map(\.path)])
            add(sub, "Обычный значок", "arrow.uturn.backward", ["action": "folderIcon", "arg": "reset", "items": folders.map(\.path)])
            submenu(menu, "Значок папки", "folder.badge.gearshape", sub)
        }
    }

    /// Правый клик по пустому месту окна, рабочему столу или боковой панели.
    private func buildContainer(_ menu: NSMenu, target: URL?) {
        guard let dir = target else { return }
        if on("newFile") {
            let sub = NSMenu(title: "")
            for t in list("newFileTypes") {
                add(sub, t["title"] ?? "", t["symbol"], ["action": "newFile", "arg": t["id"] ?? "", "target": dir.path])
            }
            if !sub.items.isEmpty { submenu(menu, "Новый файл", "doc.badge.plus", sub) }
        }
        if on("cut"), config["cutPending"] as? Bool == true {
            let n = config["cutCount"] as? Int ?? 0
            add(menu, n > 0 ? "Вставить сюда (\(n))" : "Вставить сюда", "doc.on.clipboard.fill", ["action": "paste", "target": dir.path])
        }
        openIn(menu, dir: dir)
        if on("copyPath") {
            add(menu, "Копировать путь папки", "doc.on.doc", ["action": "copyPath", "arg": "full", "items": [dir.path]])
        }
        if on("hidden") {
            let shown = config["hiddenShown"] as? Bool ?? false
            add(menu, shown ? "Не показывать скрытые файлы" : "Показать скрытые файлы", shown ? "eye.slash" : "eye",
                ["action": "toggleHidden"])
        }
    }

    private func openIn(_ menu: NSMenu, dir: URL) {
        guard on("openIn") else { return }
        for a in list("openIn") {
            add(menu, "Открыть в \(a["name"] ?? "")", nil, ["action": "openIn", "arg": a["id"] ?? "", "target": dir.path], appID: a["id"])
        }
    }

    // MARK: Пункты

    private func add(_ menu: NSMenu, _ title: String, _ symbol: String?, _ action: [String: Any], appID: String? = nil) {
        let tag = 1000 + actions.count
        actions[tag] = action
        let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        item.tag = tag
        if let appID, let img = icons[appID] {
            item.image = img
        } else if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        menu.addItem(item)
    }

    private func submenu(_ menu: NSMenu, _ title: String, _ symbol: String, _ sub: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.submenu = sub
        menu.addItem(item)
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard let a = actions[item.tag],
              let data = try? JSONSerialization.data(withJSONObject: a),
              let s = String(data: data, encoding: .utf8) else { return }
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(appID + ".finderAction"), object: s,
                                                                     userInfo: nil, deliverImmediately: true)
    }
}

/// Значки приложений, загруженные заранее. Пишется из фона, читается при сборке меню — под замком.
final class IconCache: @unchecked Sendable {
    private var images: [String: NSImage] = [:]
    private let lock = NSLock()

    subscript(id: String) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        return images[id]
    }

    func load(_ ids: [String]) {
        for id in ids where self[id] == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let img = NSWorkspace.shared.icon(forFile: url.path)
            img.size = NSSize(width: 16, height: 16)
            lock.lock(); images[id] = img; lock.unlock()
        }
    }
}
