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
    /// Лицо в карточке стопки, а не в полосе.
    var inStack = false
    /// Только значок (Док сбоку).
    var compact = false

    @State private var pressed = false
    @State private var held = false
    @State private var dragging = false
    @State private var offset: CGSize = .zero
    @State private var holdWork: DispatchWorkItem?

    var body: some View {
        let t = CGFloat(model.tile)
        let open = model.cardOpen == id
        Group {
            if let w = DockCatalog.widget(id) {
                // Раз в секунду, пока лицо видно: спрятанный Док и спящий Mac лица не перерисовывают.
                TimelineView(FaceTick(paused: !model.active || !(inStack || model.visible))) { _ in
                    if compact {
                        badge(w.face(), d: t * 0.7)
                    } else {
                        content(w.face(), t: t)
                    }
                }
            } else {
                Color.clear
            }
        }
        .frame(width: compact ? t : model.widgetWidth, height: t)
        .background(
            RoundedRectangle(cornerRadius: t * 0.27, style: .continuous)
                .fill(Color.white.opacity(open ? 0.2 : (pressed ? 0.15 : 0.09)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: t * 0.27, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .scaleEffect(dragging ? 1.04 : (pressed && !held ? 0.95 : 1))
        .shadow(color: .black.opacity(dragging ? 0.35 : 0), radius: 10, y: 4)
        .offset(offset)
        .zIndex(dragging ? 2 : 0)
        .animation(.spring(duration: 0.22), value: pressed)
        .contentShape(Rectangle())
        .gesture(press)
        .contextMenu { menu }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in
            if !inStack { model.widgetFrames[id] = r }
        }
    }

    @ViewBuilder private var menu: some View {
        if DockCatalog.widget(id)?.card != nil {
            Button(String(localized: "Открыть карточку")) { actions.widgetHold(id) }
        }
        if model.inlineWidgets.contains(id) {
            Button(String(localized: "Вернуть к виджетам")) { model.returnWidgetToGroup(id) }
        } else {
            Button(String(localized: "Поставить среди значков")) { model.placeWidgetInline(id, before: nil) }
        }
        if model.overflow == .stack, !model.inlineWidgets.contains(id) {
            if inStack {
                Button(String(localized: "Поставить в Док")) {
                    model.moveWidget(id, before: model.shownWidgets.first)
                }
            } else if model.control != nil {
                Button(String(localized: "Убрать в стопку")) { model.moveWidget(id, before: nil) }
            }
        }
        Divider()
        Button(String(localized: "Убрать из Дока")) { actions.removeWidget(id) }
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
            .onChanged { v in
                if pressed, !held, !dragging, hypot(v.translation.width, v.translation.height) > 8 {
                    // Сдвинули — это перетаскивание, а не нажатие.
                    holdWork?.cancel()
                    holdWork = nil
                    dragging = true
                }
                if dragging {
                    offset = v.translation
                    if !inStack { model.widgetDrag = (id, v.translation.width, v.translation.height) }
                    return
                }
                guard !pressed else { return }
                pressed = true
                let work = DispatchWorkItem {
                    held = true
                    actions.widgetHold(id)
                }
                holdWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
            }
            .onEnded { v in
                holdWork?.cancel()
                holdWork = nil
                if dragging {
                    let p = NSEvent.mouseLocation
                    if inStack {
                        if !actions.dropFromStack(id, at: p) { withAnimation(.spring(duration: 0.3)) { offset = .zero } }
                    } else {
                        actions.widgetDragEnded(id, to: p, up: model.away(v.translation) > CGFloat(model.tile))
                    }
                    withAnimation(.spring(duration: 0.3)) { offset = .zero }
                } else if !held {
                    actions.widgetTap(id)
                }
                pressed = false
                held = false
                dragging = false
            }
    }
}

/// Расписание лиц: раз в секунду, а на паузе — ни одного обновления (свежие данные — при показе).
private nonisolated struct FaceTick: TimelineSchedule {
    let paused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(date: paused ? nil : startDate)
    }

    nonisolated struct Entries: Sequence, IteratorProtocol {
        var date: Date?

        mutating func next() -> Date? {
            guard let d = date else { return nil }
            date = d.addingTimeInterval(1)
            return d
        }
    }
}

// MARK: Карточка

/// Карточка виджета над Доком: своё окно, может принимать клавиатуру (калькулятор), не активируя приложение.
/// Закрывается щелчком мимо, Esc или повторным щелчком по виджету.
final class DockCardController {
    nonisolated deinit {}
    private let model: DockModel
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private let state = CardState()
    /// Только что закрыли щелчком по этому же виджету — его щелчок не должен открыть карточку снова.
    private(set) var justClosed: (id: String, at: Date)?
    var onClose: (() -> Void)?

