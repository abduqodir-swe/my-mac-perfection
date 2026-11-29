import AppKit
import Core
import SwiftUI
import os

/// Сочетание для Finder: буква плюс модификаторы. Действует только когда Finder впереди.
enum FinderCombo: String, CaseIterable, Identifiable {
    case optCmd, ctrlOptCmd, shiftOptCmd
    var id: String { rawValue }

    var mods: CGEventFlags {
        switch self {
        case .optCmd: [.maskAlternate, .maskCommand]
        case .ctrlOptCmd: [.maskControl, .maskAlternate, .maskCommand]
        case .shiftOptCmd: [.maskShift, .maskAlternate, .maskCommand]
        }
    }

    func title(_ letter: String) -> String {
        switch self {
        case .optCmd: "⌥⌘\(letter)"
        case .ctrlOptCmd: "⌃⌥⌘\(letter)"
        case .shiftOptCmd: "⇧⌥⌘\(letter)"
        }
    }
}

/// Шаблон нового файла.
nonisolated enum NewFileType: String, CaseIterable, Identifiable {
    case txt, md, rtf, json, html, zsh, py, swift, csv, blank
    var id: String { rawValue }

    var title: String {
        switch self {
        case .txt: String(localized: "Текст")
        case .md: "Markdown"
        case .rtf: String(localized: "Форматированный текст (RTF)")
        case .json: "JSON"
        case .html: "HTML"
        case .zsh: String(localized: "Скрипт zsh")
        case .py: "Python"
        case .swift: "Swift"
        case .csv: String(localized: "Таблица CSV")
        case .blank: String(localized: "Пустой файл без расширения")
        }
    }

    var symbol: String {
        switch self {
        case .txt: "doc.plaintext"
        case .md: "text.document"
        case .rtf: "doc.richtext"
        case .json: "curlybraces"
        case .html: "chevron.left.forwardslash.chevron.right"
        case .zsh: "terminal"
        case .py, .swift: "chevron.left.forwardslash.chevron.right"
        case .csv: "tablecells"
        case .blank: "doc"
        }
    }

    var ext: String? { self == .blank ? nil : rawValue }

    var content: String {
        switch self {
        case .rtf: "{\\rtf1\\ansi\\ansicpg1251\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs26 \\par}"
        case .json: "{\n}\n"
        case .html: "<!doctype html>\n<html lang=\"ru\">\n<head>\n  <meta charset=\"utf-8\">\n  <title></title>\n</head>\n<body>\n</body>\n</html>\n"
        case .zsh: "#!/bin/zsh\n"
        case .py: "#!/usr/bin/env python3\n"
        default: ""
        }
    }
}

/// Куда открыть «здесь»: терминалы и редакторы, что стоят на этом Mac.
struct OpenHereApp: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL

    static let known = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
                        "net.kovidgoyal.kitty", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
                        "com.sublimetext.4", "com.panic.Nova", "com.apple.dt.Xcode", "com.jetbrains.intellij"]

    static var installed: [OpenHereApp] {
        known.compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return OpenHereApp(id: id, name: name, url: url)
        }
    }
}

/// Новые фиксы Finder: новый файл в папке, «открыть здесь», Delete — в корзину.
final class FinderExtras {
    private var defaults = ModuleDefaults(moduleID: "macfixes")
    private var log = Log.logger("macfixes")
    private var swallowUp: Int64?
    private var remapDeleteUp = false

    func configure(defaults: ModuleDefaults, log: Logger) {
        self.defaults = defaults
        self.log = log
    }

    func reset() { swallowUp = nil; remapDeleteUp = false }

    // MARK: Настройки

    static let deleteKey = ModuleDefaults(moduleID: "macfixes").key("finder.deleteTrash")
    static let newFileKey = ModuleDefaults(moduleID: "macfixes").key("finder.newFile")
    static let newFileComboKey = ModuleDefaults(moduleID: "macfixes").key("finder.newFileCombo")
    static let openHereKey = ModuleDefaults(moduleID: "macfixes").key("finder.openHere")
    static let openHereComboKey = ModuleDefaults(moduleID: "macfixes").key("finder.openHereCombo")
    static let openAppKey = ModuleDefaults(moduleID: "macfixes").key("finder.openApp")

    private var deleteEnabled: Bool { defaults.value("finder.deleteTrash") as? Bool ?? true }
    private var newFileEnabled: Bool { defaults.value("finder.newFile") as? Bool ?? true }
    private var openHereEnabled: Bool { defaults.value("finder.openHere") as? Bool ?? true }
    static var newFileCombo: FinderCombo { FinderCombo(rawValue: UserDefaults.standard.string(forKey: newFileComboKey) ?? "") ?? .optCmd }
    static var openHereCombo: FinderCombo { FinderCombo(rawValue: UserDefaults.standard.string(forKey: openHereComboKey) ?? "") ?? .optCmd }
    /// Куда открывать: выбранное, иначе Терминал.
    static var openApp: String { UserDefaults.standard.string(forKey: openAppKey) ?? "com.apple.Terminal" }

