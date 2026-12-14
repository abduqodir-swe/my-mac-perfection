import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization
import os

/// Уровни звука по полосам частот для живого эквалайзера.
/// Пишет перехват (на своей очереди), читает интерфейс (общий таймер эквалайзеров, 20 раз в секунду).
nonisolated final class AudioLevels: Sendable {
    static let shared = AudioLevels()
    static let bandCount = 5

    private struct Snapshot { var bands = [Float](repeating: 0, count: AudioLevels.bandCount); var at = Date.distantPast }
    private let state = Mutex(Snapshot())

    func update(_ bands: [Float]) {
        state.withLock { $0 = Snapshot(bands: bands, at: Date()) }
    }

    /// Свежие уровни (не старше 0.4 с) или nil — тогда эквалайзер играет имитацию.
    func current() -> [Float]? {
        state.withLock { s in
            Date().timeIntervalSince(s.at) < 0.4 && s.bands.contains(where: { $0 > 0.02 }) ? s.bands : nil
        }
    }
}

/// Перехват системного звука (Core Audio process tap, macOS 14.2+) — только для уровней эквалайзера.
/// Звук никуда не пишется. Включается, пока играет музыка; macOS один раз спрашивает разрешение
/// «Запись системного звука». Устройство вывода в агрегат не включаем — только сам перехват:
/// у аналогов агрегат с Bluetooth-наушниками ломал жест паузы на AirPods.
nonisolated final class SystemAudioTap: @unchecked Sendable {
    // Всё состояние трогается только на очереди `control`: создание перехвата впервые показывает
    // системный запрос разрешения и ждёт ответа — на главном потоке это замораживало остров.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let control = DispatchQueue(label: "mmp.audio-tap.control", qos: .userInitiated)
    // Уровням для полосок хватает фоновой очереди: звук мы не воспроизводим.
    private let queue = DispatchQueue(label: "mmp.audio-tap", qos: .utility)
    private let log: Logger
    private let flag = Mutex(false)
    /// Запуск заказан, но ещё не закончился (ждём ответа системного запроса): остановка нужна и в этот момент.
    private let requestedFlag = Mutex(false)
    /// Перехват не создался (нет разрешения, ошибка): не повторять на каждом обновлении плеера.
    /// Сбрасывается остановкой (пауза, выключение настройки) и через минуту.
    private var failedAt: Date?
    /// Поколение отложенного повтора: остановка или новая неудача отменяют старый.
    private var retryGen = 0

    var running: Bool { flag.withLock { $0 } }
    /// Перехват идёт или запускается.
    var runningOrStarting: Bool { running || requestedFlag.withLock { $0 } }

    init(log: Logger) { self.log = log }

    func start() {
        requestedFlag.withLock { $0 = true }
        control.async { self.startNow() }
    }

    func stop() {
        requestedFlag.withLock { $0 = false }
        control.async {
            self.failedAt = nil
            self.retryGen &+= 1
            self.stopNow()
        }
    }

    /// Запуск не удался: минуту не повторяем, по её окончании — одна попытка, если перехват ещё нужен
    /// (например, разрешение дали позже — без нового «пауза/play»).
    private func failed() {
        failedAt = Date()
        retryGen &+= 1
        let gen = retryGen
        control.asyncAfter(deadline: .now() + 60.5) {
            guard self.retryGen == gen, self.requestedFlag.withLock({ $0 }), !self.running else { return }
            self.startNow()
        }
    }

    private func startNow() {
        guard !running else { return }
        if let failedAt, Date().timeIntervalSince(failedAt) < 60 { return }
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        desc.name = "My Mac Perfection EQ"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { log.error("Эквалайзер: перехват не создан (\(err))"); failed(); return }
        tapID = tap

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "My Mac Perfection EQ",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg)
        guard err == noErr else { log.error("Эквалайзер: агрегат не создан (\(err))"); failed(); cleanup(); return }
        aggregateID = agg
        // Буфер побольше (~43 мс): вызовов обработчика в 4 раза меньше; разбор по 1024 отсчёта прежний.
        var frames: UInt32 = 2048
        var sizeAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
        let sizeErr = AudioObjectSetPropertyData(agg, &sizeAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
        if sizeErr != noErr { log.info("Эквалайзер: размер буфера не изменён (\(sizeErr))") }

        let analyzer = BandAnalyzer()
        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { _, input, _, _, _ in
            analyzer.process(input)
        }
        guard err == noErr, let proc else { log.error("Эквалайзер: обработчик не создан (\(err))"); failed(); cleanup(); return }
        procID = proc
        err = AudioDeviceStart(agg, proc)
        guard err == noErr else { log.error("Эквалайзер: старт не удался (\(err))"); failed(); cleanup(); return }
        flag.withLock { $0 = true }
        log.info("Эквалайзер: перехват звука запущен")
    }

    private func stopNow() {
        guard running || tapID != kAudioObjectUnknown else { return }
        cleanup()
        flag.withLock { $0 = false }
        AudioLevels.shared.update([Float](repeating: 0, count: AudioLevels.bandCount))
        log.info("Эквалайзер: перехват остановлен")
    }

    private func cleanup() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
}

/// Разбор звука на полосы: 1024 отсчёта моно → БПФ → средняя мощность в 5 полосах
/// (басы, низкая середина, середина, верхняя середина, верха) → 0…1 по шкале дБ.
/// Вызывается только на очереди перехвата.
nonisolated final class BandAnalyzer: @unchecked Sendable {
    private let n = 1024
    private let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)!
    private var window: [Float]
    private var mono: [Float]
    private var filled = 0
    /// Границы полос в герцах.
    private let edges: [Float] = [40, 160, 500, 1600, 5000, 14000]
    private let sampleRate: Float = 48_000
    /// Сглаживание: вверх быстро, вниз плавно — полоски не дёргаются.
    private var smoothed = [Float](repeating: 0, count: AudioLevels.bandCount)

    init() {
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 1024, isHalfWindow: false)
        mono = [Float](repeating: 0, count: 1024)
    }

    func process(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let data = first.mData else { return }
        let channels = Int(max(first.mNumberChannels, 1))
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let samples = data.assumingMemoryBound(to: Float.self)
        // Неперемежающийся стерео приходит вторым буфером — берём левый канал, этого хватает.
        for i in 0..<frames {
            var v: Float = 0
            for c in 0..<channels { v += samples[i * channels + c] }
            mono[filled] = v / Float(channels)
            filled += 1
            if filled == n {
                analyze()
                filled = 0
            }
        }
    }

    private func analyze() {
        let windowed = vDSP.multiply(mono, window)
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &mags)
            }
        }
        let binHz = sampleRate / Float(n)
        var bands = [Float](repeating: 0, count: AudioLevels.bandCount)
        for b in 0..<AudioLevels.bandCount {
            let lo = max(Int(edges[b] / binHz), 1), hi = min(Int(edges[b + 1] / binHz), n / 2 - 1)
            guard hi > lo else { continue }
            let mean = mags[lo...hi].reduce(0, +) / Float(hi - lo + 1)
            let db = 10 * log10(max(mean, 1e-12))
            // Тишина около -10 дБ на этой шкале, громкая музыка — около +40; верхам немного подтягиваем.
            let lift: Float = [0, 2, 5, 9, 14][b]
            let v = min(max((db + lift + 10) / 50, 0), 1)
            smoothed[b] += (v - smoothed[b]) * (v > smoothed[b] ? 0.6 : 0.18)
            bands[b] = smoothed[b]
        }
        AudioLevels.shared.update(bands)
    }
}
