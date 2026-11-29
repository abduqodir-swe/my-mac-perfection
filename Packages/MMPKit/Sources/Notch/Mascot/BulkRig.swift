import Core
import SwiftUI

/// Бульк — живая капля туши острова. Риг рисует персонажа одним `Canvas` по значению `BulkPose`:
/// тело — одна кривая из 8 кубических сегментов (бусина и капля на шейке — один и тот же контур,
/// поэтому любые промежуточные значения дают правильную форму), ободок только по внешнему краю,
/// блик-серп, глаза-«мармеладки света» (ядро + ореол), шторки, рот, румянец, две ложноножки
/// и встроенные индикаторы: кольцо по контуру и уровень света внутри.
enum BulkAccent: Equatable {
    case eye, amber, mint, coral, violet, night

    /// Цвет ореола — здесь живёт цвет события.
    var halo: Color {
        switch self {
        case .eye: Color(hex: 0xF6F1E7)
        case .amber: Color(hex: 0xFFB547)
        case .mint: Color(hex: 0x5EE6C8)
        case .coral: Color(hex: 0xFF5A6E)
        case .violet: Color(hex: 0xA08CFF)
        case .night: Color(hex: 0x7FA6FF)
        }
    }

    /// Ядро глаза всегда светлое, с лёгким оттенком события.
    var core: Color {
        switch self {
        case .eye: Color(hex: 0xF6F1E7)
        case .amber: Color(hex: 0xFFE6BF)
        case .mint: Color(hex: 0xD2FFF3)
        case .coral: Color(hex: 0xFFD9DD)
        case .violet: Color(hex: 0xE6E0FF)
        case .night: Color(hex: 0xDBE6FF)
        }
    }
}

enum BulkEye: Equatable { case open, wide, dot, happy, closed, line, x, star }
enum BulkMouth: Equatable { case none, smile, grin, o, flat, sad, wavy, smirk }

enum BulkInk {
    static let rim = Color(hex: 0xD6E2F8)
    static let bounce = Color(hex: 0x8FA3C8)
    static let gloss = Color(hex: 0xEEF4FF)
    static let blush = Color(hex: 0xFF8FA3)
    static let tear = Color(hex: 0x9FD4FF)
    static let bodyTop = Color(hex: 0x353E50)
    static let bodyMid = Color(hex: 0x0E1016)
}

/// Поза в координатах тела (бусина 24 × 19 pt при масштабе 1).
struct BulkPose {
    static let rx: CGFloat = 12
    static let ry: CGFloat = 9.5
    static let height: CGFloat = 19

    var rx: CGFloat = BulkPose.rx
    var ry: CGFloat = BulkPose.ry
    /// 0 — бусина, 1 — капля, свисающая с края острова.
    var h: CGFloat = 0
    /// Край острова в координатах тела (для капли) и точка крепления шейки.
    var edge: CGFloat = -40
    var ax: CGFloat = 0
    /// «Комок», едущий по шейке (0…1), -1 — нет.
    var gulp: CGFloat = -1
    var eye: BulkEye = .open
    var open: CGFloat = 1
    /// Раскрытие левого и правого глаза отдельно (эквалайзер).
    var openL: CGFloat?
    var openR: CGFloat?
    var lookX: CGFloat = 0
    var lookY: CGFloat = 0
    /// Глаза-точки по кругу (агент думает).
    var orbit: CGFloat?
    var accent: BulkAccent = .eye
    var glow: CGFloat = 0.55
    var lid: CGFloat = 0
    var lidTilt: CGFloat = 0
    var mouth: BulkMouth = .none
    /// Рот на молнии (микрофон выключен): 0 — обычный рот, 1 — застёгнут, между — бегунок в пути.
    var zip: CGFloat = 0
    var blush: CGFloat = 0
    var podL: CGFloat = 0
    var podR: CGFloat = 0
    var angL: CGFloat = -20
    var angR: CGFloat = -20
    /// Детализация по росту: 0 — до 32 pt, 1 — рот, 2 — румянец.
    var lod = 0
    /// Толщина ободка в координатах тела (держит ~1 pt на любом масштабе).
    var rim: CGFloat = 0.9
    var ring: CGFloat = -1
    var ringAccent: BulkAccent = .amber
    var level: CGFloat = 0
    var levelAccent: BulkAccent = .mint
    var gloss: CGFloat = 1
    var glossStar: CGFloat = 0
    /// Надетые наушники (0 — висят над головой и не видны, 1 — надеты).
    var phones: CGFloat = 0

    static func lod(forPoints px: CGFloat) -> Int { px >= 64 ? 2 : px >= 32 ? 1 : 0 }
}

// MARK: - Геометрия

