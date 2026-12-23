import Core
import SwiftUI

/// Страница модуля: два раздела — показатели и зарядка.
struct HUDSettings: View {
    let module: HUDModule
    /// Открытый раздел — удобство интерфейса, а не настройка модуля.
    @AppStorage("ui.hud.tab") private var tab = "levels"

    var body: some View {
        SettingsSection {
            Picker("", selection: $tab) {
                Text("Показатели").tag("levels")
                Text("Зарядка").tag("charge")
            }
            .pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth: .infinity)
            .modifier(FreeRow())
        }
        if tab == "charge" { ChargeSettings(module: module) } else { HUDLevelSettings(module: module) }
    }
}

/// Громкость, яркость и наушники: живой пример, выбор вида, оформление и список событий.
struct HUDLevelSettings: View {
    let module: HUDModule
    @AppStorage(HUDLook.formKey) private var form = HUDLook().form
    @AppStorage(HUDLook.hybridKey) private var hybrid = HUDLook().hybrid
    @AppStorage(HUDLook.zonesKey) private var zones = HUDLook().zones
    @AppStorage(HUDLook.colorKey) private var color = HUDLook().color
    @AppStorage(HUDLook.glowKey) private var glow = HUDLook().glow
    @AppStorage(HUDLook.arrivalKey) private var arrival = HUDLook().arrival
    @AppStorage(HUDLook.backdropKey) private var backdrop = HUDLook().backdrop
    @AppStorage(HUDLook.placeKey) private var place = HUDLook().place
    @AppStorage(HUDController.keysKey) private var keysOn = true
    @AppStorage(HUDController.deviceKey) private var deviceOn = true
    @State private var level = 0.82
    @State private var sample = Sample.volume

    private enum Sample: CaseIterable { case volume, brightness, headphones }

    private var look: HUDLook {
        var l = HUDLook()
        l.form = form; l.hybrid = hybrid; l.zones = zones; l.color = color; l.glow = glow
        l.arrival = arrival; l.backdrop = backdrop; l.place = place
        return l
    }

    private var event: HUDEvent {
        switch sample {
        case .volume: .volume(level, muted: false)
        case .brightness: .brightness(level)
        case .headphones: .headphones(Int((level * 100).rounded()), level: level)
        }
    }

