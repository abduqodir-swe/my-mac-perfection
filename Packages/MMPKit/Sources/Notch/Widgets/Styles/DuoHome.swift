import AppKit
import Core
import IOKit.ps
import SwiftUI

/// «Виджеты в ряд»: широкий остров из 2–4 одинаковых слотов, в каждом — любой виджет на выбор
/// (плеер, день с встречами, погода, таймер…). Ширина острова не меняется: слоты делят её поровну.
/// По умолчанию — плеер и день. Замена — в настройках «Острова» или правым щелчком по слоту.
struct DuoHome: View {
    let model: IslandModel

    static let width: CGFloat = 720
    static let band: CGFloat = 176
    static let pad: CGFloat = 24
    static let gap: CGFloat = 16
    /// Прежний ключ (один виджет справа от плеера) — читается для перехода на слоты.
    static let sideKey = "module.notch.duo.side"
    static let slotsKey = "module.notch.duo.slots"
    static let counts = 2...4

    /// Панель правки под рядом: «Добавить» и «Готово».
    static let editBar: CGFloat = 40

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: min(max(width, m.notch.width + 360), 780), height: m.notch.height + band + (m.homeEditing ? editBar : 0))
    }

    /// Виджеты по слотам слева направо.
    static var slots: [String] {
        if let raw = UserDefaults.standard.string(forKey: slotsKey) {
            var seen = Set<String>()
            let ids = raw.split(separator: ",").map(String.init).filter { !$0.isEmpty && seen.insert($0).inserted }
            if counts.contains(ids.count) { return ids }
        }
        let side = UserDefaults.standard.string(forKey: sideKey) ?? BuiltinWidget.calendar.rawValue
        return [BuiltinWidget.player.rawValue, side == BuiltinWidget.player.rawValue ? BuiltinWidget.calendar.rawValue : side]
    }

    static func setSlots(_ ids: [String]) {
        UserDefaults.standard.set(ids.joined(separator: ","), forKey: slotsKey)
    }

    /// Поставить виджет в слот. Если он уже стоит в другом слоте — слоты меняются местами.
    static func replace(_ index: Int, with id: String) {
        var ids = slots
        guard ids.indices.contains(index) else { return }
        if let other = ids.firstIndex(of: id) { ids.swapAt(other, index) } else { ids[index] = id }
        setSlots(ids)
    }

    /// Сменить число слотов: новые получают первый ещё не занятый виджет, лишние уходят справа.
    static func setCount(_ n: Int) {
        var ids = slots
        let n = min(max(n, counts.lowerBound), counts.upperBound)
        while ids.count > n { ids.removeLast() }
        while ids.count < n, let free = WidgetEntry.all.map(\.id).first(where: { !ids.contains($0) }) { ids.append(free) }
        setSlots(ids)
    }

    /// Ширина одного слота при данном числе слотов.
    static func slotWidth(_ m: IslandModel, count: Int) -> CGFloat {
        (size(m).width - 2 * pad - CGFloat(count - 1) * gap) / CGFloat(count)
    }

    static let rowSpace = "duoRow"
    @State private var jiggle = false
    @State private var dragID: String?
    @State private var dragStart = 0
    @State private var dragX: CGFloat = 0

    var body: some View {
        let _ = model.tick
        let size = Self.size(model)
        let ids = Self.slots
        let w = Self.slotWidth(model, count: ids.count)
        let h = Self.band - 30
        let editing = model.homeEditing
        VStack(spacing: 10) {
            // Между слотами — тонкий разделитель в середине зазора; ширина слотов не меняется.
            HStack(alignment: .top, spacing: (Self.gap - 1) / 2) {
                ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                    if i > 0 { DuoDivider(height: h).opacity(editing ? 0 : 1) }
                    slot(i, id: id, ids: ids, size: CGSize(width: w, height: h), editing: editing)
                }
            }
            .coordinateSpace(.named(Self.rowSpace))
            if editing {
                DuoEditBar(model: model, ids: ids)
                    .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .padding(.horizontal, Self.pad)
        .padding(.top, model.notch.height + 14)
        .frame(width: size.width, height: size.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: editing, initial: true) { _, on in
            jiggle = false
            if on { withAnimation(.easeInOut(duration: 0.14).repeatForever(autoreverses: true)) { jiggle = true } }
        }
        .animation(Springs.island, value: editing)
    }

    /// Слот: в обычном режиме — живой виджет; в правке — покачивается, «−» убирает, «⇄» меняет, тянется вбок.
    private func slot(_ i: Int, id: String, ids: [String], size: CGSize, editing: Bool) -> some View {
        let dragging = dragID == id
        let step = size.width + Self.gap
        return ZStack {
            DuoSlot(model: model, index: i, id: id, count: ids.count, boxed: false, size: size)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .allowsHitTesting(!editing)
            if editing {
                // В правке слот целиком ловит перетаскивание, а кнопки виджета не нажимаются.
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(dragging ? 0.08 : 0.04))
                    .contentShape(Rectangle())
            }
        }
        .frame(width: size.width, height: size.height)
        .rotationEffect(.degrees(editing && !dragging ? (jiggle ? 0.7 : -0.7) * (i.isMultiple(of: 2) ? 1 : -1) : 0))
        .overlay(alignment: .topLeading) {
            if editing, ids.count > Self.counts.lowerBound {
                Button { remove(id) } label: { DuoEditBadge(symbol: "minus") }
                    .buttonStyle(IslandPressStyle())
                    .offset(x: -6, y: -6)
                    .help(String(localized: "Убрать этот виджет"))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if editing {
                Menu {
                    ForEach(WidgetEntry.all) { e in
                        Button { replace(i, with: e.id) } label: {
                            if e.id == id { Label(e.title, systemImage: "checkmark") } else { Label(e.title, systemImage: e.symbol) }
                        }
                    }
                } label: { DuoEditBadge(symbol: "arrow.left.arrow.right") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .offset(x: 6, y: 6)
                .help(String(localized: "Заменить"))
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .offset(x: dragging ? dragX : 0)
        .scaleEffect(dragging ? 1.04 : 1)
        .shadow(color: .black.opacity(dragging ? 0.6 : 0), radius: 12, y: 6)
        .zIndex(dragging ? 1 : 0)
        // Координаты — всего ряда, а не слота: слот сам едет под пальцем и меняется местами,
        // в своих координатах он бы «убегал» от жеста, и соседи менялись бы туда-обратно без конца.
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.rowSpace))
            .onChanged { v in drag(id, v.translation.width, step: step) }
            .onEnded { _ in withAnimation(Springs.island) { dragID = nil; dragX = 0 } },
            including: editing ? .all : .subviews)
        .onLongPressGesture(minimumDuration: 0.5) {
            guard !editing else { return }
            Haptics.tap()
            withAnimation(Springs.island) { model.homeEditing = true }
        }
    }

    // MARK: Правка

    private func remove(_ id: String) {
        Haptics.tap()
        withAnimation(Springs.island) {
            DuoHome.setSlots(DuoHome.slots.filter { $0 != id })
            model.tick += 1
        }
    }

    private func replace(_ i: Int, with id: String) {
        Haptics.tap()
        withAnimation(Springs.island) {
            DuoHome.replace(i, with: id)
            model.tick += 1
        }
    }

    /// Слот тянут вбок: прошёл половину соседа — меняются местами, сосед отъезжает пружиной.
    private func drag(_ id: String, _ dx: CGFloat, step: CGFloat) {
        var ids = DuoHome.slots
        guard var cur = ids.firstIndex(of: id) else { return }
        if dragID != id { dragID = id; dragStart = cur }
        var local = dx - CGFloat(cur - dragStart) * step
        let half = step * 0.55
        if local > half, cur + 1 < ids.count {
            ids.swapAt(cur, cur + 1); cur += 1; local -= step
        } else if local < -half, cur > 0 {
            ids.swapAt(cur, cur - 1); cur -= 1; local += step
        } else {
            dragX = local
            return
        }
        Haptics.tap()
        dragX = local
        withAnimation(Springs.control) {
            DuoHome.setSlots(ids)
            model.tick += 1
        }
    }
}

