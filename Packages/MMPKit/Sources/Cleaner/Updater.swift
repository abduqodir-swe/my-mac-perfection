import AppKit
import CryptoKit
import Foundation

/// App Store: версии с публичного сервиса Apple по идентификаторам приложений (решение автора).
/// Обновить — открыть страницу приложения в App Store.
nonisolated enum AppStoreCheck {
    static func check(_ app: InstalledApp) async -> AppUpdate? {
        guard app.appStore, var c = URLComponents(string: "https://itunes.apple.com/lookup") else { return nil }
        c.queryItems = [URLQueryItem(name: "bundleId", value: app.bundleID), URLQueryItem(name: "entity", value: "macSoftware")]
        guard let url = c.url, let (d, r) = try? await URLSession.shared.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let first = (j["results"] as? [[String: Any]])?.first,
              let version = first["version"] as? String, let installed = app.version,
              Sparkle.compare(version, installed) == .orderedDescending else { return nil }
        let page = (first["trackId"] as? Int).flatMap { URL(string: "macappstore://apps.apple.com/app/id\($0)") }
        return AppUpdate(source: .appStore, name: app.name, key: app.bundleID, installed: installed, available: version,
                         appURL: app.url, notesURL: page, downloadURL: page, signature: nil, length: nil)
    }
}

/// Установка обновления Sparkle своими силами — только с двумя проверками:
/// подпись файла ключом разработчика (EdDSA, ключ — в самом установленном приложении)
/// и подпись кода новой версии той же командой разработчиков, что у старой.
nonisolated enum SparkleInstaller {
    enum Failure: Error, CustomStringConvertible {
        case noKey, badSignature, download(String), unpack(String), notFound, codeSign(String), move(String)
        var description: String {
            switch self {
            case .noKey: String(localized: "Нет ключа подписи, обнови в самом приложении")
            case .badSignature: String(localized: "Подпись не сошлась, файл не от разработчика")
            case let .download(s): String(localized: "Не скачалось: \(s)")
            case let .unpack(s): String(localized: "Не распаковалось: \(s)")
            case .notFound: String(localized: "В обновлении нет этого приложения")
            case let .codeSign(s): String(localized: "Подпись кода не та: \(s)")
            case let .move(s): String(localized: "Не удалось заменить: \(s)")
            }
        }
    }

    /// Скачать, проверить, распаковать. Возвращает новую версию во временной папке — ещё ничего не заменено.
    /// Не вышло — временная папка убирается.
    static func prepare(_ u: AppUpdate, progress: @escaping @Sendable (String) -> Void) async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("mmp-update-\(UUID().uuidString)")
        do {
            return try await prepare(u, work: work, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    private static func prepare(_ u: AppUpdate, work: URL, progress: @escaping @Sendable (String) -> Void) async throws -> URL {
        guard let app = u.appURL, let src = u.downloadURL else { throw Failure.notFound }
        guard let keyText = Bundle(url: app)?.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let keyData = Data(base64Encoded: keyText.trimmingCharacters(in: .whitespaces)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let sigText = u.signature, let sig = Data(base64Encoded: sigText) else { throw Failure.noKey }
        progress(String(localized: "Скачиваю"))
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let file = work.appendingPathComponent(src.lastPathComponent.isEmpty ? "update" : src.lastPathComponent)
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: src)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download(String(localized: "ответ сервера")) }
            try FileManager.default.moveItem(at: tmp, to: file)
        } catch let f as Failure {
            throw f
        } catch {
            throw Failure.download(error.localizedDescription)
        }
        progress(String(localized: "Проверяю подпись"))
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), key.isValidSignature(sig, for: data) else { throw Failure.badSignature }
        if let len = u.length, len > 0, Int64(data.count) != len { throw Failure.badSignature }
        progress(String(localized: "Распаковываю"))
        let out = work.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let ext = file.pathExtension.lowercased()
        if ext == "zip" {
            guard Proc.run("/usr/bin/ditto", ["-x", "-k", file.path, out.path], timeout: 300) != nil else { throw Failure.unpack("zip") }
        } else if ext == "dmg" {
            let mount = work.appendingPathComponent("mnt")
            try? FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            guard Proc.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, file.path], timeout: 300) != nil else {
                throw Failure.unpack("dmg")
            }
            defer { _ = Proc.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], timeout: 60) }
            for item in (try? FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? [] where item.pathExtension == "app" {
                _ = Proc.run("/usr/bin/ditto", [item.path, out.appendingPathComponent(item.lastPathComponent).path], timeout: 300)
            }
        } else if ["tar", "gz", "tgz", "bz2", "xz"].contains(ext) {
            guard Proc.run("/usr/bin/tar", ["-xf", file.path, "-C", out.path], timeout: 300) != nil else { throw Failure.unpack(ext) }
        } else {
            throw Failure.unpack(String(localized: "формат .\(ext) не поддерживается"))
        }
        guard let new = findApp(in: out, bundleID: u.key) else { throw Failure.notFound }
        progress(String(localized: "Проверяю подпись кода"))
        guard Proc.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path], timeout: 120) != nil else {
            throw Failure.codeSign(String(localized: "подпись нарушена"))
        }
        let oldTeam = team(app), newTeam = team(new)
        if let oldTeam, oldTeam != newTeam {
            let newName = newTeam ?? String(localized: "без команды")
            throw Failure.codeSign(String(localized: "\(newName) вместо \(oldTeam)"))
        }
        return new
    }

    /// Заменить: старую версию — в Корзину, новую — на её место. Не вышло — старую вернуть.
    static func replace(_ old: URL, with new: URL) throws -> URL? {
        var trashed: NSURL?
        do {
            try FileManager.default.trashItem(at: old, resultingItemURL: &trashed)
        } catch {
            throw Failure.move(error.localizedDescription)
        }
        do {
            try FileManager.default.moveItem(at: new, to: old)
        } catch {
            if let t = trashed as URL? { try? FileManager.default.moveItem(at: t, to: old) }
            throw Failure.move(error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent().deletingLastPathComponent())
        return trashed as URL?
    }

    static func findApp(in dir: URL, bundleID: String) -> URL? {
        let fm = FileManager.default
        // Приложение лежит сверху или на уровень глубже (папка внутри архива).
        let top = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let inner = top.filter { $0.pathExtension != "app" }.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        return (top + inner).first { $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == bundleID }
    }

    /// Команда разработчиков из подписи кода.
    static func team(_ app: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-dv", app.path]
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: d, as: UTF8.self)
        guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") }) else { return nil }
        let t = String(line.dropFirst("TeamIdentifier=".count))
        return t == "not set" ? nil : t
    }
}

