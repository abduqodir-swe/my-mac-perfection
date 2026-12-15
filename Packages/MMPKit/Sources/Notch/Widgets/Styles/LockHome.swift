import AppKit
import Core
import SwiftUI

/// Циферблат «Экрана блокировки»: чем залиты цифры времени.
private enum LockFace: String, CaseIterable, Identifiable {
    case sky, cover, focus, white
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sky: String(localized: "Небо")
        case .cover: String(localized: "Обложка")
        case .focus: String(localized: "Фокус")
        case .white: String(localized: "Белый")
        }
    }

    /// Кружок в выборе циферблата.
    var swatch: LinearGradient {
        switch self {
        case .sky: LinearGradient(colors: [Color(hex: 0xD6E0EC), Color(hex: 0x6D84A3)], startPoint: .top, endPoint: .bottom)
        case .cover: LinearGradient(colors: [Color(hex: 0xF472B6), Color(hex: 0xA78BFA)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .focus: LinearGradient(colors: [Color(hex: 0xFED7AA), Color(hex: 0xFB923C)], startPoint: .top, endPoint: .bottom)
        case .white: LinearGradient(colors: [.white, Color(hex: 0xD4D4D8)], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Начертание цифр.
private enum LockFont: String, CaseIterable, Identifiable {
    case thin, light, rounded, mono
    var id: String { rawValue }

    var title: String {
        switch self {
        case .thin: String(localized: "Тонкий")
        case .light: String(localized: "Светлый")
        case .rounded: String(localized: "Округлый")
        case .mono: String(localized: "Моно")
        }
    }

    func font(_ size: CGFloat) -> Font {
        let f: Font = switch self {
        case .thin: .system(size: size, weight: .thin)
        case .light: .system(size: size, weight: .light)
        case .rounded: .system(size: size, weight: .light, design: .rounded)
        case .mono: .system(size: size, weight: .light, design: .monospaced)
        }
        return f.monospacedDigit()
    }
}

/// «Главная» как экран блокировки: без карточек. Строка даты, крупное время с живой заливкой,
/// ряд компликаций прямо на чёрном. Свайп двумя пальцами листает циферблаты, долгое нажатие — правка.
struct LockHome: View {
    let model: IslandModel

    @AppStorage("module.notch.lock.face") private var face: LockFace = .sky
    @AppStorage("module.notch.lock.font") private var font: LockFont = .thin
    /// Сколько первых виджетов показывать компликациями. Свой счётчик, а не просто «первые пять»:
    /// убранная компликация остаётся в общем списке (для «Карточек»), но место за ней не занимает скрытый виджет.
    @AppStorage("module.notch.lock.slots") private var slotCount: Int = LockHome.maxSlots
    /// Какой циферблат сейчас в цифрах (при смене старые цифры сначала улетают в камеру).
    @State private var shown: LockFace?
    @State private var swapGen = 0
    /// Цифры на месте (false — ещё в камере).
    @State private var dropped = false
    /// Строка даты и компликации появились, кольца прорисованы.
    @State private var appeared = false
    @State private var breathe = false
    @State private var jiggle = false
    /// Рамки компликаций и строк — для наведения (по model.pointer) и точки, откуда растёт вкладка.
    @State private var frames: [String: CGRect] = [:]
    @State private var watched: Set<String> = []
    /// Ключ под курсором — его меняет PointerKeyProbe только при смене цели.
    @State private var hoverKey: String?
    /// Перетаскивание в правке: что тянут, сдвиг и уже отработанная часть (после обмена местами).
    @State private var dragID: String?
    @State private var dragX: CGFloat = 0
    @State private var dragBase: CGFloat = 0

    private static let timeSize: CGFloat = 78
    private static let timeW: CGFloat = 300
    private static let timeH: CGFloat = 80
    private static let gap: CGFloat = 16
    private static let maxSlots = 5

    static func size(_ m: IslandModel) -> CGSize {
        let body: CGFloat = m.homeEditing ? 210 : 198
        return CGSize(width: min(640, max(540, m.notch.width + 340)), height: m.notch.height + min(body, 250 - m.notch.height))
    }

    private var current: LockFace { shown ?? face }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Компликации: первые slotCount выбранных виджетов (не больше пяти).
    private var slots: [String] { Array(model.homeIDs.prefix(max(0, min(slotCount, Self.maxSlots)))) }

    var body: some View {
        let _ = model.tick
        let editing = model.homeEditing
        let ids = slots
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = ctx.date
            let hover = editing ? nil : hoverKey
            VStack(spacing: 0) {
                dateLine(now, hover: hover, editing: editing)
                timeBlock(now, editing: editing)
                    .padding(.top, 2)
                complications(ids, now: now, hover: hover, editing: editing)
                    .padding(.top, editing ? 6 : 8)
                if editing {
                    addStrip(ids).padding(.top, 12)
                        .transition(.opacity.combined(with: .offset(y: 10)))
                } else {
                    footer(caption(hover, now: now)).padding(.top, 8)
                        .transition(.opacity)
                }
            }
        }
        // Курсор читается в отдельном невидимом виде, а не в секундном таймлайне всего экрана.
        .background { PointerKeyProbe(model: model, frames: frames, grow: 3, key: $hoverKey) }
        .padding(.horizontal, IslandModel.homePad)
        .padding(.top, model.notch.height + 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            if editing { editBand.transition(.opacity.combined(with: .scale(scale: 0.9))) }
        }
        .contentShape(Rectangle())
        .coordinateSpace(.named("lock"))
        // Долгое нажатие в любом месте — правка прямо в острове.
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in startEditing() })
        .contextMenu {
            Button("Изменить экран") { startEditing() }
        }
        .onAppear(perform: appear)
        .onDisappear(perform: disappear)
        .onChange(of: ids) { _, new in syncWatch(new) }
        .onChange(of: model.homeEditing) { _, on in
            jiggle = false
            if on { withAnimation(.easeInOut(duration: 0.14).repeatForever(autoreverses: true)) { jiggle = true } }
        }
        .animation(Springs.island, value: editing)
    }

    // MARK: Строка даты

    private func dateLine(_ now: Date, hover: String?, editing: Bool) -> some View {
        HStack(spacing: 10) {
            Text(dateTitle(now))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textPrimary.opacity(0.88))
                .contentTransition(.opacity)
                .lineLimit(1)
            inline(hover: hover, editing: editing)
        }
        .padding(.horizontal, 6)
        .frame(height: 18)
        .overlay { if editing { dashed(RoundedRectangle(cornerRadius: 8, style: .continuous)).padding(-3) } }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 8)
        .blur(radius: appeared ? 0 : 5)
        .animation(HomeAnim.spring(0.5, 0.8, delay: 0.08), value: appeared)
        .animation(Springs.island, value: model.player?.info?.playing)
    }

    private func dateTitle(_ now: Date) -> String {
        if current == .focus, let t = model.timer, t.isActive {
            return t.mode == .pomodoro ? String(localized: "Помодоро · \(t.phase.title)") : String(localized: "Фокус")
        }
        let s = now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppLocale.current))
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// Встроенная компликация: музыка, если играет; иначе погода.
    @ViewBuilder private func inline(hover: String?, editing: Bool) -> some View {
        if let info = model.player?.info, info.playing || current == .cover {
            let tint = info.palette.first.map { Color(nsColor: $0) } ?? BuiltinWidget.player.tint
            let on = hover == "inline.music"
            HStack(spacing: 6) {
                LockEQ(playing: info.playing, tint: tint)
                Text(info.artist.isEmpty ? info.title : "\(info.artist) — \(info.title)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: 220, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                if on {
                    // Наведение: справа выезжают пауза и следующий трек.
                    HStack(spacing: 8) {
                        miniButton(info.playing ? "pause.fill" : "play.fill") { model.player?.send(.toggle) }
                        miniButton("forward.fill") { model.player?.send(.next) }
                    }
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -8)), removal: .opacity))
                }
            }
            .contentShape(Rectangle())
            .measure("inline.music", into: $frames)
            .onTapGesture {
                guard !model.homeEditing else { return }
                model.player?.send(.toggle)
                Haptics.tap()
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: on)
            .transition(.opacity.combined(with: .offset(x: 8)))
        } else if let d = model.hub?.weather.data {
            HStack(spacing: 4) {
                Image(systemName: Sky(code: d.code).symbol(day: d.isDay)).symbolRenderingMode(.multicolor)
                    .font(.system(size: 12))
                Text(WeatherUnits.deg(d.temp)).monospacedDigit()
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hover == "inline.weather" ? Palette.textPrimary : Palette.textSecondary)
            .contentShape(Rectangle())
            .measure("inline.weather", into: $frames)
            .onTapGesture { open("weather") }
            .transition(.opacity.combined(with: .offset(x: 8)))
        }
    }

    private func miniButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.tap() } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
    }

    // MARK: Время

    private func timeBlock(_ now: Date, editing: Bool) -> some View {
        let chars = Array(timeString(now))
        let sec = Calendar.current.component(.second, from: now)
        let colonDim = !showsTimer && sec.isMultiple(of: 2)
        let fillW = Self.timeW + 80, fillH = Self.timeH + 110
        return Color.clear
            .frame(width: Self.timeW, height: Self.timeH)
            .overlay {
                // Заливка шире и выше цифр: падая из камеры, цифры уже несут в себе небо.
                fill(now)
                    .frame(width: fillW, height: fillH)
                    .mask {
                        digits(chars, colonDim: colonDim)
                            .frame(width: fillW, height: fillH)
                    }
                    .allowsHitTesting(false)
            }
            .background {
                // Свечение цвета циферблата медленно дышит за временем.
                RadialGradient(colors: [faceTint.opacity(0.24), .clear], center: .center, startRadius: 0, endRadius: 170)
                    .frame(width: Self.timeW + 160, height: Self.timeH + 50)
                    .scaleEffect(x: 1, y: 0.7)
                    .opacity(breathe ? 1 : 0.45)
                    .opacity(dropped ? 1 : 0)
                    .animation(.easeOut(duration: 0.5), value: dropped)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .measure("time", into: $frames)
            .onTapGesture { tapTime() }
            .scaleEffect(editing ? 0.8 : 1)
            .frame(height: editing ? 66 : Self.timeH)
            .overlay {
                if editing {
                    dashed(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .frame(width: Self.timeW * 0.8 - 40, height: 66)
                        .transition(.opacity)
                }
            }
    }

    /// Часы или, на «Фокусе» с таймером, остаток таймера.
    private var showsTimer: Bool { current == .focus && (model.timer?.isActive ?? false) }

    private func timeString(_ now: Date) -> String {
        if current == .focus, let t = model.timer {
            if t.isActive { return IslandTimer.format(t.state == .finished ? 0 : t.remaining(at: now)) }
            if face == .focus, shown == nil { return IslandTimer.format(t.duration) }
        }
        // 12 или 24 часа — как в системе; AM/PM крупными цифрами не пишем.
        return WidgetTime.digits(now)
    }

    private func digits(_ chars: [Character], colonDim: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(chars.enumerated()), id: \.offset) { i, c in
                Text(String(c))
                    .font(font.font(Self.timeSize))
                    .contentTransition(.numericText(countsDown: showsTimer))
                    .animation(.spring(response: 0.5, dampingFraction: 0.82), value: c)
                    .opacity(c == ":" && colonDim ? 0.45 : 1)
                    .animation(.easeInOut(duration: 0.9), value: colonDim)
                    .modifier(LockDrop(on: dropped, index: i, reduce: reduceMotion))
            }
        }
        .foregroundStyle(Color.white)
        .fixedSize()
    }

    /// Живая заливка цифр по циферблату.
    @ViewBuilder private func fill(_ now: Date) -> some View {
        switch current {
        case .sky:
            let d = model.hub?.weather.data
            let hour = Calendar.current.component(.hour, from: now)
            let sky: Sky = d.map { Sky(code: $0.code) } ?? .clear
            let day: Bool = d?.isDay ?? (7..<19).contains(hour)
            let lift = LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.2)], startPoint: .top, endPoint: .bottom)
            // Тёмное небо в тонких цифрах не видно — осветляем, звёзды и облака остаются.
            SkyView(sky: sky, day: day)
                .overlay(lift.blendMode(BlendMode.screen))
        case .cover:
            let colors = coverColors
            ZStack {
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                GlowBackground(colors: colors, playing: model.player?.info?.playing ?? true)
            }
            .overlay(Color(white: 1, opacity: 0.22).blendMode(BlendMode.screen))
        case .focus:
            LinearGradient(colors: [Color(hex: 0xFED7AA), Color(hex: 0xFB923C), Color(hex: 0xEA7A2C)], startPoint: .top, endPoint: .bottom)
                .opacity(showsTimer || shown != nil ? 1 : 0.55)
        case .white:
            Palette.textPrimary
        }
    }

    private var coverColors: [Color] {
        let p = model.player?.info?.palette ?? []
        if p.isEmpty { return [Color(hex: 0xF472B6), Color(hex: 0xA78BFA), Color(hex: 0xFDBA74)] }
        let c = p.prefix(3).map { Color(nsColor: $0) }
        return c.count == 1 ? [c[0], Color(hex: 0xA78BFA)] : c
    }

    private var faceTint: Color {
        switch current {
        case .sky: Color(hex: 0x60A5FA)
        case .cover: coverColors.first ?? BuiltinWidget.player.tint
        case .focus: Color(hex: 0xFB923C)
        case .white: Color.white.opacity(0.5)
        }
    }

    /// Щелчок по времени на «Фокусе» — старт или пауза таймера.
    private func tapTime() {
        guard !model.homeEditing, current == .focus, let t = model.timer else { return }
        if t.isActive { t.toggle() } else { t.start() }
        Haptics.tap()
    }

    // MARK: Компликации

    private func complications(_ ids: [String], now: Date, hover: String?, editing: Bool) -> some View {
        HStack(spacing: Self.gap) {
            ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                complication(id, index: i, ids: ids, now: now, hovered: hover == id, editing: editing)
            }
            if editing, ids.count < Self.maxSlots { addSlot.transition(.scale(scale: 0.4).combined(with: .opacity)) }
            if ids.isEmpty, !editing { emptyHint }
        }
        .frame(height: 50)
        .animation(Springs.island, value: ids)
    }

    private func width(_ id: String) -> CGFloat { id == BuiltinWidget.calendar.rawValue ? 178 : 50 }

    private func complication(_ id: String, index: Int, ids: [String], now: Date, hovered: Bool, editing: Bool) -> some View {
        let rect = id == BuiltinWidget.calendar.rawValue
        let shape = rect ? AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous)) : AnyShape(Circle())
        let face = complicationFace(id, index: index, now: now, rect: rect)
            .frame(width: width(id), height: 50)
            .background(shape.fill(Color.white.opacity(hovered ? 0.08 : 0)))
            .contentShape(shape)
        let decorated = editDecor(face, id: id, shape: shape, editing: editing)
            .measure(id, into: $frames)
        return motion(decorated, id: id, index: index, ids: ids, hovered: hovered, editing: editing, rect: rect)
    }

    @ViewBuilder private func complicationFace(_ id: String, index: Int, now: Date, rect: Bool) -> some View {
        if rect {
            LockMeeting(model: model, now: now)
        } else {
            LockGauge(model: model, id: id, glance: model.glance(id, now: now), drawn: appeared, delay: 0.45 + Double(index) * 0.06)
        }
    }

    /// Правка: пунктир вокруг места и «−».
    private func editDecor(_ v: some View, id: String, shape: AnyShape, editing: Bool) -> some View {
        v
            .overlay {
                if editing {
                    shape.stroke(Color.white.opacity(0.32), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .padding(-3)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if editing {
                    Button { remove(id) } label: {
                        Image(systemName: "minus").font(.system(size: 9, weight: .black)).foregroundStyle(Palette.textPrimary)
                            .frame(width: 18, height: 18).background(Circle().fill(Color(hex: 0x3A3A3C)))
                    }
                    .buttonStyle(IslandPressStyle())
                    .offset(x: -7, y: -7)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
    }

    /// Наведение, появление, покачивание и перетаскивание компликации.
    private func motion(_ v: some View, id: String, index: Int, ids: [String], hovered: Bool, editing: Bool, rect: Bool) -> some View {
        let dragging = dragID == id
        let sway: Double = editing && !dragging ? (jiggle ? 1.6 : -1.6) * (index.isMultiple(of: 2) ? 1 : -1) * (rect ? 0.4 : 1) : 0
        let lifted = v
            // Наведение: чуть приподнимается.
            .offset(y: hovered ? -2 : 0)
            .scaleEffect(hovered ? 1.07 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.62), value: hovered)
        let entered = lifted
            // Появление: выплывают снизу по очереди.
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.85)
            .offset(y: appeared ? 0 : 12)
            .blur(radius: appeared ? 0 : 5)
            .animation(HomeAnim.spring(0.6, 0.66, delay: 0.38 + Double(index) * 0.06), value: appeared)
        return entered
            .rotationEffect(.degrees(sway))
            .offset(x: dragging ? dragX : 0)
            .scaleEffect(dragging ? 1.1 : 1)
            .shadow(color: .black.opacity(dragging ? 0.7 : 0), radius: 10, y: 5)
            .zIndex(dragging ? 1 : 0)
            .gesture(DragGesture(minimumDistance: 4).onChanged { g in drag(id, g.translation.width, ids: ids) }.onEnded { _ in endDrag() },
                     including: editing ? .all : .subviews)
            .onTapGesture { open(id) }
            .transition(.scale(scale: 0.3).combined(with: .opacity))
    }

    /// Пустое место в правке: «+» с меню виджетов.
    private var addSlot: some View {
        let rest = addable
        return Menu {
            ForEach(rest) { e in
                Button { add(e.id) } label: { Label(e.title, systemImage: e.symbol) }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                .frame(width: 50, height: 50)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(dashed(Circle()).padding(-3))
        }
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(rest.isEmpty)
        .rotationEffect(.degrees(jiggle ? -1.6 : 1.6))
    }

    private var emptyHint: some View {
        Button { startEditing() } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.dashed").font(.system(size: 15, weight: .medium))
                Text("Добавь компликации").font(Typo.body)
            }
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 16).frame(height: 40)
            .overlay(dashed(Capsule()))
        }
        .buttonStyle(.plain)
    }

    // MARK: Низ: точки циферблатов или подробность

    private func footer(_ caption: String?) -> some View {
        ZStack {
            HStack(spacing: 2) {
                ForEach(LockFace.allCases) { f in
                    let on = f == face
                    Capsule().fill(Color.white.opacity(on ? 0.92 : 0.25))
                        .frame(width: on ? 16 : 6, height: 6)
                        .padding(4)
                        .contentShape(Rectangle())
                        .onTapGesture { setFace(f) }
                        .help(f.title)
                }
            }
            .animation(Springs.control, value: face)
            .opacity(caption == nil ? 1 : 0)
            if let caption {
                Text(caption)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 30)
                    .id(caption)
                    .transition(.opacity.combined(with: .offset(y: 3)))
            }
            HStack {
                Spacer()
                Button { startEditing() } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.textSecondary.opacity(0.7))
                        .frame(width: 22, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(IslandPressStyle())
                .help("Изменить экран")
            }
        }
        .frame(height: 16)
        .opacity(appeared ? 1 : 0)
        .animation(HomeAnim.ease(0.4, delay: 0.6), value: appeared)
        .animation(.easeOut(duration: 0.18), value: caption)
    }

    private func caption(_ hover: String?, now: Date) -> String? {
        guard let hover else { return nil }
        switch hover {
        case "inline.music":
            guard let i = model.player?.info else { return nil }
            return i.playing ? String(localized: "Сейчас играет · щелчок: пауза") : String(localized: "На паузе · щелчок: продолжить")
        case "inline.weather":
            return model.glance(BuiltinWidget.weather.rawValue, now: now)?.glance.detail
        case "time":
            guard current == .focus, let t = model.timer else { return nil }
            if !t.isActive { return String(localized: "Щелчок: запустить таймер на \(IslandTimer.format(t.duration))") }
            if case .running = t.state { return String(localized: "Щелчок: пауза") }
            return String(localized: "Щелчок: продолжить")
        default:
            guard let g = model.glance(hover, now: now) else { return nil }
            var parts = [g.glance.value]
            if let d = g.glance.detail, !d.isEmpty { parts.append(d) } else { parts.insert(g.title, at: 0) }
            if hover == BuiltinWidget.calendar.rawValue, joinable(now) != nil { parts.append(String(localized: "щелчок: подключиться")) }
            return parts.joined(separator: " · ")
        }
    }

    // MARK: Правка

    /// Полоса над вырезом в правке: слева циферблаты и шрифт, справа «Готово».
    private var editBand: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(LockFace.allCases) { f in
                    Button { setFace(f) } label: {
                        Circle().fill(f.swatch)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(Color.black, lineWidth: 2).padding(-2))
                            .overlay(Circle().strokeBorder(Color.white.opacity(f == face ? 0.95 : 0.25), lineWidth: 1.5).padding(-4))
                            .frame(width: 22, height: 22).contentShape(Circle())
                    }
                    .buttonStyle(IslandPressStyle())
                    .help(f.title)
                }
                Menu {
                    ForEach(LockFont.allCases) { f in
                        Button { withAnimation(Springs.island) { font = f } } label: {
                            if f == font { Label(f.title, systemImage: "checkmark") } else { Text(f.title) }
                        }
                    }
                } label: {
                    Text("Aa").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                        .frame(width: 26, height: 22).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Шрифт цифр")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 14)
            Color.clear.frame(width: model.notch.width)
            Button { withAnimation(Springs.island) { model.homeEditing = false } } label: {
                Text("Готово").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 13).frame(height: 22)
                    .background(Capsule().fill(Palette.textPrimary))
            }
            .buttonStyle(IslandPressStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
        }
        .frame(height: model.notch.height)
    }

    /// Виджеты, которых нет среди компликаций. Считаем по видимым местам, а не по всему списку:
    /// виджеты из «Карточек» за пределами мест тоже можно поднять в ряд.
    private var addable: [WidgetEntry] {
        let shownIDs = Set(slots)
        return WidgetEntry.all.filter { !shownIDs.contains($0.id) }
    }

    /// Полоса «Добавить»: цветные значки, щелчок ставит в первое свободное место.
    private func addStrip(_ ids: [String]) -> some View {
        let rest = addable
        let full = ids.count >= Self.maxSlots
        let shownRest = Array(rest.prefix(10))
        return HStack(spacing: 7) {
            Text(rest.isEmpty ? String(localized: "Все виджеты уже здесь") : (full ? String(localized: "Все 5 мест заняты") : String(localized: "Добавить")))
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.textSecondary)
                .contentTransition(.opacity)
            ForEach(Array(shownRest.enumerated()), id: \.element.id) { i, e in
                Button { add(e.id) } label: {
                    Image(systemName: e.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(e.tint)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(IslandPressStyle())
                .help(e.title)
                .disabled(full)
                .opacity(full ? 0.35 : 1)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
                .modifier(LockPop(index: i))
            }
            if rest.count > shownRest.count {
                Menu {
                    ForEach(rest.dropFirst(shownRest.count)) { e in
                        Button { add(e.id) } label: { Label(e.title, systemImage: e.symbol) }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.textSecondary)
                        .frame(width: 28, height: 28).background(Circle().fill(Color.white.opacity(0.08)))
                }
                .menuStyle(.button).buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(full)
            }
        }
        .frame(height: 28)
        .animation(Springs.island, value: rest.map(\.id))
    }

    private func startEditing() {
        guard !model.homeEditing else { return }
        Haptics.tap()
        withAnimation(Springs.island) { model.homeEditing = true }
    }

    private func add(_ id: String) {
        let visible = slots
        guard visible.count < Self.maxSlots else { return }
        Haptics.tap()
        withAnimation(Springs.island) {
            // Встаём сразу за последней видимой компликацией, а не в хвост списка
            // (скрытый виджет из «Карточек» так поднимается в ряд).
            var list = IslandPrefs.widgets
            list.removeAll { $0 == id }
            let at = visible.last.flatMap { list.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            list.insert(id, at: min(at, list.count))
            IslandPrefs.widgets = list
            slotCount = visible.count + 1
            model.widgetsChanged()
        }
    }

    private func remove(_ id: String) {
        let rest = slots.filter { $0 != id }
        Haptics.tap()
        withAnimation(Springs.island) {
            // Не удаляем из общего списка, а уводим сразу за видимые места и сужаем ряд:
            // «Карточки» сохраняют виджет, а следующий скрытый не прыгает на освободившееся место.
            var list = IslandPrefs.widgets
            list.removeAll { $0 == id }
            let at = rest.last.flatMap { list.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            list.insert(id, at: min(at, list.count))
            IslandPrefs.widgets = list
            slotCount = rest.count
            model.widgetsChanged()
        }
    }

    /// Компликацию тянут: прошла половину соседа — меняются местами.
    private func drag(_ id: String, _ dx: CGFloat, ids: [String]) {
        if dragID != id { dragID = id; dragBase = 0 }
        dragX = dx - dragBase
        guard let pi = ids.firstIndex(of: id) else { return }
        var list = IslandPrefs.widgets
        guard let i = list.firstIndex(of: id) else { return }
        if dragX > 0, pi + 1 < ids.count {
            let next = ids[pi + 1]
            let step = width(next) + Self.gap
            if dragX > step / 2, let j = list.firstIndex(of: next) {
                list.swapAt(i, j)
                withAnimation(Springs.control) { IslandPrefs.widgets = list; model.widgetsChanged() }
                dragBase += step
                dragX -= step
                Haptics.tap()
            }
        } else if dragX < 0, pi > 0 {
            let prev = ids[pi - 1]
            let step = width(prev) + Self.gap
            if -dragX > step / 2, let j = list.firstIndex(of: prev) {
                list.swapAt(i, j)
                withAnimation(Springs.control) { IslandPrefs.widgets = list; model.widgetsChanged() }
                dragBase -= step
                dragX += step
                Haptics.tap()
            }
        }
    }

    private func endDrag() {
        withAnimation(Springs.island) { dragID = nil; dragX = 0; dragBase = 0 }
    }

    // MARK: Действия

    /// Встреча, к которой можно подключиться прямо сейчас (идёт или скоро начнётся).
    private func joinable(_ now: Date) -> URL? {
        guard let e = (model.calendar?.events ?? []).first(where: { !$0.allDay && $0.end > now }), let url = e.joinURL else { return nil }
        return e.isNow(now) || e.start.timeIntervalSince(now) < 15 * 60 ? url : nil
    }

    /// Щелчок по компликации: вкладка вырастает из неё; встреча со ссылкой — подключиться.
    private func open(_ id: String) {
        guard !model.homeEditing else { return }
        if id == BuiltinWidget.calendar.rawValue, let url = joinable(Date()) {
            NSWorkspace.shared.open(url)
            Haptics.tap()
            return
        }
        let f = frames[id] ?? frames["inline.\(id)"]
        let w = model.bodySize.width, h = model.bodySize.height
        let anchor = f.map { UnitPoint(x: $0.midX / max(w, 1), y: $0.midY / max(h, 1)) } ?? .center
        model.openWidget(id, anchor: anchor, compact: true)
    }

    /// Сменить циферблат: старые цифры уходят вверх в камеру, новые падают оттуда же.
    private func setFace(_ f: LockFace) {
        guard f != face else { return }
        Haptics.tap()
        let old = current
        face = f
        swapGen &+= 1
        let gen = swapGen
        if reduceMotion { shown = nil; return }
        shown = old
        dropped = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(230))
            guard gen == swapGen else { return }
            shown = nil
            dropped = true
        }
    }

    private func appear() {
        dropped = false
        appeared = false
        shown = nil
        model.homeVerticalScroll = false
        model.homePager = { step in
            let all = LockFace.allCases
            guard let i = all.firstIndex(of: face) else { return false }
            let n = i + step
            guard all.indices.contains(n) else { return false }
            setFace(all[n])
            return true
        }
        syncWatch(slots)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            dropped = true
            appeared = true
            // При «Уменьшить движение» свечение не дышит — лишний бесконечный кадр.
            if reduceMotion {
                breathe = true
            } else {
                withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { breathe = true }
            }
        }
        if model.homeEditing {
            withAnimation(.easeInOut(duration: 0.14).repeatForever(autoreverses: true)) { jiggle = true }
        }
    }

    private func disappear() {
        model.homePager = nil
        for id in watched { model.watchWidget(id, false) }
        watched = []
    }

    /// Модульные виджеты в компликациях — включить замеры, убранные — выключить.
    private func syncWatch(_ ids: [String]) {
        let now = Set(ids)
        for id in now.subtracting(watched) { model.watchWidget(id, true) }
        for id in watched.subtracting(now) { model.watchWidget(id, false) }
        watched = now
    }

    private func dashed(_ shape: some InsettableShape) -> some View {
        shape.strokeBorder(Color.white.opacity(0.32), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            .allowsHitTesting(false)
    }
}

