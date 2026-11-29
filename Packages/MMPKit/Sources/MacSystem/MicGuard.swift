import CoreAudio
import Core
import Foundation

/// «Микрофон выключен» для всех приложений сразу.
///
/// Флаг «mute» встроенный микрофон Mac не соблюдает: звук всё равно идёт, и голосовой ввод слышит.
/// Поэтому на каждом входе ставим громкость 0 и mute, держим так, пока выключено (приложения со своей
/// автоподстройкой громкость поднимают — возвращаем ноль), и сразу глушим подключённые позже микрофоны.
/// Прежняя громкость каждого входа сохраняется по UID и возвращается при включении.
/// Запретить доступ к микрофону всем приложениям нельзя (это решает только система через «Конфиденциальность»),
/// но тишина на всех входах даёт тот же итог.
final class MicGuard {
    static let shared = MicGuard()

    static let offKey = ModuleDefaults(moduleID: "system").key("mic.off")
    static let savedKey = ModuleDefaults(moduleID: "system").key("mic.saved")

    /// Пользователь выключил микрофон (переживает перезапуск).
    var isOff: Bool { UserDefaults.standard.bool(forKey: Self.offKey) }

    private var active = false
    private var listening = false
    private var watched = Set<AudioDeviceID>()
    var log: (String) -> Void = { _ in }

    /// Включить или выключить микрофон.
    @discardableResult
    func set(off: Bool) -> Bool {
        UserDefaults.standard.set(off, forKey: Self.offKey)
        let ok = off ? silenceAll() : restoreAll()
        publish()
        MicState.shared.changedAt = Date()
        log("mic: \(off ? "выключен" : "включён") \(ok ? "ок" : "не все входы")")
        return ok
    }

    /// Модуль запустился: если микрофон был выключен — заглушить снова.
    func start() {
        active = true
        listen()
        if isOff { silenceAll() }
        publish()
    }

    /// Модуль остановлен или приложение закрывается: вернуть громкость, но запомнить выбор —
    /// при следующем запуске микрофон снова будет выключен. Без приложения тишина держалась бы незаметно.
    func stop() {
        active = false
        if isOff { restoreAll(keepSaved: true) }
        MicState.shared.muted = false
    }

    private func publish() { MicState.shared.muted = active && isOff }

    // MARK: Входы

    private static var inputs: [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            var s = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                               mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var n: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr && n > 0
        }
    }

    private static func uid(_ id: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return "\(id)" }
        return v.takeRetainedValue() as String
    }

    /// Каналы, у которых можно менять громкость входа: общий (0) или по одному.
    private static func volumeElements(_ id: AudioDeviceID) -> [UInt32] {
        func settable(_ e: UInt32) -> Bool {
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                               mScope: kAudioDevicePropertyScopeInput, mElement: e)
            var ok: DarwinBoolean = false
            return AudioObjectHasProperty(id, &a) && AudioObjectIsPropertySettable(id, &a, &ok) == noErr && ok.boolValue
        }
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        return (1...8).map(UInt32.init).filter(settable)
    }

    private static func volume(_ id: AudioDeviceID, _ e: UInt32) -> Float32? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeInput, mElement: e)
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    @discardableResult
    private static func setVolume(_ id: AudioDeviceID, _ e: UInt32, _ v: Float32) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeInput, mElement: e)
        var value = v
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    @discardableResult
    private static func setMute(_ id: AudioDeviceID, _ on: Bool) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
                                           mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(id, &a) else { return false }
        var value = UInt32(on ? 1 : 0)
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private var saved: [String: Float32] {
        get { (UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: Double])?.mapValues { Float32($0) } ?? [:] }
        set { UserDefaults.standard.set(newValue.mapValues { Double($0) }, forKey: Self.savedKey) }
    }

    /// Тишина на всех входах. Громкость запоминается один раз — до первого глушения.
    @discardableResult
    private func silenceAll() -> Bool {
        var store = saved
        var ok = true
        for id in Self.inputs {
            let key = Self.uid(id)
            let elements = Self.volumeElements(id)
            if store[key] == nil, let e = elements.first, let v = Self.volume(id, e), v > 0.001 { store[key] = v }
            var silenced = Self.setMute(id, true)
            for e in elements { silenced = Self.setVolume(id, e, 0) || silenced }
            ok = ok && silenced
            watch(id)
        }
        saved = store
        return ok
    }

    /// Вернуть громкость (по умолчанию — и забыть сохранённое).
    @discardableResult
    private func restoreAll(keepSaved: Bool = false) -> Bool {
        let store = saved
        var ok = true
        for id in Self.inputs {
            Self.setMute(id, false)
            let v = store[Self.uid(id)] ?? 0.5
            for e in Self.volumeElements(id) { ok = Self.setVolume(id, e, v) && ok }
        }
        if !keepSaved { saved = [:] }
        return ok
    }

    // MARK: Слежение

    /// Подключили новый микрофон или сменили вход по умолчанию — заглушить и его.
    private func listen() {
        guard !listening else { return }
        listening = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.enforce() }
            }
        }
        for id in Self.inputs { watch(id) }
    }

    /// Кто-то поднял громкость входа, пока микрофон выключен, — вернуть ноль.
    private func watch(_ id: AudioDeviceID) {
        guard !watched.contains(id) else { return }
        watched.insert(id)
        for e in Self.volumeElements(id) {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                  mScope: kAudioDevicePropertyScopeInput, mElement: e)
            AudioObjectAddPropertyListenerBlock(id, &addr, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.enforce() }
            }
        }
    }

    private func enforce() {
        guard active, isOff else { return }
        for id in Self.inputs where Self.volumeElements(id).contains(where: { (Self.volume(id, $0) ?? 0) > 0.001 }) {
            silenceAll()
            log("mic: вход снова заглушён")
            return
        }
        for id in Self.inputs { watch(id) }
    }
}
