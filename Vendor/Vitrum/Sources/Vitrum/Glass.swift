import SwiftUI

public enum GlassFinish: String, CaseIterable, Sendable {
    case smoke, clear, ice, amber, red

    var tint: Color {
        if self == .clear { return .clear }
        let c = rgba
        return Color(red: c[0], green: c[1], blue: c[2]).opacity(c[3])
    }
}

public extension View {
    /// Applies the finish to the receiver's current bounds. Add padding first.
    func vitrum(_ finish: GlassFinish = .smoke, radius: CGFloat = 28,
                frost: Bool = true) -> some View {
        modifier(Surface(finish: finish, radius: radius, frost: frost))
    }
}

private struct Surface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.vitrumScene) private var scene
    let finish: GlassFinish
    let radius: CGFloat
    let frost: Bool
    var card = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: max(0, radius), style: .continuous)
        let blur = frost && finish != .clear
        Group {
            if opaque {
                content.background(finish.tint, in: shape)
                    .background(.black, in: shape)
            } else if scene {
                content.anchorPreference(key: SurfaceList.self, value: .bounds) {
                    [OpticalSurface(bounds: $0, finish: finish, radius: radius, frost: frost, card: card)]
                }
            } else if #available(iOS 26, macOS 26, *) {
                content.glassEffect((blur ? Glass.regular : Glass.clear).tint(finish.tint), in: shape)
            } else {
                content.background {
                    shape.fill(blur ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.black.opacity(0.13)))
                        .overlay(shape.fill(finish.tint))
                        .overlay(shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.75))
                }
            }
        }
        .foregroundStyle(.white)
        .contentShape(shape)
    }
}

public struct GlassButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let finish: GlassFinish
    private let icon: Bool

    public init(_ finish: GlassFinish = .smoke, icon: Bool = false) {
        self.finish = finish
        self.icon = icon
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, icon ? 0 : 22)
            .frame(minWidth: 52, minHeight: 52)
            .vitrum(finish, radius: 999, frost: false)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.72),
                       value: configuration.isPressed)
    }
}

public struct GlassCard<Content: View>: View {
    private let finish: GlassFinish
    private let frost: Bool
    private let content: Content

    public init(_ finish: GlassFinish = .smoke, frost: Bool = true,
                @ViewBuilder content: () -> Content) {
        self.finish = finish
        self.frost = frost
        self.content = content()
    }

    public var body: some View {
        content.padding(20).modifier(Surface(finish: finish, radius: 28, frost: frost, card: true))
    }
}
