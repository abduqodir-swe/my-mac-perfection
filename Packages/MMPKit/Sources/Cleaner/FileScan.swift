import Core
import CryptoKit
import Foundation

/// Файлы пользователя: обход папок, большие файлы, дубликаты. Только «Проверь»: это его файлы, а не кеши.
nonisolated enum FileScan {
    /// Где искать (относительно дома). Каждую macOS один раз спросит у пользователя.
    static let roots = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]

    /// Папки, внутрь которых не ходим: сборки и зависимости (это dev-мусор, не «файлы»), медиатеки.
    static let skipNames: Set<String> = ["node_modules", "Pods", "Carthage", "DerivedData", "vendor", "venv", ".venv",
                                         "site-packages", "target", "build", "SourcePackages", "intermediates", "dist", "out"]
    /// Пакеты-медиатеки: внутри — данные приложения, по файлам не трогаем.
    static let libraryExtensions: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "band",
                                                 "fcpbundle", "aplibrary", "migratedphotolibrary", "photolibrary"]
    /// Виртуальные машины — одной строкой, целиком.
    static let vmExtensions: Set<String> = ["utm", "pvm", "vmwarevm"]
    /// Меньше этого дубликаты не ищем: мелочь, а хешировать долго.
    static let duplicateMin: Int64 = 1024 * 1024

    struct Found: Sendable {
        let url: URL
        /// Логический размер (для сравнения копий) и место на диске (для суммы).
        let logical: Int64
        let allocated: Int64
        let accessed: Date?
        let ubiquitous: Bool
        let fileID: UInt64
        let links: Int
        let isVM: Bool
        /// Размер и время изменения при поиске (для дубликатов — сверка перед удалением).
        var stamp: FileStamp?
    }

    struct Result: Sendable {
        var files: [Found] = []
        /// Папки, куда macOS не пустила.
        var denied: [String] = []
    }

    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                                                    .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                                    .contentAccessDateKey, .isUbiquitousItemKey,
                                                    .linkCountKey, .isHiddenKey]

    /// Обход в фоне; отмена вызывающей задачи доходит до обхода (он вернёт то, что успел, — вызывающий результат отбросит).
    static func walkAsync() async -> Result {
        let t = Task.detached(priority: .userInitiated) { walk() }
        return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
    }

    /// Дубликаты в фоне; отмена доходит до хеширования.
    static func duplicatesAsync(_ files: [Found]) async -> [[Found]] {
        let t = Task.detached(priority: .utility) { await duplicates(files) }
        return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
    }

    /// Обойти папки: файлы от `minSize` и больше. Ссылки не раскрываются, скрытое пропускается.
    /// Один файл (по идентификатору) — один раз, даже если папки пересекаются.
    static func walk(home: URL = SafePaths.home, roots: [String] = roots, minSize: Int64 = duplicateMin) -> Result {
        var out = Result()
        var seen = Set<UInt64>()
        let fm = FileManager.default
        for r in roots {
            if Task.isCancelled { return out }
            let root = home.appendingPathComponent(r)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { continue }
            // Нет доступа — сразу видно по чтению списка.
            if (try? fm.contentsOfDirectory(atPath: root.path)) == nil { out.denied.append(r); continue }
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles],
                                        errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL {
                if Task.isCancelled { return out }
                guard let v = try? url.resourceValues(forKeys: keys), v.isSymbolicLink != true else { continue }
                let ext = url.pathExtension.lowercased()
                if v.isDirectory == true {
                    if skipNames.contains(url.lastPathComponent) || libraryExtensions.contains(ext) { e.skipDescendants(); continue }
                    if v.isPackage == true {
                        e.skipDescendants()
                        guard vmExtensions.contains(ext), !hasLock(url) else { continue }
                        let size = Sizer.size(of: url)
                        guard size >= minSize else { continue }
                        out.files.append(Found(url: url, logical: size, allocated: size, accessed: v.contentAccessDate,
                                               ubiquitous: v.isUbiquitousItem == true, fileID: 0, links: 1, isVM: true))
                    }
                    continue
                }
                guard v.isRegularFile == true else { continue }
                let logical = Int64(v.fileSize ?? 0)
                guard logical >= minSize else { continue }
                let id = fileID(url.path)
                if id != 0 { guard seen.insert(id).inserted else { continue } }
                // Место, которое вернётся: у полного клона — его доля.
                let allocated = Sizer.fileShare(url.path, fallback: Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? Int(logical)))
                out.files.append(Found(url: url, logical: logical, allocated: allocated,
                                       accessed: v.contentAccessDate, ubiquitous: v.isUbiquitousItem == true,
                                       fileID: id, links: v.linkCount ?? 1, isVM: false, stamp: FileStamp.of(url.path)))
            }
        }
        return out
    }

    /// Файл на диске: номер узла и устройства (одно и то же под разными путями — один файл).
    private static func fileID(_ path: String) -> UInt64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        return UInt64(st.st_ino) ^ (UInt64(UInt32(bitPattern: st.st_dev)) << 44)
    }

    /// Виртуальная машина запущена — внутри (на два уровня) лежит файл блокировки.
    private static func hasLock(_ url: URL) -> Bool {
        let fm = FileManager.default
        func scan(_ u: URL, _ depth: Int) -> Bool {
            guard let list = try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return false }
            for f in list {
                let n = f.lastPathComponent.lowercased()
                if n.hasSuffix(".lck") || n.hasSuffix(".lock") { return true }
                if depth > 0, (try? f.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true, scan(f, depth - 1) { return true }
            }
            return false
        }
        return scan(url, 1)
    }

    // MARK: Большие файлы

    static func large(_ files: [Found], min: Int64) -> [CleanItem] {
        files.filter { $0.logical >= min }
            .sorted { $0.allocated > $1.allocated }
            .map { f in
                CleanItem(category: .large, title: f.url.lastPathComponent, reason: describe(f), safety: .review,
                          urls: [f.url], size: f.allocated)
            }
    }

    /// «~/Downloads · открывался 8 месяцев назад»; в iCloud — предупреждение.
    static func describe(_ f: Found) -> String {
        let folder = SafePaths.short(f.url.deletingLastPathComponent().path)
        if f.ubiquitous { return String(localized: "\(folder) · в iCloud, удалится на всех устройствах") }
        if f.isVM { return String(localized: "\(folder) · виртуальная машина") }
        guard let a = f.accessed else { return folder }
        return String(localized: "\(folder) · открывался \(relative(a))")
    }

    static func relative(_ d: Date) -> String {
        let r = RelativeDateTimeFormatter()
        r.locale = AppLocale.current
        r.unitsStyle = .full
        return r.localizedString(for: d, relativeTo: Date())
    }

    // MARK: Дубликаты

    /// Группы одинаковых файлов: по логическому размеру → хеш начала и конца → полный хеш.
    /// Жёсткие ссылки и полные клоны APFS не в счёт: удаление такой «копии» не освобождает места.
    static func duplicates(_ files: [Found]) async -> [[Found]] {
        let candidates = files.filter { !$0.isVM && $0.links <= 1 && !$0.ubiquitous && !Clone.sharesAllBlocks($0.url.path) }
        let bySize = Dictionary(grouping: candidates, by: \.logical).values.filter { $0.count > 1 }
        var groups: [[Found]] = []
        for bucket in bySize {
            if Task.isCancelled { return [] }
            let partial = await hashAll(bucket, full: false)
            for sameStart in Dictionary(grouping: partial, by: \.1).values where sameStart.count > 1 {
                if Task.isCancelled { return [] }
                let list = sameStart.map(\.0)
                // Маленький файл уже прочитан целиком частичным хешем.
                let full = list[0].logical <= 2 * Hash.chunk ? sameStart : await hashAll(list, full: true)
                for same in Dictionary(grouping: full, by: \.1).values where same.count > 1 {
                    groups.append(same.map(\.0))
                }
            }
        }
        return groups.sorted { ($0[0].allocated * Int64($0.count - 1)) > ($1[0].allocated * Int64($1.count - 1)) }
    }

    /// По три файла сразу.
    private static func hashAll(_ list: [Found], full: Bool) async -> [(Found, String)] {
        await withTaskGroup(of: (Found, String)?.self) { g in
            var next = 0
            func add() {
                guard next < list.count else { return }
                let f = list[next]
                next += 1
                g.addTask {
                    guard !Task.isCancelled, let h = full ? Hash.full(f.url) : Hash.partial(f.url, size: f.logical) else { return nil }
                    return (f, h)
                }
            }
            for _ in 0..<3 { add() }
            var out: [(Found, String)] = []
            for await r in g {
                if let r { out.append(r) }
                add()
            }
            return out
        }
    }

    /// Какую копию оставить: из «настоящих» папок, а не из Загрузок; с обычным именем, а не «копия» или «(1)»;
    /// потом — с коротким путём.
    static func keeper(_ group: [URL]) -> URL {
        func place(_ u: URL) -> Int {
            let p = SafePaths.short(u.path)
            if p.hasPrefix("~/Downloads/") { return 2 }
            if p.hasPrefix("~/Desktop/") { return 1 }
            return 0
        }
        func copyName(_ u: URL) -> Bool {
            let n = u.deletingPathExtension().lastPathComponent.lowercased()
            return n.range(of: #"(\s\(\d+\)|\s\d+|[\s-]?(copy|копия)(\s\d+)?)$"#, options: .regularExpression) != nil
        }
        return group.min { a, b in
            (place(a), copyName(a) ? 1 : 0, a.path.count, a.path) < (place(b), copyName(b) ? 1 : 0, b.path.count, b.path)
        } ?? group[0]
    }

    static func copiesWord(_ n: Int) -> String {
        let d = n % 10, h = n % 100
        if d == 1 && h != 11 { return "копия" }
        if (2...4).contains(d) && !(12...14).contains(h) { return "копии" }
        return "копий"
    }

    /// Отметки копий группы по пути.
    static func stamps(_ group: [Found]) -> [String: FileStamp] {
        var out: [String: FileStamp] = [:]
        for f in group { if let s = f.stamp { out[f.url.path] = s } }
        return out
    }

    /// Строка дубликатов: в Корзину — все копии, кроме оставляемой. stamps — отметки всех копий с поиска:
    /// без них группа в Корзину не уйдёт.
    static func duplicateItem(_ group: [URL], keep: URL, size each: Int64, stamps: [String: FileStamp]) -> CleanItem {
        let extra = group.filter { $0 != keep }
        let kept = SafePaths.short(keep.path)
        var item = CleanItem(category: .duplicates, title: keep.lastPathComponent,
                             reason: String(localized: "\(group.count) копий · оставим \(kept)", comment: "plural"), safety: .review,
                             urls: extra, size: each * Int64(extra.count))
        item.copies = group
        item.stamps = stamps
        return item
    }
}

