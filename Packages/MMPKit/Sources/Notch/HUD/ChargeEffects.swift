import AppKit
import Core
import SwiftUI

/// Эффекты зарядки на весь экран: свет по краям, волна от разъёма, искры и поток в остров.
/// Рисует и двигает их Core Animation — главный поток во время показа свободен.
final class ChargeEffectView: NSView {
    nonisolated deinit {}
    /// Во сколько раз мельче настоящего экрана (пример в настройках).
    var unit: CGFloat = 1

    /// Куда стекается поток: левый и правый край острова и его середина по высоте (от верха).
    struct Target: Equatable {
        var left: CGFloat
        var right: CGFloat
        var y: CGFloat
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func clear() { layer?.sublayers?.forEach { $0.removeFromSuperlayer() } }

    /// Проиграть с начала. `source` — откуда летят искры (от верха), `stream` — рисовать поток в остров.
    func play(_ effect: ChargeEffect, mood: ChargeMood, source: CGPoint, stream: Target?) {
        clear()
        guard bounds.width > 1, bounds.height > 1 else { return }
        let color = NSColor(mood.color)
        // «Уменьшить движение»: остаётся только мягкая вспышка по краям.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if effect != .none { edge(color, mood: mood) }
            return
        }
        if let stream, mood.flows { flow(color, to: stream) }
        switch effect {
        case .none: break
        case .edge: edge(color, mood: mood)
        case .wave: wave(color, back: mood == .unplugged)
        case .sparks: sparks(color, from: source)
        }
    }

    private func add(_ l: CALayer) {
        l.contentsScale = window?.backingScaleFactor ?? 2
        layer?.addSublayer(l)
    }

