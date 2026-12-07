import AppKit
import Core
import GRDB
import os

/// Перенос истории из прежнего менеджера буфера: его база SwiftData/Core Data (SQLite) лежит в контейнере
/// приложения. Доступ к чужому контейнеру macOS разрешает только после согласия пользователя («данные других
/// приложений») — поэтому работаем в фоне: пока висит вопрос, главный поток свободен.
/// Оригинал не трогаем: копируем базу во временную папку и читаем копию.
nonisolated enum LegacyImport {
    struct Record: Sendable {
        let title: String
        let app: String?
        let firstCopied: Date
        let lastCopied: Date
        let copies: Int
        let pin: String?
        let contents: [(type: String, data: Data)]
    }

    enum Failure: LocalizedError {
        case notFound, noAccess, unknownFormat(String)
        var errorDescription: String? {
            switch self {
            case .notFound: String(localized: "Не нашёл историю прежнего менеджера буфера")
            case .noAccess: String(localized: "Нет доступа к данным другого приложения. Разреши его в Настройках → Конфиденциальность")
            case .unknownFormat(let d): String(localized: "Формат истории не распознан: \(d)")
            }
        }
    }

    private static let log = Logger(subsystem: Log.subsystem, category: "clipboard")

    private static var source: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/org.p0deje.Maccy/Data/Library/Application Support/Maccy/Storage.sqlite")
    }

    static var isAvailable: Bool {
        FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/org.p0deje.Maccy").path)
    }

    /// Прочитать записи. Вызывать не с главного потока.
    static func read() throws -> [Record] {
        let fm = FileManager.default
        let src = source
        // Первое обращение к файлу в чужом контейнере вызывает вопрос macOS о доступе.
        guard fm.isReadableFile(atPath: src.path) || fm.fileExists(atPath: src.path) else {
            let containerExists = fm.fileExists(atPath: src.deletingLastPathComponent().deletingLastPathComponent().path)
            throw containerExists ? Failure.noAccess : Failure.notFound
        }
        let tmp = fm.temporaryDirectory.appendingPathComponent("legacy-clipboard-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        do {
            for suffix in ["", "-wal", "-shm"] {
                let f = URL(fileURLWithPath: src.path + suffix)
                if fm.fileExists(atPath: f.path) { try fm.copyItem(at: f, to: tmp.appendingPathComponent("Storage.sqlite" + suffix)) }
            }
        } catch {
            throw Failure.noAccess
        }
        let db = try DatabaseQueue(path: tmp.appendingPathComponent("Storage.sqlite").path)
        return try db.read { db in
            let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type='table'")
            guard tables.contains("ZHISTORYITEM"), tables.contains("ZHISTORYITEMCONTENT") else {
                let list = tables.joined(separator: ", ")
                throw Failure.unknownFormat(String(localized: "таблицы: \(list)"))
            }
            let itemCols = Set(try GRDB.Row.fetchAll(db, sql: "PRAGMA table_info(ZHISTORYITEM)").map { $0["name"] as String })
            let contentCols = Set(try GRDB.Row.fetchAll(db, sql: "PRAGMA table_info(ZHISTORYITEMCONTENT)").map { $0["name"] as String })
            log.info("Схема прежней истории: \(itemCols.sorted().joined(separator: ","), privacy: .public) | \(contentCols.sorted().joined(separator: ","), privacy: .public)")
            func col(_ c: String, in set: Set<String>) -> String { set.contains(c) ? c : "NULL" }

            var contents: [Int64: [(String, Data)]] = [:]
            let itemRef = contentCols.contains("ZITEM") ? "ZITEM" : "NULL"
            for r in try GRDB.Row.fetchAll(db, sql: "SELECT \(itemRef) AS item, ZTYPE AS type, ZVALUE AS value FROM ZHISTORYITEMCONTENT ORDER BY Z_PK") {
                guard let item: Int64 = r["item"], let type: String = r["type"], let value: Data = r["value"] else { continue }
                contents[item, default: []].append((type, value))
            }
            let sql = """
                SELECT Z_PK AS id, \(col("ZTITLE", in: itemCols)) AS title, \(col("ZAPPLICATION", in: itemCols)) AS app,
                       \(col("ZFIRSTCOPIEDAT", in: itemCols)) AS first, \(col("ZLASTCOPIEDAT", in: itemCols)) AS last,
                       \(col("ZNUMBEROFCOPIES", in: itemCols)) AS copies, \(col("ZPIN", in: itemCols)) AS pin
                FROM ZHISTORYITEM
                """
            return try GRDB.Row.fetchAll(db, sql: sql).compactMap { r in
                let id: Int64 = r["id"]
                guard let c = contents[id], !c.isEmpty else { return nil }
                // Даты Core Data — секунды от 1 января 2001.
                let first = (r["first"] as Double?).map(Date.init(timeIntervalSinceReferenceDate:)) ?? Date()
                let last = (r["last"] as Double?).map(Date.init(timeIntervalSinceReferenceDate:)) ?? first
                return Record(title: r["title"] ?? "", app: r["app"], firstCopied: first, lastCopied: last,
                              copies: max(1, r["copies"] ?? 1), pin: r["pin"], contents: c.map { (type: $0.0, data: $0.1) })
            }
        }
    }
}

