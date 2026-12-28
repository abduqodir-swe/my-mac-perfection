import AppKit
import Core
import Observation
import SwiftUI

/// Состояние нашего Dock: закреплённые и запущенные приложения, корзина, увеличение под курсором,
/// показ и автоскрытие. Геометрия считается здесь, чтобы окно и вид видели одни и те же числа.
@Observable final class DockModel {
    nonisolated deinit {}
    // MARK: Элементы

    enum Kind: Equatable {
        case app(URL)
        case trash
    }

    struct Item: Identifiable, Equatable {
        let id: String
        let kind: Kind
        let name: String
        var pinned: Bool
        var running = false
        var launching = false
        var badge: String?

        var url: URL? { if case .app(let u) = kind { u } else { nil } }
    }

    /// Приложения слева от разделителя: Finder, закреплённые, затем запущенные незакреплённые.
    private(set) var apps: [Item] = [] {
        didSet {
            if appCount != apps.count { appCount = apps.count }
            recomputeSlots()
        }
    }
    /// Сколько значков: меняется только при запуске, выходе, закреплении (метки на значках его не трогают).
    private(set) var appCount = 0
    private(set) var trashFull = false

    /// Пути закреплённых приложений (Finder не входит: он всегда первый).
    var pinned: [String] {
        didSet { UserDefaults.standard.set(pinned, forKey: Self.key("pinned")); rebuild(); recomputeSlots() }
    }

    @ObservationIgnored private var running: [String: NSRunningApplication] = [:]
    @ObservationIgnored private var launching: Set<String> = []
    @ObservationIgnored private var badges: [String: String] = [:]
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    static let finderPath = "/System/Library/CoreServices/Finder.app"

    // MARK: Настройки

    static func key(_ name: String) -> String { "module.dock.\(name)" }

    /// Размер значков из настроек.
    var baseTile: Double { didSet { UserDefaults.standard.set(baseTile, forKey: Self.key("tile")) } }
    /// Предел, чтобы значки влезли вдоль стороны экрана (как у системного Dock). Задаёт контроллер.
    var fitTile: Double = .infinity
    /// Размер значков сейчас.
    var tile: Double { min(baseTile, fitTile) }
    var large: Double { didSet { UserDefaults.standard.set(large, forKey: Self.key("large")) } }
    var magnify: Bool { didSet { UserDefaults.standard.set(magnify, forKey: Self.key("magnify")) } }
    var autohide: Bool { didSet { UserDefaults.standard.set(autohide, forKey: Self.key("autohide")); if !autohide { shown = true } } }

    /// Сторона экрана.
    enum Position: String, CaseIterable { case bottom, left, right }
    var position: Position { didSet { UserDefaults.standard.set(position.rawValue, forKey: Self.key("position")) } }
    var vertical: Bool { position != .bottom }
    var edge: Edge { switch position { case .bottom: .bottom; case .left: .leading; case .right: .trailing } }

    /// На каком экране: главном или там, где указатель коснулся края.
    enum ScreenMode: String, CaseIterable { case main, follow }
    var screenMode: ScreenMode { didSet { UserDefaults.standard.set(screenMode.rawValue, forKey: Self.key("screen")) } }

    /// Проводник у корзины: один значок, который ходит по любым папкам.
    var explorer: Bool { didSet { UserDefaults.standard.set(explorer, forKey: Self.key("explorer")); recomputeSlots() } }
    /// Папка, в которой проводник остановился.
    var explorerPath: String { didSet { UserDefaults.standard.set(explorerPath, forKey: Self.key("explorer.path")) } }
    /// Откуда начинать: пусто — где остановился, иначе всегда с этой папки.
    var explorerStart: String { didSet { UserDefaults.standard.set(explorerStart, forKey: Self.key("explorer.start")) } }
    /// Места — быстрые переходы в карточке проводника (пути).
    var places: [String] { didSet { UserDefaults.standard.set(places, forKey: Self.key("places")) } }
    /// Слежка за «Загрузками» — задаёт контроллер.
    var downloads: DownloadsFolder?

