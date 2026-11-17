import AppKit

/// Где на экране живёт остров. Размер выреза берётся у системы, а не задаётся числом.
struct IslandGeometry: Equatable {
    /// Рамка экрана в глобальных координатах.
    var screenFrame: NSRect
    /// Вырез камеры (или его заменитель на экране без выреза) в глобальных координатах.
    /// У парящего и всплывающего острова — место пилюли в покое.
    var notch: NSRect
    var hasNotch: Bool

    /// Вырез настоящий (челка MacBook), а не нарисованный на внешнем мониторе.
    var isVirtual: Bool
    /// Вид острова на этом экране (на экране с челкой — всегда вырез).
    var style: IslandStyle
    /// Зазор между верхним краем экрана и островом (у выреза — 0).
    var topGap: CGFloat
    /// Остров прижат к правому краю (под значками менюбара).
    var trailing: Bool

    /// На экране без челки остров рисует свой вырез, парит под краем или всплывает — по настройке.
    init(screen s: NSScreen) {
        screenFrame = s.frame
        let n = s.islandNotch
        notch = n.rect
        hasNotch = true
        isVirtual = !n.real
        trailing = false
        topGap = 0
        if n.real {
            style = .notch
            return
        }
        style = CGDisplayIsBuiltin(s.displayID) != 0 ? IslandPrefs.styleBuiltIn : IslandPrefs.styleExternal
        guard style != .notch else { return }
        let menubar = n.rect.height
        // Всплывающему камера не мешает: в покое он — маленькая капсула.
        if style == .popup { notch = NSRect(x: n.rect.midX - 22, y: n.rect.minY, width: 44, height: n.rect.height) }
        if IslandPrefs.placement == .right {
            // Под значками менюбара, у правого края.
            trailing = true
            topGap = menubar + 6
            notch.origin.x = s.frame.maxX - notch.width - Self.sideMargin
        } else {
            // Парящий — на месте челки, чуть ниже края; всплывающий — под менюбаром, как тост.
            topGap = style == .popup ? menubar + 6 : 6
        }
        notch.origin.y = s.frame.maxY - topGap - notch.height
    }

    /// Отступ острова от правого края экрана.
    static let sideMargin: CGFloat = 12

    var notchSize: CGSize { notch.size }
    /// Остров не растёт из края, а висит отдельно.
    var detached: Bool { style != .notch }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
