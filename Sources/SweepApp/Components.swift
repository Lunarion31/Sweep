import SwiftUI
import SweepCore

// MARK: - Theme

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

enum Theme {
    static let ember = Color(hex: 0xFF936B)
    static let accent = Color(hex: 0xB5ABFF)
    static let bg = Color(hex: 0x0A0A0C)
    static let sidebar = Color(hex: 0x101013)
    static let card = Color(hex: 0x141418)
    static let cardHi = Color(hex: 0x1C1C21)
    static let line = Color.white.opacity(0.07)
    static let text2 = Color.white.opacity(0.68)
    static let text3 = Color.white.opacity(0.51)
    static let safe = Color(hex: 0x3DDC97)
    static let review = Color(hex: 0xFFB547)
    static let danger = Color(hex: 0xFF5A5F)

    static func color(_ groupID: String) -> Color {
        switch groupID {
        case "apps": Color(hex: 0x4F8CFF)
        case "appData": Color(hex: 0x76BFFF)
        case "ios": Color(hex: 0xDAD85F)
        case "messages": Color(hex: 0x76DAB9)
        case "developer": Color(hex: 0x3DDC97)
        case "documents": Color(hex: 0x2EC4D6)
        case "photos": Color(hex: 0xFF6FB5)
        case "movies": Color(hex: 0xA77BFF)
        case "music": Color(hex: 0xFFC93C)
        case "caches": Color(hex: 0xFF9F43)
        case "trash": Color(hex: 0xFF5A5F)
        default: Color(hex: 0x8A8F98)
        }
    }

    static func color(forSource s: String) -> Color {
        switch s {
        case "Clean Up": color("caches")
        case "Large Files": color("apps")
        case "Duplicates": color("movies")
        case "Storage Map": color("documents")
        default: color("other")
        }
    }
}

/// Use the same family for headings and labels, with a companion mono for paths and sizes.
func uiFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .custom("Space Grotesk", size: size).weight(weight)
}

func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .custom("JetBrains Mono", size: size).weight(weight)
}

struct CardStyle: ViewModifier {
    var padding: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line))
    }
}
extension View { func card(padding: CGFloat = 18) -> some View { modifier(CardStyle(padding: padding)) } }

struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text.uppercased())
            .font(mono(9.5, .semibold)).tracking(0.6)
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct SectionLabel: View {
    let title: String
    var value: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            Text(title.uppercased()).font(mono(10.5, .medium)).tracking(1.2).foregroundStyle(Theme.text3)
            if let value { Text(value).font(mono(10.5, .medium)).foregroundStyle(Theme.text2) }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

/// Square checkbox that matches the dark theme.
struct Check: View {
    let on: Bool
    var mixed = false
    var color: Color = .white
    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .strokeBorder(on || mixed ? color.opacity(0.8) : Color.white.opacity(0.22), lineWidth: 1.2)
            .background(RoundedRectangle(cornerRadius: 5).fill(on ? color.opacity(0.2) : .clear))
            .overlay {
                if on { Image(systemName: "checkmark").font(uiFont(9, .bold)).foregroundStyle(color) }
                else if mixed { RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 7, height: 2) }
            }
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
    }
}

// MARK: - Particle bar

struct BarSegment: Identifiable, Equatable {
    let id: String
    let bytes: Int64
}

/// Holds the flying particles. Drawn by `ParticleBar`; not observed, so updates don't re-render SwiftUI.
final class ParticleField {
    struct Particle {
        var x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat, size: CGFloat
        let color: Color
        let born: Date
        let life: Double
    }
    var particles: [Particle] = []
    var pending: [(id: String, fraction: Double)] = []

    /// Dissolve the right-hand `fraction` of a segment's blocks.
    func dissolve(_ id: String, fraction: Double) { pending.append((id, min(1, max(0.02, fraction)))) }
}