    var body: some View {
        SettingsSection {
            HUDStage(event: event, look: look).modifier(FreeRow())
            Row(String(localized: "Уровень")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.m) {
                    Slider(value: $level, in: 0...1).frame(minWidth: 70, maxWidth: 150)
                        .accessibilityLabel(String(localized: "Уровень"))
                    Text(verbatim: "\(Int((level * 100).rounded()))%").font(Typo.numeric).foregroundStyle(Palette.textSecondary)
                        .frame(width: 40, alignment: .trailing)
                    Picker("", selection: $sample) {
                        Text("Громкость").tag(Sample.volume)
                        Text("Яркость").tag(Sample.brightness)
                        Text("Наушники").tag(Sample.headphones)
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    Button("Показать") { module.preview(event) }.buttonStyle(.secondary).fixedSize()
                }
            }
        }
        SettingsSection(String(localized: "Вид")) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                group(String(localized: "В острове"), HUDForm.allCases.filter(\.inIsland))
                group(String(localized: "На экране"), HUDForm.allCases.filter { !$0.inIsland })
            }
            .modifier(FreeRow())
        }
        SettingsSection(String(localized: "Цвет и свечение")) {
            Row(String(localized: "Гибридный цвет"), subtitle: String(localized: "До 75% белый, до 90% жёлтый, выше красный")) { EmptyView() } trailing: {
                toggle($hybrid, String(localized: "Гибридный цвет"))
            }
            if hybrid {
                Row(String(localized: "Красить")) { EmptyView() } trailing: {
                    Picker("", selection: $zones) {
                        Text("Всю шкалу").tag(false)
                        Text("По зонам").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            } else {
                pick(String(localized: "Цвет"), $color, HUDColor.allCases, \.title)
            }
            Row(String(localized: "Свечение")) { EmptyView() } trailing: {
                Picker("", selection: $glow) { ForEach(HUDGlow.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
        .animation(Springs.control, value: hybrid)
        if !form.inIsland {
            SettingsSection(String(localized: "Где и как появляется")) {
                if form == .edge {
                    // У линии нет углов и фона: угол показываем как ближайшую сторону.
                    pick(String(localized: "Место"), Binding(get: { place.side }, set: { place = $0 }), HUDPlace.sides, \.title)
                } else {
                    pick(String(localized: "Место"), $place, HUDPlace.allCases, \.title)
                    pick(String(localized: "Фон"), $backdrop, HUDBackdrop.allCases, \.title)
                }
                pick(String(localized: "Появление"), $arrival, HUDArrival.allCases, \.title)
                    .onChange(of: arrival) { _, _ in module.preview(event) }
            }
        }
        SettingsSection(String(localized: "Что показывать")) {
            Row(String(localized: "Громкость и яркость")) { EmptyView() } trailing: {
                HStack(spacing: Spacing.s) {
                    InfoButton(String(localized: "Заменяет системный индикатор. С ⌥ шаг вдвое меньше, с ⌥⇧ вчетверо."))
                    toggle($keysOn, String(localized: "Громкость и яркость"))
                }
            }
            Row(String(localized: "Наушники и колонки")) { EmptyView() } trailing: { toggle($deviceOn, String(localized: "Наушники и колонки")) }
        }
    }

    private func group(_ title: String, _ forms: [HUDForm]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: 3), spacing: Spacing.s) {
                ForEach(forms) { f in
                    HUDFormCard(form: f, look: look, event: event, selected: form == f) { form = f }
                }
            }
        }
    }

    private func toggle(_ isOn: Binding<Bool>, _ label: String) -> some View {
        Toggle("", isOn: isOn).toggleStyle(TintedToggleStyle()).labelsHidden().accessibilityLabel(label)
    }

    private func pick<T: Hashable & Identifiable>(_ title: String, _ value: Binding<T>, _ all: [T], _ name: @escaping (T) -> String) -> some View {
        Row(title) { EmptyView() } trailing: {
            Picker("", selection: value) { ForEach(all) { Text(name($0)).tag($0) } }
                .pickerStyle(.menu).labelsHidden().fixedSize()
        }
    }
}

/// Экран Mac в миниатюре: HUD стоит там же и в той же доле, что и на настоящем.
private struct HUDStage: View {
    let event: HUDEvent
    let look: HUDLook
    /// Экран рисуется в этом размере и уменьшается целиком.
    private static let screen = CGSize(width: 1000, height: 470)

    var body: some View {
        let look = look.fitting(event)
        GeometryReader { g in
            let k = g.size.width / Self.screen.width
            ZStack(alignment: look.place.alignment) {
                HUDWallpaper()
                Rectangle().fill(.black.opacity(0.22)).frame(height: 32).frame(maxHeight: .infinity, alignment: .top)
                if look.form.inIsland {
                    HUDIslandSample(event: event, look: look).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    IslandShape(ear: 0, bottom: 10).fill(.black).frame(width: 180, height: 32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    if look.form == .edge {
                        HUDEdge(event: event, look: look, thickness: 8)
                    } else {
                        HUDToastView(event: event, look: look)
                            .padding(.top, 48).padding(.bottom, 34).padding(.horizontal, 30)
                    }
                }
            }
            .frame(width: Self.screen.width, height: Self.screen.height)
            .scaleEffect(k, anchor: .topLeading)
        }
        .aspectRatio(Self.screen.width / Self.screen.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .environment(\.colorScheme, .dark)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Пример HUD: \(look.form.title)"))
    }
}

/// Обои примера: спокойные, но не ровные — видно и стекло, и свечение.
struct HUDWallpaper: View {
    var body: some View {
        LinearGradient(colors: [Color(hex: 0x1D3557), Color(hex: 0x3B3A6B), Color(hex: 0x6B3F63)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Крылья острова с этим событием — тем же видом, что и у настоящего острова.
struct HUDIslandSample: View {
    let event: HUDEvent
    let look: HUDLook
    /// Свои крылья (зарядка); nil — крылья события.
    var wings: Wings?

    var body: some View {
        let wings = wings ?? event.wings, notch = CGSize(width: 180, height: 32), side = IslandModel.side(for: wings)
        WingsView(wings: wings, notch: notch, side: side, look: look)
            .padding(.horizontal, 7)
            .frame(width: notch.width + 2 * side + 14, height: notch.height + 4)
            .background(.black, in: IslandShape(ear: 7, bottom: Radius.islandWings))
            .overlay {
                if let v = wings.rim {
                    IslandRim(ink: HUDInk(look, value: v, tint: wings.tint), ear: 7, bottom: Radius.islandWings)
                } else if look.form == .rim, case .meter(let v)? = wings.trailing {
                    IslandRim(ink: HUDInk(look, value: v, tint: wings.tint), ear: 7, bottom: Radius.islandWings)
                }
            }
    }
}

/// Карточка вида: сам вид в уменьшенном размере и название.
private struct HUDFormCard: View {
    let form: HUDForm
    let look: HUDLook
    let event: HUDEvent
    let selected: Bool
    let pick: () -> Void
    @Environment(\.themeStyle) private var style

    var body: some View {
        var l = look
        l.form = form
        // В карточке всегда громкость или яркость: имя наушников не поместится.
        var e = event
        e.title = nil
        if e.kind == HUDEvent.device { e.kind = HUDEvent.volume; e.symbol = "speaker.wave.2.fill" }
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        return Button(action: pick) {
            VStack(spacing: 5) {
                Color.clear.frame(height: 66)
                    .background(HUDWallpaper())
                    .overlay(alignment: form.inIsland ? .top : .center) { thumb(e, l) }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(selected ? Color.accentOf(style) : .clear, lineWidth: 2.5))
                    .environment(\.colorScheme, .dark)
                Text(form.title).font(Typo.caption).lineLimit(1)
                    .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(form.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func thumb(_ e: HUDEvent, _ l: HUDLook) -> some View {
        switch form {
        case .blocks, .bar, .rim: HUDIslandSample(event: e, look: l).fixedSize().scaleEffect(0.42, anchor: .top).frame(height: 0, alignment: .top)
        case .edge: HUDEdge(event: e, look: { var x = l; x.place = .bottom; return x }(), thickness: 4)
        default:
            HUDToastView(event: e, look: l).fixedSize()
                .scaleEffect(form == .capsule ? 0.45 : form == .vertical ? 0.24 : form == .ring ? 0.44 : 0.5)
                .frame(width: 0, height: 0)
        }
    }
}

extension Color {
    /// Рамка выбранного: в системных видах — системный акцент.
    static func accentOf(_ style: ThemeStyle) -> Color { style.systemControls ? .accentColor : Palette.accent }
}
