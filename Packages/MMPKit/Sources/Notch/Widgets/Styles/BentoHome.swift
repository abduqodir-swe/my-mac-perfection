import AppKit
import Core
import SwiftUI

// MARK: Модель сетки

/// Размер плитки бенто: S 1×1, W 2×1, T 1×2, L 2×2 (L — только герой).
enum BentoSize: String, CaseIterable, Identifiable {
    case s, w, t, l

    var id: String { rawValue }
    var cols: Int { self == .w || self == .l ? 2 : 1 }
    var rows: Int { self == .t || self == .l ? 2 : 1 }

    var title: String {
        switch self {
        case .s: String(localized: "Маленькая")
        case .w: String(localized: "Широкая")
        case .t: String(localized: "widget.size.tall", defaultValue: "Высокая")
        case .l: String(localized: "Большая, герой")
        }
    }
}

/// Плитка на странице: где стоит и какого размера.
struct BentoPlace: Identifiable, Equatable {
    let id: String
    let size: BentoSize
    let col: Int
    let row: Int
    let hero: Bool
}

/// Настройки бенто: размеры плиток и колонка героя.
enum BentoPrefs {
    static let sizesKey = "module.notch.bento.sizes"
    static let heroColKey = "module.notch.bento.heroCol"

    static var sizes: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: sizesKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: sizesKey) }
    }

    /// Размер, выбранный для виджета; не выбран — по смыслу: живым виджетам нужна ширина.
    static func size(_ id: String) -> BentoSize {
        if let raw = sizes[id], let s = BentoSize(rawValue: raw) { return s }
        return ["player", "calendar", "weather", "agents"].contains(id) ? .w : .s
    }

    static func setSize(_ id: String, _ s: BentoSize) {
        var all = sizes
        all[id] = s.rawValue
        sizes = all
    }

    /// Левая колонка героя (0…4); -1 — без героя.
    static var heroCol: Int {
        get { UserDefaults.standard.object(forKey: heroColKey) as? Int ?? 2 }
        set { UserDefaults.standard.set(newValue, forKey: heroColKey) }
    }
}

/// Готовые схемы из панели правки.
private enum BentoTemplate: CaseIterable, Identifiable {
    case heroCenter, heroLeft, wide, small
    var id: Self { self }
    var title: String {
        switch self {
        case .heroCenter: String(localized: "Герой в центре")
        case .heroLeft: String(localized: "Герой слева")
        case .wide: String(localized: "Без героя, широкие")
        case .small: String(localized: "Все маленькие")
        }
    }
    var symbol: String {
        switch self {
        case .heroCenter: "rectangle.center.inset.filled"
        case .heroLeft: "rectangle.lefthalf.inset.filled"
        case .wide: "rectangle.grid.1x2"
        case .small: "square.grid.3x2"
        }
    }
}

// MARK: Вид

/// «Главная» бенто: сетка 6×2 под вырезом, большой герой момента и плитки четырёх размеров.
/// Долгое нажатие — правка прямо в острове, панель встаёт в полосу у выреза.
struct BentoHome: View {
    let model: IslandModel

