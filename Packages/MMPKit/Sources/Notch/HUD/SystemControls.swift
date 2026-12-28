import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps

/// Громкость и выключение звука устройства вывода по умолчанию (CoreAudio).
/// `VirtualMainVolume` помечен устаревшим, но на macOS 27 работает (фаза 0, 4а).
enum AudioOutput {
    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static var device: AudioDeviceID {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    /// Может ли устройство менять громкость (у HDMI и некоторых интерфейсов — нет).
    static var hasVolume: Bool {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    static var volume: Float? {
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func setVolume(_ v: Float) {
        var x = Float32(min(max(v, 0), 1))
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &x)
    }

    static var muted: Bool {
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &m)
        return m != 0
    }

    /// Умеет ли устройство включать и выключать звук (есть настраиваемое свойство «Mute»).
    static var canMute: Bool {
        var addr = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    static func setMuted(_ on: Bool) {
        var m = UInt32(on ? 1 : 0)
        var addr = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
    }

    static var name: String {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = address(kAudioObjectPropertyName)
        AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &name)
        return (name?.takeRetainedValue() as String?) ?? ""
    }

    /// Встроенные динамики, а не наушники или колонки.
    static var isBuiltIn: Bool {
        var t = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = address(kAudioDevicePropertyTransportType)
        AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &t)
        return t == kAudioDeviceTransportTypeBuiltIn
    }

    static var isBluetooth: Bool {
        var t = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = address(kAudioDevicePropertyTransportType)
        AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &t)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Устройство вывода для выбора в плеере.
    struct Device: Identifiable, Equatable {
        let id: AudioDeviceID
        let name: String
        let transport: UInt32

        var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }

        var symbol: String {
            switch transport {
            case kAudioDeviceTransportTypeBuiltIn: "laptopcomputer"
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
                name.localizedCaseInsensitiveContains("airpods") ? "airpods" : "headphones"
            case kAudioDeviceTransportTypeAirPlay: "airplayaudio"
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: "tv"
            case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: "waveform"
            default: "hifispeaker.fill"
            }
        }

        /// Короткое имя для чипа: встроенные динамики — «Динамики Mac».
        var shortName: String {
            if isBuiltIn { return String(localized: "Динамики Mac") }
            return name.count > 20 ? String(name.prefix(19)) + "…" : name
        }
    }

    /// Значок текущего устройства вывода.
    static var currentSymbol: String {
        outputDevices.first { $0.id == device }?.symbol ?? "hifispeaker.fill"
    }

    /// Когда устройство переключили из плеера — HUD смены устройства в это время не нужен.
    static var lastManualSwitch: Date?

    /// Все устройства с выходом звука, кроме скрытых.
    static var outputDevices: [Device] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var ssize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &ssize) == noErr, ssize > 0 else { return nil }
            var hidden = UInt32(0)
            var hsize = UInt32(MemoryLayout<UInt32>.size)
            var haddr = address(kAudioDevicePropertyIsHidden)
            AudioObjectGetPropertyData(id, &haddr, 0, nil, &hsize, &hidden)
            guard hidden == 0 else { return nil }
            var name: Unmanaged<CFString>?
            var nsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var naddr = address(kAudioObjectPropertyName)
            AudioObjectGetPropertyData(id, &naddr, 0, nil, &nsize, &name)
            var t = UInt32(0)
            var tsize = UInt32(MemoryLayout<UInt32>.size)
            var taddr = address(kAudioDevicePropertyTransportType)
            AudioObjectGetPropertyData(id, &taddr, 0, nil, &tsize, &t)
            return Device(id: id, name: (name?.takeRetainedValue() as String?) ?? "?", transport: t)
        }
        // Встроенные — первыми, остальные по имени.
        .sorted { ($0.isBuiltIn ? 0 : 1, $0.name) < ($1.isBuiltIn ? 0 : 1, $1.name) }
    }

    /// Сделать устройство выходом по умолчанию.
    static func select(_ id: AudioDeviceID) {
        var dev = id
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        lastManualSwitch = Date()
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                   UInt32(MemoryLayout<AudioDeviceID>.size), &dev)
    }

    /// Слушать смену устройства вывода по умолчанию. Возвращает функцию отписки.
    static func observeDefaultDevice(_ changed: @escaping @MainActor () -> Void) -> () -> Void {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { changed() } }
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, block)
        return {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, block)
        }
    }
}

/// Яркость встроенного экрана через приватный DisplayServices (фаза 0, 4а).
enum Brightness {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    nonisolated(unsafe) private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getFn = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetFn.self) }
    private static let setFn = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetFn.self) }

    static var builtinDisplay: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static var value: Float? {
        guard let f = getFn, let id = builtinDisplay else { return nil }
        var b: Float = 0
        return f(id, &b) == 0 ? b : nil
    }

    static func set(_ v: Float) {
        guard let f = setFn, let id = builtinDisplay else { return }
        _ = f(id, min(max(v, 0), 1))
    }
}

/// Источник питания: батарея, процент, подключена ли зарядка.
struct PowerState: Equatable {
    var onAC: Bool
    var charging: Bool
    var percent: Int
    var hasBattery: Bool
    /// Минут до полного (от сети) или до разрядки; nil — система ещё не посчитала.
    var minutes: Int?

    static var current: PowerState {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerState(onAC: true, charging: false, percent: 100, hasBattery: false)
        }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let minutes = d[onAC ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
            return PowerState(onAC: onAC,
                              charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                              percent: max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur,
                              hasBattery: true, minutes: minutes > 0 ? minutes : nil)
        }
        return PowerState(onAC: true, charging: false, percent: 100, hasBattery: false)
    }
}

/// Слежение за питанием: уведомление IOKit при любой смене источника или процента.
final class PowerWatcher {
    nonisolated deinit {}
    private var source: CFRunLoopSource?
    private var callback: (() -> Void)?

    func start(_ changed: @escaping () -> Void) {
        callback = changed
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<PowerWatcher>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.callback?() }
        }, ctx)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        source = src
    }

    func stop() {
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .defaultMode) }
        source = nil
        callback = nil
    }
}
