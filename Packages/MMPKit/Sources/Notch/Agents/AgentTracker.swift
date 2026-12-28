import AppKit
import os

/// Сессия AI-агента (Claude Code или Codex).
struct AgentSession: Identifiable, Equatable {
    enum State: Equatable {
        case working(tool: String?)
        case waiting(String)
        case done
    }

    let id: String
    let agent: AgentHooks.Agent
    var project: String
    var state: State
    /// Приложение, где идёт сессия (терминал, редактор, Claude), — для «Открыть».
    var appBundle: String?
    var updated: Date
    /// Идёт инструмент (PreToolUse без PostToolUse) — долгая сборка не «зависание».
    var inTool = false

    var name: String { agent.title }
}

/// Уведомление агента для строки под вырезом.
struct AgentNotice: Equatable {
    let session: AgentSession
    let waiting: Bool
    let message: String?
}

/// Трекер агентов: хуки кладут события файлами во «входящие» (`AgentHooks.inbox`), трекер их забирает
/// и ведёт состояние сессий: думает → ждёт ответа → готово.
@Observable final class AgentTracker {
    nonisolated deinit {}
    private(set) var sessions: [AgentSession] = []

    @ObservationIgnored var onChange: (() -> Void)?
    /// Агент ждёт ответа или закончил — строка под вырезом.
    @ObservationIgnored var onNotice: ((AgentNotice) -> Void)?

    @ObservationIgnored private let log: Logger
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fd: Int32 = -1
    @ObservationIgnored private var sweep: Timer?
    /// Чтение входящих идёт в фоне; новое событие во время чтения — ещё один проход.
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var drainAgain = false
    /// Растёт при каждом stop(): результаты старого чтения отбрасываются.
    @ObservationIgnored private var generation = 0

    static let waitKey = "module.notch.agents.wait"
    static let doneKey = "module.notch.agents.done"

    init(log: Logger) {
        self.log = log
        UserDefaults.standard.register(defaults: [Self.waitKey: true, Self.doneKey: true])
    }

    var working: [AgentSession] { sessions.filter { if case .working = $0.state { true } else { false } } }
    var waiting: [AgentSession] { sessions.filter { if case .waiting = $0.state { true } else { false } } }
    /// Что показывать в покое: ждущие важнее думающих, думающие — недавно закончивших.
    var headline: AgentSession? {
        waiting.max { $0.updated < $1.updated } ?? working.max { $0.updated < $1.updated }
            ?? sessions.filter { $0.state == .done }.max { $0.updated < $1.updated }
    }

