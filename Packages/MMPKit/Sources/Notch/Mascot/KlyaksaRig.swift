import Core
import SwiftUI

/// Клякса — чернильная капля в своей лужице. Риг в единицах u: (0, 0) — центр «пола», y вниз,
/// тело ≈ 72×46u, вся фигура ≈ 50u. Контур — старт и 9 кубических сегментов одной топологии
/// у кляксы и у капли, поэтому они морфятся простой интерполяцией точек (`tear`).

enum KColor {
    static let mint = BlikRGB(0x6FF5DC)
    static let coral = BlikRGB(0xFF8A8A)
    static let amber = BlikRGB(0xFFC24B)
    static let red = BlikRGB(0xFF5A5F)
    static let violet = BlikRGB(0xA28CFF)
    static let green = BlikRGB(0x7CFFB0)
    static let paper = BlikRGB(0xEEF2F7)
    static let arm = BlikRGB(0x2C313C)
    static let spark = BlikRGB(0xFFF1A8)
}

enum KEye: Equatable { case pill, wide, dot, half, sly, happy, closed, line, squint, wink }
enum KMouth: Equatable { case smile, grin, o, flat, wavy, frown, smirk, shh, none }
enum KRim: Equatable {
    case mint, amber, red, violet, green
    var rgb: BlikRGB {
        switch self {
        case .mint: KColor.mint
        case .amber: KColor.amber
        case .red: KColor.red
        case .violet: KColor.violet
        case .green: KColor.green
        }
    }
}

/// Кончик щупальца: в координатах тела (или абсолютных, `abs`), изгиб `b`, рисуется перед телом (`f`).
struct KHand: Equatable {
    var x: CGFloat
    var y: CGFloat
    var b: CGFloat = -4
    var f = false
    var abs = false
}

/// Предмет, который Клякса держит, показывает или роняет.
struct KProp {
    enum Kind { case file, ring, note, card, sign, battery, check, bolt, z, sweat, spark, dot, ink, ripple, pod }
    var k: Kind
    var x: CGFloat
    var y: CGFloat
    var s: CGFloat = 1
    var a: CGFloat = 1
    var rot: CGFloat = 0
    var c: BlikRGB?
    var v: CGFloat = 0.6
    var r: CGFloat = 2
    var w: CGFloat = 6
    /// Сдвигается вместе с телом.
    var rel = false
    /// За телом.
    var back = false
    /// Держит щупальце: 0 — левое, 1 — правое (рисуется вместе с ним).
    var arm: Int?
}

/// Поза на кадр. Импульсы (`ix`…`ir`) не смешиваются между состояниями, а добавляются поверх.
struct KRig {
    var x: CGFloat = 0, y: CGFloat = 0, sx: CGFloat = 1, sy: CGFloat = 1, rot: CGFloat = 0
    var lx: CGFloat = 0, ly: CGFloat = 0
    var eye: KEye = .pill
    var open: CGFloat = 1
    var tilt: CGFloat = 0
    var mouth: KMouth = .smile
    var mo: CGFloat = 1
    var blush: CGFloat = 0
    var hl = KHand(x: -36, y: -10)
    var hr = KHand(x: 38, y: -13)
    var dx: CGFloat = 31, dy: CGFloat = -38
    var dc = KColor.mint
    var da: CGFloat = 0.85
    var dr: CGFloat = 3.2
    var drop = true
    var dropBack = false
    var nub: CGFloat = 0, nubA: CGFloat = 1
    var tear: CGFloat = 0
    var sag: CGFloat = 0
    var fill: CGFloat = 0
    var rim: KRim = .mint
    var rimA: CGFloat = 1
    /// Яркость глаз (громкость, сон).
    var glow: CGFloat = 1
    var props: [KProp] = []
    var noBlink = false
    /// Рот на молнии (микрофон выключен): 0 — обычный рот, 1 — застёгнут.
    var zip: CGFloat = 0
    var ix: CGFloat = 0, iy: CGFloat = 0, isx: CGFloat = 0, isy: CGFloat = 0, ir: CGFloat = 0
}

