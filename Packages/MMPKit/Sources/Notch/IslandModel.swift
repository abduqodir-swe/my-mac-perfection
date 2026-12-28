import AppKit
import Core
import SwiftUI

/// Что показывает правое крыло.
enum WingValue: Equatable {
    case text(String)
    case meter(Double)
    case symbol(String)
}

/// Содержимое крыльев: слева значок и короткая подпись, справа значение.
struct Wings: Equatable {
    var symbol: String
    var tint: Color
    var leading: String?
    var trailing: WingValue?
    /// Вид события: повтор того же вида (громкость ещё раз) обновляет значение на месте.
    var kind: String = ""
    /// Заряд устройства рядом со значком (наушники), %.
    var battery: Int?
    /// Уровень по нижней кромке острова (заряд Mac), 0…1.
    var rim: Double?
}

/// Сообщение, которое не помещается в крылья: остров опускается ниже выреза строкой.
struct Banner: Equatable {
    var symbol: String
    var tint: Color
    var text: String
}

/// Событие HUD вне острова. Номер меняется с каждым новым показом: громкость ещё раз — то же событие.
struct HUDEcho: Equatable {
    var event: HUDEvent
    var number: Int
}

enum IslandContent: Equatable {
    case idle
    case wings(Wings)
    case banner(Banner)
    /// Развёрнутый плеер.
    case player
    /// Развёрнутая полка.
    case shelf
    /// Развёрнутый таймер.
    case timer
    /// Файл скачался: строка под вырезом.
    case downloaded(URL)
    /// Развёрнутый календарь.
    case calendar
    /// Предупреждение о встрече: обратный отсчёт в крыльях, по щелчку — карточка.
    case event(MeetingAlert)
    /// AI-агент ждёт ответа или закончил: строка под вырезом.
    case agent(AgentNotice)
    /// Уведомление macOS: строка под вырезом.
    case notification(MirroredNote)
    /// Вкладка другого модуля (например, «Система») — развёрнутый остров.
    case extra(String)
    /// Выбор главного процесса (первый щелчок, когда активно несколько).
    case chooser
    /// Предложение модуля с кнопкой («Дочистить»): строка под вырезом.
    case offer(OfferMessage)
    /// «Главная»: ряд виджетов.
    case home
    /// Виджет, раскрытый во весь остров (погода).
    case widget(String)

    var isIdle: Bool { self == .idle }
    /// Развёрнутый остров со вкладками.
    var isExpanded: Bool {
        if case .extra = self { return true }
        if case .widget = self { return true }
        return self == .player || self == .shelf || self == .timer || self == .calendar || self == .home
    }
}

/// Состояние острова на одном экране. Вид рисует размер и содержимое по нему;
/// размер считается здесь, чтобы окно знало, где у острова край (для наведения).
@Observable final class IslandModel {
    nonisolated deinit {}
    var geometry: IslandGeometry
    var content: IslandContent = .idle {
        // Героя «Главной» в закрытом острове не считаем — пересчитать до открытия (ещё без «курсор на острове держит героя»).
        willSet { if newValue == .home, content != .home { updateHero() } }
        didSet { if content != oldValue { syncDrop(from: oldValue) } }
    }
    /// Капля всплывающего острова: падает, поднимается или вливается.
    var drop: DropPhase?
    /// Счётчик «желе»: остров коротко пружинит (наведение, щелчок, влившаяся капля).
    var jelly = 0
    /// Курсор подошёл к тосту — тост становится прозрачным и пропускает щелчки.
    var dodge = false
    @ObservationIgnored private var dropWork: DispatchWorkItem?
    @ObservationIgnored private var lastVisible = false
    @ObservationIgnored private var lastSize = CGSize.zero

    /// Всплывающий остров: стал виден — капля падает и растекается; спрятался — собирается и уходит вверх;
    /// новое событие поверх показанного — капля вливается в него.
    func syncDrop(from old: IslandContent? = nil) {
        let v = visible
        defer {
            lastVisible = v
            if v { lastSize = baseSize }
        }
        guard geometry.style == .popup, pull == 0 else { return }
        let event = old.map { $0 != content && !content.isIdle && !content.isExpanded } ?? false
        if IslandPrefs.arrival == .drop {
            if v, !lastVisible { startDrop(.falling(Date())) }
            else if !v, lastVisible { startDrop(.rising(Date(), lastSize)) }
            else if v, lastVisible, event { startDrop(.merging(Date())) }
        } else if v, lastVisible, event {
            jelly &+= 1
        }
    }

