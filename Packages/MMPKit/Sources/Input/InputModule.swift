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
        id: "input", name: String(localized: "Ввод"),
        summary: String(localized: "Стуки по корпусу, режим чистки"),
        symbol: "keyboard", color: .input, permissions: [.accessibility])

    let cleaning = CleaningMode()
    let knocks = Knocks()
    private var running = false
    private static var hotkeyRegistered = false

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        cleaning.configure(defaults: context.defaults, log: context.log)
        knocks.configure(log: context.log)
        if knocks.isEnabled { knocks.start() }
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
        knocks.stop()
    }

    public func settingsView() -> AnyView {
        AnyView(Group {
            KnockSettings(knocks: knocks)
            CleaningSettings(mode: cleaning)
        })
    }

    /// Самопроверка: knock <n> — как будто постучали n раз; knock level — уровень дрожи сейчас.
    public func debugKnock(_ arg: String) -> String {
        if let n = Int(arg) { knocks.debugGesture(n); return "стук ×\(n)" }
        #if DEBUG
        if arg.hasPrefix("dump ") { return "записано \(knocks.debugDump(String(arg.dropFirst(5)))) отсчётов" }
        #endif
        return "датчик \(Knocks.available ? "есть" : "нет"), запущен \(knocks.running), уровень \(String(format: "%.3f", knocks.rawLevel)) g, последний \(knocks.lastGesture.map { "×\($0.count)" } ?? "-")"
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
