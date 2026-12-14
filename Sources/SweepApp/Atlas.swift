import QuickLook
import SweepCore
import SwiftUI

private struct Block: Identifiable {
  let index: Int
  let bytes: Int64
  var rect = CGRect.zero
  let id: String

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

/// Keep the material and its reflected light behind the sharp foreground.
private struct MapSurface: ViewModifier {
  let tint: Color?
  let highlighted: Bool
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: tint == nil ? 20 : 16, style: .continuous)
    let color = tint ?? Color(hex: 0x757988)
    let solid = opaque || contrast == .increased
    content
      .clipShape(shape)
      .background {
        ZStack {
          if solid {
            Theme.card
            color.opacity(highlighted ? 0.28 : 0.12)
          } else {
            Rectangle().fill(.ultraThinMaterial)
            Theme.bg.opacity(tint == nil ? 0.55 : 0.24)
            color.opacity(tint == nil ? 0.06 : (highlighted ? 0.30 : 0.21))
            LinearGradient(colors: [.white.opacity(0.065), .clear, .black.opacity(0.08)],
                           startPoint: .top, endPoint: .bottom)
          }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
      }
      .overlay {
        shape.strokeBorder(LinearGradient(colors: [
          .white.opacity(0.38), color.opacity(0.30), .white.opacity(0.09), color.opacity(0.26)
        ], startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: highlighted || solid ? 1.4 : 0.8)
          .allowsHitTesting(false)
      }
      .contentShape(shape)
      .animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: highlighted)
  }
}

private struct MapFolder: View {
  let tint: Color
  let open: Bool
  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let pocket = RoundedRectangle(cornerRadius: 5, style: .continuous)
    ZStack(alignment: .bottom) {
      pocket.fill(tint.gradient).frame(width: 33, height: 23)
      ForEach(0..<2) { index in
        let side: CGFloat = index == 0 ? -1 : 1
        RoundedRectangle(cornerRadius: 3)
          .fill(.white.opacity(index == 0 ? 0.72 : 0.95))
          .frame(width: 19, height: 21)
          .rotationEffect(.degrees(side * (open && !still ? 14 : 5)))
          .offset(x: side * 4, y: open && !still ? -8 : -5)
      }
      pocket.fill(tint.opacity(opaque || contrast == .increased ? 1 : 0.78))
        .background(.thinMaterial, in: pocket)
        .overlay { FrostedFinish(tint: tint).clipShape(pocket) }
        .overlay { pocket.strokeBorder(.white.opacity(0.52), lineWidth: 0.7) }
        .frame(width: 35, height: 18)
    }
    .frame(width: 36, height: 31, alignment: .bottom)
    .animation(still ? nil : .spring(duration: 0.32, bounce: 0.15), value: open)
    .accessibilityHidden(true)
  }
}

// Resolve fonts once per snapshot instead of rebuilding the label on each animation frame.
private struct TileLabel: View {
  let name: String
  let sizeText: String
  let share: String
  let directory: Bool
  let other: Bool
  let tint: Color
  let hot: Bool
  let showSize: Bool
  let expansion: CGFloat

  var body: some View {
    let amount = min(1, max(0, expansion))
    VStack(alignment: .leading, spacing: 4) {
      if amount > 0 {
        Group {
          if directory {
            MapFolder(tint: tint, open: hot)
          } else {
            Image(systemName: other ? "square.grid.2x2.fill" : "doc.fill")
              .font(.system(size: 24)).foregroundStyle(tint)
          }
        }
        .scaleEffect(0.8 + 0.2 * amount, anchor: .topLeading)
        .opacity(amount)
        .frame(height: max(0, 41 * amount - 4), alignment: .topLeading)
      }
      Text(name).font(uiFont(12 + 11 * amount, .bold)).lineLimit(1)
        .minimumScaleFactor(0.8).truncationMode(.tail)
      if showSize {
        Text(sizeText).font(mono(11 + 4 * amount)).lineLimit(1).minimumScaleFactor(0.75)
      }
      if amount > 0 {
        Spacer(minLength: 0)
        Text(share).font(uiFont(23 + 8 * amount, .medium)).lineLimit(1)
          .minimumScaleFactor(0.75)
          // Keep changing digits legible while their container moves.
          .transaction { $0.animation = nil }
          .opacity(amount)
      }
    }
    .contentTransition(.interpolate)
    .padding(8 + 10 * amount)
    .shadow(color: .black.opacity(0.50), radius: 2, y: 1)
  }
}

