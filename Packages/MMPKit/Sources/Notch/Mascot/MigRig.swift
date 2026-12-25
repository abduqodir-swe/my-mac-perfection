import Core
import SwiftUI

/// Миг — живой вырез камеры. Тела нет: тело — сам чёрный остров. Риг рисует два глаза-капли,
/// знаки вместо глаз (✓ ! ? ⚡ ✦ ♪), кольцо прогресса вокруг правого глаза и каплю-подбородок
/// под камерой с ртом. Координаты — pt от точки дома (центр крыла по высоте острова).

/// Знак, в который превращается глаз (только через моргание).
enum MigGlyph: Equatable { case check, bang, question, bolt, star, note }

/// Один глаз в кадре.
struct MigEyeDraw {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var w: CGFloat = 7
    var h: CGFloat = 13
    var sx: CGFloat = 1
    var sy: CGFloat = 1
    var rot: CGFloat = 0
    var lid: CGFloat = 0
    var tilt: CGFloat = 0
    var smile: CGFloat = 0
    var alpha: CGFloat = 1
    var glyph: MigGlyph?
    /// 1 — левый глаз (макушка наклонена влево), -1 — правый.
    var side: CGFloat = 1
}

struct MigParticle {
    enum Kind { case spark, zee }
    var kind: Kind
    var x, y, vx, vy, ay, life, max, s, r, vr, wob, grow: CGFloat
    var color: BlikRGB
}

/// Кадр Мига: глаза, цвет, кольцо, подбородок, рот, частицы, наушники.
struct MigFrame {
    var eyes: [MigEyeDraw] = []
    var color = BlikRGB(0xF4EFE6)
    var face: CGFloat = 1
    var ring: CGFloat = 0
    var ringAlpha: CGFloat = 0
    /// Центр острова (под камерой) относительно дома и нижний край острова.
    var center: CGFloat = -115
    var edge: CGFloat = 16
    var chin: CGFloat = 0
    var mouthW: CGFloat = 4
    var mouthC: CGFloat = 0
    var mouthO: CGFloat = 0
    var mouthA: CGFloat = 0
    /// Глаза сидят в капле-подбородке (оба крыла заняты событием).
    var inChin = false
    var phones: CGFloat = 0
    /// Молния под глазами (микрофон выключен): 0 — нет, 1 — застёгнута.
    var zip: CGFloat = 0
    /// Капли-ручки (0 — спрятаны, 1 — дотянулись до цели) и цель.
    var arm: CGFloat = 0
    var armTarget = CGPoint.zero
    /// Рот без подбородка (в полке) — под глазами.
    var mouthAt: CGPoint?
    var particles: [MigParticle] = []
    var file: (CGPoint, CGFloat, CGFloat)?
}

