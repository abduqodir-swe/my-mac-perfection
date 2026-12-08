import AppKit
import Core
import SwiftUI

extension IslandEvent {
    var tint: Color { Color(nsColor: color) }
}

extension IslandReminder {
    var tint: Color { Color(nsColor: color) }
}

/// Даты и время по языку приложения.
enum CalFormat {
    static func time(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: AppLocale.current))
    }

    /// «Сегодня», «Завтра» или «пт, 4 декабря».
    static func dayTitle(_ d: Date, today: Date) -> String {
        let c = IslandCalendar.calendar
        if d == today { return String(localized: "Сегодня") }
        if let t = c.date(byAdding: .day, value: 1, to: today), d == t { return String(localized: "Завтра") }
        let f = DateFormatter()
        f.locale = AppLocale.current
        f.setLocalizedDateFormatFromTemplate("EEEdMMMM")
        return f.string(from: d)
    }

    /// «Ноябрь 2026» для месяца, «27 нояб. – 3 дек.» для недели и трёх дней.
    static func rangeTitle(_ cal: IslandCalendar) -> String {
        if cal.mode == .month {
            let f = DateFormatter()
            f.locale = AppLocale.current
            f.dateFormat = "LLLL yyyy"  // без «г.», который добавляет шаблон в русском
            let s = f.string(from: cal.anchor)
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        let days = cal.gridDays
        guard let a = days.first, let b = days.last else { return "" }
        let f = DateIntervalFormatter()
        f.locale = AppLocale.current
        f.calendar = IslandCalendar.calendar
        f.dateTemplate = "dMMM"
        return f.string(from: a, to: b)
    }

    /// Буква дня недели («П») или короткое имя («пн») для трёх дней.
    static func weekday(_ d: Date, short: Bool) -> String {
        let f = DateFormatter()
        f.locale = AppLocale.current
        f.dateFormat = short ? "EEEEEE" : "EEEEE"
        return f.string(from: d)
    }
}

/// Вкладка «Календарь»: слева период (3 дня, неделя, месяц), справа выбранный день.
struct CalendarView: View {
    let model: IslandModel
    static let leftWidth: CGFloat = 252