struct ParticleBar: View {
    let segments: [BarSegment]
    let capacity: Int64
    var highlighted: String? = nil
    var scanning = false
    var cell: CGFloat = 4
    var gap: CGFloat = 0.75
    var field: ParticleField? = nil
    private let overflow: CGFloat = 36  // room above the bar for particles to drift into

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { tl in
            Canvas { ctx, size in draw(ctx, size: size, now: tl.date) }
        }
        .padding(.top, -overflow)
        .allowsHitTesting(false)
    }

    private func hash(_ c: Int, _ r: Int) -> Double {
        var h = UInt32(truncatingIfNeeded: c &* 73_856_093 ^ r &* 19_349_663)
        h ^= h >> 13; h = h &* 0x5bd1e995; h ^= h >> 15
        return Double(h % 1000) / 1000
    }

    private func draw(_ ctx: GraphicsContext, size: CGSize, now: Date) {
        let pad: CGFloat = 4
        let area = CGRect(x: pad, y: overflow + pad, width: size.width - pad * 2, height: size.height - overflow - pad * 2)
        let step = cell + gap
        let cols = max(1, Int((area.width + gap) / step))
        let rows = max(1, Int((area.height + gap) / step))
        let t = now.timeIntervalSinceReferenceDate
        let perCol = Double(max(capacity, 1)) / Double(cols)

        // Round cumulative boundaries so several small groups never inflate the used total.
        var ranges: [(seg: BarSegment, range: Range<Int>)] = []
        var col = 0
        var running: Int64 = 0
        for segment in segments where segment.id != Breakdown.otherID {
            running += segment.bytes
            let end = min(cols, Int((Double(running) / perCol).rounded()))
            if end > col { ranges.append((segment, col..<end)) }
            col = end
        }
        let other = segments.first { $0.id == Breakdown.otherID }
        let usedEnd = min(cols, Int((Double(running + (other?.bytes ?? 0)) / perCol).rounded()))
        let otherRange = col..<usedEnd

        func rect(_ c: Int, _ r: Int) -> CGRect {
            CGRect(x: area.minX + CGFloat(c) * step, y: area.minY + CGFloat(r) * step, width: cell, height: cell)
        }
        func blockRect(_ range: Range<Int>) -> CGRect {
            CGRect(x: area.minX + CGFloat(range.lowerBound) * step - 2.5, y: area.minY - 2.5,
                   width: CGFloat(range.count) * step - gap + 5, height: CGFloat(rows) * step - gap + 5)
        }

        // Free space and the gaps between blocks
        for c in 0..<cols where !ranges.contains(where: { $0.range.contains(c) }) && !otherRange.contains(c) {
            for r in 0..<rows { ctx.fill(Path(rect(c, r)), with: .color(.white.opacity(0.035))) }
        }

        // System & other: quiet grey texture
        if let other {
            let lit = highlighted == other.id
            let dim = highlighted != nil && !lit
            for c in otherRange {
                for r in 0..<rows {
                    let h = hash(c, r)
                    let a = (lit ? 0.42 : (dim ? 0.06 : 0.13)) + 0.05 * sin(t * 0.8 + h * 6.283)
                    ctx.fill(Path(rect(c, r)), with: .color(.white.opacity(a)))
                }
            }
        }

        // Named blocks: square, flush, glowing cells
        for (seg, range) in ranges {
            let color = Theme.color(seg.id)
            let dim = highlighted != nil && highlighted != seg.id
            let lit = highlighted == seg.id
            // One glow per block: cells are drawn into a layer, then the layer gets the shadow.
            ctx.drawLayer { layer in
                layer.addFilter(.shadow(color: color.opacity(dim ? 0 : (lit ? 0.95 : 0.65)), radius: lit ? 10 : 6))
                for c in range {
                    for r in 0..<rows {
                        let h = hash(c, r)
                        let twinkle = 0.5 + 0.5 * sin(t * (0.9 + h * 1.4) + h * 6.283)
                        let a = dim ? 0.12 : (lit ? 0.85 + 0.15 * twinkle : 0.55 + 0.4 * twinkle)
                        layer.fill(Path(rect(c, r)), with: .color(color.opacity(a)))
                    }
                }
            }
        }
        col = usedEnd

        // Scanning front: a shimmering column right after the last measured block.
        if scanning && col < cols {
            for r in 0..<rows {
                let a = 0.25 + 0.6 * abs(sin(t * 7 + Double(r) * 0.7))
                var g = ctx
                g.addFilter(.shadow(color: .white.opacity(0.6), radius: 4))
                g.fill(Path(roundedRect: rect(col, r), cornerRadius: 0), with: .color(.white.opacity(a)))
            }
        }

        guard let field else { return }

        // Turn dissolve requests into particles.
        for req in field.pending {
            guard let (_, range) = ranges.first(where: { $0.seg.id == req.id }) else { continue }
            let n = max(1, Int((Double(range.count) * req.fraction).rounded()))
            let color = Theme.color(req.id)
            for c in (range.upperBound - n)..<range.upperBound {
                for r in 0..<rows {
                    let h = hash(c, r)
                    let rc = rect(c, r)
                    field.particles.append(.init(x: rc.minX, y: rc.minY, vx: CGFloat(h - 0.5) * 50,
                                                 vy: -CGFloat(25 + h * 70), size: cell, color: color,
                                                 born: now.addingTimeInterval(h * 0.45 + Double(range.upperBound - c) * 0.01),
                                                 life: 0.9 + h * 0.9))
                }
            }
        }
        field.pending.removeAll()

        // Animate particles: drift up and sideways, shrink and fade.
        field.particles.removeAll { now.timeIntervalSince($0.born) > $0.life }
        for p in field.particles {
            let age = now.timeIntervalSince(p.born)
            guard age >= 0 else {
                ctx.fill(Path(roundedRect: CGRect(x: p.x, y: p.y, width: p.size, height: p.size), cornerRadius: 0), with: .color(p.color))
                continue
            }
            let k = age / p.life
            let x = p.x + p.vx * age + CGFloat(sin(age * 9 + Double(p.x))) * 3
            let y = p.y + p.vy * age - 18 * age * age
            let s = p.size * CGFloat(1 - k * 0.6)
            ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: s, height: s), cornerRadius: 1), with: .color(p.color.opacity(1 - k)))
        }
    }
}

