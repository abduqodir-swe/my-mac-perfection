import AppKit
import Core
import SwiftUI

/// «Пульт»: тактильные плитки как в Пункте управления.
/// Слева — главный живой блок (музыка, таймер или погода), справа — день со встречей и три быстрых тумблера.
struct PadHome: View {
    let model: IslandModel

    static let width: CGFloat = 536
    static let band: CGFloat = 136
    static let pad: CGFloat = 14
    static let gap: CGFloat = 10

    static func size(_ m: IslandModel) -> CGSize {
        CGSize(width: min(max(width, m.notch.width + 260), 580), height: m.notch.height + band)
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
            leftTile(focus)
                .frame(width: colW, height: bodyH)
                .opacity(appeared ? 1 : 0)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.94)
                .animation(HomeAnim.spring(0.45, 0.78, delay: 0.03), value: appeared)

            VStack(spacing: Self.gap) {
                todayTile(showWeather: {
                    if case .calm = focus { return false }
                    return true
                }())
                .frame(height: 54)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : -6)
                .animation(HomeAnim.spring(0.45, 0.78, delay: 0.06), value: appeared)

                HStack(spacing: 8) {
                    SimpleTimerToggle(model: model, layout: .tile)
                    SimpleAwakeToggle(model: model, layout: .tile)
                    SimpleMicToggle(model: model, layout: .tile)
                }
                .frame(height: bodyH - 54 - Self.gap)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 6)
                .animation(HomeAnim.spring(0.45, 0.78, delay: 0.09), value: appeared)
            }
            .frame(width: colW, height: bodyH)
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

    // MARK: Левая плитка (фокус)

    @ViewBuilder private func leftTile(_ focus: SimpleHomeFocus) -> some View {
        switch focus {
        case .music(let player, let info):
            musicTile(player, info)
        case .timer(let timer):
            timerTile(timer)
        case .calm:
            weatherTile
        }
    }

    private func musicTile(_ player: NowPlaying, _ info: NowPlayingInfo) -> some View {
        let accent = SimpleHomeData.accent(for: info)
        let eqColors = info.palette.isEmpty ? [accent] : info.palette.map { Color(nsColor: $0) }
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                ArtworkView(info: info, size: 46, radius: 12)
                    .frame(width: 46, height: 46)
                    .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        MarqueeText(text: info.cleanTitle, font: .system(size: 13, weight: .semibold), running: info.playing)
                            .foregroundStyle(Palette.textPrimary)
                            .frame(height: 17)
                        Equalizer(playing: info.playing, colors: eqColors, barWidth: 2, height: 11, bars: 4)
                    }
                    Text(info.artist.isEmpty ? info.appName : info.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SimpleTransportButton(symbol: AudioOutput.currentSymbol, size: 26, iconSize: 11) {
                    model.switchTab(.player)
                    model.setDevicesOpen(true)
                }
                .help(String(localized: "Выход звука"))
            }
            .contentShape(Rectangle())
            .onTapGesture { model.switchTab(.player) }

            Spacer(minLength: 4)

            SimpleScrubber(info: info, tint: accent) { player.seek(to: $0) }

            HStack(spacing: 12) {
                SimpleTransportButton(symbol: "backward.fill", size: 28, iconSize: 12) { player.send(.previous) }
                SimpleTransportButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 30, iconSize: 13, solid: true) {
                    player.send(.toggle)
                }
                SimpleTransportButton(symbol: "forward.fill", size: 28, iconSize: 12) { player.send(.next) }
            }
            .padding(.top, 2)
        }
        .padding(12)
        .simpleTile(radius: 18)
    }

    private func timerTile(_ t: IslandTimer) -> some View {
        SimpleTimerCountdown(timer: t) { remaining, running in
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(t.mode == .pomodoro ? String(localized: "Помодоро") : String(localized: "Таймер"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.tint)
                    Spacer()
                    Text(t.mode == .pomodoro ? t.phase.title : (running ? String(localized: "Идёт") : String(localized: "Пауза")))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 2)
                Text(t.state == .finished ? String(localized: "Время вышло") : IslandTimer.format(remaining))
                    .font(.system(size: t.state == .finished ? 20 : 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Palette.textPrimary)
                    .contentTransition(.numericText(countsDown: true))
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    Button {
                        if t.state == .finished { t.stop() } else { t.toggle() }
                        Haptics.tap()
                    } label: {
                        Text(t.state == .finished ? String(localized: "Готово") : (running ? String(localized: "Пауза") : String(localized: "Продолжить")))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x231600))
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(Capsule().fill(Palette.accent))
                    }
                    .buttonStyle(IslandPressStyle())

                    Button {
                        t.stop()
                        Haptics.tap()
                    } label: {
                        Text("Стоп")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.textPrimary.opacity(0.85))
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Capsule().fill(Color.white.opacity(0.11)))
                    }
                    .buttonStyle(IslandPressStyle())
                }
            }
            .padding(12)
            .simpleTile(radius: 18)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onTapGesture { model.switchTab(.timer) }
        }
    }

    private var weatherTile: some View {
        let data = model.hub?.weather.data
        let now = Date()
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(model.hub?.weather.place?.name ?? String(localized: "Погода"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(hex: 0x60A5FA))
                    .lineLimit(1)
                Spacer()
                if let d = data {
                    Image(systemName: Sky(code: d.code).symbol(day: d.isDay(at: now)))
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 16))
                } else {
                    Image(systemName: "cloud.sun.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 16))
                }
            }
            Spacer(minLength: 4)
            if let d = data {
                Text(WeatherUnits.deg(d.temp))
                    .font(.system(size: 34, weight: .light).monospacedDigit())
                    .foregroundStyle(Palette.textPrimary)
                Text(SimpleHomeData.weatherSubtitle(d, now: now))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .padding(.top, 2)
            } else {
                Text("—")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Palette.textSecondary)
                Text(String(localized: "Погода загружается"))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(13)
        .simpleTile(radius: 18, interactive: true)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture { model.openWidget(BuiltinWidget.weather.rawValue, anchor: .leading) }
    }

    // MARK: Правая верхняя плитка (сегодня)

    private func todayTile(showWeather: Bool) -> some View {
        let now = Date()
        let event = SimpleHomeData.nextEvent(model, now: now)
        let weather = model.hub?.weather.data
        return Button {
            model.switchTab(.calendar)
            Haptics.tap()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(SimpleHomeData.dateLabel(now: now))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                    if let e = event {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color(nsColor: e.color))
                                .frame(width: 6, height: 6)
                            Text("\(SimpleHomeData.eventTime(e, now: now)) \(e.title)")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.textSecondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text("Сегодня встреч нет")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if showWeather, let d = weather {
                    HStack(spacing: 4) {
                        Image(systemName: Sky(code: d.code).symbol(day: d.isDay(at: now)))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 14))
                        Text(WeatherUnits.deg(d.temp))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.textPrimary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simpleTile(radius: 15, interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
    }
}