    static let cellW: CGFloat = 96
    static let cellH: CGFloat = 94
    static let gap: CGFloat = 8
    static let pad: CGFloat = 12
    static let gridH: CGFloat = 2 * cellH + gap
    static let radius: CGFloat = 18

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: 640, height: m.notch.height + 8 + gridH + 12)
    }

    @State private var appeared = false
    @State private var jiggle = false
    @State private var selected: String?
    /// Перетаскивание в правке: какая плитка, откуда начали и куда сдвинули.
    @State private var dragID: String?
    @State private var dragStart: CGPoint = .zero
    @State private var dragShift: CGSize = .zero
    /// С кем только что поменялись — чтобы плитки не дёргались туда-сюда, пока курсор над соседом.
    @State private var lastSwap: String?

    private var top: CGFloat { model.notch.height + 8 }

    var body: some View {
        let _ = model.tick
        let pages = Self.pages(model)
        let page = pages.isEmpty ? 0 : min(model.homePage, pages.count - 1)
        let editing = model.homeEditing
        let size = Self.size(model)
        ZStack(alignment: .topLeading) {
            // Щелчок мимо плиток в правке снимает выбор.
            Color.clear.contentShape(Rectangle())
                .onTapGesture { withAnimation(Springs.control) { selected = nil } }
                .allowsHitTesting(editing)
            if pages.isEmpty {
                emptyState
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(pages[page].enumerated()), id: \.element.id) { i, p in
                        tile(p, index: i, editing: editing)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .id(page)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 40)),
                                        removal: .opacity.combined(with: .offset(x: -40))))
            }
            if pages.count > 1 { dots(pages.count, page: page) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(.named("bento"))
        .overlay(alignment: .top) {
            if editing {
                toolbar(pages: pages, page: page)
                    .transition(.opacity.combined(with: .offset(y: -8)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            appeared = false
            withAnimation { appeared = true }
            if model.homeEditing { startJiggle() }
            model.homePager = { [model] dir in
                let n = Self.pages(model).count
                let next = min(max(model.homePage + dir, 0), max(n - 1, 0))
                guard next != model.homePage else { return false }
                withAnimation(Springs.island) { model.homePage = next }
                return true
            }
        }
        .onDisappear { model.homePager = nil }
        .onChange(of: model.homeEditing) { _, on in
            jiggle = false
            resetDrag()
            if on { startJiggle() } else { selected = nil }
        }
        // Плитка могла уйти со страницы посреди жеста — жест тогда отменён и onEnded не придёт.
        .onChange(of: page) { _, _ in resetDrag() }
        .animation(Springs.island, value: editing)
        .animation(Springs.island, value: page)
    }

    private func startJiggle() {
        withAnimation(.easeInOut(duration: 0.14).repeatForever(autoreverses: true)) { jiggle = true }
    }

    // MARK: Плитка

    private func tile(_ p: BentoPlace, index: Int, editing: Bool) -> some View {
        let r = Self.rect(p, top: top)
        let dragging = dragID == p.id
        let w = Self.size(model).width
        // Откуда вылетает: из центра выреза. Чем дальше плитка, тем позже прилетает.
        let from = CGPoint(x: w / 2, y: model.notch.height / 2)
        let dx = (from.x - r.midX) * 0.9, dy = (from.y - r.midY) * 0.9
        let delay = 0.05 + Double(hypot(dx, dy) / 330) * 0.26
        let pos = dragging ? dragPos(r) : r.origin
        return BentoTile(model: model, place: p, rect: r, editing: editing, selected: editing && selected == p.id, dragging: dragging)
            .frame(width: r.width, height: r.height)
            .modifier(BentoFly(on: appeared, dx: dx, dy: dy))
            .animation(HomeAnim.spring(0.55, 0.7, delay: delay), value: appeared)
            // Правка: покачивание (соседи — в противофазе), «−» и значок «Авто» у героя.
            .rotationEffect(.degrees(editing && !dragging ? (jiggle ? 1 : -1) * (index.isMultiple(of: 2) ? 0.9 : -0.75) * (p.hero ? 0.5 : 1) : 0))
            .overlay(alignment: .topLeading) {
                if editing {
                    Button { remove(p.id) } label: {
                        Image(systemName: "minus").font(.system(size: 9, weight: .black)).foregroundStyle(Palette.textPrimary)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color(hex: 0x48484A)))
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 1))
                    }
                    .buttonStyle(IslandPressStyle())
                    .offset(x: -5, y: -5)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
                }
            }
            .overlay(alignment: .topTrailing) {
                if editing, p.hero { autoChip(p.id).padding(7).transition(.scale(scale: 0.5).combined(with: .opacity)) }
            }
            .scaleEffect(dragging ? 1.05 : 1)
            .shadow(color: .black.opacity(dragging ? 0.6 : 0), radius: 14, y: 8)
            .offset(x: pos.x, y: pos.y)
            .zIndex(dragging ? 2 : (p.hero ? 1 : 0))
            // «Пуф»: убранная плитка сжимается в точку, новая вырастает из неё.
            // Переход действует поверх сдвига, поэтому опорная точка — центр плитки в координатах сетки.
            .transition(.scale(scale: 0.05, anchor: UnitPoint(x: r.midX / r.width, y: r.midY / r.height)).combined(with: .opacity))
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("bento"))
                .onChanged { v in drag(p, v.translation) }
                .onEnded { _ in endDrag() },
                     including: editing ? .all : .subviews)
            .onLongPressGesture(minimumDuration: 0.45, maximumDistance: 8) {
                guard !model.homeEditing else { return }
                Haptics.tap()
                withAnimation(Springs.island) { model.homeEditing = true; selected = p.id }
            }
            .contextMenu {
                Button("Изменить виджеты") { withAnimation(Springs.island) { model.homeEditing = true; selected = p.id } }
            }
            .simultaneousGesture(TapGesture().onEnded {
                guard model.homeEditing else { return }
                Haptics.tap()
                withAnimation(Springs.control) { selected = selected == p.id ? nil : p.id }
            }, including: editing ? .all : .subviews)
    }

    /// «✦ Авто» на герое: щелчок закрепляет героя вручную или возвращает автовыбор.
    private func autoChip(_ id: String) -> some View {
        let pinned = IslandPrefs.heroPin == id
        return Button { model.pinHero(pinned ? nil : id) } label: {
            HStack(spacing: 3) {
                Image(systemName: pinned ? "pin.fill" : "sparkle").font(.system(size: 8, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                Text(pinned ? String(localized: "Закреплён") : String(localized: "Авто")).font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(pinned ? Palette.textPrimary : Color(hex: 0xFDE68A))
            .padding(.horizontal, 7).frame(height: 18)
            .background(Capsule().fill(Color(hex: 0x2C2C2E)))
            .overlay(Capsule().strokeBorder(Color.black, lineWidth: 1.5))
        }
        .buttonStyle(IslandPressStyle())
        .help(pinned ? String(localized: "Вернуть автовыбор героя") : String(localized: "Закрепить этого героя"))
    }

    private var emptyState: some View {
        Button { withAnimation(Springs.island) { model.homeEditing = true } } label: {
            VStack(spacing: 6) {
                Image(systemName: "square.grid.3x2").font(.system(size: 22, weight: .medium))
                Text("Добавь виджеты").font(Typo.body)
            }
            .foregroundStyle(Palette.textSecondary)
            .frame(width: Self.size(model).width - 2 * Self.pad, height: Self.gridH)
            .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .strokeBorder(Palette.textSecondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: Self.pad, y: top)
    }

    /// Точки страниц под сеткой.
    private func dots(_ n: Int, page: Int) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<n, id: \.self) { i in
                Capsule().fill(Color.white.opacity(i == page ? 0.9 : 0.25))
                    .frame(width: i == page ? 12 : 5, height: 4)
                    .contentShape(Rectangle().inset(by: -4))
                    .onTapGesture { withAnimation(Springs.island) { model.homePage = i } }
            }
        }
        .animation(Springs.control, value: page)
        .frame(width: Self.size(model).width)
        .offset(y: Self.size(model).height - 8)
    }

    // MARK: Панель правки в полосе у выреза

    private func toolbar(pages: [[BentoPlace]], page: Int) -> some View {
        let chosen = Set(IslandPrefs.widgets)
        let rest = WidgetEntry.all.filter { !chosen.contains($0.id) }
        let current = selected.flatMap { id in pages.lazy.flatMap { $0 }.first { $0.id == id } }
        let h = min(22, max(model.notch.height - 4, 18))
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(rest) { e in
                        Button { add(e.id) } label: { Label(e.title, systemImage: e.symbol) }
                    }
                } label: {
                    Label("Виджет", systemImage: "plus").font(.system(size: 11, weight: .semibold))
                }
                .modifier(BentoBarMenu(height: h))
                .disabled(rest.isEmpty)
                Menu {
                    ForEach(BentoTemplate.allCases) { t in
                        Button { apply(t) } label: { Label(t.title, systemImage: t.symbol) }
                    }
                } label: {
                    Label("Шаблоны", systemImage: "square.grid.3x3.square").font(.system(size: 11, weight: .semibold))
                }
                .modifier(BentoBarMenu(height: h))
            }
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: model.notch.width)
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(BentoSize.allCases) { s in
                        let on = current?.size == s
                        Button { if let id = current?.id { setSize(id, s) } } label: {
                            BentoGlyph(size: s, on: on).frame(width: 24, height: h - 4)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Palette.textPrimary : Color.clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(IslandPressStyle())
                        .help(s.title)
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.13)))
                .opacity(current == nil ? 0.35 : 1)
                .disabled(current == nil)
                .help(current == nil ? String(localized: "Выбери плитку щелчком") : "")
                .animation(Springs.control, value: current?.size)
                Button { withAnimation(Springs.island) { model.homeEditing = false } } label: {
                    Text("Готово").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 11).frame(height: h)
                        .background(Capsule().fill(Palette.textPrimary))
                }
                .buttonStyle(IslandPressStyle())
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: model.notch.height)
    }

    // MARK: Раскладка

    static func rect(_ p: BentoPlace, top: CGFloat) -> CGRect {
        CGRect(x: pad + CGFloat(p.col) * (cellW + gap), y: top + CGFloat(p.row) * (cellH + gap),
               width: CGFloat(p.size.cols) * cellW + CGFloat(p.size.cols - 1) * gap,
               height: CGFloat(p.size.rows) * cellH + CGFloat(p.size.rows - 1) * gap)
    }

    /// Страницы: герой встаёт в свою колонку первой страницы, остальные — в первое свободное место
    /// по колонкам сверху вниз; что не влезло в 12 ячеек — на следующую страницу.
    static func pages(_ m: IslandModel) -> [[BentoPlace]] {
        pages(m, ids: m.homeIDs)
    }

    /// То же для произвольного порядка — чтобы примерить перестановку, не трогая настройки.
    static func pages(_ m: IslandModel, ids: [String]) -> [[BentoPlace]] {
        let heroCol = BentoPrefs.heroCol
        let hero = heroCol >= 0 ? m.hero.flatMap { ids.contains($0) ? $0 : nil } : nil
        var grids: [[[Bool]]] = []
        var pages: [[BentoPlace]] = []

        func fits(_ g: [[Bool]], _ s: BentoSize, _ c: Int, _ r: Int) -> Bool {
            guard c + s.cols <= 6, r + s.rows <= 2 else { return false }
            for i in c..<(c + s.cols) { for j in r..<(r + s.rows) where g[i][j] { return false } }
            return true
        }
        func put(_ id: String, _ s: BentoSize, _ p: Int, _ c: Int, _ r: Int, hero: Bool) {
            for i in c..<(c + s.cols) { for j in r..<(r + s.rows) { grids[p][i][j] = true } }
            pages[p].append(BentoPlace(id: id, size: s, col: c, row: r, hero: hero))
        }
        func newPage() {
            grids.append(Array(repeating: [false, false], count: 6))
            pages.append([])
        }
        func place(_ id: String, _ s: BentoSize) {
            for p in pages.indices {
                for c in 0..<6 { for r in 0..<2 where fits(grids[p], s, c, r) { put(id, s, p, c, r, hero: false); return } }
            }
            newPage()
            put(id, s, pages.count - 1, 0, 0, hero: false)
        }

        if let hero {
            newPage()
            put(hero, .l, 0, min(max(heroCol, 0), 4), 0, hero: true)
        }
        for id in ids where id != hero {
            let s = BentoPrefs.size(id)
            // L бывает только у героя; без героя большая плитка становится широкой.
            place(id, s == .l ? .w : s)
        }
        return pages
    }

    // MARK: Правка

    private func change(_ body: () -> Void) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) {
            body()
            model.widgetsChanged()
        }
    }

    private func remove(_ id: String) {
        Haptics.tap()
        if IslandPrefs.heroPin == id { IslandPrefs.heroPin = nil }
        change {
            IslandPrefs.widgets.removeAll { $0 == id }
            if selected == id { selected = nil }
        }
    }

    private func add(_ id: String) {
        Haptics.tap()
        change {
            IslandPrefs.widgets.append(id)
            // Новый — туда, куда он встал; туда и листаем.
            let pages = Self.pages(model)
            model.homePage = pages.firstIndex { $0.contains { $0.id == id } } ?? 0
            selected = id
        }
        model.hub?.refresh()
    }

    /// Размер из панели. L делает плитку героем (прежний герой уменьшается до широкой);
    /// герой, которому выбрали размер поменьше, — значит, героя не нужно.
    private func setSize(_ id: String, _ s: BentoSize) {
        Haptics.tap()
        let place = Self.pages(model).lazy.flatMap { $0 }.first { $0.id == id }
        if s == .l {
            guard place?.hero != true else { return }
            if let old = Self.pages(model).lazy.flatMap({ $0 }).first(where: { $0.hero }), BentoPrefs.size(old.id) == .l {
                BentoPrefs.setSize(old.id, .w)
            }
            change {
                BentoPrefs.setSize(id, .l)
                if BentoPrefs.heroCol < 0 { BentoPrefs.heroCol = 2 }
            }
            model.pinHero(id)
        } else {
            change {
                BentoPrefs.setSize(id, s)
                if place?.hero == true {
                    BentoPrefs.heroCol = -1
                    IslandPrefs.heroPin = nil
                }
            }
        }
        // Плитка могла уехать на другую страницу — показать её.
        if let p = Self.pages(model).firstIndex(where: { $0.contains { $0.id == id } }), p != model.homePage {
            withAnimation(Springs.island) { model.homePage = p }
        }
    }

    private func apply(_ t: BentoTemplate) {
        Haptics.tap()
        let ids = model.homeIDs
        let hero = model.hero
        change {
            var sizes = BentoPrefs.sizes
            switch t {
            case .heroCenter, .heroLeft:
                BentoPrefs.heroCol = t == .heroCenter ? 2 : 0
                // Двое следующих — широкие, остальные маленькие.
                var wide = 0
                for id in ids where id != hero {
                    sizes[id] = (wide < 2 ? BentoSize.w : .s).rawValue
                    wide += 1
                }
            case .wide:
                BentoPrefs.heroCol = -1
                for id in ids { sizes[id] = BentoSize.w.rawValue }
            case .small:
                BentoPrefs.heroCol = -1
                for id in ids { sizes[id] = BentoSize.s.rawValue }
            }
            BentoPrefs.sizes = sizes
            model.homePage = 0
        }
    }

    /// Плитку тянут: центр над соседом — меняются местами, соседи перетекают пружиной.
    /// Героя тянут вбок — он переезжает в другую колонку.
    private func drag(_ p: BentoPlace, _ t: CGSize) {
        guard model.homeEditing else { return }
        let r = Self.rect(p, top: top)
        if dragID != p.id {
            dragID = p.id
            dragStart = r.origin
            lastSwap = nil
            selected = p.id
        }
        dragShift = t
        if p.hero {
            let col = min(max(Int(((dragPos(r).x - Self.pad) / (Self.cellW + Self.gap)).rounded()), 0), 4)
            if col != BentoPrefs.heroCol {
                change { BentoPrefs.heroCol = col }
                Haptics.tap()
            }
            return
        }
        // Центр по нарисованной (зажатой в сетку) позиции — попадание совпадает с тем, что видно.
        let at = dragPos(r)
        let centre = CGPoint(x: at.x + r.width / 2, y: at.y + r.height / 2)
        let pages = Self.pages(model)
        guard let pageIndex = pages.firstIndex(where: { $0.contains { $0.id == p.id } }) else { return }
        let target = pages[pageIndex].first { $0.id != p.id && !$0.hero && Self.rect($0, top: top).contains(centre) }
        guard let target else { lastSwap = nil; return }
        guard target.id != lastSwap else { return }
        var list = IslandPrefs.widgets
        guard let i = list.firstIndex(of: p.id), let j = list.firstIndex(of: target.id) else { return }
        list.swapAt(i, j)
        // Перестановка разных размеров меняет упаковку: если кто-то из двоих уедет на другую страницу,
        // плитка пропадёт из-под курсора и жест оборвётся. Такой обмен просто не делаем.
        let known = Set(WidgetEntry.all.map(\.id))
        let trial = Self.pages(model, ids: list.filter(known.contains))
        let stays = { (id: String) in trial.firstIndex { $0.contains { $0.id == id } } == pageIndex }
        guard stays(p.id), stays(target.id) else { return }
        lastSwap = target.id
        change { IslandPrefs.widgets = list }
        Haptics.tap()
    }

    /// Где рисовать тянущуюся плитку: не выше полосы выреза и не за краями острова.
    private func dragPos(_ r: CGRect) -> CGPoint {
        let size = Self.size(model)
        let x = dragStart.x + dragShift.width, y = dragStart.y + dragShift.height
        return CGPoint(x: min(max(x, 0), size.width - r.width),
                       y: min(max(y, top - 6), size.height - r.height))
    }

    /// Сброс без анимации — для случаев, когда жест оборвался и onEnded не придёт.
    private func resetDrag() {
        dragID = nil
        dragShift = .zero
        lastSwap = nil
    }

    private func endDrag() {
        guard dragID != nil else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.7)) {
            dragID = nil
            dragShift = .zero
        }
        lastSwap = nil
    }
}