// MARK: Детали

/// Цифра падает из камеры: сверху, мелкая и размытая, с пружинным перелётом; уходит обратно вверх.
private struct LockDrop: ViewModifier {
    let on: Bool
    let index: Int
    let reduce: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: on || reduce ? 0 : -46)
            .scaleEffect(on || reduce ? 1 : 0.6, anchor: .top)
            .blur(radius: on ? 0 : (reduce ? 0 : 10))
            .opacity(on ? 1 : 0)
            .animation(animation, value: on)
    }

    private var animation: Animation {
        if reduce { return .easeOut(duration: 0.2) }
        return on
            ? HomeAnim.spring(0.55, 0.56, delay: 0.12 + Double(index) * 0.06)
            : .easeIn(duration: 0.2).delay(Double(index) * 0.02)
    }
}

/// Значок полосы «Добавить» выпрыгивает по очереди.
private struct LockPop: ViewModifier {
    let index: Int
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(on ? 1 : 0.4)
            .opacity(on ? 1 : 0)
            .onAppear {
                withAnimation(HomeAnim.spring(0.42, 0.6, delay: 0.05 + Double(index) * 0.03)) { on = true }
            }
    }
}

/// Круглая компликация: кольцо доли (погода — дуга 270° от минимума до максимума дня), значок и короткое значение.
private struct LockGauge: View {
    let model: IslandModel
    let id: String
    let glance: WidgetGlance?
    /// Кольцо прорисовано (при появлении рисуется от нуля).
    let drawn: Bool
    let delay: Double

