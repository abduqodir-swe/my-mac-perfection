import AppKit
import Core
import QuickLookThumbnailing
import SwiftUI

/// Содержимое одной папки: список, миниатюры, поиск. Пока запущено, само обновляется по событиям папки.
@Observable final class FolderListing {
    nonisolated deinit {}
    nonisolated struct File: Identifiable, Hashable, Sendable {
        let url: URL
        let name: String
        let added: Date
        let size: Int64?
        let kind: String
        /// Папка, в которую можно зайти (приложения и другие пакеты — обычные файлы).
        let isFolder: Bool
        var id: String { url.path }
    }

    /// Порядок: свежие сверху по дням («Загрузки») или по имени, папки первыми (остальные).
    nonisolated enum Order: Sendable { case added, name }

    nonisolated enum Status: Sendable { case loading, ready, denied, missing }

    let url: URL
    let order: Order
    private(set) var files: [File] = []
    private(set) var status = Status.loading
    private(set) var thumbs: [String: NSImage] = [:]
    var query = ""

    /// Сколько миниатюр просить заранее: у «Загрузок» они нужны плитке и карточке сразу, у остальных — по мере показа строк.
    @ObservationIgnored private let prefetch: Int
    @ObservationIgnored private let thumbSide: CGFloat
    /// Порядок появления миниатюр: лишние старые выбрасываем, чтобы память не росла.
    @ObservationIgnored private var thumbOrder: [String] = []
    private static let thumbLimit = 400
    /// Миниатюры, которые уже просили (размер файла и время запроса): неудачную просим снова,
    /// если файл изменился или прошло 10 с.
    @ObservationIgnored private var thumbAsked: [String: (size: Int64?, at: Date)] = [:]
    @ObservationIgnored private var reloadWork: DispatchWorkItem?
    @ObservationIgnored private var lastReload = Date.distantPast
    /// Номер чтения: запоздавший ответ старого чтения не затирает новый.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var watching = false

    init(url: URL, order: Order = .name) {
        self.url = url
        self.order = order
        prefetch = order == .added ? 150 : 0
        thumbSide = order == .added ? 128 : 48
    }

    /// Имя, как в Finder.
    var title: String { FileManager.default.displayName(atPath: url.path) }

    // MARK: Слежка

    /// Прочитать и следить за изменениями. Папка может быть на сетевом диске — открываем её в фоне.
    func start() {
        guard !watching else { return }
        watching = true
        reload()
        let path = url.path
        Task {
            let fd = await Task.detached { Darwin.open(path, O_EVTONLY) }.value
            guard fd >= 0 else { return }
            guard watching, source == nil else { Darwin.close(fd); return }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleReload() } }
            s.setCancelHandler { Darwin.close(fd) }
            s.resume()
            source = s
        }
    }

    func stop() {
        watching = false
        source?.cancel()
        source = nil
        reloadWork?.cancel()
        reloadWork = nil
    }

    /// Перечитать папку не чаще раза в секунду (пока идёт загрузка, события сыплются каждые 0,5 с).
    func scheduleReload() {
        guard reloadWork == nil else { return }
        let wait = max(0.1, 1 - Date().timeIntervalSince(lastReload))
        let w = DispatchWorkItem { [weak self] in
            self?.reloadWork = nil
            self?.reload()
        }
        reloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    func reload() {
        lastReload = Date()
        generation += 1
        let gen = generation, folder = url, order = order
        Task {
            let (list, status) = await Task.detached { Self.read(folder, order: order) }.value
            guard gen == generation else { return }
            if list != files { files = list }
            if status != self.status { self.status = status }
            // Миниатюры ушедших файлов не храним.
            let keep = Set(list.map(\.id))
            if thumbs.keys.contains(where: { !keep.contains($0) }) {
                thumbs = thumbs.filter { keep.contains($0.key) }
                thumbOrder.removeAll { !keep.contains($0) }
            }
            thumbAsked = thumbAsked.filter { keep.contains($0.key) }
            for f in list.prefix(prefetch) { askThumbnail(f) }
        }
    }

    nonisolated static func read(_ folder: URL, order: Order) -> ([File], Status) {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .fileSizeKey, .localizedTypeDescriptionKey,
                                      .localizedNameKey, .isDirectoryKey, .isPackageKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch {
            return ([], (error as? CocoaError)?.code == .fileReadNoPermission ? .denied : .missing)
        }
        let list = urls.compactMap { u -> File? in
            // Недокачанное в «Загрузках» показано отдельно, с полоской.
            if order == .added, DownloadWatcher.suffixes.contains(u.pathExtension.lowercased()) { return nil }
            let v = try? u.resourceValues(forKeys: Set(keys))
            return File(url: u, name: v?.localizedName ?? u.lastPathComponent,
                        added: v?.addedToDirectoryDate ?? v?.creationDate ?? .distantPast,
                        size: v?.fileSize.map(Int64.init), kind: v?.localizedTypeDescription ?? "",
                        isFolder: v?.isDirectory == true && v?.isPackage != true)
        }
        switch order {
        case .added:
            return (list.sorted { $0.added > $1.added }, .ready)
        case .name:
            return (list.sorted {
                $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }, .ready)
        }
    }

    // MARK: Миниатюры

    /// Попросить миниатюру, если её ещё нет. У папок хватает значка.
    func askThumbnail(_ f: File) {
        guard !f.isFolder, thumbs[f.id] == nil else { return }
        let now = Date()
        if let a = thumbAsked[f.id], a.size == f.size, now.timeIntervalSince(a.at) < 10 { return }
        thumbAsked[f.id] = (f.size, now)
        let id = f.id
        let req = QLThumbnailGenerator.Request(fileAt: f.url, size: CGSize(width: thumbSide, height: thumbSide), scale: 2, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let img = rep?.nsImage else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.store(img, for: id) } }
        }
    }

    private func store(_ img: NSImage, for id: String) {
        if thumbs[id] == nil { thumbOrder.append(id) }
        thumbs[id] = img
        while thumbOrder.count > Self.thumbLimit {
            let old = thumbOrder.removeFirst()
            thumbs[old] = nil
            thumbAsked[old] = nil
        }
    }

    func image(_ f: File) -> NSImage { thumbs[f.id] ?? NSWorkspace.shared.icon(forFile: f.url.path) }

    // MARK: Для карточки

    /// Файлы с учётом поиска: «Загрузки» — по дням, остальные папки — одним списком без заголовка.
    var groups: [(title: String?, files: [File])] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let list = q.isEmpty ? files : files.filter { $0.name.localizedCaseInsensitiveContains(q) }
        guard order == .added else { return list.isEmpty ? [] : [(nil, list)] }
        let cal = Calendar.current
        var out: [(title: String?, files: [File])] = []
        var day: Date?
        for f in list {
            let d = cal.startOfDay(for: f.added)
            if d == day { out[out.count - 1].files.append(f); continue }
            day = d
            let title = cal.isDateInToday(d) ? String(localized: "Сегодня")
                : cal.isDateInYesterday(d) ? String(localized: "Вчера")
                : d.formatted(.dateTime.day().month(.wide).year())
            out.append((title, [f]))
        }
        return out
    }

    var freeSpace: String? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage.map { Int64($0).humanBytes }
    }

    func trash(_ f: File) {
        try? FileManager.default.trashItem(at: f.url, resultingItemURL: nil)
        reload()
    }
}

