import Foundation

/// Симуляторы и их среды — через simctl, не файлами: иначе CoreSimulator не узнает, что их нет.
/// Это удаление насовсем (не в Корзину), поэтому всегда «Проверь» и отдельный вопрос перед очисткой.
nonisolated enum Simulators {
    /// simctl из выбранного Xcode. Через xcrun не идём: на Mac без инструментов он открывает окно установки.
    static var tool: String? {
        guard let dev = Proc.run("/usr/bin/xcode-select", ["-p"]).flatMap({ String(data: $0, encoding: .utf8) })?
            .trimmingCharacters(in: .whitespacesAndNewlines), !dev.isEmpty else { return nil }
        let path = dev + "/usr/bin/simctl"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    struct Device: Decodable {
        let udid: String
        let name: String
        let state: String
        let isAvailable: Bool?
        let lastUsedAt: String?
        let lastBootedAt: String?
        let dataPathSize: Int64?
        let availabilityError: String?
    }

    struct Runtime: Decodable {
        let identifier: String
        let version: String?
        let kind: String?
        let deletable: Bool?
        let sizeBytes: Int64?
        let platformIdentifier: String?
        let runtimeIdentifier: String?
        let lastUsedAt: String?
        let state: String?
    }

    /// nil — simctl не ответил (иначе «пустой список» неотличим от «ничего нет»).
    static func devicesList(_ tool: String) -> [String: [Device]]? {
        struct List: Decodable { let devices: [String: [Device]] }
        guard let d = Proc.run(tool, ["list", "devices", "-j"]) else { return nil }
        return (try? JSONDecoder().decode(List.self, from: d))?.devices
    }

    static func runtimesList(_ tool: String) -> [Runtime]? {
        guard let d = Proc.run(tool, ["runtime", "list", "-j"]),
              let m = try? JSONDecoder().decode([String: Runtime].self, from: d) else { return nil }
        return m.values.map { $0 }
    }

    static func devices(_ tool: String) -> [String: [Device]] { devicesList(tool) ?? [:] }

    static func runtimes(_ tool: String) -> [Runtime] { runtimesList(tool) ?? [] }

    /// Строки для «Dev-мусора»: выключенные симуляторы от 50 МБ (недоступные — любые) и среды-образы,
    /// которые можно удалить. Среды из системных загрузок (cryptex) не предлагаем: место не освободится.
    static func items() -> [CleanItem] {
        guard let tool else { return [] }
        let all = devices(tool)
        var out: [CleanItem] = []
        let home = SafePaths.home.appendingPathComponent("Library/Developer/CoreSimulator/Devices")
        for (runtime, list) in all {
            for d in list where d.state == "Shutdown" {
                let dir = home.appendingPathComponent(d.udid)
                let size = d.dataPathSize ?? Sizer.size(of: dir)
                let available = d.isAvailable ?? true
                guard !available || size >= 50 * 1_000_000 else { continue }
                let reason: String
                if !available {
                    reason = String(localized: "Его среда удалена, запустить нельзя")
                } else if let used = date(d.lastUsedAt ?? d.lastBootedAt) {
                    reason = String(localized: "Запускался \(FileScan.relative(used)) · удалится насовсем")
                } else {
                    reason = String(localized: "Ни разу не запускался · удалится насовсем")
                }
                var item = CleanItem(category: .dev, title: String(localized: "Симулятор: \(d.name) · \(runtimeName(runtime))"), reason: reason,
                                     safety: .review, urls: [dir], size: size)
                item.action = .simDevice(d.udid)
                out.append(item)
            }
        }
        for r in runtimes(tool) where r.deletable == true && r.kind == "Disk Image" && (r.sizeBytes ?? 0) > 0 {
            let users = all[r.runtimeIdentifier ?? ""]?.count ?? 0
            let name = "\(platformName(r.platformIdentifier)) \(r.version ?? "")"
            let reason = users > 0
                ? String(localized: "\(users) симулятор(ов) на ней станут недоступны · удалится насовсем", comment: "plural")
                : String(localized: "Скачается заново в настройках Xcode · удалится насовсем")
            var item = CleanItem(category: .dev, title: String(localized: "Среда симуляторов: \(name)"), reason: reason,
                                 safety: .review, urls: [], size: r.sizeBytes ?? 0, key: "runtime:" + r.identifier)
            item.action = .simRuntime(r.identifier)
            out.append(item)
        }
        return out
    }

    /// Удалить. Успех — только если его больше нет в списке simctl (код выхода не в счёт).
    static func delete(_ items: [CleanItem]) -> (deleted: [CleanItem], failed: [(String, String)]) {
        guard let tool else { return ([], items.map { ($0.title, String(localized: "Нет Xcode")) }) }
        var deleted: [CleanItem] = []
        var failed: [(String, String)] = []
        for item in items {
            switch item.action {
            case let .simDevice(udid):
                // Включили, пока шёл поиск, — не трогаем.
                // Список не прочитался — не считаем, что симулятора нет.
                guard let before = devicesList(tool) else { failed.append((item.title, String(localized: "Не удалось прочитать список simctl"))); continue }
                let now = before.values.flatMap { $0 }.first { $0.udid == udid }
                guard let now else { deleted.append(item); continue }
                guard now.state == "Shutdown" else { failed.append((item.title, String(localized: "Симулятор запущен"))); continue }
                _ = Proc.run(tool, ["delete", udid], timeout: 60)
                // Пропал из списка — успех; список не прочитался — нет подтверждения.
                guard let after = devicesList(tool) else { failed.append((item.title, String(localized: "Не удалось прочитать список simctl"))); continue }
                let still = after.values.flatMap { $0 }.contains { $0.udid == udid }
                if still { failed.append((item.title, String(localized: "simctl не удалил"))) } else { deleted.append(item) }
            case let .simRuntime(id):
                _ = Proc.run(tool, ["runtime", "delete", id], timeout: 60)
                // Команда возвращается сразу — ждём, пока среда пропадёт из списка (до минуты).
                var gone = false
                for _ in 0..<60 {
                    // Список не прочитался — это не «среда пропала»: ждём дальше.
                    if let list = runtimesList(tool), !list.contains(where: { $0.identifier == id }) { gone = true; break }
                    Thread.sleep(forTimeInterval: 1)
                }
                if gone { deleted.append(item) } else { failed.append((item.title, String(localized: "Среда всё ещё на месте"))) }
            case .trash:
                continue
            }
        }
        return (deleted, failed)
    }

    static func runtimeName(_ id: String) -> String {
        // com.apple.CoreSimulator.SimRuntime.iOS-18-2 → iOS 18.2
        guard let last = id.split(separator: ".").last else { return id }
        let parts = last.split(separator: "-")
        guard let os = parts.first else { return String(last) }
        return ([String(os)] + [parts.dropFirst().joined(separator: ".")]).joined(separator: " ")
    }

    static func platformName(_ id: String?) -> String {
        switch id {
        case "com.apple.platform.iphonesimulator": "iOS"
        case "com.apple.platform.watchsimulator": "watchOS"
        case "com.apple.platform.appletvsimulator": "tvOS"
        case "com.apple.platform.xrsimulator": "visionOS"
        default: String(localized: "Симулятор")
        }
    }

    private static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}

/// Внешние программы (simctl, codesign): запустить и дождаться.
nonisolated enum Proc {
    /// Запустить и дождаться (не дольше `timeout`); вывод — stdout.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 20, env: [String: String]? = nil) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let env { p.environment = env }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let handle = pipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            box.data = handle.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            return nil
        }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? box.data : nil
    }
}
