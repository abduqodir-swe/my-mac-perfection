import Foundation

/// Найденное обновление.
nonisolated struct AppUpdate: Identifiable, Sendable, Hashable {
    enum Source: String, Sendable { case brewFormula, brewCask, sparkle, appStore }

    let source: Source
    /// Имя для показа (приложение, формула или программа Homebrew).
    let name: String
    /// Для Homebrew — имя пакета, для Sparkle и App Store — идентификатор приложения.
    let key: String
    let installed: String
    let available: String
    /// Пакет приложения (если есть) — значок.
    let appURL: URL?
    /// Что нового (страница или текст ленты).
    let notesURL: URL?
    /// Sparkle: файл обновления и его подпись.
    let downloadURL: URL?
    let signature: String?
    let length: Int64?
    var id: String { source.rawValue + ":" + key }
}

/// Homebrew: путь к brew и его команды. Без автообновления самого brew, если не просили.
nonisolated enum Brew {
    static var path: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var env: [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        e["HOMEBREW_NO_ENV_HINTS"] = "1"
        e["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        e["NONINTERACTIVE"] = "1"
        // Приложение запущено не из терминала — PATH короткий.
        e["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return e
    }

    /// Устаревшие формулы и программы (по данным, которые brew уже знает; свежие — после `brew update`).
    static func outdated() -> [AppUpdate] {
        guard let brew = path, let d = Proc.run(brew, ["outdated", "--json=v2"], timeout: 120, env: env),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        var out: [AppUpdate] = []
        for f in j["formulae"] as? [[String: Any]] ?? [] {
            guard let name = f["name"] as? String else { continue }
            if (f["pinned"] as? Bool) == true { continue }
            out.append(AppUpdate(source: .brewFormula, name: name, key: name,
                                 installed: (f["installed_versions"] as? [String])?.last ?? "?", available: f["current_version"] as? String ?? "?",
                                 appURL: nil, notesURL: URL(string: "https://formulae.brew.sh/formula/\(name)"),
                                 downloadURL: nil, signature: nil, length: nil))
        }
        for c in j["casks"] as? [[String: Any]] ?? [] {
            guard let name = c["name"] as? String else { continue }
            out.append(AppUpdate(source: .brewCask, name: name, key: name,
                                 installed: (c["installed_versions"] as? [String])?.last ?? "?", available: c["current_version"] as? String ?? "?",
                                 appURL: nil, notesURL: URL(string: "https://formulae.brew.sh/cask/\(name)"),
                                 downloadURL: nil, signature: nil, length: nil))
        }
        return out
    }

    /// Какие приложения поставлены программами Homebrew: имя .app → программа.
    /// `autoUpdates` — программы, которые обновляются сами (`auto_updates`): `brew outdated` их не показывает.
    static func caskApps() -> (apps: [String: String], autoUpdates: Set<String>) {
        guard let brew = path, let d = Proc.run(brew, ["info", "--cask", "--installed", "--json=v2"], timeout: 60, env: env),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return ([:], []) }
        var map: [String: String] = [:]
        var auto: Set<String> = []
        for c in j["casks"] as? [[String: Any]] ?? [] {
            guard let token = c["token"] as? String else { continue }
            if (c["auto_updates"] as? Bool) == true { auto.insert(token) }
            for a in c["artifacts"] as? [[String: Any]] ?? [] {
                for v in a["app"] as? [Any] ?? [] { if let s = v as? String { map[(s as NSString).lastPathComponent] = token } }
            }
        }
        return (map, auto)
    }
}

/// Sparkle: лента обновлений приложения (адрес — в его Info.plist). Берём самую новую запись,
/// подходящую этой macOS и без особого канала (бета).
nonisolated enum Sparkle {
    struct Item {
        var version = ""
        var short: String?
        var url: URL?
        var signature: String?
        var length: Int64?
        var minimumSystem: String?
        var notes: URL?
        var channel: String?
    }

    static func feed(_ app: URL) -> URL? {
        guard let s = Bundle(url: app)?.object(forInfoDictionaryKey: "SUFeedURL") as? String else { return nil }
        return URL(string: s.trimmingCharacters(in: .whitespaces))
    }

    static func check(_ app: InstalledApp) async -> AppUpdate? {
        guard let feed = feed(app.url), feed.scheme == "https" else { return nil }
        var req = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Sparkle", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let items = parse(data)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osString = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let fit = items.filter { $0.channel == nil && $0.url != nil && ($0.minimumSystem.map { compare($0, osString) != .orderedDescending } ?? true) }
        guard let best = fit.max(by: { compare($0.version, $1.version) == .orderedAscending }),
              let b = Bundle(url: app.url) else { return nil }
        let installedBuild = b.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        guard compare(best.version, installedBuild) == .orderedDescending else { return nil }
        return AppUpdate(source: .sparkle, name: app.name, key: app.bundleID,
                         installed: app.version ?? installedBuild, available: best.short ?? best.version,
                         appURL: app.url, notesURL: best.notes, downloadURL: best.url, signature: best.signature, length: best.length)
    }

    /// Разбор ленты (RSS с пространством имён sparkle).
    static func parse(_ data: Data) -> [Item] {
        final class P: NSObject, XMLParserDelegate {
            var items: [Item] = []
            var cur: Item?
            var text = ""
            var inDeltas = false
            func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
                text = ""
                let name = q ?? e
                if name == "item" { cur = Item() }
                guard cur != nil else { return }
                if name == "sparkle:deltas" { inDeltas = true }
                // Дельты (внутри sparkle:deltas или с sparkle:deltaFrom) ставятся только поверх своей версии — берём полный файл.
                if name == "enclosure", !inDeltas, a["sparkle:deltaFrom"] == nil {
                    if let u = a["url"] { cur?.url = URL(string: u) }
                    if let v = a["sparkle:version"] { cur?.version = v }
                    if let s = a["sparkle:shortVersionString"] { cur?.short = s }
                    cur?.signature = a["sparkle:edSignature"]
                    cur?.length = a["length"].flatMap { Int64($0) }
                }
            }
            func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
            func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
                let name = q ?? e
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                switch name {
                case "item": if let c = cur { items.append(c) }; cur = nil; inDeltas = false
                case "sparkle:deltas": inDeltas = false
                case "sparkle:version": if !t.isEmpty { cur?.version = t }
                case "sparkle:shortVersionString": if !t.isEmpty { cur?.short = t }
                case "sparkle:minimumSystemVersion": cur?.minimumSystem = t
                case "sparkle:releaseNotesLink", "sparkle:fullReleaseNotesLink": if cur?.notes == nil { cur?.notes = URL(string: t) }
                case "sparkle:channel": cur?.channel = t
                default: break
                }
                text = ""
            }
        }
        let p = P()
        let x = XMLParser(data: data)
        x.shouldProcessNamespaces = false
        x.delegate = p
        x.parse()
        return p.items.filter { !$0.version.isEmpty }
    }

    /// Сравнение версий по числам: «1.10» > «1.9», «2.0» == «2».
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] { s.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 } }
        var x = parts(a), y = parts(b)
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        for (i, j) in zip(x, y) where i != j { return i < j ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }
}
