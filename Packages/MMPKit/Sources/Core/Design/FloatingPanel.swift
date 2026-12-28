import AppKit
import SwiftUI

/// Плавающая панель: полупрозрачный материал (по умолчанию тёмный), скругление, обводка 1 pt, тень.
/// Окно не анимируется — анимируется содержимое внутри него. На экране одновременно не больше одной панели.
public final class FloatingPanelController {
    nonisolated deinit {}
    public static private(set) var current: FloatingPanelController?

    private let panel: KeyablePanel
    private let state = PanelState()
    private var monitors: [Any] = []
    private var closeWork: DispatchWorkItem?
    public var onClose: (() -> Void)?
    /// Закрывать по Esc. Панель, у которой Esc значит что-то своё (очистить поиск), обрабатывает его сама.
    public var closesOnEscape = true

    public enum Anchor { case topCenter, topLeft, topRight, bottomLeft, bottomRight, center }

    /// Поля под тень вокруг содержимого.
    static let shadowMargin = NSEdgeInsets(top: 4, left: 40, bottom: 56, right: 40)

    private var themeBinder: ThemeWindowBinder?
    /// Следует выбранному виду всплывающих окон (`PanelStyle`).
    private let styled: Bool
    /// Содержимое создаётся при показе и убирается после закрытия: спрятанное дерево SwiftUI
    /// иначе живёт всю сессию, наблюдает модели и крутит свои `TimelineView` в невидимом окне.
    private let makeHost: () -> NSView
    private var hosted = false

    /// `themed` — панель следует выбранному оформлению (главное меню), `styled` — виду всплывающих окон
    /// (буфер); без обоих — всегда тёмная.
    public init<Content: View>(themed: Bool = false, styled: Bool = false, @ViewBuilder content: () -> Content) {
        self.styled = styled
        panel = KeyablePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // isFloatingPanel сам ставит уровень .floating — поэтому уровень задаём после.
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        let root = PanelChrome(state: state, themed: themed, styled: styled, content: content())
            .padding(EdgeInsets(top: Self.shadowMargin.top, leading: Self.shadowMargin.left,
                                bottom: Self.shadowMargin.bottom, trailing: Self.shadowMargin.right))
        makeHost = { NSHostingView(rootView: root) }
        if themed { themeBinder = ThemeWindowBinder(panel) { _, _ in } }
    }

    public var isVisible: Bool { panel.isVisible && state.visible }

    /// Номер окна панели — чтобы свои обработчики клавиш реагировали только на неё.
    public var windowNumber: Int { panel.windowNumber }
    public var isKey: Bool { panel.isKeyWindow }

    /// Показать панель так, чтобы верх содержимого был в `topCenter` (глобальные координаты).
    public func show(topCenter: NSPoint) { show(at: topCenter, anchor: .topCenter) }

    /// Показать панель в точке: по центру сверху, левым верхним углом или центром.
    public func show(at point: NSPoint, anchor: Anchor) {
        if let other = Self.current, other !== self { other.close() }
        Self.current = self
        closeWork?.cancel()
        lastPlace = (point, anchor)
        // Вид могли сменить с прошлого показа (или macOS стала светлой/тёмной).
        if styled { panel.appearance = PanelStyle.appearance }
        mount()
        state.onResize = { [weak self] in self?.relayout() }
        guard place(at: point, anchor: anchor) else { return }
        finishShow(anchor: anchor)
    }

    /// Содержимое выросло или сжалось (раскрыли список) — панель подстраивается, привязка остаётся на месте.
    private func relayout() {
        guard state.visible, hosted, let (point, anchor) = lastPlace, let host = panel.contentView else { return }
        guard abs(host.fittingSize.height - panel.frame.height) > 0.5 || abs(host.fittingSize.width - panel.frame.width) > 0.5 else { return }
        _ = place(at: point, anchor: anchor)
    }

    private var lastPlace: (NSPoint, Anchor)?