/// Вылет из выреза: маленькая и размытая плитка летит на своё место и становится чёткой.
private struct BentoFly: ViewModifier {
    let on: Bool
    let dx: CGFloat
    let dy: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(on ? 1 : 0.3)
            .offset(x: on ? 0 : dx, y: on ? 0 : dy)
            .blur(radius: on ? 0 : 8)
            .opacity(on ? 1 : 0)
    }
}

/// Кнопка-меню в панели правки.
private struct BentoBarMenu: ViewModifier {
    let height: CGFloat
    func body(content: Content) -> some View {
        content
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, 9).frame(height: height)
            .background(Capsule().fill(Color.white.opacity(0.13)))
            .fixedSize()
    }
}

/// Значок размера: рамка в пропорциях плитки.
private struct BentoGlyph: View {
    let size: BentoSize
    let on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(on ? Color.black.opacity(0.25) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous)
                .strokeBorder(on ? Color.black : Color.white.opacity(0.65), lineWidth: 1.5))
            .frame(width: size.cols == 2 ? 13 : 7, height: size.rows == 2 ? 13 : 7)
    }
}

// MARK: Плитка

/// Плитка: тёмная подложка с оттенком виджета, наклон за курсором и блик; щелчок раскрывает вкладку из неё.
private struct BentoTile: View {
    let model: IslandModel
    let place: BentoPlace
    let rect: CGRect
    let editing: Bool
    let selected: Bool
    let dragging: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BentoHome.radius, style: .continuous)
        // Курсор над плиткой: -0.5…0.5 по осям.
        let tilt: CGPoint? = {
            guard !editing, let p = model.pointer, rect.contains(p) else { return nil }
            return CGPoint(x: (p.x - rect.midX) / rect.width, y: (p.y - rect.midY) / rect.height)
        }()
        let tint = model.entry(place.id)?.tint ?? Palette.textSecondary
        ZStack {
            shape.fill(Color.white.opacity(0.07))
            // Лёгкий оттенок виджета из угла: сетка читается по цветам.
            RadialGradient(colors: [tint.opacity(place.hero ? 0.26 : 0.16), .clear], center: .topLeading,
                           startRadius: 0, endRadius: max(rect.width, rect.height) * 0.9)
            ZStack {
                content.id(place.size)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92)).animation(.spring(response: 0.45, dampingFraction: 0.8).delay(0.08)),
                                            removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
            .frame(width: rect.width, height: rect.height)
            .allowsHitTesting(!editing)
            if let t = tilt {
                RadialGradient(colors: [Color.white.opacity(0.14), .clear], center: UnitPoint(x: t.x + 0.5, y: t.y + 0.5),
                               startRadius: 0, endRadius: rect.width * 0.7)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(selected ? 0.6 : (tilt == nil ? 0.06 : 0.16)), lineWidth: selected ? 1.5 : 1))
        .shadow(color: .white.opacity(selected ? 0.12 : 0), radius: 11)
        .rotation3DEffect(.degrees(Double(tilt?.x ?? 0) * (place.hero ? 6 : 9)), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(-(tilt?.y ?? 0)) * (place.hero ? 6 : 9)), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .scaleEffect(tilt == nil ? 1 : 1.03)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: tilt)
        .animation(Springs.control, value: selected)
        .contentShape(shape)
        .onTapGesture {
            guard !editing else { return }
            let w = model.bodySize.width, h = model.bodySize.height
            model.openWidget(place.id, anchor: UnitPoint(x: rect.midX / max(w, 1), y: rect.midY / max(h, 1)))
        }
    }

    /// Логический размер для виджетов: широкой плитке нужен «широкий» вид (шире 200).
    private var logical: CGSize {
        CGSize(width: place.size.cols == 2 ? max(rect.width, 201) : rect.width, height: rect.height)
    }

    @ViewBuilder private var content: some View {
        if place.size == .l {
            BentoHeroContent(model: model, id: place.id, size: rect.size, logical: logical)
        } else if let b = BuiltinWidget(rawValue: place.id) {
            BuiltinWidgetView(model: model, widget: b, size: logical)
        } else if let w = IslandExtras.shared.widgets.first(where: { $0.id == place.id }) {
            w.view(rect.size)
        }
    }
}

