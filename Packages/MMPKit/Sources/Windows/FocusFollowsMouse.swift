import AppKit
import ApplicationServices
import Core
import os

/// Фокус за курсором: окно под курсором становится активным без щелчка, когда курсор на нём задержался.
/// Два режима: «поднимать» (окно выходит вперёд, через AX — надёжно) и «не поднимать» (ввод идёт в окно,
/// а оно остаётся позади, как в Linux; закрытые вызовы SkyLight — если их нет, работает как «поднимать»).
final class FocusFollowsMouse {
    enum Mode: String, CaseIterable, Identifiable {
        case raise, noRaise
        var id: String { rawValue }
        var title: String {
            switch self {
            case .raise: String(localized: "Поднимать окно")
            case .noRaise: String(localized: "Не поднимать")
            }
        }
    }

    static let enabledKey = ModuleDefaults(moduleID: "windows").key("focus.enabled")
    static let modeKey = ModuleDefaults(moduleID: "windows").key("focus.mode")
    static let delayKey = ModuleDefaults(moduleID: "windows").key("focus.delay")

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var mode: Mode { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .raise }
    static var delay: Double { UserDefaults.standard.object(forKey: delayKey) as? Double ?? 0.18 }

    private let log: Logger
    private var monitor: Any?
    /// Пока активно наше приложение, движения мыши приходят ему, а не в глобальный монитор.
    private var localMonitor: Any?
    private var pending: DispatchWorkItem?
    private var lastPoint: CGPoint = .zero
    /// Окно, над которым ждём, — чтобы не перезапускать задержку на каждом движении внутри него.
    private var target: CGWindowID = 0
    private let own = ProcessInfo.processInfo.processIdentifier
    /// Кто-то ещё занят мышью (переключатель, карта раскладок) — фокус не трогаем.
    var paused: () -> Bool = { false }

    init(log: Logger) { self.log = log }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in self?.moved() }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.moved()
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        monitor = nil
        localMonitor = nil
        pending?.cancel()
        target = 0
    }

    func refresh() { Self.isEnabled ? start() : stop() }

    private func moved() {
        let m = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: m.x, y: top - m.y)
        guard hypot(p.x - lastPoint.x, p.y - lastPoint.y) > 1 else { return }
        lastPoint = p
        guard NSEvent.pressedMouseButtons == 0, !paused(), let hit = Self.window(at: p, own: own) else {
            pending?.cancel(); target = 0; return
        }
        guard hit.id != target else { return }
        target = hit.id
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.focus(hit, at: p) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: work)
    }

    /// Верхнее чужое окно под точкой (AX-координаты). Над Dock, менюбаром, меню и всплывающими окнами — nil.
    /// Над своим окном, которое ловит мышь (настройки, остров), — тоже nil; прозрачные слои пропускаем.
    /// `fresh` — список окон прямо сейчас, без кеша.
    static func window(at p: CGPoint, own: pid_t, fresh: Bool = false) -> (id: CGWindowID, pid: pid_t)? {
        for w in onScreen(fresh: fresh) where w.rect.contains(p) {
            if w.pid == own {
                if catchesMouse(w.id) { return nil }
                continue
            }
            guard w.layer == 0 else { return nil }
            return (w.id, w.pid)
        }
        return nil
    }

    /// Своё окно видно и принимает мышь (не слой эффектов и не подсветка зоны).
    private static func catchesMouse(_ id: CGWindowID) -> Bool {
        guard let w = NSApp.window(withWindowNumber: Int(id)) else { return false }
        return w.isVisible && !w.ignoresMouseEvents
    }

    private struct Shown { let id: CGWindowID; let pid: pid_t; let layer: Int; let rect: CGRect }
    private static var cache: [Shown] = []
    private static var cachedAt: TimeInterval = -1

    /// Список окон на экране. Мышь шлёт до 120 событий в секунду, а запрос к оконному серверу дорогой:
    /// на движениях берём свежий не чаще раза в 0,15 с — за это время окна почти никогда не меняются.
    private static func onScreen(fresh: Bool = false) -> [Shown] {
        let now = ProcessInfo.processInfo.systemUptime
        if !fresh, cachedAt >= 0, now - cachedAt < 0.15 { return cache }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        cache = info.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let id = w[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return Shown(id: id, pid: pid, layer: w[kCGWindowLayer as String] as? Int ?? 0,
                         rect: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0))
        }
        cachedAt = now
        return cache
    }

    private func focus(_ hit: (id: CGWindowID, pid: pid_t), at p: CGPoint) {
        guard Self.isEnabled, target == hit.id, NSEvent.pressedMouseButtons == 0, !paused() else { return }
        // Курсор всё ещё над этим окном, и меню нигде не открыто. Список — свежий: за задержку
        // под курсором могло появиться другое окно.
        guard Self.window(at: lastPoint, own: own, fresh: true)?.id == hit.id, !Self.menuOpen() else { return }
        guard let app = NSRunningApplication(processIdentifier: hit.pid), app.activationPolicy == .regular else { return }
        let axApp = AXUIElementCreateApplication(hit.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        guard let w = AX.elements(axApp, kAXWindowsAttribute).first(where: { WindowCatalog.axWindowID($0) == hit.id }) else { return }
        // Уже в фокусе — ничего.
        if app.isActive, let focused = AX.element(axApp, kAXFocusedWindowAttribute), WindowCatalog.axWindowID(focused) == hit.id { return }
        guard AX.string(w, kAXSubroleAttribute) == kAXStandardWindowSubrole else { return }
        if Self.mode == .noRaise, SkyLight.focusWithoutRaise(pid: hit.pid, window: hit.id) {
            AX.set(w, kAXMainAttribute, true)
            log.debug("Фокус без подъёма: \(app.bundleIdentifier ?? "?", privacy: .public)")
            return
        }
        AX.set(axApp, kAXFrontmostAttribute, true)
        AX.set(w, kAXMainAttribute, true)
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        log.debug("Фокус: \(app.bundleIdentifier ?? "?", privacy: .public)")
    }

    /// Открыто меню (менюбар, контекстное) — окно уровня всплывающего меню на экране.
    private static func menuOpen() -> Bool {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let menu = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return info.contains { ($0[kCGWindowLayer as String] as? Int) == menu }
    }
}

