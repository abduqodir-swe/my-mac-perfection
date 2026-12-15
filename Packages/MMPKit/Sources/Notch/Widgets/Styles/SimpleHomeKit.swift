import AppKit
import Core
import SwiftUI

/// Что сейчас главное в простых видах «Главной» («Пульт», «Рабочий стол», «Два мира»).
enum SimpleHomeFocus {
    case music(NowPlaying, NowPlayingInfo)
    case timer(IslandTimer)
    case calm

    static func resolve(_ model: IslandModel) -> SimpleHomeFocus {
        if let p = model.player, let info = p.info, info.playing {
            return .music(p, info)
        }
        if let t = model.timer, t.isActive {
            return .timer(t)
        }
        if let p = model.player, let info = p.info {
            return .music(p, info)
        }
        return .calm
    }
}

/// Тёмная матовая плитка на чёрном острове, с мягкой подсветкой при наведении и активном состоянии.
struct SimpleTileModifier: ViewModifier {
    var radius: CGFloat = 16
    var tint: Color?
    var interactive = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill: Color = if let tint {
            tint.opacity(hovering && interactive ? 0.25 : 0.19)
        } else {
            Color.white.opacity(hovering && interactive ? 0.115 : 0.07)
        }
        let stroke: Color = if let tint {
            tint.opacity(0.45)
        } else {
            Color.white.opacity(hovering && interactive ? 0.14 : 0.065)
        }
        content
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(stroke, lineWidth: 1))
            .clipShape(shape)
            .onHover { if interactive { hovering = $0 } }
            .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

extension View {
    func simpleTile(radius: CGFloat = 16, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(SimpleTileModifier(radius: radius, tint: tint, interactive: interactive))
    }
}

/// Круглая кнопка управления плеером.
struct SimpleTransportButton: View {
    let symbol: String
    var size: CGFloat = 28
    var iconSize: CGFloat = 12
    var solid = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            action()
            Haptics.tap()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(solid ? Color.black : Palette.textPrimary.opacity(0.9))
                .frame(width: size, height: size)
                .background(
                    Circle().fill(
                        solid
                            ? Color.white.opacity(hovering ? 1 : 0.94)
                            : Color.white.opacity(hovering ? 0.14 : 0)
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Тонкая полоса прогресса трека, которую можно тянуть мышкой.
/// Тикает раз в секунду только пока музыка действительно играет.
struct SimpleScrubber: View {
    let info: NowPlayingInfo
    var tint: Color = Palette.accent
    let seek: (Double) -> Void
    @State private var drag: Double?
    @State private var hovering = false

    var body: some View {
        if info.playing {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                bar(at: ctx.date)
            }
        } else {
            bar(at: Date())
        }
    }

    private func bar(at now: Date) -> some View {
        let duration = info.duration ?? 0
        let pos = drag ?? info.position(at: now) ?? 0
        let k = duration > 0 ? min(max(pos / duration, 0), 1) : 0
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(tint).frame(width: max(g.size.width * k, duration > 0 ? 4 : 0))
            }
            .frame(height: hovering || drag != nil ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard duration > 0, g.size.width > 0 else { return }
                        let f = min(max(v.location.x / g.size.width, 0), 1)
                        drag = f * duration
                    }
                    .onEnded { v in
                        guard duration > 0, g.size.width > 0 else { drag = nil; return }
                        let f = min(max(v.location.x / g.size.width, 0), 1)
                        seek(f * duration)
                        drag = nil
                        Haptics.tap()
                    }
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .frame(height: 12)
    }
}

/// Прошедшее время трека: обновляется раз в секунду только во время воспроизведения.
struct SimpleElapsedText: View {
    let info: NowPlayingInfo

    var body: some View {
        if info.playing {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                label(at: ctx.date)
            }
        } else {
            label(at: Date())
        }
    }

    private func label(at now: Date) -> some View {
        let sec = max(Int((info.position(at: now) ?? 0).rounded(.down)), 0)
        return Text(String(format: "%d:%02d", sec / 60, sec % 60))
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(Palette.textPrimary.opacity(0.85))
    }
}

