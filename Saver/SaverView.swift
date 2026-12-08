import ScreenSaver
import SwiftUI

/// Системная заставка My Mac Perfection. Стиль и настройки выбираются в приложении
/// («Система» → «Заставка»); здесь — только показ. Отрисовка общая с превью: SaverRender.swift.
/// Кадры ведёт таймер заставки (animateOneFrame) — он идёт на каждом экране свой; SwiftUI-таймлайн
/// на втором мониторе замирал.
@objc(MMPSaverView)
final class MMPSaverView: ScreenSaverView {
    private let ticker = SaverTicker()
    private var host: NSHostingView<SaverTicked>?
    /// Сигнал системы «заставка закрывается»: на macOS 15 процесс остаётся жить и `stopAnimation` может не прийти.
    private var stopObserver: NSObjectProtocol?

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0 / 30
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        makeHost()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    private func makeHost() {
        guard host == nil else { return }
        let h = NSHostingView(rootView: SaverTicked(config: SaverConfig.load(), ticker: ticker, still: isPreview))
        h.frame = bounds
        h.autoresizingMask = [.width, .height]
        addSubview(h)
        host = h
    }

    /// Каждый запуск — свежий выбор из приложения.
    override func startAnimation() {
        super.startAnimation()
        if let host {
            host.rootView = SaverTicked(config: SaverConfig.load(), ticker: ticker, still: isPreview)
        } else {
            makeHost()
        }
        if stopObserver == nil {
            stopObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screensaver.willstop"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopAnimation() }
            }
        }
    }

    /// Снимаем SwiftUI-вид: иначе живые экземпляры копятся от запуска к запуску. Следующий `startAnimation` соберёт заново.
    override func stopAnimation() {
        super.stopAnimation()
        if let o = stopObserver { DistributedNotificationCenter.default().removeObserver(o) }
        stopObserver = nil
        host?.removeFromSuperview()
        host = nil
    }

    override func animateOneFrame() {
        ticker.date = Date()
    }

    override var hasConfigureSheet: Bool { false }
}
