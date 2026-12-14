import AppKit
import Core
import SwiftUI

/// «Сейчас и сводка»: слева крупное время, световой день и карточка главной активности,
/// справа плотный список строк-сводок, который сам поднимает наверх важное.
struct GlanceHome: View {
    let model: IslandModel

    static let width: CGFloat = 620
    static let band: CGFloat = 200
    static let pad: CGFloat = 14
    static let gap: CGFloat = 12
    static let leftWidth: CGFloat = 268
    static let heroHeight: CGFloat = 84
    static let rowHeight: CGFloat = 28
    static let rowOpen: CGFloat = 52
    static let rowGap: CGFloat = 2
    static let smartKey = "module.notch.glance.smart"
    static let blue = Color(hex: 0x60A5FA)

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: min(max(width, m.notch.width + 160), 640), height: m.notch.height + min(band, 250 - m.notch.height))
    }

    @State private var appeared = false
    @State private var breathe = false
    /// Строка под курсором раскрывается и показывает подробность.
    @State private var hoveredID: String?
    /// Пока курсор над списком, умный порядок замирает — строки не прыгают из-под руки.
    @State private var frozen: [String]?
    @State private var smart = UserDefaults.standard.object(forKey: GlanceHome.smartKey) as? Bool ?? true
    @State private var sunHover = false
    @State private var watched: Set<String> = []
    /// Перетаскивание в правке: какая строка, сдвиг уже переставленных шагов, где курсор.
    @State private var dragID: String?
    @State private var dragY: CGFloat = 0
    @State private var dragShift: CGFloat = 0
    @State private var dragPoint: CGPoint = .zero
    @State private var overPin = false

    private var rightWidth: CGFloat { Self.size(model).width - 2 * Self.pad - Self.leftWidth - Self.gap }
    /// Граница левой части: правее — список, левее — зона «станет главной».
    private var leftEdge: CGFloat { Self.pad + Self.leftWidth + Self.gap / 2 }

    var body: some View {
        let _ = model.tick
        let size = Self.size(model)
        HStack(alignment: .top, spacing: Self.gap) {
            nowColumn.frame(width: Self.leftWidth)
            listColumn.frame(width: rightWidth)
        }
        .padding(.horizontal, Self.pad)
        .padding(.top, model.notch.height + 8)
        .padding(.bottom, 12)
        .frame(width: size.width, height: size.height, alignment: .top)
        .coordinateSpace(.named("glance"))
        .overlay(alignment: .topLeading) { ghost }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Springs.island, value: model.homeEditing)
        .onAppear {
            withAnimation { appeared = true }
            breathe = true
            model.homeVerticalScroll = true
            model.homePager = { [model] dir in Self.page(model, dir) }
            model.hub?.weather.refreshIfStale()
            syncWatch(model.homeIDs)
        }
        .onDisappear {
            model.homeVerticalScroll = false
            model.homePager = nil
            for id in watched { model.watchWidget(id, false) }
            watched = []
        }
        .onChange(of: model.homeIDs) { _, ids in syncWatch(ids) }
        // Автогерой пересчитывается сам, пока «Главная» открыта.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                model.updateHero()
            }
        }
    }

    // MARK: Левая колонка — «Сейчас»

    private var nowColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            TimelineView(.everyMinute) { ctx in
                VStack(alignment: .leading, spacing: 0) {
                    timeRow(ctx.date)
                    daylightBar(ctx.date)
                        .padding(.top, 9).padding(.bottom, 8)
                }
            }
            hero
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 16)
                .scaleEffect(appeared ? 1 : 0.96)
                .animation(HomeAnim.spring(0.55, 0.78, delay: 0.22), value: appeared)
            chips
                .padding(.top, 8)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 12)
                .animation(HomeAnim.spring(0.55, 0.78, delay: 0.3), value: appeared)
        }
    }

    /// Крупное время с дышащим двоеточием, справа дата и закат. Щелчок — день в календаре.
    private func timeRow(_ now: Date) -> some View {
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        // 12 или 24 часа — как в системе: «2:05», а не «14:05».
        let hour = WidgetTime.twelveHour ? ((c.hour ?? 0) % 12 == 0 ? 12 : (c.hour ?? 0) % 12) : (c.hour ?? 0)
        let day = Self.daylight(model, now: now)
        // Время вылетает из-под камеры и садится на место.
        let fly = CGSize(width: Self.size(model).width / 2 - Self.pad - 56, height: -(model.notch.height + 24))
        return HStack(alignment: .bottom, spacing: 12) {
            HStack(spacing: 0) {
                Text("\(hour)").contentTransition(.numericText())
                Text(":")
                    .opacity(breathe ? 0.35 : 1)
                    .animation(.easeInOut(duration: 1).repeatForever(autoreverses: true), value: breathe)
                    .padding(.horizontal, 1)
                Text(String(format: "%02d", c.minute ?? 0)).contentTransition(.numericText())
            }
            .font(.system(size: 44, weight: .light).monospacedDigit())
            .tracking(-1.5)
            .foregroundStyle(Palette.textPrimary)
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: c.minute)
            .fixedSize()
            .frame(height: 42, alignment: .bottom)
            .scaleEffect(appeared ? 1 : 0.3)
            .offset(appeared ? .zero : fly)
            .opacity(appeared ? 1 : 0)
            .blur(radius: appeared ? 0 : 4)
            .animation(HomeAnim.spring(0.7, 0.72, delay: 0.08), value: appeared)

            VStack(alignment: .leading, spacing: 2) {
                if sunHover, let rise = day.rise, let set = day.set {
                    Text(Moon.name(Moon.age(now)))
                        .transition(.opacity.combined(with: .offset(y: 4)))
                    Label {
                        Text("\(WidgetTime.short(rise, day.tz)) — \(WidgetTime.short(set, day.tz))")
                    } icon: {
                        Image(systemName: "sun.horizon.fill").foregroundStyle(Color(hex: 0xFBBF24))
                    }
                    .transition(.opacity.combined(with: .offset(y: 4)))
                } else {
                    Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppLocale.current)))
                        .transition(.opacity.combined(with: .offset(y: -4)))
                    if let line = sunLine(day, now: now) {
                        Label { Text(line.text) } icon: { Image(systemName: line.symbol).foregroundStyle(Color(hex: 0xFB923C)) }
                            .transition(.opacity.combined(with: .offset(y: -4)))
                    }
                }
            }
            .labelStyle(GlanceLabelStyle())
            .font(.system(size: 11.5))
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(1)
            .padding(.bottom, 1)
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 10)
            .animation(HomeAnim.spring(0.5, 0.8, delay: 0.2), value: appeared)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: sunHover)
            Spacer(minLength: 0)
        }
        .frame(height: 42)
        .contentShape(Rectangle())
        .onTapGesture { openTab("calendar", at: CGPoint(x: Self.pad + 60, y: model.notch.height + 30)) }
        .help("Открыть календарь дня")
    }

    private func sunLine(_ d: GlanceDaylight, now: Date) -> (symbol: String, text: String)? {
        guard let rise = d.rise, let set = d.set else { return nil }
        if now < rise { return ("sunrise.fill", String(localized: "восход в \(WidgetTime.short(rise, d.tz))")) }
        if now < set { return ("sunset.fill", String(localized: "закат в \(WidgetTime.short(set, d.tz))")) }
        return ("moon.stars.fill", Moon.name(Moon.age(now)).lowercased())
    }

    /// Тонкая шкала светового дня: солнце идёт по ней, к закату шкала теплеет. Ночью — луна.
    private func daylightBar(_ now: Date) -> some View {
        let d = Self.daylight(model, now: now)
        let w = Self.leftWidth
        let f = appeared ? d.fraction : 0
        let warm = d.day ? d.fraction : 0
        let sun = d.day ? Color(hex: 0xFCD34D).mix(Color(hex: 0xFB923C), warm) : Color(hex: 0xCBD5E1)
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.12))
            if d.day {
                Capsule()
                    .fill(LinearGradient(colors: [Color(hex: 0xFBBF24).opacity(0.12), Color(hex: 0xFBBF24), Color(hex: 0xFB923C).opacity(0.4 + 0.6 * warm)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(w * f, 0))
            }
            Circle().fill(sun)
                .frame(width: 9, height: 9)
                .shadow(color: (d.day ? Color(hex: 0xFB923C) : Color.white).opacity(d.day ? 0.7 : 0.4), radius: 5)
                .scaleEffect(sunHover ? 1.4 : 1)
                .offset(x: max(min(w * f - 4.5, w - 9), 0))
        }
        .frame(width: w, height: 3)
        .animation(.spring(response: 1.1, dampingFraction: 0.85).delay(appeared ? 0.3 : 0), value: f)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: sunHover)
        .frame(height: 3)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { sunHover = $0 }
        .padding(.vertical, -6)
    }

    /// Положение на шкале: днём — от восхода к закату, ночью — луна от заката к восходу.
    private static func daylight(_ m: IslandModel, now: Date) -> GlanceDaylight {
        let start = Calendar.current.startOfDay(for: now)
        guard let data = m.hub?.weather.data, let today = data.today(now) else {
            return GlanceDaylight(fraction: now.timeIntervalSince(start) / 86_400, day: false, rise: nil, set: nil)
        }
        // Полярный день или ночь: времени восхода и заката нет, день или ночь — по прогнозу.
        if today.polar {
            return GlanceDaylight(fraction: data.isDay(at: now) ? 0.5 : now.timeIntervalSince(start) / 86_400, day: data.isDay(at: now), rise: nil, set: nil)
        }
        let len = max(today.sunset.timeIntervalSince(today.sunrise), 1)
        let night = max(86_400 - len, 1)
        if now >= today.sunrise && now < today.sunset {
            return GlanceDaylight(fraction: now.timeIntervalSince(today.sunrise) / len, day: true, rise: today.sunrise, set: today.sunset, tz: data.timeZone)
        }
        let f = now < today.sunrise ? 1 - today.sunrise.timeIntervalSince(now) / night : now.timeIntervalSince(today.sunset) / night
        return GlanceDaylight(fraction: min(max(f, 0), 1), day: false, rise: today.sunrise, set: today.sunset, tz: data.timeZone)
    }

    // MARK: Карточка «Сейчас»

    private var hero: some View {
        let id = model.hero
        let editing = model.homeEditing
        return ZStack {
            Group {
                if let id {
                    GlanceHeroCard(model: model, id: id)
                        .id(id)
                        .transition(.asymmetric(
                            insertion: .modifier(active: GlanceFlip(progress: 0, rise: 1), identity: GlanceFlip(progress: 1, rise: 1)),
                            removal: .modifier(active: GlanceFlip(progress: 0, rise: -1), identity: GlanceFlip(progress: 1, rise: -1))))
                } else {
                    emptyHero.transition(.opacity)
                }
            }
            .blur(radius: editing ? 5 : 0)
            .opacity(editing ? 0.6 : 1)
            .allowsHitTesting(!editing)
            if editing { pinZone.transition(.opacity.combined(with: .scale(scale: 0.96))) }
        }
        .frame(height: Self.heroHeight)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // Вкладка растёт из точки щелчка; рамку не храним — её запись перерисовывала бы весь вид.
        .onTapGesture(coordinateSpace: .named("glance")) { p in
            guard !editing, let id else { return }
            openTab(id, at: p)
        }
        .onLongPressGesture(minimumDuration: 0.5) { startEditing() }
    }

    private var emptyHero: some View {
        Button { startEditing() } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 18, weight: .medium))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Здесь будет главное").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                    Text("Добавь виджеты в сводку").font(.system(size: 11))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        }
        .buttonStyle(.plain)
    }

    /// В правке левая часть — зона: строку сюда — и она станет главной.
    private var pinZone: some View {
        let pin = IslandPrefs.heroPin.flatMap { model.glance($0) }
        return HStack(spacing: 12) {
            Image(systemName: overPin ? "pin.fill" : "pin").font(.system(size: 20, weight: .medium))
                .foregroundStyle(overPin ? Self.blue : Palette.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(.degrees(overPin ? -20 : 0))
            VStack(alignment: .leading, spacing: 1) {
                Text(overPin ? String(localized: "Отпусти") : String(localized: "Перетащи строку сюда")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                Text("она станет главной карточкой").font(.system(size: 11))
                Text("сейчас: \(pin?.title ?? String(localized: "авто · самое важное"))").font(.system(size: 11)).lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.62))
            Spacer(minLength: 0)
            if pin != nil {
                Button { model.pinHero(nil) } label: {
                    Text("Авто").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(IslandPressStyle())
                .help("Выбирать автоматически")
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(overPin ? Self.blue.opacity(0.16) : Color.black.opacity(0.66)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(overPin ? Self.blue : Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: overPin ? [] : [6, 5])))
        .scaleEffect(overPin ? 1.03 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: overPin)
    }

    // MARK: Чипы живых активностей

    /// Главный и остальные живые по важности; закреплён вручную — ещё чип «Авто».
    static func chipIDs(_ m: IslandModel) -> [String] {
        let list = m.glances
        let hero = m.hero
        let live = list.filter { $0.id != hero && $0.glance.relevance >= 15 }
            .sorted { $0.glance.relevance > $1.glance.relevance }
            .map(\.id)
        return (hero.map { [$0] } ?? []) + live
    }

    private var chips: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let ids = Self.chipIDs(model)
            let pinned = IslandPrefs.heroPin != nil && !model.homeEditing
            ViewThatFits(in: .horizontal) {
                chipRow(Array(ids.prefix(4)), auto: pinned)
                chipRow(Array(ids.prefix(3)), auto: pinned)
                chipRow(Array(ids.prefix(2)), auto: pinned)
                chipRow(Array(ids.prefix(1)), auto: pinned)
                chipRow([], auto: pinned)
            }
            .frame(width: Self.leftWidth, height: 22, alignment: .leading)
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: ids)
        }
    }

    private func chipRow(_ ids: [String], auto: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(ids, id: \.self) { id in
                if let g = model.glance(id) {
                    GlanceChip(symbol: g.symbol, tint: g.tint, text: Self.chipText(g), selected: id == model.hero) {
                        if id != model.hero { model.pinHero(id) }
                    }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            if auto {
                GlanceChip(symbol: "wand.and.stars", tint: Self.blue, text: String(localized: "Авто"), selected: false) { model.pinHero(nil) }
                    .help("Выбирать автоматически")
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .fixedSize()
    }

    /// Короткое значение (таймер, «через 5 мин») — им, длинное (название трека) — именем виджета.
    static func chipText(_ g: WidgetGlance) -> String {
        g.glance.value.count <= 12 ? g.glance.value : g.title
    }

    /// Свайп двумя пальцами по левой части листает «Сейчас» между живыми активностями.
    static func page(_ m: IslandModel, _ dir: Int) -> Bool {
        guard !m.homeEditing, let p = m.pointer, p.x < pad + leftWidth + gap / 2 else { return false }
        let ids = chipIDs(m)
        guard ids.count > 1, let hero = m.hero else { return false }
        // Порядок чипов меняется при закреплении — листаем по стабильному порядку пользователя.
        let order = m.homeIDs.filter(ids.contains)
        guard let j = order.firstIndex(of: hero) else { return false }
        let next = order[(j + dir + order.count) % order.count]
        m.pinHero(next)
        return true
    }

    // MARK: Правая колонка — сводка

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                rows
            }
            if model.homeEditing {
                tray
                    .padding(.top, 2)
                    .transition(.offset(y: 24).combined(with: .opacity))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("СВОДКА").font(.system(size: 11, weight: .medium)).tracking(0.7)
            Spacer(minLength: 0)
            Button {
                Haptics.tap()
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                    smart.toggle()
                    UserDefaults.standard.set(smart, forKey: Self.smartKey)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 9, weight: .bold))
                    Text(smart ? String(localized: "По важности") : String(localized: "Мой порядок"))
                        .contentTransition(.interpolate)
                }
                .font(.system(size: 11, weight: .medium))
                .contentShape(Rectangle())
            }
            .buttonStyle(GlanceHoverStyle())
            .help(smart ? String(localized: "Важное сейчас наверху") : String(localized: "Как расставлено в правке"))
            Button {
                Haptics.tap()
                withAnimation(Springs.island) { model.homeEditing.toggle() }
            } label: {
                HStack(spacing: 4) {
                    if !model.homeEditing { Image(systemName: "pencil").font(.system(size: 10, weight: .bold)) }
                    Text(model.homeEditing ? String(localized: "Готово") : String(localized: "Править"))
                }
                .font(.system(size: 11, weight: model.homeEditing ? .semibold : .medium))
                .foregroundStyle(model.homeEditing ? Self.blue : Palette.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlanceHoverStyle())
        }
        .foregroundStyle(Palette.textSecondary)
        .padding(.horizontal, 8)
        .frame(height: 18)
        .opacity(appeared ? 1 : 0)
        .offset(x: appeared ? 0 : 22)
        .animation(HomeAnim.spring(0.5, 0.8, delay: 0.12), value: appeared)
    }

    /// Порядок строк: в правке и в «Моём порядке» — пользовательский, иначе по важности.
    private func ordered(_ list: [WidgetGlance]) -> [WidgetGlance] {
        guard smart, !model.homeEditing else { return list }
        let index = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = list.sorted { a, b in
            let ra = a.glance.relevance.rounded(), rb = b.glance.relevance.rounded()
            return ra != rb ? ra > rb : (index[a.id] ?? 0) < (index[b.id] ?? 0)
        }
        guard let frozen else { return sorted }
        let byID = Dictionary(sorted.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kept = frozen.compactMap { byID[$0] }
        return kept + sorted.filter { !frozen.contains($0.id) }
    }

    private var rows: some View {
        let list = ordered(model.glances)
        let editing = model.homeEditing
        let order = list.map(\.id)
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: Self.rowGap) {
                if list.isEmpty { emptyList }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, g in
                    row(g, index: i, editing: editing)
                }
            }
            .padding(.bottom, 18)
            .animation(.spring(response: 0.5, dampingFraction: 0.78), value: order)
            .animation(.spring(response: 0.35, dampingFraction: 0.72), value: hoveredID)
        }
        .scrollDisabled(dragID != nil)
        // Нижний край гаснет: видно, что ниже есть ещё.
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 18)
            }
        }
        .padding(.horizontal, -6)
        .onHover { inside in
            if inside, frozen == nil { frozen = ordered(model.glances).map(\.id) }
            if !inside { withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) { frozen = nil; hoveredID = nil } }
        }
    }

    private var emptyList: some View {
        Button { startEditing() } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                Text("Добавь виджеты").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Palette.textSecondary)
            .frame(maxWidth: .infinity).frame(height: 56)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Palette.textSecondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func row(_ g: WidgetGlance, index: Int, editing: Bool) -> some View {
        let dragging = dragID == g.id
        let open = hoveredID == g.id && !editing && dragID == nil && g.glance.detail != nil
        let hot = g.glance.relevance >= 70
        return GlanceRow(glance: g, open: open, hot: hot, editing: editing, dragging: dragging, appeared: appeared, delay: 0.18 + Double(index) * 0.05) {
            remove(g.id)
        }
        .frame(height: open ? Self.rowOpen : Self.rowHeight, alignment: .top)
        .padding(.horizontal, 6)
        // Барабан: у краёв прокрутки строки наклоняются и гаснут.
        .scrollTransition(.interactive, axis: .vertical) { c, phase in
            c.opacity(phase.isIdentity ? 1 : 0.35)
                .scaleEffect(phase.isIdentity ? 1 : 0.94)
                .rotation3DEffect(.degrees(phase.value * -24), axis: (x: 1, y: 0, z: 0))
        }
        .opacity(dragging && overPin ? 0.35 : 1)
        .offset(y: dragging ? dragY : 0)
        .zIndex(dragging ? 1 : 0)
        .onHover { inside in
            guard !editing, dragID == nil else { return }
            if inside { hoveredID = g.id } else if hoveredID == g.id { hoveredID = nil }
        }
        .contentShape(Rectangle())
        // Точку щелчка берём из жеста — без замеров рамок на каждый кадр прокрутки.
        .onTapGesture(coordinateSpace: .named("glance")) { p in
            guard !editing else { return }
            openTab(g.id, at: p)
        }
        .onLongPressGesture(minimumDuration: 0.5) { startEditing() }
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("glance"))
            .onChanged { drag(g.id, $0) }
            .onEnded { _ in endDrag(g.id) },
                 including: editing ? .all : .subviews)
    }

    // MARK: Правка

    /// Лоток скрытых виджетов: пунктирные чипы, что не влезло — в меню «Ещё».
    private var tray: some View {
        let (fit, more) = trayEntries()
        return HStack(spacing: 5) {
            if fit.isEmpty && more.isEmpty {
                Text("Все виджеты уже в сводке").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
            }
            ForEach(fit) { e in
                Button { add(e.id) } label: { GlanceDashed(text: "+ " + e.title) }
                    .buttonStyle(IslandPressStyle())
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
            if !more.isEmpty {
                Menu {
                    ForEach(more) { e in
                        Button { add(e.id) } label: { Label(e.title, systemImage: e.symbol) }
                    }
                } label: {
                    GlanceDashed(text: String(localized: "Ещё \(more.count)"))
                }
                .menuStyle(.button).buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
        .frame(height: 22)
        .padding(.horizontal, 2)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: fit.map(\.id))
    }

    private func trayEntries() -> ([WidgetEntry], [WidgetEntry]) {
        let chosen = Set(IslandPrefs.widgets)
        let rest = WidgetEntry.all.filter { !chosen.contains($0.id) }
        var used: CGFloat = 0
        var fit: [WidgetEntry] = []
        // Место под «Ещё N» оставляем, только если всё не влезет.
        let total = rest.reduce(CGFloat(0)) { $0 + Self.chipWidth("+ " + $1.title) + 5 }
        let avail = rightWidth - 4 - (total > rightWidth - 4 ? 62 : 0)
        for e in rest {
            let w = Self.chipWidth("+ " + e.title) + 5
            guard used + w <= avail else { break }
            fit.append(e)
            used += w
        }
        return (fit, Array(rest.dropFirst(fit.count)))
    }

    static func chipWidth(_ text: String) -> CGFloat { IslandModel.width(text, weight: .medium) * 11 / 13 + 18 }

    private func startEditing() {
        guard !model.homeEditing else { return }
        Haptics.tap()
        hoveredID = nil
        withAnimation(Springs.island) { model.homeEditing = true }
    }

    private func openTab(_ id: String, at p: CGPoint) {
        let w = model.bodySize.width, h = model.bodySize.height
        model.openWidget(id, anchor: UnitPoint(x: p.x / max(w, 1), y: p.y / max(h, 1)), compact: true)
    }

    private func add(_ id: String) {
        Haptics.tap()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
            IslandPrefs.widgets.append(id)
            model.widgetsChanged()
        }
        model.hub?.refresh()
    }

    private func remove(_ id: String) {
        Haptics.tap()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
            IslandPrefs.widgets.removeAll { $0 == id }
            if IslandPrefs.heroPin == id { IslandPrefs.heroPin = nil }
            model.widgetsChanged()
        }
    }

    /// Строку тянут: прошла половину соседа — меняются местами; над левой частью — станет главной.
    private func drag(_ id: String, _ v: DragGesture.Value) {
        if dragID != id {
            dragID = id
            dragShift = 0
            hoveredID = nil
            Haptics.tap()
        }
        dragPoint = v.location
        let over = v.location.x < leftEdge
        if over != overPin {
            overPin = over
            if over { Haptics.tap() }
        }
        dragY = v.translation.height - dragShift
        let ids = model.homeIDs
        guard let i = ids.firstIndex(of: id) else { return }
        let step = Self.rowHeight + Self.rowGap
        var list = IslandPrefs.widgets
        if dragY > step / 2, i + 1 < ids.count, let a = list.firstIndex(of: id), let b = list.firstIndex(of: ids[i + 1]) {
            list.swapAt(a, b)
            dragShift += step
            dragY -= step
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { IslandPrefs.widgets = list; model.widgetsChanged() }
            Haptics.tap()
        } else if dragY < -step / 2, i > 0, let a = list.firstIndex(of: id), let b = list.firstIndex(of: ids[i - 1]) {
            list.swapAt(a, b)
            dragShift -= step
            dragY += step
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { IslandPrefs.widgets = list; model.widgetsChanged() }
            Haptics.tap()
        }
    }

    private func endDrag(_ id: String) {
        let pin = overPin
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            dragID = nil
            dragY = 0
            dragShift = 0
            overPin = false
        }
        if pin { model.pinHero(id) }
    }

    /// Строка, вынесенная над левой частью: летит за курсором с тенью.
    @ViewBuilder private var ghost: some View {
        if let id = dragID, overPin, let g = model.glance(id) {
            HStack(spacing: 8) {
                GlanceIcon(symbol: g.symbol, tint: g.tint, hot: false)
                Text(g.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textPrimary).lineLimit(1)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0x2A2A2C)))
            .shadow(color: .black.opacity(0.9), radius: 12, y: 6)
            .scaleEffect(1.06)
            .fixedSize()
            .position(x: dragPoint.x, y: max(dragPoint.y, model.notch.height + 16))
            .allowsHitTesting(false)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    /// Модульным виджетам в строке нужны замеры — включаем, пока строка видна.
    private func syncWatch(_ ids: [String]) {
        let now = Set(ids)
        for id in now.subtracting(watched) { model.watchWidget(id, true) }
        for id in watched.subtracting(now) { model.watchWidget(id, false) }
        watched = now
    }
}

