import AppKit
import Core
import SwiftUI
import os

/// «Остров»: живой остров в челке и пилюля на внешнем мониторе.
/// Сейчас: крылья и строка под вырезом для подтверждений других модулей.
/// Дальше (фаза 3a): HUD, плеер, полка.
public final class NotchModule: Module {
    public let descriptor = ModuleDescriptor(
        id: "notch", name: String(localized: "Остров"),
        summary: String(localized: "Подтверждения, HUD, плеер, полка"),
        symbol: "rectangle.topthird.inset.filled", color: .notch, permissions: [.accessibility])

    static let toastsKey = "module.notch.toasts"
    static let liveKey = "module.notch.live"

    private(set) var controller: IslandController?
    private(set) var hud: HUDController?
    private(set) var nowPlaying: NowPlaying?
    private(set) var shelf: ShelfStore?
    private(set) var timer: IslandTimer?
    private(set) var downloads: DownloadWatcher?
    private(set) var calendar: IslandCalendar?
    private(set) var agents: AgentTracker?
    private(set) var hub: WidgetHub?
    private var notifications: NotificationMirror?
    static let agentsKey = "module.notch.agents"
    private var audioTap: SystemAudioTap?
    private var tapStopWork: DispatchWorkItem?
    static let liveEQKey = "module.notch.liveEQ"
    static let downloadsKey = "module.notch.downloads"
    private var log: Logger?

    public init() {}

    /// Отключить хуки AI-агентов (используется при полном удалении приложения).
    public static func removeAgentHooks() {
        AgentHooks.markRunning(false)
        for agent in AgentHooks.Agent.allCases where AgentHooks.isInstalled(agent) {
            try? AgentHooks.uninstall(agent)
        }
    }

    public func activate(_ context: ModuleContext) async throws -> ModuleActivation {
        UserDefaults.standard.register(defaults: [Self.toastsKey: true, Self.liveKey: true])
        IslandPrefs.registerDefaults()
        log = context.log
        let np = NowPlaying(log: context.log)
        let c = IslandController(log: context.log)
        c.routesToasts = UserDefaults.standard.bool(forKey: Self.toastsKey)
        c.liveEnabled = UserDefaults.standard.bool(forKey: Self.liveKey)
        c.nowPlaying = np
        let shelfStore = ShelfStore(log: context.log)
        c.shelf = shelfStore
        shelf = shelfStore
        UserDefaults.standard.register(defaults: [Self.downloadsKey: true])
        let dw = DownloadWatcher(log: context.log)
        c.downloads = dw
        downloads = dw
        // Скачалось — строка под вырезом на экране с челкой.
        dw.onFinish = { [weak c] url in
            guard let w = c?.window() else { return }
            if w.model.content.isExpanded { return }
            w.show(.downloaded(url), for: 5)
            Haptics.tap()
        }
        if UserDefaults.standard.bool(forKey: Self.downloadsKey) { dw.start() }
        let cal = IslandCalendar(log: context.log)
        c.calendar = cal
        calendar = cal
        // За N минут до встречи — отсчёт в крыльях (поверх развёрнутого острова — тоже, потом вернётся).
        cal.onReminder = { [weak c] list in
            guard let w = c?.window(), !list.isEmpty else { return }
            w.show(.event(MeetingAlert(events: list, lead: IslandCalendar.lead)), for: 12)
            NSSound(named: "Tink")?.play()
            Haptics.tap()
        }
        cal.start()
        UserDefaults.standard.register(defaults: [Self.agentsKey: false])
        let ag = AgentTracker(log: context.log)
        c.agents = ag
        agents = ag
        // Агент ждёт ответа — строка держится, пока не ответишь (до 20 с); закончил — 4 с.
        ag.onNotice = { [weak c] n in
            guard let w = c?.window() else { return }
            w.show(.agent(n), for: n.waiting ? 20 : 4)
            if n.waiting { NSSound(named: "Funk")?.play() }
            Haptics.tap()
        }
        if UserDefaults.standard.bool(forKey: Self.agentsKey) { ag.start() }
        let nm = NotificationMirror(log: context.log)
        notifications = nm
        // Уведомление macOS — строкой из-под выреза (на экране с челкой; поверх развёрнутого — тоже).
        nm.onNote = { [weak c] note in
            // Нет острова под курсором — строку не показали, системный баннер не закрываем.
            guard let w = c?.window() else { return false }
            w.show(.notification(note), for: 6)
            Haptics.tap()
            return true
        }
        if UserDefaults.standard.bool(forKey: NotificationMirror.enabledKey) { nm.start() }
        let t = IslandTimer(log: context.log)
        c.timer = t
        timer = t
        // Время вышло — остров с челкой сам раскрывается на вкладке таймера.
        t.onFinish = { [weak c] in
            guard let w = c?.window() else { return }
            w.openHeld(.timer)
        }
        let wh = WidgetHub()
        c.hub = wh
        hub = wh
        wh.start()
        c.start()
        controller = c
        let h = HUDController(island: c, log: context.log)
        h.start(input: context.input)
        hud = h
        np.onChange = { old, new in
            guard old?.title != new?.title || old?.playing != new?.playing else { return }
            context.log.info("Сейчас играет: \(new.map { "\($0.playing ? "▶" : "⏸") \($0.title) — \($0.artist) [\($0.bundleID)]" } ?? "ничего", privacy: .public)")
        }
        np.start()
        nowPlaying = np
        NotchDockWidgets.register(player: np, timer: t, calendar: cal)
        // Живой эквалайзер: перехват звука только пока играет музыка (остановка — через 3 с паузы).
        UserDefaults.standard.register(defaults: [Self.liveEQKey: true])
        audioTap = SystemAudioTap(log: context.log)
        let refresh = np.onUpdate
        np.onUpdate = { [weak self] in
            refresh?()
            self?.updateAudioTap()
        }
        watchPresence()
        watchLevelsShown()
        updateAudioTap()
        switch context.input.state {
        case .running: return .running
        case .suspended: return .limited(String(localized: "HUD громкости и яркости выключен аварийной комбинацией"))
        case .noPermission: return .limited(String(localized: "HUD громкости и яркости ждёт «Универсального доступа»"))
        default: return .limited(String(localized: "Перехватчик не создан: HUD громкости и яркости не работает"))
        }
    }