    func start() {
        guard sweep == nil else { return }
        // Скрипт обновляем, только если хуки подключены: после «Отключить» он не нужен.
        if AgentHooks.anyReferencesScript {
            do { try AgentHooks.installScript() } catch {
                log.error("Агенты: скрипт хука не записан: \(error.localizedDescription, privacy: .public)")
            }
        }
        AgentHooks.markRunning(true)
        // Пропавшие сессии (закрыли терминал без SessionEnd), «готово» гаснет через 8 с.
        // Заодно: папку «входящих» создали или пересоздали — следить за новой.
        sweep = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cleanup()
                self?.rewatch()
            }
        }
        watch()
        drain()
    }

    func stop() {
        unwatch()
        sweep?.invalidate()
        sweep = nil
        generation += 1
        sessions = []
        AgentHooks.markRunning(false)
    }

    // MARK: Входящие

    private func watch() {
        guard source == nil else { return }
        fd = Darwin.open(AgentHooks.inbox.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.drain() } }
        let descriptor = fd
        s.setCancelHandler { close(descriptor) }
        s.resume()
        source = s
    }

    private func unwatch() {
        source?.cancel()
        source = nil
        fd = -1
    }

    /// Следим за той же папкой, что лежит по пути? Нет — переоткрыть (или дождаться, пока появится).
    private func rewatch() {
        if source != nil {
            var watched = stat(), current = stat()
            let same = fstat(fd, &watched) == 0 && stat(AgentHooks.inbox.path, &current) == 0
                && watched.st_ino == current.st_ino && watched.st_dev == current.st_dev
            if same { return }
            unwatch()
        }
        watch()
        if source != nil { drain() }
    }

    private func drain() {
        guard sweep != nil else { return }
        if draining { drainAgain = true; return }
        draining = true
        let gen = generation
        Task.detached(priority: .utility) { [weak self] in
            let events = Self.collect()
            await MainActor.run {
                guard let self else { return }
                self.draining = false
                if gen == self.generation, !events.isEmpty {
                    let before = self.summary
                    for e in events { self.apply(e) }
                    // Пачка PreToolUse/PostToolUse обычно ничего видимого не меняет — остров не дёргаем.
                    if self.summary != before { self.onChange?() }
                }
                if self.drainAgain {
                    self.drainAgain = false
                    self.drain()
                }
            }
        }
    }

    /// Событие из файла — только нужные поля (переносится с фонового потока).
    nonisolated struct Event: Sendable {
        var agent: String
        var event: String
        var at: Double?
        var app: String?
        var session: String?
        var cwd: String?
        var tool: String?
        var message: String?

        nonisolated init(_ obj: [String: Any]) {
            let payload = obj["payload"] as? [String: Any] ?? [:]
            agent = obj["agent"] as? String ?? ""
            event = obj["event"] as? String ?? ""
            at = (obj["at"] as? NSNumber)?.doubleValue
            app = obj["app"] as? String
            session = (payload["session_id"] as? String) ?? (payload["sessionId"] as? String)
            cwd = payload["cwd"] as? String
            tool = payload["tool_name"] as? String
            message = payload["message"] as? String
        }
    }

    /// Забрать файлы входящих (в фоне): по порядку появления, старше 10 минут — удалить не читая.
    nonisolated private static func collect() -> [Event] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: AgentHooks.inbox, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        let now = Date().timeIntervalSince1970
        // Имя файла — «<секунды>.<pid>.json»; брошенные «.<секунды>.<pid>.tmp» тоже чистим.
        func stamp(_ url: URL) -> Double? {
            let name = url.lastPathComponent.hasPrefix(".") ? String(url.lastPathComponent.dropFirst()) : url.lastPathComponent
            return name.split(separator: ".").first.flatMap { Double($0) }
        }
        for url in files where url.pathExtension == "tmp" {
            if let t = stamp(url), now - t > 600 { try? fm.removeItem(at: url) }
        }
        func created(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        }
        let jsons = files.filter { $0.pathExtension == "json" }
            .map { (url: $0, created: created($0)) }
            .sorted { ($0.created, $0.url.lastPathComponent) < ($1.created, $1.url.lastPathComponent) }
        var events: [Event] = []
        for (url, _) in jsons {
            defer { try? fm.removeItem(at: url) }
            if let t = stamp(url), now - t > 600 { continue }
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            events.append(Event(obj))
        }
        return events
    }

    private func apply(_ e: Event) {
        guard let agent = AgentHooks.Agent(rawValue: e.agent) else { return }
        let event = e.event
        let sid = e.session ?? "\(agent.rawValue)-default"
        let id = "\(agent.rawValue):\(sid)"
        let cwd = e.cwd
        let app = e.app.flatMap { $0.isEmpty ? nil : $0 }
        let at = e.at.map { Date(timeIntervalSince1970: $0) } ?? Date()
        // Старые события (приложение было закрыто) не будим: только последние 10 минут.
        guard Date().timeIntervalSince(at) < 600 else { return }

        if event == "SessionEnd" {
            sessions.removeAll { $0.id == id }
            return
        }
        var s = sessions.first { $0.id == id } ?? AgentSession(
            id: id, agent: agent, project: cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? agent.title,
            state: .done, appBundle: app, updated: at)
        if let cwd { s.project = URL(fileURLWithPath: cwd).lastPathComponent }
        if let app { s.appBundle = app }
        s.updated = at
        let old = s.state
        s.inTool = event == "PreToolUse"
        switch event {
        case "UserPromptSubmit":
            s.state = .working(tool: nil)
        case "PreToolUse", "PostToolUse":
            // После ответа на запрос разрешения инструмент выполняется — агент снова работает.
            s.state = .working(tool: Self.toolTitle(e.tool))
        case "PermissionRequest":
            let tool = Self.toolTitle(e.tool)
            s.state = .waiting(tool.map { String(localized: "Нужно разрешение: \($0)") } ?? String(localized: "Нужно разрешение"))
        case "Notification":
            let message = e.message ?? String(localized: "Ждёт ответа")
            // «Ждёт ввода» после окончания — не повод снова дёргать; разрешение — повод.
            if case .done = old, message.localizedCaseInsensitiveContains("waiting for your input") { return }
            s.state = .waiting(Self.translate(message))
        case "Stop":
            s.state = .done
        // SessionStart сессию не заводит: до первой работы её не видно (иначе мелькает «готово»).
        default:
            return
        }
        if let i = sessions.firstIndex(where: { $0.id == id }) { sessions[i] = s } else { sessions.append(s) }
        notify(s, from: old)
    }

    private func notify(_ s: AgentSession, from old: AgentSession.State) {
        switch s.state {
        case .waiting(let message) where old != s.state:
            log.info("Агенты: \(s.agent.rawValue, privacy: .public) ждёт ответа")
            if UserDefaults.standard.bool(forKey: Self.waitKey) {
                onNotice?(AgentNotice(session: s, waiting: true, message: message))
            }
        case .done where old != .done:
            log.info("Агенты: \(s.agent.rawValue, privacy: .public) закончил")
            if UserDefaults.standard.bool(forKey: Self.doneKey) {
                onNotice?(AgentNotice(session: s, waiting: false, message: nil))
            }
        default: break
        }
    }

    private func cleanup() {
        let now = Date()
        let before = sessions
        sessions.removeAll { s in
            switch s.state {
            case .done: now.timeIntervalSince(s.updated) > 8
            // Прерванный агент не шлёт Stop: «думает» без событий гаснет через 90 с,
            // во время инструмента (долгая сборка) — через 10 минут.
            case .working: now.timeIntervalSince(s.updated) > (s.inTool ? 600 : 90)
            case .waiting: now.timeIntervalSince(s.updated) > 3600
            }
        }
        if sessions != before, summary != Self.summary(of: before) { onChange?() }
    }

    /// То, что видно острову: главная сессия (без времени и флага инструмента) и число ждущих и думающих.
    private struct Summary: Equatable {
        var id: String?
        var state: AgentSession.State?
        var project: String?
        var app: String?
        var waiting = 0
        var working = 0
    }

    private var summary: Summary { Self.summary(of: sessions) }

    private static func summary(of list: [AgentSession]) -> Summary {
        func isWaiting(_ s: AgentSession) -> Bool { if case .waiting = s.state { true } else { false } }
        func isWorking(_ s: AgentSession) -> Bool { if case .working = s.state { true } else { false } }
        let waiting = list.filter(isWaiting)
        let working = list.filter(isWorking)
        // Как `headline`: ждущие важнее думающих, думающие — закончивших.
        let head = waiting.max { $0.updated < $1.updated } ?? working.max { $0.updated < $1.updated }
            ?? list.filter { $0.state == .done }.max { $0.updated < $1.updated }
        return Summary(id: head?.id, state: head?.state, project: head?.project, app: head?.appBundle,
                       waiting: waiting.count, working: working.count)
    }

    /// Самопроверка: событие как от хука.
    func debugEvent(_ agent: AgentHooks.Agent, _ event: String, tool: String? = nil, message: String? = nil) {
        var payload: [String: Any] = ["session_id": "debug-\(agent.rawValue)", "cwd": "/Users/me/Desktop/mymacperfection"]
        if let tool { payload["tool_name"] = tool }
        if let message { payload["message"] = message }
        apply(Event(["agent": agent.rawValue, "event": event, "at": Date().timeIntervalSince1970,
                     "app": "com.apple.Terminal", "payload": payload]))
        onChange?()
    }

    // MARK: Тексты

    static func toolTitle(_ name: String?) -> String? {
        guard let name else { return nil }
        let map = ["Bash": String(localized: "терминал"), "Edit": String(localized: "правка"), "Write": String(localized: "запись файла"), "Read": String(localized: "чтение"), "Grep": String(localized: "поиск"),
                   "Glob": String(localized: "поиск файлов"), "WebFetch": String(localized: "веб"), "WebSearch": String(localized: "поиск в сети"), "Task": String(localized: "агент"),
                   "Agent": String(localized: "агент"), "MultiEdit": String(localized: "правка"), "NotebookEdit": String(localized: "ноутбук"), "shell": String(localized: "терминал"),
                   "apply_patch": String(localized: "правка")]
        if let t = map[name] { return t }
        if name.hasPrefix("mcp__") { return name.split(separator: "__").dropFirst().first.map(String.init) }
        return name
    }

    /// Системные фразы агентов — по-русски.
    static func translate(_ m: String) -> String {
        if m.localizedCaseInsensitiveContains("needs your permission to use") {
            let tool = m.components(separatedBy: "permission to use").last?.trimmingCharacters(in: .whitespaces)
            let title = toolTitle(tool) ?? tool ?? ""
            return String(localized: "Нужно разрешение: \(title)")
        }
        if m.localizedCaseInsensitiveContains("waiting for your input") { return String(localized: "Ждёт ответа") }
        if m.localizedCaseInsensitiveContains("needs your attention") { return String(localized: "Ждёт ответа") }
        return m
    }

    /// Открыть приложение, где идёт сессия.
    static func open(_ s: AgentSession) {
        if let id = s.appBundle, let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            app.activate()
        } else if let id = s.appBundle, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}
