import AppKit
import Core
import SwiftUI

/// «Герой момента»: слева большая карточка того, что важно прямо сейчас, справа лента пилюль остальных виджетов.
/// Щелчок по пилюле поднимает её в героя, свайп двумя пальцами по герою листает кандидатов по важности.
/// Долгое нажатие на ленте — правка: порядок в ленте и есть приоритет.
struct HeroHome: View {
    let model: IslandModel

    static let width: CGFloat = 620
    static let pad: CGFloat = 14
    static let heroSize = CGSize(width: 392, height: 166)
    static let railWidth: CGFloat = 196
    static let pillHeight: CGFloat = 32
    static let pillGap: CGFloat = 5
    static let radius: CGFloat = 22

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: width, height: m.notch.height + 8 + heroSize.height + pad)
    }

    @State private var appeared = false
    @State private var jiggle = false
    /// Вспышка рамки героя: остров сам сменил героя.
    @State private var flash = 0
    @State private var box = HeroHomeBox()
    @State private var heroFrame: CGRect = .zero
    @State private var frames: [String: CGRect] = [:]
    @State private var hoverID: String?
    /// Пилюля под курсором острова — меняется только при смене пилюли (PointerKeyProbe).
    @State private var pointerPill: String?
    /// Перетаскивание пилюли в правке.
    @State private var dragID: String?
    @State private var drag: CGSize = .zero
    @State private var dropArmed = false
    /// Модульные виджеты, которым включены замеры (их видно только сводкой).
    @State private var watched: Set<String> = []

    var body: some View {
        let _ = model.tick
        let heroID = model.hero
        ZStack(alignment: .topLeading) {
            band(heroID)
            HStack(alignment: .top, spacing: 4) {
                heroCard(heroID)
                rail(heroID)
            }
            .padding(.horizontal, Self.pad)
            .padding(.top, model.notch.height + 8)
            ghost
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Курсор читается в отдельном невидимом виде, а не в теле всей «Главной».
        .background { PointerKeyProbe(model: model, frames: frames, key: $pointerPill) }
        .coordinateSpace(.named("heroHome"))
        .onAppear {
            appeared = false
            withAnimation { appeared = true }
            model.homeVerticalScroll = true
            installPager()
            syncWatch()
        }
        .onDisappear {
            model.homePager = nil
            model.homeVerticalScroll = false
            for id in watched { model.watchWidget(id, false) }
            watched = []
        }
        .onChange(of: model.homeIDs) { _, _ in syncWatch() }
        .onChange(of: heroID) { _, _ in
            // Сам сменился — вспыхнуть; сменили руками только что — без вспышки.
            // Метка времени, а не флаг: несработавший «руками» не съест следующую настоящую смену.
            if Date().timeIntervalSince(box.manualAt) > 1 { flash &+= 1 }
            // Прежний герой уже ушёл со своим переходом — следующая смена по умолчанию «из ленты».
            box.dir = 0
        }
        .onChange(of: model.homeEditing) { _, on in
            jiggle = false
            if on { withAnimation(.easeInOut(duration: 0.13).repeatForever(autoreverses: true)) { jiggle = true } }
        }
        .animation(Springs.island, value: model.homeEditing)
    }

    // MARK: Полоса у выреза

    /// Справа от выреза — чип «Авто / Закреплено»; в правке полоса отдаётся под «Добавить» и «Готово».
    private func band(_ heroID: String?) -> some View {
        let editing = model.homeEditing
        let h = min(24, max(model.notch.height - 6, 18))
        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if editing { addMenu(height: h).transition(.opacity.combined(with: .scale(scale: 0.8))) }
            }
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: model.notch.width)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if editing {
                    doneButton(height: h).transition(.opacity.combined(with: .scale(scale: 0.8)))
                } else if heroID != nil {
                    chip(heroID, height: h).transition(.opacity)
                }
            }
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity)
        }
        .frame(width: Self.width, height: model.notch.height)
    }

    private var pinned: Bool {
        guard let p = IslandPrefs.heroPin else { return false }
        return model.homeIDs.contains(p)
    }

    /// Чип режима: «Авто» — щелчок закрепляет нынешнего героя; «Закреплено» — щелчок возвращает «Авто».
    /// Подпись ужимается, если справа от выреза тесно (бейджи полки и таймера).
    private func chip(_ heroID: String?, height: CGFloat) -> some View {
        let on = pinned
        let tint = heroTint(heroID)
        let room = chipRoom()
        let full = on ? String(localized: "Закреплено") : String(localized: "Авто")
        let fullW = 7 + 11 + 4 + Self.textWidth(full, 11) + 9
        let showText = fullW <= room
        return Button {
            pin(on ? nil : heroID, dir: 0)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: on ? "pin.fill" : "sparkles")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(on ? Palette.textPrimary : tint)
                    .contentTransition(.symbolEffect(.replace))
                if showText {
                    Text(full).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
                } else if on {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .heavy))
                }
            }
            .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
            .padding(.leading, 7).padding(.trailing, 9)
            .frame(height: height - 4)
            .background(Capsule().fill(Color.white.opacity(on ? 0.16 : 0.08)))
            .contentShape(Capsule())
            .animation(.easeInOut(duration: 0.8), value: tint)
        }
        .buttonStyle(IslandPressStyle())
        .help(on ? String(localized: "Вернуть автовыбор героя") : String(localized: "Закрепить этого героя"))
        .animation(Springs.control, value: on)
    }

    /// Сколько места справа от вкладок «Полка» и «Таймер» (они стоят по центру правой половины полосы).
    private func chipRoom() -> CGFloat {
        let w = Self.width, n = model.notch.width
        var tabs: CGFloat = 27 + 2 + 27
        let shelf = model.shelfCount
        if shelf > 0 { tabs += 4 + Self.textWidth("\(shelf)", 12) }
        if model.timer?.isActive == true { tabs += 4 + Self.textWidth("00:00", 12) }
        let center = (w / 2 + n / 2 + w - 8) / 2
        return w - 10 - (center + tabs / 2 + 6)
    }

    static func textWidth(_ s: String, _ size: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        return ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }

    private func addMenu(height: CGFloat) -> some View {
        let chosen = Set(IslandPrefs.widgets)
        let rest = WidgetEntry.all.filter { !chosen.contains($0.id) }
        return Menu {
            ForEach(rest) { e in
                Button { add(e.id) } label: { Label(e.title, systemImage: e.symbol) }
            }
        } label: {
            Label("Добавить", systemImage: "plus").font(.system(size: 11, weight: .semibold))
        }
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(Palette.textPrimary)
        .padding(.horizontal, 10).frame(height: height)
        .background(Capsule().fill(Color.white.opacity(0.12)))
        .disabled(rest.isEmpty)
        .fixedSize()
    }

    private func doneButton(height: CGFloat) -> some View {
        Button { withAnimation(Springs.island) { model.homeEditing = false } } label: {
            Text("Готово").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                .padding(.horizontal, 12).frame(height: height)
                .background(Capsule().fill(Color.white))
        }
        .buttonStyle(IslandPressStyle())
    }

    // MARK: Герой

    private func heroTint(_ id: String?) -> Color {
        guard let id else { return Palette.textSecondary }
        // У музыки аура — цвет обложки.
        if id == BuiltinWidget.player.rawValue, let c = model.player?.info?.palette.first { return Color(nsColor: c) }
        return model.entry(id)?.tint ?? Palette.textSecondary
    }

    private func heroCard(_ id: String?) -> some View {
        let editing = model.homeEditing
        let tint = heroTint(id)
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        let s = Self.heroSize
        let canOpen = id.map(hasTab) ?? false
        return ZStack {
            // Аура: мягкое свечение цвета героя под карточкой, перетекает при смене.
            shape.fill(tint)
                .frame(width: s.width * 0.82, height: s.height * 0.62)
                .blur(radius: 30)
                .opacity(id == nil ? 0 : 0.42)
                .offset(y: 30)
                .allowsHitTesting(false)
            ZStack {
                shape.fill(Color.white.opacity(0.05))
                RadialGradient(colors: [tint.opacity(0.30), .clear], center: UnitPoint(x: 0.12, y: 0.5), startRadius: 0, endRadius: 300)
                if let id {
                    HeroHomePane(model: model, id: id, tint: tint)
                        .allowsHitTesting(!editing)
                        .opacity(editing ? 0.4 : 1)
                        .blur(radius: editing ? 6 : 0)
                        .id(id)
                        // box.dir наблюдаемый: прежняя панель перерисуется с новым направлением до смены героя.
                        .transition(.heroHomeSwap(box.dir))
                } else {
                    emptyHero
                }
                // Блик под курсором: остров знает курсор, пока открыта «Главная».
                HeroHomeGlare(model: model, frame: heroFrame, size: s, editing: editing)
                if editing { dropZone.transition(.opacity) }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(tint.opacity(dropArmed ? 0.8 : 0.22), lineWidth: dropArmed ? 2 : 1))
            // Вспышка: внутреннее кольцо цвета героя, когда остров сменил его сам.
            .keyframeAnimator(initialValue: 0.0, trigger: flash) { view, a in
                view.overlay {
                    ZStack {
                        shape.strokeBorder(tint, lineWidth: 2)
                        shape.stroke(tint, lineWidth: 22).blur(radius: 14).clipShape(shape)
                    }
                    .opacity(a)
                    .allowsHitTesting(false)
                }
            } keyframes: { _ in
                LinearKeyframe(0.95, duration: 0.25)
                LinearKeyframe(0.0, duration: 1.15)
            }
            .overlay(alignment: .topTrailing) {
                if canOpen { HeroHomeOpenHint(model: model, frame: heroFrame, editing: editing) }
            }
        }
        .frame(width: s.width, height: s.height)
        .animation(.easeInOut(duration: 0.8), value: tint)
        .animation(.spring(response: 0.5, dampingFraction: 0.78), value: id)
        .animation(Springs.control, value: dropArmed)
        .contentShape(shape)
        .onTapGesture {
            guard !editing, let id else { return }
            let b = model.bodySize
            model.openWidget(id, anchor: UnitPoint(x: heroFrame.midX / max(b.width, 1), y: heroFrame.midY / max(b.height, 1)))
        }
        .onLongPressGesture(minimumDuration: 0.45) { startEditing() }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("heroHome")) } action: {
            heroFrame = $0
            box.hero = $0
        }
        // Раскрытие: герой вырастает из выреза — из маленького и размытого.
        .scaleEffect(appeared ? 1 : 0.5, anchor: .top)
        .blur(radius: appeared ? 0 : 12)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : -8)
        .animation(.spring(response: 0.6, dampingFraction: 0.72), value: appeared)
    }

    private func hasTab(_ id: String) -> Bool {
        BuiltinWidget(rawValue: id)?.tab != nil || IslandExtras.shared.widgets.first { $0.id == id }?.tab != nil
    }

    private var emptyHero: some View {
        Button { startEditing() } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus.square.dashed").font(.system(size: 24, weight: .medium))
                Text("Добавь виджеты").font(Typo.body)
            }
            .foregroundStyle(Palette.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// В правке на героя ложится стеклянная зона: пилюлю можно бросить сюда, чтобы закрепить.
    private var dropZone: some View {
        VStack(spacing: 6) {
            Image(systemName: dropArmed ? "pin.fill" : "pin")
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                .contentTransition(.symbolEffect(.replace))
            Text(dropArmed ? String(localized: "Отпусти") : String(localized: "Перетащи пилюлю сюда"))
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary)
            Text("Она станет героем")
                .font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(dropArmed ? 0.3 : 0.45))
        .overlay(RoundedRectangle(cornerRadius: Self.radius - 2, style: .continuous)
            .strokeBorder(Color.white.opacity(dropArmed ? 0.7 : 0.28), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .padding(2))
    }

    // MARK: Лента

    private func rail(_ heroID: String?) -> some View {
        let editing = model.homeEditing
        // В правке видны все (и герой): порядок — приоритет, его меняют перетаскиванием.
        let ids = editing ? model.homeIDs : model.homeIDs.filter { $0 != heroID }
        let overflow = CGFloat(ids.count) * (Self.pillHeight + Self.pillGap) > Self.heroSize.height
        return TimelineView(.periodic(from: .now, by: 1)) { ctx in
            ScrollView(.vertical) {
                VStack(spacing: Self.pillGap) {
                    ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                        if let g = model.glance(id, now: ctx.date) {
                            pill(g, index: i, isHero: id == heroID, ids: ids)
                                .transition(.asymmetric(
                                    insertion: .opacity.combined(with: .offset(x: 30)).combined(with: .scale(scale: 0.8, anchor: .trailing)),
                                    removal: .opacity.combined(with: .offset(x: -90)).combined(with: .scale(scale: 0.7, anchor: .leading))))
                        }
                    }
                    if ids.isEmpty, !model.homeIDs.isEmpty, !editing {
                        Text("Остальные виджеты появятся здесь")
                            .font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    }
                }
                .padding(.leading, 6)
                .padding(.trailing, 2)
                .padding(.bottom, overflow ? 28 : 0)
                .animation(.spring(response: 0.5, dampingFraction: 0.78), value: ids)
            }
            .scrollIndicators(.never)
            .mask {
                // Затухание снизу: пятая пилюля выглядывает — значит, лента листается.
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: overflow ? 0.8 : 1),
                                       .init(color: .black.opacity(overflow ? 0 : 1), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(width: Self.railWidth, height: Self.heroSize.height)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.45) { startEditing() }
        .contextMenu {
            Button("Изменить виджеты") { startEditing() }
            if pinned { Button("Вернуть автовыбор героя") { pin(nil, dir: 0) } }
        }
    }

    private func pill(_ g: WidgetGlance, index i: Int, isHero: Bool, ids: [String]) -> some View {
        let editing = model.homeEditing
        let dragging = dragID == g.id
        let flying = dragging && drag.width < -16
        let hovered = !editing && (hoverID == g.id || pointerPill == g.id)
        return HeroHomePill(model: model, glance: g, hovered: hovered, editing: editing, isHero: isHero)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("heroHome")) } action: { frames[g.id] = $0 }
            .overlay(alignment: .leading) {
                if editing {
                    Button { remove(g.id) } label: {
                        Image(systemName: "minus").font(.system(size: 11, weight: .black)).foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(hex: 0xEF4444)))
                    }
                    .buttonStyle(IslandPressStyle())
                    .padding(.leading, 4)
                    .help("Убрать с «Главной»")
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onHover { h in
                if h { hoverID = g.id } else if hoverID == g.id { hoverID = nil }
            }
            .onTapGesture {
                guard !editing else { return }
                pin(g.id, dir: 0)
            }
            // Подсказка, что пилюлю можно поднять: светлеет и подаётся влево, к герою.
            .offset(x: hovered ? -5 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hovered)
            // Каскад при раскрытии: пилюли въезжают справа по очереди.
            .opacity(appeared ? 1 : 0)
            .offset(x: appeared ? 0 : 40)
            .blur(radius: appeared ? 0 : 4)
            .animation(HomeAnim.spring(0.5, 0.74, delay: 0.12 + Double(i) * 0.055), value: appeared)
            // Правка: покачивание, перетаскивание.
            .rotationEffect(.degrees(editing && !dragging ? (jiggle ? 1.2 : -1.2) * (i.isMultiple(of: 2) ? 1 : -1) : 0))
            .offset(y: dragging && !flying ? drag.height : 0)
            .scaleEffect(dragging && !flying ? 1.05 : 1)
            .opacity(flying ? 0.3 : 1)
            .shadow(color: .black.opacity(dragging ? 0.6 : 0), radius: 10, y: 5)
            .zIndex(dragging ? 1 : 0)
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { v in dragPill(g.id, v.translation, ids: ids) }
                .onEnded { _ in endDrag(g.id) },
                including: editing ? .all : .subviews)
            .onLongPressGesture(minimumDuration: 0.45) { startEditing() }
    }

    /// Пилюля, которую тянут к герою: летит поверх всего (лента её обрезала бы).
    @ViewBuilder private var ghost: some View {
        if let id = dragID, drag.width < -16, let f = frames[id], let g = model.glance(id) {
            HeroHomePill(model: model, glance: g, hovered: true, editing: true, isHero: false)
                .frame(width: f.width, height: f.height)
                .scaleEffect(dropArmed ? 1.12 : 1.05)
                .rotationEffect(.degrees(-3))
                .shadow(color: .black.opacity(0.6), radius: 12, y: 6)
                .position(x: f.midX + drag.width, y: f.midY + drag.height)
                .allowsHitTesting(false)
                .animation(Springs.control, value: dropArmed)
        }
    }

    // MARK: Смена героя руками

    /// Ручная смена: метка «руками» и направление — сразу, сама смена — на следующем витке,
    /// чтобы прежняя панель успела перерисоваться с нужным переходом ухода.
    private func pin(_ id: String?, dir: Int) {
        HeroHome.pin(id, dir: dir, model: model, box: box)
    }

    fileprivate static func pin(_ id: String?, dir: Int, model: IslandModel, box: HeroHomeBox) {
        box.manualAt = Date()
        box.dir = dir
        DispatchQueue.main.async {
            box.manualAt = Date()
            model.pinHero(id)
        }
    }

    // MARK: Правка

    private func startEditing() {
        guard !model.homeEditing else { return }
        Haptics.tap()
        withAnimation(Springs.island) { model.homeEditing = true }
    }

    private func add(_ id: String) {
        Haptics.tap()
        // Добавление может сменить героя — это решение человека, без вспышки.
        box.manualAt = Date()
        box.dir = 0
        withAnimation(Springs.island) {
            IslandPrefs.widgets.append(id)
            model.widgetsChanged()
        }
    }

    private func remove(_ id: String) {
        Haptics.tap()
        // Убрали героя или закреплённого — смена руками, без вспышки.
        box.manualAt = Date()
        box.dir = 0
        withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
            IslandPrefs.widgets.removeAll { $0 == id }
            if IslandPrefs.heroPin == id { IslandPrefs.heroPin = nil }
            model.widgetsChanged()
        }
    }

    /// Вверх-вниз — меняет порядок (прошла половину соседа — меняются местами); влево на героя — закрепить.
    private func dragPill(_ id: String, _ t: CGSize, ids: [String]) {
        if dragID != id { dragID = id }
        drag = t
        if let f = frames[id] {
            let armed = f.midX + t.width < heroFrame.maxX
            if armed != dropArmed {
                dropArmed = armed
                if armed { Haptics.tap() }
            }
        }
        guard t.width > -16, let ri = ids.firstIndex(of: id) else { return }
        let step = Self.pillHeight + Self.pillGap
        var list = IslandPrefs.widgets
        guard let i = list.firstIndex(of: id) else { return }
        if t.height > step / 2, ri + 1 < ids.count, let j = list.firstIndex(of: ids[ri + 1]) {
            list.swapAt(i, j)
            // Порядок — приоритет: смена героя от перестановки тоже руками.
            box.manualAt = Date()
            withAnimation(Springs.control) { IslandPrefs.widgets = list; model.widgetsChanged() }
            drag.height -= step
            Haptics.tap()
        } else if t.height < -step / 2, ri > 0, let j = list.firstIndex(of: ids[ri - 1]) {
            list.swapAt(i, j)
            box.manualAt = Date()
            withAnimation(Springs.control) { IslandPrefs.widgets = list; model.widgetsChanged() }
            drag.height += step
            Haptics.tap()
        }
    }

    private func endDrag(_ id: String) {
        if dropArmed { pin(id, dir: 0) }
        withAnimation(Springs.island) {
            dragID = nil
            drag = .zero
            dropArmed = false
        }
    }

    // MARK: Свайп и замеры

    /// Свайп двумя пальцами вбок по герою: следующий (или предыдущий) кандидат по важности.
    private func installPager() {
        let model = model, box = box
        model.homePager = { dir in
            guard !model.homeEditing else { return false }
            // Над лентой свайп не наш.
            if let p = model.pointer, box.hero.width > 0, p.x > box.hero.maxX + 4 { return false }
            let order = model.homeIDs
            let list = model.glances.sorted {
                if $0.glance.relevance != $1.glance.relevance { return $0.glance.relevance > $1.glance.relevance }
                return (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0)
            }
            guard list.count > 1, let cur = model.hero, let i = list.firstIndex(where: { $0.id == cur }) else { return false }
            let next = list[(i + dir + list.count) % list.count].id
            HeroHome.pin(next, dir: dir >= 0 ? 1 : -1, model: model, box: box)
            return true
        }
    }

    /// Модульные виджеты видны только сводкой — включить им замеры, пока «Главная» открыта.
    private func syncWatch() {
        let modules = Set(IslandExtras.shared.widgets.map(\.id))
        let want = Set(model.homeIDs).intersection(modules)
        for id in want.subtracting(watched) { model.watchWidget(id, true) }
        for id in watched.subtracting(want) { model.watchWidget(id, false) }
        watched = want
    }
}

