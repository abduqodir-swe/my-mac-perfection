import AppKit
import Core
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    /// Включить режим чистки.
    public static let startCleaning = Self("input.startCleaning")
}

/// Модуль «Ввод»: режим чистки, дальше — Hyper key, прокрутка, кнопки мыши, сниппеты.
public final class InputModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "input", name: "Ввод",
        summary: "Режим чистки клавиатуры и трекпада",
        symbol: "keyboard", color: .input, permissions: [.accessibility])

    let cleaning = CleaningMode()
    private var running = false
    private static var hotkeyRegistered = false

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        cleaning.configure(defaults: context.defaults, log: context.log)
        running = true
        if !Self.hotkeyRegistered {
            Self.hotkeyRegistered = true
            KeyboardShortcuts.onKeyUp(for: .startCleaning) { [weak self] in
                guard let self, self.running else { return }
                self.cleaning.start()
            }
        }
        Hotkeys.enable(hotkeys.map(\.name))
        return .running
    }

    public func deactivate() {
        running = false
        Hotkeys.disable(hotkeys.map(\.name))
        cleaning.stop()
    }

    public func settingsView() -> AnyView { AnyView(CleaningSettings(mode: cleaning)) }

    public var quickActions: [QuickAction] {
        [QuickAction(id: "input.cleaning", title: "Чистка", symbol: "sparkles", color: .input) { [weak self] in
            self?.cleaning.start()
        }]
    }

    public var hotkeys: [HotkeyItem] { [HotkeyItem(.startCleaning, "Режим чистки")] }

    /// Для самопроверки.
    public func startCleaning() { cleaning.start() }
}