enum BulkGeometry {
    struct Body {
        var path: Path
        var top: CGFloat
        var h: CGFloat
        var seg: [CGPoint]
    }

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    static func clamp(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { max(a, min(b, v)) }

    /// Тело: 8 кубических сегментов. S1 галтель слева · S2 шейка/купол · S3 нижний угол · S4 основание · S5–S8 зеркально.
    static func body(rx: CGFloat, ry: CGFloat, h h0: CGFloat, edge E: CGFloat, ax: CGFloat, gulp: CGFloat) -> Body {
        let hE = h0 * clamp((-ry * 0.2 - E) / (ry * 0.4), 0, 1)
        func L(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * hE }
        let h = hE
        let reach = max(0, -E - ry * 0.5)
        let k = h > 0 ? min(1, reach / (ry * 0.9)) : 0
        let w = rx * (1 - k * 0.64)
        let fl = min(rx * 0.42 * k, max(0, -E * 0.4))
        let wy = L(ry * 0.26, ry * 0.08), bc = L(0.6, 0.42), cy3 = L(ry * 0.76, ry * 0.64), cx3 = L(0.9, 0.76)
        let m = (E + fl) * 0.5 - ry * 0.12
        var gw: CGFloat = 0, gy = m
        if gulp >= 0, h > 0 {
            let g = min(1, gulp), a = sin(.pi * g)
            gw = a * rx * 0.42
            gy = m + (lerp(-ry * 0.8, E + fl, g) - m) * a
        }
        let top = L(-ry, E)
        let A0 = CGPoint(x: L(0, ax - w - fl), y: top)
        let A1 = CGPoint(x: L(0, ax - w), y: L(-ry, E + fl))
        let B1 = CGPoint(x: L(0, ax + w), y: A1.y)
        let B0 = CGPoint(x: L(0, ax + w + fl), y: top)
        let c11 = CGPoint(x: L(0, ax - w - fl * 0.2), y: top)
        let c12 = CGPoint(x: A1.x, y: L(-ry, E + fl * 0.4))
        let c21 = CGPoint(x: L(-rx * 0.5, ax - w - gw), y: L(-ry, gy))
        let c22 = CGPoint(x: L(-rx * 0.98, -rx), y: L(-ry * 0.46, -ry * 0.62))
        let P2 = CGPoint(x: -rx, y: wy)
        var p = Path()
        p.move(to: A0)
        p.addCurve(to: A1, control1: c11, control2: c12)
        p.addCurve(to: P2, control1: c21, control2: c22)
        p.addCurve(to: CGPoint(x: -rx * bc, y: ry), control1: CGPoint(x: -rx, y: cy3), control2: CGPoint(x: -rx * cx3, y: ry))
        p.addCurve(to: CGPoint(x: 0, y: ry), control1: CGPoint(x: -rx * bc * 0.55, y: ry), control2: CGPoint(x: -rx * bc * 0.2, y: ry))
        p.addCurve(to: CGPoint(x: rx * bc, y: ry), control1: CGPoint(x: rx * bc * 0.2, y: ry), control2: CGPoint(x: rx * bc * 0.55, y: ry))
        p.addCurve(to: CGPoint(x: rx, y: wy), control1: CGPoint(x: rx * cx3, y: ry), control2: CGPoint(x: rx, y: cy3))
        p.addCurve(to: B1, control1: CGPoint(x: L(rx * 0.98, rx), y: c22.y), control2: CGPoint(x: L(rx * 0.5, ax + w + gw), y: c21.y))
        p.addCurve(to: B0, control1: CGPoint(x: B1.x, y: c12.y), control2: CGPoint(x: L(0, ax + w + fl * 0.2), y: top))
        p.closeSubpath()
        return Body(path: p, top: top, h: h, seg: [A1, c21, c22, P2])
    }

    static func bezier(_ p: [CGPoint], _ t: CGFloat) -> CGPoint {
        let u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p[0].x + b * p[1].x + c * p[2].x + d * p[3].x, y: a * p[0].y + b * p[1].y + c * p[2].y + d * p[3].y)
    }

    static func bezierD(_ p: [CGPoint], _ t: CGFloat) -> CGPoint {
        let u = 1 - t, a = 3 * u * u, b = 6 * u * t, c = 3 * t * t
        return CGPoint(x: a * (p[1].x - p[0].x) + b * (p[2].x - p[1].x) + c * (p[3].x - p[2].x),
                       y: a * (p[1].y - p[0].y) + b * (p[2].y - p[1].y) + c * (p[3].y - p[2].y))
    }

    private static func smooth(_ pts: [CGPoint], into p: inout Path, move: Bool) {
        if move { p.move(to: pts[0]) } else { p.addLine(to: pts[0]) }
        for i in 1..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        p.addLine(to: pts[pts.count - 1])
    }

    /// Блик-серп: идёт по самому контуру (S2) с отступом a, толщина th в середине, концы сходятся в нитку.
    static func crescent(_ seg: [CGPoint], t0: CGFloat, t1: CGFloat, a: CGFloat, th: CGFloat) -> Path {
        let n = 12
        var outer: [CGPoint] = [], inner: [CGPoint] = []
        for j in 0...n {
            let u = CGFloat(j) / CGFloat(n), t = t0 + (t1 - t0) * u
            let P = bezier(seg, t), D = bezierD(seg, t)
            let l = max(hypot(D.x, D.y), 0.0001), nx = D.y / l, ny = -D.x / l
            let b = a + th * pow(sin(.pi * u), 0.85)
            outer.append(CGPoint(x: P.x + nx * a, y: P.y + ny * a))
            inner.append(CGPoint(x: P.x + nx * b, y: P.y + ny * b))
        }
        var p = Path()
        smooth(outer, into: &p, move: true)
        smooth(inner.reversed(), into: &p, move: false)
        p.closeSubpath()
        return p
    }