/// Прогулка проводника: любая папка, возврат, вверх по пути. Живёт, пока открыта карточка.
@Observable final class FolderBrowser {
    nonisolated deinit {}
    /// Один шаг. В одну папку можно прийти дважды, поэтому у шага свой номер.
    struct Step: Identifiable {
        let id: Int
        let listing: FolderListing
    }

    /// От первой папки к текущей. Пройденные остаются: назад — сразу и на то же место списка.
    private(set) var steps: [Step] = []
    /// «Загрузки» ведёт значок в Доке: их список общий, его не запускаем и не останавливаем.
    @ObservationIgnored let downloads: DownloadsFolder?
    /// Пришли в папку — запомнить, где остановился.
    @ObservationIgnored var onMove: ((URL) -> Void)?
    @ObservationIgnored private var counter = 0
    /// Дальше этого назад не ходят: каждая пройденная папка держит свою слежку.
    private static let limit = 30

    init(start: URL, downloads: DownloadsFolder? = nil) {
        self.downloads = downloads
        push(start)
    }

    var current: FolderListing { steps[steps.count - 1].listing }
    var canGoBack: Bool { steps.count > 1 }

    /// Папка выше текущей; у корня диска — nil.
    var parent: URL? {
        let u = current.url.standardizedFileURL
        return u.path == "/" ? nil : u.deletingLastPathComponent()
    }

    /// Путь к текущей папке: от домашней, а вне её — от корня диска.
    var trail: [URL] { Self.trail(to: current.url) }

    static func trail(to url: URL, home: String = NSHomeDirectory()) -> [URL] {
        var out: [URL] = []
        var u = url.standardizedFileURL
        while true {
            out.append(u)
            if u.path == home || u.path == "/" { break }
            u = u.deletingLastPathComponent()
        }
        return out.reversed()
    }

    /// Перейти в папку: вложенную, соседнюю, выше — куда угодно.
    func go(to url: URL) {
        // Второй щелчок по той же строке, пока карточка переезжает, не открывает папку дважды.
        guard current.url.standardizedFileURL.path != url.standardizedFileURL.path else { return }
        push(url)
        onMove?(url)
    }

    func up() { if let parent { go(to: parent) } }

    func back() {
        guard canGoBack else { return }
        stop(steps.removeLast().listing)
        onMove?(current.url)
    }

    func close() { for s in steps { stop(s.listing) } }

    private func push(_ url: URL) {
        let shared = downloads.flatMap { $0.listing.url.standardizedFileURL.path == url.standardizedFileURL.path ? $0.listing : nil }
        let l = shared ?? FolderListing(url: url, order: url.standardizedFileURL.path == DockModel.downloadsPath ? .added : .name)
        if shared == nil { l.start() }
        counter += 1
        steps.append(Step(id: counter, listing: l))
        if steps.count > Self.limit { stop(steps.removeFirst().listing) }
    }

    private func stop(_ l: FolderListing) {
        if l === downloads?.listing { l.query = "" } else { l.stop() }
    }
}
