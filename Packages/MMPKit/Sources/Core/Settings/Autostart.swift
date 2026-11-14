import ServiceManagement

/// Автозапуск через `SMAppService`.
@Observable public final class Autostart {
    public static let shared = Autostart()
    public private(set) var lastError: String?

    private init() {}

    public var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    public var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    public func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            Log.core.error("Автозапуск: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
