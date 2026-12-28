import AppKit
import QuartzCore
import SwiftUI

// Бесконечные анимации острова на Core Animation: кадры считает сервер отрисовки,
// приложение не пересчитывает SwiftUI каждый кадр (музыка, загрузки и агенты идут часами).

/// Бегущая дуга (загрузка без размера, агент думает): как `Circle().trim(0, trim).stroke(...)` с вращением.
extension EnvironmentValues {
    /// Остров не на активном экране: анимации Core Animation стоят на месте.
    @Entry var islandQuiet = false
}

extension NSView {
    /// Остановить или пустить часы слоя (и всех его анимаций): скорость 0 — кадр стоит.
    func setLayerClock(running: Bool) {
        guard let l = layer else { return }
        let speed: Float = running ? 1 : 0
        if l.speed != speed { l.speed = speed }
    }
}

struct SpinningArc: NSViewRepresentable {
    let color: Color
    let trim: CGFloat
    let lineWidth: CGFloat
    /// Градусов в секунду, по часовой.
    let speed: Double

    func makeNSView(context: Context) -> SpinningArcView { SpinningArcView(frame: .zero) }

    func updateNSView(_ v: SpinningArcView, context: Context) {
        v.configure(color: color.resolve(in: context.environment).cgColor, trim: trim, lineWidth: lineWidth, period: 360 / speed)
        v.setLayerClock(running: !context.environment.islandQuiet)
    }
}

final class SpinningArcView: NSView {
    nonisolated deinit {}
    private let arc = CAShapeLayer()
    private var trim: CGFloat = 0.3
    private var period: Double = 1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineCap = .round
        layer?.addSublayer(arc)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(color: CGColor, trim: CGFloat, lineWidth: CGFloat, period: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.strokeColor = color
        arc.lineWidth = lineWidth
        CATransaction.commit()
        if trim != self.trim || period != self.period {
            self.trim = trim
            self.period = period
            arc.removeAnimation(forKey: "spin")
            needsLayout = true
        }
        spin()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.frame = bounds
        let r = min(bounds.width, bounds.height) / 2
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: bounds.width / 2, y: bounds.height / 2), radius: r,
                    startAngle: 0, endAngle: .pi * 2 * trim, clockwise: false)
        arc.path = path
        CATransaction.commit()
        spin()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        arc.contentsScale = window?.backingScaleFactor ?? 2
        spin()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        arc.contentsScale = window?.backingScaleFactor ?? 2
    }

    private func spin() {
        guard arc.animation(forKey: "spin") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        // Слой не перевёрнут: минус — по часовой, как у rotationEffect.
        a.toValue = -2 * Double.pi
        a.duration = period
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        arc.add(a, forKey: "spin")
    }
}

/// Пульс ожидания: круг-подложка дышит прозрачностью 0.18…0.38, знак — масштабом 0.9…1.05
/// (как `sin(t · 5)` раньше: полный вдох-выдох за 2π/5 с).
struct PulsingMark: NSViewRepresentable {
    let symbol: String
    let size: CGFloat
    let color: Color

    func makeNSView(context: Context) -> PulsingMarkView { PulsingMarkView(frame: .zero) }

    func updateNSView(_ v: PulsingMarkView, context: Context) {
        v.configure(symbol: symbol, size: size, color: color.resolve(in: context.environment))
        v.setLayerClock(running: !context.environment.islandQuiet)
    }
}

final class PulsingMarkView: NSView {
    nonisolated deinit {}
    private let disc = CALayer()
    private let glyph = CALayer()
    private var symbol = ""
    private var size: CGFloat = 0
    private var color: Color.Resolved?
    /// Что уже нарисовано в слое знака.
    private var drawn = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        disc.opacity = 0.28
        layer?.addSublayer(disc)
        layer?.addSublayer(glyph)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(symbol: String, size: CGFloat, color: Color.Resolved) {
        self.symbol = symbol
        self.size = size
        self.color = color
        redraw()
        pulse()
    }