/// Круглая белая кнопка правки («−», «⇄»).
private struct DuoEditBadge: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.system(size: 9, weight: .black)).foregroundStyle(.black)
            .frame(width: 20, height: 20).background(Circle().fill(Color.white))
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

/// Панель правки под рядом: добавить виджет и «Готово».
private struct DuoEditBar: View {
    let model: IslandModel
    let ids: [String]

    var body: some View {
        let rest = WidgetEntry.all.filter { !ids.contains($0.id) }
        let full = ids.count >= DuoHome.counts.upperBound
        HStack(spacing: 10) {
            Menu {
                ForEach(rest) { e in
                    Button { add(e.id) } label: { Label(e.title, systemImage: e.symbol) }
                }
            } label: {
                Label("Добавить", systemImage: "plus").font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .foregroundStyle(full ? Palette.textSecondary : Palette.textPrimary)
            .padding(.horizontal, 12).frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(0.12)))
            .disabled(full || rest.isEmpty)
            .fixedSize()
            if full {
                Text("Не больше четырёх").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button { withAnimation(Springs.island) { model.homeEditing = false } } label: {
                Text("Готово").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 14).frame(height: 26)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(IslandPressStyle())
            .keyboardShortcut(.defaultAction)
        }
        .frame(height: 30)
    }

