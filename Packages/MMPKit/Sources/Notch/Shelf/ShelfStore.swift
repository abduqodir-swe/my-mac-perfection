import AppKit
import Core
import QuickLookThumbnailing
import UniformTypeIdentifiers
import os

/// Файл на полке. Хранится ссылка на оригинал (закладка переживает переименование и перенос),
/// а не копия. Копия — только для того, у чего нет постоянного места на диске:
/// вложения из почты, картинки и текст, брошенные из браузера.
struct ShelfItem: Identifiable, Codable, Equatable {
    let id: UUID
    var path: String
    var bookmark: Data?
    /// Файл лежит в папке полки (копия) — при удалении с полки удаляется и он.
    var isCopy: Bool
    var added: Date

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

/// Полка острова: список, сохранение в JSON, превью, проверка оригиналов.
@Observable final class ShelfStore {
    private(set) var items: [ShelfItem] = [] {
        didSet { onChange?() }
    }
    @ObservationIgnored var onChange: (() -> Void)?
    /// Оригинал удалён или недоступен.
    private(set) var missing: Set<UUID> = []
    private(set) var thumbnails: [UUID: NSImage] = [:]

    @ObservationIgnored private let log: Logger
    @ObservationIgnored private let dir: URL
    @ObservationIgnored private var file: URL { dir.appendingPathComponent("shelf.json") }
    /// Папка для копий.
    @ObservationIgnored var copies: URL { dir.appendingPathComponent("Shelf", isDirectory: true) }

    init(log: Logger) {
        self.log = log
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Log.subsystem, isDirectory: true)
        load()
    }

    var isEmpty: Bool { items.isEmpty }

    // MARK: Сохранение

    private func load() {
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([ShelfItem].self, from: data) else { return }
        items = list
        refresh()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: file, options: .atomic)
        } catch {
            log.error("Полка не сохранена: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Проверить оригиналы: переехавшие найти по закладке, пропавшие пометить.
    func refresh() {
        var changed = false
        var gone: Set<UUID> = []
        for i in items.indices {
            var item = items[i]
            if let bm = item.bookmark {
                var stale = false
                if let u = try? URL(resolvingBookmarkData: bm, options: [.withoutUI, .withoutMounting],
                                    relativeTo: nil, bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: u.path) {
                    if u.path != item.path {
                        log.info("Полка: файл переехал в \(u.path, privacy: .private)")
                        item.path = u.path
                        changed = true
                    }
                    if stale, let fresh = try? u.bookmarkData() { item.bookmark = fresh; changed = true }
                } else if !FileManager.default.fileExists(atPath: item.path) {
                    gone.insert(item.id)
                }
            } else if !FileManager.default.fileExists(atPath: item.path) {
                gone.insert(item.id)
            }
            items[i] = item
        }
        missing = gone
        if changed { save() }
        items.forEach(loadThumbnail)
    }

    // MARK: Изменения

    /// Положить файлы-оригиналы (ссылками). Уже лежащие на полке не дублируются.
    func add(_ urls: [URL]) {
        var added = 0
        for u in urls where u.isFileURL {
            let path = u.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path), !items.contains(where: { $0.path == path }) else { continue }
            let item = ShelfItem(id: UUID(), path: path, bookmark: try? u.bookmarkData(), isCopy: false, added: Date())
            items.append(item)
            loadThumbnail(item)
            added += 1
        }
        if added > 0 { save() }
    }

    /// Положить копию (файл уже лежит в папке полки).
    func addCopy(_ url: URL) {
        let item = ShelfItem(id: UUID(), path: url.path, bookmark: nil, isCopy: true, added: Date())
        items.append(item)
        loadThumbnail(item)
        save()
    }

    func remove(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: i)
        if item.isCopy { try? FileManager.default.removeItem(at: item.url) }
        thumbnails[id] = nil
        missing.remove(id)
        save()
    }

    func clear() {
        for item in items where item.isCopy { try? FileManager.default.removeItem(at: item.url) }
        items = []
        thumbnails = [:]
        missing = []
        save()
    }

    /// Уникальное имя в папке копий.
    func copyDestination(for name: String) -> URL {
        try? FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        var url = copies.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = copies.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    // MARK: Превью

    private func loadThumbnail(_ item: ShelfItem) {
        guard thumbnails[item.id] == nil, FileManager.default.fileExists(atPath: item.path) else { return }
        thumbnails[item.id] = NSWorkspace.shared.icon(forFile: item.path)
        let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 112, height: 112),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2,
                                               representationTypes: .thumbnail)
        let id = item.id
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async { self?.thumbnails[id] = image }
        }
    }
}
