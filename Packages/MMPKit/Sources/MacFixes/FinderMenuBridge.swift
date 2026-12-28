import AppKit
import Core
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import os

/// Правый клик в Finder: расширение (FinderMenu.appex) рисует пункты, а делает всё приложение.
/// Расширение живёт в песочнице, поэтому выбор пункта приходит распределённым уведомлением «<id>.finderAction»
/// (JSON строкой), а настройки меню уходят обратно уведомлением «<id>.finderConfig».
/// Уведомление может послать любой процесс, поэтому команда подписана ключом, который есть только
/// у приложения и в контейнере расширения (см. FinderMenuKey); без верной подписи она не исполняется.
final class FinderMenuBridge {
    nonisolated deinit {}
    private var log = Log.logger("macfixes")
    private var observers: [NSObjectProtocol] = []
    private var clickMonitor: Any?
    /// Вырезанное из меню — ждёт «Вставить сюда».
    private(set) var cutURLs: [URL] = []
    private let appID = Bundle.main.bundleIdentifier ?? "com.mymacperfection.app"
    private var key: SymmetricKey?
    /// Недавние одноразовые числа команд и когда они пришли — повтор той же команды не исполняется.
    private var seenNonces: [String: Date] = [:]

    static let d = ModuleDefaults(moduleID: "macfixes")
    static let enabledKey = d.key("menu.enabled")
    /// Пункты меню (тумблеры): newFile, copyPath, cut, openIn, openWith, hidden, folderIcon.
    static func itemKey(_ id: String) -> String { d.key("menu.item.\(id)") }
    static let openInKey = d.key("menu.openIn")
    static let openWithKey = d.key("menu.openWith")
    static let items: [(String, String, String?)] = [
        ("newFile", String(localized: "Новый файл"), nil),
        ("copyPath", String(localized: "Копировать путь"), nil),
        ("cut", String(localized: "Вырезать и вставить"), nil),
        ("openIn", String(localized: "Открыть в терминале или редакторе"), nil),
        ("openWith", String(localized: "Открыть в приложении"), String(localized: "Свой список приложений для файлов")),
        ("hidden", String(localized: "Скрытые файлы"), String(localized: "Показать все или спрятать выделенные")),
        ("folderIcon", String(localized: "Значок папки"), nil),
    ]

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
    static func itemOn(_ id: String) -> Bool { UserDefaults.standard.object(forKey: itemKey(id)) as? Bool ?? true }

    /// Где открывать папки: выбранные из найденных терминалов и редакторов (по умолчанию — все найденные).
    static var openIn: [String] {
        get { UserDefaults.standard.stringArray(forKey: openInKey) ?? OpenHereApp.installed.map(\.id) }
        set { UserDefaults.standard.set(newValue, forKey: openInKey) }
    }

    /// «Открыть в приложении»: свой список (по умолчанию — TextEdit, Просмотр и найденные редакторы).
    static var openWith: [String] {
        get {
            UserDefaults.standard.stringArray(forKey: openWithKey)
                ?? (["com.apple.TextEdit", "com.apple.Preview"] + OpenHereApp.installed.map(\.id).filter { !["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty"].contains($0) })
        }
        set { UserDefaults.standard.set(newValue, forKey: openWithKey) }
    }