    private func add(_ id: String) {
        Haptics.tap()
        withAnimation(Springs.island) {
            DuoHome.setSlots(ids + [id])
            model.tick += 1
        }
    }
}

/// Разделитель слотов: волосяная линия, гаснущая к краям, чтобы не резать ряд на клетки.
private struct DuoDivider: View {
    let height: CGFloat

    var body: some View {
        LinearGradient(stops: [.init(color: .white.opacity(0), location: 0),
                               .init(color: .white.opacity(0.22), location: 0.3),
                               .init(color: .white.opacity(0.22), location: 0.7),
                               .init(color: .white.opacity(0), location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .frame(width: 1, height: height * 0.78)
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

/// Один слот: нужный виджет и меню замены по правому щелчку.
private struct DuoSlot: View {
    let model: IslandModel
    let index: Int
    let id: String
    let count: Int
    let boxed: Bool
    let size: CGSize

    var body: some View {
        content
            .contentShape(Rectangle())
            .contextMenu {
                Button(String(localized: "Изменить виджеты")) { withAnimation(Springs.island) { model.homeEditing = true } }
                Menu(String(localized: "Заменить")) {
                    ForEach(WidgetEntry.all) { e in
                        Button { change { DuoHome.replace(index, with: e.id) } } label: {
                            if e.id == id { Label(e.title, systemImage: "checkmark") } else { Text(e.title) }
                        }
                    }
                }
                if count < DuoHome.counts.upperBound {
                    Button(String(localized: "Добавить виджет")) { change { DuoHome.setCount(count + 1) } }
                }
                if count > DuoHome.counts.lowerBound {
                    Button(String(localized: "Убрать этот виджет")) {
                        change {
                            var ids = DuoHome.slots
                            ids.remove(at: index)
                            DuoHome.setSlots(ids)
                        }
                    }
                }
            }
    }

    @ViewBuilder private var content: some View {
        if id == BuiltinWidget.player.rawValue {
            box { DuoPlayer(model: model, width: size.width - (boxed ? 24 : 0)) }
        } else if id == BuiltinWidget.calendar.rawValue {
            box { DuoDay(model: model) }
        } else if model.entry(id) != nil {
            // Широкий вид виджета — только с запасом места; иначе узкий, по центру слота.
            WidgetCard(model: model, slot: HomeSlot(id: id, wide: size.width > 260),
                       size: CGSize(width: size.width > 260 ? size.width : min(size.width, 199), height: size.height),
                       frame: nil, editing: false, bare: true)
                .frame(width: size.width, height: size.height)
                .onTapGesture { model.openWidget(id, anchor: .center) }
        } else {
            DuoDay(model: model)
        }
    }

    /// Подложка как у карточек виджетов (только когда в ряду есть карточки).
    @ViewBuilder private func box<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        if boxed {
            c().padding(12)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        } else {
            c()
        }
    }

    private func change(_ f: () -> Void) {
        f()
        withAnimation(Springs.island) { model.tick += 1 }
    }
}

/// Плеер «Главной»: обложка 120 со значком приложения внутри её угла, текст, полоса и кнопки.
private struct DuoPlayer: View {
    let model: IslandModel
    let width: CGFloat
    static let art: CGFloat = 120

    var body: some View {
        if width < 300, let p = model.player, let info = p.info {
            compact(p, info)
        } else if let p = model.player, let info = p.info {
            let accent: Color = {
                ArtworkAccent.update(info)
                return ArtworkAccent.latest ?? info.colors.last ?? Palette.accent
            }()
            HStack(alignment: .top, spacing: 20) {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkView(info: info, size: Self.art, radius: 16)
                        .frame(width: Self.art, height: Self.art)
                    // Значок источника: небольшой, в чёрном ободке, внутри угла обложки.
                    if info.artwork != nil, let icon = info.appIcon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                            .frame(width: 22, height: 22)
                            .padding(2)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black))
                            .padding(6)
                    }
                }
                .frame(width: Self.art, height: Self.art)
                .onTapGesture { model.switchTab(.player) }
                VStack(alignment: .leading, spacing: 0) {
                    MarqueeText(text: info.cleanTitle, font: .system(size: 16, weight: .bold), running: info.playing)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(height: 21)
                    Text(info.artist.isEmpty ? info.appName : info.artist)
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(accent).lineLimit(1)
                    DuoScrubber(info: info, accent: accent) { p.seek(to: $0) }
                        .padding(.top, 14)
                    HStack(spacing: 0) {
                        DuoButton(symbol: "shuffle", size: 15, on: info.shuffleMode.map { $0 != 1 } ?? false, accent: accent,
                                  enabled: info.shuffleMode != nil) { p.toggleShuffle() }
                        Spacer(minLength: 0)
                        DuoButton(symbol: "backward.fill", size: 17) { p.send(.previous) }
                        Spacer(minLength: 0)
                        DuoButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 26) { p.send(.toggle) }
                        Spacer(minLength: 0)
                        DuoButton(symbol: "forward.fill", size: 17) { p.send(.next) }
                        Spacer(minLength: 0)
                        DuoButton(symbol: AudioOutput.currentSymbol, size: 15) {
                            model.switchTab(.player)
                            model.setDevicesOpen(true)
                        }
                        .help("Выход звука")
                    }
                    .padding(.top, 8)
                }
            }
        } else {
            // Пустое состояние — одна строка; место обложки — пустая рамка той же формы.
            HStack(spacing: 20) {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07))
                    .frame(width: Self.art, height: Self.art)
                    .overlay(Image(systemName: "music.note").font(.system(size: 34, weight: .semibold)).foregroundStyle(Palette.textSecondary))
                Text("Ничего не играет").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// Узкий слот (3–4 виджета в ряд): обложка и название сверху, под ними полоса и кнопки.
    private func compact(_ p: NowPlaying, _ info: NowPlayingInfo) -> some View {
        let accent = ArtworkAccent.latest ?? info.colors.last ?? Palette.accent
        let art: CGFloat = width < 190 ? 44 : 60
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ArtworkView(info: info, size: art, radius: art * 0.22)
                    .frame(width: art, height: art)
                    .onTapGesture { model.switchTab(.player) }
                VStack(alignment: .leading, spacing: 1) {
                    MarqueeText(text: info.cleanTitle, font: .system(size: width < 190 ? 13 : 14, weight: .bold), running: info.playing)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(height: 18)
                    Text(info.artist.isEmpty ? info.appName : info.artist)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(accent).lineLimit(1)
                }
            }
            DuoScrubber(info: info, accent: accent) { p.seek(to: $0) }
                .padding(.top, 10)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                DuoButton(symbol: "backward.fill", size: 15) { p.send(.previous) }
                Spacer(minLength: 0)
                DuoButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 22) { p.send(.toggle) }
                Spacer(minLength: 0)
                DuoButton(symbol: "forward.fill", size: 15) { p.send(.next) }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
    }
}

