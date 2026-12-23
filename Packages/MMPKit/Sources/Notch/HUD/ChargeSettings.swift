import Core
import SwiftUI

/// Раздел «Зарядка» страницы HUD: пример, вид, эффект и события.
struct ChargeSettings: View {
    let module: HUDModule
    @AppStorage(HUDController.powerKey) private var powerOn = true
    @AppStorage(ChargePrefs.styleKey) private var style = ChargePrefs().style
    @AppStorage(ChargePrefs.effectKey) private var effect = ChargePrefs().effect
    @AppStorage(ChargePrefs.placeKey) private var place = ChargePrefs().place
    @AppStorage(ChargePrefs.plugKey) private var plug = true
    @AppStorage(ChargePrefs.unplugKey) private var unplug = true
    @AppStorage(ChargePrefs.fullKey) private var full = true
    @AppStorage(ChargePrefs.limitOnKey) private var limitOn = true
    @AppStorage(ChargePrefs.limitKey) private var limit = ChargePrefs().limit
    @AppStorage(ChargePrefs.lowOnKey) private var lowOn = true
    @AppStorage(ChargePrefs.lowKey) private var low = ChargePrefs().low
    @AppStorage(ChargePrefs.criticalOnKey) private var criticalOn = true
    @AppStorage(ChargePrefs.criticalKey) private var critical = ChargePrefs().critical
    @AppStorage(HUDLook.glowKey) private var glow = HUDLook().glow
    @State private var mood = ChargeMood.plugged
    @State private var run = 0

    private var event: HUDEvent {
        switch mood {
        case .plugged: .charge(mood, percent: 64, minutes: 48)
        case .unplugged: .charge(mood, percent: 64, minutes: 310)
        case .limit: .charge(mood, percent: limit)
        case .full: .charge(mood, percent: 100)
        case .low: .charge(mood, percent: low, minutes: 55)
        case .critical: .charge(mood, percent: critical)
        }
    }

    var body: some View {
        SettingsSection {
            toggleRow(String(localized: "Показывать зарядку"), $powerOn)
        }
        if powerOn {
            SettingsSection {
                ChargeStage(event: event, style: style, effect: effect, place: place, glow: glow, run: run).modifier(FreeRow())
                Row(String(localized: "Событие")) { EmptyView() } trailing: {
                    HStack(spacing: Spacing.m) {
                        Picker("", selection: $mood) { ForEach(ChargeMood.allCases) { Text(title($0)).tag($0) } }
                            .pickerStyle(.menu).labelsHidden().fixedSize()
                        Button("Показать") { module.preview(event) }.buttonStyle(.secondary).fixedSize()
                    }
                }
            }
            .onChange(of: mood) { _, _ in run += 1 }
            .onAppear { run += 1 }
            SettingsSection(String(localized: "Вид и эффект")) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    grid(String(localized: "Вид")) {
                        ForEach(ChargeStyle.allCases) { s in
                            ChargeCard(title: s.title, selected: style == s) { style = s; run += 1 } art: {
                                ChargeStyleArt(style: s, event: event, glow: glow)
                            }
                        }
                    }
                    grid(String(localized: "Эффект на экране")) {
                        ForEach(ChargeEffect.allCases) { e in
                            ChargeCard(title: e.title, selected: effect == e) { effect = e; run += 1 } art: {
                                ChargeEffectArt(effect: e, color: mood.color)
                            }
                        }
                    }
                }
                .modifier(FreeRow())
                if style != .stream {
                    Row(String(localized: "Место")) { EmptyView() } trailing: {
                        Picker("", selection: $place) { ForEach(ChargePlace.allCases) { Text($0.title).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                            .onChange(of: place) { _, _ in run += 1 }
                    }
                }
            }
            SettingsSection(String(localized: "Когда показывать")) {
                toggleRow(String(localized: "Зарядка подключена"), $plug)
                toggleRow(String(localized: "Зарядка отключена"), $unplug)
                levelRow(String(localized: "Заряжено до"), $limitOn, $limit, 50...95, step: 5)
                toggleRow(String(localized: "Полный заряд"), $full)
                levelRow(String(localized: "Мало заряда"), $lowOn, $low, 10...50, step: 5)
                levelRow(String(localized: "Критический заряд"), $criticalOn, $critical, 1...9, step: 1)
            }
        }
    }

    private func title(_ m: ChargeMood) -> String {
        switch m {
        case .plugged: String(localized: "Зарядка подключена")
        case .unplugged: String(localized: "Зарядка отключена")
        case .limit: String(localized: "Заряжено до \(limit)%")
        case .full: String(localized: "Полный заряд")
        case .low: String(localized: "Мало заряда")
        case .critical: String(localized: "Критический заряд")
        }
    }

    private func grid<C: View>(_ title: String, @ViewBuilder _ cards: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: 4), spacing: Spacing.s, content: cards)
        }
    }

    private func toggle(_ isOn: Binding<Bool>, _ label: String) -> some View {
        Toggle("", isOn: isOn).toggleStyle(TintedToggleStyle()).labelsHidden().accessibilityLabel(label)
    }

    private func toggleRow(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Row(title) { EmptyView() } trailing: { toggle(isOn, title) }
    }

    /// Событие со своим уровнем: процент меняется, пока событие включено.
    private func levelRow(_ title: String, _ isOn: Binding<Bool>, _ level: Binding<Int>, _ range: ClosedRange<Int>, step: Int) -> some View {
        Row(title) { EmptyView() } trailing: {
            HStack(spacing: Spacing.s) {
                if isOn.wrappedValue {
                    Text(verbatim: "\(level.wrappedValue)%").font(Typo.numeric).foregroundStyle(Palette.textSecondary)
                    Stepper("", value: level, in: range, step: step).labelsHidden().accessibilityLabel(title)
                }
                toggle(isOn, title)
            }
        }
    }
}

