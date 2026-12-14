import AppKit
import Observation
import SwiftUI

/// Состояние нашего Dock: закреплённые и запущенные приложения, корзина, увеличение под курсором,
/// показ и автоскрытие. Геометрия считается здесь, чтобы окно и вид видели одни и те же числа.
@Observable final class DockModel {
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
    private(set) var apps: [Item] = []
    private(set) var trashFull = false

    /// Пути закреплённых приложений (Finder не входит: он всегда первый).
    var pinned: [String] {
        didSet { UserDefaults.standard.set(pinned, forKey: Self.key("pinned")); rebuild() }
    }

    @ObservationIgnored private var running: [String: NSRunningApplication] = [:]
    @ObservationIgnored private var launching: Set<String> = []
    @ObservationIgnored private var badges: [String: String] = [:]
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    static let finderPath = "/System/Library/CoreServices/Finder.app"

    // MARK: Настройки

    static func key(_ name: String) -> String { "module.dock.\(name)" }

    var tile: Double { didSet { UserDefaults.standard.set(tile, forKey: Self.key("tile")) } }
    var large: Double { didSet { UserDefaults.standard.set(large, forKey: Self.key("large")) } }
    var magnify: Bool { didSet { UserDefaults.standard.set(magnify, forKey: Self.key("magnify")) } }
    var autohide: Bool { didSet { UserDefaults.standard.set(autohide, forKey: Self.key("autohide")); if !autohide { shown = true } } }

    // MARK: Указатель и показ

    /// Указатель над Dock: x от левого края полосы при обычном размере значков; nil — указателя нет.
    var mouseX: CGFloat?
    /// Dock на экране (при автоскрытии прячется вниз).
    var shown = true
    /// Перетаскиваемый значок: его id и сдвиг; remove — отпустить сейчас значит убрать из Dock.
    var drag: (id: String, dx: CGFloat, dy: CGFloat)?
    var dragRemove = false

    init() {
        let d = UserDefaults.standard
        let sys = UserDefaults(suiteName: "com.apple.dock")
        let saved = SystemDock.original
        tile = d.object(forKey: Self.key("tile")) as? Double ?? (sys?.object(forKey: "tilesize") as? Double).map { min(max($0, 32), 96) } ?? 52
        large = d.object(forKey: Self.key("large")) as? Double ?? (sys?.object(forKey: "largesize") as? Double).map { min(max($0, 32), 128) } ?? 80
        magnify = d.object(forKey: Self.key("magnify")) as? Bool ?? (sys?.object(forKey: "magnification") as? Bool ?? true)
        autohide = d.object(forKey: Self.key("autohide")) as? Bool ?? (saved.autohide ?? false)
        if let p = d.stringArray(forKey: Self.key("pinned")) {
            pinned = p
        } else {
            pinned = Self.systemPinned()
            d.set(pinned, forKey: Self.key("pinned"))
        }
        shown = !autohide
        rebuild()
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
        for path in [Self.finderPath] + pinned where !seen.contains(path) {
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

    /// Элементы полосы по порядку: приложения, разделитель (nil), корзина.
    var slots: [Item?] { apps.map { Optional($0) } + [nil, Item(id: "trash", kind: .trash, name: String(localized: "Корзина"), pinned: true)] }

    /// Центры элементов при обычном размере, от левого края полосы.
    var baseCenters: [CGFloat] {
        var x = padH
        var out: [CGFloat] = []
        for s in slots {
            let w = s == nil ? Self.separatorWidth : CGFloat(tile)
            out.append(x + w / 2)
            x += w + gap
        }
        return out
    }

    /// Ширина полосы при обычном размере значков.
    var baseWidth: CGFloat {
        let n = CGFloat(slots.count)
        return 2 * padH + CGFloat(apps.count + 1) * CGFloat(tile) + Self.separatorWidth + (n - 1) * gap
    }

    /// Размер значка в слоте с учётом увеличения под указателем.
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
        let c = baseCenters
        var w = 2 * padH + Self.separatorWidth + CGFloat(slots.count - 1) * gap
        for (i, s) in slots.enumerated() where s != nil { w += size(at: i, centers: c) }
        return w
    }

    /// Слот под указателем (для подписи).
    var hoveredIndex: Int? {
        guard let mx = mouseX else { return nil }
        let c = baseCenters
        guard let i = c.indices.min(by: { abs(c[$0] - mx) < abs(c[$1] - mx) }),
              abs(c[i] - mx) <= (CGFloat(tile) + gap) / 2, slots[i] != nil else { return nil }
        return i
    }
}
