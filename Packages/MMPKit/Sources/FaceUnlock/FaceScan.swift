import AVFoundation
import Core
import Observation
import os

/// Один сеанс камеры: запись нового облика или проверка узнавания.
@Observable final class FaceScan: Identifiable {
    nonisolated deinit {}
    enum Mode { case enroll, test }
    enum Phase: Equatable { case starting, running, finished, failed(String) }

    let id = UUID()
    let mode: Mode
    private(set) var phase = Phase.starting
    private(set) var hint = FaceEnrollment.Hint.ok
    private(set) var lit = [Bool](repeating: false, count: FaceEnrollment.ticks)
    private(set) var target: Set<Int> = []
    /// Куда повернуть голову; nil — смотреть прямо.
    private(set) var way: FaceWay?
    private(set) var aim = CGPoint.zero
    /// Круг почти полный и дальше не идёт: можно закончить так.
    private(set) var canFinish = false
    private(set) var gate = FaceGate.State.looking
    private(set) var score: Float = 0
    /// Что видит проверка — строкой, для dev-окна.
    private(set) var reading = ""

    /// Сеанс прервали: экран заперт, модуль выключен или запись затянулась.
    private(set) var cancelled = false
    /// Открытый сейчас сеанс — чтобы остановить его вместе с модулем.
    @ObservationIgnored private(set) static weak var current: FaceScan?
    /// Дольше запись не живёт: Touch ID спрашивали в её начале.
    private static let longest = 120.0

    @ObservationIgnored let camera = FaceCamera()
    @ObservationIgnored private var lockObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let onPrints: ([FacePrint], Double?, String?) -> Void
    @ObservationIgnored private var enrollment = FaceEnrollment()
    @ObservationIgnored private var hintAsked: (hint: FaceEnrollment.Hint, since: Double) = (.ok, 0)
    @ObservationIgnored private var movedAt = 0.0
    @ObservationIgnored private var check: FaceGate
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var stats: [Float] = []
    @ObservationIgnored private let log = Log.logger("faceunlock")

    init(mode: Mode, looks: [FaceLook], attention: Bool = true, onPrints: @escaping ([FacePrint], Double?, String?) -> Void = { _, _, _ in }) {
        self.mode = mode; self.onPrints = onPrints
        check = FaceGate(looks: looks, attention: attention)
    }

    func start() async {
        guard phase == .starting, !stopped else { return }
        Self.current = self
        lockObserver = DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longest) { [weak self] in
            if let self, self.phase != .finished { self.cancel() }
        }
        do {
            // Модель грузится доли секунды — не на главном потоке.
            let engine = try await Task.detached(priority: .userInitiated) { try FaceEngine() }.value
            guard !stopped else { return }
            try await camera.start { [weak self] px in
                guard let f = try? engine.analyze(px) else { return }
                Task { @MainActor in self?.take(f) }
            }
            guard !stopped else { camera.stop(); return }
            phase = .running
        } catch FaceCamera.Failure.noCamera {
            phase = .failed(String(localized: "Камера не найдена."))
        } catch FaceEngine.Failure.noModel {
            phase = .failed(String(localized: "Нет файла модели. Переустанови приложение."))
        } catch {
            phase = .failed(String(localized: "Камера не включилась: \(error.localizedDescription)"))
            log.error("Камера: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Прервать без результата; окно закроется само.
    func cancel() {
        guard !stopped else { return }
        stop()
        cancelled = true
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if let lockObserver { DistributedNotificationCenter.default().removeObserver(lockObserver) }
        lockObserver = nil
        camera.stop()
        // Только числа сходства: по ним подбираем порог.
        if mode == .test, !stats.isEmpty {
            let s = stats.sorted()
            let own = s.count { $0 >= FaceMatcher.threshold }, alien = s.count { $0 < FaceMatcher.stranger }
            log.notice("Проверка: кадров \(s.count), сходство мин \(s[0]), середина \(s[s.count / 2]), макс \(s[s.count - 1]); выше порога \(own), чужих \(alien)")
        }
    }

    func finish() {
        guard phase == .running, mode == .enroll, !stopped, enrollment.enough else { return }
        // Уведомление о блокировке могло ещё не дойти.
        guard !FaceLock.isLocked else { cancel(); return }
        phase = .finished
        lit = lit.map { _ in true }
        target = []
        aim = .zero
        stop()
        log.notice("Запись: отпечатков \(self.enrollment.prints.count), делений \(self.enrollment.count), знаки \(self.enrollment.signs, privacy: .public)")
        onPrints(enrollment.prints, enrollment.eyes, camera.id)
    }

    /// Замечание показываем, только если оно держится: на одном плохом кадре текст не должен мигать.
    private func say(_ h: FaceEnrollment.Hint, _ now: Double) {
        if h != hintAsked.hint { hintAsked = (h, now) }
        if h == .ok || now - hintAsked.since > 0.5 { hint = h }
    }

    private func take(_ f: FaceFrame) {
        guard phase == .running, !stopped else { return }
        switch mode {
        case .enroll:
            let now = ProcessInfo.processInfo.systemUptime
            say(enrollment.add(f, at: now), now)
            let was = lit
            lit = enrollment.lit
            // Сглаживаем: одиночный кривой кадр линии не дёргает.
            let to = enrollment.aim
            aim = CGPoint(x: aim.x + (to.x - aim.x) * 0.35, y: aim.y + (to.y - aim.y) * 0.35)
            way = enrollment.way
            target = enrollment.target
            if was != lit || enrollment.isFront { movedAt = now }
            canFinish = enrollment.enough && now - movedAt > 4
            if enrollment.done { finish() }
        case .test:
            let next = check.add(f, at: ProcessInfo.processInfo.systemUptime)
            score = check.verdict.average
            if let last = check.verdict.scores.last { stats.append(last) }
            let live = check.liveness
            reading = "глаза \(Int(f.eyes * 100)) · \(Int(f.yaw))°/\(Int(f.pitch))°" + (live.blinked ? " · моргнул" : "") + (live.deep ? " · объём" : "") + (f.framed ? " · рамка" : "")
            if next != gate {
                log.notice("Проверка: \(String(describing: next), privacy: .public), сходство \(self.score), лиц \(f.faces), \(self.reading, privacy: .public)")
            }
            gate = next
        }
    }
}

#if DEBUG
extension FaceScan {
    /// Состояние для проверки вида, без камеры.
    func pose(_ p: Phase, hint h: FaceEnrollment.Hint = .ok, lit n: Range<Int> = 0 ..< 0, way w: FaceWay? = nil, aim a: CGPoint = .zero,
              gate v: FaceGate.State = .looking, score c: Float = 0) {
        phase = p; hint = h; way = w; aim = a; gate = v; score = c; stopped = true
        lit = lit.indices.map(n.contains)
        target = w.map { w in Set((-3 ... 3).map { (w.rawValue * 6 + $0 + 48) % 48 }.filter { !lit[$0] }) } ?? []
    }
}
#endif
