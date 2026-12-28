import AppKit
import Core
import SwiftUI

@Observable final class ChargeToastModel {
    nonisolated deinit {}
    var event = HUDEvent.charge(.plugged, percent: 50)
    var visible = false
    var start = Date()
    var style = ChargeStyle.pill
    var glow = HUDGlow.strong
    var place = ChargePlace.top
    var insets = EdgeInsets()
}

/// Показ зарядки: прозрачное окно на весь экран с эффектом и тостом. Живёт только во время показа.
final class ChargeOverlay {
    nonisolated deinit {}
    private var panel: NSPanel?
    private var effects: ChargeEffectView?
    private let model = ChargeToastModel()
    private var hideWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private(set) var shown: ChargeMood?
    private var island: IslandWindow?

    var window: NSWindow? { panel }

    func show(_ e: HUDEvent, on screen: NSScreen) {
        guard let mood = e.mood else { return }
        let prefs = ChargePrefs.current
        // Зарядка пошла, пока висит «Подключено», — меняем надпись, а не начинаем заново.
        if shown == mood, mood == .plugged, panel != nil {
            withAnimation(.easeOut(duration: 0.25)) { model.event = e }
            island?.show(.wings(wings(e)), for: mood.seconds)
            scheduleHide(after: mood.seconds)
            return
        }
        close()
        shown = mood
        let f = screen.frame
        let target = prefs.style == .stream ? IslandController.current?.window(for: screen) : nil
        let content = IslandContent.wings(wings(e))
        // Критический заряд — всегда в центре: его нельзя пропустить.
        let place = mood == .critical ? .center : prefs.place
        let top = max(f.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top) + 16
        let zone = target?.landing(for: content, on: f)
        let source: CGPoint = if let zone { CGPoint(x: (zone.left + zone.right) / 2, y: zone.y + 14) } else {
            switch place {
            case .top: CGPoint(x: f.width / 2, y: top + 50)
            case .center: CGPoint(x: f.width / 2, y: f.height / 2)
            case .bottom: CGPoint(x: f.width / 2, y: f.height - 190)
            }
        }

        let p = makePanel(f)
        let view = ChargeEffectView(frame: NSRect(origin: .zero, size: f.size))
        let box = NSView(frame: view.frame)
        box.addSubview(view)
        if target == nil {
            model.event = e
            model.style = prefs.style
            model.glow = HUDLook.current.glow
            model.place = place
            model.insets = EdgeInsets(top: place == .top ? top : 0, leading: 0, bottom: place == .bottom ? 120 : 0, trailing: 0)
            model.start = Date()
            let host = NSHostingView(rootView: ChargeToastRoot(model: model))
            host.sizingOptions = []
            // Тосту хватает полосы посередине — весь экран SwiftUI не нужен.
            let size = NSSize(width: min(720, f.width), height: min(460, f.height))
            let y = switch place {
            case .top: f.height - size.height
            case .center: (f.height - size.height) / 2
            case .bottom: CGFloat(0)
            }
            host.frame = NSRect(x: (f.width - size.width) / 2, y: y, width: size.width, height: size.height)
            box.addSubview(host)
        }
        p.contentView = box
        effects = view
        panel = p
        p.orderFrontRegardless()
        view.play(prefs.effect, mood: mood, source: source, stream: zone)
        if let target {
            island = target
            target.show(content, for: mood.seconds)
            if mood == .critical { target.model.jelly &+= 1 }
        } else {
            IslandController.current?.window(for: screen)?.echo(e, for: mood.seconds)
            withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) { model.visible = true }
        }
        scheduleHide(after: mood.seconds)
    }

    /// Крылья с уровнем по кромке острова.
    private func wings(_ e: HUDEvent) -> Wings {
        var w = e.wings
        w.rim = e.battery.map { Double($0) / 100 }
        return w
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideWork?.cancel()
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeIn(duration: 0.22)) { self.model.visible = false }
            let end = DispatchWorkItem { [weak self] in self?.close() }
            self.closeWork = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: end)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func close() {
        hideWork?.cancel()
        closeWork?.cancel()
        effects?.clear()
        effects = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        island = nil
        model.visible = false
        shown = nil
    }

    private func makePanel(_ frame: NSRect) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        p.setFrame(frame, display: false)
        CaptureExclusion.add(p)
        return p
    }
}

private struct ChargeToastRoot: View {
    let model: ChargeToastModel

    var body: some View {
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ZStack(alignment: model.place == .top ? .top : model.place == .center ? .center : .bottom) {
            Color.clear
            if model.visible {
                ChargeToastView(event: model.event, style: model.style, glow: model.glow, start: model.start, frozen: calm ? 1.6 : nil)
                    .transition(calm ? .opacity : ChargeToastRoot.entry(model.place))
            }
        }
        .padding(model.insets)
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }

    /// Сверху и снизу тост влетает из-за края, в центре — вырастает.
    private static func entry(_ place: ChargePlace) -> AnyTransition {
        let dy: CGFloat = place == .top ? -110 : place == .bottom ? 110 : 0
        let shift = AnyTransition.offset(y: dy).combined(with: .scale(scale: place == .center ? 0.6 : 0.85)).combined(with: .opacity)
        return .asymmetric(insertion: shift, removal: place == .center ? .scale(scale: 0.9).combined(with: .opacity) : .offset(y: dy).combined(with: .opacity))
    }
}
