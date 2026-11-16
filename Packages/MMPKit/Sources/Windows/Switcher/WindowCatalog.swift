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

        // Порядок окон на экране — от переднего к заднему.
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var order: [CGWindowID: Int] = [:]
        for (i, w) in info.enumerated() {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, byPID[pid] != nil else { continue }
            order[id] = i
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
                let minimized = AX.bool(w, kAXMinimizedAttribute)
                guard sub == kAXStandardWindowSubrole || (minimized && sub == kAXDialogSubrole) else { continue }
                guard let f = AX.frame(w), f.width >= 60, f.height >= 40 else { continue }
                let onScreen = order[id]
                // Обычное окно не на экране и не свёрнуто — на другом столе или служебное: пропускаем.
                if onScreen == nil, !minimized, !app.isHidden { continue }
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
        let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var candidates: [(CGWindowID, [String: Any])] = []
        for w in all {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID, !known.contains(id), order[id] == nil,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, let app = byPID[pid], !app.isHidden,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (b["Width"] ?? 0) >= 120, (b["Height"] ?? 0) >= 80 else { continue }
            candidates.append((id, w))
        }
        // Настоящее окно стола числится хотя бы на одном рабочем столе; спрятанные служебные — ни на одном.
        let inSpace = SkyLight.windowsInSpaces(candidates.map(\.0))
        for (i, (id, w)) in candidates.enumerated() where inSpace.contains(id) {
            let pid = w[kCGWindowOwnerPID as String] as! pid_t
            let app = byPID[pid]!
            let b = w[kCGWindowBounds as String] as! [String: CGFloat]
            let item = SwitcherItem(
                id: id, pid: pid, appName: app.localizedName ?? "?", bundleID: app.bundleIdentifier,
                icon: app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle),
                title: w[kCGWindowName as String] as? String ?? "",
                frame: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0),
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
final class ThumbnailStore {
    private(set) var cache: [CGWindowID: NSImage] = [:]
    private var task: Task<Void, Never>?
    private let log: Logger

    init(log: Logger) { self.log = log }

    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    /// Снять окна (не свёрнутые). `onImage` — на главном потоке, по одному окну.
    func refresh(_ items: [SwitcherItem], maxPixel: CGFloat, onImage: @escaping (CGWindowID, NSImage) -> Void) {
        task?.cancel()
        guard Self.permitted else { return }
        let wanted = Set(items.filter { !$0.minimized && !$0.hidden }.map(\.id))
        guard !wanted.isEmpty else { return }
        let log = self.log
        task = Task { [weak self] in
            let content: SCShareableContent
            do {
                content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            } catch {
                log.error("Переключатель: список окон для превью не получен: \(error.localizedDescription, privacy: .public)")
                return
            }
            let windows = content.windows.filter { wanted.contains($0.windowID) }
            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                for w in windows {
                    let id = w.windowID
                    let scale = min(maxPixel / max(w.frame.width, w.frame.height), 2)
                    let filter = SCContentFilter(desktopIndependentWindow: w)
                    let cfg = SCStreamConfiguration()
                    cfg.width = max(Int(w.frame.width * scale), 16)
                    cfg.height = max(Int(w.frame.height * scale), 16)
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
                    await MainActor.run {
                        self?.cache[id] = boxed.value
                        onImage(id, boxed.value)
                    }
                }
            }
        }
    }

    /// Убрать снимки окон, которых больше нет.
    func prune(keeping ids: Set<CGWindowID>) {
        cache = cache.filter { ids.contains($0.key) }
    }
}

nonisolated struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ v: T) { value = v }
}