/// Общее между видом и замыканием свайпа (оно живёт в модели и не видит @State).
/// Наблюдаемый: вид читает dir в body и перерисовывается до смены героя.
@Observable private final class HeroHomeBox {
    @ObservationIgnored var hero: CGRect = .zero
    /// Когда героя последний раз меняли руками; смена в пределах секунды — без вспышки.
    @ObservationIgnored var manualAt: Date = .distantPast
    /// Как сменится герой: 0 — из ленты (новый въезжает справа, прежний уходит туда же), ±1 — свайпом, каруселью.
    var dir = 0
}

// MARK: Пилюля

/// Пилюля ленты: значок в цвете виджета, подпись и одно живое значение; снизу — полоска доли.
private struct HeroHomePill: View {
    let model: IslandModel
    let glance: WidgetGlance
    let hovered: Bool
    let editing: Bool
    let isHero: Bool

    var body: some View {
        let g = glance
        HStack(spacing: 8) {
            Image(systemName: g.symbol)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(g.tint)
                .frame(width: 24, height: 24)
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if editing {
                if isHero {
                    Text("герой").font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 6).frame(height: 16)
                        .background(Capsule().fill(g.tint))
                }
                Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            } else {
                value.layoutPriority(1)
            }
        }
        .padding(.leading, 4).padding(.trailing, 10)
        .frame(height: HeroHome.pillHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hovered ? 0.13 : 0.07)))
        .overlay(alignment: .bottom) {
            if !editing, let p = g.glance.progress {
                // Доля: встреча близится, трек идёт, таймер тикает — видно, кто скоро станет героем.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.1))
                        Capsule().fill(g.tint).frame(width: geo.size.width * min(max(p, 0), 1))
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
                .animation(.easeInOut(duration: 0.6), value: p)
            }
        }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }

    /// Подпись: у музыки — трек, у встречи — её название, у погоды — город.
    private var label: String {
        switch BuiltinWidget(rawValue: glance.id) {
        case .player?: model.player?.info?.title ?? glance.title
        case .calendar?: (model.calendar?.events ?? []).first { !$0.allDay && $0.end > Date() }?.title ?? glance.title
        case .weather?: model.hub?.weather.place?.name ?? glance.title
        default: glance.title
        }
    }

    @ViewBuilder private var value: some View {
        if glance.id == BuiltinWidget.player.rawValue, let info = model.player?.info {
            if info.playing {
                HeroHomeEQ(color: glance.tint, playing: true, height: 11)
            } else {
                Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(glance.tint.opacity(0.8))
            }
        } else {
            Text(short(glance.glance.value))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(glance.tint)
                .lineLimit(1)
                .frame(maxWidth: 92, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(.numericText())
        }
    }

    /// «через 25 мин» → «25 мин»; длинное — обрезать.
    private func short(_ v: String) -> String {
        var s = v
        let pre = String(localized: "через ", comment: "prefix of «через 25 мин», cut off in short labels")
        if s.hasPrefix(pre) { s.removeFirst(pre.count) }
        return s.count > 14 ? String(s.prefix(13)) + "…" : s
    }
}

