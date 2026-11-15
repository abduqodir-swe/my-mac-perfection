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
