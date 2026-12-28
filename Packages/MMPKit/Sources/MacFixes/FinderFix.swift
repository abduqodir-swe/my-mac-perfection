import AppKit
import ApplicationServices
import Core
import SwiftUI
import os

/// Раздел Mac Fixes «Finder»: ⌘X для файлов и переименование по F2.
/// ⌘X в Finder превращается в ⌘C, следующий ⌘V — в ⌘⌥V: файлы перемещает сам Finder,
/// с родной отменой. В текстовом поле (переименование, поиск, «Переход к папке») клавиши не трогаем.
/// Проверено в фазе 0 (probes/KeyProbe).
final class FinderFix {
    nonisolated deinit {}
    let state = CutState()
    private var defaults = ModuleDefaults(moduleID: "macfixes")
    private var log = Log.logger("macfixes")

    // Состояние перехвата. Меняется только на главном потоке (перехватчик живёт на главном run loop).
    private var cutChangeCount = -1     // changeCount буфера после «копирования» Finder'ом
    private var cutID = 0               // номер вырезания: старые отложенные проверки не трогают новое
    private var cutURLs: [URL] = []     // что вырезано; переживает смену буфера
    private var cutItems: [NSPasteboardItem] = []  // буфер Finder целиком, со служебными типами
    private var remapXUp = false, remapVUp = false, swallowVUp = false, remapF2Up = false
    /// Физические коды последних ⌘X и ⌘V и код ⌘C, в который превратили ⌘X: отпускания приходят с теми же кодами.
    private var xKey: Int64 = -1, vKey: Int64 = -1, cKey: Int64 = -1
    private var restoring = false       // в буфере временно лежат подложенные файлы
    private var xHeld = false           // ⌘X ещё зажата — удержание секунду отменяет вырезание
    private var holdWork: DispatchWorkItem?
    static let holdToCancel: Double = 1.0

    func configure(defaults: ModuleDefaults, log: Logger) {
        self.defaults = defaults
        self.log = log
    }

    /// Раздел выключили или модуль остановлен.
    func reset() {
        endCut()
        holdWork?.cancel(); holdWork = nil; xHeld = false
        remapXUp = false; remapVUp = false; swallowVUp = false; remapF2Up = false
        xKey = -1; vKey = -1; cKey = -1
    }

    // MARK: Настройки

    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("finder.enabled")
    static let tagKey = ModuleDefaults(moduleID: "macfixes").key("finder.tagCutFiles")
    static let f2Key = ModuleDefaults(moduleID: "macfixes").key("finder.f2Rename")
    var isEnabled: Bool { defaults.value("finder.enabled") as? Bool ?? true }
    private var tagEnabled: Bool { defaults.value("finder.tagCutFiles") as? Bool ?? true }
    private var f2Enabled: Bool { defaults.value("finder.f2Rename") as? Bool ?? true }
    static let copyToastKey = ModuleDefaults(moduleID: "macfixes").key("finder.copyToast")
    static let imagePasteKey = ModuleDefaults(moduleID: "macfixes").key("finder.imagePaste")
    private var imagePasteEnabled: Bool { defaults.value("finder.imagePaste") as? Bool ?? true }
    private var copyToastEnabled: Bool { defaults.value("finder.copyToast") as? Bool ?? true }

    // MARK: Перехват

    /// X, C и V узнаём по букве в текущей раскладке (CommandKey), F2 и Return — по месту.
    private enum Key { static let f2: Int64 = 120, ret: Int64 = 36 }
    private static let finderID = "com.apple.finder"
    private static let fileOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags

        // Отпускания подменяем так же, как нажатия.
        if type == .keyUp {
            if code == xKey { xHeld = false; holdWork?.cancel(); holdWork = nil }
            if code == xKey && remapXUp { remapXUp = false; event.setIntegerValueField(.keyboardEventKeycode, value: cKey) }
            if code == vKey && swallowVUp { swallowVUp = false; return .swallow }
            if code == vKey && remapVUp { remapVUp = false; event.flags = flags.union(.maskAlternate) }
            if code == Key.f2 && remapF2Up {
                remapF2Up = false
                event.setIntegerValueField(.keyboardEventKeycode, value: Key.ret)
                event.flags = flags.subtracting(.maskSecondaryFn)
            }
            return .pass
        }

