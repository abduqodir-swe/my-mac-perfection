import AppKit
import Core
import SwiftUI

extension IslandEvent {
    var tint: Color { Color(nsColor: color) }

    /// «через 25 мин», «идёт сейчас», «через 1 ч 10 мин», «завтра в 10:00».
    func relative(_ now: Date = Date(), tomorrow: Bool = false) -> String {
        if allDay { return "весь день" }
        if tomorrow { return "завтра" }
        if isNow(now) { return "идёт сейчас" }
        let m = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if m < 60 { return "через \(m) мин" }
        return m % 60 == 0 ? "через \(m / 60) ч" : "через \(m / 60) ч \(m % 60) мин"
    }

    var timeRange: String {
        if allDay { return "Весь день" }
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
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Self.today.capitalized).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                Spacer()
                if cal.showingTomorrow {
                    Text("Сегодня встреч больше нет").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            if cal.events.isEmpty {
                Text("Ни сегодня, ни завтра встреч нет")
                    .font(Typo.body).foregroundStyle(Palette.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(cal.events) { e in EventRow(event: e, tomorrow: cal.showingTomorrow) }
                    }
                }
            }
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
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEEE, d MMMM"
        return f.string(from: Date())
    }
}

/// Строка встречи: полоска цвета календаря, время, название, «через N мин», «Подключиться».
struct EventRow: View {
    let event: IslandEvent
    let tomorrow: Bool

    var body: some View {
        let now = event.isNow()
        HStack(spacing: Spacing.s) {
            Capsule().fill(event.tint).frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text("\(event.timeRange) · \(event.relative(tomorrow: tomorrow))")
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
