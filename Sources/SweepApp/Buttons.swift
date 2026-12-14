import SwiftUI
import Vitrum

// MARK: - Button design system
//
// Every ordinary button in Sweep is drawn by `SweepButtonStyle`. Pick a role for emphasis and a
// size for density; states (hover, pressed, focus, selected, loading, disabled) come for free.
//
//   Button("Rescan", systemImage: "arrow.clockwise") { … }                 // secondary (the default)
//   Button("Install and Relaunch") { … }.buttonStyle(.sweep(.primary))
//   Button("Remove key") { … }.buttonStyle(.sweep(.destructive, size: .small))
//   Button("Back", systemImage: "arrow.left") { … }.buttonStyle(.sweep(.icon))
//   Button("Show less") { … }.buttonStyle(.sweep(.plain))
//
// `.sweepControls()` makes secondary the default inside a window, sheet or panel.
// Rows, tiles and checkboxes whose label is the whole control keep `.buttonStyle(.plain)`.

enum SweepRole: Equatable {
    /// The one principal action in a view.
    case primary
    /// Ordinary actions.
    case secondary
    /// Actions that remove or discard something.
    case destructive
    /// Icon-only controls. Give the button a text title so VoiceOver can read it.
    case icon
    /// Inline, low-emphasis text actions. Inherits the surrounding text color.
    case plain
}

enum SweepSize {
    case small, regular, large

    var height: CGFloat { switch self { case .small: 24; case .regular: 30; case .large: 38 } }
    var font: Font { switch self { case .small: uiFont(11.5, .medium); case .regular: uiFont(12.5, .medium); case .large: uiFont(14, .semibold) } }
    var iconSize: CGFloat { switch self { case .small: 10.5; case .regular: 12; case .large: 14 } }
    var padding: CGFloat { switch self { case .small: 9; case .regular: 12; case .large: 18 } }
}

/// Colors and strengths shared by buttons and other glass controls.
enum ButtonTokens {
    static let primaryTint = Theme.accent
    static let primaryText = Theme.bg
    static let destructiveTint = Theme.danger
    static let neutralText = Color.white.opacity(0.88)
    /// Solid fill when glass is unavailable or Reduce Transparency is on.
    static let solid = Color(hex: 0x1C1C22)
    static let disabledOpacity = 0.42
    static let hoverLift = 0.06
    static let pressedScale = 0.97
    static let spacing: CGFloat = 5
}

/// The glass (or solid) background every button role draws on.
struct ButtonSurface: View {
    var role: SweepRole
    var selected = false
    var hovered = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var backdrop: [Color] {
        switch role {
        case .primary: [.white, Theme.accent]
        case .destructive: [Color(hex: 0xDB3447), Color(hex: 0x780B1C)]
        default: [Color(hex: 0x424249), Theme.card]
        }
    }

    var body: some View {
        let shape = Capsule(style: .continuous)
        let finish: GlassFinish = switch role {
        case .primary: .ice
        case .destructive: .red
        case .icon: selected ? .ice : .clear
        default: selected ? .ice : .smoke
        }
        ZStack {
            if role == .plain {
                Color.clear
            } else if opaque {
                shape.fill(role == .primary ? ButtonTokens.primaryTint
                           : role == .destructive ? ButtonTokens.destructiveTint.opacity(0.28)
                           : selected ? Theme.accent.opacity(0.3) : ButtonTokens.solid)
            } else {
                GlassScene {
                    LinearGradient(colors: backdrop,
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                } content: {
                    Color.clear.vitrum(finish, radius: 999, frost: false)
                }
                .clipShape(shape)
            }
            if role != .plain {
                shape.fill(Color.white.opacity(hovered ? ButtonTokens.hoverLift : 0))
                if opaque || contrast == .increased {
                    shape.strokeBorder(Color.white.opacity(contrast == .increased ? 0.35 : 0.1),
                                       lineWidth: contrast == .increased ? 1.5 : 1)
                }
            }
        }
    }
}

struct SweepButtonStyle: ButtonStyle {
    var role: SweepRole = .secondary
    var size: SweepSize = .regular
    var loading = false
    var selected = false
    /// Stretch to the available width (for buttons in narrow columns).
    var fill = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, style: self)
    }

    private struct Face: View {
        let configuration: Configuration
        let style: SweepButtonStyle
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let size = style.size
            let isIcon = style.role == .icon
            HStack(spacing: ButtonTokens.spacing) {
                if style.loading {
                    Image(systemName: "circle.dotted")
                        .font(.system(size: size.iconSize, weight: .bold))
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                        .accessibilityLabel("Loading")
                        .frame(width: size.iconSize + 4, height: size.iconSize + 4)
                }
                if !(isIcon && style.loading) {
                    configuration.label
                        .labelStyle(SweepLabelStyle(iconOnly: isIcon, iconSize: size.iconSize))
                }
            }
            .font(size.font)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, style.role == .plain ? 0 : isIcon ? 0 : size.padding)
            .frame(minWidth: isIcon ? size.height : nil, maxWidth: style.fill ? .infinity : nil)
            .frame(height: style.role == .plain ? nil : size.height)
            .background { ButtonSurface(role: style.role, selected: style.selected, hovered: hovered && enabled) }
            .overlay {
                if focused && style.role != .plain {
                    Capsule(style: .continuous).strokeBorder(Theme.accent.opacity(0.9), lineWidth: 2).padding(-2)
                }
            }
            .contentShape(Capsule(style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : ButtonTokens.disabledOpacity)
            .scaleEffect(configuration.isPressed && !reduceMotion && style.role != .plain ? ButtonTokens.pressedScale : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.72), value: configuration.isPressed)
            .onHover { hovered = $0 }
            .allowsHitTesting(!style.loading)
            .accessibilityAddTraits(style.selected ? .isSelected : [])
        }

        private var foreground: AnyShapeStyle {
            switch style.role {
            case .primary: AnyShapeStyle(ButtonTokens.primaryText)
            case .destructive: AnyShapeStyle(Color.white)
            case .plain: AnyShapeStyle(HierarchicalShapeStyle.primary.opacity(hovered && enabled ? 0.75 : 1))
            default: AnyShapeStyle(ButtonTokens.neutralText)
            }
        }
    }
}

/// Icon and title at shared sizes; icon-only buttons keep the title for accessibility.
struct SweepLabelStyle: LabelStyle {
    var iconOnly = false
    var iconSize: CGFloat = 12
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon.font(.system(size: iconSize, weight: .medium))
        } else {
            HStack(spacing: ButtonTokens.spacing) {
                configuration.icon.font(.system(size: iconSize, weight: .medium))
                configuration.title
            }
        }
    }
}

extension ButtonStyle where Self == SweepButtonStyle {
    static func sweep(_ role: SweepRole = .secondary, size: SweepSize = .regular,
                      loading: Bool = false, selected: Bool = false, fill: Bool = false) -> SweepButtonStyle {
        SweepButtonStyle(role: role, size: size, loading: loading, selected: selected, fill: fill)
    }
}

extension View {
    /// Makes Sweep's secondary button the default for every button in this view tree.
    func sweepControls() -> some View { buttonStyle(.sweep()) }
}
