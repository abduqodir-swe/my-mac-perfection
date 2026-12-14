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

    nonisolated static func frame(_ w: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size,
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        // Приложение может отдать значение другого типа — тогда рамки нет.
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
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

/// Кто сейчас двигает окно: поколение и цель каждой анимации (плавной и магнита). Новая анимация того же
/// окна получает следующее поколение синхронно, ещё до старта, — старая видит это на ближайшем кадре и выходит.
nonisolated enum WindowMotion {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counter = 0
    nonisolated(unsafe) private static var runs: [Int: (gen: Int, target: CGRect)] = [:]   // под `lock`

    private static func key(_ w: AXUIElement) -> Int { Int(CFHash(w)) }

    /// Начать анимацию окна: прежняя анимация этого окна прервётся.
    static func begin(_ w: AXUIElement, target: CGRect) -> (key: Int, gen: Int) {
        lock.lock(); defer { lock.unlock() }
        counter += 1
        runs[key(w)] = (counter, target)
        return (key(w), counter)
    }

    /// Анимация ещё своя (новой для этого окна не было и её не отменили).
    static func isCurrent(_ run: (key: Int, gen: Int)) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return runs[run.key]?.gen == run.gen
    }

    static func finish(_ run: (key: Int, gen: Int)) {
        lock.lock(); defer { lock.unlock() }
        if runs[run.key]?.gen == run.gen { runs[run.key] = nil }
    }

    /// Куда окно сейчас едет (nil — не двигается).
    static func target(of w: AXUIElement) -> CGRect? {
        lock.lock(); defer { lock.unlock() }
        return runs[key(w)]?.target
    }

    /// Хоть одно окно сейчас едет нашей анимацией.
    static var anyRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return !runs.isEmpty
    }

    /// Остановить анимацию окна там, где оно сейчас (окно взяли мышью).
    static func cancel(_ w: AXUIElement) {
        lock.lock(); defer { lock.unlock() }
        runs[key(w)] = nil
    }

    /// Приложение не дало сделать окно меньше своего минимума: начало сдвигаем так, чтобы окно
    /// не вылезало за видимую область (`bounds`). Размер, который приложение приняло, не трогаем.
    static func fit(_ origin: CGPoint, size: CGSize, in bounds: CGRect?) -> CGPoint {
        guard let b = bounds else { return origin }
        return CGPoint(x: max(b.minX, min(origin.x, b.maxX - size.width)),
                       y: max(b.minY, min(origin.y, b.maxY - size.height)))
    }

    /// Рамка окна; своё окно читаем на главном потоке (AX уходит прямо в наш AppKit).
    static func frame(_ w: AXUIElement, own: Bool) -> CGRect? {
        if own {
            let box = AnimatedWindow(w)
            return DispatchQueue.main.sync { AX.frame(box.window) }
        }
        return AX.frame(w)
    }

    static func setOrigin(_ w: AXUIElement, _ origin: CGPoint, own: Bool) {
        if own { let b = AnimatedWindow(w); DispatchQueue.main.sync { setOrigin(b.window, origin, own: false) }; return }
        var p = origin
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
    }
}

