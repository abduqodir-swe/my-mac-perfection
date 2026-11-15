import AppKit
import ApplicationServices

/// Небольшие обёртки над Accessibility для окон других приложений.
/// Координаты AX — глобальные, начало в левом верхнем углу главного экрана (как у CGEvent).
enum AX {
    static let systemWide: AXUIElement = {
        let e = AXUIElementCreateSystemWide()
        // Чужое приложение может не отвечать — не ждём дольше 0.15 с (вызовы идут и из перехватчика).
        AXUIElementSetMessagingTimeout(e, 0.15)
        return e
    }()

    static func element(at p: CGPoint) -> AXUIElement? {
        var e: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &e) == .success else { return nil }
        return e
    }

    static func string(_ e: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    static func element(_ e: AXUIElement, _ attr: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func elements(_ e: AXUIElement, _ attr: String) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return [] }
        return (v as? [AXUIElement]) ?? []
    }

    static func bool(_ e: AXUIElement, _ attr: String) -> Bool {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return false }
        return (v as? Bool) ?? false
    }

    static func set(_ e: AXUIElement, _ attr: String, _ value: Bool) {
        AXUIElementSetAttributeValue(e, attr as CFString, value as CFBoolean)
    }

    static func pid(_ e: AXUIElement) -> pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(e, &p)
        return p
    }

    static func frame(_ w: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    /// Поставить рамку окна. Размер — дважды: часть приложений обрезает размер по старой позиции.
    static func setFrame(_ w: AXUIElement, _ r: CGRect) {
        var p = r.origin, s = r.size
        if let size = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, size) }
        if let pos = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pos) }
        if let size = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, size) }
    }

    /// Обычные окна приложения (без свёрнутых, если `visibleOnly`).
    static func windows(of pid: pid_t, visibleOnly: Bool = false) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        return elements(app, kAXWindowsAttribute).filter { w in
            let sub = string(w, kAXSubroleAttribute)
            guard sub == kAXStandardWindowSubrole || sub == kAXDialogSubrole else { return false }
            return !visibleOnly || !bool(w, kAXMinimizedAttribute)
        }
    }

    /// Видимая область экрана (без менюбара и Dock) в координатах AX.
    static func visibleFrame(containing r: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        let center = CGPoint(x: r.midX, y: r.midY)
        // NSScreen — начало снизу слева; переводим центр окна в координаты Cocoa.
        let cocoa = CGPoint(x: center.x, y: primary.frame.maxY - center.y)
        let screen = NSScreen.screens.first { $0.frame.contains(cocoa) } ?? NSScreen.main ?? primary
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: primary.frame.maxY - v.maxY, width: v.width, height: v.height)
    }
}

/// Плавная смена рамки чужого окна: кадры через AX (позиция и размер) на своей очереди, 60 к/с,
/// кривая с мягким торможением. Медленное приложение просто пропускает кадры — в конце рамка ставится
/// точно. Новая анимация того же окна прерывает старую. «Уменьшить движение» — сразу в конечную рамку.
nonisolated enum WindowAnimator {
    private static let queue = DispatchQueue(label: "mmp.window-animator", qos: .userInteractive)
    nonisolated(unsafe) private static var generations: [Int: Int] = [:]   // только на `queue`

    enum Style: Sendable {
        /// Мягкий разгон и долгое торможение (зелёная кнопка, хоткеи).
        case smooth
        /// Магнит: быстро к цели, у самой цели чуть отходит назад — и защёлкивается без колебаний.
        case magnetic
    }

    /// Кривая магнита: к 0.9 пути с торможением, заметный отход назад до 0.8, затем резкий щелчок в 1.
    static func magnetic(_ t: Double) -> Double {
        func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        if t < 0.5 { return 0.9 * (1 - pow(1 - t / 0.5, 3)) }
        if t < 0.72 { return 0.9 - 0.1 * smooth((t - 0.5) / 0.22) }
        let x = (t - 0.72) / 0.28
        return 0.8 + 0.2 * pow(x, 2.5)
    }

    static func animate(_ window: AXUIElement, from: CGRect, to: CGRect, duration: Double = 0.34, style: Style = .smooth) {
        let box = AnimatedWindow(window)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Своё окно (например, настройки приложения): AX уходит прямо в наш AppKit, а он меняет рамку
        // окна только на главном потоке — иначе приложение падает (так было 15.11.2026).
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let own = pid == ProcessInfo.processInfo.processIdentifier
        queue.async {
            let key = Int(CFHash(box.window))
            let gen = (generations[key] ?? 0) + 1
            generations[key] = gen
            if reduce || duration <= 0 {
                place(box.window, to, own: own)
                return
            }
            let start = Date()
            while true {
                guard generations[key] == gen else { return }   // пришла новая анимация этого окна
                let t = min(Date().timeIntervalSince(start) / duration, 1)
                // Плавный разгон и долгое мягкое торможение (easeInOut с перекосом к концу).
                let e = style == .magnetic ? magnetic(t)
                    : (t < 0.3 ? 4.6 * t * t * t : 1 - pow(1 - t, 3.2) * (1 - 0.124 * (1 - t)))
                let p = CGFloat(min(max(e, 0), 1))
                let r = CGRect(x: from.minX + (to.minX - from.minX) * p, y: from.minY + (to.minY - from.minY) * p,
                               width: from.width + (to.width - from.width) * p,
                               height: from.height + (to.height - from.height) * p)
                place(box.window, r, final: t >= 1, own: own)
                if t >= 1 { return }
                Thread.sleep(forTimeInterval: 1.0 / 60)
            }
        }
    }

    /// Растёт — сначала позиция, потом размер; уменьшается — наоборот: окно не вылезает за экран.
    private static func place(_ w: AXUIElement, _ r: CGRect, final: Bool = true, own: Bool) {
        if own {
            let box = AnimatedWindow(w)
            DispatchQueue.main.sync { place(box.window, r, final: final, own: false) }
            return
        }
        var p = r.origin, s = r.size
        guard let pos = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return }
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pos)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, size)
        if final {
            // Часть приложений обрезает размер по старой позиции — в конце ставим ещё раз.
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pos)
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, size)
        }
    }
}