enum MigGeometry {
    static func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    /// Глаз-капля: узкая скруглённая макушка (0,3w), круглое донышко (0,5w), макушка наклонена наружу.
    static func eye(w w0: CGFloat, h h0: CGFloat, lean: CGFloat, side sd: CGFloat) -> Path {
        let w = max(0.3, w0), h = max(0.3, h0)
        let ratio = h / w
        var tp: CGFloat = 0.3
        if ratio < 1.4 { tp = 0.3 + 0.2 * min(1, (1.4 - ratio) / 0.4) }
        if h <= w * 1.02 { return Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h)) }
        let rb = w / 2, rt = w * tp, x1 = -lean * w * sd, y1 = -h / 2 + rt, y2 = h / 2 - rb
        let dx = -x1, dy = y2 - y1, d = max(0.0001, hypot(dx, dy))
        if d <= rb - rt + 0.01 { return circle(CGPoint(x: 0, y: y2), rb) }
        let ux = dx / d, uy = dy / d, k = (rt - rb) / d, s = sqrt(max(0, 1 - k * k))
        let a = CGPoint(x: k * ux - s * uy, y: k * uy + s * ux), b = CGPoint(x: k * ux + s * uy, y: k * uy - s * ux)
        var hull = Path()
        hull.move(to: CGPoint(x: x1 + rt * a.x, y: y1 + rt * a.y))
        hull.addLine(to: CGPoint(x: x1 + rt * b.x, y: y1 + rt * b.y))
        hull.addLine(to: CGPoint(x: rb * b.x, y: y2 + rb * b.y))
        hull.addLine(to: CGPoint(x: rb * a.x, y: y2 + rb * a.y))
        hull.closeSubpath()
        return circle(CGPoint(x: x1, y: y1), rt).union(circle(CGPoint(x: 0, y: y2), rb)).union(hull)
    }

    /// Верхнее веко-срез: tilt < 0 — «домик», tilt > 0 — строгий прищур.
    static func lid(w: CGFloat, h: CGFloat, lid: CGFloat, tilt: CGFloat, side sd: CGFloat) -> Path {
        let X = w / 2 + 4
        func yl(_ x: CGFloat) -> CGFloat { -h / 2 + lid * h + tilt * (sd * x) / (w / 2) * h * 0.4 }
        var p = Path()
        p.move(to: CGPoint(x: -X, y: -h * 2 - 8))
        p.addLine(to: CGPoint(x: X, y: -h * 2 - 8))
        p.addLine(to: CGPoint(x: X, y: yl(X)))
        p.addLine(to: CGPoint(x: -X, y: yl(-X)))
        p.closeSubpath()
        return p
    }

    /// Глаз со всеми срезами: верхнее веко и нижнее (тот же глаз ниже и шире — остаётся месяц ∩).
    static func shapedEye(_ e: MigEyeDraw) -> Path {
        var p = eye(w: e.w, h: e.h, lean: 0.06, side: e.side)
        let lid = BlikGeometry.clamp(e.lid, 0, 1.05)
        if lid > 0.002 || abs(e.tilt) > 0.002 {
            p = p.subtracting(self.lid(w: e.w, h: e.h, lid: lid, tilt: e.tilt, side: e.side))
        }
        let sm = BlikGeometry.clamp(e.smile, 0, 1.05)
        if sm > 0.01 {
            // Нижнее веко — широкий овал снизу: остаётся толстый месяц ∩ (≥ 2,6 pt при глазе 13 pt).
            let ry = e.h * 0.45, rx = e.w * 0.7, cy = e.h * (0.95 - 0.785 * sm)
            p = p.subtracting(Path(ellipseIn: CGRect(x: -rx, y: cy - ry, width: 2 * rx, height: 2 * ry)))
        }
        return p
    }

    /// Ключ кэша формы глаза: размеры и срезы, округлённые до сотых долей пункта.
    private struct EyeKey: Hashable { let w, h, lid, tilt, smile, side: Int }
    private static var eyeCache: [EyeKey: Path] = [:]

    /// Тот же глаз, но из кэша: в большинстве поз форма не меняется, а булевы операции над контурами дороги.
    static func cachedEye(_ e: MigEyeDraw) -> Path {
        let lid = BlikGeometry.clamp(e.lid, 0, 1.05), sm = BlikGeometry.clamp(e.smile, 0, 1.05)
        let key = EyeKey(w: Int((e.w * 100).rounded()), h: Int((e.h * 100).rounded()),
                         lid: lid > 0.002 ? Int((lid * 500).rounded()) : 0,
                         tilt: abs(e.tilt) > 0.002 ? Int((e.tilt * 500).rounded()) : 0,
                         smile: sm > 0.01 ? Int((sm * 500).rounded()) : 0, side: e.side < 0 ? -1 : 1)
        if let p = eyeCache[key] { return p }
        // Форма строится из округлённых значений — одна и та же для одного ключа.
        var q = e
        q.w = CGFloat(key.w) / 100; q.h = CGFloat(key.h) / 100
        q.lid = CGFloat(key.lid) / 500; q.tilt = CGFloat(key.tilt) / 500; q.smile = CGFloat(key.smile) / 500
        let p = shapedEye(q)
        // Пока глаз в движении, ключи каждый кадр новые — кэш не растёт без предела.
        if eyeCache.count >= 48 { eyeCache.removeAll(keepingCapacity: true) }
        eyeCache[key] = p
        return p
    }

    /// Знаки в единичном квадрате (±1 — половина высоты глаза): линия и заливка.
    static func glyph(_ g: MigGlyph) -> (stroke: Path, fill: Path) {
        var s = Path(), f = Path()
        switch g {
        case .check:
            s.move(to: CGPoint(x: -0.66, y: 0.04)); s.addLine(to: CGPoint(x: -0.2, y: 0.52)); s.addLine(to: CGPoint(x: 0.7, y: -0.5))
        case .bang:
            s.move(to: CGPoint(x: 0, y: -0.86)); s.addLine(to: CGPoint(x: 0, y: 0.22))
            f = circle(CGPoint(x: 0, y: 0.74), 0.17)
        case .question:
            s.move(to: CGPoint(x: -0.48, y: -0.44))
            s.addCurve(to: CGPoint(x: 0.56, y: -0.42), control1: CGPoint(x: -0.48, y: -1), control2: CGPoint(x: 0.56, y: -1))
            s.addCurve(to: CGPoint(x: 0, y: 0.3), control1: CGPoint(x: 0.56, y: -0.04), control2: CGPoint(x: 0, y: 0.02))
            f = circle(CGPoint(x: 0, y: 0.76), 0.16)
        case .bolt:
            f.move(to: CGPoint(x: 0.24, y: -1)); f.addLine(to: CGPoint(x: -0.56, y: 0.14)); f.addLine(to: CGPoint(x: -0.04, y: 0.14))
            f.addLine(to: CGPoint(x: -0.24, y: 1)); f.addLine(to: CGPoint(x: 0.6, y: -0.18)); f.addLine(to: CGPoint(x: 0.06, y: -0.18))
            f.closeSubpath()
        case .star:
            f.move(to: CGPoint(x: 0, y: -1))
            f.addQuadCurve(to: CGPoint(x: 0.78, y: 0), control: CGPoint(x: 0.17, y: -0.17))
            f.addQuadCurve(to: CGPoint(x: 0, y: 1), control: CGPoint(x: 0.17, y: 0.17))
            f.addQuadCurve(to: CGPoint(x: -0.78, y: 0), control: CGPoint(x: -0.17, y: 0.17))
            f.addQuadCurve(to: CGPoint(x: 0, y: -1), control: CGPoint(x: -0.17, y: -0.17))
            f.closeSubpath()
        case .note:
            s.move(to: CGPoint(x: 0.16, y: 0.52)); s.addLine(to: CGPoint(x: 0.16, y: -0.86))
            s.addQuadCurve(to: CGPoint(x: 0.56, y: -0.2), control: CGPoint(x: 0.6, y: -0.66))
            f = Path(ellipseIn: CGRect(x: -0.33, y: -0.25, width: 0.66, height: 0.5))
                .applying(CGAffineTransform(rotationAngle: -22 * .pi / 180).concatenating(CGAffineTransform(translationX: -0.12, y: 0.58)))
        }
        return (s, f)
    }

    nonisolated static func chinHalfWidth(_ height: CGFloat) -> CGFloat { 20 + height * 1.05 }

    /// Нижняя кривая подбородка слева направо — по ней же идёт полоска HUD.
    nonisolated static func addChin(to p: inout Path, center c: CGFloat, edge E: CGFloat, bottom B: CGFloat, half cw: CGFloat) {
        p.addCurve(to: CGPoint(x: c, y: B), control1: CGPoint(x: c - cw * 0.42, y: E), control2: CGPoint(x: c - cw * 0.55, y: B))
        p.addCurve(to: CGPoint(x: c + cw, y: E), control1: CGPoint(x: c + cw * 0.55, y: B), control2: CGPoint(x: c + cw * 0.42, y: E))
    }

    /// Капля-подбородок под камерой: выпуклость нижнего края острова.
    static func chin(center c: CGFloat, edge E: CGFloat, height ch: CGFloat) -> Path {
        let cw = chinHalfWidth(ch)
        var p = Path()
        p.move(to: CGPoint(x: c - cw, y: E - 1))
        p.addLine(to: CGPoint(x: c - cw, y: E))
        addChin(to: &p, center: c, edge: E, bottom: E + ch, half: cw)
        p.addLine(to: CGPoint(x: c + cw, y: E - 1))
        p.closeSubpath()
        return p
    }
}

