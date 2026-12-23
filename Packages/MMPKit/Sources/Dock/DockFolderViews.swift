import AppKit
import Core
import SwiftUI

// MARK: Значок

/// Проводник в полосе — значок папки, в которой он остановился; в «Загрузках» — три свежих файла стопкой.
/// Полоска идущей загрузки видна, где бы он ни был.
struct ExplorerTile: View {
    @Bindable var model: DockModel
    let size: CGFloat
    let labelled: Bool
    let actions: DockActions
    @State private var pressed = false
    /// Тащим прочь от Дока.
    @State private var dragging = false

    private let id = DockModel.explorerID
    private var isDragged: Bool { model.drag?.id == id }

    var body: some View {
        let path = model.explorerHome.path, downloads = model.downloads
        let top = path == DockModel.downloadsPath ? Array((downloads?.listing.files ?? []).prefix(3)) : []
        let name = DockModel.displayName(URL(fileURLWithPath: path))
        ZStack {
            if top.isEmpty {
                Image(nsImage: model.folderIcon(path)).resizable().interpolation(.high)
                    .id(path).transition(.scale(scale: 0.7).combined(with: .opacity))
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
        .animation(.spring(duration: 0.3), value: path)
        .brightness(pressed && !dragging ? -0.25 : 0)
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
            ForEach(model.places, id: \.self) { p in
                Button(DockModel.displayName(URL(fileURLWithPath: p))) { actions.openExplorer(at: URL(fileURLWithPath: p, isDirectory: true)) }
            }
            Divider()
            Button(String(localized: "Открыть в Finder")) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            Button(String(localized: "Убрать из Дока")) { withAnimation(.spring(duration: 0.3)) { model.explorer = false } }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.widgetFrames[id] = $0 }
        .accessibilityLabel(String(localized: "Проводник"))
        .accessibilityValue(name)
    }

    /// Щелчок открывает карточку, прочь от Дока — убрать. Место у корзины одно, вдоль Дока значок не ездит.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("dockbar"))
            .onChanged { v in
                pressed = true
                if hypot(v.translation.width, v.translation.height) > 6 { dragging = true }
                guard dragging else { return }
                model.dragRemove = model.away(v.translation) > CGFloat(model.tile) * 1.1
                let across = model.outward(max(0, model.away(v.translation)))
                model.drag = model.vertical ? (id, across.width, 0) : (id, 0, across.height)
            }
            .onEnded { _ in
                let moved = dragging
                pressed = false
                dragging = false
                if moved { actions.explorerDragEnded() } else { actions.explorerTap() }
            }
    }
}

// MARK: Карточка

/// Карточка проводника: слева места, справа папка — путь, поиск и список.
struct ExplorerCard: View {
    let browser: FolderBrowser
    @Bindable var model: DockModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            sidebar.frame(width: 132)
            folder
        }
    }

    // MARK: Места

    private var sidebar: some View {
        let here = browser.current.url.standardizedFileURL.path
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.places, id: \.self) { path in
                        PlaceRow(model: model, path: path, selected: path == here) { move { browser.go(to: URL(fileURLWithPath: path, isDirectory: true)) } }
                    }
                }
            }
            .scrollIndicators(.never)
            // Нынешнюю папку можно запомнить одним нажатием.
            if !model.places.contains(here) {
                Button { withAnimation(.spring(duration: 0.3)) { model.addPlace(browser.current.url) } } label: {
                    Label(String(localized: "Запомнить"), systemImage: "plus")
                        .font(.system(size: 11, weight: .medium)).lineLimit(1).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Запомнить место"))
                .transition(.opacity)
            }
        }
    }

    // MARK: Папка

    private var folder: some View {
        @Bindable var current = browser.current
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                step("chevron.left", String(localized: "Назад"), "[", on: browser.canGoBack) { browser.back() }
                step("chevron.up", String(localized: "На уровень выше"), .upArrow, on: browser.parent != nil) { browser.up() }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(String(localized: "Поиск"), text: $current.query).textFieldStyle(.plain)
                }
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
            }
            crumbs

            // Пройденные папки остаются под текущей: назад — сразу и на то же место списка.
            GeometryReader { g in
                ZStack {
                    ForEach(browser.steps) { s in
                        let here = s.id == browser.steps.last?.id
                        FolderList(listing: s.listing, downloads: s.listing === browser.downloads?.listing ? browser.downloads : nil, model: model) { url in
                            move { browser.go(to: url) }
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

    /// Кнопка перехода. Некуда идти — бледная, но на месте: строка не прыгает.
    private func step(_ symbol: String, _ title: String, _ key: KeyEquivalent, on: Bool, _ go: @escaping () -> Void) -> some View {
        Button { move(go) } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: .command)
        .disabled(!on)
        .opacity(on ? 1 : 0.35)
        .help(title)
        .accessibilityLabel(title)
    }

    private func move(_ change: () -> Void) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0)) { change() }
    }

    /// Весь путь: щелчок по любой папке переходит в неё. Длинный путь прижат к концу.
    private var crumbs: some View {
        let trail = browser.trail
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(Array(trail.enumerated()), id: \.element.path) { i, u in
                        let here = i == trail.count - 1
                        if i > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary) }
                        Button(FileManager.default.displayName(atPath: u.path)) { move { browser.go(to: u) } }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: here ? .semibold : .regular))
                            .foregroundStyle(here ? .primary : .secondary)
                            .lineLimit(1).fixedSize()
                            .id(u.path)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.leading, for: .alignment)
            // Видна всегда нынешняя папка, а не начало пути.
            .onChange(of: trail.last?.path, initial: true) { _, last in
                DispatchQueue.main.async { proxy.scrollTo(last, anchor: .trailing) }
                // Карточка ещё вырастает, когда путь появился впервые, — поправить по окончательной ширине.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { proxy.scrollTo(last, anchor: .trailing) }
            }
        }
        .frame(height: 14)
    }

    private var footer: String {
        let n = String(localized: "Объектов: \(browser.current.files.count)")
        return browser.current.freeSpace.map { String(localized: "\(n) · свободно \($0)") } ?? n
    }
}

/// Место в боковом списке проводника.
private struct PlaceRow: View {
    let model: DockModel
    let path: String
    let selected: Bool
    let go: () -> Void
    @State private var hovered = false

    var body: some View {
        let name = DockModel.displayName(URL(fileURLWithPath: path))
        Button(action: go) {
            HStack(spacing: 7) {
                Image(nsImage: model.folderIcon(path)).resizable().interpolation(.high).frame(width: 18, height: 18)
                Text(name).font(.system(size: 12, weight: selected ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(selected ? 0.14 : hovered ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .contextMenu {
            Button(String(localized: "Убрать из мест")) { withAnimation(.spring(duration: 0.3)) { model.removePlace(path) } }
        }
        .help(path)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                if !model.places.contains(file.url.standardizedFileURL.path) {
                    Button(String(localized: "Запомнить место")) { withAnimation(.spring(duration: 0.3)) { model.addPlace(file.url) } }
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
