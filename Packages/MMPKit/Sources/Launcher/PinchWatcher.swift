import AppKit
import Foundation

/// Сведение и разведение 4–5 пальцев — системный жест Dock (событие типа 30, поле 110 = 23, направление 123 = 3).
/// Сведение забираем всегда (вместо системного окна приложений), разведение — только пока наше меню открыто
/// (иначе пусть работает «Показать рабочий стол»). Решение — в начале жеста: знак хода уже известен.
/// Ход идёт в меню, и оно открывается вслед за пальцами.
final class PinchWatcher {
    enum Phase { case began, changed, ended }

    /// Ход: > 0 — сводят (открыть), < 0 — разводят (закрыть). Скорость — в конце жеста.
    var onGesture: (_ progress: Double, _ phase: Phase, _ velocity: Double) -> Void = { _, _, _ in }
    var isMenuOpen: () -> Bool = { false }

    nonisolated(unsafe) private static weak var current: PinchWatcher?
    nonisolated(unsafe) private static var menuOpen = false
    nonisolated(unsafe) private static var swallowing = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var running: Bool { tap != nil }

    func start() {
        guard tap == nil else { return }
        Self.current = self
        let mask = CGEventMask(1) << CGEventMask(30)
        let cb: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = PinchWatcher.current?.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard event.getIntegerValueField(CGEventField(rawValue: 110)!) == 23,
                  event.getIntegerValueField(CGEventField(rawValue: 123)!) == 3 else { return Unmanaged.passUnretained(event) }
            let phase = event.getIntegerValueField(CGEventField(rawValue: 132)!)
            let progress = event.getDoubleValueField(CGEventField(rawValue: 124)!)
            if phase == 1 {
                // Начало: сводят — всегда наше; разводят — наше, только если меню открыто.
                PinchWatcher.swallowing = progress >= 0 || PinchWatcher.menuOpen
            }
            guard PinchWatcher.swallowing else { return Unmanaged.passUnretained(event) }
            let p: Phase = phase == 1 ? .began : (phase == 4 || phase == 8) ? .ended : .changed
            let v = event.getDoubleValueField(CGEventField(rawValue: 129)!)
            if p == .ended { PinchWatcher.swallowing = false }
            DispatchQueue.main.async { PinchWatcher.current?.onGesture(progress, p, v) }
            return nil
        }
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: cb, userInfo: nil) else { return }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
        Self.swallowing = false
    }

    /// Меню открылось или закрылось — от этого зависит, чьё разведение.
    func setMenuOpen(_ open: Bool) { Self.menuOpen = open }
}
