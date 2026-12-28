import AppKit
import ApplicationServices
import Core
import KeyboardShortcuts
import os

/// Раскладка окна: доля видимой области экрана.
enum WindowLayout: String, CaseIterable, Identifiable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
    case maximize, center, restore
    case nextDisplay, previousDisplay

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftHalf: String(localized: "Левая половина")
        case .rightHalf: String(localized: "Правая половина")
        case .topHalf: String(localized: "Верхняя половина")
        case .bottomHalf: String(localized: "Нижняя половина")
        case .topLeft: String(localized: "Левая верхняя четверть")
        case .topRight: String(localized: "Правая верхняя четверть")
        case .bottomLeft: String(localized: "Левая нижняя четверть")
        case .bottomRight: String(localized: "Правая нижняя четверть")
        case .leftThird: String(localized: "Левая треть")
        case .centerThird: String(localized: "Средняя треть")
        case .rightThird: String(localized: "Правая треть")
        case .leftTwoThirds: String(localized: "Левые две трети")
        case .rightTwoThirds: String(localized: "Правые две трети")
        case .maximize: String(localized: "На весь экран")
        case .center: String(localized: "По центру")
        case .restore: String(localized: "Прежний размер")
        case .nextDisplay: String(localized: "На следующий монитор")
        case .previousDisplay: String(localized: "На предыдущий монитор")
        }
    }

    var symbol: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .topLeft: "square.tophalf.filled"
        case .topRight: "square.tophalf.filled"
        case .bottomLeft: "square.bottomhalf.filled"
        case .bottomRight: "square.bottomhalf.filled"
        case .leftThird, .centerThird, .rightThird: "rectangle.split.3x1"
        case .leftTwoThirds, .rightTwoThirds: "rectangle.split.2x1"
        case .maximize: "arrow.up.left.and.arrow.down.right"
        case .center: "rectangle.center.inset.filled"
        case .restore: "arrow.uturn.backward"
        case .nextDisplay: "rectangle.portrait.arrowtriangle.2.outward"
        case .previousDisplay: "rectangle.portrait.arrowtriangle.2.inward"
        }
    }

    var shortcutName: KeyboardShortcuts.Name {
        KeyboardShortcuts.Name("windows.\(rawValue)", default: defaultShortcut)
    }

    /// По умолчанию ⌃⌥ + стрелки/буквы; на соседний монитор — ⌃⌥⌘ + стрелки.
    var defaultShortcut: KeyboardShortcuts.Shortcut? {
        let co: NSEvent.ModifierFlags = [.control, .option]
        switch self {
        case .leftHalf: return .init(.leftArrow, modifiers: co)
        case .rightHalf: return .init(.rightArrow, modifiers: co)
        case .topHalf: return .init(.upArrow, modifiers: co)
        case .bottomHalf: return .init(.downArrow, modifiers: co)
        case .topLeft: return .init(.u, modifiers: co)
        case .topRight: return .init(.i, modifiers: co)
        case .bottomLeft: return .init(.j, modifiers: co)
        case .bottomRight: return .init(.k, modifiers: co)
        case .leftThird: return .init(.d, modifiers: co)
        case .centerThird: return .init(.f, modifiers: co)
        case .rightThird: return .init(.g, modifiers: co)
        case .leftTwoThirds: return .init(.e, modifiers: co)
        case .rightTwoThirds: return .init(.t, modifiers: co)
        case .maximize: return .init(.return, modifiers: co)
        case .center: return .init(.c, modifiers: co)
        case .restore: return .init(.delete, modifiers: co)
        case .nextDisplay: return .init(.rightArrow, modifiers: [.control, .option, .command])
        case .previousDisplay: return .init(.leftArrow, modifiers: [.control, .option, .command])
        }
    }

    /// Группы для настроек.
    static let groups: [(String, [WindowLayout])] = [
        (String(localized: "Половины"), [.leftHalf, .rightHalf, .topHalf, .bottomHalf]),
        (String(localized: "Четверти"), [.topLeft, .topRight, .bottomLeft, .bottomRight]),
        (String(localized: "Трети"), [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds]),
        (String(localized: "Прочее"), [.maximize, .center, .restore, .nextDisplay, .previousDisplay]),
    ]

    /// Рамка в видимой области `v` (координаты AX). Для половин — доля `fraction` (½, ⅔, ⅓ при повторном нажатии).
    func rect(in v: CGRect, current: CGRect, fraction: CGFloat = 0.5) -> CGRect {
        let gap: CGFloat = 0
        switch self {
        case .leftHalf: return CGRect(x: v.minX, y: v.minY, width: v.width * fraction - gap, height: v.height)
        case .rightHalf: return CGRect(x: v.maxX - v.width * fraction, y: v.minY, width: v.width * fraction, height: v.height)
        case .topHalf: return CGRect(x: v.minX, y: v.minY, width: v.width, height: v.height * fraction)
        case .bottomHalf: return CGRect(x: v.minX, y: v.maxY - v.height * fraction, width: v.width, height: v.height * fraction)
        case .topLeft: return CGRect(x: v.minX, y: v.minY, width: v.width / 2, height: v.height / 2)
        case .topRight: return CGRect(x: v.midX, y: v.minY, width: v.width / 2, height: v.height / 2)
        case .bottomLeft: return CGRect(x: v.minX, y: v.midY, width: v.width / 2, height: v.height / 2)
        case .bottomRight: return CGRect(x: v.midX, y: v.midY, width: v.width / 2, height: v.height / 2)
        case .leftThird: return CGRect(x: v.minX, y: v.minY, width: v.width / 3, height: v.height)
        case .centerThird: return CGRect(x: v.minX + v.width / 3, y: v.minY, width: v.width / 3, height: v.height)
        case .rightThird: return CGRect(x: v.maxX - v.width / 3, y: v.minY, width: v.width / 3, height: v.height)
        case .leftTwoThirds: return CGRect(x: v.minX, y: v.minY, width: v.width * 2 / 3, height: v.height)
        case .rightTwoThirds: return CGRect(x: v.maxX - v.width * 2 / 3, y: v.minY, width: v.width * 2 / 3, height: v.height)
        case .maximize: return v
        case .center:
            let w = min(current.width, v.width), h = min(current.height, v.height)
            return CGRect(x: v.midX - w / 2, y: v.midY - h / 2, width: w, height: h)
        case .restore, .nextDisplay, .previousDisplay: return current
        }
    }

    /// Половины при повторном нажатии перебирают ½ → ⅔ → ⅓.
    var cycles: Bool { [.leftHalf, .rightHalf, .topHalf, .bottomHalf].contains(self) }
}

