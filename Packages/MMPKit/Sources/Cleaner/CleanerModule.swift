import AppKit
import Core
import SwiftUI
import os

/// «Приложения»: очистка места (dev-мусор, кеши, большие файлы, дубликаты). Только в Корзину, с отменой.
/// Позже здесь же деинсталлятор и обновления приложений.
public final class CleanerModule: Module {
    nonisolated deinit {}
    public let descriptor = ModuleDescriptor(
        id: "cleaner", name: String(localized: "Приложения"),
        summary: String(localized: "Очистка, удаление и обновления приложений"),
        symbol: "bubbles.and.sparkles", color: .cleaner)

    private var log = Logger(subsystem: "cleaner", category: "cleaner")
    private let window = CleanerWindow()
    private let watcher = AppWatcher()
    private var running = false
    static let watchKey = ModuleDefaults(moduleID: "cleaner").key("watchDeletes")
    static var watchDeletes: Bool { UserDefaults.standard.object(forKey: watchKey) as? Bool ?? true }
    /// Последнее предложение «Дочистить» — для самопроверки.
    private var lastOffer: (() -> Void)?

    public init() {}

    public var quickActions: [QuickAction] {
        [QuickAction(id: "cleaner.open", title: String(localized: "Очистка"), symbol: "bubbles.and.sparkles", color: .cleaner) { [weak self] in
            self?.open()
        }]
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        log = context.log
        window.model.log = { [log] in log.notice("\($0, privacy: .public)") }
        window.model.onUninstall = { [weak self] in self?.watcher.ignore($0) }
        window.model.updates.log = { [log] in log.notice("\($0, privacy: .public)") }
        window.model.brew.log = { [log] in log.notice("\($0, privacy: .public)") }
        watcher.log = { [log] in log.notice("\($0, privacy: .public)") }
        watcher.onGone = { [weak self] in self?.offerCleanup($0) }
        running = true
        if Self.watchDeletes { watcher.start() }
        return .running
    }

    public func deactivate() {
        running = false
        watcher.stop()
        window.close()
    }

    func open() {
        guard running else { return }
        window.open()
    }

