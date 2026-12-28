import AppKit
import Core
import SwiftUI

/// Виджеты для разработчика: Git, GitHub, Docker, расход ИИ-агентов. Опрашивают только пока виджет выбран;
/// в сеть ходит только GitHub — через ваш `gh`.
enum DevWidgets {
    static let ids = ["dock.git", "dock.github", "dock.docker", "dock.ai"]

    static let git = GitState()
    static let github = GitHubState()
    static let docker = DockerState()
    static let ai = AIUsage()

    static func register() {
        let x = DockExtras.shared
        x.add(.init(id: "dock.git", title: "Git", symbol: "arrow.triangle.branch", tint: .orange, group: .developer,
                    cardSize: CGSize(width: 320, height: 240),
                    watch: { git.poll.set($0) },
                    face: {
                        guard let r = git.repo else {
                            return .init(symbol: "arrow.triangle.branch", tint: .orange, value: "Git", label: String(localized: "Выберите репозиторий"))
                        }
                        let n = git.files.count
                        return .init(symbol: "arrow.triangle.branch", tint: .orange,
                                     value: git.error != nil ? String(localized: "Не репозиторий") : (n == 0 ? String(localized: "Всё закоммичено") : String(localized: "Изменений: \(n)")),
                                     label: "\((r as NSString).lastPathComponent) · \(git.branch)", active: n > 0)
                    },
                    card: { AnyView(GitCard(s: git)) }))
        x.add(.init(id: "dock.github", title: "GitHub", symbol: "point.3.connected.trianglepath.dotted", tint: .purple, group: .developer,
                    cardSize: CGSize(width: 340, height: 230),
                    watch: { github.poll.set($0) },
                    face: {
                        .init(symbol: "point.3.connected.trianglepath.dotted", tint: github.tint, value: github.title, label: github.summary,
                              active: github.prs.contains { $0.checks == .pending })
                    },
                    card: { AnyView(GitHubCard(s: github)) }))
        x.add(.init(id: "dock.docker", title: String(localized: "Контейнеры"), symbol: "shippingbox.fill", tint: .blue, group: .developer,
                    cardSize: CGSize(width: 320, height: 220),
                    watch: { docker.poll.set($0) },
                    face: {
                        .init(symbol: "shippingbox.fill", tint: .blue,
                              value: docker.running ? String(localized: "Запущено: \(docker.containers.count)") : String(localized: "Docker выключен"),
                              label: docker.running ? (docker.containers.isEmpty ? String(localized: "Контейнеров нет") : docker.containers.map(\.name).joined(separator: " · "))
                                                    : String(localized: "Контейнеры"),
                              active: !docker.containers.isEmpty)
                    },
                    card: { AnyView(DockerCard(s: docker)) }))
        x.add(.init(id: "dock.ai", title: String(localized: "ИИ-агенты"), symbol: "sparkles", tint: .orange, group: .developer,
                    cardSize: CGSize(width: 320, height: 220),
                    watch: { ai.poll.set($0) },
                    face: { ai.face },
                    card: { AnyView(AICard(s: ai)) }))
    }

    static func unregister() {
        for id in ids { DockExtras.shared.remove(id) }
        git.poll.set(false); github.poll.set(false); docker.poll.set(false); ai.poll.set(false)
    }
}

// MARK: Общее

/// Запуск команд в фоне: свой PATH (Homebrew, Docker Desktop), таймаут, вывод строкой.
nonisolated enum Shell {
    static let path = "/opt/homebrew/bin:/usr/local/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static func find(_ name: String) -> String? {
        path.split(separator: ":").map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Код выхода и вывод (stdout; при ошибке — stderr).
    static func run(_ exe: String, _ args: [String], cwd: String? = nil, timeout: Double = 20) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let proc = p
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if proc.isRunning { proc.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let edata = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(data: data, encoding: .utf8) ?? ""
        return (p.terminationStatus, p.terminationStatus == 0 ? s : (String(data: edata, encoding: .utf8) ?? s))
    }
}

/// Опрос по таймеру, пока виджет на виду. Первый опрос — сразу, если прошлый был давнее срока:
/// Док то прячется, то показывается, и каждый показ не должен запускать команды заново.
final class Poller {
    nonisolated deinit {}
    private let interval: TimeInterval
    private let work: () -> Void
    private var timer: Timer?
    private var users = 0
    private var last = Date.distantPast

