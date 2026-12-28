import AppKit
import Core
import IOKit
import IOKit.hid
import os
import SwiftUI

/// Акселерометр Mac на Apple Silicon: AppleSPUHIDDevice (страница 0xFF00, usage 3) за сенсорным сопроцессором.
/// Документации нет; без root его можно «разбудить» свойствами драйвера AppleSPUHIDDriver и читать отчёты HID:
/// 22 байта, x/y/z — int32 little-endian на смещениях 6, 10, 14, единица — 1/65536 g.
/// Читается в своём потоке; распознавание стуков — там же, наружу — только готовый жест и уровень для шкалы.
nonisolated final class MotionSensor: @unchecked Sendable {
    struct Sample { let x, y, z: Double }

    /// Один запуск потока: флаг отмены, его цикл событий и «поток закончил».
    private final class Run: @unchecked Sendable {
        var cancelled = false
        var runLoop: CFRunLoop?
        let done = DispatchSemaphore(value: 0)
    }
    private let lock = NSLock()
    private var current: Run?
    private var manager: IOHIDManager?
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    /// Что стояло в драйвере до нас — вернуть при остановке (датчиком могут пользоваться и другие).
    private var saved: [(io_object_t, String, CFTypeRef?)] = []
    var onSample: ((Sample, Double) -> Void)?

    deinit {
        stop()
        buffer.deallocate()
    }

    static var available: Bool {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDevice"), &it) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(it) }
        var svc = IOIteratorNext(it)
        while svc != 0 {
            let page = IORegistryEntryCreateCFProperty(svc, "PrimaryUsagePage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            let usage = IORegistryEntryCreateCFProperty(svc, "PrimaryUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            IOObjectRelease(svc)
            if page == 0xFF00, usage == 3 { return true }
            svc = IOIteratorNext(it)
        }
        return false
    }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard current == nil else { return }
        let r = Run()
        current = r
        let t = Thread { [weak self] in self?.run(r) }
        t.name = "mmp.motion"
        // Фоновый датчик: P-ядра ему не нужны.
        t.qualityOfService = .utility
        t.start()
    }

    /// Останавливает поток и ждёт, пока он вернёт свойства драйвера: быстрое вкл→выкл не оставляет датчик включённым.
    func stop() {
        lock.lock()
        let r = current
        current = nil
        r?.cancelled = true
        let rl = r?.runLoop
        lock.unlock()
        guard let r else { return }
        if let rl { CFRunLoopStop(rl) }
        _ = r.done.wait(timeout: .now() + 1)
    }

    /// После сна свойства драйвера сбрасываются — будим заново.
    func rewake() {
        lock.lock(); defer { lock.unlock() }
        guard current != nil else { return }
        wake(save: false)
    }

    private func isCancelled(_ r: Run) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return r.cancelled
    }

    private func run(_ r: Run) {
        // Что бы ни случилось (в том числе отмена до старта), драйвер возвращаем и сообщаем, что закончили.
        defer { restore(); r.done.signal() }
        guard !isCancelled(r) else { return }
        wake(save: true)
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(mgr, [kIOHIDPrimaryUsagePageKey: 0xFF00, kIOHIDPrimaryUsageKey: 3] as CFDictionary)
        IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = mgr
        let devices = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>) ?? []
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        for d in devices where (IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String) == "accel" {
            IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDDeviceRegisterInputReportCallback(d, buffer, 64, { ctx, _, _, _, _, report, len in
                guard let ctx, len >= 18 else { return }
                Unmanaged<MotionSensor>.fromOpaque(ctx).takeUnretainedValue().report(report, len)
            }, ctx)
            IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        }
        lock.lock(); r.runLoop = CFRunLoopGetCurrent(); lock.unlock()
        // Короткими отрезками: стоп, пришедший до входа в цикл, не теряется (CFRunLoopStop вне цикла ничего не делает).
        while !isCancelled(r) { CFRunLoopRunInMode(.defaultMode, 0.5, false) }
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = nil
    }

    private func report(_ p: UnsafeMutablePointer<UInt8>, _ len: Int) {
        func i32(_ o: Int) -> Double {
            Double(Int32(bitPattern: UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24)) / 65536
        }
        onSample?(Sample(x: i32(6), y: i32(10), z: i32(14)), ProcessInfo.processInfo.systemUptime)
    }

    /// Драйвер SPU именно акселерометра (Product == "accel" или страница 0xFF00, usage 3).
    /// Остальные (гироскоп, угол крышки, освещённость…) не трогаем: им незачем слать отчёты.
    private static func isAccel(_ svc: io_object_t) -> Bool {
        func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        if (prop("Product") as? String) == "accel" { return true }
        return (prop("PrimaryUsagePage") as? Int) == 0xFF00 && (prop("PrimaryUsage") as? Int) == 3
    }

    /// Включить отчёты, питание и частоту (~200 Гц — для стуков хватает) у драйвера акселерометра.
    private func wake(save: Bool) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDriver"), &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        var svc = IOIteratorNext(it)
        while svc != 0 {
            if Self.isAccel(svc) {
                for (k, v) in [("SensorPropertyReportingState", 1), ("SensorPropertyPowerState", 1), ("ReportInterval", 5000)] {
                    if save {
                        let old = IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                        IOObjectRetain(svc)
                        saved.append((svc, k, old))
                    }
                    IORegistryEntrySetCFProperty(svc, k as CFString, v as CFNumber)
                }
            }
            IOObjectRelease(svc)
            svc = IOIteratorNext(it)
        }
    }

    /// Реестр не отдаёт эти свойства назад (читаются как nil) — тогда явно выключаем: 0 — значение в покое.
    private func restore() {
        for (svc, k, old) in saved {
            IORegistryEntrySetCFProperty(svc, k as CFString, old ?? NSNumber(value: 0))
            IOObjectRelease(svc)
        }
        saved = []
    }
}

