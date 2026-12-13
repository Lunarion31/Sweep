import SwiftUI

/// The folded pocket and its contents share a local coordinate space so the portion
/// of the paper behind the cover can be diffused independently.
struct FolderArtwork: View {
    enum Kind {
        case large, duplicates, compress, archives, history, smart, apps
        var color: Color {
            switch self {
            case .large: Theme.color("documents")
            case .duplicates: Theme.accent
            case .compress: Theme.ember
            case .archives: Theme.color("music")
            case .history: Theme.safe
            case .smart: Color(hex: 0x76BFFF)
            case .apps: Theme.color("apps")
            }
        }
        var symbol: String {
            switch self {
            case .large: "arrow.up.left.and.arrow.down.right"
            case .duplicates: "square.on.square"
            case .compress: "arrow.down.right.and.arrow.up.left"
            case .archives: "archivebox"
            case .history: "clock.arrow.circlepath"
            case .smart: "sparkles"
            case .apps: "app.badge"
            }
        }
    }

    let kind: Kind
    var active = false
    var working = false
    @State private var hovered = false
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    private var open: Bool { active || hovered || working }
    private var tint: Color { kind.color }
    private var pocket: some Shape { RoundedRectangle(cornerRadius: 19, style: .continuous) }
    private var travel: CGFloat { still ? 0 : open ? 1 : 0 }

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [tint.opacity(open ? 0.27 : 0.16), .clear],
                                         center: .center, startRadius: 0, endRadius: 108))
                .frame(width: 216, height: 216).scaleEffect(x: 1, y: 0.13).offset(y: 91)
            ZStack {
                pocket.fill(LinearGradient(colors: [tint.opacity(0.65), Theme.cardHi],
                                           startPoint: .top, endPoint: .bottom))
                    .overlay(pocket.stroke(.white.opacity(0.24), lineWidth: 1))
                    .frame(width: 174, height: 118).offset(y: 14)
                papers
                ZStack {
                    if opaque || contrast == .increased {
                        pocket.fill(Theme.cardHi)
                    } else {
                        papers.blur(radius: 6).offset(y: -26).opacity(0.55)
                    }
                    FrostedFinish(tint: tint)
                    HStack(alignment: .bottom) {
                        Image(systemName: kind.symbol).font(.system(size: 19, weight: .medium))
                        Spacer()
                        if kind == .archives || kind == .compress {
                            Text("7Z").font(mono(14, .bold))
                        } else {
                            HStack(spacing: 3) {
                                ForEach(0..<7) { i in
                                    Capsule().frame(width: 1.5, height: i % 3 == 0 ? 10 : 6)
                                }
                            }
                        }
                    }.foregroundStyle(.white.opacity(0.92)).shadow(radius: 2)
                        .padding(17).frame(width: 184, height: 102, alignment: .bottom)
                }
                .frame(width: 184, height: 102)
                .background(Theme.card.opacity(0.82))
                .clipShape(pocket)
                .overlay(pocket.stroke(LinearGradient(colors: [.white.opacity(0.79), tint.opacity(0.35),
                    .white.opacity(0.10), tint.opacity(0.57)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
                .drawingGroup()
                .scaleEffect(x: 1 + travel * 0.04, y: 1 - travel * 0.12, anchor: .bottom)
                .offset(y: 26)
                if working && !still {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { time in
                        let phase = sin(time.date.timeIntervalSinceReferenceDate * 3)
                        Capsule().fill(LinearGradient(colors: [.clear, tint, .white, tint, .clear],
                                                       startPoint: .leading, endPoint: .trailing))
                            .frame(width: 218, height: 1.5).shadow(color: tint, radius: 5)
                            .offset(y: phase * 70)
                    }
                }
            }
            .offset(y: (appeared || still ? 0 : 9) - travel * 4)
        }
        .frame(width: 260, height: 224)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onAppear { appeared = true }
        .animation(still ? nil : .spring(response: 0.46, dampingFraction: 0.78), value: open)
        .animation(still ? nil : .spring(response: 0.52, dampingFraction: 0.74), value: appeared)
        .accessibilityHidden(true)
    }

    private var papers: some View {
        ZStack {
            ForEach(0..<2) { i in
                let side: CGFloat = i == 0 ? -1 : 1
                let illustrated = kind == .duplicates || (i == 1 && kind != .history)
                RoundedRectangle(cornerRadius: 9)
                    .fill(LinearGradient(colors: [.white, Color(hex: 0xC9CBD3)], startPoint: .top, endPoint: .bottom))
                    .overlay {
                        if illustrated {
                            StampLandscape(tint: tint).padding(6)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Capsule().fill(tint).frame(width: 26, height: 5)
                                ForEach(0..<6) { j in
                                    Capsule().fill(.black.opacity(0.15)).frame(width: j % 3 == 1 ? 51 : 67, height: 3)
                                }
                                Spacer()
                            }.padding(.top, 14)
                        }
                    }
                    .frame(width: 99, height: 119)
                    .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                    .rotationEffect(.degrees(side * (5 + travel * 9)), anchor: .bottom)
                    .offset(x: side * (18 + travel * 9), y: -16 - travel * 14 + (i == 0 && kind != .duplicates ? 10 : 0))
            }
        }.frame(width: 184, height: 180)
    }
}