/// Раскладки окон: применение к окну в фокусе, история рамок для «Прежний размер»,
/// перебор долей при повторном нажатии, перенос на соседний монитор.
final class LayoutEngine {
    nonisolated deinit {}
    static let shared = LayoutEngine()
    private var history: [(window: AXUIElement, frame: CGRect)] = []
    /// Последняя рамка, которую окну поставили мы (раскладка, прилипание, перенос), — фактическая,
    /// после поправок приложения. Пока окно в ней, исходная рамка в истории остаётся прежней.
    private var placed: [(window: AXUIElement, frame: CGRect)] = []
    /// Последняя раскладка: какое окно, какая доля, когда — только для перебора долей. Узнаём по окну,
    /// а не по рамке: приложения ужимают окна по своим минимумам, и рамка может не совпасть с заказанной.
    private var last: (window: AXUIElement, layout: WindowLayout, step: Int, at: Date)?
    var log = Log.logger("windows")

    static let fractions: [CGFloat] = [0.5, 2.0 / 3.0, 1.0 / 3.0]

    func focusedWindow() -> AXUIElement? {
        guard let app = AX.element(AX.systemWide, kAXFocusedApplicationAttribute) else { return nil }
        return AX.element(app, kAXFocusedWindowAttribute) ?? AX.element(app, kAXMainWindowAttribute)
    }

