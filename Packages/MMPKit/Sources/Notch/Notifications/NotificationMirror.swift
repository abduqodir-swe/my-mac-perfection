import AppKit
import ApplicationServices
import os

/// Уведомление macOS, перенесённое в остров.
struct MirroredNote: Equatable, Identifiable {
    let id: String
    let appName: String
    let title: String
    let subtitle: String?
    let body: String?
    let bundleID: String?

    var icon: NSImage? {
        bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}

/// Уведомления macOS в острове. Баннеры читаются через Accessibility из процесса NotificationCenter
/// (проверено на macOS 27.3: элемент `AXNotificationCenterBanner`, поля с id title/subtitle/body,
/// действия «Показать» и «Закрыть»). Системный баннер можно закрыть — тогда виден только наш
/// (по умолчанию выключено: закрытый баннер не попадает в Центр уведомлений на экране блокировки).
/// Список уведомлений (открытый Центр уведомлений) не трогаем.
final class NotificationMirror {
    nonisolated deinit {}
    /// Показать уведомление в острове; true — строка действительно показана (только тогда баннер можно закрыть).
    var onNote: ((MirroredNote) -> Bool)?

    private let log: Logger
    private var observer: AXObserver?
    private var pid: pid_t = 0
    private var seen: [String: Date] = [:]
    private var launchObserver: NSObjectProtocol?
    /// Отложенный разбор: один баннер приходит пачкой уведомлений о новых элементах — разбираем раз на пачку.
    private var scanWork: DispatchWorkItem?
    /// Сколько ждать ответа NotificationCenter на каждый запрос: занятый процесс не должен вешать остров.
    private static let axTimeout: Float = 0.25

    static let enabledKey = "module.notch.notifications"
    static let dismissKey = "module.notch.notifications.dismiss"
    static let bundleID = "com.apple.notificationcenterui"

    init(log: Logger) {
        self.log = log
        // По умолчанию зеркало уведомлений и скрытие баннеров выключены; сохранённый выбор пользователя остаётся как был.
        UserDefaults.standard.register(defaults: [Self.enabledKey: false, Self.dismissKey: false])
    }

    func start() {
        attach()
        // NotificationCenter перезапускается системой — переподключаемся.
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { if id == Self.bundleID { self?.attach() } }
        }
    }

