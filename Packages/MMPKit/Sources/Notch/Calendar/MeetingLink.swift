import AppKit
import EventKit
import Core
import os

/// Ссылка на звонок: сервис по адресу, свой значок и открытие в приложении сервиса, если оно есть.
struct MeetingLink {
    nonisolated enum Service: CaseIterable {
        case zoom, meet, teams, webex, facetime, telemost, whereby, jitsi, discord, goto

        /// Части адреса, по которым узнаём сервис.
        var hosts: [String] {
            switch self {
            case .zoom: ["zoom.us", "zoomgov.com"]
            case .meet: ["meet.google.com"]
            case .teams: ["teams.microsoft.com", "teams.live.com"]
            case .webex: ["webex.com"]
            case .facetime: ["facetime.apple.com"]
            case .telemost: ["telemost.yandex"]
            case .whereby: ["whereby.com"]
            case .jitsi: ["meet.jit.si", "jitsi"]
            case .discord: ["discord.gg", "discord.com"]
            case .goto: ["gotomeeting.com", "meet.goto.com", "goto.com/meeting"]
            }
        }

        var symbol: String {
            switch self {
            case .facetime: "video.fill"
            case .discord: "headphones"
            case .teams: "person.2.fill"
            case .telemost, .whereby, .jitsi: "video.circle.fill"
            default: "video.fill"
            }
        }
    }

    let url: URL
    let service: Service?

    init(_ url: URL) {
        self.url = url
        service = Self.service(url)
    }

    nonisolated static func service(_ u: URL) -> Service? {
        let host = (u.host() ?? "").lowercased()
        let full = host + u.path().lowercased()
        return Service.allCases.first { s in s.hosts.contains { full.contains($0) } }
    }

    nonisolated static func isMeeting(_ u: URL) -> Bool { service(u) != nil }

    /// Ссылка на звонок: из поля URL, места или заметок встречи.
    nonisolated static func find(in e: EKEvent) -> URL? {
        if let u = e.url, isMeeting(u) { return u }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in [e.location, e.notes].compactMap({ $0 }) {
            for m in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let u = m.url, isMeeting(u) { return u }
            }
        }
        return nil
    }

    var symbol: String { service?.symbol ?? "video.fill" }

    /// Адрес для приложения сервиса (если такое бывает), иначе nil.
    var nativeURL: URL? {
        guard let service, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch service {
        case .zoom:
            // /j/123456789?pwd=… → zoommtg://zoom.us/join?confno=123456789&pwd=…
            let parts = url.pathComponents
            guard let i = parts.firstIndex(of: "j"), i + 1 < parts.count else { return nil }
            var items = [URLQueryItem(name: "action", value: "join"), URLQueryItem(name: "confno", value: parts[i + 1])]
            if let pwd = c.queryItems?.first(where: { $0.name == "pwd" })?.value { items.append(URLQueryItem(name: "pwd", value: pwd)) }
            var z = URLComponents()
            z.scheme = "zoommtg"
            z.host = c.host
            z.path = "/join"
            z.queryItems = items
            return z.url
        case .teams:
            // https://teams.microsoft.com/l/meetup-join/… → msteams:/l/meetup-join/…
            return URL(string: "msteams:" + url.absoluteString.replacingOccurrences(of: "https://\(c.host ?? "")", with: ""))
        case .discord:
            c.scheme = "discord"
            return c.url
        default:
            return nil
        }
    }

    /// Открыть: в приложении сервиса, если оно стоит, иначе в браузере.
    func open() {
        if let n = nativeURL, NSWorkspace.shared.urlForApplication(toOpen: n) != nil {
            NSWorkspace.shared.open(n)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Календарь macOS: открыть встречу или день.
enum CalendarApp {
    static let bundleID = "com.apple.iCal"
    private static let log = Log.logger("Calendar")

    /// Встреча в Календаре; без идентификатора — её день.
    static func open(_ e: IslandEvent) {
        if let id = e.eventID?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(id)?method=show&options=more"),
           NSWorkspace.shared.open(url) {
            return
        }
        show(e.start)
    }

    /// День в Календаре: открыть приложение и перейти на дату (AppleScript, в фоне).
    static func show(_ day: Date) {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
        let c = Calendar(identifier: .gregorian)
        let y = c.component(.year, from: day), m = c.component(.month, from: day), d = c.component(.day, from: day)
        // Сначала 1-е число: иначе 31-е при смене месяца перескочит в следующий.
        let script = """
        tell application id "\(bundleID)"
            set t to current date
            set day of t to 1
            set year of t to \(y)
            set month of t to \(m)
            set day of t to \(d)
            set time of t to 12 * hours
            view calendar at t
        end tell
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { log.error("Календарь: не открылся день: \(error.localizedDescription, privacy: .public)") }
    }
}