    /// Показывать свёрнутые окна у корзины.
    var showMinimized: Bool { didSet { UserDefaults.standard.set(showMinimized, forKey: Self.key("minimized")); recomputeSlots() } }

    // MARK: Указатель и показ

    /// Указатель над Dock: x от левого края полосы при обычном размере значков; nil — указателя нет.
    var mouseX: CGFloat?
    /// Dock на экране (при автоскрытии прячется вниз).
    var shown = true
    /// Системный Dock вышел на экран (Mission Control) — наш на это время уходит. Задаёт контроллер.
    var yielding = false
    /// Полоса видна: показана и не уступает место системному Dock.
    var visible: Bool { shown && !yielding }
    /// Mac в работе: экраны не спят, сеанс активен, экран не заблокирован. Задаёт контроллер.
    var active = true
    /// Перетаскиваемый значок: его id и сдвиг; remove — отпустить сейчас значит убрать из Dock.
    var drag: (id: String, dx: CGFloat, dy: CGFloat)?
    var dragRemove = false

    init() {
        let d = UserDefaults.standard
        let sys = UserDefaults(suiteName: "com.apple.dock")
        let saved = SystemDock.original
        baseTile = d.object(forKey: Self.key("tile")) as? Double ?? (sys?.object(forKey: "tilesize") as? Double).map { min(max($0, 32), 96) } ?? 52
        large = d.object(forKey: Self.key("large")) as? Double ?? (sys?.object(forKey: "largesize") as? Double).map { min(max($0, 32), 128) } ?? 80
        magnify = d.object(forKey: Self.key("magnify")) as? Bool ?? (sys?.object(forKey: "magnification") as? Bool ?? true)
        autohide = d.object(forKey: Self.key("autohide")) as? Bool ?? (saved.autohide ?? false)
        let p = d.stringArray(forKey: Self.key("pinned")) ?? Self.systemPinned()
        pinned = p
        d.set(p, forKey: Self.key("pinned"))
        widgetIDs = d.stringArray(forKey: Self.key("widgets")) ?? Self.defaultWidgets
        overflow = Overflow(rawValue: d.string(forKey: Self.key("overflow")) ?? "") ?? .pages
        position = Position(rawValue: d.string(forKey: Self.key("position")) ?? "")
            ?? Position(rawValue: sys?.string(forKey: "orientation") ?? "") ?? .bottom
        screenMode = ScreenMode(rawValue: d.string(forKey: Self.key("screen")) ?? "") ?? .main
        showMinimized = d.object(forKey: Self.key("minimized")) as? Bool ?? true
        explorer = Self.savedExplorer(d)
        places = Self.savedPlaces(d)
        explorerPath = d.string(forKey: Self.key("explorer.path")) ?? Self.downloadsPath
        explorerStart = d.string(forKey: Self.key("explorer.start")) ?? ""
        shown = !autohide
        rebuild()
        appCount = apps.count
        recomputeSlots()
    }

    /// Закреплённые приложения системного Dock (для первого запуска и кнопки «Взять из системного Dock»).
    static func systemPinned() -> [String] {
        guard let list = UserDefaults(suiteName: "com.apple.dock")?.array(forKey: "persistent-apps") as? [[String: Any]] else { return [] }
        return list.compactMap { tile in
            guard let data = tile["tile-data"] as? [String: Any],
                  let file = data["file-data"] as? [String: Any],
                  let s = file["_CFURLString"] as? String else { return nil }
            let url = s.hasPrefix("file://") ? URL(string: s) : URL(fileURLWithPath: s)
            guard let path = url?.standardizedFileURL.path, path != finderPath,
                  FileManager.default.fileExists(atPath: path) else { return nil }
            return path.hasSuffix("/") ? String(path.dropLast()) : path
        }
    }

    // MARK: Обновление

