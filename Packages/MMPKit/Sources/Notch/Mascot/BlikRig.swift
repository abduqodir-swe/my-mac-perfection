import Core
import SwiftUI

/// Блик — живой отблеск острова: пилюля тёплого света 2 : 1 с плоским верхом, над ней парящий
/// козырёк-блик и искорка на его кончике. Риг рисует его одним `Canvas` по значению `BlikPose`
/// в пространстве 40 × 40 ед. с центром тела в нуле; масштаб задаёт вызывающий.
/// Козырёк — главный инструмент эмоции: гнётся, ломается, складывается в галочку, становится
/// полосой прогресса или четырьмя полосками эквалайзера.

/// Цвет в долях 0…1 — его смешивают с белым и чёрным каждый кадр.
struct BlikRGB: Equatable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat

    init(r: CGFloat, g: CGFloat, b: CGFloat) { self.r = r; self.g = g; self.b = b }
    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }

    static let white = BlikRGB(r: 1, g: 1, b: 1)
    static let black = BlikRGB(r: 0, g: 0, b: 0)

    func mix(_ o: BlikRGB, _ t: CGFloat) -> BlikRGB {
        BlikRGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t)
    }

    /// Яркость после смешивания с белым: сон и низкий заряд правда тускнеют, вспышка светлеет.
    func bright(_ br: CGFloat) -> BlikRGB {
        br < 1 ? mix(.black, 1 - br) : br > 1 ? mix(.white, min(0.6, br - 1)) : self
    }

    var color: Color { Color(red: r, green: g, blue: b) }
}

/// Цвет края тела — настроение.
enum BlikTone {
    case amber, hover, joy, music, focus, think, urgent, note, done, charge, low, night, error

    var rgb: BlikRGB {
        switch self {
        case .amber: BlikRGB(0xFFC24B)
        case .hover: BlikRGB(0xFFD36B)
        case .joy: BlikRGB(0xFFE14D)
        case .music: BlikRGB(0xD27BFF)
        case .focus: BlikRGB(0x3FE0C0)
        case .think: BlikRGB(0x8C86FF)
        case .urgent: BlikRGB(0xFF8A3D)
        case .note: BlikRGB(0x62C6FF)
        case .done: BlikRGB(0x5EEB8F)
        case .charge: BlikRGB(0xB4F25A)
        case .low: BlikRGB(0xFF6A5C)
        case .night: BlikRGB(0x6E86FF)
        case .error: BlikRGB(0xFF4D5E)
        }
    }
}

enum BlikEye: Equatable { case open, wide, dot, focus, sly, worried, happy, closed, x, star, wink }
enum BlikMouth: Equatable { case blank, smile, grin, o, yawn, flat, sad, wavy, smirk }

/// Козырёк: одна кривая и её превращения.
struct BlikVisor {
    var x: CGFloat = 0
    var y: CGFloat = BlikPose.visorY
    var w: CGFloat = 18
    /// Изгиб: плюс — арка, минус — провис.
    var b: CGFloat = 0.8
    /// Наклон, градусы.
    var r: CGFloat = 0
    /// Эквалайзер (0…1) и уровни его четырёх полосок.
    var eq: CGFloat = 0
    var lv: [CGFloat] = [0.5, 0.5, 0.5, 0.5]
    /// Сломан пополам (0…1).
    var split: CGFloat = 0
    /// Сложен в галочку (0…1).
    var check: CGFloat = 0
    /// Полоса прогресса (0…1) и сколько заполнено.
    var pm: CGFloat = 0
    var pr: CGFloat = 1
}

/// Поза в единицах персонажа (тело 30 × 15 ед.).
struct BlikPose {
    static let visorY: CGFloat = -11.6
    static let visorWidth: CGFloat = 2.8
    static let ink = Color(hex: 0x1D1407)