        // Вне Finder ничего не трогаем и вырезание не сбрасываем: файл ждёт вставки.
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == Self.finderID else { return .pass }
        let mods = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])

        if code == Key.f2, mods.isEmpty, f2Enabled {
            return renameOnF2(event, pid: app.processIdentifier)
        }
        guard mods == [.maskCommand], let letter = CommandKey.letter(code), "xvc".contains(letter) else { return .pass }
        let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        switch letter {
        case "x":
            xKey = code
            // Автоповтор при удержании: Finder уже скопировал, повторы глушим, ждём таймер отмены.
            if repeatKey && xHeld { return .swallow }
            let f = FinderFocus(pid: app.processIdentifier)
            if f.isText { return .pass }
            if f.selected == 0 {
                // Ничего не выделено: ⌘X нечего вырезать, но удержание всё равно отменяет текущее вырезание.
                if state.pending, !repeatKey { startHold() }
                return .pass
            }
            // ⌘X → ⌘C: клавиша C этой раскладки (на Двораке она не там, где на QWERTY).
            guard let c = CommandKey.code(for: "c") else { return .pass }
            event.setIntegerValueField(.keyboardEventKeycode, value: c)
            cKey = c
            remapXUp = true
            if !repeatKey {
                beginCut()
                startHold()
            }
        case "v":
            vKey = code
            return paste(event, flags: flags, pid: app.processIdentifier)
        case "c":
            // ⌘C просто копирует и вырезание не трогает (решение автора). Если потом ⌘V,
            // вставятся скопированные файлы, а вырезание отменится — последнее действие главнее.
            guard copyToastEnabled, !repeatKey else { return .pass }
            let f = FinderFocus(pid: app.processIdentifier)
            guard !f.isText, f.selected != 0 else { return .pass }
            confirmCopy()
        default: break
        }
        return .pass
    }

    /// F2 в Finder с выделенными файлами → Return (Finder начинает переименование).
    private func renameOnF2(_ event: CGEvent, pid: pid_t) -> InputDecision {
        let f = FinderFocus(pid: pid)
        guard !f.isText, f.selected != 0 else { return .pass }
        event.setIntegerValueField(.keyboardEventKeycode, value: Key.ret)
        event.flags = event.flags.subtracting(.maskSecondaryFn)
        remapF2Up = true
        log.info("F2 → Return: переименование")
        return .pass
    }

    /// Удержание ⌘X дольше секунды отменяет вырезание.
    private func startHold() {
        xHeld = true
        holdWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.xHeld else { return }
            self.holdWork = nil
            Haptics.tap()
            self.endCut(cancelled: "удержание ⌘X")
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdToCancel, execute: work)
    }

    /// После ⌘C дождаться, пока Finder скопирует, и показать тост с числом файлов.
    private func confirmCopy() {
        let before = NSPasteboard.general.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            let pb = NSPasteboard.general
            guard let self, pb.changeCount != before,
                  let urls = pb.readObjects(forClasses: [NSURL.self], options: Self.fileOnly) as? [URL], !urls.isEmpty else { return }
            let n = urls.count
            let count = String(localized: "\(n) объектов", comment: "plural")
            self.log.info("Скопировано объектов: \(n)")
            Toasts.shared.show(String(localized: "Скопировано \(n) объектов", comment: "plural"), symbol: "doc.on.doc", tint: ModuleColor.finder.color,
                               wings: ToastWings(String(localized: "Скопировано"), count))
        }
    }

    private func beginCut() {
        endCut()
        state.pending = true
        cutChangeCount = -1
        cutID += 1
        let myID = cutID
        let before = NSPasteboard.general.changeCount
        // Побочная работа после решения: дождаться, пока Finder скопирует, и запомнить файлы.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, myID == self.cutID, self.state.pending else { return }
            let pb = NSPasteboard.general
            guard pb.changeCount != before else {
                self.endCut(cancelled: "Finder ничего не скопировал")
                return
            }
            self.cutChangeCount = pb.changeCount
            self.cutURLs = (pb.readObjects(forClasses: [NSURL.self], options: Self.fileOnly) as? [URL]) ?? []
            // ⌘⌥V перемещает только «родную» копию Finder: голой ссылки на файл ему мало (фаза 0, 13:28).
            self.cutItems = Self.snapshot(pb)
            self.state.count = self.cutURLs.count
            if self.tagEnabled { CutTag.mark(self.cutURLs); CutTag.remember(self.cutURLs) }
            let n = self.cutURLs.count
            self.log.info("Вырезано объектов: \(n)")
            let count = String(localized: "\(n) объектов", comment: "plural")
            Toasts.shared.show(String(localized: "Вырезано \(n) объектов", comment: "plural"), symbol: "scissors", tint: ModuleColor.finder.color,
                               wings: ToastWings(String(localized: "Вырезано"), count))
        }
    }

    private func paste(_ event: CGEvent, flags: CGEventFlags, pid: pid_t) -> InputDecision {
        // Пока в буфере подложенные файлы, повторный ⌘V скопировал бы их ещё раз — глушим.
        if restoring {
            swallowVUp = true
            return .swallow
        }
        if !state.pending, imagePasteEnabled, !FinderFocus(pid: pid).isText, ClipboardImage.hasImage(NSPasteboard.general) {
            // В буфере картинка, а не файлы: сохраняем её PNG-файлом в открытую папку.
            let folder = FinderFocus.frontFolder(pid: pid)
            swallowVUp = true
            // В перехватчике только дешёвая проверка типов. Данные картинки (источник может рендерить её по запросу),
            // PNG-кодирование и вопрос к Finder идут в фоне: при первом запуске macOS спрашивает разрешение,
            // и ожидание не должно держать главный поток с перехватчиком.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let png = ClipboardImage.png(from: NSPasteboard.general)
                let dir = png == nil ? nil : (folder ?? FinderScript.insertionFolder())
                DispatchQueue.main.async {
                    guard let png else {
                        self?.log.error("Картинка из буфера не прочитана")
                        Toasts.shared.show(String(localized: "Не удалось прочитать картинку из буфера"), symbol: "xmark.octagon.fill", tint: Palette.danger)
                        return
                    }
                    self?.saveImage(png, to: dir)
                }
            }
            return .swallow
        }
        guard state.pending else { return .pass }
        if FinderFocus(pid: pid).isText { return .pass }   // вставка в текстовое поле, вырезание ждёт дальше

        let pb = NSPasteboard.general
        let cc = pb.changeCount
        if cutChangeCount != -1 && cc != cutChangeCount {
            // В буфере уже другие файлы — пользователь скопировал новые, вставляем их.
            if pb.canReadObject(forClasses: [NSURL.self], options: Self.fileOnly) {
                endCut(cancelled: "в буфере другие файлы")
                return .pass
            }
            let alive = cutURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !alive.isEmpty else {
                endCut(cancelled: "вырезанных файлов нет на месте")
                return .pass
            }
            // В буфере текст или картинка: синхронно подкладываем вырезанные файлы, Finder перемещает их,
            // через 0,6 с возвращаем буфер. Своих нажатий не отправляем — к настоящему ⌘V добавляем Option.
            let saved = Self.snapshot(pb)
            pb.clearContents()
            let original = alive.count == cutURLs.count && !cutItems.isEmpty
            if original {
                pb.writeObjects(Self.copies(cutItems))
            } else {
                pb.writeObjects(alive as [NSURL])
            }
            log.info("⌘V: буфер сменился — вернул \(original ? "копию Finder целиком" : "только ссылки на файлы"), объектов: \(alive.count)")
            endCut()
            remapVUp = true
            restoring = true
            event.flags = flags.union(.maskAlternate)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                pb.clearContents()
                pb.writeObjects(saved)
                self?.restoring = false
            }
            return .pass
        }
        event.flags = flags.union(.maskAlternate)
        remapVUp = true
        log.info("⌘V → ⌘⌥V: перемещение, объектов: \(self.cutURLs.count)")
        endCut()
        return .pass
    }

    /// Записать картинку в папку (или на рабочий стол) с именем как у снимков macOS.
    private func saveImage(_ png: Data, to folder: URL?) {
        // AX путь не отдаёт (macOS 27.3), папку спросили у Finder; не ответил — рабочий стол.
        let dir = folder ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let df = DateFormatter()
        let now = Date()
        df.dateFormat = "yyyy-MM-dd"
        let day = df.string(from: now)
        df.dateFormat = "HH.mm.ss"
        let time = df.string(from: now)
        let base = String(localized: "Картинка \(day) в \(time)")
        var url = dir.appendingPathComponent(base + ".png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).png"); n += 1
        }
        do {
            try png.write(to: url, options: .withoutOverwriting)
            log.info("Картинка из буфера сохранена: \(url.path, privacy: .public)")
            Toasts.shared.show(String(localized: "Картинка сохранена в «\(dir.lastPathComponent)»"), symbol: "photo", tint: ModuleColor.finder.color)
        } catch {
            log.error("Картинка не сохранена: \(error.localizedDescription, privacy: .public)")
            Toasts.shared.show(String(localized: "Нет доступа к папке"), symbol: "xmark.octagon.fill", tint: Palette.danger)
        }
    }

    /// Вырезание закончилось (вставили, отменили, выключили) — снимаем метку.
    /// Метку снимаем сразу: при выходе отложенная работа уже не выполнится, а при вставке Finder
    /// переместит файлы, и по старым путям метку будет не найти.
    /// С `cancelled` это отмена: тост, как при вырезании.
    func endCut(cancelled reason: String? = nil) {
        if let reason, state.pending {
            log.info("Вырезание отменено: \(reason, privacy: .public)")
            Toasts.shared.show(String(localized: "Вырезание отменено"), symbol: "scissors", tint: ModuleColor.finder.color)
        }
        state.pending = false
        state.count = 0
        cutItems = []
        if !cutURLs.isEmpty {
            CutTag.unmark(cutURLs)
            CutTag.forget(cutURLs)
            cutURLs = []
        }
    }

    /// Элемент буфера можно положить только один раз — для повторной записи нужны копии.
    private static func copies(_ items: [NSPasteboardItem]) -> [NSPasteboardItem] {
        items.map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
    }

    private static func snapshot(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
    }
}

