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
                    if model.openFolder != nil { withAnimation(.folderClose) { model.openFolder = nil } } else { model.onClose() }
                }
            switch model.style {
            case .classic, .recent:
                content
                    .padding(.horizontal, 60).padding(.top, 44).padding(.bottom, 36)
            case .glass:
                content
                    .padding(28)
                    .frame(width: min(model.size.width * 0.72, 1100), height: min(model.size.height * 0.74, 760))
                    .liquidGlass(in: RoundedRectangle(cornerRadius: 34, style: .continuous))
                    .scaleEffect(0.92 + 0.08 * r)
            }
            if let f = model.openFolder {
                FolderOverlay(model: model, folder: f)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.85).combined(with: .opacity),
                        removal: .scale(scale: 0.96).combined(with: .opacity)))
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
        // Папку закрыли (после переименования фокус был в её имени) — набор снова идёт в поиск.
        .onChange(of: model.openFolderID) { _, id in if id == nil { searchFocused = true } }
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
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextField("Поиск", text: $text)
                .textFieldStyle(.plain).font(.system(size: 13))
                .focused(focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).focusable(false)
                .accessibilityLabel(Text("Очистить"))
            }
        }
        .padding(.horizontal, 9).frame(width: 240, height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
    }
}

extension Animation {
    /// Папка закрывается быстрее, чем открывается.
    static let folderClose = Animation.smooth(duration: 0.2)
}

/// Отклик на нажатие: сразу чуть меньше, отпустил — пружиной обратно.
private struct PressScale: ViewModifier {
    @GestureState private var pressed = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 0.96 : 1)
            .animation(pressed ? nil : .spring(duration: 0.22), value: pressed)
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, s, _ in s = true })
    }
}

/// Подпись под значком: белая с мягкой тенью, читается на любых обоях.
private struct IconLabel: View {
    let text: String
    let width: CGFloat

    var body: some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: width)
    }
}

/// Размер значка по ширине ячейки (как в старом меню — крупные).
private func iconSize(_ model: MenuModel, width: CGFloat) -> CGFloat {
    min(width / CGFloat(model.grid.cols) * 0.58, model.style == .glass ? 84 : 108)
}

/// Страницы, листаются по горизонтали; точки страниц внизу.
/// Строятся только текущая, соседние и те, мимо которых уже листали: сотни значков на дальних страницах
/// не собираются в момент открытия.
private struct Pager: View {
    @Bindable var model: MenuModel
    /// Какие страницы уже строились с открытия меню (текущая ± 1 и всё, через что пролистали).
    @State private var built = -1...1

