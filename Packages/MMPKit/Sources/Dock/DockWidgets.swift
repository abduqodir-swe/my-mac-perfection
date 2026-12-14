import AppKit
import Core
import SwiftUI

/// Все виджеты, которые можно поставить в Док: свои и чужие из `DockExtras`, плюс виджеты острова
/// со сводкой (модули, которые знают только остров), — у них лицо берётся из сводки.
enum DockCatalog {
    static var all: [DockExtras.Widget] { DockExtras.shared.widgets + bridged }

    static func widget(_ id: String) -> DockExtras.Widget? {
        DockExtras.shared.widget(id) ?? bridged.first { $0.id == id }
    }

    private static var bridged: [DockExtras.Widget] {
        IslandExtras.shared.widgets.compactMap { w in
            guard let glance = w.glance, DockExtras.shared.widget(w.id) == nil else { return nil }
            let size = CGSize(width: 320, height: 150)
            return DockExtras.Widget(
                id: w.id, title: w.title, symbol: w.symbol, tint: w.tint, group: .mac, cardSize: size,
                tap: w.tap, watch: w.watch,
                face: {
                    let g = glance()
                    return .init(symbol: w.symbol, tint: w.tint, value: g.value, label: w.title, progress: g.progress)
                },
                card: { AnyView(w.view(size)) })
        }
    }
}

/// Лицо виджета в полосе: значок или кольцо, значение и подпись. Щелчок — быстрое действие,
/// нажать и подержать — карточка.
struct DockWidgetFace: View {
    @Bindable var model: DockModel
    let id: String
    let actions: DockActions

    @State private var pressed = false
    @State private var held = false
    @State private var holdWork: DispatchWorkItem?

    var body: some View {
        let t = CGFloat(model.tile)
        let open = model.cardOpen == id
        Group {
            if let w = DockCatalog.widget(id) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    content(w.face(), t: t)
                }
            } else {
                Color.clear
            }
        }
        .frame(width: model.widgetWidth, height: t)
        .background(
            RoundedRectangle(cornerRadius: t * 0.27, style: .continuous)
                .fill(Color.white.opacity(open ? 0.2 : (pressed ? 0.15 : 0.09)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: t * 0.27, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .scaleEffect(pressed && !held ? 0.95 : 1)
        .animation(.spring(duration: 0.22), value: pressed)
        .contentShape(Rectangle())
        .gesture(press)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.widgetFrames[id] = $0 }
    }

    private func content(_ f: DockExtras.Face, t: CGFloat) -> some View {
        HStack(spacing: t * 0.16) {
            badge(f, d: t * 0.64)
            VStack(alignment: .leading, spacing: 0) {
                Text(f.value)
                    .font(.system(size: t * 0.27, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Text(f.label)
                    .font(.system(size: t * 0.19, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, t * 0.16)
    }

    @ViewBuilder private func badge(_ f: DockExtras.Face, d: CGFloat) -> some View {
        if let img = f.image {
            Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                .frame(width: d, height: d)
                .clipShape(RoundedRectangle(cornerRadius: d * 0.24, style: .continuous))
        } else {
            ZStack {
                Circle().fill(f.tint.opacity(f.active ? 0.28 : 0.18))
                if let p = f.progress {
                    Circle().stroke(f.tint.opacity(0.22), lineWidth: 2.5).padding(1.5)
                    Circle().trim(from: 0, to: min(max(p, 0), 1))
                        .stroke(f.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1.5)
                }
                Image(systemName: f.symbol)
                    .font(.system(size: d * 0.4, weight: .semibold))
                    .foregroundStyle(f.tint)
            }
            .frame(width: d, height: d)
        }
    }

    /// Нажатие: отпустил быстро — быстрое действие; подержал — карточка открывается, не дожидаясь отпускания.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !pressed else { return }
                pressed = true
                let work = DispatchWorkItem {
                    held = true
                    actions.widgetHold(id)
                }
                holdWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
            }
            .onEnded { _ in
                holdWork?.cancel()
                holdWork = nil
                if !held { actions.widgetTap(id) }
                pressed = false
                held = false
            }
    }
}

// MARK: Карточка

/// Карточка виджета над Доком: своё окно, может принимать клавиатуру (калькулятор), не активируя приложение.
/// Закрывается щелчком мимо, Esc или повторным щелчком по виджету.
final class DockCardController {
    private let model: DockModel
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private let state = CardState()
    /// Только что закрыли щелчком по этому же виджету — его щелчок не должен открыть карточку снова.
    private(set) var justClosed: (id: String, at: Date)?
    var onClose: (() -> Void)?

    init(model: DockModel) { self.model = model }

    var isOpen: Bool { panel != nil }

    func open(_ w: DockExtras.Widget, from dock: NSWindow) {
        close(animated: false)
        guard let card = w.card, let screen = dock.screen ?? NSScreen.screens.first else { return }
        let pad: CGFloat = 14, header: CGFloat = 30, margin: CGFloat = 24
        let size = NSSize(width: w.cardSize.width + 2 * pad + 2 * margin,
                          height: w.cardSize.height + 2 * pad + header + 2 * margin)
        let face = model.widgetFrames[w.id] ?? .zero
        // Рамка лица — в координатах окна Дока сверху вниз; переводим в экранные.
        let midX = dock.frame.minX + face.midX
        let top = dock.frame.maxY - face.minY
        var x = midX - size.width / 2
        x = min(max(x, screen.frame.minX + 4), screen.frame.maxX - size.width - 4)
        let rect = NSRect(x: x, y: top + 10 - margin, width: size.width, height: size.height)
        // Точка роста — над виджетом, внутри карточки.
        state.anchor = UnitPoint(x: (midX - x) / size.width, y: 1)

        let p = CardPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: dock.level.rawValue + 1)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: CardView(widget: w, content: card, state: state, pad: pad, header: header)
            .padding(margin))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        model.cardOpen = w.id
        state.visible = false
        p.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [state] in
            withAnimation(.spring(duration: 0.34, bounce: 0.18)) { state.visible = true }
        }
        DockExtras.shared.closeCard = { [weak self] in self?.close() }

        let down: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: down, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: down.union(.keyDown), handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                if e.type == .keyDown {
                    if e.keyCode == 53 { self.close() }
                } else if e.window !== panel {
                    self.close()
                }
            }
            return e
        }) { monitors.append(l) }
    }

    func close(animated: Bool = true) {
        guard let p = panel else { return }
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        if let id = model.cardOpen { justClosed = (id, Date()) }
        panel = nil
        model.cardOpen = nil
        DockExtras.shared.closeCard = {}
        if animated {
            withAnimation(.easeIn(duration: 0.14)) { state.visible = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { p.orderOut(nil) }
        } else {
            p.orderOut(nil)
        }
        onClose?()
    }
}

@Observable final class CardState {
    var visible = false
    var anchor = UnitPoint.bottom
}

private struct CardView: View {
    let widget: DockExtras.Widget
    let content: () -> AnyView
    let state: CardState
    let pad: CGFloat
    let header: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: widget.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(widget.tint)
                Text(widget.title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .frame(height: header, alignment: .top)
            content()
                .frame(width: widget.cardSize.width, height: widget.cardSize.height, alignment: .top)
        }
        .padding(pad)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.black.opacity(0.35))
                .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
        }
        .scaleEffect(state.visible ? 1 : 0.3, anchor: state.anchor)
        .opacity(state.visible ? 1 : 0)
        .environment(\.colorScheme, .dark)
    }
}

private final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