/// Что сейчас вырезано — для интерфейса.
@Observable final class CutState {
    nonisolated deinit {}
    var pending = false
    var count = 0
}

// MARK: - Фокус Finder через Accessibility

struct FinderFocus {
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    var role = "none", subrole = "-"
    var rangeSettable = false
    /// Сколько выделено: AXSelectedChildren (значки) или AXSelectedRows (список); -1 — атрибута нет.
    var selected = -1

    var isText: Bool { Self.textRoles.contains(role) || subrole == "AXSearchField" || rangeSettable }

    init(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &v) == .success,
              let raw = v, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return }
        let el = raw as! AXUIElement
        // Таймаут на приложении сфокусированный элемент не наследует — ставим и на нём.
        AXUIElementSetMessagingTimeout(el, 0.08)
        role = Self.string(el, kAXRoleAttribute)
        subrole = Self.string(el, kAXSubroleAttribute)
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(el, kAXSelectedTextRangeAttribute as CFString, &settable) == .success {
            rangeSettable = settable.boolValue
        }
        for attr in [kAXSelectedChildrenAttribute, kAXSelectedRowsAttribute] {
            var sel: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, attr as CFString, &sel) == .success, let arr = sel as? [AnyObject] {
                selected = arr.count
                break
            }
        }
    }

    /// Папка переднего окна Finder (атрибут AXDocument окна). nil — окна нет, в фокусе рабочий стол.
    static func frontFolder(pid: pid_t) -> URL? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success,
              let win = w, CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
        let window = win as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.1)
        // У окон Finder AXDocument пуст (macOS 27.3), путь есть у иконки в заголовке: AXProxy → AXURL.
        var doc: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &doc) == .success,
           let s = doc as? String, let url = URL(string: s), url.isFileURL { return url }
        var proxy: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXProxy" as CFString, &proxy) == .success,
              let p = proxy, CFGetTypeID(p) == AXUIElementGetTypeID() else { return nil }
        var u: CFTypeRef?
        AXUIElementSetMessagingTimeout(p as! AXUIElement, 0.1)
        guard AXUIElementCopyAttributeValue(p as! AXUIElement, kAXURLAttribute as CFString, &u) == .success else { return nil }
        if let url = u as? URL, url.isFileURL { return url }
        if let s = u as? String, let url = URL(string: s), url.isFileURL { return url }
        return nil
    }

    private static func string(_ el: AXUIElement, _ attr: String) -> String {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return "-" }
        return (v as? String) ?? "-"
    }
}

