import Core
import Foundation
import Observation
import os

/// Записанные лица, пароль и тумблеры защиты. На диске зашифрованы одним куском (`FaceVault`): подменить лицо,
/// не потеряв пароль, нельзя. Открываются сами при запуске и живут в памяти, пока включён модуль.
@Observable final class FaceStore {
    nonisolated deinit {}
    enum State: Equatable { case empty, locked(Int), open }

    private(set) var state: State
    private(set) var looks: [FaceLook] = []
    /// «Требовать внимание».
    private(set) var attention = true
    /// «Разблокировать Mac»: пароль записан.
    private(set) var unlocks = false
    /// Идёт запрос Touch ID или открывается файл.
    private(set) var asking = false
    var problem: String?
    /// Что-то открыли, закрыли или сменили.
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private var password: Data?
    /// Меняется при каждом запирании: ответ Touch ID, пришедший после него, уже не нужен.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private let vault: FaceVault
    @ObservationIgnored private let log = Log.logger("faceunlock")

    init(vault: FaceVault = .standard) {
        self.vault = vault
        state = .empty
        readHeader()
    }

    /// То, что видно, не открывая файл.
    private func readHeader() {
        guard vault.exists else { state = .empty; attention = true; unlocks = false; return }
        // Файл есть, но не читается — всё равно «закрыт»: при открытии скажем, что с ним.
        let f = try? vault.read()
        let n = f?.looks ?? 1
        state = n == 0 ? .empty : .locked(n)
        attention = f?.attention ?? true
        unlocks = f?.unlocks ?? false
    }

    /// Лицо записано. Открыто, но пусто — это «ещё не записали».
    var hasFace: Bool { state == .open ? !looks.isEmpty : state != .empty }

    /// Открыть, если ещё закрыто; Touch ID не спрашивает. false — не вышло (причина в `problem`).
    /// `reason` нужен только файлу старой версии.
    func unlock(_ reason: String) async -> Bool { state == .open ? true : await open(reason, ask: false) }

    /// Спросить Touch ID, даже если открыто. Для всего, что ослабляет защиту: иначе любой, кто сел за
    /// незапертый Mac, добавил бы своё лицо.
    func confirm(_ reason: String) async -> Bool { await open(reason, ask: true) }

    private func open(_ reason: String, ask: Bool) async -> Bool {
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        problem = nil
        let was = epoch
        do {
            // Старый файл спросит Touch ID сам: дважды не просим.
            if ask, vault.asksNothing { try await vault.confirm(reason: reason) }
            guard was == epoch else { return false }
            if state == .open { return true }
            let p = try await vault.open(reason: reason)
            guard was == epoch else { return false }
            looks = p.looks
            attention = p.attention ?? true
            password = p.password
            unlocks = p.password != nil
            state = .open
            log.notice("Лица открыты: \(self.looks.count)")
            onChange()
            return true
        } catch FaceVault.Failure.cancelled {
            return false
        } catch FaceVault.Failure.noEnclave {
            problem = String(localized: "На этом Mac нет Secure Enclave, без него лицо не сохранить безопасно.")
        } catch FaceVault.Failure.auth(let text) {
            problem = text
        } catch {
            problem = String(localized: "Записанное лицо не открывается на этом Mac. Удали данные и запиши его заново.")
        }
        log.error("Лица не открылись")
        return false
    }

    func lock() {
        epoch += 1
        looks = []
        password = nil
        readHeader()
        onChange()
    }

    /// Пароль для экрана блокировки. Есть, только пока открыто и записано хотя бы одно включённое лицо.
    var secret: Data? { state == .open && looks.contains(where: \.enabled) ? password : nil }

    // MARK: Изменения

    func setAttention(_ on: Bool) async {
        guard on ? await unlock(String(localized: "изменить защиту")) : await confirm(String(localized: "изменить защиту")) else { return }
        save(attention: on)
    }

    /// Записать пароль: вызывающий уже спросил Touch ID и проверил пароль у системы.
    func setPassword(_ p: Data?) { save(password: .some(p)) }

    /// Выключить разблокировку: пароль стирается. Защиту это не ослабляет, поэтому без Touch ID.
    func forgetPassword() async {
        guard await unlock(String(localized: "изменить защиту")) else { return }
        setPassword(nil)
    }

    /// Камеры, которыми записывали включённые облики.
    var cameras: Set<String> { Set(looks.filter(\.enabled).compactMap(\.camera)) }

    func add(_ prints: [FacePrint], eyes: Double?, camera: String?) {
        let name = looks.isEmpty ? String(localized: "Основной") : String(localized: "Облик \(looks.count + 1)")
        change { $0.append(FaceLook(name: name, prints: prints, eyes: eyes, camera: camera)) }
    }

    /// Записать облик заново: имя и тумблер остаются.
    func replace(_ id: UUID, _ prints: [FacePrint], eyes: Double?, camera: String?) {
        edit(id) { $0.prints = prints; $0.eyes = eyes; $0.camera = camera; $0.created = Date() }
    }

    /// Включить облик — всё равно что добавить: только с Touch ID.
    func setEnabled(_ id: UUID, _ on: Bool) async {
        if on { guard await confirm(String(localized: "изменить защиту")) else { return } }
        edit(id) { $0.enabled = on }
    }

    func rename(_ id: UUID, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        edit(id) { $0.name = String(n.prefix(40)) }
    }

    func remove(_ id: UUID) {
        // Последний облик — удаляем весь файл вместе с ключом и паролем.
        if looks.count == 1, looks.first?.id == id { eraseAll() } else { change { $0.removeAll { $0.id == id } } }
    }

    func eraseAll() {
        do {
            try vault.erase()
            looks = []
            password = nil
            attention = true
            unlocks = false
            state = .empty
            problem = nil
            log.notice("Данные лица удалены")
        } catch {
            problem = String(localized: "Не удалось удалить данные: \(error.localizedDescription)")
        }
        onChange()
    }

    private func edit(_ id: UUID, _ f: (inout FaceLook) -> Void) {
        change { all in if let i = all.firstIndex(where: { $0.id == id }) { f(&all[i]) } }
    }

    private func change(_ f: (inout [FaceLook]) -> Void) {
        var next = looks
        f(&next)
        save(looks: next)
    }

    /// Сначала на диск, потом в память: показываем только то, что сохранилось.
    private func save(looks l: [FaceLook]? = nil, attention a: Bool? = nil, password p: Data?? = .none) {
        // На запертом экране защиту не меняем: запись лица могла остаться открытой.
        guard state == .open, !FaceLock.isLocked else { return }
        let next = FaceVault.Payload(looks: l ?? looks, attention: a ?? attention, password: p ?? password)
        do {
            try vault.save(next)
            looks = next.looks
            attention = next.attention ?? true
            password = next.password
            unlocks = next.password != nil
            problem = nil
        } catch {
            problem = String(localized: "Не удалось сохранить: \(error.localizedDescription)")
            log.error("Лица не сохранились: \(error.localizedDescription, privacy: .public)")
        }
        onChange()
    }
}
