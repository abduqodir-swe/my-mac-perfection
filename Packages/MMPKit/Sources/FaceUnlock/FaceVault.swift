import CryptoKit
import Foundation
import LocalAuthentication

/// Хранилище лица: один зашифрованный файл. Закрытый ключ живёт в Secure Enclave этого Mac и работает только
/// после Touch ID (или пароля), поэтому скопированный файл нигде больше не откроется. Записать новое можно без
/// Touch ID: для этого хватает открытого ключа.
nonisolated struct FaceVault: Sendable {
    struct Payload: Codable, Equatable, Sendable {
        var looks: [FaceLook] = []
        /// «Требовать внимание»; nil в старых файлах — включено.
        var attention: Bool?
        /// Пароль от Mac; nil — разблокировка выключена.
        var password: Data?
    }

    /// Что лежит на диске. `looks` — только число обликов, `attention` и `unlocks` — тумблеры: их видно, не открывая файл,
    /// но подменить нельзя, шифр их проверяет.
    struct File: Codable, Sendable {
        var version = 1
        let key: Data
        let publicKey: Data
        let ephemeral: Data
        let looks: Int
        var attention: Bool?
        var unlocks: Bool?
        let box: Data
    }

    enum Failure: Error, Equatable { case cancelled, noEnclave, unreadable, auth(String) }

    let url: URL

    static var standard: FaceVault {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.mymacperfection.app", isDirectory: true)
        return FaceVault(url: dir.appendingPathComponent("face.sealed"))
    }

    static var available: Bool { SecureEnclave.isAvailable }
    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    /// Число обликов на диске; nil — файла нет или он испорчен.
    var count: Int? { (try? read())?.looks }

    func read() throws -> File {
        guard let d = try? Data(contentsOf: url), let f = try? PropertyListDecoder().decode(File.self, from: d), f.version == 1
        else { throw Failure.unreadable }
        return f
    }

    func erase() throws {
        guard exists else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: Открыть

    /// Спросить Touch ID и прочитать. Файла ещё нет — спросить и завести пустой: добавить лицо тоже может только хозяин.
    @concurrent func open(reason: String) async throws -> Payload {
        guard Self.available else { throw Failure.noEnclave }
        let access = try Self.access()
        let context = LAContext()
        do {
            guard try await context.evaluateAccessControl(access, operation: .useKeyKeyExchange, localizedReason: reason) else { throw Failure.cancelled }
        } catch let e as LAError {
            switch e.code {
            case .userCancel, .appCancel, .systemCancel: throw Failure.cancelled
            default: throw Failure.auth(e.localizedDescription)
            }
        }
        guard exists else {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            try write(Payload(), key: key.dataRepresentation, publicKey: key.publicKey)
            return Payload()
        }
        let f = try read()
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: f.key, authenticationContext: context)
            return try Self.unseal(f) { try key.sharedSecretFromKeyAgreement(with: $0) }
        } catch { throw Failure.unreadable }
    }

    /// Записать: прежний ключ, новое содержимое.
    func save(_ p: Payload) throws {
        let f = try read()
        try write(p, key: f.key, publicKey: P256.KeyAgreement.PublicKey(rawRepresentation: f.publicKey))
    }

    func write(_ p: Payload, key: Data, publicKey: P256.KeyAgreement.PublicKey) throws {
        let f = try Self.seal(p, key: key, publicKey: publicKey)
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(f).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Шифрование

    private static func access() throws -> SecAccessControl {
        var e: Unmanaged<CFError>?
        guard let a = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &e)
        else { throw e?.takeRetainedValue() as Error? ?? Failure.noEnclave }
        return a
    }

    /// На каждую запись — новая одноразовая пара; общий с нашим ключом секрет и есть ключ шифрования.
    static func seal(_ p: Payload, key: Data, publicKey: P256.KeyAgreement.PublicKey) throws -> File {
        let once = P256.KeyAgreement.PrivateKey()
        let pub = once.publicKey.rawRepresentation
        let sym = symmetric(try once.sharedSecretFromKeyAgreement(with: publicKey), pub)
        let data = try PropertyListEncoder().encode(p)
        let box = try AES.GCM.seal(data, using: sym, authenticating: tag(p.looks.count, p.attention, p.password != nil ? true : nil)).combined!
        return File(key: key, publicKey: publicKey.rawRepresentation, ephemeral: pub, looks: p.looks.count, attention: p.attention,
                    unlocks: p.password != nil ? true : nil, box: box)
    }

    static func unseal(_ f: File, agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret) throws -> Payload {
        let sym = symmetric(try agree(P256.KeyAgreement.PublicKey(rawRepresentation: f.ephemeral)), f.ephemeral)
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: f.box), using: sym, authenticating: tag(f.looks, f.attention, f.unlocks))
        return try PropertyListDecoder().decode(Payload.self, from: data)
    }

    private static func symmetric(_ s: SharedSecret, _ salt: Data) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("mmp.face.v1".utf8), outputByteCount: 32)
    }

    private static func tag(_ looks: Int, _ attention: Bool?, _ unlocks: Bool?) -> Data {
        Data(("v1 \(looks)" + (attention.map { $0 ? " a1" : " a0" } ?? "") + (unlocks.map { $0 ? " u1" : " u0" } ?? "")).utf8)
    }
}