extension Proc {
    /// Запустить и отдавать вывод построчно (stdout и stderr вместе). Возвращает код выхода.
    nonisolated static func stream(_ path: String, _ args: [String], env: [String: String]? = nil,
                                   line: @escaping @Sendable (String) -> Void) async -> Int32 {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            if let env { p.environment = env }
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            // Читают обработчик чтения и обработчик выхода (разные очереди) — всё под одним замком, чтобы строки шли по порядку.
            final class Buffer: @unchecked Sendable {
                let lock = NSLock()
                var rest = Data()
                let fd: Int32
                init(fd: Int32) { self.fd = fd }

                /// Забрать всё, что сейчас лежит в трубе, и отдать готовые строки; final — ещё и остаток без перевода строки.
                /// false — поток закончился.
                @discardableResult
                func drain(final: Bool = false, _ line: (String) -> Void) -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    var open = true
                    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                    while true {
                        let n = read(fd, &chunk, chunk.count)
                        if n > 0 { rest.append(contentsOf: chunk[0..<n]); continue }
                        open = n < 0 && errno == EAGAIN
                        break
                    }
                    while let i = rest.firstIndex(of: 10) {
                        let l = String(decoding: rest[rest.startIndex..<i], as: UTF8.self)
                        rest.removeSubrange(rest.startIndex...i)
                        line(l)
                    }
                    if final, !rest.isEmpty {
                        line(String(decoding: rest, as: UTF8.self))
                        rest = Data()
                    }
                    return open
                }
            }
            let fd = pipe.fileHandleForReading.fileDescriptor
            // Не блокирующее чтение: после выхода программы остаток забираем сами, не ожидая конца потока.
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            let buf = Buffer(fd: fd)
            pipe.fileHandleForReading.readabilityHandler = { h in
                if !buf.drain(line) { h.readabilityHandler = nil }
            }
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                // Последние строки могли не дойти до обработчика чтения — дочитываем и сбрасываем остаток.
                buf.drain(final: true, line)
                cont.resume(returning: proc.terminationStatus)
            }
            do { try p.run() } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: -1)
            }
        }
    }
}
