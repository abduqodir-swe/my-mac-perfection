import AppKit
import Core
import SwiftUI

/// Данные виджетов, которым нужна сеть: погода (и солнце с луной по ней же), курсы валют.
/// Одни на все экраны; качают, только пока виджет выбран.
@Observable final class WidgetHub {
    nonisolated deinit {}
    let weather = WeatherService()
    let rates = RatesService()
    @ObservationIgnored private var timer: Timer?

    func start() {
        refresh()
        let t = Timer(timeInterval: 15 * 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Обновить то, что выбрано и устарело.
    func refresh(force: Bool = false) {
        let ids = Set(IslandPrefs.widgets)
        if ids.contains("weather") || ids.contains("sun") { weather.refreshIfStale(force: force) }
        if ids.contains("rates") { rates.refreshIfStale(force: force) }
    }
}

/// Виджет острова по имени.
struct BuiltinWidgetView: View {
    let model: IslandModel
    let widget: BuiltinWidget
    let size: CGSize

    var body: some View {
        switch widget {
        case .player: PlayerWidget(model: model, size: size)
        case .calendar: CalendarWidget(model: model, size: size)
        case .timer: TimerWidget(model: model, size: size)
        case .shelf: ShelfWidget(model: model, size: size)
        case .agents: AgentsWidget(model: model, size: size)
        case .note: NoteWidget(model: model, size: size)
        case .weather:
            if let hub = model.hub { WeatherWidget(service: hub.weather, size: size) }
        case .sun:
            if let hub = model.hub { SunMoonWidget(service: hub.weather, size: size) }
        case .clocks: ClocksWidget(size: size)
        case .rates:
            if let hub = model.hub { RatesWidget(service: hub.rates, size: size) }
        }
    }
}

extension EnvironmentValues {
    /// Виджет стоит прямо на чёрном острове, без карточки: свои фоны (небо, бумага, пятна обложки) не рисует.
    @Entry var widgetBare: Bool = false
}

extension CGSize {
    /// Широкая карточка (два квадрата). «Три в ряд» и уже — узкий вид.
    var isWide: Bool { width > 200 }
}

/// Заголовок узкой карточки: значок и подпись.
struct WidgetLabel: View {
    let symbol: String
    let title: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textSecondary).lineLimit(1)
        }
    }
}

// MARK: Музыка

/// Музыка: обложка на живом фоне из её цветов — пятна медленно плывут по кругу.
struct PlayerWidget: View {
    let model: IslandModel
    let size: CGSize

    @Environment(\.widgetBare) private var bare

    var body: some View {
        let _ = model.tick
        let info = model.player?.info
        ZStack {
            if !bare, let info, !info.palette.isEmpty { GlowBackground(colors: info.palette.prefix(3).map { Color(nsColor: $0) }, playing: info.playing) }
            if let info { content(info) } else { empty }
        }
    }