/// Распознавание стуков по корпусу или столу: короткий всплеск ускорения поверх медленного фона.
/// Несколько стуков с паузами до 0,55 с — один жест (1, 2 или 3); после 0,6 с тишины жест готов.
/// После стука корпус ещё «звенит» 80–250 мс выше порога: новый стук — только когда дрожь утихла.
/// Пока печатают, жмут трекпад или сам Mac даёт отдачу трекпадом — стуки не считаются: корпус тоже дрожит.
nonisolated final class KnockDetector: @unchecked Sendable {
    private var ema: (Double, Double, Double)?
    /// Очень медленный фон (~3 с): если быстрый фон от него ушёл — Mac наклоняют, берут или ставят.
    private var slow: (Double, Double, Double)?
    private var movedUntil = 0.0
    private var lastTap = 0.0
    private var taps = 0
    private var firstTap = 0.0
    private var peak = 0.0
    private var lastPublish = 0.0
    /// Дрожь утихла после прошлого стука (ниже 40 % порога хотя бы 40 мс) — можно ловить следующий.
    private var armed = true
    private var calmSince = 0.0
    /// Сила последнего стука: эхо через ~0,2 с слабее в 5–8 раз (замер: стук 0,65–0,97 g, эхо 0,08–0,13 g).
    private var tapPeak = 0.0
    private let lock = NSLock()
    private var quietUntil = 0.0
    /// Сбросить фон перед следующим отсчётом (датчик стоял на паузе — старый фон дал бы ложный «стук»).
    private var resetPending = false
    /// Шкала на экране — только тогда уровень отправляется наружу.
    private var levelWanted = false
    /// Последний уровень дрожи — всегда, без шкалы (для отладочной проверки).
    private var lastLevel = 0.0
    /// Порог всплеска, g.
    var threshold = 0.12

    var onGesture: ((Int) -> Void)?
    /// Всплеск заметно выше фона (для подбора порога по логу): сила, g, и был ли он «тихим» (во время печати).
    var onSpike: ((Double, Bool) -> Void)?
    /// Набрали больше трёх стуков подряд — не жест.
    var onRejected: ((Int) -> Void)?
    private var lastSpike = 0.0
    /// Уровень дрожи для шкалы в настройках (раз в ~50 мс), g.
    var onLevel: ((Double) -> Void)?

    /// Не считать стуки до этого времени (печать, щелчок, отдача трекпада).
    func quiet(for seconds: Double) {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        lock.lock(); quietUntil = max(quietUntil, until); lock.unlock()
    }

    func reset() {
        lock.lock(); resetPending = true; lock.unlock()
    }

    func wantLevel(_ on: Bool) {
        lock.lock(); levelWanted = on; lock.unlock()
    }

    var currentLevel: Double {
        lock.lock(); defer { lock.unlock() }
        return lastLevel
    }

    #if DEBUG
    /// Сырые данные за последнюю минуту — для подбора распознавания (выгрузка отладочной командой).
    private var ring = [(Double, Double, Double, Double, Bool)](repeating: (0, 0, 0, 0, false), count: 13_000)
    private var ringPos = 0
    private var ringFull = false

    /// Записать последние ~60 с: время, x, y, z, «тихо» (печать).
    func dump(to path: String) -> Int {
        lock.lock()
        let items = ringFull ? Array(ring[ringPos...] + ring[..<ringPos]) : Array(ring[..<ringPos])
        lock.unlock()
        var out = "t,x,y,z,quiet\n"
        for r in items { out += String(format: "%.4f,%.5f,%.5f,%.5f,%d\n", r.0, r.1, r.2, r.3, r.4 ? 1 : 0) }
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
        return items.count
    }
    #endif

    func feed(_ s: MotionSensor.Sample, at t: Double) {
        lock.lock()
        let doReset = resetPending
        resetPending = false
        let sendLevel = levelWanted
        let quietTyping = t < quietUntil
        lock.unlock()
        if doReset {
            ema = nil; slow = nil; taps = 0; peak = 0
            armed = true; calmSince = 0; tapPeak = 0; movedUntil = 0
        }
        let base = ema ?? (s.x, s.y, s.z)
        // Медленный фон (наклон и сила тяжести) — за ~1 с; всплеск — отклонение от него.
        let a = 0.02
        let e = (base.0 + (s.x - base.0) * a, base.1 + (s.y - base.1) * a, base.2 + (s.z - base.2) * a)
        ema = e
        let sb = slow ?? e
        let sl = (sb.0 + (e.0 - sb.0) * 0.003, sb.1 + (e.1 - sb.1) * 0.003, sb.2 + (e.2 - sb.2) * 0.003)
        slow = sl
        // Наклон сдвинулся больше чем на 0,04 g — Mac двигают: 1,5 с стуки не считаем (поставили на стол — тоже удар).
        let tilt = ((e.0 - sl.0) * (e.0 - sl.0) + (e.1 - sl.1) * (e.1 - sl.1) + (e.2 - sl.2) * (e.2 - sl.2)).squareRoot()
        if tilt > 0.04 { movedUntil = t + 1.5 }
        let d = ((s.x - e.0) * (s.x - e.0) + (s.y - e.1) * (s.y - e.1) + (s.z - e.2) * (s.z - e.2)).squareRoot()
        peak = max(peak, d)
        if t - lastPublish > 0.05 {
            // Никто не смотрит на шкалу — главный поток не будим.
            if sendLevel { onLevel?(peak) }
            lock.lock(); lastLevel = peak; lock.unlock()
            peak = 0
            lastPublish = t
        }
        let quiet = quietTyping || t < movedUntil
        #if DEBUG
        lock.lock()
        ring[ringPos] = (t, s.x, s.y, s.z, quiet)
        ringPos += 1
        if ringPos == ring.count { ringPos = 0; ringFull = true }
        lock.unlock()
        #endif
        if d > threshold * 0.6, t - lastSpike > 0.08 { lastSpike = t; onSpike?(d, quiet) }
        if quiet {
            // Во время печати начатый жест сбрасывается.
            taps = 0
        } else if d > threshold, armed, t - lastTap > 0.12, t - lastTap > 0.35 || d > tapPeak * 0.45 {
            if taps == 0 { firstTap = t }
            taps += 1
            lastTap = t
            armed = false
            tapPeak = d
        }
        if !armed { tapPeak = max(tapPeak, d) }
        if d < threshold * 0.4 {
            if calmSince == 0 { calmSince = t }
            if t - calmSince > 0.04 { armed = true }
        } else {
            calmSince = 0
        }
        if taps > 0, t - lastTap > 0.6 {
            let n = taps
            taps = 0
            // Больше трёх или растянуто дольше 2 с — это не стук, а тряска (ноутбук несут, ставят).
            if n <= 3, lastTap - firstTap < 2 { onGesture?(n) }
            else { onRejected?(n) }
        }
    }
}

