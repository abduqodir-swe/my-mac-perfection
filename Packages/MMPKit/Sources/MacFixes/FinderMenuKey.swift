import CryptoKit
import Darwin
import Foundation

/// Ключ подписи команд правого клика. Расширение в песочнице и без общей группы, поэтому ключ лежит
/// в двух местах: у приложения (Application Support, права 0600) и копией в контейнере самого расширения —
/// туда кладёт приложение, расширение читает у себя. Команда без верной подписи, старше 10 с
/// или с уже виденным одноразовым числом не исполняется.
nonisolated enum FinderMenuKey {
    static let fileName = "finder-menu.key"
    /// Сколько секунд команда считается свежей.
    static let maxAge: Double = 10

    /// Ключ приложения: есть — читаем, нет — создаём (32 случайных байта).
    static func load() -> SymmetricKey? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("My Mac Perfection", isDirectory: true)
        let url = base.appendingPathComponent(fileName)
        if let data = try? Data(contentsOf: url), data.count == 32 {
            chmod(url.path, 0o600)
            return SymmetricKey(data: data)
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let key = SymmetricKey(size: .bits256)
        guard write(key.withUnsafeBytes { Data($0) }, to: url) else { return nil }
        return key
    }

    /// Копия ключа в контейнер расширения — только если контейнер уже есть (расширение хоть раз запускалось).
    @discardableResult
    static func share(_ key: SymmetricKey, extensionID: String) -> Bool {
        let container = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Containers/\(extensionID)", isDirectory: true)
        guard FileManager.default.fileExists(atPath: container.path) else { return false }
        let dir = container.appendingPathComponent("Data/Library/Application Support", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return write(key.withUnsafeBytes { Data($0) }, to: dir.appendingPathComponent(fileName))
    }

    /// Записать файл сразу с правами 0600 (без промежутка, когда его могут прочитать другие) и подменить целиком.
    private static func write(_ data: Data, to url: URL) -> Bool {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count, rename(tmp.path, url.path) == 0 else { unlink(tmp.path); return false }
        return true
    }

    /// Подпись — HMAC-SHA256 по «команда\nвремя\nодноразовое число» (так же считает расширение).
    /// Разобрать и проверить конверт {"p": команда, "t": мс с 1970, "n": одноразовое число, "m": подпись base64}.
    /// Возвращает команду, одноразовое число и время отправки; nil — подпись или формат не те.
    static func verify(_ envelope: String, key: SymmetricKey) -> (payload: String, nonce: String, time: Double)? {
        guard let e = (try? JSONSerialization.jsonObject(with: Data(envelope.utf8))) as? [String: Any],
              let p = e["p"] as? String, let t = e["t"] as? String, let n = e["n"] as? String,
              let m = e["m"] as? String, let sig = Data(base64Encoded: m),
              let ms = Double(t), n.count >= 16, n.count <= 64 else { return nil }
        guard HMAC<SHA256>.isValidAuthenticationCode(sig, authenticating: Data("\(p)\n\(t)\n\(n)".utf8), using: key) else { return nil }
        return (p, n, ms / 1000)
    }
}