/// Где солнце (или луна) на шкале дня.
private struct GlanceDaylight {
    let fraction: Double
    let day: Bool
    let rise: Date?
    let set: Date?
    /// Часовой пояс города погоды — восход и закат по его часам.
    var tz: TimeZone = .current
}

// MARK: Строка сводки

/// Строка: цветная плашка, подпись, мини-шкала, значение-одометр; раскрытая — с подробностью.
private struct GlanceRow: View {
    let glance: WidgetGlance
    let open: Bool
    let hot: Bool
    let editing: Bool
    let dragging: Bool
    let appeared: Bool
    let delay: Double
    let onRemove: () -> Void

    var body: some View {
        let g = glance.glance
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if editing {
                    Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.4))
                        .frame(width: 12)
                        .transition(.offset(x: -8).combined(with: .opacity))
                }
                GlanceIcon(symbol: glance.symbol, tint: glance.tint, hot: hot && !editing)
                Text(glance.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 6)
                if !editing, let p = g.progress {
                    GlanceMeter(progress: p, tint: glance.tint)
                        .frame(width: 40, height: 3)
                        .transition(.opacity)
                }
                if !editing {
                    Text(g.value)
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(hot ? glance.tint : Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.numericText())
                        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: g.value)
                        .frame(maxWidth: 130, alignment: .trailing)
                        // Значение прокатывается при появлении, чуть позже строки.
                        .opacity(appeared ? 1 : 0)
                        .offset(y: appeared ? 0 : 9)
                        .blur(radius: appeared ? 0 : 3)
                        .animation(HomeAnim.spring(0.5, 0.75, delay: delay + 0.15), value: appeared)
                        .transition(.opacity)
                }
                if editing {
                    Button(action: onRemove) {
                        Image(systemName: "minus").font(.system(size: 9, weight: .black)).foregroundStyle(.black)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color(hex: 0xF87171)))
                    }
                    .buttonStyle(IslandPressStyle())
                    .help("Убрать из сводки")
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .frame(height: GlanceHome.rowHeight)
            if open, let d = g.detail {
                HStack(spacing: 6) {
                    Text(d).lineLimit(1)
                    if let p = g.progress { Spacer(minLength: 4); Text("\(Int((p * 100).rounded()))%").monospacedDigit() }
                }
                .font(.system(size: 11))
                .foregroundStyle(Palette.textSecondary)
                .padding(.leading, 28)
                .frame(height: 20, alignment: .top)
                .transition(.modifier(active: GlanceBlur(progress: 0), identity: GlanceBlur(progress: 1)))
            }
        }
        .padding(.horizontal, 8)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(background)
        }
        .scaleEffect(dragging ? 1.03 : 1)
        .shadow(color: .black.opacity(dragging ? 0.9 : 0), radius: 10, y: 5)
        // Каскад: строки въезжают справа одна за другой.
        .opacity(appeared ? 1 : 0)
        .offset(x: appeared ? 0 : 24)
        .animation(HomeAnim.spring(0.5, 0.78, delay: delay), value: appeared)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: dragging)
    }

    private var background: Color {
        if dragging { return Color(hex: 0x2A2A2C) }
        if editing { return Color.white.opacity(0.05) }
        if open { return Color.white.opacity(0.08) }
        if hot { return glance.tint.opacity(0.14) }
        return .clear
    }
}