// MARK: Содержимое героя

/// Крупный вид героя: слева визуал 116×116 (обложка, кольцо, небо), справа причина, заголовок и живые кнопки.
private struct HeroHomePane: View {
    let model: IslandModel
    let id: String
    let tint: Color

    var body: some View {
        let _ = model.tick
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = ctx.date
            let g = model.glance(id, now: now)
            ZStack {
                if id == BuiltinWidget.player.rawValue, let info = model.player?.info, !info.palette.isEmpty {
                    // Свечение обложки её цветами.
                    GlowBackground(colors: info.palette.prefix(3).map { Color(nsColor: $0) }, playing: info.playing).opacity(0.55)
                }
                HStack(spacing: 16) {
                    visual(now, g)
                        .frame(width: 116, height: 116)
                    VStack(alignment: .leading, spacing: 3) {
                        reasonRow(now, g)
                        Text(title(now, g)).font(.system(size: 20, weight: .bold)).foregroundStyle(Palette.textPrimary)
                            .lineLimit(1).truncationMode(.tail)
                            .contentTransition(.numericText())
                        if let s = subtitle(now, g) {
                            Text(s).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        }
                        extra(now, g)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
            }
        }
    }

    // MARK: Причина

    private func reasonRow(_ now: Date, _ g: WidgetGlance?) -> some View {
        HStack(spacing: 6) {
            if id == BuiltinWidget.player.rawValue, let info = model.player?.info {
                HeroHomeEQ(color: tint, playing: info.playing, height: 10)
            } else if (g?.glance.relevance ?? 0) >= 40 {
                HeroHomeDot(color: tint)
            }
            Text(reason(now, g)).font(.system(size: 11, weight: .bold)).tracking(0.6).lineLimit(1)
            if IslandPrefs.heroPin == id {
                Image(systemName: "pin.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.textSecondary)
            }
        }
        .foregroundStyle(tint)
        .padding(.bottom, 2)
    }

    private func reason(_ now: Date, _ g: WidgetGlance?) -> String {
        switch BuiltinWidget(rawValue: id) {
        case .player?:
            guard let i = model.player?.info else { return String(localized: "МУЗЫКА") }
            return i.playing ? String(localized: "СЕЙЧАС ИГРАЕТ") : String(localized: "НА ПАУЗЕ")
        case .calendar?:
            guard let e = nextEvent(now) else { return String(localized: "ВСТРЕЧ НЕТ") }
            if e.isNow(now) { return String(localized: "ИДЁТ СЕЙЧАС") }
            let m = Int(e.start.timeIntervalSince(now) / 60)
            if m < 60 { return String(localized: "ЧЕРЕЗ \(max(m, 1)) МИН") }
            let t = e.start.formatted(date: .omitted, time: .shortened)
            return Calendar.current.isDate(e.start, inSameDayAs: now) ? String(localized: "СЕГОДНЯ В \(t)") : String(localized: "ЗАВТРА В \(t)")
        case .timer?:
            guard let t = model.timer else { return String(localized: "ТАЙМЕР") }
            switch t.state {
            case .finished: return String(localized: "ВРЕМЯ ВЫШЛО")
            case .paused: return String(localized: "ПАУЗА")
            case .idle: return String(localized: "ТАЙМЕР")
            case .running: return t.mode == .pomodoro ? String(localized: "ИДЁТ · \(t.phase.title.uppercased())") : String(localized: "ТАЙМЕР ИДЁТ")
            }
        case .weather?:
            guard let d = model.hub?.weather.data else { return String(localized: "ПОГОДА") }
            if let h = rainHour(d, now) {
                if h.time.timeIntervalSince(now) < 3600 { return String(localized: "\(Sky(code: h.code).title.uppercased()) СКОРО") }
                return String(localized: "\(Sky(code: h.code).title.uppercased()) В \(hourText(h.time, d.timeZone))")
            }
            return String(localized: "ПОГОДА СЕЙЧАС")
        case .sun?:
            guard let d = model.hub?.weather.data, let today = d.today(now) else { return String(localized: "СОЛНЦЕ И ЛУНА") }
            if today.polar { return d.isDay(at: now) ? String(localized: "ПОЛЯРНЫЙ ДЕНЬ") : String(localized: "ПОЛЯРНАЯ НОЧЬ") }
            if now < today.sunrise { return String(localized: "ДО ВОСХОДА \(SunMoonWidget.span(today.sunrise.timeIntervalSince(now)).uppercased())") }
            if now < today.sunset { return String(localized: "ДО ЗАКАТА \(SunMoonWidget.span(today.sunset.timeIntervalSince(now)).uppercased())") }
            return String(localized: "ЛУНА СЕГОДНЯ")
        case .agents?:
            guard let s = model.agents?.headline else { return String(localized: "АГЕНТЫ") }
            switch s.state {
            case .waiting: return String(localized: "АГЕНТ ЖДЁТ")
            case .working: return String(localized: "АГЕНТ РАБОТАЕТ")
            case .done: return String(localized: "АГЕНТ ЗАКОНЧИЛ")
            }
        case .shelf?: return String(localized: "НА ПОЛКЕ")
        case .note?: return String(localized: "ЗАМЕТКА")
        case .clocks?: return String(localized: "ЧАСЫ МИРА")
        case .rates?: return String(localized: "КУРС ДНЯ")
        case nil: return (g?.title ?? "").uppercased()
        }
    }

    // MARK: Заголовок

    private func title(_ now: Date, _ g: WidgetGlance?) -> String {
        switch BuiltinWidget(rawValue: id) {
        case .player?: return model.player?.info?.title ?? String(localized: "Ничего не играет")
        case .calendar?: return nextEvent(now)?.title ?? String(localized: "Сегодня встреч нет")
        case .timer?:
            guard let t = model.timer else { return String(localized: "Таймер") }
            return t.mode == .pomodoro ? String(localized: "Помодоро · \(t.phase.title)") : String(localized: "Таймер")
        case .weather?:
            guard let d = model.hub?.weather.data else { return String(localized: "Загружается…") }
            return Sky(code: d.code).title
        case .clocks?:
            return WorldClocks.zones.first.map(WorldClocks.name) ?? String(localized: "Нет городов")
        case .rates?:
            guard let g, g.glance.value != "—" else { return String(localized: "Загружается…") }
            return g.glance.value + " " + RatesService.base
        case .agents?:
            guard let s = model.agents?.headline else { return String(localized: "Агенты отдыхают") }
            return s.name + " · " + s.project
        default: return g?.glance.value ?? ""
        }
    }

    private func subtitle(_ now: Date, _ g: WidgetGlance?) -> String? {
        switch BuiltinWidget(rawValue: id) {
        case .player?: return model.player?.info?.artist
        case .calendar?:
            guard let e = nextEvent(now) else {
                return now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppLocale.current))
            }
            let span = e.start.formatted(date: .omitted, time: .shortened) + "–" + e.end.formatted(date: .omitted, time: .shortened)
            return [span, e.location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .timer?:
            guard let t = model.timer else { return nil }
            switch t.state {
            case .running(let end): return String(localized: "Закончится в \(end.formatted(date: .omitted, time: .shortened))")
            case .paused: return String(localized: "Стоит на паузе")
            case .finished: return String(localized: "Готово")
            case .idle: return String(localized: "Готов к старту")
            }
        case .weather?:
            guard let d = model.hub?.weather.data else { return nil }
            let place = model.hub?.weather.place?.name
            return [place, String(localized: "ощущается как \(Int(WeatherUnits.temp(d.feels).rounded()))°")].compactMap { $0 }.joined(separator: " · ")
        case .clocks?:
            guard let z = WorldClocks.zones.first, let tz = TimeZone(identifier: z) else { return nil }
            return WorldClocks.offset(tz, at: now)
        case .agents?:
            return model.agents?.headline.map(AgentsWidget.state)
        default: return g?.glance.detail
        }
    }

    // MARK: Визуал

    @ViewBuilder private func visual(_ now: Date, _ g: WidgetGlance?) -> some View {
        switch BuiltinWidget(rawValue: id) {
        case .player?: artwork
        case .calendar?: calendarRing(now)
        case .timer?: timerRing(now)
        case .weather?: sky
        case .sun?: sunArc(now)
        case .clocks?:
            if let z = WorldClocks.zones.first, let tz = TimeZone(identifier: z) {
                AnalogClock(date: now, timeZone: tz).padding(4)
            } else {
                symbolTile(g)
            }
        case .agents?:
            if let s = model.agents?.headline {
                AgentMark(session: s, size: 58)
                    .frame(width: 116, height: 116)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(s.agent.tint.opacity(0.14)))
            } else {
                symbolTile(g)
            }
        case .note?:
            NoteWidget(model: model, size: CGSize(width: 116, height: 116))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
        case .shelf?:
            ShelfWidget(model: model, size: CGSize(width: 116, height: 116))
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        case .rates?: symbolTile(g)
        case nil:
            if let w = IslandExtras.shared.widgets.first(where: { $0.id == id }) {
                w.view(CGSize(width: 116, height: 116))
                    .frame(width: 116, height: 116)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                symbolTile(g)
            }
        }
    }

