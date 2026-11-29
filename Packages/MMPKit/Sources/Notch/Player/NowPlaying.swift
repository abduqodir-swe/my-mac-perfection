import AppKit
import Core
import os

/// Что сейчас играет — снимок для интерфейса.
struct NowPlayingInfo: Equatable {
    var title: String
    var artist: String
    var album: String
    var bundleID: String
    var playing: Bool
    /// Длительность и позиция в секундах; позиция верна на момент `timestamp`.
    var duration: Double?
    var elapsed: Double?
    var timestamp: Date?
    var rate: Double
    var artwork: NSImage?
    var artworkID: Int
    /// Цвета левого и правого края обложки, осветлённые: градиент эквалайзера и полосы.
    var palette: [NSColor]
    /// Повтор: 1 — выкл, 2 — трек, 3 — список; nil — источник не поддерживает (браузеры).
    var repeatMode: Int?
    /// Перемешивание: 1 — выкл, 2 — альбомы, 3 — треки; nil — не поддерживает.
    var shuffleMode: Int?

    /// Позиция сейчас: от последней отметки плюс прошедшее время, если играет.
    func position(at now: Date = Date()) -> Double? {
        guard let elapsed else { return nil }
        guard playing, let timestamp else { return elapsed }
        let p = elapsed + now.timeIntervalSince(timestamp) * (rate > 0 ? rate : 1)
        return duration.map { min(p, $0) } ?? p
    }

    static func == (a: NowPlayingInfo, b: NowPlayingInfo) -> Bool {
        a.title == b.title && a.artist == b.artist && a.album == b.album && a.bundleID == b.bundleID
            && a.playing == b.playing && a.duration == b.duration && a.elapsed == b.elapsed
            && a.timestamp == b.timestamp && a.artworkID == b.artworkID
            && a.repeatMode == b.repeatMode && a.shuffleMode == b.shuffleMode
    }
}

/// «Сейчас играет» через mediaremote-adapter: системный perl грузит адаптер и пишет JSON-строки
/// (фаза 0, 4б). При старте проверяем, что источник жив (`test`), иначе плеер прячется.
@Observable final class NowPlaying {
    enum State: Equatable { case off, checking, running, unavailable(String) }

    private(set) var state: State = .off
    private(set) var info: NowPlayingInfo?
    var unavailableReason: String? {
        if case .unavailable(let r) = state { r } else { nil }
    }
    /// Вызывается при смене трека или паузы (для острова).
    @ObservationIgnored var onChange: ((NowPlayingInfo?, NowPlayingInfo?) -> Void)?
    /// Любое обновление данных (для перерисовки острова).
    @ObservationIgnored var onUpdate: (() -> Void)?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var payload: [String: Any] = [:]
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var restarts = 0
    @ObservationIgnored private var wantsRunning = false
    private let log: Logger

    init(log: Logger) { self.log = log }

    nonisolated private static var adapterDir: URL? {
        Bundle.main.url(forResource: "MediaRemoteAdapter", withExtension: nil)
    }

    nonisolated private static func arguments(_ dir: URL, _ command: [String]) -> [String] {
        [dir.appendingPathComponent("mediaremote-adapter.pl").path,
         dir.appendingPathComponent("MediaRemoteAdapter.framework").path,
         dir.appendingPathComponent("MediaRemoteAdapterTestClient").path] + command
    }

    func start() {
        guard process == nil, state != .checking else { return }
        guard let dir = Self.adapterDir else {
            state = .unavailable(String(localized: "Адаптер не найден в приложении"))
            return
        }
        wantsRunning = true
        restarts = 0
        state = .checking
        Task.detached(priority: .utility) { [weak self] in
            // Первый `test` иногда не успевает получить данные (код 4) — повторяем.
            var code: Int32 = -1
            for attempt in 0..<4 {
                code = Self.run(dir, ["test"])
                if code == 0 { break }
                try? await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
            }
            let result = code
            await MainActor.run {
                guard let self, self.wantsRunning else { return }
                if result == 0 {
                    self.launchStream(dir)
                } else {
                    self.log.error("Сейчас играет: проверка адаптера не прошла, код \(result)")
                    self.state = .unavailable(String(localized: "Источник «Сейчас играет» не отвечает (код \(result))"))
                }
            }
        }
    }

    func stop() {
        wantsRunning = false
        process?.terminate()
        process = nil
        payload = [:]
        update(nil)
        state = .off
    }

