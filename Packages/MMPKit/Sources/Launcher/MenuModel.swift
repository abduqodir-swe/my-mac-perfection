import AppKit
import Core
import Observation
import SwiftUI

/// Вид меню (выбор в настройках).
enum MenuStyle: String, CaseIterable, Identifiable {
    case classic, glass, recent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: String(localized: "Классический")
        case .glass: String(localized: "Стеклянная панель")
        case .recent: String(localized: "Сетка и недавние")
        }
    }
}

/// Состояние меню приложений.
@Observable final class MenuModel {
    nonisolated deinit {}
    static let styleKey = ModuleDefaults(moduleID: "launcher").key("style")
    var style: MenuStyle = MenuStyle(rawValue: UserDefaults.standard.string(forKey: MenuModel.styleKey) ?? "") ?? .classic

    private(set) var apps: [String: MenuApp] = [:]
    /// Когда открывали — отдельно от списка: запуск приложения не должен перерисовывать все значки.
    private(set) var lastUsed: [String: Date] = [:]
    /// Запущены с прошлого обхода — дату открытия этих перечитать при следующем показе.
    @ObservationIgnored private var staleUsed: Set<String> = []
    private(set) var layout = MenuLayout.load()

    func reloadLayout() {
        layout = MenuLayout.load()
        reload()
    }
    var page = 0
    var query = ""
    var openFolderID: String?
    /// Открытая папка — всегда свежая из раскладки (её переименовали или из неё достали).
    var openFolder: MenuFolder? {
        get {
            guard let id = openFolderID else { return nil }
            for e in layout.flat { if case let .folder(f) = e, f.id == id { return f } }
            return nil
        }
        set { openFolderID = newValue?.id }
    }
    /// Перетаскивание значка: что тащат, где курсор, куда встанет, на какой значок «собирают папку».
    struct Drag {
        var entry: MenuEntry
        var point: CGPoint
        var target: Int?
        var combine: String?
    }
    var drag: Drag?
    /// Где сетка текущей страницы (в координатах окна меню).
    var gridFrame: CGRect = .zero
    @ObservationIgnored private var dwell: Task<Void, Never>?
    @ObservationIgnored private var pendingCombine: String?
    @ObservationIgnored private var reorderDwell: Task<Void, Never>?
    @ObservationIgnored private var pendingTarget: Int?
    @ObservationIgnored private var edgeTask: Task<Void, Never>?
    /// 0 — закрыто, 1 — открыто; между — во время жеста или анимации.
    var reveal: Double = 0
    /// Сколько раз меню открывали: страницы строятся заново только ближние.
    var opens = 0
    /// Приложение, которое запускают (оно «выпрыгивает»).
    var launching: String?
    var size: CGSize = CGSize(width: 1440, height: 900)
    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var log: (String) -> Void = { _ in }

    // MARK: Сетка

    /// Колонки и строки — от вида и размера экрана (как в старом меню: 7 × 5 на большом экране).
    var grid: (cols: Int, rows: Int) {
        switch style {
        case .classic: return (size.width >= 1400 ? 7 : 6, size.height >= 820 ? 5 : 4)
        case .recent: return (size.width >= 1400 ? 7 : 6, 4)
        case .glass: return (6, 4)
        }
    }

    var perPage: Int { grid.cols * grid.rows }

    // MARK: Данные

    /// Обход папок уже завершался хотя бы раз: в `apps` настоящий список (пустой — значит «ещё не знаем»).
    @ObservationIgnored private var scanned = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    /// Раскладка по уже известному списку (кеш). Папки заново не обходим: их изменения ловит наблюдатель папок;
    /// перечитываем только даты открытия приложений, запущенных с прошлого раза.
    func reload() {
        guard scanned else { refresh(); return }
        apply(Array(apps.values))
        refreshUsed()
    }

    /// Обойти папки с приложениями в фоне и обновить список и раскладку. Предыдущий незаконченный обход не нужен.
    func refresh() {
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            let (list, used) = await Task.detached(priority: .utility) { () -> ([MenuApp], [String: Date]) in
                let list = AppIndex.scan()
                return (list, AppIndex.lastUsed(list.map { (id: $0.id, url: $0.url) }))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.scanned = true
            self.staleUsed = []
            if used != self.lastUsed { self.lastUsed = used }
            self.apply(list)
        }
    }

    /// Запустили или открыли приложение (откуда угодно): его дата открытия поменяется — перечитаем при показе меню.
    func noteLaunched(bundleID: String?, path: String?) {
        guard scanned else { return }
        if let path, let a = apps.values.first(where: { $0.realPath == path }) { staleUsed.insert(a.id) }
        else if let bundleID, apps[bundleID] != nil { staleUsed.insert(bundleID) }
    }

