import AppKit
import Carbon
import Core
import KeyboardShortcuts
import os

extension KeyboardShortcuts.Name {
    /// Исправить раскладку своим сочетанием (по умолчанию не задано: вызывают двойным ⇧).
    static let fixLayout = Self("macfixes.fixLayout")
}

/// Раскладка клавиатуры системы: из неё узнаём, какой символ даёт клавиша, и наоборот.
struct KeyLayout {
    let source: TISInputSource
    let id: String
    let name: String
    private let data: Data

    init?(_ src: TISInputSource) {
        guard let idPtr = TISGetInputSourceProperty(src, kTISPropertyInputSourceID),
              let dataPtr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        source = src
        id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
        data = Unmanaged<CFData>.fromOpaque(dataPtr).takeUnretainedValue() as Data
        let namePtr = TISGetInputSourceProperty(src, kTISPropertyLocalizedName)
        name = namePtr.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? id
    }

    /// Символ клавиши в этой раскладке (без мёртвых клавиш).
    /// `caps` — Caps Lock: раскладка сама решает, что он меняет (буквы), цифры и знаки остаются как есть.
    func character(_ code: UInt16, shift: Bool, caps: Bool = false) -> String? {
        var m = 0
        if shift { m |= shiftKey }
        if caps { m |= alphaLock }
        return character(code, modifiers: UInt32(m >> 8) & 0xFF)
    }

    /// Символ клавиши с модификаторами Carbon (сдвинутыми на 8, как ждёт UCKeyTranslate).
    func character(_ code: UInt16, modifiers mods: UInt32) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var len = 0
            let st = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), mods, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &len, &chars)
            guard st == noErr, len > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: len)
        }
    }

    /// Символ → клавиша и ⇧ в этой раскладке.
    var reverse: [Character: (UInt16, Bool)] {
        var map: [Character: (UInt16, Bool)] = [:]
        for code in UInt16(0)..<UInt16(51) {
            for shift in [false, true] {
                if let s = character(code, shift: shift), s.count == 1, let c = s.first, map[c] == nil { map[c] = (code, shift) }
            }
        }
        return map
    }

    /// Буквы этой раскладки — кириллица (иначе латиница или другое письмо).
    var isCyrillic: Bool { (character(0, shift: false) ?? "").unicodeScalars.first.map { (0x0400...0x04FF).contains($0.value) } ?? false }

    /// Раскладки, включённые в системе (только сами раскладки, без методов ввода вроде китайского).
    static var enabled: [KeyLayout] {
        let props = [kTISPropertyInputSourceCategory as CFString: kTISCategoryKeyboardInputSource as CFString,
                     kTISPropertyInputSourceIsSelectCapable as CFString: true as CFBoolean] as CFDictionary
        guard let list = TISCreateInputSourceList(props, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap { src in
            guard let t = TISGetInputSourceProperty(src, kTISPropertyInputSourceType),
                  (Unmanaged<CFString>.fromOpaque(t).takeUnretainedValue() as String) == (kTISTypeKeyboardLayout as String) else { return nil }
            return KeyLayout(src)
        }
    }

    static var current: KeyLayout? {
        TISCopyCurrentKeyboardLayoutInputSource().map { KeyLayout($0.takeRetainedValue()) } ?? nil
    }

    func select() { TISSelectInputSource(source) }
}

/// Какую букву даёт клавиша в сочетании с ⌘ в текущей раскладке: на AZERTY ⌘Q — другая физическая клавиша,
/// а в кириллице ⌘ берёт латинскую букву. Если раскладка с ⌘ даёт не латиницу — букву берём из латинской
/// раскладки, как это делают меню приложений.
enum CommandKey {
    private static var cachedID = ""
    private static var letters: [UInt16: Character] = [:]
    /// Если раскладку прочитать не удалось — привычные места на ANSI-клавиатуре.
    private static let ansi: [UInt16: Character] = [12: "q", 13: "w", 7: "x", 8: "c", 9: "v"]

