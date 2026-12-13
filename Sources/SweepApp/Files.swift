import QuickLook
import QuickLookThumbnailing
import SweepCore
import SwiftUI
import UniformTypeIdentifiers

extension FoundFile {
  fileprivate var fileExtension: String { (path as NSString).pathExtension.lowercased() }
  fileprivate var isArchive: Bool {
    ["zip", "7z", "rar", "tar", "gz", "xz", "bz2"].contains(fileExtension)
  }
  fileprivate var hue: Color {
    if isArchive { return Theme.color("caches") }
    return switch fileExtension {
    case "mp4", "mov", "mkv", "avi", "webm": Theme.color("movies")
    case "heic", "jpg", "jpeg", "png", "psd", "tiff": Theme.color("photos")
    case "wav", "aiff", "mp3", "flac", "m4a": Theme.color("music")
    case "dmg", "pkg": Theme.color("caches")
    case "pdf", "pages", "docx": Theme.color("documents")
    default: Theme.color("apps")
    }
  }
}

func fileIcon(_ path: String) -> NSImage {
  let workspace = NSWorkspace.shared
  if !FileManager.default.fileExists(atPath: path),
    let type = UTType(filenameExtension: URL(fileURLWithPath: path).pathExtension)
  {
    return workspace.icon(for: type)
  }
  return workspace.icon(forFile: path)
}

/// Retain only display-sized Quick Look results. NSCache can evict under memory pressure.
@MainActor
private final class CachedThumbnail {
  static let cache: NSCache<NSString, CachedThumbnail> = {
    let cache = NSCache<NSString, CachedThumbnail>()
    cache.countLimit = 96
    cache.totalCostLimit = 48 * 1024 * 1024
    return cache
  }()
  let image: NSImage
  let preview: Bool

  init(image: NSImage, preview: Bool) {
    self.image = image
    self.preview = preview
  }
}

private struct Thumbnail: View {
  let file: FoundFile
  let size: CGFloat
  var wide = false
  @State private var thumbnail: CachedThumbnail?
  @Environment(\.displayScale) private var scale

  var body: some View {
    let width = wide ? 350 : size
    let height = wide ? 180 : size
    let key = "\(width)x\(height)@\(scale):\(file.modified?.timeIntervalSinceReferenceDate ?? 0):\(file.logicalSize):\(file.path)"
    Group {
      if let thumbnail {
        let image = Image(nsImage: thumbnail.image).resizable()
        if wide && thumbnail.preview {
          image.scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          image.scaledToFit().frame(width: size, height: size)
            .shadow(color: .black.opacity(0.25), radius: 6, y: 4)
        }
      } else {
        Image(systemName: "doc").font(.system(size: size * 0.5))
          .foregroundStyle(.secondary).frame(width: size, height: size)
      }
    }
    .task(id: key) {
      let cache = CachedThumbnail.cache
      thumbnail = cache.object(forKey: key as NSString)
      guard thumbnail == nil else { return }
      // Skip files that only pass through the viewport during a fast scroll.
      do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
      if let hit = cache.object(forKey: key as NSString) {
        thumbnail = hit
        return
      }
      let request = QLThumbnailGenerator.Request(
        fileAt: URL(fileURLWithPath: file.path),
        size: CGSize(width: width, height: height), scale: scale, representationTypes: .all)
      let generator = QLThumbnailGenerator.shared
      let result = await withTaskCancellationHandler {
        try? await generator.generateBestRepresentation(for: request)
      } onCancel: {
        generator.cancel(request)
      }
      guard !Task.isCancelled else { return }
      if let result {
        let item = CachedThumbnail(image: result.nsImage, preview: result.type == .thumbnail)
        cache.setObject(item, forKey: key as NSString, cost: result.cgImage.bytesPerRow * result.cgImage.height)
        thumbnail = item
      } else {
        thumbnail = CachedThumbnail(image: fileIcon(file.path), preview: false)
      }
    }
  }
}

private struct ArchiveGlyph: View {
  let color: Color
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 10)
        .fill(color.opacity(0.45))
        .frame(width: 62, height: 76)
        .rotationEffect(.degrees(-10)).offset(x: -6, y: -2)
      RoundedRectangle(cornerRadius: 11)
        .fill(LinearGradient(colors: [color, color.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.42)))
        .frame(width: 66, height: 82)
      VStack(spacing: 2) {
        ForEach(0..<8) { i in
          Capsule().fill(.black.opacity(0.47)).frame(width: 8, height: 3)
            .offset(x: i.isMultiple(of: 2) ? -3 : 3)
        }
        RoundedRectangle(cornerRadius: 5).fill(.white.gradient)
          .frame(width: 13, height: 20)
          .overlay(Capsule().fill(color).frame(width: 5, height: 8).offset(y: 3))
          .shadow(color: .black.opacity(0.3), radius: 2, y: 2)
      }.offset(y: -10)
    }.shadow(color: .black.opacity(0.18), radius: 6, y: 5)
  }
}

