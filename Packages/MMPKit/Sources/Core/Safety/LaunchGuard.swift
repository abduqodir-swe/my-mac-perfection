import AppKit

/// Защита от цикла падений и безопасный режим.
/// Перед активацией каждого модуля на диск пишется отметка. Если запуск не дошёл до конца
/// (приложение упало), следующий запуск это видит. Два падения подряд на одном модуле — модуль выключается;
/// два падения не на модуле — приложение стартует в безопасном режиме, все модули выключены.
public final class LaunchGuard {
    nonisolated deinit {}
    struct State: Codable {
        var inProgress = false
        var activating: String?
        var crashes = 0
    }

    /// Безопасный режим: модули не запускаются.
    public private(set) var safeMode = false
    public private(set) var safeModeReason: String?
    /// Модуль, на котором приложение дважды упало при запуске.
    public private(set) var crashedModule: String?
    /// Модуль, на запуске которого оборвался прошлый запуск (для отчёта о падении).
    public let interruptedModule: String?

    private var state: State
    private let url: URL
    private let log = Log.logger("LaunchGuard")
    static let forceSafeModeKey = "internal.forceSafeMode"
    /// Сколько секунд после запуска модулей падение ещё считается «при запуске».
    static let stableAfter: Double = 10

    public init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Log.subsystem, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("launch.json")
        state = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: url))) ?? State()

        interruptedModule = state.inProgress ? state.activating : nil
        if state.inProgress {
            state.crashes += 1
            log.error("Прошлый запуск не завершился: падений подряд \(self.state.crashes), модуль \(self.state.activating ?? "—", privacy: .public)")
        } else {
            state.crashes = 0
        }

        let forced = UserDefaults.standard.bool(forKey: Self.forceSafeModeKey)
            || NSEvent.modifierFlags.contains(.shift)
        UserDefaults.standard.removeObject(forKey: Self.forceSafeModeKey)

        if forced {
            safeMode = true
            safeModeReason = String(localized: "Безопасный режим включён вручную")
        } else if state.crashes >= 2 {
            if let m = state.activating {
                crashedModule = m
            } else {
                safeMode = true
                safeModeReason = String(localized: "Приложение дважды подряд упало при запуске")
            }
            state.crashes = 0
        }
        if safeMode { log.notice("Безопасный режим: \(self.safeModeReason ?? "", privacy: .public)") }

        state.inProgress = true
        state.activating = nil
        save()
    }

    public func willActivate(_ moduleID: String) {
        state.activating = moduleID
        save()
    }

    /// Модули запущены. Если 10 с без падения — запуск считается удачным.
    public func startupFinished() {
        state.activating = nil
        save()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stableAfter) { [weak self] in
            self?.markStable()
        }
    }

    /// Обычный выход — не падение.
    public func markStable() {
        guard state.inProgress else { return }
        state = State()
        save()
        log.info("Запуск стабилен")
    }

    /// Перезапустить приложение в безопасном режиме.
    public static func relaunchInSafeMode() {
        UserDefaults.standard.set(true, forKey: forceSafeModeKey)
        relaunch()
    }

    public static func relaunch() {
        let url = Bundle.main.bundleURL
        // Новый экземпляр стартует, когда этот уже вышел: ждём конец процесса (не дольше 15 с), потом open.
        // Путь и номер процесса идут отдельными аргументами — без подстановки в текст сценария.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = "i=0; while kill -0 \"$1\" 2>/dev/null && [ \"$i\" -lt 150 ]; do sleep 0.1; i=$((i+1)); done; exec /usr/bin/open \"$2\""
        task.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), url.path]
        try? task.run()
        NSApp.terminate(nil)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