struct Atlas: View {
  let location: URL
  let entries: [FolderEntry]
  let open: (FolderEntry) -> Void
  @Binding var pending: FolderEntry?
  @State private var asking: FolderEntry?
  @State private var focus: String?
  @State private var preview: URL?
  @State private var anchor = UnitPoint.center
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  // Hover changes should not rescan every entry for each tile's percentage.
  private let total: Int64
  init(location: URL, entries: [FolderEntry], open: @escaping (FolderEntry) -> Void,
       pending: Binding<FolderEntry?>) {
    self.location = location
    self.entries = entries
    self.open = open
    self._pending = pending
    self.total = entries.reduce(0) { $0 + max(0, $1.size) }
  }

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
      list.append(Block(index: i, bytes: e.size, id: e.path))
      rest -= e.size
    }
    if rest > 0 { list.append(Block(index: -1, bytes: rest, id: "rest")) }
    return Block.layout(list[...], in: CGRect(origin: .zero, size: size))
  }
  private func activate(_ entry: FolderEntry) {
    focus = nil
    if entry.isDirectory { open(entry) } else { preview = URL(fileURLWithPath: entry.path) }
  }
  @ViewBuilder private func menu(_ e: FolderEntry) -> some View {
    Button(e.isDirectory ? "Open folder" : "Quick Look") { activate(e) }
    Button("Ask Sweep…", systemImage: "sparkles") { asking = e }
      .disabled(NeverTouch.shared.isExcluded(e.path))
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
    let key = block.id
    let hot = focus == key
    let expansion = min(1, max(0, min((rect.width - 155) / 65, (rect.height - 125) / 60)))
    return Button {
      anchor = UnitPoint(x: rect.midX / max(1, size.width), y: rect.midY / max(1, size.height))
      if let entry {
        activate(entry)
      } else if entries.indices.contains(remainder) {
        withAnimation(.snappy) { scroll.scrollTo(entries[remainder].path, anchor: .top) }
      }
    } label: {
      ZStack(alignment: .topLeading) {
        Color.clear
        if rect.width > 48 && rect.height > 25 {
          TileLabel(
            name: name, sizeText: FS.format(block.bytes),
            share: (Double(block.bytes) / Double(max(total, 1))).formatted(
              .percent.precision(.fractionLength(1))),
            directory: entry?.isDirectory == true, other: entry == nil, tint: color,
            hot: hot, showSize: rect.height > 55, expansion: expansion
          )
        }
      }
      .frame(width: max(0, rect.width), height: max(0, rect.height))
      .modifier(MapSurface(tint: color, highlighted: hot))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).help(name + " · " + FS.format(block.bytes))
      .onHover { inside in if inside { focus = key } else if hot { focus = nil } }
      .contextMenu { if let entry { menu(entry) } }
      .position(x: block.rect.midX, y: block.rect.midY)
      .zIndex(Double(block.bytes))
      .transition(.opacity)
  }
  private func map(_ scroll: ScrollViewProxy) -> some View {
    GeometryReader { proxy in
      let tiles = blocks(proxy.size)
      ZStack {
        ForEach(tiles) { tile($0, size: proxy.size, remainder: tiles.count - 1, scroll: scroll) }
        if tiles.isEmpty { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      // Animate scan results only. Follow live window resizing directly.
      .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: tiles.map(\.bytes))
      .id(location)
      .transition(
        reduceMotion ? .opacity : .asymmetric(
          insertion: .scale(scale: 0.96, anchor: anchor).combined(with: .opacity),
          removal: .opacity)
      )
      .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.38), value: location)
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
    .sheet(item: $asking) { AskSweepSheet(entry: $0) }
  }
}
