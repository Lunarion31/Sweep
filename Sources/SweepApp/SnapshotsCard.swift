import SwiftUI
import SweepCore

struct SnapshotsCard: View {
    @Environment(AppState.self) var state
    @State private var expanded = false
    private static let preview = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingHeader(icon: "clock.arrow.circlepath", title: "Time Machine snapshots",
                          detail: state.snapshotsUnreadable ? "The snapshots on this disk couldn’t be read, rescan to try again" : "Asks macOS to reclaim about 1 GB of snapshots from this disk, which can’t be undone but leaves backups on your Time Machine drive alone") {
                if !state.snapshotsUnreadable {
                    HoldButton(title: "Hold to thin snapshots", permanent: true, width: 250,
                               disabled: state.busy || state.snapshots.isEmpty, completed: state.confirmed("Snapshots")) {
                        state.thinSnapshots()
                    }
                }
            }
            if !state.snapshots.isEmpty {
                VStack(spacing: 0) {
                    ForEach(expanded ? state.snapshots : Array(state.snapshots.prefix(Self.preview))) { snapshot in
                        if snapshot.id != state.snapshots.first?.id { Divider() }
                        HStack {
                            Text(snapshot.date?.formatted(date: .abbreviated, time: .shortened) ?? snapshot.name).font(uiFont(12))
                            Spacer()
                            if snapshot.date != nil {
                                Text(relative(snapshot.date)).font(mono(11)).foregroundStyle(Theme.text2)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                    }
                    if state.snapshots.count > Self.preview {
                        Divider()
                        Button(expanded ? "Show less" : "+ \(state.snapshots.count - Self.preview) more") {
                            withAnimation(.snappy) { expanded.toggle() }
                        }
                        .buttonStyle(.sweep(.plain)).font(mono(10.5)).foregroundStyle(Theme.text2)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 7)
                    }
                }
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.leading, SettingHeader<EmptyView>.indent)
            }
        }
        .settingsCard()
        .padding(.top, 8)
    }
}
