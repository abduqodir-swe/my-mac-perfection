import AppKit
import Capture
import Clipboard
import Core
import Input
import MacFixes
import Notch
import Windows
import KeyboardShortcuts
import TestModules

@main
enum AppMain {
    static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var launchGuard: LaunchGuard!
    private(set) var registry: ModuleRegistry!
    private var statusItem: StatusItemController!
    private let log = Log.logger("App")

    static var shared: AppDelegate { AppMain.delegate }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        log.notice("Запуск \(Bundle.main.bundleIdentifier ?? "?", privacy: .public) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?", privacy: .public)")

        launchGuard = LaunchGuard()
        var modules: [any Module] = [NotchModule(), ClipboardModule(), MacFixesModule(), WindowsModule(), CaptureModule(), InputModule()]
        #if DEBUG
        modules += [KeyCounterModule(), CrashModule()]
        #endif
        registry = ModuleRegistry(modules: modules)
        HotkeyConflicts.allItems = { [weak self] in
            Hotkeys.app + (self?.registry.modules.flatMap(\.hotkeys) ?? [])
        }
        if let crashed = launchGuard.crashedModule {
            registry.disableByGuard(crashed, reason: "Выключен: приложение дважды подряд упало при его запуске")
            let name = registry.module(crashed)?.descriptor.name ?? crashed
            Toasts.shared.show("Модуль «\(name)» выключен после двух падений", symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
        }

        let permissions = PermissionCenter.shared
        permissions.onChange = { [weak self] p, state in
            if p == .accessibility { InputHub.shared.rebuild() }
            self?.registry.permissionChanged(p, state)
        }
        permissions.start()

        InputHub.shared.onPanic = {
            Toasts.shared.show("Перехваты отключены", symbol: "hand.raised.fill", tint: Palette.warning)
        }

        statusItem = StatusItemController(registry: registry, launchGuard: launchGuard)
        KeyboardShortcuts.onKeyUp(for: .toggleMainMenu) { [weak self] in self?.statusItem.toggleMenu() }
        KeyboardShortcuts.onKeyUp(for: .openSettings) { SettingsWindowController.shared.show() }

        SettingsTransfer.shared.startAutoBackup()
        #if DEBUG
        DebugCommands.install { [weak self] in self?.statusItem.toggleMenu() }
        // Напоминание автору (только dev-копия, один раз): проверки острова на внешнем мониторе
        // отложены до его подключения (15.11.2026).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.remindExternalChecks() }
        }
        Self.remindExternalChecks()
        #endif

        if launchGuard.safeMode {
            launchGuard.startupFinished()
        } else {
            Task { await registry.startAll(guard: launchGuard) }
        }

        if !UserDefaults.standard.bool(forKey: OnboardingWindowController.doneKey) {
            OnboardingWindowController.shared.show()
        }
    }

    #if DEBUG
    static let externalReminderKey = "dev.reminder.externalMonitor"

    static func remindExternalChecks() {
        guard !UserDefaults.standard.bool(forKey: externalReminderKey),
              NSScreen.screens.contains(where: { $0.safeAreaInsets.top == 0 }) else { return }
        UserDefaults.standard.set(true, forKey: externalReminderKey)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            Toasts.shared.show("Монитор подключён: проверь на нём пилюлю острова, HUD и тосты",
                               symbol: "display", tint: Palette.accent)
        }
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        registry?.stopAll()
        launchGuard?.markStable()
    }

    /// Повторный запуск из Finder или Spotlight открывает настройки.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return false
    }

    /// Применить импортированные настройки: перезапустить модули.
    func reloadModules() {
        registry.stopAll()
        Task { await registry.startAll(guard: nil) }
    }
}
