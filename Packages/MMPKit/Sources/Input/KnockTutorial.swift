import AppKit
import Core
import SwiftUI

/// Обучающий ролик на странице модуля: круг в шесть секунд и два предложения под ним.
/// Проигрывает три круга и встаёт на общем плане — дальше не отвлекает и не тратит процессор; сменили команду —
/// показывает новую. С «Уменьшить движение» стоит на готовом кадре и запускается только кнопкой.
struct KnockTutorial: View {
    let scene: KnockScene
    @Environment(\.themeStyle) private var style
    @State private var start = Date()
    /// Время, на котором ролик остановлен; nil — идёт.
    @State private var held: Double? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? KnockScene.still : nil
    @State private var visible = true
    private static let laps = 3.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TimelineView(.animation(minimumInterval: 1 / 60, paused: held != nil || !visible)) { tl in
                let t = held ?? max(0, tl.date.timeIntervalSince(start))
                Canvas { ctx, size in scene.draw(&ctx, size: size, time: t) }
            }
            .aspectRatio(KnockScene.size.width / KnockScene.size.height, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .overlay(alignment: .bottomLeading) { playButton.padding(Spacing.s) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Ролик: рука стучит по столу рядом с Mac, и на экране срабатывает команда"))
            .onScrollVisibilityChange(threshold: 0.1) { visible = $0 }
            .task(id: held == nil ? start : nil) {
                guard held == nil else { return }
                // Конец круга совпадает с началом следующего — остановка без рывка.
                let now = Date().timeIntervalSince(start)
                let end = ((now / KnockScene.duration).rounded(.down) + Self.laps) * KnockScene.duration
                try? await Task.sleep(for: .seconds(end - now))
                if !Task.isCancelled { held = end }
            }
            .onChange(of: scene) {
                guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                start = Date()
                held = nil
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("В твоём Mac есть датчик вибрации")
                    .font(style == .native ? .headline : Typo.panelTitle)
                    .foregroundStyle(style == .native ? Color.primary : Palette.textPrimary)
                Text("Он чувствует, когда ты стучишь по столу или по корпусу ноутбука. Мы ловим этот сигнал и превращаем его в команду.")
                    .font(style == .native ? .callout : Typo.caption)
                    .foregroundStyle(style == .native ? Color.secondary : Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Spacing.m)
            .padding(.horizontal, Spacing.xs).padding(.bottom, Spacing.xs)
        }
        .padding(style == .native ? 0 : Spacing.s)
    }

    private var playButton: some View {
        Button {
            if let h = held {
                start = Date().addingTimeInterval(-h)
                held = nil
            } else {
                held = Date().timeIntervalSince(start)
            }
        } label: {
            Image(systemName: held == nil ? "pause.fill" : "play.fill")
                .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(.black.opacity(0.45), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(held == nil ? String(localized: "Остановить ролик") : String(localized: "Показать ролик"))
    }
}