    var color = BlikTone.amber.rgb
    var br: CGFloat = 1
    var glow: CGFloat = 1
    var sx: CGFloat = 1
    var sy: CGFloat = 1
    /// Наклон всего тела, градусы.
    var rot: CGFloat = 0
    /// Растяжение по скорости и его направление (радианы).
    var stretch: CGFloat = 0
    var stretchAngle: CGFloat = 0
    var lookX: CGFloat = 0
    var lookY: CGFloat = 0
    var eye: BlikEye = .open
    var lid: CGFloat = 1
    var mouth: BlikMouth = .smile
    /// Рот на молнии (микрофон выключен): 0 — обычный рот, 1 — застёгнут.
    var zip: CGFloat = 0
    var visor = BlikVisor()
    var spark = CGPoint(x: 11.4, y: -13.8)
    var sparkScale: CGFloat = 0.7
    var sparkSpin: CGFloat = 15
    var sparkFront = true
    var rays: CGFloat = 0
    /// Росчерк в движении: направление назад и длина сверх края тела.
    var streak: CGVector?
    var streakLength: CGFloat = 0
    /// Световая волна зарядки по телу (0…1), -1 — нет.
    var band: CGFloat = -1
    /// Экранный размер, pt: от него зависят градиент и детали (рот линией и лучики — от 40 pt).
    var px: CGFloat = 36
    /// Чашечки наушников на концах козырька (0…1).
    var phones: CGFloat = 0
    /// Искорка превращена в «?» (агент ждёт ответа), 0…1.
    var question: CGFloat = 0
    /// Слева от выреза: знак «?» не зеркалится.
    var mirrored = false
}

enum BlikGeometry {
    static func clamp(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { max(a, min(b, v)) }
    static func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }

