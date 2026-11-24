import AppKit
import SwiftUI
import Core

/// Как окно прилипает к зоне (выбор в настройках «Окон»). Меняется только положение окна:
/// размер встаёт сразу, а эффекты (следы кометы, волна удара) рисует наш прозрачный слой поверх экрана.
nonisolated enum SnapStyle: String, CaseIterable, Identifiable, Sendable {
    case magnet, spring, sling, comet, impact, none

    static let key = "module.windows.snap.style"
    static var current: SnapStyle { SnapStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .magnet }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .magnet: "Магнит"
        case .spring: "Пружина"
        case .sling: "Рогатка"
        case .comet: "Комета"
        case .impact: "Удар с волной"
        case .none: "Без анимации"
        }
    }

    var symbol: String {
        switch self {
        case .magnet: "arrow.left.to.line"
        case .spring: "arrow.left.and.right"
        case .sling: "scope"
        case .comet: "sparkles"
        case .impact: "water.waves"
        case .none: "rectangle.lefthalf.filled"
        }
    }

    var duration: Double {
        switch self {
        case .magnet: 0.55
        case .spring: 0.8
        case .sling: 0.85
        case .comet: 0.42
        case .impact: 0.62
        case .none: 0
        }
    }

    /// Доля времени, когда окно впервые касается края (щелчок отдачи и начало волны).
    var hit: Double {
        switch self {
        case .magnet, .none: 1
        case .spring: 0.28
        case .sling: 0.62
        case .comet: 0.35
        case .impact: 0.38
        }
    }

    /// Когда дать отдачу трекпадом: в миг касания края (с учётом паузы перед движением).
    var hapticDelay: Double { 0.06 + duration * hit }

    /// Положение в момент t ∈ 0…1: `a` — доля пути от старта к цели, `k` — смещение в долях отхода
    /// (отход — 31 pt от края внутрь экрана; минус — за край).
    func pose(_ t: Double) -> (a: Double, k: Double) {
        let t = min(max(t, 0), 1)
        switch self {
        case .none:
            return (1, 0)
        case .magnet:
            // Плавный отход назад, затем разгон 4-й степени и резкая остановка.
            if t < 0.55 { let x = t / 0.55; return (0, 1 - (1 - x) * (1 - x)) }
            let e = pow((t - 0.55) / 0.45, 4)
            return (e, 1 - e)
        case .spring:
            // Разгон к краю, проскок за край и 2–3 затухающих колебания.
            if t < 0.28 { let x = t / 0.28; return (x * x, 0) }
            let u = (t - 0.28) / 0.72
            return (1, -1.0 * exp(-4.2 * u) * sin(2 * .pi * 2.2 * u))
        case .sling:
            // Сильная оттяжка с дрожью натяжения, выстрел и затухающие отскоки от края.
            if t < 0.5 {
                let x = t / 0.5
                let tremble = 0.08 * sin(t * 0.85 * 2 * .pi * 22) * x
                return (0, 1.9 * (1 - pow(1 - x, 3)) + tremble)
            }
            if t < 0.62 { let x = (t - 0.5) / 0.12; return (x * x, 1.9 * (1 - x * x)) }
            let u = (t - 0.62) / 0.38
            return (1, 0.5 * exp(-3.5 * u) * abs(sin(2 * .pi * 1.5 * u)))
        case .comet:
            // Очень быстрый рывок с долгим торможением.
            return ((1 - pow(2, -10 * t)) / (1 - pow(2, -10)), 0)
        case .impact:
            // Разгон и удар о край, небольшая отдача назад.
            if t < 0.38 { let x = t / 0.38; return (x * x * x, 0) }
            let u = (t - 0.38) / 0.62
            return (1, 0.7 * sin(.pi * u) * exp(-3 * u))
        }
    }

    func origin(at t: Double, start: CGPoint, target: CGPoint, back: CGVector) -> CGPoint {
        let (a, k) = pose(t)
        return CGPoint(x: start.x + (target.x - start.x) * a + back.dx * k,
                       y: start.y + (target.y - start.y) * a + back.dy * k)
    }
}