    /// Знак рисует сам SwiftUI (тот же шрифт и вес) — один раз на символ, размер, цвет и плотность экрана.
    private func redraw() {
        guard let color, !symbol.isEmpty else { return }
        let scale = window?.backingScaleFactor ?? 2
        let key = "\(symbol)·\(size)·\(scale)·\(color.red)·\(color.green)·\(color.blue)·\(color.opacity)"
        guard key != drawn else { return }
        drawn = key
        let renderer = ImageRenderer(content: Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .heavy))
            .foregroundStyle(Color(color)))
        renderer.scale = scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disc.backgroundColor = color.cgColor
        if let image = renderer.cgImage {
            glyph.contents = image
            glyph.contentsScale = scale
            glyph.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        }
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disc.frame = bounds
        disc.cornerRadius = min(bounds.width, bounds.height) / 2
        glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        pulse()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Другой экран — другая плотность: знак перерисовать.
        redraw()
        pulse()
    }

    private func pulse() {
        guard disc.animation(forKey: "pulse") == nil else { return }
        let half = Double.pi / 5
        // Кривая синуса: вдох и выдох такие же мягкие, как раньше.
        let curve = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.18
        fade.toValue = 0.38
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.9
        grow.toValue = 1.05
        let now = CACurrentMediaTime()
        for (target, a) in [(disc, fade), (glyph, grow)] {
            a.duration = half
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = curve
            a.isRemovedOnCompletion = false
            a.beginTime = now
            target.add(a, forKey: "pulse")
        }
    }
}

/// Полоски эквалайзера на Core Animation. Имитация — заранее рассчитанные ключевые кадры (крутит сервер
/// отрисовки); живые уровни — один общий таймер на все острова, 20 раз в секунду, с плавным переходом.
struct EqualizerBars: NSViewRepresentable {
    let playing: Bool
    let colors: [Color]
    let barWidth: CGFloat
    let height: CGFloat
    let bars: Int

    func makeNSView(context: Context) -> EqualizerView { EqualizerView(frame: .zero) }

    func updateNSView(_ v: EqualizerView, context: Context) {
        v.configure(playing: playing, colors: colors.map { $0.resolve(in: context.environment).cgColor },
                    barWidth: barWidth, height: height, bars: bars)
    }
}

final class EqualizerView: NSView {
    nonisolated deinit {}
    private enum Mode { case paused, simulated, live }

