import AppKit
import CoreAudio
import CoreWLAN
import Core
import Observation

/// Быстрые тумблеры в главном меню: тёмная тема, Night Shift, Bluetooth, Wi-Fi, скрытые файлы, значки на столе, Dock.
/// Состояние читается при каждом открытии меню (могли переключить в системе).
@Observable final class QuickToggles {
    nonisolated deinit {}
    enum Kind: String, CaseIterable, Identifiable {
        case dark, nightShift, bluetooth, wifi, hiddenFiles, desktopIcons, dockAutohide, keepAwake, mute, mic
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
            case .keepAwake: String(localized: "Не спать")
            case .mute: String(localized: "Без звука")
            case .mic: String(localized: "Микрофон")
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
            case .keepAwake: String(localized: "Не спать")
            case .mute: String(localized: "Выключить звук")
            case .mic: String(localized: "Выключить микрофон")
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
            case .keepAwake: "cup.and.saucer.fill"
            case .mute: "speaker.slash.fill"
            case .mic: "mic.slash.fill"
            }
        }
    }

    static let shownKey = ModuleDefaults(moduleID: "system").key("toggles")
    /// Тумблеры главного меню. Без сохранённого выбора — прежние семь (новые добавляются вручную).
    static var shown: [Kind] {
        get {
            guard let raw = UserDefaults.standard.stringArray(forKey: shownKey) else { return Array(Kind.allCases.prefix(7)) }
            return raw.compactMap(Kind.init(rawValue:))
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: shownKey) }
    }

    /// Тумблеры виджета острова — свой список и порядок, до восьми.
    static let islandKey = ModuleDefaults(moduleID: "system").key("toggles.island")
    static let islandLimit = 8
    static var island: [Kind] {
        get {
            guard let raw = UserDefaults.standard.stringArray(forKey: islandKey) else { return Array(shown.prefix(4)) }
            return Array(raw.compactMap(Kind.init(rawValue:)).prefix(islandLimit))
        }
        set { UserDefaults.standard.set(Array(newValue.prefix(islandLimit)).map(\.rawValue), forKey: islandKey) }
    }

    /// Включить или убрать тумблер в острове (новый — в конец).
    static func toggleInIsland(_ k: Kind) {
        var list = island
        if let i = list.firstIndex(of: k) { list.remove(at: i) } else if list.count < islandLimit { list.append(k) }
        island = list
    }

    /// «Не спать» живёт в модуле «Система»; тумблер только переключает его.
    @ObservationIgnored weak var awake: KeepAwake?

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
        s[.keepAwake] = awake?.active ?? false
        s[.mute] = AudioMute.isMuted(input: false)
        s[.mic] = MicGuard.shared.isOff
        state = s
    }

    func toggle(_ k: Kind) {
        guard busy == nil else { return }
        let on = !(state[k] ?? false)
        // Перезапуск Finder закроет его окна: в первый раз спрашиваем и запоминаем ответ.
        if (k == .hiddenFiles || k == .desktopIcons), !Self.confirmFinderRestart() { return }
        busy = k
        state[k] = on
        if k == .keepAwake {
            awake?.toggle()
            busy = nil
            refresh()
            return
        }
        Task {
            var reason: ScriptFailure?
            let ok = await Self.apply(k, on, reason: &reason)
            busy = nil
            refresh()
            log("system: тумблер \(k.rawValue) → \(on) \(ok ? "ок" : "не вышло")")
            if !ok, let reason { Self.warn(k, reason) }
            else if ok, k == .hiddenFiles || k == .desktopIcons {
                Toasts.shared.show(String(localized: "Finder перезапущен"))
            }
        }
    }

    /// Ключ «уже согласился на перезапуск Finder».
    private static let finderOKKey = ModuleDefaults(moduleID: "system").key("toggles.finderRestartOK")

    /// Первый раз спрашиваем: Finder перезапустится, его окна закроются и откроются снова.
    private static func confirmFinderRestart() -> Bool {
        if UserDefaults.standard.bool(forKey: finderOKKey) { return true }
        FloatingPanelController.current?.close()
        let alert = NSAlert()
        alert.messageText = String(localized: "Перезапустить Finder?")
        alert.informativeText = String(localized: "Чтобы настройка вступила в силу, Finder перезапустится: его окна закроются и откроются снова.")
        alert.addButton(withTitle: String(localized: "Перезапустить"))
        alert.addButton(withTitle: String(localized: "Отмена"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: finderOKKey)
        return true
    }

    private static func warn(_ k: Kind, _ why: ScriptFailure) {
        let text: String
        switch why {
        case .denied: text = String(localized: "«\(k.title)» не переключилась: нет доступа к управлению System Events")
        case .timeout: text = String(localized: "«\(k.title)» не переключилась: System Events не ответил")
        case .other: text = String(localized: "«\(k.title)» не переключилась")
        }
        Toasts.shared.show(text, symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
    }

    private static func apply(_ k: Kind, _ on: Bool, reason: inout ScriptFailure?) async -> Bool {
        switch k {
        case .dark:
            return await script("tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)", &reason)
        case .dockAutohide:
            return await script("tell application \"System Events\" to tell dock preferences to set autohide to \(on)", &reason)
        case .nightShift:
            return NightShift.set(on)
        case .bluetooth:
            return await BluetoothPower.set(on)
        case .wifi:
            do { try CWWiFiClient.shared().interface()?.setPower(on); return true } catch { return false }
        case .mute:
            return AudioMute.set(on, input: false)
        case .mic:
            return await MainActor.run { MicGuard.shared.set(off: on) }
        case .keepAwake:
            return true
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

    enum ScriptFailure { case denied, timeout, other }

    /// AppleScript уходит в фон (запрос доступа или медленный System Events не держит главный поток).
    private static func script(_ src: String, _ reason: inout ScriptFailure?) async -> Bool {
        let r = await Task.detached { Self.runScript(src) }.value
        reason = r
        return r == nil
    }

    /// nil — выполнено; иначе причина. Нужен `osascript`: запрос доступа к автоматизации показывается от имени приложения.
    nonisolated private static func runScript(_ src: String) -> ScriptFailure? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", src]
        p.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        do { try p.run() } catch { return .other }
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let h = err.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            box.data = h.readDataToEndOfFile()
            done.signal()
        }
        // Запрос доступа ждёт пользователя — даём минуту.
        if done.wait(timeout: .now() + 60) == .timedOut { p.terminate(); return .timeout }
        p.waitUntilExit()
        if p.terminationStatus == 0 { return nil }
        let text = String(decoding: box.data, as: UTF8.self)
        return text.contains("-1743") || text.contains("-1744") ? .denied : .other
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
        // Контроллер меняет питание с задержкой: ждём совпадения (до 3 с), иначе плитка откатится при чтении.
        for _ in 0..<30 {
            if isOn == on { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isOn == on
    }
}

import CoreBluetooth

/// Доступ к Bluetooth: проверка и один системный запрос.
final class BluetoothAccess: NSObject, CBCentralManagerDelegate {
    nonisolated deinit {}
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

/// Выключение звука и микрофона: свойство «mute» устройства по умолчанию (CoreAudio).
enum AudioMute {
    private static func device(input: Bool) -> AudioDeviceID {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private static func address(input: Bool) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                   mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func isMuted(input: Bool) -> Bool {
        let dev = device(input: input)
        var addr = address(input: input)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr && v != 0
    }

    static func set(_ on: Bool, input: Bool) -> Bool {
        let dev = device(input: input)
        var addr = address(input: input)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        var v = UInt32(on ? 1 : 0)
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }
}