// MARK: - Finder через AppleScript (нужно разрешение «Автоматизация → Finder», macOS спросит один раз)

nonisolated enum FinderScript {
    private static let log = Log.logger("macfixes")
    private static let lock = NSLock()

    /// Вызывать не с главного потока: при первом обращении macOS показывает вопрос о разрешении и ждёт.
    static func insertionFolder() -> URL? {
        lock.lock(); defer { lock.unlock() }
        let src = "tell application \"Finder\" to get POSIX path of (insertion location as alias)"
        var err: NSDictionary?
        guard let out = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue else {
            log.error("Finder не ответил на insertion location: \(String(describing: err?["NSAppleScriptErrorMessage"]), privacy: .public)")
            return nil
        }
        return URL(fileURLWithPath: out, isDirectory: true)
    }
}

// MARK: - Картинка в буфере

nonisolated enum ClipboardImage {
    private static var fileOnly: [NSPasteboard.ReadingOptionKey: Any] { [.urlReadingFileURLsOnly: true] }

    /// Дешёвая проверка по типам, без чтения данных: в буфере картинка, а не файлы. Годится для перехватчика.
    static func hasImage(_ pb: NSPasteboard) -> Bool {
        if pb.canReadObject(forClasses: [NSURL.self], options: fileOnly) { return false }
        let types = pb.types ?? []
        return types.contains(.png) || types.contains(.tiff)
    }

    /// PNG картинки (читает и кодирует — только вне перехватчика) из буфера, если там картинка, а не файлы.
    static func png(from pb: NSPasteboard) -> Data? {
        if pb.canReadObject(forClasses: [NSURL.self], options: fileOnly) { return nil }
        if let png = pb.data(forType: .png) { return png }
        guard let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - Метка «Вырезано»: серый тег Finder (xattr _kMDItemUserTags, «имя\nцвет», 1 = серый)

/// mark/unmark — только xattr, их можно звать из фоновой очереди; список помеченных — на главном потоке.
nonisolated enum CutTag {
    /// Имя тега — на языке интерфейса. Снимаем тег под любым из имён: язык могли сменить, пока файлы ждали вставки.
    static let name = String(localized: "Вырезано")
    private static let names = Set([name, "Вырезано", "Cut"])
    private static let xattrName = "com.apple.metadata:_kMDItemUserTags"
    /// Пути с нашей меткой, пока она не снята: приложение могли закрыть аварийно — снимем при следующем запуске.
    /// Не в `module.` и с `internal.` — в экспорт настроек не попадает.
    private static let pendingKey = "internal.macfixes.cutTagged"

    @MainActor static func remember(_ urls: [URL]) {
        let d = UserDefaults.standard
        var list = d.stringArray(forKey: pendingKey) ?? []
        for u in urls where !list.contains(u.path) { list.append(u.path) }
        d.set(list, forKey: pendingKey)
    }

    @MainActor static func forget(_ urls: [URL]) {
        let d = UserDefaults.standard
        guard var list = d.stringArray(forKey: pendingKey) else { return }
        let gone = Set(urls.map(\.path))
        list.removeAll { gone.contains($0) }
        if list.isEmpty { d.removeObject(forKey: pendingKey) } else { d.set(list, forKey: pendingKey) }
    }

    /// При запуске: снять метку, оставшуюся с прошлого раза.
    @MainActor static func cleanLeftovers() {
        let d = UserDefaults.standard
        guard let list = d.stringArray(forKey: pendingKey), !list.isEmpty else { return }
        d.removeObject(forKey: pendingKey)
        let urls = list.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        DispatchQueue.global(qos: .utility).async { unmark(urls) }
    }

    static func mark(_ urls: [URL]) {
        for u in urls {
            let tags = read(u)
            if !tags.contains(where: isCut) { write(u, tags + ["\(name)\n1"]) }
        }
    }

    static func unmark(_ urls: [URL]) {
        for u in urls {
            let tags = read(u)
            if tags.contains(where: isCut) { write(u, tags.filter { !isCut($0) }) }
        }
    }

    private static func isCut(_ t: String) -> Bool { names.contains(t) || names.contains { t.hasPrefix($0 + "\n") } }

    private static func read(_ url: URL) -> [String] {
        url.withUnsafeFileSystemRepresentation { path -> [String] in
            guard let path else { return [] }
            let size = getxattr(path, xattrName, nil, 0, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return [] }
            var data = Data(count: size)
            let got = data.withUnsafeMutableBytes { getxattr(path, xattrName, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
            guard got == size else { return [] }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String] ?? []
        }
    }

    private static func write(_ url: URL, _ tags: [String]) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            if tags.isEmpty { removexattr(path, xattrName, XATTR_NOFOLLOW); return }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0) else { return }
            _ = data.withUnsafeBytes { setxattr(path, xattrName, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        }
    }
}

// MARK: - Настройки

struct FinderSection: View {
    let fix: FinderFix
    @AppStorage(FinderFix.tagKey) private var tag = true
    @AppStorage(FinderFix.f2Key) private var f2 = true
    @AppStorage(FinderFix.copyToastKey) private var copyToast = true
    @AppStorage(FinderFix.imagePasteKey) private var imagePaste = true

    var body: some View {
        if fix.state.pending {
            Row(String(localized: "Сейчас вырезано")) {
                EmptyView()
            } trailing: {
                HStack(spacing: Spacing.s) {
                    Text(String(localized: "\(fix.state.count) объектов", comment: "plural")).foregroundStyle(.secondary)
                    Button(String(localized: "finder.cut.cancel", defaultValue: "Отменить")) { fix.endCut(cancelled: "кнопка в настройках") }.buttonStyle(.secondary)
                }
            }
        }
        Row(String(localized: "Помечать вырезанные файлы"), subtitle: String(localized: "Серый тег «Вырезано»")) {
            EmptyView()
        } trailing: {
            HStack(spacing: Spacing.s) {
                InfoButton(String(localized: "⌘X вырезает файлы, ⌘V перемещает их. Удержи ⌘X секунду, и вырезание отменится."))
                Toggle("", isOn: $tag).toggleStyle(TintedToggleStyle()).labelsHidden()
            }
        }
        Row(String(localized: "Сообщать о копировании"), subtitle: String(localized: "После ⌘C по файлам")) {
            EmptyView()
        } trailing: {
            Toggle("", isOn: $copyToast).toggleStyle(TintedToggleStyle()).labelsHidden()
        }
        Row(String(localized: "Вставлять картинку как файл"), subtitle: String(localized: "⌘V сохраняет картинку из буфера в PNG")) {
            EmptyView()
        } trailing: {
            Toggle("", isOn: $imagePaste).toggleStyle(TintedToggleStyle()).labelsHidden()
        }
        Row(String(localized: "Переименование по F2"), subtitle: String(localized: "На MacBook: fn+F2")) {
            EmptyView()
        } trailing: {
            Toggle("", isOn: $f2).toggleStyle(TintedToggleStyle()).labelsHidden()
        }
    }
}
