import AppKit
import Core
import CryptoKit
import GRDB
import os

/// Запись истории буфера. Содержимое (данные по типам) хранится отдельно и читается при вставке.
struct ClipItem: Identifiable, Equatable {
    nonisolated enum Kind: String, Sendable { case text, rich, link, color, image, file }

    var id: Int64
    var firstCopiedAt: Date
    var lastCopiedAt: Date
    var copies: Int
    var pin: String?          // буква закрепления: ⌘+буква в панели; nil — не закреплено
    var app: String?          // bundle id приложения, откуда скопировано
    var title: String         // одна строка для списка и поиска
    var kind: Kind
    var hash: String
    var imageSize: CGSize?    // для картинок — размер, для превью и подписи
}

nonisolated struct ClipContent: Sendable {
    let type: String
    let data: Data
}

/// Хранилище истории: SQLite через GRDB в Application Support. Метаданные всех записей держим в памяти —
/// поиск по нескольким тысячам строк быстрый и без индекса; данные (картинки, RTF) читаются по запросу.
@Observable final class ClipboardStore {
    nonisolated deinit {}
    private(set) var items: [ClipItem] = []
    @ObservationIgnored private var db: DatabaseQueue?
    private let log = Log.logger("clipboard")

    /// Если база была повреждена: куда переехал старый файл. Модуль показывает тост и сбрасывает.
    @ObservationIgnored var recoveredFrom: URL?
    /// Общий объём картинок (без закреплённых) — больше не храним, самые старые уходят.
    nonisolated static let imageBytesLimit = 400_000_000
    @ObservationIgnored private var compacting = false

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Log.subsystem, isDirectory: true)
        let file = dir.appendingPathComponent("clipboard.sqlite")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try open(file)
        } catch {
            log.error("Хранилище буфера не открылось: \(error.localizedDescription, privacy: .public)")
            // Битый файл: не удаляем, а переименовываем (история может пригодиться) и начинаем с чистой базы.
            guard Self.isCorruption(error) else { return }
            db = nil
            if let moved = Self.moveAside(file) {
                log.error("База буфера повреждена, перенесена: \(moved.lastPathComponent, privacy: .public)")
                do {
                    try open(file)
                    recoveredFrom = moved
                } catch {
                    db = nil
                    log.error("Новая база буфера не создалась: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func open(_ file: URL) throws {
        let queue = try DatabaseQueue(path: file.path)
        try Self.migrator.migrate(queue)
        Self.harden(file)
        db = queue
        try reload()
    }

    /// История буфера может содержать чувствительный текст: доступ только владельцу и без бэкапа в Time Machine.
    private static func harden(_ file: URL) {
        let fm = FileManager.default
        for ext in ["", "-wal", "-shm"] {
            var url = URL(fileURLWithPath: file.path + ext)
            guard fm.fileExists(atPath: url.path) else { continue }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    /// SQLite говорит «файл не база» или «база испорчена» — только такие ошибки лечим переименованием.
    private static func isCorruption(_ error: Error) -> Bool {
        guard let e = error as? DatabaseError else { return false }
        return e.extendedResultCode.primaryResultCode == .SQLITE_CORRUPT || e.extendedResultCode.primaryResultCode == .SQLITE_NOTADB
    }

    /// Переименовать файл базы (и -wal/-shm рядом) в clipboard.corrupt-<дата>.sqlite. nil — не вышло.
    private static func moveAside(_ file: URL) -> URL? {
        let fm = FileManager.default
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        let target = file.deletingLastPathComponent().appendingPathComponent("clipboard.corrupt-\(stamp).sqlite")
        do {
            try fm.moveItem(at: file, to: target)
        } catch { return nil }
        for ext in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: file.path + ext)
            if fm.fileExists(atPath: side.path) { try? fm.moveItem(at: side, to: URL(fileURLWithPath: target.path + ext)) }
        }
        return target
    }

    /// Буквы закрепов, которые не заняты клавишами панели (⌘ + буква): без a, c, d, f, p, q, v, w, x, z.
    nonisolated static let pinLetters = "beghijklmnorstuy"

    private static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "item") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("firstCopiedAt", .datetime).notNull()
                t.column("lastCopiedAt", .datetime).notNull()
                t.column("copies", .integer).notNull().defaults(to: 1)
                t.column("pin", .text)
                t.column("app", .text)
                t.column("title", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("hash", .text).notNull().unique()
                t.column("imageWidth", .double)
                t.column("imageHeight", .double)
            }
            try db.create(table: "content") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("itemId", .integer).notNull().indexed().references("item", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("type", .text).notNull()
                t.column("value", .blob).notNull()
            }
        }
        // Прежние закрепы на «c» перехватывали ⌘C панели — переносим на свободную букву (нет свободной — как было).
        m.registerMigration("v2-pin-not-c") { db in
            let used = Set(try String.fetchAll(db, sql: "SELECT pin FROM item WHERE pin IS NOT NULL"))
            guard used.contains("c"), let free = Self.pinLetters.map(String.init).first(where: { !used.contains($0) }) else { return }
            try db.execute(sql: "UPDATE item SET pin = ? WHERE pin = 'c'", arguments: [free])
        }
        return m
    }

    func reload() throws {
        guard let db else { return }
        items = try db.read { db in
            try GRDB.Row.fetchAll(db, sql: "SELECT * FROM item").map(Self.item)
        }
    }

    private static func item(_ r: GRDB.Row) -> ClipItem {
        let w: Double? = r["imageWidth"], h: Double? = r["imageHeight"]
        return ClipItem(id: r["id"], firstCopiedAt: r["firstCopiedAt"], lastCopiedAt: r["lastCopiedAt"],
                        copies: r["copies"], pin: r["pin"], app: r["app"], title: r["title"],
                        kind: ClipItem.Kind(rawValue: r["kind"]) ?? .text, hash: r["hash"],
                        imageSize: w.flatMap { w in h.map { CGSize(width: w, height: $0) } })
    }

    nonisolated static func hash(_ contents: [ClipContent]) -> String {
        var h = SHA256()
        for c in contents where c.type != NSPasteboard.PasteboardType.rtf.rawValue && c.type != NSPasteboard.PasteboardType.html.rawValue {
            h.update(data: Data(c.type.utf8)); h.update(data: c.data)
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Добавить копию. Повтор того же содержимого поднимает запись наверх и увеличивает счётчик.
    @discardableResult
    func add(title: String, kind: ClipItem.Kind, app: String?, contents: [ClipContent], imageSize: CGSize?) -> ClipItem? {
        guard let db, !contents.isEmpty else { return nil }
        let hash = Self.hash(contents)
        let now = Date()
        do {
            try db.write { db in
                if let id = try Int64.fetchOne(db, sql: "SELECT id FROM item WHERE hash = ?", arguments: [hash]) {
                    try db.execute(sql: "UPDATE item SET lastCopiedAt = ?, copies = copies + 1, app = COALESCE(?, app) WHERE id = ?",
                                   arguments: [now, app, id])
                } else {
                    try db.execute(sql: """
                        INSERT INTO item (firstCopiedAt, lastCopiedAt, copies, app, title, kind, hash, imageWidth, imageHeight)
                        VALUES (?, ?, 1, ?, ?, ?, ?, ?, ?)
                        """, arguments: [now, now, app, title, kind.rawValue, hash,
                                         imageSize.map { Double($0.width) }, imageSize.map { Double($0.height) }])
                    let id = db.lastInsertedRowID
                    for (i, c) in contents.enumerated() {
                        try db.execute(sql: "INSERT INTO content (itemId, position, type, value) VALUES (?, ?, ?, ?)",
                                       arguments: [id, i, c.type, c.data])
                    }
                }
            }
            try reload()
            return items.first { $0.hash == hash }
        } catch {
            log.error("Запись не сохранена: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Тяжёлая запись (перенос истории) — одной транзакцией не на главном потоке, затем перечитать список.
    func writeInBackground<T: Sendable>(_ updates: @escaping @Sendable (Database) throws -> T) async throws -> T? {
        guard let db else { return nil }
        let result = try await db.write(updates)
        try reload()
        return result
    }

    /// Перенесённая запись: свои даты, счётчик и буква закрепления. Повтор склеивается.
    /// Вызывать внутри транзакции. Возвращает id записи.
    nonisolated static func insertImported(_ db: Database, title: String, kind: ClipItem.Kind, app: String?, contents: [ClipContent],
                                           first: Date, last: Date, copies: Int, pin: String?, imageSize: CGSize?) throws -> Int64 {
        let hash = Self.hash(contents)
        let used = Set(try String.fetchAll(db, sql: "SELECT pin FROM item WHERE pin IS NOT NULL"))
        let freePin = pin.flatMap { used.contains($0) ? nil : $0 }
        if let id = try Int64.fetchOne(db, sql: "SELECT id FROM item WHERE hash = ?", arguments: [hash]) {
            try db.execute(sql: """
                UPDATE item SET firstCopiedAt = MIN(firstCopiedAt, ?), lastCopiedAt = MAX(lastCopiedAt, ?),
                copies = copies + ?, pin = COALESCE(pin, ?) WHERE id = ?
                """, arguments: [first, last, copies, freePin, id])
            return id
        }
        try db.execute(sql: """
            INSERT INTO item (firstCopiedAt, lastCopiedAt, copies, pin, app, title, kind, hash, imageWidth, imageHeight)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [first, last, copies, freePin, app, title, kind.rawValue, hash,
                             imageSize.map { Double($0.width) }, imageSize.map { Double($0.height) }])
        let id = db.lastInsertedRowID
        for (i, c) in contents.enumerated() {
            try db.execute(sql: "INSERT INTO content (itemId, position, type, value) VALUES (?, ?, ?, ?)", arguments: [id, i, c.type, c.data])
        }
        return id
    }

    func contents(of item: ClipItem) -> [ClipContent] {
        guard let db else { return [] }
        return (try? db.read { db in
            try GRDB.Row.fetchAll(db, sql: "SELECT type, value FROM content WHERE itemId = ? ORDER BY position", arguments: [item.id])
                .map { ClipContent(type: $0["type"], data: $0["value"]) }
        }) ?? []
    }

    /// Только PNG картинки, без остального содержимого; читается не на главном потоке (для миниатюр).
    func imageData(of item: ClipItem) async -> Data? {
        guard let db else { return nil }
        let id = item.id
        let type = NSPasteboard.PasteboardType.png.rawValue
        return try? await db.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM content WHERE itemId = ? AND type = ? LIMIT 1", arguments: [id, type])
        }
    }

    func touch(_ item: ClipItem) {
        try? db?.write { try $0.execute(sql: "UPDATE item SET lastCopiedAt = ?, copies = copies + 1 WHERE id = ?", arguments: [Date(), item.id]) }
        try? reload()
    }

    func delete(_ item: ClipItem) {
        try? db?.write { try $0.execute(sql: "DELETE FROM item WHERE id = ?", arguments: [item.id]) }
        try? reload()
        compactIfNeeded()
    }

    /// Стереть записи с этой картинкой, закреплённые тоже (✕ на карточке снимка).
    func deleteImage(_ png: Data) {
        try? db?.write { try Self.deleteImage($0, png: png) }
        try? reload()
        compactIfNeeded()
    }

    nonisolated static func deleteImage(_ db: Database, png: Data) throws {
        // Удалённое затираем нулями, чтобы картинка не оставалась в свободных страницах файла.
        try db.execute(sql: "PRAGMA secure_delete = ON")
        try db.execute(sql: "DELETE FROM item WHERE id IN (SELECT itemId FROM content WHERE type = ? AND value = ?)",
                       arguments: [NSPasteboard.PasteboardType.png.rawValue, png])
    }

    /// Закрепить со свободной буквой или открепить.
    func togglePin(_ item: ClipItem) {
        let used = Set(items.compactMap(\.pin))
        let free = Self.pinLetters.map(String.init).first { !used.contains($0) }
        let pin: String? = item.pin == nil ? free : nil
        try? db?.write { try $0.execute(sql: "UPDATE item SET pin = ? WHERE id = ?", arguments: [pin, item.id]) }
        try? reload()
    }

    /// Очистить историю: без закреплённых или вместе с ними.
    func clear(includingPinned: Bool) {
        try? db?.write { db in
            try db.execute(sql: includingPinned ? "DELETE FROM item" : "DELETE FROM item WHERE pin IS NULL")
        }
        try? reload()
        compactIfNeeded()
    }

    /// Оставить не больше `limit` незакреплённых записей — самые старые уходят; картинки — в пределах общего объёма.
    func trim(to limit: Int) {
        try? db?.write { try Self.trim($0, to: limit) }
        try? reload()
        compactIfNeeded()
    }

    nonisolated static func trim(_ db: Database, to limit: Int) throws {
        if limit > 0 {
            try db.execute(sql: """
                DELETE FROM item WHERE pin IS NULL AND id NOT IN
                (SELECT id FROM item WHERE pin IS NULL ORDER BY lastCopiedAt DESC LIMIT ?)
                """, arguments: [limit])
        }
        try trimImages(db)
    }

    /// Незакреплённые картинки занимают больше лимита — убираем самые старые, пока не уложимся. Закрепы не трогаем.
    nonisolated static func trimImages(_ db: Database, maxBytes: Int = imageBytesLimit) throws {
        let sizes = try GRDB.Row.fetchAll(db, sql: """
            SELECT i.id AS id, COALESCE(SUM(LENGTH(c.value)), 0) AS bytes FROM item i
            LEFT JOIN content c ON c.itemId = i.id
            WHERE i.kind = 'image' AND i.pin IS NULL GROUP BY i.id ORDER BY i.lastCopiedAt DESC
            """).map { (id: $0["id"] as Int64, bytes: $0["bytes"] as Int) }
        var total = sizes.reduce(0) { $0 + $1.bytes }
        guard total > maxBytes else { return }
        // Самые старые — с конца списка.
        for entry in sizes.reversed() where total > maxBytes {
            try db.execute(sql: "DELETE FROM item WHERE id = ?", arguments: [entry.id])
            total -= entry.bytes
        }
    }

    /// После крупных удалений файл сам не худеет: если свободных страниц много — VACUUM, в фоне и не чаще одного за раз.
    private func compactIfNeeded() {
        guard let db, !compacting else { return }
        compacting = true
        Task { [log] in
            do {
                let vacuumed = try await db.writeWithoutTransaction { db -> Bool in
                    let free = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
                    let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
                    let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 4096
                    // Меньше 8 МБ свободного или меньше четверти файла — не стоит того.
                    guard free * pageSize > 8_000_000, free * 4 > pages else { return false }
                    try db.execute(sql: "VACUUM")
                    return true
                }
                if vacuumed { log.info("База буфера ужата (VACUUM)") }
            } catch {
                log.error("VACUUM базы буфера не удался: \(error.localizedDescription, privacy: .public)")
            }
            self.compacting = false
        }
    }
}
