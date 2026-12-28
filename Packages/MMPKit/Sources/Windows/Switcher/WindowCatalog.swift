import AppKit
import ApplicationServices
import ScreenCaptureKit
import os

/// Номер окна в WindowServer по элементу AX. Закрытый вызов, но стабильный много лет:
/// без него окно из списка WindowServer не связать надёжно с окном AX (по рамке и заголовку — ошибается).
@_silgen_name("_AXUIElementGetWindow")
nonisolated private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Окно в переключателе.
struct SwitcherItem: Identifiable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let bundleID: String?
    let icon: NSImage
    let title: String
    /// Рамка в координатах AX — для пропорций превью.
    let frame: CGRect
    let minimized: Bool
    let hidden: Bool
    /// Окно на другом рабочем столе: AX его не отдаёт, есть только номер в WindowServer.
    var otherSpace = false
    let window: AXUIElement?

    var aspect: CGFloat { frame.height > 0 ? frame.width / frame.height : 1.6 }
    var label: String { title.isEmpty ? appName : title }
    /// Имя приложения отдельной строкой — только если заголовок окна другой.
    var showsAppName: Bool { !title.isEmpty && title != appName }
}

/// Окна для переключателя: обычные окна обычных приложений в порядке «сверху вниз» (последнее активное — первым),
/// затем свёрнутые и окна скрытых приложений.
enum WindowCatalog {
    static func axWindowID(_ w: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(w, &id) == .success && id != 0 ? id : nil
    }

    /// `only` — окна одного приложения (превью в Dock).
    static func list(only: pid_t? = nil) -> [SwitcherItem] {
        let own = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != own && (only == nil || $0.processIdentifier == only)
        }
        let byPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })

        // Порядок окон на экране — от переднего к заднему. Словари WindowServer читаем напрямую, без перевода в Swift.
        var order: [CGWindowID: Int] = [:]
        if let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) {
            for (i, any) in (raw as NSArray).enumerated() {
                guard let w = any as? NSDictionary, (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, byPID[pid] != nil else { continue }
                order[id] = i
            }
        }
        // Приложения, у которых есть окна на экране, — в порядке их переднего окна; остальные — следом.
        var items: [(item: SwitcherItem, rank: Int)] = []
        for app in apps {
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            for w in AX.elements(axApp, kAXWindowsAttribute) {
                guard let id = axWindowID(w) else { continue }
                let sub = AX.string(w, kAXSubroleAttribute)
                guard sub == kAXStandardWindowSubrole || sub == kAXDialogSubrole else { continue }
                let minimized = AX.bool(w, kAXMinimizedAttribute)
                guard sub == kAXStandardWindowSubrole || minimized else { continue }
                let onScreen = order[id]
                // Обычное окно не на экране и не свёрнуто — на другом столе или служебное: пропускаем
                // (до запроса рамки и заголовка — лишние вызовы к приложению).
                if onScreen == nil, !minimized, !app.isHidden { continue }
                guard let f = AX.frame(w), f.width >= 60, f.height >= 40 else { continue }
                let item = SwitcherItem(
                    id: id, pid: pid, appName: app.localizedName ?? "?", bundleID: app.bundleIdentifier,
                    icon: app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle),
                    title: AX.string(w, kAXTitleAttribute) ?? "", frame: f,
                    minimized: minimized, hidden: app.isHidden, window: w)
                items.append((item, onScreen ?? (100_000 + items.count)))
            }
        }
        // Окна на других рабочих столах: AX отдаёт только окна текущего стола, берём их из WindowServer.
        let known = Set(items.map(\.item.id))
        var candidates: [(id: CGWindowID, pid: pid_t, app: NSRunningApplication, frame: CGRect, title: String)] = []
        if let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) {
            for case let w as NSDictionary in raw as NSArray {
                guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value, !known.contains(id), order[id] == nil,
                      let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, let app = byPID[pid], !app.isHidden,
                      (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.01,
                      let b = w[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: b as CFDictionary),
                      frame.width >= 120, frame.height >= 80 else { continue }
                candidates.append((id, pid, app, frame, w[kCGWindowName as String] as? String ?? ""))
            }
        }
        // Настоящее окно стола числится хотя бы на одном рабочем столе; спрятанные служебные — ни на одном.
        let inSpace = SkyLight.windowsInSpaces(candidates.map(\.id))
        for (i, c) in candidates.enumerated() where inSpace.contains(c.id) {
            let item = SwitcherItem(
                id: c.id, pid: c.pid, appName: c.app.localizedName ?? "?", bundleID: c.app.bundleIdentifier,
                icon: c.app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle),
                title: c.title, frame: c.frame,
                minimized: false, hidden: false, otherSpace: true, window: nil)
            items.append((item, 50_000 + i))
        }
        return items.sorted { $0.rank < $1.rank }.map(\.item)
    }

    /// Вывести окно вперёд: развернуть из Dock, показать приложение, сделать главным, поднять, активировать.
    /// Из фона `NSRunningApplication.activate` система может не выполнить — основной путь через AX.
    static func focus(_ item: SwitcherItem) {
        let app = NSRunningApplication(processIdentifier: item.pid)
        guard let window = item.window else {
            // Окно на другом столе: WindowServer сам переключит стол к нему; потом поднимаем его через AX.
            if !SkyLight.focusWithoutRaise(pid: item.pid, window: item.id) { app?.activate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                let axApp = AXUIElementCreateApplication(item.pid)
                guard let w = AX.elements(axApp, kAXWindowsAttribute).first(where: { axWindowID($0) == item.id }) else { return }
                AX.set(w, kAXMainAttribute, true)
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            }
            return
        }
        if app?.isHidden == true { app?.unhide() }
        if item.minimized { AX.set(window, kAXMinimizedAttribute, false) }
        let axApp = AXUIElementCreateApplication(item.pid)
        AX.set(axApp, kAXFrontmostAttribute, true)
        AX.set(window, kAXMainAttribute, true)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        app?.activate()
    }

    static func close(_ item: SwitcherItem) {
        if let w = item.window, let b = AX.element(w, kAXCloseButtonAttribute) {
            AXUIElementPerformAction(b, kAXPressAction as CFString)
        }
    }

    static func quit(_ item: SwitcherItem) {
        NSRunningApplication(processIdentifier: item.pid)?.terminate()
    }
}

