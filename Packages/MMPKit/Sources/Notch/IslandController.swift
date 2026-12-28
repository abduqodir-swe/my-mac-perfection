import AppKit
import Core
import SwiftUI
import os

/// Панель острова: никогда не становится ключевой, чтобы не отнимать фокус.
final class IslandPanel: NSPanel {
    nonisolated deinit {}
    /// Ввод с клавиатуры нужен только заметке, пока её печатают.
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// Остров на одном экране: прозрачное окно фиксированного размера над вырезом.
final class IslandWindow {
    nonisolated deinit {}
    let id: CGDirectDisplayID
    let model: IslandModel
    let panel: IslandPanel
    private var hideWork: DispatchWorkItem?

    /// Окно с запасом под самое большое состояние и тень; анимируется только остров внутри.
    static let size = NSSize(width: 760, height: 360)
    /// Уровень над менюбаром (24), но ниже системных баннеров и Пункта управления (фаза 0).
    static let level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)

    init(id: CGDirectDisplayID, geometry: IslandGeometry) {
        self.id = id
        model = IslandModel(geometry: geometry)
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: IslandRootView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        place(geometry)
        model.onNoteEditing = { [weak self] on in self?.keyboard(on) }
    }

    /// Заметку печатают — окно острова принимает клавиатуру (приложение при этом не активируется);
    /// закончили — клавиатура возвращается туда, где была.
    private func keyboard(_ on: Bool) {
        panel.allowsKey = on
        if on {
            panel.makeKeyAndOrderFront(nil)
        } else if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    func place(_ g: IslandGeometry) {
        model.geometry = g
        let x = g.trailing ? g.screenFrame.maxX - Self.size.width : (g.notch.midX - Self.size.width / 2).rounded()
        let frame = NSRect(x: x, y: g.screenFrame.maxY - Self.size.height,
                           width: Self.size.width, height: Self.size.height)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func remove() {
        hideWork?.cancel()
        echoWork?.cancel()
        panel.orderOut(nil)
        panel.close()
    }

    /// Где встанут края острова с этим содержимым — туда стекается поток зарядки. Координаты экрана от верхнего левого угла.
    func landing(for content: IslandContent, on frame: NSRect) -> ChargeEffectView.Target {
        let g = model.geometry, size = model.baseSize(for: content)
        let right = g.trailing ? frame.width - IslandGeometry.sideMargin : g.notch.midX - frame.minX + size.width / 2
        return .init(left: right - size.width, right: right, y: g.topGap + size.height / 2)
    }

    private var echoWork: DispatchWorkItem?
    private var echoNumber = 0

    /// HUD показан тостом на этом экране: остров молчит, маскот реагирует, пока тост виден.
    func echo(_ e: HUDEvent, for seconds: TimeInterval) {
        echoWork?.cancel()
        if model.hudEcho?.event.kind != e.kind { echoNumber += 1 }
        model.hudEcho = HUDEcho(event: e, number: echoNumber)
        let work = DispatchWorkItem { [weak self] in self?.model.hudEcho = nil }
        echoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Показать содержимое; новое событие сразу заменяет предыдущее.
    func show(_ content: IslandContent, for seconds: TimeInterval) {
        let sameKind: Bool = switch (model.content, content) {
        case (.wings(let a), .wings(let b)):
            a.kind.isEmpty ? a.symbol == b.symbol && a.leading == b.leading : a.kind == b.kind
        default: false
        }
        // То же событие (громкость ещё раз) обновляет значение на месте, новое — проигрывает появление.
        if !sameKind { model.revision += 1 }
        // Событие поверх развёрнутого острова: после него вернуться к вкладке, если курсор ещё на острове.
        if model.content.isExpanded { returnToTab = model.content }
        model.content = content
        hideWork?.cancel()
        scheduleHide(after: seconds)
    }

    /// Убрать показанное через `seconds`. Строка «Скачано» не уходит, пока курсор над ней.
    private func scheduleHide(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let sticky: Bool = switch self.model.content {
            case .downloaded, .event, .agent, .notification, .offer, .chooser: true
            default: false
            }
            if sticky, self.model.hovering {
                self.scheduleHide(after: 1.5)
                return
            }
            self.endEvent()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Предупреждение о встрече: щелчок раскрывает карточку, кнопки откладывают или закрывают.
    func meeting(_ action: MeetingAction) {
        guard case .event(var alert) = model.content else { return }
        switch action {
        case .expand:
            guard !alert.expanded else { return }
            alert.expanded = true
            model.content = .event(alert)
            scheduleHide(after: 30)
            Haptics.tap()
        case .snooze:
            model.calendar?.snooze(alert.events)
            fallthrough
        case .dismiss:
            hideWork?.cancel()
            endEvent()
        }
    }

    /// Событие закончилось. Вернуться к вкладке, если курсор на острове или там правят виджеты / печатают
    /// заметку; иначе — в покой с той же уборкой, что и `closeExpanded()` (иначе панель остаётся key).
    private func endEvent() {
        let editing = model.homeEditing || model.noteEditing
        let overTab = returnToTab != nil
        let back = model.hovering || editing ? returnToTab : nil
        returnToTab = nil
        if let back {
            model.content = back
        } else {
            // Событие было поверх вкладки — вкладка закрывается вместе с ним.
            if overTab || editing { resetExpanded() }
            model.content = .idle
        }
    }

    private var returnToTab: IslandContent?
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    /// Полку раскрыл перетаскиваемый файл (а не клик): после броска или ухода — свернуть.
    private var openedByDrag = false

    /// Щелчок по острову.
    func tapped() {
        if model.geometry.detached { model.jelly &+= 1 }
        openOrChoose()
    }

    /// Открыть остров — щелчком или наведением (как выбрано в «Открывать при наведении»).
    /// В режиме «Нажать на остров и выбрать», когда активно несколько процессов, сначала выпадает выбор главного
    /// (держится, пока курсор на острове); щелчок по полоске сверху — сам остров.
    private func openOrChoose() {
        if model.content.isIdle, IslandPrefs.multi == .choose, model.activeOrdered.count > 1 {
            show(.chooser, for: 4)
            Haptics.tap()
        } else {
            openExpanded()
        }
    }

    /// Клик по острову: последняя вкладка. Если ничего не играет, а на полке есть файлы, — полка.
    func openExpanded() {
        guard model.geometry.hasNotch, !model.content.isExpanded else { return }
        var tab = model.lastTab
        if tab == .player, model.player?.info == nil, model.shelfCount > 0 { tab = .shelf }
        switch IslandPrefs.openTarget {
        case .home: tab = .home
        case .homeOrPlayer: tab = model.live != nil ? .player : .home
        case .lastTab: break
        }
        if model.timer?.state == .finished { tab = .timer }
        model.zoomAnchor = nil
        model.homePage = 0
        open(tab)
        Haptics.tap()
    }

    func openPlayer() { open(.player) }

    /// Раскрыт сам (время таймера вышло), а не щелчком: движение мыши его не сворачивает,
    /// пока курсор не побывал на острове; щелчок мимо закрывает как обычно.
    private var heldOpen = false

    /// Раскрыть вкладку без участия пользователя и держать, пока он не взаимодействует.
    func openHeld(_ tab: IslandContent) {
        open(tab)
        // Курсор уже на острове — пользователь здесь, держать нечего.
        heldOpen = model.content == tab && model.content.isExpanded && !model.hovering
        // Человека нет рядом — через минуту отпускаем: обычное закрытие по уходу курсора снова работает.
        if heldOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                guard let self, self.heldOpen, self.model.content == tab else { return }
                self.heldOpen = false
                if !self.model.hovering { self.closeExpanded() }
            }
        }
    }

    func open(_ tab: IslandContent) {
        guard model.geometry.hasNotch else { return }
        heldOpen = false
        hideWork?.cancel()
        returnToTab = nil
        if model.content != tab {
            model.revision += 1
            model.content = tab
        }
        model.lastTab = tab
    }

    func closeExpanded() {
        resetExpanded()
        guard model.content.isExpanded else { return }
        model.content = .idle
    }

    /// Сбросить всё, что живёт только в раскрытом острове: правку, заметку (и клавиатуру), отложенное закрытие.
    private func resetExpanded() {
        closeWork?.cancel()
        closeWork = nil
        openedByDrag = false
        heldOpen = false
        model.dropArmed = false
        model.homeEditing = false
        model.noteEditing = false
        model.pointer = nil
    }

    func closePlayer() { closeExpanded() }

    /// Клик вне острова сворачивает его.
    func clicked(at p: NSPoint) {
        if model.content.isExpanded, !bodyRect.insetBy(dx: -8, dy: -8).contains(p) { closeExpanded() }
    }

    // MARK: Свайпы двумя пальцами

    /// Свайп в процессе: накопленный путь пальцев (вниз и вправо — плюс) и что уже решили.
    private var swipeY: CGFloat = 0
    private var swipeX: CGFloat = 0
    private var swipeAxis: Character = "?"   // "y", "x" или "?" — ось ещё не выбрана
    private var swipeFired = false
    private var crossed = false
    /// Сколько пройти пальцами вниз до порога раскрытия.
    static let pullDistance: CGFloat = 70
    static let trackDistance: CGFloat = 60

    /// Прокрутка трекпада над островом. Вниз в покое — остров тянется резинкой и раскрывается
    /// за порогом; вверх по раскрытому — сворачивается; влево/вправо при музыке — трек вперёд/назад.
    /// Возвращает true, если событие наше (его не надо отдавать дальше).
    func scroll(_ e: NSEvent) -> Bool {
        guard model.geometry.hasNotch, e.hasPreciseScrollingDeltas else { return false }
        // На полке горизонтальная прокрутка листает плитки — её не трогаем.
        if model.content == .shelf, abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) { return false }
        // В календаре: вертикально листается список встреч, горизонтально — недели.
        if model.content == .calendar { return calendarSwipe(e) }
        // На «Главной» вбок листаются страницы виджетов.
        if model.content == .home, homeSwipe(e) { return true }
        if model.content == .home, model.homeVerticalScroll, abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX) { return false }
        // Инерция после отрыва пальцев — не жест.
        if !e.momentumPhase.isEmpty { return true }
        // Направление пальцев, независимо от «естественной» прокрутки.
        let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        let dy = e.scrollingDeltaY * sign
        let dx = e.scrollingDeltaX * sign

        if e.phase.contains(.began) || e.phase.contains(.mayBegin) {
            swipeY = 0; swipeX = 0; swipeAxis = "?"; swipeFired = false; crossed = false
        }
        if e.phase.contains(.changed) || e.phase.contains(.began) {
            swipeY += dy
            swipeX += dx
            if swipeAxis == "?", max(abs(swipeX), abs(swipeY)) > 6 {
                swipeAxis = abs(swipeX) > abs(swipeY) ? "x" : "y"
            }
            if swipeAxis == "y" { pullChanged() }
            if swipeAxis == "x" { trackSwipe() }
        }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
            if swipeAxis == "y" { pullEnded(cancelled: e.phase.contains(.cancelled)) }
            swipeAxis = "?"
        }
        return true
    }

    private var weekSwipe: CGFloat = 0
    private var weekFired = false

    private func calendarSwipe(_ e: NSEvent) -> Bool {
        guard abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) || weekSwipe != 0 else { return false }
        // Над полоской «весь день» листается она сама.
        if model.calendarSideScroll, weekSwipe == 0 { return false }
        if !e.momentumPhase.isEmpty { return true }
        let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        if e.phase.contains(.began) { weekSwipe = 0; weekFired = false }
        weekSwipe += e.scrollingDeltaX * sign
        if !weekFired, abs(weekSwipe) > 50, let cal = model.calendar {
            weekFired = true
            // Пальцы влево — следующий период (3 дня, неделя, месяц), вправо — предыдущий.
            cal.page(weekSwipe < 0 ? 1 : -1)
            Haptics.tap()
        }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) { weekSwipe = 0; weekFired = false }
        return true
    }

    private var pageSwipe: CGFloat = 0
    private var pageFired = false

    private func homeSwipe(_ e: NSEvent) -> Bool {
        guard abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) || pageSwipe != 0 else { return false }
        if !e.momentumPhase.isEmpty { return true }
        let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        if e.phase.contains(.began) { pageSwipe = 0; pageFired = false }
        pageSwipe += e.scrollingDeltaX * sign
        if !pageFired, abs(pageSwipe) > 50, let pager = model.homePager {
            pageFired = true
            // Пальцы влево — следующая страница.
            if pager(pageSwipe < 0 ? 1 : -1) { Haptics.tap() }
        }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) { pageSwipe = 0; pageFired = false }
        return true
    }

    private func pullChanged() {
        if model.content.isIdle {
            // Тянут вниз — открытие наведением не мешает.
            if swipeY > 0 { openWork?.cancel(); openWork = nil }
            let raw = max(swipeY, 0) / Self.pullDistance
            // До порога — один к одному, дальше всё туже.
            let p = raw <= 1 ? raw : 1 + log(raw) * 0.35
            model.pull = p
            if raw >= 1, !crossed { crossed = true; Haptics.tap() }
            if raw < 1, crossed { crossed = false }
        } else if model.content.isExpanded, swipeY < -Self.pullDistance * 0.6, !swipeFired {
            swipeFired = true
            closeExpanded()
        }
    }

    private func pullEnded(cancelled: Bool) {
        guard model.content.isIdle else {
            // Во время свайпа пришёл тост или событие: растянутый остров возвращаем в покой.
            crossed = false
            if model.pull != 0 { withAnimation(Springs.gesture) { model.pull = 0 } }
            return
        }
        if crossed, !cancelled {
            model.pull = 0
            openExpanded()
        } else {
            withAnimation(Springs.gesture) { model.pull = 0 }
        }
        crossed = false
    }

    private func trackSwipe() {
        guard !swipeFired, abs(swipeX) > Self.trackDistance,
              model.content.isIdle || model.content == .player,
              let player = model.player, player.info != nil else { return }
        swipeFired = true
        let next = swipeX < 0
        player.send(next ? .next : .previous)
        Haptics.tap()
        // Обложка коротко толкается в сторону свайпа и пружиной возвращается.
        withAnimation(.spring(response: 0.18, dampingFraction: 0.9)) { model.nudge = next ? -10 : 10 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.55)) { self?.model.nudge = 0 }
        }
    }

    // MARK: Перетаскивание файла к острову

    /// Файл тянут, курсор в зоне у верхнего края — раскрыть полку навстречу.
    func dragMoved(_ p: NSPoint) {
        guard model.geometry.hasNotch else { return }
        let g = model.geometry
        let approach = NSRect(x: g.notch.midX - 340, y: g.screenFrame.maxY - 150, width: 680, height: 151)
        guard approach.contains(p) else { return }
        if model.content != .shelf {
            ShelfDrop.log.info("Файл тянут к острову: открываю полку")
            open(.shelf)
            openedByDrag = true
            model.shelfByDrag = true
            Haptics.tap()
        }
        if !model.dropArmed { model.dropArmed = true }
    }

    /// Кнопку отпустили: бросок принят или нет — рамка гаснет; раскрытая перетаскиванием полка
    /// сворачивается, если курсор ушёл.
    func dragEnded() {
        model.dropArmed = false
        guard openedByDrag else { return }
        openedByDrag = false
        // С маскотом полка держится дольше — он успевает поймать файл.
        DispatchQueue.main.asyncAfter(deadline: .now() + (model.mascotOn ? 2.8 : 0.9)) { [weak self] in
            guard let self else { return }
            self.model.shelfByDrag = false
            guard self.model.content == .shelf, !self.model.hovering else { return }
            self.closeExpanded()
        }
    }

    /// Рамка тела острова в глобальных координатах — для наведения.
    var bodyRect: NSRect {
        let g = model.geometry
        let s = model.bodySize
        let x = g.trailing ? g.screenFrame.maxX - IslandGeometry.sideMargin - s.width : g.notch.midX - s.width / 2
        return NSRect(x: x, y: g.screenFrame.maxY - g.topGap - s.height, width: s.width, height: s.height)
    }

    /// Поставить «пропускать мышь», только если значение другое: каждая запись — запрос к оконному серверу.
    private func passMouse(_ pass: Bool) {
        if panel.ignoresMouseEvents != pass { panel.ignoresMouseEvents = pass }
    }

    /// Курсор над островом: окно ловит мышь только там, в остальном клики проходят насквозь.
    func track(_ p: NSPoint) {
        guard model.geometry.hasNotch else {
            passMouse(true)
            return
        }
        // Курсор далеко от окна, остров закрыт и ни на что не наведён — считать нечего (движений мыши — до 120 в секунду).
        // Раскрытый остров считаем всегда: ему нужно закрытие по уходу курсора.
        if !model.content.isExpanded, !model.hovering, !model.dodge, model.pointer == nil,
           !panel.frame.insetBy(dx: -30, dy: -30).contains(p) {
            passMouse(true)
            return
        }
        // Гистерезис: войти — в вырез с запасом 10 pt (или в тело острова), остаться — с запасом 8 pt,
        // у открытого плеера — 24 pt. Узкая зона наведения в покое мешает попасть в остров.
        let top = model.geometry.screenFrame.maxY
        // Рамку тела считаем один раз: за ней стоят главный процесс, размеры и замеры текста.
        let body = bodyRect
        // У парящего и всплывающего зона входа тянется от пилюли до самого верхнего края.
        let n = model.geometry.notch
        let zone = model.geometry.detached ? NSRect(x: n.minX, y: n.minY, width: n.width, height: top - n.minY) : n
        let enter = zone.insetBy(dx: -10, dy: 0).union(body)
        let margin: CGFloat = model.content.isExpanded ? 24 : 8
        let stay = body.insetBy(dx: -margin, dy: -margin)
        // Тост парящего или всплывающего острова уступает курсору: прозрачный, щелчки проходят насквозь.
        let toast: Bool = { switch model.content { case .wings, .banner: return true; default: return false } }()
        let dodge = model.geometry.detached && toast && body.insetBy(dx: -14, dy: -14).contains(p)
        if model.dodge != dodge { model.dodge = dodge }
        let inside = !dodge && (model.hovering ? stay.contains(p) : enter.contains(p)) && p.y <= top + 1
        // Мышь ловим только над самим островом, а не над запасом вокруг. Пузыри справа тоже ловят щелчки
        // (их рамку считаем, только когда курсор не над телом).
        let catches: Bool = {
            guard !dodge, p.y <= top + 1, model.visible else { return false }
            if body.insetBy(dx: -2, dy: -2).contains(p) { return true }
            let d = model.bubbleSize
            let bubbles = NSRect(x: body.maxX + model.earRadius + 4, y: top - d - 1, width: model.bubblesWidth, height: d + 2)
            return bubbles.contains(p)
        }()
        passMouse(!catches)
        // Курсор над «Главной» — карточки наклоняются за ним. Сдвиг меньше 4 pt не публикуем:
        // наклон всё равно догоняет курсор пружиной, а каждая запись перерисовывает все карточки.
        if model.content == .home, inside {
            let local = CGPoint(x: p.x - body.minX, y: top - p.y)
            if model.pointer.map({ abs($0.x - local.x) + abs($0.y - local.y) >= 4 }) ?? true { model.pointer = local }
        } else if model.pointer != nil {
            model.pointer = nil
        }
        if inside != model.hovering {
            model.hovering = inside
            if inside { heldOpen = false }
            if inside, model.content.isIdle { Haptics.tap() }
            if inside, model.geometry.detached, model.visible { model.jelly &+= 1 }
            // Открытие наведением (если включено): курсор надо подержать на челке.
            openWork?.cancel()
            openWork = nil
            // Всплывающий остров открывается наведением всегда: в покое его не видно, щёлкнуть не по чему.
            let popup = model.geometry.style == .popup
            if inside, model.content.isIdle, IslandPrefs.hoverOpen || popup {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.model.hovering, self.model.content.isIdle else { return }
                    self.openOrChoose()
                }
                openWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + (popup ? min(IslandPrefs.openDelay, 0.25) : IslandPrefs.openDelay), execute: work)
            }
        }
        // Развёрнутый остров закрывается не сразу: короткая пауза прощает случайный выход курсора.
        // Пока тянут файл, полку не сворачиваем.
        // Пока правят виджеты или печатают заметку — не сворачиваем (меню «Добавить» уводит курсор за остров).
        if model.content.isExpanded, !model.dropArmed, !model.homeEditing, !model.noteEditing {
            if inside {
                closeWork?.cancel()
                closeWork = nil
            } else if closeWork == nil, !heldOpen {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.closeWork = nil
                    if !self.model.hovering, !self.model.dropArmed, !self.heldOpen { self.closeExpanded() }
                }
                closeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + IslandPrefs.closeDelay, execute: work)
            }
        }
    }
}

