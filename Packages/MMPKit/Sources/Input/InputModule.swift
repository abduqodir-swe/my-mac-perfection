import AppKit
import Core
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    /// Включить режим чистки.
    public static let startCleaning = Self("input.startCleaning")
}

/// Модуль «Ввод»: режим чистки, дальше — Hyper key, прокрутка, кнопки мыши, сниппеты.
/// Стуки живут в своём модуле — `KnockModule`.
public final class InputModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "input", name: String(localized: "Ввод"),
        summary: String(localized: "Режим чистки"),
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

    public func settingsView() -> AnyView {
        AnyView(CleaningSettings(mode: cleaning))
    }

    public var quickActions: [QuickAction] {
        [QuickAction(id: "input.cleaning", title: String(localized: "Чистка"), symbol: "sparkles", color: .input,
                     hotkey: .startCleaning) { [weak self] in
            self?.cleaning.start()
        }]
    }

    public var hotkeys: [HotkeyItem] { [HotkeyItem(.startCleaning, String(localized: "Режим чистки"))] }

    /// Для самопроверки.
    public func startCleaning() { cleaning.start() }
}
