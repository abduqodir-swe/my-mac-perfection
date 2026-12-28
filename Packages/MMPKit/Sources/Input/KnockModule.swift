import Core
import SwiftUI

/// Модуль «Стуки»: датчик вибрации чувствует стук по столу или корпусу и запускает команду.
/// Тумблер модуля и есть тумблер функции — отдельного «Включено» внутри нет.
public final class KnockModule: Module {
    nonisolated deinit {}
    static let id = "knock"

    public let descriptor = ModuleDescriptor(
        id: KnockModule.id, name: String(localized: "Стуки"),
        summary: String(localized: "Команды по стуку рядом с Mac"),
        symbol: "hand.tap.fill", color: .input, permissions: [.accessibility], enabledByDefault: false)

    let knocks = Knocks()

    public init() { Self.migrate() }

    /// Раньше стуки были внутри «Ввода» со своим тумблером: переносим его в тумблер модуля.
    /// Команды и чувствительность остались под прежними ключами `module.input.knock.*` — старые копии настроек подходят.
    static func migrate(_ d: UserDefaults = .standard) {
        let old = "module.input.knock.enabled", new = "module.\(id).enabled"
        guard d.object(forKey: old) != nil else { return }
        if d.object(forKey: new) == nil {
            let input = d.object(forKey: "module.input.enabled") as? Bool ?? true
            d.set(d.bool(forKey: old) && input, forKey: new)
        }
        d.removeObject(forKey: old)
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        guard Knocks.available else { return .limited(String(localized: "На этом Mac датчика движения нет")) }
        knocks.configure(log: context.log)
        knocks.start()
        return .running
    }

    public func deactivate() { knocks.stop() }

    public func settingsView() -> AnyView { AnyView(KnockSettings(knocks: knocks)) }

    /// Самопроверка: knock <n> — как будто постучали n раз; knock level — уровень дрожи сейчас.
    public func debugKnock(_ arg: String) -> String {
        if let n = Int(arg) { knocks.debugGesture(n); return "стук ×\(n)" }
        #if DEBUG
        if arg.hasPrefix("dump ") { return "записано \(knocks.debugDump(String(arg.dropFirst(5)))) отсчётов" }
        #endif
        return "датчик \(Knocks.available ? "есть" : "нет"), запущен \(knocks.running), уровень \(String(format: "%.3f", knocks.rawLevel)) g, последний \(knocks.lastGesture.map { "×\($0.count)" } ?? "-")"
    }
}
