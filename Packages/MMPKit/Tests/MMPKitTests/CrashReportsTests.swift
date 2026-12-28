import Foundation
import Testing
@testable import Core

@Suite("Crash reports")
struct CrashReportsTests {
    static let id = "com.mymacperfection.app"
    static let machine = Machine(model: "Mac16,10", chip: "Apple M4", arch: "arm64", memory: "16 ГБ", os: "15.6.1", language: "ru",
                                 names: ["petya", "Пётр Иванов", "Petya-MacBook"])

    static func ips(bundle: String = id, exception: String = "") -> String {
        """
        {"app_name":"My Mac Perfection","bundleID":"\(bundle)","app_version":"0.9.0","build_version":"7","incident_id":"AAAA-1111","timestamp":"x"}
        {
          "captureTime": "2026-12-28 12:00:05.1000 +0500", "procLaunch": "2026-12-28 12:00:03.0000 +0500",
          "modelCode": "MacBookPro18,3", "osVersion": {"train": "macOS 15.6.1", "build": "24G90"}, "userID": 501,
          "procPath": "/Users/petya/Applications/My Mac Perfection.app", "crashReporterKey": "SECRET-KEY",
          "exception": {"type": "EXC_CRASH", "signal": "SIGABRT"}, "termination": {"indicator": "Abort trap: 6", "byProc": "My Mac Perfection"},
          "asi": {"libswiftCore.dylib": ["Fatal error: file /Users/petya/Документы/план.txt is \\"secret name\\" for petya"]},
          \(exception)
          "faultingThread": 1, "usedImages": [{"name": "libsystem_kernel.dylib"}, {"name": "My Mac Perfection"}],
          "threads": [{"frames": []}, {"frames": [
             {"imageIndex": 0, "symbol": "__pthread_kill", "symbolLocation": 8, "imageOffset": 1},
             {"imageIndex": 1, "symbol": "$s4Core6TrailV3add2atySS_tF", "symbolLocation": 40, "imageOffset": 2},
             {"imageIndex": 1, "imageOffset": 255}]}]
        }
        """
    }

    static func at(_ s: Double) -> Date { ISO8601DateFormatter().date(from: "2026-12-28T12:00:00+05:00")!.addingTimeInterval(s) }
    static func parse(_ raw: String, trail: [Trail.Event] = [], module: String? = nil) -> CrashPayload? {
        CrashPayload.parse(ips: raw, bundleID: id, install: "i", machine: machine, trail: trail, module: module)
    }

    @Test("A report names the Mac, the systems and the place")
    func facts() throws {
        let p = try #require(Self.parse(Self.ips()))
        #expect(p.mac.model == "MacBookPro18,3")
        #expect(p.os == .init(version: "15.6.1", build: "24G90"))
        #expect(p.app.version == "0.9.0" && p.app.build == "7")
        #expect(p.crash.exception == "EXC_CRASH SIGABRT")
        #expect(p.crash.uptime == "2 с")
        #expect(p.crash.frames.map(\.own) == [false, true, true])
        #expect(p.crash.frames[2].symbol == "0xff")
        #expect(!p.crash.frames[1].symbol.hasPrefix("$s"), "имя функции читаемое")
    }

    @Test("Nothing personal gets into a report")
    func privacy() throws {
        let text = try #require(Self.parse(Self.ips())).readable
        #expect(text.contains("Fatal error"))
        for secret in ["petya", "Users", "план", "secret name", "SECRET-KEY", "procPath"] {
            #expect(!text.contains(secret), "\(secret)")
        }
        #expect(Self.machine.scrub("Index out of range: MMPKit/HUD.swift:12") == "Index out of range: MMPKit/HUD.swift:12")
        #expect(!Self.machine.scrub("ошибка у Пётр Иванов, a@b.com, /Volumes/Диск/x").contains(/Иванов|@|Диск/))
    }

    @Test("Reports of other apps and broken files are ignored")
    func foreign() {
        #expect(Self.parse(Self.ips(bundle: "com.other.app")) == nil)
        #expect(Self.parse("") == nil)
        #expect(Self.parse("{}\n{") == nil)
        #expect(Self.parse("нет\nнет") == nil)
    }

    @Test("An Objective-C exception is placed by its own stack")
    func objcException() throws {
        let raw = Self.ips(exception: #""lastExceptionBacktrace": [{"imageIndex": 1, "symbol": "thrower", "symbolLocation": 4}],"#)
        #expect(try #require(Self.parse(raw)).crash.frames.map(\.symbol) == ["thrower + 4"])
    }

    @Test("The event log is attached only to the crash of the same run")
    func trailBelongsToRun() throws {
        let same = [Trail.Event(at: Self.at(3.2), category: "App", message: "Запуск"), .init(at: Self.at(4.9), category: "Modules", message: "notch: запускается")]
        let p = try #require(Self.parse(Self.ips(), trail: same, module: "notch"))
        #expect(p.log.count == 2 && p.crash.module == "notch")
        let other = [Trail.Event(at: Self.at(-600), category: "App", message: "Запуск")]
        let q = try #require(Self.parse(Self.ips(), trail: other, module: "notch"))
        #expect(q.log.isEmpty && q.crash.module.isEmpty)
        let later = [Trail.Event(at: Self.at(60), category: "App", message: "Запуск")]
        #expect(try #require(Self.parse(Self.ips(), trail: later, module: "notch")).log.isEmpty)
    }

    @Test("The event log survives a crash and stays short")
    func trailFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("trail-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = Trail(directory: dir)
        first.add("App", "до начала не пишется")
        first.begin()
        for i in 0..<450 { first.add("App", "событие \(i)") }
        // Программа «упала»: файл никто не закрывал, а последняя строка оборвана.
        let h = try FileHandle(forWritingTo: dir.appendingPathComponent("trail.jsonl"))
        try h.seekToEnd()
        try h.write(contentsOf: Data(#"{"at":1,"cat"#.utf8))
        try h.close()
        let second = Trail(directory: dir)
        second.begin()
        let old = second.previous()
        #expect(old.count == Trail.keep)
        #expect(old.last?.message == "событие 449" && old.first?.message == "событие 250")
        second.end()
        let third = Trail(directory: dir)
        third.begin()
        #expect(third.previous().map(\.message) == [Trail.endMark])
    }

    @Test("Without a network the report waits in the outbox")
    func outboxWaits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await CrashReports.drain(dir, to: URL(string: "http://127.0.0.1:9/")!), "пустая папка — нечего отправлять")
        try Data("{}".utf8).write(to: dir.appendingPathComponent("a.json"))
        #expect(await !CrashReports.drain(dir, to: URL(string: "http://127.0.0.1:9/")!))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.json").path))
    }
}
