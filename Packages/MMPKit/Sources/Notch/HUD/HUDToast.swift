import AppKit
import Core
import SwiftUI

/// Решает, где показать событие: в острове или тостом на экране под курсором.
final class HUDPresenter {
    nonisolated deinit {}
    private let toast = HUDToast()
    private let charge = ChargeOverlay()
    private var replayWork: DispatchWorkItem?

    func show(_ e: HUDEvent, for seconds: TimeInterval) {
        if e.mood != nil {
            // Зарядка показывается по-своему: тост и эффект на весь экран.
            guard let screen = NSScreen.underMouse else { return }
            toast.hide()
            charge.show(e, on: screen)
            return
        }
        let look = HUDLook.current
        ArtworkAccent.update(IslandController.current?.nowPlaying?.info)
        if look.form.inIsland, let w = IslandController.current?.window() {
            toast.hide()
            w.show(.wings(e.wings), for: seconds)
            return
        }
        guard let screen = NSScreen.underMouse else { return }
        toast.show(e, look: look.withoutIsland.fitting(e), on: screen, for: seconds)
        IslandController.current?.window(for: screen)?.echo(e, for: seconds)
    }

    /// Показать с начала: видимый тост сперва уходит, чтобы появление проиграло заново.
    func replay(_ e: HUDEvent, for seconds: TimeInterval) {
        replayWork?.cancel()
        if e.mood != nil { charge.close() }
        guard toast.isVisible else { return show(e, for: seconds) }
        toast.hide()
        let work = DispatchWorkItem { [weak self] in self?.show(e, for: seconds) }
        replayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    func hide() {
        replayWork?.cancel()
        toast.hide()
        charge.close()
    }
    var window: NSWindow? { charge.window ?? toast.window }
}

@Observable final class HUDToastModel {
    nonisolated deinit {}
    var visible = false
    var event = HUDEvent(kind: "", symbol: "speaker.fill", tint: .white)
    var look = HUDLook()
    /// Отступы от краёв окна до тоста.
    var insets = EdgeInsets()
}

/// Окно тоста: прозрачное, пропускает щелчки, размер не меняется — анимируется только содержимое.
/// Создаётся при первом показе; спрятанное ничего не рисует.
final class HUDToast {
    nonisolated deinit {}
    private var panel: NSPanel?
    private let model = HUDToastModel()
    private var hideWork: DispatchWorkItem?
    private var outWork: DispatchWorkItem?

    var window: NSWindow? { panel }
    var isVisible: Bool { model.visible }

    private static let size = NSSize(width: 560, height: 340)
    /// Ширина окна поперёк линии у края: сама линия и её свечение.
    private static let edgeDepth: CGFloat = 80

    func show(_ e: HUDEvent, look: HUDLook, on screen: NSScreen, for seconds: TimeInterval) {
        let panel = panel ?? makePanel()
        outWork?.cancel()
        hideWork?.cancel()
        let (frame, insets) = Self.place(look, on: screen)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        model.look = look
        model.insets = insets
        model.event = e
        panel.orderFrontRegardless()
        if !model.visible {
            withAnimation(look.arrival.animation) { model.visible = true }
        }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        guard model.visible else { return }
        withAnimation(HUDArrival.leaving) { model.visible = false }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.model.visible else { return }
            self.panel?.orderOut(nil)
        }
        outWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        // Выше Дока, строки меню и открытых меню: громкость меняют в любой момент.
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: HUDToastRoot(model: model))
        host.sizingOptions = []
        p.contentView = host
        CaptureExclusion.add(p)
        panel = p
        return p
    }

    /// Рамка окна и отступы тоста в нём.
    static func place(_ look: HUDLook, on s: NSScreen) -> (NSRect, EdgeInsets) {
        place(look, frame: s.frame, visible: s.visibleFrame, notch: s.safeAreaInsets.top)
    }

    static func place(_ look: HUDLook, frame f: NSRect, visible v: NSRect, notch: CGFloat) -> (NSRect, EdgeInsets) {
        if look.form == .edge {
            let d = edgeDepth
            let r = switch look.place.side {
            case .left: NSRect(x: f.minX, y: f.minY, width: d, height: f.height)
            case .right: NSRect(x: f.maxX - d, y: f.minY, width: d, height: f.height)
            case .top: NSRect(x: f.minX, y: f.maxY - d, width: f.width, height: d)
            default: NSRect(x: f.minX, y: f.minY, width: f.width, height: d)
            }
            return (r, EdgeInsets())
        }
        // Строка меню может быть скрыта — челку обходим всё равно.
        let top = max(f.maxY - v.maxY, notch) + 14
        // Снизу по центру — выше Дока, в том числе нашего (система о нём не знает); в углах он не мешает.
        let bottom = look.place == .bottom ? max(v.minY - f.minY + 24, 116) : v.minY - f.minY + 24
        let a = look.place.alignment
        let x = switch a.horizontal {
        case .leading: f.minX
        case .trailing: f.maxX - size.width
        default: (f.midX - size.width / 2).rounded()
        }
        let y = switch a.vertical {
        case .top: f.maxY - size.height
        case .bottom: f.minY
        default: (f.midY - size.height / 2).rounded()
        }
        return (NSRect(origin: NSPoint(x: x, y: y), size: size),
                EdgeInsets(top: a.vertical == .top ? top : 0, leading: a.horizontal == .leading ? v.minX - f.minX + 28 : 0,
                           bottom: a.vertical == .bottom ? bottom : 0, trailing: a.horizontal == .trailing ? f.maxX - v.maxX + 28 : 0))
    }
}

private struct HUDToastRoot: View {
    let model: HUDToastModel

    var body: some View {
        let look = model.look
        ZStack(alignment: look.place.alignment) {
            Color.clear
            if model.visible {
                Group {
                    if look.form == .edge {
                        HUDEdge(event: model.event, look: look)
                    } else {
                        HUDToastView(event: model.event, look: look)
                    }
                }
                .transition(look.arrival.transition(from: look.place.entry))
            }
        }
        // Отступ снаружи анимации: тост растёт из своей середины, а не из середины окна.
        .padding(model.insets)
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)
    }
}