/// Цветная плашка значка; срочное — пульсирует кольцом.
private struct GlanceIcon: View {
    let symbol: String
    let tint: Color
    let hot: Bool

    var body: some View {
        ZStack {
            if hot {
                // Кольцо растёт ~8 pt/с — 15 кадров хватает.
                TimelineView(.animation(minimumInterval: 1 / 15)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(tint.opacity(0.6 * (1 - t)), lineWidth: 2)
                        .scaleEffect(1 + 0.7 * t)
                }
            }
            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint)
        }
        .frame(width: 20, height: 20)
    }
}

/// Мини-шкала: при появлении дорисовывается слева направо.
private struct GlanceMeter: View {
    let progress: Double
    let tint: Color
    @State private var shown = false

    var body: some View {
        let p = min(max(progress, 0), 1)
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.15))
            Capsule().fill(tint).frame(width: 40 * (shown ? p : 0))
        }
        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: p)
        .onAppear { withAnimation(HomeAnim.ease(0.9, delay: 0.35)) { shown = true } }
    }
}

// MARK: Карточка «Сейчас»

/// Главная живая активность: музыка, таймер, встреча, агент или сводка любого виджета.
private struct GlanceHeroCard: View {
    let model: IslandModel
    let id: String
    @State private var ringIn = false

