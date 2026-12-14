import AppKit
import Core
import SwiftUI

/// Как раскладывать виджеты на «Главной».
enum HomeLayout: String, CaseIterable, Identifiable {
    /// Ряд в 4 квадрата: узкий виджет занимает один, широкий — два.
    case mixed
    case three
    case four
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mixed: String(localized: "Узкие и широкие")
        case .three: String(localized: "Три в ряд")
        case .four: String(localized: "Четыре в ряд")
        }
    }
    /// Подпись в панели правки острова.
    var short: String {
        switch self {
        case .mixed: String(localized: "Узкие и широкие")
        case .three: String(localized: "По 3")
        case .four: String(localized: "По 4")
        }
    }
}

/// Что открывает наведение (и щелчок) по острову.
enum HomeOpen: String, CaseIterable, Identifiable {
    case home, homeOrPlayer, lastTab
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: String(localized: "«Главную» с виджетами")
        case .homeOrPlayer: String(localized: "«Главную» или плеер при музыке")
        case .lastTab: String(localized: "Последнюю вкладку")
        }
    }
}

extension IslandPrefs {
    static let widgetsKey = "module.notch.widgets"
    static let wideKey = "module.notch.widgetWide"
    static let layoutKey = "module.notch.widgetLayout"
    static let openTargetKey = "module.notch.openTarget"

    /// Выбранные виджеты по порядку.
    static var widgets: [String] {
        get { UserDefaults.standard.stringArray(forKey: widgetsKey) ?? ["player", "weather", "calendar"] }
        set { UserDefaults.standard.set(newValue, forKey: widgetsKey) }
    }

    /// Какие виджеты широкие (в раскладке «Узкие и широкие»).
    static var wide: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: wideKey) ?? ["player"]) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: wideKey) }
    }

    static var layout: HomeLayout {
        get { HomeLayout(rawValue: UserDefaults.standard.string(forKey: layoutKey) ?? "") ?? .mixed }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: layoutKey) }
    }

    static var openTarget: HomeOpen { HomeOpen(rawValue: UserDefaults.standard.string(forKey: openTargetKey) ?? "") ?? .home }
}

/// Виджеты самого острова. Остальные приносят модули через `IslandExtras.shared.addWidget`.
enum BuiltinWidget: String, CaseIterable {
    case player, calendar, timer, weather, sun, clocks, rates, note, shelf, agents

    var title: String {
        switch self {
        case .player: String(localized: "Музыка")
        case .calendar: String(localized: "Календарь")
        case .timer: String(localized: "Таймер")
        case .weather: String(localized: "Погода")
        case .sun: String(localized: "Солнце и луна")
        case .clocks: String(localized: "Часы мира")
        case .rates: String(localized: "Курсы валют")
        case .note: String(localized: "Заметка")
        case .shelf: String(localized: "Полка")
        case .agents: String(localized: "AI-агенты")
        }
    }

    var symbol: String {
        switch self {
        case .player: "music.note"
        case .calendar: "calendar"
        case .timer: "timer"
        case .weather: "cloud.sun.fill"
        case .sun: "sunrise.fill"
        case .clocks: "globe"
        case .rates: "dollarsign.arrow.circlepath"
        case .note: "note.text"
        case .shelf: "tray.full.fill"
        case .agents: "sparkles"
        }
    }

    var tint: Color {
        switch self {
        case .player: Color(hex: 0xF472B6)
        case .calendar: Color(hex: 0xF87171)
        case .timer: Color(hex: 0xFB923C)
        case .weather: Color(hex: 0x60A5FA)
        case .sun: Color(hex: 0xFBBF24)
        case .clocks: Color(hex: 0x2DD4BF)
        case .rates: Color(hex: 0x34D399)
        case .note: Color(hex: 0xFDE047)
        case .shelf: ModuleColor.notch.color
        case .agents: Color(hex: 0xA78BFA)
        }
    }

    /// Что открывает щелчок по карточке.
    var tab: IslandContent? {
        switch self {
        case .player: .player
        case .calendar: .calendar
        case .timer: .timer
        case .shelf: .shelf
        case .weather: .widget("weather")
        default: nil
        }
    }
}