    private func refreshUsed() {
        staleUsed = staleUsed.filter { apps[$0] != nil }
        guard !staleUsed.isEmpty else { return }
        let pairs: [(id: String, url: URL)] = staleUsed.compactMap { id in apps[id].map { (id: id, url: $0.url) } }
        Task { [weak self] in
            let fresh = await Task.detached(priority: .utility) { AppIndex.lastUsed(pairs) }.value
            guard let self else { return }
            var u = self.lastUsed
            // Spotlight мог ещё не записать новую дату — такие остаются в очереди до следующего показа.
            for (id, d) in fresh where u[id] != d {
                u[id] = d
                self.staleUsed.remove(id)
            }
            if u != self.lastUsed { self.lastUsed = u }
        }
    }

    /// Принять список приложений: сверить раскладку; ничего не изменилось — не трогаем ни вид, ни файл.
    private func apply(_ list: [MenuApp]) {
        let new = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if new != apps { apps = new }
        var l = layout
        l.reconcile(with: list, perPage: perPage)
        l.reflow(perPage: perPage)
        if l != layout {
            layout = l
            l.save()
        } else if !FileManager.default.fileExists(atPath: MenuLayout.file.path) {
            l.save()
        }
        page = min(page, max(layout.pages.count - 1, 0))
        log("menu: приложений \(list.count), страниц \(layout.pages.count)")
    }

    var pages: [[MenuEntry]] { layout.pages }

    /// Что показывать: во время перетаскивания — раскладка с «дыркой» там, куда значок встанет.
    var shownPages: [[MenuEntry]] {
        guard let d = drag, let t = d.target, d.combine == nil else { return layout.pages }
        var f = layout.flat
        f.removeAll { $0.id == d.entry.id }
        f.insert(d.entry, at: min(t, f.count))
        return stride(from: 0, to: f.count, by: perPage).map { Array(f[$0..<min($0 + perPage, f.count)]) }
    }

    func app(_ id: String) -> MenuApp? { apps[id] }

    func icon(_ id: String) -> NSImage {
        if let i = icons[id] { return i }
        // Список приложений ещё не загружен — пустой значок не запоминаем (иначе он останется пустым навсегда).
        guard let app = apps[id] else { return NSImage() }
        let i = NSWorkspace.shared.icon(forFile: app.url.path)
        icons[id] = i
        return i
    }

