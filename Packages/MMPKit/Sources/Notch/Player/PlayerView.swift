import AppKit
import CoreAudio
import Core
import SwiftUI

/// Цвета трека для SwiftUI: обложка или, без неё, цвет модуля.
extension NowPlayingInfo {
    var colors: [Color] {
        palette.count == 2 ? palette.map(Color.init(nsColor:)) : [ModuleColor.notch.color, Palette.accent]
    }

    /// Значок приложения-источника — запасная «обложка» (Firefox, например, обложку не отдаёт).
    var appIcon: NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// Ключ трека: смена — новая анимация обложки.
    var trackKey: String { title + "\u{1F}" + artist }

    var appName: String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
    }

    /// Название без мусора видеосайтов: повтор исполнителя в начале, «(Official Music Video)»,
    /// «[Copyright Free]», «No.158» и подобное.
    var cleanTitle: String {
        var t = title
        if !artist.isEmpty {
            for sep in [" - ", " – ", " — "] where t.lowercased().hasPrefix(artist.lowercased() + sep) {
                t = String(t.dropFirst(artist.count + sep.count))
            }
        }
        let junk = #"(?i)\s*[\(\[][^\)\]]*(official|video|audio|lyric|lyrics|clip|copyright|visualizer|hd|4k|mv|премьера|клип)[^\)\]]*[\)\]]"#
        t = t.replacingOccurrences(of: junk, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s*No\.\s*\d+\s*$"#, with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? title : t
    }
}

/// Развёрнутый плеер в две колонки: крупная обложка слева, справа название, исполнитель,
/// перемотка, кнопки и звук. Кнопка устройства переворачивает остров карточкой:
/// на обороте — экран «Выход звука».
struct PlayerView: View {
    let model: IslandModel
    static let artwork: CGFloat = 86

    private var player: NowPlaying? { model.player }
    private var notchHeight: CGFloat { model.notch.height }

    var body: some View {
        let tint = player?.info?.colors.last ?? Palette.accent
        FlipView(angle: model.devicesOpen ? 180 : 0) {
            front
        } back: {
            SoundPanel(tint: tint, notch: model.notch) { model.setDevicesOpen(false) }
        }
        .animation(Self.flipAnimation, value: model.devicesOpen)
        .onDisappear { model.setDevicesOpen(false) }
    }

    static var flipAnimation: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.15) : .spring(response: 0.55, dampingFraction: 0.78)
    }

    private var front: some View {
        Group {
            if let info = player?.info {
                HStack(alignment: .center, spacing: Spacing.l) {
                    ArtworkView(info: info, size: Self.artwork, radius: 18)
                        .offset(x: model.nudge)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .center, spacing: Spacing.s) {
                            MarqueeText(text: info.cleanTitle, font: .system(size: 16, weight: .semibold), running: info.playing)
                                .foregroundStyle(Palette.textPrimary)
                            Equalizer(playing: info.playing, colors: info.colors, barWidth: 3, height: 18)
                        }
                        Text(info.artist.isEmpty ? (info.album.isEmpty ? info.appName : info.album) : info.artist)
                            .font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                            .padding(.top, 2)
                        Group {
                            if info.duration ?? 0 > 0 {
                                Scrubber(info: info) { player?.seek(to: $0) }
                            } else {
                                // Источник не отдаёт длительность (Firefox) — вместо пустой полосы откуда звук.
                                HStack(spacing: 6) {
                                    if let icon = info.appIcon {
                                        Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                                    }
                                    Text(info.appName).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                                    Spacer(minLength: 0)
                                }
                                .frame(height: 16)
                            }
                        }
                        .padding(.top, Spacing.s)
                        BottomRow(info: info, player: player) { model.setDevicesOpen(true) }
                            .padding(.top, 4)
                    }
                    .id(info.trackKey)
                    .transition(.blurReplace)
                }
                .animation(Springs.island, value: info.trackKey)
            } else {
                // Пусто — одна строка; причина — только если плеер недоступен.
                VStack(spacing: 6) {
                    Image(systemName: "music.note").font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(ModuleColor.notch.color)
                    Text("Ничего не играет").font(Typo.body).foregroundStyle(Palette.textSecondary)
                    if let reason = player?.unavailableReason {
                        Text(reason).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, Spacing.l + 2)
        .padding(.top, notchHeight + 8)
        .padding(.bottom, Spacing.m + 2)
    }
}

