import SwiftUI

struct SidebarFrames: PreferenceKey {
    static let defaultValue: [Tool: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Tool: Anchor<CGRect>], nextValue: () -> [Tool: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

enum LensDepth {
    static let key = "sidebarLensDepth"
    static let standard = 0.65

    // Inverse displacement at the horizontal rim. The center and both ends join smoothly.
    static func displacement(y: CGFloat, height: CGFloat, depth: Double) -> CGFloat {
        let distance = height / 2 - abs(y)
        guard distance > 0, distance < 10 else { return 0 }
        let bend = sin(.pi * distance / 10)
        return (y < 0 ? 1 : -1) * 2.8 * depth * bend * bend
    }
}

/// Only the selection and its optical center move. The buttons keep their layout and hit regions.
struct SidebarLens: View, Animatable {
    var center: CGFloat
    let frames: [Tool: CGRect]
    let selected: Tool
    @AppStorage(LensDepth.key) private var depth = LensDepth.standard
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    var animatableData: CGFloat {
        get { center }
        set { center = newValue }
    }

    private var solid: Bool { opaque || contrast == .increased }
    private var strength: Double { solid ? 0 : depth }

    var body: some View {
        if let row = frames[selected] {
            ZStack(alignment: .topLeading) {
                surface
                    .frame(width: row.width, height: row.height)
                    .position(x: row.midX, y: center)
                Canvas { context, _ in
                    for (tool, frame) in frames {
                        guard let icon = context.resolveSymbol(id: tool) else { continue }
                        let origin = CGPoint(x: frame.minX + 19.5, y: frame.midY)
                        let offset = abs(origin.y - center)
                        let rim = row.height / 2
                        guard !reducedMotion, strength > 0,
                              offset > rim - 19, offset < rim + 9 else {
                            context.draw(icon, at: origin)
                            continue
                        }
                        // Sample at display-pixel intervals only while the rim intersects this icon.
                        let first = Int(((origin.y - 12) * scale).rounded(.down))
                        let last = Int(((origin.y + 12) * scale).rounded(.up))
                        for pixel in first..<last {
                            let y = CGFloat(pixel) / scale
                            let shift = LensDepth.displacement(y: y + 0.5 / scale - center,
                                                               height: row.height, depth: strength)
                            var strip = context
                            strip.clip(to: Path(CGRect(x: origin.x - 12, y: y, width: 24, height: 1 / scale)),
                                       style: FillStyle(antialiased: false))
                            strip.draw(icon, at: CGPoint(x: origin.x, y: origin.y - shift))
                        }
                    }
                } symbols: {
                    ForEach(Tool.allCases) { tool in
                        Lucide(tool.icon, size: tool == selected ? 17 : 15)
                            .foregroundStyle(tool == selected ? Theme.ember : .white.opacity(0.87))
                            .tag(tool)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack {
            if solid {
                shape.fill(Color(hex: 0x3B3B42))
            } else if strength == 0 {
                shape.fill(.white.opacity(0.13))
            } else if #available(macOS 26, *) {
                shape.fill(.white.opacity(0.06)).glassEffect(.clear, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            if !solid {
                shape.fill(LinearGradient(colors: [
                    .white.opacity(0.14 * strength), .clear, .white.opacity(0.025),
                    .white.opacity(0.09 * strength)
                ], startPoint: .top, endPoint: .bottom))
                shape.strokeBorder(.white.opacity(0.13 * strength), lineWidth: 3)
                    .blur(radius: 1.5).clipShape(shape)
            }
            shape.strokeBorder(LinearGradient(colors: [
                .white.opacity(0.24 + strength * 0.62), .white.opacity(0.11),
                .white.opacity(0.04), .white.opacity(0.15 + strength * 0.51)
            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: solid ? 1.5 : 0.85)
        }
        .shadow(color: .black.opacity(0.26 * strength), radius: 4, y: 2)
    }
}
