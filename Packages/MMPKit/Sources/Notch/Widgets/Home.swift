import AppKit
import Core
import SwiftUI

/// Что открывает наведение (и щелчок) по острову.
enum HomeOpen: String, CaseIterable, Identifiable {
    case home, homeOrPlayer, lastTab
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: String(localized: "«Главную» с виджетами")
        case .homeOrPlayer: String(localized: "«Главную» или плеер при музыке")
        case .lastTab: String(localized: "Последнюю вкладку")
        }
    }
}

extension IslandPrefs {
    static let widgetsKey = "module.notch.widgets"
    static let openTargetKey = "module.notch.openTarget"

    /// Выбранные виджеты по порядку.
    static var widgets: [String] {
        get { UserDefaults.standard.stringArray(forKey: widgetsKey) ?? ["player", "weather", "calendar"] }
        set { UserDefaults.standard.set(newValue, forKey: widgetsKey) }
    }

    static var openTarget: HomeOpen { HomeOpen(rawValue: UserDefaults.standard.string(forKey: openTargetKey) ?? "") ?? .home }
}

/// Виджеты самого острова. Остальные приносят модули через `IslandExtras.shared.addWidget`.
enum BuiltinWidget: String, CaseIterable {
    case player, calendar, timer, weather, sun, clocks, rates, note, shelf, agents

    var title: String {
        switch self {
        case .player: String(localized: "Музыка")
        case .calendar: String(localized: "Календарь")
        case .timer: String(localized: "Таймер")
        case .weather: String(localized: "Погода")
        case .sun: String(localized: "Солнце и луна")
        case .clocks: String(localized: "Часы мира")
        case .rates: String(localized: "Курсы валют")
        case .note: String(localized: "Заметка")
        case .shelf: String(localized: "Полка")
        case .agents: String(localized: "AI-агенты")
        }
    }

    var symbol: String {
        switch self {
        case .player: "music.note"
        case .calendar: "calendar"
        case .timer: "timer"
        case .weather: "cloud.sun.fill"
        case .sun: "sunrise.fill"
        case .clocks: "globe"
        case .rates: "dollarsign.arrow.circlepath"
        case .note: "note.text"
        case .shelf: "tray.full.fill"
        case .agents: "sparkles"
        }
    }

    var tint: Color {
        switch self {
        case .player: Color(hex: 0xF472B6)
        case .calendar: Color(hex: 0xF87171)
        case .timer: Color(hex: 0xFB923C)
        case .weather: Color(hex: 0x60A5FA)
        case .sun: Color(hex: 0xFBBF24)
        case .clocks: Color(hex: 0x2DD4BF)
        case .rates: Color(hex: 0x34D399)
        case .note: Color(hex: 0xFDE047)
        case .shelf: ModuleColor.notch.color
        case .agents: Color(hex: 0xA78BFA)
        }
    }

    /// Что открывает щелчок по карточке.
    var tab: IslandContent? {
        switch self {
        case .player: .player
        case .calendar: .calendar
        case .timer: .timer
        case .shelf: .shelf
        case .weather: .widget("weather")
        default: nil
        }
    }
}

/// Строка каталога: и свои виджеты, и модульные.
struct WidgetEntry: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let tint: Color

    static var all: [WidgetEntry] { catalog().all }

    /// Строка каталога по имени — из кэша, без пересборки списка.
    static func entry(_ id: String) -> WidgetEntry? { catalog().byID[id] }

    /// Кэш каталога: пересобирается, только когда меняется набор модульных виджетов
    /// (язык меняется лишь с перезапуском).
    private static var cache: (key: [String], all: [WidgetEntry], byID: [String: WidgetEntry])?

    private static func catalog() -> (all: [WidgetEntry], byID: [String: WidgetEntry]) {
        // Чтение widgets заодно подписывает вид на их смену — как и раньше.
        let extras = IslandExtras.shared.widgets
        let key = extras.map(\.id)
        if let c = cache, c.key == key { return (c.all, c.byID) }
        let all = BuiltinWidget.allCases.map { WidgetEntry(id: $0.rawValue, title: $0.title, symbol: $0.symbol, tint: $0.tint) }
            + extras.map { WidgetEntry(id: $0.id, title: $0.title, symbol: $0.symbol, tint: $0.tint) }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        cache = (key, all, byID)
        return (all, byID)
    }
}

/// Карточка на странице: какой виджет и широкий ли.
struct HomeSlot: Identifiable, Equatable {
    let id: String
    let wide: Bool
}

extension IslandModel {
    static let homeWidth: CGFloat = 500
    static let homePad: CGFloat = 16
    static let cardGap: CGFloat = 8
    static let cardHeight: CGFloat = 108
    static let widgetBand: CGFloat = 196

    /// Выбранные виджеты, которые сейчас есть (модуль виджета может быть выключен).
    var homeIDs: [String] {
        let known = Set(WidgetEntry.all.map(\.id))
        return IslandPrefs.widgets.filter(known.contains)
    }

