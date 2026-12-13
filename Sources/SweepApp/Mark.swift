import SwiftUI

/// Three parallel sweeps, drawn at the destination size.
struct SweepMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let d = min(rect.width, rect.height)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 0.5) * d, y: rect.midY + (y - 0.5) * d)
        }
        for i in 0..<3 {
            let dx = CGFloat(i) * 0.17
            let dy = CGFloat(i) * 0.16
            path.move(to: point(0.01 + dx, 0.53 + dy))
            path.addQuadCurve(to: point(0.52 + dx, 0.10 + dy), control: point(0.35 + dx, 0.46 + dy))
            path.addLine(to: point(0.66 + dx, 0.10 + dy))
            path.addQuadCurve(to: point(0.01 + dx, 0.53 + dy), control: point(0.46 + dx, 0.54 + dy))
            path.closeSubpath()
        }
        return path
    }
}
