import SwiftUI
import SweepCore

struct MapCoverage: View {
    let mapped: Int64
    let reviewQueue: () -> Void
    @Environment(AppState.self) private var state
    @State private var expanded = false
    @State private var selectedGroup: UsageGroup?

    static func summary(used: Int64, mapped: Int64) -> String {
        guard used > 0 else { return "Disk usage unavailable" }
        let disk = "\(FS.format(used)) used on disk"
        if mapped > used { return "\(disk) · Folder sizes exceed disk usage" }
        if mapped == used { return disk }
        return "\(disk) · About \(FS.format(used - mapped)) not shown"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    Text(Self.summary(used: state.disk.used, mapped: mapped)).font(uiFont(12, .medium))
                    Spacer()
                    Text("What’s outside the map?").foregroundStyle(Theme.accent)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The map shows files Sweep can measure in your Home folder. Apps installed for everyone, shared folders and macOS live elsewhere. Protected files and other users’ data may be inaccessible.")
                    Text("Disk usage can also include snapshots. Files can share space, so folder sizes may add up to more than the disk uses.")
                    HStack {
                        Button("Browse Apps", systemImage: "square.grid.2x2") {
                            selectedGroup = Breakdown.group("apps")
                        }
                        Button("Explore System & other", systemImage: "gearshape") {
                            selectedGroup = Breakdown.other
                        }
                        .disabled(!state.breakdownDone)
                        if !state.breakdownDone {
                            ProgressView().controlSize(.small)
                            Text("Measuring disk usage…")
                        }
                    }
                    Text("Both categories can include files already on the map.")
                        .font(uiFont(11))
                }
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Theme.text2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
                .onAppear {
                    if !state.breakdownDone && !state.measuring { state.measureBreakdown() }
                }
            }
        }
        .font(uiFont(12))
        .card(padding: 12)
        .sheet(item: $selectedGroup) { group in
            CategoryBrowser(group: group, reviewQueue: reviewQueue)
        }
    }
}
