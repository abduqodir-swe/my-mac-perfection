import AppKit
import Core
import SwiftUI

/// «Линза» — живой 6-лепестковый механический оптический затвор камеры.
/// Без тела и мультяшности: анодированный ободок, стеклянный рефлекс, 6 подвижных лепестков,
/// радиальный спектр на музыке, шкала таймера, скобки фокусировки `[ ]` на файле и плотная шторка на выключенном микрофоне.
struct LinzaCanvas: View {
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
                LinzaPainter.draw(brain: brain, in: c)
                var w = ctx
                w.opacity = op
                NeoDraw.drawEvents(brain: brain, in: w, origin: CGPoint(x: home.x + brain.S.x.v * mx, y: home.y + brain.S.y.v))
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

enum LinzaPainter {
    static func draw(brain: NeoMascotBrain, in ctx: GraphicsContext) {
        let now = brain.now
        let mood = brain.mood
        let accent = brain.accent
        let accentCol = NeoDraw.color(accent)
        let brightCol = NeoDraw.color(NeoDraw.blend(accent, BlikRGB(0xFFFFFF), 0.55))
        let dim: Double = (mood == .night || mood == .away) ? 0.52 : (mood == .low ? 0.58 : (mood == .low20 ? 0.72 : 1.0))
        let openK = min(max(brain.S.open.v, 0.0), 1.0)
        let R: CGFloat = 10.6

        // 0. В режиме `.under` — мягкая чёрная подложка, чтобы корпус затвора выглядел единым с островом.
        if brain.place == .under {
            let pod = Path(ellipseIn: CGRect(x: -(R + 2.8), y: -(R + 2.8), width: (R + 2.8) * 2, height: (R + 2.8) * 2))
            ctx.fill(pod, with: .color(.black))
        }

        // 1. Внешние кольца-индикаторы по состоянию.
        if mood == .music || mood == .pods {
            let bars = 16
            let lv = brain.activeLevels
            for i in 0..<bars {
                let a = CGFloat(Double(i) / Double(bars)) * .pi * 2 + CGFloat(now * 0.35)
                let band = lv[i % lv.count]
                let wave = CGFloat(abs(sin(now * 7.5 + Double(i) * 1.1)))
                let h = 1.3 + (band * 0.65 + wave * 0.35) * (brain.calm ? 1.8 : 3.6)
                var p = Path()
                p.move(to: CGPoint(x: cos(a) * (R + 1.3), y: sin(a) * (R + 1.3)))
                p.addLine(to: CGPoint(x: cos(a) * (R + 1.3 + h), y: sin(a) * (R + 1.3 + h)))
                ctx.stroke(p, with: .color(accentCol.opacity(0.85)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
            }
        } else if mood == .timer || mood == .download || mood == .volume || mood.isBattery {
            let ringR = R + 2.1
            let track = Path(ellipseIn: CGRect(x: -ringR, y: -ringR, width: ringR * 2, height: ringR * 2))
            ctx.stroke(track, with: .color(.white.opacity(0.14)), lineWidth: 1.5)
            let frac = max(0.03, min(brain.S.level.v, 1.0))
            var arc = Path()
            arc.addArc(center: .zero, radius: ringR, startAngle: .degrees(-90), endAngle: .degrees(-90 + Double(frac) * 360), clockwise: false)
            ctx.stroke(arc, with: .color(accentCol.opacity(0.95)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        } else if mood == .timeUp || mood == .agentDone || mood == .full || mood == .downloadDone {
            let rp = (now * 1.4).truncatingRemainder(dividingBy: 1)
            let ringR = R + 1.4 + CGFloat(rp) * 6.5
            let ring = Path(ellipseIn: CGRect(x: -ringR, y: -ringR, width: ringR * 2, height: ringR * 2))
            ctx.stroke(ring, with: .color(accentCol.opacity((1 - rp) * 0.75)), lineWidth: 1.3)
        } else if mood == .drag || mood == .shelf || brain.fileCatchAge != nil {
            // Оптические скобки фокусировки [ ].
            let br = R + 2.6
            let arm: CGFloat = 3.6
            var corners = Path()
            for sx: CGFloat in [-1, 1] {
                for sy: CGFloat in [-1, 1] {
                    corners.move(to: CGPoint(x: sx * (br - arm), y: sy * br))
                    corners.addLine(to: CGPoint(x: sx * br, y: sy * br))
                    corners.addLine(to: CGPoint(x: sx * br, y: sy * (br - arm)))
                }
            }
            ctx.stroke(corners, with: .color(accentCol.opacity(0.9)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
        } else if mood == .wait || mood == .meet {
            let pulse = 0.45 + 0.55 * abs(sin(now * 3.1))
            let ringR = R + 2.0
            let ring = Path(ellipseIn: CGRect(x: -ringR, y: -ringR, width: ringR * 2, height: ringR * 2))
            ctx.stroke(ring, with: .color(accentCol.opacity(0.75 * pulse)), lineWidth: 1.4)
        }

        // 2. Анодированный титановый корпус затвора.
        let bezelRect = CGRect(x: -R, y: -R, width: R * 2, height: R * 2)
        let bezelPath = Path(ellipseIn: bezelRect)
        ctx.fill(
            bezelPath,
            with: .linearGradient(
                Gradient(colors: [Color(hex: 0x4A556B), Color(hex: 0x1D2332), Color(hex: 0x0A0D14)]),
                startPoint: CGPoint(x: -R, y: -R),
                endPoint: CGPoint(x: R, y: R)
            )
        )
        ctx.stroke(
            Path(ellipseIn: bezelRect.insetBy(dx: 0.5, dy: 0.5)),
            with: .color(accentCol.opacity((brain.zip.on || mood == .micOff) ? 0.6 : 0.36 * dim)),
            lineWidth: 0.9
        )

        // 3. Внутренняя оптическая камера (клип по кругу).
        let innerR = R - 1.55
        let innerPath = Path(ellipseIn: CGRect(x: -innerR, y: -innerR, width: innerR * 2, height: innerR * 2))
        ctx.drawLayer { layer in
            layer.clip(to: innerPath)

            let gx = brain.S.lookX.v * 3.0
            let gy = brain.S.lookY.v * 2.5

            // Глубина стеклянной камеры.
            layer.fill(
                innerPath,
                with: .radialGradient(
                    Gradient(colors: [accentCol.opacity(0.42 * dim), Color(hex: 0x0B101D), Color(hex: 0x03050A)]),
                    center: CGPoint(x: gx, y: gy),
                    startRadius: 0.5,
                    endRadius: innerR
                )
            )

            // Светящаяся радужка зрачка со сферическим 2.5D-параллаксом.
            let irisR = innerR * (0.42 + openK * 0.28)
            let irisPath = Path(ellipseIn: CGRect(x: gx - irisR, y: gy - irisR, width: irisR * 2, height: irisR * 2))
            layer.fill(
                irisPath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(hex: 0x04060B), location: 0.0),
                        .init(color: Color(hex: 0x060910), location: 0.50),
                        .init(color: accentCol.opacity(0.92 * dim), location: 0.76),
                        .init(color: brightCol.opacity(0.95 * dim), location: 0.91),
                        .init(color: accentCol.opacity(0.15 * dim), location: 1.0)
                    ]),
                    center: CGPoint(x: gx, y: gy),
                    startRadius: irisR * 0.2,
                    endRadius: irisR
                )
            )

            // Сканирующий луч внутри линзы («ИИ думает»).
            if mood == .think {
                let sa = now * 3.4
                var beam = Path()
                beam.move(to: CGPoint(x: gx, y: gy))
                beam.addArc(center: CGPoint(x: gx, y: gy), radius: innerR, startAngle: .radians(sa), endAngle: .radians(sa + 0.8), clockwise: false)
                beam.closeSubpath()
                layer.fill(beam, with: .color(accentCol.opacity(0.36)))
            }

            // Втягивающиеся кольца энергии («Зарядка»).
            if mood == .charge {
                let cp = (now * 1.4).truncatingRemainder(dividingBy: 1)
                let cr = innerR * CGFloat(1 - cp) + 1.2 * CGFloat(cp)
                let ring = Path(ellipseIn: CGRect(x: gx - cr, y: gy - cr, width: cr * 2, height: cr * 2))
                layer.stroke(ring, with: .color(accentCol.opacity((1 - cp) * 0.88)), lineWidth: 1.2)
            }

            // Двойной оптический блик Leica.
            if openK > 0.12 {
                var glint = layer
                glint.translateBy(x: gx - irisR * 0.36, y: gy - irisR * 0.36)
                glint.rotate(by: .degrees(-45))
                glint.fill(
                    Path(ellipseIn: CGRect(x: -1.65, y: -1.0, width: 3.3, height: 2.0)),
                    with: .color(.white.opacity(0.88 * dim * Double(openK)))
                )
                layer.fill(
                    Path(ellipseIn: CGRect(x: gx + irisR * 0.32 - 0.7, y: gy + irisR * 0.34 - 0.7, width: 1.4, height: 1.4)),
                    with: .color(Color(hex: 0x8CD2FF).opacity(0.38 * dim * Double(openK)))
                )
            }

            // 4. Шесть настоящих механических лепестков диафрагмы!
            let blades = 6
            let holeR = innerR * (0.02 + openK * 0.96)
            let rot: Double = (mood == .think ? now * 1.05 : (mood == .music ? sin(now * 4.2) * 0.22 : 0)) + Double(1 - openK) * 0.55
            for i in 0..<blades {
                let a = rot + Double(i) * (.pi * 2 / Double(blades))
                var bctx = layer
                bctx.rotate(by: .radians(a))
                let bladeRect = CGRect(x: holeR, y: -innerR * 1.18, width: innerR * 1.45, height: innerR * 2.36)
                bctx.fill(
                    Path(bladeRect),
                    with: .linearGradient(
                        Gradient(colors: [Color(hex: 0x2B3345), Color(hex: 0x171C28), Color(hex: 0x0E121B)]),
                        startPoint: CGPoint(x: holeR, y: -innerR),
                        endPoint: CGPoint(x: holeR + 6, y: innerR)
                    )
                )
                var edge = Path()
                edge.move(to: CGPoint(x: holeR, y: -innerR))
                edge.addLine(to: CGPoint(x: holeR, y: innerR))
                bctx.stroke(edge, with: .color(.white.opacity(0.16)), lineWidth: 0.55)
            }

            // Передний сферический блик линзы.
            let domeRect = CGRect(x: -innerR * 0.72, y: -innerR * 0.82, width: innerR * 1.44, height: innerR * 0.72)
            layer.fill(
                Path(ellipseIn: domeRect),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.18), .clear]),
                    startPoint: CGPoint(x: 0, y: -innerR),
                    endPoint: CGPoint(x: 0, y: 0)
                )
            )