// MARK: Герой

/// Содержимое героя 2×2: у музыки, календаря, таймера и погоды — свой крупный вид, у прочих — широкий.
private struct BentoHeroContent: View {
    let model: IslandModel
    let id: String
    let size: CGSize
    let logical: CGSize

    var body: some View {
        switch BuiltinWidget(rawValue: id) {
        case .player?:
            if let info = model.player?.info { BentoHeroPlayer(model: model, info: info) } else { fallback }
        case .calendar?:
            BentoHeroCalendar(model: model)
        case .timer?:
            if let t = model.timer { BentoHeroTimer(timer: t, tick: model.tick) } else { fallback }
        case .weather?:
            if let w = model.hub?.weather, w.data != nil { BentoHeroWeather(service: w) } else { fallback }
        default:
            fallback
        }
    }

    @ViewBuilder private var fallback: some View {
        if let b = BuiltinWidget(rawValue: id) {
            BuiltinWidgetView(model: model, widget: b, size: logical)
        } else if let w = IslandExtras.shared.widgets.first(where: { $0.id == id }) {
            w.view(size)
        }
    }
}

/// Музыка крупно: большая обложка на её же цветах, эквалайзер, прогресс и кнопки.
private struct BentoHeroPlayer: View {
    let model: IslandModel
    let info: NowPlayingInfo