    var body: some View {
        let _ = model.tick
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.07))
                glow
                content(ctx.date)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        }
        .onAppear {
            model.watchWidget(id, true)
            withAnimation(HomeAnim.spring(1.1, 0.85, delay: 0.15)) { ringIn = true }
        }
        .onDisappear { model.watchWidget(id, false) }
    }

    /// Свечение: у музыки — цвета обложки, у остального — цвет виджета; медленно дышит.
    @ViewBuilder private var glow: some View {
        if id == BuiltinWidget.player.rawValue, let info = model.player?.info, !info.palette.isEmpty {
            GlowBackground(colors: info.palette.prefix(3).map { Color(nsColor: $0) }, playing: info.playing)
        } else {
            GlanceGlow(colors: glowColors)
        }
    }

    private var glowColors: [Color] {
        switch BuiltinWidget(rawValue: id) {
        case .timer:
            let tint = model.timer?.tint ?? BuiltinWidget.timer.tint
            return [tint.opacity(0.45), Color(hex: 0xFBBF24).opacity(0.22)]
        case .calendar:
            let c = nextEvent(Date()).map { Color(nsColor: $0.color) } ?? BuiltinWidget.calendar.tint
            return [c.opacity(0.42), BuiltinWidget.calendar.tint.opacity(0.2)]
        case .agents:
            return [BuiltinWidget.agents.tint.opacity(0.45), Color(hex: 0x60A5FA).opacity(0.2)]
        default:
            let tint = model.glance(id)?.tint ?? .white
            return [tint.opacity(0.38), tint.opacity(0.16)]
        }
    }

    @ViewBuilder private func content(_ now: Date) -> some View {
        switch BuiltinWidget(rawValue: id) {
        case .player:
            if let info = model.player?.info { player(info, now: now) } else { generic(now) }
        case .timer:
            if let t = model.timer { timer(t, now: now) } else { generic(now) }
        case .calendar:
            if let e = nextEvent(now) { meeting(e, now: now) } else { generic(now) }
        case .agents:
            if let s = model.agents?.headline { agent(s) } else { generic(now) }
        default:
            generic(now)
        }
    }

    private func nextEvent(_ now: Date) -> IslandEvent? {
        (model.calendar?.events ?? []).first { !$0.allDay && $0.end > now }
    }

    // Музыка

    private func player(_ info: NowPlayingInfo, now: Date) -> some View {
        let tint = info.palette.first.map { Color(nsColor: $0) } ?? BuiltinWidget.player.tint
        return HStack(spacing: 12) {
            Group {
                if let a = info.artwork {
                    Image(nsImage: a).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack { Color.white.opacity(0.1); Image(systemName: "music.note").foregroundStyle(Palette.textSecondary) }
                }
            }
            .frame(width: 58, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: tint.opacity(0.35), radius: 9, y: 6)
            .scaleEffect(info.playing ? 1 : 0.92)
            .animation(.spring(response: 0.4, dampingFraction: 0.6), value: info.playing)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(info.artist).font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                HStack(spacing: 10) {
                    control("backward.fill", 11) { model.player?.send(.previous) }
                    control(info.playing ? "pause.fill" : "play.fill", 14) { model.player?.send(.toggle) }
                    control("forward.fill", 11) { model.player?.send(.next) }
                    Spacer(minLength: 0)
                    GlanceEQ(playing: info.playing, tint: tint)
                }
                .padding(.top, 1)
                if let d = info.duration, d > 0, let p = info.position(at: now) {
                    GlanceBar(progress: p / d, tint: Palette.textPrimary)
                        .animation(.linear(duration: 1), value: p)
                }
            }
        }
    }

    // Таймер

    private func timer(_ t: IslandTimer, now: Date) -> some View {
        let active = t.isActive
        let left = active ? 1 - t.progress(at: now) : 1
        let running: Bool = { if case .running = t.state { return true } else { return false } }()
        return HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 4)
                Circle().trim(from: 0, to: ringIn ? max(0.001, left) : 0)
                    .stroke(t.tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: t.tint.opacity(0.6), radius: 5)
                    .animation(.linear(duration: 1), value: left)
                if t.mode == .pomodoro {
                    Text("\(min(t.completed + 1, t.cycle))/\(t.cycle)").font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Palette.textPrimary)
                } else {
                    Image(systemName: "timer").font(.system(size: 16, weight: .semibold)).foregroundStyle(t.tint)
                }
            }
            .frame(width: 54, height: 54)
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.state == .finished ? String(localized: "Время вышло") : IslandTimer.format(active ? t.remaining(at: now) : t.duration))
                    .font(.system(size: 26, weight: .light).monospacedDigit())
                    .foregroundStyle(Palette.textPrimary)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: Int(t.remaining(at: now)))
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(t.mode == .pomodoro ? String(localized: "Помодоро · \(t.phase.title.lowercased())") : (running ? String(localized: "Таймер идёт") : (active ? String(localized: "Пауза") : String(localized: "Таймер"))))
                    .font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                HStack(spacing: 8) {
                    control(running ? "pause.fill" : "play.fill", 12) { active ? t.toggle() : t.start() }
                    if active {
                        control("arrow.counterclockwise", 11) { t.stop() }
                        Spacer(minLength: 0)
                        pill(String(localized: "+1 мин")) { t.add(60) }
                    } else {
                        Spacer(minLength: 0)
                        ForEach([5, 15, 25], id: \.self) { m in pill(m == 25 ? String(localized: "25 мин") : "\(m)") { t.start(TimeInterval(m * 60)) } }
                    }
                }
            }
        }
    }

    // Встреча

    private func meeting(_ e: IslandEvent, now: Date) -> some View {
        let color = Color(nsColor: e.color)
        let mins = e.start.timeIntervalSince(now) / 60
        return HStack(spacing: 12) {
            VStack(spacing: -2) {
                Text(e.start.formatted(.dateTime.weekday(.abbreviated).locale(AppLocale.current)).uppercased())
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(BuiltinWidget.calendar.tint)
                Text(e.start.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Palette.textPrimary)
            }
            .frame(width: 58, height: 58)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.35)))
            .overlay(alignment: .bottom) {
                // Последний час до встречи шкала заполняется.
                if mins > 0, mins <= 60 {
                    Capsule().fill(color).frame(width: 40 * (1 - mins / 60), height: 3).padding(.bottom, 6)
                        .frame(width: 40, alignment: .leading).padding(.bottom, 0)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(CalendarWidget.until(e, now: now))
                    .font(.system(size: 20, weight: .light).monospacedDigit())
                    .foregroundStyle(e.isNow(now) || mins <= 10 ? color : Palette.textPrimary)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: Int(mins))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(e.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                HStack(spacing: 6) {
                    Text(e.start.formatted(date: .omitted, time: .shortened) + "–" + e.end.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if let url = e.joinURL, mins <= 15 {
                        Button { NSWorkspace.shared.open(url); Haptics.tap() } label: {
                            Label("Войти", systemImage: "video.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 9).frame(height: 20)
                                .background(Capsule().fill(Palette.success))
                        }
                        .buttonStyle(IslandPressStyle())
                    }
                }
            }
        }
    }

    // Агент

    private func agent(_ s: AgentSession) -> some View {
        HStack(spacing: 12) {
            AgentMark(session: s, size: 40)
                .frame(width: 58, height: 58)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.3)))
            VStack(alignment: .leading, spacing: 2) {
                Text(AgentsWidget.state(s)).font(.system(size: 17, weight: .light)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(s.name + " · " + s.project).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                if let n = model.agents?.sessions.count, n > 1 {
                    Text("Сессий: \(n)").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }

    // Любой другой виджет — его сводка крупно.

    @ViewBuilder private func generic(_ now: Date) -> some View {
        if let g = model.glance(id, now: now) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(g.tint.opacity(0.2))
                    Image(systemName: g.symbol).font(.system(size: 24, weight: .medium)).foregroundStyle(g.tint)
                }
                .frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.glance.value)
                        .font(.system(size: 22, weight: .light).monospacedDigit())
                        .foregroundStyle(Palette.textPrimary)
                        .contentTransition(.numericText())
                        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: g.glance.value)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(g.glance.detail ?? g.title).font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    if let p = g.glance.progress { GlanceBar(progress: p, tint: g.tint).padding(.top, 3) }
                }
            }
        }
    }

    private func control(_ symbol: String, _ pt: CGFloat, action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.tap() } label: {
            Image(systemName: symbol).font(.system(size: pt, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: pt + 10, height: pt + 8).contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.tap() } label: {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                .padding(.horizontal, 7).frame(height: 19)
                .background(Capsule().fill(Color.white.opacity(0.14)))
        }
        .buttonStyle(IslandPressStyle())
    }
}

