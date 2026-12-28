import AppKit
import Core
import os

/// Разблокировка: экран заперт → пора искать → камера и «Точки» → хозяин смотрит и живой → пароль.
/// Всё, что решает «можно», — в `FacePolicy`, `FaceTrigger` и `FaceGate`; здесь только порядок действий.
final class FaceUnlocker {
    nonisolated deinit {}
    private let store: FaceStore
    private let island: FaceIsland
    private let log: Logger
    /// Экран открыли — кто угодно.
    var onOpen: () -> Void = {}
    private var policy = FacePolicy(hand: FaceUnlocker.lastHand) {
        didSet { if policy.hand != oldValue.hand { UserDefaults.standard.set(policy.hand, forKey: Self.handKey) } }
    }
    /// Экран заперт без нас: приложение запустилось на запертом или лицо ещё не открыто. Значит, откроют его руками.
    private var skipped = FaceLock.isLocked
    private var trigger: FaceTrigger?
    private var timer: Timer?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var wokeAt = -Double.infinity
    private var engine: FaceEngine?
    private var loading = false
    /// Модель не загрузилась: в этой блокировке больше не пробуем.
    private var broken = false

    // Один поиск.
    private var camera: FaceCamera?
    private var gate: FaceGate?
    private var search = 0
    private var badSince: Double?
    private var waitingSince: Double?
    /// Ставится, как только экран начинают открывать; своя на каждую блокировку.
    private var stop = FaceLock.Stop()
    /// Сейчас вводим или только что ввели пароль.
    private var typed = false
    /// Когда пароль ушёл в этой блокировке.
    private var sentAt: Double?
    /// Номер блокировки: отложенная проверка прошлой не должна трогать новую.
    private var lockID = 0

    /// Сколько ищем лицо, с.
    private static let patience = 8.0
    /// Чужое лицо должно держаться столько, чтобы считать это промахом.
    private static let sure = 1.2

