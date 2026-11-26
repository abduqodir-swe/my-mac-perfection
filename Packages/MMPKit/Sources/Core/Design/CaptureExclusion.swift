import AppKit

/// Окна, которые не должны попадать в наши снимки экрана: рамка выделения, линейка, превью снимка,
/// панель длинного снимка, тосты. Всё остальное приложение (остров, меню, настройки) снимается как обычно.
public enum CaptureExclusion {
    private static let windows = NSHashTable<NSWindow>.weakObjects()

    public static func add(_ window: NSWindow) { windows.add(window) }

    /// Номера окон на сейчас (у окна с defer номер появляется только после первого показа).
    public static var windowNumbers: Set<CGWindowID> {
        Set(windows.allObjects.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil })
    }
}
