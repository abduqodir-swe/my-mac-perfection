import AppKit
import Core
import Foundation

/// Сведение и разведение 4–5 пальцев — системный жест Dock (событие типа 30, поле 110 = 23, направление 123 = 3).
/// Сведение забираем всегда (вместо системного окна приложений), разведение — только пока наше меню открыто
/// (иначе пусть работает «Показать рабочий стол»). Решение — в начале жеста: знак хода уже известен.
/// Ход идёт в меню, и оно открывается вслед за пальцами.
final class PinchWatcher {
    nonisolated deinit {}
    nonisolated enum Phase: Sendable { case began, changed, ended }

    /// Ход: > 0 — сводят (открыть), < 0 — разводят (закрыть). Скорость — в конце жеста.
    var onGesture: (_ progress: Double, _ phase: Phase, _ velocity: Double) -> Void = { _, _, _ in }
    var isMenuOpen: () -> Bool = { false }

    nonisolated(unsafe) private static weak var current: PinchWatcher?
    nonisolated(unsafe) private static var menuOpen = false
    nonisolated(unsafe) private static var swallowing = false
    nonisolated(unsafe) private static var tapRef: CFMachPort?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var running: Bool { tap != nil }

    func start() {
        guard tap == nil else { return }
        Self.current = self
        let mask = CGEventMask(1) << CGEventMask(30)
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: pinchCallback, userInfo: nil) else { return }
        tap = t
        Self.tapRef = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        source = src
        // Свой поток: жест Dock не ждёт, пока главный поток рисует интерфейс.
        if let src { EventTapThread.shared.add(src) }
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func stop() {
        Self.tapRef = nil
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = source { EventTapThread.shared.remove(s) }
        tap = nil
        source = nil
        Self.swallowing = false
    }

    /// Решение по событию жеста — на потоке перехватчика, только по статическим флагам.
    fileprivate nonisolated static func decide(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tapRef { CGEvent.tapEnable(tap: t, enable: true) }
            return true
        }
        guard event.getIntegerValueField(CGEventField(rawValue: 110)!) == 23,
              event.getIntegerValueField(CGEventField(rawValue: 123)!) == 3 else { return true }
        let phase = event.getIntegerValueField(CGEventField(rawValue: 132)!)
        let progress = event.getDoubleValueField(CGEventField(rawValue: 124)!)
        if phase == 1 {
            // Начало: сводят — всегда наше; разводят — наше, только если меню открыто.
            swallowing = progress >= 0 || menuOpen
        }
        guard swallowing else { return true }
        let p: Phase = phase == 1 ? .began : (phase == 4 || phase == 8) ? .ended : .changed
        let v = event.getDoubleValueField(CGEventField(rawValue: 129)!)
        if p == .ended { swallowing = false }
        DispatchQueue.main.async { MainActor.assumeIsolated { PinchWatcher.current?.onGesture(progress, p, v) } }
        return false
    }

    /// Меню открылось или закрылось — от этого зависит, чьё разведение.
    func setMenuOpen(_ open: Bool) { Self.menuOpen = open }
}

private nonisolated func pinchCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                       userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    PinchWatcher.decide(type, event) ? Unmanaged.passUnretained(event) : nil
}