    func stop() {
        detach()
        if let launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(launchObserver) }
        launchObserver = nil
    }

    private func attach() {
        detach()
        guard AXIsProcessTrusted(),
              let nc = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else { return }
        pid = nc.processIdentifier
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<NotificationMirror>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.scheduleScan() }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let app = AXUIElementCreateApplication(pid)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXWindowCreatedNotification, kAXCreatedNotification] {
            AXObserverAddNotification(obs, app, n as CFString, ref)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        log.info("Уведомления: слежу за NotificationCenter")
    }

    private func detach() {
        scanWork?.cancel()
        scanWork = nil
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
    }

    /// Разобрать окна через 0.1 с после первого уведомления пачки; остальные уведомления пачки разбор уже ждёт.
    private func scheduleScan() {
        guard scanWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scanWork = nil
            self.scan()
        }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    // MARK: Разбор

    /// Новые баннеры в окнах NotificationCenter. Список уведомлений (много баннеров, большое окно) пропускаем.
    private func scan() {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.axTimeout)
        var windows: CFTypeRef?
        // NotificationCenter не отвечает — не ходим по дереву (каждый запрос ждал бы до таймаута).
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success else { return }
        let now = Date()
        seen = seen.filter { now.timeIntervalSince($0.value) < 600 }
        for w in (windows as? [AXUIElement]) ?? [] {
            guard Self.string(w, kAXSubroleAttribute) == "AXSystemDialog" else { continue }
            var banners: [AXUIElement] = []
            var isList = false
            Self.collect(w, into: &banners, isList: &isList, depth: 0)
            // Открытый Центр уведомлений: уведомления лежат в контейнере AXNotificationListItems
            // (проверено на 27.3). Это список, а не всплывший баннер — ничего не трогаем.
            if isList || banners.count > 3 { continue }
            for b in banners {
                guard let id = Self.string(b, kAXIdentifierAttribute), seen[id] == nil else { continue }
                seen[id] = now
                guard let note = Self.read(b, id: id) else { continue }
                log.info("Уведомления: новое от \(note.appName, privacy: .public)")
                let shown = onNote?(note) ?? false
                // Закрываем только после показа нашей строки и не на спящем/заблокированном экране —
                // иначе уведомление пропало бы, так и не попавшись на глаза.
                if shown, UserDefaults.standard.bool(forKey: Self.dismissKey), !Self.screenUnseen {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        guard !Self.screenUnseen else { return }
                        Self.close(b)
                    }
                }
            }
        }
    }

    private static func collect(_ e: AXUIElement, into out: inout [AXUIElement], isList: inout Bool, depth: Int) {
        guard depth < 8 else { return }
        // Таймаут задаётся каждому элементу отдельно — от приложения он не наследуется.
        AXUIElementSetMessagingTimeout(e, axTimeout)
        if string(e, kAXIdentifierAttribute) == "AXNotificationListItems" {
            isList = true
            return
        }
        if string(e, kAXSubroleAttribute) == "AXNotificationCenterBanner" {
            out.append(e)
            return
        }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children)
        for c in (children as? [AXUIElement]) ?? [] { collect(c, into: &out, isList: &isList, depth: depth + 1) }
    }

    private static func read(_ banner: AXUIElement, id: String) -> MirroredNote? {
        var fields: [String: String] = [:]
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(banner, kAXChildrenAttribute as CFString, &children)
        for c in (children as? [AXUIElement]) ?? [] {
            AXUIElementSetMessagingTimeout(c, axTimeout)
            if let key = string(c, kAXIdentifierAttribute), let value = string(c, kAXValueAttribute) { fields[key] = value }
        }
        // Имя приложения — первое поле описания: «Telegram, Заголовок, …».
        let desc = string(banner, kAXDescriptionAttribute) ?? ""
        let appName = desc.components(separatedBy: ", ").first ?? ""
        guard let title = fields["title"] ?? (appName.isEmpty ? nil : appName) else { return nil }
        let bundle = NSWorkspace.shared.runningApplications.first { $0.localizedName == appName }?.bundleIdentifier
            ?? bundleForName(appName)
        return MirroredNote(id: id, appName: appName.isEmpty ? title : appName, title: title,
                            subtitle: fields["subtitle"], body: fields["body"], bundleID: bundle)
    }

    /// Приложение по отображаемому имени (если не запущено): ищем в «Программах».
    private static func bundleForName(_ name: String) -> String? {
        guard !name.isEmpty else { return nil }
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities"] {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let url = URL(fileURLWithPath: dir).appendingPathComponent(item)
                if FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") == name {
                    return Bundle(url: url)?.bundleIdentifier
                }
            }
        }
        return nil
    }

    /// Экран не видно: дисплей спит, сессия заблокирована, идёт заставка или сеанс не на консоли.
    static var screenUnseen: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            if session["CGSSessionScreenIsLocked"] as? Bool == true { return true }
            if session[kCGSessionOnConsoleKey as String] as? Bool == false { return true }
        }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine").isEmpty
    }

    /// Закрыть системный баннер. Сначала — его кнопка закрытия по роли (не зависит от языка системы),
    /// иначе — собственное действие «Закрыть» (у него есть только локализованное имя, RU/EN).
    private static func close(_ banner: AXUIElement) {
        if let button = closeButton(banner, depth: 0),
           AXUIElementPerformAction(button, kAXPressAction as CFString) == .success { return }
        var names: CFArray?
        AXUIElementCopyActionNames(banner, &names)
        for action in (names as? [String]) ?? [] where action.contains("Name:Закрыть") || action.contains("Name:Close") {
            AXUIElementPerformAction(banner, action as CFString)
            return
        }
    }

    /// Кнопка закрытия внутри баннера (подроль AXCloseButton).
    private static func closeButton(_ e: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 4 else { return nil }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children)
        for c in (children as? [AXUIElement]) ?? [] {
            if string(c, kAXSubroleAttribute) == kAXCloseButtonSubrole as String { return c }
            if let found = closeButton(c, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func string(_ e: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        let s = v as? String
        return s?.isEmpty == true ? nil : s
    }

    private static func height(_ e: AXUIElement) -> CGFloat {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID() else { return 0 }
        var size = CGSize.zero
        AXValueGetValue(v as! AXValue, .cgSize, &size)
        return size.height
    }

    /// Открыть приложение уведомления.
    static func open(_ note: MirroredNote) {
        guard let id = note.bundleID else { return }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            app.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}