enum MigPainter {
    /// `ctx` уже сдвинут в точку дома (и отражён, если Миг слева).
    static func draw(_ f: MigFrame, mirrored: Bool, in ctx: GraphicsContext) {
        let col = f.color.color
        var w = ctx
        w.opacity = Double(BlikGeometry.clamp(f.face, 0, 1))

        // Подбородок и рот.
        if f.chin > 0.3 {
            w.fill(MigGeometry.chin(center: f.center, edge: f.edge, height: f.chin), with: .color(.black))
            let ma = BlikGeometry.clamp(f.mouthA, 0, 1) * BlikGeometry.clamp((f.chin - 6) / 5, 0, 1)
            if ma > 0.01 {
                let mx = f.center, my = f.inChin ? f.edge + f.chin - 5 : f.edge + f.chin * 0.5
                let mw = f.mouthW, mc = f.mouthC, mo = BlikGeometry.clamp(f.mouthO, 0, 1)
                var m = Path()
                m.move(to: CGPoint(x: mx - mw, y: my - mc * 0.3))
                m.addQuadCurve(to: CGPoint(x: mx + mw, y: my - mc * 0.3), control: CGPoint(x: mx, y: my + mc * 1.2))
                var c = w
                c.opacity = Double(ma * (1 - mo))
                c.stroke(m, with: .color(col), style: StrokeStyle(lineWidth: max(1.6, mw * 0.28), lineCap: .round))
                var o = w
                o.opacity = Double(ma * mo)
                let rx = max(0.5, mw * 0.62), ry = max(0.5, mw * 0.8 * mo)
                o.fill(Path(ellipseIn: CGRect(x: mx - rx, y: my - ry, width: 2 * rx, height: 2 * ry)), with: .color(col))
            }
        }

        // Рот под глазами (в полке).
        if let at = f.mouthAt, f.mouthA > 0.01 {
            let mw = f.mouthW, mc = f.mouthC, mo = BlikGeometry.clamp(f.mouthO, 0, 1), ma = BlikGeometry.clamp(f.mouthA, 0, 1)
            var m = Path()
            m.move(to: CGPoint(x: at.x - mw, y: at.y - mc * 0.3))
            m.addQuadCurve(to: CGPoint(x: at.x + mw, y: at.y - mc * 0.3), control: CGPoint(x: at.x, y: at.y + mc * 1.2))
            var c = w
            c.opacity = Double(ma * (1 - mo))
            c.stroke(m, with: .color(col), style: StrokeStyle(lineWidth: max(1.6, mw * 0.28), lineCap: .round))
            var o = w
            o.opacity = Double(ma * mo)
            let rx = max(0.5, mw * 0.62), ry = max(0.5, mw * 0.8 * mo)
            o.fill(Path(ellipseIn: CGRect(x: at.x - rx, y: at.y - ry, width: 2 * rx, height: 2 * ry)), with: .color(col))
        }

        // Капли-ручки: широкое основание, тонкая шейка, круглый кончик; чёрные, как остров, с тонкой обводкой.
        if f.arm > 0.01 {
            let bases = [CGPoint(x: -4, y: 11), CGPoint(x: 4, y: 11)]
            for (i, b) in bases.enumerated() {
                let t = CGPoint(x: f.armTarget.x, y: f.armTarget.y + (i == 0 ? -2.5 : 2.5))
                let tip = CGPoint(x: b.x + (t.x - b.x) * f.arm, y: b.y + (t.y - b.y) * f.arm)
                let dx = tip.x - b.x, dy = tip.y - b.y, len = max(0.001, hypot(dx, dy))
                let nx = -dy / len, ny = dx / len
                var p = Path()
                p.move(to: CGPoint(x: b.x + nx * 4.2, y: b.y + ny * 4.2))
                p.addQuadCurve(to: CGPoint(x: tip.x + nx * 2, y: tip.y + ny * 2),
                               control: CGPoint(x: (b.x + tip.x) / 2 + nx * 1.1, y: (b.y + tip.y) / 2 + ny * 1.6))
                p.addLine(to: CGPoint(x: tip.x - nx * 2, y: tip.y - ny * 2))
                p.addQuadCurve(to: CGPoint(x: b.x - nx * 4.2, y: b.y - ny * 4.2),
                               control: CGPoint(x: (b.x + tip.x) / 2 - nx * 1.1, y: (b.y + tip.y) / 2 - ny * 1.6))
                p.closeSubpath()
                let arm = p.union(MigGeometry.circle(tip, 3.6))
                w.fill(arm, with: .color(.black))
                w.stroke(arm, with: .color(col.opacity(0.55)), lineWidth: 1)
            }
        }

        // Частицы — тёплые искры и «z».
        for q in f.particles {
            let u = q.life / q.max
            let a = u < 0.15 ? u / 0.15 : 1 - max(0, (u - 0.55) / 0.45)
            let pop = u < 0.2 ? 0.4 + 0.75 * (u / 0.2) : 1.15 - 0.15 * min(1, (u - 0.2) / 0.15)
            let sc = q.s * pop * (1 + q.grow * u), wx = q.wob > 0 ? sin(q.life * 5) * q.wob : 0
            var c = w
            c.opacity = Double(BlikGeometry.clamp(a, 0, 1))
            c.translateBy(x: q.x + wx, y: q.y)
            if mirrored { c.scaleBy(x: -1, y: 1) }
            c.rotate(by: .degrees(Double(q.r)))
            c.scaleBy(x: sc, y: sc)
            switch q.kind {
            case .spark:
                c.fill(BlikGeometry.star4(x: 0, y: 0, s: 4).applying(CGAffineTransform(scaleX: 1, y: 1)), with: .color(q.color.color))
            case .zee:
                var z = Path()
                z.move(to: CGPoint(x: -2.6, y: -2.6)); z.addLine(to: CGPoint(x: 2.6, y: -2.6))
                z.addLine(to: CGPoint(x: -2.6, y: 2.6)); z.addLine(to: CGPoint(x: 2.6, y: 2.6))
                c.stroke(z, with: .color(q.color.color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            }
        }

        if let (p, s, o) = f.file {
            var c = w
            c.opacity = Double(o)
            let fl = BulkGeometry.file(x: p.x, y: p.y, s: 1.5 * s)
            c.fill(fl.sheet, with: .color(Color(hex: 0xEEF1F7)))
            c.fill(fl.fold, with: .color(Color(hex: 0xC3CAD8)))
            c.stroke(fl.lines, with: .color(Color(hex: 0x9AA3B5)), lineWidth: 0.9 * s)
        }

        // Кольцо прогресса вокруг правого глаза (таймер, загрузка).
        if f.ringAlpha > 0.01, f.eyes.count == 2 {
            let e = f.eyes[1], r = e.h * 0.55 + 2.4
            var ring = Path()
            ring.addArc(center: CGPoint(x: e.x, y: e.y), radius: r, startAngle: .degrees(-90), endAngle: .degrees(270), clockwise: false)
            var c = w
            c.opacity = Double(BlikGeometry.clamp(f.ringAlpha, 0, 1))
            let st = StrokeStyle(lineWidth: 1.6, lineCap: .round)
            c.stroke(ring, with: .color(col.opacity(0.2)), style: st)
            c.stroke(ring.trimmedPath(from: 0, to: BlikGeometry.clamp(f.ring, 0, 1)), with: .color(col), style: st)
        }

        // Глаза: сначала мягкое свечение 1 pt, потом сами капли и знаки.
        // Контур глаза считается один раз на кадр — для свечения и для чёткого слоя.
        let eyePaths: [Path?] = f.eyes.map { e in e.alpha > 0.01 && e.glyph == nil ? MigGeometry.cachedEye(e) : nil }
        func paintEyes(_ c: inout GraphicsContext) {
            for (i, e) in f.eyes.enumerated() where e.alpha > 0.01 {
                var g = c
                g.opacity = Double(BlikGeometry.clamp(e.alpha, 0, 1))
                g.translateBy(x: e.x, y: e.y)
                g.rotate(by: .degrees(Double(e.rot)))
                g.scaleBy(x: max(0.04, e.sx), y: max(0.04, e.sy))
                if let gl = e.glyph {
                    if mirrored { g.scaleBy(x: -1, y: 1) }
                    let gs = e.h * 0.5 * (gl == .star ? 1.15 : 1)
                    g.scaleBy(x: gs, y: gs)
                    let p = MigGeometry.glyph(gl)
                    g.stroke(p.stroke, with: .color(col), style: StrokeStyle(lineWidth: max(1.8, e.h * 0.15) / gs, lineCap: .round, lineJoin: .round))
                    g.fill(p.fill, with: .color(col))
                } else {
                    if let p = eyePaths[i] { g.fill(p, with: .color(col)) }
                }
            }
        }
        w.drawLayer { glow in
            glow.opacity = 0.55
            glow.addFilter(.blur(radius: 1))
            paintEyes(&glow)
        }
        w.drawLayer { crisp in paintEyes(&crisp) }

        // Молния под глазами — у Мига нет рта, молния и есть знак «микрофон выключен».
        if f.zip > 0.001, f.eyes.count == 2 {
            let l = f.eyes[0], r = f.eyes[1]
            // Глаза разошлись по разным крыльям — молния под своим (правым) глазом.
            let near = abs(r.x - l.x) < 30
            let cx = near ? (l.x + r.x) / 2 : r.x
            let bottom = near ? max(l.y + l.h / 2, r.y + r.h / 2) : r.y + r.h / 2
            let hw = min(5.6, max(4, (near ? abs(r.x - l.x) : 14) * 0.4))
            MicZipper.draw(w, x0: cx - hw, x1: cx + hw, y: bottom + 2.8, bend: 0.3, line: 1.3, tooth: 1.25, tab: 1.35, z: f.zip, color: col)
        }

        // Наушники: дужка над глазами и чашечки по бокам.
        if f.phones > 0.01, f.eyes.count == 2 {
            let k = min(1, f.phones), l = f.eyes[0], r = f.eyes[1]
            let top = min(l.y - l.h / 2, r.y - r.h / 2) - 4 - (1 - k) * 8
            let x0 = l.x - l.w / 2 - 3, x1 = r.x + r.w / 2 + 3, base = (l.y + r.y) / 2 - 1 - (1 - k) * 8
            var c = w
            c.opacity = Double(min(1, k * 1.6))
            var band = Path()
            band.move(to: CGPoint(x: x0, y: base))
            band.addQuadCurve(to: CGPoint(x: x1, y: base), control: CGPoint(x: (x0 + x1) / 2, y: 2 * top - base))
            c.stroke(band, with: .color(col), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            for x in [x0, x1] {
                let cup = Path(roundedRect: CGRect(x: x - 1.8, y: base - 1, width: 3.6, height: 7), cornerRadius: 1.8)
                c.fill(cup, with: .color(col))
            }
        }
    }
}
