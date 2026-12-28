import AppKit
import CoreGraphics

/// Решение обработчика. Заменить событие = изменить его на месте и вернуть `.pass`.
public enum InputDecision: Sendable {
    case pass
    case swallow
}

public struct InputHandlerToken: Hashable, Sendable {
    let id = UUID()
}

/// Единственный `CGEventTap` в приложении. Модули регистрируют обработчики с приоритетом.
/// Правила: решение принимается синхронно; в обработчике нет обращений к диску, базе и SwiftUI —
/// побочная работа уходит через `DispatchQueue.main.async`.
@Observable public final class InputHub {
    nonisolated deinit {}
    public static let shared = InputHub()

    public enum State: Equatable, Sendable {
        case idle           // обработчиков нет — перехватчика нет
        case running
        case suspended      // отключён аварийной комбинацией
        case noPermission   // нет «Универсального доступа»
        case failed         // система не дала создать перехватчик
    }

    public static let panicTitle = "⌃⌥⌘Esc"

    /// Метка своих синтетических событий: перехватчик пропускает их без обработчиков.
    nonisolated public static let syntheticMark: Int64 = 0x4D4D_5031   // "MMP1"

    /// Отправить нажатие клавиши от имени приложения (мимо обработчиков).
    public static func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: syntheticMark)
            e.post(tap: .cgSessionEventTap)
        }
    }

    public private(set) var state: State = .idle
    /// Сколько раз система отключала перехватчик по тайм-ауту, а мы включали обратно.
    public private(set) var restarts = 0
    public private(set) var lastRestart: Date?
    /// Сколько событий прошло мимо обработчиков: главный поток был занят дольше `TapGate.deadline`.
    public private(set) var lateEvents = 0
    public var handlerOwners: [String] { entries.map(\.owner) }
    /// Вызывается после аварийного отключения.
    @ObservationIgnored public var onPanic: (() -> Void)?

    struct Entry {
        let token: InputHandlerToken
        let owner: String
        let priority: Int
        let mask: CGEventMask
        let handler: (CGEventType, CGEvent) -> InputDecision
    }

    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var tapMask: CGEventMask = 0
    private let log = Log.logger("InputHub")

    private init() {}

    /// Зарегистрировать обработчик. Больший приоритет вызывается раньше.
    @discardableResult
    public func register(owner: String, priority: Int = 0, events: [CGEventType],
                         handler: @escaping (CGEventType, CGEvent) -> InputDecision) -> InputHandlerToken {
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let entry = Entry(token: InputHandlerToken(), owner: owner, priority: priority, mask: mask, handler: handler)
        entries.append(entry)
        entries.sort { $0.priority > $1.priority }
        log.info("Обработчик \(owner, privacy: .public) зарегистрирован, приоритет \(priority)")
        rebuild()
        return entry.token
    }

    public func unregister(_ token: InputHandlerToken) {
        entries.removeAll { $0.token == token }
        rebuild()
    }

    /// Снова включить перехват после аварийной комбинации.
    public func resume() {
        guard state == .suspended else { return }
        log.notice("Перехват включён снова")
        state = .idle
        rebuild()
    }

    /// Пересоздать перехватчик под текущий набор обработчиков и разрешений.
    public func rebuild() {
        if state == .suspended { destroyTap(); return }
        guard !entries.isEmpty else { destroyTap(); state = .idle; return }
        guard AXIsProcessTrusted() else { destroyTap(); state = .noPermission; return }
        // Клавиши всегда в маске — ради аварийной комбинации.
        let mask = entries.reduce(CGEventMask(1 << CGEventType.keyDown.rawValue)) { $0 | $1.mask }
        if tap != nil, mask == tapMask, state == .running { return }
        destroyTap()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: inputHubCallback, userInfo: nil) else {
            log.error("Не удалось создать перехватчик")
            state = .failed
            return
        }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        // Перехватчик — на своём потоке: система ждёт его ответа, и ждать главный поток ей незачем.
        if let src { EventTapThread.shared.add(src) }
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t; source = src; tapMask = mask
        TapGate.set(tap: t, running: true)
        state = .running
        log.info("Перехватчик создан, обработчиков: \(self.entries.count)")
    }

    private func destroyTap() {
        TapGate.set(tap: nil, running: false)
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = source { EventTapThread.shared.remove(s) }
        tap = nil; source = nil; tapMask = 0
    }

    /// Аварийная комбинация (поток перехватчика уже перестал звать обработчики).
    fileprivate func panic() {
        guard state == .running else { return }
        log.notice("Аварийная комбинация: все перехваты отключены")
        state = .suspended
        Trail.shared.add("Input", "Аварийная комбинация")
        destroyTap()
        onPanic?()
    }

    /// Система отключила перехватчик, поток перехватчика включил его обратно — записать.
    fileprivate func noteRestart(_ type: CGEventType) {
        restarts += 1
        lastRestart = Date()
        Trail.shared.add("Input", "Система отключила перехватчик, включён обратно")
        log.error("Система отключила перехватчик (\(type.rawValue)), включил обратно")
    }

    /// Главный поток не успел к событию — оно прошло без обработчиков.
    fileprivate func noteLate() {
        lateEvents += 1
        if lateEvents == 1 || lateEvents.isMultiple(of: 50) {
            log.notice("Главный поток занят: событие прошло без обработчиков (всего \(self.lateEvents))")
        }
    }

    /// Решение обработчиков (главный поток). Служебные события, свои синтетические и аварийную комбинацию
    /// поток перехватчика разбирает сам.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard state == .running else { return true }
        let bit = CGEventMask(1) << CGEventMask(type.rawValue)
        for e in entries where e.mask & bit != 0 {
            if e.handler(type, event) == .swallow { return false }
        }
        return true
    }

    // MARK: Эксклюзивный режим (режим чистки)

    /// Владелец эксклюзивного режима: пока он активен, весь ввод уровня HID идёт только ему.
    public private(set) var exclusiveOwner: String?
    @ObservationIgnored private var exclusiveTap: CFMachPort?
    @ObservationIgnored private var exclusiveSource: CFRunLoopSource?
    @ObservationIgnored private var exclusiveHandler: ((CGEventType, CGEvent) -> InputDecision)?
    @ObservationIgnored private var exclusiveEnded: (() -> Void)?

    /// Забрать весь ввод на уровне HID: клавиатура, мышь, трекпад, жесты, медиа-клавиши.
    /// Это единственный случай второго перехватчика: он живёт только пока активен режим.
    /// Аварийная комбинация снимает режим. Без «Универсального доступа» режим не стартует —
    /// иначе можно запереться без выхода. Возвращает false, если перехватчик не создан.
    public func beginExclusive(owner: String, handler: @escaping (CGEventType, CGEvent) -> InputDecision,
                               onEnd: @escaping () -> Void) -> Bool {
        guard exclusiveTap == nil, AXIsProcessTrusted() else { return false }
        // Всё, кроме служебных событий самого перехватчика: типы 1…34.
        var mask: CGEventMask = 0
        for t in 1...34 { mask |= CGEventMask(1) << CGEventMask(t) }
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: exclusiveCallback, userInfo: nil) else {
            log.error("Эксклюзивный перехватчик не создан")
            return false
        }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        exclusiveTap = t; exclusiveSource = src
        exclusiveHandler = handler; exclusiveEnded = onEnd
        exclusiveOwner = owner
        log.notice("Эксклюзивный режим: \(owner, privacy: .public)")
        return true
    }

    public func endExclusive() {
        guard let t = exclusiveTap else { return }
        CGEvent.tapEnable(tap: t, enable: false)
        CFMachPortInvalidate(t)
        if let s = exclusiveSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        exclusiveTap = nil; exclusiveSource = nil; exclusiveHandler = nil
        let ended = exclusiveEnded
        exclusiveEnded = nil
        log.notice("Эксклюзивный режим снят: \(self.exclusiveOwner ?? "?", privacy: .public)")
        exclusiveOwner = nil
        ended?()
    }

    fileprivate func handleExclusive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = exclusiveTap { CGEvent.tapEnable(tap: t, enable: true) }
            return true
        }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
            let f = event.flags
            if f.contains(.maskControl), f.contains(.maskAlternate), f.contains(.maskCommand) {
                log.notice("Аварийная комбинация в эксклюзивном режиме")
                DispatchQueue.main.async { self.endExclusive() }
                return false
            }
        }
        return exclusiveHandler?(type, event) != .swallow
    }
}

