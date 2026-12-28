import AppKit
import Core
import EventKit
import os

/// Встреча для острова. Собирается вне главного потока (см. `IslandCalendar.fetch`).
nonisolated struct IslandEvent: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: NSColor
    let location: String?
    /// Ссылка на звонок, если нашлась.
    let joinURL: URL?
    /// Идентификатор события EventKit: открыть его в Календаре.
    var eventID: String? = nil
    /// Приглашение отклонено: в списке остаётся, но предупреждения о нём не приходят.
    var declined = false

    func isNow(_ now: Date = Date()) -> Bool { start <= now && now < end }

    /// Место без ссылки на звонок: ссылку показывает кнопка «Подключиться».
    var place: String? {
        guard let l = location?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty else { return nil }
        if l.contains("://") || l.hasPrefix("www.") { return nil }
        return l
    }

    /// Занимает день целиком: событие на весь день или многодневное, которое день перекрывает.
    func coversWholeDay(_ day: Date, calendar c: Calendar) -> Bool {
        if allDay { return true }
        let next = c.date(byAdding: .day, value: 1, to: day) ?? day
        return start <= day && end >= next
    }
}

/// Напоминание из «Напоминаний» на выбранный день.
nonisolated struct IslandReminder: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// Срок: время или начало дня, если указана только дата.
    let due: Date
    let timed: Bool
    let red: Double, green: Double, blue: Double
    var done: Bool

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

/// Строка списка дня: встреча или напоминание.
enum DayItem: Identifiable, Equatable {
    case event(IslandEvent)
    case reminder(IslandReminder)

    var id: String {
        switch self {
        case .event(let e): "e" + e.id
        case .reminder(let r): "r" + r.id
        }
    }

    var time: Date {
        switch self {
        case .event(let e): e.start
        case .reminder(let r): r.due
        }
    }
}

/// Календарь острова: доступ к EventKit, встречи на сегодня (или первая завтрашняя),
/// видимый период (3 дня, неделя, месяц), напоминания, предупреждение за N минут до начала.
@Observable final class IslandCalendar {
    nonisolated deinit {}
    enum Access: Equatable { case unknown, granted, denied }

    /// Сколько дней видно слева.
    enum Mode: String, CaseIterable, Identifiable {
        case three, week, month
        var id: String { rawValue }
        var title: String {
            switch self {
            case .three: String(localized: "3 дня")
            case .week: String(localized: "Неделя")
            case .month: String(localized: "Месяц")
            }
        }
    }

    private(set) var access: Access = .unknown
    private(set) var remindersAccess: Access = .unknown
    private(set) var events: [IslandEvent] = []
    /// Встречи сегодня закончились: показываем первую завтрашнюю.
    private(set) var showingTomorrow = false

    // MARK: Видимый период

    private(set) var mode: Mode
    /// Начало видимого периода: первый из трёх дней, понедельник недели или 1-е число месяца.
    private(set) var anchor: Date
    /// Выбранный день (начало дня).
    private(set) var selectedDay: Date
    /// Сегодня (начало дня): меняется в полночь, при смене часового пояса и после сна.
    private(set) var today: Date
    /// Встречи видимых дней.
    private(set) var byDay: [Date: [IslandEvent]] = [:]
    /// Напоминания видимых дней.
    private(set) var remindersByDay: [Date: [IslandReminder]] = [:]
    /// Направление последнего перелистывания: для анимации; 0 — без сдвига (смена вида).
    private(set) var lastShift = 0
    /// Только что отмеченные напоминания: не прячем сразу, чтобы галочка успела сыграть.
    private var recentlyDone: Set<String> = []
    /// Встречи, к которым уже подключались за этот запуск: «Подключиться снова».
    private(set) var joined: Set<String> = []

    func markJoined(_ id: String) { joined.insert(id) }

    /// «Скрывать выполненные».
    private(set) var hideDone = false