/// Строка каталога: и свои виджеты, и модульные.
struct WidgetEntry: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let tint: Color

    static var all: [WidgetEntry] { catalog().all }

    /// Строка каталога по имени — из кэша, без пересборки списка.
    static func entry(_ id: String) -> WidgetEntry? { catalog().byID[id] }

    /// Кэш каталога: пересобирается, только когда меняется набор модульных виджетов
    /// (язык меняется лишь с перезапуском).
    private static var cache: (key: [String], all: [WidgetEntry], byID: [String: WidgetEntry])?

    private static func catalog() -> (all: [WidgetEntry], byID: [String: WidgetEntry]) {
        // Чтение widgets заодно подписывает вид на их смену — как и раньше.
        let extras = IslandExtras.shared.widgets
        let key = extras.map(\.id)
        if let c = cache, c.key == key { return (c.all, c.byID) }
        let all = BuiltinWidget.allCases.map { WidgetEntry(id: $0.rawValue, title: $0.title, symbol: $0.symbol, tint: $0.tint) }
            + extras.map { WidgetEntry(id: $0.id, title: $0.title, symbol: $0.symbol, tint: $0.tint) }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        cache = (key, all, byID)
        return (all, byID)
    }
}

/// Карточка на странице: какой виджет и широкий ли.
struct HomeSlot: Identifiable, Equatable {
    let id: String
    let wide: Bool
}

extension IslandModel {
    static let homeWidth: CGFloat = 500
    static let homePad: CGFloat = 16
    static let cardGap: CGFloat = 8
    static let cardHeight: CGFloat = 108
    static let widgetBand: CGFloat = 196

    /// Высота «Главной» под вырезом: карточки, строка точек страниц, панель правки.
    var homeBand: CGFloat { 8 + Self.cardHeight + 26 + (homeEditing ? 40 : 0) }

    /// Выбранные виджеты, которые сейчас есть (модуль виджета может быть выключен).
    var homeIDs: [String] {
        let known = Set(WidgetEntry.all.map(\.id))
        return IslandPrefs.widgets.filter(known.contains)
    }

    /// Страницы: ряд заполняется по раскладке, лишнее — на следующую страницу.
    var homePages: [[HomeSlot]] {
        let layout = IslandPrefs.layout, wide = IslandPrefs.wide
        var pages: [[HomeSlot]] = [], page: [HomeSlot] = [], used = 0
        let capacity = layout == .three ? 3 : 4
        for id in homeIDs {
            let isWide = layout == .mixed && wide.contains(id)
            let units = isWide ? 2 : 1
            if used + units > capacity, !page.isEmpty { pages.append(page); page = []; used = 0 }
            page.append(HomeSlot(id: id, wide: isWide))
            used += units
        }
        if !page.isEmpty { pages.append(page) }
        return pages
    }

    /// Ширина карточки по раскладке.
    func cardWidth(_ slot: HomeSlot) -> CGFloat {
        let inner = max(Self.homeWidth, notch.width + 160) - 2 * Self.homePad
        switch IslandPrefs.layout {
        case .three: return (inner - 2 * Self.cardGap) / 3
        case .four: return (inner - 3 * Self.cardGap) / 4
        case .mixed:
            let unit = (inner - 3 * Self.cardGap) / 4
            return slot.wide ? 2 * unit + Self.cardGap : unit
        }
    }

    func widgetsChanged() {
        tick &+= 1
        onWidgetsChanged?()
    }

    /// Щелчок по виджету «Главной»: вкладка вырастает из него. `compact` — виджет показан сводкой (компликация, строка), а не целиком:
    /// тогда виджет без своей вкладки делает своё действие или открывает вкладку для сводки.
    func openWidget(_ id: String, anchor: UnitPoint, compact: Bool = false) {
        let extra = IslandExtras.shared.widgets.first { $0.id == id }
        if compact, BuiltinWidget(rawValue: id) == nil, let w = extra, w.tab == nil {
            if let tap = w.tap {
                tap()
                tick &+= 1
                Haptics.tap()
                return
            }
            if let t = w.glanceTab { return openTab(.extra(t), anchor: anchor) }
        }
        let tab: IslandContent? = BuiltinWidget(rawValue: id)?.tab ?? extra?.tab.map { .extra($0) }
        guard let tab else { return }
        openTab(tab, anchor: anchor)
    }

    private func openTab(_ tab: IslandContent, anchor: UnitPoint) {
        zoomAnchor = anchor
        setDevicesOpen(false)
        lastTab = tab
        content = tab
        Haptics.tap()
    }
}

