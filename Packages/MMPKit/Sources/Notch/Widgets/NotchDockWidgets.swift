import AppKit
import Core
import SwiftUI

/// Виджеты острова для Дока: плеер, таймер (с помодоро) и ближайшая встреча.
/// Док их рисует, если он включён; остров о Доке не знает — только о `DockExtras` в Core.
enum NotchDockWidgets {
    static let ids = ["notch.player", "notch.timer", "notch.calendar"]

    static func register(player: NowPlaying, timer: IslandTimer, calendar: IslandCalendar) {
        let x = DockExtras.shared

        x.add(.init(id: "notch.player", title: String(localized: "Сейчас играет"), symbol: "music.note", tint: ModuleColor.notch.color, group: .media,
                    cardSize: CGSize(width: 300, height: 150),
                    tap: { player.send(.toggle) },
                    face: {
                        guard let i = player.info else {
                            return .init(symbol: "music.note", tint: ModuleColor.notch.color, value: String(localized: "Музыка"),
                                         label: String(localized: "Ничего не играет"))
                        }
                        return .init(symbol: i.playing ? "pause.fill" : "play.fill", tint: ModuleColor.notch.color,
                                     value: i.title, label: i.artist.isEmpty ? i.album : i.artist,
                                     image: i.artwork, active: i.playing)
                    },
                    card: { AnyView(PlayerDockCard(player: player)) }))

        x.add(.init(id: "notch.timer", title: String(localized: "Таймер"), symbol: "timer", tint: .orange, group: .focus,
                    cardSize: CGSize(width: 280, height: 230),
                    tap: {
                        if case .finished = timer.state { timer.stop() } else { timer.toggle() }
                    },
                    face: {
                        let running: Bool = { if case .running = timer.state { return true } else { return false } }()
                        return .init(symbol: running ? "pause.fill" : "play.fill", tint: .orange,
                                     value: TimerDockCard.format(timer.remaining()),
                                     label: timer.mode == .pomodoro ? timer.phase.title : String(localized: "Таймер"),
                                     progress: timer.isActive ? timer.progress() : nil, active: running)
                    },
                    card: { AnyView(TimerDockCard(timer: timer)) }))

        x.add(.init(id: "notch.calendar", title: String(localized: "Ближайшее"), symbol: "calendar", tint: .red, group: .time,
                    cardSize: CGSize(width: 290, height: 190),
                    tap: { if let e = next(calendar) { CalendarApp.open(e) } },
                    face: {
                        guard let e = next(calendar) else {
                            return .init(symbol: "calendar", tint: .red, value: String(localized: "Нет встреч"), label: String(localized: "До конца дня"))
                        }
                        return .init(symbol: "calendar", tint: Color(nsColor: e.color), value: e.title, label: when(e), active: e.isNow())
                    },
                    card: { AnyView(CalendarDockCard(calendar: calendar)) }))
    }

    static func unregister() {
        for id in ids { DockExtras.shared.remove(id) }
    }

    static func upcoming(_ c: IslandCalendar) -> [IslandEvent] {
        let now = Date()
        return c.events.filter { !$0.allDay && !$0.declined && $0.end > now }.sorted { $0.start < $1.start }
    }

    static func next(_ c: IslandCalendar) -> IslandEvent? { upcoming(c).first }

    static func when(_ e: IslandEvent) -> String {
        let now = Date()
        if e.isNow(now) { return String(localized: "Идёт сейчас") }
        let m = Int(e.start.timeIntervalSince(now) / 60)
        if m < 60 { return String(localized: "Через \(max(m, 1)) мин") }
        return e.start.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: Карточки

private struct PlayerDockCard: View {
    let player: NowPlaying

    var body: some View {
        if let i = player.info {
            HStack(spacing: 14) {
                Group {
                    if let a = i.artwork {
                        Image(nsImage: a).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        ZStack { Color.white.opacity(0.08); Image(systemName: "music.note").font(.system(size: 30)).foregroundStyle(.secondary) }
                    }
                }
                .frame(width: 110, height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(i.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    Text(i.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    if let d = i.duration, d > 0 {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Meter((i.position(at: ctx.date) ?? 0) / d, tint: .white)
                        }
                    }
                    HStack(spacing: 18) {
                        control("backward.fill") { player.send(.previous) }
                        control(i.playing ? "pause.fill" : "play.fill", big: true) { player.send(.toggle) }
                        control("forward.fill") { player.send(.next) }
                    }
                    .padding(.top, 4)
                }
            }
        } else {
            Text(String(localized: "Сейчас ничего не играет")).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func control(_ symbol: String, big: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: big ? 22 : 16)).frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct TimerDockCard: View {
    let timer: IslandTimer

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    var body: some View {
        let running: Bool = { if case .running = timer.state { return true } else { return false } }()
        VStack(spacing: 12) {
            Picker("", selection: Binding(get: { timer.mode }, set: { m in
                if !timer.isActive { timer.mode = m }
            })) {
                Text(String(localized: "Таймер")).tag(IslandTimer.Mode.simple)
                Text(String(localized: "Помодоро")).tag(IslandTimer.Mode.pomodoro)
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(timer.isActive)

            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                ZStack {
                    Circle().stroke(Color.white.opacity(0.1), lineWidth: 7)
                    Circle().trim(from: 0, to: timer.isActive ? timer.progress(at: ctx.date) : 0)
                        .stroke(Color.orange, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(Self.format(timer.remaining(at: ctx.date)))
                            .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                        if timer.mode == .pomodoro {
                            Text(timer.phase.title).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 118, height: 118)
            }

            if !timer.isActive, timer.mode == .simple {
                HStack(spacing: 6) {
                    ForEach([5, 10, 15, 25, 45], id: \.self) { m in
                        Button("\(m)") { timer.start(Double(m * 60)) }
                            .buttonStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    if timer.isActive {
                        Button(String(localized: "Стоп")) { timer.stop() }.buttonStyle(.secondary)
                    }
                    if timer.mode == .pomodoro, timer.isActive {
                        Button(String(localized: "Дальше")) { timer.skipPhase() }.buttonStyle(.secondary)
                    }
                    Button(running ? String(localized: "Пауза") : String(localized: "Старт")) {
                        if case .finished = timer.state { timer.stop() }
                        timer.toggle()
                    }
                    .buttonStyle(.primary)
                }
            }
        }
    }
}

private struct CalendarDockCard: View {
    let calendar: IslandCalendar

    var body: some View {
        let list = Array(NotchDockWidgets.upcoming(calendar).prefix(5))
        if list.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "calendar").font(.system(size: 26)).foregroundStyle(.secondary)
                Text(String(localized: "Сегодня больше встреч нет")).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(list) { e in
                    Button { CalendarApp.open(e); DockExtras.shared.closeCard() } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: e.color)).frame(width: 4, height: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text("\(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(NotchDockWidgets.when(e)).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }
}
