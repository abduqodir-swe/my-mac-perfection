import AppKit
import ApplicationServices
import Core
import os

/// Зелёная кнопка разворачивает окно на весь экран (кроме менюбара и Dock), а не уводит его
/// на отдельный полноэкранный стол. Повторный клик — прежний размер. С ⌥ — как в macOS.
final class GreenZoom {
    nonisolated deinit {}
    static let enabledKey = ModuleDefaults(moduleID: "windows").key("zoom.enabled")
    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    private var saved: [(window: AXUIElement, frame: CGRect)] = []
    private let log: Logger

    init(log: Logger) { self.log = log }

    /// Нужен ли этому клику хит-тест (включено и нет ⌥).
    func wants(_ event: CGEvent) -> Bool { isEnabled && !event.flags.contains(.maskAlternate) }

    /// Нажатие мыши: если это зелёная кнопка — забираем клик и разворачиваем сами.
    /// `hit` — элемент под курсором (один хит-тест на клик делает вызывающий).
    func mouseDown(_ event: CGEvent, hit: AXUIElement?) -> Bool {
        guard wants(event), let e = hit,
              AX.string(e, kAXSubroleAttribute) == kAXFullScreenButtonSubrole,
              let w = AX.element(e, kAXWindowAttribute) ?? AX.element(e, kAXParentAttribute) else { return false }
        // Окно уже на полном экране macOS: зелёная кнопка выводит из него — клик не трогаем.
        if AX.bool(w, "AXFullScreen") { return false }
        // Окно, которому нельзя менять размер, — клик не трогаем: пусть решает macOS.
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(w, kAXSizeAttribute as CFString, &settable) == .success, settable.boolValue else {
            log.info("Окна: зелёная кнопка — размер не меняется, клик обычный")
            return false
        }
        let box = UncheckedAX(w)
        DispatchQueue.main.async { [weak self] in self?.toggle(box.element) }
        return true
    }

    func debugToggle(_ w: AXUIElement) { toggle(w) }

    private func toggle(_ w: AXUIElement) {
        guard let actual = AX.frame(w) else { return }
        // Окно ещё едет после прошлого клика (двойной клик) — решаем по рамке, куда оно едет,
        // иначе в прежний размер запишется промежуточная рамка.
        let f = WindowMotion.target(of: w) ?? actual
        guard let target = AX.visibleFrame(containing: f) else { return }
        let i = saved.firstIndex { CFEqual($0.window, w) }
        let zoomed = abs(f.minX - target.minX) < 8 && abs(f.minY - target.minY) < 8
            && abs(f.width - target.width) < 16 && abs(f.height - target.height) < 16
        let app = NSRunningApplication(processIdentifier: AX.pid(w))?.bundleIdentifier ?? "?"
        if zoomed, let i {
            WindowAnimator.animate(w, from: actual, to: saved[i].frame)
            saved.remove(at: i)
            log.info("Окна: \(app, privacy: .public) — прежний размер")
        } else if zoomed {
            // Окно уже на весь экран, а прежнего размера нет — уменьшаем до 75 % по центру.
            let r = target.insetBy(dx: target.width * 0.125, dy: target.height * 0.125)
            WindowAnimator.animate(w, from: actual, to: r)
            log.info("Окна: \(app, privacy: .public) — уже было на весь экран, уменьшено до 75 %")
        } else {
            if let i { saved.remove(at: i) }
            saved.append((w, f))
            if saved.count > 50 { saved.removeFirst() }
            WindowAnimator.animate(w, from: actual, to: target)
            log.info("Окна: \(app, privacy: .public) — на весь экран \(Int(f.width))×\(Int(f.height)) → \(Int(target.width))×\(Int(target.height))")
        }
        Haptics.tap()
    }

    func reset() { saved = [] }
}

/// Клик по иконке приложения в Dock, когда оно уже на переднем плане: свернуть окна, скрыть
/// или перебрать окна по очереди. Если видимых окон нет (всё свёрнуто) — клик обычный, macOS развернёт.
final class DockClick {
    nonisolated deinit {}
    enum Action: String, CaseIterable {
        case minimize, hide, cycle
        var title: String {
            switch self {
            case .minimize: String(localized: "Свернуть")
            case .hide: String(localized: "Скрыть")
            case .cycle: String(localized: "Перебрать окна")
            }
        }
    }

    static let enabledKey = ModuleDefaults(moduleID: "windows").key("dock.enabled")
    static let actionKey = ModuleDefaults(moduleID: "windows").key("dock.action")
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var action: Action { Action(rawValue: UserDefaults.standard.string(forKey: Self.actionKey) ?? "") ?? .minimize }

    private let log: Logger
    init(log: Logger) { self.log = log }

