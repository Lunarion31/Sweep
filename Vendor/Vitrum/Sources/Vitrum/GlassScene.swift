import SwiftUI
import Metal

public struct GlassOptics: Equatable, Sendable {
    public let index: Float
    public let abbe: Float?
    public let absorption: Float

    public static let signature = GlassOptics()
    public static let physical = GlassOptics(abbe: 60)

    public init(index: Float = 1.5, abbe: Float? = nil, absorption: Float = 0.002) {
        precondition((1...2.4).contains(index) && (0...0.03).contains(absorption))
        precondition(abbe.map { $0.isFinite && $0 >= 1 } ?? true)
        self.index = index
        self.abbe = abbe
        self.absorption = absorption
    }

    // Fit a two-term Cauchy curve at the C, d and F spectral lines.
    var indices: SIMD3<Float> {
        guard let abbe else { return SIMD3(index - 0.012, index, index + 0.012) }
        let c: Float = 656.27, d: Float = 587.56, f: Float = 486.13
        let b = (index - 1) / (abbe * (1/(f*f) - 1/(c*c)))
        func n(_ w: Float) -> Float { index + b * (1/(w*w) - 1/(d*d)) }
        return SIMD3(n(c),index,n(f))
    }
}

struct OpticalSurface {
    let bounds: Anchor<CGRect>
    let finish: GlassFinish
    let radius: CGFloat
    let frost: Bool
    let card: Bool
}

struct SurfaceList: PreferenceKey {
    static var defaultValue: [OpticalSurface] { [] }
    static func reduce(value: inout [OpticalSurface], nextValue: () -> [OpticalSurface]) {
        value.append(contentsOf: nextValue())
    }
}

extension EnvironmentValues {
    @Entry var vitrumScene = false
}

extension GlassFinish {
    var rgba: [Double] {
        switch self {
        case .smoke: [0.32,0.32,0.35,0.55]
        case .clear: [1,1,1,0]
        case .ice: [0.56,0.83,1,0.52]
        case .amber: [1,0.61,0.23,0.62]
        case .red: [1,0.065,0.085,0.96]
        }
    }

    func row(_ rect: CGRect, radius: CGFloat, frost: Bool, card: Bool) -> [Float] {
        let wide = self != .clear && self != .red
        let half = min(rect.width,rect.height)/2
        let r = min(max(0,radius),half)
        let bevel = min(half, wide ? 38.4 : 48, card ? max(1,r*0.95) : half)
        let thickness: Float = (wide ? 68 : 34) * (card ? 0.94 : 1)
        let gap: Float = (wide ? 42 : 14) * (card ? 1.5 : 1)
        return [Float(rect.midX),Float(rect.midY),Float(rect.width/2),Float(rect.height/2),
                Float(r),thickness,Float(bevel),gap] + rgba.map(Float.init) + [self == .red ? 0.17 : 0, frost ? 3.5 : 0]
    }
}

/// Provide a full-size, opaque SwiftUI backdrop. Foreground controls stay native.
public struct GlassScene<Backdrop: View, Content: View>: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private let optics: GlassOptics
    private let backdrop: Backdrop
    private let content: Content

    public init(optics: GlassOptics = .signature,
                @ViewBuilder backdrop: () -> Backdrop, @ViewBuilder content: () -> Content) {
        self.optics = optics
        self.backdrop = backdrop()
        self.content = content()
    }

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.vitrumScene, !opaque && metalAvailable)
            .backgroundPreferenceValue(SurfaceList.self) { surfaces in
                GeometryReader { proxy in
                    let rows = surfaces.flatMap { surface -> [Float] in
                        let rect = proxy[surface.bounds]
                        guard !rect.isEmpty else { return [] }
                        return surface.finish.row(rect, radius: surface.radius,
                                                  frost: surface.frost, card: surface.card)
                    }
                    let n = optics.indices
                    let shader = ShaderLibrary.bundle(.module).vitrumGlass(
                        .floatArray(rows), .float(Float(1/scale)), .float3(n.x,n.y,n.z),
                        .float(optics.absorption), .float(optics.abbe == nil ? 0 : 1),
                        .float2(proxy.size))
                    backdrop.frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .drawingGroup(opaque: true, colorMode: .nonLinear)
                        .layerEffect(shader, maxSampleOffset: proxy.size, isEnabled: !rows.isEmpty)
                }
                .allowsHitTesting(false)
            }
            .transformPreference(SurfaceList.self) { $0.removeAll() }
    }
}

private let metalAvailable = MTLCreateSystemDefaultDevice() != nil
