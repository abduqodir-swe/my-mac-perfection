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
/// перемотка, кнопки и громкость — без пустот.
struct PlayerView: View {
    let model: IslandModel
    static let artwork: CGFloat = 86

    private var player: NowPlaying? { model.player }
    private var notchHeight: CGFloat { model.notch.height }

    var body: some View {
        Group {
            if let info = player?.info {
                HStack(alignment: .top, spacing: Spacing.l) {
                    ArtworkView(info: info, size: Self.artwork, radius: 18)
                        .padding(.top, 4)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .center, spacing: Spacing.s) {
                            MarqueeText(text: info.cleanTitle, font: .system(size: 16, weight: .semibold))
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
                        BottomRow(info: info, player: player,
                                  showDevices: Binding(get: { model.devicesOpen }, set: { model.setDevicesOpen($0) }))
                            .padding(.top, 4)
                        if model.devicesOpen {
                            DeviceList(tint: info.colors.last ?? Palette.accent) { model.setDevicesOpen(false) }
                                .padding(.top, Spacing.s)
                                .transition(.reveal)
                        }
                    }
                    .id(info.trackKey)
                    .transition(.blurReplace)
                }
                .animation(Springs.island, value: info.trackKey)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "music.note").font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(ModuleColor.notch.color)
                    Text("Сейчас ничего не играет").font(Typo.body).foregroundStyle(Palette.textPrimary)
                    Text(player?.unavailableReason ?? "Включите музыку или видео в любом приложении")
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, Spacing.l + 2)
        .padding(.top, notchHeight + 8)
        .padding(.bottom, Spacing.m + 2)
        .onDisappear { model.setDevicesOpen(false) }
        .animation(Springs.island, value: model.devicesOpen)
    }
}

/// Длинное название не обрезается, а медленно уезжает влево и возвращается по кругу:
/// пауза 2.5 с в начале, 30 pt в секунду, края плавно гаснут.
struct MarqueeText: View {
    let text: String
    let font: Font
    @State private var textWidth: CGFloat = 0
    /// Начало отсчёта: прокрутка всегда стартует с начала названия.
    @State private var start = Date()
    static let gap: CGFloat = 36
    static let speed: Double = 30
    static let pause: Double = 2.5

    var body: some View {
        GeometryReader { g in
            let overflow = textWidth > g.size.width + 1
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !overflow)) { ctx in
                let offset = overflow ? Self.offset(elapsed: ctx.date.timeIntervalSince(start), width: textWidth) : 0
                HStack(spacing: Self.gap) {
                    label
                    if overflow { label }
                }
                .offset(x: -offset)
            }
            .frame(width: g.size.width, alignment: .leading)
            .clipped()
            .mask(
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: overflow ? 10 : 0)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: overflow ? 14 : 0)
                })
        }
        .frame(height: 21)
        .background(label.hidden().fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 })
        .onAppear { start = Date() }
        .onChange(of: text) { start = Date() }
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

/// Нижняя строка плеера: кнопки слева, звук справа.
struct BottomRow: View {
    let info: NowPlayingInfo
    let player: NowPlaying?
    @Binding var showDevices: Bool

    var body: some View {
        HStack(spacing: 0) {
            Controls(playing: info.playing) { player?.send($0) }
                .padding(.leading, -8)
            Spacer(minLength: Spacing.s)
            OutputControls(tint: info.colors.last ?? Palette.accent, devicesOpen: showDevices) { showDevices.toggle() }
        }
        .frame(height: 34)
    }
}

/// Звук в плеере: значок динамика выдвигает ползунок громкости (по умолчанию спрятан),
/// рядом — кнопка устройства вывода.
struct OutputControls: View {
    let tint: Color
    let devicesOpen: Bool
    let openDevices: () -> Void
    @State private var expanded = false
    @State private var value: Double = Double(AudioOutput.volume ?? 0)
    @State private var muted = AudioOutput.muted
    @State private var dragging = false
    @State private var hovering = false
    @State private var deviceSymbol = AudioOutput.outputDevices.first { $0.id == AudioOutput.device }?.symbol ?? "hifispeaker.fill"

    var body: some View {
        HStack(spacing: 2) {
            if expanded {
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
                .frame(width: 76, height: 16)
                .padding(.trailing, 4)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .opacity))
            }
            SmallIslandButton(symbol: HUDController.volumeSymbol(value, muted: muted), active: expanded) {
                expanded.toggle()
            }
            .disabled(!AudioOutput.hasVolume)
            .opacity(AudioOutput.hasVolume ? 1 : 0.4)
            SmallIslandButton(symbol: deviceSymbol, active: devicesOpen, action: openDevices)
        }
        .animation(Springs.island, value: expanded)
        .animation(Springs.control, value: hovering || dragging)
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            guard !dragging else { return }
            value = Double(AudioOutput.volume ?? 0)
            muted = AudioOutput.muted
            deviceSymbol = AudioOutput.outputDevices.first { $0.id == AudioOutput.device }?.symbol ?? "hifispeaker.fill"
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

/// Выпадающий список устройств вывода: по строке на устройство, у текущего — галочка.
/// Выбрал — звук переключается сразу, список сворачивается.
struct DeviceList: View {
    let tint: Color
    let close: () -> Void
    @State private var devices = AudioOutput.outputDevices
    @State private var current = AudioOutput.device
    @State private var hovered: AudioDeviceID?
    static let row: CGFloat = 30

    static func height(for count: Int) -> CGFloat { CGFloat(max(count, 1)) * row + 8 }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(devices) { d in
                let on = d.id == current
                Button {
                    AudioOutput.select(d.id)
                    current = d.id
                    Haptics.tap()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { close() }
                } label: {
                    HStack(spacing: Spacing.s) {
                        Image(systemName: d.symbol).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(on ? tint : Palette.textSecondary)
                            .frame(width: 20)
                        Text(d.isBuiltIn ? "Динамики Mac" : d.name).font(Typo.body).lineLimit(1)
                            .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                        Spacer(minLength: Spacing.s)
                        if on {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                                .foregroundStyle(tint)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Self.row)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(hovered == d.id ? 0.08 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(IslandPressStyle())
                .onHover { hovered = $0 ? d.id : (hovered == d.id ? nil : hovered) }
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
        .animation(Springs.control, value: current)
        .animation(Springs.control, value: hovered)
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
    let playing: Bool
    let colors: [Color]
    let barWidth: CGFloat
    let height: CGFloat
    var bars = 4

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: barWidth * 0.8) {
                ForEach(0..<bars, id: \.self) { i in
                    Capsule()
                        .frame(width: barWidth, height: playing ? Self.level(i, t) * height : barWidth)
                }
            }
            .frame(height: height)
            .foregroundStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .animation(Springs.control, value: playing)
        }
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
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .blur(radius: configuration.isPressed ? 1.5 : 0)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Музыка в покое: маленькая обложка слева от выреза, эквалайзер справа.
struct LiveMusicView: View {
    let info: NowPlayingInfo
    let notch: CGSize

    var body: some View {
        HStack(spacing: 0) {
            ArtworkView(info: info, size: 20, radius: 6, glow: false)
                .frame(width: IslandModel.liveSide, alignment: .center)
            Spacer(minLength: notch.width)
            Equalizer(playing: info.playing, colors: info.colors, barWidth: 2.5, height: 13)
                .frame(width: IslandModel.liveSide, alignment: .center)
        }
        .frame(height: notch.height)
    }
}
