import AppKit
import KeyboardShortcuts

/// Экспорт, импорт и автобэкап настроек одним JSON-файлом.
/// В файл попадают все наши ключи UserDefaults, кроме служебных (`internal.`) и системных (`NS…`, `Apple…`, `com.apple.`).
@Observable public final class SettingsTransfer {
    public static let shared = SettingsTransfer()

    static let format = 1
    static let backupFolderKey = "internal.backupFolder"
    static let lastBackupKey = "internal.lastBackup"

    public private(set) var lastBackup: Date?
    public private(set) var lastError: String?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var pending: DispatchWorkItem?
    private let log = Log.logger("Settings")

    private init() {
        lastBackup = UserDefaults.standard.object(forKey: Self.lastBackupKey) as? Date
    }

    // MARK: Экспорт

    struct File: Codable {
        var format: Int
        var app: String
        var version: String
        var exportedAt: Date
        var settings: [String: Value]
    }

    /// Значение UserDefaults с типом: JSON сам по себе не отличает Bool от числа и не умеет Data и Date.
    indirect enum Value: Codable, Equatable {
        case bool(Bool), int(Int), double(Double), string(String), date(Date), data(Data)
        case array([Value]), dict([String: Value])

        init?(_ any: Any) {
            switch any {
            case let n as NSNumber:
                if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
                else if CFNumberIsFloatType(n) { self = .double(n.doubleValue) }
                else { self = .int(n.intValue) }
            case let s as String: self = .string(s)
            case let d as Date: self = .date(d)
            case let d as Data: self = .data(d)
            case let a as [Any]: self = .array(a.compactMap(Value.init))
            case let d as [String: Any]: self = .dict(d.compactMapValues(Value.init))
            default: return nil
            }
        }

        // В файле значение выглядит как {"string": "lively"} — тип и значение, без служебных ключей.
        enum Kind: String, CodingKey { case bool, int, double, string, date, data, array, dict }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Kind.self)
            guard let k = c.allKeys.first else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Пустое значение"))
            }
            switch k {
            case .bool: self = .bool(try c.decode(Bool.self, forKey: k))
            case .int: self = .int(try c.decode(Int.self, forKey: k))
            case .double: self = .double(try c.decode(Double.self, forKey: k))
            case .string: self = .string(try c.decode(String.self, forKey: k))
            case .date: self = .date(try c.decode(Date.self, forKey: k))
            case .data: self = .data(try c.decode(Data.self, forKey: k))
            case .array: self = .array(try c.decode([Value].self, forKey: k))
            case .dict: self = .dict(try c.decode([String: Value].self, forKey: k))
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Kind.self)
            switch self {
            case .bool(let v): try c.encode(v, forKey: .bool)
            case .int(let v): try c.encode(v, forKey: .int)
            case .double(let v): try c.encode(v, forKey: .double)
            case .string(let v): try c.encode(v, forKey: .string)
            case .date(let v): try c.encode(v, forKey: .date)
            case .data(let v): try c.encode(v, forKey: .data)
            case .array(let v): try c.encode(v, forKey: .array)
            case .dict(let v): try c.encode(v, forKey: .dict)
            }
        }

        var any: Any {
            switch self {
            case .bool(let v): v
            case .int(let v): v
            case .double(let v): v
            case .string(let v): v
            case .date(let v): v
            case .data(let v): v
            case .array(let v): v.map(\.any)
            case .dict(let v): v.mapValues(\.any)
            }
        }
    }

    static func isExportable(_ key: String) -> Bool {
        !(key.hasPrefix("internal.") || key.hasPrefix("NS") || key.hasPrefix("Apple") || key.hasPrefix("com.apple."))
    }

    func snapshot() -> [String: Value] {
        let domain = UserDefaults.standard.persistentDomain(forName: Log.subsystem) ?? [:]
        return domain.filter { Self.isExportable($0.key) }.compactMapValues(Value.init)
    }

    public func exportData() throws -> Data {
        let info = Bundle.main.infoDictionary
        let file = File(format: Self.format,
                        app: info?["CFBundleName"] as? String ?? "My Mac Perfection",
                        version: info?["CFBundleShortVersionString"] as? String ?? "?",
                        exportedAt: Date(), settings: snapshot())
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(file)
    }

    public func export(to url: URL) throws {
        try exportData().write(to: url, options: .atomic)
        log.info("Настройки экспортированы в \(url.path, privacy: .public)")
    }

    // MARK: Импорт

    /// Импорт: ключи из файла записываются поверх текущих. Возвращает число ключей.
    @discardableResult
    public func importSettings(from url: URL) throws -> Int {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let file: File
        do { file = try dec.decode(File.self, from: Data(contentsOf: url)) }
        catch { throw ModuleError(String(localized: "Файл не похож на экспорт настроек: \(error.localizedDescription)")) }
        guard file.format <= Self.format else {
            throw ModuleError(String(localized: "Файл из более новой версии приложения (формат \(file.format)). Обнови приложение."))
        }
        let d = UserDefaults.standard
        // Сочетания KeyboardShortcuts регистрируются при записи через библиотеку, а мы пишем ключи напрямую:
        // старые сочетания отпускаем до записи, новые регистрируем после — только у тех, что держались
        // или чей модуль работает.
        let prefix = "KeyboardShortcuts_"
        let stored = d.persistentDomain(forName: Log.subsystem)?.keys.filter { $0.hasPrefix(prefix) } ?? []
        let names = Set(stored + file.settings.keys.filter { $0.hasPrefix(prefix) })
            .map { KeyboardShortcuts.Name(String($0.dropFirst(prefix.count))) }
        let live = names.filter { KeyboardShortcuts.isEnabled(for: $0) || Hotkeys.isLive($0) }
        KeyboardShortcuts.disable(names)
        for (k, v) in file.settings where Self.isExportable(k) { d.set(v.any, forKey: k) }
        KeyboardShortcuts.enable(live)
        log.notice("Импортировано ключей: \(file.settings.count)")
        return file.settings.count
    }

    // MARK: Автобэкап

    public var backupFolder: URL? {
        get { UserDefaults.standard.string(forKey: Self.backupFolderKey).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set {
            UserDefaults.standard.set(newValue?.path, forKey: Self.backupFolderKey)
            if newValue != nil { backupNow() }
        }
    }

    public var backupFileName: String {
        let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "My Mac Perfection"
        return String(localized: "\(name) — настройки.json")
    }

    /// Следить за изменениями настроек и через 3 с тишины писать бэкап, если что-то поменялось.
    public func startAutoBackup() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleBackup() }
        }
        backupIfChanged()
    }

    private func scheduleBackup() {
        guard backupFolder != nil else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.backupIfChanged() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    public func backupNow() { backupIfChanged(force: true) }

    private func backupIfChanged(force: Bool = false) {
        guard let folder = backupFolder else { return }
        // Бэкап, начатый при другом языке интерфейса, продолжаем писать в тот же файл.
        let name = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "My Mac Perfection"
        let russian = folder.appendingPathComponent("\(name) — настройки.json")
        let url = FileManager.default.fileExists(atPath: russian.path) ? russian : folder.appendingPathComponent(backupFileName)
        do {
            // Сравниваем только настройки: дата экспорта меняется всегда.
            if !force, let old = try? Data(contentsOf: url) {
                let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
                if let f = try? dec.decode(File.self, from: old), f.settings == snapshot() { return }
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try export(to: url)
            lastBackup = Date()
            lastError = nil
            UserDefaults.standard.set(lastBackup, forKey: Self.lastBackupKey)
        } catch {
            lastError = String(localized: "Бэкап не записан: \(error.localizedDescription)")
            log.error("\(self.lastError ?? "", privacy: .public)")
        }
    }
}
