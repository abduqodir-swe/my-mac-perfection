import AppKit
import os

/// Загрузка в процессе.
public struct Download: Identifiable, Equatable {
    /// Путь к недокачанному файлу (.crdownload / .part / .download).
    public let id: String
    public var name: String
    public var bytes: Int64
    public var total: Int64?
    /// Байт в секунду, сглажено.
    public var speed: Double

    public var progress: Double? {
        guard let total, total > 0 else { return nil }
        return min(Double(bytes) / Double(total), 1)
    }
}

/// Загрузки браузеров в «Загрузках». Браузер пишет недокачанный файл с особым окончанием
/// (Chromium — .crdownload, Firefox — .part, Safari — пакет .download) и переименовывает его в конце.
/// За папкой следит источник событий ФС; пока что-то качается — замер раз в 0,5 с (размер, скорость) только
/// известных недокачанных файлов, без чтения всей папки. Брошенный недокачанный файл (не растёт дольше `staleAfter`)
/// загрузкой не считается: за ним следит свой источник событий (вдруг загрузка продолжится); пакет Safari
/// растёт внутри без событий — его проверяем раз в 10 с.
/// Полный размер знает только Safari (Info.plist пакета). Chromium (Vivaldi, Chrome) держит незавершённую
/// загрузку в памяти и пишет её в историю лишь в конце (проверено 15.11.2026) — для них объём и дуга без процентов.
@Observable public final class DownloadWatcher {
    nonisolated deinit {}
    public private(set) var active: [Download] = []
    /// Файл скачался.
    @ObservationIgnored public var onFinish: ((URL) -> Void)?
    /// Список загрузок изменился.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// В папке что-то поменялось (появился, пропал, переименован файл). Только по событию папки, не по таймеру.
    @ObservationIgnored public var onFolderChange: (() -> Void)?
    /// Папка «Загрузки».
    public var folderURL: URL { folder }

    @ObservationIgnored private let log: Logger
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fd: Int32 = -1
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSample: [String: (bytes: Int64, at: Date)] = [:]
    @ObservationIgnored private var totals: [String: Int64] = [:]
    @ObservationIgnored private var totalLookups: [String: (count: Int, at: Date)] = [:]
    /// Когда недокачанный файл последний раз менялся (размер или дата изменения).
    @ObservationIgnored private var lastChange: [String: Date] = [:]
    /// События папки идут пачкой (создал, записал, переименовал) — разбор один, чуть позже.
    @ObservationIgnored private var debounce: DispatchWorkItem?
    /// Источники событий брошенных файлов: запись в такой файл — загрузка продолжилась.
    @ObservationIgnored private var staleSources: [String: DispatchSourceFileSystemObject] = [:]

    nonisolated public static let suffixes = ["crdownload", "part", "download"]
    /// Сколько файл может не расти и считаться загрузкой.
    static let staleAfter: TimeInterval = 90

