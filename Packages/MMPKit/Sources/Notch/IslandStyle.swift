import AppKit
import CoreGraphics
import SwiftUI

/// Каким остров бывает на экране без челки.
enum IslandStyle: String, CaseIterable, Identifiable {
    /// Нарисованный вырез в менюбаре, всегда на виду.
    case notch
    /// Парящий остров на месте челки, чуть ниже края — всегда на виду.
    case floating
    /// В покое ничего нет: остров появляется по событию и по наведению на верх экрана.
    case popup

    var id: String { rawValue }
    var title: String {
        switch self {
        case .notch: String(localized: "Вырез")
        case .floating: String(localized: "Парящий остров")
        case .popup: String(localized: "Всплывающий остров")
        }
    }
}

/// Как остров появляется во всплывающем режиме.
enum IslandArrival: String, CaseIterable, Identifiable {
    case drop, toast, slide
    var id: String { rawValue }
    var title: String {
        switch self {
        case .drop: String(localized: "Капля")
        case .toast: String(localized: "Тост")
        case .slide: String(localized: "Выезд из-за края")
        }
    }
}

/// Где парящий и всплывающий остров.
enum IslandPlacement: String, CaseIterable, Identifiable {
    case center, right
    var id: String { rawValue }
    var title: String {
        switch self {
        case .center: String(localized: "По центру")
        case .right: String(localized: "Справа, под значками")
        }
    }
}

extension IslandPrefs {
    static let styleBuiltInKey = "module.notch.style.builtin"
    static let styleExternalKey = "module.notch.style.external"
    static let arrivalKey = "module.notch.arrival"
    static let placementKey = "module.notch.placement"

    /// Встроенный экран MacBook без челки.
    static var styleBuiltIn: IslandStyle { IslandStyle(rawValue: UserDefaults.standard.string(forKey: styleBuiltInKey) ?? "") ?? .notch }
    /// Внешние мониторы.
    static var styleExternal: IslandStyle { IslandStyle(rawValue: UserDefaults.standard.string(forKey: styleExternalKey) ?? "") ?? .notch }
    static var arrival: IslandArrival { IslandArrival(rawValue: UserDefaults.standard.string(forKey: arrivalKey) ?? "") ?? .drop }
    static var placement: IslandPlacement { IslandPlacement(rawValue: UserDefaults.standard.string(forKey: placementKey) ?? "") ?? .center }
    static let miniDropKey = "module.notch.miniDrop"
    static var miniDrop: Bool { UserDefaults.standard.object(forKey: miniDropKey) as? Bool ?? true }
}

/// Контур парящего острова: скруглён со всех сторон, сверху ничего не растёт из края.
nonisolated struct FloatShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in rect: CGRect) -> Path {
        // Пружина может «перелететь» радиус в минус — тогда углы стали бы квадратными.
        Path(roundedRect: rect, cornerRadius: max(0, min(radius, rect.height / 2, rect.width / 2)), style: .continuous)
    }
}

/// Приложение во весь экран на этом экране: видимое окно уровня 0 размером с экран у любого приложения,
/// кроме нашего (полноэкранное на другом мониторе не активно, но экран занимает).
enum FullScreenProbe {
    static func isFullScreen(_ screen: NSScreen) -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        // Координаты окон — от левого верхнего угла главного экрана.
        let mainH = NSScreen.screens.first?.frame.height ?? 0
        let f = screen.frame
        let target = CGRect(x: f.minX, y: mainH - f.maxY, width: f.width, height: f.height)
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own, (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if abs(r.minX - target.minX) < 1, abs(r.minY - target.minY) < 1, abs(r.width - target.width) < 1, abs(r.height - target.height) < 1 { return true }
        }
        return false
    }
}

/// Капля всплывающего острова.
enum DropPhase: Equatable {
    /// Набухает у края, отрывается, падает и растекается в остров.
    case falling(Date)
    /// Остров сжимается в каплю, она поднимается и втягивается в край.
    case rising(Date, CGSize)
    /// Новое событие: капля падает и вливается в уже показанный остров.
    case merging(Date)

