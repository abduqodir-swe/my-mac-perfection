import AppKit
import Core
import SwiftUI

// MARK: Плитка

/// Папка в полосе. «Загрузки» — три свежих файла стопкой и полоска идущей загрузки, остальные — свой значок:
/// стопки нескольких папок было бы не отличить друг от друга.
struct DockFolderTile: View {
    @Bindable var model: DockModel
    let path: String
    /// Есть только у «Загрузок».
    let downloads: DownloadsFolder?
    let size: CGFloat
    let labelled: Bool
    let actions: DockActions
    @State private var pressed = false
    /// Где взяли папку и середина её места в тот момент; nil — не тащим.
    @State private var grab: (point: CGPoint, center: CGFloat)?

    private var id: String { DockModel.folderID(path) }
    private var isDragged: Bool { model.drag?.id == id }

    var body: some View {
        let top = Array((downloads?.listing.files ?? []).prefix(3))
        let name = DockModel.displayName(URL(fileURLWithPath: path))
        ZStack {
            if top.isEmpty {
                Image(nsImage: model.folderIcon(path)).resizable().interpolation(.high)
            } else {
                ForEach(Array(top.enumerated().reversed()), id: \.element.id) { i, f in
                    Image(nsImage: downloads?.listing.image(f) ?? NSImage())
                        .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(width: size * 0.78, height: size * 0.78)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .rotationEffect(.degrees(Double(i) * -7))
                        .offset(x: CGFloat(i) * size * 0.05, y: -CGFloat(i) * size * 0.06)
                        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                }
            }
            if let d = downloads?.watcher.active.first {
                VStack {
                    Spacer()
                    ProgressPill(progress: d.progress, paused: !model.visible || !model.active)
                        .frame(width: size * 0.82, height: max(5, size * 0.1))
                        .padding(.bottom, size * 0.04)
                }
            }
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.4), value: top.map(\.id))
        .brightness(pressed && grab == nil ? -0.25 : 0)
        .keyframeAnimator(initialValue: 0.0, trigger: downloads?.hops ?? 0) { [dir = model.outward(1)] v, y in
            v.offset(x: -dir.width * y, y: -dir.height * y)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-size * 0.42, duration: 0.22)
                CubicKeyframe(0, duration: 0.24)
                CubicKeyframe(-size * 0.14, duration: 0.14)
                CubicKeyframe(0, duration: 0.14)
            }
        }
        .tileLabel(model, isDragged && model.dragRemove ? String(localized: "Убрать") : (labelled && model.drag == nil ? name : nil), size: size)
        .opacity(isDragged && model.dragRemove ? 0.45 : 1)
        .offset(x: isDragged ? model.drag?.dx ?? 0 : 0, y: isDragged ? model.drag?.dy ?? 0 : 0)
        .zIndex(isDragged ? 1 : 0)
        .contentShape(Rectangle())
        .gesture(press)
        .contextMenu {
            Button(String(localized: "Открыть в Finder")) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            Divider()
            Button(String(localized: "Добавить папку…")) { model.chooseFolders() }
            Button(String(localized: "Убрать из Дока")) { withAnimation(.spring(duration: 0.3)) { model.removeFolder(path) } }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.widgetFrames[id] = $0 }
        .accessibilityLabel(name)
    }

    /// Как у значков: без сдвига — открыть, вдоль Дока — переставить, прочь от него — убрать.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("dockbar"))
            .onChanged { v in
                pressed = true
                if grab == nil, hypot(v.translation.width, v.translation.height) > 6, let c = home {
                    grab = (v.startLocation, c)
                }
                guard let grab else { return }
                model.dragRemove = model.away(v.translation) > CGFloat(model.tile) * 1.1
                reorder(to: model.along(v.location))
                // Вдоль Дока сдвиг считаем от нынешнего места: после перестановки оно другое. К краю экрана не тянем.
                let along = model.along(v.location) - model.along(grab.point) - ((home ?? grab.center) - grab.center)
                let across = model.outward(max(0, model.away(v.translation)))
                model.drag = model.vertical ? (id, across.width, along) : (id, along, across.height)
            }
            .onEnded { _ in
                let dragged = grab != nil
                pressed = false
                grab = nil
                if dragged { actions.folderDragEnded(path) } else { actions.folderTap(path) }
            }
    }

    /// Середина места папки в полосе при обычном размере значков.
    private var home: CGFloat? {
        model.slots.firstIndex(of: .folder(path)).map { model.baseCenters[$0] }
    }

    /// Живая перестановка: папка встаёт на место той, над чьей серединой указатель.
    private func reorder(to x: CGFloat) {
        guard !model.dragRemove else { return }
        let centers = model.baseCenters
        let places = model.slots.indices.filter { model.slots[$0].isFolder }
        guard let i = places.indices.min(by: { abs(centers[places[$0]] - x) < abs(centers[places[$1]] - x) }),
              abs(centers[places[i]] - x) < CGFloat(model.tile) / 2 else { return }
        model.moveFolder(path, to: i)
    }
}

// MARK: Карточка

/// Карточка папки: поиск, список, вход во вложенные папки и возврат. Путь показан, как только ушли из корня.
struct FolderCard: View {
    let browser: FolderBrowser
    @Bindable var model: DockModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var current = browser.current
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if browser.canGoBack {
                    Button { move { browser.back() } } label: {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("[", modifiers: .command)
                    .help(String(localized: "Назад"))
                    .accessibilityLabel(String(localized: "Назад"))
                    .transition(.opacity)
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(String(localized: "Поиск"), text: $current.query).textFieldStyle(.plain)
                }
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
            }
            if browser.canGoBack { crumbs.transition(.opacity) }

