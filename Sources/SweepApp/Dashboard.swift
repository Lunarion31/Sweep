import SweepCore
import SwiftUI

struct SelectionSummary: View {
  @EnvironmentObject var state: AppState
  @AppStorage("smartRemovals") private var smart = true
  @State private var reviewing = false
  var body: some View {
    let count = state.cleanupSelection.count
    HStack(spacing: 14) {
      Image(systemName: "trash")
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(Theme.danger)
        .frame(width: 36, height: 36)
        .background(Theme.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
      VStack(alignment: .leading, spacing: 2) {
        Text(FS.format(state.selectedTotal)).font(uiFont(18,.semibold)).monospacedDigit()
        Text("\(count) \(count == 1 ? "item" : "items") selected")
          .font(uiFont(12)).foregroundStyle(Theme.text2)
      }
      Spacer()
      if smart && count > 0 && !state.busy {
        Button {
          reviewing = true
        } label: {
          Label("Review before Trash", systemImage: "sparkle.magnifyingglass")
            .font(uiFont(13, .semibold)).padding(.horizontal, 18).frame(height: 40)
            .background(Theme.accent.opacity(0.18), in: Capsule()).foregroundStyle(Theme.accent)
        }.buttonStyle(.plain).disabled(state.scanning)
      } else {
        HoldButton(title: "Hold to move to Trash", disabled: state.scanning || count == 0 || state.busy,
                 completed: state.confirmed("Clean Up")) {
          state.cleanSelected()
        }
      }
    }
    .floatingSelection()
    .sheet(isPresented: $reviewing) { QueueReviewSheet() }
  }
}

struct DiskSummary: View {
  @EnvironmentObject var state: AppState
  let showMap: () -> Void
  var body: some View {
    Button {
      showMap()
    } label: {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: "internaldrive")
          Text(state.disk.name).lineLimit(1).font(uiFont(13, .medium))
          Spacer()
          Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.text2)
        }
        GeometryReader { proxy in
          let fraction = CGFloat(state.disk.used) / CGFloat(max(1, state.disk.total))
          let cells = MeterCells(columns: 32, rows: 3)
          cells.fill(Color.white.opacity(0.12))
            .overlay {
              cells.fill(
                LinearGradient(
                  colors: [Color(hex: 0xFF764D), Color(hex: 0xFFBC85)], startPoint: .leading,
                  endPoint: .trailing)
              )
              .mask(alignment: .leading) {
                Rectangle().frame(width: proxy.size.width * min(1, max(0, fraction)))
              }
            }
        }.frame(height: 14)
        Text("\(FS.format(state.disk.free)) free of \(FS.format(state.disk.total))")
          .font(uiFont(11)).foregroundStyle(Theme.text2).lineLimit(1).minimumScaleFactor(0.8)
      }.padding(12).background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(.white.opacity(0.09)))
    }.buttonStyle(.plain)
      .help("Open storage map")
  }
}

extension CleanRow {
  var categoryIcon: String {
    switch category.id {
    case "app-caches":
      "square.stack.3d.up"
    case "package-caches":
      "shippingbox"
    case "ios-backups": "iphone"
    case "logs": "doc.text"
    case "editor-caches":
      "chevron.left.forwardslash.chevron.right"
    case "xcode-derived": "hammer"
    case "simulator-caches": "iphone.gen3"
    case "ai-models": "cpu"
    case let id where ProjectFolder.allCases.contains { $0.categoryID == id }: "hammer"
    default: "folder"
    }
  }
}

struct CleanupGroup: View {
  let categories: [CleanCategory]
  let review: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: review ? "exclamationmark.circle" : "checkmark.shield")
          .foregroundStyle(review ? Theme.review : Theme.safe)
        Text(review ? "Review before removing" : "Temporary files and logs").font(uiFont(15, .semibold))
        Spacer()
        Text(FS.format(categories.reduce(0) { $0 + $1.total })).font(uiFont(12, .medium))
          .foregroundStyle(Theme.text2)
      }
      VStack(spacing: 0) {
        ForEach(categories) { category in
          if category.id != categories.first?.id { Divider().padding(.leading, 16) }
          CleanRow(category: category)
        }
      }.card(padding: 0)
    }.padding(.top, 8)
  }
}