/// Обратный отсчёт таймера: тикает только когда таймер реально идёт.
struct SimpleTimerCountdown<Content: View>: View {
    let timer: IslandTimer
    @ViewBuilder let content: (TimeInterval, Bool) -> Content

    private var running: Bool {
        if case .running = timer.state { return true }
        return false
    }

    var body: some View {
        if running {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                content(timer.remaining(at: ctx.date), true)
            }
        } else {
            content(timer.remaining(), false)
        }
    }
}

// MARK: Общие данные дня и быстрых тумблеров

enum SimpleHomeData {
    static func dateLabel(now: Date = Date(), short: Bool = false) -> String {
        let style: Date.FormatStyle = short
            ? .dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(AppLocale.current)
            : .dateTime.weekday(.wide).day().month(.abbreviated).locale(AppLocale.current)
        let s = now.formatted(style)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    static func nextEvent(_ model: IslandModel, now: Date = Date()) -> IslandEvent? {
        let events = (model.calendar?.events ?? []).filter { !$0.declined }
        if let timed = events.first(where: { !$0.allDay && $0.end > now }) { return timed }
        return events.first(where: { $0.allDay && Calendar.current.isDate($0.start, inSameDayAs: now) })
    }

    static func eventTime(_ e: IslandEvent, now: Date = Date()) -> String {
        if e.allDay { return String(localized: "Весь день") }
        if e.isNow(now) { return String(localized: "Сейчас") }
        return WidgetTime.short(e.start)
    }

    static func eventRange(_ e: IslandEvent) -> String {
        if e.allDay { return String(localized: "Весь день") }
        return "\(WidgetTime.short(e.start)) – \(WidgetTime.short(e.end))"
    }

    static func weatherSubtitle(_ d: WeatherData, now: Date = Date()) -> String {
        let sky = Sky(code: d.code).title
        guard let today = d.today(now), !today.polar else { return sky }
        if now < today.sunset, now >= today.sunrise {
            return String(localized: "\(sky), закат в \(d.clock(today.sunset))")
        }
        if let next = d.nextSunrise(after: now) {
            return String(localized: "\(sky), восход в \(d.clock(next))")
        }
        return sky
    }

    static func accent(for info: NowPlayingInfo) -> Color {
        ArtworkAccent.update(info)
        return ArtworkAccent.latest ?? info.palette.first.map { Color(nsColor: $0) } ?? Palette.accent
    }

    static func awakeWidget() -> IslandExtras.Widget? {
        IslandExtras.shared.widgets.first { $0.id == "system.awake" }
    }

    static func awakeState() -> (available: Bool, active: Bool, label: String) {
        guard let w = awakeWidget() else { return (false, false, "") }
        let g = w.glance?()
        let active = (g?.progress ?? 0) > 0
        let label = active ? (g?.value ?? String(localized: "Не спать")) : String(localized: "Не спать")
        return (true, active, label)
    }
}

// MARK: Живые кнопки-тумблеры

/// Стиль кнопки быстрого действия: вертикальная плитка (для «Пульта») или компактная полоска (для «Рабочего стола» и «Двух миров»).
enum SimpleToggleLayout {
    case tile
    case pill
    case wide
}

/// Кнопка «Таймер»: запускает 25 мин в одно касание или ставит на паузу активный.
struct SimpleTimerToggle: View {
    let model: IslandModel
    let layout: SimpleToggleLayout