/// «Показать» в настройках: окно настроек прилипает к левой половине выбранным стилем и через секунду возвращается.
enum SnapPreview {
    @discardableResult
    static func run(_ style: SnapStyle, log: ((String) -> Void)? = nil) -> Bool {
        guard let win = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
              let primary = NSScreen.screens.first else { return false }
        let fr = win.frame
        let ax = CGRect(x: fr.minX, y: primary.frame.maxY - fr.maxY, width: fr.width, height: fr.height)
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let w = AX.windows(of: pid).first(where: { el in
                  AX.frame(el).map { abs($0.minX - ax.minX) < 3 && abs($0.minY - ax.minY) < 3 && abs($0.width - ax.width) < 3 } ?? false
              }),
              let v = AX.visibleFrame(containing: ax) else { return false }
        let target = WindowLayout.leftHalf.rect(in: v, current: ax)
        let path = Snapping.magnetPath(for: .leftHalf, from: ax.origin, to: target, visible: v)
        MagnetMove.run(w, size: target.size, from: path.start, to: target.origin, back: path.back, style: style)
        DispatchQueue.main.asyncAfter(deadline: .now() + style.hapticDelay) { Haptics.tap() }
        let box = UncheckedAX(w)
        if let log {
            for ms in stride(from: 40, through: Int((style.duration + 0.2) * 1000), by: 40) {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) {
                    if let r = AX.frame(box.element) { log("snap \(style.rawValue) \(ms) мс: x=\(Int(r.minX)) y=\(Int(r.minY))") }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + style.duration + 1.1) {
            WindowAnimator.animate(box.element, from: AX.frame(box.element) ?? target, to: ax, duration: 0.3)
        }
        return true
    }
}

/// Прозрачный слой поверх экрана для эффектов прилипания: следы кометы и волна удара. Не ловит мышь.
final class SnapEffects {
    static let shared = SnapEffects()

    private var panel: NSPanel?
    private let model = SnapEffectsModel()
    private var hideWork: DispatchWorkItem?

    /// Все прямоугольники — в координатах AX (сверху слева от главного экрана).
    func play(_ style: SnapStyle, start: CGPoint, target: CGRect, back: CGVector, began: Date) {
        guard style == .comet || style == .impact else { return }
        let center = CGPoint(x: target.midX, y: target.midY)
        guard let primary = NSScreen.screens.first else { return }
        let primaryTop = primary.frame.maxY
        let screen = NSScreen.screens.first { s in
            let f = s.frame
            return CGRect(x: f.minX, y: primaryTop - f.maxY, width: f.width, height: f.height).contains(center)
        } ?? primary
        let sf = screen.frame
        let shift = CGPoint(x: -sf.minX, y: -(primaryTop - sf.maxY))
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(sf, display: false)
        model.run = SnapEffectsModel.Run(style: style,
                                         start: CGPoint(x: start.x + shift.x, y: start.y + shift.y),
                                         target: target.offsetBy(dx: shift.x, dy: shift.y),
                                         back: back, began: began, screen: CGSize(width: sf.width, height: sf.height))
        panel.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.model.run = nil
            self?.panel?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + style.duration + 0.7, execute: work)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: SnapEffectsView(model: model))
        host.sizingOptions = []
        p.contentView = host
        return p
    }
}

@Observable final class SnapEffectsModel {
    struct Run {
        let style: SnapStyle
        let start: CGPoint
        let target: CGRect
        let back: CGVector
        let began: Date
        let screen: CGSize
    }
    var run: Run?
}

struct SnapEffectsView: View {
    let model: SnapEffectsModel

    var body: some View {
        if let run = model.run {
            TimelineView(.animation) { tl in
                Canvas { ctx, _ in
                    let elapsed = tl.date.timeIntervalSince(run.began)
                    switch run.style {
                    case .comet: Self.comet(ctx, run, elapsed)
                    case .impact: Self.impact(ctx, run, elapsed)
                    default: break
                    }
                }
            }
            .allowsHitTesting(false)
        } else {
            Color.clear
        }
    }

    private static func rect(_ run: SnapEffectsModel.Run, _ t: Double) -> CGRect {
        let o = run.style.origin(at: t, start: run.start, target: run.target.origin, back: run.back)
        return CGRect(origin: o, size: run.target.size)
    }