// MARK: - Hold button

/// A shared segmented meter for disk usage and confirmation gestures.
struct MeterCells: Shape {
    let columns: Int
    let rows: Int

    func path(in rect: CGRect) -> Path {
        let dx = rect.width / CGFloat(columns)
        let dy = rect.height / CGFloat(rows)
        var path = Path()
        for column in 0..<columns {
            for row in 0..<rows {
                let cell = CGRect(x: CGFloat(column) * dx, y: CGFloat(row) * dy, width: dx, height: dy)
                path.addRoundedRect(in: cell.insetBy(dx: 0.6, dy: 0.4), cornerSize: CGSize(width: 1, height: 1))
            }
        }
        return path
    }
}

/// The grip, clock and result share a single drawing surface. Animation never
/// initiates an operation. Only the completed long-press recognizer does that.
struct HoldFace: View {
  enum Phase: Equatable {
    case idle
    case pressing(Double)
    case working
    case completed(Double)
  }
  let title: String
  let permanent: Bool
  let duration: Double
  let width: CGFloat
  let phase: Phase
  var reducedMotion = false

  private var progress: Double {
    switch phase {
    case .idle: return 0
    case .pressing(let elapsed): return min(1, max(0, elapsed / duration))
    case .working, .completed: return 1
    }
  }
  private var message: String {
    switch phase {
    case .idle: return title
    case .pressing(let elapsed):
      let seconds = max(0.1, (max(0, duration - elapsed) * 10).rounded(.up) / 10)
      return (permanent ? "Deleting in " : "Moving in ") + String(format: "%.1f s", seconds)
    case .working: return permanent ? "Deleting…" : "Moving…"
    case .completed: return permanent ? "Deleted" : "Moved to Trash"
    }
  }
  private var completion: Double? {
    if case .completed(let elapsed) = phase { return elapsed }
    return nil
  }
  var body: some View {
    let height = min(52, max(38, width * 52 / 334))
    let outline = RoundedRectangle(cornerRadius: height * 0.26, style: .continuous)
    ZStack {
      Color(hex: 0x1A1A1E)
      Canvas { context, size in
        let count = max(10, Int((size.width / 18.55).rounded()))
        let stride = (size.width + 2) / CGFloat(count)
        let step = (stride - 2) / 5
        let rows = Int((size.height / step).rounded())
        let dy = size.height / CGFloat(rows)
        let head = progress * Double(count)
        let elapsed = completion ?? 0
        for i in 0..<count {
          let distance = head - Double(i)
          let wave = reducedMotion ? 0 : max(0, 1 - abs(distance - 1.5) / 1.35)
          let settled = completion == nil ? 0 : min(1, max(0, (elapsed - Double(i) * 0.017) * 6))
          for row in 0..<rows {
            for column in 0..<5 {
              let hash = (i * 1777 + row * 197 + column * 89 + row * column * 23) % 101
              let noise = Double(hash) / 101
              let x = CGFloat(i) * stride + CGFloat(column) * step
              let y = CGFloat(row) * dy
              let lit = distance > (reducedMotion ? 0.5 : noise)
              let base = 0.040 + 0.028 * noise
              let cell = CGRect(x: x, y: y, width: step, height: dy)
              let gap = max(0.12, 0.34 - 0.22 * settled)
              let extra = settled * 0.5
              let rect = cell.insetBy(dx: gap, dy: gap)
                .insetBy(dx: column == 0 || column == 4 ? -extra / 2 : 0, dy: 0)
                .offsetBy(dx: column == 0 ? -extra / 2 : column == 4 ? extra / 2 : 0, dy: 0)
              let color: Color
              if lit {
                let variation = (noise - 0.5) * (1 - settled) * 1.35
                let flash = wave * (1 - settled)
                color = Color(
                  .sRGB, red: min(1, 0.92 + variation * 0.32 + flash * 0.12),
                  green: 0.38 + variation * 0.32 + flash * 0.31 + settled * 0.07,
                  blue: 0.40 + variation * 0.31 + flash * 0.26 + settled * 0.06)
              } else {
                color = .white.opacity(base)
              }
              context.fill(Path(roundedRect: rect, cornerRadius: 0.32), with: .color(color))
            }
          }
        }
      }
      HStack(spacing: 8) {
        if completion != nil {
          Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold))
        }
        Text(message).font(.system(size: width >= 280 ? 14 : 12.5, weight: .regular))
          .monospacedDigit()
          .lineLimit(1).minimumScaleFactor(0.88)
      }
      .foregroundStyle(.white)
      .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
    }
    .frame(width: width, height: height)
    .clipShape(outline)
    .overlay(outline.strokeBorder(.white.opacity(0.035)))
    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
    .scaleEffect(!reducedMotion && progress > 0 && completion == nil ? 0.98 : 1)
    .animation(.spring(duration: 0.18, bounce: 0.12), value: phase == .idle || completion != nil)
  }
}