    var body: some View {
        let _ = model.tick
        if let t = model.timer {
            SimpleTimerCountdown(timer: t) { remaining, running in
                let active = t.isActive
                let text: String = if active {
                    t.state == .finished ? String(localized: "Готово") : IslandTimer.format(remaining)
                } else {
                    layout == .wide ? String(localized: "Таймер") : String(localized: "25 мин")
                }
                let symbol = active && !running && t.state != .finished ? "pause.circle.fill" : "timer"
                SimpleActionControl(
                    symbol: symbol,
                    title: text,
                    activeTint: active ? Palette.accent : nil,
                    layout: layout,
                    monospaced: active
                ) {
                    if active {
                        if t.state == .finished { t.stop() } else { t.toggle() }
                    } else {
                        t.start(25 * 60)
                    }
                    Haptics.tap()
                }
                .contextMenu {
                    Button(String(localized: "Открыть таймер")) { model.switchTab(.timer) }
                    Divider()
                    ForEach([5, 15, 25], id: \.self) { m in
                        Button(String(localized: "\(m) мин")) { t.start(TimeInterval(m * 60)) }
                    }
                    if active {
                        Divider()
                        Button(String(localized: "Остановить")) { t.stop() }
                    }
                }
            }
        }
    }
}

/// Кнопка «Не спать»: переключает режим бодрствования; если модуль «Система» выключен — открывает Полку.
struct SimpleAwakeToggle: View {
    let model: IslandModel
    let layout: SimpleToggleLayout

    var body: some View {
        let _ = model.tick
        let awake = SimpleHomeData.awakeState()
        if awake.available {
            SimpleActionControl(
                symbol: "cup.and.saucer.fill",
                title: awake.active && layout != .wide ? awake.label : String(localized: "Не спать"),
                activeTint: awake.active ? Color(hex: 0x4C9DFF) : nil,
                layout: layout
            ) {
                SimpleHomeData.awakeWidget()?.tap?()
                model.tick &+= 1
                Haptics.tap()
            }
        } else {
            let count = model.shelfCount
            SimpleActionControl(
                symbol: "tray.full.fill",
                title: count > 0 ? String(localized: "Полка · \(count)") : String(localized: "Полка"),
                activeTint: count > 0 ? ModuleColor.notch.color : nil,
                layout: layout
            ) {
                model.switchTab(.shelf)
                Haptics.tap()
            }
        }
    }
}

/// Кнопка «Микрофон»: глушит все входы; если модуль «Система» выключен — открывает Полку.
struct SimpleMicToggle: View {
    let model: IslandModel
    let layout: SimpleToggleLayout

    var body: some View {
        let _ = model.tick
        if let toggle = MicState.shared.toggle {
            let muted = MicState.shared.muted
            SimpleActionControl(
                symbol: muted ? "mic.slash.fill" : "mic.fill",
                title: muted ? String(localized: "Выкл") : (layout == .pill ? String(localized: "Звук") : String(localized: "Микрофон")),
                activeTint: muted ? Palette.danger : nil,
                layout: layout
            ) {
                toggle()
                model.tick &+= 1
                Haptics.tap()
            }
        } else {
            let count = model.shelfCount
            SimpleActionControl(
                symbol: "tray.full.fill",
                title: count > 0 ? "\(count)" : String(localized: "Полка"),
                activeTint: count > 0 ? ModuleColor.notch.color : nil,
                layout: layout
            ) {
                model.switchTab(.shelf)
                Haptics.tap()
            }
        }
    }
}

/// Базовый визуал быстрой кнопки для всех трёх раскладок.
struct SimpleActionControl: View {
    let symbol: String
    let title: String
    var activeTint: Color?
    let layout: SimpleToggleLayout
    var monospaced = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                switch layout {
                case .tile:
                    VStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                        label(size: 11)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 6)
                case .pill:
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                        label(size: 11)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .padding(.horizontal, 6)
                case .wide:
                    HStack(spacing: 6) {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                        label(size: 12)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .padding(.horizontal, 10)
                }
            }
            .foregroundStyle(activeTint ?? Palette.textPrimary.opacity(0.86))
            .simpleTile(radius: layout == .tile ? 14 : 12, tint: activeTint, interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: layout == .tile ? 14 : 12, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
    }

    @ViewBuilder private func label(size: CGFloat) -> some View {
        if monospaced {
            Text(title)
                .font(.system(size: size, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        } else {
            Text(title)
                .font(.system(size: size, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}