    init(model: DockModel) { self.model = model }

    var isOpen: Bool { panel != nil }

    func open(_ w: DockExtras.Widget, from dock: NSWindow, anchor: String? = nil) {
        close(animated: false)
        guard let card = w.card, let screen = dock.screen ?? NSScreen.screens.first else { return }
        let pad: CGFloat = 14, header: CGFloat = 30, margin: CGFloat = 24
        let size = NSSize(width: w.cardSize.width + 2 * pad + 2 * margin,
                          height: w.cardSize.height + 2 * pad + header + 2 * margin)
        let face = model.widgetFrames[anchor ?? w.id] ?? model.widgetFrames[w.id] ?? .zero
        // Рамка лица — в координатах окна Дока сверху вниз; переводим в экранные.
        let f = screen.visibleFrame
        let rect: NSRect
        switch model.position {
        case .bottom:
            let midX = dock.frame.minX + face.midX
            let top = dock.frame.maxY - face.minY
            let x = min(max(midX - size.width / 2, screen.frame.minX + 4), screen.frame.maxX - size.width - 4)
            rect = NSRect(x: x, y: top + 10 - margin, width: size.width, height: size.height)
            // Точка роста — над виджетом, внутри карточки.
            state.anchor = UnitPoint(x: (midX - x) / size.width, y: 1)
        case .left, .right:
            let midY = dock.frame.maxY - face.midY
            let y = min(max(midY - size.height / 2, f.minY + 4), f.maxY - size.height - 4)
            let left = model.position == .left
            let x = left ? dock.frame.minX + face.maxX + 10 - margin : dock.frame.minX + face.minX - 10 - size.width + margin
            rect = NSRect(x: x, y: y, width: size.width, height: size.height)
            state.anchor = UnitPoint(x: left ? 0 : 1, y: 1 - (midY - y) / size.height)
        }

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
    nonisolated deinit {}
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
    nonisolated deinit {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Кнопка в конце ряда виджетов: листание (стрелка и точки страниц) или стопка (+N).
struct DockControlButton: View {
    @Bindable var model: DockModel
    let actions: DockActions
    @State private var pressed = false

    var body: some View {
        let t = CGFloat(model.tile)
        Group {
            switch model.control {
            case .pager(let pages, let page):
                VStack(spacing: t * 0.12) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: t * 0.26, weight: .bold))
                    HStack(spacing: 3) {
                        ForEach(0..<min(pages, 5), id: \.self) { i in
                            Circle().fill(Color.primary.opacity(i == page ? 0.9 : 0.3)).frame(width: 4, height: 4)
                        }
                    }
                }
            case .stack(let n):
                ZStack {
                    RoundedRectangle(cornerRadius: t * 0.22, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: t * 0.62, height: t * 0.62)
                        .offset(x: -t * 0.07, y: -t * 0.07)
                    RoundedRectangle(cornerRadius: t * 0.22, style: .continuous)
                        .fill(Color.white.opacity(model.cardOpen == "dock.stack" ? 0.28 : 0.16))
                        .frame(width: t * 0.62, height: t * 0.62)
                        .offset(x: t * 0.05, y: t * 0.05)
                    Text("+\(n)")
                        .font(.system(size: t * 0.24, weight: .semibold, design: .rounded))
                        .offset(x: t * 0.05, y: t * 0.05)
                }
            case nil:
                EmptyView()
            }
        }
        .foregroundStyle(.primary)
        .frame(width: model.controlWidth, height: t)
        .background(
            RoundedRectangle(cornerRadius: t * 0.27, style: .continuous)
                .fill(Color.white.opacity(pressed ? 0.15 : 0.06))
        )
        .scaleEffect(pressed ? 0.94 : 1)
        .animation(.spring(duration: 0.2), value: pressed)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in pressed = true }
            .onEnded { _ in pressed = false; actions.controlTap() })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.widgetFrames["control"] = $0 }
        .help(model.control.map { if case .pager = $0 { String(localized: "Следующие виджеты") } else { String(localized: "Ещё виджеты") } } ?? "")
    }
}

/// Карточка стопки: лица виджетов, которые не поместились. Щелчок и удержание — как в полосе;
/// перетащить на Док — поставить в полосу.
struct StackCard: View {
    @Bindable var model: DockModel
    let actions: DockActions

    var body: some View {
        let cols = [GridItem(.fixed(model.widgetWidth), spacing: 10), GridItem(.fixed(model.widgetWidth), spacing: 10)]
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: cols, alignment: .leading, spacing: 10) {
                ForEach(model.overflowWidgets, id: \.self) { id in
                    DockWidgetFace(model: model, id: id, actions: actions, inStack: true)
                }
            }
            Text(String(localized: "Перетащите виджет на Док, чтобы поставить его в ряд"))
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
    }
}
