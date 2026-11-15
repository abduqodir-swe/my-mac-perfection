import AppKit
import Core
import SwiftUI

/// «Остров»: живой остров в челке и пилюля на внешнем мониторе.
/// Сейчас: крылья и строка под вырезом для подтверждений других модулей.
/// Дальше (фаза 3a): HUD, плеер, полка.
public final class NotchModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "notch", name: "Остров",
        summary: "Остров в челке: подтверждения, HUD, плеер, полка",
        symbol: "rectangle.topthird.inset.filled", color: .notch)

    static let toastsKey = "module.notch.toasts"

    private(set) var controller: IslandController?

    public init() {}

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        UserDefaults.standard.register(defaults: [Self.toastsKey: true])
        let c = IslandController(log: context.log)
        c.routesToasts = UserDefaults.standard.bool(forKey: Self.toastsKey)
        c.start()
        controller = c
        return .running
    }

    public func deactivate() {
        controller?.stop()
        controller = nil
    }

    public func settingsView() -> AnyView { AnyView(NotchSettings(module: self)) }

    func setRoutesToasts(_ on: Bool) { controller?.routesToasts = on }

    /// Показ всех состояний подряд на экране с челкой — для настроек и самопроверки.
    public func demo() {
        guard let c = controller else { return }
        let screen = NSScreen.screens.first { IslandGeometry(screen: $0).hasNotch }
        let tint = ModuleColor.notch.color
        let steps: [(TimeInterval, IslandContent, TimeInterval)] = [
            (0.0, .wings(Wings(symbol: "speaker.wave.2.fill", tint: tint, leading: nil, trailing: .meter(0.45))), 1.0),
            (0.5, .wings(Wings(symbol: "speaker.wave.3.fill", tint: tint, leading: nil, trailing: .meter(0.75))), 1.2),
            (1.6, .wings(Wings(symbol: "bolt.fill", tint: Palette.success, leading: "Заряд", trailing: .text("82%"))), 1.4),
            (3.2, .wings(Wings(symbol: "scissors", tint: ModuleColor.finder.color, leading: "Вырезано",
                               trailing: .text("3 объекта"))), 1.4),
            (4.8, .banner(Banner(symbol: "photo", tint: ModuleColor.finder.color,
                                 text: "Картинка сохранена в «Загрузки»")), 1.8),
        ]
        for (at, content, hold) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { c.show(content, on: screen, for: hold) }
        }
    }

    /// Самопроверка: показать одно состояние.
    public func debugShow(_ arg: String) {
        guard let c = controller else { return }
        let screen = NSScreen.screens.first { IslandGeometry(screen: $0).hasNotch }
        let tint = ModuleColor.notch.color
        switch arg {
        case "volume": c.show(.wings(Wings(symbol: "speaker.wave.2.fill", tint: tint, leading: nil, trailing: .meter(0.6))), on: screen, for: 4)
        case "charge": c.show(.wings(Wings(symbol: "bolt.fill", tint: Palette.success, leading: "Заряд", trailing: .text("82%"))), on: screen, for: 4)
        case "cut": c.show(.wings(Wings(symbol: "scissors", tint: ModuleColor.finder.color, leading: "Вырезано", trailing: .text("3 объекта"))), on: screen, for: 4)
        case "banner": c.show(.banner(Banner(symbol: "photo", tint: ModuleColor.finder.color, text: "Картинка сохранена в «Загрузки»")), on: screen, for: 4)
        case "hover": c.window(for: screen)?.model.hovering.toggle()
        default: demo()
        }
    }
}

struct NotchSettings: View {
    let module: NotchModule
    @AppStorage(NotchModule.toastsKey) private var toastsOn = true

    var body: some View {
        let tint = ModuleColor.notch.color
        VStack(alignment: .leading, spacing: Spacing.l) {
            Card {
                Row("Подтверждения в острове",
                    subtitle: "«Скопировано», «Вырезано» и другие сообщения появляются из челки, а не тостом") {
                    IconTile("text.bubble", color: tint, size: 28)
                } trailing: {
                    Toggle("", isOn: $toastsOn).toggleStyle(TintedToggleStyle(tint: tint)).labelsHidden()
                        .accessibilityLabel("Подтверждения в острове")
                }
            }
            .onChange(of: toastsOn) { _, on in module.setRoutesToasts(on) }
            HStack {
                Button("Показать остров") { module.demo() }.buttonStyle(.secondary)
                Text("На внешнем мониторе подтверждения остаются тостом.")
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
    }
}