/// «Главная» в виде ряда карточек: листается двумя пальцами вбок. Долгое нажатие или карандаш — правка.
struct CardsHome: View {
    let model: IslandModel
    @State private var frames: [String: CGRect] = [:]
    @State private var appeared = false
    @State private var jiggle = false
    /// Перетаскивание в правке: какая карточка и насколько сдвинута.
    @State private var dragID: String?
    @State private var dragX: CGFloat = 0

    var body: some View {
        let _ = model.tick
        let pages = model.homePages
        let page = pages.isEmpty ? 0 : min(model.homePage, pages.count - 1)
        VStack(spacing: 0) {
            if pages.isEmpty {
                emptyState
            } else {
                row(pages[page], pageIndex: page)
                    .id(page)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 30)), removal: .opacity.combined(with: .offset(x: -30))))
            }
            footer(pages: pages.count, page: page)
            if model.homeEditing {
                EditBar(model: model).transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.horizontal, IslandModel.homePad)
        .padding(.top, model.notch.height + 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(.named("home"))
        .onAppear {
            appeared = false
            withAnimation { appeared = true }
        }
        .onChange(of: model.homeEditing) { _, on in
            jiggle = false
            if on { withAnimation(.easeInOut(duration: 0.13).repeatForever(autoreverses: true)) { jiggle = true } }
        }
        .animation(Springs.island, value: model.homeEditing)
        .animation(Springs.island, value: page)
    }

    private func row(_ slots: [HomeSlot], pageIndex: Int) -> some View {
        HStack(spacing: IslandModel.cardGap) {
            ForEach(Array(slots.enumerated()), id: \.element.id) { i, slot in
                card(slot, index: i, count: slots.count)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: IslandModel.cardHeight)
    }

    private func card(_ slot: HomeSlot, index: Int, count: Int) -> some View {
        let w = model.cardWidth(slot)
        let size = CGSize(width: w, height: IslandModel.cardHeight)
        let editing = model.homeEditing
        let dragging = dragID == slot.id
        return WidgetCard(model: model, slot: slot, size: size, frame: frames[slot.id], editing: editing)
            .frame(width: w, height: IslandModel.cardHeight)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home")) } action: { frames[slot.id] = $0 }
            // Появление каскадом: карточки выезжают по очереди, с пружиной.
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.82)
            .offset(y: appeared ? 0 : -14)
            .blur(radius: appeared ? 0 : 6)
            .animation(HomeAnim.spring(0.5, 0.72, delay: 0.06 + Double(index) * 0.055), value: appeared)
            // Правка: покачивание, «−», смена размера, перетаскивание.
            .rotationEffect(.degrees(editing && !dragging ? (jiggle ? 1.1 : -1.1) * (index.isMultiple(of: 2) ? 1 : -1) : 0))
            .overlay(alignment: .topLeading) {
                if editing {
                    Button { remove(slot.id) } label: {
                        Image(systemName: "minus").font(.system(size: 9, weight: .black)).foregroundStyle(.black)
                            .frame(width: 18, height: 18).background(Circle().fill(Color.white))
                    }
                    .buttonStyle(IslandPressStyle())
                    .offset(x: -5, y: -5)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if editing, IslandPrefs.layout == .mixed {
                    Button { toggleWide(slot.id) } label: {
                        Image(systemName: slot.wide ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.right")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
                            .frame(width: 20, height: 20).background(Circle().fill(Color.white))
                    }
                    .buttonStyle(IslandPressStyle())
                    .offset(x: 5, y: 5)
                    .help(slot.wide ? String(localized: "Сделать узким") : String(localized: "Сделать широким"))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .offset(x: dragging ? dragX : 0)
            .scaleEffect(dragging ? 1.06 : 1)
            .shadow(color: .black.opacity(dragging ? 0.6 : 0), radius: 12, y: 6)
            .zIndex(dragging ? 1 : 0)
            .gesture(DragGesture(minimumDistance: 4).onChanged { v in drag(slot, v.translation.width) }.onEnded { _ in endDrag() },
                     including: editing ? .all : .subviews)
            .onLongPressGesture(minimumDuration: 0.5) {
                guard !editing else { return }
                Haptics.tap()
                withAnimation(Springs.island) { model.homeEditing = true }
            }
            .contextMenu {
                Button("Изменить виджеты") { withAnimation(Springs.island) { model.homeEditing = true } }
            }
    }

    private var emptyState: some View {
        Button { withAnimation(Springs.island) { model.homeEditing = true } } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus.square.dashed").font(.system(size: 22, weight: .medium))
                Text("Добавь виджеты").font(Typo.body)
            }
            .foregroundStyle(Palette.textSecondary)
            .frame(maxWidth: .infinity).frame(height: IslandModel.cardHeight)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Palette.textSecondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        }
        .buttonStyle(.plain)
    }

    /// Точки страниц посередине, карандаш правки справа.
    private func footer(pages: Int, page: Int) -> some View {
        ZStack {
            if pages > 1 {
                HStack(spacing: 5) {
                    ForEach(0..<pages, id: \.self) { i in
                        Capsule().fill(Color.white.opacity(i == page ? 0.9 : 0.25))
                            .frame(width: i == page ? 14 : 5, height: 5)
                            .onTapGesture { withAnimation(Springs.island) { model.homePage = i } }
                    }
                }
                .animation(Springs.control, value: page)
            }
            HStack {
                Spacer()
                if !model.homeEditing {
                    Button { withAnimation(Springs.island) { model.homeEditing = true } } label: {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.textSecondary)
                            .frame(width: 22, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(IslandPressStyle())
                    .help("Изменить виджеты")
                }
            }
        }
        .frame(height: 26)
    }

    // MARK: Правка

    private func remove(_ id: String) {
        Haptics.tap()
        withAnimation(Springs.island) {
            IslandPrefs.widgets.removeAll { $0 == id }
            model.widgetsChanged()
        }
    }

    private func toggleWide(_ id: String) {
        Haptics.tap()
        withAnimation(Springs.island) {
            var w = IslandPrefs.wide
            if w.contains(id) { w.remove(id) } else { w.insert(id) }
            IslandPrefs.wide = w
            model.widgetsChanged()
        }
    }

    /// Карточку тянут: прошла половину соседа — меняются местами (соседи разъезжаются пружиной).
    private func drag(_ slot: HomeSlot, _ dx: CGFloat) {
        if dragID != slot.id { dragID = slot.id }
        dragX = dx
        var list = IslandPrefs.widgets
        guard let i = list.firstIndex(of: slot.id), let page = model.homePages.first(where: { $0.contains(slot) }),
              let pi = page.firstIndex(of: slot) else { return }
        let gap = IslandModel.cardGap
        if dx > 0, pi + 1 < page.count {
            let next = page[pi + 1]
            let step = model.cardWidth(next) + gap
            if dx > step / 2, let j = list.firstIndex(of: next.id) {
                list.swapAt(i, j)
                withAnimation(Springs.control) { IslandPrefs.widgets = list; model.widgetsChanged() }
                dragX -= step
                Haptics.tap()
            }
        } else if dx < 0, pi > 0 {
            let prev = page[pi - 1]
            let step = model.cardWidth(prev) + gap
            if -dx > step / 2, let j = list.firstIndex(of: prev.id) {
                list.swapAt(i, j)
                withAnimation(Springs.control) { IslandPrefs.widgets = list; model.widgetsChanged() }
                dragX += step
                Haptics.tap()
            }
        }
    }

    private func endDrag() {
        withAnimation(Springs.island) { dragID = nil; dragX = 0 }
    }
}

/// Панель правки под карточками: добавить виджет, раскладка, «Готово».
private struct EditBar: View {
    let model: IslandModel

    var body: some View {
        let chosen = Set(IslandPrefs.widgets)
        let rest = WidgetEntry.all.filter { !chosen.contains($0.id) }
        HStack(spacing: 8) {
            Menu {
                ForEach(rest) { e in
                    Button { add(e.id) } label: { Label(e.title, systemImage: e.symbol) }
                }
            } label: {
                Label("Добавить", systemImage: "plus").font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(0.12)))
            .disabled(rest.isEmpty)
            .fixedSize()

            HStack(spacing: 2) {
                ForEach(HomeLayout.allCases) { l in
                    let on = IslandPrefs.layout == l
                    Button {
                        Haptics.tap()
                        withAnimation(Springs.island) { IslandPrefs.layout = l; model.homePage = 0; model.widgetsChanged() }
                    } label: {
                        Text(l.short).font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(on ? Color.black : Palette.textSecondary)
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(Capsule().fill(on ? Color.white : Color.clear))
                    }
                    .buttonStyle(.plain)
                    .help(l.title)
                }
            }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.08)))

            Spacer()
            Button { withAnimation(Springs.island) { model.homeEditing = false } } label: {
                Text("Готово").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 14).frame(height: 26)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(IslandPressStyle())
        }
        .frame(height: 30)
        .padding(.bottom, 10)
    }

    private func add(_ id: String) {
        Haptics.tap()
        withAnimation(Springs.island) {
            IslandPrefs.widgets.append(id)
            // Новый — на последней странице, туда и листаем.
            model.homePage = max(model.homePages.count - 1, 0)
            model.widgetsChanged()
        }
    }
}