    init(every interval: TimeInterval, _ work: @escaping () -> Void) {
        self.interval = interval
        self.work = work
    }

    func set(_ on: Bool) {
        users = max(0, users + (on ? 1 : -1))
        if users > 0, timer == nil {
            if Date().timeIntervalSince(last) >= interval { run() }
            // Следующий опрос — в свой срок от прошлого.
            let fire = max(last.addingTimeInterval(interval), Date())
            let t = Timer(fire: fire, interval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.run() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if users == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    func now() { run() }

    private func run() {
        last = Date()
        work()
    }
}

private struct Hint: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .multilineTextAlignment(.center)
    }
}

// MARK: Git

@Observable final class GitState {
    nonisolated deinit {}
    struct File: Hashable { let code: String; let path: String }

    private(set) var repo: String? = UserDefaults.standard.string(forKey: "module.dock.git.repo")
    private(set) var branch = ""
    private(set) var ahead = 0
    private(set) var behind = 0
    private(set) var files: [File] = []
    private(set) var error: String?
    @ObservationIgnored lazy var poll = Poller(every: 20) { [weak self] in self?.refresh() }

    func choose() {
        DockExtras.shared.closeCard()
        NSApp.activate()
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = String(localized: "Выбрать")
        p.message = String(localized: "Папка репозитория Git")
        guard p.runModal() == .OK, let u = p.url else { return }
        repo = u.path
        UserDefaults.standard.set(u.path, forKey: "module.dock.git.repo")
        refresh()
    }

    func refresh() {
        guard let repo, let git = Shell.find("git") else { return }
        Task {
            let (code, out) = await Task.detached { Shell.run(git, ["-C", repo, "status", "--porcelain=v1", "-b"]) }.value
            guard code == 0 else { error = out; files = []; branch = ""; return }
            error = nil
            var lines = out.split(separator: "\n").map(String.init)
            if let head = lines.first, head.hasPrefix("## ") {
                lines.removeFirst()
                let h = String(head.dropFirst(3))
                branch = String(h.split(separator: ".").first ?? Substring(h)).replacingOccurrences(of: "No commits yet on ", with: "")
                ahead = Self.number(in: h, after: "ahead ")
                behind = Self.number(in: h, after: "behind ")
            }
            files = lines.map { File(code: String($0.prefix(2)).trimmingCharacters(in: .whitespaces), path: String($0.dropFirst(3))) }
        }
    }

    private static func number(in s: String, after key: String) -> Int {
        guard let r = s.range(of: key) else { return 0 }
        return Int(s[r.upperBound...].prefix { $0.isNumber }) ?? 0
    }

    func openTerminal() {
        guard let repo else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: repo)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
        DockExtras.shared.closeCard()
    }
}