/// Переворот карточкой вокруг горизонтальной оси. Сторона выбирается по текущему (анимируемому) углу:
/// до 90° видна лицевая, после — оборотная, развёрнутая на 180°, чтобы читалась нормально.
struct FlipView<Front: View, Back: View>: View, Animatable {
    var angle: Double
    @ViewBuilder let front: Front
    @ViewBuilder let back: Back

    init(angle: Double, @ViewBuilder front: () -> Front, @ViewBuilder back: () -> Back) {
        self.angle = angle
        self.front = front()
        self.back = back()
    }

    nonisolated var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let showBack = angle >= 90
        ZStack {
            front
                .opacity(showBack ? 0 : 1)
                .allowsHitTesting(!showBack)
            back
                .rotation3DEffect(.degrees(180), axis: (x: 1, y: 0, z: 0))
                .opacity(showBack ? 1 : 0)
                .allowsHitTesting(showBack)
        }
        // Чем ближе к ребру, тем сильнее затемнение — у карточки появляется объём.
        .brightness(-0.35 * sin(angle * .pi / 180))
        .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
    }
}

/// Оборот острова: «Выход звука». Сверху слева от выреза — «‹ Выход звука», по центру плитки
/// устройств (кольцо цвета обложки у текущего перелетает к выбранному), внизу громкость во всю ширину.
struct SoundPanel: View {
    let tint: Color
    let notch: CGSize
    let back: () -> Void
    @State private var devices = AudioOutput.outputDevices
    @State private var current = AudioOutput.device
    @Namespace private var ring

    var body: some View {
        VStack(spacing: 0) {
            // Под вырезом камеры: возврат и заголовок (в полосе рядом с вырезом заголовок не помещается).
            HStack(spacing: 2) {
                Button(action: back) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                        Text("Выход звука").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(Palette.textPrimary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(IslandPressStyle())
                Spacer(minLength: 0)
            }
            .frame(height: 20)
            .padding(.top, notch.height + 2)

            GeometryReader { g in
                let count = max(devices.count, 1)
                let tile = min(124, g.size.width / CGFloat(count))
                HStack(spacing: 0) {
                    ForEach(devices) { d in
                        DeviceTile(device: d, selected: d.id == current, tint: tint, ring: ring)
                            .frame(width: tile)
                            .onTapGesture { choose(d) }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: 62)
            .padding(.top, 2)

            Spacer(minLength: 2)
            VolumeSlider(tint: tint, wide: true)
                .frame(height: 28)
        }
        .padding(.horizontal, Spacing.l + 2)
        .padding(.bottom, Spacing.m + 2)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            devices = AudioOutput.outputDevices
            current = AudioOutput.device
        }
    }

    private func choose(_ d: AudioOutput.Device) {
        guard d.id != current else { back(); return }
        AudioOutput.select(d.id)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { current = d.id }
        Haptics.tap()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { back() }
    }
}

/// Плитка устройства: круг со значком и подпись под ним; у выбранного — кольцо и заливка цветом обложки.
struct DeviceTile: View {
    let device: AudioOutput.Device
    let selected: Bool
    let tint: Color
    let ring: Namespace.ID
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().fill(selected ? tint.opacity(0.28) : Color.white.opacity(hovering ? 0.13 : 0.08))
                if selected {
                    Circle().strokeBorder(tint, lineWidth: 2)
                        .matchedGeometryEffect(id: "ring", in: ring)
                }
                Image(systemName: device.symbol).font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
            }
            .frame(width: 42, height: 42)
            .scaleEffect(hovering ? 1.06 : 1)
            Text(device.shortName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

/// Длинное название не обрезается, а медленно уезжает влево и возвращается по кругу:
/// пауза 2.5 с в начале, 30 pt в секунду. Пока не играет — стоит в начале, обрезано справа мягким краем;
/// левый край гаснет только во время прокрутки, чтобы первая буква не пряталась.
struct MarqueeText: View {
    let text: String
    let font: Font
    /// Прокручивать ли сейчас (на паузе название стоит с начала).
    var running = true
    @State private var textWidth: CGFloat = 0
    /// Начало отсчёта: прокрутка всегда стартует с начала названия.
    @State private var start = Date()
    static let gap: CGFloat = 36
    static let speed: Double = 30
    static let pause: Double = 2.5

    var body: some View {
        GeometryReader { g in
            let overflow = textWidth > g.size.width + 1
            let scrolling = overflow && running
            // Во время прокрутки 60 кадров в секунду, в паузе в начале круга — ни одного.
            TimelineView(MarqueeSchedule(start: start, cycle: Self.pause + Double(textWidth + Self.gap) / Self.speed,
                                         pause: Self.pause, active: scrolling)) { ctx in
                let offset = scrolling ? Self.offset(elapsed: ctx.date.timeIntervalSince(start), width: textWidth) : 0
                HStack(spacing: Self.gap) {
                    label
                    if scrolling { label }
                }
                .offset(x: -offset)
                .frame(width: g.size.width, alignment: .leading)
                .clipped()
                .mask(
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: offset > 0 ? 10 : 0)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: overflow ? 18 : 0)
                    })
            }
        }
        .frame(height: 21)
        .background(label.hidden().fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 })
        .onAppear { start = Date() }
        .onChange(of: text) { start = Date() }
        .onChange(of: running) { start = Date() }
    }

    private var label: some View {
        Text(text).font(font).lineLimit(1).fixedSize()
    }

    static func offset(elapsed: Double, width: CGFloat) -> CGFloat {
        let distance = Double(width + gap)
        let cycle = pause + distance / speed
        let t = max(elapsed, 0).truncatingRemainder(dividingBy: cycle)
        return t < pause ? 0 : CGFloat((t - pause) * speed)
    }
}

