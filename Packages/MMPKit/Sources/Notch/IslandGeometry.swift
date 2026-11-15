import AppKit

/// Где на экране живёт остров. Размер выреза берётся у системы, а не задаётся числом.
struct IslandGeometry: Equatable {
    /// Рамка экрана в глобальных координатах.
    var screenFrame: NSRect
    /// Вырез камеры (или его заменитель на экране без выреза) в глобальных координатах.
    var notch: NSRect
    var hasNotch: Bool

    /// Ширина «выреза» на экране без челки: зазор между крыльями пилюли.
    static let externalGap: CGFloat = 36

    init(screen s: NSScreen) {
        let f = s.frame
        let top = s.safeAreaInsets.top
        screenFrame = f
        if top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let w = f.width - l.width - r.width
            notch = NSRect(x: f.minX + l.width, y: f.maxY - top, width: w, height: top)
            hasNotch = true
        } else {
            // Высота менюбара этого экрана; если менюбар скрыт, visibleFrame его не вычитает.
            let mb = f.maxY - s.visibleFrame.maxY
            let h = mb > 0 ? mb : NSStatusBar.system.thickness
            notch = NSRect(x: f.midX - Self.externalGap / 2, y: f.maxY - h, width: Self.externalGap, height: h)
            hasNotch = false
        }
    }

    var notchSize: CGSize { notch.size }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
