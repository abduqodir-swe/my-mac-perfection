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

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0 / 30
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        let h = NSHostingView(rootView: SaverTicked(config: SaverConfig.load(), ticker: ticker, still: isPreview))
        h.frame = bounds
        h.autoresizingMask = [.width, .height]
        addSubview(h)
        host = h
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// Каждый запуск — свежий выбор из приложения.
    override func startAnimation() {
        super.startAnimation()
        host?.rootView = SaverTicked(config: SaverConfig.load(), ticker: ticker, still: isPreview)
    }

    override func animateOneFrame() {
        ticker.date = Date()
    }

    override var hasConfigureSheet: Bool { false }
}