enum KGeo {
    typealias Seg = [CGFloat]
    static let frontP: [CGFloat] = [-38, -0.6]
    static let front: [Seg] = [
        [-32.6, -1.6, -27.4, -4.4, -26, -11],
        [-28.2, -31, -18.5, -46, -4.5, -46],
        [11, -46, 24.2, -37.5, 24.4, -23],
        [24.6, -17.6, 26.6, -15, 28.2, -11.6],
        [29.6, -8.4, 35.8, -6.6, 35.4, -0.8],
        [35, 3.6, 28.4, 4.6, 27, 1],
        [22.4, 3.4, 10, 3.6, 6.4, -0.2],
        [4.2, 2.1, -4.6, 2.3, -6.4, -0.2],
        [-12, 3.6, -29, 2.8, -38, -0.6],
    ]
    static let dropP: [CGFloat] = [-19.6, -12]
    static let drop: [Seg] = [
        [-20.2, -15.6, -19.4, -19.8, -16.8, -24.6],
        [-12.2, -33.2, -5.2, -42.4, 0, -49],
        [5.2, -42.4, 12.2, -33.2, 16.8, -24.6],
        [19.4, -19.8, 20.2, -15.6, 19.6, -12],
        [19.6, -8, 18.6, -4.2, 15.8, -1.6],
        [13, 1, 9, 2.2, 5, 2.6],
        [2, 2.9, -2, 2.9, -5, 2.6],
        [-9, 2.2, -13, 1, -15.8, -1.6],
        [-18.6, -4.2, -19.6, -8, -19.6, -12],
    ]
    static let shoulders = [CGPoint(x: -22, y: -20), CGPoint(x: 22, y: -20)]
    /// Глаза [cx, cy, w, h]: малый слева, большой справа — оба сдвинуты к подтёку.
    static let eyes: [[CGFloat]] = [[-5, -19.6, 6, 10], [12, -21, 8, 13.5]]
    static let mouth = CGPoint(x: 3.6, y: -10)
    static let cheeks = [CGPoint(x: -9, y: -11.6), CGPoint(x: 19.5, y: -12.6)]
    static let bead = CGPoint(x: 31.8, y: -2.6)

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    /// Контур тела: морф в каплю (`tear`), шевеление лап (`nub`), провисание подтёка (`sag`).
    static func body(tear: CGFloat, ph: CGFloat, amp: CGFloat, sag: CGFloat) -> Path {
        let t = max(0, min(1, tear))
        let p = CGPoint(x: lerp(frontP[0], dropP[0], t), y: lerp(frontP[1], dropP[1], t))
        var s = front.enumerated().map { i, a in a.enumerated().map { j, v in lerp(v, drop[i][j], t) } }
        let am = amp * (1 - t)
        if am != 0 {
            for i in 0..<3 {
                let w = sin(ph + CGFloat(i) * 2.1) * 1.25 * am
                s[6 + i][1] += w; s[6 + i][3] += w
            }
        }
        let sg = sag * (1 - t)
        if sg != 0 {
            s[3][5] += sg * 0.6
            s[4][1] += sg * 1.2; s[4][3] += sg * 2.2; s[4][5] += sg * 2.4; s[4][2] += sg * 0.6; s[4][4] += sg * 0.4
            s[5][1] += sg * 2.6; s[5][3] += sg * 1.6; s[5][0] += sg * 0.4
        }
        var path = Path()
        path.move(to: p)
        for a in s {
            path.addCurve(to: CGPoint(x: a[4], y: a[5]), control1: CGPoint(x: a[0], y: a[1]), control2: CGPoint(x: a[2], y: a[3]))
        }
        path.closeSubpath()
        return path
    }

    static func pill(_ cx: CGFloat, _ cy: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path {
        let r = min(w, h) / 2
        return Path(roundedRect: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), cornerRadius: r)
    }

    /// Нижний полукруг от (cx + r, cy) к (cx − r, cy) через низ.
    static func addBottomArc(_ p: inout Path, cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let k: CGFloat = 0.5523 * r
        p.addCurve(to: CGPoint(x: cx, y: cy + r), control1: CGPoint(x: cx + r, y: cy + k), control2: CGPoint(x: cx + k, y: cy + r))
        p.addCurve(to: CGPoint(x: cx - r, y: cy), control1: CGPoint(x: cx - k, y: cy + r), control2: CGPoint(x: cx - r, y: cy + k))
    }

