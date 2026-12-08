import Cocoa
import CryptoKit
import FinderSync
import os

/// Расширение Finder: пункты правого клика. Само ничего с файлами не делает — расширение живёт в песочнице.
/// Выбор пункта уходит основному приложению распределённым уведомлением; оттуда же приходят настройки меню.
/// Команда подписана ключом, который приложение кладёт в контейнер расширения (см. Signer ниже).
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
    /// Символы пунктов — прогреваются заранее вместе со значками приложений.
    private static let symbolNames = ["doc.on.clipboard", "house", "textformat", "terminal", "doc.on.doc", "scissors",
                                      "arrow.up.forward.app", "eye.slash", "eye", "photo", "arrow.uturn.backward",
                                      "folder.badge.gearshape", "doc.badge.plus", "doc.on.clipboard.fill"]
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
        // И ключ подписи команд: приложение положит копию в наш контейнер.
        dnc.postNotificationName(Notification.Name(appID + ".finderNeedKey"), object: nil, userInfo: nil, deliverImmediately: true)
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
        let names = Self.symbolNames + list("folderIcons").compactMap { $0["symbol"] } + list("newFileTypes").compactMap { $0["symbol"] }
        DispatchQueue.global(qos: .utility).async { cache.load(ids, symbols: names) }
    }

    private static func parse(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    // MARK: Меню

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        let t0 = Date()
        defer { log.notice("меню \(kind.rawValue): \(Int(Date().timeIntervalSince(t0) * 1000)) мс") }
        actions = [:]
        // Настроек ещё не было (приложение не присылало их) или приложение закрылось/упало: команды некому
        // исполнять, а сохранённые настройки могли устареть («Вставить сюда» при пустой очереди) — пунктов нет.
        guard !config.isEmpty, !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty else { return nil }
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

    /// Строка на языке приложения: у расширения свой процесс, и само оно говорило бы на языке системы.
    /// Приложение присылает свой язык в настройках («lang»); нет его — язык системы.
    private func s(_ text: LocalizedStringResource) -> String {
        var text = text
        if let lang = config["lang"] as? String { text.locale = Locale(identifier: lang) }
        return String(localized: text)
    }
    private func list(_ key: String) -> [[String: String]] { config[key] as? [[String: String]] ?? [] }

    /// Правый клик по файлам и папкам.
    private func buildItems(_ menu: NSMenu, selected: [URL], target: URL?) {
        guard !selected.isEmpty else { return }
        let paths = selected.map(\.path)
        let folders = selected.filter { $0.hasDirectoryPath }
        if on("copyPath") {
            let sub = NSMenu(title: "")
            add(sub, s("Полный путь"), "doc.on.clipboard", ["action": "copyPath", "arg": "full", "items": paths])
            add(sub, s("Путь с ~"), "house", ["action": "copyPath", "arg": "tilde", "items": paths])
            add(sub, s("Только имя"), "textformat", ["action": "copyPath", "arg": "name", "items": paths])
            add(sub, s("Путь для Терминала"), "terminal", ["action": "copyPath", "arg": "shell", "items": paths])
            submenu(menu, s("Копировать путь"), "doc.on.doc", sub)
        }
        if on("cut") {
            add(menu, s("Вырезать"), "scissors", ["action": "cut", "items": paths])
        }
        // «Открыть в» — выделена одна папка: в ней; иначе в папке, где лежат файлы.
        let dir = folders.count == 1 && selected.count == 1 ? folders[0] : (target ?? selected[0].deletingLastPathComponent())
        openIn(menu, dir: dir)
        let apps = list("openWith")
        if on("openWith"), !apps.isEmpty {
            let sub = NSMenu(title: "")
            for a in apps { add(sub, a["name"] ?? "", nil, ["action": "openWith", "arg": a["id"] ?? "", "items": paths], appID: a["id"]) }
            submenu(menu, s("Открыть в приложении"), "arrow.up.forward.app", sub)
        }
        if on("hidden") {
            let sub = NSMenu(title: "")
            add(sub, s("Спрятать выделенное"), "eye.slash", ["action": "hideItems", "items": paths])
            add(sub, s("Показать выделенное"), "eye", ["action": "unhideItems", "items": paths])
            submenu(menu, s("Скрытые"), "eye.slash", sub)
        }
        if on("folderIcon"), !folders.isEmpty {
            let sub = NSMenu(title: "")
            for i in list("folderIcons") {
                add(sub, i["title"] ?? "", i["symbol"], ["action": "folderIcon", "arg": i["id"] ?? "", "items": folders.map(\.path)])
            }
            sub.addItem(.separator())
            add(sub, s("Своя картинка…"), "photo", ["action": "folderIcon", "arg": "custom", "items": folders.map(\.path)])
            add(sub, s("Обычный значок"), "arrow.uturn.backward", ["action": "folderIcon", "arg": "reset", "items": folders.map(\.path)])
            submenu(menu, s("Значок папки"), "folder.badge.gearshape", sub)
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
            if !sub.items.isEmpty { submenu(menu, s("Новый файл"), "doc.badge.plus", sub) }
        }
        if on("cut"), config["cutPending"] as? Bool == true {
            let n = config["cutCount"] as? Int ?? 0
            add(menu, n > 0 ? s("Вставить сюда (\(n))") : s("Вставить сюда"), "doc.on.clipboard.fill", ["action": "paste", "target": dir.path])
        }
        openIn(menu, dir: dir)
        if on("copyPath") {
            add(menu, s("Копировать путь папки"), "doc.on.doc", ["action": "copyPath", "arg": "full", "items": [dir.path]])
        }
        if on("hidden") {
            let shown = config["hiddenShown"] as? Bool ?? false
            add(menu, shown ? s("Не показывать скрытые файлы") : s("Показать скрытые файлы"), shown ? "eye.slash" : "eye",
                ["action": "toggleHidden"])
        }
    }

    private func openIn(_ menu: NSMenu, dir: URL) {
        guard on("openIn") else { return }
        for a in list("openIn") {
            let name = a["name"] ?? ""
            add(menu, s("Открыть в \(name)"), nil, ["action": "openIn", "arg": a["id"] ?? "", "target": dir.path], appID: a["id"])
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
            item.image = icons.symbol(symbol)
        }
        menu.addItem(item)
    }

    private func submenu(_ menu: NSMenu, _ title: String, _ symbol: String, _ sub: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = icons.symbol(symbol)
        item.submenu = sub
        menu.addItem(item)
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard let a = actions[item.tag],
              let data = try? JSONSerialization.data(withJSONObject: a),
              let s = String(data: data, encoding: .utf8) else { return }
        Signer.send(s, appID: appID)
    }
}

