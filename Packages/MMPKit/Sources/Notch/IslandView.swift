import Core
import SwiftUI

/// Корневой вид окна острова: окно фиксированного размера, анимируется только остров внутри.
struct IslandRootView: View {
    let model: IslandModel

    /// Полоска по кромке острова: заряд (`Wings.rim`) или шкала HUD, если выбран такой вид.
    private var rimInk: HUDInk? {
        guard case .wings(let w) = model.content else { return nil }
        let look = HUDLook.current
        if let v = w.rim { return HUDInk(.plain(glow: look.glow), value: v, tint: w.tint) }
        guard case .meter(let v)? = w.trailing, !model.mascotOwnsWings, look.form == .rim else { return nil }
        return HUDInk(look, value: v, tint: w.tint)
    }

    var body: some View {
        let _ = model.tick
        let size = model.bodySize
        let ear = model.earRadius
        let expanded = model.content.isExpanded
        let detached = model.geometry.detached
        let shape = detached ? AnyShape(FloatShape(radius: model.floatRadius)) : AnyShape(IslandShape(ear: ear, bottom: model.bottomRadius))
        // Всплывающий: как появляется (капля рисуется отдельно, остров ждёт, пока она растечётся).
        let popup = model.geometry.style == .popup
        let arrival = IslandPrefs.arrival
        let falling: Bool = { if case .falling = model.drop { return true } else { return false } }()
        let shown = model.visible && !falling
        let gap = model.geometry.topGap
        let migRim = model.mascotOn && MascotPrefs.kind == .mig
        let rimSize = CGSize(width: size.width + 2 * ear, height: size.height)
        // Край, который стоит на месте, пока остров меняет ширину.
        let rimSide: Alignment = model.geometry.trailing ? .topTrailing : .top
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Group {
                    // Заливка — по выбору; у настоящего выреза по умолчанию чёрная, чтобы сливаться с ним.
                    let surface = (detached || model.geometry.isVirtual || IslandSurface.onRealNotch) ? IslandSurface.current : .black
                    if detached {
                        IslandFill(shape: FloatShape(radius: model.floatRadius), surface: surface)
                    } else {
                        IslandFill(shape: IslandShape(ear: ear, bottom: model.bottomRadius), surface: surface)
                    }
                }
                // Парящий остров отбрасывает тень и в покое — он висит над рабочим столом.
                .shadow(color: .black.opacity(expanded ? 0.55 : (model.content.isIdle ? (detached ? 0.3 : 0) : 0.35)),
                        radius: expanded ? 24 : 10, y: expanded ? 12 : 4)
                IslandContentView(model: model)
                    .padding(.horizontal, ear)
                // В правке «Главной» полоса у выреза отдаётся под её панель.
                if expanded, !(model.content == .home && model.homeEditing) {
                    Group {
                        if IslandHeaderStyle.current == .icons { IslandIconHeader(model: model) } else { IslandTabs(model: model) }
                    }
                        .padding(.horizontal, ear + Spacing.s)
                        .transition(.reveal)
                }
            }
            .frame(width: size.width + 2 * ear, height: size.height, alignment: .top)
            .overlay(alignment: rimSide) {
                if !migRim { IslandRimLayer(ink: rimInk, size: rimSize, ear: ear, bottom: detached ? model.floatRadius : model.bottomRadius, trailing: model.geometry.trailing) }
            }
            // Невидимая копия шапки в естественную ширину: модель узнаёт, сколько ей нужно места.
            // Ширина нужна только раскрытому острову (и один раз на старте) — в покое копию не держим,
            // иначе её часы тикают на каждом экране без конца.
            .background(alignment: .top) {
                if expanded || model.headerWidth == 0 {
                    Group {
                        if IslandHeaderStyle.current == .icons { IslandIconHeader(model: model, measuring: true) } else { IslandTabs(model: model, measuring: true) }
                    }
                    .fixedSize()
                    .hidden()
                    .allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                        // Замер приходит сразу после раскрытия — подхватываем его той же пружиной, без рывка.
                        if abs(model.headerWidth - w) > 0.5 { withAnimation(Springs.island) { model.headerWidth = w } }
                    }
                }
            }
            .coordinateSpace(.named("island"))
            // Маскот: в крыле или каплей под островом; щелчки проходят насквозь.
            .overlay(alignment: .topTrailing) {
                if model.mascotOn { BulkLayer(model: model, ear: ear, size: size) }
            }
            // Подбородок Мига — часть острова: полоска идёт поверх него и огибает его.
            .overlay(alignment: rimSide) {
                if migRim { IslandRimLayer(ink: rimInk, size: rimSize, ear: ear, bottom: model.bottomRadius, mig: model.mig, frozen: model.quiet) }
            }
            .contentShape(shape)
            .onTapGesture { model.onTap?() }
            .keyframeAnimator(initialValue: Jelly(), trigger: model.jelly) { view, v in
                view.scaleEffect(x: v.x, y: v.y, anchor: .top)
            } keyframes: { _ in
                KeyframeTrack(\.x) {
                    SpringKeyframe(1.06, duration: 0.11)
                    SpringKeyframe(0.97, duration: 0.14)
                    SpringKeyframe(1, duration: 0.3)
                }
                KeyframeTrack(\.y) {
                    SpringKeyframe(0.9, duration: 0.11)
                    SpringKeyframe(1.05, duration: 0.14)
                    SpringKeyframe(1, duration: 0.3)
                }
            }
            .opacity(shown ? (model.dodge ? 0.12 : 1) : 0)
            .animation(.easeOut(duration: 0.18), value: model.dodge)
            .scaleEffect(popup && arrival == .toast && !shown ? 0.9 : 1, anchor: .top)
            .offset(y: popup && arrival == .slide && !shown ? -(size.height + gap + 30) : 0)
            .animation(popup && arrival == .slide ? .spring(response: 0.5, dampingFraction: 0.66) : Springs.island, value: shown)
            // Остальные активные — пузырями справа, вне контура острова.
            .overlay(alignment: .topLeading) {
                BubblesView(model: model)
                    .offset(x: size.width + 2 * ear + 4, y: 1)
                    .opacity(model.visible ? 1 : 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, model.geometry.topGap)
        .padding(.trailing, model.geometry.trailing ? IslandGeometry.sideMargin : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.geometry.trailing ? .topTrailing : .top)
        .overlay(alignment: model.geometry.trailing ? .topTrailing : .top) {
            if popup, let d = model.drop {
                let s: CGSize = { if case .rising(_, let from) = d { return from } else { return size } }()
                // Холст на всё окно: размер острова анимируется, а капля рисуется по своим часам — не подрезать.
                DropView(phase: d, size: s, gap: gap, trailing: model.geometry.trailing)
                    .frame(width: IslandWindow.size.width, height: IslandWindow.size.height)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(Springs.island, value: model.visible)
        .animation(Springs.island, value: model.content)
        .animation(Springs.island, value: model.primary)
        .animation(Springs.island, value: model.hovering)
        .animation(Springs.island, value: model.live?.trackKey)
        .animation(Springs.island, value: model.timerLive)
        .animation(Springs.island, value: model.downloadLive)
        .animation(Springs.island, value: model.micMarker)
        .environment(\.colorScheme, .dark)
        .environment(\.islandQuiet, model.quiet)
    }
}

/// Содержимое появляется чуть позже, чем раздвигается контур: сначала форма, потом смысл.
struct IslandContentView: View {
    let model: IslandModel

    var body: some View {
        let _ = model.tick
        ZStack(alignment: .top) {
            switch model.content {
            case .idle where model.mascotOn:
                // С Бульком правое крыло — он сам; «что» и цифры — слева.
                if model.primary != nil { MascotLeftWing(model: model).transition(.reveal) }
            case .idle:
                Group {
                    switch model.primary {
                    case .agentWaiting?, .agentLive?:
                        if let agents = model.agents {
                            AgentLiveView(tracker: agents, notch: model.notch).transition(.reveal)
                        }
                    case .timer?:
                        if let timer = model.timer { TimerLiveView(timer: timer, notch: model.notch).transition(.reveal) }
                    case .download?:
                        if let downloads = model.downloads { DownloadLiveView(watcher: downloads, notch: model.notch).transition(.reveal) }
                    case .music?:
                        if let live = model.live { LiveMusicView(info: live, notch: model.notch, nudge: model.nudge).transition(.reveal) }
                    case .extra?:
                        if let extra = model.extraLive {
                            ExtraLiveView(live: extra, notch: model.notch, side: IslandModel.liveSide + 4).transition(.reveal)
                        }
                    case .shelf?:
                        ShelfBadgeView(count: model.shelfCount, notch: model.notch).transition(.reveal)
                    case nil:
                        EmptyView()
                    }
                }
                // Значок микрофона у левого края — процесс отодвигается внутрь, а не вытесняется.
                .padding(.horizontal, model.micMarker && model.primary != nil ? IslandModel.micSide : 0)
                if model.micMarker { MicMarkerView(model: model).transition(.reveal) }
            case .wings(let wings):
                let _ = ArtworkAccent.update(model.player?.info)
                WingsView(wings: wings, notch: model.notch, side: IslandModel.side(for: wings),
                          mascot: model.mascotOwnsWings ? (MascotPrefs.onLeft ? .leading : .trailing) : nil)
                    .id(model.revision)
                    .transition(.reveal)
            case .banner(let banner):
                BannerView(banner: banner, notchHeight: model.bannerTop)
                    .id(model.revision)
                    .transition(.reveal)
            case .player:
                PlayerView(model: model)
                    .transition(tabTransition(.leading))
            case .shelf:
                ShelfView(model: model)
                    .transition(tabTransition(.trailing))
            case .timer:
                TimerView(model: model)
                    .transition(tabTransition(.trailing))
            case .calendar:
                CalendarView(model: model)
                    .transition(tabTransition(.leading))
            case .home:
                HomeView(model: model)
                    .transition(.tab(from: .leading))
            case .widget(let id):
                if id == "weather" {
                    WeatherDetail(model: model).transition(tabTransition(.leading))
                }
            case .chooser:
                ActivityChooser(model: model)
                    .id(model.revision)
                    .transition(.reveal)
            case .extra(let id):
                if let tab = IslandExtras.shared.tabs.first(where: { $0.id == id }) {
                    tab.view()
                        .padding(.horizontal, Spacing.l)
                        .padding(.top, model.notch.height + 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .transition(tabTransition(.leading))
                }
            case .notification(let n):
                NotificationBanner(note: n, notchHeight: model.bannerTop)
                    .id(model.revision)
                    .transition(.reveal)
            case .agent(let n):
                AgentBanner(notice: n, notchHeight: model.bannerTop)
                    .id(model.revision)
                    .transition(.reveal)
            case .offer(let o):
                OfferRow(offer: o, done: { model.dismissOffer?() })
                    .padding(.horizontal, Spacing.l)
                    .frame(height: IslandModel.downloadedBand)
                    .frame(maxWidth: .infinity)
                    .padding(.top, model.bannerTop)
                    .id(model.revision)
                    .transition(.reveal)
            case .event(let a):
                MeetingAlertView(alert: a, model: model)
                    .id(model.revision)
                    .transition(.reveal)
            case .downloaded(let url):
                DownloadedBanner(url: url, notchHeight: model.bannerTop, shelf: model.shelf)
                    .id(model.revision)
                    .transition(.reveal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    /// Открыли щелчком по виджету — вкладка вырастает из карточки; иначе въезжает сбоку.
    private func tabTransition(_ edge: Edge) -> AnyTransition {
        model.zoomAnchor.map { AnyTransition.zoom(from: $0) } ?? .tab(from: edge)
    }
}

struct WingsView: View {
    let wings: Wings
    let notch: CGSize
    let side: CGFloat
    /// Крыло, занятое маскотом: значок и подпись уходят в крыло напротив, правой части нет.
    var mascot: HorizontalEdge?
    /// Вид шкалы; nil — выбранный в настройках HUD.
    var look: HUDLook?

    var body: some View {
        if let m = mascot {
            HStack(spacing: 0) {
                Group { if m == .leading { Color.clear } else { label.padding(.leading, IslandModel.wingPadding) } }
                    .frame(width: side, alignment: .leading)
                Spacer(minLength: notch.width)
                Group { if m == .trailing { Color.clear } else { label.padding(.trailing, IslandModel.wingPadding) } }
                    .frame(width: side, alignment: .trailing)
            }
            .frame(height: notch.height + 4)
        } else {
            plain
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: wings.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(wings.tint)
                .fixedSize()
                .frame(minWidth: 18)
            if let b = wings.battery { BatteryBadge(percent: b) }
            if let leading = wings.leading {
                Text(leading).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    private var plain: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: wings.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(wings.tint)
                    .fixedSize()
                    .frame(minWidth: 18)
                    .contentTransition(.symbolEffect(.replace))
                if let b = wings.battery { BatteryBadge(percent: b) }
                if let leading = wings.leading {
                    Text(leading).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.leading, IslandModel.wingPadding)
            .frame(width: side, alignment: .leading)

            Spacer(minLength: notch.width)

            Group {
                switch wings.trailing {
                case .text(let t):
                    Text(t).font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(wings.tint)
                        .lineLimit(1).fixedSize()
                        .contentTransition(.numericText())
                case .meter(let v):
                    let look = look ?? .current
                    let ink = HUDInk(look, value: v, tint: wings.tint)
                    switch look.form {
                    case .bar:
                        HUDTrack(ink: ink, length: IslandModel.meterWidth, thickness: 6, glowScale: 0.8)
                    case .rim:
                        // Шкала бежит по кромке острова (`IslandRootView`), в крыле — число.
                        let p = Int((v * 100).rounded())
                        Text(verbatim: "\(p)%").font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(ink.tip)
                            .contentTransition(.numericText(value: Double(p)))
                            .animation(Springs.control, value: p)
                    default:
                        SegmentedMeter(ink: ink)
                    }
                case .symbol(let s):
                    Image(systemName: s).font(.system(size: 15, weight: .semibold)).foregroundStyle(wings.tint)
                case nil:
                    EmptyView()
                }
            }
            .padding(.trailing, IslandModel.wingPadding)
            .frame(width: side, alignment: .trailing)
        }
        .frame(height: notch.height + 4)
    }
}

/// Заряд устройства рядом со значком: батарейка и проценты, цвет — по уровню.
struct BatteryBadge: View {
    let percent: Int

    var body: some View {
        let p = percent
        let symbol = p >= 88 ? "battery.100" : p >= 63 ? "battery.75" : p >= 38 ? "battery.50" : p >= 13 ? "battery.25" : "battery.0"
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text("\(p)%").font(.system(size: 12, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(p <= 15 ? Palette.danger : p <= 30 ? Palette.warning : Palette.success)
        .fixedSize()
        .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }
}

struct BannerView: View {
    let banner: Banner
    let notchHeight: CGFloat

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: banner.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(banner.tint)
                .symbolEffect(.bounce, value: banner.text)
            Text(banner.text).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
        }
        .padding(.horizontal, Spacing.xxl)
        .frame(height: IslandModel.bannerBand)
        .frame(maxWidth: .infinity)
        .padding(.top, notchHeight)
    }
}

extension AnyTransition {
    /// Смена вкладки: содержимое въезжает со стороны своей вкладки и проявляется из размытия.
    static func tab(from edge: Edge) -> AnyTransition {
        let dx: CGFloat = edge == .leading ? -40 : 40
        return .asymmetric(
            insertion: .modifier(active: TabModifier(progress: 0, dx: dx), identity: TabModifier(progress: 1, dx: dx))
                .animation(Springs.island.delay(0.05)),
            removal: .modifier(active: TabModifier(progress: 0, dx: dx), identity: TabModifier(progress: 1, dx: dx))
                .animation(.easeOut(duration: 0.14)))
    }

    /// Проявление содержимого острова: из размытия и чуть меньшего масштаба, с задержкой
    /// после раскрытия контура. Уходит быстро, чтобы контур сжимался уже пустым.
    static var reveal: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: RevealModifier(progress: 0), identity: RevealModifier(progress: 1))
                .animation(Springs.island.delay(0.07)),
            removal: .modifier(active: RevealModifier(progress: 0), identity: RevealModifier(progress: 1))
                .animation(.easeOut(duration: 0.12)))
    }
}

struct TabModifier: ViewModifier {
    let progress: Double
    let dx: CGFloat
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .offset(x: (1 - progress) * dx)
            .blur(radius: (1 - progress) * 8)
    }
}

struct RevealModifier: ViewModifier {
    let progress: Double
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .scaleEffect(0.85 + 0.15 * progress, anchor: .top)
            .blur(radius: (1 - progress) * 8)
    }
}

/// Значок другого модуля в покое: символ слева от выреза, текст справа.
struct ExtraLiveView: View {
    let live: IslandExtras.Live
    let notch: CGSize
    let side: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: live.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(live.tint)
                .frame(width: side)
            Color.clear.frame(width: notch.width)
            Text(live.text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: side)
        }
        .frame(height: notch.height)
    }
}

/// Микрофон выключен: маленький красный значок у левого края острова в покое, без подписи.
struct MicMarkerView: View {
    let model: IslandModel

    var body: some View {
        let side = model.primary == nil ? IslandModel.badgeSide : IslandModel.micSide
        HStack(spacing: 0) {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.danger)
                .frame(width: side)
            Spacer(minLength: 0)
        }
        .frame(height: model.notch.height)
        .accessibilityLabel(String(localized: "Микрофон выключен"))
    }
}

/// «Желе»: масштаб по ширине и высоте отдельно — остров сплющивается и пружинит.
struct Jelly {
    var x: CGFloat = 1
    var y: CGFloat = 1
}
