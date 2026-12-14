import AppKit
import Core
import SwiftUI
import UniformTypeIdentifiers

/// Полоса Dock: стекло, значки с увеличением под указателем, точки запущенных, подпись над значком.
struct DockView: View {
    @Bindable var model: DockModel
    let actions: DockActions

    var body: some View {
        let centers = model.baseCenters
        let hovered = model.hoveredIndex
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: model.gap) {
                ForEach(Array(model.slots.enumerated()), id: \.element.id) { i, slot in
                    switch slot {
                    case .app(let item), .trash(let item):
                        let s = model.size(at: i, centers: centers)
                        DockTile(model: model, item: item, size: s, labelled: hovered == i && model.drag == nil,
                                 actions: actions)
                    case .widget(let id):
                        DockWidgetFace(model: model, id: id, actions: actions)
                    case .placeholder:
                        Color.clear.frame(width: model.widgetWidth, height: CGFloat(model.tile))
                    case .control:
                        DockControlButton(model: model, actions: actions)
                    case .separator:
                        Rectangle()
                            .fill(Color.primary.opacity(0.22))
                            .frame(width: DockModel.separatorWidth, height: CGFloat(model.tile) * 0.78)
                            .padding(.bottom, CGFloat(model.tile) * 0.11)
                    }
                }
            }
            .padding(.horizontal, model.padH)
            .padding(.vertical, model.padV)
            .background(alignment: .bottom) {
                RoundedRectangle(cornerRadius: model.barHeight * 0.36, style: .continuous)
                    .fill(Color.clear)
                    .liquidGlass(in: RoundedRectangle(cornerRadius: model.barHeight * 0.36, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: model.barHeight * 0.36, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                    .frame(height: model.barHeight)
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            }
            .coordinateSpace(name: "dockbar")
            .onDrop(of: [.fileURL], delegate: BarDrop(model: model))
            .padding(.bottom, DockModel.bottomGap)
            .offset(y: model.shown ? 0 : model.barHeight + DockModel.bottomGap + 12)
            .animation(.spring(duration: 0.32, bounce: 0.12), value: model.shown)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .environment(\.colorScheme, .dark)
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
            .keyframeAnimator(initialValue: 0.0, trigger: item.launching) { v, y in
                v.offset(y: y)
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
            .overlay(alignment: .bottom) {
                if item.running {
                    Circle()
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: 4, height: 4)
                        .offset(y: model.padV / 2 + 2)
                }
            }
            .overlay(alignment: .top) {
                if labelled || (isDragged && model.dragRemove) {
                    Text(isDragged && model.dragRemove ? String(localized: "Убрать") : item.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .liquidGlass(in: Capsule())
                        .offset(y: -34)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .opacity(isDragged && model.dragRemove ? 0.45 : 1)
            .offset(x: isDragged ? model.drag?.dx ?? 0 : 0, y: isDragged ? model.drag?.dy ?? 0 : 0)
            .zIndex(isDragged ? 1 : 0)
            .contentShape(Rectangle())
            .gesture(press)
            .contextMenu { menu }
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
                model.drag = (item.id, v.translation.width, min(0, v.translation.height))
                model.dragRemove = v.translation.height < -CGFloat(model.tile) * 1.1
                reorder(to: v.location.x)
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
        guard !model.dragRemove, let from = model.pinned.firstIndex(of: item.id) else { return }
        let centers = model.baseCenters
        // Слот 0 — Finder, закреплённые идут с 1.
        let pinnedSlots = 1...model.pinned.count
        guard let nearest = pinnedSlots.min(by: { abs(centers[$0] - x) < abs(centers[$1] - x) }) else { return }
        let to = nearest - 1
        guard to != from, abs(centers[nearest] - x) < CGFloat(model.tile) / 2 else { return }
        // Значок переехал: сдвиг считаем от его нового места, чтобы он остался под указателем.
        let shift = centers[nearest] - centers[from + 1]
        model.move(item.id, toPinnedIndex: to)
        if let d = model.drag { model.drag = (d.id, d.dx - shift, d.dy) }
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

/// Файлы, брошенные на полосу между значками: приложения закрепляются на этом месте.
private struct BarDrop: DropDelegate {
    let model: DockModel

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func performDrop(info: DropInfo) -> Bool {
        let x = info.location.x
        let centers = model.baseCenters
        // Место среди закреплённых: сколько их центров левее точки броска (Finder в слоте 0).
        let index = (1...max(1, model.pinned.count)).filter { $0 < centers.count && centers[$0] < x }.count
        loadURLs(info.itemProviders(for: [.fileURL])) { urls in
            var at = index
            for u in urls where u.pathExtension == "app" {
                model.pin(u.standardizedFileURL.path, at: at)
                at += 1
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
