import AppKit
import Foundation
import GRDB
import Testing
@testable import Clipboard

@Suite("ClipboardStore")
struct ClipboardStoreTests {
    @Test("Pin letters never collide with panel shortcuts")
    func pinLettersSafe() {
        let reserved = Set("acdfpqvwxz")
        let pins = Set(ClipboardStore.pinLetters)
        #expect(pins.isDisjoint(with: reserved))
        #expect(pins.count >= 12)
    }

    @Test("Content hash deduplicates across RTF and HTML formatting variants")
    func hashIgnoresRichVariants() {
        let plain = [ClipContent(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("hello".utf8))]
        let withRTF = plain + [ClipContent(type: NSPasteboard.PasteboardType.rtf.rawValue, data: Data("{\\rtf1 hello}".utf8))]
        let withHTML = plain + [ClipContent(type: NSPasteboard.PasteboardType.html.rawValue, data: Data("<b>hello</b>".utf8))]
        let different = [ClipContent(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("world".utf8))]

        #expect(ClipboardStore.hash(plain) == ClipboardStore.hash(withRTF))
        #expect(ClipboardStore.hash(plain) == ClipboardStore.hash(withHTML))
        #expect(ClipboardStore.hash(plain) != ClipboardStore.hash(different))
    }

    @Test("Closing a screenshot card erases that image from history, pinned or not, and nothing else")
    func deleteImageRemovesOnlyThatImage() throws {
        let db = try DatabaseQueue()
        let png = NSPasteboard.PasteboardType.png.rawValue
        let shot = Data([1, 2, 3]), other = Data([4, 5, 6])
        try db.write { db in
            try db.create(table: "item") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("pin", .text)
            }
            try db.create(table: "content") { t in
                t.column("itemId", .integer).notNull().references("item", onDelete: .cascade)
                t.column("type", .text).notNull()
                t.column("value", .blob).notNull()
            }
            for (id, pin, data) in [(1, nil, shot), (2, "b", shot), (3, nil, other)] as [(Int, String?, Data)] {
                try db.execute(sql: "INSERT INTO item (id, pin) VALUES (?, ?)", arguments: [id, pin])
                try db.execute(sql: "INSERT INTO content (itemId, type, value) VALUES (?, ?, ?)", arguments: [id, png, data])
            }
            try ClipboardStore.deleteImage(db, png: shot)
        }
        let left = try db.read { try Int.fetchAll($0, sql: "SELECT id FROM item") }
        let contents = try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM content") }
        #expect(left == [3])
        #expect(contents == 1)
    }

    @Test("Trim keeps pinned items and enforces both count and image byte limits")
    func trimAndImageBudget() throws {
        let db = try DatabaseQueue()
        // Создаём схему v1 + v2 через SQL, идентичную migrator.
        try db.write { db in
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

            let base = Date(timeIntervalSince1970: 1_700_000_000)
            // 1 закреплённая запись + 4 незакреплённых текста.
            _ = try ClipboardStore.insertImported(
                db, title: "pinned", kind: .text, app: nil,
                contents: [ClipContent(type: "public.utf8-plain-text", data: Data("pinned".utf8))],
                first: base, last: base, copies: 1, pin: "b", imageSize: nil
            )
            for i in 1...4 {
                _ = try ClipboardStore.insertImported(
                    db, title: "t\(i)", kind: .text, app: nil,
                    contents: [ClipContent(type: "public.utf8-plain-text", data: Data("text-\(i)".utf8))],
                    first: base.addingTimeInterval(Double(i)), last: base.addingTimeInterval(Double(i)),
                    copies: 1, pin: nil, imageSize: nil
                )
            }
            try ClipboardStore.trim(db, to: 2)
            let titles = try String.fetchAll(db, sql: "SELECT title FROM item ORDER BY lastCopiedAt ASC")
            #expect(titles == ["pinned", "t3", "t4"])

            // Проверяем лимит объёма картинок: 3 картинки по 100 байт при лимите 220 → самая старая уходит.
            for i in 1...3 {
                _ = try ClipboardStore.insertImported(
                    db, title: "img\(i)", kind: .image, app: nil,
                    contents: [ClipContent(type: "public.png", data: Data(repeating: UInt8(i), count: 100))],
                    first: base.addingTimeInterval(Double(10 + i)), last: base.addingTimeInterval(Double(10 + i)),
                    copies: 1, pin: nil, imageSize: CGSize(width: 10, height: 10)
                )
            }
            try ClipboardStore.trimImages(db, maxBytes: 220)
            let imgs = try String.fetchAll(db, sql: "SELECT title FROM item WHERE kind = 'image' ORDER BY lastCopiedAt ASC")
            #expect(imgs == ["img2", "img3"])
        }
    }
}
