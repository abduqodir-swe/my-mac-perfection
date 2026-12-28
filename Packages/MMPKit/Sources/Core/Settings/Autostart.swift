import ServiceManagement

/// Автозапуск через `SMAppService`.
@Observable public final class Autostart {
    nonisolated deinit {}
    public static let shared = Autostart()
    public private(set) var lastError: String?
    /// Хранимое состояние: интерфейс перерисовывается только при изменении наблюдаемых свойств.
    public private(set) var status: SMAppService.Status = SMAppService.mainApp.status

    private init() {}

    public var isEnabled: Bool { status == .enabled }

    public var needsApproval: Bool { status == .requiresApproval }

    /// Перечитать состояние у системы — его могли поменять в Системных настройках.
    public func refresh() {
        let s = SMAppService.mainApp.status
        if s != status { status = s }
    }

    public func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            Log.core.error("Автозапуск: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
        Log.core.notice("Автозапуск \(on ? "включён" : "выключен", privacy: .public): состояние \(String(describing: self.status.rawValue), privacy: .public)")
    }

    public func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