    static func roundRect(cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat) -> Path {
        let r = min(w, h) / 2
        return Path(roundedRect: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), cornerRadius: r)
    }

    /// Глаз-«мармеладка»: скруглённая трапеция, верх 0,56 ширины низа.
    static func gum(cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat) -> Path {
        let y0 = cy - h / 2, y1 = cy + h / 2, tw = w * 0.28, bw = w * 0.5
        let r = min(w * 0.3, h * 0.34), q = min(w * 0.34, h * 0.38)
        let dx = bw - tw, sl = max(hypot(dx, h), 0.0001), ux = dx / sl, uy = h / sl
        var p = Path()
        p.move(to: CGPoint(x: cx - tw + r * 0.7, y: y0))
        p.addLine(to: CGPoint(x: cx + tw - r * 0.7, y: y0))
        p.addQuadCurve(to: CGPoint(x: cx + tw + ux * r, y: y0 + uy * r), control: CGPoint(x: cx + tw, y: y0))
        p.addLine(to: CGPoint(x: cx + bw - ux * q, y: y1 - uy * q))
        p.addQuadCurve(to: CGPoint(x: cx + bw - q, y: y1), control: CGPoint(x: cx + bw, y: y1))
        p.addLine(to: CGPoint(x: cx - bw + q, y: y1))
        p.addQuadCurve(to: CGPoint(x: cx - bw + ux * q, y: y1 - uy * q), control: CGPoint(x: cx - bw, y: y1))
        p.addLine(to: CGPoint(x: cx - tw - ux * r, y: y0 + uy * r))
        p.addQuadCurve(to: CGPoint(x: cx - tw + r * 0.7, y: y0), control: CGPoint(x: cx - tw, y: y0))
        p.closeSubpath()
        return p
    }

    /// Форма глаза: путь, залит ли он (иначе — линия) и наклоняется ли внутрь.
    static func eye(_ s: BulkEye, cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat, open o: CGFloat) -> (Path, fill: Bool, tilt: Bool) {
        var p = Path()
        switch s {
        case .happy:
            p.move(to: CGPoint(x: cx - w * 0.95, y: cy + h * 0.16))
            p.addQuadCurve(to: CGPoint(x: cx + w * 0.95, y: cy + h * 0.16), control: CGPoint(x: cx, y: cy - h * 0.46))
            return (p, false, true)
        case .closed:
            p.move(to: CGPoint(x: cx - w * 0.95, y: cy - h * 0.02))
            p.addQuadCurve(to: CGPoint(x: cx + w * 0.95, y: cy - h * 0.02), control: CGPoint(x: cx, y: cy + h * 0.34))
            return (p, false, true)
        case .line:
            p.move(to: CGPoint(x: cx - w * 0.85, y: cy))
            p.addLine(to: CGPoint(x: cx + w * 0.85, y: cy))
            return (p, false, false)
        case .x:
            let a = w * 0.75
            p.move(to: CGPoint(x: cx - a, y: cy - a)); p.addLine(to: CGPoint(x: cx + a, y: cy + a))
            p.move(to: CGPoint(x: cx + a, y: cy - a)); p.addLine(to: CGPoint(x: cx - a, y: cy + a))
            return (p, false, false)
        case .star:
            let a = h * 0.62, b = a * 0.78, c = CGPoint(x: cx, y: cy)
            p.move(to: CGPoint(x: cx, y: cy - a))
            p.addQuadCurve(to: CGPoint(x: cx + b, y: cy), control: c)
            p.addQuadCurve(to: CGPoint(x: cx, y: cy + a), control: c)
            p.addQuadCurve(to: CGPoint(x: cx - b, y: cy), control: c)
            p.addQuadCurve(to: CGPoint(x: cx, y: cy - a), control: c)
            p.closeSubpath()
            return (p, true, false)
        case .wide:
            return (gum(cx: cx, cy: cy, w: w * 1.22, h: max(w * 0.5, h * 1.12 * o)), true, true)
        case .dot:
            let a = w * 1.02
            return (roundRect(cx: cx, cy: cy, w: a, h: max(a * 0.3, a * o)), true, false)
        case .open:
            return (gum(cx: cx, cy: cy, w: w, h: max(w * 0.45, h * o)), true, true)
        }
    }

    /// Ложноножка: корень на контуре тела шириной 0,6 rx, галтели по касательной, рука 0,36 rx
    /// сужается к круглому кончику, который чуть провисает под собственным весом.
    static func pod(ext: CGFloat, angle: CGFloat, side: CGFloat, rx: CGFloat, ry: CGFloat) -> Path {
        let g = min(1, ext * 2.2), Lp = ext * rx * 0.9, b = rx * 0.18 * g + 0.01, b0 = rx * 0.3 * g + 0.01
        let t = max(0.7, rx * 0.14) * (0.55 + 0.45 * g)
        let th = angle * .pi / 180, ux = side * cos(th), uy = sin(th), nx = -uy, ny = ux
        let ya = ry * 0.16, axp = side * rx * 0.985
        let sg: CGFloat = ny < -0.05 ? -1 : 1
        func sxAt(_ y: CGFloat) -> CGFloat { side * rx * (0.985 - max(0, (y - ry * 0.5) / ry) * 0.5) }
        let yP = ya + sg * b0, yM = ya - sg * b0
        let SP = CGPoint(x: sxAt(yP), y: yP), SM = CGPoint(x: sxAt(yM), y: yM)
        let fl = min(Lp * 0.45, b0 * 0.9)
        let PP = CGPoint(x: axp + nx * b + ux * fl, y: ya + ny * b + uy * fl)
        let PM = CGPoint(x: axp - nx * b + ux * fl, y: ya - ny * b + uy * fl)
        let kk = Lp * 0.1 * (ny > 0 ? 1 : ny < 0 ? -1 : 0)
        let Tc = CGPoint(x: axp + ux * Lp + nx * kk, y: ya + uy * Lp + ny * kk)
        let TP = CGPoint(x: Tc.x + nx * t, y: Tc.y + ny * t), TM = CGPoint(x: Tc.x - nx * t, y: Tc.y - ny * t)
        func c(_ q: CGPoint, _ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: q.x + dx, y: q.y + dy) }
        func sd(_ S: CGPoint) -> CGFloat { (ya - S.y) == 0 ? 0 : (ya - S.y > 0 ? 1 : -1) }
        let a = (Lp - fl) * 0.4
        var p = Path()
        p.move(to: SP)
        p.addCurve(to: PP, control1: c(SP, 0, sd(SP) * b0 * 0.55), control2: c(PP, -ux * fl * 0.55, -uy * fl * 0.55))
        p.addCurve(to: TP, control1: c(PP, ux * a, uy * a), control2: c(TP, -ux * t * 1.3, -uy * t * 1.3))
        // Полукруглый кончик: дуга от TP к TM вокруг Tc через внешнюю точку Tc + u·t
        // (угол убывает: n повёрнут от u на +90°).
        let a0 = atan2(TP.y - Tc.y, TP.x - Tc.x)
        p.addArc(center: Tc, radius: t, startAngle: .radians(Double(a0)), endAngle: .radians(Double(a0) - .pi), clockwise: true)
        p.addCurve(to: PM, control1: c(TM, -ux * t * 1.3, -uy * t * 1.3), control2: c(PM, ux * a, uy * a))
        p.addCurve(to: SM, control1: c(PM, -ux * fl * 0.55, -uy * fl * 0.55), control2: c(SM, 0, sd(SM) * b0 * 0.55))
        p.addQuadCurve(to: SP, control: CGPoint(x: axp - side * rx * 0.35, y: ya))
        p.closeSubpath()
        return p
    }

    /// Шторка-маска над глазом: прямоугольник, наклонённый вокруг центра глаза.
    static func lid(_ l: CGFloat, angle: CGFloat, cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat) -> Path? {
        guard l > 0.01 else { return nil }
        let rect = CGRect(x: cx - w * 2.4, y: cy - h * 0.56 - h * 1.6 + l * h * 1.1, width: w * 4.8, height: h * 1.6)
        let t = CGAffineTransform(translationX: cx, y: cy).rotated(by: angle * .pi / 180).translatedBy(x: -cx, y: -cy)
        return Path(rect).applying(t)
    }

    static func mouth(_ m: BulkMouth, mx: CGFloat, my: CGFloat, mw: CGFloat) -> (Path, fill: Bool)? {
        var p = Path()
        switch m {
        case .none: return nil
        case .smile:
            p.move(to: CGPoint(x: mx - mw, y: my - mw * 0.15))
            p.addQuadCurve(to: CGPoint(x: mx + mw, y: my - mw * 0.15), control: CGPoint(x: mx, y: my + mw * 0.8))
            return (p, false)
        case .grin:
            p.move(to: CGPoint(x: mx - mw * 1.15, y: my - mw * 0.25))
            p.addQuadCurve(to: CGPoint(x: mx + mw * 1.15, y: my - mw * 0.25), control: CGPoint(x: mx, y: my + mw * 1.5))
            p.closeSubpath()
            return (p, true)
        case .o:
            return (roundRect(cx: mx, cy: my + mw * 0.15, w: mw * 0.85, h: mw * 1.05), false)
        case .flat:
            p.move(to: CGPoint(x: mx - mw * 0.65, y: my)); p.addLine(to: CGPoint(x: mx + mw * 0.65, y: my))
            return (p, false)
        case .sad:
            p.move(to: CGPoint(x: mx - mw * 0.9, y: my + mw * 0.4))
            p.addQuadCurve(to: CGPoint(x: mx + mw * 0.9, y: my + mw * 0.4), control: CGPoint(x: mx, y: my - mw * 0.35))
            return (p, false)
        case .wavy:
            p.move(to: CGPoint(x: mx - mw, y: my))
            p.addQuadCurve(to: CGPoint(x: mx, y: my), control: CGPoint(x: mx - mw * 0.5, y: my - mw * 0.45))
            p.addQuadCurve(to: CGPoint(x: mx + mw, y: my), control: CGPoint(x: mx + mw * 0.5, y: my + mw * 0.45))
            return (p, false)
        case .smirk:
            p.move(to: CGPoint(x: mx - mw * 0.85, y: my + mw * 0.05))
            p.addQuadCurve(to: CGPoint(x: mx + mw * 0.95, y: my - mw * 0.35), control: CGPoint(x: mx + mw * 0.1, y: my + mw * 0.55))
            return (p, false)
        }
    }

    /// Искра-звёздочка (четыре вогнутых луча).
    static func spark(x: CGFloat, y: CGFloat, r: CGFloat) -> Path {
        var p = Path(), c = CGPoint(x: x, y: y)
        p.move(to: CGPoint(x: x, y: y - r))
        p.addQuadCurve(to: CGPoint(x: x + r * 0.8, y: y), control: c)
        p.addQuadCurve(to: CGPoint(x: x, y: y + r), control: c)
        p.addQuadCurve(to: CGPoint(x: x - r * 0.8, y: y), control: c)
        p.addQuadCurve(to: CGPoint(x: x, y: y - r), control: c)
        p.closeSubpath()
        return p
    }

    /// Капля (слеза, пот, капля туши).
    static func drop(x: CGFloat, y: CGFloat, r: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: x, y: y - r * 1.7))
        p.addCurve(to: CGPoint(x: x + r, y: y + r * 0.1), control1: CGPoint(x: x + r * 0.4, y: y - r * 0.9), control2: CGPoint(x: x + r, y: y - r * 0.3))
        p.addArc(center: CGPoint(x: x, y: y + r * 0.1), radius: r, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        p.addCurve(to: CGPoint(x: x, y: y - r * 1.7), control1: CGPoint(x: x - r, y: y - r * 0.3), control2: CGPoint(x: x - r * 0.4, y: y - r * 0.9))
        p.closeSubpath()
        return p
    }

    static func note(x: CGFloat, y: CGFloat) -> (stem: Path, heads: Path) {
        var s = Path()
        s.move(to: CGPoint(x: x, y: y)); s.addLine(to: CGPoint(x: x, y: y - 6.5))
        s.addLine(to: CGPoint(x: x + 4, y: y - 7.7)); s.addLine(to: CGPoint(x: x + 4, y: y - 1.2))
        var h = Path()
        h.addEllipse(in: CGRect(x: x - 1.1 - 1.5, y: y - 1.1, width: 3, height: 2.2))
        h.addEllipse(in: CGRect(x: x + 2.9 - 1.5, y: y - 1.2 - 1.1, width: 3, height: 2.2))
        return (s, h)
    }

    static func zee(x: CGFloat, y: CGFloat, s: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x + 3 * s, y: y))
        p.addLine(to: CGPoint(x: x, y: y + 3.2 * s)); p.addLine(to: CGPoint(x: x + 3 * s, y: y + 3.2 * s))
        return p
    }

    static func file(x: CGFloat, y: CGFloat, s: CGFloat) -> (sheet: Path, fold: Path, lines: Path) {
        let t = CGAffineTransform(translationX: x, y: y).scaledBy(x: s, y: s)
        var a = Path()
        a.move(to: CGPoint(x: -3.5, y: -4.5)); a.addLine(to: CGPoint(x: 1, y: -4.5)); a.addLine(to: CGPoint(x: 3.5, y: -2))
        a.addLine(to: CGPoint(x: 3.5, y: 4.5)); a.addLine(to: CGPoint(x: -3.5, y: 4.5)); a.closeSubpath()
        var b = Path()
        b.move(to: CGPoint(x: 1, y: -4.5)); b.addLine(to: CGPoint(x: 1, y: -2)); b.addLine(to: CGPoint(x: 3.5, y: -2)); b.closeSubpath()
        var c = Path()
        c.move(to: CGPoint(x: -2, y: 0)); c.addLine(to: CGPoint(x: 2, y: 0))
        c.move(to: CGPoint(x: -2, y: 2)); c.addLine(to: CGPoint(x: 1, y: 2))
        return (a.applying(t), b.applying(t), c.applying(t))
    }
}

