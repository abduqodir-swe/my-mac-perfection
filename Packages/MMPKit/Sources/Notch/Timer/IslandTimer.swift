import AppKit
import Core
import os

/// Таймер острова: обратный отсчёт с паузой, +1 мин, сигнал по окончании.
/// Конец хранится датой в UserDefaults — таймер переживает перезапуск приложения.
@Observable final class IslandTimer {
    nonisolated deinit {}
    enum State: Equatable {
        case idle
        case running(end: Date)
        case paused(remaining: TimeInterval)
        /// Время вышло, пользователь ещё не отметил.
        case finished
    }

    enum Mode: String { case simple, pomodoro }

    /// Этап помодоро.
    enum Phase: String {
        case focus, shortBreak, longBreak

        var title: String {
            switch self {
            case .focus: String(localized: "Фокус")
            case .shortBreak: String(localized: "Перерыв")
            case .longBreak: String(localized: "Длинный перерыв")
            }
        }
    }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?() } }
    }
    /// Состояние сменилось (старт, пауза, конец).
    @ObservationIgnored var onStateChange: (() -> Void)?
    var mode: Mode = .simple {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    /// Текущий (или следующий, если таймер стоит) этап помодоро.
    private(set) var phase: Phase = .focus
    /// Сколько фокусов пройдено в текущем цикле до длинного перерыва.
    private(set) var completed = 0
    /// Этап, который только что закончился, — для экрана «время вышло».
    private(set) var finishedPhase: Phase?
    /// Выбранная длительность (секунды) — с неё стартует таймер, её же показывает экран до запуска.
    var duration: TimeInterval = 25 * 60 {
        didSet { UserDefaults.standard.set(duration, forKey: Self.durationKey) }
    }
    /// Полная длительность текущего отсчёта — для кольца прогресса.
    private(set) var total: TimeInterval = 25 * 60
    /// Вызывается, когда время вышло.
    @ObservationIgnored var onFinish: (() -> Void)?

    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private let log: Logger

    static let durationKey = "module.notch.timer.duration"
    static let endKey = "module.notch.timer.end"
    static let totalKey = "module.notch.timer.total"
    static let pausedKey = "module.notch.timer.paused"
    static let modeKey = "module.notch.timer.mode"
    static let phaseKey = "module.notch.timer.phase"
    static let completedKey = "module.notch.timer.completed"
    static let focusKey = "module.notch.pomodoro.focus"
    static let shortKey = "module.notch.pomodoro.short"
    static let longKey = "module.notch.pomodoro.long"
    static let everyKey = "module.notch.pomodoro.every"
    static let autoNextKey = "module.notch.pomodoro.autoNext"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [focusKey: 25, shortKey: 5, longKey: 15, everyKey: 4, autoNextKey: false])
    }

    /// Сколько фокусов до длинного перерыва.
    var cycle: Int { max(UserDefaults.standard.integer(forKey: Self.everyKey), 1) }

    func minutes(_ p: Phase) -> Int {
        let key = switch p { case .focus: Self.focusKey; case .shortBreak: Self.shortKey; case .longBreak: Self.longKey }
        return max(UserDefaults.standard.integer(forKey: key), 1)
    }

    init(log: Logger) {
        self.log = log
        Self.registerDefaults()
        let d = UserDefaults.standard.double(forKey: Self.durationKey)
        if d > 0 { duration = d }
        let ud = UserDefaults.standard
        mode = Mode(rawValue: ud.string(forKey: Self.modeKey) ?? "") ?? .simple
        phase = Phase(rawValue: ud.string(forKey: Self.phaseKey) ?? "") ?? .focus
        completed = ud.integer(forKey: Self.completedKey)
        restore()
    }

    var isActive: Bool { state != .idle }

    /// Сколько осталось сейчас.
    func remaining(at now: Date = Date()) -> TimeInterval {
        switch state {
        case .idle: mode == .pomodoro ? Double(minutes(phase) * 60) : duration
        case .running(let end): max(end.timeIntervalSince(now), 0)
        case .paused(let r): r
        case .finished: 0
        }
    }

    /// Доля пройденного, 0…1.
    func progress(at now: Date = Date()) -> Double {
        guard total > 0 else { return 0 }
        return 1 - remaining(at: now) / total
    }

    // MARK: Управление

    func start(_ seconds: TimeInterval? = nil) {
        let d = seconds ?? duration
        guard d > 0 else { return }
        if seconds != nil { duration = d }
        begin(d)
    }

    /// Запуск отсчёта на `d` секунд, не трогая сохранённую длительность.
    private func begin(_ d: TimeInterval) {
        total = d
        run(until: Date().addingTimeInterval(d))
        log.info("Таймер: старт на \(Int(d)) с")
    }

    func pause() {
        guard case .running(let end) = state else { return }
        state = .paused(remaining: max(end.timeIntervalSinceNow, 0))
        stopTick()
        save()
    }

    func resume() {
        guard case .paused(let r) = state else { return }
        run(until: Date().addingTimeInterval(r))
    }

    func toggle() {
        switch state {
        case .running: pause()
        case .paused: resume()
        case .idle: mode == .pomodoro ? startPhase() : start()
        case .finished: break
        }
    }

    // MARK: Помодоро

    /// Самопроверка: этапы длиной в секунды вместо минут.
    @ObservationIgnored var debugSeconds: Double?

    /// Запустить текущий этап помодоро.
    func startPhase() {
        mode = .pomodoro
        finishedPhase = nil
        let d = debugSeconds ?? Double(minutes(phase) * 60)
        total = d
        run(until: Date().addingTimeInterval(d))
        log.info("Помодоро: \(self.phase.rawValue, privacy: .public) на \(Int(d)) с")
    }

    /// Пропустить этап: перейти к следующему (без сигнала) и сразу запустить его.
    func skipPhase() {
        guard mode == .pomodoro else { return }
        advance()
        startPhase()
    }

    /// Следующий этап: после фокуса — перерыв (каждый N-й длинный), после перерыва — фокус.
    private func advance() {
        switch phase {
        case .focus:
            completed += 1
            phase = completed >= cycle ? .longBreak : .shortBreak
        case .shortBreak:
            phase = .focus
        case .longBreak:
            phase = .focus
            completed = 0
        }
        savePomodoro()
    }

    private func savePomodoro() {
        UserDefaults.standard.set(phase.rawValue, forKey: Self.phaseKey)
        UserDefaults.standard.set(completed, forKey: Self.completedKey)
    }

    /// +N секунд к идущему таймеру (или новый отсчёт, если время уже вышло).
    func add(_ seconds: TimeInterval) {
        switch state {
        case .running(let end):
            total += seconds
            run(until: end.addingTimeInterval(seconds))
        case .paused(let r):
            total += seconds
            state = .paused(remaining: r + seconds)
            save()
        case .finished, .idle:
            // Короткий отсчёт «+N мин» — разовый: выбранная длительность (25 мин) остаётся прежней.
            guard seconds > 0 else { return }
            begin(seconds)
        }
    }

    /// Стоп. В помодоро — сброс цикла к первому фокусу.
    func stop() {
        state = .idle
        finishedPhase = nil
        if mode == .pomodoro {
            phase = .focus
            completed = 0
            savePomodoro()
        }
        stopTick()
        save()
    }

    /// Отметить окончание («Готово»). В помодоро цикл не сбрасывается — следующий этап ждёт старта.
    func acknowledge() {
        if mode == .pomodoro {
            state = .idle
            finishedPhase = nil
            save()
        } else {
            stop()
        }
    }

    // MARK: Внутреннее

    private func run(until end: Date) {
        state = .running(end: end)
        save()
        stopTick()
        // Раз в 0.25 с: только проверка окончания; цифры обновляет вид своим расписанием.
        tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        guard case .running(let end) = state, Date() >= end else { return }
        stopTick()
        if mode == .pomodoro {
            let ended = phase
            advance()
            log.info("Помодоро: закончился \(ended.rawValue, privacy: .public), дальше \(self.phase.rawValue, privacy: .public)")
            NSSound(named: ended == .focus ? "Glass" : "Hero")?.play()
            Haptics.tap()
            if UserDefaults.standard.bool(forKey: Self.autoNextKey) {
                startPhase()
                finishedPhase = ended
                onFinish?()
                return
            }
            finishedPhase = ended
        } else {
            log.info("Таймер: время вышло")
            NSSound(named: "Glass")?.play()
            Haptics.tap()
        }
        state = .finished
        save()
        onFinish?()
    }

    private func stopTick() {
        tick?.invalidate()
        tick = nil
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(total, forKey: Self.totalKey)
        switch state {
        case .running(let end):
            d.set(end.timeIntervalSince1970, forKey: Self.endKey); d.removeObject(forKey: Self.pausedKey)
        case .paused(let r):
            d.set(r, forKey: Self.pausedKey); d.removeObject(forKey: Self.endKey)
        case .idle, .finished:
            d.removeObject(forKey: Self.endKey); d.removeObject(forKey: Self.pausedKey)
        }
    }

    /// После перезапуска: идущий таймер продолжает, вышедший за это время — сразу «время вышло».
    private func restore() {
        let d = UserDefaults.standard
        total = d.double(forKey: Self.totalKey)
        if total <= 0 { total = duration }
        if let r = d.object(forKey: Self.pausedKey) as? Double {
            state = .paused(remaining: r)
        } else if let e = d.object(forKey: Self.endKey) as? Double {
            let end = Date(timeIntervalSince1970: e)
            if end > Date() {
                run(until: end)
            } else {
                if mode == .pomodoro {
                    let ended = phase
                    advance()
                    finishedPhase = ended
                }
                state = .finished
                save()
            }
        }
    }

    /// Отключение модуля: отсчёт не держим (дата конца сохранена — при включении продолжится).
    func suspend() { stopTick() }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