extension ClipboardStore {
    /// Записать перенесённое: все закреплённые и последние `limit` записей — остальные первая же копия
    /// всё равно вытеснила бы по лимиту истории. Одна транзакция в фоне, повторы склеиваются,
    /// после записи история обрезается до лимита. Возвращает, сколько перенесённых записей осталось в истории.
    func importRecords(_ records: [LegacyImport.Record], limit: Int) async throws -> Int {
        let pinned = records.filter { $0.pin != nil }
        let recent = records.filter { $0.pin == nil }.sorted { $0.lastCopied > $1.lastCopied }.prefix(max(limit, 0))
        let chosen = pinned + recent
        let kept = try await writeInBackground { db -> Int in
            var ids = Set<Int64>()
            for r in chosen {
                let mapped = Self.normalize(r)
                guard !mapped.contents.isEmpty else { continue }
                ids.insert(try Self.insertImported(db, title: mapped.title, kind: mapped.kind, app: r.app, contents: mapped.contents,
                                                   first: r.firstCopied, last: r.lastCopied, copies: r.copies, pin: r.pin,
                                                   imageSize: mapped.imageSize))
            }
            try Self.trim(db, to: limit)
            let left = Set(try Int64.fetchAll(db, sql: "SELECT id FROM item"))
            return ids.intersection(left).count
        }
        return kept ?? 0
    }

    /// Оставляем типы, которые понимает наша история: текст, RTF, HTML, картинки, файлы.
    nonisolated private static func normalize(_ r: LegacyImport.Record) -> (title: String, kind: ClipItem.Kind, contents: [ClipContent], imageSize: CGSize?) {
        let pt = NSPasteboard.PasteboardType.self
        let keep: Set<String> = [pt.string.rawValue, pt.rtf.rawValue, pt.html.rawValue, pt.png.rawValue, pt.tiff.rawValue, pt.fileURL.rawValue]
        var contents = r.contents.filter { keep.contains($0.type) }.map { ClipContent(type: $0.type, data: $0.data) }
        if contents.contains(where: { $0.type == pt.fileURL.rawValue }) {
            contents = contents.filter { $0.type == pt.fileURL.rawValue }
            let names = contents.compactMap { String(data: $0.data, encoding: .utf8).flatMap(URL.init(string:))?.lastPathComponent }
            return (r.title.isEmpty ? names.joined(separator: ", ") : r.title, .file, contents, nil)
        }
        if let text = contents.first(where: { $0.type == pt.string.rawValue }).flatMap({ String(data: $0.data, encoding: .utf8) }) {
            let title = String((r.title.isEmpty ? text : r.title).trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
            return (title, ClipboardMonitor.kind(of: text, rich: contents.count > 1), contents.filter { $0.type != pt.png.rawValue && $0.type != pt.tiff.rawValue }, nil)
        }
        if let img = contents.first(where: { $0.type == pt.png.rawValue || $0.type == pt.tiff.rawValue }) {
            let rep = NSBitmapImageRep(data: img.data)
            let png = img.type == pt.png.rawValue ? img.data : (rep?.representation(using: .png, properties: [:]) ?? img.data)
            let size = rep.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
            return (size.map { String(localized: "Картинка \(Int($0.width))×\(Int($0.height))") } ?? String(localized: "Картинка"), .image, [ClipContent(type: pt.png.rawValue, data: png)], size)
        }
        return ("", .text, [], nil)
    }
}