// MARK: - Молния

/// Рот на молнии (микрофон выключен) — общий для всех маскотов: шов, поперёк него риски-зубчики
/// и бегунок с язычком. Застёгнуто то, что позади бегунка; на 1 бегунок стоит у правого конца.
enum MicZipper {
    struct Paths { var seam: Path; var teeth: Path; var tab: Path }

    /// Шов от `x0` до `x1` на высоте `y`, прогиб `bend` (плюс — вниз), риски по `tooth` в обе стороны,
    /// бегунок размером `tab` на доле `z` пути.
    static func paths(x0: CGFloat, x1: CGFloat, y: CGFloat, bend: CGFloat, tooth: CGFloat, teeth n: Int, tab: CGFloat, z: CGFloat) -> Paths {
        let a = CGPoint(x: x0, y: y), c = CGPoint(x: (x0 + x1) / 2, y: y + 2 * bend), b = CGPoint(x: x1, y: y)
        func lerp(_ p: CGPoint, _ q: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t) }
        func pt(_ t: CGFloat) -> CGPoint { lerp(lerp(a, c, t), lerp(c, b, t), t) }
        func normal(_ t: CGFloat) -> CGPoint {
            let d = CGPoint(x: 2 * (1 - t) * (c.x - a.x) + 2 * t * (b.x - c.x), y: 2 * (1 - t) * (c.y - a.y) + 2 * t * (b.y - c.y))
            let l = max(0.0001, hypot(d.x, d.y))
            // Повёрнутая касательная: при шве слева направо смотрит вниз.
            return CGPoint(x: -d.y / l * (x1 >= x0 ? 1 : -1), y: d.x / l * (x1 >= x0 ? 1 : -1))
        }
        let zz = max(0, min(1, z))
        var seam = Path()
        seam.move(to: a)
        seam.addQuadCurve(to: pt(zz), control: lerp(a, c, zz))
        var teeth = Path()
        for i in 0..<n {
            let t = (CGFloat(i) + 0.6) / CGFloat(n)
            guard t < zz - 0.04 else { continue }
            let p = pt(t), q = normal(t)
            teeth.move(to: CGPoint(x: p.x - q.x * tooth, y: p.y - q.y * tooth))
            teeth.addLine(to: CGPoint(x: p.x + q.x * tooth, y: p.y + q.y * tooth))
        }
        // Бегунок на шве и язычок под ним.
        let h = pt(zz), q = normal(zz)
        var tabP = Path(roundedRect: CGRect(x: h.x - tab * 0.6, y: h.y - tab * 0.8, width: tab * 1.2, height: tab * 1.6), cornerRadius: tab * 0.35)
        let pull = CGPoint(x: h.x + q.x * tab * 1.55, y: h.y + q.y * tab * 1.55)
        tabP.addPath(Path(roundedRect: CGRect(x: pull.x - tab * 0.42, y: pull.y - tab * 0.7, width: tab * 0.84, height: tab * 1.4), cornerRadius: tab * 0.42))
        return Paths(seam: seam, teeth: teeth, tab: tabP)
    }

    /// Рисует молнию цветом линии персонажа; при `z` около нуля — ничего (рот обычный).
    static func draw(_ ctx: GraphicsContext, x0: CGFloat, x1: CGFloat, y: CGFloat, bend: CGFloat = 0, line: CGFloat,
                     tooth: CGFloat, tab: CGFloat, teeth n: Int = 4, z: CGFloat, color: Color) {
        guard z > 0.001 else { return }
        let p = paths(x0: x0, x1: x1, y: y, bend: bend, tooth: tooth, teeth: n, tab: tab, z: z)
        var c = ctx
        c.opacity *= Double(min(1, z / 0.08))
        c.stroke(p.seam, with: .color(color), style: StrokeStyle(lineWidth: line, lineCap: .round))
        c.stroke(p.teeth, with: .color(color), style: StrokeStyle(lineWidth: line * 0.75, lineCap: .round))
        c.fill(p.tab, with: .color(color))
    }
}