    private func content(_ info: NowPlayingInfo) -> some View {
        let wide = size.isWide
        let art = wide ? 64.0 : 44.0
        return Group {
            if wide {
                HStack(spacing: 12) {
                    artwork(info, art)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(info.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        Text(info.artist).font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        Spacer(minLength: 4)
                        HStack(spacing: 14) {
                            control("backward.fill", 12) { model.player?.send(.previous) }
                            control(info.playing ? "pause.fill" : "play.fill", 17) { model.player?.send(.toggle) }
                            control("forward.fill", 12) { model.player?.send(.next) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        artwork(info, art)
                        Spacer()
                        control(info.playing ? "pause.fill" : "play.fill", 15) { model.player?.send(.toggle) }
                    }
                    Spacer(minLength: 4)
                    Text(info.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                    Text(info.artist).font(.system(size: 10)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                .padding(12)
            }
        }
    }

    private func artwork(_ info: NowPlayingInfo, _ d: CGFloat) -> some View {
        Group {
            if let a = info.artwork {
                Image(nsImage: a).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack { Color.white.opacity(0.1); Image(systemName: "music.note").foregroundStyle(Palette.textSecondary) }
            }
        }
        .frame(width: d, height: d)
        .clipShape(RoundedRectangle(cornerRadius: d * 0.2, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
        .scaleEffect(info.playing ? 1 : 0.92)
        .animation(.spring(response: 0.4, dampingFraction: 0.6), value: info.playing)
    }

    private func control(_ symbol: String, _ pt: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: { action(); Haptics.tap() }) {
            Image(systemName: symbol).font(.system(size: pt, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: pt + 12, height: pt + 12).contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "music.note").font(.system(size: 20, weight: .semibold)).foregroundStyle(BuiltinWidget.player.tint)
            Text("Ничего не играет").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// Живой фон из цветов: размытые пятна медленно кружат; на паузе — замирают и тускнеют.
struct GlowBackground: View {
    let colors: [Color]
    var playing = true

    var body: some View {
        // Пятна сильно размыты — 12 кадров глазу хватает.
        TimelineView(.animation(minimumInterval: 1 / 12, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let s = geo.size
                ZStack {
                    ForEach(Array(colors.enumerated()), id: \.offset) { i, c in
                        let a = t * (0.35 + Double(i) * 0.12) + Double(i) * 2.1
                        Circle().fill(c)
                            .frame(width: s.width * 0.9, height: s.width * 0.9)
                            .position(x: s.width / 2 + cos(a) * s.width * 0.28, y: s.height / 2 + sin(a * 1.3) * s.height * 0.3)
                    }
                }
                .blur(radius: 26)
                .opacity(playing ? 0.6 : 0.35)
            }
        }
        .overlay(Color.black.opacity(0.25))
    }
}

// MARK: Календарь

/// Календарь: число дня крупно, ближайшая встреча и отсчёт до неё.
struct CalendarWidget: View {
    let model: IslandModel
    let size: CGSize

    var body: some View {
        let _ = model.tick
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let events = (model.calendar?.events ?? []).filter { !$0.allDay && $0.end > now }
            HStack(alignment: .top, spacing: 12) {
                dateBlock(now)
                if size.isWide {
                    VStack(alignment: .leading, spacing: 6) {
                        if model.calendar?.access == .denied {
                            Text("Нет доступа к календарю").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                        } else if events.isEmpty {
                            Text("Сегодня встреч нет").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
                        }
                        ForEach(events.prefix(3)) { e in eventRow(e, now: now) }
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottomLeading) {
                if !size.isWide, events.isEmpty, model.calendar?.access == .granted {
                    Text("Сегодня встреч нет").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.textSecondary)
                        .lineLimit(1).minimumScaleFactor(0.8).padding(12)
                }
                if !size.isWide, let e = events.first {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        Text(Self.until(e, now: now)).font(.system(size: 10)).foregroundStyle(Color(nsColor: e.color))
                    }
                    .padding(12)
                }
            }
        }
    }

    private func dateBlock(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: -2) {
            Text(now.formatted(.dateTime.weekday(.abbreviated).locale(AppLocale.current)).uppercased())
                .font(.system(size: 11, weight: .bold)).foregroundStyle(BuiltinWidget.calendar.tint)
            Text(now.formatted(.dateTime.day())).font(.system(size: 34, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
        }
    }

    private func eventRow(_ e: IslandEvent, now: Date) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(Color(nsColor: e.color)).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(Self.until(e, now: now)).font(.system(size: 10)).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
        }
    }

    static func until(_ e: IslandEvent, now: Date) -> String {
        if e.isNow(now) { return String(localized: "идёт сейчас") }
        let m = Int(e.start.timeIntervalSince(now) / 60)
        if m < 60 { return String(localized: "через \(max(m, 1)) мин") }
        if Calendar.current.isDate(e.start, inSameDayAs: now) { return String(localized: "в \(e.start.formatted(date: .omitted, time: .shortened))") }
        return String(localized: "завтра в \(e.start.formatted(date: .omitted, time: .shortened))")
    }
}

// MARK: Таймер

/// Таймер: кольцо с остатком; без таймера — запуск в одно касание (в широком — 5, 15, 25 минут).
struct TimerWidget: View {
    let model: IslandModel
    let size: CGSize

    var body: some View {
        let _ = model.tick
        if let t = model.timer {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let active = t.isActive
                let tint = t.tint
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.1), lineWidth: 5)
                        Circle().trim(from: 0, to: active ? max(0.001, 1 - t.progress(at: ctx.date)) : 1)
                            .stroke(tint.opacity(active ? 1 : 0.35), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .shadow(color: tint.opacity(active ? 0.6 : 0), radius: 6)
                        VStack(spacing: 0) {
                            Text(IslandTimer.format(active ? t.remaining(at: ctx.date) : t.duration))
                                .font(.system(size: size.isWide ? 15 : 14, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(Palette.textPrimary)
                                .contentTransition(.numericText(countsDown: true))
                            Image(systemName: playSymbol(t)).font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
                        }
                    }
                    .frame(width: 74, height: 74)
                    .contentShape(Circle())
                    .onTapGesture { active ? t.toggle() : t.start(); Haptics.tap() }
                    .animation(.linear(duration: 1), value: ctx.date)
                    if size.isWide {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(t.mode == .pomodoro ? String(localized: "Помодоро · \(t.phase.title)") : String(localized: "Таймер"))
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                            if active {
                                HStack(spacing: 6) {
                                    chip(String(localized: "+1 мин")) { t.add(60) }
                                    chip(String(localized: "Стоп")) { t.stop() }
                                }
                            } else {
                                HStack(spacing: 6) {
                                    ForEach([5, 15, 25], id: \.self) { m in chip(String(localized: "\(m) мин")) { t.start(TimeInterval(m * 60)) } }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func playSymbol(_ t: IslandTimer) -> String {
        if case .running = t.state { return "pause.fill" }
        return "play.fill"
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

// MARK: Полка

/// Полка: файлы веером; файл можно бросить прямо на карточку.
struct ShelfWidget: View {
    let model: IslandModel
    let size: CGSize
    @State private var targeted = false

    var body: some View {
        let _ = model.tick
        let store = model.shelf
        let items = Array((store?.items ?? []).suffix(3))
        VStack(spacing: 6) {
            ZStack {
                if items.isEmpty {
                    Image(systemName: targeted ? "tray.and.arrow.down.fill" : "tray").font(.system(size: 24, weight: .medium))
                        .foregroundStyle(targeted ? BuiltinWidget.shelf.tint : Palette.textSecondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    let mid = Double(items.count - 1) / 2
                    Group {
                        if let img = store?.thumbnails[item.id] { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit) }
                        else { Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable() }
                    }
                    .frame(width: 40, height: 40)
                    .rotationEffect(.degrees((Double(i) - mid) * (targeted ? 18 : 11)))
                    .offset(x: (CGFloat(i) - mid) * (targeted ? 18 : 12), y: targeted ? -4 : 0)
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
                }
            }
            .frame(height: 52)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: targeted)
            Text(items.isEmpty ? (targeted ? String(localized: "Отпускай") : String(localized: "Брось файл")) : ShelfView.summary(store?.items.count ?? 0))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(targeted ? BuiltinWidget.shelf.tint.opacity(0.12) : .clear)
        .onDrop(of: ShelfDrop.types, isTargeted: $targeted) { providers in
            guard let store else { return false }
            let ok = ShelfDrop.accept(providers, into: store)
            if ok { Haptics.tap() }
            return ok
        }
    }
}

// MARK: Агенты

struct AgentsWidget: View {
    let model: IslandModel
    let size: CGSize

    var body: some View {
        let _ = model.tick
        let tracker = model.agents
        VStack(alignment: .leading, spacing: 6) {
            WidgetLabel(symbol: "sparkles", title: String(localized: "Агенты"), tint: BuiltinWidget.agents.tint)
            Spacer(minLength: 0)
            if let s = tracker?.headline {
                HStack(spacing: 8) {
                    AgentMark(session: s, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name + " · " + s.project).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        Text(Self.state(s)).font(.system(size: 10)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                }
                if size.isWide, let n = tracker?.sessions.count, n > 1 {
                    Text("Сессий: \(n)").font(.system(size: 10)).foregroundStyle(Palette.textSecondary.opacity(0.7))
                }
            } else {
                Text("Агенты отдыхают").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func state(_ s: AgentSession) -> String {
        switch s.state {
        case .working(let tool): tool.map { String(localized: "работает · \($0)") } ?? String(localized: "думает…")
        case .waiting: String(localized: "ждёт ответа")
        case .done: String(localized: "готово")
        }
    }
}

// MARK: Заметка

/// Заметка-стикер: тёплая бумага в линейку. Щелчок — печатать прямо в острове.
struct NoteWidget: View {
    let model: IslandModel
    let size: CGSize
    @AppStorage("module.notch.note") private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.widgetBare) private var bare

    /// Цвет текста: тёмный на бумаге, белый прямо на острове.
    private func ink(_ a: Double) -> Color { bare ? Color.white.opacity(min(a + 0.1, 0.95)) : Color.black.opacity(a) }

    var body: some View {
        let editing = model.noteEditing
        ZStack(alignment: .topLeading) {
            if !bare {
                LinearGradient(colors: [Color(hex: 0xFEF08A), Color(hex: 0xFDE047)], startPoint: .top, endPoint: .bottom)
                // Линейки бумаги.
                VStack(spacing: 15) { ForEach(0..<7, id: \.self) { _ in Rectangle().fill(Color.black.opacity(0.06)).frame(height: 1) } }
                    .padding(.top, 24)
            }
            if editing {
                TextEditor(text: $text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink(0.82))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .padding(6)
                    .onAppear { DispatchQueue.main.async { focused = true } }
                    .onExitCommand { model.noteEditing = false }
            } else {
                Text(text.isEmpty ? String(localized: "Щёлкни, чтобы написать") : text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink(text.isEmpty ? 0.4 : 0.82))
                    .lineSpacing(2)
                    .padding(11)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { model.noteEditing = true }
            }
        }
        .overlay(alignment: .topTrailing) {
            // Загнутый уголок.
            if !bare {
                Triangle().fill(Color(hex: 0xEAB308)).frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.25), radius: 2, x: -1, y: 1)
            }
        }
        .environment(\.colorScheme, bare ? .dark : .light)
    }
}

private nonisolated struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