/// Два мягких пятна цвета, медленно дышат.
private struct GlanceGlow: View {
    let colors: [Color]

    var body: some View {
        // Дыхание на 7 с — 10 кадров глазу хватает.
        TimelineView(.animation(minimumInterval: 1 / 10)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let s = (sin(t * 2 * .pi / 7) + 1) / 2
            ZStack {
                RadialGradient(colors: [colors.first ?? .clear, .clear], center: UnitPoint(x: 0.22 + 0.06 * s, y: 0.72),
                               startRadius: 0, endRadius: 150)
                RadialGradient(colors: [colors.dropFirst().first ?? .clear, .clear], center: UnitPoint(x: 0.82 - 0.05 * s, y: 0.2),
                               startRadius: 0, endRadius: 130)
            }
            .scaleEffect(1 + 0.12 * s)
            .opacity(0.7 + 0.3 * s)
        }
        .allowsHitTesting(false)
    }
}

/// Три полоски эквалайзера в цвет обложки; на паузе замирают.
private struct GlanceEQ: View {
    let playing: Bool
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    let h = playing ? 3 + 9 * (sin(t * 7.8 + Double(i) * 2.1) + 1) / 2 : 3
                    Capsule().fill(tint).frame(width: 2.5, height: h)
                }
            }
            .frame(height: 12, alignment: .bottom)
        }
    }
}