    /// Поменяли «Скрывать выполненные»: перерисовать.
    func hideDoneChanged() {
        hideDone = UserDefaults.standard.bool(forKey: Self.hideDoneKey)
        onChange?()
    }

    /// Неделя с понедельника.
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = AppLocale.current
        c.firstWeekday = 2
        return c
    }

    /// Дни сетки слева: 3, 7 или 42 (шесть недель месяца).
    var gridDays: [Date] {
        let c = Self.calendar
        let (start, count): (Date, Int) = switch mode {
        case .three: (anchor, 3)
        case .week: (anchor, 7)
        case .month: (Self.weekStart(anchor), 42)
        }
        return (0..<count).compactMap { c.date(byAdding: .day, value: $0, to: start) }
    }

    /// День внутри показанного месяца (в остальных видах — всегда).
    func inPeriod(_ day: Date) -> Bool {
        mode != .month || Self.calendar.isDate(day, equalTo: anchor, toGranularity: .month)
    }

    /// В видимом периоде нет ни встреч, ни напоминаний: остров ниже.
    var periodIsEmpty: Bool {
        byDay.isEmpty && remindersByDay.values.allSatisfy { visible($0).isEmpty }
    }

    var selectedIsToday: Bool { selectedDay == today }

    /// Весь день и многодневные: полоска над списком.
    func allDayEvents(_ day: Date) -> [IslandEvent] {
        let c = Self.calendar
        return (byDay[day] ?? []).filter { $0.coversWholeDay(day, calendar: c) }
    }

    /// Встречи со временем и напоминания дня по порядку; напоминания без времени — сверху.
    func timedItems(_ day: Date) -> [DayItem] {
        let c = Self.calendar
        let ev = (byDay[day] ?? []).filter { !$0.coversWholeDay(day, calendar: c) }.map(DayItem.event)
        let rem = visible(remindersByDay[day] ?? []).map(DayItem.reminder)
        let keyed = (ev + rem).map { i -> (Int, Date, DayItem) in
            if case .reminder(let r) = i, !r.timed { return (0, r.due, i) }
            return (1, i.time, i)
        }
        return keyed.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    /// Цвета календарей со встречами дня (не больше трёх) — точки под числом.
    func dots(_ day: Date) -> [NSColor] {
        var seen: [NSColor] = []
        for e in byDay[day] ?? [] where !seen.contains(e.color) { seen.append(e.color) }
        for r in visible(remindersByDay[day] ?? []) where !seen.contains(r.color) { seen.append(r.color) }
        return Array(seen.prefix(3))
    }

    private func visible(_ list: [IslandReminder]) -> [IslandReminder] {
        guard hideDone else { return list }
        return list.filter { !$0.done || recentlyDone.contains($0.id) }
    }

    // MARK: Перелистывание

    func setMode(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        UserDefaults.standard.set(m.rawValue, forKey: Self.modeKey)
        lastShift = 0
        anchor = Self.anchor(for: selectedDay, mode: m)
        loadRange()
    }

    /// Листать на единицу вида: 3 дня, неделю или месяц. Попали на сегодня — выбран сегодня.
    func page(_ delta: Int) {
        guard delta != 0 else { return }
        let c = Self.calendar
        lastShift = delta > 0 ? 1 : -1
        switch mode {
        case .three, .week:
            let n = (mode == .three ? 3 : 7) * delta
            anchor = c.date(byAdding: .day, value: n, to: anchor) ?? anchor
            selectedDay = c.date(byAdding: .day, value: n, to: selectedDay) ?? selectedDay
        case .month:
            anchor = c.date(byAdding: .month, value: delta, to: anchor) ?? anchor
            // Тот же день месяца, если он есть (31-е в ноябре → 30-е).
            let day = c.component(.day, from: selectedDay)
            let count = c.range(of: .day, in: .month, for: anchor)?.count ?? 28
            selectedDay = c.date(byAdding: .day, value: min(day, count) - 1, to: anchor) ?? anchor
        }
        if gridDays.contains(today), inPeriod(today) { selectedDay = today }
        loadRange()
    }

    func goToday() {
        let target = Self.anchor(for: today, mode: mode)
        lastShift = target < anchor ? -1 : 1
        anchor = target
        selectedDay = today
        loadRange()
    }

    func select(_ day: Date) {
        let c = Self.calendar
        let d = c.startOfDay(for: day)
        // Серое число соседнего месяца — перейти в тот месяц.
        if mode == .month, !c.isDate(d, equalTo: anchor, toGranularity: .month) {
            lastShift = d < anchor ? -1 : 1
            anchor = Self.anchor(for: d, mode: .month)
            selectedDay = d
            loadRange()
            return
        }
        selectedDay = d
        onChange?()
    }

    static func weekStart(_ d: Date) -> Date {
        let c = calendar
        return c.dateInterval(of: .weekOfYear, for: d)?.start ?? c.startOfDay(for: d)
    }

    static func anchor(for day: Date, mode: Mode) -> Date {
        let c = calendar
        switch mode {
        case .three: return c.startOfDay(for: day)
        case .week: return weekStart(day)
        case .month: return c.dateInterval(of: .month, for: day)?.start ?? c.startOfDay(for: day)
        }
    }

    private func loadRange() {
        fetchGen &+= 1
        guard access == .granted, let first = gridDays.first else {
            byDay = [:]
            remindersByDay = [:]
            onChange?()
            return
        }
        let c = Self.calendar
        let end = c.date(byAdding: .day, value: gridDays.count, to: first) ?? first
        let gen = fetchGen
        // Выборка и разбор ссылок на звонок — на фоновой очереди; пока она идёт, на экране прежние данные.
        let box = StoreBox(store)
        Self.fetchQueue.async { [weak self] in
            let list = Self.fetch(box.store, from: first, to: end)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.rangeArrived(list, from: first, to: end, gen: gen) }
            }
        }
        loadReminders(from: first, to: end)
    }

    private func rangeArrived(_ list: [IslandEvent], from first: Date, to end: Date, gen: Int) {
        guard gen == fetchGen else { return }
        let c = Self.calendar
        var map: [Date: [IslandEvent]] = [:]
        for e in list {
            // Многодневные встречи — в каждый их день внутри периода.
            var day = c.startOfDay(for: max(e.start, first))
            while day < min(e.end, end) {
                map[day, default: []].append(e)
                day = c.date(byAdding: .day, value: 1, to: day) ?? end
            }
        }
        byDay = map
        onChange?()
    }

    /// За N минут до встречи: встречи, которые начинаются вместе.
    @ObservationIgnored var onReminder: (([IslandEvent]) -> Void)?
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private let log: Logger
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var reminded: Set<String> = []
    @ObservationIgnored private var snoozes: [DispatchWorkItem] = []
    /// Номера последних запросов: устаревший ответ фоновой выборки отбрасываем.
    @ObservationIgnored private var fetchGen = 0
    @ObservationIgnored private var reloadGen = 0
    /// Часовой пояс, в котором посчитаны `today`, `anchor` и `selectedDay`.
    @ObservationIgnored private var zone = TimeZone.current

    static let reminderKey = "module.notch.calendar.reminder"
    static let leadKey = "module.notch.calendar.lead"
    static let modeKey = "module.notch.calendar.mode"
    static let remindersKey = "module.notch.calendar.reminders"
    static let hideDoneKey = "module.notch.calendar.hideDone"

    init(log: Logger) {
        self.log = log
        UserDefaults.standard.register(defaults: [Self.reminderKey: true, Self.leadKey: 5,
                                                  Self.remindersKey: false, Self.hideDoneKey: false])
        let m = Mode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .week
        let t = Self.calendar.startOfDay(for: Date())
        mode = m
        today = t
        selectedDay = t
        anchor = Self.anchor(for: t, mode: m)
        access = Self.status(.event)
        remindersAccess = Self.status(.reminder)
        hideDone = UserDefaults.standard.bool(forKey: Self.hideDoneKey)
    }

    private static func status(_ type: EKEntityType) -> Access {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: .granted
        case .notDetermined: .unknown
        default: .denied
        }
    }

    /// Время до встречи, за которое приходит предупреждение.
    static var lead: TimeInterval { Double(max(UserDefaults.standard.integer(forKey: leadKey), 1)) * 60 }

    func start() {
        access = Self.status(.event)
        remindersAccess = Self.status(.reminder)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        // Полночь, перевод часов, смена часового пояса, пробуждение: сегодня могло смениться.
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rollover() }
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rollover() }
        })
        // Раз в 30 с: «через N мин», напоминания, смена дня. Остров перерисовываем, только если подпись
        // ближайшей встречи сменилась или пришло напоминание (смена дня и доступа перечитывают сами).
        tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Self.calendar.startOfDay(for: Date()) != self.today { self.rollover() }
                self.refreshAccess()
                let alerted = self.checkReminders()
                let label = self.nextLabel(Date())
                if alerted || label != self.lastLabel {
                    self.lastLabel = label
                    self.onChange?()
                }
            }
        }
        reload()
    }

    func stop() {
        for o in observers {
            NotificationCenter.default.removeObserver(o)
            NSWorkspace.shared.notificationCenter.removeObserver(o)
        }
        observers = []
        tick?.invalidate()
        tick = nil
        snoozes.forEach { $0.cancel() }
        snoozes = []
    }

    /// Сменился день: был выбран сегодняшний — переходим на новый сегодня, иначе выбор остаётся.
    private func rollover() {
        let t = Self.calendar.startOfDay(for: Date())
        let zoneNow = TimeZone.current
        if t != today {
            let follow = selectedDay == today
            // Сменился часовой пояс, а выбран не сегодняшний день: тот же день календаря, но в новом поясе,
            // иначе сетка и ключи встреч расходятся и список пуст до «Сегодня».
            if !follow, zoneNow != zone {
                selectedDay = Self.rebase(selectedDay, from: zone)
                anchor = Self.rebase(anchor, from: zone)
            }
            today = t
            if follow {
                selectedDay = t
                lastShift = 0
                anchor = Self.anchor(for: t, mode: mode)
            }
            log.info("Календарь: новый день")
        }
        zone = zoneNow
        reload()
    }

    /// Начало того же дня календаря в текущем поясе: `d` — начало дня в поясе `old`.
    private static func rebase(_ d: Date, from old: TimeZone) -> Date {
        var o = calendar
        o.timeZone = old
        let comps = o.dateComponents([.year, .month, .day], from: d)
        return calendar.date(from: comps) ?? calendar.startOfDay(for: d)
    }

    /// Спросить доступ (системное окно — один раз).
    func requestAccess() {
        store.requestFullAccessToEvents { [weak self] granted, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let error { self.log.error("Календарь: \(error.localizedDescription, privacy: .public)") }
                    self.access = granted ? .granted : .denied
                    self.log.info("Календарь: доступ \(granted ? "выдан" : "не выдан", privacy: .public)")
                    self.reload()
                }
            }
        }
    }

    /// Доступ могли выдать или отозвать в Системных настройках, а событие об этом не приходит:
    /// сверить статус; при выдаче — сбросить хранилище (иначе оно остаётся пустым) и перечитать.
    func refreshAccess() {
        let eventsNow = Self.status(.event)
        let remindersNow = Self.status(.reminder)
        guard eventsNow != access || remindersNow != remindersAccess else { return }
        log.info("Календарь: доступ изменился")
        if (eventsNow == .granted && access != .granted) || (remindersNow == .granted && remindersAccess != .granted) {
            store.reset()
        }
        reload()
    }

    /// Включили «Напоминания в календаре»: спросить доступ к «Напоминаниям», если ещё не спрашивали.
    func remindersSettingChanged() {
        remindersAccess = Self.status(.reminder)
        guard UserDefaults.standard.bool(forKey: Self.remindersKey), remindersAccess == .unknown else {
            loadRange()
            return
        }
        store.requestFullAccessToReminders { [weak self] granted, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let error { self.log.error("Напоминания: \(error.localizedDescription, privacy: .public)") }
                    self.remindersAccess = granted ? .granted : .denied
                    self.log.info("Напоминания: доступ \(granted ? "выдан" : "не выдан", privacy: .public)")
                    self.loadRange()
                }
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func openRemindersPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
            NSWorkspace.shared.open(url)
        }
    }

    func reload() {
        access = Self.status(.event)
        remindersAccess = Self.status(.reminder)
        reloadGen &+= 1
        fetchGen &+= 1
        guard access == .granted else {
            events = []
            byDay = [:]
            remindersByDay = [:]
            onChange?()
            return
        }
        let cal = Calendar.current
        let now = Date()
        let endOfDay = cal.startOfDay(for: now).addingTimeInterval(86_400)
        let gen = reloadGen
        let box = StoreBox(store)
        Self.fetchQueue.async { [weak self] in
            var list = Self.fetch(box.store, from: now.addingTimeInterval(-3 * 3600), to: endOfDay).filter { $0.end > now }
            var tomorrowShown = false
            if list.filter({ !$0.allDay }).isEmpty {
                let tomorrow = Self.fetch(box.store, from: endOfDay, to: endOfDay.addingTimeInterval(86_400)).filter { !$0.allDay }
                if let first = tomorrow.first {
                    list = [first]
                    tomorrowShown = true
                }
            }
            let result = (list, tomorrowShown)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.reloadArrived(result.0, tomorrow: result.1, gen: gen) }
            }
        }
    }

    private func reloadArrived(_ list: [IslandEvent], tomorrow: Bool, gen: Int) {
        guard gen == reloadGen else { return }
        showingTomorrow = tomorrow
        events = list
        checkReminders()
        loadRange()
    }

    /// Хранилище EventKit для фоновой очереди: им пользуется только `fetchQueue`.
    private nonisolated struct StoreBox: @unchecked Sendable {
        let store: EKEventStore
        init(_ s: EKEventStore) { store = s }
    }

    /// Выборка EventKit и поиск ссылки на звонок (`NSDataDetector`) — вне главного потока, на одной очереди.
    nonisolated private static let fetchQueue = DispatchQueue(label: "mmp.island.calendar.fetch", qos: .userInitiated)

    nonisolated private static func fetch(_ store: EKEventStore, from: Date, to: Date) -> [IslandEvent] {
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .map { e in
                IslandEvent(id: e.calendarItemIdentifier + "\(e.startDate.timeIntervalSince1970)",
                            title: e.title?.isEmpty == false ? e.title! : String(localized: "Без названия"),
                            start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                            color: e.calendar.color ?? .systemBlue,
                            location: e.location?.isEmpty == false ? e.location : nil,
                            joinURL: MeetingLink.find(in: e),
                            eventID: e.eventIdentifier,
                            declined: e.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined)
            }
    }

    // MARK: Напоминания

    @ObservationIgnored private var remindersGen = 0
    @ObservationIgnored private var remindersParts: [Int: [IslandReminder]] = [:]

    var remindersOn: Bool { UserDefaults.standard.bool(forKey: Self.remindersKey) && remindersAccess == .granted }

    /// Напоминания со сроком в видимом периоде: невыполненные и выполненные (EventKit отдаёт их асинхронно).
    private func loadReminders(from: Date, to: Date) {
        remindersGen &+= 1
        remindersParts = [:]
        guard remindersOn else {
            remindersByDay = [:]
            return
        }
        let gen = remindersGen
        let open = store.predicateForIncompleteReminders(withDueDateStarting: from, ending: to, calendars: nil)
        // Выполненные ищем по дате выполнения с запасом и потом отбираем по сроку.
        let done = store.predicateForCompletedReminders(withCompletionDateStarting: from.addingTimeInterval(-60 * 86_400),
                                                        ending: Date().addingTimeInterval(86_400), calendars: nil)
        for (part, p) in [open, done].enumerated() {
            Self.fetchReminders(store, p, from: from, to: to) { [weak self] list in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.remindersArrived(list, part: part, gen: gen) }
                }
            }
        }
    }

    private func remindersArrived(_ list: [IslandReminder], part: Int, gen: Int) {
        guard gen == remindersGen else { return }
        remindersParts[part] = list
        guard remindersParts.count == 2 else { return }
        let c = Self.calendar
        var map: [Date: [IslandReminder]] = [:]
        var seen = Set<String>()
        for r in remindersParts.values.joined() where seen.insert(r.id).inserted {
            map[c.startOfDay(for: r.due), default: []].append(r)
        }
        remindersByDay = map
        onChange?()
    }

    /// Запрос к EventKit вне главного потока: ответ приходит на чужой очереди.
    nonisolated private static func fetchReminders(_ store: EKEventStore, _ p: NSPredicate, from: Date, to: Date,
                                                   done: @escaping @Sendable ([IslandReminder]) -> Void) {
        store.fetchReminders(matching: p) { list in
            let cal = Calendar.current
            let items: [IslandReminder] = (list ?? []).compactMap { r in
                guard let comps = r.dueDateComponents, let date = cal.date(from: comps), date >= from, date < to else { return nil }
                let timed = comps.hour != nil
                let c = (r.calendar?.color ?? .systemOrange).usingColorSpace(.sRGB) ?? .systemOrange
                let title = r.title?.isEmpty == false ? r.title! : String(localized: "Без названия")
                return IslandReminder(id: r.calendarItemIdentifier, title: title,
                                      due: timed ? date : cal.startOfDay(for: date), timed: timed,
                                      red: c.redComponent, green: c.greenComponent, blue: c.blueComponent,
                                      done: r.isCompleted)
            }
            done(items)
        }
    }

    /// Отметить напоминание выполненным (или снять отметку).
    func toggle(_ r: IslandReminder) {
        guard let item = store.calendarItem(withIdentifier: r.id) as? EKReminder else { return }
        let done = !r.done
        item.isCompleted = done
        do {
            try store.save(item, commit: true)
        } catch {
            log.error("Напоминания: не сохранилось: \(error.localizedDescription, privacy: .public)")
            return
        }
        // Сразу на месте, не дожидаясь EventKit.
        for (day, list) in remindersByDay {
            if let i = list.firstIndex(where: { $0.id == r.id }) { remindersByDay[day]?[i].done = done }
        }
        if done {
            recentlyDone.insert(r.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.recentlyDone.remove(r.id)
                self?.onChange?()
            }
        }
        onChange?()
    }

    // MARK: Предупреждение о встрече

    /// Подпись ближайшей встречи, как её видят виджеты: какая, идёт ли, сколько минут (в пределах часа).
    /// Меняется — остров перерисовывается; иначе 30-секундный такт его не трогает.
    private func nextLabel(_ now: Date) -> String {
        let upcoming = events.filter { $0.end > now }
        guard let e = upcoming.first(where: { !$0.allDay }) else { return "\(upcoming.count)" }
        let phase: String
        if e.isNow(now) {
            phase = "now\(Int(now.timeIntervalSince(e.start) / 60))"
        } else {
            let m = Int(e.start.timeIntervalSince(now) / 60)
            phase = m < 60 ? "\(max(m, 1))" : "later"
        }
        return "\(upcoming.count)|\(e.id)|\(phase)"
    }

    /// Последняя подпись, с которой перерисовывали остров по такту.
    @ObservationIgnored private var lastLabel = ""

    /// Предупреждение за N минут: один раз на встречу; встречи, которые начинаются вместе, — одним показом.
    /// Возвращает true, если предупреждение показали.
    @discardableResult
    private func checkReminders() -> Bool {
        guard UserDefaults.standard.bool(forKey: Self.reminderKey), !showingTomorrow else { return false }
        let lead = Self.lead
        let now = Date()
        let due = events.filter { e in
            guard !e.allDay, !e.declined, !reminded.contains(e.id) else { return false }
            let until = e.start.timeIntervalSince(now)
            return until <= lead && until > -60
        }
        guard let first = due.min(by: { $0.start < $1.start }) else { return false }
        let group = due.filter { abs($0.start.timeIntervalSince(first.start)) < 60 }.sorted { $0.start < $1.start }
        group.forEach { reminded.insert($0.id) }
        log.info("Календарь: напоминание о встрече (\(group.count))")
        onReminder?(group)
        return true
    }

    /// «Отложить на 5 мин»: показать снова, если встреча к тому времени не закончится.
    func snooze(_ list: [IslandEvent], minutes: Double = 5) {
        let work = DispatchWorkItem { [weak self] in
            let left = list.filter { $0.end > Date() }
            guard let self, !left.isEmpty else { return }
            self.onReminder?(left)
        }
        snoozes.append(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + minutes * 60, execute: work)
    }

    /// Самопроверка: тестовая встреча через `minutes` минут в календаре по умолчанию (и её удаление).
    @ObservationIgnored private var testEventID: String?

    func debugAddTestEvent(minutes: Double, link: Bool = false) {
        guard access == .granted, let cal = store.defaultCalendarForNewEvents else { return }
        let e = EKEvent(eventStore: store)
        e.title = "Проверка острова"
        e.startDate = Date().addingTimeInterval(minutes * 60)
        e.endDate = e.startDate.addingTimeInterval(30 * 60)
        e.location = "Переговорка 3"
        if link { e.url = URL(string: "https://meet.google.com/abc-defg-hij") }
        e.calendar = cal
        do {
            try store.save(e, span: .thisEvent)
            testEventID = e.eventIdentifier
            log.info("Календарь: тестовая встреча создана")
        } catch {
            log.error("Календарь: тестовая встреча не создана: \(error.localizedDescription, privacy: .public)")
        }
        reload()
    }

    /// Удалить тестовые встречи «Проверка острова» (ищем по названию: после перезапуска id не помним).
    func debugRemoveTestEvent() {
        let p = store.predicateForEvents(withStart: Date().addingTimeInterval(-86_400), end: Date().addingTimeInterval(2 * 86_400), calendars: nil)
        for e in store.events(matching: p) where e.title == "Проверка острова" {
            try? store.remove(e, span: .thisEvent)
            log.info("Календарь: тестовая встреча удалена")
        }
        testEventID = nil
        reload()
    }

    /// Самопроверка: встречи для предупреждения — ближайшая настоящая или выдуманные (`count` штук).
    func debugAlertEvents(count: Int = 1) -> [IslandEvent] {
        if count == 1, let e = events.first(where: { !$0.allDay }) { return [e] }
        let start = Date().addingTimeInterval(Self.lead)
        let names = ["Созвон с командой", "Обзор дизайна", "Планирование"]
        return (0..<max(count, 1)).map { i in
            IslandEvent(id: "debug\(i)", title: names[i % names.count], start: start, end: start.addingTimeInterval(1800),
                        allDay: false, color: [NSColor.systemPurple, .systemBlue, .systemGreen][i % 3],
                        location: i == 0 ? "Переговорка 3" : nil,
                        joinURL: i == 0 ? URL(string: "https://meet.google.com/abc-defg-hij") : nil)
        }
    }

    /// Самопроверка: предупреждение о ближайшей (или выдуманной) встрече.
    func debugRemind(count: Int = 1) {
        onReminder?(debugAlertEvents(count: count))
    }
}
