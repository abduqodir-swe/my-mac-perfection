import AppKit
import Darwin

/// Mission Control показывает системный Dock, даже спрятанный: задержка появления там не действует.
/// На это время наш Док уходит, чтобы на экране не было двух.
///
/// Постоянного опроса нет. Оконный сервер сообщает о каждом новом окне (Mission Control при открытии создаёт
/// свои), и только тогда полсекунды смотрим на одно известное окно — полосу системного Dock. Вышла — следим,
/// пока не уйдёт. Прежние события Универсального доступа (AXExpose…) на macOS 27 не приходят (проверено 23.12.2026).
/// Вызовы закрытые: не нашлись — Док просто работает без этого.
final class SystemDockWatch {
    nonisolated deinit {}
    /// true — полоса системного Dock на экране, false — ушла.
    var onChange: ((Bool) -> Void)?

    private(set) var showing = false
    private var timer: Timer?
    /// До какого момента смотреть после последнего события.
    private var until = Date.distantPast
    private var bar: (pid: pid_t, ids: [CGWindowID]) = (0, [])

    /// Кому передавать события: обработчик оконного сервера — функция C, без своего контекста.
    private static weak var current: SystemDockWatch?

    private typealias Handler = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void
    private typealias Register = @convention(c) (Int32, Handler, UInt32, UnsafeMutableRawPointer?) -> Int32
    private typealias Connection = @convention(c) () -> Int32
    /// Появилось окно.
    private static let windowCreated: UInt32 = 1325
    private static let handler: Handler = { _, _, _, _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { SystemDockWatch.current?.windowAppeared() } }
    }

    func start() {
        Self.current = self
        Self.call("SLSRegisterConnectionNotifyProc")
    }

    func stop() {
        guard Self.current === self else { return }
        Self.current = nil
        Self.call("SLSRemoveConnectionNotifyProc")
        timer?.invalidate()
        timer = nil
        showing = false
    }

    private static func call(_ name: String) {
        guard let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let c = dlsym(sl, "SLSMainConnectionID"), let f = dlsym(sl, name) else { return }
        _ = unsafeBitCast(f, to: Register.self)(unsafeBitCast(c, to: Connection.self)(), handler, windowCreated, nil)
    }

    private func windowAppeared() {
        until = Date().addingTimeInterval(0.5)
        guard timer == nil else { return }
        check()
        let t = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func check() {
        let on = barOnScreen()
        if on != showing {
            showing = on
            onChange?(on)
        }
        if !on, Date() > until {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Полоса системного Dock на экране. Спрашиваем только про её окно — весь список окон не читаем.
    private func barOnScreen() -> Bool {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return false }
        if bar.pid != pid || bar.ids.isEmpty { bar = (pid, Self.findBar(pid)) }
        guard !bar.ids.isEmpty else { return false }
        let ids = bar.ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let list = ids.withUnsafeBufferPointer { p -> [[String: Any]] in
            let raw = UnsafeMutablePointer(mutating: p.baseAddress)
            guard let a = CFArrayCreate(nil, raw, p.count, nil) else { return [] }
            return CGWindowListCreateDescriptionFromArray(a) as? [[String: Any]] ?? []
        }
        // Окно пересоздали — в следующий раз найдём новое.
        if list.isEmpty { bar.ids = [] }
        return list.contains { $0[kCGWindowIsOnscreen as String] as? Bool == true }
    }

    private static func findBar(_ pid: pid_t) -> [CGWindowID] {
        let level = Int(CGWindowLevelForKey(.dockWindow))
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == level }
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
    }
}