// MARK: - Рисование

enum BulkPainter {
    /// Рисует персонажа: начало координат — центр тела, единицы — тело при масштабе 1 (до трансформации `ctx`).
    static func draw(_ p: BulkPose, in ctx: GraphicsContext) {
        let rx = p.rx, ry = p.ry, lod = p.lod, rw = p.rim
        let B = BulkGeometry.body(rx: rx, ry: ry, h: p.h, edge: p.edge, ax: p.ax, gulp: p.gulp)
        let top = B.top, h = B.h

        var sil = ctx
        // Капля видна только ниже края острова.
        if p.h > 0 { sil.clip(to: Path(CGRect(x: -500, y: p.edge, width: 1000, height: 2000))) }

        let podL = p.podL > 0.04 ? BulkGeometry.pod(ext: p.podL, angle: p.angL, side: -1, rx: rx, ry: ry) : nil
        let podR = p.podR > 0.04 ? BulkGeometry.pod(ext: p.podR, angle: p.angR, side: 1, rx: rx, ry: ry) : nil

        // Ободок: обводка под заливкой, видна только внешняя половина — шва между телом и ложноножками нет.
        let ot = BulkGeometry.clamp((-ry - top) / max(ry - top, 0.001), 0, 0.6)
        let rimGrad = Gradient(stops: [
            .init(color: BulkInk.rim.opacity(Double(BulkGeometry.lerp(0.95, 0.12, h))), location: 0),
            .init(color: BulkInk.rim.opacity(0.95), location: ot),
            .init(color: BulkInk.bounce.opacity(0.5), location: ot + (1 - ot) * 0.55),
            .init(color: BulkInk.bounce.opacity(0.28), location: 1),
        ])
        let rimShading = GraphicsContext.Shading.linearGradient(rimGrad, startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: ry))
        let rimStyle = StrokeStyle(lineWidth: rw * 2, lineJoin: .round)
        for pod in [podL, podR].compactMap({ $0 }) { sil.stroke(pod, with: rimShading, style: rimStyle) }
        sil.stroke(B.path, with: rimShading, style: rimStyle)

