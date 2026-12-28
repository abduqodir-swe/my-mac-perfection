import ScreenSaver
import SwiftUI

/// Системная заставка My Mac Perfection. Стиль и настройки выбираются в приложении
/// («Система» → «Заставка»); здесь — только показ. Отрисовка общая с превью: SaverRender.swift.
/// Кадры ведёт таймер заставки (animateOneFrame) — он идёт на каждом экране свой; SwiftUI-таймлайн
/// на втором мониторе замирал.
@objc(MMPSaverView)
final class MMPSaverView: ScreenSaverView {
    nonisolated deinit {}
    private let ticker = SaverTicker()
    private var host: NSHostingView<SaverTicked>?
    /// Сигнал системы «заставка закрывается»: на macOS 15 процесс остаётся жить и `stopAnimation` может не прийти.
    private var stopObserver: NSObjectProtocol?
    private var config = SaverConfig.load()
    /// Последний нарисованный кадр: пока картинка та же, SwiftUI не трогаем.
    private var lastKey: SaverRender.FrameKey?

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        applyRate()
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        makeHost()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    private func makeHost() {
        guard host == nil else { return }
        let h = NSHostingView(rootView: SaverTicked(config: config, ticker: ticker, still: isPreview))
        h.frame = bounds
        h.autoresizingMask = [.width, .height]
        addSubview(h)
        host = h
    }

    /// Каждый запуск — свежий выбор из приложения.
    override func startAnimation() {
        config = SaverConfig.load()
        lastKey = nil
        applyRate()
        super.startAnimation()
        if let host {
            host.rootView = SaverTicked(config: config, ticker: ticker, still: isPreview)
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

    /// Таймер — с частотой стиля: часам словами хватает 10 проверок в секунду, движению — 30.
    private func applyRate() {
        let rate = min(SaverRender.tickRate(config), isPreview ? 15 : 30)
        animationTimeInterval = 1 / rate
    }

    override func animateOneFrame() {
        let now = Date()
        // Новый кадр — только когда картинка меняется (миниатюре в настройках хватает 15 кадров).
        let key = SaverRender.frameKey(config, t: now.timeIntervalSinceReferenceDate, cap: isPreview ? 15 : nil)
        // Стилю нужна вся частота таймера — рисуем каждый тик: иначе дрожание таймера съедает кадры.
        // Ниже частоты таймера на кадр приходится несколько тиков — смена ключа кадр не теряет.
        let tick = 1 / animationTimeInterval
        if Double(key.rate) < tick * 0.99 {
            guard key != lastKey else { return }
        }
        lastKey = key
        ticker.date = now
    }

    override var hasConfigureSheet: Bool { false }
}
