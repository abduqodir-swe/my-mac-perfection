import AppKit
import Core
import SwiftUI

extension IslandEvent {
    var tint: Color { Color(nsColor: color) }

    /// «через 25 мин», «идёт сейчас», «через 1 ч 10 мин», «завтра в 10:00».
    func relative(_ now: Date = Date(), tomorrow: Bool = false) -> String {
        if allDay { return String(localized: "весь день") }
        if tomorrow { return String(localized: "завтра") }
        if isNow(now) { return String(localized: "идёт сейчас") }
        let m = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if m < 60 { return String(localized: "через \(m) мин") }
        return m % 60 == 0 ? String(localized: "через \(m / 60) ч") : String(localized: "через \(m / 60) ч \(m % 60) мин")
    }

    var timeRange: String {
        if allDay { return String(localized: "Весь день") }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "\(f.string(from: start))–\(f.string(from: end))"
    }
}

/// Вкладка «Календарь»: дата и ближайшие встречи; у встречи со ссылкой на звонок — «Подключиться».
struct CalendarView: View {
    let model: IslandModel

    var body: some View {
        Group {
            if let cal = model.calendar {
                switch cal.access {
                case .unknown: accessPrompt(cal)
                case .denied: deniedPrompt(cal)
                case .granted: list(cal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, Spacing.l + 2)
        .padding(.top, model.notch.height + 6)
        .padding(.bottom, Spacing.m)
    }

    private func list(_ cal: IslandCalendar) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            WeekHeader(cal: cal)
            WeekStrip(cal: cal)
            DayEvents(cal: cal)
        }
    }

    private func accessPrompt(_ cal: IslandCalendar) -> some View {
        VStack(spacing: Spacing.s) {
            Image(systemName: "calendar").font(.system(size: 24, weight: .semibold)).foregroundStyle(Palette.accent)
            Button("Показывать встречи из Календаря") { cal.requestAccess() }.buttonStyle(.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func deniedPrompt(_ cal: IslandCalendar) -> some View {
        VStack(spacing: Spacing.s) {
            Text("Нет доступа к Календарю").font(Typo.body).foregroundStyle(Palette.textPrimary)
            Button("Открыть настройки") { cal.openPrivacySettings() }.buttonStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static var today: String {
        let f = DateFormatter()
        f.locale = AppLocale.current
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return f.string(from: Date())
    }
}

/// Строка встречи: полоска цвета календаря, время, название, «через N мин», «Подключиться».
struct EventRow: View {
    let event: IslandEvent
    let tomorrow: Bool
    var onDay: Date? = nil

    /// «через N мин» — только у сегодняшних; у других дней — просто время.
    private var detail: String {
        if let onDay, !IslandCalendar.calendar.isDateInToday(onDay) { return event.timeRange }
        if event.end < Date() { return String(localized: "\(event.timeRange) · прошла") }
        return "\(event.timeRange) · \(event.relative(tomorrow: tomorrow))"
    }

    var body: some View {
        let now = event.isNow()
        HStack(spacing: Spacing.s) {
            Capsule().fill(event.tint).frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(detail)
                    .font(Typo.caption.monospacedDigit())
                    .foregroundStyle(now ? event.tint : Palette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            if let url = event.joinURL {
                Button("Подключиться") { NSWorkspace.shared.open(url) }.buttonStyle(.primary)
            }
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(now ? event.tint.opacity(0.14) : Color.white.opacity(0.05)))
    }
}

/// Напоминание за N минут: строка под вырезом — цвет календаря, название, время, «Подключиться».
struct EventReminderBanner: View {
    let event: IslandEvent
    let notchHeight: CGFloat

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "calendar").font(.system(size: 16, weight: .semibold)).foregroundStyle(event.tint)
                .symbolEffect(.bounce, value: event.id)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(event.relative()) · \(event.timeRange)").font(Typo.caption.monospacedDigit()).foregroundStyle(event.tint)
                Text(event.title).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
            }
            Spacer(minLength: Spacing.s)
            if let url = event.joinURL {
                Button("Подключиться") { NSWorkspace.shared.open(url) }.buttonStyle(.primary)
            }
        }
        .padding(.horizontal, Spacing.l)
        .frame(height: IslandModel.downloadedBand)
        .frame(maxWidth: .infinity)
        .padding(.top, notchHeight)
    }
}

/// Месяц недели и перелистывание: ‹ Сегодня ›.
struct WeekHeader: View {
    let cal: IslandCalendar

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Text(Self.month(cal.weekDays)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
            Spacer()
            if cal.weekOffset != 0 {
                Button("Сегодня") { cal.goToday() }
                    .buttonStyle(.plain).font(Typo.caption.weight(.semibold)).foregroundStyle(Palette.accent)
                    .transition(.opacity)
            }
            SmallIslandButton(symbol: "chevron.left", active: false) { cal.shiftWeek(-1) }
            SmallIslandButton(symbol: "chevron.right", active: false) { cal.shiftWeek(1) }
        }
        .frame(height: 24)
        .animation(Springs.control, value: cal.weekOffset)
    }

    /// «Ноябрь 2026» или «Ноябрь – декабрь 2026», если неделя на стыке месяцев.
    static func month(_ days: [Date]) -> String {
        guard let a = days.first, let b = days.last else { return "" }
        let f = DateFormatter()
        f.locale = AppLocale.current
        f.dateFormat = "LLLL"
        let y = DateFormatter()
        y.dateFormat = "yyyy"
        let m1 = f.string(from: a), m2 = f.string(from: b)
        let text = m1 == m2 ? "\(m1) \(y.string(from: b))" : "\(m1) – \(m2) \(y.string(from: b))"
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Семь дней недели: день недели, число в круге, точки встреч цветами календарей.
/// Сегодня — кольцо, выбранный — заливка; при перелистывании неделя въезжает сбоку.
struct WeekStrip: View {
    let cal: IslandCalendar

    var body: some View {
        HStack(spacing: 0) {
            ForEach(cal.weekDays, id: \.self) { day in
                DayCell(day: day, selected: day == cal.selectedDay, events: cal.week[day] ?? []) { cal.select(day) }
                    .frame(maxWidth: .infinity)
            }
        }
        .id(cal.weekOffset)
        .transition(.asymmetric(
            insertion: .move(edge: cal.lastShift >= 0 ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: cal.lastShift >= 0 ? .leading : .trailing).combined(with: .opacity)))
        .animation(Springs.island, value: cal.weekOffset)
        .clipped()
    }
}

struct DayCell: View {
    let day: Date
    let selected: Bool
    let events: [IslandEvent]
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let c = IslandCalendar.calendar
        let today = c.isDateInToday(day)
        let weekend = c.isDateInWeekend(day)
        let colors = Array(Set(events.map { $0.color })).prefix(3)
        Button(action: action) {
            VStack(spacing: 4) {
                Text(Self.weekday(day)).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(weekend ? Palette.textSecondary.opacity(0.7) : Palette.textSecondary)
                Text("\(c.component(.day, from: day))")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(selected ? Palette.onAccent : (today ? Palette.accent : Palette.textPrimary))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(selected ? Palette.accent : Color.white.opacity(hovering ? 0.1 : 0)))
                    .overlay(Circle().strokeBorder(today && !selected ? Palette.accent : .clear, lineWidth: 1.5))
                HStack(spacing: 3) {
                    ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                        Circle().fill(Color(nsColor: color)).frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: selected)
        .animation(Springs.control, value: hovering)
    }

    static func weekday(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = AppLocale.current
        f.dateFormat = "EEEEEE"
        return f.string(from: d)
    }
}

/// Встречи и события выбранного дня.
struct DayEvents: View {
    let cal: IslandCalendar

    var body: some View {
        let events = cal.selectedEvents
        Group {
            if events.isEmpty {
                // Одна строка по центру оставшегося места; на неделе без встреч остров и так ниже.
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 13, weight: .medium))
                    Text(IslandCalendar.calendar.isDateInToday(cal.selectedDay) ? String(localized: "Сегодня встреч нет") : String(localized: "Встреч нет"))
                        .font(.system(size: 13, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(events) { e in
                            EventRow(event: e, tomorrow: false, onDay: cal.selectedDay)
                        }
                    }
                }
            }
        }
        .id(cal.selectedDay)
        .transition(.opacity.combined(with: .offset(y: 6)))
        .animation(Springs.control, value: cal.selectedDay)
    }
}
