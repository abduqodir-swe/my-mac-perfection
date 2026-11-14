import AppKit
import SwiftUI

/// Обычное окно macOS в тёмном оформлении с SwiftUI-содержимым.
/// Приложение-агент без иконки в Dock: при показе окна активируемся, чтобы окно получило фокус.
final class AppWindow {
    private var window: NSWindow?
    private let title: String
    private let size: NSSize
    private let make: () -> AnyView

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
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)
            w.contentViewController = NSHostingController(rootView: make().environment(\.colorScheme, .dark))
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
