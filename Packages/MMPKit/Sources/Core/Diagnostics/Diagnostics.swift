import AppKit
import OSLog

/// Отчёт о состоянии: модули и причины, разрешения, перехватчик, последние ошибки из лога.
public enum Diagnostics {
    public nonisolated struct LogLine: Identifiable, Sendable {
        public let id = UUID()
        public let date: Date
        public let category: String
        public let level: String
        public let message: String
    }

    /// Записи нашего процесса за последние `minutes` минут. С `errorsOnly` — только ошибки и предупреждения.
    /// Чтение журнала медленное — вызывать вне главного потока (`Task.detached`).
    public nonisolated static func recentLog(minutes: Double = 60, errorsOnly: Bool = true) -> [LogLine] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
        let since = store.position(date: Date().addingTimeInterval(-minutes * 60))
        let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
        guard let entries = try? store.getEntries(at: since, matching: predicate) else { return [] }
        return entries.compactMap { e -> LogLine? in
            guard let l = e as? OSLogEntryLog else { return nil }
            let level: String
            switch l.level {
            case .error, .fault: level = String(localized: "ошибка")
            case .notice: level = String(localized: "важно")
            default: level = String(localized: "инфо")
            }
            if errorsOnly && !(l.level == .error || l.level == .fault || l.level == .notice) { return nil }
            return LogLine(date: l.date, category: l.category, level: level, message: l.composedMessage)
        }
    }

    public nonisolated struct CrashReport: Sendable {
        public let name: String
        public let date: Date
        public let excerpt: String
    }

    /// Недавние краш-логи (.ips) нашего приложения из ~/Library/Logs/DiagnosticReports.
    /// Чтение файловой системы — вызывать вне главного потока (`Task.detached`).
    public nonisolated static func recentCrashes(days: Double = 7, limit: Int = 2,
                                                 bundleID: String? = Bundle.main.bundleIdentifier,
                                                 appName: String? = Bundle.main.infoDictionary?["CFBundleName"] as? String) -> [CrashReport] {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        let cutoff = Date().addingTimeInterval(-days * 86_400)
        let candidates = urls.compactMap { url -> (URL, Date)? in
            guard url.pathExtension.lowercased() == "ips" else { return nil }
            let name = url.lastPathComponent
            let matchesName = name.hasPrefix("My Mac Perfection") || (appName.map { name.hasPrefix($0) } ?? false)
            guard matchesName else { return nil }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard mtime >= cutoff else { return nil }
            return (url, mtime)
        }
        .sorted { $0.1 > $1.1 }

        var out: [CrashReport] = []
        for (url, mtime) in candidates {
            guard out.count < limit, let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if let bundleID, let firstLine = raw.split(separator: "\n", maxSplits: 1).first,
               let headerData = firstLine.data(using: .utf8),
               let header = (try? JSONSerialization.jsonObject(with: headerData)) as? [String: Any],
               let fileBundle = header["bundleID"] as? String,
               fileBundle != bundleID {
                continue
            }
            out.append(CrashReport(name: url.lastPathComponent, date: mtime, excerpt: summarizeIPS(raw)))
        }
        return out
    }

    /// Короткая выжимка из .ips: исключение, причина и стек упавшего потока (без сотен строк образов).
    public nonisolated static func summarizeIPS(_ raw: String) -> String {
        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let bodyData = parts[1].data(using: .utf8),
              let body = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] else {
            return raw.split(separator: "\n").prefix(40).joined(separator: "\n")
        }
        var lines: [String] = []
        if let exc = body["exception"] as? [String: Any] {
            let type = exc["type"] as? String ?? "?"
            let sig = exc["signal"] as? String ?? ""
            let sub = exc["subtype"] as? String ?? ""
            lines.append("Exception: \(type) \(sig) \(sub)".trimmingCharacters(in: .whitespaces))
        }
        if let term = body["termination"] as? [String: Any] {
            let indicator = term["indicator"] as? String ?? ""
            let reasons = (term["reasons"] as? [String])?.joined(separator: "; ") ?? ""
            let summary = [indicator, reasons].filter { !$0.isEmpty }.joined(separator: " — ")
            if !summary.isEmpty { lines.append("Termination: \(summary)") }
        }
        if let idx = body["faultingThread"] as? Int,
           let threads = body["threads"] as? [[String: Any]], threads.indices.contains(idx),
           let frames = threads[idx]["frames"] as? [[String: Any]] {
            let images = (body["usedImages"] as? [[String: Any]]) ?? []
            lines.append("Crashed thread \(idx):")
            for (i, f) in frames.prefix(25).enumerated() {
                let imgIdx = f["imageIndex"] as? Int
                let img = imgIdx.flatMap { images.indices.contains($0) ? images[$0]["name"] as? String : nil } ?? "?"
                let sym = (f["symbol"] as? String) ?? String(format: "0x%llx", (f["imageOffset"] as? UInt64) ?? 0)
                let loc = f["symbolLocation"].map { " + \($0)" } ?? ""
                lines.append("  \(i) \(img): \(sym)\(loc)")
            }
        }
        return lines.isEmpty ? raw.split(separator: "\n").prefix(40).joined(separator: "\n") : lines.joined(separator: "\n")
    }

    /// `log` и `crashes` читаются заранее и вне главного потока.
    public static func report(registry: ModuleRegistry, launchGuard: LaunchGuard?,
                              log: [LogLine], crashes: [CrashReport] = []) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let df = ISO8601DateFormatter()
        var s = """
        Отчёт \(info["CFBundleName"] ?? "?") \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))
        Идентификатор: \(Bundle.main.bundleIdentifier ?? "?")
        Путь: \(Bundle.main.bundlePath)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Время: \(df.string(from: Date()))
        Безопасный режим: \(launchGuard?.safeMode == true ? "да — \(launchGuard?.safeModeReason ?? "")" : "нет")

        Модули:

        """
        for m in registry.modules {
            let d = m.descriptor
            let st = registry.status(d.id)
            s += "  \(d.id): \(registry.isEnabled(d.id) ? "вкл" : "выкл"), \(st.title)"
            if let r = st.reason { s += " — \(r)" }
            if let g = registry.disabledByGuard[d.id] { s += " [\(g)]" }
            s += "\n"
        }
        s += "\nРазрешения:\n"
        for p in Permission.allCases {
            s += "  \(p.title): \(PermissionCenter.shared.state(p))\n"
        }
        let hub = InputHub.shared
        s += """

        Перехват ввода: \(hub.state), перезапусков \(hub.restarts), обработчики: \(hub.handlerOwners.joined(separator: ", "))
        Аварийная комбинация: \(InputHub.panicTitle)

        Лог за 60 минут:

        """
        let tf = DateFormatter(); tf.dateFormat = "HH:mm:ss.SSS"
        for l in log {
            s += "  \(tf.string(from: l.date)) [\(l.category)] \(l.level): \(l.message)\n"
        }
        if !crashes.isEmpty {
            s += "\nКраш-логи за 7 дней:\n"
            for c in crashes {
                s += "\n--- \(c.name) (\(df.string(from: c.date))) ---\n\(c.excerpt)\n"
            }
        }
        return s
    }
}
