import AVFoundation
import Core
import Observation
import os

/// Один сеанс камеры: запись нового облика или проверка узнавания.
@Observable final class FaceScan: Identifiable {
    enum Mode { case enroll, test }
    enum Phase: Equatable { case starting, running, finished, failed(String) }

    let id = UUID()
    let mode: Mode
    private(set) var phase = Phase.starting
    private(set) var step = FaceEnrollment.Step.front
    private(set) var hint = FaceEnrollment.Hint.noFace
    private(set) var progress = 0.0
    private(set) var answer = FaceVerdict.Answer.looking
    private(set) var score: Float = 0
    private(set) var faces = 0
    /// Имя узнанного облика.
    private(set) var matched: String?

    @ObservationIgnored let camera = FaceCamera()
    @ObservationIgnored private let looks: [FaceLook]
    @ObservationIgnored private let onPrints: ([FacePrint]) -> Void
    @ObservationIgnored private var enrollment = FaceEnrollment()
    @ObservationIgnored private var verdict = FaceVerdict()
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var stats: [Float] = []
    @ObservationIgnored private let log = Log.logger("faceunlock")

    init(mode: Mode, looks: [FaceLook], onPrints: @escaping ([FacePrint]) -> Void = { _ in }) {
        self.mode = mode; self.looks = looks; self.onPrints = onPrints
    }

    func start() async {
        guard phase == .starting, !stopped else { return }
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

    func stop() {
        guard !stopped else { return }
        stopped = true
        camera.stop()
        // Только числа сходства: по ним подбираем порог.
        if mode == .test, !stats.isEmpty {
            let s = stats.sorted()
            let own = s.count { $0 >= FaceMatcher.threshold }, alien = s.count { $0 < FaceMatcher.stranger }
            log.notice("Проверка: кадров \(s.count), сходство мин \(s[0]), середина \(s[s.count / 2]), макс \(s[s.count - 1]); выше порога \(own), чужих \(alien)")
        }
    }

    private func take(_ f: FaceFrame) {
        guard phase == .running, !stopped else { return }
        faces = f.faces
        switch mode {
        case .enroll:
            hint = enrollment.add(f, at: ProcessInfo.processInfo.systemUptime)
            step = enrollment.step
            progress = enrollment.progress
            if enrollment.done {
                phase = .finished
                stop()
                onPrints(enrollment.prints)
            }
        case .test:
            let m = f.faces == 1 ? f.print.flatMap { FaceMatcher.best($0, in: looks) } : nil
            verdict.add(m?.score)
            if let m { stats.append(m.score) }
            let next = verdict.answer
            score = verdict.average
            if next != answer { log.notice("Проверка: \(String(describing: next), privacy: .public), сходство \(self.score), лиц \(f.faces)") }
            answer = next
            matched = answer == .you ? looks.first { $0.id == m?.look }?.name : nil
        }
    }
}

#if DEBUG
extension FaceScan {
    /// Состояние для проверки вида, без камеры.
    func pose(_ p: Phase, step s: FaceEnrollment.Step = .front, hint h: FaceEnrollment.Hint = .ok, progress g: Double = 0,
              answer a: FaceVerdict.Answer = .looking, score c: Float = 0, name: String? = nil) {
        phase = p; step = s; hint = h; progress = g; answer = a; score = c; matched = name; faces = 1; stopped = true
    }
}
#endif