    static func pill(cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat) -> Path {
        Path(roundedRect: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), cornerRadius: min(w, h) / 2)
    }

    static func star4(x: CGFloat, y: CGFloat, s: CGFloat) -> Path {
        let q = s * 0.18
        var p = Path()
        p.move(to: CGPoint(x: x, y: y - s))
        p.addQuadCurve(to: CGPoint(x: x + s, y: y), control: CGPoint(x: x + q, y: y - q))
        p.addQuadCurve(to: CGPoint(x: x, y: y + s), control: CGPoint(x: x + q, y: y + q))
        p.addQuadCurve(to: CGPoint(x: x - s, y: y), control: CGPoint(x: x - q, y: y + q))
        p.addQuadCurve(to: CGPoint(x: x, y: y - s), control: CGPoint(x: x - q, y: y - q))
        p.closeSubpath()
        return p
    }

    static func rot(_ p: CGPoint, around c: CGPoint, _ a: CGFloat) -> CGPoint {
        let s = sin(a), co = cos(a), x = p.x - c.x, y = p.y - c.y
        return CGPoint(x: c.x + x * co - y * s, y: c.y + x * s + y * co)
    }

    static func qpt(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * b.x + t * t * c.x, y: u * u * a.y + 2 * u * t * b.y + t * t * c.y)
    }

    static func qtan(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ t: CGFloat) -> CGPoint {
        let x = 2 * (1 - t) * (b.x - a.x) + 2 * t * (c.x - b.x)
        let y = 2 * (1 - t) * (b.y - a.y) + 2 * t * (c.y - b.y)
        let l = max(0.0001, sqrt(x * x + y * y))
        return CGPoint(x: x / l, y: y / l)
    }

    /// Козырёк: кривая, дорожка прогресса (если есть) и кончик — там сидит искорка.
    static func visor(_ V: BlikVisor) -> (path: Path, track: Path?, end: CGPoint) {
        let a = V.r * .pi / 180, y = V.y, w = V.w, b = V.b
        func T(_ x: CGFloat, _ yy: CGFloat) -> CGPoint {
            let q = rot(CGPoint(x: x, y: yy), around: CGPoint(x: 0, y: y), a)
            return CGPoint(x: q.x + V.x, y: q.y)
        }
        let p0 = T(-w / 2, y + b), p1 = T(0, y - b), p2 = T(w / 2, y + b)
        var d = Path()
        var track: Path?
        var end = p2
        if V.eq > 0.01 {
            let eq = min(1, V.eq)
            for i in 0..<4 {
                let tt = (CGFloat(i) + 0.5) / 4
                let c = qpt(p0, p1, p2, tt), tg = qtan(p0, p1, p2, tt), hl = (w / 8 - 0.55) * (1 - eq)
                let lv = i < V.lv.count ? V.lv[i] : 0.5
                d.move(to: CGPoint(x: c.x - tg.x * hl, y: c.y - tg.y * hl + eq * 0.9))
                d.addLine(to: CGPoint(x: c.x + tg.x * hl, y: c.y + tg.y * hl - eq * (0.4 + lv * 4.4)))
            }
            end = CGPoint(x: p2.x, y: p2.y - eq * 2.4)
        } else if V.split > 0.01 {
            let sp = min(1, V.split)
            let m = qpt(p0, p1, p2, 0.5), l1 = lerp(p0, p1, 0.5), r1 = lerp(p1, p2, 0.5)
            let ang = sp * 24 * .pi / 180, g = sp * 1.3
            let L1 = rot(l1, around: p0, ang), L2 = rot(m, around: p0, ang)
            let R0 = rot(m, around: p2, -ang), R1 = rot(r1, around: p2, -ang)
            d.move(to: CGPoint(x: p0.x - g, y: p0.y))
            d.addQuadCurve(to: CGPoint(x: L2.x - g, y: L2.y), control: CGPoint(x: L1.x - g, y: L1.y))
            d.move(to: CGPoint(x: R0.x + g, y: R0.y))
            d.addQuadCurve(to: CGPoint(x: p2.x + g, y: p2.y), control: CGPoint(x: R1.x + g, y: R1.y))
            end = CGPoint(x: p2.x + g, y: p2.y)
        } else if V.check > 0.01 {
            let ck = min(1, V.check)
            let A0 = lerp(p0, T(-5.4, y + 0.4), ck)
            let A1 = lerp(qpt(p0, p1, p2, 0.36), T(-1.8, y + 3.4), ck)
            let A2 = lerp(p2, T(5.6, y - 2.6), ck)
            d.move(to: A0); d.addLine(to: A1); d.addLine(to: A2)
            end = A2
        } else {
            let tp = 1 - V.pm * (1 - clamp(V.pr, 0.04, 1))
            if V.pm > 0.01 {
                var t = Path()
                t.move(to: p0); t.addQuadCurve(to: p2, control: p1)
                track = t
            }
            if tp < 0.999 {
                let q2 = qpt(p0, p1, p2, tp)
                d.move(to: p0); d.addQuadCurve(to: q2, control: lerp(p0, p1, tp))
                end = q2
            } else {
                d.move(to: p0); d.addQuadCurve(to: p2, control: p1)
            }
        }
        return (d, track, end)
    }

    /// Глаза: залитые капсулы-прорези и линии (дуги, крестики).
    static func eyes(_ mode: BlikEye, lid: CGFloat) -> (fill: Path, stroke: Path) {
        var fl = Path(), st = Path()
        let Y: CGFloat = -0.6
        for (i, cx) in [CGFloat(-6), 6].enumerated() {
            var m = mode
            if m == .wink { m = i == 0 ? .happy : .open }
            switch m {
            case .happy:
                st.move(to: CGPoint(x: cx - 2.1, y: Y + 1.2))
                st.addQuadCurve(to: CGPoint(x: cx + 2.1, y: Y + 1.2), control: CGPoint(x: cx, y: Y - 2.9))
            case .closed:
                st.move(to: CGPoint(x: cx - 2.1, y: Y - 0.2))
                st.addQuadCurve(to: CGPoint(x: cx + 2.1, y: Y - 0.2), control: CGPoint(x: cx, y: Y + 2.2))
            case .x:
                st.move(to: CGPoint(x: cx - 1.6, y: Y - 1.6)); st.addLine(to: CGPoint(x: cx + 1.6, y: Y + 1.6))
                st.move(to: CGPoint(x: cx + 1.6, y: Y - 1.6)); st.addLine(to: CGPoint(x: cx - 1.6, y: Y + 1.6))
            case .star:
                fl.addPath(star4(x: cx, y: Y, s: 3.1 * max(0.25, lid)))
            default:
                var w: CGFloat = 3, H: CGFloat = 5.6, oy: CGFloat = 0
                switch m {
                case .wide: w = 4.2; H = 5.2
                case .dot: w = 2.8; H = 3.2
                case .focus: w = 4.6; H = 1.9; oy = 0.6
                case .sly: w = 4.2; H = 2.2; oy = 1.1
                case .worried: w = 2.8; H = 4.6; oy = 0.5
                default: break
                }
                let h = H * lid
                if h < 1.3 {
                    st.move(to: CGPoint(x: cx - 1.8, y: Y + oy)); st.addLine(to: CGPoint(x: cx + 1.8, y: Y + oy))
                } else {
                    fl.addPath(pill(cx: cx, cy: Y + oy + (H - h) * 0.3, w: w, h: h))
                }
            }
        }
        return (fl, st)
    }

    static func mouth(_ m: BlikMouth) -> (fill: Path, stroke: Path) {
        var f = Path(), s = Path()
        switch m {
        case .smile:
            s.move(to: CGPoint(x: -2, y: 3.4)); s.addQuadCurve(to: CGPoint(x: 2, y: 3.4), control: CGPoint(x: 0, y: 5.3))
        case .grin:
            f.move(to: CGPoint(x: -2.6, y: 3.1)); f.addQuadCurve(to: CGPoint(x: 2.6, y: 3.1), control: CGPoint(x: 0, y: 7.3)); f.closeSubpath()
        case .o: f = pill(cx: 0, cy: 4.3, w: 2.2, h: 2.6)
        case .yawn: f = pill(cx: 0, cy: 4.4, w: 2.8, h: 3.6)
        case .flat:
            s.move(to: CGPoint(x: -1.6, y: 4.2)); s.addLine(to: CGPoint(x: 1.6, y: 4.2))
        case .sad:
            s.move(to: CGPoint(x: -2, y: 5.1)); s.addQuadCurve(to: CGPoint(x: 2, y: 5.1), control: CGPoint(x: 0, y: 3.1))
        case .wavy:
            s.move(to: CGPoint(x: -2.6, y: 4.3))
            s.addQuadCurve(to: CGPoint(x: 0, y: 4.3), control: CGPoint(x: -1.3, y: 3.2))
            s.addQuadCurve(to: CGPoint(x: 2.6, y: 4.3), control: CGPoint(x: 1.3, y: 5.4))
        case .smirk:
            s.move(to: CGPoint(x: -1.8, y: 4.5)); s.addQuadCurve(to: CGPoint(x: 2.5, y: 3.1), control: CGPoint(x: 0.6, y: 5.2))
        case .blank: break
        }
        return (f, s)
    }

    /// «Лучики»: по две короткие вспышки у верхних углов (не вбок — не читаются как усы).
    static func rays(bodyWidth bw: CGFloat) -> Path {
        var p = Path()
        let x = bw / 2
        for k in [CGFloat(-1), 1] {
            p.move(to: CGPoint(x: k * (x + 1.2), y: -4.4)); p.addLine(to: CGPoint(x: k * (x + 4.4), y: -6.3))
            p.move(to: CGPoint(x: k * (x - 1.2), y: -8.6)); p.addLine(to: CGPoint(x: k * (x + 0.6), y: -11.1))
        }
        return p
    }

    /// Белый ободок слева сверху (от 40 pt).
    static func rim(bodyWidth bw: CGFloat) -> Path {
        let cx = -bw / 2 + 7.5, r: CGFloat = 5.6
        var p = Path()
        p.addArc(center: CGPoint(x: cx, y: 0), radius: r, startAngle: .degrees(200), endAngle: .degrees(262), clockwise: false)
        p.addLine(to: CGPoint(x: min(cx + 3.6, -1), y: r * sin(262 * .pi / 180)))
        return p
    }
}

