#if DEBUG
import AppKit
import ApplicationServices
import Capture
import Cleaner
import Launcher
import MacSystem
import Dock
import FaceUnlock
import Clipboard
import Core
import Input
import MacFixes
import Notch
import Windows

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
        case "menulayout":
            // menulayout console|tabs — вид главного меню
            if let l = MainMenuLayout(rawValue: arg) { UserDefaults.standard.set(l.rawValue, forKey: MainMenuLayout.key) }
        case "menutab":
            // menutab actions|system — вкладка «Двух вкладок»
            UserDefaults.standard.set(arg, forKey: "mainMenu.tab")
        case "menupage":
            // menupage capture.area|modules|off — страница открытого главного меню
            NotificationCenter.default.post(name: .mainMenuDebugPage, object: arg)
        case "settings":
            let page: SettingsPage = switch arg {
            case "permissions": .permissions
            case "hotkeys": .hotkeys
            case "diagnostics": .diagnostics
            case "transfer": .transfer
            case let a where a.hasPrefix("module:"): .module(String(a.dropFirst(7)))
            default: .overview
            }
            if arg == "close" { SettingsWindowController.shared.close(); return }
            SettingsWindowController.shared.show(page)
        case "settingsheight":
            SettingsWindowController.shared.debugResize(height: CGFloat(Double(arg) ?? 520))
        case "theme":
            // theme island|light|auto|basic|glass — оформление окна настроек и главного меню
            if let t = AppTheme(rawValue: arg) { UserDefaults.standard.set(t.rawValue, forKey: AppTheme.key) }
        case "panelstyle":
            // panelstyle island|system [auto|light|dark] — вид всплывающих окон
            let p = arg.split(separator: " ").map(String.init)
            if let s = p.first.flatMap(PanelStyle.init) { UserDefaults.standard.set(s.rawValue, forKey: PanelStyle.key) }
            if p.count > 1, let t = PanelTone(rawValue: p[1]) { UserDefaults.standard.set(t.rawValue, forKey: PanelTone.key) }
        case "onboarding":
            OnboardingWindowController.shared.debugStep(arg)
        case "key":
            // key cut|copy|paste — ⌘X/⌘C/⌘V через HID: проходит через наш перехватчик, как нажатие пальцем.
            let codes: [String: CGKeyCode] = ["cut": 7, "copy": 8, "paste": 9, "quit": 12, "close": 13]
            guard let code = codes[arg] else { return }
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
                e.flags = .maskCommand
                e.post(tap: .cghidEventTap)
            }
        case "hold":
            // hold cut 1.3 — зажать ⌘X на 1,3 с (без автоповтора: проверяем, что хватает таймера).
            let a = arg.split(separator: " ").map(String.init)
            let codes: [String: CGKeyCode] = ["cut": 7, "copy": 8, "paste": 9, "quit": 12, "close": 13]
            guard a.count == 2, let code = codes[a[0]], let secs = Double(a[1]) else { return }
            let src = CGEventSource(stateID: .hidSystemState)
            func post(_ down: Bool) {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { return }
                e.flags = .maskCommand
                e.post(tap: .cghidEventTap)
            }
            post(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { post(false) }
        case "axwin":
            // axwin — атрибуты переднего окна Finder: ищем, где лежит путь к папке.
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
            let app = AXUIElementCreateApplication(finder.processIdentifier)
            var w: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w)
            guard err == .success, let win = w else { log.notice("axwin: окна нет (\(err.rawValue))"); return }
            var target = win as! AXUIElement
            if arg == "proxy" {
                var p: CFTypeRef?
                AXUIElementCopyAttributeValue(target, "AXProxy" as CFString, &p)
                guard let px = p else { log.notice("axwin: AXProxy нет"); return }
                target = px as! AXUIElement
            }
            var names: CFArray?
            AXUIElementCopyAttributeNames(target, &names)
            for n in (names as? [String]) ?? [] {
                var v: CFTypeRef?
                AXUIElementCopyAttributeValue(target, n as CFString, &v)
                log.notice("axwin \(n, privacy: .public) = \(String(describing: v).prefix(140), privacy: .public)")
            }
        case "dmg":
            // dmg <точка монтирования> — показать карточку установки для уже смонтированного образа.
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.dmg.offer(volume: URL(fileURLWithPath: arg))
        case "layoutfix":
            // layoutfix — как двойной ⇧: исправить слово в окне с фокусом
            // layoutfix probe — что отдаёт поле под фокусом (без текста)
            let m = ModuleRegistry.shared.module("macfixes") as? MacFixesModule
            // layoutfix pretend on|off — как будто защищённый ввод держит другая программа
            // layoutfix shifts <n> — n быстрых нажатий ⇧
            // layoutfix keys 5,4,11 — нажать клавиши с этими кодами (только в своём проверочном окне)
            if arg.hasPrefix("keys ") { m?.debugKeys(arg.dropFirst(5).split(separator: ",").compactMap { UInt16($0) }) } else if arg.hasPrefix("shifts ") { m?.debugShifts(Int(arg.dropFirst(7)) ?? 2) } else if arg == "probe" { m?.debugProbeField() } else if arg.hasPrefix("pretend ") { m?.debugPretendSecure(arg.hasSuffix("on")) } else { m?.debugFixLayout() }
        case "layout":
            // layout <текст> — во что превратит «Исправить раскладку» выделенный текст
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.debugLayout(arg)
        case "emoji":
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.debugEmoji(arg)
        case "menufile":
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.debugMenuFile(arg)
        case "quitsim":
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.debugQuitPress()
        case "quithud":
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.debugQuitHUD()
        case "newfile":
            // newfile <тип> <папка> — создать файл как из меню ⌥⌘N (без Finder)
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.debugNewFile(arg)
        case "dmgaction":
            (ModuleRegistry.shared.module("macfixes") as? MacFixesModule)?.dmg.debugAction(arg)
        case "clip":
            (ModuleRegistry.shared.module("clipboard") as? ClipboardModule)?.openPanel()
        case "cliplegacy":
            (ModuleRegistry.shared.module("clipboard") as? ClipboardModule)?.importLegacy()
        case "island":
            // island [demo|volume|charge|cut|banner|hover] — показать состояние острова.
            (ModuleRegistry.shared.module("notch") as? NotchModule)?.debugShow(arg)
        case "hud":
            // hud <vol|bright|device|charge|low|full|buds [%]> | hud demo <0…100> | hud <form|color|glow|arrival|backdrop|place|hybrid|zones> <значение> | hud reset
            if let m = ModuleRegistry.shared.module("hud") as? HUDModule { log.notice("hud: \(m.debug(arg), privacy: .public)") }
        #if DEBUG
        case "face":
            // face ok|no|scan|hide — показать анимацию Face Unlock (ничего не открывает)
            (ModuleRegistry.shared.module("faceunlock") as? FaceUnlockModule)?.debug(arg)
        #endif
        case "media":
            // media up|down|mute|bup|bdown — медиа-клавиша через HID (проходит через наш перехватчик).
            let keys: [String: Int] = ["up": 0, "down": 1, "bup": 2, "bdown": 3, "mute": 7]
            guard let key = keys[arg] else { return }
            for down in [true, false] {
                let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
                let data1 = (key << 16) | ((down ? 0xA : 0xB) << 8)
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                   windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?
                    .cgEvent?.post(tap: .cghidEventTap)
            }
        case "cap":
            // cap full | area | text | window | areaat x y w h | pin <путь> | thumb <путь> | cancel
            (ModuleRegistry.shared.module("capture") as? CaptureModule)?.debug(arg, log: log)
        case "menumodules":
            // menumodules on|off — раскрыть или свернуть список модулей в главном меню
            UserDefaults.standard.set(arg == "on", forKey: "mainMenu.modulesOpen")
        case "sys":
            // sys sample | awake <мин|app id|busy|off> | screen on|off
            (ModuleRegistry.shared.module("system") as? SystemModule)?.debug(arg, log: log)
        case "dock":
            // dock state | hover <x> | leave | show | hide | layout
            (ModuleRegistry.shared.module("dock") as? DockModule)?.debug(arg, log: log)
        case "appmenu":
            // appmenu open | close | style <classic|glass|recent> | page <n> | search <текст> | pinch <ход> | settle [cancel] | folder | win | state
            (ModuleRegistry.shared.module("launcher") as? LauncherModule)?.debug(arg, log: log)
        case "gest":
            // gest watch | swallow | stop — проба жестов трекпада (фаза 7)
            switch arg {
            case "watch": GestureProbe.start(log: log, swallow: false)
            case "swallow": GestureProbe.start(log: log, swallow: true)
            default: GestureProbe.stop()
            }
        case "clean":
            // clean open | close | scan | win | section <overview|dev|caches> | selftest
            // clean keys — режим чистки клавиатуры (модуль «Ввод»)
            if arg == "keys" {
                (ModuleRegistry.shared.module("input") as? InputModule)?.startCleaning()
            } else {
                (ModuleRegistry.shared.module("cleaner") as? CleanerModule)?.debug(arg, log: log)
            }
        case "win":
            // win zoom | at x y | frame | dock minimize|hide|cycle | restore | close — над передним приложением
            (ModuleRegistry.shared.module("windows") as? WindowsModule)?.debug(arg, log: log)
        case "toast":
            // toast <текст> — обычный тост (на экране с челкой уходит в остров).
            // toast ext <текст> — на экране без челки.
            if arg.hasPrefix("ext") {
                let ext = NSScreen.screens.first { $0.safeAreaInsets.top == 0 }
                Toasts.shared.show(String(arg.dropFirst(3)).trimmingCharacters(in: .whitespaces), on: ext)
            } else {
                Toasts.shared.show(arg.isEmpty ? "Проверка тоста" : arg)
            }
        case "knock":
            // knock <1|2|3> — как будто постучали; knock — состояние датчика
            if let m = ModuleRegistry.shared.module("knock") as? KnockModule { log.notice("knock: \(m.debugKnock(arg), privacy: .public)") }
        case "type":
            // type <текст> — напечатать текст через систему (как с клавиатуры) в окно с фокусом.
            let src = CGEventSource(stateID: .hidSystemState)
            for ch in arg.utf16 {
                for down in [true, false] {
                    guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                    var c = ch
                    e.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                    e.post(tap: .cghidEventTap)
                }
            }
        case "keycode":
            // keycode <код> [opt|shift|cmd...] — нажать клавишу с модификаторами.
            let a = arg.split(separator: " ").map(String.init)
            guard let code = a.first.flatMap({ CGKeyCode($0) }) else { return }
            var flags: CGEventFlags = []
            if a.contains("opt") { flags.insert(.maskAlternate) }
            if a.contains("shift") { flags.insert(.maskShift) }
            if a.contains("cmd") { flags.insert(.maskCommand) }
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
                e.flags = flags
                e.post(tap: .cghidEventTap)
            }
        case "autostart":
            Autostart.shared.set(arg == "on")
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
            log.notice("СТАТУС autostart=\(Autostart.shared.status.rawValue)")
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