    /// Комета: за окном тают полупрозрачные силуэты — где окно было мгновение назад. Под самим окном не рисуем.
    private static func comet(_ ctx: GraphicsContext, _ run: SnapEffectsModel.Run, _ elapsed: Double) {
        let d = run.style.duration
        let t = elapsed / d
        let now = rect(run, t).insetBy(dx: 2, dy: 2)
        var c = ctx
        var clip = Path(CGRect(x: -100, y: -100, width: run.screen.width + 200, height: run.screen.height + 200))
        clip.addPath(Path(roundedRect: now, cornerRadius: 10))
        c.clip(to: clip, style: FillStyle(eoFill: true))
        let tint = ModuleColor.windows.color
        let alphas: [Double] = [0.34, 0.25, 0.17, 0.1, 0.05]
        for (i, alpha) in alphas.enumerated() {
            let lag = Double(i + 1) * 0.07
            let r = rect(run, t - lag)
            guard hypot(r.minX - now.minX, r.minY - now.minY) > 3 else { continue }
            let shape = Path(roundedRect: r, cornerRadius: 12)
            c.fill(shape, with: .color(tint.opacity(alpha * 0.6)))
            c.stroke(shape, with: .color(tint.opacity(alpha * 1.4)), lineWidth: 1.5)
        }
    }

    /// Удар: окно врезается в край — по краю экрана разбегается светящаяся линия, от места удара — круги.
    private static func impact(_ ctx: GraphicsContext, _ run: SnapEffectsModel.Run, _ elapsed: Double) {
        let hitAt = run.style.duration * run.style.hit
        let p = (elapsed - hitAt) / 0.6
        guard p > 0, p < 1 else { return }
        let r = run.target
        // Край — с той стороны, куда окно летело (против отхода).
        let horizontal = abs(run.back.dx) >= abs(run.back.dy)
        // Линию сдвигаем на 3 pt внутрь, иначе половина свечения уходит за край экрана.
        let hit: CGPoint
        if horizontal {
            hit = CGPoint(x: run.back.dx > 0 ? r.minX + 3 : r.maxX - 3, y: r.midY)
        } else {
            hit = CGPoint(x: r.midX, y: run.back.dy > 0 ? r.minY + 3 : r.maxY - 3)
        }
        let tint = ModuleColor.windows.color
        let fade = pow(1 - p, 1.4)
        // Линия вдоль края: от размера окна до всего края.
        let span = horizontal ? run.screen.height : run.screen.width
        let half = (horizontal ? r.height : r.width) / 2 + span * 0.6 * (1 - pow(1 - p, 3))
        var line = Path()
        if horizontal {
            line.move(to: CGPoint(x: hit.x, y: hit.y - half))
            line.addLine(to: CGPoint(x: hit.x, y: hit.y + half))
        } else {
            line.move(to: CGPoint(x: hit.x - half, y: hit.y))
            line.addLine(to: CGPoint(x: hit.x + half, y: hit.y))
        }
        var glow = ctx
        glow.addFilter(.blur(radius: 8))
        glow.stroke(line, with: .color(tint.opacity(0.9 * fade)), style: StrokeStyle(lineWidth: 10, lineCap: .round))
        ctx.stroke(line, with: .color(Color.white.opacity(0.85 * fade)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        // Два круга от места удара, второй — с задержкой.
        for (i, delay) in [0.0, 0.18].enumerated() {
            let q = (p - delay) / (1 - delay)
            guard q > 0 else { continue }
            let radius = 24 + (1 - pow(1 - q, 2.2)) * 420
            let ring = Path(ellipseIn: CGRect(x: hit.x - radius, y: hit.y - radius, width: radius * 2, height: radius * 2))
            let w = i == 0 ? 4.0 : 2.5
            glow.stroke(ring, with: .color(tint.opacity(0.7 * pow(1 - q, 1.6))), lineWidth: w * 2)
            ctx.stroke(ring, with: .color(tint.opacity(0.9 * pow(1 - q, 1.6))), lineWidth: w)
        }
    }
}