    func widgetsChanged() {
        tick &+= 1
        onWidgetsChanged?()
    }

    /// Щелчок по виджету «Главной»: вкладка вырастает из него. `compact` — виджет показан сводкой (компликация, строка), а не целиком:
    /// тогда виджет без своей вкладки делает своё действие или открывает вкладку для сводки.
    func openWidget(_ id: String, anchor: UnitPoint, compact: Bool = false) {
        let extra = IslandExtras.shared.widgets.first { $0.id == id }
        if compact, BuiltinWidget(rawValue: id) == nil, let w = extra, w.tab == nil {
            if let tap = w.tap {
                tap()
                tick &+= 1
                Haptics.tap()
                return
            }
            if let t = w.glanceTab { return openTab(.extra(t), anchor: anchor) }
        }
        let tab: IslandContent? = BuiltinWidget(rawValue: id)?.tab ?? extra?.tab.map { .extra($0) }
        guard let tab else { return }
        openTab(tab, anchor: anchor)
    }

    private func openTab(_ tab: IslandContent, anchor: UnitPoint) {
        zoomAnchor = anchor
        setDevicesOpen(false)
        lastTab = tab
        content = tab
        Haptics.tap()
    }
}

/// Карточка виджета: тёмная плитка, наклон за курсором и блик под ним; щелчок раскрывает вкладку.
struct WidgetCard: View {
    let model: IslandModel
    let slot: HomeSlot
    let size: CGSize
    let frame: CGRect?
    let editing: Bool
    /// Без карточки: ни подложки, ни рамки, ни наклона — виджет прямо на чёрном острове.
    var bare = false

    var body: some View {
        if bare {
            content
                .frame(width: size.width, height: size.height)
                .environment(\.widgetBare, true)
                .contentShape(Rectangle())
        } else {
            card
        }
    }

    /// Курсор над карточкой: -0.5…0.5 по осям. Пишет его TiltProbe — сама карточка курсор не читает.
    @State private var tilt: CGPoint?

    @ViewBuilder private var card: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.07))
            content
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(!editing)
            if let t = tilt {
                // Блик: мягкое пятно света под курсором.
                RadialGradient(colors: [Color.white.opacity(0.13), .clear], center: UnitPoint(x: t.x + 0.5, y: t.y + 0.5),
                               startRadius: 0, endRadius: size.width * 0.7)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(tilt == nil ? 0.06 : 0.14), lineWidth: 1))
        .rotation3DEffect(.degrees(Double(tilt?.x ?? 0) * 9), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(Double(-(tilt?.y ?? 0)) * 9), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .scaleEffect(tilt == nil ? 1 : 1.025)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: tilt)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background { TiltProbe(model: model, frame: editing ? nil : frame, tilt: $tilt) }
        .onTapGesture {
            guard !editing, let f = frame else { return }
            let w = model.bodySize.width, h = model.bodySize.height
            model.openWidget(slot.id, anchor: UnitPoint(x: f.midX / max(w, 1), y: f.midY / max(h, 1)))
        }
    }

    @ViewBuilder private var content: some View {
        if let b = BuiltinWidget(rawValue: slot.id) {
            BuiltinWidgetView(model: model, widget: b, size: size)
        } else if let w = IslandExtras.shared.widgets.first(where: { $0.id == slot.id }) {
            w.view(size)
        }
    }
}

/// Наклон карточки за курсором. model.pointer читает только этот невидимый вид, наружу уходит
/// лишь смена наклона: карточки не под курсором не пересчитываются на каждое движение мыши.
struct TiltProbe: View {
    let model: IslandModel
    /// nil — наклона нет (правка или рамка ещё не измерена).
    let frame: CGRect?
    @Binding var tilt: CGPoint?

    var body: some View {
        let t = Self.tilt(model.pointer, frame)
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: t, initial: true) { _, new in
                if tilt != new { tilt = new }
            }
    }

    /// -0.5…0.5 по осям, nil — курсор не над рамкой.
    static func tilt(_ p: CGPoint?, _ frame: CGRect?) -> CGPoint? {
        guard let p, let f = frame, f.contains(p) else { return nil }
        return CGPoint(x: (p.x - f.midX) / f.width, y: (p.y - f.midY) / f.height)
    }
}

extension AnyTransition {
    /// Вкладка вырастает из карточки, по которой щёлкнули.
    static func zoom(from anchor: UnitPoint) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(active: ZoomModifier(progress: 0, anchor: anchor), identity: ZoomModifier(progress: 1, anchor: anchor))
                .animation(.spring(response: 0.45, dampingFraction: 0.8)),
            removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}

struct ZoomModifier: ViewModifier {
    let progress: Double
    let anchor: UnitPoint
    func body(content: Content) -> some View {
        content
            .scaleEffect(0.3 + 0.7 * progress, anchor: anchor)
            .opacity(progress)
            .blur(radius: (1 - progress) * 10)
    }
}
