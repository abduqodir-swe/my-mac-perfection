import AppKit
import Core
import SwiftUI

/// «Два мира»: левая половина — полноцветная живая карточка обложки, неба или таймера,
/// правая — спокойная матовая панель дня и две крупные кнопки действий.
struct SplitHome: View {
    let model: IslandModel

    static let width: CGFloat = 528
    static let band: CGFloat = 132
    static let pad: CGFloat = 14
    static let gap: CGFloat = 10

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: min(max(width, m.notch.width + 260), 570), height: m.notch.height + band)
    }

    @State private var appeared = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        let _ = model.tick
        let s = Self.size(model)
        let focus = SimpleHomeFocus.resolve(model)
        let colW = (s.width - 2 * Self.pad - Self.gap) / 2
        let bodyH = Self.band - 22

        HStack(alignment: .top, spacing: Self.gap) {
            leftPoster(focus)
                .frame(width: colW, height: bodyH)
                .opacity(appeared ? 1 : 0)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.94)
                .animation(HomeAnim.spring(0.45, 0.78, delay: 0.03), value: appeared)

            VStack(spacing: Self.gap) {
                dayCard
                    .frame(height: bodyH - 36 - Self.gap)
                HStack(spacing: 8) {
                    SimpleTimerToggle(model: model, layout: .wide)
                    SimpleAwakeToggle(model: model, layout: .wide)
                }
                .frame(height: 36)
            }
            .frame(width: colW, height: bodyH)
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared || reduceMotion ? 1 : 0.95)
            .animation(HomeAnim.spring(0.45, 0.78, delay: 0.07), value: appeared)
        }
        .padding(.horizontal, Self.pad)
        .padding(.top, model.notch.height + 8)
        .padding(.bottom, Self.pad)
        .frame(width: s.width, height: s.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            model.hub?.weather.refreshIfStale()
            appeared = false
            withAnimation { appeared = true }
        }
    }

    // MARK: Левая полноцветная карточка

    @ViewBuilder private func leftPoster(_ focus: SimpleHomeFocus) -> some View {
        switch focus {
        case .music(let player, let info):
            musicPoster(player, info)
        case .timer(let timer):
            timerPoster(timer)
        case .calm:
            weatherPoster
        }
    }

    private func musicPoster(_ player: NowPlaying, _ info: NowPlayingInfo) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let accent = SimpleHomeData.accent(for: info)
        let eqColors = info.palette.isEmpty ? [accent] : info.palette.map { Color(nsColor: $0) }
        return ZStack {
            if let img = info.artwork {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: 14)
                    .scaleEffect(1.16)
                    .overlay(
                        LinearGradient(
                            colors: [Color.black.opacity(0.46), Color.black.opacity(0.24), Color.black.opacity(0.62)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            } else {
                LinearGradient(
                    colors: [Color(hex: 0x4A251B), Color(hex: 0x1A1112)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        MarqueeText(text: info.cleanTitle, font: .system(size: 14, weight: .semibold), running: info.playing)
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                            .frame(height: 18)
                        Text(info.artist.isEmpty ? info.appName : info.artist)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Equalizer(playing: info.playing, colors: eqColors, barWidth: 2, height: 12, bars: 4)
                        .padding(.top, 3)
                }

                Spacer(minLength: 6)

                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        SimpleTransportButton(symbol: "backward.fill", size: 26, iconSize: 11) { player.send(.previous) }
                        SimpleTransportButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 26, iconSize: 11, solid: true) {
                            player.send(.toggle)
                        }
                        SimpleTransportButton(symbol: "forward.fill", size: 26, iconSize: 11) { player.send(.next) }
                    }
                    .padding(3)
                    .background(Capsule().fill(Color.black.opacity(0.42)))

                    Spacer(minLength: 0)

                    if info.duration != nil {
                        SimpleElapsedText(info: info)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Capsule().fill(Color.black.opacity(0.36)))
                    }
                }
            }
            .padding(12)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .contentShape(shape)
        .onTapGesture { model.switchTab(.player) }
    }

    private func timerPoster(_ t: IslandTimer) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return SimpleTimerCountdown(timer: t) { remaining, running in
            ZStack {
                LinearGradient(
                    colors: [t.tint.opacity(0.36), Color(hex: 0xFF5A4F).opacity(0.18)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(t.mode == .pomodoro ? String(localized: "Помодоро · \(t.phase.title)") : String(localized: "Таймер"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        Spacer()
                        Image(systemName: "timer")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(t.tint)
                    }
                    Spacer(minLength: 2)
                    Text(t.state == .finished ? String(localized: "Время вышло") : IslandTimer.format(remaining))
                        .font(.system(size: t.state == .finished ? 20 : 32, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(countsDown: true))
                    Spacer(minLength: 4)
                    HStack(spacing: 6) {
                        Button {
                            if t.state == .finished { t.stop() } else { t.toggle() }
                            Haptics.tap()
                        } label: {
                            Text(t.state == .finished ? String(localized: "Готово") : (running ? String(localized: "Пауза") : String(localized: "Старт")))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .frame(height: 26)
                                .background(Capsule().fill(Color.white))
                        }
                        .buttonStyle(IslandPressStyle())

                        Button {
                            t.stop()
                            Haptics.tap()
                        } label: {
                            Text("Сброс")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(Capsule().fill(Color.black.opacity(0.32)))
                        }
                        .buttonStyle(IslandPressStyle())
                    }
                }
                .padding(12)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(t.tint.opacity(0.36), lineWidth: 1))
            .contentShape(shape)
            .onTapGesture { model.switchTab(.timer) }
        }
    }

    private var weatherPoster: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let data = model.hub?.weather.data
        let now = Date()
        let sky = data.map { Sky(code: $0.code) } ?? .clear
        let isDay = data?.isDay(at: now) ?? true
        return ZStack {
            if reduceMotion {
                LinearGradient(colors: sky.colors(day: isDay), startPoint: .top, endPoint: .bottom)
            } else {
                SkyView(sky: sky, day: isDay)
            }
            LinearGradient(colors: [Color.black.opacity(0.1), Color.black.opacity(0.32)], startPoint: .top, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(model.hub?.weather.place?.name ?? String(localized: "Погода"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: sky.symbol(day: isDay))
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 15))
                }
                Spacer(minLength: 4)
                if let d = data {
                    Text(WeatherUnits.deg(d.temp))
                        .font(.system(size: 36, weight: .light).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(SimpleHomeData.weatherSubtitle(d, now: now))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.white.opacity(0.8))
                    Text(String(localized: "Погода загружается"))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(13)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .contentShape(shape)
        .onTapGesture { model.openWidget(BuiltinWidget.weather.rawValue, anchor: .leading) }
    }

    // MARK: Правая карточка дня

    private var dayCard: some View {
        let now = Date()
        let event = SimpleHomeData.nextEvent(model, now: now)
        let weather = model.hub?.weather.data
        return Button {
            model.switchTab(.calendar)
            Haptics.tap()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(SimpleHomeData.dateLabel(now: now, short: true))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                    Spacer()
                    if let d = weather {
                        Text(WeatherUnits.deg(d.temp))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.textPrimary.opacity(0.9))
                    }
                }
                Spacer(minLength: 4)
                if let e = event {
                    HStack(spacing: 8) {
                        Capsule()
                            .fill(Color(nsColor: e.color))
                            .frame(width: 3, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Palette.textPrimary)
                                .lineLimit(1)
                            Text(SimpleHomeData.eventRange(e))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Palette.textSecondary)
                                .lineLimit(1)
                        }
                    }
                } else {
                    Text("Сегодня встреч нет")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary.opacity(0.88))
                        .lineLimit(1)
                    Text("Свободный день")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .simpleTile(radius: 15, interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
    }
}