    init(store: FaceStore, island: FaceIsland, log: Logger) {
        self.store = store; self.island = island; self.log = log
        let d = DistributedNotificationCenter.default(), w = NSWorkspace.shared.notificationCenter
        func on(_ c: NotificationCenter, _ n: String, _ f: @escaping @MainActor (FaceUnlocker) -> Void) {
            observers.append((c, c.addObserver(forName: .init(n), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { f(self) } }
            }))
        }
        on(d, "com.apple.screenIsLocked") { $0.locked() }
        on(d, "com.apple.screenIsUnlocked") { $0.unlocked() }
        // Эти приходят чуть раньше «разблокирован»: печать прекращаем по первому же.
        on(d, "com.apple.screenLockUIIsHidden") { $0.stop.set() }
        on(d, "com.apple.shieldWindowLowered") { $0.stop.set() }
        on(w, NSWorkspace.screensDidWakeNotification.rawValue) { $0.wokeAt = Self.now }
        on(w, NSWorkspace.sessionDidResignActiveNotification.rawValue) { $0.quit() }
    }

    func close() {
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        quit()
    }

    func passwordChanged() { policy.passwordChanged() }

    private static let handKey = "faceunlock.lastHand"
    private static var lastHand: Date {
        var t = timeval(), n = MemoryLayout<timeval>.size
        // Не узнали, когда включили Mac, — первый раз пусть введут пароль.
        let boot = sysctlbyname("kern.boottime", &t, &n, nil, 0) == 0 ? Date(timeIntervalSince1970: Double(t.tv_sec)) : .distantPast
        return FacePolicy.lastHand(saved: UserDefaults.standard.object(forKey: handKey) as? Date, boot: boot, now: Date())
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    private static var awake: Bool { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }

    // MARK: Блокировка

    private func locked() {
        guard timer == nil, FaceLock.isLocked else { return }
        guard store.secret != nil else {
            skipped = true
            if store.unlocks { log.notice("Экран заперт, лицо молчит: данные ещё не открыты") }
            return
        }
        skipped = false
        stop = FaceLock.Stop()
        typed = false
        sentAt = nil
        lockID += 1
        broken = false
        let now = Self.now
        trigger = FaceTrigger(now: now, count: FaceLock.touches, awake: Self.awake, fresh: now - wokeAt < 5)
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        load()
        log.notice("Экран заперт, лицо \(self.policy.allows(Date()) ? "ждём" : "не принимается", privacy: .public)")
    }

    private func unlocked() {
        stop.set()
        endSearch()
        // Уведомление может прислать любая программа: верим, только если экран и правда открыт.
        after(0.3) {
            guard FaceLock.screen == .open else { return }
            self.opened()
            if self.skipped { self.skipped = false; self.policy.unlocked(.hand, now: Date()) }
            self.onOpen()
        }
    }

    private func opened() {
        guard timer != nil else { return }
        // Пароль ушёл давно, а открылось только сейчас: кто открыл, неизвестно.
        let how: FacePolicy.Opened = typed ? .face : (sentAt.map { Self.now - $0 < 15 } == true ? .unclear : .hand)
        policy.unlocked(how, now: Date())
        log.notice("Экран открыт \(self.typed ? "лицом" : "руками", privacy: .public)")
        if !typed {
            island.hide()
            if policy.stale {
                Toasts.shared.show(String(localized: "Face Unlock: пароль от Mac не подошёл, запиши его заново"), symbol: "key.fill", tint: Palette.warning)
            }
        }
        quit()
    }

    /// Всё остановить и отпустить: экран открыт, сменили пользователя, модуль выключают.
    private func quit() {
        timer?.invalidate()
        timer = nil
        trigger = nil
        endSearch()
        engine = nil
    }

    private func tick() {
        // Уведомление об открытии могло потеряться: опрос его подстрахует.
        switch FaceLock.screen {
        case .locked: break
        case .open: opened(); return
        case .away: return
        }
        let go = trigger?.tick(now: Self.now, count: FaceLock.touches, awake: Self.awake) ?? false
        // Дисплей погас посреди поиска — камеру гасим: сама она его будить не должна.
        if camera != nil, !Self.awake { giveUp(); return }
        guard go, camera == nil, !typed else { return }
        guard policy.allows(Date()) else { return }
        log.notice("Ищу лицо")
        find()
    }

    private func load() {
        guard engine == nil, !loading else { return }
        loading = true
        Task {
            engine = try? await Task.detached(priority: .userInitiated) { try FaceEngine() }.value
            loading = false
            broken = engine == nil
            if timer == nil { engine = nil }
        }
    }

    // MARK: Поиск

    private func find() {
        guard let engine else { if broken { return }; load(); after(0.4) { if self.timer != nil, self.camera == nil, !self.typed { self.find() } }; return }
        guard store.secret != nil else { return }
        search += 1
        let id = search
        // Остановка печати — своя на каждый поиск: ложное уведомление не должно запрещать её до конца блокировки.
        stop = FaceLock.Stop()
        let c = FaceCamera(known: store.cameras)
        camera = c
        gate = FaceGate(looks: store.looks, attention: store.attention)
        badSince = nil
        waitingSince = nil
        island.scan(overLock: true)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await c.start { [weak self] px in
                    guard let f = try? engine.analyze(px) else { return }
                    Task { @MainActor in self?.take(f, id) }
                }
                // Пока камера включалась, поиск могли отменить.
                if search != id || camera !== c { c.stop() }
            } catch {
                log.error("Камера: \(error.localizedDescription, privacy: .public)")
                if search == id { endSearch(); island.hide() }
            }
        }
        after(Self.patience) { [self] in
            guard self.search == id, self.camera != nil else { return }
            self.log.notice("Лицо не дождались: \(String(describing: self.gate?.state ?? .looking), privacy: .public)")
            self.giveUp()
        }
    }

    /// Поиск кончился без ответа. Если лицо в кадре было, попытка считается.
    private func giveUp() {
        if gate?.sawFace == true { policy.searchedInVain() }
        endSearch()
        island.hide()
    }

    private func take(_ f: FaceFrame, _ id: Int) {
        guard search == id, camera != nil, !typed else { return }
        let now = Self.now
        let was = gate?.state
        let s = gate?.add(f, at: now) ?? .looking
        if s != was { log.notice("Поиск: \(String(describing: s), privacy: .public), сходство \(self.gate?.verdict.average ?? 0)") }
        hint(s, now)
        switch s {
        case .open: enter()
        case .stranger, .photo:
            if badSince == nil { badSince = now }
            if now - badSince! >= Self.sure {
                policy.missed()
                log.notice("Не пустили: \(String(describing: s), privacy: .public), промахов \(self.policy.misses)")
                endSearch()
                island.finish(false)
            }
        default: badSince = nil
        }
    }

    /// Узнали, но живость не доказана — лицо в острове моргает само. Не с первого мига: многие моргнут и так.
    private func hint(_ s: FaceGate.State, _ now: Double) {
        switch s {
        case .waiting:
            if waitingSince == nil { waitingSince = now }
            if now - waitingSince! > 0.7 { island.waitForBlink(true) }
        // Глаза закрыты — это и есть моргание: подсказку не дёргаем.
        case .closed: break
        default:
            waitingSince = nil
            island.waitForBlink(false)
        }
    }

    private func endSearch() {
        search += 1
        camera?.stop()
        camera = nil
        gate = nil
        trigger?.searched(now: Self.now)
    }

    private func enter() {
        guard let secret = store.secret, FaceLock.isLocked, policy.allows(Date()) else { return }
        typed = true
        log.notice("Узнал, ввожу пароль")
        endSearch()
        island.finish(true)
        let stop = stop, log = log, id = lockID
        Task { [weak self] in
            let sent = await Task.detached(priority: .userInitiated) { () -> Bool in
                do { try FaceLock.type(secret, stop: stop); return true } catch {
                    log.error("Пароль не введён: \(String(describing: error), privacy: .public)")
                    return false
                }
            }.value
            guard let self, self.lockID == id, self.timer != nil else { return }
            // Не введён — это не «неверный пароль»: просто пробуем в следующий раз.
            guard sent else { self.typed = false; self.trigger?.searched(now: Self.now); return }
            self.sentAt = Self.now
            self.after(4) {
                guard self.lockID == id, self.timer != nil, self.typed, FaceLock.isLocked else { return }
                self.typed = false
                self.policy.passwordFailed()
                self.log.error("Пароль введён, а экран заперт")
            }
        }
    }

    private func after(_ s: Double, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in if self != nil { f() } }
    }
}
