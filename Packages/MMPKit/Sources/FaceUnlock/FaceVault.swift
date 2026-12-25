import CryptoKit
import Foundation
import LocalAuthentication

/// Хранилище лица и пароля: один зашифрованный файл. Закрытый ключ живёт в Secure Enclave этого Mac, поэтому
/// скопированный файл нигде больше не откроется. Открывается без вопроса: пользователь уже вошёл в Mac паролем.
/// От других программ файл бережёт добавка из связки ключей (`FacePepper`): её отдают только нашему приложению.
/// Touch ID (`confirm`) спрашивается отдельно, когда защиту меняют.
///
/// Файл может переписать любая программа пользователя, поэтому при записи из него не берётся ничего: ключ каждый
/// раз новый. Иначе достаточно было бы подложить свой открытый ключ и дождаться сохранения. Добавка тоже
/// новая на каждую запись: старая копия файла после неё не открывается.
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
        var version = 3
        /// Имя добавки в связке ключей; nil — файл первой версии.
        var id: String?
        let key: Data
        let ephemeral: Data
        let looks: Int
        var attention: Bool?
        var unlocks: Bool?
        let box: Data
    }

    typealias Key = (blob: Data, publicKey: P256.KeyAgreement.PublicKey)

    enum Failure: Error, Equatable { case cancelled, noEnclave, unreadable, auth(String) }

    let url: URL
    var pepper = FacePepper.keychain
    /// Новый ключ; в тестах — обычный, там Secure Enclave может не быть.
    var makeKey: @Sendable () throws -> Key = {
        let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: FaceVault.access())
        return (k.dataRepresentation, k.publicKey)
    }

    /// Файлы первых двух версий были только в отладочной сборке: там их ещё открываем (ключ в них просит Touch ID),
    /// у пользователей их нет.
    private static var oldest: Int {
        #if DEBUG
        1
        #else
        3
        #endif
    }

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
        guard let d = try? Data(contentsOf: url), let f = try? PropertyListDecoder().decode(File.self, from: d), (Self.oldest ... 3).contains(f.version)
        else { throw Failure.unreadable }
        return f
    }

    /// Файл откроется без Touch ID: он новый, испорчен или его ещё нет.
    var asksNothing: Bool { ((try? read())?.version ?? 3) >= 3 }

    func erase() throws {
        // Без добавки не откроется ни сам файл, ни его копии в резервных копиях.
        pepper.keep(nil)
        guard exists else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: Открыть

    /// Прочитать. Touch ID спрашивается, только если файл старый; потом он переписывается по-новому.
    @concurrent func open(reason: String) async throws -> Payload {
        guard Self.available else { throw Failure.noEnclave }
        guard exists else { return Payload() }
        let f = try read()
        let context = f.version < 3 ? try await ask(reason) : nil
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: f.key, authenticationContext: context)
            let p = try unseal(f) { try key.sharedSecretFromKeyAgreement(with: $0) }
            if f.version < 3 { try save(p) }
            return p
        } catch { throw Failure.unreadable }
    }

    /// Убедиться, что за Mac сидит хозяин: Touch ID или пароль.
    @concurrent func confirm(reason: String) async throws {
        guard Self.available else { throw Failure.noEnclave }
        _ = try await ask(reason)
    }

    private func ask(_ reason: String) async throws -> LAContext {
        let access = try Self.access([.privateKeyUsage, .userPresence])
        let context = LAContext()
        do {
            guard try await context.evaluateAccessControl(access, operation: .useKeyKeyExchange, localizedReason: reason) else { throw Failure.cancelled }
        } catch let e as LAError {
            switch e.code {
            case .userCancel, .appCancel, .systemCancel: throw Failure.cancelled
            default: throw Failure.auth(e.localizedDescription)
            }
        }
        return context
    }

    /// Записать всё заново: новый ключ, новая добавка. С диска не читаем ничего.
    func save(_ p: Payload) throws {
        let id = UUID().uuidString, salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let f = try Self.seal(p, key: makeKey(), id: id, pepper: salt)
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        let data = try enc.encode(f)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Сначала добавка, потом файл, потом старые добавки: сбой посередине ничего не запрёт.
        try pepper.add(id, salt)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        pepper.keep(id)
    }

    // MARK: Шифрование

    private static func access(_ flags: SecAccessControlCreateFlags = .privateKeyUsage) throws -> SecAccessControl {
        var e: Unmanaged<CFError>?
        guard let a = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &e)
        else { throw e?.takeRetainedValue() as Error? ?? Failure.noEnclave }
        return a
    }

    /// Общий секрет одноразовой пары и нашего ключа вместе с добавкой и есть ключ шифрования.
    static func seal(_ p: Payload, key: Key, id: String, pepper: Data) throws -> File {
        let once = P256.KeyAgreement.PrivateKey()
        let pub = once.publicKey.rawRepresentation
        let sym = symmetric(try once.sharedSecretFromKeyAgreement(with: key.publicKey), pub + pepper)
        let data = try PropertyListEncoder().encode(p)
        let unlocks: Bool? = p.password != nil ? true : nil
        let box = try AES.GCM.seal(data, using: sym, authenticating: tag(p.looks.count, p.attention, unlocks)).combined!
        return File(id: id, key: key.blob, ephemeral: pub, looks: p.looks.count, attention: p.attention, unlocks: unlocks, box: box)
    }

    func unseal(_ f: File, agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret) throws -> Payload {
        var salt = f.ephemeral
        if f.version >= 2 {
            guard let id = f.id, let extra = pepper.read(id) else { throw Failure.unreadable }
            salt += extra
        }
        let sym = Self.symmetric(try agree(P256.KeyAgreement.PublicKey(rawRepresentation: f.ephemeral)), salt)
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: f.box), using: sym, authenticating: Self.tag(f.looks, f.attention, f.unlocks))
        return try PropertyListDecoder().decode(Payload.self, from: data)
    }

    private static func symmetric(_ s: SharedSecret, _ salt: Data) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("mmp.face.v1".utf8), outputByteCount: 32)
    }

    private static func tag(_ looks: Int, _ attention: Bool?, _ unlocks: Bool?) -> Data {
        Data(("v1 \(looks)" + (attention.map { $0 ? " a1" : " a0" } ?? "") + (unlocks.map { $0 ? " u1" : " u0" } ?? "")).utf8)
    }
}

