import AppKit
import Core
import SwiftUI

extension AgentHooks.Agent {
    /// Цвет агента: Claude — фирменный терракотовый, Codex — бирюзовый.
    var tint: Color { self == .claude ? Color(hex: 0xD97757) : Color(hex: 0x4FD1C5) }
    var symbol: String { self == .claude ? "asterisk" : "chevron.left.forwardslash.chevron.right" }
}

extension AgentSession {
    var shortStatus: String {
        switch state {
        case .working: String(localized: "думает")
        case .waiting: String(localized: "ждёт")
        case .done: String(localized: "готово")
        }
    }
}

/// Знак агента: работает — вокруг бежит дуга, ждёт — знак пульсирует жёлтым, готово — зелёная галочка.
struct AgentMark: View {
    let session: AgentSession
    let size: CGFloat

    var body: some View {
        ZStack {
            switch session.state {
            case .working:
                // Дуга крутится часами, пока агент работает: свой слой и 30 кадров, чтобы не перерисовывать весь остров.
                IsolatedLayer {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                        Circle().trim(from: 0, to: 0.3)
                            .stroke(session.agent.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(ctx.date.timeIntervalSinceReferenceDate * 300))
                    }
                }
                Image(systemName: session.agent.symbol).font(.system(size: size * 0.42, weight: .heavy))
                    .foregroundStyle(session.agent.tint)
            case .waiting:
                TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                    let p = (sin(ctx.date.timeIntervalSinceReferenceDate * 5) + 1) / 2
                    ZStack {
                        Circle().fill(Palette.warning.opacity(0.18 + 0.2 * p))
                        Image(systemName: session.agent.symbol).font(.system(size: size * 0.42, weight: .heavy))
                            .foregroundStyle(Palette.warning)
                            .scaleEffect(0.9 + 0.15 * p)
                    }
                }
            case .done:
                Image(systemName: "checkmark.circle.fill").font(.system(size: size * 0.9, weight: .semibold))
                    .foregroundStyle(Palette.success)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(width: size, height: size)
        .animation(Springs.island, value: session.state)
    }
}

/// Агент в покое: знак слева от выреза, «думает / ждёт / готово» справа (несколько сессий — их число).
struct AgentLiveView: View {
    let tracker: AgentTracker
    let notch: CGSize

    var body: some View {
        if let s = tracker.headline {
            let active = tracker.working.count + tracker.waiting.count
            HStack(spacing: 0) {
                AgentMark(session: s, size: 17)
                    .frame(width: IslandModel.agentSide)
                Spacer(minLength: notch.width)
                Text(active > 1 ? "\(active) · \(s.shortStatus)" : s.shortStatus)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(stateColor(s))
                    .contentTransition(.opacity)
                    .lineLimit(1)
                    .frame(width: IslandModel.agentSide)
            }
            .frame(height: notch.height)
        }
    }

    private func stateColor(_ s: AgentSession) -> Color {
        switch s.state {
        case .working: Palette.textPrimary
        case .waiting: Palette.warning
        case .done: Palette.success
        }
    }
}

/// Строка под вырезом: «Claude ждёт ответа · проект» + что именно, или «Claude закончил · проект»; «Открыть».
struct AgentBanner: View {
    let notice: AgentNotice
    let notchHeight: CGFloat

    var body: some View {
        let s = notice.session
        HStack(spacing: Spacing.s) {
            AgentMark(session: s, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(notice.waiting ? String(localized: "\(s.name) ждёт ответа · \(s.project)") : String(localized: "\(s.name) закончил · \(s.project)"))
                    .font(notice.message == nil ? Typo.body.weight(.semibold) : Typo.caption.weight(.semibold))
                    .foregroundStyle(notice.message == nil ? Palette.textPrimary : (notice.waiting ? Palette.warning : Palette.success))
                    .lineLimit(1)
                // Без текста от агента — одна строка, без подписи-заглушки.
                if let message = notice.message {
                    Text(message).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                }
            }
            Spacer(minLength: Spacing.s)
            if s.appBundle != nil {
                Button("Открыть") { AgentTracker.open(s) }.buttonStyle(.primary)
            }
        }
        .padding(.horizontal, Spacing.l)
        .frame(height: IslandModel.downloadedBand)
        .frame(maxWidth: .infinity)
        .padding(.top, notchHeight)
    }
}