    /// Капля остриём вверх (капелька-огонёк, чернильная капля).
    static func teardrop(_ r: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: -1.95 * r))
        p.addCurve(to: CGPoint(x: r, y: 0), control1: CGPoint(x: 0.55 * r, y: -1.25 * r), control2: CGPoint(x: r, y: -0.62 * r))
        addBottomArc(&p, cx: 0, cy: 0, r: r)
        p.addCurve(to: CGPoint(x: 0, y: -1.95 * r), control1: CGPoint(x: -r, y: -0.62 * r), control2: CGPoint(x: -0.55 * r, y: -1.25 * r))
        p.closeSubpath()
        return p
    }

    /// Глаз: форма строится от размера своего глаза (k = w / 7), так асимметрия сохраняется во всех эмоциях.
    static func eye(_ m: KEye, _ cx: CGFloat, _ cy: CGFloat, _ o: CGFloat, side: Int, _ w: CGFloat, _ h: CGFloat) -> (Path, Bool) {
        let k = w / 7
        switch m {
        case .wide: return (pill(cx, cy, w * 1.18, max(1.4, h * 1.15 * o)), true)
        case .dot: return (pill(cx, cy + 1.5 * k, 4.4 * k, max(1.4, 4.4 * k * o)), true)
        case .half, .sly:
            let hh = max(3.6 * k, h * 0.55 * o), x = cx - w / 2, y = cy - hh / 2 + 2 * k
            var p = Path()
            p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x + w, y: y))
            p.addLine(to: CGPoint(x: x + w, y: y + hh - w / 2))
            addBottomArc(&p, cx: cx, cy: y + hh - w / 2, r: w / 2)
            p.closeSubpath()
            return (p, true)
        case .happy:
            var p = Path()
            p.move(to: CGPoint(x: cx - 4 * k, y: cy + 2.5 * k))
            p.addQuadCurve(to: CGPoint(x: cx + 4 * k, y: cy + 2.5 * k), control: CGPoint(x: cx, y: cy - 5.5 * k))
            return (p, false)
        case .closed:
            var p = Path()
            p.move(to: CGPoint(x: cx - 4 * k, y: cy))
            p.addQuadCurve(to: CGPoint(x: cx + 4 * k, y: cy), control: CGPoint(x: cx, y: cy + 4.5 * k))
            return (p, false)
        case .line:
            var p = Path()
            p.move(to: CGPoint(x: cx - 4 * k, y: cy + 1)); p.addLine(to: CGPoint(x: cx + 4 * k, y: cy + 1))
            return (p, false)
        case .squint:
            let s: CGFloat = side == 0 ? 1 : -1
            var p = Path()
            p.move(to: CGPoint(x: cx - 3.4 * k * s, y: cy - 4 * k))
            p.addLine(to: CGPoint(x: cx + 3 * k * s, y: cy))
            p.addLine(to: CGPoint(x: cx - 3.4 * k * s, y: cy + 4 * k))
            return (p, false)
        case .wink:
            return side == 1 ? eye(.happy, cx, cy, o, side: side, w, h) : eye(.pill, cx, cy, o, side: side, w, h)
        case .pill:
            return (pill(cx, cy, w, max(1.4, h * o)), true)
        }
    }

    static func mouth(_ m: KMouth, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat) -> (Path, Bool)? {
        var p = Path()
        switch m {
        case .smile:
            p.move(to: CGPoint(x: x - 3.2, y: y - 1)); p.addQuadCurve(to: CGPoint(x: x + 3.2, y: y - 1), control: CGPoint(x: x, y: y + 2.6 * k))
            return (p, false)
        case .grin:
            p.move(to: CGPoint(x: x - 4.2, y: y - 1.6)); p.addQuadCurve(to: CGPoint(x: x + 4.2, y: y - 1.6), control: CGPoint(x: x, y: y + 6 * k))
            p.closeSubpath()
            return (p, true)
        case .o: return (pill(x, y + 0.5, 3.4 * k, 4.2 * k), true)
        case .flat:
            p.move(to: CGPoint(x: x - 2.6, y: y)); p.addLine(to: CGPoint(x: x + 2.6, y: y))
            return (p, false)
        case .wavy:
            p.move(to: CGPoint(x: x - 4, y: y))
            for (i, cy) in [-1.6, 1.6, -1.6, 1.6].enumerated() {
                let x0 = x - 4 + CGFloat(i) * 2
                p.addQuadCurve(to: CGPoint(x: x0 + 2, y: y), control: CGPoint(x: x0 + 1, y: y + CGFloat(cy)))
            }
            return (p, false)
        case .frown:
            p.move(to: CGPoint(x: x - 3.2, y: y + 1.6)); p.addQuadCurve(to: CGPoint(x: x + 3.2, y: y + 1.6), control: CGPoint(x: x, y: y - 2))
            return (p, false)
        case .smirk:
            p.move(to: CGPoint(x: x - 3.4, y: y)); p.addQuadCurve(to: CGPoint(x: x + 3.6, y: y - 1.8), control: CGPoint(x: x + 0.5, y: y + 2.2))
            return (p, false)
        case .shh: return (pill(x, y + 0.4, 2.2 * k, 2.2 * k), true)
        case .none: return nil
        }
    }

    /// Тянущаяся чернильная нить: от (x1, y1) к (x2, y2), толщина w1 → w2, прогиб `sag`.
    static func thread(_ a: CGPoint, _ b: CGPoint, _ w1: CGFloat, _ w2: CGFloat, sag: CGFloat) -> Path {
        let dx = b.x - a.x, dy = b.y - a.y, L = max(0.001, hypot(dx, dy)), nx = -dy / L, ny = dx / L
        let mx = (a.x + b.x) / 2 + nx * sag, my = (a.y + b.y) / 2 + ny * sag, wm = (w1 + w2) / 4
        var p = Path()
        p.move(to: CGPoint(x: a.x + nx * w1 / 2, y: a.y + ny * w1 / 2))
        p.addQuadCurve(to: CGPoint(x: b.x + nx * w2 / 2, y: b.y + ny * w2 / 2), control: CGPoint(x: mx + nx * wm, y: my + ny * wm))
        p.addLine(to: CGPoint(x: b.x - nx * w2 / 2, y: b.y - ny * w2 / 2))
        p.addQuadCurve(to: CGPoint(x: a.x - nx * w1 / 2, y: a.y - ny * w1 / 2), control: CGPoint(x: mx - nx * wm, y: my - ny * wm))
        p.closeSubpath()
        return p
    }
}