            // Красный перечёркнутый штрих поверх захлопнутой шторки при выключенном микрофоне.
            let zipV = max(brain.zip.value, mood == .micOff ? 1 : 0)
            if zipV > 0.05 {
                let half = 4.6 * zipV
                var slash = Path()
                slash.move(to: CGPoint(x: -half, y: -half))
                slash.addLine(to: CGPoint(x: half, y: half))
                layer.stroke(slash, with: .color(Color(hex: 0xFF5A4F).opacity(Double(zipV))), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            }

            // Мягкая вспышка оптического захвата на пойманном файле.
            if let age = brain.fileCatchAge, age < 0.36 {
                let fl = sin((age / 0.36) * .pi) * 0.7
                layer.fill(innerPath, with: .color(.white.opacity(fl)))
            }
        }

        // 5. Доп. реквизит поверх линзы (пойманный файл, кофе, сон).
        if let age = brain.fileCatchAge {
            let u = min(age / 0.75, 1)
            let ease = 1 - pow(1 - u, 3)
            let alpha = age > 1.7 ? max(0, 1 - (age - 1.7) / 0.5) : 1
            let fx = CGFloat(15 * (1 - ease) + 9.5 * ease)
            let fy = CGFloat(-7 * (1 - ease) + 4.5 * ease)
            NeoDraw.drawFile(in: ctx, at: CGPoint(x: fx, y: fy), scale: 0.72, alpha: alpha)
        }
        if mood == .awake {
            NeoDraw.drawCoffee(in: ctx, at: CGPoint(x: 11.5, y: 5.5), now: now, tint: accentCol)
        }
        if (mood == .night || mood == .away) && !brain.calm {
            NeoDraw.drawZees(in: ctx, origin: CGPoint(x: 9, y: -7), now: now, color: accentCol, mirror: brain.mirrored)
        }
    }
}
