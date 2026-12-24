import Core
import SwiftUI

/// Лицо из точек. Пока ищет — объёмное, поворачивается, сверху вниз идёт луч. Узнал — те же точки
/// собираются в галочку; не узнал — краснеют и качают головой. Чистый расчёт: время → точки.
nonisolated struct FaceDots: Sendable {
    struct Dot: Equatable, Sendable {
        var x = 0.0, y = 0.0
        var radius = 0.0
        var opacity = 0.0
        /// Доля цвета ответа: 0 — белый, 1 — зелёный или красный.
        var tint = 0.0
    }

    /// Рисунок задан в поле 100 × 100 с центром в нуле, y вниз.
    static let field = 100.0
    /// Сколько длится ответ, с.
    static let answer = 0.7
    static let shared = FaceDots()

    private enum Kind: Sendable { case skin, eye, mouth }
    private struct Point: Sendable { let x, y, z: Double; let kind: Kind }
    private let points: [Point]
    private static let skin = 250
    /// Дорожек в мазке галочки: точки в ней видны по отдельности.
    private static let lanes = 5
    private static let check = [CGPoint(x: -25, y: 1), CGPoint(x: -8, y: 18), CGPoint(x: 27, y: -19)]

    init() {
        /// Лицо — половина яйца; нос чуть выступает.
        func depth(_ x: Double, _ y: Double) -> Double {
            let w = 36 * (y > 0 ? 1 - y / 45 * 0.18 : 1), q = min(hypot(x / w, y / 45), 1)
            return (1 - q * q).squareRoot() * 33 + 11 * max(1 - hypot(x / 5, (y - 2) / 11), 0)
        }
        // Глаза и рот расставлены по местам: они обязаны быть ровными.
        var marks: [Point] = []
        for side in [-14.0, 14.0] {
            for (dx, dy) in [(0.0, 0.0), (0, -4.2), (0, 4.2), (-3.7, -2.1), (3.7, -2.1), (-3.7, 2.1), (3.7, 2.1)] {
                marks.append(Point(x: side + dx, y: -10 + dy, z: depth(side + dx, -10 + dy), kind: .eye))
            }
        }
        for n in -4 ... 4 {
            let x = Double(n) * 3.6, y = Self.lips(x, 1)
            marks.append(Point(x: x, y: y, z: depth(x, y), kind: .mouth))
        }
        // Остальное — подсолнечник: точки ложатся ровно, без рядов. Рядом с глазами и ртом — пусто.
        points = marks + (0 ..< Self.skin).compactMap { i in
            let q = ((Double(i) + 0.5) / Double(Self.skin)).squareRoot(), a = Double(i) * 2.399963
            let y = q * sin(a) * 45
            // Книзу лицо сужается к подбородку.
            let x = q * cos(a) * 36 * (y > 0 ? 1 - y / 45 * 0.18 : 1)
            guard !marks.contains(where: { hypot($0.x - x, $0.y - y) < 3.4 }) else { return nil }
            return Point(x: x, y: y, z: depth(x, y), kind: .skin)
        }
    }

    /// Линия рта: 1 — улыбка, −1 — наоборот.
    private static func lips(_ x: Double, _ mood: Double) -> Double { 19 + (3.5 - x * x / 30) * mood }

    /// `t` — секунд с начала поиска, `r` — ход ответа 0…1 (nil — ещё ищет), `still` — меньше движения.
    func frame(_ t: Double, answer r: Double?, ok: Bool, still: Bool = false) -> [Dot] {
        let p = r.map { min(max($0, 0), 1) } ?? 0, calm = 1 - min(p * 3, 1)
        let yaw = still ? 0 : sin(t * 2.4) * 0.62 * calm, tilt = still ? 0 : sin(t * 1.6) * 0.2 * calm
        // Луч ходит вниз и вверх, задерживаясь у краёв.
        let beam = -cos(t * 2.6) * 52
        // Нет: голова качается из стороны в сторону и затихает.
        let shake = !ok && r != nil && !still ? sin(p * .pi * 5) * 9 * (1 - p) : 0
        return points.indices.map { i in
            let s = points[i], mark = s.kind != .skin
            // Не узнал — уголки рта опускаются.
            let sy = s.kind == .mouth && !ok ? Self.lips(s.x, 1 - 2 * min(p * 4, 1)) : s.y
            let x = s.x * cos(yaw) + s.z * sin(yaw), z = s.z * cos(yaw) - s.x * sin(yaw)
            let y = sy * cos(tilt) - z * sin(tilt)
            let depth = min(max(z / 40, 0), 1), light = max(0, 1 - abs(s.y - beam) / 12) * calm
            var d = Dot(x: x + shake, y: y, radius: 0.75 + depth * 0.6 + (mark ? 0.7 : 0) + light * 0.6,
                        opacity: min(0.18 + depth * 0.42 + (mark ? 0.45 : 0) + light * 0.4, 1), tint: min(p * 4, 1))
            guard ok, r != nil else { return d }
            // Точки уходят в галочку не разом, а волной вдоль неё, с небольшим перелётом по дуге.
            let k = Double(i) / Double(points.count - 1)
            let g = still ? (p > 0.3 ? 1 : 0) : Self.ease(min(max((p - k * 0.3) / 0.6, 0), 1))
            let to = Self.along(k, lane: Double(i % Self.lanes) - Double(Self.lanes - 1) / 2), swirl = sin(g * .pi) * 10
            d.x += (to.x - d.x) * g + cos(Double(i)) * swirl
            d.y += (to.y - d.y) * g + sin(Double(i)) * swirl
            d.radius += (0.95 - d.radius) * g
            d.opacity += (1 - d.opacity) * g
            d.tint = g
            return d
        }
    }

    private static func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }

    /// Точка на галочке: 0 — начало короткой черты, 1 — конец длинной; `lane` — дорожка поперёк мазка.
    private static func along(_ k: Double, lane: Double) -> CGPoint {
        let (a, b, c) = (check[0], check[1], check[2])
        let first = hypot(b.x - a.x, b.y - a.y), second = hypot(c.x - b.x, c.y - b.y)
        let d = k * (first + second)
        let (p, q, m, n) = d < first ? (a, b, d / first, first) : (b, c, (d - first) / second, second)
        let w = lane * 2.1
        return CGPoint(x: p.x + (q.x - p.x) * m - (q.y - p.y) / n * w, y: p.y + (q.y - p.y) * m + (q.x - p.x) / n * w)
    }
}

/// Один кадр лица из точек.
struct FaceDotsFrame: View {
    let time: Double
    let answer: Double?
    let ok: Bool
    var still = false

    var body: some View {
        Canvas { c, size in
            let s = min(size.width, size.height) / FaceDots.field
            c.translateBy(x: size.width / 2, y: size.height / 2)
            c.scaleBy(x: s, y: s)
            let white = Color(hex: 0xF5F5F7), tone = Color(hex: ok ? 0x4ADE80 : 0xFF453A)
            for d in FaceDots.shared.frame(time, answer: answer, ok: ok, still: still) {
                let dot = Path(ellipseIn: CGRect(x: d.x - d.radius, y: d.y - d.radius, width: d.radius * 2, height: d.radius * 2))
                if d.tint < 1 { c.fill(dot, with: .color(white.opacity(d.opacity * (1 - d.tint)))) }
                if d.tint > 0 { c.fill(dot, with: .color(tone.opacity(d.opacity * d.tint))) }
            }
        }
    }
}