    func startDrop(_ phase: DropPhase) {
        dropWork?.cancel()
        drop = phase
        if case .merging = phase {
            // Капля коснулась острова — он «булькает».
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { [weak self] in self?.jelly &+= 1 }
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.drop == phase else { return }
            withAnimation(.easeOut(duration: 0.22)) { self.drop = nil }
        }
        dropWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + phase.duration, execute: work)
    }
    /// Событие HUD, которое сейчас показано тостом вне острова: остров его не рисует, но маскот на него отзывается.
    var hudEcho: HUDEcho?
    /// Номер показа: новое событие того же вида заново проигрывает появление содержимого.
    var revision = 0
    var hovering = false {
        didSet { if hovering != oldValue, geometry.style == .popup { syncDrop() } }
    }
    /// Счётчик внешних изменений (загрузки, таймер, плеер, полка). Остров перерисовывается надёжно,
    /// только когда меняется его собственное состояние; изменения в чужих объектах сдвигают этот счётчик.
    var tick = 0
    /// Плеер перевёрнут на экран «Выход звука».
    private(set) var devicesOpen = false

    func setDevicesOpen(_ open: Bool) { devicesOpen = open }
    /// Показывать играющую музыку в покое (обложка слева, эквалайзер справа).
    var liveEnabled = true
    @ObservationIgnored weak var player: NowPlaying?
    @ObservationIgnored weak var shelf: ShelfStore?
    @ObservationIgnored weak var timer: IslandTimer?
    @ObservationIgnored weak var downloads: DownloadWatcher?
    @ObservationIgnored weak var calendar: IslandCalendar?
    @ObservationIgnored weak var agents: AgentTracker?
    /// Маскот острова: свой мозг на каждом экране.
    @ObservationIgnored let bulk = BulkBrain()
    @ObservationIgnored let blik = BlikBrain()
    @ObservationIgnored let mig = MigBrain()
    @ObservationIgnored let linza = NeoMascotBrain(accentFor: NeoMascotBrain.linzaAccent)
    @ObservationIgnored let ogon = NeoMascotBrain(accentFor: NeoMascotBrain.ogonAccent)
    @ObservationIgnored let cosmo = NeoMascotBrain(accentFor: NeoMascotBrain.cosmoAccent)
    /// Нажали кнопку предложения — убрать строку.
    @ObservationIgnored var dismissOffer: (() -> Void)?
    /// Щелчок по предупреждению о встрече или кнопка карточки.
    @ObservationIgnored var onMeeting: ((MeetingAction) -> Void)?
    /// Курсор над полоской «весь день»: горизонтальная прокрутка листает её, а не период.
    @ObservationIgnored var calendarSideScroll = false
    /// Главный, выбранный щелчком по пузырю (пока он активен).
    var pinned: IslandActivity?
    /// Шаг режима «По очереди».
    var rotation = 0

    // MARK: «Главная»

    var homePage = 0
    /// Правка виджетов прямо в острове: карточки покачиваются, их можно двигать, убирать, менять размер.
    var homeEditing = false
    /// Откуда раскрывается вкладка (щелчок по карточке) — вкладка вырастает из неё.
    var zoomAnchor: UnitPoint?
    /// Курсор в координатах тела острова — карточки наклоняются за ним.
    var pointer: CGPoint?
    /// Печатают заметку: окну острова нужен ввод с клавиатуры.
    var noteEditing = false {
        didSet { if noteEditing != oldValue { onNoteEditing?(noteEditing) } }
    }
    @ObservationIgnored weak var hub: WidgetHub?
    /// Автогерой «Главной» (с удержанием) и с какого момента он герой.
    var heroHeld: String?
    @ObservationIgnored var heroSince = Date.distantPast
    /// Вид «Главной» листает свои страницы свайпом двумя пальцами вбок: +1 — дальше, -1 — назад.
    /// Вернул true — свайп его. nil — листаются страницы ряда карточек.
    @ObservationIgnored var homePager: ((Int) -> Bool)?
    /// На «Главной» есть вертикальный список (лента, сводка): вертикальная прокрутка — ему, а не сворачиванию острова.
    @ObservationIgnored var homeVerticalScroll = false
    /// Поменяли набор или раскладку — перерисовать острова на всех экранах.
    @ObservationIgnored var onWidgetsChanged: (() -> Void)?
    @ObservationIgnored var onNoteEditing: ((Bool) -> Void)?

    /// Агент ждёт ответа — в покое это важнее всего.
    var agentWaiting: Bool { geometry.hasNotch && !(agents?.waiting.isEmpty ?? true) }
    /// Агент работает или только что закончил (после таймера и загрузок, раньше музыки).
    var agentLive: Bool { geometry.hasNotch && (agentWaiting || (!timerLive && !downloadLive && agents?.headline != nil)) }

    /// Что-то качается — в покое показываем прогресс (после таймера, раньше музыки).
    var downloadLive: Bool { geometry.hasNotch && !timerLive && !(downloads?.active.isEmpty ?? true) }

    /// Таймер идёт (или время вышло) — в покое он важнее музыки и полки.
    var timerLive: Bool { geometry.hasNotch && (timer?.isActive ?? false) }
    /// Над островом тянут файл: полка показывает рамку и слот «ещё».
    var dropArmed = false
    /// Полку раскрыло перетаскивание файла — маскот сидит в ней и ловит файл.
    var shelfByDrag = false
    /// Последняя открытая вкладка — с неё открывается остров по клику.
    var lastTab: IslandContent = .player

    func switchTab(_ tab: IslandContent) {
        guard tab.isExpanded, content.isExpanded, content != tab else { return }
        setDevicesOpen(false)
        zoomAnchor = nil
        homeEditing = false
        noteEditing = false
        lastTab = tab
        content = tab
    }

    /// Ширина полоски у челки для процесса (как в покое).
    func stripWidth(_ a: IslandActivity) -> CGFloat {
        let w = notch.width
        switch a {
        case .agentWaiting, .agentLive: return w + 2 * Self.agentSide
        case .timer: return w + 2 * Self.timerSide
        case .download: return w + 2 * Self.downloadSide
        case .music: return w + 2 * Self.liveSide
        case .extra: return w + 2 * Self.liveSide + 8
        case .shelf: return w + 2 * (mascotOn ? Self.liveSide : Self.badgeSide)
        }
    }

    /// Значок другого модуля в покое («Не спать»): после музыки, раньше полки.
    var extraLive: IslandExtras.Live? { geometry.hasNotch ? IslandExtras.shared.currentLive : nil }

    /// Сколько файлов на полке — счётчик в покое.
    var shelfCount: Int { shelf?.items.count ?? 0 }

    /// Микрофон выключен — в покое у левого края маленький красный значок. Самый неважный, но виден всегда:
    /// процессы не вытесняет (остров чуть шире), а с маскотом не нужен — у того рот на молнии.
    var micMarker: Bool { MicState.shared.muted && geometry.hasNotch && !mascotOn }
    /// Вид крыльев «Микрофон выключен / включён»: повтор обновляет их на месте.
    static let micKind = "mic"
    /// Место под значок микрофона с каждой стороны, когда рядом процесс.
    static let micSide: CGFloat = 18
    /// Клик по острову.
    @ObservationIgnored var onTap: (() -> Void)?

    init(geometry: IslandGeometry) { self.geometry = geometry }

    /// Остров не на активном экране: анимации стоят (см. `IslandPrefs.activeOnly`).
    var quiet = false

    var notch: CGSize { geometry.notchSize }

    /// Трек, который показываем в покое: играет, и остров на экране с челкой.
    var live: NowPlayingInfo? {
        guard liveEnabled, geometry.hasNotch, let info = player?.info, info.playing else { return nil }
        return info
    }

    /// Размер тела острова (без «ушей» у верхнего края).
    var bodySize: CGSize {
        let base = baseSize
        guard content.isIdle, pull > 0 else { return base }
        // Резинка: остров тянется за пальцами вширь и вниз, пока не отпустили.
        return CGSize(width: base.width + 90 * pull, height: base.height + 34 * pull)
    }

    /// Насколько остров вытянут свайпом вниз (0 — покой, 1 — порог раскрытия, дальше тянется туже).
    var pull: CGFloat = 0
    /// Толчок обложки в сторону свайпа по трекам.
    var nudge: CGFloat = 0

    /// Отступ строки баннера сверху: на экране с челкой — под вырезом, без челки — сразу у края,
    /// иначе над текстом висит пустая чёрная полоса высотой с менюбар.
    var bannerTop: CGFloat { geometry.hasNotch && !geometry.detached ? notch.height : 0 }

    private var baseSize: CGSize {
        var s = baseSize(for: content)
        // Шапка раскрытого острова (вкладки, быстрые действия, заряд) не сжимается: если ей тесно, остров
        // всё равно раздвинется до её ширины. Учитываем это здесь, иначе наведение и «щелчок мимо»
        // считали бы края острова пустым местом.
        if content.isExpanded, !(content == .home && homeEditing) {
            s.width = max(s.width, headerWidth + 2 * Spacing.s)
        }
        return s
    }

    /// Наименьшая ширина шапки раскрытого острова — замеряется в виде (IslandRootView).
    var headerWidth: CGFloat = 0

    func baseSize(for content: IslandContent) -> CGSize {
        let w = notch.width, h = notch.height, top = bannerTop
        switch content {
        case .idle:
            if !geometry.hasNotch { return CGSize(width: w, height: 0) }
            // Размер — по главному процессу (порядок важности и режим — в настройках).
            if let p = primary {
                let strip = stripWidth(p) + (micMarker ? 2 * Self.micSide : 0)
                return CGSize(width: strip + (hovering ? 10 : 0), height: h + (hovering ? 3 : 0))
            }
            // Маскот живёт в крыле: остров в покое чуть шире выреза.
            if mascotOn { return CGSize(width: w + 2 * Self.mascotSide + (hovering ? 10 : 0), height: h + (hovering ? 3 : 0)) }
            if micMarker { return CGSize(width: w + 2 * Self.badgeSide + (hovering ? 10 : 0), height: h + (hovering ? 3 : 0)) }
            return hovering ? CGSize(width: w + 18, height: h + 4) : CGSize(width: w - 2, height: h - 1)
        case .wings(let wings):
            return CGSize(width: w + 2 * Self.side(for: wings), height: h + 4)
        case .banner(let b):
            let textW = Self.width(b.text, weight: .medium)
            // + «уши» по бокам: без челки нижняя граница ширины узкая, и текст обрезался.
            let body = textW + 18 + Spacing.s + 2 * Spacing.xxl + 2 * 7 + 4
            return CGSize(width: min(max(body, w + 120), Self.maxBannerWidth), height: top + Self.bannerBand)
        case .player, .shelf, .timer:
            return CGSize(width: max(Self.playerWidth, w + 120), height: h + Self.playerBand)
        case .calendar:
            // Две колонки: период слева, день справа. Выше только месяц;
            // период без единой встречи — остров ниже.
            let granted = calendar?.access == .granted
            let month = granted && calendar?.mode == .month
            let empty = granted && (calendar?.periodIsEmpty ?? false)
            let band = month ? Self.calendarMonthBand : (empty ? Self.calendarEmptyBand : Self.calendarBand)
            return CGSize(width: max(Self.calendarWidth, w + 200), height: h + band)
        case .chooser:
            let list = activeOrdered
            let cols = min(3, max(list.count, 1)), rows = (list.count + cols - 1) / cols
            let label = list.map { Self.width($0.title, weight: .medium) }.max() ?? 80
            let grid = CGFloat(cols) * (label + 48) + CGFloat(cols - 1) * 6 + 2 * 24
            let strip = primary.map(stripWidth) ?? w
            return CGSize(width: min(max(strip + 48, grid), Self.maxBannerWidth),
                          height: h + CGFloat(rows) * 32 + CGFloat(rows - 1) * 6 + 24)
        case .extra(let id):
            let band = IslandExtras.shared.tabs.first { $0.id == id }?.height ?? Self.calendarBand
            return CGSize(width: max(Self.playerWidth, w + 120), height: h + band)
        case .home:
            return homeSize
        case .widget:
            return CGSize(width: max(Self.homeWidth, w + 160), height: h + Self.widgetBand)
        case .agent(let n):
            let textW = max(Self.width(n.message ?? "", weight: .medium),
                            Self.width(String(localized: "\(n.session.name) ждёт ответа · \(n.session.project)"), weight: .semibold) * 0.92)
            return CGSize(width: min(max(textW + 190, w + 220), Self.maxBannerWidth), height: top + Self.downloadedBand)
        case .offer(let o):
            let textW = max(Self.width(o.subtitle, weight: .medium), Self.width(o.title, weight: .semibold) * 0.92)
            return CGSize(width: min(max(textW + 200, w + 220), Self.maxBannerWidth), height: top + Self.downloadedBand)
        case .notification(let n):
            let line = [n.subtitle, n.body].compactMap { $0 }.joined(separator: " — ")
            let textW = max(Self.width(n.title + " · " + n.appName, weight: .semibold), min(Self.width(line, weight: .regular), 380))
            return CGSize(width: min(max(textW + 90, w + 200), 500), height: top + Self.noteBand)
        case .event(let a):
            return MeetingAlertView.size(a, notch: notch, top: top)
        case .downloaded(let url):
            let textW = Self.width(url.lastPathComponent, weight: .medium)
            return CGSize(width: min(max(textW + 260, w + 220), Self.maxBannerWidth), height: top + Self.downloadedBand)
        }
    }

    /// Радиус нижних углов.
    var bottomRadius: CGFloat {
        switch content {
        case .idle: ((agentLive || timerLive || downloadLive || live != nil || shelfCount > 0 || mascotOn || micMarker) ? 12 : (hovering ? 14 : 10)) + 10 * min(pull, 1.2)
        case .wings, .banner, .downloaded, .event, .agent, .notification, .offer: Radius.islandWings
        case .player, .shelf, .timer, .calendar, .extra, .home, .widget: Radius.islandExpanded
        case .chooser: 22
        }
    }

    /// Радиус вогнутых «ушей», которыми остров переходит в верхний край экрана.
    var earRadius: CGFloat {
        if geometry.detached { return 0 }
        return switch content {
        case .idle: max((hovering || agentLive || timerLive || downloadLive || live != nil || shelfCount > 0 || mascotOn || micMarker) ? 6 : 0, 8 * min(pull, 1))
        case .wings, .banner, .downloaded, .event, .agent, .notification, .offer: 7
        case .player, .shelf, .timer, .calendar, .extra, .home, .widget: 14
        case .chooser: 10
        }
    }

    /// Видно ли остров. Всплывающий в покое спрятан (виден, пока курсор у верха);
    /// нарисованный вырез и парящий прячутся, когда приложение развёрнуто во весь экран.
    var visible: Bool {
        if !content.isIdle { return true }
        guard geometry.hasNotch else { return false }
        if geometry.style == .popup {
            // Мини-капля: пока что-то идёт (музыка, таймер, агент), под менюбаром висит маленькая капсула.
            // Без открытия наведением курсор у верха показывает её же — дальше щелчок или свайп вниз.
            return pull > 0 || (IslandPrefs.miniDrop && primary != nil) || (hovering && !IslandPrefs.hoverOpen)
        }
        if fullscreen && geometry.isVirtual { return hovering || pull > 0 }
        return true
    }

    /// Активное приложение во весь экран на этом экране.
    var fullscreen = false

    /// Радиус парящего острова: в покое — капсула, дальше — как у нижних углов выреза.
    var floatRadius: CGFloat { content.isIdle ? baseSize.height / 2 : bottomRadius }

    static let wingSide: CGFloat = 97
    static let liveSide: CGFloat = 40
    static let badgeSide: CGFloat = 28
    static let timerSide: CGFloat = 58
    static let calendarBand: CGFloat = 200
    /// Календарь на неделе без встреч: заголовок, дни недели и строка «встреч нет».
    static let calendarEmptyBand: CGFloat = 150
    /// Календарь в виде месяца: шесть недель сетки.
    static let calendarMonthBand: CGFloat = 240
    static let calendarWidth: CGFloat = 620
    static let agentSide: CGFloat = 64
    static let noteBand: CGFloat = 56
    static let downloadSide: CGFloat = 64
    static let downloadedBand: CGFloat = 44
    static let bannerBand: CGFloat = 34
    static let playerWidth: CGFloat = 420
    static let playerBand: CGFloat = 126
    static let maxBannerWidth: CGFloat = 620
    static let wingPadding: CGFloat = 14
    static let meterWidth: CGFloat = 84

    /// Ширина одного крыла: стандартные 97 pt или больше, если подпись длиннее. Крылья симметричны,
    /// чтобы остров оставался по центру выреза.
    static func side(for wings: Wings) -> CGFloat {
        // Значки батареи шире обычных: закладываем под значок 26 pt.
        let icon: CGFloat = wings.symbol.hasPrefix("battery") ? 26 : 18
        let badge: CGFloat = wings.battery == nil ? 0 : 50
        let leading = (wings.leading.map { icon + 6 + width($0, weight: .semibold) } ?? icon) + badge
        let trailing: CGFloat = switch wings.trailing {
        case .text(let t): width(t, weight: .semibold)
        case .meter: meterWidth
        case .symbol: icon
        case nil: 0
        }
        return max(wingSide, ceil(max(leading, trailing)) + wingPadding + 10)
    }

    static func width(_ text: String, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: weight)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
