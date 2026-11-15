import AppKit
import Core
import os

/// Таймер острова: обратный отсчёт с паузой, +1 мин, сигнал по окончании.
/// Конец хранится датой в UserDefaults — таймер переживает перезапуск приложения.
@Observable final class IslandTimer {
    enum State: Equatable {
        case idle
        case running(end: Date)
        case paused(remaining: TimeInterval)
        /// Время вышло, пользователь ещё не отметил.
        case finished
    }

    private(set) var state: State = .idle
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

    init(log: Logger) {
        self.log = log
        let d = UserDefaults.standard.double(forKey: Self.durationKey)
        if d > 0 { duration = d }
        restore()
    }

    var isActive: Bool { state != .idle }

    /// Сколько осталось сейчас.
    func remaining(at now: Date = Date()) -> TimeInterval {
        switch state {
        case .idle: duration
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
        case .idle: start()
        case .finished: break
        }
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
            start(seconds)
            duration = max(duration, 60)
        }
    }

    func stop() {
        state = .idle
        stopTick()
        save()
    }

    /// Отметить окончание («Готово»).
    func acknowledge() { stop() }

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
        state = .finished
        save()
        log.info("Таймер: время вышло")
        NSSound(named: "Glass")?.play()
        Haptics.tap()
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