/// Что делать на 1, 2 и 3 стука. Действия — музыка и быстрые действия модулей («Не спать», «Снимок»…).
@Observable final class Knocks {
    nonisolated deinit {}
    static let levelKey = "module.input.knock.level"

    /// Чувствительность распознавания: насколько сильным должен быть стук.
    enum Level: String, CaseIterable, Identifiable {
        case light, medium, high
        var id: String { rawValue }
        var title: String {
            switch self {
            case .light: String(localized: "Лёгкая")
            case .medium: String(localized: "Средняя")
            case .high: String(localized: "Высокая")
            }
        }
        var about: String {
            switch self {
            case .light: String(localized: "Только сильный стук")
            case .medium: String(localized: "Уверенный стук по корпусу или столу")
            case .high: String(localized: "Ловит и лёгкие стуки")
            }
        }
        /// Порог, g. Замер на MacBook Air M4: стук по корпусу 0,65–0,97 g, эхо 0,08–0,13 g, фон и печать до 0,07 g;
        /// прогон записи даёт ровно «1, 2, 3» при пороге 0,08–0,5 g.
        var threshold: Double {
            switch self {
            case .light: 0.5
            case .medium: 0.3
            case .high: 0.15
            }
        }
    }
    static let toastKey = "module.input.knock.toast"
    static func actionKey(_ n: Int) -> String { "module.input.knock.action\(n)" }
    static let defaults: [Int: String] = [1: "media.playPause", 2: "media.next", 3: "system.awake"]