    nonisolated private static func run(_ dir: URL, _ command: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = arguments(dir, command)
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func launchStream(_ dir: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = Self.arguments(dir, ["stream", "--micros", "--debounce=120"])
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.consume(chunk) } }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.streamEnded(code, dir: dir) } }
        }
        do {
            try p.run()
            process = p
            state = .running
            log.info("Сейчас играет: поток запущен")
        } catch {
            state = .unavailable(String(localized: "Не удалось запустить perl: \(error.localizedDescription)"))
        }
    }

    private func streamEnded(_ code: Int32, dir: URL) {
        process = nil
        guard wantsRunning else { return }
        restarts += 1
        log.error("Сейчас играет: поток завершился с кодом \(code), перезапуск \(self.restarts)")
        guard restarts <= 5 else {
            state = .unavailable(String(localized: "Поток «Сейчас играет» падает (код \(code))"))
            update(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(restarts)) { [weak self] in
            guard let self, self.wantsRunning, self.process == nil else { return }
            self.launchStream(dir)
        }
    }

    private func consume(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let p = obj["payload"] as? [String: Any] else { continue }
            if (obj["diff"] as? Bool) == true {
                for (k, v) in p {
                    if v is NSNull { payload[k] = nil } else { payload[k] = v }
                }
            } else {
                payload = p
            }
            update(Self.parse(payload, previous: info))
        }
    }

    private func update(_ new: NowPlayingInfo?) {
        guard new != info else { return }
        let old = info
        info = new
        onChange?(old, new)
        onUpdate?()
    }

    private static func parse(_ d: [String: Any], previous: NowPlayingInfo?) -> NowPlayingInfo? {
        guard let title = d["title"] as? String, !title.isEmpty,
              let bundle = d["bundleIdentifier"] as? String else { return nil }
        func seconds(_ key: String) -> Double? { (d[key] as? NSNumber).map { $0.doubleValue / 1_000_000 } }
        var artwork = previous?.artwork
        var artworkID = previous?.artworkID ?? 0
        var palette = previous?.palette ?? []
        if let b64 = d["artworkData"] as? String {
            let id = b64.hashValue
            if id != artworkID {
                artworkID = id
                artwork = Data(base64Encoded: b64).flatMap(NSImage.init(data:))
                palette = artwork.map(ArtworkPalette.edges) ?? []
            }
        } else {
            artwork = nil
            artworkID = 0
            palette = []
        }
        return NowPlayingInfo(
            title: title,
            artist: d["artist"] as? String ?? "",
            album: d["album"] as? String ?? "",
            bundleID: d["parentApplicationBundleIdentifier"] as? String ?? bundle,
            playing: d["playing"] as? Bool ?? false,
            duration: seconds("durationMicros"),
            elapsed: seconds("elapsedTimeMicros"),
            timestamp: (d["timestampEpochMicros"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1_000_000) },
            rate: (d["playbackRate"] as? NSNumber)?.doubleValue ?? 1,
            artwork: artwork,
            artworkID: artworkID,
            palette: palette,
            repeatMode: (d["repeatMode"] as? NSNumber)?.intValue,
            shuffleMode: (d["shuffleMode"] as? NSNumber)?.intValue)
    }

    // MARK: Управление

    enum Command: Int { case play = 0, pause = 1, toggle = 2, next = 4, previous = 5 }

    func send(_ c: Command) {
        guard let dir = Self.adapterDir else { return }
        Task.detached(priority: .userInitiated) { _ = Self.run(dir, ["send", String(c.rawValue)]) }
    }

    /// Перемешивание вкл/выкл (сразу показываем, источник подтвердит потоком).
    func toggleShuffle() {
        guard let dir = Self.adapterDir, var i = info, let mode = i.shuffleMode else { return }
        let next = mode == 1 ? 3 : 1
        i.shuffleMode = next
        info = i
        Task.detached(priority: .userInitiated) { _ = Self.run(dir, ["shuffle", String(next)]) }
    }

    /// Повтор по кругу: выкл → весь список → один трек → выкл.
    func cycleRepeat() {
        guard let dir = Self.adapterDir, var i = info, let mode = i.repeatMode else { return }
        let next = switch mode { case 1: 3; case 3: 2; default: 1 }
        i.repeatMode = next
        info = i
        Task.detached(priority: .userInitiated) { _ = Self.run(dir, ["repeat", String(next)]) }
    }

    func seek(to seconds: Double) {
        guard let dir = Self.adapterDir else { return }
        let micros = String(Int(max(0, seconds) * 1_000_000))
        Task.detached(priority: .userInitiated) { _ = Self.run(dir, ["seek", micros]) }
    }
}

/// Цвета обложки: средний цвет левой и правой половины, не темнее 0.5 по яркости,
/// почти чёрный и почти серый становятся мягким серым — чтобы на чёрном острове было видно.
enum ArtworkPalette {
    static func edges(_ image: NSImage) -> [NSColor] {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 2, height: 1))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        return (0..<2).map { i in
            let c = NSColor(srgbRed: CGFloat(data[i * 4]) / 255, green: CGFloat(data[i * 4 + 1]) / 255,
                            blue: CGFloat(data[i * 4 + 2]) / 255, alpha: 1)
            return lift(c)
        }
    }

    private static func lift(_ c: NSColor) -> NSColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 { return NSColor(white: max(b, 0.7), alpha: 1) }
        return NSColor(hue: h, saturation: min(max(s, 0.45), 0.85), brightness: max(b, 0.75), alpha: 1)
    }
}
