import SwiftUI

/// Контур острова: тело со скруглёнными нижними углами и вогнутыми «ушами» сверху,
/// которыми остров плавно переходит в верхний край экрана — будто растёт из рамки.
public nonisolated struct IslandShape: Shape {
    public var ear: CGFloat
    public var bottom: CGFloat

    public init(ear: CGFloat, bottom: CGFloat) { self.ear = ear; self.bottom = bottom }

    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, bottom) }
        set { ear = newValue.first; bottom = newValue.second }
    }

    public func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let e = min(ear, w / 4, h / 2)
        let b = min(bottom, (w - 2 * e) / 2, max(h - e, 0))
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: e, y: e), control: CGPoint(x: e, y: 0))
        p.addLine(to: CGPoint(x: e, y: h - b))
        p.addQuadCurve(to: CGPoint(x: e + b, y: h), control: CGPoint(x: e, y: h))
        p.addLine(to: CGPoint(x: w - e - b, y: h))
        p.addQuadCurve(to: CGPoint(x: w - e, y: h - b), control: CGPoint(x: w - e, y: h))
        p.addLine(to: CGPoint(x: w - e, y: e))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - e, y: 0))
        p.closeSubpath()
        return p
    }
}