    @ViewBuilder private var artwork: some View {
        let info = model.player?.info
        Group {
            if let a = info?.artwork {
                Image(nsImage: a).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [tint, tint.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: 34, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: 116, height: 116)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: tint.opacity(info?.playing == true ? 0.7 : 0.25), radius: 14, y: 8)
        .scaleEffect(info?.playing == true ? 1 : 0.92)
        .animation(.spring(response: 0.4, dampingFraction: 0.6), value: info?.playing)
    }

    private func calendarRing(_ now: Date) -> some View {
        let e = nextEvent(now)
        let progress: Double? = e.flatMap { e in
            if e.isNow(now) { return now.timeIntervalSince(e.start) / max(e.end.timeIntervalSince(e.start), 1) }
            let m = e.start.timeIntervalSince(now) / 60
            return m <= 60 ? 1 - m / 60 : nil
        }
        return HeroHomeRing(progress: progress ?? 0, tint: tint) {
            VStack(spacing: 2) {
                if let e, e.isNow(now) {
                    Text("\(max(Int(e.end.timeIntervalSince(now) / 60), 1))").font(.system(size: 30, weight: .bold, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                    Text("мин ещё").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
                } else if let e, progress != nil {
                    Text("\(max(Int(e.start.timeIntervalSince(now) / 60), 1))").font(.system(size: 30, weight: .bold, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                    Text("мин").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
                } else {
                    Text(now.formatted(.dateTime.weekday(.abbreviated).locale(AppLocale.current)).uppercased())
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
                    Text(now.formatted(.dateTime.day())).font(.system(size: 32, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(Palette.textPrimary)
        }
    }

    private func timerRing(_ now: Date) -> some View {
        let t = model.timer
        let active = t?.isActive ?? false
        let left = t.map { active ? $0.remaining(at: now) : $0.duration } ?? 0
        return HeroHomeRing(progress: t.map { active ? 1 - $0.progress(at: now) : 1 } ?? 0, tint: active ? tint : tint.opacity(0.35)) {
            VStack(spacing: 3) {
                Text(t?.state == .finished ? "0:00" : IslandTimer.format(left))
                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(countsDown: true))
                    .minimumScaleFactor(0.6).lineLimit(1)
                if let t, active, t.state != .finished {
                    Text("из \(IslandTimer.format(t.duration))").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
                }
            }
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, 10)
        }
        .animation(.linear(duration: 1), value: now)
    }

    @ViewBuilder private var sky: some View {
        if let d = model.hub?.weather.data {
            SkyView(sky: Sky(code: d.code), day: d.isDay)
                .overlay(alignment: .bottomLeading) {
                    Text("\(Int(WeatherUnits.temp(d.temp).rounded()))°").font(.system(size: 28, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white).padding(10)
                        .contentTransition(.numericText(value: d.temp))
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.06))
                .overlay(ProgressView().controlSize(.small))
        }
    }

    /// Солнце на дуге дня; ночью — луна в своей фазе.
    @ViewBuilder private func sunArc(_ now: Date) -> some View {
        if let d = model.hub?.weather.data, let today = d.today(now),
           today.polar ? d.isDay(at: now) : (now >= today.sunrise && now < today.sunset) {
            // В полярный день солнце стоит в зените дуги.
            let f = today.polar ? 0.5 : now.timeIntervalSince(today.sunrise) / max(today.sunset.timeIntervalSince(today.sunrise), 1)
            Canvas { g, s in
                let c = CGPoint(x: s.width / 2, y: s.height * 0.72)
                let r = s.width / 2 - 10
                var track = Path()
                track.addArc(center: c, radius: r, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                g.stroke(track, with: .color(.white.opacity(0.14)), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 4]))
                var done = Path()
                done.addArc(center: c, radius: r, startAngle: .degrees(180), endAngle: .degrees(180 + 180 * f), clockwise: false)
                g.stroke(done, with: .color(tint), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                let a = Double.pi * (1 + f)
                let p = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
                g.fill(Path(ellipseIn: CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32)),
                       with: .radialGradient(Gradient(colors: [tint.opacity(0.7), .clear]), center: p, startRadius: 0, endRadius: 16))
                g.fill(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)), with: .color(Color(hex: 0xFFF3B0)))
                var horizon = Path()
                horizon.move(to: CGPoint(x: 4, y: c.y))
                horizon.addLine(to: CGPoint(x: s.width - 4, y: c.y))
                g.stroke(horizon, with: .color(.white.opacity(0.2)), lineWidth: 1)
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(tint.opacity(0.08)))
        } else {
            MoonView(age: Moon.age(now))
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(hex: 0x0B1120)))
        }
    }

    /// Запасной визуал: кольцо доли, если она есть, иначе значок виджета на подсвеченной плитке.
    @ViewBuilder private func symbolTile(_ g: WidgetGlance?) -> some View {
        if let p = g?.glance.progress {
            HeroHomeRing(progress: p, tint: tint) {
                Image(systemName: g?.symbol ?? "circle").font(.system(size: 30, weight: .semibold)).foregroundStyle(tint)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(tint.opacity(0.14))
                Circle().fill(tint.opacity(0.35)).frame(width: 70, height: 70).blur(radius: 22)
                Image(systemName: g?.symbol ?? "circle").font(.system(size: 40, weight: .semibold)).foregroundStyle(tint)
            }
        }
    }

    // MARK: Нижняя строка: прогресс, часы, кнопки

    @ViewBuilder private func extra(_ now: Date, _ g: WidgetGlance?) -> some View {
        switch BuiltinWidget(rawValue: id) {
        case .player?: playerControls(now)
        case .calendar?: calendarControls(now)
        case .timer?: timerControls
        case .weather?: hourly(now)
        case .sun?:
            if let d = model.hub?.weather.data, let today = d.today(now) {
                // Полярный день или ночь: восхода и заката нет — прочерк.
                HeroHomeChips(items: [(String(localized: "Восход"), today.polar ? "—" : d.clock(today.sunrise)),
                                      (String(localized: "Закат"), today.polar ? "—" : d.clock(today.sunset)),
                                      (String(localized: "Луна"), "\(Int((Moon.illumination(Moon.age(now)) * 100).rounded()))%")], tint: tint)
            }
        case .clocks?: zones(now)
        case .rates?: rates
        case .shelf?:
            capsuleButton(String(localized: "Открыть полку"), symbol: "tray.full.fill") { model.openWidget(id, anchor: .leading) }
                .padding(.top, 6)
        case .agents?:
            if let s = model.agents?.headline, let b = s.appBundle,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) {
                capsuleButton(String(localized: "Перейти"), symbol: "arrow.up.forward.app", fill: s.agent.tint) {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
                .padding(.top, 6)
            }
        default:
            if let p = g?.glance.progress { bar(p).padding(.top, 8) }
        }
    }

    private func playerControls(_ now: Date) -> some View {
        let info = model.player?.info
        let pos = info?.position(at: now)
        let dur = info?.duration
        return VStack(alignment: .leading, spacing: 6) {
            if let pos, let dur, dur > 0 {
                HStack(spacing: 8) {
                    Text(Self.clock(pos))
                    bar(pos / dur, color: Palette.textPrimary)
                    Text("−" + Self.clock(max(dur - pos, 0)))
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Palette.textSecondary)
            }
            if info != nil {
                HStack(spacing: 8) {
                    roundButton("backward.fill") { model.player?.send(.previous) }
                    roundButton(info?.playing == true ? "pause.fill" : "play.fill", main: true) { model.player?.send(.toggle) }
                    roundButton("forward.fill") { model.player?.send(.next) }
                }
            }
        }
        .padding(.top, 6)
    }

    @ViewBuilder private func calendarControls(_ now: Date) -> some View {
        if let e = nextEvent(now) {
            HStack(spacing: 8) {
                if let url = e.joinURL {
                    capsuleButton(String(localized: "Подключиться"), symbol: "video.fill", fill: tint) { NSWorkspace.shared.open(url) }
                }
                capsuleButton(String(localized: "Календарь"), symbol: "calendar") { model.openWidget(id, anchor: .leading) }
            }
            .padding(.top, 6)
        } else if model.calendar?.access == .denied {
            Text("Нет доступа к календарю").font(.system(size: 11)).foregroundStyle(Palette.textSecondary).padding(.top, 6)
        }
    }

    @ViewBuilder private var timerControls: some View {
        if let t = model.timer {
            HStack(spacing: 8) {
                switch t.state {
                case .idle:
                    ForEach([5, 15, 25], id: \.self) { m in
                        capsuleButton(String(localized: "\(m) мин"), symbol: nil) { t.start(TimeInterval(m * 60)) }
                    }
                case .finished:
                    capsuleButton(String(localized: "+1 мин"), symbol: "plus") { t.add(60) }
                    capsuleButton(String(localized: "Готово"), symbol: "checkmark", fill: tint) { t.acknowledge() }
                case .running, .paused:
                    let running: Bool = { if case .running = t.state { return true } else { return false } }()
                    roundButton(running ? "pause.fill" : "play.fill", main: true) { t.toggle() }
                    capsuleButton(String(localized: "+1 мин"), symbol: nil) { t.add(60) }
                    roundButton("stop.fill") { t.stop() }
                }
            }
            .padding(.top, 6)
        }
    }

    @ViewBuilder private func hourly(_ now: Date) -> some View {
        if let d = model.hub?.weather.data {
            let hours = Array(d.hours.filter { $0.time > now.addingTimeInterval(-1800) }.prefix(5))
            HStack(spacing: 4) {
                ForEach(hours, id: \.time) { h in
                    VStack(spacing: 2) {
                        Text(hourText(h.time, d.timeZone)).foregroundStyle(Palette.textSecondary)
                        Image(systemName: Sky(code: h.code).symbol(day: h.isDay))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 13))
                            .frame(height: 15)
                        Text("\(Int(WeatherUnits.temp(h.temp).rounded()))°").foregroundStyle(Palette.textPrimary).fontWeight(.semibold)
                    }
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
                }
            }
            .padding(.top, 6)
        }
    }

