import AppKit
import ScreenCaptureKit

/// Снимки через ScreenCaptureKit. Окна самого приложения в снимок не попадают (фильтр исключает его).
enum Grabber {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    private static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    private static func filter(for screen: NSScreen, in content: SCShareableContent) throws -> (SCContentFilter, SCDisplay) {
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
            throw Failure(message: "Экран не найден")
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        return (SCContentFilter(display: display, excludingApplications: own, exceptingWindows: []), display)
    }

    /// Весь экран.
    static func display(_ screen: NSScreen) async throws -> CGImage {
        let c = try await content()
        let (f, d) = try filter(for: screen, in: c)
        let cfg = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        cfg.width = Int(CGFloat(d.width) * scale)
        cfg.height = Int(CGFloat(d.height) * scale)
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
    }

    /// Область экрана: `rect` — в координатах Cocoa (глобальные, начало снизу слева).
    static func region(_ rect: NSRect, on screen: NSScreen) async throws -> CGImage {
        let c = try await content()
        let (f, _) = try filter(for: screen, in: c)
        let cfg = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        let local = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        cfg.sourceRect = local
        cfg.width = max(Int(rect.width * scale), 1)
        cfg.height = max(Int(rect.height * scale), 1)
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
    }

    /// Одно окно (с тенью, как у системного снимка окна).
    static func window(_ id: CGWindowID, scale: CGFloat) async throws -> CGImage {
        let c = try await content()
        guard let w = c.windows.first(where: { $0.windowID == id }) else { throw Failure(message: "Окно не найдено") }
        let cfg = SCStreamConfiguration()
        cfg.width = Int(w.frame.width * scale)
        cfg.height = Int(w.frame.height * scale)
        cfg.showsCursor = false
        cfg.captureResolution = .best
        cfg.ignoreShadowsSingleWindow = false
        cfg.shouldBeOpaque = false
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// Экран под курсором.
    static var underMouse: NSScreen? {
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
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

    var nsImage: NSImage { NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)) }

    func png() -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        return rep.representation(using: .png, properties: [:])
    }

    /// В буфер обмена: PNG (TIFF система добавит сама для старых приложений).
    func copy() {
        guard let data = png() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
    }
}