/// Закрытые вызовы SkyLight для фокуса без подъёма окна. Загружаются при первом обращении;
/// нет символов (новая macOS) — `focusWithoutRaise` возвращает false, и включается обычный фокус.
enum SkyLight {
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> CGError
    private typealias PostRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    private static let symbols: (SetFront, PostRecord, GetPSN)? = {
        guard let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let a = dlsym(sl, "_SLPSSetFrontProcessWithOptions"), let b = dlsym(sl, "SLPSPostEventRecordTo"),
              let c = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessForPID") else { return nil }
        return (unsafeBitCast(a, to: SetFront.self), unsafeBitCast(b, to: PostRecord.self), unsafeBitCast(c, to: GetPSN.self))
    }()

    static var available: Bool { symbols != nil }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let spaceSymbols: (MainConnection, SpacesForWindows)? = {
        guard let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let a = dlsym(sl, "SLSMainConnectionID"), let b = dlsym(sl, "SLSCopySpacesForWindows") else { return nil }
        return (unsafeBitCast(a, to: MainConnection.self), unsafeBitCast(b, to: SpacesForWindows.self))
    }()

    /// Какие из окон числятся на каком-либо рабочем столе (по одному запросу на окно).
    /// Нет символов — считаем, что все (лучше лишнее окно, чем потерянное).
    static func windowsInSpaces(_ ids: [CGWindowID]) -> Set<CGWindowID> {
        guard let (main, spaces) = spaceSymbols else { return Set(ids) }
        let cid = main()
        var result = Set<CGWindowID>()
        for id in ids {
            let arr = [NSNumber(value: id)] as CFArray
            if let s = spaces(cid, 0x7, arr)?.takeRetainedValue(), CFArrayGetCount(s) > 0 { result.insert(id) }
        }
        return result
    }

    static func focusWithoutRaise(pid: pid_t, window id: CGWindowID) -> Bool {
        guard let (setFront, post, getPSN) = symbols else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        // Процесс — передним (меню и ввод), окно — ключевым, без подъёма.
        guard setFront(&psn, id, 0x200) == .success else { return false }
        for kind: UInt8 in [0x01, 0x02] {
            var bytes = [UInt8](repeating: 0, count: 0xf8)
            bytes[0x04] = 0xf8
            bytes[0x08] = kind
            bytes[0x3a] = 0x10
            withUnsafeBytes(of: id) { for (i, b) in $0.enumerated() { bytes[0x3c + i] = b } }
            for i in 0x20..<0x30 { bytes[i] = 0xff }
            _ = bytes.withUnsafeMutableBufferPointer { post(&psn, $0.baseAddress!) }
        }
        return true
    }
}