    /// Применить раскладку к окну в фокусе.
    func apply(_ layout: WindowLayout) {
        guard let w = focusedWindow(), let f = AX.frame(w) else { return }
        apply(layout, to: w, from: f)
    }

    func apply(_ layout: WindowLayout, to w: AXUIElement, from f: CGRect) {
        // Окно ещё едет после прошлой раскладки — считаем от рамки, куда оно едет, а анимацию ведём от текущей.
        let current = WindowMotion.target(of: w) ?? f
        switch layout {
        case .restore:
            guard let i = history.lastIndex(where: { CFEqual($0.window, w) }) else { return }
            WindowAnimator.animate(w, from: f, to: history[i].frame)
            history.remove(at: i)
            placed.removeAll { CFEqual($0.window, w) }
            last = nil
            return
        case .nextDisplay, .previousDisplay:
            move(w, from: f, current: current, forward: layout == .nextDisplay)
            return
        default: break
        }
        guard let v = AX.visibleFrame(containing: current) else { return }
        var step = 0
        if layout.cycles, let last, CFEqual(last.window, w), last.layout == layout, Date().timeIntervalSince(last.at) < 4 {
            step = (last.step + 1) % Self.fractions.count
        }
        let target = layout.rect(in: v, current: current, fraction: Self.fractions[step]).integral
        remember(w, current)
        WindowAnimator.animate(w, from: f, to: target, done: track(w, target))
        last = (w, layout, step, Date())
        log.info("Окна: раскладка \(layout.rawValue, privacy: .public)")
    }

    /// Запомнить рамку до первой раскладки: пока окно стоит там, куда его поставили мы (или едет туда),
    /// исходную рамку не трогаем. Окно сдвинули руками — исходной становится новая рамка.
    func remember(_ w: AXUIElement, _ f: CGRect) {
        if history.contains(where: { CFEqual($0.window, w) }),
           WindowMotion.target(of: w) != nil
            || placed.contains(where: { CFEqual($0.window, w) && Self.close($0.frame, f) }) { return }
        history.removeAll { CFEqual($0.window, w) }
        history.append((w, f))
        if history.count > 60 { history.removeFirst() }
    }

    /// Окну поставили рамку `target`: запомнить её сразу, а в конце анимации — фактическую.
    func track(_ w: AXUIElement, _ target: CGRect) -> @MainActor @Sendable (CGRect?) -> Void {
        setPlaced(w, target)
        let box = UncheckedAX(w)
        return { [weak self] actual in self?.setPlaced(box.element, actual ?? target) }
    }

    private func setPlaced(_ w: AXUIElement, _ r: CGRect) {
        placed.removeAll { CFEqual($0.window, w) }
        placed.append((w, r))
        if placed.count > 60 { placed.removeFirst() }
    }

    /// Перенести окно на соседний экран, сохранив долю и положение.
    private func move(_ w: AXUIElement, from actual: CGRect, current f: CGRect, forward: Bool) {
        let screens = NSScreen.screens
        guard screens.count > 1, let primary = screens.first, let current = AX.visibleFrame(containing: f) else { return }
        let frames = screens.map { s -> CGRect in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: primary.frame.maxY - v.maxY, width: v.width, height: v.height)
        }.sorted { $0.minX < $1.minX }
        guard let i = frames.firstIndex(where: { $0.intersects(current) && abs($0.minX - current.minX) < 2 }) else { return }
        let next = frames[(i + (forward ? 1 : frames.count - 1)) % frames.count]
        let rx = (f.minX - current.minX) / current.width, ry = (f.minY - current.minY) / current.height
        let rw = f.width / current.width, rh = f.height / current.height
        let target = CGRect(x: next.minX + rx * next.width, y: next.minY + ry * next.height,
                            width: rw * next.width, height: rh * next.height).integral
        WindowAnimator.animate(w, from: actual, to: target, done: track(w, target))
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 12 && abs(a.minY - b.minY) < 12 && abs(a.width - b.width) < 20 && abs(a.height - b.height) < 20
    }
}