/// Острова на всех экранах: заводятся и снимаются по набору экранов.
final class IslandController: ToastPresenter, OfferPresenter {
    nonisolated deinit {}
    /// Работающий остров — для соседнего модуля HUD. nil, пока остров выключен.
    static weak var current: IslandController?

    private(set) var windows: [CGDirectDisplayID: IslandWindow] = [:]
    private var observers: [NSObjectProtocol] = []
    private var monitors: [Any] = []
    private let log: Logger
    /// Показывать подтверждения других модулей в острове.
    var routesToasts = true
    /// Музыка в покое.
    var liveEnabled = true {
        didSet { windows.values.forEach { $0.model.liveEnabled = liveEnabled } }
    }
    weak var nowPlaying: NowPlaying?
    weak var shelf: ShelfStore?
    weak var timer: IslandTimer?
    weak var downloads: DownloadWatcher?
    weak var calendar: IslandCalendar?
    weak var agents: AgentTracker?
    weak var hub: WidgetHub?
    /// changeCount буфера перетаскивания на момент нажатия кнопки мыши:
    /// изменился — значит, тянут не окно, а содержимое (файл, картинку, текст).
    private var dragBase = NSPasteboard(name: .drag).changeCount
    private var dragging = false
    private var rotateTimer: Timer?
    /// Поколение слежения за микрофоном: `stop()` и новый `start()` обрывают старую цепочку.
    private var micGeneration = 0
    /// Последнее переключение микрофона, которое уже показали крыльями.
    private var micShownAt: Date?
    /// Экран, где пользователь сейчас работает: туда последним пришёл курсор или там окно активного приложения.
    private var activeID: CGDirectDisplayID?
    /// Рамки экранов с островами — курсор на каждом движении сверяем с ними, без `NSScreen.screens`.
    private var screenFrames: [(id: CGDirectDisplayID, frame: NSRect)] = []