/// Толстая полоса времени: белая заливка, под ней прошло и всего — цветом обложки. Тянется пальцем.
private struct DuoScrubber: View {
    let info: NowPlayingInfo
    let accent: Color
    let seek: (Double) -> Void
    @State private var drag: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let duration = info.duration ?? 0
            let pos = drag ?? info.position(at: ctx.date) ?? 0
            let k = duration > 0 ? min(max(pos / duration, 0), 1) : 0
            VStack(spacing: 6) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.17))
                        Capsule().fill(Color.white).frame(width: max(g.size.width * k, 8))
                    }
                    .frame(height: hovering || drag != nil ? 10 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard duration > 0 else { return }
                            drag = min(max(v.location.x / g.size.width, 0), 1) * duration
                        }
                        .onEnded { _ in
                            if let d = drag { seek(d) }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { drag = nil }
                        })
                    .onHover { hovering = $0 }
                    .animation(Springs.control, value: hovering)
                }
                .frame(height: 12)
                HStack {
                    Text(Scrubber.time(pos))
                    Spacer()
                    Text(duration > 0 ? Scrubber.time(duration) : "–:––")
                }
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(accent)
            }
            .opacity(duration > 0 ? 1 : 0.5)
        }
    }
}

/// Кнопка плеера: значок, подложка под курсором; включённый режим — цветом обложки.
private struct DuoButton: View {
    let symbol: String
    let size: CGFloat
    var on = false
    var accent: Color = .white
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? accent : Palette.textPrimary.opacity(enabled ? 1 : 0.35))
                .frame(width: 38, height: 34)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.12 : 0)).scaleEffect(hovering ? 1 : 0.8))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

