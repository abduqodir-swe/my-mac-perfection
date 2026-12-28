import Foundation
import os

/// Реестр модулей: тумблеры, запуск и остановка, состояние для интерфейса.
@Observable public final class ModuleRegistry {
    nonisolated deinit {}
    public private(set) static var shared: ModuleRegistry!

    public let modules: [any Module]
    public private(set) var statuses: [String: ModuleStatus] = [:]
    /// Наблюдаемое состояние тумблеров (синхронизировано с UserDefaults), чтобы UI всегда обновлялся.
    private var enabledCache: [String: Bool] = [:]
    /// Модули, выключенные защитой от цикла падений, с пояснением.
    public private(set) var disabledByGuard: [String: String] = [:]
    /// Поколение и текущая задача запуска на модуль: быстрое вкл→выкл не оставляет модуль работающим.
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var activationTasks: [String: Task<Void, Never>] = [:]
    private let log = Log.logger("Modules")

    public init(modules: [any Module]) {
        self.modules = modules
        for m in modules { statuses[m.descriptor.id] = .off }
        syncEnabledFromDefaults()
        Self.shared = self
    }

    public func module(_ id: String) -> (any Module)? { modules.first { $0.descriptor.id == id } }
    public func status(_ id: String) -> ModuleStatus { statuses[id] ?? .off }

    // MARK: Тумблеры

    static func enabledKey(_ id: String) -> String { "module.\(id).enabled" }

    /// Перечитать состояние тумблеров из UserDefaults (при старте и после импорта настроек).
    public func syncEnabledFromDefaults() {
        let d = UserDefaults.standard
        for m in modules {
            let id = m.descriptor.id
            let key = Self.enabledKey(id)
            enabledCache[id] = d.object(forKey: key) == nil ? m.descriptor.enabledByDefault : d.bool(forKey: key)
        }
    }

    public func isEnabled(_ id: String) -> Bool {
        if let cached = enabledCache[id] { return cached }
        let d = UserDefaults.standard
        if d.object(forKey: Self.enabledKey(id)) == nil {
            return module(id)?.descriptor.enabledByDefault ?? false
        }
        return d.bool(forKey: Self.enabledKey(id))
    }