    /// Свои шаблоны: всё, что лежит в этой папке, появляется в «Новом файле».
    static var templatesFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("My Mac Perfection/Шаблоны", isDirectory: true)
    }

    func configure(log: Logger) { self.log = log }

    func start() {
        guard observers.isEmpty else { return }
        let dnc = DistributedNotificationCenter.default()
        if key == nil { key = FinderMenuKey.load() }
        if key == nil { log.error("Правый клик: не удалось создать ключ подписи — команды не исполняются") }
        shareKey()
        observers.append(dnc.addObserver(forName: Notification.Name(appID + ".finderAction"), object: nil, queue: .main) { [weak self] n in
            let s = n.object as? String
            MainActor.assumeIsolated { if let s { self?.receive(s) } }
        })
        observers.append(dnc.addObserver(forName: Notification.Name(appID + ".finderHello"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushConfig() }
        })
        // Расширение запустилось и просит ключ — кладём копию в его контейнер.
        observers.append(dnc.addObserver(forName: Notification.Name(appID + ".finderNeedKey"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shareKey() }
        })
        try? FileManager.default.createDirectory(at: Self.templatesFolder, withIntermediateDirectories: true)
        pushConfig()
        // Замер задержки меню: когда был правый клик в Finder (сравнить с «меню …» в логе расширения).
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] _ in
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
            MainActor.assumeIsolated { self?.log.info("Finder: правый клик") }
        }
    }

    func stop() {
        if let m = clickMonitor { NSEvent.removeMonitor(m) }
        clickMonitor = nil
        for o in observers { DistributedNotificationCenter.default().removeObserver(o) }
        observers = []
        // Меню выключили или приложение закрывается: вырезанное больше не ждёт вставки — снимаем метку сразу.
        if !cutURLs.isEmpty {
            CutTag.unmark(cutURLs)
            CutTag.forget(cutURLs)
            cutURLs = []
        }
        // Пустые настройки — пункты из меню пропадают.
        post(["newFile": false, "copyPath": false, "cut": false, "openIn": false, "openWith": false, "hidden": false, "folderIcon": false])
    }

    // MARK: Настройки меню → расширению

    func pushConfig() {
        guard isEnabled else { stop(); return }
        func app(_ id: String) -> [String: String]? {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return ["id": id, "name": FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")]
        }
        var c: [String: Any] = [:]
        for (id, _, _) in Self.items { c[id] = Self.itemOn(id) }
        c["newFileTypes"] = MenuFileType.all.map { ["id": $0.id, "title": $0.title, "symbol": $0.symbol] }
        c["openIn"] = Self.openIn.compactMap(app)
        c["openWith"] = Self.openWith.compactMap(app)
        c["folderIcons"] = FolderIcon.presets.map { ["id": $0.id, "title": $0.title, "symbol": $0.symbol] }
        c["cutPending"] = !cutURLs.isEmpty
        c["cutCount"] = cutURLs.count
        c["hiddenShown"] = Self.hiddenShown
        // Язык интерфейса: у расширения свой процесс, и без подсказки оно говорит на языке системы.
        c["lang"] = AppLanguage.current.rawValue
        post(c)
    }

    private func post(_ c: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: c), let s = String(data: data, encoding: .utf8) else { return }
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(appID + ".finderConfig"), object: s,
                                                                     userInfo: nil, deliverImmediately: true)
    }

    private func shareKey() {
        guard let key else { return }
        if !FinderMenuKey.share(key, extensionID: appID + ".FinderMenu") { log.info("Правый клик: контейнера расширения пока нет") }
    }

    // MARK: Пункт выбран

    /// Команда от расширения: подпись, свежесть (не старше 10 с) и одноразовое число — потом исполнение.
    private func receive(_ envelope: String) {
        guard let key, let m = FinderMenuKey.verify(envelope, key: key) else {
            log.error("Правый клик: команда без верной подписи — пропущена")
            return
        }
        let now = Date()
        guard abs(now.timeIntervalSince1970 - m.time) <= FinderMenuKey.maxAge else {
            log.error("Правый клик: устаревшая команда — пропущена")
            return
        }
        seenNonces = seenNonces.filter { now.timeIntervalSince($0.value) <= FinderMenuKey.maxAge * 2 }
        guard seenNonces[m.nonce] == nil else {
            log.error("Правый клик: повтор команды — пропущен")
            return
        }
        seenNonces[m.nonce] = now
        perform(m.payload)
    }

    func perform(_ json: String) {
        guard let a = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let action = a["action"] as? String else { return }
        let arg = a["arg"] as? String ?? ""
        let paths = a["items"] as? [String] ?? []
        let targetPath = a["target"] as? String
        // Только существующие файлы по полным путям; цель — существующая папка.
        let fm = FileManager.default
        guard paths.allSatisfy({ $0.hasPrefix("/") && fm.fileExists(atPath: $0) }) else {
            log.error("Правый клик: \(action, privacy: .public) — файла нет, команда пропущена")
            return
        }
        if let targetPath {
            var isDir: ObjCBool = false
            guard targetPath.hasPrefix("/"), fm.fileExists(atPath: targetPath, isDirectory: &isDir), isDir.boolValue else {
                log.error("Правый клик: \(action, privacy: .public) — папки нет, команда пропущена")
                return
            }
        }
        let items = paths.map { URL(fileURLWithPath: $0) }
        let target = targetPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        log.info("Правый клик: \(action, privacy: .public) \(arg, privacy: .public) (\(items.count))")
        switch action {
        case "copyPath": copyPath(items, style: arg)
        case "cut": cut(items)
        case "paste": if let target { paste(into: target) }
        case "newFile": if let target { newFile(arg, in: target) }
        case "openIn": if let target { open([target], with: arg) }
        case "openWith": open(items, with: arg)
        case "hideItems", "unhideItems": setHidden(items, action == "hideItems")
        case "toggleHidden": toggleHiddenFiles()
        case "folderIcon": FolderIcon.apply(arg, to: items)
        default: log.error("Правый клик: неизвестное действие \(action, privacy: .public)")
        }
    }

    // MARK: Действия

    private func copyPath(_ urls: [URL], style: String) {
        let home = NSHomeDirectory()
        let lines = urls.map { u -> String in
            switch style {
            case "tilde": return u.path.hasPrefix(home) ? "~" + u.path.dropFirst(home.count) : u.path
            case "name": return u.lastPathComponent
            case "shell": return "'" + u.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            default: return u.path
            }
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lines.joined(separator: style == "shell" ? " " : "\n"), forType: .string)
        let one = urls.count == 1
        let what = style == "name" ? (one ? String(localized: "Имя") : String(localized: "Имена"))
            : (one ? String(localized: "Путь") : String(localized: "Пути"))
        let text = style == "name" ? (one ? String(localized: "Имя скопировано") : String(localized: "Имена скопированы"))
            : (one ? String(localized: "Путь скопирован") : String(localized: "Пути скопированы"))
        Toasts.shared.show(text, symbol: "doc.on.clipboard", tint: ModuleColor.finder.color,
                           wings: ToastWings(what, urls.count == 1 ? nil : "\(urls.count)"))
    }

    private func cut(_ urls: [URL]) {
        if !cutURLs.isEmpty { CutTag.unmark(cutURLs); CutTag.forget(cutURLs) }
        cutURLs = urls
        // Метка — только если она включена в разделе Finder (общая настройка с ⌘X).
        if UserDefaults.standard.object(forKey: FinderFix.tagKey) as? Bool ?? true {
            CutTag.mark(urls)
            CutTag.remember(urls)
        }
        pushConfig()
        let n = urls.count
        let count = String(localized: "\(n) объектов", comment: "plural")
        Toasts.shared.show(String(localized: "Вырезано \(n) объектов", comment: "plural"), symbol: "scissors",
                           tint: ModuleColor.finder.color, wings: ToastWings(String(localized: "Вырезано"), count))
    }

    /// Перенести вырезанное; если имя занято — «Имя 2». Одинаковая папка — ничего не делаем.
    /// Перенос на другой том — это копирование, оно может идти минуты: работаем в фоне, а не на главном потоке
    /// с перехватчиком клавиш. Что не перенеслось, остаётся вырезанным.
    private func paste(into dir: URL) {
        let urls = cutURLs
        guard !urls.isEmpty else { return }
        cutURLs = []
        pushConfig()
        let tagOn = UserDefaults.standard.object(forKey: FinderFix.tagKey) as? Bool ?? true
        DispatchQueue.global(qos: .userInitiated).async { [weak self, log] in
            var moved = 0
            var failed: [URL] = []
            var done: [URL] = []
            for u in urls {
                guard u.deletingLastPathComponent().standardizedFileURL != dir.standardizedFileURL else { done.append(u); continue }
                // Метку снимаем до переноса: потом по старому пути её не найти.
                CutTag.unmark([u])
                do {
                    try FileManager.default.moveItem(at: u, to: Self.free(dir.appendingPathComponent(u.lastPathComponent)))
                    moved += 1
                    done.append(u)
                } catch {
                    log.error("Вставить сюда: \(u.lastPathComponent, privacy: .public) — \(error.localizedDescription, privacy: .public)")
                    if tagOn, FileManager.default.fileExists(atPath: u.path) { CutTag.mark([u]) }
                    failed.append(u)
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.pasted(moved: moved, failed: failed, done: done, tagOn: tagOn)
            }
        }
    }

    private func pasted(moved: Int, failed: [URL], done: [URL], tagOn: Bool) {
        CutTag.unmark(done)
        CutTag.forget(done)
        // Не перенеслось — ждёт следующей вставки. Если за это время вырезали другое, вырезано уже оно.
        let left = failed.filter { FileManager.default.fileExists(atPath: $0.path) }
        if cutURLs.isEmpty, !left.isEmpty {
            cutURLs = left
        } else {
            CutTag.unmark(failed)
            CutTag.forget(failed)
        }
        pushConfig()
        if !failed.isEmpty {
            let n = failed.count
            Toasts.shared.show(String(localized: "Не удалось переместить \(n) объектов", comment: "plural"),
                               symbol: "exclamationmark.triangle.fill", tint: Palette.danger,
                               wings: ToastWings(String(localized: "Не перемещено"), String(localized: "\(n) объектов", comment: "plural")))
            return
        }
        let count = String(localized: "\(moved) объектов", comment: "plural")
        Toasts.shared.show(moved > 0 ? String(localized: "Перемещено \(moved) объектов", comment: "plural") : String(localized: "Файлы уже здесь"),
                           symbol: "arrow.right.doc.on.clipboard", tint: ModuleColor.finder.color,
                           wings: ToastWings(String(localized: "Перемещено"), count))
    }

    /// Свободное имя: «Файл.txt» занят — «Файл 2.txt». Можно звать из фоновой очереди.
    nonisolated static func free(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent(), ext = url.pathExtension, base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let u = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            if !FileManager.default.fileExists(atPath: u.path) { return u }
            n += 1
        }
    }

    private func newFile(_ id: String, in dir: URL) {
        guard let t = MenuFileType.all.first(where: { $0.id == id }) else { return }
        let url = Self.free(dir.appendingPathComponent(t.fileName))
        do {
            try t.make(url)
        } catch {
            log.error("Новый файл: \(error.localizedDescription, privacy: .public)")
            Toasts.shared.show(String(localized: "Не удалось создать файл"), symbol: "exclamationmark.triangle.fill", tint: Palette.danger)
            return
        }
        Toasts.shared.show(String(localized: "Создан «\(url.lastPathComponent)»"), symbol: "doc.badge.plus", tint: ModuleColor.finder.color,
                           wings: ToastWings(String(localized: "Новый файл"), url.pathExtension.isEmpty ? nil : "." + url.pathExtension))
        // Выделить и сразу начать переименование.
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = FinderScript.select(url)
            DispatchQueue.main.async {
                guard ok, let finder = NSWorkspace.shared.frontmostApplication, finder.bundleIdentifier == "com.apple.finder" else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Self.key(36, pid: finder.processIdentifier) }
            }
        }
    }

    private func open(_ urls: [URL], with appID: String) {
        guard !urls.isEmpty, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: cfg) { [log] _, err in
            if let err { log.error("Открыть: \(err.localizedDescription, privacy: .public)") }
        }
    }

    private func setHidden(_ urls: [URL], _ hidden: Bool) {
        for var u in urls {
            var v = URLResourceValues()
            v.isHidden = hidden
            try? u.setResourceValues(v)
        }
        Toasts.shared.show(hidden ? String(localized: "Спрятано") : String(localized: "Снова видно"), symbol: hidden ? "eye.slash" : "eye", tint: ModuleColor.finder.color,
                           wings: ToastWings(hidden ? String(localized: "Спрятано") : String(localized: "Видно"), "\(urls.count)"))
    }

    static var hiddenShown: Bool {
        (CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, "com.apple.finder" as CFString) as? Bool) ?? false
    }

    /// ⌘⇧. в Finder — скрытые файлы показываются или прячутся сразу во всех окнах, без перезапуска Finder.
    private func toggleHiddenFiles() {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        Self.key(47, flags: [.maskCommand, .maskShift], pid: finder.processIdentifier)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.pushConfig() }
    }

    private static func key(_ code: CGKeyCode, flags: CGEventFlags = [], pid: pid_t) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.postToPid(pid)
        }
    }
}

