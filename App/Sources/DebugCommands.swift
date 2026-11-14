#if DEBUG
import AppKit
import Core

/// Только в dev-сборке: команды для самопроверки без мыши.
/// Команда пишется в ~/Library/Caches/<bundle id>-cmd.txt, затем `kill -USR1 <pid>`.
///   menu | settings <overview|permissions|hotkeys|diagnostics|transfer|module:<id>> | onboarding | close
enum DebugCommands {
    private static var source: DispatchSourceSignal?
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(Log.subsystem)-cmd.txt")
    private static let log = Log.logger("Debug")

    static func install(menu: @escaping () -> Void) {
        signal(SIGUSR1, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        s.setEventHandler {
            MainActor.assumeIsolated { run(menu: menu) }
        }
        s.resume()
        source = s
    }

    private static func run(menu: () -> Void) {
        let raw = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
        guard let cmd = parts.first else { return }
        let arg = parts.count > 1 ? parts[1] : ""
        switch cmd {
        case "menu":
            menu()
        case "settings":
            let page: SettingsPage = switch arg {
            case "permissions": .permissions
            case "hotkeys": .hotkeys
            case "diagnostics": .diagnostics
            case "transfer": .transfer
            case let a where a.hasPrefix("module:"): .module(String(a.dropFirst(7)))
            default: .overview
            }
            SettingsWindowController.shared.show(page)
        case "onboarding":
            OnboardingWindowController.shared.show()
        case "toggle":
            // toggle <id> on|off
            let a = arg.split(separator: " ").map(String.init)
            guard a.count == 2 else { return }
            ModuleRegistry.shared.setEnabled(a[0], a[1] == "on")
        case "export":
            do { try SettingsTransfer.shared.export(to: URL(fileURLWithPath: arg)) }
            catch { log.error("export: \(error.localizedDescription, privacy: .public)") }
        case "import":
            do {
                try SettingsTransfer.shared.importSettings(from: URL(fileURLWithPath: arg))
                AppDelegate.shared.reloadModules()
            } catch { log.error("import: \(error.localizedDescription, privacy: .public)") }
        case "backupdir":
            SettingsTransfer.shared.backupFolder = arg.isEmpty ? nil : URL(fileURLWithPath: arg, isDirectory: true)
        case "status":
            let r = ModuleRegistry.shared!
            for m in r.modules {
                log.notice("СТАТУС \(m.descriptor.id, privacy: .public): enabled=\(r.isEnabled(m.descriptor.id)) \(r.status(m.descriptor.id).title, privacy: .public) \(r.status(m.descriptor.id).reason ?? "", privacy: .public)")
            }
            log.notice("СТАТУС hub=\(String(describing: InputHub.shared.state), privacy: .public) restarts=\(InputHub.shared.restarts) ax=\(PermissionCenter.shared.isGranted(.accessibility))")
        case "close":
            FloatingPanelController.current?.close()
            NSApp.windows.filter { $0.styleMask.contains(.titled) }.forEach { $0.close() }
        default:
            log.error("Неизвестная команда \(cmd, privacy: .public)")
            return
        }
        log.notice("Команда: \(raw, privacy: .public)")
    }
}
#endif
