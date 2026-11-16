import AppKit

/// Где на экране живёт остров. Размер выреза берётся у системы, а не задаётся числом.
struct IslandGeometry: Equatable {
    /// Рамка экрана в глобальных координатах.
    var screenFrame: NSRect
    /// Вырез камеры (или его заменитель на экране без выреза) в глобальных координатах.
    var notch: NSRect
    var hasNotch: Bool

    /// Вырез настоящий (челка MacBook), а не нарисованный на внешнем мониторе.
    var isVirtual: Bool

    /// На экране без челки остров рисует свой вырез и работает как настоящий: наведение, клик, вкладки.
    init(screen s: NSScreen) {
        screenFrame = s.frame
        let n = s.islandNotch
        notch = n.rect
        hasNotch = true
        isVirtual = !n.real
    }

    var notchSize: CGSize { notch.size }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
