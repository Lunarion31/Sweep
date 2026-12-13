import QuickLook
import SweepCore
import SwiftUI

private struct Block: Identifiable {
  let index: Int
  let bytes: Int64
  var rect = CGRect.zero
  var id: Int { index }

  // Split the longer edge at the closest balanced byte boundary.
  static func layout(_ items: ArraySlice<Block>, in bounds: CGRect) -> [Block] {
    guard var first = items.first else { return [] }
    if items.count == 1 {
      first.rect = bounds
      return [first]
    }
    let total = items.reduce(0.0) { $0 + Double($1.bytes) }
    var left = 0.0
    var best = Double.infinity
    var cut = items.startIndex
    for i in items.indices.dropLast() {
      left += Double(items[i].bytes)
      let delta = abs(total / 2 - left)
      if delta < best {
        best = delta
        cut = i
      }
    }
    let fraction = items[...cut].reduce(0.0) { $0 + Double($1.bytes) } / total
    let wide = bounds.width >= bounds.height
    let parts = bounds.divided(
      atDistance: fraction * (wide ? bounds.width : bounds.height),
      from: wide ? .minXEdge : .minYEdge)
    return layout(items[...cut], in: parts.slice) + layout(items[(cut + 1)...], in: parts.remainder)
  }
}

/// Keep the category color in the glass, with labels and cells above the refracting layer.
private struct MapSurface: ViewModifier {
  let tint: Color?
  let highlighted: Bool
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: tint == nil ? 20 : 16, style: .continuous)
    let color = tint ?? Color(hex: 0x585963)
    let solid = opaque || contrast == .increased
    content
      .clipShape(shape)
      .background {
        ZStack {
          if solid {
            shape.fill(Theme.card)
          } else if #available(macOS 26, *) {
            if let tint {
              shape.fill(.clear).glassEffect(.clear.tint(tint.opacity(0.18)).interactive(), in: shape)
            } else {
              shape.fill(.clear).glassEffect(.clear, in: shape)
            }
          } else {
            shape.fill(.ultraThinMaterial)
          }
          shape.fill(Color.black.opacity(tint == nil ? 0.45 : 0.25))
          shape.fill(LinearGradient(
            colors: [color.opacity(highlighted ? 0.44 : 0.30), color.opacity(0.095), color.opacity(0.21)],
            startPoint: .topLeading, endPoint: .bottomTrailing))
          if !solid {
            shape.fill(LinearGradient(stops: [
              .init(color: .white.opacity(highlighted ? 0.21 : 0.105), location: 0),
              .init(color: .clear, location: 0.25),
              .init(color: .clear, location: 0.85),
              .init(color: color.opacity(0.12), location: 1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing))
          }
        }.allowsHitTesting(false)
      }
      .overlay {
        shape.strokeBorder(LinearGradient(colors: [
          .white.opacity(0.57), color.opacity(0.42), .white.opacity(0.09),
          color.opacity(0.35), .white.opacity(0.42)
        ], startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: highlighted || solid ? 1.3 : 0.8)
          .allowsHitTesting(false)
      }
      .contentShape(shape)
      .animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: highlighted)
  }
}

