import Foundation

/// Короткий журнал событий для отчёта о падении. Пишется сразу на диск, поэтому переживает падение.
/// Сюда попадают только события из нашего кода с заранее известным текстом (запуск, модули, сон, экраны):
/// никаких названий песен, окон, файлов и текстов ошибок системы. Обычный лог (`Log`) в отчёт не идёт.
public nonisolated final class Trail: @unchecked Sendable {
    public struct Event: Codable, Sendable, Equatable {
        public var at: Date
        public var category: String
        public var message: String
    }

    public static let shared = Trail(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Log.subsystem, isDirectory: true))

    static let keep = 200
    static let endMark = "Обычный выход"

    private let lock = NSLock()
    private let url: URL
    private let previousURL: URL
    private var handle: FileHandle?
    private var events: [Event] = []
    private var written = 0

    init(directory: URL) {
        url = directory.appendingPathComponent("trail.jsonl")
        previousURL = directory.appendingPathComponent("trail.previous.jsonl")
    }

    /// Новый запуск: журнал прошлого откладывается, начинается чистый.
    public func begin() {
        lock.withLock {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: previousURL)
            try? fm.moveItem(at: url, to: previousURL)
            events = []
            open()
        }
    }

    public func add(_ category: String, _ message: String) {
        lock.withLock {
            guard handle != nil else { return }
            let e = Event(at: Date(), category: category, message: message)
            events.append(e)
            if events.count > Self.keep { events.removeFirst(events.count - Self.keep) }
            // Файл не растёт бесконечно: раз в 400 строк переписываем последними 200.
            if written >= Self.keep * 2 { open(); events.forEach(write) } else { write(e) }
        }
    }

    /// Обычный выход: по этой отметке видно, что прошлый запуск не упал.
    public func end() { add("App", Self.endMark) }

    /// События прошлого запуска.
    public func previous() -> [Event] {
        guard let text = try? String(contentsOf: previousURL, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        // Последняя строка могла не дописаться — пропускаем.
        return text.split(separator: "\n").compactMap { try? decoder.decode(Event.self, from: Data($0.utf8)) }.suffix(Self.keep)
    }

    private func open() {
        try? handle?.close()
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try? FileHandle(forWritingTo: url)
        written = 0
    }

    private func write(_ e: Event) {
        guard var data = try? JSONEncoder().encode(e) else { return }
        data.append(0x0A)
        try? handle?.write(contentsOf: data)
        written += 1
    }
}
