import ScreenSaver
import SwiftUI

/// Системная заставка My Mac Perfection. Стиль и настройки выбираются в приложении
/// («Система» → «Заставка»); здесь — только показ. Отрисовка общая с превью: SaverRender.swift.
@objc(MMPSaverView)
final class MMPSaverView: ScreenSaverView {
    private var host: NSHostingView<SaverStage>?

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0 / 30
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        let h = NSHostingView(rootView: SaverStage(config: SaverConfig.load(), still: isPreview))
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
        host?.rootView = SaverStage(config: SaverConfig.load(), still: isPreview)
    }

    override var hasConfigureSheet: Bool { false }
}
