import AppKit
import Core
import SwiftUI
import os

/// Свой HUD в крыльях острова: громкость, яркость, зарядка, низкий заряд, смена устройства звука.
/// Медиа-клавиши громкости и яркости проглатываются в InputHub — системный индикатор не появляется,
/// значение меняем сами (фаза 0, 4а).
final class HUDController {
    static let keysKey = "module.notch.hud.keys"
    static let powerKey = "module.notch.hud.power"
    static let deviceKey = "module.notch.hud.device"

    private let island: IslandController
    private let log: Logger
    private var token: InputHandlerToken?
    private weak var hub: InputHub?
    private let power = PowerWatcher()
    private var lastPower = PowerState.current
    private var stopDeviceWatch: (() -> Void)?
    private var lastDevice = AudioOutput.device
    private var deviceWork: DispatchWorkItem?
    /// Поколение опроса заряда: новое устройство обрывает старую цепочку (иначе A→B→A опрашивает дважды).
    private var batteryGeneration = 0
    /// Сколько раз подряд устройство так и не сообщило заряд — колонки и многие гарнитуры не сообщают никогда.
    /// Счёт и время последнего промаха; живёт недолго — футляр могли просто не открыть.
    private var batteryMisses: [String: (count: Int, at: Date)] = [:]

    // NX_KEYTYPE_*: медиа-клавиши в data1 события NX_SYSDEFINED подтипа 8.
    private static let soundUp = 0, soundDown = 1, brightUp = 2, brightDown = 3, mute = 7
    private static let volumeKeys: Set<Int> = [soundUp, soundDown, mute]
    private static let brightnessKeys: Set<Int> = [brightUp, brightDown]

    init(island: IslandController, log: Logger) {
        self.island = island
        self.log = log
        UserDefaults.standard.register(defaults: [Self.keysKey: true, Self.powerKey: true, Self.deviceKey: true])
    }

    private var keysOn: Bool { UserDefaults.standard.bool(forKey: Self.keysKey) }
    private var powerOn: Bool { UserDefaults.standard.bool(forKey: Self.powerKey) }
    private var deviceOn: Bool { UserDefaults.standard.bool(forKey: Self.deviceKey) }

    func start(input: InputHub) {
        hub = input
        // Тип 14 — NX_SYSDEFINED. Приоритет выше Mac Fixes: громкость и яркость решаем первыми.
        token = input.register(owner: "notch.hud", priority: 200, events: [CGEventType(rawValue: 14)!]) { [unowned self] _, event in
            self.handle(event)
        }
        lastPower = PowerState.current
        power.start { [weak self] in self?.powerChanged() }
        lastDevice = AudioOutput.device
        stopDeviceWatch = AudioOutput.observeDefaultDevice { [weak self] in self?.deviceChanged() }
    }

    func stop() {
        if let token { hub?.unregister(token) }
        token = nil
        power.stop()
        stopDeviceWatch?()
        stopDeviceWatch = nil
        deviceWork?.cancel()
        batteryGeneration &+= 1
    }

    // MARK: Клавиши

