import AppKit
import SwiftUI

/// Плавающая панель: тёмный полупрозрачный материал, скругление 20, обводка 1 pt, тень.
/// Окно не анимируется — анимируется содержимое внутри него. На экране одновременно не больше одной панели.
public final class FloatingPanelController {
    public static private(set) var current: FloatingPanelController?

    private let panel: KeyablePanel
    private let state = PanelState()
    private var monitors: [Any] = []
    private var closeWork: DispatchWorkItem?
    public var onClose: (() -> Void)?

    /// Поля под тень вокруг содержимого.
    static let shadowMargin = NSEdgeInsets(top: 4, left: 40, bottom: 56, right: 40)

    public init<Content: View>(@ViewBuilder content: () -> Content) {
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
        let root = PanelChrome(state: state, content: content())
            .padding(EdgeInsets(top: Self.shadowMargin.top, leading: Self.shadowMargin.left,
                                bottom: Self.shadowMargin.bottom, trailing: Self.shadowMargin.right))
        panel.contentView = NSHostingView(rootView: root)
    }

    public var isVisible: Bool { panel.isVisible && state.visible }

    /// Показать панель так, чтобы верх содержимого был в `topCenter` (глобальные координаты).
    public func show(topCenter: NSPoint) {
        if let other = Self.current, other !== self { other.close() }
        Self.current = self
        closeWork?.cancel()
        guard let host = panel.contentView else { return }
        let size = host.fittingSize
        var origin = NSPoint(x: topCenter.x - size.width / 2,
                             y: topCenter.y - size.height + Self.shadowMargin.top)
        // Не вылезать за края экрана.
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(topCenter) }) ?? NSScreen.main {
            let vf = screen.frame
            origin.x = min(max(origin.x, vf.minX - Self.shadowMargin.left + 8),
                           vf.maxX - size.width + Self.shadowMargin.right - 8)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        state.visible = true
        installMonitors()
    }

    public func close() {
        guard state.visible else { return }
        state.visible = false
        removeMonitors()
        if Self.current === self { Self.current = nil }
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        onClose?()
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
            // Esc в панели закрывает её.
            guard event.windowNumber == panelNumber, event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.close() }
            return nil
        }) { monitors.append(m) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@Observable final class PanelState {
    var visible = false
}

struct PanelChrome<Content: View>: View {
    let state: PanelState
    let content: Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        content
            .background {
                if reduceTransparency {
                    shape.fill(Palette.panelSolid)
                } else {
                    ZStack { VisualEffect(); shape.fill(Palette.panel) }.clipShape(shape)
                }
            }
            .overlay(shape.strokeBorder(contrast == .increased ? Color.white.opacity(0.3) : Palette.panelBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 30, y: 24)
            .scaleEffect(state.visible ? 1 : 0.94, anchor: .top)
            .opacity(state.visible ? 1 : 0)
            .animation(Springs.panel, value: state.visible)
            .environment(\.colorScheme, .dark)
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
