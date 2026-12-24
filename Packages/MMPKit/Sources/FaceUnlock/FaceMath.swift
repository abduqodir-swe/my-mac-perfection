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
    /// Насколько у человека обычно открыты глаза; nil — запись старая.
    var eyes: Double?
    /// Камера, которой записали: другой внешней камере при разблокировке не верим.
    var camera: String?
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
    /// Кончик носа в осях лица, в долях расстояния от глаз до рта: вправо по снимку от середины глаз и вниз от их линии.
    var noseX = 0.0
    var noseY = 0.0
    /// Насколько открыты глаза: высота к ширине.
    var eyes = 0.0
    /// Вокруг лица видна рамка: телефон, лист, экран.
    var framed = false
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

/// Куда повернуть голову. По часовой стрелке от верха, глазами смотрящего на экран.
nonisolated enum FaceWay: Int, CaseIterable, Sendable {
    case up, upRight, right, downRight, down, downLeft, left, upLeft
}

/// Запись лица: сначала прямо, потом голова идёт по кругу, и пройденные деления кольца загораются.
nonisolated struct FaceEnrollment: Sendable {
    enum Hint: Equatable, Sendable { case ok, noFace, manyFaces, closer, dark, straight, back, stranger }

    static let ticks = 48
    static let frontCount = 6
    /// Кадры подряд почти одинаковы: отпечаток берём не чаще.
    static let gap = 0.12
    /// Насколько повернуть голову, чтобы деление зачлось. Вверх и вниз голова ходит меньше, чем вбок.
    static let turn = CGSize(width: 13, height: 8)

    private(set) var lit = [Bool](repeating: false, count: ticks)
    private(set) var prints: [FacePrint] = []
    /// Куда сейчас смотрит голова: 1 — ровно столько, сколько нужно. x вправо, y вверх, как в зеркале.
    private(set) var aim = CGPoint.zero
    private var front: [FaceFrame] = []
    private var base = FaceFrame()
    private var across = Sign(), along = Sign()
    private var lastTick = 0
    private var last = -Double.infinity

    /// Обычная открытость глаз — по кадрам, где человек смотрит прямо.
    var eyes: Double? {
        let e = front.map(\.eyes).filter { $0 > 0 }.sorted()
        return e.isEmpty ? nil : e[e.count / 2]
    }

    var isFront: Bool { front.count < Self.frontCount }
    var done: Bool { !isFront && !lit.contains(false) }
    var count: Int { lit.count { $0 } }
    /// Три четверти круга уже хватает, если дальше голова не поворачивается.
    var enough: Bool { count >= Self.ticks * 3 / 4 }

    /// Ближайшее незажжённое место по ходу часовой стрелки; nil — круг ещё не начат или уже закончен.
    var way: FaceWay? {
        guard !isFront, let next = (0 ..< Self.ticks).map({ (lastTick + $0) % Self.ticks }).first(where: { !lit[$0] }) else { return nil }
        // Середина оставшегося промежутка, но не дальше соседнего направления: иначе подсказка убегает вперёд.
        var n = 0
        while n < 5, !lit[(next + n) % Self.ticks] { n += 1 }
        return FaceWay(rawValue: Int((Double(next + (n - 1) / 2) / 6).rounded()) % 8)
    }

    /// Деления, к которым зовёт подсказка.
    var target: Set<Int> {
        guard let way else { return [] }
        return Set((-3 ... 3).map { (way.rawValue * 6 + $0 + Self.ticks) % Self.ticks }.filter { !lit[$0] })
    }

    mutating func add(_ f: FaceFrame, at t: Double) -> Hint {
        guard !done else { return .ok }
        guard f.faces > 0 else { return .noFace }
        guard f.faces == 1 else { return .manyFaces }
        guard f.size >= 0.22 else { return .closer }
        // Повёрнутое лицо система всегда оценивает ниже.
        guard f.quality >= (isFront ? 0.12 : 0.05), let print = f.print else { return .dark }
        return isFront ? addFront(f, print, t) : addTurn(f, print, t)
    }

    private mutating func addFront(_ f: FaceFrame, _ print: FacePrint, _ t: Double) -> Hint {
        guard abs(f.yaw) < 12, abs(f.pitch) < 28, abs(f.roll) < 18 else { return .straight }
        if isStranger(print) { return .stranger }
        guard t - last >= Self.gap else { return .ok }
        last = t
        front.append(f)
        prints.append(print)
        // Камера стоит ниже или выше глаз, поэтому «прямо» у каждого своё: повороты считаем от него.
        if !isFront {
            func mid(_ k: KeyPath<FaceFrame, Double>) -> Double { front.map { $0[keyPath: k] }.sorted()[front.count / 2] }
            base.yaw = mid(\.yaw); base.pitch = mid(\.pitch); base.noseX = mid(\.noseX); base.noseY = mid(\.noseY)
        }
        return .ok
    }

    private mutating func addTurn(_ f: FaceFrame, _ print: FacePrint, _ t: Double) -> Hint {
        aim = aim(f)
        guard hypot(aim.x, aim.y) >= 1, across.sign != nil || along.sign != nil else { return .ok }
        if abs(f.yaw - base.yaw) > 45 || abs(f.pitch - base.pitch) > 35 { return .back }
        // Весь круг — один человек: подменить лицо посреди записи нельзя.
        if isStranger(print) { return .stranger }
        let turns = atan2(aim.x, aim.y) / (2 * .pi)
        let at = (Int((turns * Double(Self.ticks)).rounded()) + Self.ticks) % Self.ticks
        let fresh = (-2 ... 2).map { (at + $0 + Self.ticks) % Self.ticks }.filter { !lit[$0] }
        guard !fresh.isEmpty else { return .ok }
        // Без отпечатка деление не загорается: зелёное — значит, и правда записано.
        guard t - last >= Self.gap else { return .ok }
        last = t
        prints.append(print)
        fresh.forEach { lit[$0] = true }
        lastTick = at
        return .ok
    }

    private func isStranger(_ p: FacePrint) -> Bool {
        prints.prefix(Self.frontCount).map(p.similarity).max().map { $0 < 0.3 } ?? false
    }

    /// Угол берём у системы: он ровный. Но какой знак у «вправо» и «вверх», она не обещает, поэтому один раз
    /// узнаём его по кончику носа и дальше не меняем: у почти прямой головы нос дрожит, и сторона бы прыгала.
    private mutating func aim(_ f: FaceFrame) -> CGPoint {
        let yaw = f.yaw - base.yaw, pitch = f.pitch - base.pitch
        // В незеркальном кадре нос уходит влево, когда человек поворачивается вправо.
        let right = base.noseX - f.noseX, up = base.noseY - f.noseY
        if abs(yaw) > 6 { across.learn(yaw * right, enough: 0.8) }
        // Наклон учим, только пока голова не повёрнута вбок.
        if abs(pitch) > 4, abs(yaw) < 10 { along.learn(pitch * up, enough: 0.35) }
        // Пока знак не выучен, сторону берём у носа, но не дальше, чем повернулась голова: около нуля это ноль, без скачка.
        func guess(_ nose: Double, _ angle: Double) -> Double { nose < 0 ? -min(-nose, abs(angle)) : min(nose, abs(angle)) }
        let x = yaw / Self.turn.width, y = pitch / Self.turn.height
        return CGPoint(x: across.sign.map { $0 * x } ?? guess(right / 0.11, x), y: along.sign.map { $0 * y } ?? guess(up / 0.055, y))
    }

    /// Знак угла: копим совпадения угла и сдвига носа, пока их не хватит, и запоминаем.
    private struct Sign: Sendable {
        private(set) var sign: Double?
        private var sum = 0.0
        private var seen = 0
        mutating func learn(_ v: Double, enough: Double) {
            guard sign == nil, v.isFinite else { return }
            sum += v
            seen += 1
            if seen >= 3, abs(sum) >= enough { sign = sum > 0 ? 1 : -1 }
        }
    }

    /// Выученные знаки — для журнала.
    var signs: String { "\(across.sign.map { $0 > 0 ? "+" : "-" } ?? "?")\(along.sign.map { $0 > 0 ? "+" : "-" } ?? "?")" }
}