    public func deactivate() {
        NotchDockWidgets.unregister()
        hud?.stop()
        hud = nil
        nowPlaying?.stop()
        nowPlaying = nil
        shelf = nil
        timer?.suspend()
        timer = nil
        downloads?.stop()
        downloads = nil
        calendar?.stop()
        calendar = nil
        tapStopWork?.cancel()
        audioTap?.stop()
        audioTap = nil
        levelsWatchGen &+= 1
        for o in presenceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            DistributedNotificationCenter.default().removeObserver(o)
            NotificationCenter.default.removeObserver(o)
        }
        presenceObservers = []
        // Следить перестали — флаги больше не правда; при включении прочитаем заново.
        screensAsleep = false
        sessionInactive = false
        screenLocked = false
        agents?.stop()
        agents = nil
        notifications?.stop()
        notifications = nil
        controller?.stop()
        controller = nil
        hub?.stop()
        hub = nil
    }

    public func settingsView() -> AnyView { AnyView(NotchSettings(module: self)) }

    func setRoutesToasts(_ on: Bool) { controller?.routesToasts = on }
    func setLive(_ on: Bool) {
        controller?.liveEnabled = on
        updateAudioTap()
    }
    /// Поменяли порядок важности или режим — перерисовать острова (и маскот мог включиться или выключиться).
    func islandPrefsChanged() {
        controller?.refresh()
        updateAudioTap()
    }
    /// Поменяли вид острова на экранах без челки — переставить окна.
    func islandStyleChanged() { controller?.sync("вид острова") }
    func setDownloads(_ on: Bool) { on ? downloads?.start() : downloads?.stop() }
    func setAgents(_ on: Bool) { on ? agents?.start() : agents?.stop() }
    func setNotifications(_ on: Bool) { on ? notifications?.start() : notifications?.stop() }

    // MARK: Перехват звука: только когда уровни кто-то показывает

    /// Экраны спят, сессия неактивна (другой пользователь) или экран заблокирован — уровни никто не видит.
    private var screensAsleep = false
    private var sessionInactive = false
    private var screenLocked = false
    private var presenceObservers: [NSObjectProtocol] = []
    /// Поколение слежения за островами: новое (смена экранов, выключение) обрывает старую цепочку.
    private var levelsWatchGen = 0

    /// Уровни звука показывают: музыка в покое у челки (эквалайзер), открытый плеер или маскот, который пляшет под музыку.
    /// «Главная» рисует свой эквалайзер без перехвата.
    private var levelsShown: Bool {
        guard let c = controller else { return false }
        return c.windows.values.contains { w in
            let m = w.model
            return m.content == .player || (m.liveEnabled && m.geometry.hasNotch) || m.mascotOn
        }
    }

    private func watchPresence() {
        readPresence()
        // 0 — экраны спят, 1 — сессия неактивна, 2 — экран заблокирован.
        let wnc = NSWorkspace.shared.notificationCenter
        let flags: [(Notification.Name, Int, Bool)] = [
            (NSWorkspace.screensDidSleepNotification, 0, true),
            (NSWorkspace.screensDidWakeNotification, 0, false),
            (NSWorkspace.sessionDidResignActiveNotification, 1, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, 1, false),
        ]
        for (name, which, on) in flags {
            presenceObservers.append(wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPresence(which, on) }
            })
        }
        let dnc = DistributedNotificationCenter.default()
        for (name, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            presenceObservers.append(dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPresence(2, on) }
            })
        }
        // Экраны сменились — у островов новые окна: следить за ними (после того как остров их пересоздаст).
        presenceObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                DispatchQueue.main.async {
                    self?.watchLevelsShown()
                    self?.updateAudioTap()
                }
            }
        })
    }

    /// Текущее состояние на момент включения: уведомления придут только о следующих переменах.
    private func readPresence() {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        sessionInactive = (session?["kCGSSessionOnConsoleKey"] as? Bool).map { !$0 } ?? false
        screenLocked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        if CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success, count > 0 {
            screensAsleep = ids.prefix(Int(count)).allSatisfy { CGDisplayIsAsleep($0) != 0 }
        } else {
            screensAsleep = false
        }
    }

    private func setPresence(_ which: Int, _ on: Bool) {
        switch which {
        case 0: screensAsleep = on
        case 1: sessionInactive = on
        default: screenLocked = on
        }
        updateAudioTap()
        // Проснулись или вернулись — острова могли пересоздаться: следить заново.
        if !on { watchLevelsShown() }
    }

    /// Открыли или закрыли плеер, включили музыку в покое — пересмотреть перехват.
    private func watchLevelsShown() {
        levelsWatchGen &+= 1
        let gen = levelsWatchGen
        withObservationTracking {
            _ = levelsShown
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.levelsWatchGen == gen else { return }
                self.updateAudioTap()
                self.watchLevelsShown()
            }
        }
    }

    func updateAudioTap() {
        guard let tap = audioTap else { return }
        let awake = !screensAsleep && !sessionInactive && !screenLocked
        let want = UserDefaults.standard.bool(forKey: Self.liveEQKey) && (nowPlaying?.info?.playing ?? false)
            && awake && levelsShown
        if want {
            tapStopWork?.cancel()
            tapStopWork = nil
            tap.start()
        } else if tap.runningOrStarting, tapStopWork == nil {
            let work = DispatchWorkItem { [weak self] in
                self?.tapStopWork = nil
                self?.audioTap?.stop()
            }
            tapStopWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }

    /// Показ всех состояний подряд на экране с челкой — для настроек и самопроверки.
    public func demo() {
        guard let c = controller else { return }
        let screen = NSScreen.screens.first { !IslandGeometry(screen: $0).isVirtual }
        let tint = ModuleColor.notch.color
        let steps: [(TimeInterval, IslandContent, TimeInterval)] = [
            (0.0, .wings(Wings(symbol: "speaker.wave.2.fill", tint: tint, leading: nil, trailing: .meter(0.45))), 1.0),
            (0.5, .wings(Wings(symbol: "speaker.wave.3.fill", tint: tint, leading: nil, trailing: .meter(0.75))), 1.2),
            (1.6, .wings(Wings(symbol: "bolt.fill", tint: Palette.success, leading: String(localized: "Заряд"), trailing: .text("82%"))), 1.4),
            (3.2, .wings(Wings(symbol: "scissors", tint: ModuleColor.finder.color, leading: String(localized: "Вырезано"),
                               trailing: .text(String(localized: "3 объекта")))), 1.4),
            (4.8, .banner(Banner(symbol: "photo", tint: ModuleColor.finder.color,
                                 text: String(localized: "Картинка сохранена в «Загрузки»"))), 1.8),
        ]
        for (at, content, hold) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { c.show(content, on: screen, for: hold) }
        }
    }

    /// Самопроверка: показать одно состояние.
    /// `ext <состояние>` — то же на экране без челки (внешний монитор).
    public func debugShow(_ arg: String) {
        guard let c = controller else { return }
        var arg = arg
        var screen = NSScreen.screens.first { !IslandGeometry(screen: $0).isVirtual }
        if arg.hasPrefix("ext ") {
            arg = String(arg.dropFirst(4))
            screen = NSScreen.screens.first { IslandGeometry(screen: $0).isVirtual }
        }
        let tint = ModuleColor.notch.color
        if arg.hasPrefix("mascot ") {
            // `mascot <состояние>` — реакция выбранного маскота на всех экранах; `mascot off` — вернуть к острову.
            let name = String(arg.dropFirst(7))
            if name == "tour" {
                // `mascot tour` — Клякса снова обойдёт вкладки при следующем раскрытии; раскрыть плеер.
                for w in c.windows.values { w.model.klyaksa.toured = false }
                c.window(for: screen)?.openPlayer()
                return
            }
            if name == "state" {
                // `mascot state` — частота кадров Блика и что держит её высокой.
                for w in c.windows.values { log?.notice("blik: \(w.model.blik.debugState, privacy: .public)") }
                return
            }
            if name.hasPrefix("render") {
                // `render [blik] [left|calm]` — раскадровка в $TMPDIR/bulk… или $TMPDIR/blik….
                let calm = name.hasSuffix("calm"), left = name.hasSuffix("left")
                let who = name.contains("blik") ? "blik" : name.contains("mig") ? "mig" : name.contains("klyaksa") ? "klyaksa" : "bulk"
                let dir = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent(who + (calm ? "-calm" : left ? "-left" : ""))
                switch who {
                case "blik": BlikRender.sheet(to: dir, calm: calm, left: left)
                case "mig": MigRender.sheet(to: dir, calm: calm, left: left)
                case "klyaksa": KlyaksaRender.sheet(to: dir, calm: calm, left: left)
                default: BulkRender.sheet(to: dir, calm: calm, left: left)
                }
                return
            }
            for w in c.windows.values {
                if name == "off" {
                    // Сбрасываем показ у всех персонажей — иначе невыбранный останется в превью.
                    for brain in [w.model.bulk, w.model.blik, w.model.mig, w.model.klyaksa] as [any MascotBrain] { brain.manual = nil; brain.observe(w.model.mascotSnapshot) }
                } else if let m = BulkMood(rawValue: name) { w.model.mascot.preview(m) }
            }
            return
        }
        switch arg {
        case "volume": c.show(.wings(Wings(symbol: "speaker.wave.2.fill", tint: tint, leading: nil, trailing: .meter(0.6))), on: screen, for: 4)
        case "charge": c.show(.wings(Wings(symbol: "bolt.fill", tint: Palette.success, leading: "Заряд", trailing: .text("82%"))), on: screen, for: 4)
        case "cut": c.show(.wings(Wings(symbol: "scissors", tint: ModuleColor.finder.color, leading: "Вырезано", trailing: .text("3 объекта"))), on: screen, for: 4)
        case "banner": c.show(.banner(Banner(symbol: "photo", tint: ModuleColor.finder.color, text: "Картинка сохранена в «Загрузки»")), on: screen, for: 4)
        case "mic on", "mic off":
            // mic on|off — как тумблер «Система → Микрофон»: значок, молния у маскота, крылья
            MicState.shared.muted = arg == "mic off"
            MicState.shared.changedAt = Date()
        case "hover": c.window(for: screen)?.model.hovering.toggle()
        case "player": c.window(for: screen)?.openPlayer()
        case "player hold": c.window(for: screen)?.openHeld(.player)
        case "rect":
            if let w = c.window(for: screen) { log?.notice("island rect: тело \(NSStringFromRect(w.bodyRect), privacy: .public), окно \(NSStringFromRect(w.panel.frame), privacy: .public), ухо \(w.model.earRadius), экран \(NSStringFromRect(w.model.geometry.screenFrame), privacy: .public), вырез \(NSStringFromRect(w.model.geometry.notch), privacy: .public)") }
        case "close": c.window(for: screen)?.closePlayer()
        case "devlist": c.window(for: screen)?.model.setDevicesOpen(true)
        case "shelf": c.window(for: screen)?.open(.shelf)
        case "drag":
            // Как будто файл тянут к острову: полка раскрывается с рамкой.
            if let w = c.window(for: screen) { w.dragMoved(NSPoint(x: w.model.geometry.notch.midX, y: w.model.geometry.screenFrame.maxY - 20)) }
        case "dragend": c.window(for: screen)?.dragEnded()
        case "catch":
            // Как бросок файла на полку: полка раскрывается перетаскиванием, тестовый файл ложится,
            // перетаскивание заканчивается; через 8 с тестовый файл убирается с полки.
            guard let w = c.window(for: screen), let store = shelf else { break }
            let g = w.model.geometry
            w.dragMoved(NSPoint(x: g.notch.midX, y: g.screenFrame.maxY - 20))
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Проверка полки.txt")
            try? "проверка".write(to: url, atomically: true, encoding: .utf8)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                store.add([url])
                w.dragEnded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    if let it = store.items.first(where: { $0.path == url.standardizedFileURL.path }) { store.remove(it.id) }
                }
            }
        case "shelfclear": shelf?.clear()
        case "dl":
            let m = c.window(for: screen)?.model
            log?.notice("dl: watcher=\(m?.downloads != nil) active=\(m?.downloads?.active.count ?? -1) live=\(m?.downloadLive ?? false) timerLive=\(m?.timerLive ?? false) content=\(String(describing: m?.content), privacy: .public)")
        case let a where a.hasPrefix("downloaded "):
            c.window(for: screen)?.show(.downloaded(URL(fileURLWithPath: String(a.dropFirst(11)))), for: 5)
        case "timer": c.window(for: screen)?.open(.timer)
        case "calendar": calendar?.reload(); c.window(for: screen)?.open(.calendar)
        case let a where a.hasPrefix("calendar mode "):
            // calendar mode <three|week|month> — вид календаря
            if let m = IslandCalendar.Mode(rawValue: String(a.dropFirst(14))) {
                calendar?.setMode(m)
                c.window(for: screen)?.open(.calendar)
            }
        case let a where a.hasPrefix("tab "): c.window(for: screen)?.open(.extra(String(a.dropFirst(4))))
        case "remind": calendar?.debugRemind()
        case "remind group": calendar?.debugRemind(count: 3)
        case "remind card":
            // Сразу раскрытая карточка встречи.
            if let cal = calendar {
                c.window(for: screen)?.show(.event(MeetingAlert(events: cal.debugAlertEvents(), lead: IslandCalendar.lead, expanded: true)), for: 30)
            }
        case let a where a.hasPrefix("testevent "):
            // testevent <мин> [link] — тестовая встреча; с link — со ссылкой на звонок
            let p = a.split(separator: " ")
            calendar?.debugAddTestEvent(minutes: p.count > 1 ? Double(p[1]) ?? 7 : 7, link: p.contains("link"))
        case "testeventdel": calendar?.debugRemoveTestEvent()
        case let a where a.hasPrefix("week "):
            // week <±n|0> — листать на n периодов текущего вида (3 дня, неделя, месяц); 0 — сегодня
            let v = Int(a.dropFirst(5)) ?? 0
            if v == 0 { calendar?.goToday() } else { calendar?.page(v) }
        case let a where a.hasPrefix("day "):
            // day <i> — выбрать день сетки: 0…2 (3 дня), 0…6 (неделя), 0…41 (месяц)
            if let i = Int(a.dropFirst(4)), let days = calendar?.gridDays, days.indices.contains(i) { calendar?.select(days[i]) }
        case let a where a.hasPrefix("agent "):
            // agent <claude|codex> <Event> [tool]
            let p = a.split(separator: " ").map(String.init)
            if p.count >= 3, let ag = AgentHooks.Agent(rawValue: p[1]) {
                agents?.debugEvent(ag, p[2], tool: p.count > 3 ? p[3] : nil,
                                   message: p[2] == "Notification" ? "Claude needs your permission to use Bash" : nil)
            }
        case "notes on": notifications?.start()
        case "notes off": notifications?.stop()
        case "eq":
            // Перехват звука вручную (без музыки) — проверка запуска и разрешения.
            audioTap?.running == true ? audioTap?.stop() : audioTap?.start()
        case "home":
            c.window(for: screen)?.open(.home)
        case let a where a.hasPrefix("slots "):
            // slots player,calendar,weather — виджеты в ряд; slots reset — по умолчанию
            let v = String(a.dropFirst(6))
            if v == "reset" { UserDefaults.standard.removeObject(forKey: DuoHome.slotsKey) } else { UserDefaults.standard.set(v, forKey: DuoHome.slotsKey) }
            c.refresh()
        case let a where a.hasPrefix("homestyle "):
            if let s = HomeStyle(rawValue: String(a.dropFirst(10))) { IslandPrefs.homeStyle = s; c.refresh() }
        case let a where a.hasPrefix("heropin "):
            let v = String(a.dropFirst(8))
            c.window(for: screen)?.model.pinHero(v == "auto" ? nil : v)
        case let a where a.hasPrefix("homeanim "):
            UserDefaults.standard.set(Double(a.dropFirst(9)) ?? 0.3, forKey: HomeAnim.key)
        case "hero":
            if let m = c.window(for: screen)?.model {
                log?.notice("hero: \(m.hero ?? "-", privacy: .public) авто \(m.autoHero ?? "-", privacy: .public) закреплён \(IslandPrefs.heroPin ?? "-", privacy: .public) | \(m.glances.map { "\($0.id)=\(Int($0.glance.relevance)) \($0.glance.value)" }.joined(separator: ", "), privacy: .public)")
            }
        case let a where a.hasPrefix("style "):
            // style <notch|floating|popup> [right|center] — вид на внешних мониторах
            let p = a.split(separator: " ").map(String.init)
            UserDefaults.standard.set(p[1], forKey: IslandPrefs.styleExternalKey)
            if p.count > 2 { UserDefaults.standard.set(p[2], forKey: IslandPrefs.placementKey) }
            c.sync("отладка")
        case let a where a.hasPrefix("arrival "):
            UserDefaults.standard.set(String(a.dropFirst(8)), forKey: IslandPrefs.arrivalKey)
        case "full":
            c.checkFullScreen()
            log?.notice("island: во весь экран \(c.windows.values.map { "\($0.model.geometry.style.rawValue) \($0.model.fullscreen)" }.joined(separator: ", "), privacy: .public)")
        case "home edit":
            c.window(for: screen)?.model.homeEditing.toggle()
        case let a where a.hasPrefix("home page "):
            c.window(for: screen)?.model.homePage = Int(a.dropFirst(10)) ?? 0
        case let a where a.hasPrefix("widgets "):
            // widgets player,weather,calendar — набор «Главной»
            IslandPrefs.widgets = a.dropFirst(8).split(separator: ",").map(String.init)
            c.refresh(); hub?.refresh()
        case let a where a.hasPrefix("layout "):
            if let l = HomeLayout(rawValue: String(a.dropFirst(7))) { IslandPrefs.layout = l; c.refresh() }
        case let a where a.hasPrefix("wide "):
            IslandPrefs.wide = Set(a.dropFirst(5).split(separator: ",").map(String.init)); c.refresh()
        case let a where a.hasPrefix("openw "):
            // openw <виджет> — как щелчок по карточке
            c.window(for: screen)?.model.openWidget(String(a.dropFirst(6)), anchor: UnitPoint(x: 0.3, y: 0.6))
        case "note edit": c.window(for: screen)?.model.noteEditing.toggle()
        case "weather":
            let w = hub?.weather
            log?.notice("weather: место \(w?.place?.name ?? "-", privacy: .public) данные \(w?.data.map { "\($0.temp)° код \($0.code) день \($0.isDay) часов \($0.hours.count) дней \($0.days.count)" } ?? "нет", privacy: .public) ошибка \(w?.failed ?? false)")
            let r = hub?.rates
            log?.notice("rates: база \(RatesService.base, privacy: .public) \(RatesService.list.map { "\($0)=\(r?.today[$0] ?? -1)/\(r?.yesterday[$0] ?? -1)" }.joined(separator: " "), privacy: .public)")
        case "tap":
            // tap — как щелчок по острову (на экране под курсором)
            c.window()?.tapped()
        case let a where a.hasPrefix("choose "):
            if let act = IslandActivity(rawValue: String(a.dropFirst(7))) { c.window()?.model.choose(act) }
        case let a where a.hasPrefix("pin "):
            // pin <activity> — как щелчок по пузырю
            if let act = IslandActivity(rawValue: String(a.dropFirst(4))) { c.window(for: screen)?.model.pin(act) }
        case let a where a.hasPrefix("surface "):
            // surface <black|glass|frosted|gradient|radial|solid> — заливка острова
            UserDefaults.standard.set(String(a.dropFirst(8)), forKey: IslandSurface.key)
            c.refresh()
        case let a where a.hasPrefix("hudcolor "):
            UserDefaults.standard.set(String(a.dropFirst(9)), forKey: HUDColorMode.key)
        case let a where a.hasPrefix("multi "):
            UserDefaults.standard.set(String(a.dropFirst(6)), forKey: IslandPrefs.multiKey)
            c.refresh()
        case "activities":
            if let m = c.window(for: screen)?.model {
                log?.notice("island: активны \(m.activeOrdered.map(\.rawValue).joined(separator: ","), privacy: .public) главный \(m.primary?.rawValue ?? "-", privacy: .public) пузыри \(m.bubbles.map(\.rawValue).joined(separator: ","), privacy: .public)")
            }
        case let a where a.hasPrefix("timer "):
            // timer <секунды> | timer stop | timer pause
            let v = String(a.dropFirst(6))
            switch v {
            case "stop": timer?.stop(); timer?.debugSeconds = nil
            case "simple": timer?.mode = .simple
            case "pomomode": timer?.mode = .pomodoro
            case let v where v.hasPrefix("pomo"):
                // timer pomo <сек> — помодоро с этапами по <сек> секунд
                timer?.mode = .pomodoro
                timer?.debugSeconds = Double(v.dropFirst(5)) ?? 3
                timer?.startPhase()
            case "pause": timer?.toggle()
            default: timer?.start(Double(v) ?? 60)
            }
        case let a where a.hasPrefix("pull "):
            c.window(for: screen)?.model.pull = CGFloat(Double(a.dropFirst(5)) ?? 0)
        case let a where a.hasPrefix("add "):
            shelf?.add([URL(fileURLWithPath: String(a.dropFirst(4)))])
        case "vol": hud?.showVolume()
        case "bright": hud?.showBrightness()
        case "device": hud?.showDevice(force: true)
        case "buds":
            // Как подключение Bluetooth-наушников: имя, значок и громкость устройства.
            // Заряд приходит чуть позже и дописывается в то же крыло.
            var w = Wings(symbol: "headphones", tint: ModuleColor.notch.color, leading: "REDMI Buds 8 Pro", trailing: .meter(0.5))
            c.show(.wings(w), on: screen, for: 3)
            w.battery = 72
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [w] in c.show(.wings(w), on: screen, for: 2.4) }
        case "power": hud?.debugPower("charge")
        case "low": hud?.debugPower("low")
        case "devices":
            let list = AudioOutput.outputDevices.map { "\($0.id == AudioOutput.device ? "●" : "○") \($0.shortName) [\($0.symbol)]" }
            log?.notice("devices: \(list.joined(separator: ", "), privacy: .public)")
        case "np":
            let i = nowPlaying?.info
            let line = "np state=\(String(describing: nowPlaying?.state)) title=\(i?.title ?? "-") pos=\(i?.position() ?? -1)/\(i?.duration ?? -1) art=\(i?.artwork != nil)"
            log?.notice("\(line, privacy: .public)")
        default: demo()
        }
    }
}