private struct FileStage: View {
  let file: FoundFile
  var height: CGFloat = 144
  @State private var preview: URL?
  @State private var over = false
  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(\.accessibilityReduceTransparency) private var opaque


  var body: some View {
    let ext = file.fileExtension
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    Button {
      preview = URL(fileURLWithPath: file.path)
    } label: {
      ZStack {
        LinearGradient(colors: [file.hue.opacity(0.25), file.hue.opacity(0.08)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
        Group {
          if file.isArchive {
            ArchiveGlyph(color: file.hue)
          } else {
            Thumbnail(file: file, size: height * 0.70, wide: true)
          }
        }
        .scaleEffect(over && !still ? 1.035 : 1)
        HStack {
          if !ext.isEmpty {
            Text(String(ext.uppercased().prefix(7))).font(mono(10, .bold)).tracking(0.5)
              .padding(.horizontal, 7).frame(height: 23)
              .background(.black.opacity(0.56), in: RoundedRectangle(cornerRadius: 7))
          }
          Spacer()
          HStack(spacing: 5) {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 11, weight: .semibold))
            if over { Text("Quick Look").font(uiFont(11, .semibold)).fixedSize() }
          }
          .padding(.horizontal, 9).frame(height: 28)
          .background(.black.opacity(opaque ? 1 : 0.55), in: Capsule())
          .background(.ultraThinMaterial, in: Capsule())
          .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
        }
        .foregroundStyle(.white).padding(9)
        .frame(maxHeight: .infinity, alignment: .top)
      }
      .frame(maxWidth: .infinity).frame(height: height)
      .clipShape(shape).overlay(shape.strokeBorder(.white.opacity(over ? 0.32 : 0.09)))
      .contentShape(shape)
    }
    .buttonStyle(.plain).help("Quick Look · " + file.name)
    .accessibilityLabel("Quick Look " + file.name)
    .onHover { over = $0 }.animation(still ? nil : .easeOut(duration: 0.18), value: over)
    .quickLookPreview($preview)
  }
}

struct ScanStart: View {
  let kind: FolderArtwork.Kind
  let title: String
  let detail: String
  var working = false
  var button = "Start scan"
  var action: (() -> Void)? = nil
  @State private var hoveringButton = false

  var body: some View {
    VStack(spacing: 12) {
      FolderArtwork(kind: kind, active: hoveringButton, working: working)
      Text(title).font(uiFont(22, .semibold))
      Text(detail).font(working ? mono(12) : uiFont(13)).foregroundStyle(Theme.text2)
        .multilineTextAlignment(.center).lineLimit(3).truncationMode(.middle)
        .frame(maxWidth: 390)
      if working {
        SegmentedActivity(tint: kind.color).frame(width: 208, height: 38)
          .padding(.top, 8)
      } else if let action {
        Button(button, systemImage: kind == .archives ? "plus" : "magnifyingglass", action: action)
          .buttonStyle(.sweep(.primary, size: .large))
          .onHover { hoveringButton = $0 }.padding(.top, 8)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 50)
      .onChange(of: working) { _, _ in hoveringButton = false }
  }
}

private struct FileActions: View {
  @Environment(AppState.self) var state
  let files: [FoundFile]
  let source: String
  var body: some View {
    HStack(spacing: 12) {
      Counter(bytes: files.reduce(0) { $0 + $1.size }, size: 19)
      Text("·  \(files.count) selected").font(uiFont(12)).foregroundStyle(Theme.text2)
      Spacer()
      HoldButton(
        title: "Hold to move to Trash", disabled: files.isEmpty || state.busy,
        completed: state.confirmed(source)
      ) {
        state.trash(files.map { ($0.path, $0.size) }, source: source)
      }
    }.floatingSelection()
  }
}

struct LargeFilesView: View {
  @Environment(AppState.self) var state
  @State private var order = "Size"
  @State private var reversed = false
  private var sorted: [FoundFile] {
    // The scanner returns size order, and removal preserves it.
    let sorted = order == "Size" ? state.largeFiles : state.largeFiles.sorted { a, b in
      switch order {
      case "Name": a.name.localizedStandardCompare(b.name) == .orderedAscending
      case "Last opened": (a.opened ?? .distantPast) > (b.opened ?? .distantPast)
      case "Modified": (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
      default: a.size > b.size
      }
    }
    return reversed ? Array(sorted.reversed()) : sorted
  }
  var body: some View {
    let files = state.largeFiles
    if state.largeScanning || (files.isEmpty && state.confirmed("Large Files") == nil) {
      let scanning = state.largeScanning
      ScanStart(
        kind: .large,
        title: scanning ? "Looking for large files" : state.largeScanned ? "No large files found" : "Files of 100 MB or more",
        detail: scanning ? state.largeStatus : state.largeScanned ? "No files of 100 MB or more were found outside Library and Trash." : "The scan covers your home folder except Library and Trash.",
        working: scanning, button: state.largeScanned ? "Scan again" : "Start scan", action: state.scanLarge)
    } else {
      VStack(spacing: 14) {
        HStack {
          Counter(bytes: files.reduce(0) { $0 + $1.size }, size: 21)
          Text("across \(files.count) files").font(uiFont(12)).foregroundStyle(Theme.text2)
          Spacer()
          Picker("Sort by", selection: $order) {
            ForEach(["Size", "Name", "Last opened", "Modified"], id: \.self) { Text($0) }
          }.labelsHidden().frame(width: 124)
          Button("Reverse order", systemImage: reversed ? "arrow.up" : "arrow.down") { reversed.toggle() }
            .buttonStyle(.sweep(.icon)).help("Reverse order")
          Button("Rescan", systemImage: "arrow.clockwise", action: state.scanLarge).disabled(
            state.busy)
        }.padding(.horizontal, 28)
        ScrollView {
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 235, maximum: 350), spacing: 14)], spacing: 14
          ) {
            ForEach(sorted) { file in
              LargeFileItem(file: file, largest: files.first?.size ?? 1)
            }
          }.padding(.horizontal, 28).padding(.bottom, 8)
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
          LargeFileActions(files: files)
        }
      }
    }
  }
}