    private func animation(_ key: String, _ values: [Any], at times: [Double]? = nil, for d: Double, after: Double = 0,
                           timing: CAMediaTimingFunctionName = .easeInEaseOut) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values
        a.keyTimes = times.map { $0.map { NSNumber(value: $0) } }
        a.duration = d
        a.beginTime = after > 0 ? CACurrentMediaTime() + after : 0
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: timing), count: values.count - 1)
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        return a
    }

    // MARK: Свет по краям

    private func edge(_ color: NSColor, mood: ChargeMood) {
        let box = CALayer()
        box.frame = bounds
        let depth = 92 * unit
        let stops: [CGFloat] = [0.95, 0.5, 0.2, 0.06, 0]
        let sides: [(CGRect, CGPoint, CGPoint)] = [
            (CGRect(x: 0, y: 0, width: depth, height: bounds.height), CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)),
            (CGRect(x: bounds.width - depth, y: 0, width: depth, height: bounds.height), CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)),
            (CGRect(x: 0, y: 0, width: bounds.width, height: depth), CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)),
            (CGRect(x: 0, y: bounds.height - depth, width: bounds.width, height: depth), CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)),
        ]
        for (frame, from, to) in sides {
            let g = CAGradientLayer()
            g.frame = frame
            g.colors = stops.map { color.withAlphaComponent($0 * 0.85).cgColor }
            g.locations = [0, 0.18, 0.45, 0.75, 1]
            g.startPoint = from
            g.endPoint = to
            box.addSublayer(g)
        }
        add(box)
        box.opacity = 0
        let critical = mood == .critical
        // Две мягкие вспышки; при критическом заряде — три, чаще.
        box.add(critical ? animation("opacity", [0, 1, 0.35, 1, 0.35, 1, 0], at: [0, 0.12, 0.28, 0.44, 0.6, 0.76, 1], for: 3.8)
            : animation("opacity", [0, 1, 0.5, 0.95, 0], at: [0, 0.18, 0.45, 0.68, 1], for: 2.8), forKey: "o")
    }

    // MARK: Волна от разъёма

    /// Разъём питания у MacBook слева, у петли, — на экране это низ левого края.
    private func wave(_ color: NSColor, back: Bool) {
        let inset = 2 * unit, r = 12 * unit
        let f = bounds.insetBy(dx: inset, dy: inset), port = CGPoint(x: f.minX, y: f.minY + f.height * 0.07)
        let p = CGMutablePath()
        p.move(to: port)
        p.addLine(to: CGPoint(x: f.minX, y: f.maxY - r))
        p.addArc(tangent1End: CGPoint(x: f.minX, y: f.maxY), tangent2End: CGPoint(x: f.maxX, y: f.maxY), radius: r)
        p.addArc(tangent1End: CGPoint(x: f.maxX, y: f.maxY), tangent2End: CGPoint(x: f.maxX, y: f.minY), radius: r)
        p.addArc(tangent1End: CGPoint(x: f.maxX, y: f.minY), tangent2End: CGPoint(x: f.minX, y: f.minY), radius: r)
        p.addArc(tangent1End: CGPoint(x: f.minX, y: f.minY), tangent2End: port, radius: r)
        p.addLine(to: port)

        let box = CALayer()
        box.frame = bounds
        // Свечение — несколько всё более широких прозрачных линий: дешевле размытия на весь экран.
        var lines: [(CGFloat, CGFloat)] = []
        for i in 0..<11 { lines.append((CGFloat(84 - i * 7), CGFloat(0.035) + CGFloat(i) * 0.006)) }
        lines.append((6, 1))
        for (width, alpha) in lines {
            for half in 0..<2 {
                let l = CAShapeLayer()
                l.frame = bounds
                l.path = p
                l.fillColor = nil
                l.strokeColor = color.withAlphaComponent(alpha).cgColor
                l.lineWidth = width * unit
                l.lineCap = .round
                l.contentsScale = window?.backingScaleFactor ?? 2
                let key = half == 0 ? "strokeEnd" : "strokeStart"
                let run: [Any] = half == 0 ? [0, 0.5] : [1, 0.5]
                if half == 0 { l.strokeEnd = back ? 0 : 0.5 } else { l.strokeStart = back ? 1 : 0.5 }
                l.add(animation(key, back ? run.reversed() : run, for: back ? 1.0 : 1.35), forKey: "s")
                box.addSublayer(l)
            }
        }
        add(box)
        box.opacity = 0
        // Отключили — свет собирается обратно в разъём; подключили — волны встретились и погасли.
        box.add(back ? animation("opacity", [0, 0.9, 0.9, 0], at: [0, 0.1, 0.85, 1], for: 1.1)
            : animation("opacity", [1, 1, 0], at: [0, 0.6, 1], for: 2.3), forKey: "o")
    }

    // MARK: Искры

    private func sparks(_ color: NSColor, from source: CGPoint) {
        let origin = CGPoint(x: source.x, y: bounds.height - source.y)
        // У верхнего края искрам некуда лететь вверх — сыплются вниз веером.
        let fan = source.y < 170 * unit
        var seed = SystemRandomNumberGenerator()
        for i in 0..<60 {
            let angle = fan ? Double.random(in: -Double.pi ... 0, using: &seed) : Double.random(in: 0 ... 2 * .pi, using: &seed)
            let far = CGFloat.random(in: 130...420, using: &seed) * unit
            let end = CGPoint(x: origin.x + cos(angle) * far * 1.35, y: origin.y + sin(angle) * far * (fan ? 0.8 : 1) - 26 * unit)
            let d = CGFloat.random(in: 4...10, using: &seed) * max(unit, 0.6)
            let delay = 0.22 + Double.random(in: 0...0.35, using: &seed), life = Double.random(in: 0.8...1.6, using: &seed)
            let l = CALayer()
            l.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            l.cornerRadius = d / 2
            l.backgroundColor = (i % 4 == 0 ? NSColor.white : color).cgColor
            l.shadowColor = color.cgColor
            l.shadowOpacity = 1
            l.shadowRadius = 7 * unit
            l.shadowOffset = .zero
            l.shadowPath = CGPath(ellipseIn: l.bounds, transform: nil)
            l.position = end
            l.opacity = 0
            add(l)
            l.add(animation("position", [origin, end].map { NSValue(point: $0) }, for: life, after: delay, timing: .easeOut), forKey: "p")
            l.add(animation("opacity", [0, 1, 1, 0], at: [0, 0.05, 0.45, 1], for: life, after: delay), forKey: "o")
            l.add(animation("transform.scale", [1, 0.3], for: life, after: delay, timing: .easeIn), forKey: "s")
        }
    }

    // MARK: Поток в остров

    private func flow(_ color: NSColor, to target: Target) {
        let h = bounds.height
        let box = CALayer()
        box.frame = bounds
        for side in 0..<2 {
            let edge = side == 0 ? 0 : bounds.width, end = side == 0 ? target.left : target.right
            let span = CGRect(x: min(edge, end), y: 0, width: abs(end - edge), height: h)
            guard span.width > 20 * unit else { continue }
            let group = CALayer()
            group.frame = bounds
            for (n, line) in ([(4.5, 38.0, 1.0, 1.0), (3.5, 72, 0.82, 0.8), (2.5, 108, 0.66, 0.6)] as [(CGFloat, CGFloat, Double, CGFloat)]).enumerated() {
                let (width, drop, speed, alpha) = line
                let y0 = h - target.y - drop * unit, y1 = h - target.y - CGFloat(n - 1) * 8 * unit
                let p = CGMutablePath()
                p.move(to: CGPoint(x: edge, y: y0))
                p.addCurve(to: CGPoint(x: end, y: y1), control1: CGPoint(x: edge + (end - edge) * 0.45, y: y0),
                           control2: CGPoint(x: edge + (end - edge) * 0.55, y: y1))
                // Широкая прозрачная подложка — свечение, пунктир — сама энергия.
                for (w, a, dash) in [(width * 5, alpha * 0.13, false), (width * 2.4, alpha * 0.25, true), (width, alpha, true)] {
                    let l = CAShapeLayer()
                    l.frame = bounds
                    l.path = p
                    l.fillColor = nil
                    l.strokeColor = color.withAlphaComponent(a).cgColor
                    l.lineWidth = w * unit
                    l.lineCap = .round
                    l.contentsScale = window?.backingScaleFactor ?? 2
                    if dash {
                        let period: CGFloat = 54 * unit
                        l.lineDashPattern = [NSNumber(value: 26 * unit), NSNumber(value: 28 * unit)]
                        let run = CABasicAnimation(keyPath: "lineDashPhase")
                        run.fromValue = 0
                        run.toValue = -period
                        run.duration = 0.34 / speed
                        run.repeatDuration = 3.4
                        l.add(run, forKey: "d")
                    }
                    group.addSublayer(l)
                }
            }
            // У края экрана поток проявляется из ничего, у острова — в полную силу.
            let mask = CAGradientLayer()
            mask.frame = span
            mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
            mask.locations = [0, 0.55, 1]
            mask.startPoint = CGPoint(x: side == 0 ? 0 : 1, y: 0.5)
            mask.endPoint = CGPoint(x: side == 0 ? 1 : 0, y: 0.5)
            group.mask = mask
            box.addSublayer(group)
        }
        add(box)
        box.opacity = 0
        box.add(animation("opacity", [0, 1, 1, 0], at: [0, 0.12, 0.72, 1], for: 3.2), forKey: "o")
    }
}

/// Эффект в примере настроек: проигрывается каждый раз, когда меняется `run`.
struct ChargeEffectStage: NSViewRepresentable {
    let effect: ChargeEffect
    let mood: ChargeMood
    let stream: Bool
    let run: Int
    /// Размер настоящего экрана, который изображает пример.
    let screen: CGSize
    /// Откуда искры и куда поток — в точках настоящего экрана.
    let source: CGPoint
    let target: ChargeEffectView.Target

    final class Coordinator { var run = -1; nonisolated deinit {} }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> ChargeEffectView { ChargeEffectView(frame: .zero) }

    func updateNSView(_ v: ChargeEffectView, context: Context) {
        guard context.coordinator.run != run else { return }
        context.coordinator.run = run
        // Размер вида известен только после раскладки.
        DispatchQueue.main.async {
            let k = v.bounds.width / screen.width
            v.unit = k
            v.play(effect, mood: mood, source: CGPoint(x: source.x * k, y: source.y * k),
                   stream: stream ? .init(left: target.left * k, right: target.right * k, y: target.y * k) : nil)
        }
    }
}