struct NotchSettings: View {
    let module: NotchModule
    @AppStorage(NotchModule.toastsKey) private var toastsOn = true
    @AppStorage(HUDController.keysKey) private var keysOn = true
    @AppStorage(HUDController.powerKey) private var powerOn = true
    @AppStorage(HUDController.deviceKey) private var deviceOn = true
    @AppStorage(NotchModule.liveKey) private var liveOn = true
    @AppStorage(NotchModule.downloadsKey) private var downloadsOn = true
    @AppStorage(NotchModule.liveEQKey) private var liveEQ = true
    @AppStorage(NotchModule.agentsKey) private var agentsOn = false
    @AppStorage(NotificationMirror.enabledKey) private var notesOn = false
    @AppStorage(NotificationMirror.dismissKey) private var notesDismiss = false
    @AppStorage(AgentTracker.waitKey) private var agentWait = true
    @AppStorage(AgentTracker.doneKey) private var agentDone = true
    @State private var hooksTick = 0
    @State private var hookError: String?
    @AppStorage(IslandCalendar.reminderKey) private var reminderOn = true
    @AppStorage(IslandCalendar.leadKey) private var lead = 5
    @AppStorage(IslandCalendar.remindersKey) private var remindersOn = false
    @AppStorage(IslandCalendar.hideDoneKey) private var hideDone = false
    @AppStorage(IslandPrefs.hoverOpenKey) private var hoverOpen = false
    @AppStorage(IslandPrefs.openDelayKey) private var openDelay = 1.0
    @AppStorage(IslandPrefs.closeDelayKey) private var closeDelay = 1.0
    @AppStorage(IslandTimer.focusKey) private var focus = 25
    @AppStorage(IslandTimer.shortKey) private var shortBreak = 5
    @AppStorage(IslandTimer.longKey) private var longBreak = 15
    @AppStorage(IslandTimer.everyKey) private var every = 4
    @AppStorage(IslandTimer.autoNextKey) private var autoNext = false
    @AppStorage(IslandPrefs.multiKey) private var multi = IslandMulti.bubbles.rawValue
    @State private var order = IslandPrefs.order
    @AppStorage(IslandPrefs.openTargetKey) private var openTarget = HomeOpen.home.rawValue
    @AppStorage(IslandPrefs.layoutKey) private var layout = HomeLayout.mixed.rawValue
    @AppStorage(IslandPrefs.homeStyleKey) private var homeStyle = HomeStyle.bento.rawValue
    @AppStorage(DuoHome.slotsKey) private var duoSlotsRaw = ""
    @AppStorage(IslandHeaderStyle.key) private var headerStyle = IslandHeaderStyle.labels.rawValue
    @AppStorage(HomeAnim.key) private var homeAnim = 0.3
    @AppStorage(RatesService.baseKey) private var ratesBase = ""
    @AppStorage(RatesService.listKey) private var ratesList = ""
    @State private var placeName = ""
    @AppStorage(IslandSurface.key) private var surface = IslandSurface.black.rawValue
    @AppStorage(IslandSurface.colorAKey) private var colorA = 0x1B1B3A
    @AppStorage(IslandSurface.colorBKey) private var colorB = 0x5B2A86
    @AppStorage(IslandSurface.realNotchKey) private var surfaceOnNotch = false
    @AppStorage(HUDColorMode.key) private var hudColor = HUDColorMode.color.rawValue
    @AppStorage(IslandPrefs.styleBuiltInKey) private var styleBuiltIn = IslandStyle.notch.rawValue
    @AppStorage(IslandPrefs.styleExternalKey) private var styleExternal = IslandStyle.notch.rawValue
    @AppStorage(IslandPrefs.arrivalKey) private var arrival = IslandArrival.drop.rawValue
    @AppStorage(IslandPrefs.placementKey) private var placement = IslandPlacement.center.rawValue
    @AppStorage(IslandPrefs.miniDropKey) private var miniDrop = true

