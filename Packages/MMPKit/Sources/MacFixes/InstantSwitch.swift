import AppKit
import Carbon
import Core
import os

/// «Мгновенная смена языка»: macOS меняет раскладку не сразу после 🌐 или ⌃Пробел, а когда доиграет
/// своё переключение, — и первые буквы выходят на старом языке. Здесь: нажали клавишу смены — следующие буквы
/// сразу печатаются в новой раскладке (символами), пока система не догонит. Саму смену делает macOS, как обычно.
final class InstantSwitch {
    static let enabledKey = ModuleDefaults(moduleID: "macfixes").key("instantSwitch.enabled")
    /// Метка наших нажатий: перехват их пропускает.
    static let tag: Int64 = 0x4D4D_4953

    private var log = Log.logger("macfixes")
    /// Куда переключаемся и до какого времени подменяем буквы; nil — подмены нет.
    private var target: KeyLayout?
    private var until = Date.distantPast
    private var swallowUp: Set<Int64> = []
    private var sourceObserver: NSObjectProtocol?
    /// 🌐 нажата, и до отпускания других клавиш не было.
    private var globeDown = false
    private var globeClean = false
    private var rewritten = 0

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func configure(log: Logger) { self.log = log }

    func start() {
        guard sourceObserver == nil else { return }
        // Система переключилась — подмена больше не нужна (с запасом на то, чтобы приложение тоже успело).
        sourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let t = self.target, KeyLayout.current?.id == t.id else { return }
                self.until = min(self.until, Date().addingTimeInterval(0.08))
            }
        }
    }

    func stop() {
        if let o = sourceObserver { DistributedNotificationCenter.default().removeObserver(o) }
        sourceObserver = nil
        target = nil
    }

    private enum Key {
        static let space: Int64 = 49, fn: UInt16 = 63
    }

    // MARK: Какими клавишами меняют язык (из настроек macOS)

    /// 🌐 меняет источник ввода (Клавиатура → «Нажатие 🌐»).
    static var globeSwitches: Bool {
        let hi = UserDefaults(suiteName: "com.apple.HIToolbox")
        return (hi?.object(forKey: "AppleFnUsageType") as? Int) == 1
    }

    /// Сочетания «Предыдущий / следующий источник ввода» (по умолчанию ⌃Пробел и ⌃⌥Пробел).
    static var switchShortcuts: [(code: Int64, mods: CGEventFlags)] {
        guard let hk = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") else { return [] }
        return ["60", "61"].compactMap { id in
            guard let d = hk[id] as? [String: Any], (d["enabled"] as? Bool) ?? (d["enabled"] as? Int == 1),
                  let v = d["value"] as? [String: Any], let p = v["parameters"] as? [Int], p.count == 3 else { return nil }
            return (Int64(p[1]), CGEventFlags(rawValue: UInt64(p[2])))
        }
    }

    /// Чем меняется язык — для подписи в настройках.
    static var triggersTitle: String {
        var t: [String] = []
        if globeSwitches { t.append("🌐") }
        for s in switchShortcuts {
            var m = ""
            if s.mods.contains(.maskControl) { m += "⌃" }
            if s.mods.contains(.maskAlternate) { m += "⌥" }
            if s.mods.contains(.maskShift) { m += "⇧" }
            if s.mods.contains(.maskCommand) { m += "⌘" }
            t.append(m + (s.code == Key.space ? String(localized: "Пробел") : String(localized: "клавиша \(s.code)")))
        }
        return t.isEmpty ? String(localized: "Клавиша смены языка не найдена в настройках macOS") : t.joined(separator: ", ")
    }

    // MARK: Перехват

    func handle(_ type: CGEventType, _ event: CGEvent) -> InputDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.tag { return .pass }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .flagsChanged:
            globeChanged(UInt16(code), event.flags)
            return .pass
        case .keyUp:
            if swallowUp.remove(code) != nil { return .swallow }
            return .pass
        case .keyDown:
            globeClean = false
        default:
            return .pass
        }
        let flags = event.flags
        // Сочетание смены языка (⌃Пробел): система переключит сама, мы — сразу печатаем в новой раскладке.
        let mods = flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
           Self.switchShortcuts.contains(where: { $0.code == code && $0.mods.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]) == mods }) {
            arm("⌃Пробел")
            return .pass
        }
        guard let t = target else { return .pass }
        guard Date() < until else { finish(); return .pass }
        // Сочетания с ⌘/⌃/⌥ — не буквы, их не трогаем.
        if !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty { return .pass }
        let shift = flags.contains(.maskShift) || flags.contains(.maskAlphaShift)
        guard Self.printable(event), let s = t.character(UInt16(code), shift: shift) else { return .pass }
        // Та же клавиша, но с символом новой раскладки: код клавиши остаётся (его видят «Исправить раскладку» и игры).
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(s.utf16)
        let ev = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: true)
        ev?.flags = flags
        ev?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        ev?.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        ev?.post(tap: .cghidEventTap)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: false)
        up?.flags = flags
        up?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        up?.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        up?.post(tap: .cghidEventTap)
        swallowUp.insert(code)
        rewritten += 1
        return .swallow
    }

    /// 🌐 меняет язык по отпусканию, если между нажатием и отпусканием не было других клавиш.
    private func globeChanged(_ code: UInt16, _ flags: CGEventFlags) {
        guard code == Key.fn, Self.globeSwitches else { globeClean = false; return }
        if flags.contains(.maskSecondaryFn) {
            globeDown = true
            globeClean = true
        } else if globeDown {
            globeDown = false
            if globeClean { arm("🌐") }
            globeClean = false
        }
    }

    /// Нажали клавишу смены: до секунды (или пока система не переключится) буквы — в следующей раскладке.
    private func arm(_ key: String) {
        let all = KeyLayout.enabled
        guard let cur = target ?? KeyLayout.current, all.count > 1 else { return }
        let next = all.first { $0.id != cur.id && $0.isCyrillic != cur.isCyrillic } ?? all.first { $0.id != cur.id }
        guard let next else { return }
        target = next
        until = Date().addingTimeInterval(1.0)
        rewritten = 0
        log.info("Смена языка (\(key, privacy: .public)): сразу печатаем в «\(next.name, privacy: .public)»")
    }

    private func finish() {
        if rewritten > 0 { log.info("Смена языка: подменено букв \(self.rewritten), пока система переключалась") }
        target = nil
        rewritten = 0
    }

    private static func printable(_ event: CGEvent) -> Bool {
        var len = 0
        var buf = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &buf)
        guard len > 0 else { return false }
        return String(utf16CodeUnits: buf, count: len).unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}
