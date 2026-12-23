import AppKit
import Core
import SwiftUI
import UniformTypeIdentifiers

/// Полоса Dock: стекло, значки с увеличением под указателем, точки запущенных, подпись у значка.
/// Снизу — ряд, слева и справа — столбец; значки растут от края экрана.
struct DockView: View {
    @Bindable var model: DockModel
    let actions: DockActions

    var body: some View {
        let centers = model.baseCenters
        let hovered = model.hoveredIndex
        let t = CGFloat(model.tile)
        let r = model.barHeight * 0.36
        let layout = model.vertical
            ? AnyLayout(VStackLayout(alignment: model.position == .left ? .leading : .trailing, spacing: model.gap))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: model.gap))
        let hide = model.barHeight + DockModel.bottomGap + 12
        ZStack(alignment: model.outerAlignment) {
            Color.clear
            layout {
                ForEach(Array(model.slots.enumerated()), id: \.element.id) { i, slot in
                    switch slot {
                    case .app(let item), .trash(let item):
                        let s = model.size(at: i, centers: centers)
                        DockTile(model: model, item: item, size: s, labelled: hovered == i && model.drag == nil,
                                 actions: actions)
                    case .mini(let m):
                        MiniTile(model: model, mini: m, size: model.size(at: i, centers: centers), labelled: hovered == i,
                                 actions: actions)
                    case .explorer:
                        ExplorerTile(model: model, size: model.size(at: i, centers: centers), labelled: hovered == i, actions: actions)
                    case .widget(let id):
                        DockWidgetFace(model: model, id: id, actions: actions, compact: model.vertical)
                    case .placeholder:
                        Color.clear.frame(width: model.vertical ? t : model.widgetWidth, height: t)
                    case .control:
                        DockControlButton(model: model, actions: actions)
                    case .separator:
                        Rectangle()
                            .fill(Color.primary.opacity(0.22))
                            .frame(width: model.vertical ? t * 0.78 : DockModel.separatorWidth,
                                   height: model.vertical ? DockModel.separatorWidth : t * 0.78)
                            .padding(model.crossEdge, t * 0.11)
                    }
                }
            }
            .padding(model.vertical ? .vertical : .horizontal, model.padH)
            .padding(model.vertical ? .horizontal : .vertical, model.padV)
            .background(alignment: model.outerAlignment) {
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .fill(Color.clear)
                    .liquidGlass(in: RoundedRectangle(cornerRadius: r, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: r, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                    .frame(width: model.vertical ? model.barHeight : nil, height: model.vertical ? nil : model.barHeight)
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            }
            .coordinateSpace(name: "dockbar")
            .onDrop(of: [.fileURL], delegate: BarDrop(model: model))
            .padding(model.crossEdge, DockModel.bottomGap)
            .offset(x: model.visible ? 0 : (model.position == .left ? -hide : (model.position == .right ? hide : 0)),
                    y: model.visible || model.vertical ? 0 : hide)
            .animation(.spring(duration: 0.32, bounce: 0.12), value: model.visible)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

extension DockModel {
    /// Выравнивание полосы в окне: к краю экрана.
    var outerAlignment: Alignment {
        switch position { case .bottom: .bottom; case .left: .leading; case .right: .trailing }
    }
    /// Сторона значка, обращённая к краю экрана (точка запущенного, отступ разделителя).
    var crossEdge: Edge.Set {
        switch position { case .bottom: .bottom; case .left: .leading; case .right: .trailing }
    }
    /// Сдвиг «от края экрана» на `d` точек (прыжок, подпись).
    func outward(_ d: CGFloat) -> CGSize {
        switch position {
        case .bottom: CGSize(width: 0, height: -d)
        case .left: CGSize(width: d, height: 0)
        case .right: CGSize(width: -d, height: 0)
        }
    }
    /// Положение вдоль Дока из точки в пространстве полосы.
    func along(_ p: CGPoint) -> CGFloat { vertical ? p.y : p.x }
    /// Насколько сдвиг уводит от края экрана.
    func away(_ t: CGSize) -> CGFloat {
        switch position {
        case .bottom: -t.height
        case .left: t.width
        case .right: -t.width
        }
    }
}

/// Подпись у значка: над ним снизу, сбоку у боковых Доков.
private struct TileLabel: View {
    let model: DockModel
    let text: String
    let size: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .liquidGlass(in: Capsule())
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

extension View {
    /// Подпись у значка с нужной стороны.
    @ViewBuilder func tileLabel(_ model: DockModel, _ text: String?, size: CGFloat) -> some View {
        switch model.position {
        case .bottom:
            overlay(alignment: .top) { if let text { TileLabel(model: model, text: text, size: size).offset(y: -34) } }
        case .left:
            overlay(alignment: .leading) {
                if let text { TileLabel(model: model, text: text, size: size).offset(x: size + 10) }
            }
        case .right:
            overlay(alignment: .trailing) {
                if let text { TileLabel(model: model, text: text, size: size).offset(x: -(size + 10)) }
            }
        }
    }
}

/// Свёрнутое окно у корзины: значок приложения поменьше на подложке окна. Щелчок — развернуть.
private struct MiniTile: View {
    @Bindable var model: DockModel
    let mini: DockModel.Mini
    let size: CGFloat
    let labelled: Bool
    let actions: DockActions
    @State private var pressed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                .fill(Color.white.opacity(0.1))
                .overlay(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .padding(size * 0.06)
            VStack(spacing: size * 0.05) {
                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.35)).frame(width: size * 0.5, height: size * 0.05)
                Image(nsImage: NSWorkspace.shared.icon(forFile: mini.appPath))
                    .resizable().interpolation(.high)
                    .frame(width: size * 0.56, height: size * 0.56)
            }
        }
        .frame(width: size, height: size)
        .brightness(pressed ? -0.25 : 0)
        .tileLabel(model, labelled ? (mini.title.isEmpty ? String(localized: "Свёрнутое окно") : mini.title) : nil, size: size)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in pressed = true }
            .onEnded { _ in pressed = false; actions.restore(mini) })
        .accessibilityLabel(mini.title)
    }
}