    public func setEnabled(_ id: String, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey(id))
        enabledCache[id] = on
        generations[id, default: 0] += 1
        activationTasks[id]?.cancel()
        activationTasks[id] = nil
        if on { disabledByGuard[id] = nil }
        guard let m = module(id) else { return }
        if on {
            activationTasks[id] = Task { await activate(m) }
        } else {
            deactivate(m)
        }
    }

    /// Отключить модуль и запомнить почему (защита от цикла падений).
    public func disableByGuard(_ id: String, reason: String) {
        UserDefaults.standard.set(false, forKey: Self.enabledKey(id))
        enabledCache[id] = false
        generations[id, default: 0] += 1
        activationTasks[id]?.cancel()
        activationTasks[id] = nil
        disabledByGuard[id] = reason
    }

    // MARK: Запуск и остановка

    /// Запустить все включённые модули по очереди. Перед каждым — отметка для защиты от цикла падений.
    public func startAll(guard launchGuard: LaunchGuard?) async {
        syncEnabledFromDefaults()
        for m in modules where isEnabled(m.descriptor.id) {
            launchGuard?.willActivate(m.descriptor.id)
            await activate(m)
        }
        launchGuard?.startupFinished()
    }

    public func stopAll() {
        for m in modules {
            let id = m.descriptor.id
            generations[id, default: 0] += 1
            activationTasks[id]?.cancel()
            activationTasks[id] = nil
            if statuses[id] != .off { deactivate(m) }
        }
    }

    public func activate(_ m: any Module) async {
        let d = m.descriptor
        let gen = generations[d.id, default: 0]
        guard isEnabled(d.id) else { return }
        if case .running = status(d.id) { return }
        if let missing = d.permissions.first(where: { !PermissionCenter.shared.isGranted($0) }) {
            statuses[d.id] = .limited(String(localized: "Нет разрешения «\(missing.title)»"), fix: .grant(missing))
            Trail.shared.add("Modules", "\(d.id): нет разрешения \(missing.rawValue)")
            log.info("\(d.id, privacy: .public): ждёт разрешения \(missing.rawValue, privacy: .public)")
            PermissionCenter.shared.wake()  // пока модуль ждёт, разрешения проверяются часто
            return
        }
        statuses[d.id] = .starting
        Trail.shared.add("Modules", "\(d.id): запускается")
        let signpostID = Log.signposter.makeSignpostID()
        let interval = Log.signposter.beginInterval("activate", id: signpostID, "\(d.id, privacy: .public)")
        let ctx = ModuleContext(input: .shared, permissions: .shared, toasts: .shared,
                                defaults: ModuleDefaults(moduleID: d.id), log: Log.logger(d.id))
        do {
            let result = try await m.activate(ctx)
            // Пока модуль запускался, его могли выключить или перезапустить — откатываем, не оставляя «призрак».
            guard isEnabled(d.id), generations[d.id, default: 0] == gen, !Task.isCancelled else {
                m.deactivate()
                if !isEnabled(d.id) { statuses[d.id] = .off }
                Log.signposter.endInterval("activate", interval)
                return
            }
            switch result {
            case .running:
                statuses[d.id] = .running
                Trail.shared.add("Modules", "\(d.id): работает")
            case .limited(let reason):
                statuses[d.id] = .limited(reason, fix: .retry)
                Trail.shared.add("Modules", "\(d.id): ограничен")
            }
            log.info("\(d.id, privacy: .public): \(self.status(d.id).title, privacy: .public)")
        } catch {
            // Текст ошибки может назвать файл — в журнал только её вид и номер.
            let e = error as NSError
            Trail.shared.add("Modules", "\(d.id): не запущен, \(e.domain) \(e.code)")
            m.deactivate()
            if isEnabled(d.id), generations[d.id, default: 0] == gen {
                statuses[d.id] = .stopped(error.localizedDescription, fix: .retry)
                log.error("\(d.id, privacy: .public): не запущен — \(error.localizedDescription, privacy: .public)")
            } else if !isEnabled(d.id) {
                statuses[d.id] = .off
            }
        }
        if generations[d.id, default: 0] == gen { activationTasks[d.id] = nil }
        Log.signposter.endInterval("activate", interval)
    }

    public func deactivate(_ m: any Module) {
        let id = m.descriptor.id
        generations[id, default: 0] += 1
        activationTasks[id]?.cancel()
        activationTasks[id] = nil
        m.deactivate()
        statuses[id] = .off
        Trail.shared.add("Modules", "\(id): выключен")
        log.info("\(id, privacy: .public): выключен")
    }

    /// «Проверить снова» / повторный запуск.
    public func retry(_ id: String) {
        guard let m = module(id), isEnabled(id) else { return }
        deactivate(m)
        activationTasks[id] = Task { await activate(m) }
    }

    /// Перезапустить только модули с проблемой — например, после «Включить» перехват снова.
    public func retryProblems() {
        for (m, _) in problems where isEnabled(m.descriptor.id) { retry(m.descriptor.id) }
    }

    /// Разрешение выдали или отозвали на лету.
    public func permissionChanged(_ p: Permission, _ state: PermissionState) {
        for m in modules where m.descriptor.permissions.contains(p) && isEnabled(m.descriptor.id) {
            let id = m.descriptor.id
            if state == .granted {
                if case .limited(_, fix: .grant) = status(id) {
                    generations[id, default: 0] += 1
                    activationTasks[id]?.cancel()
                    activationTasks[id] = Task { await activate(m) }
                }
            } else if status(id) != .off {
                generations[id, default: 0] += 1
                activationTasks[id]?.cancel()
                activationTasks[id] = nil
                m.deactivate()
                statuses[id] = .limited(String(localized: "Нет разрешения «\(p.title)»"), fix: .grant(p))
                log.notice("\(id, privacy: .public): ограничен — отозвано \(p.rawValue, privacy: .public)")
            }
        }
    }

    // MARK: Сводка

    public var enabledCount: Int { modules.filter { isEnabled($0.descriptor.id) }.count }

    public var problems: [(any Module, ModuleStatus)] {
        modules.compactMap { m in
            let s = status(m.descriptor.id)
            switch s {
            case .limited, .stopped: return (m, s)
            default: return nil
            }
        }
    }

    /// «2 модуля, всё работает» / «1 модуль ограничен».
    public var summary: String {
        let n = enabledCount
        if n == 0 { return String(localized: "Все модули выключены") }
        let p = problems.count
        if p == 0 { return String(localized: "\(n) модулей, всё работает", comment: "plural") }
        return String(localized: "\(p) модулей с проблемой", comment: "plural")
    }

    public static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let n10 = n % 10, n100 = n % 100
        if n10 == 1 && n100 != 11 { return one }
        if (2...4).contains(n10) && !(12...14).contains(n100) { return few }
        return many
    }
}
