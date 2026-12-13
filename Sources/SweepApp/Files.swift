import QuickLook
import QuickLookThumbnailing
import SweepCore
import SwiftUI
import UniformTypeIdentifiers

extension FoundFile {
  fileprivate var hue: Color {
    switch URL(fileURLWithPath: path).pathExtension.lowercased() {
    case "mp4", "mov", "mkv", "avi", "webm": Theme.color("movies")
    case "heic", "jpg", "jpeg", "png", "psd", "tiff": Theme.color("photos")
    case "wav", "aiff", "mp3", "flac", "m4a": Theme.color("music")
    case "dmg", "pkg", "zip", "rar", "tar", "gz": Theme.color("caches")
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

private struct Thumbnail: View {
  let path: String
  let size: CGFloat
  @State private var thumbnail: NSImage?
  @Environment(\.displayScale) private var scale
  var body: some View {
    Image(nsImage: thumbnail ?? fileIcon(path))
      .resizable().scaledToFit().frame(width: size, height: size)
      .shadow(color: .black.opacity(0.25), radius: 6, y: 4)
      .task(id: path) {
        thumbnail = fileIcon(path)
        let request = QLThumbnailGenerator.Request(
          fileAt: URL(fileURLWithPath: path),
          size: CGSize(width: size, height: size), scale: scale, representationTypes: .all)
        let generator = QLThumbnailGenerator.shared
        let result = await withTaskCancellationHandler {
          try? await generator.generateBestRepresentation(for: request)
        } onCancel: {
          generator.cancel(request)
        }
        if !Task.isCancelled, let result { thumbnail = result.nsImage }
      }
  }
}

private struct FileStage: View {
  let file: FoundFile
  let size: CGFloat
  @State private var preview: URL?
  @State private var over = false
  var body: some View {
    Button {
      preview = URL(fileURLWithPath: file.path)
    } label: {
      ZStack {
        RadialGradient(
          colors: [file.hue.opacity(over ? 0.38 : 0.22), file.hue.opacity(0.035)], center: .center,
          startRadius: 0, endRadius: size * 1.65)
        MeterCells(columns: 36, rows: 13).fill(file.hue.opacity(0.08)).padding(4)
        let ext = URL(fileURLWithPath: file.path).pathExtension.uppercased()
        Thumbnail(path: file.path, size: size)
          .overlay(alignment: .bottomTrailing) {
            if !ext.isEmpty {
              Text(String(ext.prefix(7))).font(mono(10, .bold)).tracking(0.6)
                .foregroundStyle(Theme.bg).padding(.horizontal, 6).padding(.vertical, 3)
                .background(file.hue, in: RoundedRectangle(cornerRadius: 5))
                .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
                .offset(x: 5, y: -3)
            }
          }.scaleEffect(over ? 1.07 : 1)
        Image(systemName: "eye").font(.system(size: 12)).padding(7).background(
          .black.opacity(0.48), in: Circle()
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
      }.frame(height: size + 28).clipShape(RoundedRectangle(cornerRadius: 10))
    }.buttonStyle(.plain).help("Quick Look · " + file.name)
      .accessibilityLabel("Preview " + file.name)
      .onHover { over = $0 }.animation(.snappy, value: over)
      .quickLookPreview($preview)
  }
}

struct ScanStart: View {
  let symbol: String
  let color: Color
  let title: String
  let detail: String
  var action: (() -> Void)? = nil
  var body: some View {
    VStack(spacing: 16) {
      ZStack {
        MeterCells(columns: 40, rows: 18).fill(color.opacity(0.55))
          .mask(
            RadialGradient(
              colors: [.black, .clear], center: .center, startRadius: 18, endRadius: 136))
        ForEach(0..<3) { i in
          RoundedRectangle(cornerRadius: 17).fill(Theme.cardHi)
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(color.opacity(0.42)))
            .frame(width: 76, height: 88).rotationEffect(.degrees(Double(i - 1) * 16))
            .offset(x: CGFloat(i - 1) * 19, y: i == 1 ? -4 : 4).zIndex(i == 1 ? 1 : 0)
        }
        Image(systemName: symbol).font(.system(size: 33, weight: .medium)).foregroundStyle(color)
          .zIndex(2)
      }.frame(width: 300, height: 144)
      Text(title).font(uiFont(21, .semibold))
      Text(detail).font(uiFont(13)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
        .frame(maxWidth: 380)
      if let action {
        Button(action: action) {
          Label("Start scan", systemImage: "magnifyingglass").font(uiFont(13, .semibold))
            .padding(.horizontal, 20).padding(.vertical, 10).background(color, in: Capsule())
            .foregroundStyle(Theme.bg)
        }.buttonStyle(.plain).padding(.top, 6)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 50)
  }
}

private struct FileActions: View {
  @EnvironmentObject var state: AppState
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
  @EnvironmentObject var state: AppState
  @State private var order = "Size"
  @State private var reversed = false
  private var sorted: [FoundFile] {
    let sorted = state.largeFiles.sorted { a, b in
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
    if state.largeScanning {
      Working(status: state.largeStatus)
    } else if files.isEmpty && state.confirmed("Large Files") == nil {
      ScanStart(
        symbol: "doc.zipper", color: Theme.color("documents"),
        title: state.largeScanned ? "No large files found" : "Files of 100 MB or more",
        detail: state.largeScanned ? "No files of 100 MB or more were found outside Library and Trash." : "The scan covers your home folder except Library and Trash.",
        action: state.scanLarge)
    } else {
      VStack(spacing: 14) {
        HStack {
          Counter(bytes: files.reduce(0) { $0 + $1.size }, size: 21)
          Text("across \(files.count) files").font(uiFont(12)).foregroundStyle(Theme.text2)
          Spacer()
          Picker("Sort by", selection: $order) {
            ForEach(["Size", "Name", "Last opened", "Modified"], id: \.self) { Text($0) }
          }.labelsHidden().frame(width: 124)
          Button {
            reversed.toggle()
          } label: {
            Image(systemName: reversed ? "arrow.up" : "arrow.down")
          }.help("Reverse order")
          GhostButton(title: "Rescan", symbol: "arrow.clockwise", action: state.scanLarge).disabled(
            state.busy)
        }.padding(.horizontal, 28)
        ScrollView {
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 235, maximum: 350), spacing: 14)], spacing: 14
          ) {
            ForEach(sorted) { file in
              LargeCard(file: file, largest: files.first?.size ?? 1)
            }
          }.padding(.horizontal, 28).padding(.bottom, 8)
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
          FileActions(
          files: files.filter { state.largeSelected.contains($0.path) }, source: "Large Files")
        }
      }
    }
  }
}

private struct LargeCard: View {
  @EnvironmentObject var state: AppState
  let file: FoundFile
  let largest: Int64
  var body: some View {
    let on = state.largeSelected.contains(file.path)
    VStack(alignment: .leading, spacing: 10) {
      FileStage(file: file, size: 78)
      Button {
        if on {
          state.largeSelected.remove(file.path)
        } else {
          state.largeSelected.insert(file.path)
        }
      } label: {
        HStack {
          Check(on: on, color: file.hue)
          Text(file.name).font(uiFont(13, .semibold)).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).help(file.name).accessibilityValue(on ? "Selected" : "Not selected")
      Text(file.folder).font(mono(10.5)).lineLimit(1).truncationMode(.middle).foregroundStyle(
        Theme.text2
      ).help(file.path)
      HStack {
        Text(FS.format(file.size)).font(mono(12, .medium)).foregroundStyle(file.hue)
        Spacer()
        Text("Opened " + relative(file.opened)).lineLimit(1).minimumScaleFactor(0.8).font(uiFont(11))
          .foregroundStyle(Theme.text2)
          .help(
            "Last opened · " + relative(file.opened) + "\nModified · " + relative(file.modified))
      }
      GeometryReader { g in
        let meter = MeterCells(columns: 40, rows: 1)
        meter.fill(Theme.line).overlay(alignment: .leading) {
          meter.fill(file.hue).mask(alignment: .leading) {
            Rectangle().frame(
              width: max(4, g.size.width * Double(file.size) / Double(max(1, largest))))
          }
        }
      }.frame(height: 6)
      ReviewButton(file: file)
    }.card(padding: 12)
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(on ? file.hue : .clear))
      .contextMenu { PathMenu(path: file.path) }
  }
}

struct DuplicatesView: View {
  @EnvironmentObject var state: AppState
  var body: some View {
    let groups = state.dupGroups
    if state.dupScanning {
      Working(status: state.dupStatus)
    } else if groups.isEmpty && state.confirmed("Duplicates") == nil {
      ScanStart(
        symbol: "square.on.square", color: Theme.accent,
        title: state.dupScanned ? "No duplicates found" : "Identical files of 1 MB or more",
        detail: state.dupScanned
          ? "The scan checked files of 1 MB or more."
          : "The oldest copy is kept by default. You can choose a different one before moving the rest to the Trash.",
        action: state.scanDuplicates)
    } else {
      VStack(spacing: 14) {
        HStack {
          Counter(bytes: groups.reduce(0) { $0 + $1.wasted }, size: 21)
          Text("in extra copies · \(groups.count) groups").font(uiFont(12)).foregroundStyle(
            Theme.text2)
          Spacer()
          GhostButton(title: "Rescan", symbol: "arrow.clockwise", action: state.scanDuplicates)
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
  @EnvironmentObject var state: AppState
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
              Thumbnail(path: file.path, size: 42)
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
              FileStage(file: file, size: 72)
              Text(file.name).font(uiFont(13, .medium)).lineLimit(1).truncationMode(.middle)
              Text(file.folder).font(mono(11)).lineLimit(1).truncationMode(.middle).help(file.path)
              Text("Modified " + relative(file.modified)).font(uiFont(11)).foregroundStyle(
                Theme.text2)
              ReviewButton(file: file, duplicate: true)
              Button {
                state.toggleDuplicate(file.path, in: group)
              } label: {
                Label(
                  trash ? "Move to Trash" : "Keep",
                  systemImage: trash ? "trash" : "checkmark.circle.fill"
                )
                .font(uiFont(12, .medium)).frame(maxWidth: .infinity).padding(.vertical, 7)
                .foregroundStyle(trash ? Theme.danger : Theme.safe)
                .background(
                  (trash ? Theme.danger : Theme.safe).opacity(0.1),
                  in: RoundedRectangle(cornerRadius: 8))
              }.buttonStyle(.plain).disabled(!trash && kept == 1)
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