/// Кадры бегущей строки: во время прокрутки 60 в секунду (в редком режиме — раз в секунду), в паузе — один кадр в её конце.
nonisolated struct MarqueeSchedule: TimelineSchedule {
    let start: Date
    let cycle: Double
    let pause: Double
    let active: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(date: startDate, schedule: self, step: mode == .lowFrequency ? 1 : 1.0 / 60)
    }

    nonisolated struct Entries: Sequence, IteratorProtocol {
        var date: Date?
        let schedule: MarqueeSchedule
        let step: Double

        mutating func next() -> Date? {
            guard let d = date else { return nil }
            let s = schedule
            guard s.active, s.cycle > s.pause else {
                date = nil
                return d
            }
            let elapsed = d.timeIntervalSince(s.start)
            if elapsed < 0 {
                date = s.start.addingTimeInterval(s.pause)
                return d
            }
            let rest = s.pause - elapsed.truncatingRemainder(dividingBy: s.cycle)
            date = d.addingTimeInterval(rest > 0.001 ? rest : step)
            return d
        }
    }
}

/// Нижняя строка плеера: слева перемешивание и повтор, по центру ◀◀ ❚❚ ▶▶, справа звук.
/// Динамик меняет всю строку на полосу громкости (повторный клик возвращает кнопки).
struct BottomRow: View {
    let info: NowPlayingInfo
    let player: NowPlaying?
    let openDevices: () -> Void
    @State private var volume = false

    var body: some View {
        let tint = info.colors.last ?? Palette.accent
        ZStack {
            if volume {
                HStack(spacing: Spacing.s) {
                    VolumeSlider(tint: tint, wide: true)
                    SmallIslandButton(symbol: "speaker.wave.2.fill", active: true) { volume = false }
                }
                .transition(.reveal)
            } else {
                ZStack {
                    Controls(playing: info.playing) { player?.send($0) }
                    HStack(spacing: 2) {
                        // Источник без повтора и перемешивания (браузеры) — кнопок нет совсем.
                        if info.shuffleMode != nil {
                            ModeButton(symbol: "shuffle", on: info.shuffleMode != 1,
                                       supported: true, tint: tint) { player?.toggleShuffle() }
                        }
                        if info.repeatMode != nil {
                            ModeButton(symbol: info.repeatMode == 2 ? "repeat.1" : "repeat", on: info.repeatMode != 1,
                                       supported: true, tint: tint) { player?.cycleRepeat() }
                        }
                        Spacer(minLength: 0)
                        OutputControls(openDevices: openDevices) { volume = true }
                    }
                }
                .transition(.reveal)
            }
        }
        .frame(height: 34)
        .animation(Springs.island, value: volume)
    }
}

/// Кнопка режима (перемешивание, повтор): включённая — цветом обложки с подложкой;
/// если источник не поддерживает (браузер), приглушена и не нажимается.
struct ModeButton: View {
    let symbol: String
    let on: Bool
    let supported: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? tint : Palette.textSecondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(on ? tint.opacity(0.18) : Color.white.opacity(hovering && supported ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!supported)
        .opacity(supported ? 1 : 0.3)
        .help(supported ? "" : String(localized: "Источник не поддерживает"))
        .onHover { hovering = $0 }
        .animation(Springs.control, value: on)
        .animation(Springs.control, value: hovering)
    }
}