/// Карточка виджета: тёмная плитка, наклон за курсором и блик под ним; щелчок раскрывает вкладку.
struct WidgetCard: View {
    let model: IslandModel
    let slot: HomeSlot
    let size: CGSize
    let frame: CGRect?
    let editing: Bool
    /// Без карточки: ни подложки, ни рамки, ни наклона — виджет прямо на чёрном острове.
    var bare = false

    var body: some View {
        if bare {
            content
                .frame(width: size.width, height: size.height)
                .environment(\.widgetBare, true)
                .contentShape(Rectangle())
        } else {
            card
        }
    }

    /// Курсор над карточкой: -0.5…0.5 по осям. Пишет его TiltProbe — сама карточка курсор не читает.
    @State private var tilt: CGPoint?

    @ViewBuilder private var card: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.07))
            content
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(!editing)
            if let t = tilt {
                // Блик: мягкое пятно света под курсором.
                RadialGradient(colors: [Color.white.opacity(0.13), .clear], center: UnitPoint(x: t.x + 0.5, y: t.y + 0.5),
                               startRadius: 0, endRadius: size.width * 0.7)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(tilt == nil ? 0.06 : 0.14), lineWidth: 1))
        .rotation3DEffect(.degrees(Double(tilt?.x ?? 0) * 9), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(-(tilt?.y ?? 0)) * 9), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .scaleEffect(tilt == nil ? 1 : 1.025)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: tilt)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background { TiltProbe(model: model, frame: editing ? nil : frame, tilt: $tilt) }
        .onTapGesture {
            guard !editing, let f = frame else { return }
            let w = model.bodySize.width, h = model.bodySize.height
            model.openWidget(slot.id, anchor: UnitPoint(x: f.midX / max(w, 1), y: f.midY / max(h, 1)))
        }
    }

    @ViewBuilder private var content: some View {
        if let b = BuiltinWidget(rawValue: slot.id) {
            BuiltinWidgetView(model: model, widget: b, size: size)
        } else if let w = IslandExtras.shared.widgets.first(where: { $0.id == slot.id }) {
            w.view(size)
        }
    }
}