    var body: some View {
        Group {
            activitiesSection
            MascotSection(onChange: { module.islandPrefsChanged() })
            lookSection
            styleSection
            widgetsSection
            openingSection
            indicatorsSection
            musicSection
        }
        Group {
            notificationsSection
            agentsSection
            calendarSection
            pomodoroSection
        }
    }

    /// Несколько процессов сразу и порядок важности (перетаскиванием; первый активный — в острове).
    private var activitiesSection: some View {
        let mode = IslandMulti(rawValue: multi) ?? .bubbles
        return SettingsSection(String(localized: "Процессы у челки"), footer: String(localized: "Перетаскивание задаёт порядок важности")) {
            Row(String(localized: "Несколько сразу")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(mode.about)
                    Picker("", selection: $multi) {
                        ForEach(IslandMulti.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .onChange(of: multi) { _, _ in module.islandPrefsChanged() }
                }
            }
            List {
                ForEach(order) { a in
                    HStack(spacing: 10) {
                        Text(a.title)
                        Spacer()
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                .onMove { from, to in
                    order.move(fromOffsets: from, toOffset: to)
                    IslandPrefs.order = order
                    module.islandPrefsChanged()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: CGFloat(order.count) * 34 + 8)
            .modifier(FreeRow())
        }
    }

    private var openingSection: some View {
        SettingsSection(String(localized: "Открытие")) {
            toggleRow(String(localized: "Открывать при наведении"), isOn: $hoverOpen)
            if hoverOpen {
                delayRow(String(localized: "Задержка открытия"), value: $openDelay, range: 0...2)
            }
            delayRow(String(localized: "Задержка закрытия"), value: $closeDelay, range: 0.1...2)
            Row(String(localized: "Открывать на")) { EmptyView() } trailing: {
                Picker("", selection: $openTarget) {
                    ForEach(HomeOpen.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            }
        }
        .animation(Springs.control, value: hoverOpen)
    }

    /// Индикаторы у челки и подтверждения других модулей.
    private var indicatorsSection: some View {
        SettingsSection(String(localized: "Индикаторы")) {
            Row(String(localized: "Громкость и яркость")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Заменяет системный индикатор. С ⌥ шаг вдвое меньше, с ⌥⇧ вчетверо."))
                    toggle($keysOn, String(localized: "Громкость и яркость"))
                }
            }
            toggleRow(String(localized: "Зарядка"), isOn: $powerOn)
            toggleRow(String(localized: "Устройство звука"), isOn: $deviceOn)
            toggleRow(String(localized: "Загрузки"), isOn: $downloadsOn)
                .onChange(of: downloadsOn) { _, on in module.setDownloads(on) }
            toggleRow(String(localized: "Подтверждения действий"), isOn: $toastsOn)
                .onChange(of: toastsOn) { _, on in module.setRoutesToasts(on) }
            Row(String(localized: "Демонстрация")) { EmptyView() } trailing: {
                Button("Показать") { module.demo() }.buttonStyle(.secondary)
            }
        }
    }

    private var musicSection: some View {
        SettingsSection(String(localized: "Музыка")) {
            toggleRow(String(localized: "Обложка и эквалайзер у челки"), isOn: $liveOn)
                .onChange(of: liveOn) { _, on in module.setLive(on) }
            Row(String(localized: "Эквалайзер по звуку")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Полоски следуют за настоящим звуком. macOS попросит разрешение «Запись системного звука», звук никуда не сохраняется."))
                    toggle($liveEQ, String(localized: "Эквалайзер по звуку"))
                }
            }
            .onChange(of: liveEQ) { _, _ in module.updateAudioTap() }
        }
    }

    private var notificationsSection: some View {
        SettingsSection(String(localized: "Уведомления")) {
            toggleRow(String(localized: "Уведомления в острове"), isOn: $notesOn)
                .onChange(of: notesOn) { _, on in module.setNotifications(on) }
            if notesOn {
                toggleRow(String(localized: "Скрывать системный баннер"), subtitle: String(localized: "Уведомление при этом закрывается"), isOn: $notesDismiss)
            }
        }
        .animation(Springs.control, value: notesOn)
    }

    private var agentsSection: some View {
        SettingsSection(String(localized: "AI-агенты")) {
            toggleRow(String(localized: "Агенты у челки"), isOn: $agentsOn)
                .onChange(of: agentsOn) { _, on in module.setAgents(on) }
            if agentsOn {
                ForEach(AgentHooks.Agent.allCases, id: \.rawValue) { agent in hookRow(agent) }
                toggleRow(String(localized: "Сообщать, когда ждёт ответа"), isOn: $agentWait)
                toggleRow(String(localized: "Сообщать, когда закончил"), isOn: $agentDone)
            }
            if let hookError {
                Text(hookError).font(Typo.caption).foregroundStyle(Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(FreeRow())
            }
        }
        .animation(Springs.control, value: agentsOn)
    }

    private var calendarSection: some View {
        let denied = remindersOn && module.calendar?.remindersAccess == .denied
        return SettingsSection(String(localized: "Календарь")) {
            toggleRow(String(localized: "Напоминать о встречах"), isOn: $reminderOn)
            if reminderOn {
                stepperRow(String(localized: "Напоминать за"), value: $lead, range: 1...30) { String(localized: "\($0) мин") }
            }
            Row(String(localized: "Напоминания в календаре"), subtitle: denied ? String(localized: "Нет доступа к Напоминаниям") : nil) {
                EmptyView()
            } trailing: {
                HStack(spacing: Spacing.s) {
                    if denied {
                        Button("Открыть настройки") { module.calendar?.openRemindersPrivacy() }.buttonStyle(.secondary)
                    }
                    toggle($remindersOn, String(localized: "Напоминания в календаре"))
                }
            }
            if remindersOn {
                toggleRow(String(localized: "Скрывать выполненные"), isOn: $hideDone)
            }
        }
        .animation(Springs.control, value: reminderOn)
        .animation(Springs.control, value: remindersOn)
        .onChange(of: remindersOn) { _, _ in module.calendar?.remindersSettingChanged() }
        .onChange(of: hideDone) { _, _ in module.calendar?.hideDoneChanged() }
    }

    private var pomodoroSection: some View {
        SettingsSection(String(localized: "Помодоро")) {
            stepperRow(String(localized: "Фокус"), value: $focus, range: 5...90) { String(localized: "\($0) мин") }
            stepperRow(String(localized: "Короткий перерыв"), value: $shortBreak, range: 1...30) { String(localized: "\($0) мин") }
            stepperRow(String(localized: "Длинный перерыв"), value: $longBreak, range: 5...60) { String(localized: "\($0) мин") }
            stepperRow(String(localized: "Длинный перерыв после"), value: $every, range: 2...8) { String(localized: "\($0) фокусов", comment: "plural") }
            toggleRow(String(localized: "Начинать следующий этап сам"), isOn: $autoNext)
        }
    }

    private func hookRow(_ agent: AgentHooks.Agent) -> some View {
        let _ = hooksTick
        let installed = AgentHooks.isInstalled(agent)
        let available = AgentHooks.isAvailable(agent)
        return Row(agent.title, subtitle: !available ? String(localized: "Не установлен") : installed ? String(localized: "Подключено") : nil) {
            EmptyView()
        } trailing: {
            if available {
                let action = {
                    do {
                        installed ? try AgentHooks.uninstall(agent) : try AgentHooks.install(agent)
                        hookError = nil
                    } catch {
                        hookError = "\(agent.title): \(error.localizedDescription)"
                    }
                    hooksTick += 1
                }
                HStack(spacing: Spacing.s) {
                    if installed {
                        Button("Отключить", action: action).buttonStyle(.secondary)
                    } else {
                        if agent == .codex {
                            InfoButton(String(localized: "Codex один раз попросит доверять новым хукам."))
                        }
                        Button("Подключить", action: action).buttonStyle(.primary)
                    }
                }
            }
        }
    }

    private func stepperRow(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, label: @escaping (Int) -> String) -> some View {
        Row(title) { EmptyView() } trailing: {
            HStack(spacing: Spacing.s) {
                Text(label(value.wrappedValue)).font(Typo.numeric).foregroundStyle(Palette.textSecondary)
                Stepper("", value: value, in: range).labelsHidden()
            }
        }
    }

    /// «0,3 с» по-русски, «0.3 s» по-английски.
    private static func seconds(_ v: Double) -> String {
        let n = String(format: "%.1f", v)
        let number = AppLanguage.current == .ru ? n.replacingOccurrences(of: ".", with: ",") : n
        return String(localized: "\(number) с")
    }

    private func delayRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        Row(title) { EmptyView() } trailing: {
            HStack(spacing: Spacing.m) {
                Slider(value: value, in: range, step: 0.1).frame(width: 180)
                Text(Self.seconds(value.wrappedValue))
                    .font(Typo.numeric).foregroundStyle(Palette.textSecondary)
                    .frame(width: 44, alignment: .trailing)
            }
        }
    }

    /// Вид острова: заливка, свои цвета, цвет шкал громкости и яркости.
    private var lookSection: some View {
        let current = IslandSurface(rawValue: surface) ?? .black
        return SettingsSection(String(localized: "Вид острова")) {
            Row(String(localized: "Заливка")) { EmptyView() } trailing: {
                Picker("", selection: $surface) {
                    ForEach(IslandSurface.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
                .onChange(of: surface) { _, _ in module.islandPrefsChanged() }
            }
            if current.usesColors {
                Row(current == .solid ? String(localized: "Цвет") : String(localized: "Цвета"), subtitle: current == .radial ? String(localized: "Край и центр") : nil) {
                    EmptyView()
                } trailing: {
                    HStack(spacing: Spacing.s) {
                        ColorPicker("", selection: hexBinding($colorA), supportsOpacity: false).labelsHidden()
                        if current != .solid {
                            ColorPicker("", selection: hexBinding($colorB), supportsOpacity: false).labelsHidden()
                        }
                    }
                    .onChange(of: colorA) { _, _ in module.islandPrefsChanged() }
                    .onChange(of: colorB) { _, _ in module.islandPrefsChanged() }
                }
            }
            if current != .black {
                toggleRow(String(localized: "Заливка на экране с челкой"), isOn: $surfaceOnNotch)
                    .onChange(of: surfaceOnNotch) { _, _ in module.islandPrefsChanged() }
            }
            Row(String(localized: "Цвет шкал громкости и яркости")) { EmptyView() } trailing: {
                Picker("", selection: $hudColor) {
                    ForEach(HUDColorMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            }
        }
    }

    /// Цвет ⇄ число 0xRRGGBB в настройках.
    private func hexBinding(_ v: Binding<Int>) -> Binding<Color> {
        Binding(get: { Color(hex: UInt32(v.wrappedValue)) }, set: { c in
            let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
            v.wrappedValue = Int(n.redComponent * 255) << 16 | Int(n.greenComponent * 255) << 8 | Int(n.blueComponent * 255)
        })
    }

    /// Экраны без челки: вырез, парящий или всплывающий остров; как появляется; где стоит.
    private var styleSection: some View {
        let styles = [styleBuiltIn, styleExternal]
        return SettingsSection(String(localized: "Экраны без челки")) {
            stylePicker(String(localized: "MacBook без челки"), selection: $styleBuiltIn)
            stylePicker(String(localized: "Внешние мониторы"), selection: $styleExternal,
                        info: String(localized: "Вырез и парящий остров видны всегда. Всплывающий появляется при событии или наведении на верх экрана."))
            if styles.contains(IslandStyle.popup.rawValue) {
                Row(String(localized: "Как появляется")) { EmptyView() } trailing: {
                    Picker("", selection: $arrival) {
                        ForEach(IslandArrival.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                }
            }
            if styles.contains(IslandStyle.popup.rawValue) {
                toggleRow(String(localized: "Мини-капля в покое"), subtitle: String(localized: "Капсула под строкой меню, пока идёт процесс"), isOn: $miniDrop)
                    .onChange(of: miniDrop) { _, _ in module.islandPrefsChanged() }
            }
            if styles.contains(where: { $0 != IslandStyle.notch.rawValue }) {
                Row(String(localized: "Положение")) { EmptyView() } trailing: {
                    Picker("", selection: $placement) {
                        ForEach(IslandPlacement.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .onChange(of: placement) { _, _ in module.islandStyleChanged() }
                }
            }
        }
        .animation(Springs.control, value: styles)
    }

    private func stylePicker(_ title: String, selection: Binding<String>, info: String? = nil) -> some View {
        Row(title) { EmptyView() } trailing: {
            HStack(spacing: Spacing.s) {
                if let info { InfoButton(info) }
                Picker("", selection: selection) {
                    ForEach(IslandStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
                .onChange(of: selection.wrappedValue) { _, _ in module.islandStyleChanged() }
            }
        }
    }

    /// Виджеты «Главной»: раскладка, город погоды, часы, валюты.
    @ViewBuilder private var widgetsSection: some View {
        SettingsSection(String(localized: "Главная")) {
            Row(String(localized: "Вид «Главной»")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Набор и порядок виджетов меняются в самом острове: нажми и подержи виджет."))
                    Picker("", selection: $homeStyle) {
                        ForEach(HomeStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .onChange(of: homeStyle) { _, _ in module.islandPrefsChanged() }
                }
            }
            if homeStyle == HomeStyle.duo.rawValue {
                let slots: [String] = { _ = duoSlotsRaw; return DuoHome.slots }()
                Row(String(localized: "Виджетов в ряд")) { EmptyView() } trailing: {
                    Picker("", selection: Binding(get: { slots.count }, set: { DuoHome.setCount($0); module.islandPrefsChanged() })) {
                        ForEach(Array(DuoHome.counts), id: \.self) { Text(verbatim: "\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                ForEach(Array(slots.enumerated()), id: \.offset) { i, id in
                    Row(String(localized: "Виджет \(i + 1)")) { EmptyView() } trailing: {
                        Picker("", selection: Binding(get: { id }, set: { DuoHome.replace(i, with: $0); module.islandPrefsChanged() })) {
                            ForEach(WidgetEntry.all) { e in Label(e.title, systemImage: e.symbol).tag(e.id) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                    }
                }
            }
            if homeStyle == HomeStyle.cards.rawValue {
                Row(String(localized: "Раскладка")) { EmptyView() } trailing: {
                    Picker("", selection: $layout) {
                        ForEach(HomeLayout.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .onChange(of: layout) { _, _ in module.islandPrefsChanged() }
                }
            }
            Row(String(localized: "Шапка острова")) { EmptyView() } trailing: {
                Picker("", selection: $headerStyle) {
                    ForEach(IslandHeaderStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
                .onChange(of: headerStyle) { _, _ in module.islandPrefsChanged() }
            }
            Row(String(localized: "Скорость появления виджетов")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    Text("Быстро").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    Slider(value: $homeAnim, in: 0...1).frame(width: 150)
                    Text("Медленно").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
            }
        }
        SettingsSection(String(localized: "Погода")) {
            Row(String(localized: "Город"), subtitle: placeName.isEmpty ? String(localized: "По часовому поясу Mac") : placeName) {
                EmptyView()
            } trailing: { EmptyView() }
            WeatherCityPicker(service: module.hub?.weather) { placeName = $0.name }
                .modifier(FreeRow())
                .onAppear { placeName = module.hub?.weather.place?.name ?? "" }
        }
        SettingsSection(String(localized: "Часы мира")) {
            ClocksSettings().modifier(FreeRow())
        }
        SettingsSection(String(localized: "Курсы валют")) {
            let regionCurrency = Locale.current.currency?.identifier ?? "USD"
            Row(String(localized: "Основная валюта")) { EmptyView() } trailing: {
                TextField(regionCurrency, text: $ratesBase).textFieldStyle(.roundedBorder).frame(width: 70)
                    .onSubmit { module.hub?.rates.refreshIfStale(force: true) }
            }
            Row(String(localized: "Показывать курсы")) { EmptyView() } trailing: {
                TextField("USD, EUR", text: $ratesList).textFieldStyle(.roundedBorder).frame(width: 150)
                    .onSubmit { module.hub?.rates.refreshIfStale(force: true) }
            }
        }
    }

    private func toggle(_ isOn: Binding<Bool>, _ label: String) -> some View {
        Toggle("", isOn: isOn).toggleStyle(TintedToggleStyle()).labelsHidden()
            .accessibilityLabel(label)
    }

    private func toggleRow(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) -> some View {
        Row(title, subtitle: subtitle) { EmptyView() } trailing: {
            toggle(isOn, title)
        }
    }
}

/// Строка формы со своим содержимым (список, поиск города): в своих темах — отступы как у Row,
/// в «Системном» отступы даёт форма.
struct FreeRow: ViewModifier {
    @Environment(\.themeStyle) private var style

    func body(content: Content) -> some View {
        if style == .native {
            content
        } else {
            content.padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
        }
    }
}