private nonisolated func exclusiveCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                           userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let box = UncheckedEvent(event: event)
    let keep = MainActor.assumeIsolated { InputHub.shared.handleExclusive(type, box.event) }
    return keep ? Unmanaged.passUnretained(event) : nil
}

private nonisolated struct UncheckedEvent: @unchecked Sendable { let event: CGEvent }

/// То, что поток перехватчика знает без главного потока: сам перехватчик и включён ли перехват.
nonisolated enum TapGate {
    /// Сколько поток перехватчика ждёт главный: дольше — событие уходит без обработчиков.
    static let deadline: TimeInterval = 0.08
    private static let lock = NSLock()
    nonisolated(unsafe) private static var tap: CFMachPort?
    nonisolated(unsafe) private static var running = false

    static func set(tap t: CFMachPort?, running r: Bool) { lock.withLock { tap = t; running = r } }
    static var isRunning: Bool { lock.withLock { running } }
    static func reenable() { if let t = lock.withLock({ tap }) { CGEvent.tapEnable(tap: t, enable: true) } }
    /// Аварийная комбинация: обработчики больше не зовём, перехватчик снимет главный поток.
    static func stop() { lock.withLock { running = false } }
}

/// Перехватчик живёт на своём потоке (`EventTapThread`). Обработчики модулей — на главном: событие
/// отдаётся туда и ждёт решения не дольше `TapGate.deadline`.
private nonisolated func inputHubCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                          userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let pass = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        TapGate.reenable()
        DispatchQueue.main.async { MainActor.assumeIsolated { InputHub.shared.noteRestart(type) } }
        return pass
    }
    guard TapGate.isRunning else { return pass }
    if event.getIntegerValueField(.eventSourceUserData) == InputHub.syntheticMark { return pass }
    if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
        let f = event.flags
        if f.contains(.maskControl), f.contains(.maskAlternate), f.contains(.maskCommand) {
            TapGate.stop()
            DispatchQueue.main.async { MainActor.assumeIsolated { InputHub.shared.panic() } }
            return nil
        }
    }
    let request = TapRequest()
    let box = UncheckedEvent(event: event)
    DispatchQueue.main.async {
        guard request.begin() else { return }
        let keep = MainActor.assumeIsolated { InputHub.shared.handle(type, box.event) }
        request.finish(keep: keep)
    }
    guard let keep = request.wait(timeout: TapGate.deadline) else {
        DispatchQueue.main.async { MainActor.assumeIsolated { InputHub.shared.noteLate() } }
        return pass
    }
    return keep ? pass : nil
}