    var body: some View {
        GeometryReader { g in
            let pages = model.shownPages
            let w = g.size.width
            // Новая страница входит в диапазон в том же проходе, что и смена страницы: пролёт не показывает пустых.
            let span = min(built.lowerBound, model.page - 1)...max(built.upperBound, model.page + 1)
            VStack(spacing: 14) {
                HStack(spacing: 0) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { i, entries in
                        Group {
                            if span.contains(i) {
                                PageGrid(model: model, entries: entries, size: CGSize(width: w, height: g.size.height - 30))
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: w)
                    }
                }
                .offset(x: -CGFloat(model.page) * w)
                .frame(width: w, alignment: .leading)
                .clipped()
                .animation(.spring(duration: 0.45, bounce: 0.12), value: model.page)
                // Точки 7 pt через 16 pt; щёлкать можно по всей клетке 16 × 16. Одна страница — точек нет.
                HStack(spacing: 0) {
                    if model.pages.count > 1 {
                        ForEach(0..<model.pages.count, id: \.self) { i in
                            Circle().fill(Color.white.opacity(i == model.page ? 1 : 0.4)).frame(width: 7, height: 7)
                                .shadow(color: .black.opacity(0.25), radius: 1)
                                .frame(width: 16, height: 16).contentShape(Rectangle())
                                .onTapGesture { model.page = i }
                        }
                    }
                }
                .frame(height: 16)
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                let f = proxy.frame(in: .named("menu"))
                return CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height - 30)
            } action: { model.gridFrame = $0 }
            .onChange(of: model.page) { _, p in
                built = min(built.lowerBound, p - 1)...max(built.upperBound, p + 1)
            }
            // Меню открыли заново (с первой страницы) — снова только ближние страницы.
            // Ход открытия (reveal) здесь не читаем: иначе вид пересчитывался бы на каждом кадре анимации.
            .onChange(of: model.opens) { built = -1...1 }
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
        // Состояние перетаскивания и запуска читаем здесь и отдаём ячейкам готовыми флагами:
        // движение руки не перестраивает каждую ячейку, только те, у которых флаг поменялся.
        let combine = model.drag?.combine, dragged = model.drag?.entry.id, launching = model.launching
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<cols, id: \.self) { col in
                        let i = row * cols + col
                        Group {
                            if i < entries.count {
                                let e = entries[i]
                                Cell(model: model, entry: e, icon: iconSize(model, width: size.width),
                                     isLaunching: launching == e.id, isCombineTarget: combine == e.id, isDragged: dragged == e.id)
                            }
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
    let isLaunching: Bool
    let isCombineTarget: Bool
    let isDragged: Bool
    /// Кнопка мыши нажата на ячейке: значок сразу чуть меньше; сбрасывается сам, даже если жест отменён.
    @GestureState private var pressed = false

    var body: some View {
        VStack(spacing: 7) {
            switch entry {
            case let .app(id):
                Image(nsImage: model.icon(id)).resizable().interpolation(.high)
                    .frame(width: icon, height: icon)
                    .scaleEffect(isLaunching ? 1.18 : pressed ? 0.96 : 1)
                    .animation(.easeOut(duration: 0.12), value: isLaunching)
                    .animation(pressed ? nil : .spring(duration: 0.22), value: pressed)
                IconLabel(text: model.app(id)?.name ?? "", width: icon * 1.5)
            case let .folder(f):
                FolderIcon(model: model, folder: f, size: icon)
                    .scaleEffect(pressed ? 0.96 : 1)
                    .animation(pressed ? nil : .spring(duration: 0.22), value: pressed)
                IconLabel(text: f.name, width: icon * 1.5)
            }
        }
        // Сюда бросают — значок под курсором подсвечен: будет папка.
        .background {
            if isCombineTarget {
                RoundedRectangle(cornerRadius: icon * 0.26, style: .continuous).fill(Color.white.opacity(0.22))
                    .frame(width: icon * 1.18, height: icon * 1.18).offset(y: -10)
            }
        }
        .scaleEffect(isCombineTarget ? 1.08 : 1)
        .opacity(isDragged ? 0 : 1)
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
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, s, _ in s = true })
        .contextMenu {
            if case let .app(id) = entry {
                Button("Показать в Finder") { if let a = model.app(id) { NSWorkspace.shared.activateFileViewerSelecting([a.url]) } }
                Button("Скрыть из меню") { withAnimation(.spring(duration: 0.3)) { model.hide(id) } }
            }
        }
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
    @State private var hovering = false
    @FocusState private var editing: Bool

    var body: some View {
        let cols = min(max(folder.apps.count, 3), 6)
        let icon: CGFloat = min(model.size.width / CGFloat(model.grid.cols) * 0.5, 92)
        VStack(spacing: 18) {
            // Имя можно править: под наведением — лёгкая подложка, при правке — заметнее.
            TextField("Папка", text: $name)
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(editing ? 0.14 : hovering ? 0.07 : 0)))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.15), value: hovering)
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
                    .modifier(PressScale())
                    .onTapGesture { model.launch(id) }
                    .contextMenu {
                        Button("Убрать из папки") { withAnimation(.spring(duration: 0.3)) { model.takeOut(id, from: folder.id) } }
                        Button("Скрыть из меню") { withAnimation(.spring(duration: 0.3)) { model.hide(id) } }
                    }
                }
            }
        }
        .padding(30)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 30, style: .continuous))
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
                Text("Ничего не найдено").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Первое найденное (его откроет Return) — на светлой нейтральной подложке, как выбор в списке.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: cols), spacing: 10) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                        VStack(spacing: 7) {
                            Image(nsImage: model.icon(a.id)).resizable().interpolation(.high).frame(width: icon, height: icon)
                            IconLabel(text: a.name, width: icon * 1.5)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: icon * 0.22 + 8, style: .continuous)
                            .fill(Color.white.opacity(i == 0 ? 0.12 : 0)))
                        .contentShape(Rectangle())
                        .modifier(PressScale())
                        .onTapGesture { model.launch(a.id) }
                    }
                }
                .padding(.top, 12)
            }
        }
    }
}

/// Строка недавно открытых над сеткой.
private struct RecentRow: View {
    @Bindable var model: MenuModel

    var body: some View {
        HStack(spacing: 22) {
            Text("Недавние").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            ForEach(model.recent) { a in
                Image(nsImage: model.icon(a.id)).resizable().interpolation(.high).frame(width: 48, height: 48)
                    .help(a.name)
                    .accessibilityLabel(Text(a.name))
                    .contentShape(Rectangle())
                    .modifier(PressScale())
                    .onTapGesture { model.launch(a.id) }
            }
        }
        .padding(.horizontal, 18).frame(height: 66)
        // Стекло, как у папок и стеклянной панели: белая заливка 8 % терялась на размытом фоне.
        .liquidGlass(in: Capsule())
    }
}