        let fill = GraphicsContext.Shading.radialGradient(
            Gradient(stops: [.init(color: BulkInk.bodyTop, location: 0), .init(color: BulkInk.bodyMid, location: 0.42), .init(color: .black, location: 1)]),
            center: CGPoint(x: -rx * 0.34, y: -ry * 0.56), startRadius: 0, endRadius: rx * 1.7)
        for pod in [podL, podR].compactMap({ $0 }) { sil.fill(pod, with: fill) }
        sil.fill(B.path, with: fill)

        // Нижний рефлекс.
        sil.stroke(B.path, with: .linearGradient(
            Gradient(stops: [.init(color: BulkInk.bounce.opacity(0), location: 0), .init(color: BulkInk.bounce.opacity(0), location: 0.5),
                             .init(color: BulkInk.bounce.opacity(0.24), location: 1)]),
            startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: ry)), lineWidth: rw * 1.2)

        // Уровень света внутри (загрузка): тушь не перекрашивается — это свет сквозь неё.
        if p.level > 0.005, h == 0 {
            var lv = sil
            lv.clip(to: B.path)
            let yl = ry - p.level * (ry - top + 0.6), a = rx * 0.06
            lv.fill(Path(CGRect(x: -40, y: yl, width: 80, height: 60)), with: .color(p.levelAccent.halo.opacity(0.32)))
            var men = Path()
            men.move(to: CGPoint(x: -rx - 2, y: yl))
            men.addQuadCurve(to: CGPoint(x: 0, y: yl), control: CGPoint(x: -rx / 2, y: yl - a))
            men.addQuadCurve(to: CGPoint(x: rx + 2, y: yl), control: CGPoint(x: rx / 2, y: yl + a))
            lv.stroke(men, with: .color(p.levelAccent.halo.opacity(0.9)), style: StrokeStyle(lineWidth: rw * 1.1, lineCap: .round))
        }

        // Блик-серп; на радостях вспыхивает звёздочкой.
        let cres = BulkGeometry.crescent(B.seg, t0: BulkGeometry.lerp(0.1, 0.5, h), t1: BulkGeometry.lerp(0.6, 0.9, h),
                                         a: rx * 0.07, th: rx * 0.11 * (lod > 0 ? 1 : 1.25))
        sil.fill(cres, with: .color(BulkInk.gloss.opacity(Double(p.gloss * (lod > 0 ? 0.62 : 0.88)))))
        if p.glossStar > 0.01 {
            var st = sil
            let k = p.glossStar
            st.translateBy(x: -6.6, y: -6.4)
            st.rotate(by: .degrees(Double(40 * k)))
            st.scaleBy(x: 1.35 * k, y: 1.35 * k)
            st.fill(BulkGeometry.spark(x: 0, y: 0, r: 3.4), with: .color(.white.opacity(Double(min(1, k * 1.4)))))
        }

        // Глаза: сначала маска шторок, потом размытие ореола.
        let ew = max(1.5, rx * 0.26) * (lod > 0 ? 1 : 1.14), eh = ry * 0.6 * (lod > 0 ? 1 : 1.06)
        let sp = rx * 0.36, sh = p.lookX * rx * 0.17, ey = -ry * 0.02 + p.lookY * ry * 0.13
        var xL = -sp + sh, xR = sp + sh, yL = ey, yR = ey
        if let o = p.orbit {
            let r = sp * 0.92, c = cos(o), s = sin(o)
            xL = sh - r * c; yL = ey - r * 0.72 * s
            xR = sh + r * c; yR = ey + r * 0.72 * s
        }
        let oL = p.openL ?? p.open, oR = p.openR ?? p.open
        let eyes = [(xL, yL, oL, CGFloat(6)), (xR, yR, oR, CGFloat(-6))].map { cx, cy, o, tl -> (Path, Bool, CGFloat) in
            let (path, isFill, tilt) = BulkGeometry.eye(p.eye, cx: cx, cy: cy, w: ew, h: eh, open: o)
            let t = tilt ? CGAffineTransform(translationX: cx, y: cy).rotated(by: tl * .pi / 180).translatedBy(x: -cx, y: -cy) : .identity
            return (path.applying(t), isFill, ew)
        }
        let lids = [BulkGeometry.lid(p.lid, angle: p.lidTilt, cx: xL, cy: yL, w: ew, h: eh),
                    BulkGeometry.lid(p.lid, angle: -p.lidTilt, cx: xR, cy: yR, w: ew, h: eh)].compactMap { $0 }
        let gb = lod > 0 ? 0 : p.blush * 0.3
        func paintEyes(_ c: inout GraphicsContext, halo: Bool) {
            for (path, isFill, w) in eyes {
                if halo {
                    let col = p.accent.halo
                    if isFill { c.fill(path, with: .color(col)) }
                    c.stroke(path, with: .color(col), style: StrokeStyle(lineWidth: isFill ? w * 0.5 : w * 0.95, lineCap: .round, lineJoin: .round))
                } else if isFill {
                    c.fill(path, with: .color(p.accent.core))
                } else {
                    c.stroke(path, with: .color(p.accent.core), style: StrokeStyle(lineWidth: w * 0.62, lineCap: .round, lineJoin: .round))
                }
            }
            if !lids.isEmpty {
                c.blendMode = .destinationOut
                for l in lids { c.fill(l, with: .color(.black)) }
                c.blendMode = .normal
            }
        }
        sil.drawLayer { halo in
            halo.opacity = Double(min(1, p.glow + gb) * 0.85)
            halo.addFilter(.blur(radius: max(0.55, ew * 0.5)))
            halo.drawLayer { m in paintEyes(&m, halo: true) }
        }
        sil.drawLayer { core in
            core.opacity = Double(min(1, 0.88 + gb * 0.4 + p.glow * 0.1))
            paintEyes(&core, halo: false)
        }

        // Рот на молнии — на любом размере (в крыле обычного рта не видно, а молнию видно).
        if p.zip > 0.001 {
            let mx = sh * 0.9, my = ry * 0.55 + p.lookY * ry * 0.05, hw = rx * 0.32
            MicZipper.draw(sil, x0: mx - hw, x1: mx + hw, y: my, bend: ry * 0.03, line: max(0.75, rx * 0.065),
                           tooth: max(0.7, ry * 0.09), tab: max(0.8, rx * 0.075), z: p.zip, color: p.accent.core.opacity(0.92))
        } else if lod >= 1, let (mp, mf) = BulkGeometry.mouth(p.mouth, mx: sh * 0.9, my: ry * 0.44 + p.lookY * ry * 0.05, mw: rx * 0.19) {
            let mc = p.accent.core.opacity(0.9)
            if mf { sil.fill(mp, with: .color(mc)) }
            sil.stroke(mp, with: .color(mc), style: StrokeStyle(lineWidth: max(0.8, rx * 0.065), lineCap: .round, lineJoin: .round))
        }
        // Румянец (с 64 pt).
        if lod > 1 {
            let bo = Double(min(0.5, p.blush * 0.56))
            if bo > 0.01 {
                for cx in [-rx * 0.6 + sh * 0.5, rx * 0.6 + sh * 0.5] {
                    sil.fill(Path(ellipseIn: CGRect(x: cx - rx * 0.15, y: ry * 0.3 - ry * 0.075, width: rx * 0.3, height: ry * 0.15)),
                             with: .color(BulkInk.blush.opacity(bo)))
                }
            }
        }

        // Наушники: дужка над макушкой и чашечки по бокам, опускаются сверху.
        if p.phones > 0.01, p.h < 0.5 {
            let k = min(1, p.phones)
            var c = ctx
            c.opacity = Double(min(1, k * 1.6))
            c.translateBy(x: 0, y: -(1 - k) * 9)
            let mint = BulkAccent.mint.halo
            var band = Path()
            band.move(to: CGPoint(x: -rx * 0.94, y: -ry * 0.1))
            band.addQuadCurve(to: CGPoint(x: rx * 0.94, y: -ry * 0.1), control: CGPoint(x: 0, y: -ry * 2.15))
            c.stroke(band, with: .color(mint), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
            for s in [CGFloat(-1), 1] {
                let cup = Path(roundedRect: CGRect(x: s * (rx + 0.3) - 2.3, y: -ry * 0.1 - 1.6, width: 4.6, height: 8.6), cornerRadius: 2.3)
                c.fill(cup, with: .color(Color(hex: 0x1C2230)))
                c.stroke(cup, with: .color(mint), lineWidth: 1)
                c.fill(Path(roundedRect: CGRect(x: s * (rx + 0.3) - 0.6, y: -ry * 0.1 + 0.6, width: 1.2, height: 4.2), cornerRadius: 0.6),
                       with: .color(mint.opacity(0.8)))
            }
        }

        // Кольцо прогресса по контуру (таймер): сам Бульк и есть индикатор крыла.
        if p.ring >= 0, h == 0 {
            let rd = BulkGeometry.body(rx: rx + 3.3, ry: ry + 3, h: 0, edge: -40, ax: 0, gulp: -1).path
                .applying(CGAffineTransform(scaleX: -1, y: 1))
            let style = StrokeStyle(lineWidth: rw * 1.7, lineCap: .round)
            ctx.stroke(rd, with: .color(p.ringAccent.halo.opacity(0.2)), style: style)
            if p.ring > 0.004 {
                ctx.stroke(rd.trimmedPath(from: 0, to: min(1, p.ring)), with: .color(p.ringAccent.halo), style: style)
            }
        }
    }
}
