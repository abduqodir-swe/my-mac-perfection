import Foundation

/// Сколько места занимает файл или папка на диске (выделенный размер, как «На диске» в Finder).
/// По ссылкам не ходит, недоступное пропускает.
nonisolated enum Sizer {
    private static let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]

    static func size(of url: URL) -> Int64 {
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

    static func size(of urls: [URL]) -> Int64 { urls.reduce(0) { $0 + size(of: $1) } }
}
