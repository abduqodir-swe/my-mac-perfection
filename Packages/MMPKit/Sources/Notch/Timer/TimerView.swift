import Core
import SwiftUI

extension IslandTimer {
    static let tint = Palette.accent
    static let presets: [Int] = [1, 5, 10, 15, 25, 45]

    /// Цвет текущего отсчёта: обычный таймер — акцент, помодоро — цвет этапа.
    var tint: Color { mode == .pomodoro ? phase.tint : Self.tint }
}

extension IslandTimer.Phase {
    var tint: Color {
        switch self {
        case .focus: Color(hex: 0xFF6B5B)
        case .shortBreak: Palette.success
        case .longBreak: Color(hex: 0x4C9DFF)
        }
    }

    var symbol: String {
        switch self {
        case .focus: "brain.head.profile"
        case .shortBreak: "cup.and.saucer.fill"
        case .longBreak: "figure.walk"
        }
    }
}

/// Вкладка «Таймер»: настройка → отсчёт с кольцом → «время вышло».
struct TimerView: View {
    let model: IslandModel

    var body: some View {
        Group {
            if let timer = model.timer {
                switch timer.state {
                case .idle:
                    VStack(spacing: 0) {
                        ModeSwitch(timer: timer)
                        if timer.mode == .pomodoro {
                            PomodoroSetup(timer: timer).transition(.reveal)
                        } else {
                            TimerSetup(timer: timer).transition(.reveal)
                        }
                    }
                    .animation(Springs.island, value: timer.mode)
                case .running, .paused: TimerRunning(timer: timer).transition(.reveal)
                case .finished: TimerFinished(timer: timer).transition(.reveal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Spacing.l + 2)
        .padding(.top, model.notch.height + 4)
        .padding(.bottom, Spacing.m + 2)
        .animation(Springs.island, value: model.timer?.state)
    }
}

/// До запуска: крупное время с −/+ и быстрые варианты.
struct TimerSetup: View {
    let timer: IslandTimer

    var body: some View {
        let minutes = Int(timer.duration / 60)
        VStack(spacing: Spacing.m) {
            HStack(spacing: Spacing.l) {
                IslandButton(symbol: "minus", size: 14) { timer.duration = max(60, timer.duration - 60) }
                Text(IslandTimer.format(timer.duration))
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Palette.textPrimary)
                    .contentTransition(.numericText(value: timer.duration))
                    .frame(minWidth: 130)
                IslandButton(symbol: "plus", size: 14) { timer.duration = min(180 * 60, timer.duration + 60) }
            }
            HStack(spacing: 6) {
                ForEach(IslandTimer.presets, id: \.self) { m in
                    Button { timer.duration = Double(m * 60) } label: {
                        Text("\(m)").font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(m == minutes ? Palette.onAccent : Palette.textSecondary)
                            .frame(width: 34, height: 26)
                            .background(Capsule().fill(m == minutes ? IslandTimer.tint : Color.white.opacity(0.08)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(IslandPressStyle())
                }
                Spacer(minLength: Spacing.s)
                Button("Старт") { timer.start() }.buttonStyle(.primary)
            }
        }
        .animation(Springs.control, value: minutes)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: timer.duration)
    }
}

/// Отсчёт: кольцо прогресса, крупные цифры, пауза / +1 мин / стоп.
struct TimerRunning: View {
    let timer: IslandTimer

    var body: some View {
        let paused = { if case .paused = timer.state { return true }; return false }()
        let pomodoro = timer.mode == .pomodoro
        // Раз в секунду, ровно на смене цифры (чуть после границы секунды до конца);
        // кольцо между тиками едет линейно само — непрерывной перерисовки нет.
        let left = timer.remaining()
        let frac = left - left.rounded(.up) + 0.001
        let anchor = Date().addingTimeInterval(frac > 0 ? frac - 1 : frac)
        TimelineView(.periodic(from: anchor, by: 1)) { ctx in
            HStack(spacing: Spacing.xl) {
                ZStack {
                    TimerLiveRing(timer: timer, date: ctx.date, paused: paused)
                    if pomodoro {
                        Image(systemName: timer.phase.symbol).font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(timer.tint.opacity(paused ? 0.5 : 1))
                    }
                }
                .frame(width: 70, height: 70)
                VStack(alignment: .leading, spacing: 4) {
                    if pomodoro {
                        PhaseCaption(timer: timer)
                    }
                    Text(IslandTimer.format(timer.remaining(at: ctx.date)))
                        .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(paused ? Palette.textSecondary : Palette.textPrimary)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: Int(timer.remaining(at: ctx.date)))
                    HStack(spacing: Spacing.xs) {
                        IslandButton(symbol: paused ? "play.fill" : "pause.fill", size: 15) { timer.toggle() }
                        Button { pomodoro ? timer.skipPhase() : timer.add(60) } label: {
                            Text(pomodoro ? String(localized: "Пропустить") : String(localized: "+1 мин")).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.textPrimary)
                                .padding(.horizontal, 10).frame(height: 28)
                                .background(Capsule().fill(Color.white.opacity(0.1)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(IslandPressStyle())
                        IslandButton(symbol: "stop.fill", size: 13) { timer.stop() }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Кольцо отсчёта: при появлении и смене состояния (пауза, +1 мин, фаза) встаёт на текущий
/// прогресс без анимации, а каждый секундный тик линейно едет к следующей секунде.
private struct TimerLiveRing: View {
    let timer: IslandTimer
    let date: Date
    let paused: Bool
    @State private var shown: Double?

    var body: some View {
        TimerRing(progress: shown ?? timer.progress(at: date), lineWidth: 6, paused: paused, tint: timer.tint, step: 1)
            .onAppear { snap() }
            .onChange(of: timer.state) { snap() }
            .onChange(of: timer.total) { snap() }
            .onChange(of: date) { shown = paused ? timer.progress() : timer.progress(at: date.addingTimeInterval(1)) }
    }

    /// Без анимации — на текущее место.
    private func snap() {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { shown = timer.progress() }
    }
}

/// Кольцо прогресса таймера: заполняется по ходу; на паузе приглушено.
struct TimerRing: View {
    let progress: Double
    let lineWidth: CGFloat
    var paused = false
    var tint: Color = IslandTimer.tint
    /// Длительность линейного хода между обновлениями прогресса.
    var step: Double = 0.2

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(progress, 1)))
                .stroke(tint.opacity(paused ? 0.45 : 1),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: step), value: progress)
        }
    }
}

/// Время вышло: качающийся колокольчик, «+5 мин» и «Готово».
struct TimerFinished: View {
    let timer: IslandTimer
    @State private var ring = 0

    var body: some View {
        let ended = timer.mode == .pomodoro ? timer.finishedPhase : nil
        HStack(spacing: Spacing.l) {
            Image(systemName: ended.map { _ in timer.phase.symbol } ?? "bell.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(ended != nil ? timer.phase.tint : IslandTimer.tint)
                .symbolEffect(.wiggle, options: .repeat(.continuous), value: ring)
                .frame(width: 70)
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(ended.map { $0 == .focus ? String(localized: "Фокус завершён") : String(localized: "Перерыв окончен") } ?? String(localized: "Время вышло"))
                    .font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.textPrimary)
                HStack(spacing: Spacing.s) {
                    if ended != nil {
                        Button(timer.phase == .focus
                               ? String(localized: "Начать фокус · \(timer.minutes(timer.phase)) мин")
                               : String(localized: "Начать \(timer.phase.title.lowercased()) · \(timer.minutes(timer.phase)) мин")) {
                            timer.startPhase()
                        }
                        .buttonStyle(.primary)
                        Button("Стоп") { timer.stop() }.buttonStyle(.secondary)
                    } else {
                        Button("Готово") { timer.acknowledge() }.buttonStyle(.primary)
                        Button("+5 мин") { timer.add(5 * 60) }.buttonStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear { ring += 1 }
    }
}

/// Таймер в покое: кольцо слева от выреза, оставшееся время справа; вышедшее — колокольчик и мигающий 0:00.
struct TimerLiveView: View {
    let timer: IslandTimer
    let notch: CGSize

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let finished = timer.state == .finished
            HStack(spacing: 0) {
                Group {
                    if finished {
                        Image(systemName: "bell.fill").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(timer.tint)
                            .symbolEffect(.wiggle, options: .repeat(.continuous), value: finished)
                    } else {
                        TimerRing(progress: timer.progress(at: ctx.date), lineWidth: 2.5,
                                  paused: { if case .paused = timer.state { return true }; return false }(),
                                  tint: timer.tint)
                            .frame(width: 15, height: 15)
                    }
                }
                .frame(width: IslandModel.timerSide)
                Spacer(minLength: notch.width)
                Text(IslandTimer.format(timer.remaining(at: ctx.date)))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(finished ? timer.tint : Palette.textPrimary)
                    .opacity(finished && Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 0.35 : 1)
                    .contentTransition(.numericText(countsDown: true))
                    .frame(width: IslandModel.timerSide)
            }
            .frame(height: notch.height)
        }
    }
}

/// Переключатель «Таймер · Помодоро» над настройкой.
struct ModeSwitch: View {
    let timer: IslandTimer
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            item(.simple, String(localized: "Таймер"))
            item(.pomodoro, String(localized: "Помодоро"))
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .animation(Springs.control, value: timer.mode)
    }

    private func item(_ m: IslandTimer.Mode, _ title: String) -> some View {
        let on = timer.mode == m
        return Button { timer.mode = m } label: {
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Palette.textPrimary : Palette.textSecondary)
                .padding(.horizontal, 12).frame(height: 22)
                .background {
                    if on { Capsule().fill(Color.white.opacity(0.14)).matchedGeometryEffect(id: "pill", in: pill) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
    }
}

/// «Фокус · 2 из 4» цветом этапа и точки цикла.
struct PhaseCaption: View {
    let timer: IslandTimer

    var body: some View {
        HStack(spacing: Spacing.s) {
            Text(timer.phase.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(timer.tint)
            CycleDots(timer: timer)
        }
    }
}

/// Точки цикла: закрашены пройденные фокусы, текущий фокус — с ободком.
struct CycleDots: View {
    let timer: IslandTimer

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<timer.cycle, id: \.self) { i in
                let done = i < timer.completed
                let current = timer.phase == .focus && i == timer.completed
                Circle()
                    .fill(done ? IslandTimer.Phase.focus.tint : Color.white.opacity(0.15))
                    .overlay(Circle().strokeBorder(current ? IslandTimer.Phase.focus.tint : .clear, lineWidth: 1.5))
                    .frame(width: 7, height: 7)
            }
        }
        .animation(Springs.control, value: timer.completed)
    }
}

/// Помодоро до запуска: этап, точки цикла, крупное время этапа и «Старт».
struct PomodoroSetup: View {
    let timer: IslandTimer

    var body: some View {
        HStack(spacing: Spacing.xl) {
            // Пустое кольцо со значком этапа — то же место, где после «Старт» побежит отсчёт.
            ZStack {
                Circle().stroke(Color.white.opacity(0.14), lineWidth: 5)
                Image(systemName: timer.phase.symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(timer.tint)
            }
            .frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 2) {
                PhaseCaption(timer: timer)
                Text(IslandTimer.format(timer.remaining()))
                    .font(.system(size: 36, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Palette.textPrimary)
            }
            Spacer(minLength: Spacing.s)
            Button("Старт") { timer.startPhase() }.buttonStyle(.primary)
        }
        .padding(.top, Spacing.s)
    }
}