    private func zones(_ now: Date) -> some View {
        let items: [(String, String)] = WorldClocks.zones.dropFirst().prefix(3).compactMap { z in
            guard let tz = TimeZone(identifier: z) else { return nil }
            return (WorldClocks.name(z), WidgetTime.short(now, tz))
        }
        return HeroHomeChips(items: items, tint: tint)
    }

    @ViewBuilder private var rates: some View {
        if let r = model.hub?.rates {
            let items: [(String, String)] = RatesService.list.prefix(3).compactMap { code in
                r.today[code].map { (code, RatesService.format($0)) }
            }
            HeroHomeChips(items: items, tint: tint)
        }
    }

    // MARK: Кнопки

    private func roundButton(_ symbol: String, main: Bool = false, action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.tap() } label: {
            Image(systemName: symbol).font(.system(size: main ? 15 : 12, weight: .bold))
                .foregroundStyle(main ? Color.black : Palette.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: main ? 36 : 32, height: main ? 36 : 32)
                .background(Circle().fill(main ? Palette.textPrimary : Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
    }

    private func capsuleButton(_ title: String, symbol: String?, fill: Color? = nil, action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.tap() } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(fill == nil ? Palette.textPrimary : Color.black)
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(fill ?? Color.white.opacity(0.1)))
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(IslandPressStyle())
    }

