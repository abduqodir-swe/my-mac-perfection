import AppKit
import Carbon
import Core
import os

/// «Мгновенная смена языка»: macOS меняет раскладку не сразу после 🌐 или ⌃Пробел, а когда доиграет
/// своё переключение, — и первые буквы выходят на старом языке. Здесь: нажали клавишу смены — следующие буквы
/// сразу печатаются в новой раскладке (символами), пока система не догонит. Саму смену делает macOS, как обычно.
final class InstantSwitch {
    nonisolated deinit {}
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
    /// Недавние источники ввода (id), самый свежий первым: «предыдущий источник» у macOS — второй в этом списке.
    private var history: [String] = []

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    func configure(log: Logger) { self.log = log }

    func start() {
        guard sourceObserver == nil else { return }
        history = Self.currentSourceID.map { [$0] } ?? []
        sourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Self.currentSourceID
                if let now { self.history.removeAll { $0 == now }; self.history.insert(now, at: 0) }
                guard let t = self.target else { return }
                if now == t.id {
                    // Система переключилась — подмена больше не нужна (с запасом на то, чтобы приложение тоже успело).
                    self.until = min(self.until, Date().addingTimeInterval(0.08))
                } else {
                    // Система выбрала не ту раскладку, что мы угадали, — дальше буквы печатает она сама.
                    self.log.info("Смена языка: система выбрала не «\(t.name, privacy: .public)» — подмену прекращаю")
                    self.finish()
                }
            }
        }
    }

    func stop() {
        if let o = sourceObserver { DistributedNotificationCenter.default().removeObserver(o) }
        sourceObserver = nil
        target = nil
        history = []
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
    /// `previous` — «предыдущий» (60): недавний источник; иначе «следующий» (61) — по порядку в меню.
    static var switchShortcuts: [(code: Int64, mods: CGEventFlags, previous: Bool)] {
        guard let hk = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") else { return [] }
        return ["60", "61"].compactMap { id in
            guard let d = hk[id] as? [String: Any], (d["enabled"] as? Bool) ?? (d["enabled"] as? Int == 1),
                  let v = d["value"] as? [String: Any], let p = v["parameters"] as? [Int], p.count == 3 else { return nil }
            return (Int64(p[1]), CGEventFlags(rawValue: UInt64(p[2])), id == "60")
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
        return t.isEmpty ? String(localized: "Не найдена в настройках macOS") : t.joined(separator: ", ")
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
           let hit = Self.switchShortcuts.first(where: { $0.code == code && $0.mods.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]) == mods }) {
            arm("⌃Пробел", previous: hit.previous)
            return .pass
        }
        guard let t = target else { return .pass }
        guard Date() < until else { finish(); return .pass }
        // Сочетания с ⌘/⌃/⌥ — не буквы, их не трогаем.
        if !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty { return .pass }
        // Caps Lock меняет только буквы (раскладка знает это сама), цифры и знаки он не сдвигает.
        guard Self.printable(event),
              let s = t.character(UInt16(code), shift: flags.contains(.maskShift), caps: flags.contains(.maskAlphaShift)) else { return .pass }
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
            if globeClean { arm("🌐", previous: true) }
            globeClean = false
        }
    }

    /// Нажали клавишу смены: до секунды (или пока система не переключится) буквы — в следующей раскладке.
    private func arm(_ key: String, previous: Bool) {
        guard let next = predict(previous: previous) else {
            // Куда переключит система, не знаем (или это метод ввода) — буквы не трогаем.
            target = nil
            return
        }
        target = next
        until = Date().addingTimeInterval(1.0)
        rewritten = 0
        log.info("Смена языка (\(key, privacy: .public)): сразу печатаем в «\(next.name, privacy: .public)»")
    }

    /// Куда переключит macOS: «предыдущий» (⌃Пробел, 🌐) — на недавний источник, «следующий» — на следующий в меню.
    /// Пока история пуста (только запустились), — на первую раскладку с другим письмом, как раньше.
    private func predict(previous: Bool) -> KeyLayout? {
        let all = KeyLayout.enabled
        guard all.count > 1 else { return nil }
        // Система ещё не догнала прошлое нажатие — считаем, что она уже там, куда мы печатаем.
        var h = history
        if let t = target { h.removeAll { $0 == t.id }; h.insert(t.id, at: 0) }
        if let curID = h.first {
            if previous, h.count > 1 { return all.first { $0.id == h[1] } }
            if !previous {
                let ids = Self.selectableIDs
                if let i = ids.firstIndex(of: curID) { return all.first { $0.id == ids[(i + 1) % ids.count] } }
            }
        }
        guard let cur = target ?? KeyLayout.current else { return nil }
        return all.first { $0.id != cur.id && $0.isCyrillic != cur.isCyrillic } ?? all.first { $0.id != cur.id }
    }

    /// Включённые источники ввода (с методами ввода) в порядке системы.
    private static var selectableIDs: [String] {
        let props = [kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource!,
                     kTISPropertyInputSourceIsSelectCapable: true] as CFDictionary
        guard let list = TISCreateInputSourceList(props, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap(sourceID)
    }

    private static var currentSourceID: String? {
        TISCopyCurrentKeyboardInputSource().flatMap { sourceID($0.takeRetainedValue()) }
    }

    private static func sourceID(_ src: TISInputSource) -> String? {
        TISGetInputSourceProperty(src, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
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