    var body: some View {
        let colors = info.palette.prefix(3).map { Color(nsColor: $0) }
        let accent = colors.first ?? BuiltinWidget.player.tint
        ZStack {
            if !colors.isEmpty { GlowBackground(colors: colors, playing: info.playing) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    artwork
                    Spacer(minLength: 0)
                    BentoEqualizer(playing: info.playing, tint: accent).frame(width: 22, height: 18)
                }
                Spacer(minLength: 6)
                Text(info.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(info.artist).font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                progress.padding(.top, 7)
                HStack(spacing: 22) {
                    control("backward.fill", 13) { model.player?.send(.previous) }
                    control(info.playing ? "pause.fill" : "play.fill", 19) { model.player?.send(.toggle) }
                    control("forward.fill", 13) { model.player?.send(.next) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
            }
            .padding(14)
        }
    }

    private var artwork: some View {
        Group {
            if let a = info.artwork {
                Image(nsImage: a).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack { Color.white.opacity(0.1); Image(systemName: "music.note").font(.system(size: 24)).foregroundStyle(Palette.textSecondary) }
            }
        }
        .frame(width: 74, height: 74)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 5)
        .scaleEffect(info.playing ? 1 : 0.9, anchor: .topLeading)
        .animation(.spring(response: 0.4, dampingFraction: 0.6), value: info.playing)
    }

    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let pos = info.position(at: ctx.date) ?? 0
            let f = info.duration.map { $0 > 0 ? min(max(pos / $0, 0), 1) : 0 } ?? 0
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(Palette.textPrimary).frame(width: max(4, g.size.width * f))
                        .animation(.linear(duration: 1), value: f)
                }
            }
            .frame(height: 4)
        }
    }

    private func control(_ symbol: String, _ pt: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: { action(); Haptics.tap() }) {
            Image(systemName: symbol).font(.system(size: pt, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: pt + 12, height: pt + 10).contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
    }
}