/// Превью окон через ScreenCaptureKit. Нужна «Запись экрана»; без неё — иконки приложений.
/// Снимки кешируются: при открытии сразу показываем прошлые, свежие подменяют их по мере готовности.
/// `limit` — сколько снимков держать (старые по последнему показу уходят); снимки закрытых окон и
/// завершённых приложений убираются, при нехватке памяти кеш очищается.
final class ThumbnailStore {
    nonisolated deinit {}
    private struct Entry {
        let image: NSImage
        let pid: pid_t
        /// Когда снят и с каким размером — свежий снимок не переснимаем.
        let at: TimeInterval
        let pixel: CGFloat
        var used: TimeInterval
    }

    private var entries: [CGWindowID: Entry] = [:]
    private var task: Task<Void, Never>?
    private let log: Logger
    private let limit: Int?
    private var pressure: DispatchSourceMemoryPressure?

    /// Список окон для снимков, общий на оба хранилища: за пару секунд он почти не меняется.
    private static var content: (value: Unchecked<SCShareableContent>, at: TimeInterval)?

    init(log: Logger, limit: Int? = nil) {
        self.log = log
        self.limit = limit
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.removeAll() }
        }
        source.resume()
        pressure = source
    }

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    /// Все снимки.
    var cache: [CGWindowID: NSImage] { entries.mapValues(\.image) }

    /// Снимки этих окон (и отметка, что их показали).
    func images(for ids: [CGWindowID]) -> [CGWindowID: NSImage] {
        let now = ProcessInfo.processInfo.systemUptime
        var out: [CGWindowID: NSImage] = [:]
        for id in ids {
            guard var e = entries[id] else { continue }
            e.used = now
            entries[id] = e
            out[id] = e.image
        }
        return out
    }

    /// Снять окна (не свёрнутые). `onImage` — на главном потоке, по одному окну.
    /// `maxAge` — окна, снятые не раньше стольких секунд назад (и не меньшим размером), не переснимаем.
    func refresh(_ items: [SwitcherItem], maxPixel: CGFloat, maxAge: TimeInterval = 0,
                 onImage: @escaping (CGWindowID, NSImage) -> Void) {
        task?.cancel()
        guard Self.permitted else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let fresh: (SwitcherItem) -> Bool = { [entries] it in
            guard maxAge > 0, let e = entries[it.id] else { return false }
            return now - e.at < maxAge && e.pixel >= maxPixel
        }
        let shot = items.filter { !$0.minimized && !$0.hidden && !fresh($0) }
        let wanted = Set(shot.map(\.id))
        guard !wanted.isEmpty else { return }
        let pids = Dictionary(shot.map { ($0.id, $0.pid) }, uniquingKeysWith: { a, _ in a })
        let log = self.log
        task = Task { [weak self] in
            let content: SCShareableContent
            // Свежий список окон (до 2 с) берём из кеша, если в нём есть все нужные окна.
            if let c = Self.content, ProcessInfo.processInfo.systemUptime - c.at < 2,
               wanted.isSubset(of: Set(c.value.value.windows.map(\.windowID))) {
                content = c.value.value
            } else {
                do {
                    content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                } catch {
                    log.error("Переключатель: список окон для превью не получен: \(error.localizedDescription, privacy: .public)")
                    return
                }
                Self.content = (Unchecked(content), ProcessInfo.processInfo.systemUptime)
            }
            guard !Task.isCancelled else { return }
            let windows = content.windows.filter { wanted.contains($0.windowID) }
            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                for w in windows {
                    let id = w.windowID
                    // Размер — по свежей рамке окна от WindowServer: рамка в кешированном списке могла устареть.
                    let frame = Self.currentFrame(id) ?? w.frame
                    let scale = min(maxPixel / max(frame.width, frame.height), 2)
                    let filter = SCContentFilter(desktopIndependentWindow: w)
                    let cfg = SCStreamConfiguration()
                    cfg.width = max(Int(frame.width * scale), 16)
                    cfg.height = max(Int(frame.height * scale), 16)
                    cfg.showsCursor = false
                    cfg.ignoreShadowsSingleWindow = true
                    let box = Unchecked((filter, cfg))
                    group.addTask {
                        let img = try? await SCScreenshotManager.captureImage(contentFilter: box.value.0, configuration: box.value.1)
                        return (id, img)
                    }
                }
                var got = 0
                defer { log.info("Переключатель: превью \(got) из \(windows.count)") }
                for await (id, img) in group {
                    guard let img, !Task.isCancelled else { continue }
                    got += 1
                    let ns = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
                    let boxed = Unchecked(ns)
                    let pid = pids[id] ?? 0
                    await MainActor.run {
                        guard let self, !Task.isCancelled else { return }
                        let t = ProcessInfo.processInfo.systemUptime
                        self.entries[id] = Entry(image: boxed.value, pid: pid, at: t, pixel: maxPixel, used: t)
                        self.trim()
                        onImage(id, boxed.value)
                    }
                }
            }
        }
    }

    /// Текущая рамка окна по WindowServer (один дешёвый запрос на окно).
    private nonisolated static func currentFrame(_ id: CGWindowID) -> CGRect? {
        guard let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as NSArray?,
              let w = raw.firstObject as? NSDictionary,
              let b = w[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: b as CFDictionary)
    }

    /// Остановить съёмку (панель ушла — снимки никто не увидит).
    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Убрать снимки окон, которых больше нет.
    func prune(keeping ids: Set<CGWindowID>) {
        entries = entries.filter { ids.contains($0.key) }
    }

    /// Убрать снимки окон приложения, которых у него больше нет, и снимки завершённых приложений.
    func prune(pid: pid_t, keeping ids: Set<CGWindowID>) {
        var alive: [pid_t: Bool] = [:]
        entries = entries.filter { id, e in
            if e.pid == pid { return ids.contains(id) }
            if let a = alive[e.pid] { return a }
            let a = NSRunningApplication(processIdentifier: e.pid) != nil
            alive[e.pid] = a
            return a
        }
    }

    func removeAll() {
        entries = [:]
    }

    /// Сверх лимита — убираем давно не показанные.
    private func trim() {
        guard let limit, entries.count > limit else { return }
        let old = entries.sorted { $0.value.used < $1.value.used }.prefix(entries.count - limit).map(\.key)
        old.forEach { entries[$0] = nil }
    }
}

nonisolated struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ v: T) { value = v }
}