enum BlikPainter {
    /// Ступени градиента тела зависят от экранного размера: в крыле белое ядро сжато, край насыщен цветом настроения.
    private static func bodyStops(_ c: BlikRGB, px: CGFloat, br: CGFloat) -> [Gradient.Stop] {
        let t = BlikGeometry.clamp((px - 28) / 36, 0, 1)
        let s: [(CGFloat, CGFloat)] = [(0, 0.78 + 0.12 * t), (0.14 + 0.14 * t, 0.46 + 0.16 * t), (0.4 + 0.2 * t, 0.16 + 0.18 * t), (1, 0)]
        return s.map { Gradient.Stop(color: c.mix(.white, $0.1).bright(br).color, location: $0.0) }
    }

    static func drawSpark(_ p: BlikPose, in ctx: GraphicsContext) {
        var g = ctx
        g.opacity = p.sparkFront ? 1 : 0.6
        g.translateBy(x: p.spark.x, y: p.spark.y)
        g.rotate(by: .degrees(Double(p.sparkSpin)))
        let k = max(0, p.sparkScale * (1 - p.question))
        g.scaleBy(x: k, y: k)
        let col = p.color.mix(.white, 0.82).bright(max(p.br, 0.7)).color
        g.fill(BlikGeometry.star4(x: 0, y: 0, s: 4.4), with: .color(col))
        g.fill(Path(ellipseIn: CGRect(x: -1.3, y: -1.3, width: 2.6, height: 2.6)), with: .color(.white))
        guard p.question > 0.01 else { return }
        var q = ctx
        q.translateBy(x: p.spark.x, y: p.spark.y)
        let s = max(0, p.sparkScale * p.question)
        q.scaleBy(x: p.mirrored ? -s : s, y: s)
        q.fill(Path(ellipseIn: CGRect(x: -5.4, y: -5.4, width: 10.8, height: 10.8)), with: .color(BlikTone.urgent.rgb.color))
        q.draw(Text("?").font(.system(size: 9, weight: .heavy)).foregroundColor(Color(hex: 0x1C1C1E)), at: CGPoint(x: 0, y: 0.3))
    }