/// Подпись команд: HMAC-SHA256 ключом из своего контейнера (его кладёт туда приложение) по тексту команды,
/// времени и одноразовому числу. Приложение исполняет только команды с верной подписью, не старше 10 с и без повторов.
enum Signer {
    private static let fileName = "finder-menu.key"
    private static let log = Logger(subsystem: "local.mymacperfection.FinderMenu", category: "menu")

    /// В песочнице домашняя папка — это контейнер расширения.
    private static func key() -> SymmetricKey? {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/\(fileName)")
        guard let data = try? Data(contentsOf: url), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    /// Ключа ещё нет (приложение не успело положить) — попросить и попробовать снова, до секунды.
    static func send(_ payload: String, appID: String, attempt: Int = 0) {
        let dnc = DistributedNotificationCenter.default()
        guard let key = key() else {
            if attempt == 0 {
                dnc.postNotificationName(Notification.Name(appID + ".finderNeedKey"), object: nil, userInfo: nil, deliverImmediately: true)
            }
            if attempt < 5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { send(payload, appID: appID, attempt: attempt + 1) }
            } else {
                log.error("нет ключа подписи — команда не отправлена")
            }
            return
        }
        let time = String(Int64(Date().timeIntervalSince1970 * 1000))
        let nonce = UUID().uuidString
        let mac = HMAC<SHA256>.authenticationCode(for: Data("\(payload)\n\(time)\n\(nonce)".utf8), using: key)
        let envelope: [String: String] = ["p": payload, "t": time, "n": nonce, "m": Data(mac).base64EncodedString()]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope), let s = String(data: data, encoding: .utf8) else { return }
        dnc.postNotificationName(Notification.Name(appID + ".finderAction"), object: s, userInfo: nil, deliverImmediately: true)
    }
}

/// Значки приложений и символы меню, нарисованные заранее в готовую картинку. Значок из системы «ленивый»:
/// рисуется, когда меню уходит в Finder, — ~0,1 с на приложение, и первый правый клик ждал секунду.
/// Пишется из фона, читается при сборке меню — под замком.
final class IconCache: @unchecked Sendable {
    private var images: [String: NSImage] = [:]
    private var symbols: [String: NSImage] = [:]
    private let lock = NSLock()

    subscript(id: String) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        return images[id]
    }

    func symbol(_ name: String) -> NSImage? {
        lock.lock()
        if let s = symbols[name] { lock.unlock(); return s }
        lock.unlock()
        guard let src = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let img = Self.raster(src, size: src.size, template: true)
        lock.lock(); symbols[name] = img; lock.unlock()
        return img
    }

    func load(_ ids: [String], symbols names: [String]) {
        for name in names { _ = symbol(name) }
        for id in ids where self[id] == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let img = Self.raster(NSWorkspace.shared.icon(forFile: url.path), size: NSSize(width: 16, height: 16), template: false)
            lock.lock(); images[id] = img; lock.unlock()
        }
    }

    /// Нарисовать в растр 2× — дальше картинку не надо генерировать при показе меню.
    private static func raster(_ src: NSImage, size: NSSize, template: Bool) -> NSImage {
        let w = Int((size.width * 2).rounded(.up)), h = Int((size.height * 2).rounded(.up))
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0) else { return src }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        src.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        img.isTemplate = template
        return img
    }
}
