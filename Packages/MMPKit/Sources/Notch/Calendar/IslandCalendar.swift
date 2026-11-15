import AppKit
import EventKit
import os

/// Встреча для острова.
struct IslandEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: NSColor
    let location: String?
    /// Ссылка на звонок (Zoom, Meet, Teams, Телемост…), если нашлась.
    let joinURL: URL?

    func isNow(_ now: Date = Date()) -> Bool { start <= now && now < end }
}

/// Календарь острова: доступ к EventKit, встречи на сегодня (или первая завтрашняя),
/// напоминание за N минут до начала.
@Observable final class IslandCalendar {
    enum Access: Equatable { case unknown, granted, denied }

    private(set) var access: Access = .unknown
    private(set) var events: [IslandEvent] = []
    /// Встречи сегодня закончились — показываем первую завтрашнюю.
    private(set) var showingTomorrow = false

    /// За N минут до встречи.
    @ObservationIgnored var onReminder: ((IslandEvent) -> Void)?
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private let log: Logger
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var reminded: Set<String> = []

    static let reminderKey = "module.notch.calendar.reminder"
    static let leadKey = "module.notch.calendar.lead"

    init(log: Logger) {
        self.log = log
        UserDefaults.standard.register(defaults: [Self.reminderKey: true, Self.leadKey: 5])
        access = Self.status()
    }

    private static func status() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .unknown
        default: .denied
        }
    }

    func start() {
        access = Self.status()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        // Раз в 30 с: «через N мин», напоминания, смена дня.
        tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkReminders()
                self?.onChange?()
            }
        }
        reload()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        tick?.invalidate()
        tick = nil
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

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func reload() {
        access = Self.status()
        guard access == .granted else {
            events = []
            onChange?()
            return
        }
        let cal = Calendar.current
        let now = Date()
        let endOfDay = cal.startOfDay(for: now).addingTimeInterval(86_400)
        var list = fetch(from: now.addingTimeInterval(-3 * 3600), to: endOfDay).filter { $0.end > now }
        showingTomorrow = false
        if list.filter({ !$0.allDay }).isEmpty {
            let tomorrow = fetch(from: endOfDay, to: endOfDay.addingTimeInterval(86_400)).filter { !$0.allDay }
            if let first = tomorrow.first {
                list = [first]
                showingTomorrow = true
            }
        }
        events = list
        checkReminders()
        onChange?()
    }

    private func fetch(from: Date, to: Date) -> [IslandEvent] {
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .map { e in
                IslandEvent(id: e.calendarItemIdentifier + "\(e.startDate.timeIntervalSince1970)",
                            title: e.title?.isEmpty == false ? e.title! : "Без названия",
                            start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                            color: e.calendar.color ?? .systemBlue,
                            location: e.location?.isEmpty == false ? e.location : nil,
                            joinURL: Self.joinLink(e))
            }
    }

    /// Напоминание за N минут: один раз на встречу.
    private func checkReminders() {
        guard UserDefaults.standard.bool(forKey: Self.reminderKey), !showingTomorrow else { return }
        let lead = Double(max(UserDefaults.standard.integer(forKey: Self.leadKey), 1)) * 60
        let now = Date()
        for e in events where !e.allDay && !reminded.contains(e.id) {
            let until = e.start.timeIntervalSince(now)
            if until <= lead && until > -60 {
                reminded.insert(e.id)
                log.info("Календарь: напоминание о встрече")
                onReminder?(e)
            }
        }
    }

    /// Самопроверка: напоминание о ближайшей (или выдуманной) встрече.
    func debugRemind() {
        let e = events.first { !$0.allDay } ?? IslandEvent(
            id: "debug", title: "Созвон с командой", start: Date().addingTimeInterval(300), end: Date().addingTimeInterval(2100),
            allDay: false, color: .systemPurple, location: nil, joinURL: URL(string: "https://meet.google.com/abc-defg-hij"))
        onReminder?(e)
    }

    // MARK: Ссылка на звонок

    static let meetingHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com",
                               "telemost.yandex.ru", "telemost.yandex.com", "facetime.apple.com", "webex.com",
                               "whereby.com", "jitsi", "discord.gg", "discord.com"]

    /// Ссылка на звонок: из поля URL, места или заметок встречи.
    static func joinLink(_ e: EKEvent) -> URL? {
        if let u = e.url, isMeeting(u) { return u }
        for text in [e.location, e.notes].compactMap({ $0 }) {
            guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { break }
            for m in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let u = m.url, isMeeting(u) { return u }
            }
        }
        return nil
    }

    private static func isMeeting(_ u: URL) -> Bool {
        let host = u.host()?.lowercased() ?? ""
        return meetingHosts.contains { host.contains($0) }
    }
}