nonisolated private struct AnimatedWindow: @unchecked Sendable {
    let window: AXUIElement
    init(_ w: AXUIElement) { window = w }
}

/// Прилипание (решение автора 15.11.2026): окно сначала сразу принимает размер зоны там, где его отпустили,
/// затем едет целиком — отходит назад от края на `back`, после чего резко разгоняется и примагничивается.
/// Меняется только положение: так ровнее у любых приложений.
nonisolated enum MagnetMove {
    private static let queue = DispatchQueue(label: "mmp.magnet-move", qos: .userInteractive)

    static func run(_ window: AXUIElement, size: CGSize, from start: CGPoint, to target: CGPoint,
                    back: CGVector, duration: Double = 0.55) {
        let box = MovedWindow(window)
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let own = pid == ProcessInfo.processInfo.processIdentifier
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        queue.async {
            // 1. Сразу: сначала на место по второй оси, потом размер (внизу экрана macOS не даст растянуть
            // окно за край — размер встанет только в конце, и щелчок потеряется), и ещё раз положение.
            apply(box.window, origin: start, own: own)
            apply(box.window, size: size, own: own)
            apply(box.window, origin: start, own: own)
            if reduce {
                apply(box.window, origin: target, own: own)
                return
            }
            Thread.sleep(forTimeInterval: 0.06)
            // 2. Движение: 55 % времени — плавный отход назад, затем резкий разгон к краю (4-я степень:
            // почти весь путь — в последние доли секунды, как притянуло магнитом) и резкая остановка.
            let backPoint = CGPoint(x: start.x + back.dx, y: start.y + back.dy)
            let t0 = Date()
            while true {
                let t = min(Date().timeIntervalSince(t0) / duration, 1)
                let p: CGPoint
                if t < 0.55 {
                    let x = t / 0.55
                    let e = 1 - (1 - x) * (1 - x)
                    p = CGPoint(x: start.x + (backPoint.x - start.x) * e, y: start.y + (backPoint.y - start.y) * e)
                } else {
                    let x = (t - 0.55) / 0.45
                    let e = pow(x, 4)
                    p = CGPoint(x: backPoint.x + (target.x - backPoint.x) * e, y: backPoint.y + (target.y - backPoint.y) * e)
                }
                apply(box.window, origin: p, own: own)
                if t >= 1 { break }
                Thread.sleep(forTimeInterval: 1.0 / 60)
            }
            // Часть приложений подправляет размер по новой позиции — в конце ставим ещё раз.
            apply(box.window, size: size, own: own)
            apply(box.window, origin: target, own: own)
        }
    }

    private static func apply(_ w: AXUIElement, size: CGSize, own: Bool) {
        if own { let b = MovedWindow(w); DispatchQueue.main.sync { apply(b.window, size: size, own: false) }; return }
        var s = size
        if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
    }

    private static func apply(_ w: AXUIElement, origin: CGPoint, own: Bool) {
        if own { let b = MovedWindow(w); DispatchQueue.main.sync { apply(b.window, origin: origin, own: false) }; return }
        var p = origin
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
    }
}

nonisolated private struct MovedWindow: @unchecked Sendable {
    let window: AXUIElement
    init(_ w: AXUIElement) { window = w }
}
