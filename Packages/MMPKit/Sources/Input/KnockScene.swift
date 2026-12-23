import SwiftUI

/// Рисунок обучающего ролика «Стуки»: ноутбук на столе, рука стучит рядом, волна доходит до датчика,
/// на экране срабатывает команда. Чистая функция времени: один и тот же кадр для одного и того же t.
/// Чётные и нечётные круги продолжают друг друга (пауза → воспроизведение, трек → следующий), поэтому шва нет.
struct KnockScene: Equatable {
    /// Что меняется на экране нарисованного Mac.
    enum Effect { case playPause, nextTrack, previousTrack, mute, other }

    var knocks = 2
    var effect = Effect.playPause
    var title = ""
    var symbol = "playpause.fill"

    /// Длина одного круга, с.
    static let duration = 6.0
    /// Кадр для «Уменьшить движение»: команда уже сработала, рука ещё у стола.
    static let still = 3.75
    static let size = CGSize(width: 680, height: 340)

    private static let firstHit = 2.15
    private static let hitGap = 0.38
    private var hits: [Double] { (0..<max(knocks, 1)).map { Self.firstHit + Double($0) * Self.hitGap } }
    /// Когда команда срабатывает: чуть позже последнего стука.
    private var fire: Double { hits[hits.count - 1] + 0.42 }

    // MARK: Время

