import AppKit
import SQLite3
import os

/// Загрузка в процессе.
struct Download: Identifiable, Equatable {
    /// Путь к недокачанному файлу (.crdownload / .part / .download).
    let id: String
    var name: String
    var bytes: Int64
    var total: Int64?
    /// Байт в секунду, сглажено.
    var speed: Double

    var progress: Double? {
        guard let total, total > 0 else { return nil }
        return min(Double(bytes) / Double(total), 1)
    }
}

/// Загрузки браузеров в «Загрузках». Браузер пишет недокачанный файл с особым окончанием
/// (Chromium — .crdownload, Firefox — .part, Safari — пакет .download) и переименовывает его в конце.
/// За папкой следит источник событий ФС; пока что-то качается — замер раз в 0,5 с (размер, скорость).
/// Полный размер: у Safari — в Info.plist пакета, у Chromium-браузеров — в их истории загрузок (SQLite).
@Observable final class DownloadWatcher {
    private(set) var active: [Download] = []
    /// Файл скачался.
    @ObservationIgnored var onFinish: ((URL) -> Void)?
    /// Список загрузок изменился.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let log: Logger
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fd: Int32 = -1
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSample: [String: (bytes: Int64, at: Date)] = [:]
    @ObservationIgnored private var totals: [String: Int64] = [:]
    /// Сколько раз и когда искали полный размер (история Chromium пишется на диск пачками, раз в ~10 с).
    @ObservationIgnored private var totalLookups: [String: (count: Int, at: Date)] = [:]

    static let suffixes = ["crdownload", "part", "download"]

    init(log: Logger) {
        self.log = log
        folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    func start() {
        guard source == nil else { return }
        fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else {
            log.error("Загрузки: нет доступа к папке")
            return
        }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scan() } }
        let descriptor = fd
        s.setCancelHandler { close(descriptor) }
        s.resume()
        source = s
        scan()
    }

    func stop() {
        source?.cancel()
        source = nil
        fd = -1
        timer?.invalidate()
        timer = nil
        active = []
    }

    // MARK: Замер

    private func scan() {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        let temps = names.filter { Self.suffixes.contains(($0 as NSString).pathExtension.lowercased()) }
        let now = Date()
        var next: [Download] = []
        for name in temps {
            let path = folder.appendingPathComponent(name).path
            let bytes = Self.size(of: path)
            let finalName = (name as NSString).deletingPathExtension
            var speed = active.first { $0.id == path }?.speed ?? 0
            if let last = lastSample[path], now.timeIntervalSince(last.at) > 0.2 {
                let inst = Double(bytes - last.bytes) / now.timeIntervalSince(last.at)
                speed = speed == 0 ? max(inst, 0) : speed * 0.7 + max(inst, 0) * 0.3
            }
            lastSample[path] = (bytes, now)
            if totals[path] == nil { lookupTotal(path) }
            // Chromium сначала пишет «Unconfirmed 123.crdownload», имя появляется чуть позже.
            let display = finalName.hasPrefix("Unconfirmed ") ? "Файл" : finalName
            next.append(Download(id: path, name: display, bytes: bytes, total: totals[path], speed: speed))
        }
        // Пропавшие недокачанные файлы: если рядом появился готовый — загрузка завершилась.
        for gone in active where !temps.contains((gone.id as NSString).lastPathComponent) {
            lastSample[gone.id] = nil
            totals[gone.id] = nil
            totalLookups[gone.id] = nil
            let final = URL(fileURLWithPath: (gone.id as NSString).deletingPathExtension)
            if fm.fileExists(atPath: final.path), !Self.suffixes.contains(final.pathExtension.lowercased()) {
                log.info("Загрузка завершена: \(final.lastPathComponent, privacy: .private)")
                onFinish?(final)
            }
        }
        if next.map(\.id) != active.map(\.id) {
            log.info("Загрузки: активных \(next.count)")
        }
        if next != active {
            active = next
            onChange?()
        }
        // Пока что-то качается — замер по таймеру (папка не сообщает о росте файла внутри).
        if active.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scan() }
            }
        }
    }

    private static func size(of path: String) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        }
        // Пакет Safari: внутри — сам файл и Info.plist.
        let items = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return items.filter { $0 != "Info.plist" }.reduce(Int64(0)) { sum, item in
            sum + ((try? FileManager.default.attributesOfItem(atPath: (path as NSString).appendingPathComponent(item))[.size] as? Int64) ?? 0)
        }
    }

    // MARK: Полный размер

    private func lookupTotal(_ path: String) {
        let last = totalLookups[path]
        if let last, last.count >= 8 || Date().timeIntervalSince(last.at) < 3 { return }
        totalLookups[path] = ((last?.count ?? 0) + 1, Date())
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "download" {
            let plist = (path as NSString).appendingPathComponent("Info.plist")
            if let d = NSDictionary(contentsOfFile: plist), let t = d["DownloadEntryProgressTotalToLoad"] as? NSNumber, t.int64Value > 0 {
                totals[path] = t.int64Value
            }
            return
        }
        guard ext == "crdownload" else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let total = ChromiumHistory.totalBytes(forPartialPath: path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let total, total > 0 { self?.totals[path] = total }
                }
            }
        }
    }
}

/// История загрузок Chromium-браузеров (Vivaldi, Chrome, Brave, Arc, Edge, Яндекс): таблица `downloads`,
/// `current_path` — путь к .crdownload, `total_bytes` — полный размер. База занята браузером —
/// читаем копию. Из базы берём только размер этой одной загрузки.
nonisolated enum ChromiumHistory {
    static let browsers = ["Vivaldi", "Google/Chrome", "BraveSoftware/Brave-Browser", "Arc/User Data",
                           "Microsoft Edge", "Yandex/YandexBrowser", "Chromium"]

    static func totalBytes(forPartialPath path: String) -> Int64? {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var histories: [URL] = []
        for b in browsers {
            let root = support.appendingPathComponent(b)
            guard let profiles = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for p in profiles where p == "Default" || p.hasPrefix("Profile ") {
                let h = root.appendingPathComponent(p).appendingPathComponent("History")
                if fm.fileExists(atPath: h.path) { histories.append(h) }
            }
        }
        // Свежая история — первой: загрузку пишет браузер, которым пользуются сейчас.
        histories.sort {
            let a = (try? fm.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date) ?? .distantPast
            let b = (try? fm.attributesOfItem(atPath: $1.path)[.modificationDate] as? Date) ?? .distantPast
            return a > b
        }
        for h in histories.prefix(3) {
            if let t = query(h, path) { return t }
        }
        return nil
    }

    private static func query(_ history: URL, _ path: String) -> Int64? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mmp-history-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let copy = dir.appendingPathComponent("History")
        guard (try? fm.copyItem(at: history, to: copy)) != nil else { return nil }
        let journal = history.path + "-journal"
        if fm.fileExists(atPath: journal) { try? fm.copyItem(atPath: journal, toPath: copy.path + "-journal") }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT total_bytes FROM downloads WHERE current_path = ? ORDER BY start_time DESC LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, path, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let t = sqlite3_column_int64(stmt, 0)
        return t > 0 ? t : nil
    }
}

extension Int64 {
    /// «120 МБ», «1,4 ГБ».
    var humanBytes: String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: self)
    }
}