struct Atlas: View {
  let location: URL
  let entries: [FolderEntry]
  let open: (FolderEntry) -> Void
  @Binding var pending: FolderEntry?
  @State private var focus: String?
  @State private var preview: URL?
  @State private var anchor = UnitPoint.center
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var total: Int64 { entries.reduce(0) { $0 + max(0, $1.size) } }
  private func tint(_ i: Int) -> Color {
    let palette: [UInt32] = [
      0x9986FF, 0x41CFD7, 0x559AFF, 0xFFA660, 0xF486B9, 0x4CE0AC, 0xE6C16D, 0xAB83D7, 0x6DC4FF,
    ]
    return i < 0 ? Color(hex: 0x888A9C) : Color(hex: palette[i % palette.count])
  }
  private func blocks(_ size: CGSize) -> [Block] {
    let sum = total
    var list: [Block] = []
    var rest = sum
    for (i, e) in entries.prefix(9).enumerated()
    where e.size > 0 && Double(e.size) >= Double(sum) * 0.018 {
      list.append(Block(index: i, bytes: e.size))
      rest -= e.size
    }
    if rest > 0 { list.append(Block(index: -1, bytes: rest)) }
    return Block.layout(list[...], in: CGRect(origin: .zero, size: size))
  }
  private func activate(_ entry: FolderEntry) {
    focus = nil
    if entry.isDirectory { open(entry) } else { preview = URL(fileURLWithPath: entry.path) }
  }
  @ViewBuilder private func menu(_ e: FolderEntry) -> some View {
    Button(e.isDirectory ? "Open folder" : "Quick Look") { activate(e) }
    PathMenu(path: e.path, quickCompress: true)
    Divider()
    Button("Move to Trash…") { pending = e }.disabled(
      e.size < 0 || !Protection.allowed(URL(fileURLWithPath: e.path)))
  }
  private func tile(_ block: Block, size: CGSize, remainder: Int, scroll: ScrollViewProxy)
    -> some View
  {
    let i = block.index
    let entry = entries.indices.contains(i) ? entries[i] : nil
    let name = entry?.name ?? "Other items"
    let rect = block.rect.insetBy(
      dx: min(3, block.rect.width / 4), dy: min(3, block.rect.height / 4))
    let color = tint(i)
    let key = entry?.path ?? "rest"
    let hot = focus == key
    let big = rect.width > 205 && rect.height > 140
    return Button {
      anchor = UnitPoint(x: rect.midX / max(1, size.width), y: rect.midY / max(1, size.height))
      if let entry {
        activate(entry)
      } else if entries.indices.contains(remainder) {
        withAnimation(.snappy) { scroll.scrollTo(entries[remainder].path, anchor: .top) }
      }
    } label: {
      ZStack(alignment: .topLeading) {
        Canvas { context, s in
          for x in stride(from: 4.0, to: s.width, by: 8) {
            for y in stride(from: 4.0, to: s.height, by: 8) {
              let power = (x / s.width + y / s.height) * 0.5
              context.fill(
                Path(CGRect(x: x, y: y, width: 4, height: 4)),
                with: .color(color.opacity(pow(power, 4) * 0.77)))
            }
          }
        }
        if rect.width > 48 && rect.height > 25 {
          VStack(alignment: .leading, spacing: 4) {
            if big {
              Image(systemName: entry?.isDirectory == true ? "folder.fill" : "square.grid.2x2.fill")
                .font(.system(size: 24)).foregroundStyle(color).padding(.bottom, 6)
            }
            Text(name).font(uiFont(big ? 23 : 12, .bold)).lineLimit(1).minimumScaleFactor(0.8)
              .truncationMode(.tail)
            if rect.height > 55 {
              Text(FS.format(block.bytes)).font(mono(big ? 15 : 11)).lineLimit(1)
                .minimumScaleFactor(0.75)
            }
            if big {
              Spacer()
              Text(
                (Double(block.bytes) / Double(max(total, 1))).formatted(
                  .percent.precision(.fractionLength(1)))
              )
              .font(uiFont(31,.medium))
            }
          }.padding(big ? 18 : 8)
            .shadow(color: .black.opacity(0.50), radius: 2, y: 1)
        }
      }
      .frame(width: max(0, rect.width), height: max(0, rect.height))
      .modifier(MapSurface(tint: color, highlighted: hot))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).help(name + " · " + FS.format(block.bytes))
      .onHover { inside in if inside { focus = key } else if hot { focus = nil } }
      .contextMenu { if let entry { menu(entry) } }
      .position(x: block.rect.midX, y: block.rect.midY)
      .id(key)
  }
  private func map(_ scroll: ScrollViewProxy) -> some View {
    GeometryReader { proxy in
      let tiles = blocks(proxy.size)
      ZStack {
        ForEach(tiles) { tile($0, size: proxy.size, remainder: tiles.count - 1, scroll: scroll) }
        if tiles.isEmpty { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      .id(location)
      .transition(
        reduceMotion ? .opacity : .scale(scale: 0.72, anchor: anchor).combined(with: .opacity)
      )
      .animation(.spring(duration: 0.35, bounce: 0.09), value: location)
    }
  }
  private var list: some View {
    let sum = total
    return ScrollView {
      LazyVStack(spacing: 3) {
        ForEach(Array(entries.enumerated()), id: \.element.path) { i, e in
          let color = tint(i < 9 && Double(e.size) >= Double(sum) * 0.018 ? i : -1)
          Button {
            activate(e)
          } label: {
            HStack(spacing: 10) {
              Image(systemName: e.isDirectory ? "folder.fill" : "doc.fill").foregroundStyle(color)
                .frame(width: 18)
              VStack(alignment: .leading, spacing: 5) {
                HStack {
                  Text(e.name).font(uiFont(12.5, .medium)).lineLimit(1).truncationMode(.middle)
                  Spacer()
                  if e.size < 0 {
                    ProgressView().controlSize(.mini)
                  } else {
                    Text(FS.format(e.size)).font(mono(11)).foregroundStyle(Theme.text2)
                  }
                }
                GeometryReader { g in
                  Capsule().fill(Theme.line).overlay(alignment: .leading) {
                    Capsule().fill(color).frame(
                      width: max(2, g.size.width * Double(e.size) / Double(max(1, sum))))
                  }
                }.frame(height: 3)
              }
              Image(systemName: e.isDirectory ? "chevron.right" : "eye").foregroundStyle(
                Theme.text3
              ).font(.caption2)
            }.padding(10).background(
              focus == e.path ? color.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9)
            )
            .contentShape(Rectangle())
          }.buttonStyle(.plain).id(e.path)
            .help(e.path + (e.untouchedForAYear ? " · Unchanged for over a year" : ""))
            .onHover { inside in
              if inside { focus = e.path } else if focus == e.path { focus = nil }
            }
            .contextMenu { menu(e) }
        }
      }
    }.padding(8).modifier(MapSurface(tint: nil, highlighted: false))
  }
  var body: some View {
    ScrollViewReader { scroll in
      GeometryReader { geo in
        let wide = geo.size.width > 776
        let layout =
          wide ? AnyLayout(HStackLayout(spacing: 15)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
          map(scroll).frame(height: wide ? nil : geo.size.height * 0.48)
          list.id(location).frame(width: wide ? max(310, geo.size.width * 0.38) : nil)
        }
      }
    }.quickLookPreview($preview)
  }
}