    private func bar(_ p: Double, color: Color? = nil) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(color ?? tint).frame(width: geo.size.width * min(max(p, 0), 1))
            }
        }
        .frame(height: 4)
        .animation(.linear(duration: 1), value: p)
    }

    // MARK: Данные

    private func nextEvent(_ now: Date) -> IslandEvent? {
        (model.calendar?.events ?? []).first { !$0.allDay && $0.end > now }
    }

    /// Первый час с осадками в ближайшие три.
    private func rainHour(_ d: WeatherData, _ now: Date) -> WeatherData.Hour? {
        d.hours.filter { $0.time > now.addingTimeInterval(-1800) }.prefix(3)
            .first { [.rain, .drizzle, .thunder, .snow].contains(Sky(code: $0.code)) }
    }

    private func hourText(_ d: Date, _ tz: TimeZone) -> String {
        WidgetTime.short(d, tz)
    }

    static func clock(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return "\(t / 60):" + String(format: "%02d", t % 60)
    }
}

// MARK: Мелкие детали

/// Кольцо доли с подписью внутри.
private struct HeroHomeRing<Center: View>: View {
    let progress: Double
    let tint: Color
    var line: CGFloat = 7
    @ViewBuilder let center: () -> Center

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.1), lineWidth: line)
            Circle().trim(from: 0, to: max(0.001, min(progress, 1)))
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: tint.opacity(0.55), radius: 6)
                .animation(.spring(response: 1.0, dampingFraction: 0.85), value: progress)
            center()
        }
        .padding(line / 2 + 2)
    }
}