/// Звук в плеере: динамик (открывает полосу громкости) и устройство вывода (переворачивает остров
/// на «Выход звука»).
struct OutputControls: View {
    let openDevices: () -> Void
    let openVolume: () -> Void
    @State private var deviceSymbol = AudioOutput.currentSymbol

    var body: some View {
        HStack(spacing: 0) {
            SmallIslandButton(symbol: "speaker.wave.2", active: false, action: openVolume)
                .disabled(!AudioOutput.hasVolume)
                .opacity(AudioOutput.hasVolume ? 1 : 0.4)
            SmallIslandButton(symbol: deviceSymbol, active: false, action: openDevices)
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            deviceSymbol = AudioOutput.currentSymbol
        }
    }
}

/// Полоса громкости: тянется мышью, подтягивает значение с устройства раз в полсекунды
/// (видно и изменения с клавиш). Широкая — со значками тише/громче по краям.
struct VolumeSlider: View {
    let tint: Color
    let wide: Bool
    @State private var value: Double = Double(AudioOutput.volume ?? 0)
    @State private var muted = AudioOutput.muted
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Spacing.s) {
            if wide {
                Image(systemName: HUDController.volumeSymbol(value, muted: muted))
                    .font(.system(size: 13, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 22)
                    .onTapGesture { AudioOutput.setMuted(!muted); muted = AudioOutput.muted }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(muted ? Palette.textSecondary : tint)
                        .frame(width: max(g.size.width * value, 4))
                }
                .frame(height: hovering || dragging ? 7 : 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        dragging = true
                        value = min(max(v.location.x / g.size.width, 0), 1)
                        if muted { AudioOutput.setMuted(false); muted = false }
                        AudioOutput.setVolume(Float(value))
                    }
                    .onEnded { _ in dragging = false })
                .onHover { hovering = $0 }
            }
            .frame(width: wide ? nil : 76, height: 16)
            if wide {
                Text("\(Int((muted ? 0 : value) * 100))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 38, alignment: .trailing)
                    .contentTransition(.numericText())
            }
        }
        .animation(Springs.control, value: hovering || dragging)
        .opacity(AudioOutput.hasVolume ? 1 : 0.4)
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            guard !dragging else { return }
            value = Double(AudioOutput.volume ?? 0)
            muted = AudioOutput.muted
        }
    }
}

/// Маленькая круглая кнопка нижней строки: значок, подложка под курсором и когда включена.
struct SmallIslandButton: View {
    let symbol: String
    let active: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(active ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(active ? 0.16 : (hovering ? 0.1 : 0))))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
        .animation(Springs.control, value: active)
    }
}

/// Обложка с мягким свечением своих же цветов; на паузе уменьшается и темнеет.
/// Новый трек: старая обложка сжимается в полоску, новая проявляется из размытия.
struct ArtworkView: View {
    let info: NowPlayingInfo
    let size: CGFloat
    let radius: CGFloat
    var glow = true

    var body: some View {
        ZStack {
            if glow, let art = info.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .blur(radius: size * 0.28)
                    .scaleEffect(1.3)
                    .opacity(info.playing ? 0.5 : 0.2)
            }
            tile
                .id(info.trackKey)
                .transition(.artworkSwap)
        }
        .frame(width: size, height: size)
        .scaleEffect(info.playing ? 1 : 0.86)
        .animation(Springs.island, value: info.playing)
    }

    @ViewBuilder private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if let art = info.artwork {
            Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(shape)
                .overlay(shape.fill(.black.opacity(info.playing ? 0 : 0.3)))
                .overlay(shape.strokeBorder(.white.opacity(0.08)))
        } else {
            ZStack {
                shape.fill(LinearGradient(colors: info.colors.map { $0.opacity(0.35) },
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                if let icon = info.appIcon {
                    Image(nsImage: icon).resizable().frame(width: size * 0.62, height: size * 0.62)
                } else {
                    Image(systemName: "music.note").font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .overlay(shape.strokeBorder(.white.opacity(0.08)))
        }
    }
}

extension AnyTransition {
    static var artworkSwap: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: SwapModifier(scale: 0.55, blur: 12, opacity: 0),
                                 identity: SwapModifier(scale: 1, blur: 0, opacity: 1))
                .animation(.spring(response: 0.42, dampingFraction: 0.66).delay(0.12)),
            removal: .modifier(active: SwapModifier(scale: 1, blur: 10, opacity: 0, squeeze: 0.12),
                               identity: SwapModifier(scale: 1, blur: 0, opacity: 1))
                .animation(.easeIn(duration: 0.18)))
    }
}

