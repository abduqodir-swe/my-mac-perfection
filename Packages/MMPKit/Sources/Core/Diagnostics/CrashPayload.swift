import Foundation

/// Отчёт о падении — ровно то, что уходит на сервер (`server/crash`), и ничего сверх этого.
public nonisolated struct CrashPayload: Codable, Sendable, Equatable {
    public struct App: Codable, Sendable, Equatable { public var version, build, language: String }
    public struct Mac: Codable, Sendable, Equatable { public var model, chip, arch, memory: String }
    public struct OS: Codable, Sendable, Equatable { public var version, build: String }
    public struct Frame: Codable, Sendable, Equatable { public var image, symbol: String; public var own: Bool }
    public struct Crash: Codable, Sendable, Equatable {
        public var date, exception, reason, module, uptime: String
        public var frames: [Frame]
    }
    public struct Line: Codable, Sendable, Equatable { public var time, category, message: String }

    public var v = 1
    public var id: String
    public var install: String
    public var app: App
    public var mac: Mac
    public var os: OS
    public var crash: Crash
    public var log: [Line]

    /// Разобрать файл падения macOS (.ips: строка заголовка и тело, оба — JSON). nil — не наш или не падение.
    static func parse(ips raw: String, bundleID: String, install: String, machine: Machine,
                      trail: [Trail.Event], module: String?) -> CrashPayload? {
        let parts = raw.split(separator: "\n", maxSplits: 1)
        guard parts.count == 2,
              let head = json(parts[0]), let body = json(parts[1]),
              head["bundleID"] as? String == bundleID,
              let id = head["incident_id"] as? String else { return nil }

        let images = (body["usedImages"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "?" }
        // Исключение Objective-C: место падения — в его собственном стеке, а не в потоке, который уже вызвал abort.
        var frames = body["lastExceptionBacktrace"] as? [[String: Any]] ?? []
        if frames.isEmpty, let i = body["faultingThread"] as? Int,
           let threads = body["threads"] as? [[String: Any]], threads.indices.contains(i) {
            frames = threads[i]["frames"] as? [[String: Any]] ?? []
        }
        let exception = body["exception"] as? [String: Any] ?? [:]
        let termination = body["termination"] as? [String: Any] ?? [:]
        // asi — слова самой системы и Swift о причине («Fatal error: Index out of range»).
        let said = (body["asi"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.flatMap { $0.value as? [String] ?? [] }
        let reason = ([termination["indicator"] as? String, exception["subtype"] as? String].compactMap { $0 } + said)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "; ")
        let os = body["osVersion"] as? [String: Any] ?? [:]
        let captured = date(body["captureTime"]), launched = date(body["procLaunch"])
        // Журнал прикладываем, только если он от того же запуска, что и падение.
        var mine = false
        if let first = trail.first, let last = trail.last, let launched, let captured {
            mine = first.at > launched.addingTimeInterval(-5) && last.at < captured.addingTimeInterval(5)
        }

        return CrashPayload(
            id: id, install: install,
            app: App(version: head["app_version"] as? String ?? "?", build: head["build_version"] as? String ?? "?", language: machine.language),
            mac: Mac(model: body["modelCode"] as? String ?? machine.model, chip: machine.chip, arch: machine.arch, memory: machine.memory),
            os: OS(version: (os["train"] as? String ?? machine.os).replacingOccurrences(of: "macOS ", with: ""), build: os["build"] as? String ?? ""),
            crash: Crash(
                date: captured.map { stamp.string(from: $0) } ?? "",
                exception: [exception["type"], exception["signal"]].compactMap { $0 as? String }.joined(separator: " "),
                reason: machine.scrub(reason), module: mine ? module ?? "" : "",
                uptime: captured.flatMap { c in launched.map { "\(max(0, Int(c.timeIntervalSince($0).rounded()))) с" } } ?? "",
                frames: frames.prefix(60).map { frame($0, images) }),
            log: mine ? trail.map { Line(time: clock.string(from: $0.at), category: $0.category, message: $0.message) } : [])
    }

    private static func frame(_ f: [String: Any], _ images: [String]) -> Frame {
        let i = f["imageIndex"] as? Int
        let image = i.flatMap { images.indices.contains($0) ? images[$0] : nil } ?? "?"
        let symbol: String
        if let s = f["symbol"] as? String {
            symbol = demangle(s) + ((f["symbolLocation"] as? Int).map { " + \($0)" } ?? "")
        } else {
            symbol = "0x" + String((f["imageOffset"] as? Int) ?? 0, radix: 16)
        }
        return Frame(image: image, symbol: symbol, own: image.hasPrefix("My Mac Perfection"))
    }

    /// Имя функции Swift в читаемом виде (`$s4Core…` → `Core.…`).
    static func demangle(_ s: String) -> String {
        typealias Demangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
        guard s.hasPrefix("$s") || s.hasPrefix("_$s"),
              let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle"),
              let out = unsafeBitCast(f, to: Demangle.self)(s, s.utf8.count, nil, nil, 0) else { return s }
        defer { free(out) }
        return String(cString: out)
    }

    private static func json(_ s: Substring) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
    private static let stamp = formatter("yyyy-MM-dd HH:mm:ss")
    private static let clock = formatter("HH:mm:ss.SSS")
    private static let ipsTime = formatter("yyyy-MM-dd HH:mm:ss.SSSS Z")
    private static func date(_ v: Any?) -> Date? { (v as? String).flatMap { ipsTime.date(from: $0) } }

    /// Тот же отчёт словами — для «Показать отчёт». Собран из тех же полей, что уходят на сервер.
    public var readable: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Сведения о Mac для отчёта и чистка личного из текстов системы.
public nonisolated struct Machine: Sendable {
    var model, chip, arch, memory, os, language: String
    /// Имена, которых в отчёте быть не должно: учётная запись, полное имя, имя компьютера.
    var names: [String]

    public static func current() -> Machine {
        let info = ProcessInfo.processInfo
        let v = info.operatingSystemVersion
        // gethostname, а не ProcessInfo.hostName: тот может ждать ответа сети.
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, 255)
        let host = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).replacingOccurrences(of: ".local", with: "")
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return Machine(model: sysctl("hw.model"), chip: sysctl("machdep.cpu.brand_string"), arch: arch,
                       memory: "\(info.physicalMemory / 1_073_741_824) ГБ",
                       os: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                       language: Bundle.main.preferredLocalizations.first ?? "",
                       names: [NSUserName(), NSFullUserName(), host])
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Пути, имена и всё, что стоит в кавычках (там бывают имена файлов и значения), заменяются на «…».
    func scrub(_ text: String) -> String {
        var s = text
        for pattern in [#""[^"]*""#, #"'[^']*'"#, #"«[^»]*»"#, #"“[^”]*”"#, #"(?<![\w])/(Users|Volumes|private|var|tmp)/[^\s,;:)]*"#, #"[\w.+-]+@[\w-]+\.[\w.]+"#] {
            s = s.replacingOccurrences(of: pattern, with: "…", options: .regularExpression)
        }
        for n in names where n.count > 2 { s = s.replacingOccurrences(of: n, with: "…", options: .caseInsensitive) }
        return String(s.prefix(600))
    }
}