    init(log: Logger) { self.log = log }

    /// Сдвинуть счётчик обновлений у всех островов (см. `IslandModel.tick`).
    /// Зовут настройки (порядок, режим, вид) и редкие события — перечитываем всё.
    func refresh() {
        IslandPrefs.reloadActivityPrefs()
        for w in windows.values {
            w.model.tick &+= 1
            housekeep(w)
        }
    }

    /// Источник частых изменений данных.
    private enum DataSource { case downloads, player, agents, calendar }

    /// Частые изменения данных (загрузки, плеер, агенты, календарь). Закрытый остров сам следит за этими объектами
    /// (они @Observable) — счётчик сдвигаем только островам, чьё содержимое зависит от этого источника.
    private func dataChanged(_ source: DataSource) {
        for w in windows.values {
            if Self.depends(w.model.content, on: source) { w.model.tick &+= 1 }
            housekeep(w)
        }
    }

    /// Читает ли показанное содержимое этот источник через счётчик (сводки «Главной» считаются от «сейчас»).
    private static func depends(_ content: IslandContent, on source: DataSource) -> Bool {
        switch source {
        case .downloads: return !content.isIdle
        case .player: return content == .player || content == .home
        case .agents: return content == .home || content == .chooser
        case .calendar:
            if case .event = content { return true }
            return content == .calendar || content == .home
        }
    }

