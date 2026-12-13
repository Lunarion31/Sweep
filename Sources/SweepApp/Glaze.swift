import SwiftUI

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
  static let standard = 0.10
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
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("Glass opacity", systemImage: "circle.lefthalf.filled")
          .font(uiFont(14, .semibold))
        Spacer()
        Button("Reset") {
            amount = GlassOpacity.standard
            depth = LensDepth.standard
          }
          .buttonStyle(.sweep(.plain)).foregroundStyle(Theme.accent)
          .disabled(amount == GlassOpacity.standard && depth == LensDepth.standard)
      }
      if opaque {
        Text("Turn off Reduce Transparency in macOS Accessibility settings to adjust the glass opacity.")
          .foregroundStyle(Theme.text2)
      } else {
        HStack(spacing: 12) {
          Text("Clear")
          Slider(value: $amount, in: 0...1, step: 0.01) { Text("Glass opacity") }
            .labelsHidden()
          Text("Opaque")
        }.foregroundStyle(Theme.text2)
        Text("This applies to all pages, the sidebar and the menu bar panel.")
          .foregroundStyle(Theme.text2)
        if contrast != .increased {
          Divider()
          Label("Sidebar lens depth", systemImage: "circle.circle")
            .font(uiFont(14, .semibold))
          HStack(spacing: 12) {
            Text("Flat")
            Slider(value: $depth, in: 0...1, step: 0.01) { Text("Sidebar lens depth") }
              .labelsHidden()
            Text("Deep")
          }.foregroundStyle(Theme.text2)
        }
      }
    }.font(uiFont(12)).card()
  }
}

struct ClearSidebarBackdrop: View {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast
  var body: some View {
    if opaque {
      Theme.sidebar
    } else {
      Color.black.opacity(contrast == .increased ? 0.66 : 0.22)
        .background(ClearWindow())
        .overlay { GlassShade() }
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