            // Пройденные папки остаются под текущей: назад — сразу и на то же место списка.
            GeometryReader { g in
                ZStack {
                    ForEach(Array(browser.stack.enumerated()), id: \.element.url) { i, listing in
                        let here = i == browser.stack.count - 1
                        FolderList(listing: listing, downloads: i == 0 ? browser.downloads : nil, model: model) { url in
                            move { browser.enter(url) }
                        }
                        .offset(x: here || reduceMotion ? 0 : -g.size.width * 0.3)
                        .opacity(here ? 1 : 0)
                        .allowsHitTesting(here)
                        .accessibilityHidden(!here)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    }
                }
            }
            .clipped()

            HStack {
                Text(footer).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Открыть в Finder")) {
                    NSWorkspace.shared.open(browser.current.url)
                    DockExtras.shared.closeCard()
                }
                .buttonStyle(.secondary)
            }
        }
    }

    private func move(_ change: () -> Void) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0)) { change() }
    }

    /// Путь от корня: щелчок по любой папке возвращает к ней. Длинный путь прижат к концу.
    private var crumbs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(Array(browser.stack.enumerated()), id: \.element.url) { i, l in
                    let here = i == browser.stack.count - 1
                    if i > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary) }
                    Button(l.title) { move { browser.go(to: i) } }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: here ? .semibold : .regular))
                        .foregroundStyle(here ? .primary : .secondary)
                        .lineLimit(1).fixedSize()
                }
            }
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.trailing)
        .defaultScrollAnchor(.leading, for: .alignment)
        .frame(height: 14)
    }

    private var footer: String {
        let n = String(localized: "Объектов: \(browser.current.files.count)")
        return browser.current.freeSpace.map { String(localized: "\(n) · свободно \($0)") } ?? n
    }
}

/// Список одной папки.
private struct FolderList: View {
    let listing: FolderListing
    let downloads: DownloadsFolder?
    let model: DockModel
    let enter: (URL) -> Void

    var body: some View {
        let groups = listing.groups
        let active = downloads?.watcher.active ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                ForEach(active) { d in
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill").font(.system(size: 22)).foregroundStyle(.blue)
                            .frame(width: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(d.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            ProgressPill(progress: d.progress).frame(height: 5)
                            Text(d.total.map { "\(d.bytes.humanBytes) / \($0.humanBytes)" } ?? d.bytes.humanBytes)
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                ForEach(groups, id: \.title) { title, files in
                    Section {
                        ForEach(files) { f in FolderRow(file: f, listing: listing, model: model, enter: enter) }
                    } header: {
                        if let title {
                            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.001))
                        }
                    }
                }
            }
        }
        .overlay { if groups.isEmpty && active.isEmpty { empty } }
    }

    @ViewBuilder private var empty: some View {
        switch listing.status {
        case .loading:
            ProgressView().controlSize(.small)
        case .ready:
            Text(listing.files.isEmpty ? String(localized: "Здесь пусто") : String(localized: "Ничего не найдено"))
                .foregroundStyle(.secondary)
        case .missing:
            Text(String(localized: "Папка не найдена")).foregroundStyle(.secondary)
        case .denied:
            VStack(spacing: 8) {
                Text(String(localized: "Нет доступа к папке")).foregroundStyle(.secondary)
                Button(String(localized: "Открыть настройки")) {
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(u)
                    }
                    DockExtras.shared.closeCard()
                }
                .buttonStyle(.secondary)
            }
        }
    }
}

/// Строка: файл открывается, папка — раскрывается здесь же.
private struct FolderRow: View {
    let file: FolderListing.File
    let listing: FolderListing
    let model: DockModel
    let enter: (URL) -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: listing.image(file)).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text([file.kind, file.size.map { $0.humanBytes }, date].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if file.isFolder {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(hovered ? 0.08 : 0)))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { open() }
        .onDrag { NSItemProvider(contentsOf: file.url) ?? NSItemProvider() }
        .contextMenu {
            Button(String(localized: "Открыть")) { open() }
            if file.isFolder {
                Button(String(localized: "Открыть в Finder")) {
                    NSWorkspace.shared.open(file.url)
                    DockExtras.shared.closeCard()
                }
                if !model.folders.contains(file.url.standardizedFileURL.path) {
                    Button(String(localized: "Оставить в Доке")) { withAnimation(.spring(duration: 0.3)) { model.addFolder(file.url) } }
                }
            } else {
                Button(String(localized: "Показать в Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                    DockExtras.shared.closeCard()
                }
            }
            Divider()
            Button(String(localized: "Переместить в корзину")) { listing.trash(file) }
        }
        .onAppear { listing.askThumbnail(file) }
        .help(file.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
    }

    /// Под заголовком дня хватает времени, в обычной папке нужна дата.
    private var date: String {
        file.added == .distantPast ? "" : file.added.formatted(date: listing.order == .added ? .omitted : .abbreviated, time: listing.order == .added ? .shortened : .omitted)
    }

    private func open() {
        if file.isFolder { enter(file.url); return }
        NSWorkspace.shared.open(file.url)
        DockExtras.shared.closeCard()
    }
}