    var start: Date {
        switch self {
        case .falling(let d), .rising(let d, _), .merging(let d): d
        }
    }

    var duration: TimeInterval {
        switch self {
        case .falling: 0.74
        case .rising: 0.62
        case .merging: 0.5
        }
    }
}

/// Капля: тягучая, как жидкость — шарики слипаются шейкой (размытие и порог прозрачности).
/// Холст начинается у верхнего края экрана; остров — под ним на `gap`.
struct DropView: View {
    let phase: DropPhase
    /// Размер острова (при падении — во что растечься; при подъёме — из чего собраться).
    let size: CGSize
    let gap: CGFloat
    let trailing: Bool
    static let pad: CGFloat = 30

    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSince(phase.start)
            Canvas { g, s in
                g.addFilter(.alphaThreshold(min: 0.5, color: .black))
                g.addFilter(.blur(radius: 5))
                g.drawLayer { l in
                    let cx = trailing ? s.width - IslandGeometry.sideMargin - size.width / 2 : s.width / 2
                    let shapes = Self.frame(phase: phase, t: t, size: size, gap: gap)
                    for r in shapes {
                        let rect = CGRect(x: cx + r.minX, y: r.minY, width: r.width, height: r.height)
                        l.fill(Path(roundedRect: rect, cornerRadius: min(rect.height / 2, rect.width / 2, 30), style: .continuous), with: .color(.black))
                    }
                }
            }
        }
    }

    /// Фигуры кадра относительно центра острова по горизонтали: выступ у края, капля, тело.
    static func frame(phase: DropPhase, t: TimeInterval, size: CGSize, gap: CGFloat) -> [CGRect] {
        func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
        func out(_ v: Double) -> Double { 1 - pow(1 - v, 3) }
        func inn(_ v: Double) -> Double { v * v * v }
        func back(_ v: Double) -> Double { let c = 1.7; return 1 + (c + 1) * pow(v - 1, 3) + c * pow(v - 1, 2) }
        func bump(_ w: Double) -> CGRect { CGRect(x: -w / 2, y: -14, width: w, height: 28) }
        func ball(_ d: Double, _ cy: Double) -> CGRect { CGRect(x: -d / 2, y: cy - d / 2, width: d, height: d) }
        let d0 = 22.0, land = Double(gap) + d0 / 2
        switch phase {
        case .falling:
            let p1 = out(clamp(t / 0.22)), p2 = inn(clamp((t - 0.22) / 0.2)), p3 = back(clamp((t - 0.42) / 0.32))
            if t < 0.42 {
                return [bump(44 * p1 * (1 - p2)), ball(d0 * min(1, p1 * 1.2), 2 + 10 * p1 + (land - 12) * p2)]
            }
            let w = d0 + (Double(size.width) - d0) * p3, h = d0 + (Double(size.height) - d0) * p3
            return [CGRect(x: -w / 2, y: Double(gap), width: w, height: max(h, 1))]
        case .merging:
            let p1 = out(clamp(t / 0.16)), p2 = inn(clamp((t - 0.16) / 0.2)), p3 = out(clamp((t - 0.36) / 0.14))
            // Под верхом острова — «лужица», к которой тянется шейка капли (сам остров рисуется поверх).
            let pool = CGRect(x: -24, y: Double(gap), width: 48, height: 18)
            return [pool, bump(40 * p1 * (1 - p2)), ball(18 * p1 * (1 - p3), 2 + 8 * p1 + (Double(gap) + 4 - 10) * p2)]
        case .rising:
            let p1 = out(clamp(t / 0.22)), p2 = inn(clamp((t - 0.22) / 0.2)), p3 = out(clamp((t - 0.42) / 0.2))
            if t < 0.22 {
                let w = Double(size.width) + (d0 - Double(size.width)) * p1, h = Double(size.height) + (d0 - Double(size.height)) * p1
                return [CGRect(x: -w / 2, y: Double(gap), width: w, height: h)]
            }
            let cy = land + (4 - land) * p2 - 18 * p3
            return [bump(44 * p2 * (1 - p3)), ball(d0 * (1 - p3), cy)]
        }
    }
}
