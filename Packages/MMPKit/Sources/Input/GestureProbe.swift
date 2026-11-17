import AppKit
import Foundation
import os

/// Проба (фаза 7): что видно и что можно забрать у системных жестов трекпада.
/// 1) Сырые касания через закрытый MultitouchSupport — число пальцев и сведение/разведение.
/// 2) Жестовые события в собственном перехватчике уровня HID — какие типы и поля приходят.
/// 3) Режим «глотать» — жестовые события не доходят до системы (проверка: откроется ли окно приложений).
public enum GestureProbe {
    nonisolated(unsafe) static var log = Logger(subsystem: "probe", category: "gesture")
    nonisolated(unsafe) static var swallow = false
    nonisolated(unsafe) static var tap: CFMachPort?
    nonisolated(unsafe) static var source: CFRunLoopSource?
    nonisolated(unsafe) static var devices: [UnsafeMutableRawPointer] = []
    nonisolated(unsafe) static var seen: [String: Int] = [:]
    nonisolated(unsafe) static var swallowed = 0

    public static func start(log l: Logger, swallow s: Bool) {
        log = l
        swallow = s
        if tap == nil { startTap() }
        if devices.isEmpty { startTouches() }
        log.notice("gesture: проба идёт, глотать=\(s)")
    }

    public static func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
        for d in devices { MT.stop?(d) }
        devices = []
        swallow = false
        log.notice("gesture: проглочено \(swallowed)")
        swallowed = 0
        log.notice("gesture: проба остановлена; типы событий: \(seen.map { "\($0.key)×\($0.value)" }.sorted().joined(separator: ", "), privacy: .public)")
        seen = [:]
    }

    // MARK: Перехватчик жестовых событий (уровень HID — раньше, чем их увидит Dock)

    private static func startTap() {
        var mask: CGEventMask = 0
        // 18–20 вращение/начало/конец жеста, 29 жест, 30 щипок, 31 смахивание, 32–34 умный масштаб/просмотр/давление.
        for t in [18, 19, 20, 29, 30, 31, 32, 33, 34] { mask |= CGEventMask(1) << CGEventMask(t) }
        let cb: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = GestureProbe.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            let hid = event.getIntegerValueField(CGEventField(rawValue: 110)!)
            let key = "t\(type.rawValue)/hid\(hid)"
            GestureProbe.seen[key, default: 0] += 1
            // Подробно — только «докные» (hid 23) и первые события каждого вида.
            if (hid == 23 && !GestureProbe.swallow) || GestureProbe.seen[key] == 1 {
                var fields: [String] = []
                for f in 100...140 {
                    guard let field = CGEventField(rawValue: UInt32(f)) else { continue }
                    let i = event.getIntegerValueField(field), d = event.getDoubleValueField(field)
                    if i != 0 || d != 0 { fields.append("\(f)=\(i)/\(String(format: "%.3f", d))") }
                }
                GestureProbe.log.notice("gesture: событие \(key, privacy: .public) \(fields.joined(separator: " "), privacy: .public)")
            }
            // Глотаем только сведение/разведение (докный жест, направление 3) — остальные жесты живут.
            let motion = event.getIntegerValueField(CGEventField(rawValue: 123)!)
            if GestureProbe.swallow, hid == 23, motion == 3 {
                GestureProbe.swallowed += 1
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: cb, userInfo: nil) else {
            log.error("gesture: перехватчик не создан")
            return
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    // MARK: Сырые касания

    /// Касание — раскладка MultitouchSupport (96 байт).
    struct Finger {
        var frame: Int32
        var timestamp: Double
        var identifier: Int32
        var state: Int32
        var unk1: Int32
        var unk2: Int32
        var x: Float
        var y: Float
        var vx: Float
        var vy: Float
        var size: Float
        var zero1: Int32
        var angle: Float
        var major: Float
        var minor: Float
        var mmx: Float
        var mmy: Float
        var mmvx: Float
        var mmvy: Float
        var zero2: Int32
        var zero3: Int32
        var unk3: Float
    }

    enum MT {
        typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
        nonisolated(unsafe) static let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
        nonisolated(unsafe) static let list = lib.flatMap { dlsym($0, "MTDeviceCreateList") }
            .map { unsafeBitCast($0, to: (@convention(c) () -> Unmanaged<CFArray>).self) }
        nonisolated(unsafe) static let register = lib.flatMap { dlsym($0, "MTRegisterContactFrameCallback") }
            .map { unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer, Callback) -> Void).self) }
        nonisolated(unsafe) static let startDev = lib.flatMap { dlsym($0, "MTDeviceStart") }
            .map { unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Void).self) }
        nonisolated(unsafe) static let stop = lib.flatMap { dlsym($0, "MTDeviceStop") }
            .map { unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer) -> Void).self) }
    }

    /// Состояние одного касания несколькими пальцами: начальный разброс и что уже сообщили.
    nonisolated(unsafe) static var startSpread: Float = 0
    nonisolated(unsafe) static var maxFingers: Int32 = 0
    nonisolated(unsafe) static var reported = false
    nonisolated(unsafe) static var lastLog: Double = 0

    private static func startTouches() {
        guard let list = MT.list, let register = MT.register, let start = MT.startDev else {
            log.error("gesture: MultitouchSupport не загрузился")
            return
        }
        let arr = list().takeRetainedValue() as [AnyObject]
        let cb: MT.Callback = { _, data, n, ts, _ in
            GestureProbe.frame(data, n, ts)
            return 0
        }
        for d in arr {
            let p = Unmanaged.passRetained(d).toOpaque()
            register(p, cb)
            start(p, 0)
            devices.append(p)
        }
        log.notice("gesture: устройств касания \(arr.count), размер касания \(MemoryLayout<Finger>.stride)")
    }

    private static func frame(_ data: UnsafeMutableRawPointer?, _ n: Int32, _ ts: Double) {
        guard let data else { return }
        if n == 0 {
            if maxFingers >= 3 && !reported { log.notice("gesture: отпустили, пальцев было \(maxFingers), без жеста") }
            startSpread = 0; maxFingers = 0; reported = false
            return
        }
        let f = data.bindMemory(to: Finger.self, capacity: Int(n))
        var cx: Float = 0, cy: Float = 0
        for i in 0..<Int(n) { cx += f[i].x; cy += f[i].y }
        cx /= Float(n); cy /= Float(n)
        var spread: Float = 0
        for i in 0..<Int(n) { spread += hypot(f[i].x - cx, f[i].y - cy) }
        spread /= Float(n)
        if n > maxFingers {
            // Пальцы добавились — разброс считаем заново от этого момента.
            maxFingers = n
            startSpread = spread
            reported = false
        }
        guard n >= 4, startSpread > 0, !reported else { return }
        let ratio = spread / startSpread
        if ts - lastLog > 0.15 {
            lastLog = ts
            log.notice("gesture: пальцев \(n) разброс \(String(format: "%.2f", ratio), privacy: .public)")
        }
        if ratio < 0.6 {
            reported = true
            log.notice("gesture: >>> СВЕДЕНИЕ \(n) пальцами (разброс \(String(format: "%.2f", ratio), privacy: .public))")
        } else if ratio > 1.6 {
            reported = true
            log.notice("gesture: >>> РАЗВЕДЕНИЕ \(n) пальцами (разброс \(String(format: "%.2f", ratio), privacy: .public))")
        }
    }
}