/// Эквалайзер: столбики прыгают, пока играет; на паузе опускаются.
private struct BentoEqualizer: View {
    let playing: Bool
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let v = playing ? 0.3 + 0.7 * abs(sin(t * (5.1 + Double(i) * 1.7) + Double(i) * 1.3)) : 0.18
                    Capsule().fill(tint).frame(width: 3, height: max(3, 18 * v))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

/// Календарь крупно: большой обратный отсчёт до встречи или остаток идущей.
private struct BentoHeroCalendar: View {
    let model: IslandModel

    var body: some View {
        let _ = model.tick
        let tint = BuiltinWidget.calendar.tint
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let now = ctx.date
            let event = (model.calendar?.events ?? []).first { !$0.allDay && $0.end > now }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(now.formatted(.dateTime.weekday(.abbreviated).day().locale(AppLocale.current)).uppercased())
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
                    Spacer()
                    Image(systemName: "calendar").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 4)
                if let e = event { eventView(e, now: now) } else { freeDay(now) }
            }
            .padding(14)
        }
    }

    @ViewBuilder private func eventView(_ e: IslandEvent, now: Date) -> some View {
        let color = Color(nsColor: e.color)
        let live = e.isNow(now)
        let mins = Int((e.start.timeIntervalSince(now) / 60).rounded(.up))
        let left = Int((e.end.timeIntervalSince(now) / 60).rounded(.up))
        Text(live ? String(localized: "идёт сейчас · ещё") : (mins < 60 ? String(localized: "через") : (Calendar.current.isDate(e.start, inSameDayAs: now) ? String(localized: "сегодня в") : String(localized: "завтра в"))))
            .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
        if live || mins < 60 {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(max(live ? left : mins, 1))")
                    .font(.system(size: 50, weight: .semibold, design: .rounded))
                    .foregroundStyle(live ? Palette.textPrimary : tint(mins))
                    .contentTransition(.numericText(countsDown: true))
                Text("мин").font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(Palette.textSecondary)
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: live ? left : mins)
        } else {
            Text(e.start.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 40, weight: .semibold, design: .rounded)).foregroundStyle(Palette.textPrimary)
        }
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 3, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(e.start.formatted(date: .omitted, time: .shortened) + "–" + e.end.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10)).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
        }
        .padding(.top, 4)
        // Полоска: сколько прошло встречи, или как близко её начало (последний час).
        let f: Double = live ? now.timeIntervalSince(e.start) / max(e.end.timeIntervalSince(e.start), 1) : max(0, 1 - Double(mins) / 60)
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(color).frame(width: max(4, g.size.width * min(max(f, 0), 1)))
            }
        }
        .frame(height: 4)
        .padding(.top, 8)
    }

    /// Чем ближе встреча, тем краснее отсчёт.
    private func tint(_ mins: Int) -> Color {
        mins <= 10 ? BuiltinWidget.calendar.tint : (mins <= 30 ? Color(hex: 0xFCA5A5) : Palette.textPrimary)
    }

    private func freeDay(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(now.formatted(.dateTime.day())).font(.system(size: 64, weight: .semibold, design: .rounded)).foregroundStyle(Palette.textPrimary)
            Text(now.formatted(.dateTime.weekday(.wide).month(.wide).locale(AppLocale.current)))
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 6)
            Text(model.calendar?.access == .denied ? String(localized: "Нет доступа к календарю") : String(localized: "Сегодня встреч нет"))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// Таймер крупно: большое кольцо с остатком, под ним — управление или быстрый запуск.