    private func ramp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        let x = min(max((t - a) / (b - a), 0), 1)
        return x * x * (3 - 2 * x)
    }
    private func mix(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }

    // MARK: Кадр

    func draw(_ ctx: inout GraphicsContext, size: CGSize, time: Double) {
        let cycle = Int(time / Self.duration)
        let t = time - Double(cycle) * Self.duration

        // Камера: общий план → крупно клавиатура и стол справа → снова экран.
        let zoom = ramp(0.45, 1.5, t) - ramp(fire - 0.2, fire + 0.55, t)
        let w = mix(Self.size.width, 420, zoom)
        let scale = size.width / w
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -mix(0, 226, zoom), y: -mix(0, 134, zoom))

        room(ctx)
        ripples(ctx, t)

        var shake = 0.0
        for h in hits where t > h && t < h + 0.45 { shake += sin((t - h) * 70) * 1.8 * exp(-(t - h) * 9) }
        var mac = ctx
        mac.translateBy(x: 0, y: shake)
        laptop(mac, t: t, cycle: cycle, time: time)
        hand(ctx, t)
    }

    // MARK: Стол и волны

    private static let deskTop = 176.0
    private static let hitPoint = CGPoint(x: 556, y: 246)

    private func room(_ ctx: GraphicsContext) {
        let wall = CGRect(x: -200, y: -200, width: 1100, height: 200 + Self.deskTop)
        ctx.fill(Path(wall), with: .linearGradient(Gradient(colors: [c(0x2A2D3A), c(0x3A3D4D)]),
                                                   startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: Self.deskTop)))
        let desk = CGRect(x: -200, y: Self.deskTop, width: 1100, height: 400)
        ctx.fill(Path(desk), with: .linearGradient(Gradient(colors: [c(0x8A5F43), c(0xB98560)]),
                                                   startPoint: CGPoint(x: 0, y: Self.deskTop), endPoint: CGPoint(x: 0, y: 350)))
        ctx.fill(Path(CGRect(x: -200, y: Self.deskTop, width: 1100, height: 1.5)), with: .color(c(0xC99A75).opacity(0.7)))
        // Чашка: стол сразу читается как стол.
        ctx.fill(Path(ellipseIn: CGRect(x: 78, y: 220, width: 66, height: 13)), with: .color(.black.opacity(0.2)))
        ctx.stroke(Path(ellipseIn: CGRect(x: 72, y: 186, width: 24, height: 24)), with: .color(c(0xE9E6E1)), lineWidth: 6)
        var cup = Path()
        cup.move(to: CGPoint(x: 86, y: 176))
        cup.addLine(to: CGPoint(x: 134, y: 176))
        cup.addLine(to: CGPoint(x: 130, y: 220))
        cup.addQuadCurve(to: CGPoint(x: 90, y: 220), control: CGPoint(x: 110, y: 231))
        cup.closeSubpath()
        ctx.fill(cup, with: .linearGradient(Gradient(colors: [c(0xF6F3EE), c(0xD2CCC3)]),
                                            startPoint: CGPoint(x: 86, y: 0), endPoint: CGPoint(x: 134, y: 0)))
        ctx.fill(Path(ellipseIn: CGRect(x: 86, y: 170, width: 48, height: 12)), with: .color(c(0xFFFFFF)))
        ctx.fill(Path(ellipseIn: CGRect(x: 90, y: 172, width: 40, height: 8.5)), with: .color(c(0x5A3825)))
    }

    private func ripples(_ ctx: GraphicsContext, _ t: Double) {
        var desk = ctx
        desk.clip(to: Path(CGRect(x: -200, y: Self.deskTop, width: 1100, height: 400)))
        for h in hits {
            for j in 0..<3 {
                let p = (t - h - Double(j) * 0.1) / 0.8
                guard p > 0, p < 1 else { continue }
                let rx = 8 + p * 230, ry = rx * 0.36
                let r = CGRect(x: Self.hitPoint.x - rx, y: Self.hitPoint.y - ry, width: rx * 2, height: ry * 2)
                desk.stroke(Path(ellipseIn: r), with: .color(c(0xFFD9A8).opacity((1 - p) * 0.85)), lineWidth: 3.2 - 2.2 * p)
            }
        }
    }

    // MARK: Ноутбук

    private func quad(_ a: CGPoint, _ b: CGPoint, _ d: CGPoint, _ e: CGPoint) -> Path {
        Path { p in p.addLines([a, b, d, e]); p.closeSubpath() }
    }

    private func laptop(_ ctx: GraphicsContext, t: Double, cycle: Int, time: Double) {
        // Тень на столе.
        var sh = ctx
        sh.addFilter(.blur(radius: 7))
        sh.fill(quad(CGPoint(x: 208, y: 200), CGPoint(x: 472, y: 200), CGPoint(x: 504, y: 314), CGPoint(x: 176, y: 314)),
                with: .color(.black.opacity(0.38)))

        // Крышка и экран.
        let lid = CGRect(x: 214, y: 22, width: 252, height: 166)
        ctx.fill(Path(roundedRect: lid, cornerRadius: 11), with: .color(c(0x8E9096)))
        ctx.fill(Path(roundedRect: lid.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 9.5), with: .color(c(0x08080A)))
        let screen = CGRect(x: 221, y: 29, width: 238, height: 150)
        var scr = ctx
        scr.clip(to: Path(roundedRect: screen, cornerRadius: 5))
        display(scr, screen, t: t, cycle: cycle, time: time)

        // Корпус с клавиатурой.
        let deck = quad(CGPoint(x: 214, y: 188), CGPoint(x: 466, y: 188), CGPoint(x: 494, y: 300), CGPoint(x: 186, y: 300))
        ctx.fill(deck, with: .linearGradient(Gradient(colors: [c(0xAEB0B6), c(0xD7D8DC)]),
                                             startPoint: CGPoint(x: 0, y: 188), endPoint: CGPoint(x: 0, y: 300)))
        ctx.fill(quad(CGPoint(x: 186, y: 300), CGPoint(x: 494, y: 300), CGPoint(x: 490, y: 307), CGPoint(x: 190, y: 307)),
                 with: .color(c(0x85878D)))
        ctx.fill(quad(CGPoint(x: 219, y: 187), CGPoint(x: 461, y: 187), CGPoint(x: 461, y: 191), CGPoint(x: 219, y: 191)),
                 with: .color(c(0x3A3B40)))
        keyboard(ctx)
        ctx.fill(quad(CGPoint(x: 297, y: 258), CGPoint(x: 383, y: 258), CGPoint(x: 387, y: 294), CGPoint(x: 293, y: 294)),
                 with: .color(c(0xC6C7CC)))
        ctx.stroke(quad(CGPoint(x: 297, y: 258), CGPoint(x: 383, y: 258), CGPoint(x: 387, y: 294), CGPoint(x: 293, y: 294)),
                   with: .color(c(0x9EA0A6)), lineWidth: 0.8)
        sensor(ctx, t)
    }

    private func keyboard(_ ctx: GraphicsContext) {
        ctx.fill(Self.keys, with: .color(c(0x25262B)))
        ctx.stroke(Self.keys, with: .color(c(0x25262B)), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
    }

    /// Все клавиши одним контуром: считаются один раз, а не шестьдесят заливок на кадр.
    private static let keys: Path = {
        var all = Path()
        /// Край корпуса на высоте y: клавиши сужаются вместе с ним.
        func half(_ y: Double) -> Double { 112 + (y - 196) * 0.25 }
        let rows = 5, top = 196.0, step = 11.4
        for r in 0..<rows {
            let y0 = top + Double(r) * step, y1 = y0 + step - 2
            // Нижний ряд — с пробелом.
            let units: [Double] = r == rows - 1 ? [1, 1, 1, 1.3, 5, 1.3, 1, 1, 1] : Array(repeating: 1, count: 13)
            let total = units.reduce(0, +)
            var u = 0.0
            for k in units {
                let a = u / total * 2 - 1, b = (u + k) / total * 2 - 1
                u += k
                let g0 = 1.1, x = 340.0
                all.addLines([CGPoint(x: x + a * half(y0) + g0, y: y0), CGPoint(x: x + b * half(y0) - g0, y: y0),
                              CGPoint(x: x + b * half(y1) - g0, y: y1), CGPoint(x: x + a * half(y1) + g0, y: y1)])
                all.closeSubpath()
            }
        }
        return all
    }()

    /// Датчик внутри корпуса: загорается, когда до него дошла волна.
    private func sensor(_ ctx: GraphicsContext, _ t: Double) {
        let glow = hits.map { h in ramp(h + 0.1, h + 0.2, t) * (1 - ramp(h + 0.3, h + 0.95, t)) }.max() ?? 0
        guard glow > 0.01 else { return }
        let p = CGPoint(x: 436, y: 277)
        var g = ctx
        g.addFilter(.blur(radius: 8))
        g.fill(Path(ellipseIn: CGRect(x: p.x - 26, y: p.y - 16, width: 52, height: 32)), with: .color(c(0xFF8A3D).opacity(0.75 * glow)))
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 4, width: 12, height: 8)), with: .color(c(0xFF7A24).opacity(glow)))
        ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 14, y: p.y - 9, width: 28, height: 18)), with: .color(c(0xFF7A24).opacity(glow * 0.8)), lineWidth: 1.8)
    }

    // MARK: Экран

    private func display(_ ctx: GraphicsContext, _ r: CGRect, t: Double, cycle: Int, time: Double) {
        ctx.fill(Path(r), with: .linearGradient(Gradient(colors: [c(0x3D4E9E), c(0x8A4F9E), c(0xE08763)]),
                                                startPoint: r.origin, endPoint: CGPoint(x: r.maxX, y: r.maxY)))
        let done = ramp(fire, fire + 0.4, t)
        let even = cycle % 2 == 0

        // Сколько музыка уже играла и насколько громко прыгает эквалайзер.
        var played = time, loud = 1.0, muted = 0.0
        if effect == .playPause {
            let pairs = Double(cycle / 2) * Self.duration
            played = pairs + (even ? min(t, fire) : fire + max(0, t - fire))
            loud = even ? 1 - done : done
        }
        if effect == .mute { muted = even ? done : 1 - done }

        let card = CGRect(x: r.midX - 86, y: r.midY - 27, width: 172, height: 76)
        ctx.fill(Path(roundedRect: card, cornerRadius: 13), with: .color(c(0x12131A).opacity(0.86)))
        var inner = ctx
        // Правый край — за эквалайзером: обложка и название под него не заезжают.
        inner.clip(to: Path(CGRect(x: card.minX, y: card.minY, width: card.width - 40, height: card.height)))
        // Следующий трек: старый уезжает, новый приезжает.
        let switches = effect == .nextTrack || effect == .previousTrack
        let dir = effect == .previousTrack ? 1.0 : -1.0
        track(inner, card, index: switches ? cycle : 0, dx: switches ? dir * done * 180 : 0)
        if switches, done > 0 { track(inner, card, index: cycle + 1, dx: -dir * (1 - done) * 180) }

        for i in 0..<4 {
            let wave = 0.5 + 0.5 * sin(time * 9 + Double(i) * 1.9)
            let h = 3 + loud * (1 - muted) * (3 + 13 * wave)
            let bar = CGRect(x: card.maxX - 34 + Double(i) * 6, y: card.minY + 28 - h / 2, width: 3.6, height: h)
            ctx.fill(Path(roundedRect: bar, cornerRadius: 1.8), with: .color(c(0xFF9A52)))
        }
        let line = CGRect(x: card.minX + 12, y: card.maxY - 16, width: card.width - 24, height: 4)
        ctx.fill(Path(roundedRect: line, cornerRadius: 2), with: .color(.white.opacity(0.18)))
        // Новый трек начинается с начала.
        if switches { played = t < fire ? t + Self.duration - fire : t - fire }
        let pos = ((switches ? 0.02 : 0.22) + played * 0.012).truncatingRemainder(dividingBy: 1)
        ctx.fill(Path(roundedRect: CGRect(x: line.minX, y: line.minY, width: line.width * pos, height: 4), cornerRadius: 2),
                 with: .color(.white.opacity(0.9)))

        island(ctx, r, open: done - ramp(5.35, 5.75, t))
    }

    private func track(_ ctx: GraphicsContext, _ card: CGRect, index: Int, dx: Double) {
        let covers: [[UInt32]] = [[0xFF6FA3, 0xFF9A52], [0x4C9DFF, 0x4ADE80]]
        let k = index % 2
        let art = CGRect(x: card.minX + 12 + dx, y: card.minY + 11, width: 36, height: 36)
        ctx.fill(Path(roundedRect: art, cornerRadius: 7),
                 with: .linearGradient(Gradient(colors: covers[k].map { c($0) }), startPoint: art.origin,
                                       endPoint: CGPoint(x: art.maxX, y: art.maxY)))
        // Нотка — контуром: текст и символы в Canvas пересчитываются на каждый кадр и стоят дороже всего рисунка.
        var note = Path()
        note.move(to: CGPoint(x: art.midX + 2, y: art.midY + 6))
        note.addLine(to: CGPoint(x: art.midX + 2, y: art.midY - 8))
        note.addQuadCurve(to: CGPoint(x: art.midX + 7, y: art.midY - 1), control: CGPoint(x: art.midX + 3, y: art.midY - 4))
        ctx.stroke(note, with: .color(.white), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        ctx.fill(Path(ellipseIn: CGRect(x: art.midX - 5, y: art.midY + 2.5, width: 8, height: 6.5)), with: .color(.white))
        let long = k == 0 ? 62.0 : 48.0, short = k == 0 ? 38.0 : 54.0
        ctx.fill(Path(roundedRect: CGRect(x: art.maxX + 10, y: art.minY + 9, width: long, height: 6), cornerRadius: 3), with: .color(.white.opacity(0.92)))
        ctx.fill(Path(roundedRect: CGRect(x: art.maxX + 10, y: art.minY + 21, width: short, height: 5), cornerRadius: 2.5), with: .color(.white.opacity(0.45)))
    }

    /// Остров на нарисованном экране раскрывается и показывает, что сработало.
    private func island(_ ctx: GraphicsContext, _ r: CGRect, open k: Double) {
        guard k > 0.01 else {
            ctx.fill(Path(roundedRect: CGRect(x: r.midX - 20, y: r.minY - 6, width: 40, height: 15), cornerRadius: 5, style: .continuous), with: .color(.black))
            return
        }
        let label = ctx.resolve(Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white))
        let icon = ctx.resolve(Text(Image(systemName: symbol)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(c(0xFF9A52)))
        let lw = min(label.measure(in: CGSize(width: 180, height: 20)).width, 180)
        let w = mix(40, lw + 48, k), h = mix(9, 30, k)
        let body = CGRect(x: r.midX - w / 2, y: r.minY - 6, width: w, height: h + 6)
        ctx.fill(Path(roundedRect: body, cornerRadius: mix(5, 13, k), style: .continuous), with: .color(.black))
        guard k > 0.4 else { return }
        var txt = ctx
        txt.opacity = ramp(0.5, 1, k)
        let x0 = r.midX - (lw + 20) / 2, y = r.minY + h / 2 + 1
        txt.draw(icon, at: CGPoint(x: x0 + 7, y: y))
        txt.draw(label, in: CGRect(x: x0 + 20, y: y - 7.5, width: lw + 1, height: 15))
    }

    // MARK: Рука

    /// Правая рука от первого лица: предплечье снизу справа, стучат указательный и средний.
    /// Начало координат — кончики пальцев, пальцы смотрят вверх (−y), дальше рисунок поворачивается.
    private func hand(_ ctx: GraphicsContext, _ t: Double) {
        let shown = ramp(1.15, 1.85, t) - ramp(fire + 0.75, fire + 1.55, t)
        guard shown > 0.001 else { return }
        // Замах: 1 — рука поднята, 0 — касается стола. Падает быстрее, чем поднимается.
        var down = 0.0
        for h in hits {
            let d = t - h
            if d > -0.1, d <= 0 { down = max(down, 1 + d / 0.1) }
            else if d > 0, d < 0.2 { down = max(down, 1 - d / 0.2) }
        }
        let lift = 1 - down * down * (3 - 2 * down)
        let x = mix(760, Self.hitPoint.x, shown), y = mix(430, Self.hitPoint.y, shown)

        var shadow = ctx
        shadow.addFilter(.blur(radius: 3 + 4 * lift))
        shadow.translateBy(x: x + 4 + 12 * lift, y: y + 6 + 14 * lift)
        shadow.rotate(by: .degrees(-32))
        shadow.fill(silhouette, with: .color(.black.opacity(0.34 - 0.12 * lift)))

        var g = ctx
        g.translateBy(x: x, y: y - 15 * lift)
        g.rotate(by: .degrees(-32 + 3 * lift))
        g.scaleBy(x: 1 + 0.04 * lift, y: 1 + 0.04 * lift)

        let skin = GraphicsContext.Shading.linearGradient(Gradient(colors: [c(0xF3C3A0), c(0xDDA17C)]),
                                                          startPoint: CGPoint(x: -34, y: 0), endPoint: CGPoint(x: 52, y: 60))
        let edge = GraphicsContext.Shading.color(c(0xB4764F))
        // Большой палец — под ладонью.
        g.fill(thumb, with: skin); g.stroke(thumb, with: edge, lineWidth: 1.2)
        // Мизинец и безымянный подогнуты, указательный и средний вытянуты.
        for f in fingers.reversed() { g.fill(f, with: skin); g.stroke(f, with: edge, lineWidth: 1.2) }
        g.stroke(palm, with: edge, lineWidth: 1.6)
        g.fill(palm, with: skin)
        // Складки у костяшек.
        for x in [-15.0, 3, 20.5, 36.5] {
            var k = Path()
            k.move(to: CGPoint(x: x - 4.5, y: 57)); k.addQuadCurve(to: CGPoint(x: x + 4.5, y: 57), control: CGPoint(x: x, y: 53.5))
            g.stroke(k, with: .color(c(0xB4764F).opacity(0.55)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }
        for nail in [CGRect(x: -19.5, y: 3, width: 9, height: 11), CGRect(x: -1.5, y: 0, width: 9, height: 11)] {
            g.fill(Path(roundedRect: nail, cornerRadius: 4), with: .color(c(0xFBE3D3)))
        }
        // Рукав.
        let sleeve = Path(roundedRect: CGRect(x: -27, y: 134, width: 76, height: 330), cornerRadius: 12)
        g.fill(sleeve, with: .linearGradient(Gradient(colors: [c(0x3F6FA8), c(0x294C78)]),
                                             startPoint: CGPoint(x: -27, y: 0), endPoint: CGPoint(x: 49, y: 0)))
        g.fill(Path(roundedRect: CGRect(x: -30, y: 128, width: 82, height: 18), cornerRadius: 8), with: .color(c(0x5583BB)))
    }

    private var fingers: [Path] {
        func finger(_ x: Double, _ top: Double, _ w: Double) -> Path {
            Path(roundedRect: CGRect(x: x - w / 2, y: top, width: w, height: 74 - top), cornerRadius: w / 2)
        }
        return [finger(-15, 0, 17), finger(3, -3, 17.5), finger(20.5, 32, 17), finger(36.5, 40, 15)]
    }
    private var thumb: Path {
        Path(roundedRect: CGRect(x: -9, y: -29, width: 18, height: 58), cornerRadius: 9)
            .applying(CGAffineTransform(translationX: -31, y: 78).rotated(by: -0.42))
    }
    private var palm: Path {
        Path { p in
            p.move(to: CGPoint(x: -24, y: 58))
            p.addQuadCurve(to: CGPoint(x: 44, y: 60), control: CGPoint(x: 10, y: 45))
            p.addCurve(to: CGPoint(x: 33, y: 142), control1: CGPoint(x: 47, y: 92), control2: CGPoint(x: 34, y: 112))
            p.addLine(to: CGPoint(x: -11, y: 142))
            p.addCurve(to: CGPoint(x: -24, y: 58), control1: CGPoint(x: -12, y: 116), control2: CGPoint(x: -29, y: 96))
            p.closeSubpath()
        }
    }
    private var silhouette: Path {
        var p = palm
        fingers.forEach { p.addPath($0) }
        p.addPath(thumb)
        p.addRoundedRect(in: CGRect(x: -28, y: 130, width: 78, height: 330), cornerSize: CGSize(width: 10, height: 10))
        return p
    }

    private func c(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
