import Core
import Foundation
import Observation
import os

/// Записанные лица. На диске зашифрованы (`FaceVault`); открываются по Touch ID один раз и живут в памяти,
/// пока включён модуль.
@Observable final class FaceStore {
    enum State: Equatable { case empty, locked(Int), open }

    private(set) var state: State
    private(set) var looks: [FaceLook] = []
    /// «Требовать внимание».
    private(set) var attention = true
    /// Идёт запрос Touch ID.
    private(set) var asking = false
    var problem: String?

    @ObservationIgnored private let vault: FaceVault
    @ObservationIgnored private let log = Log.logger("faceunlock")

    init(vault: FaceVault = .standard) {
        self.vault = vault
        state = Self.closed(vault)
        attention = Self.attention(vault)
    }

    private static func attention(_ v: FaceVault) -> Bool { (try? v.read())?.attention ?? true }

    private static func closed(_ v: FaceVault) -> State {
        guard v.exists else { return .empty }
        // Файл есть, но не читается — всё равно «закрыт»: при открытии скажем, что с ним.
        let n = v.count ?? 1
        return n == 0 ? .empty : .locked(n)
    }

    /// Есть с кем сравнивать.
    var canTest: Bool { state != .empty }

    /// Открыть, если ещё закрыто. false — пользователь отказался или не вышло (причина в `problem`).
    func unlock(_ reason: String) async -> Bool {
        if state == .open { return true }
        guard !asking else { return false }
        asking = true
        defer { asking = false }
        problem = nil
        do {
            let p = try await vault.open(reason: reason)
            looks = p.looks
            attention = p.attention ?? true
            state = .open
            log.notice("Лица открыты: \(self.looks.count)")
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
        looks = []
        state = Self.closed(vault)
        attention = Self.attention(vault)
    }

    /// Переключатель защиты хранится вместе с лицом: сменить его может только хозяин.
    func setAttention(_ on: Bool) async {
        guard await unlock(String(localized: "изменить защиту")) else { return }
        save(looks, attention: on)
    }

    func add(_ prints: [FacePrint], eyes: Double?) {
        let name = looks.isEmpty ? String(localized: "Основной") : String(localized: "Облик \(looks.count + 1)")
        change { $0.append(FaceLook(name: name, prints: prints, eyes: eyes)) }
    }

    /// Записать облик заново: имя и тумблер остаются.
    func replace(_ id: UUID, _ prints: [FacePrint], eyes: Double?) { edit(id) { $0.prints = prints; $0.eyes = eyes; $0.created = Date() } }

    func setEnabled(_ id: UUID, _ on: Bool) { edit(id) { $0.enabled = on } }

    func rename(_ id: UUID, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        edit(id) { $0.name = String(n.prefix(40)) }
    }

    func remove(_ id: UUID) {
        // Последний облик — удаляем весь файл вместе с ключом.
        if looks.count == 1, looks.first?.id == id { eraseAll() } else { change { $0.removeAll { $0.id == id } } }
    }

    func eraseAll() {
        do {
            try vault.erase()
            looks = []
            attention = true
            state = .empty
            problem = nil
            log.notice("Данные лица удалены")
        } catch {
            problem = String(localized: "Не удалось удалить данные: \(error.localizedDescription)")
        }
    }

    private func edit(_ id: UUID, _ f: (inout FaceLook) -> Void) {
        change { all in if let i = all.firstIndex(where: { $0.id == id }) { f(&all[i]) } }
    }

    /// Сначала на диск, потом в память: показываем только то, что сохранилось.
    private func change(_ f: (inout [FaceLook]) -> Void) {
        var next = looks
        f(&next)
        save(next, attention: attention)
    }

    private func save(_ next: [FaceLook], attention on: Bool) {
        guard state == .open else { return }
        do {
            try vault.save(.init(looks: next, attention: on))
            looks = next
            attention = on
            problem = nil
        } catch {
            problem = String(localized: "Не удалось сохранить: \(error.localizedDescription)")
            log.error("Лица не сохранились: \(error.localizedDescription, privacy: .public)")
        }
    }
}