private struct BentoHeroTimer: View {
    let timer: IslandTimer
    let tick: Int

    var body: some View {
        let t = timer
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let active = t.isActive
            let tint = t.tint
            VStack(spacing: 10) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.1), lineWidth: 7)
                    Circle().trim(from: 0, to: active ? max(0.001, 1 - t.progress(at: ctx.date)) : 1)
                        .stroke(tint.opacity(active ? 1 : 0.35), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: tint.opacity(active ? 0.7 : 0), radius: 9)
                        .animation(.linear(duration: 1), value: ctx.date)
                    VStack(spacing: 1) {
                        Text(t.state == .finished ? "0:00" : IslandTimer.format(active ? t.remaining(at: ctx.date) : t.duration))
                            .font(.system(size: 25, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Palette.textPrimary)
                            .contentTransition(.numericText(countsDown: true))
                            .animation(.default, value: ctx.date)
                        Text(t.mode == .pomodoro ? t.phase.title : (t.state == .finished ? String(localized: "Время вышло") : String(localized: "Таймер")))
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(tint).lineLimit(1)
                    }
                }
                .frame(width: 112, height: 112)
                .contentShape(Circle())
                .onTapGesture { active ? t.toggle() : t.start(); Haptics.tap() }
                HStack(spacing: 6) {
                    if active {
                        chip(running ? String(localized: "timer.pause", defaultValue: "Пауза") : String(localized: "timer.resume", defaultValue: "Дальше")) { t.toggle() }
                        chip(String(localized: "+1 мин")) { t.add(60) }
                        chip(String(localized: "Стоп")) { t.stop() }
                    } else {
                        ForEach([5, 15, 25], id: \.self) { m in chip(String(localized: "\(m) мин")) { t.start(TimeInterval(m * 60)) } }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RadialGradient(colors: [tint.opacity(active ? 0.22 : 0.08), .clear], center: .init(x: 0.5, y: 0.38),
                                       startRadius: 0, endRadius: 120))
        }
    }

    private var running: Bool {
        if case .running = timer.state { return true }
        return false
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.tap() } label: {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(IslandPressStyle())
    }
}

