import AppKit
import Core
import IOKit.ps
import SwiftUI

/// «Плеер и виджет»: широкий остров — слева большой плеер (обложка со значком приложения, название,
/// исполнитель цветом обложки, толстая полоса, время, кнопки), справа один виджет на выбор (по умолчанию —
/// день: дата и встречи).
struct DuoHome: View {
    let model: IslandModel

    static let width: CGFloat = 720
    static let band: CGFloat = 176
    static let pad: CGFloat = 26
    static let gap: CGFloat = 24
    static let playerWidth: CGFloat = 384
    static let sideKey = "module.notch.duo.side"

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: min(max(width, m.notch.width + 360), 780), height: m.notch.height + band)
    }

    /// Виджет справа (по умолчанию — день с встречами).
    static var side: String { UserDefaults.standard.string(forKey: sideKey) ?? BuiltinWidget.calendar.rawValue }

    var body: some View {
        let _ = model.tick
        let size = Self.size(model)
        let sideWidth = size.width - 2 * Self.pad - Self.playerWidth - Self.gap
        let sideHeight = Self.band - 30
        HStack(alignment: .top, spacing: Self.gap) {
            DuoPlayer(model: model).frame(width: Self.playerWidth, height: sideHeight, alignment: .topLeading)
            DuoSide(model: model, size: CGSize(width: sideWidth, height: sideHeight))
                .frame(width: sideWidth, height: sideHeight, alignment: .topLeading)
        }
        .padding(.horizontal, Self.pad)
        .padding(.top, model.notch.height + 14)
        .frame(width: size.width, height: size.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Плеер «Главной»: обложка 120 со значком приложения внутри её угла, текст, полоса и кнопки.
private struct DuoPlayer: View {
    let model: IslandModel
    static let art: CGFloat = 120

    var body: some View {
        if let p = model.player, let info = p.info {
            let accent: Color = {
                ArtworkAccent.update(info)
                return ArtworkAccent.latest ?? info.colors.last ?? Palette.accent
            }()
            HStack(alignment: .top, spacing: 20) {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkView(info: info, size: Self.art, radius: 16)
                        .frame(width: Self.art, height: Self.art)
                    // Значок источника: небольшой, в чёрном ободке, внутри угла обложки.
                    if info.artwork != nil, let icon = info.appIcon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                            .frame(width: 22, height: 22)
                            .padding(2)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black))
                            .padding(6)
                    }
                }
                .frame(width: Self.art, height: Self.art)
                .onTapGesture { model.switchTab(.player) }
                VStack(alignment: .leading, spacing: 0) {
                    MarqueeText(text: info.cleanTitle, font: .system(size: 16, weight: .bold), running: info.playing)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(height: 21)
                    Text(info.artist.isEmpty ? info.appName : info.artist)
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(accent).lineLimit(1)
                    DuoScrubber(info: info, accent: accent) { p.seek(to: $0) }
                        .padding(.top, 14)
                    HStack(spacing: 0) {
                        DuoButton(symbol: "shuffle", size: 15, on: info.shuffleMode.map { $0 != 1 } ?? false, accent: accent,
                                  enabled: info.shuffleMode != nil) { p.toggleShuffle() }
                        Spacer(minLength: 0)
                        DuoButton(symbol: "backward.fill", size: 17) { p.send(.previous) }
                        Spacer(minLength: 0)
                        DuoButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 26) { p.send(.toggle) }
                        Spacer(minLength: 0)
                        DuoButton(symbol: "forward.fill", size: 17) { p.send(.next) }
                        Spacer(minLength: 0)
                        DuoButton(symbol: AudioOutput.currentSymbol, size: 15) {
                            model.switchTab(.player)
                            model.setDevicesOpen(true)
                        }
                        .help("Выход звука")
                    }
                    .padding(.top, 8)
                }
            }
        } else {
            // Пустое состояние — одна строка; место обложки — пустая рамка той же формы.
            HStack(spacing: 20) {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07))
                    .frame(width: Self.art, height: Self.art)
                    .overlay(Image(systemName: "music.note").font(.system(size: 34, weight: .semibold)).foregroundStyle(Palette.textSecondary))
                Text("Ничего не играет").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// Толстая полоса времени: белая заливка, под ней прошло и всего — цветом обложки. Тянется пальцем.