    private func handle(_ event: CGEvent) -> InputDecision {
        guard keysOn, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return .pass }
        let key = (ns.data1 & 0xFFFF_0000) >> 16
        let down = ((ns.data1 & 0xFF00) >> 8) == 0xA
        if Self.volumeKeys.contains(key) {
            // Устройство без регулировки громкости (HDMI) или громкость не читается — пусть решает система:
            // проглоченная клавиша, которую мы не выполним, оставила бы пользователя ни с чем.
            guard AudioOutput.hasVolume else { return .pass }
            if key == Self.mute { guard AudioOutput.canMute else { return .pass } }
            else { guard AudioOutput.volume != nil else { return .pass } }
        } else if Self.brightnessKeys.contains(key) {
            guard Brightness.builtinDisplay != nil, Brightness.value != nil else { return .pass }
        } else {
            return .pass
        }
        if down {
            let fine = Self.fineStep()
            DispatchQueue.main.async { [weak self] in self?.act(key, step: fine) }
        }
        return .swallow
    }

    /// Шаг как у системы — 1/16; с ⌥ — половина, с ⌥⇧ — четверть.
    private static func fineStep() -> Float {
        let f = CGEventSource.flagsState(.combinedSessionState)
        guard f.contains(.maskAlternate) else { return 1.0 / 16 }
        return f.contains(.maskShift) ? 1.0 / 64 : 1.0 / 32
    }

    private func act(_ key: Int, step: Float) {
        switch key {
        case Self.soundUp, Self.soundDown:
            guard let v = AudioOutput.volume else { return }
            let delta = key == Self.soundUp ? step : -step
            let nv = min(max(((v + delta) / step).rounded() * step, 0), 1)
            if AudioOutput.muted, key == Self.soundUp { AudioOutput.setMuted(false) }
            AudioOutput.setVolume(nv)
            showVolume()
        case Self.mute:
            AudioOutput.setMuted(!AudioOutput.muted)
            showVolume()
        case Self.brightUp, Self.brightDown:
            guard let b = Brightness.value else { return }
            let delta = key == Self.brightUp ? step : -step
            let nb = min(max(((b + delta) / step).rounded() * step, 0), 1)
            Brightness.set(nb)
            showBrightness()
        default: break
        }
    }

    func showVolume() {
        let muted = AudioOutput.muted
        let v = Double(AudioOutput.volume ?? 0)
        island.show(.wings(Wings(symbol: Self.volumeSymbol(v, muted: muted), tint: ModuleColor.notch.color,
                                 leading: nil, trailing: muted || v == 0 ? .text(String(localized: "без звука")) : .meter(v),
                                 kind: "volume")), for: 1.5)
    }

    func showBrightness() {
        let b = Double(Brightness.value ?? 0)
        island.show(.wings(Wings(symbol: b < 0.5 ? "sun.min.fill" : "sun.max.fill", tint: Palette.accent,
                                 leading: nil, trailing: .meter(b), kind: "brightness")), for: 1.5)
    }

    static func volumeSymbol(_ v: Double, muted: Bool) -> String {
        if muted || v == 0 { return "speaker.slash.fill" }
        return v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    // MARK: Питание

    private func powerChanged() {
        let now = PowerState.current
        let was = lastPower
        lastPower = now
        guard powerOn, now.hasBattery else { return }
        if now.onAC && !was.onAC {
            log.info("Зарядка подключена, \(now.percent)%")
            island.show(.wings(Wings(symbol: "bolt.fill", tint: Palette.success, leading: String(localized: "Заряд"),
                                     trailing: .text("\(now.percent)%"))), for: 2.0)
        } else if now.onAC, now.percent >= 100, was.percent < 100 {
            island.show(.wings(Wings(symbol: "battery.100.bolt", tint: Palette.success, leading: String(localized: "Заряжено"),
                                     trailing: .text("100%"))), for: 2.0)
        } else if !now.onAC, let level = [20, 10].first(where: { now.percent <= $0 && was.percent > $0 }) {
            log.info("Низкий заряд: \(now.percent)%")
            island.show(.wings(Wings(symbol: level == 10 ? "battery.0percent" : "battery.25percent", tint: Palette.danger,
                                     leading: String(localized: "Низкий заряд"), trailing: .text("\(now.percent)%"))), for: 3.0)
        }
    }

    /// Самопроверка: показать уведомления питания без настоящей зарядки.
    func debugPower(_ kind: String) {
        let p = PowerState.current.percent
        switch kind {
        case "low":
            island.show(.wings(Wings(symbol: "battery.25percent", tint: Palette.danger, leading: String(localized: "Низкий заряд"),
                                     trailing: .text("20%"))), for: 3.0)
        default:
            island.show(.wings(Wings(symbol: "bolt.fill", tint: Palette.success, leading: String(localized: "Заряд"),
                                     trailing: .text("\(p)%"))), for: 2.0)
        }
    }

    // MARK: Устройство звука

    /// Смена выхода приходит пачкой уведомлений — ждём, пока устройство устоится.
    private func deviceChanged() {
        deviceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.showDevice(force: false) }
        deviceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func showDevice(force: Bool) {
        let id = AudioOutput.device
        // Переключили из плеера — чип уже подсвечен, крылья поверх плеера не нужны.
        let manual = AudioOutput.lastManualSwitch.map { Date().timeIntervalSince($0) < 2 } ?? false
        guard force || (id != lastDevice && deviceOn && !manual) else { lastDevice = id; return }
        lastDevice = id
        let name = AudioOutput.isBuiltIn ? String(localized: "Динамики Mac") : Self.short(AudioOutput.name)
        let symbol = AudioOutput.isBuiltIn ? "laptopcomputer"
            : AudioOutput.name.localizedCaseInsensitiveContains("airpods") ? "airpods"
            : AudioOutput.isBluetooth ? "headphones" : "hifispeaker.fill"
        log.info("Устройство звука: \(name, privacy: .public)")
        let v = AudioOutput.muted ? 0 : Double(AudioOutput.volume ?? 0)
        let wings = Wings(symbol: symbol, tint: ModuleColor.notch.color, leading: name,
                          trailing: AudioOutput.hasVolume ? .meter(v) : nil)
        let bt = AudioOutput.isBluetooth
        island.show(.wings(wings), for: bt ? 3.0 : 2.0)
        batteryGeneration &+= 1
        // Заряд наушников система узнаёт не сразу (часто — когда их достают из футляра): спрашиваем 20 с,
        // всё реже (каждый опрос — системный отчёт, это дорого). Устройство, которое дважды не сообщило заряд, —
        // скорее колонка: ему два коротких опроса. Переподключили спустя 10 мин — снова полный опрос.
        if bt {
            let name = AudioOutput.name
            if let m = batteryMisses[name], Date().timeIntervalSince(m.at) > 600 { batteryMisses[name] = nil }
            let delays: [Double] = (batteryMisses[name]?.count ?? 0) >= 2 ? [0.5, 2.0] : [0.3, 1.0, 1.5, 2.5, 4.0, 5.0, 6.0]
            fetchBattery(device: id, name: name, wings: wings, delays: delays, generation: batteryGeneration)
        }
    }

    private func fetchBattery(device: UInt32, name: String, wings: Wings, delays: [Double], generation: Int) {
        guard let d = delays.first else {
            // Старше часа — забываем, чтобы словарь не рос.
            let now = Date()
            batteryMisses = batteryMisses.filter { now.timeIntervalSince($0.value.at) < 3600 }
            batteryMisses[name] = ((batteryMisses[name]?.count ?? 0) + 1, now)
            return
        }
        // Ждём на главном (дёшево) и до запуска отчёта проверяем, что устройство то же.
        DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
            guard let self, self.batteryGeneration == generation, AudioOutput.device == device else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let level = Self.headphoneBattery(named: name)
                DispatchQueue.main.async {
                    guard let self, self.batteryGeneration == generation, AudioOutput.device == device else { return }
                    if let level {
                        var w = wings
                        w.battery = level
                        self.batteryMisses[name] = nil
                        self.log.info("Заряд наушников: \(level)%")
                        // Те же значок и имя — открытое крыло обновится на месте, закрытое коротко покажется снова.
                        self.island.show(.wings(w), for: 2.2)
                    } else {
                        self.fetchBattery(device: device, name: name, wings: wings, delays: Array(delays.dropFirst()), generation: generation)
                    }
                }
            }
        }
    }

    /// Заряд Bluetooth-наушников из системного отчёта: меньший из левого и правого (или общий), кейс не считается.
    nonisolated static func headphoneBattery(named name: String) -> Int? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bt = (j["SPBluetoothDataType"] as? [[String: Any]])?.first,
              let connected = bt["device_connected"] as? [[String: Any]] else { return nil }
        for entry in connected {
            for (n, v) in entry where n == name || n.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains(n) {
                guard let props = v as? [String: Any] else { continue }
                let levels = props.filter { $0.key.contains("batteryLevel") && !$0.key.contains("Case") }
                    .compactMap { Int(($0.value as? String ?? "").filter(\.isNumber)) }
                if let m = levels.min() { return m }
            }
        }
        return nil
    }

    private static func short(_ s: String) -> String {
        s.count > 18 ? String(s.prefix(17)) + "…" : s
    }
}
