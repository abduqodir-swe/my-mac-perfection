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

    /// `log` читается заранее и вне главного потока (`recentLog(minutes: 60, errorsOnly: false)`).
    public static func report(registry: ModuleRegistry, launchGuard: LaunchGuard?, log: [LogLine]) -> String {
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
        return s
    }
}