private struct DuoScrubber: View {
    let info: NowPlayingInfo
    let accent: Color
    let seek: (Double) -> Void
    @State private var drag: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let duration = info.duration ?? 0
            let pos = drag ?? info.position(at: ctx.date) ?? 0
            let k = duration > 0 ? min(max(pos / duration, 0), 1) : 0
            VStack(spacing: 6) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.17))
                        Capsule().fill(Color.white).frame(width: max(g.size.width * k, 8))
                    }
                    .frame(height: hovering || drag != nil ? 10 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard duration > 0 else { return }
                            drag = min(max(v.location.x / g.size.width, 0), 1) * duration
                        }
                        .onEnded { _ in
                            if let d = drag { seek(d) }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { drag = nil }
                        })
                    .onHover { hovering = $0 }
                    .animation(Springs.control, value: hovering)
                }
                .frame(height: 12)
                HStack {
                    Text(Scrubber.time(pos))
                    Spacer()
                    Text(duration > 0 ? Scrubber.time(duration) : "–:––")
                }
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(accent)
            }
            .opacity(duration > 0 ? 1 : 0.5)
        }
    }
}

/// Кнопка плеера: значок, подложка под курсором; включённый режим — цветом обложки.
private struct DuoButton: View {
    let symbol: String
    let size: CGFloat
    var on = false
    var accent: Color = .white
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? accent : Palette.textPrimary.opacity(enabled ? 1 : 0.35))
                .frame(width: 38, height: 34)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.12 : 0)).scaleEffect(hovering ? 1 : 0.8))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

/// Правая часть: день (дата и встречи) или любой выбранный виджет.
private struct DuoSide: View {
    let model: IslandModel
    let size: CGSize

    var body: some View {
        let id = DuoHome.side
        if id == BuiltinWidget.calendar.rawValue {
            DuoDay(model: model)
        } else if model.entry(id) != nil {
            WidgetCard(model: model, slot: HomeSlot(id: id, wide: true), size: size, frame: nil, editing: false)
                .onTapGesture { model.openWidget(id, anchor: .center) }
        } else {
            DuoDay(model: model)
        }
    }
}

