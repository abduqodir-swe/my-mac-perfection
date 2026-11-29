import AppKit
import Core
import SwiftUI

/// Предупреждение о встрече: в крыльях обратный отсчёт, по щелчку — карточка в острове.
struct MeetingAlert: Equatable {
    /// Встречи, которые начинаются вместе (не пусто).
    var events: [IslandEvent]
    /// За сколько секунд до начала пришло предупреждение: столько заполняется кольцо.
    var lead: TimeInterval
    /// Раскрыта карточка.
    var expanded = false

    var first: IslandEvent { events[0] }
    var start: Date { events.map(\.start).min() ?? first.start }
    var joinURL: URL? { events.first { $0.joinURL != nil }?.joinURL }
    var place: String? { events.count == 1 ? first.place : nil }
}

/// Что сделали с предупреждением.
enum MeetingAction { case expand, snooze, dismiss }

/// Крылья перед встречей: слева значок календаря, справа кольцо, которое заполняется к началу, и «12 мин».
/// В последнюю минуту — красным.
struct MeetingWingsView: View {
    let alert: MeetingAlert
    let notch: CGSize
    let side: CGFloat
    let onTap: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = alert.start.timeIntervalSince(ctx.date)
            let urgent = left <= 60
            let progress = min(max(1 - max(left, 0) / max(alert.lead, 60), 0), 1)
            HStack(spacing: 0) {
                Image(systemName: "calendar")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(alert.first.tint)
                    .symbolEffect(.bounce, value: alert.first.id)
                    .padding(.leading, IslandModel.wingPadding)
                    .frame(width: side, alignment: .leading)
                Spacer(minLength: notch.width)
                HStack(spacing: 6) {
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.18), lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(urgent ? Palette.danger : alert.first.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 14, height: 14)
                    Text(Self.label(left))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(urgent ? Palette.danger : Palette.textPrimary)
                        .lineLimit(1).fixedSize()
                        .contentTransition(.numericText())
                }
                .padding(.trailing, IslandModel.wingPadding)
                .frame(width: side, alignment: .trailing)
            }
            .frame(height: notch.height + 4)
            .animation(.easeOut(duration: 0.3), value: progress)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    static func label(_ left: TimeInterval) -> String {
        if left <= 0 { return String(localized: "Сейчас") }
        return String(localized: "\(Int((left / 60).rounded(.up))) мин")
    }
}

/// Карточка встречи в острове: название, «Через 5 мин» или «Началась», место,
/// «Подключиться», «Отложить на 5 мин», «Закрыть». Несколько встреч — «3 встречи · через 5 мин».
struct MeetingCardView: View {
    let alert: MeetingAlert
    let top: CGFloat
    let model: IslandModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = alert.start.timeIntervalSince(ctx.date)
            let minutes = max(Int((left / 60).rounded(.up)), 1)
            let urgent = left <= 60
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "calendar")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(alert.first.tint)
                        .frame(height: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        if alert.events.count > 1 {
                            let when = left > 0 ? String(localized: "через \(minutes) мин") : String(localized: "идёт сейчас")
                            Text(verbatim: "\(String(localized: "\(alert.events.count) встреч", comment: "plural")) · \(when)")
                                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Palette.textPrimary)
                                .lineLimit(1)
                            Text(alert.events.map(\.title).joined(separator: ", "))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.textSecondary)
                                .lineLimit(1)
                        } else {
                            Text(alert.first.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Palette.textPrimary)
                                .lineLimit(1)
                        }
                        if let place = alert.place {
                            Text(place)
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    if alert.events.count == 1 {
                        Text(left > 0 ? String(localized: "Через \(minutes) мин") : String(localized: "Началась"))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(urgent ? Palette.danger : Palette.textSecondary)
                            .lineLimit(1).fixedSize()
                            .frame(height: 20)
                    }
                }
                HStack(spacing: 6) {
                    if let url = alert.joinURL {
                        let link = MeetingLink(url)
                        CardButton(title: String(localized: "Подключиться"), symbol: link.symbol, prominent: true) {
                            link.open()
                            model.calendar?.markJoined(alert.first.id)
                            model.onMeeting?(.dismiss)
                        }
                    }
                    CardButton(title: String(localized: "Отложить на 5 мин")) { model.onMeeting?(.snooze) }
                    Spacer(minLength: 0)
                    CardButton(title: String(localized: "Закрыть")) { model.onMeeting?(.dismiss) }
                }
            }
            .padding(.horizontal, Spacing.l + 2)
            .padding(.top, top + 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

/// Кнопка-капсула острова: главная — акцентом, остальные — светлой заливкой.
struct CardButton: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(prominent ? Palette.onAccent : Palette.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(prominent ? Palette.accent : Color.white.opacity(hovering ? 0.16 : 0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

/// Строка-предупреждение в острове: крылья или раскрытая карточка.
struct MeetingAlertView: View {
    let alert: MeetingAlert
    let model: IslandModel

    var body: some View {
        if alert.expanded {
            MeetingCardView(alert: alert, top: model.bannerTop, model: model)
                .transition(.opacity)
        } else {
            MeetingWingsView(alert: alert, notch: model.notch, side: IslandModel.wingSide) { model.onMeeting?(.expand) }
                .transition(.opacity)
        }
    }

    /// Размер острова под предупреждение.
    static func size(_ alert: MeetingAlert, notch: CGSize, top: CGFloat) -> CGSize {
        guard alert.expanded else { return CGSize(width: notch.width + 2 * IslandModel.wingSide, height: notch.height + 4) }
        let title = alert.events.count > 1 ? 18 : 0
        let place = alert.place == nil ? 0 : 16
        return CGSize(width: max(460, notch.width + 220), height: top + 10 + 20 + CGFloat(title + place) + 10 + 28 + 12)
    }
}
