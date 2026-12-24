import AppKit
import Core
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Снимки через ScreenCaptureKit. Из своего приложения не снимаются только служебные окна снимка
/// (`CaptureExclusion`: рамка выделения, линейка, превью, тосты); остров, меню и настройки — снимаются.
enum Grabber {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    private static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    private static func filter(for id: CGDirectDisplayID, in content: SCShareableContent) throws -> (SCContentFilter, SCDisplay) {
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw Failure(message: String(localized: "Экран не найден"))
        }
        return (SCContentFilter(display: display, excludingWindows: excludedWindows(in: content)), display)
    }

    static func excludedWindows(in content: SCShareableContent) -> [SCWindow] {
        let ids = CaptureExclusion.windowNumbers
        return content.windows.filter { ids.contains($0.windowID) }
    }

    /// Настройка снимка всего экрана.
    private static func fullConfig(_ d: SCDisplay, scale: CGFloat) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        cfg.width = Int((CGFloat(d.width) * scale).rounded())
        cfg.height = Int((CGFloat(d.height) * scale).rounded())
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return cfg
    }

    /// Весь экран.
    static func display(_ screen: NSScreen) async throws -> CGImage {
        let c = try await content()
        let (f, d) = try filter(for: screen.displayID, in: c)
        return try await SCScreenshotManager.captureImage(contentFilter: f, configuration: fullConfig(d, scale: screen.backingScaleFactor))
    }

    /// Все экраны разом: список содержимого — один раз, снимки — параллельно. Экран, что не снялся, пропускается.
    static func displays(_ screens: [NSScreen]) async -> [CGDirectDisplayID: CGImage] {
        guard let c = try? await content() else { return [:] }
        var jobs: [(id: CGDirectDisplayID, job: CaptureJob)] = []
        for s in screens {
            guard let fd = try? filter(for: s.displayID, in: c) else { continue }
            jobs.append((s.displayID, CaptureJob(filter: fd.0, config: fullConfig(fd.1, scale: s.backingScaleFactor))))
        }
        return await withTaskGroup(of: (CGDirectDisplayID, UncheckedImage?).self) { group in
            for (id, job) in jobs {
                group.addTask {
                    let img = try? await SCScreenshotManager.captureImage(contentFilter: job.filter, configuration: job.config)
                    return (id, img.map(UncheckedImage.init))
                }
            }
            var out: [CGDirectDisplayID: CGImage] = [:]
            for await (id, img) in group {
                if let img { out[id] = img.image }
            }
            return out
        }
    }

    /// Область экрана: `rect` — в координатах Cocoa (глобальные, начало снизу слева).
    /// Края — по пикселям дисплея, иначе ScreenCaptureKit пересчитывает картинку и текст мылится.
    static func region(_ rect: NSRect, on screen: NSScreen) async throws -> CGImage {
        let g = sourceGeometry(for: rect, on: screen)
        guard g.sourceRect.width > 0, g.sourceRect.height > 0 else { throw Failure(message: String(localized: "Область вне экрана")) }
        let c = try await content()
        let (f, _) = try filter(for: screen.displayID, in: c)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = g.sourceRect
        cfg.width = g.width
        cfg.height = g.height
        cfg.preservesAspectRatio = false
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
    }

    /// Прямоугольник (Cocoa, глобальные) — в пределах экрана и по пикселям дисплея. Вне экрана — `.zero`.
    static func snap(_ rect: NSRect, to screen: NSScreen) -> NSRect {
        let f = screen.frame, s = screen.backingScaleFactor
        let r = rect.intersection(f)
        guard !r.isNull, r.width > 0, r.height > 0 else { return .zero }
        // Сетка пикселей идёт от угла экрана.
        func px(_ v: CGFloat, _ o: CGFloat) -> CGFloat { ((v - o) * s).rounded() / s + o }
        let x0 = px(r.minX, f.minX), x1 = px(r.maxX, f.minX)
        let y0 = px(r.minY, f.minY), y1 = px(r.maxY, f.minY)
        return NSRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Для `SCStreamConfiguration`: область в точках экрана (начало сверху слева) и размер в пикселях один к одному.
    /// Вместе с `preservesAspectRatio = false` картинка не пересчитывается.
    static func sourceGeometry(for rect: NSRect, on screen: NSScreen) -> (sourceRect: CGRect, width: Int, height: Int) {
        let r = snap(rect, to: screen), f = screen.frame, s = screen.backingScaleFactor
        guard r.width > 0, r.height > 0 else { return (.zero, 1, 1) }
        let src = CGRect(x: r.minX - f.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
        return (src, max(Int((r.width * s).rounded()), 1), max(Int((r.height * s).rounded()), 1))
    }

    /// Одно окно — в его собственном масштабе пикселей и без тени (углы прозрачные).
    /// Тень система рисует за рамкой окна, а её размер не узнать: с тенью окно ужималось в свою рамку.
    static func window(_ id: CGWindowID) async throws -> (image: CGImage, scale: CGFloat) {
        let c = try await content()
        guard let w = c.windows.first(where: { $0.windowID == id }) else { throw Failure(message: String(localized: "Окно не найдено")) }
        let f = SCContentFilter(desktopIndependentWindow: w)
        let px = f.pointPixelScale > 0 ? CGFloat(f.pointPixelScale) : 2
        let size = f.contentRect.isEmpty ? w.frame.size : f.contentRect.size
        let cfg = SCStreamConfiguration()
        cfg.width = max(Int((size.width * px).rounded()), 1)
        cfg.height = max(Int((size.height * px).rounded()), 1)
        cfg.showsCursor = false
        cfg.captureResolution = .best
        cfg.ignoreShadowsSingleWindow = true
        cfg.shouldBeOpaque = false
        let img = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
        return (img, px)
    }
}

/// Фильтр и настройка снимка — в параллельную задачу (сами типы ScreenCaptureKit не Sendable, но после создания не меняются).
private nonisolated struct CaptureJob: @unchecked Sendable {
    let filter: SCContentFilter
    let config: SCStreamConfiguration
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

/// PNG через ImageIO, вне главного потока. Плотность 72 × масштаб — в просмотрщиках снимок в натуральную величину.
nonisolated enum PNGEncoder {
    static func encode(_ image: CGImage, scale: CGFloat) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let dpi = 72 * scale
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

/// PNG и временный файл снимка: кодируются один раз и вне главного потока, общие для всех копий `Shot`.
final class ShotCache {
    private let image: UncheckedImage
    private let scale: CGFloat
    private let date: Date
    private var png: Task<Data?, Never>?
    private var file: Task<URL?, Never>?
    /// Папка временного файла: удаляется, когда снимок больше никому не нужен.
    private var dir: URL?
    /// Временный файл записан: PNG в памяти не держим, при надобности перечитываем из него.
    private var written: URL?
    /// Номер просьбы, по которой этот снимок последний раз копировали в буфер.
    var copyTicket = 0

    /// Общая папка временных файлов снимков в `$TMPDIR`.
    nonisolated static var tempRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Снимки", isDirectory: true)
    }

    init(image: CGImage, scale: CGFloat, date: Date) {
        self.image = UncheckedImage(image)
        self.scale = scale
        self.date = date
    }

    /// Снимок закрыт — временный PNG стираем, но не сразу: перетаскивание могло только начаться,
    /// и принимающее приложение ещё копирует файл.
    deinit {
        guard let dir else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Остатки прошлых запусков (несохранённые снимки могут быть с паролями) — стереть.
    nonisolated static func clearTemp() {
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    /// Кодирование PNG (первый вызов запускает его).
    func pngTask() -> Task<Data?, Never> {
        if let png { return png }
        let box = image, s = scale, saved = written
        let t = Task.detached(priority: .userInitiated) { () -> Data? in
            // Читаем в память, без отображения: файл могут обрезать после перетаскивания — mmap тогда падает.
            if let saved, let d = try? Data(contentsOf: saved), d.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return d }
            return PNGEncoder.encode(box.image, scale: s)
        }
        png = t
        return t
    }

    /// Временный файл для перетаскивания. Своя папка на снимок: имена из одной секунды не сталкиваются.
    func fileTask() -> Task<URL?, Never> {
        if let file { return file }
        let data = pngTask()
        let dir = Self.tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.dir = dir
        let url = dir.appendingPathComponent(CaptureFiles.name(date))
        let write = Task.detached(priority: .userInitiated) { () -> URL? in
            guard let d = await data.value else { return nil }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try d.write(to: url)
                return url
            } catch {
                return nil
            }
        }
        let t = Task { @MainActor [weak self] () -> URL? in
            let done = await write.value
            // PNG уже в файле — копию в памяти отпускаем.
            if let done, let self {
                self.written = done
                self.png = nil
            }
            return done
        }
        file = t
        return t
    }
}

/// Готовый снимок и откуда он взят (для полёта миниатюры).
struct Shot {
    let image: CGImage
    /// Где была область на экране (Cocoa, глобальные).
    let rect: NSRect
    let screen: NSScreen
    /// Пиксели на точку — чтобы закреплённый снимок был в натуральную величину.
    let scale: CGFloat
    /// Когда снят — для имени файла.
    let date: Date
    let cache: ShotCache

    init(image: CGImage, rect: NSRect, screen: NSScreen, scale: CGFloat, date: Date = Date()) {
        self.image = image
        self.rect = rect
        self.screen = screen
        self.scale = scale
        self.date = date
        cache = ShotCache(image: image, scale: scale, date: date)
    }

    var nsImage: NSImage { NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)) }

    /// PNG: кодируется один раз, вне главного потока.
    func pngData() async -> Data? { await cache.pngTask().value }

    /// Временный PNG-файл (для перетаскивания): пишется один раз, вне главного потока.
    func temporaryURL() async -> URL? { await cache.fileTask().value }

    /// Номер последней просьбы скопировать снимок: из нескольких подряд в буфер попадает последняя.
    private static var copyRequest = 0
    /// Счётчик буфера после нашей же очистки (✕): для ждущей копии это не «буфер заняли другим».
    private static var clearedCount = -1

    /// В буфер обмена: PNG (TIFF система добавит сама для старых приложений). Не ждёт кодирования:
    /// данные кладутся, когда готовы, и только если за это время буфер никто не менял.
    /// Два снимка подряд: прошлый не пишет (иначе его запись сменила бы буфер, и новый бы не попал).
    func copy(to pb: NSPasteboard = .general) {
        let count = pb.changeCount
        Self.copyRequest += 1
        let ticket = Self.copyRequest
        cache.copyTicket = ticket
        let task = cache.pngTask()
        Task { @MainActor in
            guard let data = await task.value, ticket == Self.copyRequest,
                  pb.changeCount == count || pb.changeCount == Self.clearedCount else { return }
            pb.clearContents()
            pb.setData(data, forType: .png)
        }
    }

    /// ✕ на карточке: снимок больше не нужен — убрать из буфера обмена (если там всё ещё он) и из истории.
    func forget(from pb: NSPasteboard = .general) {
        // Ещё не дошедшая до буфера копия этого снимка отменяется; копию другого, более нового, не трогаем.
        if Self.copyRequest == cache.copyTicket { Self.copyRequest += 1 }
        let task = cache.pngTask()
        Task { @MainActor in
            guard let data = await task.value else { return }
            if pb.data(forType: .png) == data { Self.clearedCount = pb.clearContents() }
            NotificationCenter.default.post(name: .mmpForgetImage, object: data)
        }
    }
}