    func setWatching(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.watchKey)
        if on, running { watcher.start() } else { watcher.stop() }
    }

    /// Приложение выкинули в Корзину сами: найти хвосты и предложить их убрать (в острове).
    private func offerCleanup(_ k: AppWatcher.Known) {
        let fda = PermissionCenter.shared.states[.fullDiskAccess] == .granted
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                // Общие с другими приложениями группы — не предлагаем.
                Leftovers.find(for: k.app, fullDiskAccess: fda, groups: k.groups).filter { $0.kind != .app && $0.exact && !$0.locked && !$0.shared }
            }.value
            guard let self else { return }
            let size = found.reduce(0) { $0 + $1.size }
            guard self.running, !found.isEmpty, size >= 512 * 1024 else {
                self.log.notice("clean: хвостов почти нет — не предлагаем (\(found.count))")
                return
            }
            let action = { [weak self] in self?.cleanup(found, k) ?? () }
            self.lastOffer = action
            Offers.shared.show(OfferMessage(title: String(localized: "\(k.app.name) удалено"), subtitle: String(localized: "Осталось хвостов: \(Bytes.text(size))"),
                                            image: k.icon, tint: ModuleColor.cleaner.color, actionTitle: String(localized: "Дочистить"), seconds: 14,
                                            action: action))
            self.log.notice("clean: предложено дочистить \(found.count), \(Bytes.text(size), privacy: .public)")
        }
    }

    private func cleanup(_ list: [Leftover], _ k: AppWatcher.Known) {
        lastOffer = nil
        Task {
            // Пока предложение висело, приложение могли вернуть (из Корзины или установить заново) — хвосты снова нужны.
            let id = k.app.bundleID
            let back = await Task.detached(priority: .userInitiated) { AppWatcher.installedElsewhere(id) }.value
                || !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
            if back {
                Toasts.shared.show(String(localized: "\(k.app.name) снова на месте — хвосты не тронуты"), symbol: "info.circle.fill", tint: ModuleColor.cleaner.color)
                self.log.notice("clean: приложение вернули — не дочищаем")
                return
            }
            var out = await Task.detached(priority: .userInitiated) { Uninstall.run(list, app: k.app, groups: k.groups) }.value
            if !out.admin.isEmpty, let map = try? await NSWorkspace.shared.recycle(out.admin) {
                for (from, to) in map {
                    out.trash.moved.append(.init(original: SafePaths.short(from.path), trashed: SafePaths.short(to.path),
                                                 size: list.first { $0.url.path == from.path }?.size ?? 0))
                }
            }
            self.window.model.journal.add(CleanRecord(date: Date(), entries: out.trash.moved, undone: false))
            self.window.model.refreshUndo()
            Toasts.shared.show(String(localized: "Убрано в Корзину \(Bytes.text(out.trash.freed))"), symbol: "trash.fill", tint: ModuleColor.cleaner.color,
                               wings: ToastWings(String(localized: "Убрано"), Bytes.text(out.trash.freed)))
            self.log.notice("clean: дочищено \(out.trash.moved.count), ошибок \(out.trash.failed.count)")
        }
    }

    public func settingsView() -> AnyView {
        AnyView(CleanerSettings(open: { [weak self] in self?.open() }, watch: { [weak self] in self?.setWatching($0) }))
    }

    // MARK: Самопроверка

    /// open | close | scan (без окна: итоги в лог) | win | selftest (своя тестовая папка: в Корзину и обратно)
    public func debug(_ arg: String, log: Logger) {
        let p = arg.split(separator: " ").map(String.init)
        switch p.first {
        case "open": open()
        case "close": window.close()
        case "win": log.notice("clean: окно \(self.window.windowNumber)")
        case "section":
            // section overview|dev|caches
            guard p.count > 1 else { return }
            window.model.section = ["apps": .apps, "updates": .updates, "brew": .brew][p[1]] ?? CleanCategory(rawValue: p[1]).map { .category($0) } ?? .overview
        case "scan":
            Task {
                let t0 = Date()
                var all: [CleanItem] = []
                for await i in Scanner.run() { all.append(i) }
                all.sort { $0.size > $1.size }
                for c in CleanCategory.allCases {
                    let l = all.filter { $0.category == c }
                    guard !l.isEmpty else { continue }
                    log.notice("clean: \(c.title, privacy: .public) — \(l.count) строк, \(Bytes.text(l.reduce(0) { $0 + $1.size }), privacy: .public)")
                }
                for i in all.prefix(12) {
                    log.notice("clean:   \(Bytes.text(i.size), privacy: .public) \(i.title, privacy: .public) [\(i.safety == .safe ? "safe" : "review", privacy: .public)] \(i.urls.count) путей")
                }
                log.notice("clean: поиск \(String(format: "%.1f", Date().timeIntervalSince(t0)), privacy: .public) с")
            }
        case "selftest": selftest(log: log)
        case "filedemo":
            // filedemo <папка> [large] — тестовые большие файлы и дубли в окне (обход только этой папки)
            guard p.count > 1 else { return }
            let home = URL(fileURLWithPath: p[1])
            let fm = FileManager.default
            try? fm.removeItem(at: home)
            for (path, mb, seed) in [("Documents/Отчёт за год.pdf", 3, 1), ("Downloads/Отчёт за год (1).pdf", 3, 1), ("Desktop/Отчёт за год копия.pdf", 3, 1),
                                     ("Movies/Отпуск.mov", 9, 2), ("Downloads/ubuntu.iso", 14, 3), ("Downloads/Фото.zip", 5, 4), ("Pictures/IMG_2041.heic", 5, 4)] {
                let u = home.appendingPathComponent(path)
                try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                var g = SystemRandomNumberGenerator()
                var d = Data((0..<4096).map { _ in UInt8.random(in: 0...255, using: &g) })
                d.append(Data(repeating: UInt8(seed), count: mb * 1_000_000))
                d.replaceSubrange(0..<8, with: withUnsafeBytes(of: seed) { Data($0) })
                d.replaceSubrange(8..<4096, with: Data(repeating: UInt8(seed), count: 4088))
                try? d.write(to: u)
            }
            Task {
                let r = FileScan.walk(home: home)
                let groups = await FileScan.duplicates(r.files)
                let dups = groups.map { g in
                    FileScan.duplicateItem(g.map(\.url), keep: FileScan.keeper(g.map(\.url)), size: g[0].allocated, stamps: FileScan.stamps(g))
                }
                let large = FileScan.large(r.files, min: 4_000_000)
                window.model.debugShow(large + dups, section: .category(p.count > 2 && p[2] == "large" ? .large : .duplicates))
                window.model.selected = []
            }
        case "simdemo":
            // simdemo — создать временный симулятор, показать его одной строкой и нажать «Очистить» (вопрос «насовсем?»)
            Task {
                let made = await Task.detached { () -> String? in
                    guard let tool = Simulators.tool,
                          let rt = Simulators.runtimes(tool).first?.runtimeIdentifier,
                          let d = Proc.run(tool, ["create", "MMP selftest", "iPhone 17 Pro", rt]) else { return nil }
                    return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }.value
                guard let udid = made else { log.notice("clean: симулятор не создан"); return }
                var item = CleanItem(category: .dev, title: "Симулятор: MMP selftest", reason: "Самопроверка · удалится насовсем",
                                     safety: .review, urls: [SafePaths.home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(udid)")],
                                     size: 3_000_000)
                item.action = .simDevice(udid)
                window.model.debugShow([item], section: .category(.dev))
                log.notice("clean: тестовый симулятор \(udid, privacy: .public)")
                try? await Task.sleep(for: .milliseconds(400))
                window.model.clean()
                log.notice("clean: вопрос насовсем \(self.window.model.askPermanent?.joined(separator: ", ") ?? "нет", privacy: .public)")
            }
        case "confirm": window.model.confirmPermanent()
        case "simlist":
            // simlist — есть ли ещё тестовый симулятор
            Task.detached {
                let names = Simulators.tool.map { Simulators.devices($0).values.flatMap { $0 }.map(\.name) } ?? []
                log.notice("clean: симуляторы \(names.joined(separator: ", "), privacy: .public)")
            }
        case "sizes":
            // sizes <путь>[|<путь>…] — старый подсчёт против нового (клоны, жёсткие ссылки), с временем
            let paths = p.dropFirst().joined(separator: " ").split(separator: "|").map { String($0).replacingOccurrences(of: "~", with: NSHomeDirectory()) }
            Task.detached {
                for path in paths {
                    let u = URL(fileURLWithPath: path)
                    var t = Date()
                    let plain = Sizer.plain(of: u)
                    let tp = Date().timeIntervalSince(t)
                    t = Date()
                    let new = Sizer.size(of: u)
                    let tn = Date().timeIntervalSince(t)
                    log.notice("sizes: \(SafePaths.short(path), privacy: .public) — было \(plain) (\(String(format: "%.2f", tp), privacy: .public) с), стало \(new) (\(String(format: "%.2f", tn), privacy: .public) с)")
                }
            }
        case "uninstalltest": Task.detached { Self.uninstalltest(log: log) }
        case "watchmake":
            // watchmake — поставить ненастоящее приложение с хвостами (наблюдатель его запомнит)
            let made = Self.fakeApp()
            log.notice("clean: тестовое приложение \(made.count) путей, наблюдатель знает \(self.watcher.debugCount)")
        case "watchtrash":
            // watchtrash — выкинуть его в Корзину, как руками
            let app = SafePaths.home.appendingPathComponent("Applications/MMP Selftest.app")
            var out: NSURL?
            try? FileManager.default.trashItem(at: app, resultingItemURL: &out)
            Self.trashedFake = out as URL?
            log.notice("clean: в Корзине \((out as URL?) != nil), наблюдатель знает \(self.watcher.debugCount)")
        case "appsel":
            // appsel <имя> — открыть раздел «Приложения» и выбрать приложение (ничего не удаляет)
            let name = p.dropFirst().joined(separator: " ")
            window.model.section = .apps
            if !window.model.apps.loaded { window.model.apps.load() }
            Task {
                for _ in 0..<40 where !self.window.model.apps.loaded { try? await Task.sleep(for: .milliseconds(100)) }
                if let a = self.window.model.apps.apps.first(where: { $0.name == name }) { self.window.model.apps.select(a) }
            }
        case "updates":
            // updates — что устарело: Homebrew (без brew update) и ленты Sparkle; только чтение
            Task {
                let t = Date()
                let brew = await Task.detached { Brew.outdated() }.value
                let apps = await Task.detached { AppCatalog.apps(sizes: false) }.value
                var sparkle: [AppUpdate] = []
                await withTaskGroup(of: AppUpdate?.self) { g in
                    for a in apps where Sparkle.feed(a.url) != nil { g.addTask { await Sparkle.check(a) } }
                    for await u in g { if let u { sparkle.append(u) } }
                }
                log.notice("clean: brew \(brew.filter { $0.source == .brewFormula }.count) формул, \(brew.filter { $0.source == .brewCask }.count) программ; лент Sparkle \(apps.filter { Sparkle.feed($0.url) != nil }.count) за \(String(format: "%.1f", Date().timeIntervalSince(t)), privacy: .public) с")
                for u in sparkle {
                    log.notice("clean: Sparkle \(u.name, privacy: .public) \(u.installed, privacy: .public) → \(u.available, privacy: .public) подпись \(u.signature != nil) \(u.downloadURL?.pathExtension ?? "-", privacy: .public)")
                }
            }
        case "sparkletest":
            // sparkletest <имя> — скачать и проверить обновление, не заменяя; плюс испорченная подпись
            let name = p.dropFirst().joined(separator: " ")
            Task {
                guard let app = await Task.detached(operation: { AppCatalog.apps(sizes: false) }).value.first(where: { $0.name == name }),
                      let u = await Sparkle.check(app) else { log.notice("clean: \(name, privacy: .public) — обновления нет"); return }
                do {
                    let new = try await SparkleInstaller.prepare(u) { s in log.notice("clean: \(s, privacy: .public)") }
                    let v = Bundle(url: new)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
                    log.notice("clean: \(name, privacy: .public) готово к замене: версия \(v, privacy: .public), команда \(SparkleInstaller.team(new) ?? "-", privacy: .public) = \(SparkleInstaller.team(app.url) ?? "-", privacy: .public)")
                    try? FileManager.default.removeItem(at: new.deletingLastPathComponent().deletingLastPathComponent())
                } catch {
                    log.notice("clean: \(name, privacy: .public) отказ: \(String(describing: error), privacy: .public)")
                }
                var sig = u.signature ?? ""
                sig = (sig.first == "A" ? "B" : "A") + sig.dropFirst()
                let bad = AppUpdate(source: u.source, name: u.name, key: u.key, installed: u.installed, available: u.available, appURL: u.appURL,
                                    notesURL: nil, downloadURL: u.downloadURL, signature: sig, length: u.length)
                do { _ = try await SparkleInstaller.prepare(bad) { _ in }; log.notice("clean: испорченная подпись ПРИНЯТА!") }
                catch { log.notice("clean: испорченная подпись: \(String(describing: error), privacy: .public)") }
            }
        case "replacetest":
            // replacetest — замена ненастоящего приложения новой версией (и откат при ошибке)
            Task.detached {
                let fm = FileManager.default
                let old = SafePaths.home.appendingPathComponent("Applications/MMP Selftest.app")
                let stage = fm.temporaryDirectory.appendingPathComponent("mmp-update-test/unpacked")
                let new = stage.appendingPathComponent("MMP Selftest.app")
                for (u, v) in [(old, "1.0"), (new, "2.0")] {
                    try? fm.removeItem(at: u)
                    try? fm.createDirectory(at: u.appendingPathComponent("Contents"), withIntermediateDirectories: true)
                    (["CFBundleIdentifier": "local.mmp.selftest", "CFBundleShortVersionString": v] as NSDictionary)
                        .write(to: u.appendingPathComponent("Contents/Info.plist"), atomically: true)
                }
                let trashed = try? SparkleInstaller.replace(old, with: new)
                let v = Bundle(url: old).flatMap { _ in NSDictionary(contentsOf: old.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
                log.notice("clean: замена — на месте версия \(v ?? "-", privacy: .public), старая в Корзине \(trashed.map { fm.fileExists(atPath: $0.path) } ?? false)")
                // Ошибка при переносе (новой версии нет) — старая должна вернуться.
                let ghost = stage.appendingPathComponent("Нет такого.app")
                let r = (try? SparkleInstaller.replace(old, with: ghost)) == nil
                log.notice("clean: замена с ошибкой отклонена=\(r), старая на месте=\(fm.fileExists(atPath: old.path))")
                if let t = trashed { try? fm.removeItem(at: t) }
                try? fm.removeItem(at: old)
                try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent("mmp-update-test"))
            }
        case "offerdemo":
            // offerdemo [ext] — пробное предложение на главном экране (ext — на экране без челки)
            let screen = p.count > 1 ? NSScreen.screens.first { $0.safeAreaInsets.top == 0 } : NSScreen.screens.first
            Offers.shared.show(OfferMessage(title: "Telegram удалено", subtitle: "Осталось хвостов: 56,4 МБ",
                                            iconPath: "/Applications/Telegram.app", tint: ModuleColor.cleaner.color,
                                            actionTitle: "Дочистить", seconds: 6) { log.notice("clean: пробное нажато") }, on: screen)
        case "offeraccept": lastOffer?(); log.notice("clean: нажато «Дочистить» \(self.lastOffer == nil)")
        case "watchclean":
            // watchclean — убрать за собой: хвосты, приложение из Корзины
            for u in Self.fakePaths() { try? FileManager.default.removeItem(at: u) }
            if let t = Self.trashedFake { try? FileManager.default.removeItem(at: t) }
            log.notice("clean: тестовое убрано, осталось \(Self.fakePaths().filter { FileManager.default.fileExists(atPath: $0.path) }.count)")
        case "fakeleft":
            log.notice("clean: хвостов на месте \(Self.fakePaths().dropFirst().filter { FileManager.default.fileExists(atPath: $0.path) }.count) из \(Self.fakePaths().count - 1)")
        case "apps":
            // apps — список приложений (имена, без размеров данных), для проверки каталога
            Task.detached {
                let t = Date()
                let list = AppCatalog.apps()
                log.notice("clean: приложений \(list.count) за \(String(format: "%.1f", Date().timeIntervalSince(t)), privacy: .public) с: \(list.prefix(40).map { "\($0.name)\($0.appStore ? "*" : "")" }.joined(separator: ", "), privacy: .public)")
            }
        case "leftovers":
            // leftovers <имя приложения> — что нашлось (без полного доступа — песочницы закрыты)
            let name = p.dropFirst().joined(separator: " ")
            let fda = PermissionCenter.shared.states[.fullDiskAccess] == .granted
            Task.detached {
                guard let app = AppCatalog.apps(sizes: false).first(where: { $0.name == name }) else { log.notice("clean: нет \(name, privacy: .public)"); return }
                for l in Leftovers.find(for: app, fullDiskAccess: fda) {
                    log.notice("clean: \(l.kind.title, privacy: .public) \(SafePaths.short(l.url.path), privacy: .public) \(Bytes.text(l.size), privacy: .public) точно=\(l.exact) пароль=\(l.needsAdmin) закрыто=\(l.locked) общая=\(l.shared)")
                }
            }
        case "filetest":
            // filetest <папка> — искусственный дом: большие файлы, дубликаты, клоны, ссылки, медиатеки
            guard p.count > 1 else { return }
            let base = URL(fileURLWithPath: p.dropFirst().joined(separator: " "))
            Task.detached { await Self.filetest(base, log: log) }
        case "demo":
            // demo — 6 тестовых папок в ~/Library/Caches/mmp-cleaner-demo, только они в списке и выбраны
            let base = SafePaths.home.appendingPathComponent("Library/Caches/mmp-cleaner-demo")
            try? FileManager.default.removeItem(at: base)
            var list: [CleanItem] = []
            for (i, mb) in [40, 24, 12, 8, 4, 2].enumerated() {
                let d = base.appendingPathComponent("test\(i + 1)")
                try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                try? Data(repeating: UInt8(i), count: mb * 1024 * 1024).write(to: d.appendingPathComponent("blob"))
                var item = CleanItem(category: i % 2 == 0 ? .caches : .dev, title: "Тестовая папка \(i + 1)", reason: "Самопроверка очистки",
                                     safety: .safe, urls: [d])
                item.size = Sizer.size(of: d)
                list.append(item)
            }
            window.model.debugShow(list, section: p.count > 1 && p[1] == "overview" ? .overview : .category(.caches))
        case "democlean": window.model.clean()
        case "undo": Task { await window.model.undo() }
        case "demodone":
            try? FileManager.default.removeItem(at: SafePaths.home.appendingPathComponent("Library/Caches/mmp-cleaner-demo"))
            log.notice("clean: тестовые папки убраны")
        default: log.notice("clean: неизвестная команда \(arg, privacy: .public)")
        }
    }

    nonisolated(unsafe) private static var trashedFake: URL?

    private nonisolated static func fakePaths() -> [URL] {
        let home = SafePaths.home
        return [home.appendingPathComponent("Applications/MMP Selftest.app")] + [
            "Library/Application Support/local.mmp.selftest", "Library/Caches/local.mmp.selftest",
            "Library/Saved Application State/local.mmp.selftest.savedState", "Library/Preferences/local.mmp.selftest.plist",
        ].map { home.appendingPathComponent($0) }
    }

    /// Ненастоящее приложение и хвосты по 1 МБ.
    private nonisolated static func fakeApp() -> [URL] {
        let fm = FileManager.default
        let paths = fakePaths()
        for u in paths { try? fm.removeItem(at: u) }
        let app = paths[0]
        try? fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "local.mmp.selftest", "CFBundleName": "MMP Selftest", "CFBundlePackageType": "APPL"]
        (info as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        for u in paths.dropFirst() {
            if u.pathExtension == "plist" {
                try? Data(repeating: 2, count: 600_000).write(to: u)
            } else {
                try? fm.createDirectory(at: u, withIntermediateDirectories: true)
                try? Data(repeating: 1, count: 1_000_000).write(to: u.appendingPathComponent("blob"))
            }
        }
        return paths
    }

    /// Ненастоящее приложение в ~/Applications и его хвосты (и похожие, но чужие имена): поиск, проверка путей,
    /// в Корзину и обратно, уборка.
    private nonisolated static func uninstalltest(log: Logger) {
        let fm = FileManager.default
        let home = SafePaths.home
        let app = home.appendingPathComponent("Applications/MMP Selftest.app")
        let made = [app.path,
                    "Library/Application Support/local.mmp.selftest", "Library/Application Support/MMP Selftest",
                    "Library/Caches/local.mmp.selftest", "Library/Saved Application State/local.mmp.selftest.savedState",
                    "Library/Application Support/local.mmp.selftestX", "Library/Caches/MMP Selftest Helper"]
            .map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : home.appendingPathComponent($0) }
        let files = ["Library/Preferences/local.mmp.selftest.plist", "Library/LaunchAgents/local.mmp.selftest.helper.plist",
                     "Library/Preferences/local.mmp.selftestX.plist"].map { home.appendingPathComponent($0) }
        func cleanup() {
            for u in made + files { try? fm.removeItem(at: u) }
        }
        cleanup()
        for d in made { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try? fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "local.mmp.selftest", "CFBundleName": "MMP Selftest", "CFBundlePackageType": "APPL"]
        (info as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        for u in files { try? Data("x".utf8).write(to: u) }
        for d in made.dropFirst() { try? Data(repeating: 1, count: 1_000_000).write(to: d.appendingPathComponent("blob")) }

        guard let a = AppCatalog.app(app) else { log.notice("uninstall: приложение не прочитано"); cleanup(); return }
        let found = Leftovers.find(for: a, fullDiskAccess: false)
        for l in found { log.notice("uninstall: найдено \(l.kind.title, privacy: .public) \(SafePaths.short(l.url.path), privacy: .public) точно=\(l.exact)") }
        let decoysFound = found.contains { $0.url.lastPathComponent.contains("selftestX") || $0.url.lastPathComponent.contains("Helper") }
        log.notice("uninstall: похожие чужие имена найдены=\(decoysFound) (должно быть false)")
        // Подделка: чужой файл под видом хвоста — проверка путей должна отказать.
        let forged = Leftover(url: home.appendingPathComponent("Library/Preferences/local.mmp.selftestX.plist"), kind: .data, exact: true,
                              size: 0, needsAdmin: false, locked: false)
        log.notice("uninstall: подделка отклонена=\((try? UninstallGate.check(forged, app: a, groups: [], others: [])) == nil)")
        let out = Uninstall.run(found + [forged], app: a)
        log.notice("uninstall: в Корзину \(out.trash.moved.count), отказ \(out.trash.failed.count), нужен пароль \(out.admin.count); приложение ушло=\(!fm.fileExists(atPath: app.path))")
        let back = TrashMover.restore(CleanRecord(date: Date(), entries: out.trash.moved, undone: false))
        log.notice("uninstall: возвращено \(back.moved.count) из \(out.trash.moved.count); приложение на месте=\(fm.fileExists(atPath: app.path))")
        cleanup()
        log.notice("uninstall: убрано за собой, осталось \((made + files).filter { fm.fileExists(atPath: $0.path) }.count)")
    }

    private nonisolated static func filetest(_ home: URL, log: Logger) async {
        let fm = FileManager.default
        try? fm.removeItem(at: home)
        func dir(_ p: String) -> URL { let u = home.appendingPathComponent(p); try? fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
        var rng = SystemRandomNumberGenerator()
        func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &rng) }) }
        let a = random(3 * 1024 * 1024)
        try? a.write(to: dir("Documents").appendingPathComponent("report.pdf"))
        try? a.write(to: dir("Downloads").appendingPathComponent("report (1).pdf"))
        try? a.write(to: dir("Desktop").appendingPathComponent("report copy.pdf"))
        try? random(3 * 1024 * 1024).write(to: home.appendingPathComponent("Documents/same-size.bin"))
        var mid = a
        mid.replaceSubrange(1_000_000..<1_000_100, with: Data(repeating: 1, count: 100))
        try? mid.write(to: home.appendingPathComponent("Documents/head-tail.bin"))
        try? fm.copyItem(at: home.appendingPathComponent("Documents/report.pdf"), to: home.appendingPathComponent("Pictures/clone.pdf").deletingLastPathComponent().appendingPathComponent("clone.pdf"))
        _ = dir("Pictures")
        try? fm.copyItem(at: home.appendingPathComponent("Documents/report.pdf"), to: home.appendingPathComponent("Pictures/clone.pdf"))
        try? fm.linkItem(at: home.appendingPathComponent("Documents/report.pdf"), to: home.appendingPathComponent("Music/hard.pdf").deletingLastPathComponent().appendingPathComponent("hard.pdf"))
        _ = dir("Music")
        try? fm.linkItem(at: home.appendingPathComponent("Documents/report.pdf"), to: home.appendingPathComponent("Music/hard.pdf"))
        let big = Data(repeating: 9, count: 150 * 1_000_000)
        try? big.write(to: home.appendingPathComponent("Downloads/big.iso"))
        try? fm.createSymbolicLink(at: home.appendingPathComponent("Movies/link.iso").deletingLastPathComponent().appendingPathComponent("link.iso"),
                                   withDestinationURL: home.appendingPathComponent("Downloads/big.iso"))
        let hidden120 = Data(repeating: 3, count: 120 * 1_000_000)
        try? hidden120.write(to: dir("Pictures/Photos Library.photoslibrary").appendingPathComponent("x.bin"))
        try? hidden120.write(to: dir("Documents/node_modules").appendingPathComponent("x.bin"))
        try? hidden120.write(to: dir("Documents/.hidden").appendingPathComponent("x.bin"))
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        try? fm.setAttributes([.modificationDate: old], ofItemAtPath: home.appendingPathComponent("Downloads/report (1).pdf").path)
        var tv = [timeval(tv_sec: 1_600_000_000, tv_usec: 0), timeval(tv_sec: 1_600_000_000, tv_usec: 0)]
        _ = utimes(home.appendingPathComponent("Downloads/report (1).pdf").path, &tv)

        let r = FileScan.walk(home: home)
        let names = r.files.map { SafePaths.short($0.url.path).replacingOccurrences(of: home.path, with: "") }.sorted()
        log.notice("filetest: файлы \(names.joined(separator: ", "), privacy: .public)")
        let large = FileScan.large(r.files, min: 100 * 1_000_000)
        log.notice("filetest: большие \(large.map { "\($0.title) \(Bytes.text($0.size))" }.joined(separator: ", "), privacy: .public)")
        log.notice("filetest: клон \(Clone.sharesAllBlocks(home.appendingPathComponent("Pictures/clone.pdf").path)) оригинал \(Clone.sharesAllBlocks(home.appendingPathComponent("Documents/report.pdf").path))")
        for f in r.files where f.logical == 3 * 1024 * 1024 {
            log.notice("filetest: \(f.url.lastPathComponent, privacy: .public) links \(f.links) icloud \(f.ubiquitous) clone \(Clone.sharesAllBlocks(f.url.path)) part \(String(Hash.partial(f.url, size: f.logical)?.prefix(8) ?? "nil"), privacy: .public) full \(String(Hash.full(f.url)?.prefix(8) ?? "nil"), privacy: .public)")
        }
        let groups = await FileScan.duplicates(r.files)
        for g in groups {
            let urls = g.map(\.url)
            let k = FileScan.keeper(urls)
            log.notice("filetest: дубли \(urls.map { $0.path.replacingOccurrences(of: home.path, with: "") }.sorted().joined(separator: " | "), privacy: .public) → оставить \(k.path.replacingOccurrences(of: home.path, with: ""), privacy: .public)")
        }
        let atime = (try? home.appendingPathComponent("Downloads/report (1).pdf").resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
        log.notice("filetest: групп \(groups.count); дата открытия после хеша \(atime.map { Int($0.timeIntervalSince1970) } ?? -1) (было 1600000000)")
        // Проверка путей для файлов пользователя: вне папок поиска — отказ.
        log.notice("filetest: путь вне дома отклонён \((try? SafePaths.checkUserFile(home.appendingPathComponent("Downloads/big.iso"))) == nil)")
        try? fm.removeItem(at: home)
    }

    /// Своя папка в ~/Library/Caches: проверка путей, в Корзину, возврат, уборка за собой.
    private func selftest(log: Logger) {
        Task.detached {
            let fm = FileManager.default
            let dir = SafePaths.home.appendingPathComponent("Library/Caches/mmp-cleaner-selftest")
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
            let blob = Data(repeating: 7, count: 3 * 1024 * 1024)
            try? blob.write(to: dir.appendingPathComponent("a.bin"))
            try? blob.write(to: dir.appendingPathComponent("sub/b.bin"))
            // Ссылка наружу: должна уйти как ссылка, цель — остаться.
            let outside = SafePaths.home.appendingPathComponent(".mmp-cleaner-selftest-target")
            try? "keep".write(to: outside, atomically: true, encoding: .utf8)
            try? fm.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: outside)

            var lines: [String] = []
            lines.append("size \(Bytes.text(Sizer.size(of: dir)))")
            for bad in ["/", NSHomeDirectory(), NSHomeDirectory() + "/Library/Caches", NSHomeDirectory() + "/Documents/x",
                        NSHomeDirectory() + "/Library/Caches/../Preferences", dir.path + "/link/.."] {
                lines.append("refuse \(bad.replacingOccurrences(of: NSHomeDirectory(), with: "~")): \(SafePaths.allowed(URL(fileURLWithPath: bad)) ? "ПРОПУЩЕН!" : "ok")")
            }
            let item = CleanItem(category: .caches, title: "selftest", reason: "", safety: .safe,
                                 urls: [dir.appendingPathComponent("a.bin"), dir.appendingPathComponent("sub"), dir.appendingPathComponent("link")])
            let out = TrashMover.trash([item])
            lines.append("trash moved \(out.moved.count) failed \(out.failed.count) freed \(Bytes.text(out.freed))")
            lines.append("target kept \(fm.fileExists(atPath: outside.path))")
            lines.append("in trash \(out.moved.allSatisfy { fm.fileExists(atPath: SafePaths.expand($0.trashed)) }) journal-short \(out.moved.allSatisfy { $0.original.hasPrefix("~/") })")
            let back = TrashMover.restore(CleanRecord(date: Date(), entries: out.moved, undone: false))
            lines.append("restore \(back.moved.count) failed \(back.failed.count); a.bin \(fm.fileExists(atPath: dir.appendingPathComponent("a.bin").path)) sub/b.bin \(fm.fileExists(atPath: dir.appendingPathComponent("sub/b.bin").path))")
            try? fm.removeItem(at: dir)
            try? fm.removeItem(at: outside)
            for l in lines { log.notice("clean selftest: \(l, privacy: .public)") }
        }
    }
}

struct CleanerSettings: View {
    let open: () -> Void
    var watch: (Bool) -> Void = { _ in }
    @State private var watching = CleanerModule.watchDeletes
    @State private var hidden = CleanerModel.excluded.count

    var body: some View {
        SettingsSection(String(localized: "Очистка")) {
            Row(String(localized: "Очистка места")) {
                EmptyView()
            } trailing: {
                Button("Открыть") { open() }.buttonStyle(.secondary)
            }
            Row(String(localized: "Дочищать удалённые приложения"), subtitle: String(localized: "Остров предложит убрать хвосты")) {
                EmptyView()
            } trailing: {
                Toggle("", isOn: $watching).toggleStyle(TintedToggleStyle()).labelsHidden()
                    .onChange(of: watching) { _, on in watch(on) }
            }
            if hidden > 0 {
                Row(String(localized: "Скрыто из поиска")) {
                    EmptyView()
                } trailing: {
                    Text(verbatim: "\(hidden)").monospacedDigit().foregroundStyle(.secondary)
                    Button("Вернуть все") { CleanerModel.excluded = []; hidden = 0 }.buttonStyle(.secondary)
                }
            }
        }
    }
}
