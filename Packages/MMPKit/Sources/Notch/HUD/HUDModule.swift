import Core
import SwiftUI

/// Модуль «HUD»: свои показатели громкости, яркости, заряда и наушников вместо системных.
/// Рисует их в острове или тостом на экране; остров для тостов не нужен.
public final class HUDModule: Module {
    static let id = "hud"

    public let descriptor = ModuleDescriptor(
        id: HUDModule.id, name: String(localized: "HUD"),
        summary: String(localized: "Громкость, яркость, заряд и наушники"),
        symbol: "speaker.wave.2.fill", color: .hud, permissions: [.accessibility])

    private let presenter = HUDPresenter()
    private var controller: HUDController?

    public init() { Self.migrate() }

    /// Раньше HUD был частью «Острова»: у кого остров выключен, у того HUD не появляется сам.
    /// Тумблеры событий остались под прежними ключами `module.notch.hud.*` — старые копии настроек подходят.
    static func migrate(_ d: UserDefaults = .standard) {
        let new = "module.\(id).enabled"
        guard d.object(forKey: new) == nil, d.object(forKey: "module.notch.enabled") as? Bool == false else { return }
        d.set(false, forKey: new)
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        let c = HUDController(presenter: presenter, log: context.log)
        c.start(input: context.input)
        controller = c
        switch context.input.state {
        case .running: return .running
        case .suspended: return .limited(String(localized: "HUD громкости и яркости выключен аварийной комбинацией"))
        case .noPermission: return .limited(String(localized: "HUD громкости и яркости ждёт «Универсального доступа»"))
        default: return .limited(String(localized: "Перехватчик не создан: HUD громкости и яркости не работает"))
        }
    }

    public func deactivate() {
        controller?.stop()
        controller = nil
    }

    public func settingsView() -> AnyView { AnyView(HUDSettings(module: self)) }

    /// Показать пример на экране: громкость и яркость при этом не меняются.
    func preview(_ e: HUDEvent) { presenter.replay(e, for: 2) }

    /// Самопроверка (см. `DebugCommands`).
    public func debug(_ arg: String) -> String {
        let p = arg.split(separator: " ").map(String.init)
        let keys = ["form": HUDLook.formKey, "color": HUDLook.colorKey, "glow": HUDLook.glowKey, "arrival": HUDLook.arrivalKey,
                    "backdrop": HUDLook.backdropKey, "place": HUDLook.placeKey]
        let flags = ["hybrid": HUDLook.hybridKey, "zones": HUDLook.zonesKey]
        switch p.first {
        case "vol": controller?.showVolume()
        case "bright": controller?.showBrightness()
        case "device": controller?.showDevice(force: true)
        case "demo": presenter.show(.volume((p.count > 1 ? Double(p[1]) ?? 60 : 60) / 100, muted: false), for: 5)
        case "mute": presenter.show(.volume(0.5, muted: true), for: 5)
        case "sun": presenter.show(.brightness((p.count > 1 ? Double(p[1]) ?? 60 : 60) / 100), for: 5)
        case "charge": presenter.show(.charging(p.count > 1 ? Int(p[1]) ?? 80 : 80), for: 5)
        case "low": presenter.show(.lowBattery(20, critical: false), for: 5)
        case "full": presenter.show(.charged, for: 5)
        case "buds": presenter.show(.headphones(p.count > 1 ? Int(p[1]) : nil), for: 5)
        case "reset": (Array(keys.values) + Array(flags.values)).forEach(UserDefaults.standard.removeObject(forKey:))
        case let k? where keys[k] != nil && p.count > 1: UserDefaults.standard.set(p[1], forKey: keys[k]!)
        case let k? where flags[k] != nil && p.count > 1: UserDefaults.standard.set(p[1] == "on", forKey: flags[k]!)
        default: break
        }
        let l = HUDLook.current
        return "\(l.form) гибрид \(l.hybrid) по зонам \(l.zones) цвет \(l.color) свечение \(l.glow) появление \(l.arrival) фон \(l.backdrop) место \(l.place) окно \(presenter.window?.windowNumber ?? 0)"
    }
}