// MARK: - Рисование

enum KPainter {
    private static func c(_ rgb: BlikRGB, _ a: CGFloat = 1) -> Color { rgb.color.opacity(Double(a)) }

    /// Свечение: размытая копия под чёткой. `blur` — в pt экрана.
    private static func glowFill(_ ctx: GraphicsContext, _ p: Path, _ col: Color, blur: CGFloat) {
        let g = ctx
        g.drawLayer { l in
            l.addFilter(.blur(radius: blur))
            l.fill(p, with: .color(col))
        }
        ctx.fill(p, with: .color(col))
    }

    private static func glowStroke(_ ctx: GraphicsContext, _ p: Path, _ col: Color, width: CGFloat, blur: CGFloat) {
        let st = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        let g = ctx
        g.drawLayer { l in
            l.addFilter(.blur(radius: blur))
            l.stroke(p, with: .color(col), style: st)
        }
        ctx.stroke(p, with: .color(col), style: st)
    }

    /// Фигура целиком. `ctx` уже сдвинут в якорь и отмасштабирован (1u = scale pt).
    static func draw(_ r: KRig, scale: CGFloat, in ctx: GraphicsContext) {
        let small = scale < 0.6, detail = scale > 1
        let blur: CGFloat = 1.5
        let te = max(0, min(1, r.tear)), sq = 1 - 0.32 * te
        let rad = r.rot * .pi / 180, cs = cos(rad), sn = sin(rad)
        func T(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
            CGPoint(x: r.x + px * r.sx * cs - py * r.sy * sn, y: r.y + px * r.sx * sn + py * r.sy * cs)
        }
        let mint = KColor.mint

        func arm(_ h0: KHand, _ i: Int) {
            let h = h0.abs ? CGPoint(x: h0.x, y: h0.y) : CGPoint(x: r.x + h0.x, y: r.y + h0.y)
            let side: CGFloat = i == 1 ? 1 : -1
            let sp = T(KGeo.shoulders[i].x * sq, KGeo.shoulders[i].y)
            let dx = h.x - sp.x, dy = h.y - sp.y, L = max(1, hypot(dx, dy))
            let px = -dy / L * side * h0.b, py = dx / L * side * h0.b
            var p = Path()
            p.move(to: sp)
            p.addCurve(to: h, control1: CGPoint(x: sp.x + dx * 0.3 + px, y: sp.y + dy * 0.3 + py),
                       control2: CGPoint(x: sp.x + dx * 0.7 + px * 0.9, y: sp.y + dy * 0.7 + py * 0.9))
            ctx.stroke(p, with: .color(c(KColor.arm)), style: StrokeStyle(lineWidth: 5.4, lineCap: .round))
            for pr in r.props where pr.arm == i { prop(pr, in: ctx, blur: blur) }
            glowFill(ctx, Path(ellipseIn: CGRect(x: h.x - 2.8, y: h.y - 2.8, width: 5.6, height: 5.6)), c(mint), blur: blur)
        }

        func droplet() {
            guard r.drop, r.da > 0.01 else { return }
            var d = ctx
            d.translateBy(x: r.x + r.dx, y: r.y + r.dy)
            glowFill(d, KGeo.teardrop(r.dr), c(r.dc, r.da), blur: blur)
            d.fill(Path(ellipseIn: CGRect(x: -0.36 * r.dr - 0.28 * r.dr, y: -0.2 * r.dr - 0.4 * r.dr, width: 0.56 * r.dr, height: 0.8 * r.dr)),
                   with: .color(.white.opacity(Double(r.da * 0.75))))
        }

        func props(back: Bool) {
            for p in r.props where p.arm == nil && p.back == back {
                var q = p
                if q.rel { q.x += r.x; q.y += r.y }
                prop(q, in: ctx, blur: blur)
            }
        }

        props(back: true)
        if r.dropBack { droplet() }
        if !r.hl.f { arm(r.hl, 0) }
        if !r.hr.f { arm(r.hr, 1) }

        // Тело.
        var b = ctx
        b.translateBy(x: r.x, y: r.y)
        b.rotate(by: .degrees(Double(r.rot)))
        b.scaleBy(x: r.sx, y: r.sy)
        let body = KGeo.body(tear: te, ph: r.nub, amp: r.nubA, sag: r.sag)
        b.fill(body, with: .linearGradient(Gradient(stops: [
            .init(color: Color(hex: 0x3A3F4D), location: 0),
            .init(color: Color(hex: 0x1B1E26), location: 0.48),
            .init(color: Color(hex: 0x0D0F14), location: 1),
        ]), startPoint: CGPoint(x: 0, y: -46 - 3 * te), endPoint: CGPoint(x: 0, y: 3.6)))
        if r.fill > 0 {
            var ch = b
            ch.clip(to: body)
            ch.opacity = 0.6
            let top = 3 - 52 * r.fill
            ch.fill(Path(CGRect(x: -40, y: top, width: 80, height: 60)), with: .linearGradient(
                Gradient(stops: [.init(color: c(KColor.green, 0.95), location: 0), .init(color: c(KColor.mint, 0.3), location: 1)]),
                startPoint: CGPoint(x: 0, y: top + 60), endPoint: CGPoint(x: 0, y: top)))
        }
        if te < 0.6 {
            let bdx = r.sag * 0.5, bdy = r.sag * 2.2
            b.fill(Path(ellipseIn: CGRect(x: KGeo.bead.x - 1.3 + bdx - 1.1, y: KGeo.bead.y - 1.4 + bdy - 1.1, width: 2.2, height: 2.2)),
                   with: .color(.white.opacity(Double(0.34 * (1 - te)))))
        }
        // Блик слева сверху.
        do {
            let hx = -14 * (1 - 0.4 * te), hy = -37 - 4 * te
            var h = b
            h.translateBy(x: hx, y: hy)
            h.rotate(by: .degrees(Double(-32 - 30 * te)))
            let rx = 6 - 1.6 * te
            h.fill(Path(ellipseIn: CGRect(x: -rx, y: -2.6, width: 2 * rx, height: 5.2)), with: .color(.white.opacity(0.15)))
        }
        // Мятный ободок: светит макушка и правый бок с подтёком, левый гаснет.
        let rim = r.rim.rgb
        b.stroke(body, with: .linearGradient(Gradient(stops: [
            .init(color: c(rim, 0.95 * r.rimA), location: 0),
            .init(color: c(rim, 0.7 * r.rimA), location: 0.3),
            .init(color: c(rim, 0.3 * r.rimA), location: 0.52),
            .init(color: c(rim, 0), location: 0.7),
        ]), startPoint: CGPoint(x: 32.1, y: -46), endPoint: CGPoint(x: -34.3, y: 4.6)), lineWidth: 1.8)
        // Щёчки.
        if r.blush > 0, !small {
            for q in KGeo.cheeks {
                let cx = q.x * sq + r.lx * 0.4
                b.fill(Path(ellipseIn: CGRect(x: cx - 4.2, y: q.y - 2.4, width: 8.4, height: 4.8)), with: .color(c(KColor.coral, min(1, r.blush) * 0.85)))
            }
        }
        // Глаза.
        let ec = c(mint.bright(r.glow))
        for (i, E) in KGeo.eyes.enumerated() {
            let cx = E[0] * sq + r.lx, cy = E[1] + r.ly
            let (p, filled) = KGeo.eye(r.eye, cx, cy, r.open, side: i, E[2], E[3])
            var e = b
            if r.tilt != 0 {
                e.translateBy(x: cx, y: cy); e.rotate(by: .degrees(Double((i == 1 ? -1 : 1) * r.tilt))); e.translateBy(x: -cx, y: -cy)
            }
            if filled { glowFill(e, p, ec, blur: blur) } else { glowStroke(e, p, ec, width: 2.5 * max(0.8, E[2] / 7), blur: blur) }
            if detail, r.eye == .pill || r.eye == .wide, r.open > 0.55 {
                let rr = 1.15 * E[2] / 7
                e.fill(Path(ellipseIn: CGRect(x: cx + E[2] * 0.2 - rr, y: cy - E[3] * 0.26 * r.open - rr, width: 2 * rr, height: 2 * rr)),
                       with: .color(.white.opacity(0.92)))
            }
        }
        // Молния вместо рта — и на 20 pt: в крыле она и есть знак «микрофон выключен».
        if r.zip > 0.001 {
            let mx = KGeo.mouth.x * sq + r.lx * 0.7, my = KGeo.mouth.y + r.ly * 0.5, hw: CGFloat = small ? 7.5 : 5.2
            MicZipper.draw(b, x0: mx - hw, x1: mx + hw, y: my, bend: 0.5, line: small ? 2.6 : 1.7, tooth: small ? 2.3 : 1.6,
                           tab: small ? 2.5 : 1.8, z: r.zip, color: c(mint, 0.92))
        } else if !small, let (m, filled) = KGeo.mouth(r.mouth, KGeo.mouth.x * sq + r.lx * 0.7, KGeo.mouth.y + r.ly * 0.5, r.mo) {
            if filled { b.fill(m, with: .color(c(mint, 0.92))) } else {
                b.stroke(m, with: .color(c(mint, 0.92)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
            }
        }

        props(back: false)
        if r.hl.f { arm(r.hl, 0) }
        if r.hr.f { arm(r.hr, 1) }
        if !r.dropBack { droplet() }
    }

    // MARK: Предметы

    static func prop(_ p: KProp, in ctx0: GraphicsContext, blur: CGFloat) {
        guard p.a > 0.01 else { return }
        var g = ctx0
        g.translateBy(x: p.x, y: p.y)
        g.rotate(by: .degrees(Double(p.rot)))
        g.scaleBy(x: p.s, y: p.s)
        g.opacity *= Double(min(1, p.a))
        let paper = c(KColor.paper)
        func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
        switch p.k {
        case .file:
            var s = Path()
            s.move(to: CGPoint(x: -7, y: -9)); s.addLine(to: CGPoint(x: 2, y: -9)); s.addLine(to: CGPoint(x: 7, y: -4))
            s.addLine(to: CGPoint(x: 7, y: 9)); s.addLine(to: CGPoint(x: -7, y: 9)); s.closeSubpath()
            g.fill(s, with: .color(paper))
            var f = Path()
            f.move(to: CGPoint(x: 2, y: -9)); f.addLine(to: CGPoint(x: 2, y: -4)); f.addLine(to: CGPoint(x: 7, y: -4)); f.closeSubpath()
            g.fill(f, with: .color(Color(hex: 0xB9C3D2)))
            g.fill(rr(-4.5, -1.5, 9, 1.5, 0.75), with: .color(Color(hex: 0x9AA6B8)))
            g.fill(rr(-4.5, 1.8, 6, 1.5, 0.75), with: .color(Color(hex: 0x9AA6B8)))
            var band = g
            band.clip(to: s)
            band.fill(Path(CGRect(x: -7, y: 5.4, width: 14, height: 3.6)), with: .color(c(p.c ?? KColor.mint)))
        case .ring:
            let R: CGFloat = 8, col = c(p.c ?? KColor.coral)
            g.fill(circle(0, 0, R), with: .color(Color(hex: 0x0E1015)))
            g.stroke(circle(0, 0, R), with: .color(Color(hex: 0x3A3F4B)), lineWidth: 2.6)
            var arc = Path()
            arc.addArc(center: .zero, radius: R, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * Double(max(0.001, p.v))), clockwise: false)
            g.stroke(arc, with: .color(col), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            var hand = g
            hand.rotate(by: .degrees(Double(p.v * 360)))
            var hp = Path(); hp.move(to: .zero); hp.addLine(to: CGPoint(x: 0, y: -5))
            hand.stroke(hp, with: .color(paper), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            g.fill(circle(0, 0, 1.4), with: .color(col))
        case .note:
            let col = c(p.c ?? KColor.mint)
            var s = Path()
            s.move(to: CGPoint(x: -1, y: 4.5)); s.addLine(to: CGPoint(x: -1, y: -6)); s.addLine(to: CGPoint(x: 6, y: -8)); s.addLine(to: CGPoint(x: 6, y: 2.6))
            g.stroke(s, with: .color(col), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
            g.fill(Path(ellipseIn: CGRect(x: -5.8, y: 2.6, width: 5.2, height: 4)), with: .color(col))
            g.fill(Path(ellipseIn: CGRect(x: 1.2, y: 0.7, width: 5.2, height: 4)), with: .color(col))
        case .card:
            g.fill(rr(-17, -7, 34, 14, 5), with: .color(Color(hex: 0x2A2E38)))
            g.stroke(rr(-17, -7, 34, 14, 5), with: .color(Color(hex: 0x4A5160)), lineWidth: 0.7)
            g.fill(circle(-10.5, 0, 3.4), with: .color(c(p.c ?? KColor.amber)))
            g.fill(rr(-5, -3.6, 16, 2.2, 1.1), with: .color(paper))
            g.fill(rr(-5, 1.2, 11, 2.2, 1.1), with: .color(Color(hex: 0x8B94A5)))
        case .sign:
            g.fill(rr(-7, -7, 14, 14, 4.5), with: .color(c(p.c ?? KColor.amber)))
            g.fill(rr(-1.2, -4.6, 2.4, 6, 1.2), with: .color(Color(hex: 0x0E1015)))
            g.fill(circle(0, 3.6, 1.35), with: .color(Color(hex: 0x0E1015)))
        case .battery:
            g.fill(rr(-8, -4.5, 15, 9, 2.4), with: .color(Color(hex: 0x0E1015)))
            g.stroke(rr(-8, -4.5, 15, 9, 2.4), with: .color(paper), lineWidth: 1.2)
            g.fill(rr(7.6, -1.8, 1.8, 3.6, 0.8), with: .color(paper))
            g.fill(rr(-6.2, -2.7, max(1, 11.4 * p.v), 5.4, 1.2), with: .color(c(p.c ?? KColor.red)))
        case .check:
            g.fill(circle(0, 0, 8), with: .color(c(p.c ?? KColor.mint)))
            var s = Path()
            s.move(to: CGPoint(x: -3.8, y: 0.2)); s.addLine(to: CGPoint(x: -1, y: 3)); s.addLine(to: CGPoint(x: 3.8, y: -2.4))
            g.stroke(s, with: .color(Color(hex: 0x0E1015)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        case .bolt:
            var s = Path()
            for (i, q) in [(1.6, -8.0), (-5, 1.2), (-0.6, 1.2), (-1.6, 8), (5, -1.2), (0.6, -1.2)].enumerated() {
                let pt = CGPoint(x: q.0, y: q.1)
                if i == 0 { s.move(to: pt) } else { s.addLine(to: pt) }
            }
            s.closeSubpath()
            g.fill(s, with: .color(c(p.c ?? KColor.amber)))
        case .z:
            var s = Path()
            s.move(to: CGPoint(x: -3, y: -3)); s.addLine(to: CGPoint(x: 3, y: -3)); s.addLine(to: CGPoint(x: -3, y: 3)); s.addLine(to: CGPoint(x: 3, y: 3))
            g.stroke(s, with: .color(c(p.c ?? KColor.violet)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        case .sweat:
            var s = Path()
            s.move(to: CGPoint(x: 0, y: -4.5))
            s.addCurve(to: CGPoint(x: 3, y: 1.8), control1: CGPoint(x: 1.8, y: -1.4), control2: CGPoint(x: 3, y: 0.3))
            KGeo.addBottomArc(&s, cx: 0, cy: 1.8, r: 3)
            s.addCurve(to: CGPoint(x: 0, y: -4.5), control1: CGPoint(x: -3, y: 0.3), control2: CGPoint(x: -1.8, y: -1.4))
            g.fill(s, with: .color(Color(hex: 0x8FD8FF)))
        case .spark:
            var s = Path()
            s.move(to: CGPoint(x: 0, y: -5))
            s.addQuadCurve(to: CGPoint(x: 5, y: 0), control: CGPoint(x: 0.7, y: -0.7))
            s.addQuadCurve(to: CGPoint(x: 0, y: 5), control: CGPoint(x: 0.7, y: 0.7))
            s.addQuadCurve(to: CGPoint(x: -5, y: 0), control: CGPoint(x: -0.7, y: 0.7))
            s.addQuadCurve(to: CGPoint(x: 0, y: -5), control: CGPoint(x: -0.7, y: -0.7))
            g.fill(s, with: .color(c(p.c ?? KColor.spark)))
        case .dot:
            g.fill(circle(0, 0, p.r), with: .color(c(p.c ?? KColor.mint)))
        case .ink:
            g.fill(KGeo.teardrop(p.r), with: .color(c(p.c ?? BlikRGB(0x3A3F4D))))
        case .ripple:
            g.stroke(Path(ellipseIn: CGRect(x: -p.w, y: -p.w * 0.28, width: 2 * p.w, height: 2 * p.w * 0.28)), with: .color(c(p.c ?? KColor.mint)), lineWidth: 1)
        case .pod:
            // Наушник у кончика: корпус и ножка.
            g.fill(Path(ellipseIn: CGRect(x: -3.4, y: -3.4, width: 6.8, height: 6.8)), with: .color(paper))
            g.fill(rr(-1.2, 1.5, 2.4, 6, 1.2), with: .color(paper))
            g.fill(circle(-0.8, -0.8, 1.2), with: .color(Color(hex: 0x9AA6B8)))
        }
    }
}