/// День: дата сверху, встречи сегодня или пустое состояние.
private struct DuoDay: View {
    let model: IslandModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let events = (model.calendar?.events ?? []).filter { $0.end > now && Calendar.current.isDateInToday($0.start) }
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.dateText(now)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                if model.calendar?.access == .denied {
                    empty("calendar.badge.exclamationmark", String(localized: "Нет доступа к календарю"))
                } else if events.isEmpty {
                    empty("calendar", String(localized: "Сегодня встреч нет"))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(events.prefix(3)) { e in row(e) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { model.switchTab(.calendar) }
        }
    }

    /// Пустое состояние: значок и одна строка, по центру оставшегося места.
    private func empty(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(Palette.textSecondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ e: IslandEvent) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(Color(nsColor: e.color)).frame(width: 4, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(e.allDay ? String(localized: "Весь день") : "\(Self.time(e.start)) – \(Self.time(e.end))")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    static func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = AppLocale.current
        f.setLocalizedDateFormatFromTemplate("EEdMMM")
        // «вс, 29 нояб.» → «Вс, 29 нояб.»: заглавная только первая буква.
        let s = f.string(from: d)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    static func time(_ d: Date) -> String {
        WidgetTime.short(d)
    }
}

// MARK: - Шапка открытого острова: значки вкладок и быстрые кнопки

/// Как выглядит шапка открытого острова.
enum IslandHeaderStyle: String, CaseIterable, Identifiable {
    case labels, icons
    var id: String { rawValue }
    var title: String { self == .labels ? String(localized: "Вкладки с подписями") : String(localized: "Значки и быстрые кнопки") }
    static let key = "module.notch.header"
    static var current: IslandHeaderStyle { IslandHeaderStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .labels }
}

/// Слева от выреза — значки вкладок, справа — до трёх быстрых действий модулей, настройки и заряд.
struct IslandIconHeader: View {
    let model: IslandModel
    /// Невидимая копия для замера ширины: заряд читается один раз, без тиков.
    var measuring = false
    /// Больше трёх быстрых кнопок шапка не показывает: справа ещё настройки и заряд.
    static let maxActions = 3

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                icon(.home, "house.fill", String(localized: "Главная"))
                icon(.player, "music.note", String(localized: "Плеер"))
                icon(.calendar, "calendar", String(localized: "Календарь"))
                icon(.shelf, "tray.fill", String(localized: "Полка"), badge: (model.shelf?.items.count ?? 0) > 0)
                icon(.timer, "timer", String(localized: "Таймер"), badge: model.timer?.isActive ?? false)
                ForEach(IslandExtras.shared.tabs) { t in icon(.extra(t.id), t.symbol, t.title) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
            Color.clear.frame(width: model.notch.width)
            HStack(spacing: 2) {
                if MicState.shared.muted, let toggle = MicState.shared.toggle {
                    Button {
                        toggle()
                        model.tick &+= 1
                        Haptics.tap()
                    } label: {
                        Image(systemName: "mic.slash.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.danger)
                            .frame(width: 26, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(IslandPressStyle())
                    .help(String(localized: "Включить микрофон"))
                }
                ForEach(Self.actions.prefix(Self.maxActions)) { a in
                    HeaderButton(symbol: a.symbol, help: a.title) { a.run() }
                }
                HeaderButton(symbol: "gearshape", help: String(localized: "Настройки")) {
                    NotificationCenter.default.post(name: .mmpOpenSettings, object: nil)
                }
                HeaderBattery(live: !measuring)
                    .padding(.leading, 4)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 14)
        }
        .frame(height: model.notch.height)
    }

    /// Быстрые действия включённых модулей (кроме тех, что дублируют вкладки острова).
    static var actions: [QuickAction] {
        guard let reg = ModuleRegistry.shared else { return [] }
        return reg.modules.filter { reg.isEnabled($0.descriptor.id) }.flatMap(\.quickActions)
    }

    /// Вкладка-значок: выбранная — с лёгкой подложкой и основным цветом, остальные — вторичным.
    private func icon(_ which: IslandContent, _ symbol: String, _ title: String, badge: Bool = false) -> some View {
        let selected: Bool = {
            if which == .home, case .widget = model.content { return true }
            return model.content == which
        }()
        return Button { model.switchTab(which) } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 30, height: 26)
                .background(Capsule().fill(Color.white.opacity(selected ? 0.13 : 0)))
                .overlay(alignment: .topTrailing) {
                    // Точка: на полке что-то лежит или идёт таймер.
                    if badge { Circle().fill(Palette.textPrimary).frame(width: 5, height: 5).offset(x: -5, y: 4) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .help(title)
    }
}

extension Notification.Name {
    /// Открыть настройки приложения (из острова; слушает приложение).
    public static let mmpOpenSettings = Notification.Name("mmp.openSettings")
}

/// Быстрая кнопка шапки: вторичный значок, под курсором — основной с подложкой.
private struct HeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 28, height: 26)
                .background(Capsule().fill(Color.white.opacity(hovering ? 0.13 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Заряд в шапке: значок батареи размером с соседние и проценты рядом моноширинными цифрами.
/// На зарядке — значок с молнией; мало заряда — значок красный.
private struct HeaderBattery: View {
    /// false — копия для замера: без расписания, IOPS читается один раз.
    var live = true

    var body: some View {
        if live {
            TimelineView(.periodic(from: .now, by: 30)) { _ in battery }
        } else {
            battery
        }
    }

    @ViewBuilder private var battery: some View {
        if let b = Self.read() {
            let low = b.level <= 20 && !b.charging
            HStack(spacing: 4) {
                Image(systemName: Self.symbol(b.level, charging: b.charging))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(low ? Palette.danger : Palette.textSecondary)
                Text(verbatim: "\(b.level)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
                    .contentTransition(.numericText())
            }
            .frame(height: 26)
            .fixedSize()
            .help(b.charging ? String(localized: "Заряд \(b.level)%, заряжается") : String(localized: "Заряд \(b.level)%"))
        }
    }

    static func symbol(_ level: Int, charging: Bool) -> String {
        if charging { return "battery.100.bolt" }
        return level >= 88 ? "battery.100" : level >= 63 ? "battery.75" : level >= 38 ? "battery.50" : level >= 13 ? "battery.25" : "battery.0"
    }

    static func read() -> (level: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false || (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return (cur * 100 / max, charging)
        }
        return nil
    }
}