/// Тонкая полоса прогресса.
private struct GlanceBar: View {
    let progress: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(tint).frame(width: geo.size.width * min(max(progress, 0), 1))
            }
        }
        .frame(height: 3)
    }
}

// MARK: Мелочи

/// Чип живой активности под «Сейчас».
private struct GlanceChip: View {
    let symbol: String
    let tint: Color
    let text: String
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button { action() } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text(text).font(.system(size: 11, weight: .medium).monospacedDigit())
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            .foregroundStyle(selected || hover ? Palette.textPrimary : Palette.textSecondary)
            .padding(.horizontal, 9).frame(height: 22)
            .background(Capsule().fill(Color.white.opacity(selected ? 0.17 : (hover ? 0.11 : 0.07))))
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: selected)
    }
}

/// Пунктирный чип лотка правки.
private struct GlanceDashed: View {
    let text: String
    @State private var hover = false

    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(hover ? Palette.textPrimary : Color.white.opacity(0.78))
            .padding(.horizontal, 8).frame(height: 22)
            .overlay(Capsule().strokeBorder(Color.white.opacity(hover ? 0.5 : 0.28), style: StrokeStyle(lineWidth: 1, dash: hover ? [] : [3, 3])))
            .contentShape(Capsule())
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

/// Кнопка-подпись заголовка: светлеет под курсором.
private struct GlanceHoverStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GlanceHoverLabel(configuration: configuration)
    }
}