/// Размер и время изменения обычного файла (не ссылки): тот ли это файл, что был при поиске.
nonisolated struct FileStamp: Sendable, Hashable {
    let size: Int64
    let sec: Int
    let nsec: Int

    static func of(_ path: String) -> FileStamp? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileStamp(size: Int64(st.st_size), sec: Int(st.st_mtimespec.tv_sec), nsec: Int(st.st_mtimespec.tv_nsec))
    }
}

/// Хеши содержимого без отметки «открывался»: чтение для сравнения не должно менять дату последнего открытия.
nonisolated enum Hash {
    static let chunk = 64 * 1024

    static func partial(_ url: URL, size: Int64) -> String? {
        noAccessTime()
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        withUnsafeBytes(of: size) { sha.update(bufferPointer: $0) }
        guard let head = try? h.read(upToCount: chunk) else { return nil }
        sha.update(data: head)
        if size > Int64(chunk) {
            try? h.seek(toOffset: UInt64(max(size - Int64(chunk), Int64(chunk))))
            guard let tail = try? h.read(upToCount: chunk) else { return nil }
            sha.update(data: tail)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func full(_ url: URL) -> String? {
        noAccessTime()
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        // В конце файла read отдаёт nil (а не пустые данные); ошибка чтения — исключение.
        do {
            while let d = try h.read(upToCount: 1024 * 1024), !d.isEmpty {
                // Отмена: не дочитываем большой файл до конца.
                if Task.isCancelled { return nil }
                sha.update(data: d)
            }
        } catch {
            return nil
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func noAccessTime() {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_THREAD, IOPOL_ATIME_UPDATES_OFF)
    }
}

/// Полный клон APFS (все блоки общие с другим файлом): удаление не освобождает места.
nonisolated enum Clone {
    static func sharesAllBlocks(_ path: String) -> Bool {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        var buf = [UInt8](repeating: 0, count: 64)
        let r = buf.withUnsafeMutableBytes { getattrlist(path, &list, $0.baseAddress, $0.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) }
        guard r == 0 else { return false }
        let flags = buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) }
        return flags & UInt64(EF_SHARES_ALL_BLOCKS) != 0
    }
}