    /// Шкала в настройках: текущая дрожь и последний жест.
    private(set) var level = 0.0
    private(set) var lastGesture: (count: Int, at: Date)?

    @ObservationIgnored private let sensor = MotionSensor()
    @ObservationIgnored private let detector = KnockDetector()
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Почему датчик сейчас на паузе: экран заблокирован, сеанс неактивен, Mac засыпает.
    private enum Pause { case locked, inactive, asleep }
    @ObservationIgnored private var pauses: Set<Pause> = []
    @ObservationIgnored private var sensorOn = false
    @ObservationIgnored private var meters = 0
    @ObservationIgnored private var log = Log.logger("knock")
    @ObservationIgnored private(set) var running = false

    static var available: Bool { MotionSensor.available }

    /// По умолчанию — средняя: на высокой ловились резкие нажатия клавиш и Mac, поставленный на стол.
    static var level: Level { Level(rawValue: UserDefaults.standard.string(forKey: levelKey) ?? "") ?? .medium }

    func configure(log: Logger) { self.log = log }

    func start() {
        guard !running, Self.available else { return }
        running = true
        detector.threshold = Self.level.threshold
        detector.onGesture = { [weak self] n in DispatchQueue.main.async { self?.gesture(n) } }
        detector.onLevel = { [weak self] l in DispatchQueue.main.async { self?.level = l } }
        let spikeLog = log
        detector.onRejected = { n in spikeLog.info("Стуки: \(n) подряд — не жест (больше трёх)") }
        detector.onSpike = { d, quiet in spikeLog.debug("Стуки: всплеск \(String(format: "%.3f", d), privacy: .public) g\(quiet ? " (печать)" : "", privacy: .public)") }
        let det = detector
        sensor.onSample = { s, t in det.feed(s, at: t) }
        pauses = []
        det.wantLevel(meters > 0)
        updateSensor()
        // Печать, щелчки и отдача трекпада тоже трясут корпус — на это время стуки не считаем.
        // flagsChanged — Shift, ⌘, ⌥, Fn: их нажатия тоже стучат по корпусу, а keyDown они не дают.
        let quietEvents: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
                                                  .rightMouseDown, .otherMouseDown, .pressure]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: quietEvents, handler: { e in
            det.quiet(for: e.type == .keyDown || e.type == .flagsChanged ? 0.35 : 0.3)
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: quietEvents, handler: { e in
            det.quiet(for: 0.3); return e
        }) { monitors.append(m) }
        Haptics.onTap = { det.quiet(for: 0.25) }
        // Пока экран заблокирован, сеанс неактивен или Mac спит, стучать некому — датчик выключаем.
        let ws = NSWorkspace.shared.notificationCenter
        let dist = DistributedNotificationCenter.default()
        observe(ws, NSWorkspace.willSleepNotification) { $0.pause(.asleep, true) }
        observe(ws, NSWorkspace.didWakeNotification) { k in
            // Сон без willSleep: датчик не останавливали — после сна свойства драйвера сброшены, будим заново.
            if k.sensorOn { k.sensor.rewake() }
            k.pause(.asleep, false)
        }
        observe(ws, NSWorkspace.sessionDidResignActiveNotification) { $0.pause(.inactive, true) }
        observe(ws, NSWorkspace.sessionDidBecomeActiveNotification) { $0.pause(.inactive, false) }
        observe(dist, Notification.Name("com.apple.screenIsLocked")) { $0.pause(.locked, true) }
        observe(dist, Notification.Name("com.apple.screenIsUnlocked")) { $0.pause(.locked, false) }
        // При выходе вернуть драйвер в покой.
        observe(NotificationCenter.default, NSApplication.willTerminateNotification) { $0.stop() }
        log.notice("Стуки: датчик запущен, порог \(String(format: "%.2f", self.detector.threshold), privacy: .public) g")
    }

    func stop() {
        guard running else { return }
        running = false
        sensor.stop()
        sensorOn = false
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        Haptics.onTap = nil
        for (c, o) in observers { c.removeObserver(o) }
        observers = []
        pauses = []
        level = 0
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor (Knocks) -> Void) {
        let o = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        observers.append((center, o))
    }

    private func pause(_ reason: Pause, _ on: Bool) {
        guard running else { return }
        if on { pauses.insert(reason) } else { pauses.remove(reason) }
        updateSensor()
    }

    /// Датчик работает, только когда стуки включены и паузы нет.
    private func updateSensor() {
        let want = running && pauses.isEmpty
        guard want != sensorOn else { return }
        sensorOn = want
        if want {
            // Фон до паузы устарел — начинаем распознавание заново.
            detector.reset()
            sensor.start()
        } else {
            sensor.stop()
        }
    }

    /// Шкала в настройках появилась или ушла: уровень шлём в главный поток только пока она видна.
    /// Уровень дрожи прямо от датчика — не зависит от того, видна ли шкала.
    var rawLevel: Double { running ? detector.currentLevel : 0 }

    func meterVisible(_ on: Bool) {
        meters = max(0, meters + (on ? 1 : -1))
        detector.wantLevel(meters > 0)
        if meters == 0 { level = 0 }
    }

    func setLevel(_ l: Level) {
        UserDefaults.standard.set(l.rawValue, forKey: Self.levelKey)
        detector.threshold = l.threshold
    }

    func debugGesture(_ n: Int) { gesture(n) }
    #if DEBUG
    func debugDump(_ path: String) -> Int { detector.dump(to: path) }
    #endif

    private func gesture(_ n: Int) {
        lastGesture = (n, Date())
        let id = UserDefaults.standard.string(forKey: Self.actionKey(n)) ?? Self.defaults[n] ?? ""
        guard let action = Self.actions.first(where: { $0.id == id }) else {
            log.info("Стуки: ×\(n) — ничего")
            return
        }
        log.notice("Стуки: ×\(n) → \(action.id, privacy: .public)")
        action.run()
        if UserDefaults.standard.object(forKey: Self.toastKey) as? Bool ?? true {
            // В острове — только что сделано, со значком действия.
            Toasts.shared.show(action.title, symbol: action.symbol, tint: ModuleColor.input.color)
        }
    }

    static func word(_ n: Int) -> String { n == 1 ? String(localized: "Стук") : n == 2 ? String(localized: "Два стука") : String(localized: "Три стука") }

    // MARK: Действия

    struct Action: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let run: () -> Void
    }

    /// Музыка — свои, остальное — быстрые действия включённых модулей.
    static var actions: [Action] {
        var list: [Action] = [
            Action(id: "media.playPause", title: String(localized: "Пауза / воспроизведение"), symbol: "playpause.fill") { mediaKey(16) },
            Action(id: "media.next", title: String(localized: "Следующий трек"), symbol: "forward.fill") { mediaKey(17) },
            Action(id: "media.previous", title: String(localized: "Предыдущий трек"), symbol: "backward.fill") { mediaKey(18) },
            Action(id: "media.mute", title: String(localized: "Выключить звук"), symbol: "speaker.slash.fill") { mediaKey(7) },
        ]
        if let reg = ModuleRegistry.shared {
            for m in reg.modules where m.descriptor.id != "input" && reg.isEnabled(m.descriptor.id) {
                for q in m.quickActions { list.append(Action(id: q.id, title: q.title, symbol: q.symbol, run: q.run)) }
            }
        }
        return list
    }

    /// Что эта команда меняет на экране в обучающем ролике.
    static func effect(_ id: String) -> KnockScene.Effect {
        switch id {
        case "media.playPause": .playPause
        case "media.next": .nextTrack
        case "media.previous": .previousTrack
        case "media.mute": .mute
        default: .other
        }
    }

    /// Медиаклавиша, как с клавиатуры (16 — Play, 17 — следующий, 18 — предыдущий, 7 — без звука).
    static func mediaKey(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (key << 16) | ((down ? 0xA : 0xB) << 8)
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// Настройки модуля «Стуки»: ролик с объяснением, под ним — команды и чувствительность.
struct KnockSettings: View {
    let knocks: Knocks
    @AppStorage(Knocks.toastKey) private var toast = true
    @State private var level = Knocks.level
    @State private var picks: [Int: String] = [:]

    private var on: Bool { ModuleRegistry.shared.isEnabled(KnockModule.id) }

    private func pick(_ n: Int) -> String {
        picks[n] ?? UserDefaults.standard.string(forKey: Knocks.actionKey(n)) ?? Knocks.defaults[n] ?? ""
    }

    var body: some View {
        // Без датчика рассказывать не о чем: причину показывает карточка состояния модуля.
        if Knocks.available {
            SettingsSection { KnockTutorial(scene: scene) }
            if on { controls }
        } else if !on {
            SettingsSection { Row(String(localized: "На этом Mac датчика движения нет")) { EmptyView() } }
        }
    }

    /// Ролик показывает команду, которая и правда сработает: два стука, а если на них ничего нет — другой жест.
    private var scene: KnockScene {
        for n in [2, 1, 3] {
            guard let a = Knocks.actions.first(where: { $0.id == pick(n) }) else { continue }
            return KnockScene(knocks: n, effect: Knocks.effect(a.id), title: a.title, symbol: a.symbol)
        }
        return KnockScene(title: String(localized: "Пауза / воспроизведение"))
    }

    @ViewBuilder private var controls: some View {
        SettingsSection(String(localized: "Команды")) {
            ForEach(1...3, id: \.self) { n in
                Row(Knocks.word(n)) {
                    EmptyView()
                } trailing: {
                    Picker("", selection: Binding(
                        get: { pick(n) },
                        set: { picks[n] = $0; UserDefaults.standard.set($0, forKey: Knocks.actionKey(n)) })) {
                        Text("Ничего").tag("")
                        ForEach(Knocks.actions) { a in Label(a.title, systemImage: a.symbol).tag(a.id) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
            }
            Row(String(localized: "Показывать, что сработало"), subtitle: String(localized: "Подпись в острове")) {
                EmptyView()
            } trailing: {
                Toggle("", isOn: $toast).toggleStyle(TintedToggleStyle()).labelsHidden()
            }
        }
        SettingsSection(String(localized: "Проверка")) {
            Row(String(localized: "Чувствительность"), subtitle: level.about) {
                EmptyView()
            } trailing: {
                Picker("", selection: $level) {
                    ForEach(Knocks.Level.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .onChange(of: level) { _, l in knocks.setLevel(l) }
            }
            KnockMeter(knocks: knocks, threshold: level.threshold, tint: Palette.accent)
                .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
        }
    }
}

/// Живая шкала дрожи с чертой порога и вспышкой распознанного жеста.
struct KnockMeter: View {
    let knocks: Knocks
    let threshold: Double
    let tint: Color

    var body: some View {
        let scale = 0.8
        let fresh = knocks.lastGesture.map { Date().timeIntervalSince($0.at) < 1.5 } ?? false
        HStack(spacing: Spacing.m) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.fillStrong)
                    Capsule().fill(knocks.level > threshold ? tint : tint.opacity(0.45))
                        .frame(width: g.size.width * min(knocks.level / scale, 1))
                        .animation(.easeOut(duration: 0.08), value: knocks.level)
                    Rectangle().fill(Palette.textPrimary).frame(width: 2)
                        .offset(x: g.size.width * min(threshold / scale, 1) - 1)
                }
            }
            .frame(height: 8)
            .onAppear { knocks.meterVisible(true) }
            .onDisappear { knocks.meterVisible(false) }
            Text(fresh ? Knocks.word(knocks.lastGesture!.count) : String(localized: "Постучи"))
                .font(Typo.caption.weight(.semibold))
                .foregroundStyle(fresh ? tint : Palette.textSecondary)
                .frame(width: 90, alignment: .trailing)
        }
    }
}
