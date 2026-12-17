import AppKit
import Core
import SwiftUI

/// «Огонёк» — тёплый многослойный дух-пламя.
/// Три живых танцующих язычка короны с изгибом от движения, глубокие выразительные глазки внизу,
/// голубое пламя фокуса на таймере, наушники на музыке, эспрессо на «Не спать» и тлеющий уголёк ночью.
struct OgonCanvas: View {
    let brain: NeoMascotBrain
    let size: CGSize
    let home: CGPoint
    var paused = false
    /// Остров не на активном экране — кадр стоит, пока его не оживят.
    var frozen = false

    var body: some View {
        TimelineView(.animation(minimumInterval: brain.interval, paused: frozen || (paused && (brain.interval >= 0.25 || brain.vanished)))) { tl in
            Canvas { ctx, _ in
                brain.step(to: tl.date)
                let op = Double(min(max(brain.S.opacity.v, 0), 1))
                guard op > 0.01 else { return }
                var c = ctx
                c.opacity = op
                let mx: CGFloat = brain.mirrored ? -1 : 1
                c.translateBy(x: home.x + brain.S.x.v * mx, y: home.y + brain.S.y.v)
                if brain.mirrored { c.scaleBy(x: -1, y: 1) }
                c.rotate(by: .degrees(Double(brain.S.tilt.v)))
                let sc = max(0.2, brain.S.scale.v)
                c.scaleBy(x: sc * brain.S.sx.v, y: sc * brain.S.sy.v)
                OgonPainter.draw(brain: brain, in: c)
                var w = ctx
                w.opacity = op
                NeoDraw.drawEvents(brain: brain, in: w, origin: CGPoint(x: home.x + brain.S.x.v * mx, y: home.y + brain.S.y.v))
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

enum OgonPainter {
    private struct Palette3 {
        let outer: Color
        let mid: Color
        let core: Color
    }

    private static func colors(for mood: BulkMood) -> Palette3 {
        switch mood {
        case .timer, .breakTime:
            return Palette3(outer: Color(hex: 0x0EA5E9), mid: Color(hex: 0x38BDF8), core: Color(hex: 0xE0F2FE))
        case .think:
            return Palette3(outer: Color(hex: 0x6366F1), mid: Color(hex: 0xA78BFA), core: Color(hex: 0xF5F3FF))
        case .music, .pods:
            return Palette3(outer: Color(hex: 0xF43F5E), mid: Color(hex: 0xFB923C), core: Color(hex: 0xFFF7ED))
        case .charge, .full, .agentDone, .downloadDone:
            return Palette3(outer: Color(hex: 0x10B981), mid: Color(hex: 0xFCD34D), core: Color(hex: 0xFFFBEB))
        case .night, .away:
            return Palette3(outer: Color(hex: 0x7C2D12), mid: Color(hex: 0xC2410C), core: Color(hex: 0xFDBA74))
        case .low, .low20, .error:
            return Palette3(outer: Color(hex: 0xB91C1C), mid: Color(hex: 0xF97316), core: Color(hex: 0xFED7AA))
        default:
            return Palette3(outer: Color(hex: 0xFF5E3A), mid: Color(hex: 0xFF9E3B), core: Color(hex: 0xFFF8DF))
        }
    }

    /// Плавный силуэт пламени с тремя живыми язычками короны.
    private static func flamePath(width w: CGFloat, height h: CGFloat, sway: CGFloat, beat: CGFloat, coal: Bool) -> Path {
        let topY = -h * (coal ? 0.36 : 0.62) - beat * 2.2
        let botY = h * 0.44
        var p = Path()
        p.move(to: CGPoint(x: 0, y: botY))
        // Правый округлый бок.
        p.addCurve(
            to: CGPoint(x: w * 0.54, y: 0),
            control1: CGPoint(x: w * 0.42, y: botY),
            control2: CGPoint(x: w * 0.62, y: botY * 0.45)
        )
        if coal {
            // Ночью — мягкий округлый тлеющий уголёк.
            p.addCurve(
                to: CGPoint(x: 0, y: topY),
                control1: CGPoint(x: w * 0.46, y: topY),
                control2: CGPoint(x: w * 0.24, y: topY)
            )
            p.addCurve(
                to: CGPoint(x: -w * 0.54, y: 0),
                control1: CGPoint(x: -w * 0.24, y: topY),
                control2: CGPoint(x: -w * 0.46, y: topY)
            )
        } else {
            // Правый язычок.
            p.addCurve(
                to: CGPoint(x: w * 0.34 + sway * 0.6, y: topY * 0.62),
                control1: CGPoint(x: w * 0.52, y: -h * 0.22),
                control2: CGPoint(x: w * 0.44 + sway * 0.4, y: topY * 0.42)
            )
            p.addQuadCurve(
                to: CGPoint(x: w * 0.16 + sway * 0.4, y: topY * 0.46),
                control: CGPoint(x: w * 0.24 + sway * 0.5, y: topY * 0.52)
            )
            // Главный центральный язычок.
            p.addCurve(
                to: CGPoint(x: sway, y: topY),
                control1: CGPoint(x: w * 0.15 + sway * 0.7, y: topY * 0.72),
                control2: CGPoint(x: w * 0.06 + sway, y: topY * 0.94)
            )
            p.addCurve(
                to: CGPoint(x: -w * 0.18 + sway * 0.4, y: topY * 0.48),
                control1: CGPoint(x: -w * 0.08 + sway, y: topY * 0.92),
                control2: CGPoint(x: -w * 0.16 + sway * 0.6, y: topY * 0.72)
            )
            // Левый язычок.
            p.addQuadCurve(
                to: CGPoint(x: -w * 0.38 + sway * 0.5, y: topY * 0.65),
                control: CGPoint(x: -w * 0.26 + sway * 0.5, y: topY * 0.54)
            )
            p.addCurve(
                to: CGPoint(x: -w * 0.54, y: 0),
                control1: CGPoint(x: -w * 0.46 + sway * 0.3, y: topY * 0.42),
                control2: CGPoint(x: -w * 0.52, y: -h * 0.22)
            )
        }
        // Левый округлый бок к основанию.
        p.addCurve(
            to: CGPoint(x: 0, y: botY),
            control1: CGPoint(x: -w * 0.62, y: botY * 0.45),
            control2: CGPoint(x: -w * 0.42, y: botY)
        )
        p.closeSubpath()
        return p
    }

    static func draw(brain: NeoMascotBrain, in ctx: GraphicsContext) {
        let now = brain.now
        let mood = brain.mood
        let pal = colors(for: mood)
        let coal = (mood == .night || mood == .away)
        let dim: Double = coal ? 0.62 : (mood == .low ? 0.65 : 1.0)
        let beat: CGFloat = (mood == .music || mood == .pods)
            ? (brain.activeLevels[0] + brain.activeLevels[1]) * 0.5
            : (mood == .timeUp ? CGFloat(abs(sin(now * 10))) : 0)
        let sway: CGFloat = brain.calm ? 0 : CGFloat(sin(now * (mood == .music ? 8.5 : 3.4))) * (coal ? 0.5 : 2.1) - brain.S.tilt.v * 0.12

        // Задние орбитальные огоньки («ИИ думает»).
        if mood == .think {
            NeoDraw.drawOrbitSparks(in: ctx, now: now, rx: 14.5, ry: 4.5, front: false, color: Color(hex: 0xC4B5FD))
        }

        // 1. Мягкая внешняя аура пламени.
        let auraR: CGFloat = coal ? 12.5 : 15.5 + beat * 2.5
        let aura = Path(ellipseIn: CGRect(x: -auraR, y: -auraR + 1, width: auraR * 2, height: auraR * 2))
        ctx.fill(
            aura,
            with: .radialGradient(
                Gradient(colors: [pal.outer.opacity(0.42 * dim), pal.outer.opacity(0.12 * dim), .clear]),
                center: CGPoint(x: 0, y: 1),
                startRadius: 2,
                endRadius: auraR
            )
        )

        // Кольцо прогресса таймера, загрузки, громкости и заряда вокруг огонька.
        if mood == .timer || mood == .download || mood == .volume || mood.isBattery {
            let rr: CGFloat = 13.4
            ctx.stroke(Path(ellipseIn: CGRect(x: -rr, y: -rr + 1, width: rr * 2, height: rr * 2)),
                       with: .color(.white.opacity(0.12)), lineWidth: 1.4)
            let frac = max(0.03, min(brain.S.level.v, 1.0))
            var arc = Path()
            arc.addArc(center: CGPoint(x: 0, y: 1), radius: rr, startAngle: .degrees(-90), endAngle: .degrees(-90 + Double(frac) * 360), clockwise: false)
            ctx.stroke(arc, with: .color(pal.mid.opacity(0.95)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }

        // 2. Три вложенных слоя пламени (внешний, золотой, кремовое сердце).
        let yDrop: CGFloat = coal ? 3.5 : 0
        var bodyCtx = ctx
        bodyCtx.translateBy(x: 0, y: yDrop)

        let outer = flamePath(width: 21, height: 22, sway: sway, beat: beat, coal: coal)
        bodyCtx.fill(
            outer,
            with: .linearGradient(
                Gradient(colors: [pal.mid.opacity(dim), pal.outer.opacity(dim)]),
                startPoint: CGPoint(x: 0, y: -12),
                endPoint: CGPoint(x: 0, y: 10)
            )
        )

        let mid = flamePath(width: 15.6, height: 16.5, sway: sway * 0.72, beat: beat * 0.75, coal: coal)
        var midCtx = bodyCtx
        midCtx.translateBy(x: 0, y: 1.8)
        midCtx.fill(
            mid,
            with: .linearGradient(
                Gradient(colors: [pal.core.opacity(0.95 * dim), pal.mid.opacity(0.95 * dim)]),
                startPoint: CGPoint(x: 0, y: -8),
                endPoint: CGPoint(x: 0, y: 7)
            )
        )

        let heart = Path(ellipseIn: CGRect(x: -5.4, y: -1.4, width: 10.8, height: 9.2))
        bodyCtx.fill(
            heart,
            with: .radialGradient(
                Gradient(colors: [pal.core.opacity(0.92 * dim), pal.core.opacity(0)]),
                center: CGPoint(x: 0, y: 3.0),
                startRadius: 0.5,
                endRadius: 5.8
            )
        )

        // 3. Милое выразительное лицо (низкая посадка глаз — максимум обаяния!).
        let fx = brain.S.lookX.v * 2.2
        let fy = brain.S.lookY.v * 1.4 + 2.8
        let openK = min(max(brain.S.open.v, 0.02), 1.0)
        let ink = Color(hex: 0x1F110B)

        let happyEyes = (mood == .hover || mood == .agentDone || mood == .downloadDone || mood == .full || mood == .charge || mood == .nod)
        let starEyes = (mood == .timeUp)

        for sx: CGFloat in [-1, 1] {
            let ex = fx + sx * 3.8
            let ey = fy
            if coal {
                // Спящие тёплые дуги вниз.
                var lid = Path()
                lid.move(to: CGPoint(x: ex - 1.9, y: ey))
                lid.addQuadCurve(to: CGPoint(x: ex + 1.9, y: ey), control: CGPoint(x: ex, y: ey + 1.8))
                bodyCtx.stroke(lid, with: .color(ink.opacity(0.85)), style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
            } else if starEyes {
                let st = NeoDraw.starPath(center: CGPoint(x: ex, y: ey), outer: 2.8, inner: 1.1, rot: CGFloat(now * 3))
                bodyCtx.fill(st, with: .color(ink))
            } else if happyEyes {
                var arc = Path()
                arc.move(to: CGPoint(x: ex - 2.0, y: ey + 0.8))
                arc.addQuadCurve(to: CGPoint(x: ex + 2.0, y: ey + 0.8), control: CGPoint(x: ex, y: ey - 2.2))
                bodyCtx.stroke(arc, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            } else if brain.isBlinking || openK < 0.15 {
                var line = Path()
                line.move(to: CGPoint(x: ex - 1.9, y: ey))
                line.addLine(to: CGPoint(x: ex + 1.9, y: ey))
                bodyCtx.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            } else {
                let eh = max(1.4, 4.4 * openK)
                let eyeRect = CGRect(x: ex - 1.85, y: ey - eh / 2, width: 3.7, height: eh)
                bodyCtx.fill(Path(roundedRect: eyeRect, cornerRadius: 1.85), with: .color(ink))
                // Крупный верхний блик.
                bodyCtx.fill(
                    Path(ellipseIn: CGRect(x: ex - 1.05, y: ey - eh * 0.34, width: 1.45, height: 1.45)),
                    with: .color(.white.opacity(0.95))
                )
            }
        }

        // Рот или застёгнутая молния (микрофон выключен).
        let zipV = max(brain.zip.value, mood == .micOff ? 1 : 0)
        if zipV > 0.05 {
            let hw = 3.2 * zipV
            var band = Path()
            band.move(to: CGPoint(x: fx - hw, y: fy + 3.6))
            band.addLine(to: CGPoint(x: fx + hw, y: fy + 3.6))
            bodyCtx.stroke(band, with: .color(Color(hex: 0x2B1914)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            var xMark = Path()
            xMark.move(to: CGPoint(x: fx - 1.6 * zipV, y: fy + 2.2))
            xMark.addLine(to: CGPoint(x: fx + 1.6 * zipV, y: fy + 5.0))
            xMark.move(to: CGPoint(x: fx + 1.6 * zipV, y: fy + 2.2))
            xMark.addLine(to: CGPoint(x: fx - 1.6 * zipV, y: fy + 5.0))
            bodyCtx.stroke(xMark, with: .color(Color(hex: 0xFF6B6B)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        } else if !coal {
            var sm = Path()
            sm.move(to: CGPoint(x: fx - 2.0, y: fy + 3.3))
            sm.addQuadCurve(to: CGPoint(x: fx + 2.0, y: fy + 3.3), control: CGPoint(x: fx, y: fy + (mood == .error ? 2.2 : 5.0)))
            bodyCtx.stroke(sm, with: .color(ink.opacity(0.85)), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
        }

        // 4. Парящие лапки-искорки по бокам.
        if !coal {
            let bob = CGFloat(sin(now * 4.0)) * 1.1
            for sx: CGFloat in [-1, 1] {
                let px = sx * (12.2 + (mood == .drag ? 2.2 : 0))
                let py = 2.0 + (sx < 0 ? bob : -bob) - (mood == .timeUp ? 4.5 : 0)
                let spark = Path(ellipseIn: CGRect(x: px - 1.7, y: py - 1.7, width: 3.4, height: 3.4))
                bodyCtx.fill(spark, with: .color(pal.core.opacity(0.95)))
            }
        }

        // 5. Студийные наушники («Музыка» и «AirPods»).
        if mood == .music || mood == .pods {
            var band = Path()
            band.addArc(center: CGPoint(x: 0, y: 1), radius: 11.4, startAngle: .degrees(198), endAngle: .degrees(342), clockwise: false)
            bodyCtx.stroke(band, with: .color(Color(hex: 0x262936)), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
            for sx: CGFloat in [-1, 1] {
                let cup = Path(roundedRect: CGRect(x: sx * 10.6 - 2.0, y: -2.0, width: 4.0, height: 6.8), cornerRadius: 2.0)
                bodyCtx.fill(cup, with: .color(Color(hex: 0xFF6FA3)))
                bodyCtx.stroke(cup, with: .color(.white.opacity(0.28)), lineWidth: 0.6)
            }
        }

        // 6. Передние орбитальные огоньки («ИИ думает»), кофе («Не спать»), файл, «z».
        if mood == .think {
            NeoDraw.drawOrbitSparks(in: ctx, now: now, rx: 14.5, ry: 4.5, front: true, color: Color(hex: 0xDDD6FE))
        }
        if mood == .awake {
            NeoDraw.drawCoffee(in: ctx, at: CGPoint(x: 0, y: -11.5), now: now, tint: Color(hex: 0xFFE8A3))
        }
        if let age = brain.fileCatchAge {
            let u = min(age / 0.75, 1)
            let ease = 1 - pow(1 - u, 3)
            let alpha = age > 1.7 ? max(0, 1 - (age - 1.7) / 0.5) : 1
            let fxF = CGFloat(14 * (1 - ease) + 0 * ease)
            let fyF = CGFloat(-8 * (1 - ease) + 5.5 * ease)
            NeoDraw.drawFile(in: ctx, at: CGPoint(x: fxF, y: fyF), scale: 0.78, alpha: alpha)
        }
        if coal && !brain.calm {
            NeoDraw.drawZees(in: ctx, origin: CGPoint(x: 8.5, y: -5.5), now: now, color: Color(hex: 0xFDBA74), mirror: brain.mirrored)
        }
    }
}
