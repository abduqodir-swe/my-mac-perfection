import AppKit
import Core

/// Иконка в менюбаре. Клик открывает главное меню — плавающую панель, которая выпадает из иконки.
final class StatusItemController {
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
            let symbol = launchGuard.safeMode ? "exclamationmark.triangle" : "rectangle.topthird.inset.filled"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "My Mac Perfection")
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
