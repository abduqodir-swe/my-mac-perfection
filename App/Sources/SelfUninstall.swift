import AppKit
import Core
import FaceUnlock
import MacSystem
import Notch

/// Полное и бережное удаление приложения: выключает автозапуск, снимает хуки AI-агентов,
/// останавливает модули и переносит заставку, данные и само приложение в Корзину.
enum SelfUninstall {
    static func prompt() {
        let isDev = Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Удалить My Mac Perfection?")
        alert.informativeText = isDev
            ? String(localized: "Отключатся автозапуск и хуки AI-агентов, а настройки, база буфера и заставка переместятся в Корзину. Dev-сборка на диске останется.")
            : String(localized: "Отключатся автозапуск и хуки AI-агентов, а настройки, база буфера, заставка и само приложение переместятся в Корзину.")
        alert.addButton(withTitle: String(localized: "Удалить"))
        alert.addButton(withTitle: String(localized: "Отмена"))
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform(trashBundle: !isDev)
    }

    private static func perform(trashBundle: Bool) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        // 1. Выключить автозапуск и снять хуки AI-агентов до остановки.
        Autostart.shared.set(false)
        NotchModule.removeAgentHooks()
        AppDelegate.shared.registry.stopAll()
        // Вернуть сон и убрать правило sudo для «Не спать с закрытой крышкой» (спросит пароль).
        LidAwake.uninstallRule()
        SettingsWindowController.shared.close()
        // Данные лица — сразу и насовсем, в Корзине им не место.
        FaceUnlockModule.eraseData()

        // 2. Перенести в Корзину заставку и данные приложения.
        var toTrash: [URL] = [
            home.appendingPathComponent("Library/Screen Savers/My Mac Perfection.saver"),
            home.appendingPathComponent("Library/Application Support/My Mac Perfection"),
            home.appendingPathComponent("Library/Application Support/MyMacPerfection"),
        ]
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            toTrash.append(appSupport.appendingPathComponent(Log.subsystem, isDirectory: true))
        }
        if trashBundle {
            toTrash.append(Bundle.main.bundleURL)
        }
        var seen = Set<String>()
        for url in toTrash {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted, fm.fileExists(atPath: path) else { continue }
            try? fm.trashItem(at: url, resultingItemURL: nil)
        }

        // 3. Очистить UserDefaults нашего идентификатора и завершиться.
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
            UserDefaults.standard.synchronize()
        }
        NSApp.terminate(nil)
    }
}