private struct StampLandscape: View {
    let tint: Color
    var body: some View {
        Canvas { ctx, size in
            let bounds = CGRect(origin: .zero, size: size)
            ctx.clip(to: Path(roundedRect: bounds, cornerRadius: 4))
            ctx.fill(Path(bounds), with: .linearGradient(Gradient(colors: [tint, .white]),
                     startPoint: .zero, endPoint: CGPoint(x: 0, y: 75)))
            ctx.fill(Path(ellipseIn: CGRect(x: 53, y: 10, width: 19, height: 19)), with: .color(.white))
            for i in 0..<3 {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: size.height))
                for x in 0...Int(size.width) {
                    let u = Double(x) / size.width
                    let y = 42 + Double(i) * 15 + 10 * sin(6 * u + Double(i) * 2) + 3 * sin(17 * u)
                    ridge.addLine(to: CGPoint(x: Double(x), y: y))
                }
                ridge.addLine(to: CGPoint(x: size.width, y: size.height))
                ridge.closeSubpath()
                ctx.fill(ridge, with: .color(Theme.bg.opacity(0.26 + Double(i) * 0.2)))
            }
            var dots = Path()
            for y in stride(from: 0, to: Int(size.height), by: 3) {
                for x in stride(from: 0, to: Int(size.width), by: 3) {
                    dots.addEllipse(in: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.2, height: 1.2))
                }
            }
            ctx.fill(dots, with: .color(.black.opacity(0.18)))
        }
    }
}

struct SegmentedActivity: View {
    let tint: Color
    var percent: Int?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: still || percent != nil)) { time in
            Canvas { context, size in
                let count = max(1, Int(size.width / 6))
                let step = size.width / CGFloat(count)
                let center = 0.5 + 0.5 * sin(time.date.timeIntervalSinceReferenceDate * 3)
                for i in 0..<count {
                    let x = (Double(i) + 0.5) / Double(count)
                    let brightness = still ? 0.65 : max(0, 1 - abs(x - center) * 4)
                    let level = percent.map { x <= Double($0) / 100 ? 1.0 : 0.0 } ?? brightness
                    let rect = CGRect(x: CGFloat(i) * step, y: 0, width: step - 2, height: size.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                                 with: .color(level == 0 ? .white.opacity(0.12) : tint.opacity(0.2 + 0.8 * level)))
                }
            }
        }.frame(height: 14).accessibilityHidden(true)
    }
}


/// Shared color wash and edge reflections for folder covers and Storage Map panes.
struct FrostedFinish: View {
    let tint: Color

    var body: some View {
        ZStack {
            LinearGradient(colors: [tint.opacity(0.38), tint.opacity(0.16), .black.opacity(0.48)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            LinearGradient(colors: [.white.opacity(0.26), .clear, .clear, .white.opacity(0.09)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .allowsHitTesting(false)
    }
}
