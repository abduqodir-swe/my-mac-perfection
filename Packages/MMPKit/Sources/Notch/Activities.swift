import AppKit
import Core
import SwiftUI

/// Что может жить у челки в покое. Порядок важности задаёт автор (перетаскиванием в настройках).
enum IslandActivity: String, CaseIterable, Identifiable {
    case agentWaiting, timer, download, agentLive, music, extra, shelf
    var id: String { rawValue }

    var title: String {
        switch self {
        case .agentWaiting: "Агент ждёт ответа"
        case .timer: "Таймер и помодоро"
        case .download: "Загрузки"
        case .agentLive: "Агент работает"
        case .music: "Музыка"
        case .extra: "«Не спать» и другие модули"
        case .shelf: "Полка"
        }
    }

    var symbol: String {
        switch self {
        case .agentWaiting: "exclamationmark.bubble"
        case .timer: "timer"
        case .download: "arrow.down.circle"
        case .agentLive: "sparkles"
        case .music: "music.note"
        case .extra: "cup.and.saucer"
        case .shelf: "tray"
        }
    }
}

/// Когда активно несколько процессов сразу.
enum IslandMulti: String, CaseIterable, Identifiable {
    case bubbles, primary, rotate
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bubbles: "Главный в острове, остальные пузырями"
        case .primary: "Только главный"
        case .rotate: "По очереди"
        }
    }
}

extension IslandPrefs {
    static let orderKey = "module.notch.order"
    static let multiKey = "module.notch.multi"

    /// Порядок важности: сохранённый, недостающие — в конец в порядке по умолчанию.
    static var order: [IslandActivity] {
        get {
            let saved = (UserDefaults.standard.stringArray(forKey: orderKey) ?? []).compactMap(IslandActivity.init(rawValue:))
            return saved + IslandActivity.allCases.filter { !saved.contains($0) }
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: orderKey) }
    }

    static var multi: IslandMulti { IslandMulti(rawValue: UserDefaults.standard.string(forKey: multiKey) ?? "") ?? .bubbles }
}

extension IslandModel {
    /// Какие процессы сейчас активны (без порядка).
    func isActive(_ a: IslandActivity) -> Bool {
        guard geometry.hasNotch else { return false }
        switch a {
        case .agentWaiting: return !(agents?.waiting.isEmpty ?? true)
        case .timer: return timer?.isActive ?? false
        case .download: return !(downloads?.active.isEmpty ?? true)
        case .agentLive: return (agents?.waiting.isEmpty ?? true) && agents?.headline != nil
        case .music: return live != nil
        case .extra: return IslandExtras.shared.currentLive != nil
        case .shelf: return shelfCount > 0
        }
    }

    /// Активные — по важности.
    var activeOrdered: [IslandActivity] { IslandPrefs.order.filter(isActive) }

    /// Главный: выбранный щелчком по пузырю (пока он активен), иначе — по режиму.
    /// Агент, который ждёт ответа, перебивает ручной выбор: это срочное.
    var primary: IslandActivity? {
        let list = activeOrdered
        guard !list.isEmpty else { return nil }
        // «По очереди» — ручного выбора нет (пузырей тоже), только смена.
        if IslandPrefs.multi == .rotate, list.count > 1 { return list[rotation % list.count] }
        if let p = pinned, list.contains(p), !(list.contains(.agentWaiting) && p != .agentWaiting) { return p }
        return list[0]
    }

    /// Пузыри справа от острова — до двух следующих по важности.
    var bubbles: [IslandActivity] {
        guard IslandPrefs.multi == .bubbles, content.isIdle, let p = primary else { return [] }
        return Array(activeOrdered.filter { $0 != p }.prefix(2))
    }

    static let bubbleGap: CGFloat = 6
    var bubbleSize: CGFloat { max(notch.height - 2, 26) }

    /// Где пузыри (в координатах окна острова, от левого края тела с «ушами») — для щелчков.
    var bubblesWidth: CGFloat {
        let n = CGFloat(bubbles.count)
        return n == 0 ? 0 : n * (bubbleSize + Self.bubbleGap) + 2
    }

    /// Щелчок по пузырю — он главный, пока активен.
    func pin(_ a: IslandActivity) {
        withAnimation(Springs.island) { pinned = a }
        Haptics.tap()
    }
}

/// Пузыри: каждый — чёрная капля с живым содержимым; появляются, «отрываясь» от острова.
struct BubblesView: View {
    let model: IslandModel

    var body: some View {
        let _ = model.tick
        let d = model.bubbleSize
        HStack(spacing: IslandModel.bubbleGap) {
            ForEach(model.bubbles) { a in
                Bubble(model: model, activity: a, size: d)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.25, anchor: .leading).combined(with: .offset(x: -d * 0.9)).combined(with: .opacity),
                        removal: .scale(scale: 0.3, anchor: .leading).combined(with: .offset(x: -d * 0.9)).combined(with: .opacity)))
            }
        }
        .animation(.spring(response: 0.48, dampingFraction: 0.62), value: model.bubbles)
    }
}

private struct Bubble: View {
    let model: IslandModel
    let activity: IslandActivity
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Palette.island)
            content
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onTapGesture { model.pin(activity) }
        .help(activity.title)
    }

    @ViewBuilder private var content: some View {
        let inner = size - 10
        switch activity {
        case .music:
            if let art = model.live?.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill).frame(width: inner, height: inner).clipShape(Circle())
            } else {
                Image(systemName: "music.note").font(.system(size: 12, weight: .semibold)).foregroundStyle(ModuleColor.notch.color)
            }
        case .timer:
            if let t = model.timer {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.15), lineWidth: 2.5)
                        Circle().trim(from: 0, to: max(0.02, 1 - t.progress(at: ctx.date)))
                            .stroke(t.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                        Text("\(Int((t.remaining(at: ctx.date) / 60).rounded(.up)))").font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(Palette.textPrimary)
                    }
                    .frame(width: inner, height: inner)
                }
            }
        case .download:
            let p = model.downloads?.active.first?.progress
            ZStack {
                Circle().stroke(Color.white.opacity(0.15), lineWidth: 2.5)
                if let p { Circle().trim(from: 0, to: max(0.02, p)).stroke(Color(hex: 0x60A5FA), style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }
                Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Color(hex: 0x60A5FA))
            }
            .frame(width: inner, height: inner)
        case .agentWaiting, .agentLive:
            if let s = model.agents?.headline { AgentMark(session: s, size: inner * 0.8) }
        case .extra:
            if let l = IslandExtras.shared.currentLive {
                Image(systemName: l.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(l.tint)
            }
        case .shelf:
            VStack(spacing: 0) {
                Image(systemName: "tray.full.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(ModuleColor.notch.color)
                Text("\(model.shelfCount)").font(.system(size: 9, weight: .bold).monospacedDigit()).foregroundStyle(Palette.textPrimary)
            }
        }
    }
}
