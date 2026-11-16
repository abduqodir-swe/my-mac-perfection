import Foundation

/// Сколько места реально вернётся, если это удалить (как `du`, но точнее):
/// - выделенный размер, а не логический;
/// - полный клон APFS (все блоки общие с другими копиями) — доля: выделенное / число клонов;
/// - файл с жёсткими ссылками — только если все его ссылки внутри папки (иначе он остаётся жить снаружи);
/// - по ссылкам не ходит, на другие диски не переходит, недоступное пропускает.
/// Обход — getattrlistbulk: одна системная функция на папку вместо вызова на каждый файл.
nonisolated enum Sizer {
    static func size(of urls: [URL]) -> Int64 { urls.reduce(0) { $0 + size(of: $1) } }

    static func size(of url: URL) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return 0 }
        switch st.st_mode & S_IFMT {
        case S_IFREG: return fileShare(url.path, fallback: Int64(st.st_blocks) * 512)
        case S_IFDIR:
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY)
            guard fd >= 0 else { return 0 }
            let walker = Walker(device: st.st_dev)
            walker.walk(fd, depth: 0)
            close(fd)
            return walker.result
        default: return 0
        }
    }

    /// Простой подсчёт (каждый файл целиком) — для сравнения в самопроверке.
    static func plain(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let v = try? url.resourceValues(forKeys: keys), v.isSymbolicLink != true else { return 0 }
        if v.isRegularFile == true { return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0) }
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                     errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        while let f = e.nextObject() as? URL {
            guard let r = try? f.resourceValues(forKeys: keys), r.isRegularFile == true else { continue }
            total += Int64(r.totalFileAllocatedSize ?? r.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Доля одного файла: выделенное, у полного клона — делённое на число клонов.
    static func fileShare(_ path: String, fallback: Int64) -> Int64 {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS | ATTR_CMNEXT_CLONE_REFCNT)
        var buf = [UInt8](repeating: 0, count: 64)
        let r = buf.withUnsafeMutableBytes { getattrlist(path, &list, $0.baseAddress, $0.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) }
        guard r == 0 else { return fallback }
        return buf.withUnsafeBytes { b in
            let alloc = b.loadUnaligned(fromByteOffset: 4, as: Int64.self)
            let flags = b.loadUnaligned(fromByteOffset: 12, as: UInt64.self)
            let refs = b.loadUnaligned(fromByteOffset: 20, as: UInt32.self)
            return share(alloc, flags: flags, refs: refs)
        }
    }

    @inline(__always) static func share(_ alloc: Int64, flags: UInt64, refs: UInt32) -> Int64 {
        guard flags & UInt64(EF_SHARES_ALL_BLOCKS) != 0, refs > 1 else { return alloc }
        return alloc / Int64(refs)
    }

    /// Обход одной папки с подпапками.
    private final class Walker {
        let device: dev_t
        var total: Int64 = 0
        /// Файлы с жёсткими ссылками: сколько ссылок нашлось внутри, сколько всего, размер.
        var links: [UInt64: (seen: UInt32, count: UInt32, size: Int64)] = [:]
        /// Итог с файлами, у которых все ссылки внутри.
        var result: Int64 { total + links.values.reduce(0) { $1.seen >= $1.count ? $0 + $1.size : $0 } }
        /// Ядро не поняло расширенных атрибутов (старая ФС) — без них.
        var extended = true
        private var buffer = [UInt8](repeating: 0, count: 256 * 1024)

        init(device: dev_t) { self.device = device }

        func walk(_ dir: Int32, depth: Int) {
            guard depth < 256 else { return }
            var subdirs: [String] = []
            while true {
                var list = attrlist()
                list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
                list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_DEVID)
                    | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_FILEID) | attrgroup_t(ATTR_CMN_ERROR)
                list.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
                if extended { list.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS | ATTR_CMNEXT_CLONE_REFCNT) }
                let options = UInt64(FSOPT_PACK_INVAL_ATTRS) | (extended ? UInt64(FSOPT_ATTR_CMN_EXTENDED) : 0)
                let n = buffer.withUnsafeMutableBytes { getattrlistbulk(dir, &list, $0.baseAddress!, $0.count, options) }
                if n < 0 {
                    if errno == EINVAL, extended { extended = false; continue }
                    break
                }
                if n == 0 { break }
                buffer.withUnsafeBytes { b in
                    var entry = 0
                    for _ in 0..<n {
                        let length = Int(b.loadUnaligned(fromByteOffset: entry, as: UInt32.self))
                        defer { entry += length }
                        var p = entry + 4
                        let common = b.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                        let file = b.loadUnaligned(fromByteOffset: p + 12, as: UInt32.self)
                        let fork = b.loadUnaligned(fromByteOffset: p + 16, as: UInt32.self)
                        p += 20
                        // Ошибка у одной записи — пропускаем только её.
                        if common & attrgroup_t(ATTR_CMN_ERROR) != 0 {
                            let err = b.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                            p += 4
                            if err != 0 { continue }
                        }
                        var name = ""
                        if common & attrgroup_t(ATTR_CMN_NAME) != 0 {
                            let off = Int(b.loadUnaligned(fromByteOffset: p, as: Int32.self))
                            let len = Int(b.loadUnaligned(fromByteOffset: p + 4, as: UInt32.self))
                            let start = p + off
                            if len > 1, start + len <= b.count {
                                name = String(decoding: UnsafeRawBufferPointer(rebasing: b[start..<(start + len - 1)]), as: UTF8.self)
                            }
                            p += 8
                        }
                        var dev: dev_t = device
                        if common & attrgroup_t(ATTR_CMN_DEVID) != 0 {
                            dev = b.loadUnaligned(fromByteOffset: p, as: dev_t.self)
                            p += 4
                        }
                        var type: UInt32 = 0
                        if common & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
                            type = b.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                            p += 4
                        }
                        var fileID: UInt64 = 0
                        if common & attrgroup_t(ATTR_CMN_FILEID) != 0 {
                            fileID = b.loadUnaligned(fromByteOffset: p, as: UInt64.self)
                            p += 8
                        }
                        guard dev == device else { continue }
                        if type == VDIR.rawValue {
                            if !name.isEmpty { subdirs.append(name) }
                            continue
                        }
                        guard type == VREG.rawValue else { continue }
                        var linkCount: UInt32 = 1
                        if file & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 {
                            linkCount = b.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                            p += 4
                        }
                        var alloc: Int64 = 0
                        if file & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
                            alloc = b.loadUnaligned(fromByteOffset: p, as: Int64.self)
                            p += 8
                        }
                        var flags: UInt64 = 0
                        var refs: UInt32 = 0
                        if fork & attrgroup_t(ATTR_CMNEXT_EXT_FLAGS) != 0 {
                            flags = b.loadUnaligned(fromByteOffset: p, as: UInt64.self)
                            p += 8
                        }
                        if fork & attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT) != 0 {
                            refs = b.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                            p += 4
                        }
                        if linkCount > 1 {
                            let old = links[fileID]
                            links[fileID] = ((old?.seen ?? 0) + 1, linkCount, Sizer.share(alloc, flags: flags, refs: refs))
                            continue
                        }
                        total += Sizer.share(alloc, flags: flags, refs: refs)
                    }
                }
            }
            for name in subdirs {
                let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_DIRECTORY)
                guard fd >= 0 else { continue }
                walk(fd, depth: depth + 1)
                close(fd)
            }
        }
    }
}
