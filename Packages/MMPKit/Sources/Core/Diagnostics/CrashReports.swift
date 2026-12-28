import Foundation
import Observation

/// Согласие на отчёты. Пока человек не выбрал сам, без вопроса ничего не уходит.
public enum CrashConsent: String, CaseIterable, Identifiable {
    case always, ask, never
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .always: String(localized: "Всегда")
        case .ask: String(localized: "Спрашивать")
        case .never: String(localized: "Никогда")
        }
    }
}

/// Отчёты о падениях: найти файлы падений macOS, собрать отчёт без личного и отправить с согласия человека.
@Observable public final class CrashReports {
    nonisolated deinit {}
    public static let shared = CrashReports()

    // Служебные ключи: согласие и номер установки не попадают в экспорт настроек на другой Mac.
    static let consentKey = "internal.crash.consent"
    static let handledKey = "internal.crash.handled"
    static let installKey = "internal.crash.install"

    static let endpoint = URL(string: "https://crash.bot-dev.uz/v1/report")
    nonisolated static let limit = 3
    nonisolated static let days: Double = 7

    public var consent: CrashConsent {
        didSet {
            UserDefaults.standard.set(consent.rawValue, forKey: Self.consentKey)
            // Передумал — неотправленное тоже не уходит.
            if consent == .never { try? FileManager.default.removeItem(at: Self.outbox) }
        }
    }

    private init() {
        consent = UserDefaults.standard.string(forKey: Self.consentKey).flatMap(CrashConsent.init) ?? .ask
    }

    // MARK: Новые падения

    /// Падения, о которых ещё не спрашивали. `module` — модуль, на запуске которого программа упала в прошлый раз.
    public func pending(module: String?) async -> [CrashPayload] {
        guard consent != .never, let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let handled = Set(UserDefaults.standard.stringArray(forKey: Self.handledKey) ?? [])
        // Номер установки появляется только вместе с первым отчётом.
        let install = UserDefaults.standard.string(forKey: Self.installKey) ?? UUID().uuidString
        let found = await Task.detached(priority: .userInitiated) {
            Self.find(bundleID: bundleID, install: install, module: module, except: handled)
        }.value
        return found
    }

    /// Прошлый запуск оборвался, а файла падения ещё нет: macOS пишет его с задержкой.
    public nonisolated static var previousRunBroke: Bool {
        let last = Trail.shared.previous()
        return !last.isEmpty && last.last?.message != Trail.endMark
    }

    nonisolated static func find(bundleID: String, install: String, module: String?, except: Set<String>) -> [CrashPayload] {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        let since = Date().addingTimeInterval(-days * 86_400)
        let files = urls.filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix("My Mac Perfection") }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .filter { $0.1 > since }.sorted { $0.1 > $1.1 }
        guard !files.isEmpty else { return [] }
        let machine = Machine.current(), trail = Trail.shared.previous()
        var out: [CrashPayload] = []
        for (url, _) in files where out.count < limit {
            guard let raw = try? String(contentsOf: url, encoding: .utf8),
                  // Журнал и модуль относятся только к последнему падению.
                  let p = CrashPayload.parse(ips: raw, bundleID: bundleID, install: install, machine: machine,
                                             trail: out.isEmpty ? trail : [], module: out.isEmpty ? module : nil),
                  !except.contains(p.id) else { continue }
            out.append(p)
        }
        return out
    }

    /// Больше про эти падения не спрашивать.
    public func markHandled(_ list: [CrashPayload]) {
        let old = UserDefaults.standard.stringArray(forKey: Self.handledKey) ?? []
        UserDefaults.standard.set(Array((old + list.map(\.id)).suffix(50)), forKey: Self.handledKey)
    }

    // MARK: Отправка

    nonisolated static let outbox = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Log.subsystem, isDirectory: true).appendingPathComponent("crash-outbox", isDirectory: true)

    /// Человек согласился: отчёты ложатся в папку на отправку. Нет сети — уйдут при следующем запуске.
    @discardableResult
    public func send(_ list: [CrashPayload]) async -> Bool {
        if let install = list.first?.install { UserDefaults.standard.set(install, forKey: Self.installKey) }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.outbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for p in list {
            guard let data = try? JSONEncoder().encode(p) else { continue }
            try? data.write(to: Self.outbox.appendingPathComponent("\(p.id).json"), options: .atomic)
        }
        markHandled(list)
        return await flush()
    }

    /// Отправить всё, что лежит в папке. true — папка пуста.
    @discardableResult
    public func flush() async -> Bool {
        guard let endpoint = Self.endpoint else { return false }
        return await Task.detached(priority: .userInitiated) { await Self.drain(Self.outbox, to: endpoint) }.value
    }

    nonisolated static func drain(_ folder: URL, to endpoint: URL) async -> Bool {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]), !files.isEmpty else { return true }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 4
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var clean = true
        let started = Date()
        for f in files where f.pathExtension == "json" {
            // Отправка идёт до запуска модулей: плохая сеть не должна его держать.
            if Date().timeIntervalSince(started) > 4 { return false }
            let age = (try? f.resourceValues(forKeys: [.creationDateKey]).creationDate).map { Date().timeIntervalSince($0) } ?? 0
            guard age < days * 86_400, let body = try? Data(contentsOf: f) else { try? fm.removeItem(at: f); continue }
            var r = URLRequest(url: endpoint)
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("MyMacPerfection", forHTTPHeaderField: "User-Agent")
            let code = ((try? await session.upload(for: r, from: body))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            // Принят или отвергнут насовсем — убираем; нет сети, лимит или сбой сервера — попробуем потом.
            if (200..<300).contains(code) || ((400..<500).contains(code) && code != 429 && code != 408) {
                try? fm.removeItem(at: f)
            } else {
                clean = false
            }
        }
        return clean
    }
}