    /// Поиск: начало имени важнее середины, потом — недавно открытые.
    var results: [MenuApp] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return apps.values.filter { !layout.hidden.contains($0.id) && $0.name.localizedCaseInsensitiveContains(q) }
            .sorted { a, b in
                let pa = a.name.lowercased().hasPrefix(q.lowercased()), pb = b.name.lowercased().hasPrefix(q.lowercased())
                if pa != pb { return pa }
                return (lastUsed[a.id] ?? .distantPast) > (lastUsed[b.id] ?? .distantPast)
            }
    }

    var recent: [MenuApp] {
        apps.values.compactMap { a in lastUsed[a.id].map { (a, $0) } }
            .filter { !layout.hidden.contains($0.0.id) }
            .sorted { $0.1 > $1.1 }.prefix(grid.cols).map { $0.0 }
    }

    // MARK: Действия

    func launch(_ id: String) {
        guard let a = apps[id] else { return }
        // Уже запущенное приложение не даёт события запуска, а дата открытия всё равно обновится.
        staleUsed.insert(id)
        launching = id
        NSWorkspace.shared.openApplication(at: a.url, configuration: NSWorkspace.OpenConfiguration())
        log("menu: открыто \(a.name)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.onClose() }
    }

    func hide(_ id: String) {
        layout.hide(id, perPage: perPage)
        layout.save()
    }

    func unhideAll() {
        layout.hidden = []
        reload()
    }

    func renameFolder(_ id: String, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        layout.renameFolder(id, n)
        layout.save()
    }

    func takeOut(_ appID: String, from folderID: String) {
        layout.takeOut(appID, from: folderID, perPage: perPage)
        layout.save()
        if openFolder == nil { openFolderID = nil }
    }

    // MARK: Перетаскивание

    /// Размер значка на странице (как в сетке).
    var iconSize: CGFloat {
        min(gridFrame.width / CGFloat(max(grid.cols, 1)) * 0.58, style == .glass ? 84 : 108)
    }

    /// Тащат значок: над серединой другого значка подольше — соберётся папка; между значками — они расступаются;
    /// у края — листается страница.
    func dragChanged(_ entry: MenuEntry, _ point: CGPoint) {
        if drag == nil { drag = Drag(entry: entry, point: point) }
        drag?.point = point
        let g = gridFrame
        guard g.width > 0 else { return }
        // Край — листать (с задержкой, чтобы не перелистнуть случайно).
        if point.x < g.minX + 36 || point.x > g.maxX - 36 {
            if edgeTask == nil {
                let dir = point.x < g.minX + 36 ? -1 : 1
                edgeTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(550))
                    guard let self, !Task.isCancelled, self.drag != nil else { return }
                    withAnimation(.spring(duration: 0.4)) { self.turn(dir) }
                    self.edgeTask = nil
                }
            }
        } else {
            edgeTask?.cancel()
            edgeTask = nil
        }
        guard g.contains(point) else { return }
        let (cols, rows) = grid
        let cw = g.width / CGFloat(cols), rh = g.height / CGFloat(rows)
        let col = min(Int((point.x - g.minX) / cw), cols - 1), row = min(Int((point.y - g.minY) / rh), rows - 1)
        let local = row * cols + col
        let shown = page < shownPages.count ? shownPages[page] : []
        let cx = g.minX + (CGFloat(col) + 0.5) * cw, cy = g.minY + CGFloat(row) * rh + rh * 0.42
        // Над значком — почти весь значок, а не его середина.
        let overIcon = abs(point.x - cx) < cw * 0.34 && abs(point.y - cy) < rh * 0.36
        // Папка уже «собирается» — небольшое движение руки её не отменяет.
        if let c = drag?.combine, let i = shown.firstIndex(where: { $0.id == c }) {
            let ccx = g.minX + (CGFloat(i % cols) + 0.5) * cw, ccy = g.minY + CGFloat(i / cols) * rh + rh * 0.42
            if abs(point.x - ccx) < cw * 0.46 && abs(point.y - ccy) < rh * 0.46 { return }
        }
        if local < shown.count, overIcon, case .app = entry, shown[local].id != entry.id {
            // Над чужим значком: никто не двигается; постоял 0,3 с — подсветка, отпустишь — папка.
            reorderDwell?.cancel()
            pendingTarget = nil
            let target = shown[local].id
            if pendingCombine != target {
                pendingCombine = target
                dwell?.cancel()
                dwell = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard let self, !Task.isCancelled, self.pendingCombine == target else { return }
                    withAnimation(.spring(duration: 0.25)) { self.drag?.combine = target }
                }
            }
            return
        }
        dwell?.cancel()
        pendingCombine = nil
        if drag?.combine != nil { withAnimation(.spring(duration: 0.25)) { drag?.combine = nil } }
        // Между значками: расступаются, только когда рука остановилась (как в старом меню), а не на лету.
        let global = min(page * perPage + local, layout.flat.count - 1)
        guard drag?.target != global, pendingTarget != global else { return }
        pendingTarget = global
        reorderDwell?.cancel()
        reorderDwell = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, self.pendingTarget == global, self.drag != nil else { return }
            withAnimation(.spring(duration: 0.32, bounce: 0.15)) { self.drag?.target = global }
        }
    }

    func dragEnded() {
        dwell?.cancel()
        reorderDwell?.cancel()
        pendingTarget = nil
        edgeTask?.cancel()
        edgeTask = nil
        pendingCombine = nil
        guard let d = drag else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.12)) {
            if let target = d.combine, case let .app(appID) = d.entry {
                layout.combine(appID, onto: target, name: folderName(appID, target), perPage: perPage)
                log("menu: папка из \(appID) и \(target)")
            } else if let t = d.target, let moved = layout.remove(d.entry.id) {
                layout.insert(moved, at: t, perPage: perPage)
            }
            drag = nil
        }
        layout.save()
    }

    /// Имя новой папки — по категории приложений (как было в старом меню), иначе «Папка».
    func folderName(_ a: String, _ b: String) -> String {
        if b.hasPrefix("folder:") { return "" }
        let ca = apps[a]?.category, cb = apps[b]?.category
        return Self.categoryName(cb == ca ? cb : cb ?? ca) ?? String(localized: "Папка")
    }

    static func categoryName(_ c: String?) -> String? {
        guard let c = c?.replacingOccurrences(of: "public.app-category.", with: "") else { return nil }
        if c.contains("games") { return String(localized: "Игры") }
        let names: [String: String] = ["developer-tools": String(localized: "Разработка"), "productivity": String(localized: "Продуктивность"), "utilities": String(localized: "Утилиты"),
                "social-networking": String(localized: "Общение"), "entertainment": String(localized: "Развлечения"), "graphics-design": String(localized: "Графика"),
                "photography": String(localized: "Фото"), "video": String(localized: "Видео"), "music": String(localized: "Музыка"), "education": String(localized: "Образование"),
                "business": String(localized: "Бизнес"), "finance": String(localized: "Финансы"), "news": String(localized: "Новости"), "reference": String(localized: "Справочники"),
                "lifestyle": String(localized: "Стиль жизни"), "travel": String(localized: "Путешествия"), "weather": String(localized: "Погода"),
                "healthcare-fitness": String(localized: "Здоровье"), "medical": String(localized: "Медицина"), "sports": String(localized: "Спорт")]
        return names[c]
    }

    var hiddenCount: Int { layout.hidden.count }

    func setStyle(_ s: MenuStyle) {
        style = s
        UserDefaults.standard.set(s.rawValue, forKey: Self.styleKey)
        layout.reflow(perPage: perPage)
        layout.save()
    }

    /// Изменить раскладку (перестановка, папки) и сохранить.
    func edit(_ change: (inout MenuLayout) -> Void) {
        change(&layout)
        layout.pages.removeAll { $0.isEmpty }
        layout.reflow(perPage: perPage)
        layout.save()
    }

    func resetLayout() {
        layout = MenuLayout(pages: [], hidden: layout.hidden)
        reload()
    }

    func turn(_ delta: Int) {
        let n = pages.count
        guard n > 0 else { return }
        page = min(max(page + delta, 0), n - 1)
    }
}
