import AppKit
import KeyboardShortcuts

/// Экспорт, импорт и автобэкап настроек одним JSON-файлом.
/// В файл попадают все наши ключи UserDefaults, кроме служебных (`internal.`), системных (`NS…`, `Apple…`, `com.apple.`)
/// и состояния обновлений (`SU…`, кроме выбора пользователя).
@Observable public final class SettingsTransfer {
    nonisolated deinit {}
    public static let shared = SettingsTransfer()

    static let format = 1
    static let backupFolderKey = "internal.backupFolder"
    static let lastBackupKey = "internal.lastBackup"

    public private(set) var lastBackup: Date?
    public private(set) var lastError: String?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var pending: DispatchWorkItem?
    /// Пишем свою отметку о бэкапе — уведомление об этом изменении не повод для нового бэкапа.
    @ObservationIgnored private var writingOwn = false
    private let log = Log.logger("Settings")

    private init() {
        lastBackup = UserDefaults.standard.object(forKey: Self.lastBackupKey) as? Date
        backupFolder = UserDefaults.standard.string(forKey: Self.backupFolderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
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

    /// Ключи обновлений, которые выбирает пользователь. Остальные `SU…` — служебное состояние
    /// (время последней проверки и т. п.): в бэкапе не нужны и меняются сами.
    static let updaterChoices: Set<String> = ["SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUScheduledCheckInterval"]

    static func isExportable(_ key: String) -> Bool {
        if key.hasPrefix("SU") { return updaterChoices.contains(key) }
        return !(key.hasPrefix("internal.") || key.hasPrefix("NS") || key.hasPrefix("Apple") || key.hasPrefix("com.apple."))
    }

    static func encoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    static func decoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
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
        return try Self.encoder().encode(file)
    }

    public func export(to url: URL) throws {
        try exportData().write(to: url, options: .atomic)
        log.info("Настройки экспортированы в \(url.path, privacy: .public)")
    }

    // MARK: Импорт

    /// Импорт заменяет настройки: ключи из файла записываются, а наших ключей, которых в файле нет
    /// (в бэкапе они стояли по умолчанию), больше не будет. Возвращает число ключей.
    @discardableResult
    public func importSettings(from url: URL) throws -> Int {
        let file: File
        do { file = try Self.decoder().decode(File.self, from: Data(contentsOf: url)) }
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
        // Сочетание, которого нет в файле, в бэкапе стояло по умолчанию — его и записываем: само умолчание
        // библиотека пишет только при первом обращении к имени, то есть до следующего запуска сочетания бы не было.
        var defaults: [String: String] = [:]
        for item in HotkeyConflicts.allItems() {
            if let s = item.name.defaultShortcut, let data = try? JSONEncoder().encode(s), let json = String(data: data, encoding: .utf8) {
                defaults[prefix + item.name.rawValue] = json
            }
        }
        for k in stored where file.settings[k] == nil {
            if let json = defaults[k] { d.set(json, forKey: k) } else { d.removeObject(forKey: k) }
        }
        let current = d.persistentDomain(forName: Log.subsystem)?.keys.filter { Self.isExportable($0) && !$0.hasPrefix(prefix) } ?? []
        for k in current where file.settings[k] == nil { d.removeObject(forKey: k) }
        for (k, v) in file.settings where Self.isExportable(k) { d.set(v.any, forKey: k) }
        KeyboardShortcuts.enable(live)
        log.notice("Импортировано ключей: \(file.settings.count)")
        return file.settings.count
    }

    // MARK: Автобэкап

    /// Папка автобэкапа; nil — автобэкап выключен. Хранимое свойство, чтобы страница настроек видела смену.
    public var backupFolder: URL? {
        didSet {
            UserDefaults.standard.set(backupFolder?.path, forKey: Self.backupFolderKey)
            if backupFolder != nil {
                backupNow()
            } else {
                pending?.cancel()
                pending = nil
                lastError = nil
            }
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
            MainActor.assumeIsolated {
                guard self?.writingOwn == false else { return }
                self?.scheduleBackup()
            }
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
            // Сравниваем только настройки: дата экспорта меняется всегда. И сравниваем в том виде, в каком они
            // лежат в файле: даты там с точностью до секунды, поэтому значения из памяти сперва кодируем так же.
            if !force, let old = try? Data(contentsOf: url),
               let f = try? Self.decoder().decode(File.self, from: old),
               let saved = try? Self.encoder().encode(f.settings),
               let now = try? Self.encoder().encode(snapshot()),
               saved == now { return }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try export(to: url)
            lastBackup = Date()
            lastError = nil
            writingOwn = true
            UserDefaults.standard.set(lastBackup, forKey: Self.lastBackupKey)
            writingOwn = false
        } catch {
            lastError = String(localized: "Бэкап не записан: \(error.localizedDescription)")
            log.error("\(self.lastError ?? "", privacy: .public)")
        }
    }
}
