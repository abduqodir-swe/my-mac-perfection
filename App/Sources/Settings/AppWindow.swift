import AppKit
import Core
import SwiftUI

/// Обычное окно macOS с SwiftUI-содержимым в выбранном оформлении (тёмное, светлое, системное, стекло).
/// Приложение-агент без иконки в Dock: при показе окна активируемся, чтобы окно получило фокус.
final class AppWindow {
    private var window: NSWindow?
    private let title: String
    private let size: NSSize
    private let make: () -> AnyView
    private var themeBinder: ThemeWindowBinder?

    init(title: String, size: NSSize, content: @escaping () -> AnyView) {
        self.title = title; self.size = size; self.make = content
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = title
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: ThemedRoot { make() })
            themeBinder = ThemeWindowBinder(w) { w, theme in
                // Стекло: окно прозрачное, размытые обои рисует корень окна.
                w.isOpaque = theme != .glass
                w.backgroundColor = switch theme {
                case .glass: .clear
                case .basic: .windowBackgroundColor
                default: NSColor(Palette.window)
                }
            }
            w.setContentSize(size)
            w.center()
            window = w
        }
        // Агента система может не активировать (например, при запуске) — выводим окно вперёд в любом случае.
        NSApp.activate()
        window?.orderFrontRegardless()
        window?.makeKey()
    }

    func close() { window?.close() }
}