    /// Рамка панели по размеру содержимого в точке привязки (не вылезая за экран).
    @discardableResult
    private func place(at point: NSPoint, anchor: Anchor) -> Bool {
        guard let host = panel.contentView else { return false }
        let size = host.fittingSize
        let m = Self.shadowMargin
        var origin: NSPoint = switch anchor {
        case .topCenter: NSPoint(x: point.x - size.width / 2, y: point.y - size.height + m.top)
        case .topLeft: NSPoint(x: point.x - m.left, y: point.y - size.height + m.top)
        case .topRight: NSPoint(x: point.x - size.width + m.right, y: point.y - size.height + m.top)
        case .bottomLeft: NSPoint(x: point.x - m.left, y: point.y - m.bottom)
        case .bottomRight: NSPoint(x: point.x - size.width + m.right, y: point.y - m.bottom)
        case .center: NSPoint(x: point.x - size.width / 2, y: point.y - (size.height - m.top - m.bottom) / 2 - m.bottom)
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
            let vf = screen.visibleFrame
            origin.x = min(max(origin.x, vf.minX - m.left + 8), vf.maxX - size.width + m.right - 8)
            origin.y = min(max(origin.y, vf.minY - m.bottom + 8), vf.maxY - size.height + m.top)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        return true
    }

    private func finishShow(anchor: Anchor) {
        // Панель вырастает из той стороны, к которой привязана: из угла, сверху или из центра.
        state.growFrom = switch anchor {
        case .topCenter: .top
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        case .center: .center
        }
        panel.becomesKeyOnlyIfNeeded = false
        panel.makeKeyAndOrderFront(nil)
        // У неактивного приложения-агента панель может не стать ключевой — тогда набор с клавиатуры
        // уйдёт в чужое окно. В этом случае активируемся: панель по хоткею должна сразу принимать ввод.
        if !panel.isKeyWindow {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        }
        state.visible = true
        installMonitors()
    }

    public func close() {
        guard state.visible else { return }
        state.visible = false
        removeMonitors()
        if Self.current === self { Self.current = nil }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.panel.orderOut(nil)
            self.unmount()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        onClose?()
    }

    /// Новое содержимое — к показу; если панель ещё не успела убрать прошлое, оставляем его.
    private func mount() {
        guard !hosted else { return }
        state.visible = false
        panel.contentView = makeHost()
        hosted = true
    }

    private func unmount() {
        guard hosted, !state.visible else { return }
        panel.contentView = NSView()
        hosted = false
    }

    public func toggle(topCenter: NSPoint) {
        isVisible ? close() : show(topCenter: topCenter)
    }

    private func installMonitors() {
        removeMonitors()
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(m) }
        let panelNumber = panel.windowNumber
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            // Esc в панели закрывает её (если панель не обрабатывает Esc сама).
            guard event.windowNumber == panelNumber, event.keyCode == 53 else { return event }
            let closed = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.closesOnEscape else { return false }
                self.close()
                return true
            }
            return closed ? nil : event
        }) { monitors.append(m) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}

final class KeyablePanel: NSPanel {
    nonisolated deinit {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@Observable final class PanelState {
    nonisolated deinit {}
    var visible = false
    var growFrom: UnitPoint = .top
    /// Размер содержимого поменялся — панели пересчитать рамку.
    @ObservationIgnored var onResize: (() -> Void)?
}

struct PanelChrome<Content: View>: View {
    let state: PanelState
    let themed: Bool
    let styled: Bool
    let content: Content
    @AppStorage(AppTheme.key) private var themeRaw = AppTheme.island.rawValue
    @AppStorage(PanelStyle.key) private var panelRaw = PanelStyle.island.rawValue

    var body: some View {
        if themed {
            PanelSurface(state: state, content: content)
                .environment(\.themeStyle, (AppTheme(rawValue: themeRaw) ?? .island).style)
        } else if styled {
            // Светлое или тёмное задаёт окно, SwiftUI следует за ним.
            PanelSurface(state: state, content: content)
                .environment(\.themeStyle, (PanelStyle(rawValue: panelRaw) ?? .island).themeStyle)
        } else {
            PanelSurface(state: state, content: content)
                .environment(\.colorScheme, .dark)
        }
    }
}

private struct PanelSurface<Content: View>: View {
    let state: PanelState
    let content: Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.themeStyle) private var style

    var body: some View {
        let radius = style.systemControls ? 14 : Radius.panel
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        surface(shape)
            .overlay(shape.strokeBorder(contrast == .increased ? Color.primary.opacity(0.3)
                                        : (style.systemControls ? Color.primary.opacity(0.1) : Palette.panelBorder), lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.25), radius: 30, y: 24)
            .scaleEffect(state.visible ? 1 : 0.94, anchor: state.growFrom)
            .opacity(state.visible ? 1 : 0)
            // Закрытие быстрее открытия: система отвечает, пользователь уже ушёл дальше.
            .animation(state.visible ? Springs.panel : .easeOut(duration: 0.14), value: state.visible)
            .environment(\.panelVisible, state.visible)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                // Следующим проходом: AppKit должен успеть пересчитать fittingSize.
                DispatchQueue.main.async { state.onResize?() }
            }
    }

    @ViewBuilder private func surface(_ shape: RoundedRectangle) -> some View {
        if reduceTransparency {
            content.background(shape.fill(style.systemControls ? Color(nsColor: .windowBackgroundColor) : Palette.panelSolid))
        } else {
            switch style {
            case .island:
                content.background {
                    ZStack { VisualEffect(material: scheme == .dark ? .hudWindow : .popover); shape.fill(Palette.panel) }
                        .clipShape(shape)
                }
            case .basic, .native:
                content.background { VisualEffect(material: .menu).clipShape(shape) }
            case .glass:
                content.liquidGlass(in: shape)
            }
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) { nsView.material = material }
}

extension EnvironmentValues {
    /// Плавающая панель сейчас на экране — содержимое может включать живые замеры только пока это так.
    @Entry public var panelVisible: Bool = true
}
