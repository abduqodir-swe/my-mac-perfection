import Core
import SwiftUI

extension IslandTimer {
    static let tint = Palette.accent
    static let presets: [Int] = [1, 5, 10, 15, 25, 45]
}

/// Вкладка «Таймер»: настройка → отсчёт с кольцом → «время вышло».
struct TimerView: View {
    let model: IslandModel

    var body: some View {
        Group {
            if let timer = model.timer {
                switch timer.state {
                case .idle: TimerSetup(timer: timer).transition(.reveal)
                case .running, .paused: TimerRunning(timer: timer).transition(.reveal)
                case .finished: TimerFinished(timer: timer).transition(.reveal)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Spacing.l + 2)
        .padding(.top, model.notch.height + 8)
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
        TimelineView(.periodic(from: .now, by: 0.2)) { ctx in
            HStack(spacing: Spacing.xl) {
                TimerRing(progress: timer.progress(at: ctx.date), lineWidth: 6, paused: paused)
                    .frame(width: 70, height: 70)
                VStack(alignment: .leading, spacing: 6) {
                    Text(IslandTimer.format(timer.remaining(at: ctx.date)))
                        .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(paused ? Palette.textSecondary : Palette.textPrimary)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: Int(timer.remaining(at: ctx.date)))
                    HStack(spacing: Spacing.xs) {
                        IslandButton(symbol: paused ? "play.fill" : "pause.fill", size: 15) { timer.toggle() }
                        Button { timer.add(60) } label: {
                            Text("+1 мин").font(.system(size: 12, weight: .semibold))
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

/// Кольцо прогресса таймера: заполняется по ходу; на паузе приглушено.
struct TimerRing: View {
    let progress: Double
    let lineWidth: CGFloat
    var paused = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(progress, 1)))
                .stroke(IslandTimer.tint.opacity(paused ? 0.45 : 1),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: progress)
        }
    }
}

/// Время вышло: качающийся колокольчик, «+5 мин» и «Готово».
struct TimerFinished: View {
    let timer: IslandTimer
    @State private var ring = 0

    var body: some View {
        HStack(spacing: Spacing.l) {
            Image(systemName: "bell.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(IslandTimer.tint)
                .symbolEffect(.wiggle, options: .repeat(.continuous), value: ring)
                .frame(width: 70)
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Время вышло").font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.textPrimary)
                HStack(spacing: Spacing.s) {
                    Button("Готово") { timer.acknowledge() }.buttonStyle(.primary)
                    Button("+5 мин") { timer.add(5 * 60) }.buttonStyle(.secondary)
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
                            .foregroundStyle(IslandTimer.tint)
                            .symbolEffect(.wiggle, options: .repeat(.continuous), value: finished)
                    } else {
                        TimerRing(progress: timer.progress(at: ctx.date), lineWidth: 2.5,
                                  paused: { if case .paused = timer.state { return true }; return false }())
                            .frame(width: 15, height: 15)
                    }
                }
                .frame(width: IslandModel.timerSide)
                Spacer(minLength: notch.width)
                Text(IslandTimer.format(timer.remaining(at: ctx.date)))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(finished ? IslandTimer.tint : Palette.textPrimary)
                    .opacity(finished && Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 0.35 : 1)
                    .contentTransition(.numericText(countsDown: true))
                    .frame(width: IslandModel.timerSide)
            }
            .frame(height: notch.height)
        }
    }
}