// MARK: - Типы нового файла в меню

/// Что можно создать из меню: встроенные типы, пустые Word и Excel, свои шаблоны из папки.
struct MenuFileType {
    let id: String
    let title: String
    let symbol: String
    let fileName: String
    let make: (URL) throws -> Void

    static var all: [MenuFileType] {
        var list: [MenuFileType] = NewFileType.allCases.filter { $0 != .blank }.map { t in
            MenuFileType(id: t.rawValue, title: t.title, symbol: t.symbol, fileName: String(localized: "Без названия") + (t.ext.map { ".\($0)" } ?? "")) {
                try t.content.write(to: $0, atomically: true, encoding: .utf8)
            }
        }
        list.append(MenuFileType(id: "gitignore", title: ".gitignore", symbol: "eye.slash", fileName: ".gitignore") {
            try ".DS_Store\n".write(to: $0, atomically: true, encoding: .utf8)
        })
        list.append(MenuFileType(id: "docx", title: String(localized: "Документ Word"), symbol: "doc.richtext", fileName: String(localized: "Без названия") + ".docx") { url in
            let data = try NSAttributedString(string: "").data(from: NSRange(location: 0, length: 0),
                                                               documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            try data.write(to: url)
        })
        list.append(MenuFileType(id: "xlsx", title: String(localized: "Таблица Excel"), symbol: "tablecells", fileName: String(localized: "Без названия") + ".xlsx") { url in
            try OfficeBlank.xlsx(to: url)
        })
        // Свои шаблоны: файл из папки копируется под своим именем.
        let tpl = (try? FileManager.default.contentsOfDirectory(at: FinderMenuBridge.templatesFolder, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])) ?? []
        for u in tpl.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            list.append(MenuFileType(id: "tpl:" + u.lastPathComponent, title: u.deletingPathExtension().lastPathComponent,
                                     symbol: "doc.on.doc", fileName: u.lastPathComponent) { dst in
                try FileManager.default.copyItem(at: u, to: dst)
            })
        }
        return list
    }
}