    /// Строчная латинская буква клавиши с ⌘; nil — не буква.
    static func letter(_ code: Int64) -> Character? {
        guard (0..<128).contains(code) else { return nil }
        refresh()
        return letters[UInt16(code)]
    }

    /// Код клавиши, которая с ⌘ даёт эту букву в текущей раскладке.
    static func code(for letter: Character) -> Int64? {
        refresh()
        return letters.filter { $0.value == letter }.keys.min().map(Int64.init)
    }

    private static func refresh() {
        let cur = KeyLayout.current
        let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().flatMap { KeyLayout($0.takeRetainedValue()) }
        let id = (cur?.id ?? "-") + "|" + (latin?.id ?? "-")
        guard id != cachedID else { return }
        cachedID = id
        let cmd = UInt32(cmdKey >> 8) & 0xFF
        func latinLetter(_ s: String?) -> Character? {
            guard let s, s.count == 1, let c = s.lowercased().first, c.isASCII, c.isLetter else { return nil }
            return c
        }
        var map: [UInt16: Character] = [:]
        for code in UInt16(0)..<128 {
            let own = cur?.character(code, modifiers: cmd)
            if let c = latinLetter(own) {
                map[code] = c
            } else if let own, own.unicodeScalars.contains(where: { !$0.isASCII }), let c = latinLetter(latin?.character(code, modifiers: cmd)) {
                map[code] = c
            }
        }
        letters = map.isEmpty ? ansi : map
    }
}

/// Счёт быстрых нажатий ⇧ подряд.
struct ShiftTaps {
    private var count = 0
    private var last: Date?
    static let gap: TimeInterval = 0.4

    /// Ещё одно нажатие; сколько их теперь подряд.
    mutating func tap(at now: Date) -> Int {
        count = last.map { now.timeIntervalSince($0) < Self.gap } ?? false ? count + 1 : 1
        last = now
        return count
    }

    mutating func reset() {
        count = 0
        last = nil
    }
}

/// «Исправить раскладку»: набрал «ghbdtn» не в той раскладке — двойной ⇧ (или своё сочетание) стирает
/// последнее слово и печатает его в другой раскладке («привет»), раскладка переключается. Есть выделение —
/// исправляется выделенный текст. Повторный вызов возвращает как было. Третье нажатие ⇧ сразу следом
/// исправляет и остальную строку.
final class LayoutFix {
    nonisolated deinit {}
    enum Trigger: String, CaseIterable, Identifiable {
        case doubleShift, hotkey
        var id: String { rawValue }
        var title: String { self == .doubleShift ? String(localized: "Дважды ⇧") : String(localized: "Своё сочетание") }
    }

    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("layout.enabled")
    static let triggerKey = ModuleDefaults(moduleID: "macfixes").key("layout.trigger")
    static let tripleKey = ModuleDefaults(moduleID: "macfixes").key("layout.triple")
    /// Метка наших нажатий (стирание и печать) — перехват их не считает набором.
    static let tag: Int64 = 0x4D4D_4C46

    private var log = Log.logger("macfixes")
    /// Набранные клавиши текущего места: код, ⇧ и Caps Lock. Сброс — щелчок, смена приложения, стрелки, Return.
    private var typed: [(code: UInt16, shift: Bool, caps: Bool)] = []
    private var mouseMonitor: Any?
    private var appObserver: NSObjectProtocol?
    private var swallowUp: Int64?
    /// Двойной ⇧: время отпускания первого и «чистота» нажатия (между нажатием и отпусканием не было других клавиш).
    private var shiftDown = false
    private var shiftClean = false
    private var taps = ShiftTaps()
    /// Что сделало исправление слова — от этого зависит, что останется третьему нажатию.
    private enum Done { case nothing, selection, word(KeyLayout) }
    private var done = Done.nothing
    /// Слово ещё читается из поля (ввод заблокирован), а третье нажатие уже было.
    private var reading = false
    private var wantLine = false
    private var carbonFired: Date?

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    /// Тройной ⇧ исправляет всю строку: включён, пока не выключили.
    static var triple: Bool { UserDefaults.standard.object(forKey: tripleKey) as? Bool ?? true }
    static var trigger: Trigger { Trigger(rawValue: UserDefaults.standard.string(forKey: triggerKey) ?? "") ?? .doubleShift }

