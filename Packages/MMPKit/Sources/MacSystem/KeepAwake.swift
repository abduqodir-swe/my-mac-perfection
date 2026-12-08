import AppKit
import Core
import IOKit.pwr_mgt
import Observation

/// «Не спать»: Mac не засыпает на время, пока работает приложение или пока занят процессор/сеть.
/// С переключателем «Экран тоже не гаснет» — не гаснет и экран, не включается заставка и экран не блокируется
/// (блокирует обычно заставка: её таймер не слушает запрет на сон дисплея, поэтому раз в 30 с говорим системе,
/// что пользователь здесь). Пока держит — чашка у челки.
@Observable final class KeepAwake {
    enum Mode: Equatable {
        case off
        /// До даты; nil — пока не выключат.
        case timed(Date?)
        case app(id: String, name: String)
        /// Пока процессор или сеть заняты; стихло на 5 минут — отпускает.
        case busy
    }

    static let screenKey = ModuleDefaults(moduleID: "system").key("awake.screen")
    static let defaultKey = ModuleDefaults(moduleID: "system").key("awake.default")

    private(set) var mode: Mode = .off
    var screen: Bool = UserDefaults.standard.bool(forKey: KeepAwake.screenKey) {
        didSet {
            UserDefaults.standard.set(screen, forKey: Self.screenKey)
            if mode != .off { assert() }
        }
    }
    /// С какой длительностью включается плиткой (минуты; 0 — пока не выключат).
    static var defaultMinutes: Int { UserDefaults.standard.object(forKey: defaultKey) as? Int ?? 60 }

    @ObservationIgnored let metrics: Metrics
    @ObservationIgnored private var assertion: IOPMAssertionID = 0
    /// «Пользователь здесь» — сбрасывает таймер заставки; живёт сам ~30 с, обновляем раньше.
    @ObservationIgnored private var activity: IOPMAssertionID = 0
    @ObservationIgnored private var poked: Date = .distantPast
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watchingMetrics = false
    @ObservationIgnored private var quietSince: Date?
    @ObservationIgnored var log: (String) -> Void = { _ in }
    private static let tint = ModuleColor.system.color

    init(metrics: Metrics) { self.metrics = metrics }

    var active: Bool { mode != .off }

    func start(_ m: Mode) {
        mode = m
        quietSince = nil
        assert()
        if case .busy = m, !watchingMetrics { metrics.retain(); watchingMetrics = true }
        if case .busy = m {} else if watchingMetrics { metrics.release(); watchingMetrics = false }
        if timer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        tick()
        log("system: не спать — \(describe)")
    }

    func startDefault() {
        let m = Self.defaultMinutes
        start(.timed(m > 0 ? Date().addingTimeInterval(TimeInterval(m * 60)) : nil))
    }

    func stop() {
        mode = .off
        release()
        timer?.invalidate()
        timer = nil
        if watchingMetrics { metrics.release(); watchingMetrics = false }
        IslandExtras.shared.setLive("system.awake", nil)
        log("system: не спать — выключено")
    }

    func toggle() { active ? stop() : startDefault() }

    /// Щелчок по сводке в острове: выкл → не спать → не спать и экран не гаснет → выкл.
    func cycle() {
        if !active {
            screen = false
            startDefault()
        } else if !screen {
            screen = true
            log("system: не спать — экран тоже")
        } else {
            stop()
        }
    }

    private func assert() {
        release()
        let type = (screen ? "PreventUserIdleDisplaySleep" : "PreventUserIdleSystemSleep") as CFString
        IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), "My Mac Perfection: keep awake" as CFString, &assertion)
        poked = .distantPast
        pokeIfNeeded()
    }

    /// Пока держим экран — не даём включиться заставке (а с ней и блокировке).
    private func pokeIfNeeded() {
        guard screen, mode != .off, Date().timeIntervalSince(poked) >= 25 else { return }
        // Экран заблокирован или дисплей спит: «пользователь здесь» включил бы его на экране блокировки.
        if Self.unattended {
            if activity != 0 { IOPMAssertionRelease(activity) }
            activity = 0
            return
        }
        poked = Date()
        IOPMAssertionDeclareUserActivity("My Mac Perfection: keep screen" as CFString, kIOPMUserActiveLocal, &activity)
    }

    /// Экран заблокирован, сеанс не на этом экране (сменили пользователя) или главный дисплей спит.
    private static var unattended: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if d["CGSSessionScreenIsLocked"] as? Bool == true { return true }
        return d["kCGSSessionOnConsoleKey"] as? Bool == false
    }

    private func release() {
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
        if activity != 0 { IOPMAssertionRelease(activity) }
        activity = 0
    }

    private func tick() {
        switch mode {
        case .off: return
        case let .timed(until):
            if let until, until <= Date() { stop(); return }
        case let .app(id, _):
            if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { stop(); return }
        case .busy:
            let busy = metrics.cpu > 0.15 || metrics.netIn + metrics.netOut > 150_000
            if busy { quietSince = nil } else if quietSince == nil { quietSince = Date() }
            if let q = quietSince, Date().timeIntervalSince(q) > 300 { stop(); return }
        }
        pokeIfNeeded()
        IslandExtras.shared.setLive("system.awake", IslandExtras.Live(symbol: "cup.and.saucer.fill", tint: Self.tint, text: shortText))
    }

    /// Справа от выреза: оставшееся время, ∞, «прил.» или «занят».
    var shortText: String {
        switch mode {
        case .off: return ""
        case let .timed(until):
            guard let until else { return "∞" }
            let s = max(Int(until.timeIntervalSinceNow), 0)
            return s >= 3600 ? String(format: "%d:%02d", s / 3600, (s % 3600) / 60) : String(format: "%d:%02d", s / 60, s % 60)
        case let .app(_, name): return String(name.prefix(5))
        case .busy: return String(localized: "занят")
        }
    }

    /// Строкой для меню.
    var describe: String {
        switch mode {
        case .off: return String(localized: "Выключено")
        case let .timed(until):
            guard let until else { return String(localized: "Пока не выключишь") }
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return String(localized: "До \(f.string(from: until))")
        case let .app(_, name): return String(localized: "Пока работает \(name)")
        case .busy: return String(localized: "Пока занят процессор или сеть")
        }
    }

    static let durations: [(String, Int)] = [(String(localized: "15 мин"), 15), (String(localized: "1 ч"), 60), (String(localized: "2 ч"), 120), (String(localized: "5 ч"), 300), ("∞", 0)]
}