    /// Нажатие по значку активного приложения: действие ждёт отпускания. Нажатие не забираем —
    /// иначе Dock не покажет меню по удержанию и не даст перетащить значок.
    private var pending: (location: CGPoint, at: TimeInterval, pid: pid_t)?
    /// Сдвиг больше этого — перетаскивание значка, удержание дольше — меню Dock: действие не выполняем.
    private static let maxDistance: CGFloat = 4
    private static let maxHold: TimeInterval = 0.3

    /// Нужен ли этому клику хит-тест: включено, нет модификаторов, курсор в полосе Dock
    /// и системный Dock не спрятан нашим (тогда по нему не кликнуть — хит-тест впустую).
    func wants(_ event: CGEvent) -> Bool {
        isEnabled && event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
            && !Self.systemDockSuppressed && DockStrip.contains(ax: event.location)
    }

    /// Системный Dock убран нашим Доком (автоскрытие с огромной задержкой). Читаем не чаще раза в 3 с.
    private static var suppressedCache: (value: Bool, at: TimeInterval)?
    private static var systemDockSuppressed: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let c = suppressedCache, now - c.at < 3 { return c.value }
        let d = UserDefaults(suiteName: "com.apple.dock")
        let value = (d?.bool(forKey: "autohide") ?? false) && (d?.double(forKey: "autohide-delay") ?? 0) >= 100
        suppressedCache = (value, now)
        return value
    }

    /// `hit` — элемент под курсором (один хит-тест на клик делает вызывающий).
    func mouseDown(_ event: CGEvent, hit: AXUIElement?) {
        pending = nil
        guard wants(event), let e = hit,
              AX.string(e, kAXRoleAttribute) == "AXDockItem",
              AX.string(e, kAXSubroleAttribute) == "AXApplicationDockItem",
              let url = Self.url(e), let bid = Bundle(url: url)?.bundleIdentifier,
              let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == bid else { return }
        // Видимые окна спрашиваем у оконного сервера, а не у приложения: зависшее приложение
        // не должно держать клик в перехватчике. Свёрнутые и скрытые окна на экране не числятся.
        let pid = front.processIdentifier
        guard WindowList.onScreen(maxAge: 0).contains(where: { $0.pid == pid && $0.layer == 0 }) else { return }
        pending = (event.location, Self.time(event), pid)
    }

    /// Время самого события (с), а не обработки: задержка доставки не считается удержанием.
    private static func time(_ event: CGEvent) -> TimeInterval {
        NSEvent(cgEvent: event)?.timestamp ?? ProcessInfo.processInfo.systemUptime
    }

    func mouseDragged(_ event: CGEvent) {
        guard let p = pending else { return }
        if hypot(event.location.x - p.location.x, event.location.y - p.location.y) > Self.maxDistance { pending = nil }
    }

    /// Отпускание: короткий клик на месте — выполняем действие (после того как Dock обработал клик сам).
    func mouseUp(_ event: CGEvent) {
        guard let p = pending else { return }
        pending = nil
        guard hypot(event.location.x - p.location.x, event.location.y - p.location.y) <= Self.maxDistance,
              Self.time(event) - p.at <= Self.maxHold else { return }
        let pid = p.pid
        let action = self.action
        // Клик доходит и до Dock: он активирует приложение и шлёт ему «открыть снова». Ждём, пока это
        // отработает, иначе приложение без видимых окон тут же развернёт свёрнутое.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            // Скрытие: обычных окон AX нет (у сервера было окно другого рода) — клик обычный.
            // Свернуть и перебрать без окон и так ничего не делают.
            if action == .hide, AX.windows(of: pid, visibleOnly: true).isEmpty { return }
            self?.perform(action, pid: pid)
        }
    }

    private static func url(_ e: AXUIElement) -> URL? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXURLAttribute as CFString, &v) == .success else { return nil }
        return v as? URL
    }

    func debugPerform(_ action: Action, pid: pid_t) { perform(action, pid: pid) }

    /// Щелчок по значку активного приложения в нашем Доке (модуль «Док»): действие сразу.
    func performFromOwnDock(pid: pid_t) -> Bool {
        guard isEnabled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !AX.windows(of: pid, visibleOnly: true).isEmpty else { return false }
        perform(action, pid: pid)
        return true
    }

    private func perform(_ action: Action, pid: pid_t) {
        let windows = AX.windows(of: pid, visibleOnly: true)
        switch action {
        case .hide:
            NSRunningApplication(processIdentifier: pid)?.hide()
        case .minimize:
            windows.forEach { AX.set($0, kAXMinimizedAttribute, true) }
        case .cycle:
            // Окна AX идут спереди назад: поднимаем следующее; одно окно — свернуть.
            guard windows.count > 1 else { windows.forEach { AX.set($0, kAXMinimizedAttribute, true) }; return }
            let next = windows[1]
            AXUIElementPerformAction(next, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(next, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }
}

/// Закрыл последнее окно — приложение завершается (как в Windows). Следим за окнами активного
/// приложения: AXObserver на создание окон и уничтожение каждого окна. Исключения — список.
final class QuitOnLastWindow {
    nonisolated deinit {}
    static let enabledKey = ModuleDefaults(moduleID: "windows").key("quit.enabled")
    static let exceptionsKey = ModuleDefaults(moduleID: "windows").key("quit.exceptions")
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    /// По умолчанию не закрываем: Finder, мессенджеры, музыку, почту — им положено жить без окон.
    static let defaultExceptions = [
        "com.apple.finder", "com.apple.Music", "com.apple.mail", "com.apple.MobileSMS", "com.apple.iCal",
        "com.spotify.client", "ru.yandex.desktop.music", "ru.keepcoder.Telegram", "com.tdesktop.Telegram",
        "net.whatsapp.WhatsApp", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.Podcasts",
        "com.apple.FaceTime", "com.apple.systempreferences",
    ]

    static var exceptions: [String] {
        get { UserDefaults.standard.stringArray(forKey: exceptionsKey) ?? defaultExceptions }
        set { UserDefaults.standard.set(newValue, forKey: exceptionsKey) }
    }

    private let log: Logger
    private var observer: AXObserver?
    private var watchedPid: pid_t = 0
    private var activation: NSObjectProtocol?
    private var pending: DispatchWorkItem?

    init(log: Logger) { self.log = log }

    func start() {
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier ?? 0
            MainActor.assumeIsolated { self?.watch(pid) }
        }
        if let front = NSWorkspace.shared.frontmostApplication { watch(front.processIdentifier) }
    }

    func stop() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        unwatch()
    }

    private var retry: DispatchWorkItem?

    private func watch(_ pid: pid_t, attempt: Int = 0) {
        guard pid != watchedPid else { return }
        retry?.cancel()
        unwatch()
        guard isEnabled, pid > 0, pid != getpid() else { return }
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let me = Unmanaged<QuitOnLastWindow>.fromOpaque(refcon).takeUnretainedValue()
            let name = notification as String
            let box = UncheckedAX(element)
            MainActor.assumeIsolated { me.event(name, box.element) }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        let app = AXUIElementCreateApplication(pid)
        let r1 = AXObserverAddNotification(obs, app, kAXWindowCreatedNotification as CFString, ref)
        // Только что запущенное приложение ещё не отвечает AX — подписка не встаёт. Повторяем
        // каждые полсекунды до 3 с, иначе закрытие его окон останется незамеченным.
        guard r1 == .success || r1 == .notificationAlreadyRegistered else {
            if attempt < 6 {
                let work = DispatchWorkItem { [weak self] in
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                    self?.watch(pid, attempt: attempt + 1)
                }
                retry = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            }
            return
        }
        var codes: [Int32] = []
        for w in AX.windows(of: pid) {
            codes.append(AXObserverAddNotification(obs, w, kAXUIElementDestroyedNotification as CFString, ref).rawValue)
        }
        log.debug("Окна: слежу за pid \(pid): создание=\(r1.rawValue) окна=\(codes.map(String.init).joined(separator: ","), privacy: .public)")
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        watchedPid = pid
    }

    private func unwatch() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        watchedPid = 0
        pending?.cancel()
    }

    private func event(_ name: String, _ element: AXUIElement) {
        log.debug("Окна: событие \(name, privacy: .public)")
        if name == kAXWindowCreatedNotification as String, let observer {
            AXObserverAddNotification(observer, element, kAXUIElementDestroyedNotification as CFString,
                                      Unmanaged.passUnretained(self).toOpaque())
        } else if name == kAXUIElementDestroyedNotification as String {
            check(watchedPid)
        }
    }

    /// Окно закрылось: если у приложения не осталось окон (и через полсекунды тоже) — завершить.
    private func check(_ pid: pid_t) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isEnabled,
                  let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier, !Self.exceptions.contains(bid),
                  !bid.hasPrefix("local.mymacperfection"), !bid.hasPrefix("com.mymacperfection"),
                  AX.windows(of: pid).isEmpty else { return }
            // Перепроверка: часть приложений закрывает окно и тут же открывает новое.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard AX.windows(of: pid).isEmpty, !app.isTerminated else { return }
                // AX видит только текущий стол: окна на других столах берём из WindowServer.
                guard WindowCatalog.list(only: pid).isEmpty else {
                    self.log.debug("Окна: у \(bid, privacy: .public) есть окна на других столах — не выхожу")
                    return
                }
                self.log.info("Окна: последнее окно закрыто — выхожу из \(bid, privacy: .public)")
                app.terminate()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}

/// AXUIElement через границу изоляции (вызовы только на главном потоке).
struct UncheckedAX: @unchecked Sendable {
    let element: AXUIElement
    init(_ e: AXUIElement) { element = e }
}
