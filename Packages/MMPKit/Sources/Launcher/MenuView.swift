import AppKit
import Core
import SwiftUI

/// Меню приложений: поиск, страницы со значками, папки. Три вида — классический, стеклянная панель, с недавними.
struct MenuView: View {
    @Bindable var model: MenuModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        let r = model.reveal
        ZStack {
            // Щелчок мимо значков — закрыть (или закрыть открытую папку).
            Color.black.opacity(model.style == .glass ? 0.18 * r : 0.22 * r)
                .contentShape(Rectangle())
                .onTapGesture {
                    if model.openFolder != nil { withAnimation(.spring(duration: 0.3)) { model.openFolder = nil } } else { model.onClose() }
                }
            switch model.style {
            case .classic, .recent:
                content
                    .padding(.horizontal, 60).padding(.top, 44).padding(.bottom, 36)
            case .glass:
                content
                    .padding(28)
                    .frame(width: min(model.size.width * 0.72, 1100), height: min(model.size.height * 0.74, 760))
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
                    .scaleEffect(0.92 + 0.08 * r)
            }
            if let f = model.openFolder {
                FolderOverlay(model: model, folder: f)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
            // Перетаскиваемый значок — над всем, чуть крупнее, с тенью.
            if let d = model.drag {
                DragGhost(model: model, entry: d.entry, size: model.iconSize)
                    .position(d.point)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(.named("menu"))
        .frame(width: model.size.width, height: model.size.height)
        .opacity(r == 0 ? 0 : 1)
        .environment(\.colorScheme, .dark)
        .onAppear { searchFocused = true }
    }

    private var content: some View {
        let r = model.reveal
        return VStack(spacing: 18) {
            SearchField(text: $model.query, focused: $searchFocused)
                .opacity(r)
            if model.style == .recent && model.query.isEmpty && !model.recent.isEmpty {
                RecentRow(model: model)
                    .opacity(r)
            }
            Group {
                if model.query.isEmpty {
                    Pager(model: model)
                } else {
                    ResultsGrid(model: model)
                }
            }
            // Значки «слетаются» вслед за пальцами: из чуть увеличенных и прозрачных.
            .scaleEffect(1.14 - 0.14 * r)
            .opacity(r)
            .blur(radius: (1 - r) * 6)
        }
    }
}

private struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
            TextField("Поиск", text: $text)
                .textFieldStyle(.plain).font(.system(size: 14))
                .focused(focused)
        }
        .padding(.horizontal, 10).frame(width: 240, height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.13)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
    }
}

/// Размер значка по ширине ячейки (как в старом меню — крупные).
private func iconSize(_ model: MenuModel, width: CGFloat) -> CGFloat {
    min(width / CGFloat(model.grid.cols) * 0.58, model.style == .glass ? 84 : 108)
}

/// Страницы, листаются по горизонтали; точки страниц внизу.
private struct Pager: View {
    @Bindable var model: MenuModel

    var body: some View {
        GeometryReader { g in
            let pages = model.shownPages
            let w = g.size.width
            VStack(spacing: 14) {
                HStack(spacing: 0) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { _, entries in
                        PageGrid(model: model, entries: entries, size: CGSize(width: w, height: g.size.height - 30))
                            .frame(width: w)
                    }
                }
                .offset(x: -CGFloat(model.page) * w)
                .frame(width: w, alignment: .leading)
                .clipped()
                .animation(.spring(duration: 0.45, bounce: 0.12), value: model.page)
                HStack(spacing: 9) {
                    ForEach(0..<model.pages.count, id: \.self) { i in
                        Circle().fill(Color.white.opacity(i == model.page ? 0.9 : 0.32)).frame(width: 7, height: 7)
                            .onTapGesture { model.page = i }
                    }
                }
                .frame(height: 16)
            }
            .onGeometryChange(for: CGRect.self) { _ in
                let f = g.frame(in: .named("menu"))
                return CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height - 30)
            } action: { model.gridFrame = $0 }
        }
    }
}

private struct PageGrid: View {
    @Bindable var model: MenuModel
    let entries: [MenuEntry]
    let size: CGSize

    var body: some View {
        let (cols, rows) = model.grid
        let cw = size.width / CGFloat(cols), rh = size.height / CGFloat(rows)
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<cols, id: \.self) { col in
                        let i = row * cols + col
                        Group {
                            if i < entries.count { Cell(model: model, entry: entries[i], icon: iconSize(model, width: size.width)) }
                            else { Color.clear }
                        }
                        .frame(width: cw, height: rh)
                    }
                }
            }
        }
    }
}

/// Значок приложения или папки с подписью.
private struct Cell: View {
    @Bindable var model: MenuModel
    let entry: MenuEntry
    let icon: CGFloat
    @State private var pressed = false

