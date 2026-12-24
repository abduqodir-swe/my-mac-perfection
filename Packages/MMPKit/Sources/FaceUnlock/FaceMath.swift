import CoreGraphics
import Foundation

/// Числовой отпечаток лица: направление в пространстве из 128 чисел (длина всегда 1). Фото по нему не восстановить.
public nonisolated struct FacePrint: Codable, Equatable, Sendable {
    let v: [Float]

    init?(_ raw: [Float]) {
        let n = raw.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard n.isFinite, n > 1e-6 else { return nil }
        v = raw.map { $0 / n }
    }

    /// Сходство: 1 — одно и то же лицо, около 0 — чужие.
    func similarity(_ o: FacePrint) -> Float {
        guard v.count == o.v.count else { return -1 }
        var s: Float = 0
        for i in v.indices { s += v[i] * o.v[i] }
        return s
    }
}

/// Облик: одно лицо в одном виде (с бородой, в очках). Человеку можно записать несколько.
public nonisolated struct FaceLook: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    var name: String
    var enabled = true
    var created = Date()
    var prints: [FacePrint]
}

/// Выравнивание: глаза, нос и углы рта ставятся на места, к которым модель привыкла при обучении.
nonisolated enum FaceAlign {
    static let side = 112
    /// Левый (на снимке) глаз, правый глаз, нос, левый и правый углы рта. Точки шаблона модели считаются сверху
    /// от центра пикселя, здесь они переведены в координаты CoreImage: начало снизу слева.
    static let template: [CGPoint] = [
        (38.2946, 51.6963), (73.5318, 51.5014), (56.0252, 71.7366), (41.5493, 92.3655), (70.7299, 92.2041),
    ].map { CGPoint(x: $0.0 + 0.5, y: Double(side) - ($0.1 + 0.5)) }

    /// Сдвиг, поворот и масштаб (без перекоса), которые точнее всего переводят точки лица в шаблон.
    static func transform(from p: [CGPoint], to q: [CGPoint] = template) -> CGAffineTransform? {
        guard p.count == q.count, p.count >= 2 else { return nil }
        let n = CGFloat(p.count)
        let pc = CGPoint(x: p.reduce(0) { $0 + $1.x } / n, y: p.reduce(0) { $0 + $1.y } / n)
        let qc = CGPoint(x: q.reduce(0) { $0 + $1.x } / n, y: q.reduce(0) { $0 + $1.y } / n)
        var dot: CGFloat = 0, cross: CGFloat = 0, size: CGFloat = 0
        for (s, t) in zip(p, q) {
            let sx = s.x - pc.x, sy = s.y - pc.y, tx = t.x - qc.x, ty = t.y - qc.y
            dot += sx * tx + sy * ty
            cross += sx * ty - sy * tx
            size += sx * sx + sy * sy
        }
        guard size > 1 else { return nil }
        let a = dot / size, b = cross / size
        guard a * a + b * b > 1e-6 else { return nil }
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: qc.x - a * pc.x + b * pc.y, ty: qc.y - b * pc.x - a * pc.y)
    }
}

/// Что камера увидела в одном кадре. Углы в градусах.
nonisolated struct FaceFrame: Sendable {
    var faces = 0
    var yaw = 0.0
    var pitch = 0.0
    var roll = 0.0
    /// Высота лица в долях высоты кадра.
    var size = 0.0
    /// Оценка снимка системой: свет, резкость, поза. 0…1.
    var quality: Float = 0
    var print: FacePrint?
}

nonisolated enum FaceMatcher {
    /// Выше — считаем лицо своим. Запас над порогом авторов модели (0,363): он подобран поровну под оба вида ошибок,
    /// а нам пустить чужого хуже, чем не узнать своего.
    static let threshold: Float = 0.5
    /// Ниже — точно чужой, между порогами — «не уверен».
    static let stranger: Float = 0.363

    struct Match: Equatable, Sendable {
        let look: UUID
        let score: Float
    }

    /// Лучший облик. Сходство с обликом — среднее трёх самых близких отпечатков: один случайно похожий не решает.
    static func best(_ p: FacePrint, in looks: [FaceLook]) -> Match? {
        looks.filter { $0.enabled && !$0.prints.isEmpty }.map { look in
            let top = look.prints.map(p.similarity).sorted(by: >).prefix(3)
            return Match(look: look.id, score: top.reduce(0, +) / Float(top.count))
        }.max { $0.score < $1.score }
    }
}