    var body: some View {
        let tint: Color = id == "system.mic" && MicState.shared.muted ? Palette.danger : (glance?.tint ?? Palette.textPrimary)
        let value = short
        ZStack {
            if id == BuiltinWidget.weather.rawValue, let f = weatherFraction {
                weatherArc(f)
            } else if let p = glance?.glance.progress {
                Circle().stroke(tint.opacity(0.2), lineWidth: 4)
                Circle().trim(from: 0, to: drawn ? max(0.001, min(p, 1)) : 0)
                    .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: tint.opacity(0.5), radius: 4)
                    .animation(.spring(response: 1.1, dampingFraction: 0.85).delay(delay), value: drawn)
            } else {
                Circle().fill(Color.white.opacity(0.09))
            }
            VStack(spacing: 0) {
                Image(systemName: symbol)
                    .symbolRenderingMode(id == BuiltinWidget.weather.rawValue ? .multicolor : .monochrome)
                    .font(.system(size: value == nil ? 17 : 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                if let value {
                    Text(value)
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .contentTransition(.numericText())
                        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: value)
                }
            }
            .frame(width: 36)
        }
        .padding(4)
    }

    private var symbol: String {
        if id == BuiltinWidget.weather.rawValue, let d = model.hub?.weather.data { return Sky(code: d.code).symbol(day: d.isDay) }
        if id == BuiltinWidget.timer.rawValue, let t = model.timer, t.isActive {
            if case .running = t.state { return "hourglass" }
            return "pause.fill"
        }
        if id == "system.mic" {
            return MicState.shared.muted ? "mic.slash.fill" : "mic.fill"
        }
        return glance?.symbol ?? "questionmark"
    }

