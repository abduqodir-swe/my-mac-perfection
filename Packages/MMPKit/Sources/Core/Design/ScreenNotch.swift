import AppKit

extension NSScreen {
    /// Вырез камеры в глобальных координатах Cocoa. На экране без выреза (внешний монитор) — такой же
    /// вырез-заменитель по центру менюбара: ширина как у настоящего выреза Mac, высота — менюбар этого экрана.
    public var islandNotch: (rect: NSRect, real: Bool) {
        let f = frame, top = safeAreaInsets.top
        if top > 0, let l = auxiliaryTopLeftArea, let r = auxiliaryTopRightArea {
            return (NSRect(x: f.minX + l.width, y: f.maxY - top, width: f.width - l.width - r.width, height: top), true)
        }
        // Менюбар этого экрана; если он скрыт, visibleFrame его не вычитает.
        let mb = f.maxY - visibleFrame.maxY
        let h = mb > 0 ? mb : NSStatusBar.system.thickness
        let w = NSScreen.realNotchWidth
        return (NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h), false)
    }

    /// Ширина настоящего выреза, если такой экран подключён; иначе — типичная для MacBook.
    static var realNotchWidth: CGFloat {
        for s in NSScreen.screens where s.safeAreaInsets.top > 0 {
            if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea { return s.frame.width - l.width - r.width }
        }
        return 185
    }
}
