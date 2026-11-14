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
    public static let shared = InputHub()

    public enum State: Equatable, Sendable {
        case idle           // обработчиков нет — перехватчика нет
        case running
        case suspended      // отключён аварийной комбинацией
        case noPermission   // нет «Универсального доступа»
        case failed         // система не дала создать перехватчик
    }

    public static let panicTitle = "⌃⌥⌘Esc"

    public private(set) var state: State = .idle
    /// Сколько раз система отключала перехватчик по тайм-ауту, а мы включали обратно.
    public private(set) var restarts = 0
    public private(set) var lastRestart: Date?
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
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t; source = src; tapMask = mask
        state = .running
        log.info("Перехватчик создан, обработчиков: \(self.entries.count)")
    }

    private func destroyTap() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil; tapMask = 0
    }

    private func panic() {
        log.notice("Аварийная комбинация: все перехваты отключены")
        state = .suspended
        // Сам перехватчик снимаем после возврата из обработчика.
        DispatchQueue.main.async { [weak self] in
            self?.destroyTap()
            self?.onPanic?()
        }
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            restarts += 1
            lastRestart = Date()
            log.error("Система отключила перехватчик (\(type.rawValue)), включаю обратно")
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return true
        }
        guard state == .running else { return true }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
            let f = event.flags
            if f.contains(.maskControl), f.contains(.maskAlternate), f.contains(.maskCommand) {
                panic()
                return false
            }
        }
        let bit = CGEventMask(1) << CGEventMask(type.rawValue)
        for e in entries where e.mask & bit != 0 {
            if e.handler(type, event) == .swallow { return false }
        }
        return true
    }
}

private nonisolated struct UncheckedEvent: @unchecked Sendable { let event: CGEvent }

/// Перехватчик живёт на главном run loop, поэтому обработка идёт на главном потоке.
private nonisolated func inputHubCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                          userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let box = UncheckedEvent(event: event)
    let keep = MainActor.assumeIsolated { InputHub.shared.handle(type, box.event) }
    return keep ? Unmanaged.passUnretained(event) : nil
}