struct SwapModifier: ViewModifier {
    let scale: CGFloat
    let blur: CGFloat
    let opacity: Double
    var squeeze: CGFloat = 1
    func body(content: Content) -> some View {
        content.scaleEffect(x: scale * squeeze, y: scale).blur(radius: blur).opacity(opacity)
    }
}

/// Эквалайзер: полоски дышат, пока играет; на паузе ложатся точками. Цвета — с краёв обложки.
struct Equalizer: View {
    @Environment(\.islandQuiet) private var quiet
    let playing: Bool
    let colors: [Color]
    let barWidth: CGFloat
    let height: CGFloat
    var bars = 4

    var body: some View {
        // Пока играет музыка, полоски прыгают без перерыва: их двигает Core Animation (живые уровни — общий
        // таймер на все острова), SwiftUI кадров не считает.
        let width = CGFloat(bars) * barWidth + CGFloat(bars - 1) * barWidth * 0.8
        EqualizerBars(playing: playing && !quiet, colors: colors, barWidth: barWidth, height: height, bars: bars)
            .frame(width: width, height: height)
    }

    /// Высота полоски: сумма двух синусоид с разными частотами — без повторяющегося рисунка.
    static func level(_ i: Int, _ t: Double) -> CGFloat {
        let f1 = [3.1, 4.3, 2.7, 3.7, 4.9][i % 5], f2 = [7.3, 5.9, 8.1, 6.7, 9.2][i % 5]
        let v = 0.55 + 0.3 * sin(t * f1 + Double(i) * 1.3) + 0.15 * sin(t * f2 + Double(i) * 0.7)
        return CGFloat(min(max(v, 0.18), 1))
    }
}

/// Полоса перемотки: время слева и справа, тянется пальцем.
struct Scrubber: View {
    let info: NowPlayingInfo
    let seek: (Double) -> Void
    @State private var dragValue: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let duration = info.duration ?? 0
            let pos = dragValue ?? info.position(at: ctx.date) ?? 0
            let progress = duration > 0 ? min(max(pos / duration, 0), 1) : 0
            HStack(spacing: Spacing.s) {
                Text(Self.time(pos)).frame(width: 34, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule()
                            .fill(LinearGradient(colors: info.colors, startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(g.size.width * progress, 4))
                    }
                    .frame(height: hovering || dragValue != nil ? 7 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard duration > 0 else { return }
                            dragValue = min(max(v.location.x / g.size.width, 0), 1) * duration
                        }
                        .onEnded { _ in
                            if let d = dragValue { seek(d) }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dragValue = nil }
                        })
                    .onHover { hovering = $0 }
                    .animation(Springs.control, value: hovering)
                }
                .frame(height: 16)
                Text(duration > 0 ? Self.time(duration) : "–:––").frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(Palette.textSecondary)
            .opacity(duration > 0 ? 1 : 0.5)
        }
    }

    static func time(_ s: Double) -> String {
        let t = Int(max(s, 0).rounded(.down))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }
}

struct Controls: View {
    let playing: Bool
    let send: (NowPlaying.Command) -> Void

    var body: some View {
        HStack(spacing: Spacing.xs) {
            IslandButton(symbol: "backward.fill", size: 14) { send(.previous) }
            IslandButton(symbol: playing ? "pause.fill" : "play.fill", size: 20) { send(.toggle) }
            IslandButton(symbol: "forward.fill", size: 14) { send(.next) }
        }
    }
}

/// Кнопка на острове: подложка проявляется под курсором, нажатие сжимает и чуть размывает.
struct IslandButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.13 : 0)).scaleEffect(hovering ? 1 : 0.8))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(Springs.control, value: hovering)
    }
}

struct IslandPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Музыка в покое: маленькая обложка слева от выреза, эквалайзер справа.
struct LiveMusicView: View {
    let info: NowPlayingInfo
    let notch: CGSize
    var nudge: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            ArtworkView(info: info, size: 20, radius: 6, glow: false)
                .offset(x: nudge * 0.6)
                .frame(width: IslandModel.liveSide, alignment: .center)
            Spacer(minLength: notch.width)
            Equalizer(playing: info.playing, colors: info.colors, barWidth: 2.5, height: 13)
                .frame(width: IslandModel.liveSide, alignment: .center)
        }
        .frame(height: notch.height)
    }
}