    var body: some View {
        VStack(spacing: 7) {
            switch entry {
            case let .app(id):
                Image(nsImage: model.icon(id)).resizable().interpolation(.high)
                    .frame(width: icon, height: icon)
                    .scaleEffect(model.launching == id ? 1.18 : pressed ? 0.92 : 1)
                    .animation(.spring(duration: 0.25), value: pressed)
                label(model.app(id)?.name ?? "")
            case let .folder(f):
                FolderIcon(model: model, folder: f, size: icon)
                    .scaleEffect(pressed ? 0.92 : 1)
                label(f.name)
            }
        }
        // Сюда бросают — значок под курсором подсвечен: будет папка.
        .background {
            if model.drag?.combine == entry.id {
                RoundedRectangle(cornerRadius: icon * 0.26, style: .continuous).fill(Color.white.opacity(0.22))
                    .frame(width: icon * 1.18, height: icon * 1.18).offset(y: -10)
            }
        }
        .scaleEffect(model.drag?.combine == entry.id ? 1.08 : 1)
        .opacity(model.drag?.entry.id == entry.id ? 0 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            switch entry {
            case let .app(id): model.launch(id)
            case let .folder(f): withAnimation(.spring(duration: 0.35, bounce: 0.15)) { model.openFolder = f }
            }
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("menu"))
                .onChanged { model.dragChanged(entry, $0.location) }
                .onEnded { _ in model.dragEnded() }
        )
        .contextMenu {
            if case let .app(id) = entry {
                Button("Показать в Finder") { if let a = model.app(id) { NSWorkspace.shared.activateFileViewerSelecting([a.url]) } }
                Button("Скрыть из меню") { withAnimation(.spring(duration: 0.3)) { model.hide(id) } }
            }
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: icon * 1.5)
    }
}

/// Папка: стеклянный квадрат с мини-значками 3 × 3.
private struct FolderIcon: View {
    let model: MenuModel
    let folder: MenuFolder
    let size: CGFloat

    var body: some View {
        let mini = size * 0.24, gap = size * 0.06
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Color.white.opacity(0.18))
            .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(Color.white.opacity(0.15)))
            .overlay {
                VStack(spacing: gap) {
                    ForEach(0..<3, id: \.self) { r in
                        HStack(spacing: gap) {
                            ForEach(0..<3, id: \.self) { c in
                                let i = r * 3 + c
                                if i < folder.apps.count {
                                    Image(nsImage: model.icon(folder.apps[i])).resizable().frame(width: mini, height: mini)
                                } else {
                                    Color.clear.frame(width: mini, height: mini)
                                }
                            }
                        }
                    }
                }
            }
            .frame(width: size * 0.92, height: size * 0.92)
            .frame(width: size, height: size)
    }
}

/// Перетаскиваемый значок.
private struct DragGhost: View {
    let model: MenuModel
    let entry: MenuEntry
    let size: CGFloat

    var body: some View {
        Group {
            switch entry {
            case let .app(id): Image(nsImage: model.icon(id)).resizable().frame(width: size, height: size)
            case let .folder(f): FolderIcon(model: model, folder: f, size: size)
            }
        }
        .scaleEffect(1.1)
        .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
    }
}

/// Открытая папка: имя (щелчок — переименовать) и значки; щелчок мимо — закрыть.
private struct FolderOverlay: View {
    @Bindable var model: MenuModel
    let folder: MenuFolder
    @State private var name = ""
    @FocusState private var editing: Bool

    var body: some View {
        let cols = min(max(folder.apps.count, 3), 6)
        let icon: CGFloat = min(model.size.width / CGFloat(model.grid.cols) * 0.5, 92)
        VStack(spacing: 18) {
            TextField("Папка", text: $name)
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: 360)
                .focused($editing)
                .onSubmit { model.renameFolder(folder.id, name); editing = false }
                .onChange(of: editing) { _, on in if !on { model.renameFolder(folder.id, name) } }
                .onAppear { name = folder.name }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(icon * 1.6), spacing: 8), count: cols), spacing: 18) {
                ForEach(folder.apps, id: \.self) { id in
                    VStack(spacing: 6) {
                        Image(nsImage: model.icon(id)).resizable().frame(width: icon, height: icon)
                        Text(model.app(id)?.name ?? "").font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.launch(id) }
                    .contextMenu {
                        Button("Убрать из папки") { withAnimation(.spring(duration: 0.3)) { model.takeOut(id, from: folder.id) } }
                        Button("Скрыть из меню") { withAnimation(.spring(duration: 0.3)) { model.hide(id) } }
                    }
                }
            }
        }
        .padding(30)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .onTapGesture {}
    }
}

/// Поиск: одна сетка найденного; Return открывает первое.
private struct ResultsGrid: View {
    @Bindable var model: MenuModel

    var body: some View {
        GeometryReader { g in
            let list = Array(model.results.prefix(model.perPage))
            let cols = model.grid.cols
            let icon = iconSize(model, width: g.size.width)
            if list.isEmpty {
                Text("Ничего не найдено").font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: cols), spacing: 26) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                        VStack(spacing: 7) {
                            Image(nsImage: model.icon(a.id)).resizable().frame(width: icon, height: icon)
                                .overlay(RoundedRectangle(cornerRadius: icon * 0.22).strokeBorder(Color.white.opacity(i == 0 ? 0.55 : 0), lineWidth: 2).padding(-6))
                            Text(a.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.launch(a.id) }
                    }
                }
                .padding(.top, 20)
            }
        }
    }
}

/// Строка недавно открытых над сеткой.
private struct RecentRow: View {
    @Bindable var model: MenuModel

    var body: some View {
        HStack(spacing: 22) {
            Text("Недавние").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            ForEach(model.recent) { a in
                Image(nsImage: model.icon(a.id)).resizable().frame(width: 48, height: 48)
                    .help(a.name)
                    .onTapGesture { model.launch(a.id) }
            }
        }
        .padding(.horizontal, 18).frame(height: 66)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}