struct HoldButton: View {
  let title: String
  var permanent = false
  var duration: Double = 1.5
  var width: CGFloat = 334
  var disabled = false
  var completed: Date? = nil
  let action: () -> Void

  @State private var started: Date?
  @State private var submitted = false
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  private var blocked: Bool { disabled || completed != nil }
  private func phase(_ now: Date) -> HoldFace.Phase {
    if let completed { return .completed(now.timeIntervalSince(completed)) }
    if submitted && disabled { return .working }
    if let started { return .pressing(now.timeIntervalSince(started)) }
    return .idle
  }
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 45, paused: started == nil && completed == nil)) {
      tick in
      HoldFace(
        title: title, permanent: permanent, duration: duration, width: width,
        phase: phase(tick.date), reducedMotion: reducedMotion)
    }
    .opacity(disabled && !submitted && completed == nil ? 0.45 : 1)
    .contentShape(RoundedRectangle(cornerRadius: 12))
    .onLongPressGesture(
      minimumDuration: duration, maximumDistance: 40,
      pressing: { pressing in
        started = pressing && !blocked ? Date() : nil
      },
      perform: {
        guard !blocked else { return }
        started = nil
        submitted = true
        action()
      }
    )
    .onChange(of: blocked) { _, value in
      started = nil
      if !value { submitted = false }
    }
    .onChange(of: completed) { _, _ in submitted = false }
    .accessibilityElement()
    .accessibilityLabel(title)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { if !blocked { action() } }
    .disabled(blocked)
    .help("Hold to confirm. Release early to cancel.")
  }
}

struct GhostButton: View {
    let title: String
    var symbol: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(uiFont(11)) }
                Text(title).font(uiFont(12, .medium))
            }
            .padding(.horizontal, 11).padding(.vertical, 6)
            .foregroundStyle(.white.opacity(0.85))
            .glassCapsule(interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A big number that rolls when it changes.
struct Counter: View {
    let bytes: Int64
    var size: CGFloat = 30
    var body: some View {
        let parts = FS.format(bytes).split(separator: " ")
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(String(parts.first ?? "0")).font(uiFont(size, .semibold)).monospacedDigit()
                .contentTransition(.numericText(value: Double(bytes)))
            Text(String(parts.dropFirst().joined(separator: " "))).font(mono(size * 0.58, .bold)).foregroundStyle(Theme.text2)
        }
        .animation(.snappy(duration: 0.6), value: bytes)
    }
}

// MARK: - Liquid Glass (macOS 26+), with a solid fallback

extension View {
    @ViewBuilder func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(interactive ? Glass.regular.tint(tint).interactive() : Glass.regular.tint(tint), in: Capsule())
        } else {
            self.background(Color(hex: 0x1A1A1F).opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
        }
    }
}
