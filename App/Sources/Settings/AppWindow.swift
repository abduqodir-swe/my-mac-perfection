import AppKit
import Core
import SwiftUI

/// Обычное окно macOS с SwiftUI-содержимым в выбранном оформлении (тёмное, светлое, системное, стекло).
/// Приложение-агент без иконки в Dock: при показе окна активируемся, чтобы окно получило фокус.
final class AppWindow {
    nonisolated deinit {}
    private var window: NSWindow?
    private let title: String
    private let size: NSSize
    private let make: () -> AnyView
    private var themeBinder: ThemeWindowBinder?
    private var closeObserver: (any NSObjectProtocol)?

    init(title: String, size: NSSize, content: @escaping () -> AnyView) {
        self.title = title; self.size = size; self.make = content
    }

    var isVisible: Bool { window?.isVisible ?? false }

    #if DEBUG
    /// Отладка: высокое окно, чтобы снять страницу целиком.
    func debugResize(height: CGFloat) {
        guard let w = window else { return }
        var f = w.frame; f.origin.y += f.height - height; f.size.height = height
        w.setFrame(f, display: true)
    }
    #endif

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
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
                case .basic, .system: .windowBackgroundColor
                default: NSColor(Palette.window)
                }
                // Системный вид — обычное окно macOS с панелью инструментов и заголовком страницы.
                let native = theme == .system
                if native, w.toolbar == nil {
                    let bar = NSToolbar(identifier: "settings")
                    bar.displayMode = .iconOnly
                    w.toolbar = bar
                } else if !native {
                    w.toolbar = nil
                }
                w.toolbarStyle = native ? .unified : .automatic
                w.titleVisibility = native ? .visible : .hidden
                w.titlebarAppearsTransparent = !native
            }
            w.setContentSize(size)
            w.center()
            window = w
            // Закрытое окно разбираем целиком: иначе спрятанный SwiftUI продолжает жить
            // (например, превью заставки рисовало 60 кадров в секунду в невидимом окне).
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.teardown() }
            }
        }
        // Агента система может не активировать (например, при запуске) — выводим окно вперёд в любом случае.
        NSApp.activate()
        window?.orderFrontRegardless()
        window?.makeKey()
    }

    func close() { window?.close() }

    private func teardown() {
        if let o = closeObserver { NotificationCenter.default.removeObserver(o) }
        closeObserver = nil
        themeBinder = nil
        let closing = window
        window?.contentViewController = nil
        window = nil
        // Иконку в Dock включает редактор снимков или окно «Приложения»; если после настроек
        // обычных окон не осталось — снова прячемся в строку меню.
        DispatchQueue.main.async {
            let open = NSApp.windows.contains { w in
                w !== closing && w.styleMask.contains(.titled) && !(w is NSPanel) && (w.isVisible || w.isMiniaturized)
            }
            if !open, NSApp.activationPolicy() == .regular { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