    private func housekeep(_ w: IslandWindow) {
        // Мини-капля появилась или ушла — капля падает или поднимается.
        w.model.syncDrop()
        // Герой нужен только открытой «Главной»; при открытии она пересчитывает его сама.
        if w.model.content == .home { w.model.updateHero() }
        // Выбранный щелчком процесс закончился — снова решает порядок важности.
        if let p = w.model.pinned, !w.model.isActive(p) { w.model.pinned = nil }
    }

    func start() {
        sync("старт")
        downloads?.onChange = { [weak self] in self?.dataChanged(.downloads) }
        timer?.onStateChange = { [weak self] in self?.refresh() }
        nowPlaying?.onUpdate = { [weak self] in self?.dataChanged(.player) }
        shelf?.onChange = { [weak self] in self?.refresh() }
        calendar?.onChange = { [weak self] in self?.dataChanged(.calendar) }
        agents?.onChange = { [weak self] in self?.dataChanged(.agents) }
        // Микрофон: на запуске подтверждение не показываем, дальше — на каждое переключение.
        micShownAt = MicState.shared.changedAt
        micGeneration &+= 1
        watchMic(micGeneration)
        // «По очереди»: каждые 4 с — следующий процесс (только в покое и если их несколько).
        rotateTimer?.invalidate()
        let rt = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Автогерой «Главной»: время идёт — встреча приближается, таймер кончается (только открытой).
                for w in self.windows.values where w.model.content == .home { w.model.updateHero() }
                guard IslandPrefs.multi == .rotate else { return }
                for w in self.windows.values where w.model.content.isIdle && w.model.activeOrdered.count > 1 && !w.model.hovering {
                    w.model.rotation &+= 1
                }
            }
        }
        RunLoop.main.add(rt, forMode: .common)
        rotateTimer = rt
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync("экраны изменились") }
        })
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync("пробуждение") }
            })
        }
        // Приложение во весь экран: нарисованный вырез и парящий остров в покое прячутся.
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Активное приложение может быть на другом экране — живые анимации переезжают туда.
                    if let id = NSScreen.main?.displayID { self?.setActive(id) }
                    // Переход в полный экран анимируется — смотрим, когда он закончится.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.checkFullScreen() }
                }
            })
        }
        // Слежение за мышью без опроса: глобальный монитор (курсор над чужими окнами)
        // и локальный (над нашим островом). Для событий мыши разрешения не нужны.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated {
                if e.type == .leftMouseDragged { self?.dragMoved() }
                self?.trackMouse()
            }
        }) { monitors.append(g) }
        if let c = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in
            MainActor.assumeIsolated {
                let p = NSEvent.mouseLocation
                if e.type == .leftMouseDown { self?.dragBase = NSPasteboard(name: .drag).changeCount }
                self?.windows.values.forEach { $0.clicked(at: p) }
            }
        }) { monitors.append(c) }
        if let u = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dragFinished() }
        }) { monitors.append(u) }
        // Свайпы: прокрутка трекпада приходит в окно острова, когда курсор над ним.
        if let s = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in
            let box = UncheckedEvent(e)
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let w = self.windows.values.first(where: { $0.panel === box.event.window }) else { return false }
                return w.scroll(box.event)
            }
            return handled ? nil : e
        }) { monitors.append(s) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.trackMouse() }
            return e
        }) { monitors.append(l) }
        Toasts.shared.presenter = self
        Offers.shared.presenter = self
    }

    /// Тумблер «Система → Микрофон»: значок в покое, маскот с молнией и крылья-подтверждение.
    private func watchMic(_ generation: Int) {
        withObservationTracking {
            _ = MicState.shared.muted
            _ = MicState.shared.changedAt
        } onChange: { [weak self] in
            Task { @MainActor in
                // Остров остановили (или перезапустили) — старая цепочка слежения кончается.
                guard let self, self.micGeneration == generation else { return }
                self.micChanged()
                self.watchMic(generation)
            }
        }
    }

    private func micChanged() {
        refresh()
        let m = MicState.shared
        guard let at = m.changedAt, at != micShownAt else { return }
        micShownAt = at
        let wings = m.muted
            ? Wings(symbol: "mic.slash.fill", tint: Palette.danger, leading: String(localized: "Микрофон выключен"), trailing: nil, kind: IslandModel.micKind)
            : Wings(symbol: "mic.fill", tint: Palette.textPrimary, leading: String(localized: "Микрофон включён"), trailing: nil, kind: IslandModel.micKind)
        show(.wings(wings), for: 1.5)
    }

    func stop() {
        rotateTimer?.invalidate()
        rotateTimer = nil
        micGeneration &+= 1
        if Toasts.shared.presenter === self { Toasts.shared.presenter = nil }
        if Offers.shared.presenter === self { Offers.shared.presenter = nil }
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        windows.values.forEach { $0.remove() }
        windows = [:]
    }

    func checkFullScreen() {
        for s in NSScreen.screens {
            guard let w = windows[s.displayID], w.model.geometry.isVirtual else { continue }
            let full = FullScreenProbe.isFullScreen(s)
            if w.model.fullscreen != full { w.model.fullscreen = full }
        }
    }

    /// Привести набор окон к текущему набору экранов.
    func sync(_ reason: String) {
        let screens = Dictionary(NSScreen.screens.map { ($0.displayID, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, w) in windows where screens[id] == nil {
            w.remove()
            windows[id] = nil
        }
        for (id, s) in screens {
            let g = IslandGeometry(screen: s)
            if let w = windows[id] {
                if w.model.geometry != g { w.place(g) }
            } else {
                let w = IslandWindow(id: id, geometry: g)
                w.model.player = nowPlaying
                w.model.shelf = shelf
                w.model.timer = timer
                w.model.downloads = downloads
                w.model.calendar = calendar
                w.model.agents = agents
                w.model.hub = hub
                w.model.onWidgetsChanged = { [weak self] in self?.refresh(); self?.hub?.refresh() }
                w.model.liveEnabled = liveEnabled
                w.model.onTap = { [weak w] in w?.tapped() }
                w.model.onMeeting = { [weak w] a in w?.meeting(a) }
                // Источники подключили после создания вида — перечитать, чтобы вид подписался на них.
                w.model.tick &+= 1
                windows[id] = w
            }
        }
        screenFrames = windows.map { ($0.key, $0.value.model.geometry.screenFrame) }
        if activeID.map({ windows[$0] == nil }) ?? true { activeID = NSScreen.underMouse?.displayID ?? NSScreen.main?.displayID }
        applyQuiet()
        // Экраны сменились или Mac проснулся — заново проверить полноэкранные приложения.
        checkFullScreen()
        let summary = windows.values.map { "\($0.model.geometry.hasNotch ? "челка" : "без челки") \(Int($0.model.notch.width))×\(Int($0.model.notch.height))" }
        log.info("Острова (\(reason, privacy: .public)): \(summary.joined(separator: ", "), privacy: .public)")
    }

    /// Тянут содержимое (буфер перетаскивания сменился после нажатия) — показать полку у верхнего края.
    private func dragMoved() {
        if !dragging {
            guard NSPasteboard(name: .drag).changeCount != dragBase, Self.dragCarriesFiles() else { return }
            dragging = true
            ShelfDrop.log.info("Началось перетаскивание")
        }
        let p = NSEvent.mouseLocation
        windows.values.forEach { $0.dragMoved(p) }
    }

    /// Полка нужна для файлов, обещанных файлов, картинок и ссылок; чужой текст или разметка — не повод её раскрывать.
    private static func dragCarriesFiles() -> Bool {
        let types = NSPasteboard(name: .drag).types ?? []
        let wanted: Set<NSPasteboard.PasteboardType> = Set(
            [.fileURL, .URL, .png, .tiff, NSPasteboard.PasteboardType("NSFilenamesPboardType"),
             NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        return types.contains { wanted.contains($0) }
    }

    private func dragFinished() {
        guard dragging else { return }
        dragging = false
        ShelfDrop.log.info("Перетаскивание закончилось")
        dragBase = NSPasteboard(name: .drag).changeCount
        windows.values.forEach { $0.dragEnded() }
    }

    private func trackMouse() {
        let p = NSEvent.mouseLocation
        if screenFrames.count > 1, let cur = screenFrames.first(where: { $0.id == activeID }), !NSMouseInRect(p, cur.frame, false),
           let hit = screenFrames.first(where: { NSMouseInRect(p, $0.frame, false) }) {
            setActive(hit.id)
        }
        for w in windows.values { w.track(p) }
    }

    private func setActive(_ id: CGDirectDisplayID) {
        guard id != activeID else { return }
        activeID = id
        applyQuiet()
    }

    /// Острова не на активном экране замирают (если так выбрано в настройках): маскот, эквалайзер и крутилки
    /// стоят, данные обновляются. Один экран — всегда живой.
    func applyQuiet() {
        let on = IslandPrefs.activeOnly && windows.count > 1
        for (id, w) in windows {
            let q = on && id != activeID
            if w.model.quiet != q { w.model.quiet = q }
        }
        let quiet = windows.filter { $0.value.model.quiet }.count
        log.info("Живые анимации: экран \(self.activeID ?? 0, privacy: .public), замерли \(quiet, privacy: .public) из \(self.windows.count, privacy: .public)")
    }

    /// Остров на экране под курсором (или на главном).
    func window(for screen: NSScreen? = nil) -> IslandWindow? {
        let s = screen ?? NSScreen.underMouse
        return s.flatMap { windows[$0.displayID] }
    }

    func show(_ content: IslandContent, on screen: NSScreen? = nil, for seconds: TimeInterval = 1.8) {
        window(for: screen)?.show(content, for: seconds)
    }

    // MARK: OfferPresenter

    /// Предложение с кнопкой — строкой из-под выреза; держится, пока курсор на острове.
    func present(_ offer: OfferMessage, on screen: NSScreen) -> Bool {
        guard let w = windows[screen.displayID], w.model.geometry.hasNotch else { return false }
        w.model.dismissOffer = { [weak w] in w?.show(.idle, for: 0.01) }
        w.show(.offer(offer), for: offer.seconds)
        Haptics.tap()
        return true
    }

    // MARK: ToastPresenter

    /// Подтверждения на экране с челкой: короткие — в крылья, длинные — строкой под вырезом.
    /// На экране без челки остаётся обычный тост.
    func present(_ m: ToastMessage, on screen: NSScreen) -> Bool {
        guard routesToasts, let w = windows[screen.displayID], w.model.geometry.hasNotch else { return false }
        if let wings = m.wings {
            w.show(.wings(Wings(symbol: m.symbol, tint: m.tint, leading: wings.leading,
                                trailing: wings.trailing.map(WingValue.text))), for: 1.8)
            return true
        }
        let banner = Banner(symbol: m.symbol, tint: m.tint, text: m.text)
        guard IslandModel.width(m.text, weight: .medium) + 80 <= IslandModel.maxBannerWidth else { return false }
        w.show(.banner(banner), for: 2.2)
        return true
    }
}

/// Событие из обработчика монитора на главном потоке — передаём внутрь `assumeIsolated`.
private struct UncheckedEvent: @unchecked Sendable {
    let event: NSEvent
    init(_ e: NSEvent) { event = e }
}

/// Настройки открытия и закрытия острова.
enum IslandPrefs {
    static let hoverOpenKey = "module.notch.hoverOpen"
    static let openDelayKey = "module.notch.openDelay"
    static let closeDelayKey = "module.notch.closeDelay"
    /// Анимации острова (маскот, эквалайзер, крутилки) — только на экране, где пользователь сейчас работает.
    static let activeOnlyKey = "module.notch.activeOnly"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [hoverOpenKey: false, openDelayKey: 1.0, closeDelayKey: 1.0, activeOnlyKey: true])
    }

    static var activeOnly: Bool { UserDefaults.standard.bool(forKey: activeOnlyKey) }

    static var hoverOpen: Bool { UserDefaults.standard.bool(forKey: hoverOpenKey) }
    static var openDelay: Double { UserDefaults.standard.double(forKey: openDelayKey) }
    static var closeDelay: Double { max(UserDefaults.standard.double(forKey: closeDelayKey), 0.1) }
}