/// Что делают значки: открыть, меню, файлы на значок. Реализует контроллер.
@MainActor protocol DockActions: AnyObject {
    func open(_ item: DockModel.Item)
    func drop(_ urls: [URL], on item: DockModel.Item)
    func hide(_ item: DockModel.Item)
    func quit(_ item: DockModel.Item)
    func reveal(_ item: DockModel.Item)
    func emptyTrash()
    func dragEnded(_ item: DockModel.Item)
    func widgetTap(_ id: String)
    func widgetHold(_ id: String)
    func controlTap()
    func dropFromStack(_ id: String, at p: NSPoint) -> Bool
    func widgetDragEnded(_ id: String, to p: NSPoint, up: Bool)
    func removeWidget(_ id: String)
    func restore(_ mini: DockModel.Mini)
    func explorerTap()
    func openExplorer(at url: URL)
    func explorerDragEnded()
}

/// Один значок: нажатие, перетаскивание, правый щелчок, приём файлов.
private struct DockTile: View {
    @Bindable var model: DockModel
    let item: DockModel.Item
    let size: CGFloat
    let labelled: Bool
    let actions: DockActions

    @State private var pressed = false
    @State private var dragging = false
    @State private var targeted = false

    private var isDragged: Bool { model.drag?.id == item.id }

