import AppKit
import Core
import SwiftUI

/// «Космо» — карманный керамический астро-бот с обсидиановым OLED-визором и парящими магнитными лапками.
/// Магнитные капсулы на лету превращаются в наушники с 5-полосным эквалайзером в визоре,
/// ловят файлы, держат эспрессо на «Не спать» и показывают чистый 2.5D-параллакс.
struct CosmoCanvas: View {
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
                CosmoPainter.draw(brain: brain, in: c)
                var w = ctx
                w.opacity = op
                NeoDraw.drawEvents(brain: brain, in: w, origin: CGPoint(x: home.x + brain.S.x.v * mx, y: home.y + brain.S.y.v))
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

enum CosmoPainter {
    static func draw(brain: NeoMascotBrain, in ctx: GraphicsContext) {
        let now = brain.now
        let mood = brain.mood
        let accent = brain.accent
        let accentCol = NeoDraw.color(accent)
        let brightCol = NeoDraw.color(NeoDraw.blend(accent, BlikRGB(0xFFFFFF), 0.5))
        let sleep = (mood == .night || mood == .away)
        let dim: Double = sleep ? 0.55 : (mood == .low ? 0.65 : 1.0)
        let hoverBob: CGFloat = brain.calm ? 0 : CGFloat(sin(now * (mood == .music ? 8.5 : 2.6))) * (sleep ? 0.35 : 0.9)

        // Задние 3D-искры («ИИ думает»).
        if mood == .think {
            NeoDraw.drawOrbitSparks(in: ctx, now: now, rx: 15.5, ry: 4.5, front: false, color: accentCol)
        }

        var c = ctx
        c.translateBy(x: 0, y: hoverBob + (sleep ? 2.5 : 0))

        // 1. Внешний светящийся ореол статуса (очень тонкий, без «кислоты»).
        let halo = Path(ellipseIn: CGRect(x: -14.5, y: -11.5, width: 29, height: 23))
        c.fill(
            halo,
            with: .radialGradient(
                Gradient(colors: [accentCol.opacity(0.24 * dim), .clear]),
                center: .zero,
                startRadius: 4,
                endRadius: 15
            )
        )

        // 2. Светящаяся мини-антенна на макушке с инерцией.
        let antSway = -brain.S.tilt.v * 0.14 + (brain.calm ? 0 : CGFloat(sin(now * 3.1)) * 0.6)
        var stem = Path()
        stem.move(to: CGPoint(x: 0, y: -8.6))
        stem.addQuadCurve(to: CGPoint(x: antSway, y: -12.4), control: CGPoint(x: antSway * 0.5, y: -10.6))
        c.stroke(stem, with: .color(Color(hex: 0xB8C2D6).opacity(0.85 * dim)), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
        let tip = Path(ellipseIn: CGRect(x: antSway - 1.65, y: -14.0, width: 3.3, height: 3.3))
        c.fill(tip, with: .color(accentCol.opacity(0.98 * dim)))
        c.fill(Path(ellipseIn: CGRect(x: antSway - 0.7, y: -13.1, width: 1.2, height: 1.2)), with: .color(.white.opacity(0.9 * dim)))

        // 3. Жемчужно-керамический шлем (2.5D объём + верхний блик).
        let headRect = CGRect(x: -11.5, y: -8.8, width: 23.0, height: 17.6)
        let headPath = Path(roundedRect: headRect, cornerRadius: 8.6)
        c.fill(
            headPath,
            with: .linearGradient(
                Gradient(colors: [Color(hex: 0xF5F7FA), Color(hex: 0xDCE1EC), Color(hex: 0x8F9BB2)]),
                startPoint: CGPoint(x: 0, y: -8.8),
                endPoint: CGPoint(x: 0, y: 8.8)
            )
        )
        // Верхний рефлекс керамики.
        let spec = Path(ellipseIn: CGRect(x: -7.2, y: -7.8, width: 14.4, height: 3.6))
        c.fill(spec, with: .color(.white.opacity(0.65 * dim)))
        c.stroke(headPath, with: .color(.white.opacity(0.22 * dim)), lineWidth: 0.65)

        // 4. Глубокий обсидиановый OLED-визор со сферическим 2.5D-параллаксом.
        let vx = brain.S.lookX.v * 1.9
        let vy = brain.S.lookY.v * 1.1
        let visorRect = CGRect(x: -8.6 + vx, y: -5.4 + vy, width: 17.2, height: 11.2)
        let visorPath = Path(roundedRect: visorRect, cornerRadius: 5.4)
        c.fill(visorPath, with: .color(Color(hex: 0x07090F)))
        c.stroke(visorPath, with: .color(accentCol.opacity(0.28 * dim)), lineWidth: 0.65)

        // Содержимое OLED-визора (клип по визору).
        c.drawLayer { v in
            v.clip(to: visorPath)

            // Мягкое отражение стекла в верхней дуге визора.
            v.fill(
                Path(ellipseIn: CGRect(x: visorRect.minX + 1.5, y: visorRect.minY - 1.2, width: visorRect.width - 3, height: 4.2)),
                with: .color(.white.opacity(0.11))
            )

            let cx = visorRect.midX
            let cy = visorRect.midY + 0.3
            let openK = min(max(brain.S.open.v, 0.04), 1.0)
            let zipV = max(brain.zip.value, mood == .micOff ? 1 : 0)

            if zipV > 0.4 {
                // Выключенный микрофон: чёткая коралловая полоса «×» в визоре.
                var bar = Path()
                bar.move(to: CGPoint(x: cx - 4.8, y: cy))
                bar.addLine(to: CGPoint(x: cx + 4.8, y: cy))
                v.stroke(bar, with: .color(Color(hex: 0xFF5A4F)), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                var x1 = Path()
                x1.move(to: CGPoint(x: cx - 2.0, y: cy - 2.6))
                x1.addLine(to: CGPoint(x: cx + 2.0, y: cy + 2.6))
                v.stroke(x1, with: .color(Color(hex: 0xFFA8A8)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            } else if mood == .music {
                // 5-полосный живой OLED-эквалайзер!
                let lv = brain.activeLevels
                for i in 0..<5 {
                    let level = lv[i % lv.count]
                    let h = max(1.8, 7.6 * level)
                    let bx = cx + CGFloat(i - 2) * 2.75
                    let rect = CGRect(x: bx - 0.85, y: cy - h / 2, width: 1.7, height: h)
                    v.fill(Path(roundedRect: rect, cornerRadius: 0.85), with: .color(i == 2 ? brightCol : accentCol))
                }
            } else if mood == .think {
                // Плавный сканирующий OLED-луч.
                let scanX = cx + CGFloat(sin(now * 4.2)) * 4.8
                let beam = Path(roundedRect: CGRect(x: scanX - 2.6, y: cy - 1.3, width: 5.2, height: 2.6), cornerRadius: 1.3)
                v.fill(beam, with: .color(brightCol))
            } else {
                // Выразительные OLED-глаза.
                let happy = (mood == .hover || mood == .agentDone || mood == .downloadDone || mood == .full || mood == .charge || mood == .nod || mood == .pods)
                let star = (mood == .timeUp)
                for sx: CGFloat in [-1, 1] {
                    let ex = cx + sx * 3.55
                    if sleep {
                        var dash = Path()
                        dash.move(to: CGPoint(x: ex - 1.7, y: cy + 0.6))
                        dash.addLine(to: CGPoint(x: ex + 1.7, y: cy + 0.6))
                        v.stroke(dash, with: .color(accentCol.opacity(0.68)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    } else if star {
                        let st = NeoDraw.starPath(center: CGPoint(x: ex, y: cy), outer: 2.6, inner: 1.0, rot: CGFloat(now * 3.5))
                        v.fill(st, with: .color(brightCol))
                    } else if happy {
                        var arc = Path()
                        arc.move(to: CGPoint(x: ex - 2.0, y: cy + 0.9))
                        arc.addQuadCurve(to: CGPoint(x: ex + 2.0, y: cy + 0.9), control: CGPoint(x: ex, y: cy - 2.2))
                        v.stroke(arc, with: .color(brightCol), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                    } else if brain.isBlinking || openK < 0.16 {
                        var blink = Path()
                        blink.move(to: CGPoint(x: ex - 1.9, y: cy))
                        blink.addLine(to: CGPoint(x: ex + 1.9, y: cy))
                        v.stroke(blink, with: .color(brightCol), style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
                    } else {
                        let eh = max(1.6, 5.2 * openK)
                        let eyeRect = CGRect(x: ex - 1.55, y: cy - eh / 2, width: 3.1, height: eh)
                        v.fill(Path(roundedRect: eyeRect, cornerRadius: 1.55), with: .color(accentCol))
                        v.fill(
                            Path(ellipseIn: CGRect(x: ex - 0.75, y: cy - eh * 0.36, width: 1.2, height: 1.2)),
                            with: .color(.white.opacity(0.9))
                        )
                    }
                }
            }
        }

        // 5. Парящие магнитные лапки-капсулы (на музыке пристыковываются как наушники!).
        let docked = (mood == .music || mood == .pods)
        let podLag = brain.calm ? 0 : CGFloat(sin(now * 3.4 + 0.9)) * 1.1
        for sx: CGFloat in [-1, 1] {
            let px: CGFloat = docked ? sx * 12.0 : sx * (14.4 + (mood == .drag ? 1.8 : 0))
            let py: CGFloat = docked ? 0.2 : (1.5 + (sx < 0 ? podLag : -podLag) - (mood == .timeUp ? 4.2 : 0))
            let pw: CGFloat = docked ? 3.2 : 3.0
            let ph: CGFloat = docked ? 7.4 : 5.4
            let pod = Path(roundedRect: CGRect(x: px - pw / 2, y: py - ph / 2, width: pw, height: ph), cornerRadius: pw / 2)
            c.fill(
                pod,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xF2F5FA), Color(hex: 0x9CA7BE)]),
                    startPoint: CGPoint(x: px, y: py - ph / 2),
                    endPoint: CGPoint(x: px, y: py + ph / 2)
                )
            )
            // Светящаяся полоска-индикатор на капсуле.
            let led = Path(roundedRect: CGRect(x: px - 0.65, y: py - ph * 0.26, width: 1.3, height: ph * 0.52), cornerRadius: 0.65)
            c.fill(led, with: .color(accentCol.opacity(0.95 * dim)))
        }

        // Дужка наушников при музыке / AirPods.
        if docked {
            var band = Path()
            band.addArc(center: CGPoint(x: 0, y: 0.5), radius: 12.2, startAngle: .degrees(196), endAngle: .degrees(344), clockwise: false)
            c.stroke(band, with: .color(accentCol.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }

        // Прогресс таймера, загрузки, громкости и заряда тонкой полосой снизу шлема.
        if mood == .timer || mood == .download || mood == .volume || mood.isBattery {
            let frac = max(0.04, min(brain.S.level.v, 1.0))
            let w: CGFloat = 14
            var track = Path()
            track.move(to: CGPoint(x: -w / 2, y: 11.4)); track.addLine(to: CGPoint(x: w / 2, y: 11.4))
            c.stroke(track, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            var fill = Path()
            fill.move(to: CGPoint(x: -w / 2, y: 11.4)); fill.addLine(to: CGPoint(x: -w / 2 + w * frac, y: 11.4))
            c.stroke(fill, with: .color(accentCol), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        }

        // 6. Передние орбитальные искры, кофе, пойманный файл, сон.
        if mood == .think {
            NeoDraw.drawOrbitSparks(in: ctx, now: now, rx: 15.5, ry: 4.5, front: true, color: brightCol)
        }
        if mood == .awake {
            NeoDraw.drawCoffee(in: ctx, at: CGPoint(x: 12.0, y: 6.2), now: now, tint: accentCol)
        }
        if let age = brain.fileCatchAge {
            let u = min(age / 0.75, 1)
            let ease = 1 - pow(1 - u, 3)
            let alpha = age > 1.7 ? max(0, 1 - (age - 1.7) / 0.5) : 1
            let fxF = CGFloat(15 * (1 - ease) + 0 * ease)
            let fyF = CGFloat(-7 * (1 - ease) + 6.5 * ease)
            NeoDraw.drawFile(in: ctx, at: CGPoint(x: fxF, y: fyF), scale: 0.78, alpha: alpha)
        }
        if sleep && !brain.calm {
            NeoDraw.drawZees(in: ctx, origin: CGPoint(x: 10, y: -7), now: now, color: accentCol, mirror: brain.mirrored)
        }
    }
}