private struct GlanceHoverLabel: View {
    let configuration: ButtonStyleConfiguration
    @State private var hover = false

    var body: some View {
        configuration.label
            .brightness(hover ? 0.35 : 0)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

/// Значок и текст вплотную — для строк даты и заката.
private struct GlanceLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 10, weight: .semibold))
            configuration.title
        }
    }
}

/// Смена «Сейчас»: карточка перелистывается с размытием.
private struct GlanceFlip: ViewModifier {
    let progress: Double
    let rise: Double
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .offset(y: (1 - progress) * 14 * rise)
            .scaleEffect(0.94 + 0.06 * progress)
            .blur(radius: (1 - progress) * 7)
    }
}

/// Подробность раскрытой строки проявляется из размытия.
private struct GlanceBlur: ViewModifier {
    let progress: Double
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .offset(y: (1 - progress) * -6)
            .blur(radius: (1 - progress) * 3)
    }
}

private extension Color {
    /// Смесь двух цветов: 0 — свой, 1 — другой.
    func mix(_ other: Color, _ f: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let b = NSColor(other).usingColorSpace(.sRGB) ?? .white
        let t = CGFloat(min(max(f, 0), 1))
        return Color(.sRGB, red: Double(a.redComponent + (b.redComponent - a.redComponent) * t),
                     green: Double(a.greenComponent + (b.greenComponent - a.greenComponent) * t),
                     blue: Double(a.blueComponent + (b.blueComponent - a.blueComponent) * t), opacity: 1)
    }
}
