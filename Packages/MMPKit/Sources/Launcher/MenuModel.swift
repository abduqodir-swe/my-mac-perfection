import AppKit
import Core
import Observation

/// Вид меню (выбор в настройках).
enum MenuStyle: String, CaseIterable, Identifiable {
    case classic, glass, recent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: "Как раньше — на весь экран"
        case .glass: "Стеклянная панель"
        case .recent: "Сетка и недавние"
        }
    }
}

/// Состояние меню приложений.
@Observable final class MenuModel {
    static let styleKey = ModuleDefaults(moduleID: "launcher").key("style")
    var style: MenuStyle = MenuStyle(rawValue: UserDefaults.standard.string(forKey: MenuModel.styleKey) ?? "") ?? .classic

    private(set) var apps: [String: MenuApp] = [:]
    private(set) var layout = MenuLayout.load()
    var page = 0
    var query = ""
    var openFolder: MenuFolder?
    /// 0 — закрыто, 1 — открыто; между — во время жеста или анимации.
    var reveal: Double = 0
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

    func reload() {
        let list = AppIndex.scan()
        apps = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        layout.reconcile(with: list, perPage: perPage)
        layout.reflow(perPage: perPage)
        layout.save()
        page = min(page, max(layout.pages.count - 1, 0))
        log("menu: приложений \(list.count), страниц \(layout.pages.count)")
    }

    var pages: [[MenuEntry]] {
        layout.pages.map { p in p.compactMap { e in
            switch e {
            case let .app(id): return layout.hidden.contains(id) ? nil : e
            case var .folder(f):
                f.apps.removeAll { layout.hidden.contains($0) }
                return f.apps.isEmpty ? nil : .folder(f)
            }
        } }.filter { !$0.isEmpty }
    }

    func app(_ id: String) -> MenuApp? { apps[id] }

    func icon(_ id: String) -> NSImage {
        if let i = icons[id] { return i }
        let i = apps[id].map { NSWorkspace.shared.icon(forFile: $0.url.path) } ?? NSImage()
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
                return (a.lastUsed ?? .distantPast) > (b.lastUsed ?? .distantPast)
            }
    }

    var recent: [MenuApp] {
        apps.values.filter { $0.lastUsed != nil && !layout.hidden.contains($0.id) }
            .sorted { $0.lastUsed! > $1.lastUsed! }.prefix(grid.cols).map { $0 }
    }

    // MARK: Действия

    func launch(_ id: String) {
        guard let a = apps[id] else { return }
        launching = id
        NSWorkspace.shared.openApplication(at: a.url, configuration: NSWorkspace.OpenConfiguration())
        log("menu: открыто \(a.name)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.onClose() }
    }

    func hide(_ id: String) {
        layout.hidden.insert(id)
        layout.save()
    }

    func unhideAll() {
        layout.hidden = []
        layout.save()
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
