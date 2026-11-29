import AppKit
import CoreWLAN
import Core
import Observation

/// Быстрые тумблеры в главном меню: тёмная тема, Night Shift, Bluetooth, Wi-Fi, скрытые файлы, значки на столе, Dock.
/// Состояние читается при каждом открытии меню (могли переключить в системе).
@Observable final class QuickToggles {
    enum Kind: String, CaseIterable, Identifiable {
        case dark, nightShift, bluetooth, wifi, hiddenFiles, desktopIcons, dockAutohide
        var id: String { rawValue }
        var title: String {
            switch self {
            case .dark: String(localized: "Тёмная")
            case .nightShift: "Night Shift"
            case .bluetooth: "Bluetooth"
            case .wifi: "Wi-Fi"
            case .hiddenFiles: String(localized: "Скрытые")
            case .desktopIcons: String(localized: "Стол")
            case .dockAutohide: String(localized: "Прятать Dock")
            }
        }
        /// Полное название — в настройках.
        var longTitle: String {
            switch self {
            case .dark: String(localized: "Тёмная тема")
            case .nightShift: "Night Shift"
            case .bluetooth: "Bluetooth"
            case .wifi: "Wi-Fi"
            case .hiddenFiles: String(localized: "Скрытые файлы в Finder")
            case .desktopIcons: String(localized: "Значки на рабочем столе")
            case .dockAutohide: String(localized: "Автоматически скрывать Dock")
            }
        }
        var symbol: String {
            switch self {
            case .dark: "circle.lefthalf.filled"
            case .nightShift: "sun.horizon.fill"
            case .bluetooth: "dot.radiowaves.left.and.right"
            case .wifi: "wifi"
            case .hiddenFiles: "eye"
            case .desktopIcons: "menubar.dock.rectangle"
            case .dockAutohide: "dock.arrow.down.rectangle"
            }
        }
    }

    static let shownKey = ModuleDefaults(moduleID: "system").key("toggles")
    static var shown: [Kind] {
        get {
            guard let raw = UserDefaults.standard.stringArray(forKey: shownKey) else { return Kind.allCases }
            return raw.compactMap(Kind.init(rawValue:))
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: shownKey) }
    }

    private(set) var state: [Kind: Bool] = [:]
    private(set) var busy: Kind?
    @ObservationIgnored var log: (String) -> Void = { _ in }

    func refresh() {
        var s: [Kind: Bool] = [:]
        s[.dark] = Self.pref("AppleInterfaceStyle", ".GlobalPreferences") as? String == "Dark"
        s[.nightShift] = NightShift.enabled
        s[.wifi] = CWWiFiClient.shared().interface()?.powerOn() ?? false
        s[.hiddenFiles] = Self.bool("AppleShowAllFiles", "com.apple.finder") ?? false
        s[.desktopIcons] = Self.bool("CreateDesktop", "com.apple.finder") ?? true
        s[.dockAutohide] = Self.bool("autohide", "com.apple.dock") ?? false
        // Bluetooth — только если доступ уже дали: без него системная функция обрывает программу.
        if BluetoothPower.allowed { s[.bluetooth] = BluetoothPower.isOn }
        state = s
    }

    func toggle(_ k: Kind) {
        guard busy == nil else { return }
        let on = !(state[k] ?? false)
        busy = k
        state[k] = on
        Task {
            let ok = await Self.apply(k, on)
            busy = nil
            refresh()
            log("system: тумблер \(k.rawValue) → \(on) \(ok ? "ок" : "не вышло")")
        }
    }

    private static func apply(_ k: Kind, _ on: Bool) async -> Bool {
        switch k {
        case .dark:
            return appleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)")
        case .dockAutohide:
            return appleScript("tell application \"System Events\" to tell dock preferences to set autohide to \(on)")
        case .nightShift:
            return NightShift.set(on)
        case .bluetooth:
            return await BluetoothPower.set(on)
        case .wifi:
            do { try CWWiFiClient.shared().interface()?.setPower(on); return true } catch { return false }
        case .hiddenFiles, .desktopIcons:
            let key = k == .hiddenFiles ? "AppleShowAllFiles" : "CreateDesktop"
            return await Task.detached {
                // Finder перечитывает это только после перезапуска (окна Finder откроются снова).
                guard Proc.run("/usr/bin/defaults", ["write", "com.apple.finder", key, "-bool", on ? "true" : "false"]) != nil else { return false }
                _ = Proc.run("/usr/bin/killall", ["Finder"])
                return true
            }.value
        }
    }

    private static func appleScript(_ src: String) -> Bool {
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil
    }

    static func pref(_ k: String, _ app: String) -> Any? { CFPreferencesCopyAppValue(k as CFString, app as CFString) }
    static func bool(_ k: String, _ app: String) -> Bool? {
        let v = pref(k, app)
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return ["1", "true", "yes"].contains(s.lowercased()) }
        return nil
    }
}