/// Строка плиток «подпись — значение» (часы, курсы, солнце).
private struct HeroHomeChips: View {
    let items: [(String, String)]
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                VStack(spacing: 1) {
                    Text(it.0).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    Text(it.1).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        .contentTransition(.numericText())
                }
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
            }
        }
        .padding(.top, 6)
    }
}

/// Живой эквалайзер: четыре полоски прыгают, на паузе — опускаются и замирают.
private struct HeroHomeEQ: View {
    let color: Color
    let playing: Bool
    var height: CGFloat = 11

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let v = playing ? 0.25 + 0.75 * abs(sin(t * (4.2 + Double(i) * 1.3) + Double(i) * 1.7)) : 0.25
                    Capsule().fill(color).frame(width: 2.5, height: max(2, height * v))
                }
            }
            .frame(height: height, alignment: .bottom)
        }
    }
}

/// Курсор над героем (nil — не над ним или правка).
@MainActor private func heroHomeLight(_ model: IslandModel, frame: CGRect, size: CGSize, editing: Bool) -> UnitPoint? {
    guard !editing, let p = model.pointer, frame.contains(p) else { return nil }
    return UnitPoint(x: (p.x - frame.minX) / size.width, y: (p.y - frame.minY) / size.height)
}

/// Блик под курсором на герое. Курсор читает только он — «Главная» на движение мыши не пересчитывается.
private struct HeroHomeGlare: View {
    let model: IslandModel
    let frame: CGRect
    let size: CGSize
    let editing: Bool

