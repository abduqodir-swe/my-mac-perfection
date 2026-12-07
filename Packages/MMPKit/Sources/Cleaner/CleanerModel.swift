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
                let all = Rules.candidates() + Simulators.items()
                await withTaskGroup(of: CleanItem?.self) { g in
                    var next = 0
                    func add() {
                        guard next < all.count else { return }
                        let item = all[next]
                        next += 1
                        g.addTask {
                            guard !Task.isCancelled else { return nil }
                            var c = item
                            if c.size == 0 { c.size = Sizer.size(of: c.urls) }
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
    case apps
    case updates
    case brew
}

/// Состояние окна очистки.
@Observable final class CleanerModel {
    /// Какие разделы уже умеют искать.
    static let categories: [CleanCategory] = [.dev, .caches, .large, .duplicates]

    /// Файлы пользователя ищутся, только когда открыли их раздел: тогда же macOS спросит доступ к папкам.
    enum FilesState { case idle, scanning, done }

    var section: CleanSection = .overview {
        didSet {
            if case let .category(c) = section, c == .large || c == .duplicates, filesState == .idle { scanFiles() }
        }
    }
    private(set) var filesState: FilesState = .idle
    /// Папки, куда macOS не пустила (имена по-русски).
    private(set) var denied: [String] = []
    /// Порог «больших» файлов.
    var largeMin: Int64 = CleanerModel.savedLargeMin {
        didSet {
            UserDefaults.standard.set(largeMin, forKey: Self.largeMinKey)
            rebuildLarge()
        }
    }
    static let largeMinKey = ModuleDefaults(moduleID: "cleaner").key("largeMin")
    static var savedLargeMin: Int64 {
        let v = UserDefaults.standard.object(forKey: largeMinKey) as? Int64 ?? 0
        return v > 0 ? v : 100 * 1_000_000
    }
    static let largeChoices: [Int64] = [50, 100, 250, 500, 1000].map { $0 * 1_000_000 }
    private(set) var items: [CleanItem] = []
    var selected: Set<String> = []
    private(set) var scanning = false
    private(set) var cleaning = false
    /// Освобождено последней очисткой — для отсчёта цифрами.
    var freed: Int64?
    /// Приложения, которые надо закрыть перед очисткой (имена) — вопрос в окне.
    var askQuit: [String]?
    /// Выбранное, что удалится насовсем (симуляторы), — вопрос перед очисткой.
    var askPermanent: [String]?
    /// О каких строках (id) спросили и какие подтвердили: подтверждение действует только для них
    /// и только до конца этой очистки (отмена, новый поиск — сброс).
    @ObservationIgnored private var permanentAsked: Set<String> = []
    @ObservationIgnored private var permanentConfirmed: Set<String> = []

    func confirmPermanent() {
        askPermanent = nil
        permanentConfirmed = permanentAsked
        clean()
    }
    var message: String?
    /// Сообщение — о проблеме (жёлтым), а не просто итог.
    var messageIsWarning = false
    /// Что сейчас летит в Корзину (стайка иконок) и номер полёта.
    private(set) var flying: [CleanItem] = []
    private(set) var flightID = 0
    /// Стайка долетела — Корзина подпрыгивает.
    private(set) var landed = 0
    private(set) var disk: (total: Int64, free: Int64) = (0, 0)
    private(set) var undoable: CleanRecord?

    @ObservationIgnored let journal = CleanJournal()
    /// Раздел «Приложения».
    let apps = AppsModel()
    let updates = UpdatesModel()
    let brew = BrewModel()
    /// Вопрос «закрыть?» задан для удаления приложения, а не для очистки.
    @ObservationIgnored private var quitForUninstall = false
    /// Удаляем это приложение сами — наблюдатель не должен предлагать «дочистить».
    @ObservationIgnored var onUninstall: (String) -> Void = { _ in }
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var filesTask: Task<Void, Never>?
    @ObservationIgnored private var files: [FileScan.Found] = []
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
        permanentConfirmed = []
        scanning = true
        if filesState != .idle { scanFiles() }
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

    func stop() {
        scanTask?.cancel()
        filesTask?.cancel()
    }

    /// Большие файлы и дубликаты: обход папок пользователя, потом хеши. В лог — только числа, без имён файлов.
    func scanFiles() {
        filesTask?.cancel()
        filesState = .scanning
        items.removeAll { $0.isUserFile }
        let started = Date()
        filesTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { FileScan.walk() }.value
            guard let self, !Task.isCancelled else { return }
            self.files = found.files
            self.denied = found.denied.map(Self.folderName)
            self.rebuildLarge()
            let groups = await Task.detached(priority: .utility) { await FileScan.duplicates(found.files) }.value
            guard !Task.isCancelled else { return }
            let hidden = Self.excluded
            let dups = groups.map { g -> CleanItem in
                let urls = g.map(\.url)
                return FileScan.duplicateItem(urls, keep: FileScan.keeper(urls), size: g[0].allocated, stamps: FileScan.stamps(g))
            }.filter { !$0.urls.contains(where: { hidden.contains(SafePaths.short($0.path)) }) }
            self.items.removeAll { $0.category == .duplicates }
            self.items += dups
            self.filesState = .done
            self.log("clean: файлов от 1 МБ \(found.files.count), больших \(self.items(in: .large).count), групп дублей \(dups.count), нет доступа \(found.denied.count) за \(String(format: "%.1f", Date().timeIntervalSince(started))) с")
        }
    }

    /// Новое окно — файлы пользователя ищутся заново, когда откроют их раздел.
    func resetFiles() {
        filesTask?.cancel()
        filesState = .idle
        files = []
        denied = []
        items.removeAll { $0.isUserFile }
        section = .overview
    }

    private func rebuildLarge() {
        let hidden = Self.excluded
        let old = Set(items(in: .large).map(\.id))
        items.removeAll { $0.category == .large }
        selected.subtract(old)
        items += FileScan.large(files, min: largeMin).filter { !hidden.contains(SafePaths.short($0.urls[0].path)) }
    }

    /// Оставить эту копию, остальные — в Корзину.
    func keep(_ item: CleanItem, _ url: URL) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        let each = item.urls.isEmpty ? 0 : item.size / Int64(item.urls.count)
        let was = selected.remove(item.id) != nil
        let new = FileScan.duplicateItem(item.copies, keep: url, size: each, stamps: item.stamps)
        items[i] = new
        if was { selected.insert(new.id) }
    }

    func isScanning(_ c: CleanCategory) -> Bool {
        c == .large || c == .duplicates ? filesState == .scanning : scanning
    }

    static func folderName(_ root: String) -> String {
        ["Desktop": String(localized: "Рабочий стол"), "Documents": String(localized: "Документы"), "Downloads": String(localized: "Загрузки"),
         "Movies": String(localized: "Фильмы"), "Music": String(localized: "Музыка"), "Pictures": String(localized: "Изображения")][root] ?? root
    }

    /// Самопроверка: показать только эти строки (тестовые папки), все выбраны.
    func debugShow(_ list: [CleanItem], section: CleanSection) {
        scanTask?.cancel()
        filesTask?.cancel()
        scanning = false
        // Иначе открытие раздела запустит настоящий обход папок пользователя.
        filesState = .done
        items = list
        selected = Set(list.map(\.id))
        self.section = section
    }

    func refreshUndo() { undoable = journal.undoable }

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
        if item.isUserFile, let f = item.copies.first ?? item.urls.first {
            if let n = names[f.path] { return n }
            let r = (item.title, Optional(NSWorkspace.shared.icon(forFile: f.path)))
            names[f.path] = r
            return r
        }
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
        // Насовсем (симуляторы) — сначала отдельный вопрос.
        let permanent = selectedItems.filter { $0.action.isPermanent }
        let ids = Set(permanent.map(\.id))
        if !ids.isEmpty, !ids.isSubset(of: permanentConfirmed) {
            permanentConfirmed = []
            permanentAsked = ids
            askPermanent = permanent.map(\.title)
            return
        }
        let running = runningApps(selectedItems)
        if running.isEmpty {
            Task { await perform(quit: false) }
        } else {
            askQuit = Array(Set(running.map { $0.localizedName ?? $0.bundleIdentifier ?? "?" })).sorted()
        }
    }

    /// Ответ на «Закрыть приложения?»: true — закрыть, false — без них, nil — отмена.
    func answerQuit(_ quit: Bool?) {
        let forUninstall = quitForUninstall
        quitForUninstall = false
        askQuit = nil
        guard let quit else {
            permanentConfirmed = []
            return
        }
        Task { forUninstall ? await performUninstall(quit: quit) : await perform(quit: quit) }
    }

    // MARK: Удаление приложения

    func uninstall() {
        guard !cleaning, let app = apps.selected, !apps.chosenLeftovers.isEmpty else { return }
        // Вторая копия с тем же идентификатором появилась после выбора: хвосты общие с ней — снять отметки и предупредить.
        if apps.otherCopy == nil, let other = Leftovers.otherCopy(app.bundleID, except: app.url) {
            apps.foundOtherCopy(other)
            message = String(localized: "Есть ещё одна копия \(app.name): хвосты не отмечены")
            messageIsWarning = true
            log("clean: удаление — есть вторая копия, хвосты сняты")
            return
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
        if running.isEmpty {
            Task { await performUninstall(quit: false) }
        } else {
            quitForUninstall = true
            askQuit = [running.first?.localizedName ?? app.name]
        }
    }

    func performUninstall(quit: Bool) async {
        guard let app = apps.selected else { return }
        let list = apps.chosenLeftovers
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
        if !running.isEmpty {
            guard quit else {
                message = String(localized: "Сначала закрой \(app.name)")
                messageIsWarning = true
                return
            }
            for r in running { r.terminate() }
            for _ in 0..<30 where running.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(200)) }
            if running.contains(where: { !$0.isTerminated }) {
                message = String(localized: "\(app.name) не закрылось, ничего не удалено")
                messageIsWarning = true
                return
            }
        }
        cleaning = true
        defer { cleaning = false }
        freed = nil
        message = nil
        let started = Date()
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            flying = list.map { CleanItem(category: .caches, title: app.name, reason: "", safety: .safe, urls: [], bundleID: app.bundleID, key: $0.id) }
            flightID += 1
        }
        onUninstall(app.bundleID)
        var out = await Task.detached(priority: .userInitiated) { Uninstall.run(list, app: app) }.value
        // Чужое пользователю (/Library, приложения из App Store) перемещает NSWorkspace — macOS спросит пароль.
        if !out.admin.isEmpty {
            do {
                let map = try await NSWorkspace.shared.recycle(out.admin)
                for (from, to) in map {
                    out.trash.moved.append(.init(original: SafePaths.short(from.path), trashed: SafePaths.short(to.path),
                                                 size: list.first { $0.url.path == from.path }?.size ?? 0))
                }
            } catch {
                out.trash.failed += out.admin.map { ($0.path, error.localizedDescription) }
            }
        }
        if animate {
            let rest = Self.flightTime - Date().timeIntervalSince(started)
            if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
            flying = []
            landed += 1
        }
        journal.add(CleanRecord(date: Date(), entries: out.trash.moved, undone: false))
        undoable = journal.undoable
        let appPath = app.url.resolvingSymlinksInPath().path
        let removedApp = out.trash.moved.contains { SafePaths.expand($0.original) == appPath }
        apps.finished(removedApp: removedApp)
        freed = out.trash.freed > 0 ? out.trash.freed : nil
        if !out.trash.failed.isEmpty {
            message = String(localized: "Не удалось убрать: \(out.trash.failed.count)")
            messageIsWarning = true
        } else {
            message = removedApp ? String(localized: "\(app.name) удалено") : nil
            messageIsWarning = false
        }
        log("clean: удаление приложения — в Корзину \(out.trash.moved.count), ошибок \(out.trash.failed.count), приложение ушло \(removedApp)")
    }

    /// quit: true — закрыть приложения и чистить их тоже; false — их строки пропустить.
    func perform(quit: Bool) async {
        askQuit = nil
        cleaning = true
        let confirmed = permanentConfirmed
        defer {
            cleaning = false
            permanentConfirmed = []
        }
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
            message = String(localized: "Ничего не очищено: приложения не закрылись")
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
        // Насовсем — только то, что подтвердили именно сейчас.
        let sims = chosen.filter { $0.action.isPermanent && confirmed.contains($0.id) }
        let simOut: (deleted: [CleanItem], failed: [(String, String)]) = sims.isEmpty ? ([], [])
            : await Task.detached(priority: .userInitiated) { Simulators.delete(sims) }.value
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
        let simGone = Set(simOut.deleted.map(\.id))
        items.removeAll { gone.contains($0.id) || simGone.contains($0.id) }
        selected.subtract(gone.union(simGone))
        freed = outcome.freed > 0 ? outcome.freed : nil
        refreshDisk()
        var notes: [String] = []
        if !skipped.isEmpty {
            let openCount = Set(skipped.compactMap(\.bundleID)).count
            notes.append(String(localized: "пропущено открытых приложений: \(openCount)"))
        }
        if !outcome.failed.isEmpty { notes.append(String(localized: "не удалось переместить: \(outcome.failed.count)")) }
        if !simOut.deleted.isEmpty {
            let size = Bytes.text(simOut.deleted.reduce(0) { $0 + $1.size })
            notes.append(String(localized: "удалено насовсем: \(simOut.deleted.count), \(size)"))
        }
        if !simOut.failed.isEmpty {
            let why = simOut.failed.map(\.1).joined(separator: "; ")
            notes.append(String(localized: "симуляторы не удалены: \(why)"))
        }
        message = notes.isEmpty ? nil : notes.joined(separator: ", ").capitalizedFirst
        messageIsWarning = !skipped.isEmpty || !outcome.failed.isEmpty || !simOut.failed.isEmpty
        log("clean: в Корзину \(outcome.moved.count), \(Bytes.text(outcome.freed)); ошибок \(outcome.failed.count); насовсем \(simOut.deleted.count), не вышло \(simOut.failed.count)")
        for f in outcome.failed.prefix(5) { log("clean: не вышло \(f.path) — \(f.why)") }
    }

    /// Вернуть всё из последней очистки.
    func undo() async {
        guard let r = journal.undoable else { return }
        cleaning = true
        let outcome = await Task.detached(priority: .userInitiated) { TrashMover.restore(r) }.value
        // Отменённой запись становится, только если вернулось всё. Иначе в ней остаётся то, что ещё лежит
        // в Корзине, — возврат можно повторить.
        let failed = Set(outcome.failed.map(\.path))
        let retry = r.entries.filter { failed.contains($0.original) && FileManager.default.fileExists(atPath: SafePaths.expand($0.trashed)) }
        journal.finishUndo(r, remaining: retry)
        undoable = journal.undoable
        cleaning = false
        if outcome.failed.isEmpty {
            message = String(localized: "Возвращено из Корзины: \(Bytes.text(outcome.freed))")
            messageIsWarning = false
        } else {
            var reasons: [String] = []
            for f in outcome.failed where !reasons.contains(f.why) { reasons.append(f.why) }
            let why = reasons.joined(separator: "; ")
            message = String(localized: "Возвращено \(outcome.moved.count) из \(r.entries.count): \(why)")
            messageIsWarning = true
        }
        log("clean: отмена — вернули \(outcome.moved.count) из \(r.entries.count)")
        scan()
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
