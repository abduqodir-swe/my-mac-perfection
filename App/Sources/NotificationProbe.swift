#if DEBUG
import AppKit
import ApplicationServices
import Core

/// Проба (только dev): можно ли читать баннеры уведомлений macOS через Accessibility.
/// Следит за процессом NotificationCenter и при появлении окна пишет его дерево AX в лог.
enum NotificationProbe {
    private static var observer: AXObserver?
    private static let log = Log.logger("NotifProbe")

    static func start() {
        guard observer == nil,
              let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else {
            log.error("NotificationCenter не найден или проба уже идёт")
            return
        }
        let pid = nc.processIdentifier
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, _ in
            let name = notification as String
            MainActor.assumeIsolated {
                NotificationProbe.log.notice("AX событие: \(name, privacy: .public)")
                // Даём баннеру отрисоваться и пишем дерево.
                if name == kAXWindowCreatedNotification as String { NotificationProbe.dump(element, depth: 0) }
            }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else {
            log.error("AXObserverCreate не удался")
            return
        }
        let app = AXUIElementCreateApplication(pid)
        for n in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXUIElementDestroyedNotification] {
            let r = AXObserverAddNotification(obs, app, n as CFString, nil)
            log.notice("Подписка \(n, privacy: .public): \(r.rawValue)")
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        log.notice("Проба уведомлений запущена, pid \(pid)")
        // Что уже открыто у NotificationCenter.
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        log.notice("Окон сейчас: \((windows as? [AXUIElement])?.count ?? -1)")
    }

    static func dumpNow() {
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else { return }
        let app = AXUIElementCreateApplication(nc.processIdentifier)
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        for w in (windows as? [AXUIElement]) ?? [] { dump(w, depth: 0) }
    }

    /// Открыть/закрыть Центр уведомлений нажатием на часы в менюбаре.
    static func toggleCenter() {
        guard let cc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return }
        let app = AXUIElementCreateApplication(cc.processIdentifier)
        // Пункты менюбара ControlCenter: обходим всё дерево до глубины 3.
        var found: [AXUIElement] = []
        func walk(_ e: AXUIElement, _ d: Int) {
            guard d < 4 else { return }
            var ch: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &ch)
            for c in (ch as? [AXUIElement]) ?? [] { found.append(c); walk(c, d + 1) }
        }
        walk(app, 0)
        for item in found {
            var id: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXIdentifierAttribute as CFString, &id)
            if (id as? String)?.contains("clock") == true {
                let r = AXUIElementPerformAction(item, kAXPressAction as CFString)
                log.notice("Часы нажаты: \(r.rawValue)")
                return
            }
        }
        let ids = found.compactMap { e -> String? in
            var id: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXIdentifierAttribute as CFString, &id)
            return id as? String
        }
        log.error("Часы не найдены, id: \(ids.joined(separator: ", "), privacy: .public)")
    }

    static func dump(_ e: AXUIElement, depth: Int) {
        guard depth < 12 else { return }
        func attr(_ name: String) -> String? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v else { return nil }
            if let s = v as? String { return s.isEmpty ? nil : String(s.prefix(120)) }
            return nil
        }
        var actions: CFArray?
        AXUIElementCopyActionNames(e, &actions)
        let line = [attr(kAXRoleAttribute), attr(kAXSubroleAttribute).map { "sub=\($0)" },
                    attr(kAXIdentifierAttribute).map { "id=\($0)" }, attr(kAXTitleAttribute).map { "title=«\($0)»" },
                    attr(kAXDescriptionAttribute).map { "desc=«\($0)»" }, attr(kAXValueAttribute).map { "value=«\($0)»" },
                    (actions as? [String]).flatMap { $0.isEmpty ? nil : "actions=\($0.joined(separator: ","))" }]
            .compactMap { $0 }.joined(separator: " ")
        log.notice("\(String(repeating: "  ", count: depth), privacy: .public)\(line, privacy: .public)")
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children)
        for c in (children as? [AXUIElement]) ?? [] { dump(c, depth: depth + 1) }
    }
}

private struct UncheckedElement: @unchecked Sendable {
    let element: AXUIElement
    init(_ e: AXUIElement) { element = e }
}
#endif
