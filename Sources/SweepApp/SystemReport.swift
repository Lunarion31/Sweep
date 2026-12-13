import SwiftUI
import SweepCore

struct SystemReport: View {
    let info: SystemStorage?
    let loaded: Bool
    let total: Int64
    let folders: Int64?
    let partial: Bool
    let browse: () -> Void

    private func description(_ role: String) -> (String, String) {
        switch role {
        case "System": ("macOS", "Operating system files")
        case "Preboot": ("Preboot", "Files used to start macOS")
        case "Recovery": ("Recovery", "Built-in recovery environment")
        case "Update": ("Update", "System update storage")
        case "VM": ("Virtual memory", "Swap space managed by macOS")
        default: (role, "Another volume in this APFS container")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Counter(bytes: total, size: 24)
                    Text("in System & other").foregroundStyle(Theme.text2)
                }
                Text("This total includes macOS, which System Settings lists separately.")
                    .foregroundStyle(Theme.text2)
                if let info {
                    VStack(spacing: 9) {
                        ForEach(info.volumes) { volume in
                            let labels = description(volume.role)
                            HStack {
                                Text(labels.0).font(uiFont(13, .medium))
                                Text(labels.1).font(uiFont(11)).foregroundStyle(Theme.text2)
                                Spacer()
                                Text(FS.format(volume.bytes)).font(mono(12))
                            }
                        }
                        Divider()
                        HStack {
                            Text("APFS snapshots")
                            Spacer()
                            Text("System \(info.systemSnapshots.map(String.init) ?? "—")   ·   Data \(info.dataSnapshots.map(String.init) ?? "—")")
                        }
                        Text("Snapshots share space with existing files, so counting them separately could inflate the total.")
                            .font(uiFont(11)).foregroundStyle(Theme.text2).frame(maxWidth: .infinity, alignment: .leading)
                    }.card(padding: 14)
                } else if loaded {
                    Text("You can still browse folders, but the APFS volume sizes couldn’t be read.").foregroundStyle(Theme.review)
                } else {
                    ProgressView("Reading APFS volumes…").controlSize(.small)
                }
                Button(action: browse) {
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(Theme.accent)
                        Text("Explore folders").font(uiFont(13, .semibold))
                        Spacer()
                        if let folders { Text(FS.format(folders)).font(mono(12)) }
                        else { ProgressView().controlSize(.small); Text("Measuring") }
                        Image(systemName: "chevron.right")
                    }.padding(14).background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
                if let folders, loaded {
                    let remainder = total - (info?.volumeBytes ?? 0) - folders
                    if remainder >= 0 {
                        HStack {
                            Text("Space not accounted for")
                            Spacer()
                            Text(FS.format(remainder)).font(mono(12))
                        }
                    } else {
                        Text("Some files may share storage, so the folder sizes can add up to more than the total.")
                    }
                }
                if let folders, loaded, total > (info?.volumeBytes ?? 0) + folders {
                    Text("The rest may include other users’ files, restricted folders and space used by the file system.")
                        .foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                }
                if partial { Text("Some folders couldn’t be read.").foregroundStyle(Theme.review) }
            }.padding(.trailing, 4)
        }
    }
}
