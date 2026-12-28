import AppKit
import ApplicationServices
import Core
import os

/// Фокус за курсором: окно под курсором становится активным без щелчка, когда курсор на нём задержался.
/// Два режима: «поднимать» (окно выходит вперёд, через AX — надёжно) и «не поднимать» (ввод идёт в окно,
/// а оно остаётся позади, как в Linux; закрытые вызовы SkyLight — если их нет, работает как «поднимать»).
final class FocusFollowsMouse {
    nonisolated deinit {}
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
    /// Рамка окна под курсором (из списка окон) — пока курсор в ней, список не торопимся обновлять.
    private var targetRect: CGRect = .null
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
        targetRect = .null
    }

    func refresh() { Self.isEnabled ? start() : stop() }

    private func moved() {
        let m = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: m.x, y: top - m.y)
        guard hypot(p.x - lastPoint.x, p.y - lastPoint.y) > 1 else { return }
        lastPoint = p
        // Курсор всё ещё над тем же окном — список окон годится и постарше: новое окно поверх
        // заметим чуть позже, а перед самим фокусом список всё равно берётся свежим.
        let age = targetRect.contains(p) ? 0.5 : 0.15
        guard NSEvent.pressedMouseButtons == 0, !paused(),
              let shown = Self.shown(at: p, own: own, in: WindowList.onScreen(maxAge: age)) else {
            pending?.cancel(); target = 0; targetRect = .null; return
        }
        let hit = (id: shown.id, pid: shown.pid)
        targetRect = shown.rect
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
        shown(at: p, own: own, in: WindowList.onScreen(maxAge: fresh ? 0 : 0.15)).map { ($0.id, $0.pid) }
    }

    private static func shown(at p: CGPoint, own: pid_t, in list: [WindowList.Shown]) -> WindowList.Shown? {
        for w in list where w.rect.contains(p) {
            if w.pid == own {
                if WindowList.catchesMouse(w.id) { return nil }
                continue
            }
            guard w.layer == 0 else { return nil }
            return w
        }
        return nil
    }

    private func focus(_ hit: (id: CGWindowID, pid: pid_t), at p: CGPoint) {
        guard Self.isEnabled, target == hit.id, NSEvent.pressedMouseButtons == 0, !paused() else { return }
        // Курсор всё ещё над этим окном, и меню нигде не открыто. Список — свежий (один на обе проверки):
        // за задержку под курсором могло появиться другое окно.
        let list = WindowList.onScreen(maxAge: 0)
        guard Self.shown(at: lastPoint, own: own, in: list)?.id == hit.id, !WindowList.menuOpen else { return }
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

/// Окна на экране из WindowServer (координаты AX), спереди назад. Без обращений к приложениям:
/// оконный сервер отвечает всегда. Словари читаем напрямую, без перевода в словари Swift.
enum WindowList {
    struct Shown { let id: CGWindowID; let pid: pid_t; let layer: Int; let rect: CGRect }

    private static var cache: [Shown] = []
    private static var cachedAt: TimeInterval = -1
    /// В последнем списке есть окно уровня всплывающего меню (менюбар, контекстное меню).
    private(set) static var menuOpen = false

    /// Список не старше `maxAge` секунд (0 — прямо сейчас). Мышь шлёт до 120 событий в секунду,
    /// а запрос к оконному серверу не бесплатный — на движениях хватает списка чуть постарше.
    static func onScreen(maxAge: TimeInterval) -> [Shown] {
        let now = ProcessInfo.processInfo.systemUptime
        if maxAge > 0, cachedAt >= 0, now - cachedAt < maxAge { return cache }
        let menu = Int(CGWindowLevelForKey(.popUpMenuWindow))
        var result: [Shown] = []
        var sawMenu = false
        if let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) {
            let arr = raw as NSArray
            result.reserveCapacity(arr.count)
            for case let w as NSDictionary in arr {
                let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
                if layer == menu { sawMenu = true }
                guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.01,
                      let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      let b = w[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
                result.append(Shown(id: id, pid: pid, layer: layer, rect: rect))
            }
        }
        cache = result
        cachedAt = now
        menuOpen = sawMenu
        return result
    }

    /// Своё окно видно и принимает мышь (не слой эффектов и не подсветка зоны).
    static func catchesMouse(_ id: CGWindowID) -> Bool {
        guard let w = NSApp.window(withWindowNumber: Int(id)) else { return false }
        return w.isVisible && !w.ignoresMouseEvents
    }

    /// Верхнее окно под точкой из обычных и плавающих слоёв (0…8). Меню, Dock, слои эффектов и свои окна,
    /// которые не ловят мышь, пропускаем: это лишь предварительный отбор, решение потом принимает AX.
    static func topWindow(at p: CGPoint, maxAge: TimeInterval) -> Shown? {
        let own = ProcessInfo.processInfo.processIdentifier
        for w in onScreen(maxAge: maxAge) where (0...8).contains(w.layer) && w.rect.contains(p) {
            if w.pid == own, !catchesMouse(w.id) { continue }
            return w
        }
        return nil
    }

    /// Рамка окна сейчас — одним запросом к оконному серверу. Окна нет — nil.
    static func bounds(of id: CGWindowID) -> CGRect? {
        // Массив номеров окон: сами номера лежат в ячейках массива, без объектов-обёрток.
        if let ptr = UnsafeRawPointer(bitPattern: UInt(id)) {
            var values: [UnsafeRawPointer?] = [ptr]
            if let ids = CFArrayCreate(nil, &values, 1, nil),
               let desc = CGWindowListCreateDescriptionFromArray(ids),
               let w = (desc as NSArray).firstObject as? NSDictionary,
               let b = w[kCGWindowBounds as String] as? NSDictionary,
               let r = CGRect(dictionaryRepresentation: b as CFDictionary) {
                return r
            }
        }
        return onScreen(maxAge: 0).first { $0.id == id }?.rect
    }
}