/// Пустая книга Excel: минимальный набор частей OOXML, упакованный в zip системной утилитой.
enum OfficeBlank {
    static func xlsx(to url: URL) throws {
        let sheet = String(localized: "Лист1")
        let parts: [String: String] = [
            "[Content_Types].xml": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>
            """,
            "_rels/.rels": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """,
            "xl/workbook.xml": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="\(sheet)" sheetId="1" r:id="rId1"/></sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
            """,
            "xl/worksheets/sheet1.xml": """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/></worksheet>
            """,
        ]
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for (path, xml) in parts {
            let u = tmp.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try xml.write(to: u, atomically: true, encoding: .utf8)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = tmp
        p.arguments = ["-q", "-X", "-r", url.path, "[Content_Types].xml", "_rels", "xl"]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

// MARK: - Значок папки

/// Цветная папка или папка с эмодзи: рисуем поверх системного значка папки и ставим его папке.
enum FolderIcon {
    struct Preset { let id: String; let title: String; let symbol: String }

    static let colors: [(String, String, NSColor)] = [
        ("red", String(localized: "Красная"), .systemRed), ("orange", String(localized: "Оранжевая"), .systemOrange), ("yellow", String(localized: "Жёлтая"), .systemYellow),
        ("green", String(localized: "Зелёная"), .systemGreen), ("teal", String(localized: "Бирюзовая"), .systemTeal), ("purple", String(localized: "Фиолетовая"), .systemPurple),
        ("pink", String(localized: "Розовая"), .systemPink), ("gray", String(localized: "Серая"), .systemGray),
    ]
    static let emoji: [(String, String)] = [("⭐️", String(localized: "Звезда")), ("💼", String(localized: "Работа")), ("🎵", String(localized: "Музыка")), ("📸", String(localized: "foldericon.photos", defaultValue: "Фото")), ("🎮", String(localized: "Игры")),
                                            ("💻", String(localized: "Код")), ("📚", String(localized: "Учёба")), ("❤️", String(localized: "Любимое")), ("🔒", String(localized: "Личное")), ("🚀", String(localized: "Проекты"))]

    static var presets: [Preset] {
        colors.map { Preset(id: "c:" + $0.0, title: $0.1, symbol: "folder.fill") }
            + emoji.map { Preset(id: "e:" + $0.0, title: "\($0.0)  \($0.1)", symbol: "folder") }
    }

    static func apply(_ id: String, to folders: [URL]) {
        if id == "reset" {
            for f in folders { NSWorkspace.shared.setIcon(nil, forFile: f.path, options: []) }
            Toasts.shared.show(String(localized: "Обычный значок"), symbol: "folder", tint: ModuleColor.finder.color)
            return
        }
        if id == "custom" {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.prompt = String(localized: "Поставить значком")
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let u = panel.url, let img = NSImage(contentsOf: u) else { return }
            for f in folders { NSWorkspace.shared.setIcon(img, forFile: f.path, options: []) }
            Toasts.shared.show(String(localized: "Значок поставлен"), symbol: "photo", tint: ModuleColor.finder.color)
            return
        }
        guard let img = render(id) else { return }
        for f in folders { NSWorkspace.shared.setIcon(img, forFile: f.path, options: []) }
        Toasts.shared.show(String(localized: "Значок папки изменён"), symbol: "folder.fill", tint: ModuleColor.finder.color)
    }

    /// Значок 512×512: системная папка, перекрашенная в цвет, или с эмодзи посередине.
    static func render(_ id: String) -> NSImage? {
        let size = NSSize(width: 512, height: 512)
        let base = NSWorkspace.shared.icon(for: .folder)
        base.size = size
        let out = NSImage(size: size)
        out.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        base.draw(in: rect)
        if id.hasPrefix("c:"), let c = colors.first(where: { "c:" + $0.0 == id })?.2 {
            // Перекраска только там, где есть сама папка, — с сохранением светотени.
            c.withAlphaComponent(0.82).set()
            rect.fill(using: .sourceAtop)
        } else if id.hasPrefix("e:") {
            let e = String(id.dropFirst(2)) as NSString
            let font = NSFont.systemFont(ofSize: 200)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let s = e.size(withAttributes: attrs)
            e.draw(at: NSPoint(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2 - 30), withAttributes: attrs)
        }
        out.unlockFocus()
        return out
    }
}

// MARK: - Настройки

struct FinderMenuSection: View {
    let bridge: FinderMenuBridge
    @AppStorage(FinderMenuBridge.enabledKey) private var menuOn = true
    @State private var on: [String: Bool] = Dictionary(uniqueKeysWithValues: FinderMenuBridge.items.map { ($0.0, FinderMenuBridge.itemOn($0.0)) })
    @State private var openIn = Set(FinderMenuBridge.openIn)
    @State private var openWith = FinderMenuBridge.openWith
    @State private var extensionOn: Bool?

    var body: some View {
        SettingsSection(String(localized: "Правый клик в Finder")) {
            FixToggleRow(accessibility: String(localized: "Правый клик в Finder"), isOn: $menuOn)
                .onChange(of: menuOn) { _, on in on ? bridge.start() : bridge.stop() }
            if menuOn {
                Row(extensionOn == true ? String(localized: "Расширение Finder включено") : String(localized: "Расширение Finder выключено")) {
                    StatusDot(extensionOn == true ? Palette.success : Palette.warning)
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        if extensionOn != true {
                            InfoButton(String(localized: "В Системных настройках открой «Расширения Finder» и включи My Mac Perfection."))
                        }
                        Button("Открыть настройки") {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences") { NSWorkspace.shared.open(u) }
                        }
                        .buttonStyle(.secondary)
                    }
                }
                .onAppear { checkExtension(); bridge.pushConfig() }
                ForEach(FinderMenuBridge.items, id: \.0) { id, title, sub in
                    Row(title, subtitle: sub) { EmptyView() } trailing: {
                        Toggle("", isOn: Binding(get: { on[id] ?? true }, set: { v in
                            on[id] = v
                            UserDefaults.standard.set(v, forKey: FinderMenuBridge.itemKey(id))
                            bridge.pushConfig()
                        }))
                        .toggleStyle(TintedToggleStyle()).labelsHidden()
                    }
                }
                if on["newFile"] ?? true {
                    Row(String(localized: "Свои шаблоны"), subtitle: String(localized: "Файлы из папки появятся в «Новом файле»")) {
                        EmptyView()
                    } trailing: {
                        Button("Открыть папку") { NSWorkspace.shared.open(FinderMenuBridge.templatesFolder); bridge.pushConfig() }
                            .buttonStyle(.secondary)
                    }
                }
            }
        }
        if menuOn, on["openIn"] ?? true {
            SettingsSection(String(localized: "«Открыть в…»")) {
                ForEach(OpenHereApp.installed) { a in
                    Row(a.name) { EmptyView() } trailing: {
                        Toggle("", isOn: Binding(get: { openIn.contains(a.id) }, set: { v in
                            if v { openIn.insert(a.id) } else { openIn.remove(a.id) }
                            FinderMenuBridge.openIn = OpenHereApp.installed.map(\.id).filter(openIn.contains)
                            bridge.pushConfig()
                        }))
                        .toggleStyle(TintedToggleStyle()).labelsHidden()
                        .accessibilityLabel(a.name)
                    }
                }
            }
        }
        if menuOn, on["openWith"] ?? true {
            SettingsSection(String(localized: "«Открыть в приложении»")) {
                Row(String(localized: "Приложения в меню")) { EmptyView() } trailing: {
                    Button("Добавить…") { addApp() }.buttonStyle(.secondary)
                }
                ForEach(openWith, id: \.self) { id in
                    Row(EmojiSection.name(id)) { EmptyView() } trailing: {
                        Button { openWith.removeAll { $0 == id }; FinderMenuBridge.openWith = openWith; bridge.pushConfig() } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(Palette.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Убрать")
                    }
                }
            }
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "Добавить")
        guard panel.runModal() == .OK, let u = panel.url, let id = Bundle(url: u)?.bundleIdentifier, !openWith.contains(id) else { return }
        openWith.append(id)
        FinderMenuBridge.openWith = openWith
        bridge.pushConfig()
    }

    /// Включено ли расширение: pluginkit помечает включённые «+».
    private func checkExtension() {
        let id = (Bundle.main.bundleIdentifier ?? "") + ".FinderMenu"
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            p.arguments = ["-m", "-i", id]
            let pipe = Pipe()
            p.standardOutput = pipe
            try? p.run()
            p.waitUntilExit()
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let on = out.contains("+")
            await MainActor.run { extensionOn = on }
        }
    }
}
