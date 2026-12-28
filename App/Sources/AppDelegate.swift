import AppKit
import Capture
import Cleaner
import Launcher
import MacSystem
import Dock
import Clipboard
import Core
import FaceUnlock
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
        AppLanguage.applySystemFallback()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated deinit {}
    private(set) var launchGuard: LaunchGuard!
    private(set) var registry: ModuleRegistry!
    private var statusItem: StatusItemController!
    private let log = Log.logger("App")

    static var shared: AppDelegate { AppMain.delegate }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Trail.shared.begin()
        Trail.shared.add("App", "Запуск \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = makeMainMenu()
        log.notice("Запуск \(Bundle.main.bundleIdentifier ?? "?", privacy: .public) \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?", privacy: .public)")

        launchGuard = LaunchGuard()
        var modules: [any Module] = [NotchModule(), HUDModule(), ClipboardModule(), MacFixesModule(), WindowsModule(), CaptureModule(), CleanerModule(), LauncherModule(), SystemModule(), DockModule(), FaceUnlockModule(), KnockModule(), InputModule()]
        #if DEBUG
        modules += [KeyCounterModule(), CrashModule()]
        #endif
        registry = ModuleRegistry(modules: modules)
        HotkeyConflicts.allItems = { [weak self] in
            Hotkeys.app + (self?.registry.modules.flatMap(\.hotkeys) ?? [])
        }
        // Первое обращение к имени с сочетанием по умолчанию сохраняет и регистрирует это сочетание (на свежей
        // установке) — иначе его отобрал бы у других приложений любой экран, где имя впервые упомянуто.
        // Трогаем все имена сразу и отпускаем: модули держат свои сочетания, только пока работают.
        Hotkeys.settle(registry.modules.flatMap(\.hotkeys).map(\.name))
        if let crashed = launchGuard.crashedModule {
            registry.disableByGuard(crashed, reason: String(localized: "Выключен: приложение дважды подряд упало при его запуске"))
            let name = registry.module(crashed)?.descriptor.name ?? crashed
            Toasts.shared.show(String(localized: "Модуль «\(name)» выключен после двух падений"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
        }

        let permissions = PermissionCenter.shared
        permissions.onChange = { [weak self] p, state in
            if p == .accessibility { InputHub.shared.rebuild() }
            self?.registry.permissionChanged(p, state)
        }
        permissions.isWatched = { SettingsWindowController.shared.isVisible || OnboardingWindowController.shared.isShown }
        permissions.start()

        InputHub.shared.onPanic = {
            Toasts.shared.show(String(localized: "Перехваты отключены"), symbol: "hand.raised.fill", tint: Palette.warning)
        }

        statusItem = StatusItemController(registry: registry, launchGuard: launchGuard)
        KeyboardShortcuts.onKeyUp(for: .toggleMainMenu) { [weak self] in self?.statusItem.toggleMenu() }
        KeyboardShortcuts.onKeyUp(for: .openSettings) { SettingsWindowController.shared.show() }
        KeyboardShortcuts.onKeyUp(for: .showHotkeys) { [weak self] in
            if let r = self?.registry { HotkeysSheetController.shared.toggle(registry: r) }
        }
        // Шестерёнка в шапке острова и «Настройки…» в буфере (с именем модуля — сразу его страница).
        NotificationCenter.default.addObserver(forName: .mmpOpenSettings, object: nil, queue: .main) { note in
            let module = note.object as? String
            MainActor.assumeIsolated { SettingsWindowController.shared.show(module.map(SettingsPage.module)) }
        }

        SettingsTransfer.shared.startAutoBackup()
        AppUpdater.shared.start()
        #if DEBUG
        DebugCommands.install { [weak self] in self?.statusItem.toggleMenu() }
        // Напоминание автору (только dev-копия, один раз): проверки острова на внешнем мониторе
        // отложены до его подключения (15.11.2026).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.remindExternalChecks() }
        }
        Self.remindExternalChecks()
        #endif

        watchForTrail()
        // Отчёт о прошлом падении — до модулей и знакомства: если программа падает при каждом запуске,
        // позже до него очередь не дойдёт.
        Task {
            await CrashPrompt.handle(module: launchGuard.interruptedModule)
            startModules()
        }
    }

    private func startModules() {
        if launchGuard.safeMode {
            Trail.shared.add("App", "Безопасный режим")
            launchGuard.startupFinished()
        } else {
            Task { await registry.startAll(guard: launchGuard) }
        }

        if !UserDefaults.standard.bool(forKey: OnboardingWindowController.doneKey) {
            Trail.shared.add("App", "Знакомство")
            OnboardingWindowController.shared.show()
        }
    }

    /// Сон и смена экранов — частые соседи падений, поэтому они в журнале отчёта.
    private func watchForTrail() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in Trail.shared.add("App", "Сон") }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in Trail.shared.add("App", "Пробуждение") }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Trail.shared.add("App", "Экранов: \(NSScreen.screens.count)") }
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
        Trail.shared.end()
    }

    /// Повторный запуск из Finder или Spotlight (и щелчок по значку в Dock, пока открыт редактор снимка)
    /// выводит вперёд открытый редактор, а без него — открывает настройки.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !EditorWindows.bringForward() { SettingsWindowController.shared.show() }
        return false
    }

    /// Меню приложения. Строка меню видна, только пока открыт редактор снимка (тогда приложение обычное,
    /// со значком в Dock), но сочетания работают в любом нашем окне: ⌘C/⌘V/⌘X/⌘A/⌘Z — в полях ввода,
    /// ⌘W и ⌘M — у окон. «Выйти» без ⌘Q: привычное сочетание не должно молча закрыть всё приложение
    /// вместе с неотданными правками.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        let settings = item(String(localized: "Настройки…"), #selector(AppDelegate.openSettings), ",")
        settings.target = self
        // Первое меню — меню приложения: его заголовок система заменяет названием приложения.
        submenu("", [settings, .separator(), item(String(localized: "Выйти"), #selector(NSApplication.terminate(_:)), "")])
        submenu(String(localized: "Правка"), [
            item(String(localized: "Отменить"), Selector(("undo:")), "z"),
            item(String(localized: "Вернуть"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(String(localized: "Вырезать"), #selector(NSText.cut(_:)), "x"),
            item(String(localized: "Копировать"), #selector(NSText.copy(_:)), "c"),
            item(String(localized: "Вставить"), #selector(NSText.paste(_:)), "v"),
            item(String(localized: "Выбрать все"), #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu(String(localized: "Окно"), [
            item(String(localized: "Свернуть"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(String(localized: "Закрыть"), #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }

    @objc private func openSettings() { SettingsWindowController.shared.show() }

    /// Применить импортированные настройки: перезапустить модули.
    func reloadModules() {
        registry.stopAll()
        registry.syncEnabledFromDefaults()
        // В безопасном режиме модули не запускаются и после импорта: настройки применятся при обычном запуске.
        if launchGuard.safeMode { return }
        Task { await registry.startAll(guard: nil) }
    }
}