/// День: дата сверху, встречи сегодня или пустое состояние.
private struct DuoDay: View {
    let model: IslandModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let events = (model.calendar?.events ?? []).filter { $0.end > now && Calendar.current.isDateInToday($0.start) }
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.dateText(now)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.textPrimary)
                if model.calendar?.access == .denied {
                    empty("calendar.badge.exclamationmark", String(localized: "Нет доступа к календарю"))
                } else if events.isEmpty {
                    empty("calendar", String(localized: "Сегодня встреч нет"))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(events.prefix(3)) { e in row(e) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { model.switchTab(.calendar) }
        }
    }

    /// Пустое состояние: значок и одна строка, по центру оставшегося места.
    private func empty(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(Palette.textSecondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ e: IslandEvent) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(Color(nsColor: e.color)).frame(width: 4, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(e.allDay ? String(localized: "Весь день") : "\(Self.time(e.start)) – \(Self.time(e.end))")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    static func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = AppLocale.current
        f.setLocalizedDateFormatFromTemplate("EEdMMM")
        // «вс, 29 нояб.» → «Вс, 29 нояб.»: заглавная только первая буква.
        let s = f.string(from: d)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

// MARK: - Шапка открытого острова: значки вкладок и быстрые кнопки

/// Как выглядит шапка открытого острова.
enum IslandHeaderStyle: String, CaseIterable, Identifiable {
    case labels, icons
    var id: String { rawValue }
    var title: String { self == .labels ? String(localized: "Вкладки с подписями") : String(localized: "Значки и быстрые кнопки") }
    static let key = "module.notch.header"
    static var current: IslandHeaderStyle { IslandHeaderStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .labels }
}

/// Слева от выреза — значки вкладок, справа — до трёх быстрых действий модулей, настройки и заряд.
struct IslandIconHeader: View {
    let model: IslandModel
    /// Больше трёх быстрых кнопок шапка не показывает: справа ещё настройки и заряд.
    static let maxActions = 3

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                icon(.home, "house.fill", String(localized: "Главная"))
                icon(.player, "music.note", String(localized: "Плеер"))
                icon(.calendar, "calendar", String(localized: "Календарь"))
                icon(.shelf, "tray.fill", String(localized: "Полка"), badge: (model.shelf?.items.count ?? 0) > 0)
                icon(.timer, "timer", String(localized: "Таймер"), badge: model.timer?.isActive ?? false)
                ForEach(IslandExtras.shared.tabs) { t in icon(.extra(t.id), t.symbol, t.title) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
            Color.clear.frame(width: model.notch.width)
            HStack(spacing: 2) {
                ForEach(Self.actions.prefix(Self.maxActions)) { a in
                    HeaderButton(symbol: a.symbol, help: a.title) { a.run() }
                }
                HeaderButton(symbol: "gearshape", help: String(localized: "Настройки")) {
                    NotificationCenter.default.post(name: .mmpOpenSettings, object: nil)
                }
                HeaderBattery()
                    .padding(.leading, 4)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 14)
        }
        .frame(height: model.notch.height)
    }

    /// Быстрые действия включённых модулей (кроме тех, что дублируют вкладки острова).
    static var actions: [QuickAction] {
        guard let reg = ModuleRegistry.shared else { return [] }
        return reg.modules.filter { reg.isEnabled($0.descriptor.id) }.flatMap(\.quickActions)
    }

    /// Вкладка-значок: выбранная — с лёгкой подложкой и основным цветом, остальные — вторичным.
    private func icon(_ which: IslandContent, _ symbol: String, _ title: String, badge: Bool = false) -> some View {
        let selected: Bool = {
            if which == .home, case .widget = model.content { return true }
            return model.content == which
        }()
        return Button { model.switchTab(which) } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 30, height: 26)
                .background(Capsule().fill(Color.white.opacity(selected ? 0.13 : 0)))
                .overlay(alignment: .topTrailing) {
                    // Точка: на полке что-то лежит или идёт таймер.
                    if badge { Circle().fill(Palette.textPrimary).frame(width: 5, height: 5).offset(x: -5, y: 4) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .help(title)
    }
}

extension Notification.Name {
    /// Открыть настройки приложения (из острова; слушает приложение).
    public static let mmpOpenSettings = Notification.Name("mmp.openSettings")
}

/// Быстрая кнопка шапки: вторичный значок, под курсором — основной с подложкой.
private struct HeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 28, height: 26)
                .background(Capsule().fill(Color.white.opacity(hovering ? 0.13 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Заряд в шапке: значок батареи размером с соседние и проценты рядом моноширинными цифрами.
/// На зарядке — значок с молнией; мало заряда — значок красный.
private struct HeaderBattery: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            if let b = Self.read() {
                let low = b.level <= 20 && !b.charging
                HStack(spacing: 4) {
                    Image(systemName: Self.symbol(b.level, charging: b.charging))
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(low ? Palette.danger : Palette.textSecondary)
                    Text(verbatim: "\(b.level)%")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.textSecondary)
                        .contentTransition(.numericText())
                }
                .frame(height: 26)
                .fixedSize()
                .help(b.charging ? String(localized: "Заряд \(b.level)%, заряжается") : String(localized: "Заряд \(b.level)%"))
            }
        }
    }

    static func symbol(_ level: Int, charging: Bool) -> String {
        if charging { return "battery.100.bolt" }
        return level >= 88 ? "battery.100" : level >= 63 ? "battery.75" : level >= 38 ? "battery.50" : level >= 13 ? "battery.25" : "battery.0"
    }

    static func read() -> (level: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false || (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return (cur * 100 / max, charging)
        }
        return nil
    }
}
