import CoreGraphics
import Foundation

/// Смотрит ли человек на экран: глаза открыты и голова не отвёрнута.
nonisolated struct FaceAttention: Sendable {
    enum State: Equatable, Sendable { case watching, closed, away }
    /// Глаз, прикрытый сильнее, чем до этой доли обычного, — закрыт.
    static let shut = 0.5
    /// Если обычную открытость не записали: ниже этого глаз закрыт почти у всех.
    static let shutUnknown = 0.11

    private var last: [State] = []

    static func of(_ f: FaceFrame, usual: Double?) -> State {
        if abs(f.yaw) > 22 || abs(f.pitch) > 26 { return .away }
        return f.eyes < (usual.map { $0 * shut } ?? shutUnknown) ? .closed : .watching
    }

    /// Судим по пяти кадрам: моргание вниманию не мешает.
    mutating func add(_ s: State?) -> State? {
        guard let s else { last = []; return nil }
        last.append(s)
        if last.count > 5 { last.removeFirst() }
        for k in [State.watching, .closed, .away] where last.count(where: { $0 == k }) >= 3 { return k }
        return nil
    }
}

/// Живое лицо или снимок. Снимок выдаёт рамка вокруг лица (край телефона, лист). Живого — моргание
/// или объём: при повороте головы кончик носа обгоняет глаза, а на плоском снимке стоит на месте.
nonisolated struct FaceLiveness: Sendable {
    enum State: Equatable, Sendable { case unknown, alive, photo }

    private struct Sample: Sendable { let t, yaw, pitch, nose, eyes: Double }
    private var samples: [Sample] = []
    private var framed: [Double] = []
    private var usual: Double?
    private var shutAt: Double?
    private(set) var blinked = false
    private(set) var deep = false

    /// Сколько помним, с.
    private static let memory = 4.0

    var state: State { framed.count >= 2 ? .photo : (blinked || deep ? .alive : .unknown) }

    /// Лицо пропало — всё сначала: за это время его могли подменить.
    mutating func reset() { self = FaceLiveness(framed: framed) }

    init() {}
    private init(framed: [Double]) { self.framed = framed }

    mutating func add(_ f: FaceFrame, at t: Double) {
        framed.removeAll { t - $0 > Self.memory }
        if f.framed { framed.append(t) }
        samples.removeAll { t - $0.t > Self.memory }
        samples.append(Sample(t: t, yaw: f.yaw, pitch: f.pitch, nose: f.noseX, eyes: f.eyes))
        blink(f, t)
        if !deep { deep = isDeep }
    }

    /// Моргнул: глаза закрылись и быстро открылись, а голова в это время стояла. Кивок глаза «прикрывает» тоже.
    private mutating func blink(_ f: FaceFrame, _ t: Double) {
        let near = samples.filter { t - $0.t < 0.7 }
        let still = (near.map(\.yaw).max() ?? 0) - (near.map(\.yaw).min() ?? 0) < 5
            && (near.map(\.pitch).max() ?? 0) - (near.map(\.pitch).min() ?? 0) < 6
        let open = samples.map(\.eyes).sorted()
        // Обычная открытость — верхняя четверть последних секунд.
        guard samples.count >= 6 else { return }
        let usual = open[open.count * 3 / 4]
        guard usual > 0.12 else { return }
        if f.eyes < usual * 0.62 {
            if shutAt == nil { shutAt = t }
        } else if f.eyes > usual * 0.8, let from = shutAt {
            shutAt = nil
            if t - from < 0.6, still { blinked = true }
        }
    }

    /// Нос сдвигается вместе с поворотом — лицо объёмное. Сдвиг мерим наклоном прямой «угол → нос» по всем кадрам:
    /// дрожание точек её почти не меняет.
    private var isDeep: Bool {
        guard samples.count >= 12 else { return false }
        let n = Double(samples.count)
        let my = samples.reduce(0) { $0 + $1.yaw } / n, mn = samples.reduce(0) { $0 + $1.nose } / n
        var yy = 0.0, nn = 0.0, yn = 0.0
        for s in samples {
            yy += (s.yaw - my) * (s.yaw - my); nn += (s.nose - mn) * (s.nose - mn); yn += (s.yaw - my) * (s.nose - mn)
        }
        let spread = (samples.map(\.yaw).max() ?? 0) - (samples.map(\.yaw).min() ?? 0)
        guard spread >= 7, yy > 0, nn > 0 else { return false }
        return abs(yn / (yy * nn).squareRoot()) > 0.8 && abs(yn / yy) > 0.004
    }

    /// Рамка вокруг лица: четырёхугольник держит лицо внутри и виден целиком, в том числе ниже подбородка.
    /// Картину или окно за спиной снизу закрывают шея и плечи — их нижнего края под лицом не видно.
    static func isFrame(_ c: [CGPoint], around face: CGRect) -> Bool {
        guard c.count == 4, c.allSatisfy({ (0.005 ... 0.995).contains($0.x) && (0.005 ... 0.995).contains($0.y) }) else { return false }
        let xs = c.map(\.x), ys = c.map(\.y)
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        guard box.contains(face.insetBy(dx: face.width * 0.1, dy: face.height * 0.1)) else { return false }
        return box.minY < face.minY - face.height * 0.05 && box.height < face.height * 3.4 && box.width < face.width * 3.4
    }
}

/// Все проверки вместе: свой ли это, смотрит ли, живой ли. Одна на проверку в настройках и на разблокировку.
nonisolated struct FaceGate: Sendable {
    enum State: Equatable, Sendable { case looking, stranger, unsure, photo, closed, away, waiting, open }

    /// Лицо мельче — человек далеко: за Mac сидит не он.
    static let near = 0.18

    let looks: [FaceLook]
    let attention: Bool
    /// Видели хоть одно лицо: поиск был не впустую.
    private(set) var sawFace = false
    private(set) var state = State.looking
    private(set) var verdict = FaceVerdict()
    private(set) var liveness = FaceLiveness()
    private var watch = FaceAttention()

    init(looks: [FaceLook], attention: Bool) { self.looks = looks; self.attention = attention }

    @discardableResult
    mutating func add(_ f: FaceFrame, at t: Double) -> State {
        let close = f.faces > 0 && f.size >= Self.near
        sawFace = sawFace || close
        let match = f.faces == 1 && close ? f.print.flatMap { FaceMatcher.best($0, in: looks) } : nil
        verdict.add(match?.score)
        guard let match else {
            liveness.reset()
            _ = watch.add(nil)
            state = .looking
            return state
        }
        // Живым должен быть именно хозяин: чужой мог моргнуть и подставить его фото.
        if match.score < FaceMatcher.stranger { liveness.reset() }
        if match.score >= FaceMatcher.threshold { liveness.add(f, at: t) }
        let usual = looks.first { $0.id == match.look }?.eyes
        let gaze = watch.add(FaceAttention.of(f, usual: usual))
        state = decide(gaze)
        return state
    }

    private func decide(_ gaze: FaceAttention.State?) -> State {
        // Рамка важнее всего: на снимке хозяина лицо тоже «своё».
        if liveness.state == .photo { return .photo }
        switch verdict.answer {
        case .looking: return .looking
        case .stranger: return .stranger
        case .unsure: return .unsure
        case .you: break
        }
        if attention {
            switch gaze {
            case .watching: break
            case .closed: return .closed
            case .away: return .away
            case nil: return .looking
            }
        }
        return liveness.state == .alive ? .open : .waiting
    }
}
