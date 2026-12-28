import CoreAudio
import Core
import Foundation
import SwiftUI

/// «Микрофон выключен» для всех приложений сразу.
///
/// Флаг «mute» встроенный микрофон Mac не соблюдает: звук всё равно идёт, и голосовой ввод слышит.
/// Поэтому на каждом входе ставим громкость 0 и mute, держим так, пока выключено (приложения со своей
/// автоподстройкой громкость поднимают — возвращаем ноль), и сразу глушим подключённые позже микрофоны.
/// Прежняя громкость каждого входа сохраняется по UID и возвращается при включении.
/// Запретить доступ к микрофону всем приложениям нельзя (это решает только система через «Конфиденциальность»),
/// но тишина на всех входах даёт тот же итог.
final class MicGuard {
    nonisolated deinit {}
    static let shared = MicGuard()

    static let offKey = ModuleDefaults(moduleID: "system").key("mic.off")
    static let savedKey = ModuleDefaults(moduleID: "system").key("mic.saved")

    /// Пользователь выключил микрофон (переживает перезапуск).
    var isOff: Bool { UserDefaults.standard.bool(forKey: Self.offKey) }

    private var active = false
    private var listening = false
    private var watched = Set<AudioDeviceID>()
    /// Входы, которые заглушить не вышло (ни громкости, ни mute) — имена. Пока список не пуст,
    /// «выключен» не публикуем: звук через такой вход идёт.
    private var live: [String] = []
    var log: (String) -> Void = { _ in }

    /// Включить или выключить микрофон.
    @discardableResult
    func set(off: Bool) -> Bool {
        UserDefaults.standard.set(off, forKey: Self.offKey)
        let ok: Bool
        if off {
            live = silenceAll()
            ok = live.isEmpty
        } else {
            live = []
            ok = restoreAll()
        }
        publish()
        // Не вышло заглушить — без подтверждения «выключен» в острове, вместо него предупреждение.
        if off && !ok { warn(live) } else { MicState.shared.changedAt = Date() }
        log("mic: \(off ? "выключен" : "включён") \(ok ? "ок" : "не все входы: \(live.joined(separator: ", "))")")
        return ok
    }

    /// Модуль запустился: если микрофон был выключен — заглушить снова.
    func start() {
        active = true
        MicState.shared.toggle = { [weak self] in
            guard let self else { return }
            self.set(off: !self.isOff)
        }
        listen()
        if isOff {
            live = silenceAll()
            if !live.isEmpty { warn(live) }
        }
        publish()
    }

    /// Модуль остановлен или приложение закрывается: вернуть громкость, но запомнить выбор —
    /// при следующем запуске микрофон снова будет выключен. Без приложения тишина держалась бы незаметно.
    func stop() {
        active = false
        MicState.shared.toggle = nil
        if isOff { restoreAll(keepSaved: true) }
        live = []
        MicState.shared.muted = false
    }

    private func publish() { MicState.shared.muted = active && isOff && live.isEmpty }

    private func warn(_ names: [String]) {
        let list = names.joined(separator: ", ")
        Toasts.shared.show(String(localized: "Не удалось заглушить: \(list)"), symbol: "exclamationmark.triangle.fill", tint: Palette.warning)
    }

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
            guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr && n > 0 else { return false }
            // Наш виртуальный перехват звука для эквалайзера — не микрофон, у него нет громкости входа.
            return name(id) != "My Mac Perfection EQ"
        }
    }

    /// Имя входа для подсказки.
    private static func name(_ id: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return uid(id) }
        return v.takeRetainedValue() as String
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

    private static func isMuted(_ id: AudioDeviceID) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
                                           mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(id, &a) else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func canSilence(_ id: AudioDeviceID) -> Bool {
        if !volumeElements(id).isEmpty { return true }
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
                                           mElement: kAudioObjectPropertyElementMain)
        var ok: DarwinBoolean = false
        return AudioObjectHasProperty(id, &a) && AudioObjectIsPropertySettable(id, &a, &ok) == noErr && ok.boolValue
    }

    /// Вход действительно молчит: громкость на нуле, а если громкости нет — включён mute.
    /// Встроенный микрофон mute не соблюдает, поэтому при наличии громкости смотрим только на неё.
    private static func isSilent(_ id: AudioDeviceID) -> Bool {
        let elements = volumeElements(id)
        if !elements.isEmpty { return elements.allSatisfy { (volume(id, $0) ?? 1) <= 0.001 } }
        return isMuted(id)
    }

    private var saved: [String: Float32] {
        get { (UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: Double])?.mapValues { Float32($0) } ?? [:] }
        set { UserDefaults.standard.set(newValue.mapValues { Double($0) }, forKey: Self.savedKey) }
    }

    /// Тишина на всех входах. Громкость запоминается один раз — до первого глушения.
    /// Возвращает имена входов, которые заглушить не вышло.
    @discardableResult
    private func silenceAll() -> [String] {
        var store = saved
        var failed: [String] = []
        for id in Self.inputs {
            let key = Self.uid(id)
            let elements = Self.volumeElements(id)
            if store[key] == nil, let e = elements.first, let v = Self.volume(id, e), v > 0.001 { store[key] = v }
            var silenced = Self.setMute(id, true)
            for e in elements { silenced = Self.setVolume(id, e, 0) || silenced }
            if !silenced && !Self.isSilent(id) { failed.append(Self.name(id)) }
            watch(id)
        }
        saved = store
        return failed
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

    /// Кто-то поднял громкость, подключили новый вход или пропал незаглушаемый — пересчитать,
    /// что реально молчит. Новые незаглушаемые входы — предупреждение и снятие отметки «выключен».
    private func enforce() {
        guard active, isOff else { return }
        let inputs = Self.inputs
        // Глушим заново, только если есть чем: незаглушаемый вход иначе гонял бы глушение по кругу.
        let failed: [String]
        if inputs.contains(where: { !Self.isSilent($0) && Self.canSilence($0) }) {
            failed = silenceAll()
            log("mic: вход снова заглушён")
        } else {
            for id in inputs { watch(id) }
            failed = inputs.filter { !Self.isSilent($0) }.map(Self.name)
        }
        let fresh = failed.filter { !live.contains($0) }
        live = failed
        if !fresh.isEmpty { warn(fresh) }
        publish()
    }
}