/// Добавка к шифру в связке ключей. Прочитать её без вопроса пользователю может только наше приложение: связка
/// сверяет подпись. Хранится одна — от последней записи.
nonisolated struct FacePepper: Sendable {
    let add: @Sendable (String, Data) throws -> Void
    let read: @Sendable (String) -> Data?
    /// Оставить только эту; nil — стереть все.
    let keep: @Sendable (String?) -> Void

    static let keychain: FacePepper = {
        let service = (Bundle.main.bundleIdentifier ?? "com.mymacperfection.app") + ".face"
        @Sendable func item(_ id: String?) -> [CFString: Any] {
            var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
            if let id { q[kSecAttrAccount] = id }
            return q
        }
        return FacePepper(add: { id, data in
            var q = item(id)
            q[kSecValueData] = data
            q[kSecAttrLabel] = "My Mac Perfection Face Unlock"
            let e = SecItemAdd(q as CFDictionary, nil)
            guard e == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(e)) }
        }, read: { id in
            var q = item(id)
            q[kSecReturnData] = true
            var out: CFTypeRef?
            return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
        }, keep: { id in
            var q = item(nil)
            q[kSecReturnAttributes] = true
            q[kSecMatchLimit] = kSecMatchLimitAll
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let all = out as? [[CFString: Any]] else { return }
            for a in all.compactMap({ $0[kSecAttrAccount] as? String }) where a != id { SecItemDelete(item(a) as CFDictionary) }
        })
    }()
}