    public init(log: Logger) {
        self.log = log
        folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    public func start() {
        guard source == nil else { return }
        fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else {
            log.error("Загрузки: нет доступа к папке")
            return
        }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.folderEvent() } }
        let descriptor = fd
        s.setCancelHandler { close(descriptor) }
        s.resume()
        source = s
        scan()
    }

    public func stop() {
        source?.cancel()
        source = nil
        fd = -1
        debounce?.cancel()
        debounce = nil
        watchStale([])
        timer?.invalidate()
        timer = nil
        active = []
        lastSample = [:]
        lastChange = [:]
    }

    // MARK: Замер

    /// Событие папки: разбор через 0,25 с, сколько бы событий ни пришло за это время.
    private func folderEvent() {
        guard debounce == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.source != nil else { return }
                self.debounce = nil
                self.onFolderChange?()
                self.scan()
            }
        }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    /// Тик таймера: замер только известных недокачанных файлов. Какой-то пропал — полный разбор папки.
    private func tick() {
        let fm = FileManager.default
        let known = Array(lastSample.keys)
        if known.isEmpty || known.contains(where: { !fm.fileExists(atPath: $0) }) {
            scan()
        } else {
            scan(names: known.map { ($0 as NSString).lastPathComponent })
        }
    }

    /// `names` — уже известные имена (тик таймера); без них — чтение всей папки.
    private func scan(names known: [String]? = nil) {
        let fm = FileManager.default
        let names = known ?? ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        let temps = names.filter { Self.suffixes.contains(($0 as NSString).pathExtension.lowercased()) }
        let now = Date()
        var next: [Download] = []
        for name in temps {
            let path = folder.appendingPathComponent(name).path
            let bytes = Self.size(of: path)
            if let last = lastSample[path] {
                if last.bytes != bytes { lastChange[path] = now }
            } else {
                lastChange[path] = Self.modified(path) ?? now
            }
            let finalName = (name as NSString).deletingPathExtension
            var speed = active.first { $0.id == path }?.speed ?? 0
            if let last = lastSample[path], now.timeIntervalSince(last.at) > 0.2 {
                let inst = Double(bytes - last.bytes) / now.timeIntervalSince(last.at)
                speed = speed == 0 ? max(inst, 0) : speed * 0.7 + max(inst, 0) * 0.3
            }
            lastSample[path] = (bytes, now)
            // Не растёт давно — брошен (браузер закрыли посреди загрузки): не загрузка.
            guard now.timeIntervalSince(lastChange[path] ?? now) < Self.staleAfter else { continue }
            if totals[path] == nil { lookupTotal(path) }
            // Chromium сначала пишет «Unconfirmed 123.crdownload», имя появляется чуть позже.
            let display = finalName.hasPrefix("Unconfirmed ") ? String(localized: "Файл") : finalName
            next.append(Download(id: path, name: display, bytes: bytes, total: totals[path], speed: speed))
        }
        // Пропавшие недокачанные файлы (и активные, и затихшие): если рядом появился готовый — загрузка завершилась.
        let gone = lastSample.keys.filter { !temps.contains(($0 as NSString).lastPathComponent) }
        for id in gone {
            lastSample[id] = nil
            lastChange[id] = nil
            totals[id] = nil
            totalLookups[id] = nil
            let final = URL(fileURLWithPath: (id as NSString).deletingPathExtension)
            // Затихший файл считаем докачанным, только если готовый файл писали только что
            // (а не удалили брошенный рядом со старой копией).
            let fresh = active.contains { $0.id == id } || now.timeIntervalSince(Self.modified(final.path) ?? .distantPast) < 30
            if fresh, fm.fileExists(atPath: final.path), !Self.suffixes.contains(final.pathExtension.lowercased()) {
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
        // Затихшие файлы: следим за записью в них, а не опрашиваем.
        let stale = temps.map { folder.appendingPathComponent($0).path }.filter { p in !active.contains { $0.id == p } }
        watchStale(Set(stale))
        // Пока что-то качается — замер по таймеру (папка не сообщает о росте файла внутри).
        // Остались только затихшие: пакет Safari растёт внутри без событий (источник пакета молчит) —
        // проверка раз в 10 с; у .crdownload/.part хватает источника на файл, таймера нет.
        let package = stale.contains { ($0 as NSString).pathExtension.lowercased() == "download" }
        let interval: TimeInterval? = !active.isEmpty ? 0.5 : (package ? 10 : nil)
        if timer?.timeInterval != interval {
            timer?.invalidate()
            timer = interval.map {
                let t = Timer.scheduledTimer(withTimeInterval: $0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                t.tolerance = $0 < 1 ? 0.1 : 1
                return t
            }
        }
    }

    /// Источники событий для затихших файлов: лишние закрыть, новые открыть.
    private func watchStale(_ paths: Set<String>) {
        for (path, s) in staleSources where !paths.contains(path) {
            s.cancel()
            staleSources[path] = nil
        }
        for path in paths where staleSources[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
            s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.staleWoke(path) } }
            s.setCancelHandler { close(fd) }
            s.resume()
            staleSources[path] = s
        }
    }

    /// В затихший файл снова пишут: источник больше не нужен (дальше — таймер загрузки), разбор сразу.
    private func staleWoke(_ path: String) {
        staleSources[path]?.cancel()
        staleSources[path] = nil
        guard source != nil else { return }
        scan()
    }

    /// Дата изменения файла; у пакета Safari — самая свежая среди его содержимого.
    private static func modified(_ path: String) -> Date? {
        let fm = FileManager.default
        var dates = [(try? fm.attributesOfItem(atPath: path)[.modificationDate]) as? Date]
        for item in (try? fm.contentsOfDirectory(atPath: path)) ?? [] {
            dates.append((try? fm.attributesOfItem(atPath: (path as NSString).appendingPathComponent(item))[.modificationDate]) as? Date)
        }
        return dates.compactMap { $0 }.max()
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
    }
}

extension Int64 {
    /// «120 МБ», «1,4 ГБ».
    public var humanBytes: String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: self)
    }
}