    func setRunning(_ list: [NSRunningApplication]) {
        running = [:]
        for app in list where app.activationPolicy == .regular {
            guard let path = app.bundleURL?.standardizedFileURL.path else { continue }
            running[path] = app
            if app.isFinishedLaunching { launching.remove(path) }
        }
        rebuild()
    }

    func willLaunch(_ path: String) {
        launching.insert(path)
        rebuild()
        // Приложение, которое так и не сообщило о запуске, не прыгает бесконечно.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.launching.remove(path) != nil else { return }
            self.rebuild()
        }
    }

    func didLaunch(_ path: String) {
        guard launching.remove(path) != nil else { return }
        rebuild()
    }

    func setBadges(_ b: [String: String]) {
        guard b != badges else { return }
        badges = b
        rebuild()
    }

    func setTrashFull(_ full: Bool) { if trashFull != full { trashFull = full } }

    private func rebuild() {
        var list: [Item] = []
        var seen = Set<String>()
        for path in [Self.finderPath] + pinned where !seen.contains(path) && !Self.isWidgetEntry(path) {
            seen.insert(path)
            list.append(item(path, pinned: true))
        }
        let extra = running.keys.filter { !seen.contains($0) }
            .sorted { (running[$0]?.launchDate ?? .distantPast) < (running[$1]?.launchDate ?? .distantPast) }
        for path in extra { list.append(item(path, pinned: false)) }
        for path in launching where !seen.contains(path) && running[path] == nil {
            list.append(item(path, pinned: false))
        }
        if list != apps { apps = list }
    }

    private func item(_ path: String, pinned: Bool) -> Item {
        let url = URL(fileURLWithPath: path)
        var it = Item(id: path, kind: .app(url), name: Self.displayName(url), pinned: pinned)
        it.running = running[path] != nil
        it.launching = launching.contains(path)
        it.badge = badges[path]
        return it
    }

    static func displayName(_ url: URL) -> String {
        var n = FileManager.default.displayName(atPath: url.path)
        if n.hasSuffix(".app") { n.removeLast(4) }
        return n
    }

    func runningApp(_ path: String) -> NSRunningApplication? { running[path] }

    func icon(_ item: Item) -> NSImage {
        switch item.kind {
        case .trash:
            return NSImage(named: trashFull ? NSImage.trashFullName : NSImage.trashEmptyName) ?? NSImage()
        case .app(let url):
            if let i = icons[url.path] { return i }
            let i = NSWorkspace.shared.icon(forFile: url.path)
            i.size = NSSize(width: 256, height: 256)
            icons[url.path] = i
            return i
        }
    }

    // MARK: Закрепление

    func pin(_ path: String, at index: Int? = nil) {
        guard path != Self.finderPath else { return }
        var p = pinned.filter { $0 != path }
        let i = min(max(index ?? p.count, 0), p.count)
        p.insert(path, at: i)
        pinned = p
    }

    func unpin(_ path: String) { pinned.removeAll { $0 == path } }

    // MARK: Проводник

    static let downloadsPath = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].standardizedFileURL.path
    /// Имя карточки и рамки проводника.
    static let explorerID = "explorer"

    /// Места по умолчанию: «Загрузки», «Рабочий стол», «Документы» и домашняя папка.
    static let standardPlaces: [String] = [FileManager.SearchPathDirectory.downloadsDirectory, .desktopDirectory, .documentDirectory]
        .compactMap { FileManager.default.urls(for: $0, in: .userDomainMask).first?.standardizedFileURL.path } + [NSHomeDirectory()]

    /// Раньше у корзины стояли отдельные папки, а до них — «Загрузки» с тумблером.
    private static func oldFolders(_ d: UserDefaults) -> [String] {
        if let list = d.stringArray(forKey: key("folders")) { return list }
        return d.object(forKey: key("downloads")) as? Bool ?? true ? [downloadsPath] : []
    }

    /// Были папки в Доке — есть и проводник; все убрали — его нет.
    static func savedExplorer(_ d: UserDefaults) -> Bool {
        d.object(forKey: key("explorer")) as? Bool ?? !oldFolders(d).isEmpty
    }

    /// Прежние отдельные папки становятся местами после стандартных.
    static func savedPlaces(_ d: UserDefaults) -> [String] {
        d.stringArray(forKey: key("places")) ?? standardPlaces + oldFolders(d).filter { !standardPlaces.contains($0) }
    }

    /// Папка, а не файл и не приложение или другой пакет.
    static func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return v?.isDirectory == true && v?.isPackage != true
    }

    func addPlace(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !places.contains(path), Self.isFolder(url) else { return }
        places.append(path)
    }

    func removePlace(_ path: String) {
        places.removeAll { $0 == path }
        if explorerStart == path { explorerStart = "" }
    }

    /// Папка, с которой откроется проводник. Той, где остановился, может уже не быть.
    var explorerHome: URL {
        let path = explorerStart.isEmpty ? explorerPath : explorerStart
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return Self.isFolder(url) ? url : URL(fileURLWithPath: Self.downloadsPath, isDirectory: true)
    }

    /// Выбрать места в окне открытия.
    func choosePlaces() {
        DockExtras.shared.closeCard()
        NSApp.activate()
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.prompt = String(localized: "Добавить")
        p.message = String(localized: "Папки появятся в списке мест проводника")
        guard p.runModal() == .OK else { return }
        withAnimation(.spring(duration: 0.3)) { for u in p.urls { addPlace(u) } }
    }

    func folderIcon(_ path: String) -> NSImage {
        if let i = icons[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        i.size = NSSize(width: 256, height: 256)
        icons[path] = i
        return i
    }

    // MARK: Виджеты среди значков

    /// Запись виджета в общем порядке значков: «widget:<id>».
    static let widgetPrefix = "widget:"
    static func isWidgetEntry(_ e: String) -> Bool { e.hasPrefix(widgetPrefix) }
    static func widgetEntry(_ id: String) -> String { widgetPrefix + id }

    /// Виджеты, поставленные среди значков, — те, что сейчас доступны (задаёт контроллер).
    var inlineWidgets: [String] = [] { didSet { recomputeSlots() } }
    /// Все записи виджетов среди значков (доступные и нет).
    var inlineEntries: [String] { pinned.filter(Self.isWidgetEntry).map { String($0.dropFirst(Self.widgetPrefix.count)) } }

    /// Закреплённые записи, которые видно в полосе: приложения и доступные виджеты, по порядку.
    var pinnedVisible: [String] {
        pinned.filter { !Self.isWidgetEntry($0) || inlineWidgets.contains(String($0.dropFirst(Self.widgetPrefix.count))) }
    }

    /// Поставить виджет среди значков перед записью `before` (nil — в конец закреплённых).
    func placeWidgetInline(_ id: String, before: String?) {
        let entry = Self.widgetEntry(id)
        var p = pinned.filter { $0 != entry }
        if let before, let i = p.firstIndex(of: before) { p.insert(entry, at: i) } else { p.append(entry) }
        if !widgetIDs.contains(id) { widgetIDs.append(id) }
        withAnimation(.spring(duration: 0.3)) {
            pinned = p
            if !inlineWidgets.contains(id) { inlineWidgets.append(id) }
        }
    }

    /// Вернуть виджет из ряда значков к остальным виджетам.
    func returnWidgetToGroup(_ id: String) {
        withAnimation(.spring(duration: 0.3)) {
            pinned.removeAll { $0 == Self.widgetEntry(id) }
            inlineWidgets.removeAll { $0 == id }
        }
    }

    /// Переставить запись (значок или виджет среди значков) на место видимой записи номер `index`.
    func movePinned(_ entry: String, toVisibleIndex index: Int) {
        let vis = pinnedVisible
        guard index >= 0, index < vis.count, let from = pinned.firstIndex(of: entry), vis[index] != entry,
              let to = pinned.firstIndex(of: vis[index]) else { return }
        var p = pinned
        p.remove(at: from)
        p.insert(entry, at: to)
        withAnimation(.spring(duration: 0.25)) { pinned = p }
    }

    /// Переставить закреплённый значок на место другого (живое перетаскивание).
    func move(_ path: String, toPinnedIndex index: Int) {
        guard let from = pinned.firstIndex(of: path) else { return }
        let to = min(max(index, 0), pinned.count - 1)
        guard from != to else { return }
        var p = pinned
        p.remove(at: from)
        p.insert(path, at: to)
        withAnimation(.spring(duration: 0.25)) { pinned = p }
    }

    // MARK: Геометрия

    var magnified: CGFloat { magnify ? max(CGFloat(large), CGFloat(tile)) : CGFloat(tile) }
    var gap: CGFloat { max(4, (CGFloat(tile) * 0.12).rounded()) }
    var padH: CGFloat { (CGFloat(tile) * 0.16).rounded() }
    var padV: CGFloat { (CGFloat(tile) * 0.13).rounded() }
    var barHeight: CGFloat { CGFloat(tile) + 2 * padV }
    static let separatorWidth: CGFloat = 1
    /// Отступ Dock от нижнего края экрана.
    static let bottomGap: CGFloat = 5
    /// Место над увеличенными значками под подпись с именем.
    static let labelRoom: CGFloat = 40
    /// Сбоку подпись встаёт рядом со значком — место под длинное имя.
    static let sideLabelRoom: CGFloat = 240

    /// Свёрнутое окно у корзины.
    struct Mini: Identifiable, Equatable {
        let id: String
        let pid: pid_t
        let title: String
        let appPath: String
    }
    var minimized: [Mini] = [] { didSet { recomputeSlots() } }

    /// Элемент полосы.
    enum Slot: Identifiable, Equatable {
        case app(Item)
        case mini(Mini)
        case explorer
        case widget(String)
        case separator(String)
        case trash(Item)
        /// Пустое место на неполной странице: кнопка листания не сдвигается из-под указателя.
        case placeholder(Int)
        /// Кнопка листания или стопки.
        case control

        var id: String {
            switch self {
            case .app(let i), .trash(let i): i.id
            case .widget(let w): "widget:" + w
            case .separator(let s): "sep:" + s
            case .placeholder(let n): "gap:\(n)"
            case .mini(let m): "mini:" + m.id
            case .explorer: DockModel.explorerID
            case .control: "control"
            }
        }

        var item: Item? {
            switch self {
            case .app(let i), .trash(let i): i
            default: nil
            }
        }

        var isMini: Bool { if case .mini = self { true } else { false } }
        var isExplorer: Bool { if case .explorer = self { true } else { false } }
    }

    /// Выбранные виджеты по порядку (id из каталога).
    var widgetIDs: [String] {
        didSet { UserDefaults.standard.set(widgetIDs, forKey: Self.key("widgets")) }
    }
    /// Какие из выбранных виджетов сейчас есть (модуль, который их даёт, работает). Задаёт контроллер.
    var shownWidgets: [String] = [] { didSet { recomputeSlots() } }
    /// Выбранные, но не поместившиеся по ширине экрана (в режиме стопки — те, что в стопке).
    var overflowWidgets: [String] = []

    /// Что делать с виджетами, которые не помещаются.
    enum Overflow: String, CaseIterable { case pages, stack }
    var overflow: Overflow {
        didSet { UserDefaults.standard.set(overflow.rawValue, forKey: Self.key("overflow")); page = 0 }
    }
    /// Кнопка в конце ряда виджетов: листание (страниц, текущая) или стопка (сколько в ней).
    enum Control: Equatable { case pager(pages: Int, page: Int), stack(count: Int) }
    var control: Control? { didSet { recomputeSlots() } }
    /// Пустых мест на текущей странице.
    var placeholders = 0 { didSet { recomputeSlots() } }
    /// Текущая страница виджетов.
    var page = 0
    /// Перетаскиваемый виджет: id и сдвиг.
    var widgetDrag: (id: String, dx: CGFloat, dy: CGFloat)?

    /// Переставить виджет в общем порядке (перед `before`; nil — в конец).
    func moveWidget(_ id: String, before: String?) {
        guard id != before else { return }
        var l = widgetIDs.filter { $0 != id }
        if let before, let i = l.firstIndex(of: before) { l.insert(id, at: i) } else { l.append(id) }
        widgetIDs = l
    }

    var controlWidth: CGFloat {
        switch control {
        case .pager: (CGFloat(tile) * 0.6).rounded()
        case .stack: CGFloat(tile)
        case nil: 0
        }
    }

    /// Ширина полосы при `k` виджетах и кнопке шириной `control` (nil — без кнопки).
    /// `tile` — пробный размер значков (подбор размера, чтобы всё влезло), без записи в модель.
    func barWidth(widgets k: Int, control c: CGFloat?, tile t0: Double? = nil) -> CGFloat {
        let t = CGFloat(t0 ?? tile)
        let g = max(4, (t * 0.12).rounded())
        let pad = (t * 0.16).rounded()
        let wl = vertical ? t : (t * 2.75).rounded()
        let icons = apps.count + 1
        let inline = inlineWidgets.count
        let seps = (k > 0 || c != nil) ? 2 : 1
        let n = icons + inline + seps + k + (c != nil ? 1 : 0)
        return 2 * pad + CGFloat(icons) * t + CGFloat(seps) * Self.separatorWidth
            + CGFloat(k + inline) * wl + (c ?? 0) + CGFloat(n - 1) * g
            + CGFloat((showMinimized ? minimized.count : 0) + (explorer ? 1 : 0)) * (t + g)
    }

    func toggleWidget(_ id: String) {
        if widgetIDs.contains(id) {
            widgetIDs.removeAll { $0 == id }
            pinned.removeAll { $0 == Self.widgetEntry(id) }
            inlineWidgets.removeAll { $0 == id }
        } else {
            widgetIDs.append(id)
        }
    }

    static let defaultWidgets = ["notch.player", "notch.timer", "dock.battery"]

    var trashItem: Item { Item(id: "trash", kind: .trash, name: String(localized: "Корзина"), pinned: true) }

    /// Элементы полосы по порядку: приложения | виджеты | корзина. Хранятся готовыми: их читают
    /// на каждое движение мыши, а пересчёт нужен, только когда меняется то, из чего они собраны.
    private(set) var slots: [Slot] = []
    /// Растёт при каждой смене `slots` — ключ запомненной геометрии.
    @ObservationIgnored private var slotsVersion = 0

    private func recomputeSlots() {
        let s = buildSlots()
        if s != slots {
            slots = s
            slotsVersion &+= 1
        }
    }

    private func buildSlots() -> [Slot] {
        // Finder, затем закреплённые значки вперемешку с виджетами, затем запущенные незакреплённые.
        let byID = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Slot] = byID[Self.finderPath].map { [.app($0)] } ?? []
        for e in pinnedVisible {
            if Self.isWidgetEntry(e) { out.append(.widget(String(e.dropFirst(Self.widgetPrefix.count)))) }
            else if let it = byID[e] { out.append(.app(it)) }
        }
        out += apps.filter { !$0.pinned }.map(Slot.app)
        if !shownWidgets.isEmpty || control != nil {
            out.append(.separator("apps"))
            out += shownWidgets.map(Slot.widget)
            out += (0..<placeholders).map(Slot.placeholder)
            if control != nil { out.append(.control) }
        }
        out.append(.separator("trash"))
        if explorer { out.append(.explorer) }
        if showMinimized { out += minimized.map(Slot.mini) }
        out.append(.trash(trashItem))
        return out
    }

    /// Ширина лица виджета (в полосе снизу и в стопке).
    var widgetWidth: CGFloat { (CGFloat(tile) * 2.75).rounded() }
    /// Длина виджета вдоль Дока: сбоку виджет — квадратный значок.
    var widgetLength: CGFloat { vertical ? CGFloat(tile) : widgetWidth }

    private func baseWidth(of s: Slot) -> CGFloat {
        switch s {
        case .app, .trash, .mini, .explorer: CGFloat(tile)
        case .widget, .placeholder: widgetLength
        case .separator: Self.separatorWidth
        case .control: controlWidth
        }
    }

    private struct GeometryKey: Equatable {
        let version: Int
        let tile: Double
        let vertical: Bool
        let control: CGFloat
    }
    @ObservationIgnored private var geometryCache: (key: GeometryKey, centers: [CGFloat], width: CGFloat)?

    /// Центры и ширина при обычном размере — считаются заново, только когда поменялись слоты или размеры.
    private var geometry: (centers: [CGFloat], width: CGFloat) {
        // Чтения ниже ещё и подписывают вид на эти свойства, как раньше.
        let sl = slots
        let key = GeometryKey(version: slotsVersion, tile: tile, vertical: vertical, control: controlWidth)
        if let c = geometryCache, c.key == key { return (c.centers, c.width) }
        var x = padH
        var out: [CGFloat] = []
        out.reserveCapacity(sl.count)
        for s in sl {
            let w = baseWidth(of: s)
            out.append(x + w / 2)
            x += w + gap
        }
        let width = 2 * padH + sl.reduce(0) { $0 + baseWidth(of: $1) } + CGFloat(sl.count - 1) * gap
        geometryCache = (key, out, width)
        return (out, width)
    }

    /// Центры элементов при обычном размере, от левого края полосы.
    var baseCenters: [CGFloat] { geometry.centers }

    /// Ширина полосы при обычном размере значков.
    var baseWidth: CGFloat { geometry.width }

    /// Размер значка в слоте с учётом увеличения под указателем (виджеты не увеличиваются).
    func size(at index: Int, centers: [CGFloat]) -> CGFloat {
        let b = CGFloat(tile)
        guard magnify, let mx = mouseX, index < centers.count else { return b }
        let r = (b + gap) * 2.6
        let d = abs(mx - centers[index])
        guard d < r else { return b }
        return b + (magnified - b) * (1 + cos(.pi * d / r)) / 2
    }

    /// Текущая ширина полосы (с увеличением).
    var currentWidth: CGFloat {
        // Без увеличения под указателем ширина та же, что обычная.
        guard magnify, mouseX != nil else { return baseWidth }
        let c = baseCenters
        let sl = slots
        var w = 2 * padH + CGFloat(sl.count - 1) * gap
        for (i, s) in sl.enumerated() {
            switch s {
            case .app, .trash, .mini, .explorer: w += size(at: i, centers: c)
            default: w += baseWidth(of: s)
            }
        }
        return w
    }

    /// Значок под указателем (для подписи); виджеты подписи не показывают.
    var hoveredIndex: Int? {
        guard let mx = mouseX else { return nil }
        let c = baseCenters
        let sl = slots
        guard let i = c.indices.min(by: { abs(c[$0] - mx) < abs(c[$1] - mx) }), sl[i].item != nil || sl[i].isMini || sl[i].isExplorer,
              abs(c[i] - mx) <= (CGFloat(tile) + gap) / 2 else { return nil }
        return i
    }

    // MARK: Карточка виджета

    /// Открытая карточка: id виджета. Пока открыта, Док не прячется.
    var cardOpen: String?
    /// Рамки лиц виджетов в окне Дока (для места карточки).
    @ObservationIgnored var widgetFrames: [String: CGRect] = [:]
    /// Рамки значков приложений в окне Дока (для превью окон).
    @ObservationIgnored var tileFrames: [String: CGRect] = [:]
}