    private enum Key { static let n: Int64 = 45, t: Int64 = 17, delete: Int64 = 51, forwardDelete: Int64 = 117 }

    // MARK: Перехват (Finder впереди — проверяет FinderFix)

    func handle(_ type: CGEventType, _ event: CGEvent, pid: pid_t?) -> InputDecision {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            if let s = swallowUp, s == code { swallowUp = nil; return .swallow }
            if remapDeleteUp, code == Key.delete || code == Key.forwardDelete {
                remapDeleteUp = false
                event.setIntegerValueField(.keyboardEventKeycode, value: Key.delete)
                event.flags = event.flags.union(.maskCommand)
            }
            return .pass
        }
        guard let pid else { return .pass }
        let mods = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // Delete без модификаторов по выделенным файлам → ⌘⌫: в корзину делает сам Finder, ⌘Z возвращает.
        if deleteEnabled, mods.isEmpty, code == Key.delete || code == Key.forwardDelete {
            let f = FinderFocus(pid: pid)
            guard !f.isText, f.selected > 0 else { return .pass }
            if repeatKey { return .swallow }
            event.setIntegerValueField(.keyboardEventKeycode, value: Key.delete)
            event.flags = event.flags.union(.maskCommand)
            remapDeleteUp = true
            log.info("Delete → ⌘⌫: в корзину")
            return .pass
        }
        if newFileEnabled, code == Key.n, mods == Self.newFileCombo.mods {
            if FinderFocus(pid: pid).isText { return .pass }
            swallowUp = code
            if !repeatKey { DispatchQueue.main.async { [weak self] in self?.newFileMenu(pid: pid) } }
            return .swallow
        }
        if openHereEnabled, code == Key.t, mods == Self.openHereCombo.mods {
            if FinderFocus(pid: pid).isText { return .pass }
            swallowUp = code
            if !repeatKey { DispatchQueue.main.async { [weak self] in self?.openHere(pid: pid) } }
            return .swallow
        }
        return .pass
    }

    // MARK: Новый файл

    /// Меню типов у курсора; выбрали — файл появляется в открытой папке и сразу переименовывается.
    func newFileMenu(pid: pid_t) {
        let folder = FinderFocus.frontFolder(pid: pid)
        let menu = NSMenu(title: String(localized: "Новый файл"))
        let header = NSMenuItem(title: String(localized: "Новый файл"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for t in NewFileType.allCases {
            let item = NSMenuItem(title: t.title + (t.ext.map { "  .\($0)" } ?? ""), action: #selector(MenuTarget.pick(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)
            item.representedObject = t.rawValue
            item.target = MenuTarget.shared
            menu.addItem(item)
        }
        MenuTarget.shared.onPick = { [weak self] raw in
            guard let t = NewFileType(rawValue: raw) else { return }
            self?.create(t, in: folder, pid: pid)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func create(_ type: NewFileType, in folder: URL?, pid: pid_t) {
        DispatchQueue.global(qos: .userInitiated).async { [log] in
            // Окна Finder нет — рабочий стол (или куда Finder вставил бы сейчас).
            guard let dir = folder ?? FinderScript.insertionFolder() else {
                log.error("Новый файл: не нашёл папку")
                return
            }
            let url = Self.uniqueURL(in: dir, type: type)
            do {
                try type.content.write(to: url, atomically: true, encoding: .utf8)
                if type == .zsh || type == .py {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                }
            } catch {
                log.error("Новый файл не создан: \(error.localizedDescription, privacy: .public)")
                DispatchQueue.main.async {
                    Toasts.shared.show(String(localized: "Не удалось создать файл"), symbol: "exclamationmark.triangle.fill", tint: Palette.danger)
                }
                return
            }
            log.info("Создан файл \(url.lastPathComponent, privacy: .public)")
            // Выделить в Finder и начать переименование: Return в Finder — «переименовать».
            let selected = FinderScript.select(url)
            DispatchQueue.main.async {
                Toasts.shared.show(String(localized: "Создан «\(url.lastPathComponent)»"), symbol: "doc.badge.plus", tint: ModuleColor.finder.color,
                                   wings: ToastWings(String(localized: "Новый файл"), url.pathExtension.isEmpty ? nil : "." + url.pathExtension))
                guard selected, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Self.pressReturn(pid: pid) }
            }
        }
    }

    nonisolated static func uniqueURL(in dir: URL, type: NewFileType) -> URL {
        let base = String(localized: "Без названия")
        func make(_ n: Int) -> URL {
            let name = n == 1 ? base : "\(base) \(n)"
            return dir.appendingPathComponent(type.ext.map { "\(name).\($0)" } ?? name)
        }
        var n = 1
        while FileManager.default.fileExists(atPath: make(n).path) { n += 1 }
        return make(n)
    }

    private static func pressReturn(pid: pid_t) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down)
            e?.flags = []
            e?.postToPid(pid)
        }
    }

    // MARK: Открыть здесь

    /// Терминал или редактор в текущей папке; выделена одна папка — в ней.
    func openHere(pid: pid_t) {
        let front = FinderFocus.frontFolder(pid: pid)
        let appID = Self.openApp
        DispatchQueue.global(qos: .userInitiated).async { [log] in
            let sel = FinderScript.selection()
            var dir = front
            if sel.count == 1, (try? sel[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
               !((try? sel[0].resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false) {
                dir = sel[0]
            }
            if dir == nil { dir = FinderScript.insertionFolder() }
            DispatchQueue.main.async {
                guard let dir, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID)
                        ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                NSWorkspace.shared.open([dir], withApplicationAt: app, configuration: cfg) { _, err in
                    if let err { log.error("Открыть здесь: \(err.localizedDescription, privacy: .public)") }
                }
                log.info("Открыть здесь: \(dir.path, privacy: .public) в \(appID, privacy: .public)")
            }
        }
    }
}

/// Цель пунктов меню (NSMenu зовёт селектор у объекта).
final class MenuTarget: NSObject {
    static let shared = MenuTarget()
    var onPick: ((String) -> Void)?
    @objc func pick(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String { onPick?(raw) }
    }
}

extension FinderScript {
    /// Выделенное в переднем окне Finder (пусто — ничего не выделено).
    nonisolated static func selection() -> [URL] {
        let src = """
        tell application "Finder"
            set out to ""
            repeat with i in (get selection)
                set out to out & POSIX path of (i as alias) & linefeed
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        guard let s = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue else { return [] }
        return s.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }

    /// Выделить файл в переднем окне Finder.
    nonisolated static func select(_ url: URL) -> Bool {
        let path = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = "tell application \"Finder\" to select (POSIX file \"\(path)\" as alias)"
        var err: NSDictionary?
        _ = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil
    }
}

/// Настройки новых фиксов Finder.
struct FinderExtrasSection: View {
    @AppStorage(FinderExtras.deleteKey) private var delete = true
    @AppStorage(FinderExtras.newFileKey) private var newFile = true
    @AppStorage(FinderExtras.newFileComboKey) private var newCombo = FinderCombo.optCmd.rawValue
    @AppStorage(FinderExtras.openHereKey) private var openHere = true
    @AppStorage(FinderExtras.openHereComboKey) private var openCombo = FinderCombo.optCmd.rawValue
    @AppStorage(FinderExtras.openAppKey) private var openApp = "com.apple.Terminal"
    @State private var apps = OpenHereApp.installed

    var body: some View {
        let tint = ModuleColor.finder.color
        Card {
            Row(String(localized: "Delete — в корзину"), subtitle: String(localized: "Одна клавиша Delete убирает выделенные файлы в корзину, как ⌘⌫. Вернуть — ⌘Z")) {
                EmptyView()
            } trailing: {
                Toggle("", isOn: $delete).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
            }
            Row(String(localized: "Новый файл в папке"), subtitle: String(localized: "Меню типов у курсора: текст, Markdown, RTF, JSON, HTML, скрипт… Файл сразу переименовывается")) {
                EmptyView()
            } trailing: {
                HStack(spacing: Spacing.s) {
                    Picker("", selection: $newCombo) {
                        ForEach(FinderCombo.allCases) { Text($0.title("N")).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize().disabled(!newFile)
                    Toggle("", isOn: $newFile).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                }
            }
            Row(String(localized: "Открыть здесь"), subtitle: String(localized: "Терминал или редактор в открытой папке Finder; выделена одна папка — в ней")) {
                EmptyView()
            } trailing: {
                HStack(spacing: Spacing.s) {
                    Picker("", selection: $openApp) {
                        ForEach(apps) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize().disabled(!openHere)
                    Picker("", selection: $openCombo) {
                        ForEach(FinderCombo.allCases) { Text($0.title("T")).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize().disabled(!openHere)
                    Toggle("", isOn: $openHere).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                }
            }
        }
    }
}