    /// Рисует Блика; `ctx` уже сдвинут в центр тела и отмасштабирован в единицы персонажа.
    static func draw(_ p: BlikPose, in ctx: GraphicsContext) {
        let c = p.color, br = p.br, hb = min(1, br)
        let sxv = p.sx, syv = p.sy
        let vc = c.mix(.white, 0.62).bright(br)
        let detail = p.px >= 40

        // 1. Ореол: овальный, не выходит за остров.
        let g = p.glow
        let hrx = (19 + 3 * g) * sqrt(max(0.1, sxv)), hry = 11.5 + 1.6 * g
        var h = ctx
        h.opacity = Double(BlikGeometry.clamp(0.42 + g * 0.42, 0, 1) * BlikGeometry.clamp(br + 0.1, 0.25, 1))
        h.scaleBy(x: 1, y: hry / hrx)
        h.fill(Path(ellipseIn: CGRect(x: -hrx, y: -hrx, width: 2 * hrx, height: 2 * hrx)),
               with: .radialGradient(Gradient(stops: [
                   .init(color: c.color.opacity(Double((p.px < 40 ? 0.62 : 0.5) * hb)), location: 0),
                   .init(color: c.color.opacity(Double(0.18 * hb)), location: 0.55),
                   .init(color: c.color.opacity(0), location: 1),
               ]), center: .zero, startRadius: 0, endRadius: hrx))

        // 2. Росчерк: только в движении, строго позади.
        if let d = p.streak {
            let dx = d.dx, dy = d.dy
            let ed = 1 / sqrt(dx * dx / (225 * sxv * sxv) + dy * dy / 56.25)
            let L = ed + p.streakLength, qx = -dy, qy = dx, hw = 6 * syv
            let tip = CGPoint(x: dx * L, y: dy * L), m = CGPoint(x: dx * L * 0.5, y: dy * L * 0.5)
            var t = Path()
            t.move(to: CGPoint(x: qx * hw, y: qy * hw))
            t.addQuadCurve(to: tip, control: CGPoint(x: m.x + qx * hw * 0.8, y: m.y + qy * hw * 0.8))
            t.addQuadCurve(to: CGPoint(x: -qx * hw, y: -qy * hw), control: CGPoint(x: m.x - qx * hw * 0.8, y: m.y - qy * hw * 0.8))
            t.closeSubpath()
            ctx.fill(t, with: .linearGradient(Gradient(stops: [
                .init(color: vc.color.opacity(0.9), location: 0),
                .init(color: vc.color.opacity(0.8), location: BlikGeometry.clamp(ed / L, 0, 1)),
                .init(color: c.color.opacity(0), location: 1),
            ]), startPoint: .zero, endPoint: tip))
        }

        if !p.sparkFront { drawSpark(p, in: ctx) }

        // 3. Риг: наклон, растяжение по скорости, сплющивание от низа (только тело и лицо).
        var rig = ctx
        rig.rotate(by: .degrees(Double(p.rot)))
        if p.stretch > 0.001 {
            rig.rotate(by: .radians(Double(p.stretchAngle)))
            rig.scaleBy(x: 1 + p.stretch, y: 1 - p.stretch * 0.5)
            rig.rotate(by: .radians(Double(-p.stretchAngle)))
        }
        var sq = rig
        sq.translateBy(x: 0, y: 7.5)
        sq.scaleBy(x: sxv, y: syv)
        sq.translateBy(x: 0, y: -7.5)

        let body = Path(roundedRect: CGRect(x: -15, y: -7.5, width: 30, height: 15), cornerRadius: 7.5)
        var bf = sq
        bf.clip(to: body)
        var gr = bf
        gr.translateBy(x: 0, y: -1.2)
        gr.scaleBy(x: 30, y: 15)
        gr.fill(Path(CGRect(x: -1, y: -1, width: 2, height: 2)),
                with: .radialGradient(Gradient(stops: bodyStops(c, px: p.px, br: br)), center: .zero, startRadius: 0, endRadius: 0.62))
        if p.band >= 0 {
            // Волна зарядки снизу вверх.
            let bp = BlikGeometry.clamp(p.band, 0, 1), by = 9 - bp * 22
            bf.fill(Path(CGRect(x: -16, y: by - 3, width: 32, height: 6)),
                    with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(0.8 * sin(Double(bp) * .pi)), .white.opacity(0)]),
                                          startPoint: CGPoint(x: 0, y: by - 3), endPoint: CGPoint(x: 0, y: by + 3)))
        }
        let sw: CGFloat = 1.5
        if detail {
            var r = sq
            r.opacity = 0.85
            r.stroke(BlikGeometry.rim(bodyWidth: 30), with: .color(.white), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }
        var face = sq
        face.translateBy(x: p.lookX, y: p.lookY)
        let e = BlikGeometry.eyes(p.eye, lid: BlikGeometry.clamp(p.lid, 0, 1.05))
        face.fill(e.fill, with: .color(BlikPose.ink))
        face.stroke(e.stroke, with: .color(BlikPose.ink), style: StrokeStyle(lineWidth: sw * 1.05, lineCap: .round, lineJoin: .round))
        if p.zip > 0.001 {
            // Молния вместо рта — и в крыле, где обычный рот линией не рисуется.
            MicZipper.draw(face, x0: -3.2, x1: 3.2, y: 4.2, bend: 0.35, line: 1.15, tooth: 0.95, tab: 1.05, z: p.zip, color: BlikPose.ink)
        } else {
            let m = BlikGeometry.mouth(p.mouth)
            face.fill(m.fill, with: .color(BlikPose.ink))
            if detail { face.stroke(m.stroke, with: .color(BlikPose.ink), style: StrokeStyle(lineWidth: sw, lineCap: .round)) }
        }
        if detail, p.rays > 0.01 {
            var r = sq
            r.opacity = Double(BlikGeometry.clamp(p.rays, 0, 1))
            r.stroke(BlikGeometry.rays(bodyWidth: 30), with: .color(vc.color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }

        // 4. Козырёк: в риге, но не сплющивается — штрих не искажается.
        let V = p.visor
        let vg = BlikGeometry.visor(V)
        let vt = BlikPose.visorWidth * (1 - 0.25 * min(1, V.eq))
        let style = StrokeStyle(lineWidth: vt, lineCap: .round, lineJoin: .round)
        if let t = vg.track {
            var tr = rig
            tr.opacity = Double(0.3 * min(1, V.pm))
            tr.stroke(t, with: .color(vc.color), style: style)
        }
        let so = BlikGeometry.clamp((V.y + 9) / 4, 0, 1) * 0.45
        if so > 0.01 {
            var sh = rig
            sh.translateBy(x: 0, y: 1)
            sh.opacity = Double(so)
            sh.stroke(vg.path, with: .color(BlikPose.ink), style: style)
        }
        rig.stroke(vg.path, with: .color(vc.color), style: style)
        if p.phones > 0.01 {
            // Чашечки на концах дужки-козырька.
            let a = V.r * .pi / 180, k = min(1, p.phones)
            for s in [CGFloat(-1), 1] {
                let e = BlikGeometry.rot(CGPoint(x: s * V.w / 2, y: V.y + V.b), around: CGPoint(x: 0, y: V.y), a)
                var cup = rig
                cup.translateBy(x: e.x + V.x, y: e.y + 2.6)
                cup.scaleBy(x: k, y: k)
                let r = Path(roundedRect: CGRect(x: -2.3, y: -3.6, width: 4.6, height: 7.2), cornerRadius: 2.3)
                cup.fill(r, with: .color(vc.color))
                cup.stroke(r, with: .color(BlikPose.ink.opacity(0.55)), lineWidth: 0.8)
                cup.fill(Path(roundedRect: CGRect(x: -0.6, y: -2, width: 1.2, height: 4), cornerRadius: 0.6), with: .color(c.color))
            }
        }

        if p.sparkFront { drawSpark(p, in: ctx) }
    }
}