    var body: some View {
        Group {
            if let cal = model.calendar {
                switch cal.access {
                case .unknown: accessPrompt(cal)
                case .denied: deniedPrompt(cal)
                case .granted:
                    HStack(alignment: .top, spacing: 12) {
                        PeriodPane(cal: cal)
                            .frame(width: Self.leftWidth, alignment: .top)
                        DayPane(cal: cal, model: model)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, Spacing.l + 2)
        .padding(.top, model.notch.height + 6)
        .padding(.bottom, Spacing.m)
        // Доступ могли выдать в Системных настройках, пока вкладка была закрыта.
        .onAppear { model.calendar?.refreshAccess() }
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
}

// MARK: Слева: период

/// Заголовок периода, ‹ ›, переключатель вида, «Сегодня» и сетка дней.
struct PeriodPane: View {
    let cal: IslandCalendar
    @Namespace private var selection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(CalFormat.rangeTitle(cal))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                ChevronButton(symbol: "chevron.left") { cal.page(-1) }
                ChevronButton(symbol: "chevron.right") { cal.page(1) }
            }
            .frame(height: 24)
            HStack(spacing: 6) {
                CalendarModeSwitch(cal: cal)
                Spacer(minLength: 0)
                if !cal.selectedIsToday {
                    Button { cal.goToday() } label: {
                        Text("Сегодня")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.textPrimary)
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(IslandPressStyle())
                    .transition(.opacity)
                }
            }
            .padding(.top, 6)
            .animation(.easeOut(duration: 0.15), value: cal.selectedIsToday)
            grid
                .padding(.top, 8)
        }
    }

    private var grid: some View {
        let days = cal.gridDays
        let cols = cal.mode == .three ? 3 : 7
        let month = cal.mode == .month
        let rows = stride(from: 0, to: days.count, by: cols).map { Array(days[$0..<min($0 + cols, days.count)]) }
        return VStack(spacing: month ? 1 : 2) {
            HStack(spacing: 0) {
                ForEach(days.prefix(cols), id: \.self) { d in
                    Text(CalFormat.weekday(d, short: cal.mode == .three))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.textSecondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 14)
            ForEach(rows, id: \.first) { row in
                HStack(spacing: 0) {
                    ForEach(row, id: \.self) { day in
                        DayCell(day: day,
                                selected: day == cal.selectedDay,
                                today: day == cal.today,
                                inPeriod: cal.inPeriod(day),
                                dots: cal.dots(day),
                                compact: month,
                                selection: selection,
                                select: { cal.select(day) },
                                open: { CalendarApp.show(day) })
                    }
                }
            }
        }
        .id("\(cal.mode.rawValue)-\(cal.anchor.timeIntervalSince1970)")
        .transition(cal.lastShift == 0 ? .identity : .asymmetric(
            insertion: .move(edge: cal.lastShift > 0 ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: cal.lastShift > 0 ? .leading : .trailing).combined(with: .opacity)))
        .animation(Springs.island, value: cal.anchor)
        .animation(Springs.panel, value: cal.selectedDay)
        .clipped()
    }
}

/// «3 дня · Неделя · Месяц»: выбранный — светлая капсула, она переезжает.
struct CalendarModeSwitch: View {
    let cal: IslandCalendar
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(IslandCalendar.Mode.allCases) { m in
                let on = m == cal.mode
                Button {
                    withAnimation(Springs.island) { cal.setMode(m) }
                } label: {
                    Text(m.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background {
                            if on { Capsule().fill(Color.white.opacity(0.16)).matchedGeometryEffect(id: "mode", in: ns) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(IslandPressStyle())
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }
}

struct ChevronButton: View {
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(hovering ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

/// Число дня: сегодня — цветом акцента, выбранный — капсула акцента (переезжает между днями),
/// дни соседнего месяца бледнее, под числом точки цветов календарей. Двойной щелчок — день в Календаре.
struct DayCell: View {
    let day: Date
    let selected: Bool
    let today: Bool
    let inPeriod: Bool
    let dots: [NSColor]
    let compact: Bool
    let selection: Namespace.ID
    let select: () -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        let h: CGFloat = compact ? 19 : 26
        Button {
            if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { open() } else { select() }
        } label: {
            VStack(spacing: compact ? 1 : 2) {
                Text("\(IslandCalendar.calendar.component(.day, from: day))")
                    .font(.system(size: compact ? 14 : 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(selected ? Palette.onAccent : (today ? Palette.accent : Palette.textPrimary))
                    .padding(.horizontal, compact ? 5 : 7)
                    .frame(minWidth: h, minHeight: h, maxHeight: h)
                    .background {
                        if selected {
                            Capsule().fill(Palette.accent).matchedGeometryEffect(id: "selected", in: selection)
                        } else if hovering {
                            Capsule().fill(Color.white.opacity(0.08))
                        }
                    }
                HStack(spacing: 2) {
                    ForEach(Array(dots.enumerated()), id: \.offset) { _, c in
                        Circle().fill(Color(nsColor: c)).frame(width: compact ? 3 : 4, height: compact ? 3 : 4)
                    }
                }
                .frame(height: compact ? 3 : 4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .opacity(inPeriod ? 1 : 0.35)
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

// MARK: Справа: день

/// Заголовок дня, полоска «весь день» и список встреч и напоминаний.
struct DayPane: View {
    let cal: IslandCalendar
    let model: IslandModel

    var body: some View {
        let day = cal.selectedDay
        let allDay = cal.allDayEvents(day)
        let items = cal.timedItems(day)
        VStack(alignment: .leading, spacing: 6) {
            Text(CalFormat.dayTitle(day, today: cal.today))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: 24, alignment: .leading)
            if !allDay.isEmpty {
                AllDayStrip(events: allDay, model: model)
            }
            if items.isEmpty {
                if allDay.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar").font(.system(size: 13, weight: .medium))
                        Text(day == cal.today ? String(localized: "Сегодня встреч нет") : String(localized: "Встреч нет"))
                            .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(Palette.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                DayList(cal: cal, day: day, items: items)
            }
        }
        .id(day)
        .transition(.opacity.combined(with: .offset(y: 6)))
        .animation(Springs.control, value: day)
    }
}

/// Весь день: цветная точка и название; листается вбок.
struct AllDayStrip: View {
    let events: [IslandEvent]
    let model: IslandModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(events) { e in
                    Button { CalendarApp.open(e) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(e.tint).frame(width: 8, height: 8)
                            Text(e.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.textPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(IslandPressStyle())
                }
            }
        }
        .frame(height: 26)
        // Над полоской горизонтальная прокрутка — ей, а не перелистыванию периода.
        .onHover { model.calendarSideScroll = $0 }
        .onDisappear { model.calendarSideScroll = false }
    }
}

/// Список дня. При открытии и смене дня прокручен к главному: идущий звонок, идущая встреча,
/// ближайшая, иначе последняя. Сегодня между строками — линия «сейчас».
struct DayList: View {
    let cal: IslandCalendar
    let day: Date
    let items: [DayItem]

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let now = ctx.date
            let isToday = day == cal.today
            let nowIndex = isToday ? (items.firstIndex { $0.time > now } ?? items.count) : nil
            let next = nextSoon(now)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            if nowIndex == i { NowLine() }
                            row(item, now: now, isToday: isToday, next: next).id(item.id)
                        }
                        if nowIndex == items.count { NowLine() }
                    }
                }
                .onAppear {
                    guard let (id, anchor) = target(now) else { return }
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: anchor) }
                }
            }
        }
    }

    @ViewBuilder private func row(_ item: DayItem, now: Date, isToday: Bool, next: String?) -> some View {
        switch item {
        case .event(let e):
            EventRow(event: e, cal: cal, now: now, dimmed: isToday && e.end <= now, countdown: next == e.id)
        case .reminder(let r):
            ReminderRow(reminder: r, cal: cal)
        }
    }

    private var events: [IslandEvent] {
        items.compactMap { if case .event(let e) = $0 { e } else { nil } }
    }

    /// Ближайшая встреча, если до неё не больше часа: у неё «через N мин».
    private func nextSoon(_ now: Date) -> String? {
        guard let e = events.first(where: { $0.start > now }), e.start.timeIntervalSince(now) <= 3600 else { return nil }
        return e.id
    }

    private func target(_ now: Date) -> (String, UnitPoint)? {
        let top = UnitPoint(x: 0.5, y: 0.08)
        if let e = events.first(where: { $0.isNow(now) && $0.joinURL != nil }) { return (DayItem.event(e).id, top) }
        if let e = events.first(where: { $0.isNow(now) }) { return (DayItem.event(e).id, top) }
        if let i = items.first(where: { $0.time > now }) { return (i.id, top) }
        return items.last.map { ($0.id, .bottom) }
    }
}

/// Линия «сейчас» между строками.
struct NowLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle().fill(Palette.accent).frame(width: 5, height: 5)
            Rectangle().fill(Palette.accent).frame(height: 1)
        }
        .frame(height: 5)
        .padding(.vertical, 1)
        .accessibilityHidden(true)
    }
}

/// Встреча: полоска цвета календаря, название, место, «Подключиться», справа начало и конец.
/// Щелчок по строке — встреча в Календаре.
struct EventRow: View {
    let event: IslandEvent
    let cal: IslandCalendar
    let now: Date
    let dimmed: Bool
    let countdown: Bool
    @State private var hovering = false

    var body: some View {
        let live = event.isNow(now)
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(event.tint)
                .frame(width: 4)
                .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let place = event.place {
                    Text(place)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                if event.joinURL != nil || countdown {
                    HStack(spacing: 8) {
                        if event.joinURL != nil, !dimmed { JoinButton(event: event, cal: cal, now: now) }
                        if countdown {
                            let m = max(Int((event.start.timeIntervalSince(now) / 60).rounded(.up)), 1)
                            Text("через \(m) мин")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(event.tint)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(CalFormat.time(event.start))
                    .foregroundStyle(Palette.textPrimary)
                Text(CalFormat.time(event.end))
                    .foregroundStyle(Palette.textSecondary)
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(live ? event.tint.opacity(0.12) : Color.white.opacity(hovering ? 0.06 : 0))
        )
        .opacity(dimmed ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture { CalendarApp.open(event) }
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

/// «Подключиться»: работает за 15 минут до начала и до конца встречи; раньше — серая, с подсказкой.
struct JoinButton: View {
    let event: IslandEvent
    let cal: IslandCalendar?
    let now: Date

    var body: some View {
        if let url = event.joinURL {
            let link = MeetingLink(url)
            let active = now >= event.start.addingTimeInterval(-15 * 60) && now < event.end
            // Встреча уже идёт — «Подключиться снова» (как у системных звонков после начала).
            let again = event.isNow() || (cal?.joined.contains(event.id) ?? false)
            Button {
                guard active else { return }
                link.open()
                cal?.markJoined(event.id)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: link.symbol).font(.system(size: 10, weight: .semibold))
                    Text(again ? String(localized: "Подключиться снова") : String(localized: "Подключиться"))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1).fixedSize()
                }
                .foregroundStyle(active ? Palette.onAccent : Palette.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(active ? Palette.accent : Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(IslandPressStyle())
            .help(active ? (url.host() ?? "") : String(localized: "Звонок в \(CalFormat.time(event.start))"))
        }
    }
}

/// Напоминание: кружок цвета списка; щелчок отмечает выполненным (кружок коротко пружинит).
struct ReminderRow: View {
    let reminder: IslandReminder
    let cal: IslandCalendar
    @State private var pop = false

    var body: some View {
        let r = reminder
        HStack(alignment: .center, spacing: 8) {
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) { pop = true }
                cal.toggle(r)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    withAnimation(.easeOut(duration: 0.18)) { pop = false }
                }
            } label: {
                ZStack {
                    Circle().strokeBorder(r.tint, lineWidth: 1.5)
                    if r.done {
                        Circle().fill(r.tint)
                        Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.black)
                    }
                }
                .frame(width: 14, height: 14)
                .scaleEffect(pop ? 1.2 : 1)
                .frame(width: 18, height: 18)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(r.done ? String(localized: "Снять отметку") : String(localized: "Выполнено"))
            Text(r.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if r.timed {
                Text(CalFormat.time(r.due))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize()
            }
        }
        .padding(.vertical, 4)
        .padding(.leading, 2)
        .padding(.trailing, 6)
        .opacity(r.done ? 0.45 : 1)
        .animation(.easeOut(duration: 0.2), value: r.done)
    }
}