/// Погода крупно: большое живое небо, температура и почасовой прогноз.
private struct BentoHeroWeather: View {
    let service: WeatherService

    var body: some View {
        if let d = service.data {
            let sky = Sky(code: d.code)
            ZStack {
                SkyView(sky: sky, day: d.isDay)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Image(systemName: "location.fill").font(.system(size: 8))
                        Text(service.place?.name ?? "").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    Text("\(Int(WeatherUnits.temp(d.temp).rounded()))°").font(.system(size: 50, weight: .medium, design: .rounded)).foregroundStyle(.white)
                        .contentTransition(.numericText(value: d.temp))
                    HStack(spacing: 4) {
                        Image(systemName: sky.symbol(day: d.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 11))
                        Text(sky.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        if let today = d.days.first {
                            Text("↑\(Int(WeatherUnits.temp(today.max).rounded()))° ↓\(Int(WeatherUnits.temp(today.min).rounded()))°").font(.system(size: 10, weight: .medium)).opacity(0.75)
                        }
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    Spacer(minLength: 4)
                    HStack(spacing: 0) {
                        ForEach(d.hours.prefix(5), id: \.time) { h in
                            VStack(spacing: 4) {
                                Text(WeatherWidget.hour(h.time, d.timeZone)).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                                Image(systemName: Sky(code: h.code).symbol(day: h.isDay)).symbolRenderingMode(.multicolor)
                                    .font(.system(size: 13)).frame(height: 16)
                                Text("\(Int(WeatherUnits.temp(h.temp).rounded()))°").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.14)))
                }
                .padding(14)
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            }
            .onAppear { service.refreshIfStale() }
        }
    }
}