/// Решение по нескольким кадрам подряд: один удачный кадр ничего не открывает.
nonisolated struct FaceVerdict: Sendable {
    enum Answer: Equatable, Sendable { case looking, you, unsure, stranger }
    static let window = 6
    static let need = 4
    private(set) var scores: [Float] = []

    /// nil — лица в кадре нет или их несколько: копим заново.
    mutating func add(_ score: Float?) {
        guard let score else { scores = []; return }
        scores.append(score)
        if scores.count > Self.window { scores.removeFirst() }
    }

    var average: Float { scores.isEmpty ? 0 : scores.reduce(0, +) / Float(scores.count) }

    var answer: Answer {
        guard scores.count >= Self.need else { return .looking }
        if scores.filter({ $0 >= FaceMatcher.threshold }).count >= Self.need { return .you }
        if scores.filter({ $0 < FaceMatcher.stranger }).count >= Self.need { return .stranger }
        return .unsure
    }
}

/// Запись лица: прямо, в одну сторону, в другую и с наклоном. Какая сторона первая — неважно.
nonisolated struct FaceEnrollment: Sendable {
    enum Step: Int, CaseIterable, Sendable { case front, side, otherSide, tilt }
    enum Hint: Equatable, Sendable {
        case ok, noFace, manyFaces, closer, dark, straight, turnMore, turnLess, otherWay, tiltMore, tiltLess, stranger
    }

    static let perStep = 5
    /// Кадры подряд почти одинаковы: берём не чаще.
    static let gap = 0.15

    private(set) var step = Step.front
    private(set) var prints: [FacePrint] = []
    private(set) var done = false
    private var inStep = 0
    private var front: [FacePrint] = []
    /// Камера стоит ниже или выше глаз, поэтому «прямо» у каждого своё: остальные позы считаем от него.
    private var yaws: [Double] = [], pitches: [Double] = []
    private var side = 0.0
    private var last = -Double.infinity

    var progress: Double { done ? 1 : Double(step.rawValue * Self.perStep + inStep) / Double(Step.allCases.count * Self.perStep) }

    mutating func add(_ f: FaceFrame, at t: Double) -> Hint {
        guard !done else { return .ok }
        guard f.faces > 0 else { return .noFace }
        guard f.faces == 1 else { return .manyFaces }
        guard f.size >= 0.22 else { return .closer }
        guard f.quality >= 0.12, let print = f.print else { return .dark }
        if let hint = pose(f) { return hint }
        // Все позы — одного человека: подменить лицо посреди записи нельзя.
        if let near = front.map(print.similarity).max(), near < 0.3 { return .stranger }
        guard t - last >= Self.gap else { return .ok }
        last = t
        prints.append(print)
        if step == .front { front.append(print); yaws.append(f.yaw); pitches.append(f.pitch) }
        if step == .side, inStep == 0 { side = f.yaw - mid(yaws) }
        inStep += 1
        if inStep == Self.perStep {
            inStep = 0
            if let next = Step(rawValue: step.rawValue + 1) { step = next } else { done = true }
        }
        return .ok
    }

    /// Подходит ли поза шагу; nil — да.
    private func pose(_ f: FaceFrame) -> Hint? {
        let dy = f.yaw - mid(yaws), dp = f.pitch - mid(pitches)
        switch step {
        case .front:
            return abs(f.yaw) < 12 && abs(f.pitch) < 28 && abs(f.roll) < 18 ? nil : .straight
        case .side:
            // Сторону запоминаем по первому кадру и дальше ждём её же.
            if inStep > 0, dy * side < 0 { return .turnMore }
            return abs(dy) < 12 ? .turnMore : (abs(dy) > 40 ? .turnLess : nil)
        case .otherSide:
            if dy * side > 0, abs(dy) >= 8 { return .otherWay }
            return abs(dy) < 12 ? .turnMore : (abs(dy) > 40 ? .turnLess : nil)
        case .tilt:
            if abs(dy) > 18 { return .straight }
            return abs(dp) < 7 ? .tiltMore : (abs(dp) > 28 ? .tiltLess : nil)
        }
    }

    private func mid(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.sorted()[a.count / 2] }
}