/// Экран Mac в миниатюре: проигрывает зарядку при каждом новом `run` и встаёт на последнем кадре.
private struct ChargeStage: View {
    let event: HUDEvent
    let style: ChargeStyle
    let effect: ChargeEffect
    let place: ChargePlace
    let glow: HUDGlow
    let run: Int
    @State private var start = Date()
    @State private var done = false
    private static let screen = CGSize(width: 1300, height: 611)

    var body: some View {
        let mood = event.mood ?? .plugged, stream = style == .stream
        let place = mood == .critical ? .center : place
        var wings = event.wings
        wings.rim = event.battery.map { Double($0) / 100 }
        let half = (180 + 2 * IslandModel.side(for: wings)) / 2, mid = Self.screen.width / 2
        let source = CGPoint(x: mid, y: stream ? 32 : place == .top ? 100 : place == .center ? Self.screen.height / 2 : Self.screen.height - 130)
        return GeometryReader { g in
            let k = g.size.width / Self.screen.width
            ZStack(alignment: .topLeading) {
                HUDWallpaper().frame(width: g.size.width, height: g.size.height)
                Rectangle().fill(.black.opacity(0.22)).frame(width: g.size.width, height: 32 * k)
                ChargeEffectStage(effect: effect, mood: mood, stream: stream, run: run, screen: Self.screen, source: source,
                                  target: .init(left: mid - half, right: mid + half, y: 18))
                    .frame(width: g.size.width, height: g.size.height)
                ZStack(alignment: place == .top ? .top : place == .center ? .center : .bottom) {
                    Color.clear
                    if stream {
                        HUDIslandSample(event: event, look: .plain(glow: glow), wings: wings)
                            .frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        IslandShape(ear: 0, bottom: 10).fill(.black).frame(width: 180, height: 32)
                            .frame(maxHeight: .infinity, alignment: .top)
                        ChargeToastView(event: event, style: style, glow: glow, start: start, frozen: done ? 3.4 : nil)
                            .padding(.top, 48).padding(.bottom, 34)
                    }
                }
                .frame(width: Self.screen.width, height: Self.screen.height)
                .scaleEffect(k, anchor: .topLeading)
                // Для раскладки сцена — своего настоящего, а не исходного размера.
                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            }
        }
        .aspectRatio(Self.screen.width / Self.screen.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .environment(\.colorScheme, .dark)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Пример зарядки: \(style.title)"))
        .task(id: run) {
            start = Date()
            done = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            // Дальше кадр стоит — открытая страница не тратит процессор.
            try? await Task.sleep(for: .seconds(3.4))
            if !Task.isCancelled { done = true }
        }
    }
}

private struct ChargeCard<Art: View>: View {
    let title: String
    let selected: Bool
    let pick: () -> Void
    @ViewBuilder let art: Art
    @Environment(\.themeStyle) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        Button(action: pick) {
            VStack(spacing: 5) {
                Color.clear.frame(height: 62)
                    .background(HUDWallpaper())
                    .overlay { art }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(selected ? Color.accentOf(style) : .clear, lineWidth: 2.5))
                    .environment(\.colorScheme, .dark)
                Text(title).font(Typo.caption).lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ChargeStyleArt: View {
    let style: ChargeStyle
    let event: HUDEvent
    let glow: HUDGlow

    var body: some View {
        if style == .stream {
            var wings = event.wings
            wings.rim = event.battery.map { Double($0) / 100 }
            return AnyView(HUDIslandSample(event: event, look: .plain(glow: glow), wings: wings).fixedSize()
                .scaleEffect(0.25, anchor: .top).frame(maxWidth: 0, maxHeight: .infinity, alignment: .top).frame(height: 62, alignment: .top))
        }
        return AnyView(ChargeToastView(event: event, style: style, glow: glow, start: .distantPast, frozen: 3.4).fixedSize()
            .scaleEffect(style == .pill ? 0.36 : 0.27).frame(width: 0, height: 0))
    }
}

/// Стоящая картинка эффекта для карточки.
private struct ChargeEffectArt: View {
    let effect: ChargeEffect
    let color: Color

    var body: some View {
        switch effect {
        case .edge:
            Rectangle().strokeBorder(color, lineWidth: 6).blur(radius: 6)
        case .wave:
            RoundedRectangle(cornerRadius: Radius.tile, style: .continuous).inset(by: 1.5).trim(from: 0.28, to: 0.86)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round)).hudGlow(.strong, color, scale: 0.7)
        case .sparks:
            Canvas { ctx, size in
                for i in 0..<22 {
                    let a = Double(i) * 2.4, r = 6 + Double(i) * 1.7
                    let d = CGFloat(2 + i % 3)
                    let p = CGPoint(x: size.width / 2 + CGFloat(cos(a) * r * 1.5), y: size.height / 2 + CGFloat(sin(a) * r * 0.75))
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x, y: p.y, width: d, height: d)), with: .color(i % 4 == 0 ? .white : color))
                }
            }
            .shadow(color: color, radius: 3)
        case .none:
            Image(systemName: "nosign").font(.system(size: 18, weight: .medium)).foregroundStyle(.white.opacity(0.55))
        }
    }
}