/// Night Shift — закрытый CoreBrightness (CBBlueLightClient).
enum NightShift {
    private static let client: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return nil }
        return cls.init()
    }()

    static var enabled: Bool {
        guard let c = client else { return false }
        var status = [UInt8](repeating: 0, count: 64)
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard c.responds(to: sel), let imp = c.method(for: sel) else { return false }
        typealias M = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let ok = status.withUnsafeMutableBytes { unsafeBitCast(imp, to: M.self)(c, sel, $0.baseAddress!) }
        // Второй байт — «включён сейчас».
        return ok && status[1] != 0
    }

    static func set(_ on: Bool) -> Bool {
        guard let c = client else { return false }
        let sel = NSSelectorFromString("setEnabled:")
        guard c.responds(to: sel), let imp = c.method(for: sel) else { return false }
        typealias M = @convention(c) (AnyObject, Selector, Bool) -> Bool
        return unsafeBitCast(imp, to: M.self)(c, sel, on)
    }
}

/// Питание Bluetooth — закрытые функции IOBluetooth. Нужен доступ к Bluetooth: без него система обрывает программу,
/// поэтому сначала спрашиваем доступ (CoreBluetooth), и только потом трогаем питание.
enum BluetoothPower {
    private typealias Get = @convention(c) () -> Int32
    private typealias Set = @convention(c) (Int32) -> Void
    private static let lib = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)

    static var allowed: Bool { BluetoothAccess.authorized }

    static var isOn: Bool {
        guard allowed, let f = lib.flatMap({ dlsym($0, "IOBluetoothPreferenceGetControllerPowerState") }) else { return false }
        return unsafeBitCast(f, to: Get.self)() != 0
    }

    static func set(_ on: Bool) async -> Bool {
        if !allowed { await BluetoothAccess.request() }
        guard allowed, let f = lib.flatMap({ dlsym($0, "IOBluetoothPreferenceSetControllerPowerState") }) else { return false }
        unsafeBitCast(f, to: Set.self)(on ? 1 : 0)
        return true
    }
}

import CoreBluetooth

/// Доступ к Bluetooth: проверка и один системный запрос.
final class BluetoothAccess: NSObject, CBCentralManagerDelegate {
    static var authorized: Bool { CBManager.authorization == .allowedAlways }

    private static var pending: BluetoothAccess?
    private var manager: CBCentralManager?
    private var done: CheckedContinuation<Void, Never>?

    /// Спросить доступ (macOS покажет запрос один раз) и дождаться ответа.
    static func request() async {
        guard CBManager.authorization == .notDetermined else { return }
        let a = BluetoothAccess()
        pending = a
        await withCheckedContinuation { c in
            a.done = c
            a.manager = CBCentralManager(delegate: a, queue: .main)
        }
        pending = nil
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard CBManager.authorization != .notDetermined else { return }
            done?.resume()
            done = nil
        }
    }
}
