import AppKit
import Core

/// Иконка в менюбаре. Клик открывает главное меню — плавающую панель, которая выпадает из иконки.
final class StatusItemController {
    nonisolated deinit {}
    private let item: NSStatusItem
    private let menu: FloatingPanelController
    private let registry: ModuleRegistry

    init(registry: ModuleRegistry, launchGuard: LaunchGuard) {
        self.registry = registry
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menu = FloatingPanelController(themed: true) {
            MainMenuView(registry: registry, launchGuard: launchGuard)
        }
        if let button = item.button {
            if launchGuard.safeMode {
                button.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "My Mac Perfection")
            } else if let mark = NSImage(named: "MenuBarMark") {
                // Знак приложения: шаблон, цвет даёт строка меню.
                mark.isTemplate = true
                let h: CGFloat = 16
                mark.size = NSSize(width: h * mark.size.width / max(mark.size.height, 1), height: h)
                mark.accessibilityDescription = "My Mac Perfection"
                button.image = mark
            }
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        menu.onClose = { [weak self] in self?.item.button?.highlight(false) }
    }

    @objc private func clicked() { toggleMenu() }

    func toggleMenu() {
        guard let button = item.button, let window = button.window else { return }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        if menu.isVisible {
            menu.close()
        } else {
            button.highlight(true)
            menu.show(topCenter: NSPoint(x: frame.midX, y: frame.minY - 6))
        }
    }

    func closeMenu() { menu.close() }
}