/// Плавная смена рамки чужого окна: кадры через AX (позиция и размер) на своём потоке, 60 к/с,
/// кривая с мягким торможением. Медленное приложение просто пропускает кадры — в конце рамка ставится
/// точно. Новая анимация того же окна прерывает старую. «Уменьшить движение» — сразу в конечную рамку.
/// `done` — на главном потоке с рамкой, которую окно приняло в конце (не зовётся, если анимацию прервали).
nonisolated enum WindowAnimator {
    private static let queue = DispatchQueue.global(qos: .userInteractive)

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

    @MainActor
    static func animate(_ window: AXUIElement, from: CGRect, to: CGRect, duration: Double = 0.34, style: Style = .smooth,
                        done: (@MainActor @Sendable (CGRect?) -> Void)? = nil) {
        let box = AnimatedWindow(window)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Своё окно (например, настройки приложения): AX уходит прямо в наш AppKit, а он меняет рамку
        // окна только на главном потоке — иначе приложение падает (так было 15.11.2026).
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let own = pid == ProcessInfo.processInfo.processIdentifier
        let bounds = AX.visibleFrame(containing: to)
        // Поколение — сразу, на вызывающем потоке: прежняя анимация этого окна остановится на ближайшем кадре.
        let run = WindowMotion.begin(window, target: to)
        queue.async {
            if !(reduce || duration <= 0) {
                let start = ProcessInfo.processInfo.systemUptime
                while true {
                    guard WindowMotion.isCurrent(run) else { return }   // пришла новая анимация этого окна
                    let t = min((ProcessInfo.processInfo.systemUptime - start) / duration, 1)
                    if t >= 1 { break }
                    // Плавный разгон и долгое мягкое торможение (easeInOut с перекосом к концу).
                    let e = style == .magnetic ? magnetic(t)
                        : (t < 0.3 ? 4.6 * t * t * t : 1 - pow(1 - t, 3.2) * (1 - 0.124 * (1 - t)))
                    let p = CGFloat(min(max(e, 0), 1))
                    let r = CGRect(x: from.minX + (to.minX - from.minX) * p, y: from.minY + (to.minY - from.minY) * p,
                                   width: from.width + (to.width - from.width) * p,
                                   height: from.height + (to.height - from.height) * p)
                    place(box.window, r, final: false, own: own)
                    Thread.sleep(forTimeInterval: 1.0 / 60)
                }
            }
            guard WindowMotion.isCurrent(run) else { return }
            place(box.window, to, final: true, own: own)
            // Окно больше заказанного (минимальный размер приложения) — не даём ему уехать за край экрана.
            var actual = WindowMotion.frame(box.window, own: own)
            if let a = actual, a.width > to.width + 1 || a.height > to.height + 1 {
                let origin = WindowMotion.fit(to.origin, size: a.size, in: bounds)
                if origin != a.origin {
                    WindowMotion.setOrigin(box.window, origin, own: own)
                    actual = CGRect(origin: origin, size: a.size)
                }
            }
            guard WindowMotion.isCurrent(run) else { return }
            WindowMotion.finish(run)
            let result = actual
            if let done { DispatchQueue.main.async { done(result) } }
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
/// затем едет целиком по кривой выбранного стиля (`SnapStyle`: магнит — отход назад и резкий разгон,
/// пружина, рогатка, комета, удар с волной). Меняется только положение: так ровнее у любых приложений.
/// `back` — отход на 31 pt от края внутрь экрана; кривые стиля меряют смещения в его долях.
/// Новая анимация того же окна или нажатие мыши на нём (`WindowMotion.cancel`) прерывают движение.
nonisolated enum MagnetMove {
    private static let queue = DispatchQueue.global(qos: .userInteractive)

    @MainActor
    static func run(_ window: AXUIElement, size: CGSize, from start: CGPoint, to target: CGPoint,
                    back: CGVector, style: SnapStyle = .current, done: (@MainActor @Sendable (CGRect?) -> Void)? = nil) {
        let box = MovedWindow(window)
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let own = pid == ProcessInfo.processInfo.processIdentifier
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let style = reduce ? .none : style
        let bounds = AX.visibleFrame(containing: CGRect(origin: target, size: size))
        let run = WindowMotion.begin(window, target: CGRect(origin: target, size: size))
        queue.async {
            // 1. Сразу: сначала на место по второй оси, потом размер (внизу экрана macOS не даст растянуть
            // окно за край — размер встанет только в конце, и щелчок потеряется), и ещё раз положение.
            var start = start, target = target
            apply(box.window, origin: start, own: own)
            apply(box.window, size: size, own: own)
            // Приложение не дало окну стать меньше своего минимума: путь считаем от фактического размера,
            // иначе окно уедет за край экрана.
            var real = size
            if let a = WindowMotion.frame(box.window, own: own), a.width > size.width + 1 || a.height > size.height + 1 {
                real = a.size
                start = WindowMotion.fit(start, size: real, in: bounds)
                target = WindowMotion.fit(target, size: real, in: bounds)
            }
            apply(box.window, origin: start, own: own)
            if style == .none {
                apply(box.window, origin: target, own: own)
                end(run, CGRect(origin: target, size: real), done)
                return
            }
            Thread.sleep(forTimeInterval: 0.06)
            guard WindowMotion.isCurrent(run) else { return }
            // 2. Движение по кривой стиля; эффекты стиля рисует слой поверх экрана в такт.
            let t0 = Date()
            let rect = CGRect(origin: target, size: real)
            let (s, g) = (start, target)
            DispatchQueue.main.async { SnapEffects.shared.play(style, start: s, target: rect, back: back, began: t0) }
            let duration = style.duration
            while true {
                guard WindowMotion.isCurrent(run) else { return }   // новая анимация или окно взяли мышью
                let t = min(Date().timeIntervalSince(t0) / duration, 1)
                apply(box.window, origin: style.origin(at: t, start: s, target: g, back: back), own: own)
                if t >= 1 { break }
                Thread.sleep(forTimeInterval: 1.0 / 60)
            }
            guard WindowMotion.isCurrent(run) else { return }
            // Часть приложений подправляет размер по новой позиции — в конце ставим ещё раз.
            apply(box.window, size: size, own: own)
            apply(box.window, origin: target, own: own)
            end(run, rect, done)
        }
    }

    private static func end(_ run: (key: Int, gen: Int), _ rect: CGRect, _ done: (@MainActor @Sendable (CGRect?) -> Void)?) {
        guard WindowMotion.isCurrent(run) else { return }
        WindowMotion.finish(run)
        if let done { DispatchQueue.main.async { done(rect) } }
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