    /// Короткое значение внутри кольца: целиком, если влезает, иначе последнее слово с цифрами.
    private var short: String? {
        guard let g = glance?.glance else { return nil }
        switch id {
        case BuiltinWidget.player.rawValue, BuiltinWidget.note.rawValue, BuiltinWidget.agents.rawValue: return nil
        case BuiltinWidget.timer.rawValue: return model.timer?.isActive == true ? g.value : nil
        case BuiltinWidget.shelf.rawValue: return (model.shelfCount > 0) ? "\(model.shelfCount)" : nil
        default: break
        }
        // При 12-часовом формате «6:05 PM» не влезает — в кольце только цифры.
        let v = WidgetTime.dropAMPM(g.value.trimmingCharacters(in: .whitespaces))
        if v.count <= 5 { return v == "—" ? nil : v }
        if let last = v.split(separator: " ").last, last.count <= 5, last.contains(where: \.isNumber) { return String(last) }
        return nil
    }

    /// Где сейчас температура между минимумом и максимумом дня.
    private var weatherFraction: Double? {
        guard let d = model.hub?.weather.data, let day = d.days.first else { return nil }
        let lo = min(day.min, d.temp), hi = max(day.max, d.temp)
        return hi - lo < 0.5 ? 0.5 : (d.temp - lo) / (hi - lo)
    }