    var body: some View {
        Image(nsImage: model.icon(item))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .brightness(pressed && !dragging ? -0.28 : (targeted ? 0.12 : 0))
            .scaleEffect(targeted ? 1.08 : 1)
            .keyframeAnimator(initialValue: 0.0, trigger: item.launching) { [dir = model.outward(1)] v, y in
                v.offset(x: -dir.width * y, y: -dir.height * y)
            } keyframes: { _ in
                // Запуск — четыре прыжка; конец запуска — просто на место.
                KeyframeTrack {
                    CubicKeyframe(item.launching ? -size * 0.5 : 0, duration: item.launching ? 0.28 : 0.001)
                    CubicKeyframe(0, duration: item.launching ? 0.28 : 0.001)
                    CubicKeyframe(item.launching ? -size * 0.5 : 0, duration: item.launching ? 0.28 : 0.001)
                    CubicKeyframe(0, duration: item.launching ? 0.28 : 0.001)
                    CubicKeyframe(item.launching ? -size * 0.5 : 0, duration: item.launching ? 0.28 : 0.001)
                    CubicKeyframe(0, duration: item.launching ? 0.28 : 0.001)
                    CubicKeyframe(item.launching ? -size * 0.5 : 0, duration: item.launching ? 0.28 : 0.001)
                    CubicKeyframe(0, duration: item.launching ? 0.28 : 0.001)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let b = item.badge, !b.isEmpty {
                    Text(b)
                        .font(.system(size: max(10, size * 0.22), weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, size * 0.09)
                        .frame(minWidth: size * 0.36, minHeight: size * 0.36)
                        .background(Capsule().fill(Color(red: 1, green: 0.23, blue: 0.19)))
                        .offset(x: size * 0.08, y: -size * 0.06)
                }
            }
            .overlay(alignment: model.outerAlignment) {
                if item.running {
                    Circle()
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: 4, height: 4)
                        .offset(model.outward(-(model.padV / 2 + 2)))
                }
            }
            .tileLabel(model, isDragged && model.dragRemove ? String(localized: "Убрать") : (labelled ? item.name : nil), size: size)
            .opacity(isDragged && model.dragRemove ? 0.45 : 1)
            .offset(x: isDragged ? model.drag?.dx ?? 0 : 0, y: isDragged ? model.drag?.dy ?? 0 : 0)
            .zIndex(isDragged ? 1 : 0)
            .contentShape(Rectangle())
            .gesture(press)
            .contextMenu { menu }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.tileFrames[item.id] = $0 }
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                loadURLs(providers) { urls in actions.drop(urls, on: item) }
                return true
            }
            .help("")
            .accessibilityLabel(item.name)
    }

    /// Нажатие и перетаскивание одним жестом: без сдвига — открыть, со сдвигом — переставить или убрать.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("dockbar"))
            .onChanged { v in
                pressed = true
                let dist = hypot(v.translation.width, v.translation.height)
                guard item.pinned, item.kind != .trash, item.id != DockModel.finderPath else { return }
                if !dragging, dist > 6 { dragging = true }
                guard dragging else { return }
                // Сдвиг к краю экрана не даём; дальше от края — «убрать».
                var t = v.translation
                switch model.position {
                case .bottom: t.height = min(0, t.height)
                case .left: t.width = max(0, t.width)
                case .right: t.width = min(0, t.width)
                }
                model.drag = (item.id, t.width, t.height)
                model.dragRemove = model.away(v.translation) > CGFloat(model.tile) * 1.1
                reorder(to: model.along(v.location))
            }
            .onEnded { _ in
                defer { pressed = false; dragging = false }
                if dragging {
                    actions.dragEnded(item)
                } else {
                    actions.open(item)
                }
            }
    }

    /// Живая перестановка: значок встаёт на место того, над чьим центром оказался указатель.
    private func reorder(to x: CGFloat) {
        let vis = model.pinnedVisible
        guard !model.dragRemove, !vis.isEmpty, let from = vis.firstIndex(of: item.id) else { return }
        let centers = model.baseCenters
        // Слот 0 — Finder, дальше видимые закреплённые записи (значки и виджеты среди них).
        let pinnedSlots = 1...vis.count
        guard let nearest = pinnedSlots.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) else { return }
        let to = nearest - 1
        guard to != from, abs(centers[nearest] - x) < CGFloat(model.tile) / 2 else { return }
        // Значок переехал: сдвиг считаем от его нового места, чтобы он остался под указателем.
        let shift = centers[nearest] - centers[from + 1]
        model.movePinned(item.id, toVisibleIndex: to)
        if let d = model.drag { model.drag = model.vertical ? (d.id, d.dx, d.dy - shift) : (d.id, d.dx - shift, d.dy) }
    }

    @ViewBuilder private var menu: some View {
        switch item.kind {
        case .trash:
            Button(String(localized: "Открыть")) { actions.open(item) }
            Divider()
            Button(String(localized: "Очистить корзину…")) { actions.emptyTrash() }
        case .app:
            if item.running {
                Button(String(localized: "Скрыть")) { actions.hide(item) }
            } else {
                Button(String(localized: "Открыть")) { actions.open(item) }
            }
            Button(String(localized: "Показать в Finder")) { actions.reveal(item) }
            if item.id != DockModel.finderPath {
                Divider()
                if item.pinned {
                    Button(String(localized: "Убрать из Дока")) { model.unpin(item.id) }
                } else {
                    Button(String(localized: "Оставить в Доке")) { model.pin(item.id) }
                }
            }
            if item.running, item.id != DockModel.finderPath {
                Divider()
                Button(String(localized: "Завершить")) { actions.quit(item) }
            }
        }
    }
}

/// Файлы, брошенные на полосу между значками: приложения закрепляются на этом месте, папки становятся местами проводника.
private struct BarDrop: DropDelegate {
    let model: DockModel

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func performDrop(info: DropInfo) -> Bool {
        let x = model.along(info.location)
        let centers = model.baseCenters
        // Место среди закреплённых: сколько их центров левее точки броска (Finder в слоте 0).
        let vis = model.pinnedVisible
        let index = vis.isEmpty ? 0 : (1...vis.count).filter { $0 < centers.count && centers[$0] < x }.count
        let pinnedIndex = index < vis.count ? (model.pinned.firstIndex(of: vis[index]) ?? model.pinned.count) : model.pinned.count
        loadURLs(info.itemProviders(for: [.fileURL])) { urls in
            var at = pinnedIndex
            for u in urls where u.pathExtension == "app" {
                model.pin(u.standardizedFileURL.path, at: at)
                at += 1
            }
            withAnimation(.spring(duration: 0.3)) { 
                for u in urls where DockModel.isFolder(u) {
                    model.addPlace(u)
                    model.explorer = true
                }
            }
        }
        return true
    }
}

/// Достать адреса файлов из перетаскивания и вернуть их на главном потоке.
private func loadURLs(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
    let group = DispatchGroup()
    let box = URLBox()
    for p in providers {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            if let url { box.append(url) }
            group.leave()
        }
    }
    group.notify(queue: .main) { MainActor.assumeIsolated { done(box.urls) } }
}

private nonisolated final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    func append(_ u: URL) { lock.lock(); list.append(u); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return list }
}
