import AppKit
import Core
import Observation

/// Поиск: кандидаты по правилам, размеры — параллельно (не больше 6 папок сразу). Готовые строки — по одной.
nonisolated enum Scanner {
    /// Меньше этого — шум: строку не показываем.
    static let minSize: Int64 = 256 * 1024

    static func run() -> AsyncStream<CleanItem> {
        AsyncStream { cont in
            let task = Task.detached(priority: .userInitiated) {
                let all = Rules.candidates()
                await withTaskGroup(of: CleanItem?.self) { g in
                    var next = 0
                    func add() {
                        guard next < all.count else { return }
                        let item = all[next]
                        next += 1
                        g.addTask {
                            guard !Task.isCancelled else { return nil }
                            var c = item
                            c.size = Sizer.size(of: c.urls)
                            return c.size >= minSize ? c : nil
                        }
                    }
                    for _ in 0..<6 { add() }
                    for await r in g {
                        if let r { cont.yield(r) }
                        add()
                    }
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

/// Раздел бокового меню.
enum CleanSection: Hashable {
    case overview
    case category(CleanCategory)
}

/// Состояние окна очистки.
@Observable final class CleanerModel {
    /// Какие разделы уже умеют искать.
    static let categories: [CleanCategory] = [.dev, .caches]

    var section: CleanSection = .overview
    private(set) var items: [CleanItem] = []
    var selected: Set<String> = []
    private(set) var scanning = false
    private(set) var cleaning = false
    /// Освобождено последней очисткой — для отсчёта цифрами.
    var freed: Int64?
    /// Приложения, которые надо закрыть перед очисткой (имена) — вопрос в окне.
    var askQuit: [String]?
    var message: String?
    /// Что сейчас летит в Корзину (стайка иконок) и номер полёта.
    private(set) var flying: [CleanItem] = []
    private(set) var flightID = 0
    /// Стайка долетела — Корзина подпрыгивает.
    private(set) var landed = 0
    private(set) var disk: (total: Int64, free: Int64) = (0, 0)
    private(set) var undoable: CleanRecord?

    @ObservationIgnored let journal = CleanJournal()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var names: [String: (name: String, icon: NSImage?)] = [:]
    @ObservationIgnored var log: (String) -> Void = { _ in }

    /// Сколько летит стайка: последняя иконка стартует с задержкой и тоже успевает.
    static let flightTime: TimeInterval = 0.95

    init() { undoable = journal.undoable }

    /// Строки, которые попросили больше не показывать (пути от «~»).
    static let excludedKey = ModuleDefaults(moduleID: "cleaner").key("excluded")
    static var excluded: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: excludedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: excludedKey) }
    }

    func hide(_ item: CleanItem) {
        Self.excluded.formUnion(item.urls.map { SafePaths.short($0.path) })
        items.removeAll { $0.id == item.id }
        selected.remove(item.id)
    }

    // MARK: Поиск

    func scan() {
        scanTask?.cancel()
        items = []
        selected = []
        scanning = true
        refreshDisk()
        let started = Date()
        scanTask = Task { [weak self] in
            let hidden = Self.excluded
            for await item in Scanner.run() {
                guard let self else { return }
                if item.urls.contains(where: { hidden.contains(SafePaths.short($0.path)) }) { continue }
                self.items.append(item)
                if item.safety == .safe { self.selected.insert(item.id) }
            }
            guard let self, !Task.isCancelled else { return }
            self.items.sort { $0.size > $1.size }
            self.scanning = false
            self.log("clean: найдено \(self.items.count), \(Bytes.text(self.total(self.items))) за \(String(format: "%.1f", Date().timeIntervalSince(started))) с")
        }
    }

    func stop() { scanTask?.cancel() }

    /// Самопроверка: показать только эти строки (тестовые папки), все выбраны.
    func debugShow(_ list: [CleanItem], section: CleanSection) {
        scanTask?.cancel()
        scanning = false
        items = list
        selected = Set(list.map(\.id))
        self.section = section
    }

    func refreshDisk() {
        let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        disk = (Int64(v?.volumeTotalCapacity ?? 0), v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    // MARK: Списки и суммы

    func items(in c: CleanCategory) -> [CleanItem] { items.filter { $0.category == c } }
    func total(_ list: [CleanItem]) -> Int64 { list.reduce(0) { $0 + $1.size } }
    func selectedTotal(_ list: [CleanItem]) -> Int64 { list.reduce(0) { selected.contains($1.id) ? $0 + $1.size : $0 } }
    var selectedItems: [CleanItem] { items.filter { selected.contains($0.id) } }

    func toggle(_ item: CleanItem) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    func setAll(_ list: [CleanItem], on: Bool) {
        for i in list { if on { selected.insert(i.id) } else { selected.remove(i.id) } }
    }

    /// Имя и значок приложения-владельца (по идентификатору); нет такого приложения — имя папки.
    func label(for item: CleanItem) -> (name: String, icon: NSImage?) {
        guard let id = item.bundleID, item.category == .caches else { return (item.title, nil) }
        if let n = names[id] { return n }
        var r: (String, NSImage?) = (item.title, nil)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            r = (FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                 NSWorkspace.shared.icon(forFile: url.path))
        }
        names[id] = r
        return r
    }

    // MARK: Очистка

    /// Запущенные приложения среди выбранного.
    private func runningApps(_ list: [CleanItem]) -> [NSRunningApplication] {
        let ids = Set(list.compactMap(\.bundleID))
        return ids.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .filter { $0 != NSRunningApplication.current }
    }

    /// Начать: если что-то из выбранного принадлежит запущенным приложениям — сначала вопрос.
    func clean() {
        guard !cleaning, !scanning, !selectedItems.isEmpty else { return }
        let running = runningApps(selectedItems)
        if running.isEmpty {
            Task { await perform(quit: false) }
        } else {
            askQuit = Array(Set(running.map { $0.localizedName ?? $0.bundleIdentifier ?? "?" })).sorted()
        }
    }

    /// quit: true — закрыть приложения и чистить их тоже; false — их строки пропустить.
    func perform(quit: Bool) async {
        askQuit = nil
        cleaning = true
        defer { cleaning = false }
        var list = selectedItems
        let running = runningApps(list)
        if quit, !running.isEmpty {
            for app in running { app.terminate() }
            // Ждём до 6 с; кто не закрылся — того пропускаем.
            for _ in 0..<30 where running.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        let still = Set(running.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier))
        let skipped = list.filter { $0.bundleID.map(still.contains) ?? false }
        list.removeAll { $0.bundleID.map(still.contains) ?? false }
        guard !list.isEmpty else {
            message = "Ничего не очищено: приложения не закрылись"
            return
        }
        let chosen = list
        let started = Date()
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            flying = chosen
            flightID += 1
        }
        let outcome = await Task.detached(priority: .userInitiated) { TrashMover.trash(chosen) }.value
        if animate {
            // Строки уходят, когда стайка долетела.
            let rest = Self.flightTime - Date().timeIntervalSince(started)
            if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
            flying = []
            landed += 1
        }
        journal.add(CleanRecord(date: Date(), entries: outcome.moved, undone: false))
        undoable = journal.undoable
        let movedPaths = Set(outcome.moved.map { SafePaths.expand($0.original) })
        let gone = Set(chosen.filter { $0.urls.allSatisfy { movedPaths.contains($0.resolvingSymlinksInPath().path) || movedPaths.contains($0.path) } }.map(\.id))
        items.removeAll { gone.contains($0.id) }
        selected.subtract(gone)
        freed = outcome.freed
        refreshDisk()
        var notes: [String] = []
        if !skipped.isEmpty { notes.append("пропущено открытых приложений: \(Set(skipped.compactMap(\.bundleID)).count)") }
        if !outcome.failed.isEmpty { notes.append("не удалось переместить: \(outcome.failed.count)") }
        message = notes.isEmpty ? nil : notes.joined(separator: ", ").capitalizedFirst
        log("clean: в Корзину \(outcome.moved.count), \(Bytes.text(outcome.freed)); ошибок \(outcome.failed.count)")
        for f in outcome.failed.prefix(5) { log("clean: не вышло \(f.path) — \(f.why)") }
    }

    /// Вернуть всё из последней очистки.
    func undo() async {
        guard let r = journal.undoable else { return }
        cleaning = true
        let outcome = await Task.detached(priority: .userInitiated) { TrashMover.restore(r) }.value
        journal.markLastUndone()
        undoable = journal.undoable
        cleaning = false
        message = outcome.failed.isEmpty ? "Возвращено из Корзины: \(Bytes.text(outcome.freed))"
            : "Возвращено \(outcome.moved.count) из \(r.entries.count) — остальное уже не в Корзине"
        log("clean: отмена — вернули \(outcome.moved.count) из \(r.entries.count)")
        scan()
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