    func configure(log: Logger) { self.log = log }

    func start() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.typed = [] }
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.typed = []
                Self.wakeFrontmost()
            }
        }
    }

    func stop() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        mouseMonitor = nil
        if let o = appObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        appObserver = nil
        typed = []
    }

    private enum Key {
        static let ret: UInt16 = 36, tab: UInt16 = 48, space: UInt16 = 49, delete: UInt16 = 51, esc: UInt16 = 53
        static let enter: UInt16 = 76, fwdDelete: UInt16 = 117
        static let lshift: UInt16 = 56, rshift: UInt16 = 60
        static let arrows: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121]
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.tag { return .pass }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .flagsChanged:
            return shiftChanged(code, event.flags)
        case .keyUp:
            if let s = swallowUp, s == Int64(code) { swallowUp = nil; return .swallow }
            return .pass
        case .keyDown:
            break
        default:
            return .pass
        }
        shiftClean = false
        taps.reset()
        let flags = event.flags
        if Self.trigger == .hotkey, matchesHotkey(code, flags) {
            swallowUp = Int64(code)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                carbonFired = Date()
                DispatchQueue.main.async { [weak self] in self?.fix() }
            }
            return .swallow
        }
        // ⌥ стирает слово (⌥⌫) или печатает особый символ: сколько знаков изменилось, не знаем — начинаем заново.
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate) { typed = []; return .pass }
        let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        switch code {
        case Key.delete:
            if !typed.isEmpty { typed.removeLast() }
        case _ where repeatKey && Self.printable(event):
            // Удержание буквы: то ли повтор, то ли меню акцентов — сколько попало в текст, неизвестно.
            typed = []
        case Key.ret, Key.enter, Key.tab, Key.esc, Key.fwdDelete:
            typed = []
        case _ where Key.arrows.contains(code):
            typed = []
        default:
            if Self.printable(event) {
                typed.append((code, flags.contains(.maskShift), flags.contains(.maskAlphaShift)))
                if typed.count > 1000 { typed.removeFirst(typed.count - 1000) }
            }
        }
        return .pass
    }

    /// «Чистые» нажатия ⇧ (без других клавиш) подряд, не дольше 0,4 с между ними: два — слово, три — вся строка.
    /// Слово исправляем сразу на втором, не дожидаясь третьего.
    private func shiftChanged(_ code: UInt16, _ flags: CGEventFlags) -> InputDecision {
        let double = Self.trigger == .doubleShift, triple = Self.triple
        guard double || triple, code == Key.lshift || code == Key.rshift else {
            shiftClean = false
            return .pass
        }
        let down = flags.contains(.maskShift)
        let others: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        if down {
            shiftDown = true
            shiftClean = flags.intersection(others).isEmpty
        } else if shiftDown {
            shiftDown = false
            guard shiftClean else { taps.reset(); return .pass }
            switch taps.tap(at: Date()) {
            case 2:
                // Без тройного счёт начинается заново: четыре нажатия — это два двойных.
                if !triple { taps.reset() }
                if double { DispatchQueue.main.async { [weak self] in self?.fix() } }
            case 3:
                taps.reset()
                DispatchQueue.main.async { [weak self] in self?.fixLine(wordDone: double) }
            default:
                break
            }
        }
        return .pass
    }

    private func matchesHotkey(_ code: UInt16, _ f: CGEventFlags) -> Bool {
        guard let s = KeyboardShortcuts.getShortcut(for: .fixLayout), Int(code) == s.carbonKeyCode else { return false }
        var mods: NSEvent.ModifierFlags = []
        if f.contains(.maskCommand) { mods.insert(.command) }
        if f.contains(.maskShift) { mods.insert(.shift) }
        if f.contains(.maskAlternate) { mods.insert(.option) }
        if f.contains(.maskControl) { mods.insert(.control) }
        return s.modifiers.intersection([.command, .shift, .option, .control]) == mods
    }

    /// Системный хоткей сработал, а перехватчик нажатие не поймал (например, нет доступа).
    func carbonHotkey() {
        if let t = carbonFired, Date().timeIntervalSince(t) < 0.5 { return }
        guard isEnabled, Self.trigger == .hotkey else { return }
        fix()
    }

    private static func printable(_ event: CGEvent) -> Bool {
        var len = 0
        var buf = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &buf)
        guard len > 0 else { return false }
        return String(utf16CodeUnits: buf, count: len).unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    // MARK: Исправление

    /// Другая раскладка: из включённых — первая с другим письмом (кириллица ↔ латиница), иначе просто следующая.
    private static func other(than cur: KeyLayout, in all: [KeyLayout]) -> KeyLayout? {
        all.first { $0.id != cur.id && $0.isCyrillic != cur.isCyrillic } ?? all.first { $0.id != cur.id }
    }

    func fix() {
        guard isEnabled else { return }
        done = .nothing
        let all = KeyLayout.enabled
        guard let cur = KeyLayout.current, all.count > 1 else {
            log.info("Раскладка: включена одна раскладка — переводить не во что")
            return
        }
        if SecureInput.isOn || Self.pretendSecure {
            // Нажатий не видно, а запомненные раньше — уже не последние: стёрли бы не то.
            typed = []
            reading = true
            wantLine = false
            fixBlind(all: all, current: cur)
            return
        }
        if let selected = Self.selectedText(), !selected.isEmpty {
            fixSelection(selected, all: all, current: cur)
            return
        }
        // Последнее слово: клавиши после последнего пробела (пробелы в конце — тоже стираем и печатаем заново).
        var end = typed.count
        while end > 0, typed[end - 1].code == Key.space { end -= 1 }
        var start = end
        while start > 0, typed[start - 1].code != Key.space { start -= 1 }
        guard start < end, let target = Self.other(than: cur, in: all) else {
            log.info("Раскладка: нечего исправлять")
            return
        }
        let keys = Array(typed[start..<typed.count])
        let text = keys.map { target.character($0.code, shift: $0.shift, caps: $0.caps) ?? "" }.joined()
        Self.erase(keys.count)
        Self.type(text)
        target.select()
        done = .word(target)
        Haptics.tap()
        log.info("Раскладка: слово из \(end - start) знаков → \(target.name, privacy: .public)")
    }

    // MARK: Вся строка

    /// Третье нажатие ⇧: вся строка — той же раскладкой, в которую ушло слово. Строка — всё, что набрано
    /// после Return, щелчка или стрелок. `wordDone` — последнее слово уже исправил двойной ⇧.
    private func fixLine(wordDone: Bool) {
        guard isEnabled else { return }
        if reading { wantLine = true; return }
        let all = KeyLayout.enabled
        guard let cur = KeyLayout.current, all.count > 1 else { return }
        var target = Self.other(than: cur, in: all)
        if wordDone {
            // Исправлять было нечего или исправили выделенное — строку не трогаем.
            guard case .word(let to) = done else { return }
            target = to
        }
        guard let target else { return }
        done = .nothing
        if SecureInput.isOn || Self.pretendSecure {
            // Слово только что напечатано: даём полю его показать, потом читаем строку.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.fixLineBlind(to: target, all: all) }
            return
        }
        let keys = typed
        guard keys.contains(where: { $0.code != Key.space }) else { return }
        // Одно слово двойной ⇧ уже исправил.
        if wordDone, !Self.hasSeveralWords(keys.map { $0.code == Key.space }) { return }
        Self.erase(keys.count)
        Self.type(keys.map { target.character($0.code, shift: $0.shift, caps: $0.caps) ?? "" }.joined())
        target.select()
        Haptics.tap()
        log.info("Раскладка: строка из \(keys.count) знаков → \(target.name, privacy: .public)")
    }

    /// Строка из поля, пока ввод заблокирован. Клавиш не знаем — смотрим на буквы: слова, набранные
    /// уже в нужной раскладке, остаются как есть.
    private func fixLineBlind(to target: KeyLayout, all: [KeyLayout]) {
        guard let front = NSWorkspace.shared.frontmostApplication, SecureInput.holderPID != front.processIdentifier,
              let field = Self.focused(), !Self.isPassword(field), let before = Self.textBeforeCaret(field, limit: 1000),
              let from = Self.other(than: target, in: all) else { return }
        let line = String(before.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        let source = from.reverse, own = target.reverse
        let foreign = Set(source.keys.filter { $0.isLetter && own[$0] == nil })
        let out = Self.retype(line, foreign: foreign) { c in
            source[c].flatMap { target.character($0.0, shift: $0.1) }
        }
        guard out != line else { return }
        Self.erase(line.count)
        Self.type(out)
        target.select()
        Haptics.tap()
        log.info("Раскладка: защищённый ввод, строка из поля, \(line.count) знаков → \(target.name, privacy: .public)")
    }

    /// Перевести слова, в которых есть буквы чужой раскладки; остальные не менять.
    static func retype(_ line: String, foreign: Set<Character>, _ key: (Character) -> String?) -> String {
        line.split(separator: " ", omittingEmptySubsequences: false).map { word in
            word.contains(where: foreign.contains) ? word.map { key($0) ?? String($0) }.joined() : String(word)
        }.joined(separator: " ")
    }

    /// Есть ли в набранном больше одного слова (true — пробел).
    static func hasSeveralWords(_ spaces: [Bool]) -> Bool {
        spaces.split(separator: true).count > 1
    }

    // MARK: Защищённый ввод держит другая программа

    /// Букв перехватчик не видит (защищённый ввод завис у программы в фоне), а сам двойной ⇧ — видит.
    /// Тогда слово берём прямо из поля. В настоящем поле пароля не читаем и не трогаем ничего.
    private func fixBlind(all: [KeyLayout], current cur: KeyLayout, since: Date = Date()) {
        var waiting = false
        defer {
            if !waiting {
                reading = false
                if wantLine { wantLine = false; fixLine(wordDone: true) }
            }
        }
        let front = NSWorkspace.shared.frontmostApplication
        guard let front, SecureInput.holderPID != front.processIdentifier else {
            log.info("Раскладка: поле пароля — не трогаем")
            return
        }
        let field = Self.focused()
        if let field, Self.isPassword(field) {
            log.info("Раскладка: поле пароля — не трогаем")
            return
        }
        if let field, let selected = Self.selectedText(), !selected.isEmpty, Self.textBeforeCaret(field) == nil {
            fixSelection(selected, all: all, current: cur)
            return
        }
        guard let field, let before = Self.textBeforeCaret(field) else {
            // Приложения на Electron отдают поле не сразу: сперва видна только страница целиком. Переспрашиваем
            // до полутора секунд — дольше ждать нельзя, человек уже печатает дальше.
            if Date().timeIntervalSince(since) < 1.5, Self.wake(front.processIdentifier) {
                waiting = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == front.processIdentifier else {
                        self?.reading = false
                        return
                    }
                    self?.fixBlind(all: all, current: cur, since: since)
                }
                return
            }
            let holder = SecureInput.holder ?? "macOS"
            log.notice("Раскладка: защищённый ввод держит \(holder, privacy: .public), текст не читается — \(Self.probe(), privacy: .public)")
            Toasts.shared.show(String(localized: "Ввод заблокировал «\(holder)»"), symbol: "lock.fill", tint: Palette.warning)
            return
        }
        let word = Self.lastWord(before)
        guard !word.isEmpty, let (out, to) = Self.convert(word, all: all, current: cur), out != word else {
            log.info("Раскладка: нечего исправлять")
            return
        }
        Self.erase(word.count)
        Self.type(out)
        to.select()
        done = .word(to)
        Haptics.tap()
        log.info("Раскладка: защищённый ввод, слово из поля, \(word.count) знаков → \(to.name, privacy: .public), ждали \(Int(Date().timeIntervalSince(since) * 1000)) мс")
    }

    /// Проверочный режим: вести себя так, будто защищённый ввод держит другая программа (до перезапуска).
    static var pretendSecure = false

    /// Попросить приложение на Electron отдавать свои поля. Остальные такого свойства не знают — им всё равно.
    @discardableResult
    private static func wake(_ pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        return AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    }

    /// Ввод заблокирован — готовим активную программу заранее, чтобы двойной ⇧ сработал сразу.
    private static func wakeFrontmost() {
        guard SecureInput.isOn || pretendSecure, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != SecureInput.holderPID else { return }
        wake(pid)
    }

    /// Самопроверка: нажать клавиши с этими кодами, как с клавиатуры.
    func debugKeys(_ codes: [UInt16]) {
        for (i, c) in codes.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(i)) {
                for down in [true, false] {
                    let ev = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: c, keyDown: down)
                    ev?.flags = []
                    ev?.post(tap: .cghidEventTap)
                }
            }
        }
    }

    /// Самопроверка: быстрые нажатия ⇧ подряд, как с клавиатуры.
    func debugShifts(_ n: Int) {
        for i in 0..<n {
            for down in [true, false] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.13 * Double(i) + (down ? 0 : 0.05)) {
                    let ev = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: Key.lshift, keyDown: down)
                    ev?.type = .flagsChanged
                    ev?.flags = down ? .maskShift : []
                    ev?.post(tap: .cghidEventTap)
                }
            }
        }
    }

    /// Самопроверка: что отдаёт поле под фокусом. Только виды, коды ответов и длины — без самого текста.
    static func probe() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "нет приложения" }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        func get(_ e: AXUIElement, _ a: String) -> (AXError, CFTypeRef?) { var v: CFTypeRef?; let r = AXUIElementCopyAttributeValue(e, a as CFString, &v); return (r, v) }
        let t0 = Date()
        let manual = AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue).rawValue
        let (r, v) = get(ax, kAXFocusedUIElementAttribute)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        guard r == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return "\(app.localizedName ?? "?"): manual \(manual), фокус \(r.rawValue), \(ms) мс" }
        let el = v as! AXUIElement
        let role = get(el, kAXRoleAttribute).1 as? String ?? "-", range = get(el, kAXSelectedTextRangeAttribute), value = get(el, kAXValueAttribute)
        var caret = CFRange(location: -1, length: -1)
        if let x = range.1, CFGetTypeID(x) == AXValueGetTypeID() { AXValueGetValue(x as! AXValue, .cfRange, &caret) }
        return "\(app.localizedName ?? "?"): manual \(manual), \(ms) мс, \(role), курсор \(range.0.rawValue) \(caret.location)+\(caret.length), длина \(value.0.rawValue) \((value.1 as? String)?.count ?? -1), до курсора \(textBeforeCaret(el)?.count ?? -1)"
    }

    /// Последнее слово вместе с пробелами после него; перевод строки — граница.
    static func lastWord(_ text: String) -> String {
        let chars = Array(text)
        var start = chars.count
        while start > 0, chars[start - 1] == " " { start -= 1 }
        guard start > 0, !chars[start - 1].isWhitespace else { return "" }
        while start > 0, !chars[start - 1].isWhitespace { start -= 1 }
        return String(chars[start...])
    }

    private static func isPassword(_ el: AXUIElement) -> Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &v) == .success
            && (v as? String) == (kAXSecureTextFieldSubrole as String)
    }

    /// Текст перед курсором (не больше `limit` знаков); nil — поле его не отдаёт или что-то выделено.
    private static func textBeforeCaret(_ el: AXUIElement, limit: Int = 80) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &v) == .success,
              let raw = v, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var caret = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &caret), caret.length == 0, caret.location > 0 else { return nil }
        let from = max(0, caret.location - limit)
        var range = CFRange(location: from, length: caret.location - from)
        var out: CFTypeRef?
        if let param = AXValueCreate(.cfRange, &range),
           AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, param, &out) == .success,
           let s = out as? String, !s.isEmpty { return s }
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &out) == .success, let all = out as? NSString,
              caret.location <= all.length else { return nil }
        return all.substring(with: NSRange(location: from, length: caret.location - from))
    }

    /// Выделенный текст: каждый символ — та же клавиша в другой раскладке. Направление — по тому,
    /// в какой раскладке больше символов текста.
    private func fixSelection(_ text: String, all: [KeyLayout], current cur: KeyLayout) {
        guard let (out, to) = Self.convert(text, all: all, current: cur), out != text else { return }
        Self.replaceSelection(with: out)
        to.select()
        done = .selection
        typed = []
        Haptics.tap()
        log.info("Раскладка: выделение из \(text.count) знаков → \(to.name, privacy: .public)")
    }

    /// Текст — теми же клавишами в другой раскладке. Исходная — та, в которой больше символов текста.
    static func convert(_ text: String, all: [KeyLayout], current cur: KeyLayout) -> (String, KeyLayout)? {
        let tables = all.map { ($0, $0.reverse) }
        let from = tables.max { a, b in
            text.filter { a.1[$0] != nil }.count < text.filter { b.1[$0] != nil }.count
        } ?? (cur, cur.reverse)
        guard let to = other(than: from.0, in: all) else { return nil }
        let out = text.map { c -> String in
            guard let (code, shift) = from.1[c], let s = to.character(code, shift: shift) else { return String(c) }
            return s
        }.joined()
        return (out, to)
    }

    // MARK: Ввод

    private static func post(_ ev: CGEvent?) {
        ev?.setIntegerValueField(.eventSourceUserData, value: tag)
        ev?.post(tap: .cghidEventTap)
    }

    private static func erase(_ n: Int) {
        let src = CGEventSource(stateID: .hidSystemState)
        for _ in 0..<n {
            for down in [true, false] {
                let ev = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(Key.delete), keyDown: down)
                ev?.flags = []
                post(ev)
            }
        }
    }

    /// Напечатать текст как есть (символами, а не клавишами — не зависит от того, успела ли смениться раскладка).
    private static func type(_ text: String) {
        let src = CGEventSource(stateID: .hidSystemState)
        for ch in text {
            let units = Array(String(ch).utf16)
            for down in [true, false] {
                let ev = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                ev?.flags = []
                ev?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(ev)
            }
        }
    }

    /// Выделенный текст в поле под фокусом (через «Универсальный доступ»).
    private static func selectedText() -> String? {
        guard let el = focused() else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func focused() -> AXUIElement? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &v) == .success,
              let raw = v, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        // Таймаут на приложении сфокусированный элемент не наследует — ставим и на нём.
        let el = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.1)
        return el
    }

    /// Заменить выделение: сначала через «Универсальный доступ», не вышло — напечатать поверх выделения.
    private static func replaceSelection(with text: String) {
        if let el = focused(), AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            return
        }
        type(text)
    }
}
