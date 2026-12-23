import AppKit
import Foundation

/// Системный Dock: прячем, пока работает наш, и возвращаем ровно как было.
///
/// Прячем через автоскрытие с огромной задержкой появления (autohide + autohide-delay 1000) и перезапуск
/// Dock. Исходные значения пишутся в файл восстановления до первого изменения. Пока файл есть, Dock
/// считается спрятанным нами: его вернёт выход, выключение модуля, следующий запуск без модуля или сторож —
/// маленький процесс sh, который ждёт конца нашего процесса (в том числе падения) и возвращает Dock сам.
nonisolated enum SystemDock {
    struct Saved: Codable {
        /// nil — ключа не было, при возврате его надо удалить.
        var autohide: Bool?
        var delay: Double?
        /// Процесс, который спрятал Dock: только его сторож вправе вернуть Dock после его конца.
        var owner: Int32?

        /// Наша задержка, прочитанная как «исходная» (прошлый запуск не успел вернуть Dock), — не выбор
        /// пользователя: с ней Dock после выхода остался бы спрятан навсегда.
        var withoutOurDelay: Saved {
            var s = self
            if let d = delay, d >= SystemDock.ourDelay { s.delay = nil }
            return s
        }
    }

    private static let domain = "com.apple.dock"

    static var restoreFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "mymacperfection", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("dock-restore.json")
    }

    /// Dock сейчас спрятан нами (есть файл восстановления).
    static var hiddenByUs: Bool { FileManager.default.fileExists(atPath: restoreFile.path) }

    /// Значения системного Dock, как их видит пользователь (не наши временные).
    static var original: Saved {
        if let d = try? Data(contentsOf: restoreFile), let s = try? JSONDecoder().decode(Saved.self, from: d) { return s.withoutOurDelay }
        return current()
    }

    private static func current() -> Saved {
        let d = UserDefaults(suiteName: domain)
        return Saved(autohide: d?.object(forKey: "autohide") as? Bool,
                     delay: (d?.object(forKey: "autohide-delay") as? NSNumber)?.doubleValue)
    }

    /// Задержка, которой мы прячем Dock.
    static let ourDelay = 1000.0

    // MARK: Спрятать и вернуть

    nonisolated(unsafe) private static var watchdog: Process?
    /// Вход сторожа: пишущий конец есть только у нас, ядро закроет его, когда наш процесс завершится.
    nonisolated(unsafe) private static var lifeline: Pipe?
    /// Исходные значения в памяти: если файл восстановления кто-то удалил, пока Dock спрятан, — записать снова.
    nonisolated(unsafe) private static var memory: Saved?

    /// Пока наш Док работает, запись о спрятанном системном Dock должна лежать на диске (её читает сторож).
    static func ensureRecord() {
        guard let m = memory, !hiddenByUs, let data = try? JSONEncoder().encode(m) else { return }
        try? data.write(to: restoreFile, options: .atomic)
    }

    nonisolated(unsafe) private static var rehiddenAt = Date.distantPast

    /// Пока наш Док работает, автоскрытие системного могли выключить (⌥⌘D, Системные настройки) —
    /// тогда на экране оба. Прячем снова, не чаще раза в 30 с. true — пришлось прятать.
    static func ensureHidden() -> Bool {
        guard memory != nil else { return false }
        let now = current()
        guard now.autohide != true || (now.delay ?? 0) < ourDelay, Date().timeIntervalSince(rehiddenAt) > 30 else { return false }
        rehiddenAt = Date()
        conceal()
        return true
    }

    private static func conceal() {
        run("/usr/bin/defaults", ["write", domain, "autohide", "-bool", "true"])
        run("/usr/bin/defaults", ["write", domain, "autohide-delay", "-float", "1000"])
        run("/usr/bin/killall", ["Dock"])
    }

    /// Спрятать системный Dock и поставить сторожа. Повторный вызов не трогает сохранённые значения.
    static func hide() {
        // Значения пользователя пишутся один раз; при повторном прятании (новый запуск после сбоя)
        // сохраняются прежние, меняется только владелец.
        var saved = hiddenByUs ? original : current().withoutOurDelay
        saved.owner = ProcessInfo.processInfo.processIdentifier
        memory = saved
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: restoreFile, options: .atomic) }
        conceal()
        startWatchdog()
    }

    /// Вернуть системный Dock, если его прятали мы.
    static func restore() {
        stopWatchdog()
        memory = nil
        guard hiddenByUs else { return }
        let s = original
        run("/bin/sh", ["-c", restoreScript(s)])
        try? FileManager.default.removeItem(at: restoreFile)
    }

    /// Команды возврата исходных значений и перезапуска Dock.
    private static func restoreScript(_ s: Saved) -> String {
        var cmds: [String] = []
        if let a = s.autohide {
            cmds.append("/usr/bin/defaults write \(domain) autohide -bool \(a ? "true" : "false")")
        } else {
            cmds.append("/usr/bin/defaults delete \(domain) autohide 2>/dev/null")
        }
        if let d = s.delay {
            cmds.append("/usr/bin/defaults write \(domain) autohide-delay -float \(d)")
        } else {
            cmds.append("/usr/bin/defaults delete \(domain) autohide-delay 2>/dev/null")
        }
        cmds.append("/usr/bin/killall Dock")
        return cmds.joined(separator: "; ")
    }

    // MARK: Сторож

    /// Процесс, который переживёт нас: дождётся конца нашего процесса и, если файл восстановления остался,
    /// вернёт Dock. Обычный выход файл удаляет, и сторож просто завершается.
    /// Ждёт без опроса: `read` спит, пока вход не закроется, — а закроется он только с концом нашего процесса
    /// (в том числе при падении).
    private static func startWatchdog() {
        guard watchdog == nil else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        let file = restoreFile.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        read line
        if /usr/bin/grep -q '"owner":\(pid)[,}]' '\(file)' 2>/dev/null; then \(restoreScript(original)); /usr/bin/grep -q '"owner":\(pid)[,}]' '\(file)' 2>/dev/null && /bin/rm -f '\(file)'; fi
        """
        let life = Pipe()
        // Пишущий конец не должен достаться ни сторожу, ни другим нашим дочерним процессам:
        // иначе вход не закроется вместе с нами.
        _ = fcntl(life.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        p.standardInput = life
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            watchdog = p
            lifeline = life
        } catch {}
    }

    /// Сначала убить сторожа (SIGKILL — без шанса дочитать вход), потом закрыть вход.
    /// Наоборот нельзя: закрытый вход разбудит `read`, и сторож вернёт Dock второй раз.
    private static func stopWatchdog() {
        if let p = watchdog, p.isRunning {
            kill(p.processIdentifier, SIGKILL)
            p.waitUntilExit()
        }
        watchdog = nil
        if let life = lifeline {
            try? life.fileHandleForWriting.close()
            try? life.fileHandleForReading.close()
        }
        lifeline = nil
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
    }
}
