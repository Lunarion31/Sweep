import SwiftUI
import Vitrum

/// Leave the window clear under the sidebar so the glass has just one layer of diffusion.
private struct ClearWindow: NSViewRepresentable {
  final class Background: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.isOpaque = false
      window?.backgroundColor = .clear
    }
  }
  func makeNSView(context: Context) -> NSView { Background() }
  func updateNSView(_ view: NSView, context: Context) {}
}

// Control the backdrop once, so overlapping glass surfaces keep their original tints.
private enum GlassOpacity {
  static let key = "glassOpacity"
  static let standard = 1.0
}

private struct GlassShade: View {
  @AppStorage(GlassOpacity.key) private var amount = GlassOpacity.standard
  var body: some View {
    Theme.bg.opacity(amount).allowsHitTesting(false)
  }
}

struct AppearanceSettings: View {
  @AppStorage(LensDepth.key) private var depth = LensDepth.standard
  @Environment(\.colorSchemeContrast) private var contrast
  @AppStorage(GlassOpacity.key) private var amount = GlassOpacity.standard
  @Environment(\.accessibilityReduceTransparency) private var opaque

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      SettingHeader(icon: "circle.lefthalf.filled", title: "Appearance",
                    detail: opaque ? "Turn off Reduce Transparency in Accessibility settings to adjust the glass." : "Applies to every page, the sidebar and the menu bar panel.") {
        if !opaque {
          Button("Reset") {
            amount = GlassOpacity.standard
            depth = LensDepth.standard
          }
          .buttonStyle(.sweep(.plain)).foregroundStyle(Theme.accent)
          .disabled(amount == GlassOpacity.standard && depth == LensDepth.standard)
        }
      }
      if !opaque {
        Divider()
        VStack(spacing: 12) {
          slider("Glass opacity", $amount, "Clear", "Opaque")
          if contrast != .increased { slider("Sidebar lens", $depth, "Flat", "Deep") }
        }
        .padding(.leading, SettingHeader<EmptyView>.indent)
      }
    }.settingsCard()
  }

  private func slider(_ title: String, _ value: Binding<Double>, _ low: String, _ high: String) -> some View {
    HStack(spacing: 12) {
      Text(title).font(uiFont(12.5)).frame(width: 110, alignment: .leading)
      Text(low).font(uiFont(11.5)).foregroundStyle(Theme.text2).frame(width: 44, alignment: .trailing)
      Slider(value: value, in: 0...1) { Text(title) }.labelsHidden()
      Text(high).font(uiFont(11.5)).foregroundStyle(Theme.text2).frame(width: 50, alignment: .leading)
    }
  }
}

/// The menu bar widget keeps its own frosted material.
private struct DesktopMaterial: NSViewRepresentable {
  final class Backdrop: NSVisualEffectView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.isOpaque = false
      window?.backgroundColor = .clear
    }
  }
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = Backdrop()
    view.material = .sidebar
    view.blendingMode = .behindWindow
    view.state = .active
    return view
  }
  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension GeometryProxy {
  var windowCornerRadius: CGFloat? {
    #if compiler(>=6.4)
    if #available(macOS 27.0, *), let radius = concentricCornerRadii?.bottomLeading, radius > 0 { return radius }
    #endif
    return nil
  }
}

struct VitrumSidebarPane: View {
  static let standardRadius: CGFloat = 22
  var radius = standardRadius
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if opaque {
      shape.fill(Theme.cardHi)
    } else {
      // Outside a GlassScene, Vitrum draws system glass, so the desktop shows through.
      // Frosted, with a dark floor so white labels stay readable over light wallpapers.
      Color.clear.vitrum(.smoke, radius: radius, frost: true)
      .overlay { shape.fill(Color(hex: 0x0B0B0E).opacity(0.46)) }
      .overlay {
        shape.fill(LinearGradient(colors: [.white.opacity(0.07), .clear, .white.opacity(0.025)],
                                  startPoint: .top, endPoint: .bottom))
      }
      .clipShape(shape)
      .overlay {
        shape.strokeBorder(
          LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06), .white.opacity(0.16)],
                         startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: contrast == .increased ? 1.5 : 0.75)
      }
    }
  }
}

struct GlazeBackdrop: View {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  var body: some View {
    if opaque {
      Theme.sidebar
    } else {
      ZStack {
        DesktopMaterial()
        Color.black.opacity(0.44)
        LinearGradient(
          stops: [
            .init(color: Color(hex: 0x709BCA).opacity(0.30), location: 0),
            .init(color: Color(hex: 0x304564).opacity(0.15), location: 0.34),
            .init(color: .clear, location: 0.6),
            .init(color: Color(hex: 0xBD8966).opacity(0.22), location: 1),
          ], startPoint: .topLeading, endPoint: .bottomTrailing)
        GlassShade()
      }
    }
  }
}

private struct GlazeSurface: ViewModifier {
  var radius: CGFloat
  var pane: Bool
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content.background {
      if opaque {
        shape.fill(Theme.cardHi)
      } else if #available(macOS 26.0, *) {
        shape.fill(pane ? Color.white.opacity(0.045) : Color(hex: 0x17171C).opacity(0.74))
          .glassEffect(pane ? .clear : .regular, in: shape)
      } else {
        shape.fill(.ultraThinMaterial)
      }
    }
    .overlay {
      shape.strokeBorder(
        LinearGradient(
          colors: [
            .white.opacity(0.34), .white.opacity(0.055), .white.opacity(0.17),
          ], startPoint: .topLeading, endPoint: .bottomTrailing),
        lineWidth: contrast == .increased ? 1.5 : 0.75
      )
      .allowsHitTesting(false)
    }
  }
}

extension View {
  func glaze(_ radius: CGFloat, pane: Bool = false) -> some View {
    modifier(GlazeSurface(radius: radius, pane: pane))
  }

  func floatingSelection() -> some View {
    padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 10)
      .frame(maxWidth: 650)
      .glaze(24)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
      .padding(.horizontal, 22).padding(.bottom, 16).padding(.top, 8)
      .frame(maxWidth: .infinity)
      .background {
        LinearGradient(
          colors: [.clear, Theme.bg.opacity(0.85), Theme.bg], startPoint: .top, endPoint: .bottom
        )
        .allowsHitTesting(false)
      }
  }
}

/// Shared desktop tint behind the main window’s title and page content.
struct PageBackdrop: View {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast
  var body: some View {
    if opaque || contrast == .increased {
      Theme.bg
    } else {
      LinearGradient(
        colors: [Theme.bg.opacity(0.82), Theme.bg.opacity(0.43), Theme.bg.opacity(0.53)],
        startPoint: .top, endPoint: .bottom
      ).background(ClearWindow())
        .overlay { GlassShade() }
    }
  }
}