    var body: some View {
        let light = heroHomeLight(model, frame: frame, size: size, editing: editing)
        ZStack {
            if let light {
                RadialGradient(colors: [Color.white.opacity(0.08), .clear], center: light, startRadius: 0, endRadius: 220)
            }
        }
        .allowsHitTesting(false)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: light != nil)
    }
}

/// Стрелка «открыть» в углу героя, пока курсор над ним.
private struct HeroHomeOpenHint: View {
    let model: IslandModel
    let frame: CGRect
    let editing: Bool

    var body: some View {
        let on = !editing && (model.pointer.map { frame.contains($0) } ?? false)
        ZStack {
            if on {
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.textPrimary)
                    .frame(width: 22, height: 22).background(Circle().fill(Color.white.opacity(0.14)))
                    .padding(8)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: on)
    }
}

/// Пульсирующая точка причины: «это происходит сейчас».
private struct HeroHomeDot: View {
    let color: Color

    var body: some View {
        // Точка в 6 pt — 15 кадров хватает.
        TimelineView(.animation(minimumInterval: 1 / 15)) { ctx in
            let p = (sin(ctx.date.timeIntervalSinceReferenceDate * 4.4) + 1) / 2
            Circle().fill(color).frame(width: 6, height: 6)
                .opacity(0.3 + 0.7 * p)
                .background(Circle().fill(color.opacity(0.35 * (1 - p))).frame(width: 6 + 8 * p, height: 6 + 8 * p))
        }
        .frame(width: 10, height: 10)
    }
}

/// Смена героя: новый въезжает с пружиной из размытия, прежний уезжает в сторону ленты и тает.
private struct HeroHomeSwap: ViewModifier {
    let p: Double
    let dx: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(p)
            .scaleEffect(0.86 + 0.14 * p)
            .offset(x: (1 - p) * dx)
            .blur(radius: (1 - p) * 10)
    }
}

private extension AnyTransition {
    /// 0 — из ленты: оба уходят вправо, к ленте; ±1 — карусель свайпа.
    static func heroHomeSwap(_ dir: Int) -> AnyTransition {
        let inX: CGFloat = dir < 0 ? -56 : 56
        let outX: CGFloat = dir == 0 ? 64 : (dir > 0 ? -64 : 64)
        return .asymmetric(
            insertion: .modifier(active: HeroHomeSwap(p: 0, dx: inX), identity: HeroHomeSwap(p: 1, dx: inX)),
            removal: .modifier(active: HeroHomeSwap(p: 0, dx: outX), identity: HeroHomeSwap(p: 1, dx: outX)))
    }
}
