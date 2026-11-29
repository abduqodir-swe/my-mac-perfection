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
    private(set) var sessions: [AgentSession] = []

    @ObservationIgnored var onChange: (() -> Void)?
    /// Агент ждёт ответа или закончил — строка под вырезом.
    @ObservationIgnored var onNotice: ((AgentNotice) -> Void)?

    @ObservationIgnored private let log: Logger
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fd: Int32 = -1
    @ObservationIgnored private var sweep: Timer?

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
        guard source == nil else { return }
        do { try AgentHooks.installScript() } catch {
            log.error("Агенты: скрипт хука не записан: \(error.localizedDescription, privacy: .public)")
        }
        fd = Darwin.open(AgentHooks.inbox.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.drain() } }
        let descriptor = fd
        s.setCancelHandler { close(descriptor) }
        s.resume()
        source = s
        // Пропавшие сессии (закрыли терминал без SessionEnd), «готово» гаснет через 8 с.
        sweep = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.cleanup() }
        }
        drain()
    }

    func stop() {
        source?.cancel()
        source = nil
        fd = -1
        sweep?.invalidate()
        sweep = nil
        sessions = []
    }

    // MARK: Входящие

    private func drain() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: AgentHooks.inbox, includingPropertiesForKeys: nil) else { return }
        let events = files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !events.isEmpty else { return }
        for url in events {
            defer { try? fm.removeItem(at: url) }
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            apply(obj)
        }
        onChange?()
    }

    private func apply(_ obj: [String: Any]) {
        guard let agent = AgentHooks.Agent(rawValue: obj["agent"] as? String ?? ""),
              let event = obj["event"] as? String else { return }
        let payload = obj["payload"] as? [String: Any] ?? [:]
        let sid = (payload["session_id"] as? String) ?? (payload["sessionId"] as? String) ?? "\(agent.rawValue)-default"
        let id = "\(agent.rawValue):\(sid)"
        let cwd = payload["cwd"] as? String
        let app = (obj["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let at = (obj["at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date()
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
        switch event {
        case "UserPromptSubmit":
            s.state = .working(tool: nil)
        case "PreToolUse", "PostToolUse":
            // После ответа на запрос разрешения инструмент выполняется — агент снова работает.
            s.state = .working(tool: Self.toolTitle(payload["tool_name"] as? String))
        case "PermissionRequest":
            let tool = Self.toolTitle(payload["tool_name"] as? String)
            s.state = .waiting(tool.map { String(localized: "Нужно разрешение: \($0)") } ?? String(localized: "Нужно разрешение"))
        case "Notification":
            let message = payload["message"] as? String ?? String(localized: "Ждёт ответа")
            // «Ждёт ввода» после окончания — не повод снова дёргать; разрешение — повод.
            if case .done = old, message.localizedCaseInsensitiveContains("waiting for your input") { return }
            s.state = .waiting(Self.translate(message))
        case "Stop":
            s.state = .done
        case "SessionStart":
            if sessions.contains(where: { $0.id == id }) { return }
            s.state = .done
            s.updated = .distantPast   // новая сессия не показывается, пока не начнёт работу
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
            case .working: now.timeIntervalSince(s.updated) > 600
            case .waiting: now.timeIntervalSince(s.updated) > 3600
            }
        }
        if sessions != before { onChange?() }
    }

    /// Самопроверка: событие как от хука.
    func debugEvent(_ agent: AgentHooks.Agent, _ event: String, tool: String? = nil, message: String? = nil) {
        var payload: [String: Any] = ["session_id": "debug-\(agent.rawValue)", "cwd": "/Users/me/Desktop/mymacperfection"]
        if let tool { payload["tool_name"] = tool }
        if let message { payload["message"] = message }
        apply(["agent": agent.rawValue, "event": event, "at": Date().timeIntervalSince1970,
               "app": "com.apple.Terminal", "payload": payload])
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
