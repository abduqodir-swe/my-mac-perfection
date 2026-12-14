import AppKit
import Core
import IOKit

/// Не спать с закрытой крышкой. Обычный запрет сна macOS при закрытой крышке не слушает (без внешнего
/// монитора), работает только системный `pmset disablesleep 1`, а он требует прав администратора.
/// Права берём один раз: правило в /etc/sudoers.d разрешает этому пользователю без пароля ровно две
/// команды — включить и выключить этот запрет, больше ничего.
/// Запрет нельзя оставлять висеть: Mac в сумке не уснёт никогда. Поэтому его снимают выключение
/// «Не спать», выход из приложения и следующий запуск (если запрет остался после сбоя).
public nonisolated enum LidAwake {
    /// Файлы с точкой в имени sudo из sudoers.d не читает.
    static let rulePath = "/etc/sudoers.d/mymacperfection-awake"
    static let onCommand = ["/usr/bin/pmset", "-a", "disablesleep", "1"]
    static let offCommand = ["/usr/bin/pmset", "-a", "disablesleep", "0"]

    private static let queue = DispatchQueue(label: "mmp.lidawake", qos: .userInitiated)
    private static let log = Log.logger("system")

    /// У Mac есть крышка (ноутбук).
    static let hasLid: Bool = {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard svc != 0 else { return false }
        defer { IOObjectRelease(svc) }
        return IORegistryEntryCreateCFProperty(svc, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0) != nil
    }()

    /// Правило уже положено.
    static var ruleInstalled: Bool { FileManager.default.fileExists(atPath: rulePath) }

    /// Запрет сна сейчас включён в системе (кем угодно).
    static var sleepDisabled: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n").contains { line in
            let parts = line.split(whereSeparator: \.isWhitespace)
            return parts.count >= 2 && parts[0] == "SleepDisabled" && parts[1] == "1"
        }
    }

    /// Положить правило: один раз спросит пароль администратора системным окном. false — отменили или не вышло.
    @MainActor static func installRule() -> Bool {
        let user = NSUserName()
        // Имя пользователя попадёт в sudoers — только безопасные символы.
        guard !user.isEmpty, user.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }), user.first != "-" else {
            log.error("Не спать с крышкой: необычное имя пользователя, правило не кладу")
            return false
        }
        let rule = "\(user) ALL=(root) NOPASSWD: \(onCommand.joined(separator: " ")), \(offCommand.joined(separator: " "))\n"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mmp-awake-\(UUID().uuidString)")
        guard (try? rule.write(to: tmp, atomically: true, encoding: .utf8)) != nil else { return false }
        defer { try? FileManager.default.removeItem(at: tmp) }
        // visudo проверяет синтаксис до установки: битое правило сломало бы sudo целиком.
        let shell = "/usr/sbin/visudo -cf \(quoted(tmp.path)) && /usr/bin/install -m 0440 -o root -g wheel \(quoted(tmp.path)) \(rulePath)"
        let ok = runAsAdmin(shell, prompt: String(localized: "My Mac Perfection хочет разрешение не давать Mac уснуть с закрытой крышкой."))
        log.notice("Не спать с крышкой: правило \(ok && ruleInstalled ? "положено" : "не положено", privacy: .public)")
        return ok && ruleInstalled
    }

    /// Убрать правило (удаление приложения). Перед этим возвращает сон.
    @MainActor public static func uninstallRule() {
        guard ruleInstalled else { return }
        set(false, wait: true)
        _ = runAsAdmin("/bin/rm -f \(rulePath)", prompt: String(localized: "My Mac Perfection убирает своё разрешение для режима «Не спать»."))
    }

    /// Включить или выключить запрет сна. Без правила — ничего (вернёт false).
    @discardableResult
    static func set(_ on: Bool, wait: Bool = false) -> Bool {
        guard ruleInstalled else { return false }
        let work: @Sendable () -> Void = {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            p.arguments = ["-n"] + (on ? onCommand : offCommand)
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                p.waitUntilExit()
                if p.terminationStatus != 0 { log.error("Не спать с крышкой: sudo вернул \(p.terminationStatus)") }
                else { log.notice("Не спать с крышкой: запрет сна \(on ? "включён" : "снят", privacy: .public)") }
            } catch {
                log.error("Не спать с крышкой: sudo не запустился")
            }
        }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
        return true
    }

    /// Запуск: если запрет остался от прошлого раза (сбой, принудительный выход) — снять.
    static func cleanupAtLaunch() {
        guard ruleInstalled else { return }
        queue.async {
            if sleepDisabled {
                log.notice("Не спать с крышкой: запрет сна остался с прошлого раза — снимаю")
                set(false)
            }
        }
    }

    private static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Системное окно пароля администратора (AppleScript «with administrator privileges»).
    @MainActor private static func runAsAdmin(_ shell: String, prompt: String) -> Bool {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let src = "do shell script \"\(esc(shell))\" with prompt \"\(esc(prompt))\" with administrator privileges"
        var err: NSDictionary?
        NSApp.activate(ignoringOtherApps: true)
        _ = NSAppleScript(source: src)?.executeAndReturnError(&err)
        if let err { log.error("Не спать с крышкой: \(String(describing: err["NSAppleScriptErrorMessage"]), privacy: .public)") }
        return err == nil
    }
}