private struct LargeFileActions: View {
  @Environment(AppState.self) var state
  let files: [FoundFile]
  var body: some View {
    let selected = state.largeSelected
    FileActions(files: selected.isEmpty ? [] : files.filter { selected.contains($0.path) },
                source: "Large Files")
  }
}

private struct LargeFileItem: View {
  @Environment(AppState.self) var state
  let file: FoundFile
  let largest: Int64
  var body: some View {
    LargeCard(file: file, largest: largest, on: state.largeSelected.contains(file.path)).equatable()
  }
}

private struct LargeCard: View, Equatable {
  @Environment(AppState.self) var state
  let file: FoundFile
  let largest: Int64
  let on: Bool

  static func == (lhs: LargeCard, rhs: LargeCard) -> Bool {
    lhs.on == rhs.on && lhs.largest == rhs.largest && lhs.file == rhs.file
  }

  var body: some View {
    VStack(spacing: 0) {
      FileStage(file: file).padding(7)
      VStack(alignment: .leading, spacing: 11) {
        Button {
          if on { state.largeSelected.remove(file.path) }
          else { state.largeSelected.insert(file.path) }
        } label: {
          HStack(spacing: 9) {
            Check(on: on, color: file.hue)
            VStack(alignment: .leading, spacing: 4) {
              Text(file.name).font(uiFont(14, .semibold))
              Text(file.folder).font(uiFont(11.5)).foregroundStyle(Theme.text2)
            }.lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(file.path).accessibilityValue(on ? "Selected" : "Not selected")
        GeometryReader { proxy in
          Capsule().fill(Theme.line).overlay(alignment: .leading) {
            Capsule().fill(file.hue)
              .frame(width: max(3, proxy.size.width * Double(file.size) / Double(max(1, largest))))
          }
        }.frame(height: 3).help("Size relative to the largest file")
        HStack(spacing: 6) {
          VStack(alignment: .leading, spacing: 3) {
            Text(FS.format(file.size)).font(mono(13, .medium)).foregroundStyle(file.hue)
            Text(file.opened == nil ? "Modified " + relative(file.modified) : "Opened " + relative(file.opened))
              .font(uiFont(11)).foregroundStyle(Theme.text2).lineLimit(1).minimumScaleFactor(0.85)
              .help("Last opened · " + relative(file.opened) + "\nModified · " + relative(file.modified))
          }
          Spacer(minLength: 0)
          ReviewButton(file: file, compact: true).fixedSize()
        }
      }.padding(.horizontal, 14).padding(.top, 5).padding(.bottom, 14)
    }.background(on ? file.hue.opacity(0.09) : Color.clear)
      .background(Theme.card)
      .clipShape(RoundedRectangle(cornerRadius: 18))
      .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(on ? file.hue : Theme.line))
      .contextMenu { PathMenu(path: file.path) }
  }
}

struct DuplicatesView: View {
  @Environment(AppState.self) var state
  var body: some View {
    let groups = state.dupGroups
    if state.dupScanning || (groups.isEmpty && state.confirmed("Duplicates") == nil) {
      let scanning = state.dupScanning
      ScanStart(
        kind: .duplicates,
        title: scanning ? "Checking for duplicates" : state.dupScanned ? "No duplicates found" : "Identical files of 1 MB or more",
        detail: scanning ? state.dupStatus : state.dupScanned
          ? "The scan checked files of 1 MB or more."
          : "The oldest copy is kept by default. You can choose a different one before moving the rest to the Trash.",
        working: scanning, button: state.dupScanned ? "Scan again" : "Start scan", action: state.scanDuplicates)
    } else {
      VStack(spacing: 14) {
        HStack {
          Counter(bytes: groups.reduce(0) { $0 + $1.wasted }, size: 21)
          Text("in extra copies · \(groups.count) groups").font(uiFont(12)).foregroundStyle(
            Theme.text2)
          Spacer()
          Button("Rescan", systemImage: "arrow.clockwise", action: state.scanDuplicates)
            .disabled(state.busy)
        }.padding(.horizontal, 28)
        ScrollView {
          LazyVStack(spacing: 12) {
            ForEach(groups) { group in DuplicateCard(group: group) }
          }.padding(.horizontal, 28)
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
          FileActions(
          files: groups.flatMap(\.files).filter { state.dupTrash.contains($0.path) },
          source: "Duplicates")
        }
      }
    }
  }
}

struct DuplicateCard: View {
  @Environment(AppState.self) var state
  let group: DuplicateGroup
  @State private var expanded = false
  @State private var over = false
  var body: some View {
    let files = group.files
    let kept = files.filter { !state.dupTrash.contains($0.path) }.count
    VStack(spacing: 12) {
      Button {
        withAnimation(.spring(duration: 0.37, bounce: 0.14)) { expanded.toggle() }
      } label: {
        HStack(spacing: 16) {
          ZStack {
            ForEach(Array(files.prefix(3).enumerated().reversed()), id: \.element.id) { i, file in
              Thumbnail(file: file, size: 42)
                .rotationEffect(.degrees(Double(i) * (expanded || over ? 17 : 7) - 7))
                .offset(x: CGFloat(i) * (expanded || over ? 12 : 5) - 5)
            }
          }.frame(width: 70, height: 60).animation(.snappy, value: over)
          VStack(alignment: .leading, spacing: 5) {
            Text(files.first?.name ?? "").font(uiFont(14, .semibold)).lineLimit(1).truncationMode(
              .middle)
            Text("\(files.count) copies  ·  \(FS.format(group.size)) each").font(uiFont(12))
              .foregroundStyle(Theme.text2)
          }
          Spacer()
          Tag(text: "\(kept) kept", color: Theme.safe)
          Text(FS.format(Int64(files.count - kept) * group.size)).font(mono(12)).frame(
            width: 90, alignment: .trailing)
          Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0))
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).onHover { over = $0 }
      if expanded {
        LazyVGrid(
          columns: files.count == 2
            ? Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)
            : [GridItem(.adaptive(minimum: 228), spacing: 12)], spacing: 12
        ) {
          ForEach(files) { file in
            let trash = state.dupTrash.contains(file.path)
            VStack(alignment: .leading, spacing: 8) {
              FileStage(file: file, height: 116)
              Text(file.name).font(uiFont(13, .medium)).lineLimit(1).truncationMode(.middle)
              Text(file.folder).font(mono(11)).lineLimit(1).truncationMode(.middle).help(file.path)
              Text("Modified " + relative(file.modified)).font(uiFont(11)).foregroundStyle(
                Theme.text2)
              ReviewButton(file: file, duplicate: true)
              Button(trash ? "Move to Trash" : "Keep", systemImage: trash ? "trash" : "checkmark.circle.fill") {
                state.toggleDuplicate(file.path, in: group)
              }.buttonStyle(.sweep(trash ? .destructive : .secondary, size: .small, selected: !trash, fill: true))
                .disabled(!trash && kept == 1)
                .help(
                  trash
                    ? "Click to keep this file"
                    : kept == 1 ? "Keep a different copy first" : "Select for removal")
            }.padding(12).background(Theme.cardHi, in: RoundedRectangle(cornerRadius: 12))
              .contextMenu { PathMenu(path: file.path) }
          }
        }.transition(.scale(scale: 0.88, anchor: .topLeading).combined(with: .opacity))
      }
    }.card(padding: 14)
  }
}