/// Наклон карточки за курсором. model.pointer читает только этот невидимый вид, наружу уходит
/// лишь смена наклона: карточки не под курсором не пересчитываются на каждое движение мыши.
struct TiltProbe: View {
    let model: IslandModel
    /// nil — наклона нет (правка или рамка ещё не измерена).
    let frame: CGRect?
    @Binding var tilt: CGPoint?

    var body: some View {
        let t = Self.tilt(model.pointer, frame)
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: t, initial: true) { _, new in
                if tilt != new { tilt = new }
            }
    }

    /// -0.5…0.5 по осям, nil — курсор не над рамкой.
    static func tilt(_ p: CGPoint?, _ frame: CGRect?) -> CGPoint? {
        guard let p, let f = frame, f.contains(p) else { return nil }
        return CGPoint(x: (p.x - f.midX) / f.width, y: (p.y - f.midY) / f.height)
    }
}

extension AnyTransition {
    /// Вкладка вырастает из карточки, по которой щёлкнули.
    static func zoom(from anchor: UnitPoint) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(active: ZoomModifier(progress: 0, anchor: anchor), identity: ZoomModifier(progress: 1, anchor: anchor))
                .animation(.spring(response: 0.45, dampingFraction: 0.8)),
            removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}

struct ZoomModifier: ViewModifier {
    let progress: Double
    let anchor: UnitPoint
    func body(content: Content) -> some View {
        content
            .scaleEffect(0.3 + 0.7 * progress, anchor: anchor)
            .opacity(progress)
            .blur(radius: (1 - progress) * 10)
    }
}