    private func weatherArc(_ f: Double) -> some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            let r = (s - 4) / 2
            let a = Angle.degrees(270 * f).radians
            ZStack {
                Circle().trim(from: 0, to: drawn ? 0.75 : 0)
                    .stroke(AngularGradient(colors: [Color(hex: 0x60A5FA), Color(hex: 0xFBBF24)], center: .center,
                                            startAngle: .degrees(0), endAngle: .degrees(270)),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .padding(2)
                Circle().fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black, lineWidth: 2))
                    .frame(width: 9, height: 9)
                    .position(x: s / 2 + r * cos(a), y: s / 2 + r * sin(a))
                    .opacity(drawn ? 1 : 0)
                    .scaleEffect(drawn ? 1 : 0.2)
            }
            .frame(width: s, height: s)
            .rotationEffect(.degrees(135))
            .animation(.spring(response: 1.1, dampingFraction: 0.85).delay(delay), value: drawn)
        }
    }
}

/// Прямоугольная компликация: ближайшая встреча с цветной чертой календаря.
private struct LockMeeting: View {
    let model: IslandModel
    let now: Date

    var body: some View {
        let denied = model.calendar?.access == .denied
        let e = (model.calendar?.events ?? []).first { !$0.allDay && $0.end > now }
        HStack(spacing: 9) {
            Capsule().fill(e.map { Color(nsColor: $0.color) } ?? BuiltinWidget.calendar.tint)
                .frame(width: 3, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(denied ? String(localized: "Нет доступа") : (e?.title ?? String(localized: "Сегодня встреч нет")))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(e.map { CalendarWidget.until($0, now: now) + " · " + $0.start.formatted(date: .omitted, time: .shortened) }
                     ?? now.formatted(.dateTime.weekday(.wide).day().locale(AppLocale.current)))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
                    .contentTransition(.numericText())
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if e?.joinURL != nil {
                Image(systemName: "video.fill").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(BuiltinWidget.calendar.tint)
            }
        }
        .padding(.horizontal, 8)
    }
}

/// Эквалайзер в строке даты: три столбика пульсируют, пока играет.
private struct LockEQ: View {
    let playing: Bool
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(tint)
                        .frame(width: 2.5, height: playing ? 4 + 7 * abs(sin(t * (4.2 + Double(i) * 1.7) + Double(i) * 1.3)) : 3)
                }
            }
            .frame(height: 11, alignment: .bottom)
        }
    }
}

private extension View {
    /// Запомнить рамку вида в пространстве «Главной».
    func measure(_ key: String, into frames: Binding<[String: CGRect]>) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("lock")) } action: { frames.wrappedValue[key] = $0 }
            // Вид убран — рамку забываем, чтобы наведение не ловило пустое место.
            .onDisappear { frames.wrappedValue[key] = nil }
    }
}