    private let gradient = CAGradientLayer()
    private let barsMask = CALayer()
    private var barLayers: [CALayer] = []
    private var playing = false
    private var configured = false
    private var barWidth: CGFloat = 0
    private var height: CGFloat = 0
    private var mode = Mode.paused
    private var occlusion: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.mask = barsMask
        layer?.addSublayer(gradient)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(playing: Bool, colors: [CGColor], barWidth: CGFloat, height: CGFloat, bars: Int) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = colors.count == 1 ? [colors[0], colors[0]] : colors
        if bars != barLayers.count {
            barLayers.forEach { $0.removeFromSuperlayer() }
            barLayers = (0..<bars).map { _ in
                let bar = CALayer()
                bar.backgroundColor = NSColor.black.cgColor
                barsMask.addSublayer(bar)
                return bar
            }
            configured = false
        }
        CATransaction.commit()
        let geometry = barWidth != self.barWidth || height != self.height
        self.barWidth = barWidth
        self.height = height
        if geometry { needsLayout = true }
        let first = !configured
        configured = true
        if first || geometry || playing != self.playing {
            self.playing = playing
            // Появление — сразу в нужном виде; смена «играет / пауза» — пружиной, как раньше.
            restart(animated: !first && !geometry)
        }
        updateTicker()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        barsMask.frame = gradient.bounds
        let n = CGFloat(barLayers.count)
        let total = n * barWidth + max(n - 1, 0) * barWidth * 0.8
        let x0 = (bounds.width - total) / 2
        for (i, bar) in barLayers.enumerated() {
            bar.cornerRadius = barWidth / 2
            bar.bounds.size.width = barWidth
            bar.position = CGPoint(x: x0 + CGFloat(i) * barWidth * 1.8 + barWidth / 2, y: bounds.height / 2)
        }
        CATransaction.commit()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = nil
        if newWindow == nil { LevelTicker.shared.remove(self) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            occlusion = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateTicker() }
            }
        }
        updateTicker()
    }

    /// Общий таймер нужен, только пока играет и окно видно.
    private func updateTicker() {
        if playing, let window, window.occlusionState.contains(.visible) {
            LevelTicker.shared.add(self)
        } else {
            LevelTicker.shared.remove(self)
        }
    }

    /// Новые уровни от общего таймера (nil — перехвата нет, играет имитация).
    func apply(_ live: [Float]?) {
        guard playing, !barLayers.isEmpty else { return }
        if let live, !live.isEmpty {
            if mode != .live {
                freeze()
                mode = .live
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(LevelTicker.fast)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
            for (i, bar) in barLayers.enumerated() {
                let band = min(i * live.count / barLayers.count, live.count - 1)
                bar.bounds.size.height = CGFloat(max(live[band], 0.12)) * height
            }
            CATransaction.commit()
        } else if mode != .simulated {
            mode = .simulated
            simulate(settle: 0)
        }
    }

    private func restart(animated: Bool) {
        let spring = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if playing {
            if let live = AudioLevels.shared.current() {
                freeze()
                mode = .live
                let targets = barLayers.indices.map { i in
                    CGFloat(max(live[min(i * live.count / barLayers.count, live.count - 1)], 0.12)) * height
                }
                settle(to: targets, spring: spring)
            } else {
                mode = .simulated
                simulate(settle: spring ? settleDuration : 0)
            }
        } else {
            mode = .paused
            settle(to: barLayers.map { _ in barWidth }, spring: spring)
        }
    }

    /// Пружина как `Springs.control` (отклик 0.2 с, без перелёта).
    private var settleDuration: Double { springAnimation(from: 0, to: 1).settlingDuration }

    private func springAnimation(from: CGFloat, to: CGFloat) -> CASpringAnimation {
        let a = CASpringAnimation(perceptualDuration: 0.2, bounce: 0)
        a.keyPath = "bounds.size.height"
        a.fromValue = from
        a.toValue = to
        a.duration = a.settlingDuration
        return a
    }

    /// Текущая высота с экрана становится моделью, бегущие анимации снимаются.
    private func freeze() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in barLayers {
            let h = bar.presentation()?.bounds.height ?? bar.bounds.height
            bar.removeAllAnimations()
            bar.bounds.size.height = h
        }
        CATransaction.commit()
    }

    private func settle(to targets: [CGFloat], spring: Bool) {
        let from = barLayers.map { $0.presentation()?.bounds.height ?? $0.bounds.height }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in barLayers.enumerated() {
            bar.removeAllAnimations()
            bar.bounds.size.height = targets[i]
            if spring { bar.add(springAnimation(from: from[i], to: targets[i]), forKey: "settle") }
        }
        CATransaction.commit()
    }

    /// Имитация: 30 с ключевых кадров по той же формуле, что раньше; последняя секунда
    /// плавно сходится к началу круга — шва не видно. `settle` — сначала пружина от текущей высоты.
    private func simulate(settle delay: Double) {
        let fps = 30.0, loop = 30.0, blend = 1.0
        let count = Int(loop * fps)
        let t0 = Date().timeIntervalSinceReferenceDate
        let start = CACurrentMediaTime() + delay
        let from = barLayers.map { $0.presentation()?.bounds.height ?? $0.bounds.height }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in barLayers.enumerated() {
            var values: [NSNumber] = []
            values.reserveCapacity(count + 1)
            for k in 0...count {
                let dt = Double(k) / fps
                var v = Double(Equalizer.level(i, t0 + dt))
                if dt > loop - blend {
                    let w = (dt - (loop - blend)) / blend
                    v = v * (1 - w) + Double(Equalizer.level(i, t0 + dt - loop)) * w
                }
                values.append(NSNumber(value: v * Double(height)))
            }
            bar.removeAllAnimations()
            let first = CGFloat(values[0].doubleValue)
            bar.bounds.size.height = first
            let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
            a.values = values
            a.duration = loop
            a.calculationMode = .linear
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            a.beginTime = start
            bar.add(a, forKey: "level")
            if delay > 0 { bar.add(springAnimation(from: from[i], to: first), forKey: "settle") }
        }
        CATransaction.commit()
    }
}

/// Один таймер на все эквалайзеры: 20 раз в секунду, пока идут живые уровни; без них — раз в 0,5 с
/// проверяет, не появились ли (имитацию крутит Core Animation сама).
final class LevelTicker {
    nonisolated deinit {}
    static let shared = LevelTicker()
    static let fast: TimeInterval = 1.0 / 20
    static let slow: TimeInterval = 0.5

    private let views = NSHashTable<EqualizerView>.weakObjects()
    private var timer: Timer?

    func add(_ v: EqualizerView) {
        guard !views.contains(v) else { return }
        views.add(v)
        if timer == nil { schedule(Self.fast) }
    }

    func remove(_ v: EqualizerView) {
        guard views.contains(v) else { return }
        views.remove(v)
        if views.allObjects.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func schedule(_ interval: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let all = views.allObjects
        guard !all.isEmpty else {
            timer?.invalidate()
            timer = nil
            return
        }
        let live = AudioLevels.shared.current()
        for v in all { v.apply(live) }
        let want = live == nil ? Self.slow : Self.fast
        if timer?.timeInterval != want { schedule(want) }
    }
}