private struct GitCard: View {
    let s: GitState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let repo = s.repo {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.orange)
                    Text(s.branch.isEmpty ? (repo as NSString).lastPathComponent : s.branch).font(.system(size: 14, weight: .semibold))
                    if s.ahead > 0 { Text("↑\(s.ahead)").foregroundStyle(.green) }
                    if s.behind > 0 { Text("↓\(s.behind)").foregroundStyle(.orange) }
                    Spacer()
                    Text((repo as NSString).abbreviatingWithTildeInPath).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                }
                if let e = s.error {
                    Text(e).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3)
                } else if s.files.isEmpty {
                    Hint(text: String(localized: "Всё закоммичено"))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(s.files, id: \.self) { f in
                                HStack(spacing: 8) {
                                    Text(f.code).font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(f.code.contains("?") ? .gray : (f.code.contains("D") ? .red : (f.code.contains("A") ? .green : .orange)))
                                        .frame(width: 22, alignment: .leading)
                                    Text(f.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    Button(String(localized: "Другой…")) { s.choose() }.buttonStyle(.secondary)
                    Spacer()
                    Button("Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: repo)); DockExtras.shared.closeCard() }.buttonStyle(.secondary)
                    Button(String(localized: "Терминал")) { s.openTerminal() }.buttonStyle(.primary).fixedSize()
                }
            } else {
                Hint(text: String(localized: "Покажу, что в репозитории не закоммичено, и на какой вы ветке."))
                Button(String(localized: "Выбрать репозиторий…")) { s.choose() }.buttonStyle(.primary)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: GitHub

@Observable final class GitHubState {
    nonisolated deinit {}
    enum Checks: String { case success, failure, pending, none }
    struct PR: Identifiable, Hashable {
        let id: String
        let number: Int
        let title: String
        let repo: String
        let url: URL?
        let checks: Checks
        let draft: Bool
    }

    private(set) var prs: [PR] = []
    private(set) var error: String?
    private(set) var loaded = false
    @ObservationIgnored lazy var poll = Poller(every: 180) { [weak self] in self?.refresh() }

    nonisolated static let query = """
    query { viewer { pullRequests(states: OPEN, first: 20, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes {
      id number title url isDraft repository { nameWithOwner }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } } } } }
    """

    func refresh() {
        guard let gh = Shell.find("gh") else { error = String(localized: "Нужен GitHub CLI: brew install gh"); loaded = true; return }
        Task {
            let (code, out) = await Task.detached { Shell.run(gh, ["api", "graphql", "-f", "query=\(Self.query)"], timeout: 30) }.value
            loaded = true
            guard code == 0, let d = out.data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let nodes = ((((j["data"] as? [String: Any])?["viewer"] as? [String: Any])?["pullRequests"] as? [String: Any])?["nodes"] as? [[String: Any]]) else {
                error = out.contains("auth") ? String(localized: "Войдите в gh: gh auth login") : String(localized: "GitHub не ответил")
                return
            }
            error = nil
            prs = nodes.map { n in
                let state = ((((n["commits"] as? [String: Any])?["nodes"] as? [[String: Any]])?.first?["commit"] as? [String: Any])?["statusCheckRollup"] as? [String: Any])?["state"] as? String
                let checks: Checks = switch state {
                case "SUCCESS": .success
                case "FAILURE", "ERROR": .failure
                case "PENDING", "EXPECTED": .pending
                default: .none
                }
                return PR(id: n["id"] as? String ?? UUID().uuidString, number: n["number"] as? Int ?? 0, title: n["title"] as? String ?? "",
                          repo: (n["repository"] as? [String: Any])?["nameWithOwner"] as? String ?? "",
                          url: (n["url"] as? String).flatMap(URL.init(string:)), checks: checks, draft: n["isDraft"] as? Bool ?? false)
            }
        }
    }

    var title: String {
        if error != nil { return "GitHub" }
        return loaded ? String(localized: "PR: \(prs.count)") : "GitHub"
    }

    var summary: String {
        if let error { return error }
        if !loaded { return String(localized: "Загрузка…") }
        if prs.isEmpty { return String(localized: "Открытых нет") }
        let failed = prs.filter { $0.checks == .failure }.count
        if failed > 0 { return String(localized: "Не прошли проверки: \(failed)") }
        if prs.contains(where: { $0.checks == .pending }) { return String(localized: "Проверки идут") }
        return String(localized: "Проверки прошли")
    }

    var tint: Color {
        if prs.contains(where: { $0.checks == .failure }) { return .red }
        if prs.contains(where: { $0.checks == .pending }) { return .yellow }
        return .purple
    }
}

private struct GitHubCard: View {
    let s: GitHubState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let e = s.error, s.prs.isEmpty {
                Hint(text: e)
            } else if s.prs.isEmpty {
                Hint(text: s.loaded ? String(localized: "Ваших открытых PR нет") : String(localized: "Загрузка…"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(s.prs) { pr in
                            Button {
                                if let u = pr.url { NSWorkspace.shared.open(u) }
                                DockExtras.shared.closeCard()
                            } label: {
                                HStack(spacing: 8) {
                                    icon(pr.checks).frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(pr.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                        Text("\(pr.repo) #\(pr.number)\(pr.draft ? " · " + String(localized: "черновик") : "")")
                                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(String(localized: "Обновить")) { s.refresh() }.buttonStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func icon(_ c: GitHubState.Checks) -> some View {
        switch c {
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .pending: Image(systemName: "circle.dotted").foregroundStyle(.yellow)
        case .none: Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }
}

// MARK: Docker

@Observable final class DockerState {
    nonisolated deinit {}
    struct Container: Hashable { let name: String; let image: String; let status: String }

    private(set) var containers: [Container] = []
    private(set) var running = false
    private(set) var installed = Shell.find("docker") != nil
    @ObservationIgnored lazy var poll = Poller(every: 15) { [weak self] in self?.refresh() }

    func refresh() {
        guard let docker = Shell.find("docker") else { installed = false; return }
        Task {
            let (code, out) = await Task.detached { Shell.run(docker, ["ps", "--format", "{{.Names}}\t{{.Image}}\t{{.Status}}"], timeout: 10) }.value
            running = code == 0
            containers = code == 0 ? out.split(separator: "\n").compactMap { l in
                let p = l.split(separator: "\t").map(String.init)
                return p.count >= 3 ? Container(name: p[0], image: p[1], status: p[2]) : nil
            } : []
        }
    }

    func stop(_ c: Container) {
        guard let docker = Shell.find("docker") else { return }
        Task {
            _ = await Task.detached { Shell.run(docker, ["stop", c.name], timeout: 30) }.value
            refresh()
        }
    }
}

private struct DockerCard: View {
    let s: DockerState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !s.installed {
                Hint(text: String(localized: "Docker не установлен"))
            } else if !s.running {
                Hint(text: String(localized: "Docker не запущен"))
                Button(String(localized: "Открыть Docker")) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Docker.app"))
                    DockExtras.shared.closeCard()
                }
                .buttonStyle(.primary).frame(maxWidth: .infinity)
            } else if s.containers.isEmpty {
                Hint(text: String(localized: "Запущенных контейнеров нет"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(s.containers, id: \.self) { c in
                            HStack(spacing: 8) {
                                Circle().fill(Color.green).frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    Text("\(c.image) · \(c.status)").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Button { s.stop(c) } label: { Image(systemName: "stop.fill") }
                                    .buttonStyle(.plain).help(String(localized: "Остановить"))
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: ИИ-агенты

/// Расход Claude Code (токены в текущем пятичасовом окне и за день) — из того, что Claude Code хранит на этом Mac
/// (~/.claude/projects). Читаются только счётчики токенов и время, не тексты. Codex — если в его журналах есть лимиты.
@Observable final class AIUsage {
    nonisolated deinit {}
    struct Block: Equatable {
        var tokens = 0
        var input = 0, output = 0, cacheWrite = 0, cacheRead = 0
        var messages = 0
        var start: Date?
        var end: Date?
        var today = 0
    }

    struct Limit: Equatable { let percent: Double; let resets: Date? }

    private(set) var claude: Block?
    private(set) var codex: Limit?
    private(set) var loaded = false
    @ObservationIgnored lazy var poll = Poller(every: 60) { [weak self] in self?.refresh() }

    @ObservationIgnored private var running = false
    @ObservationIgnored private var codexAt = Date.distantPast

    func refresh() {
        guard !running else { return }
        running = true
        // Codex меняется редко, а распаковка его журналов дорогая — раз в 10 мин.
        let wantCodex = Date().timeIntervalSince(codexAt) > 600
        Task {
            let (b, c) = await Task.detached { (Self.readClaude(), wantCodex ? Self.readCodex() : nil) }.value
            claude = b
            if wantCodex { codex = c; codexAt = Date() }
            loaded = true
            running = false
        }
    }

    var face: DockExtras.Face {
        if let c = codex, claude == nil {
            return .init(symbol: "sparkles", tint: .green, value: "\(Int(c.percent))%", label: "Codex", progress: c.percent / 100)
        }
        guard let b = claude, let end = b.end, end > Date() else {
            return .init(symbol: "sparkles", tint: .orange, value: String(localized: "ИИ-агенты"),
                         label: loaded ? String(localized: "Окно не начато") : String(localized: "Загрузка…"))
        }
        return .init(symbol: "sparkles", tint: .orange, value: Self.tokens(b.tokens),
                     label: String(localized: "Claude · сброс \(Self.left(end))"), progress: Self.windowShare(b), active: true)
    }

    /// Доля прошедшего времени окна.
    static func windowShare(_ b: Block) -> Double? {
        guard let s = b.start, let e = b.end else { return nil }
        return min(max(Date().timeIntervalSince(s) / e.timeIntervalSince(s), 0), 1)
    }

    static func tokens(_ n: Int) -> String {
        switch n {
        case 1_000_000...: String(format: "%.1fM", Double(n) / 1_000_000)
        case 1_000...: String(format: "%.0fK", Double(n) / 1_000)
        default: "\(n)"
        }
    }

    static func left(_ end: Date) -> String {
        let m = max(0, Int(end.timeIntervalSinceNow / 60))
        return m >= 60 ? String(localized: "через \(m / 60) ч \(m % 60) мин") : String(localized: "через \(m) мин")
    }

    nonisolated static func readClaude() -> Block? {
        let msgs = ClaudeLog.shared.messages(since: Date().addingTimeInterval(-24 * 3600))
        guard !msgs.isEmpty else { return nil }
        // Окна по 5 ч: начинаются с часа первого сообщения после конца прошлого окна.
        var b = Block()
        var start: Date?
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: Date())
        for m in msgs {
            if m.at >= dayStart { b.today += m.input + m.output + m.cacheWrite }
            if start == nil || m.at >= start!.addingTimeInterval(5 * 3600) {
                start = cal.dateInterval(of: .hour, for: m.at)?.start ?? m.at
                b.input = 0; b.output = 0; b.cacheWrite = 0; b.cacheRead = 0; b.messages = 0
            }
            b.input += m.input; b.output += m.output; b.cacheWrite += m.cacheWrite; b.cacheRead += m.cacheRead; b.messages += 1
        }
        b.start = start
        b.end = start?.addingTimeInterval(5 * 3600)
        b.tokens = b.input + b.output + b.cacheWrite
        return b
    }

    nonisolated static func readCodex() -> Limit? {
        let root = NSHomeDirectory() + "/.codex/sessions"
        guard let e = FileManager.default.enumerator(atPath: root) else { return nil }
        let files = (e.allObjects as? [String] ?? []).filter { $0.hasSuffix(".jsonl") || $0.hasSuffix(".jsonl.zst") }.sorted().suffix(3).reversed()
        for f in files {
            let path = root + "/" + f
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let mod = attrs[.modificationDate] as? Date, mod > Date().addingTimeInterval(-7 * 86400) else { continue }
            var text = ""
            if f.hasSuffix(".zst") {
                guard let z = Shell.find("zstd") else { continue }
                text = Shell.run(z, ["-dc", path], timeout: 10).1
            } else {
                text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            }
            for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
                guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
                      let rl = find("rate_limits", in: j) as? [String: Any],
                      let p = rl["primary"] as? [String: Any], let used = (p["used_percent"] as? NSNumber)?.doubleValue else { continue }
                var resets: Date?
                if let s = (p["resets_in_seconds"] as? NSNumber)?.doubleValue { resets = mod.addingTimeInterval(s) }
                if let a = (p["resets_at"] as? NSNumber)?.doubleValue { resets = Date(timeIntervalSince1970: a) }
                return Limit(percent: used, resets: resets)
            }
        }
        return nil
    }

    nonisolated private static func find(_ key: String, in o: Any) -> Any? {
        if let d = o as? [String: Any] {
            if let v = d[key] { return v }
            for v in d.values { if let r = find(key, in: v) { return r } }
        } else if let a = o as? [Any] {
            for v in a { if let r = find(key, in: v) { return r } }
        }
        return nil
    }
}

private struct AICard: View {
    let s: AIUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let b = s.claude, let end = b.end {
                HStack(alignment: .firstTextBaseline) {
                    Text("Claude Code").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(end > Date() ? String(localized: "сброс \(AIUsage.left(end))") : String(localized: "окно закрыто"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if end > Date() {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(AIUsage.tokens(b.tokens)).font(.system(size: 28, weight: .semibold, design: .rounded))
                        Text(String(localized: "токенов в окне · сообщений \(b.messages)")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Meter(AIUsage.windowShare(b) ?? 0, tint: .orange)
                    Text(String(localized: "Ввод \(AIUsage.tokens(b.input)) · ответ \(AIUsage.tokens(b.output)) · кеш \(AIUsage.tokens(b.cacheWrite)) запись, \(AIUsage.tokens(b.cacheRead)) чтение"))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text(String(localized: "Сегодня: \(AIUsage.tokens(b.today))")).font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text(s.loaded ? String(localized: "Claude Code сегодня не запускался") : String(localized: "Загрузка…"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if let c = s.codex {
                Divider()
                HStack {
                    Text("Codex").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(Int(c.percent))%").monospacedDigit()
                }
                Meter(c.percent / 100, tint: .green)
                if let r = c.resets, r > Date() {
                    Text(String(localized: "сброс \(AIUsage.left(r))")).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text(String(localized: "Только счётчики токенов из файлов агентов на этом Mac — без текстов и входа."))
                .font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }
}

/// Журналы Claude Code (~/.claude/projects/**/*.jsonl), прочитанные по кусочкам: каждый файл дочитывается
/// с места, где остановились в прошлый раз, а из строки достаются только время, номер сообщения и счётчики
/// токенов (простым поиском, без разбора всего JSON: строки бывают в мегабайты).
nonisolated final class ClaudeLog: @unchecked Sendable {
    static let shared = ClaudeLog()

    struct Message { let at: Date; let input, output, cacheWrite, cacheRead: Int }

    private struct FileState { var offset: UInt64 = 0; var messages: [Message] = [] }

    private let lock = NSLock()
    private var files: [String: FileState] = [:]
    private var seen = Set<String>()

    func messages(since: Date) -> [Message] {
        lock.lock(); defer { lock.unlock() }
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects")
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var alive = Set<String>()
        for case let u as URL in e where u.pathExtension == "jsonl" {
            guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let mod = v.contentModificationDate, mod > since else { continue }
            alive.insert(u.path)
            var st = files[u.path] ?? FileState()
            let size = UInt64(v.fileSize ?? 0)
            if size < st.offset { st = FileState() }   // файл переписан
            if size > st.offset { read(u, into: &st) }
            st.messages.removeAll { $0.at < since }
            files[u.path] = st
        }
        for k in files.keys where !alive.contains(k) { files[k] = nil }
        return files.values.flatMap(\.messages).sorted { $0.at < $1.at }
    }

    private func read(_ u: URL, into st: inout FileState) {
        guard let h = try? FileHandle(forReadingFrom: u) else { return }
        defer { try? h.close() }
        try? h.seek(toOffset: st.offset)
        guard let data = try? h.readToEnd(), !data.isEmpty else { return }
        // Дочитываем только до последнего перевода строки: хвост ещё пишется.
        guard let lastNL = data.lastIndex(of: 0x0A) else { return }
        let chunk = data[data.startIndex...lastNL]
        st.offset += UInt64(chunk.count)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let marker = Data("\"usage\":{\"input_tokens\"".utf8)
        for lineData in chunk.split(separator: 0x0A) where lineData.range(of: marker) != nil {
            guard let line = String(data: lineData, encoding: .utf8),
                  let u = line.range(of: "\"usage\":{\"input_tokens\"") else { continue }
            let usage = line[u.lowerBound...].prefix(800)
            guard let ts = Self.string(after: "\"timestamp\":\"", in: line).flatMap({ iso.date(from: String($0)) }) else { continue }
            let id = (Self.string(after: "\"id\":\"msg_", in: line).map(String.init) ?? "")
                + (Self.string(after: "\"requestId\":\"", in: line).map(String.init) ?? "")
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            st.messages.append(Message(at: ts,
                                       input: Self.int(after: "\"input_tokens\":", in: usage),
                                       output: Self.int(after: "\"output_tokens\":", in: usage),
                                       cacheWrite: Self.int(after: "\"cache_creation_input_tokens\":", in: usage),
                                       cacheRead: Self.int(after: "\"cache_read_input_tokens\":", in: usage)))
        }
    }

    private static func string(after key: String, in s: some StringProtocol) -> Substring? {
        guard let r = s.range(of: key) else { return nil }
        let rest = s[r.upperBound...]
        return Substring(rest.prefix { $0 != "\"" })
    }

    private static func int(after key: String, in s: Substring) -> Int {
        guard let r = s.range(of: key) else { return 0 }
        return Int(s[r.upperBound...].prefix { $0.isNumber }) ?? 0
    }
}
