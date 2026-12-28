import Core
import SwiftUI

/// Тестовый модуль фазы 1: намеренно роняет приложение при запуске, если «взведён».
/// Проверяет защиту от цикла падений: после двух падений подряд модуль должен выключиться сам.
public final class CrashModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "test.crash", name: "Тест: падение при запуске",
        summary: "Роняет приложение, пока взведён",
        symbol: "exclamationmark.triangle", color: .system, enabledByDefault: false)

    static let armedKey = ModuleDefaults(moduleID: "test.crash").key("armed")

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        if context.defaults.bool("armed") {
            context.log.fault("Взведён — падаю намеренно")
            fatalError("CrashModule: намеренное падение для проверки защиты от цикла падений")
        }
        return .running
    }

    public func deactivate() {}

    public func settingsView() -> AnyView { AnyView(CrashSettings()) }
}

struct CrashSettings: View {
    @AppStorage(CrashModule.armedKey) private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Card {
                Row("Падать при запуске", subtitle: "Включи, потом перезапусти приложение дважды. На третьем запуске модуль выключится сам.") {
                    EmptyView()
                } trailing: {
                    Toggle("", isOn: $armed).toggleStyle(TintedToggleStyle(tint: ModuleColor.system.color)).labelsHidden()
                }
            }
            if armed {
                Label("Взведён: следующий запуск модуля уронит приложение", systemImage: "exclamationmark.triangle.fill")
                    .font(Typo.caption).foregroundStyle(Palette.warning)
            }
        }
    }
}
