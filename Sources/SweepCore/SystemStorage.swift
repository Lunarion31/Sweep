import Foundation

/// APFS volume accounting is separate from the folder estimates in the Data volume.
public struct SystemStorage: Sendable {
    public struct Volume: Identifiable, Sendable {
        public let id: String
        public let role: String
        public let bytes: Int64
    }
    public let volumes: [Volume]
    public let systemSnapshots: Int?
    public let dataSnapshots: Int?
    public var volumeBytes: Int64 { volumes.reduce(0) { $0 + $1.bytes } }

    private static func read(_ arguments: [String]) -> [String: Any]? {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        tool.arguments = arguments
        let pipe = Pipe()
        tool.standardOutput = pipe
        tool.standardError = FileHandle.nullDevice
        do {
            try tool.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            tool.waitUntilExit()
            guard tool.terminationStatus == 0 else { return nil }
            return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        } catch { return nil }
    }

    static func relatedVolumes(info: [String: Any], list: [String: Any]) -> [Volume]? {
        guard let device = info["DeviceIdentifier"] as? String,
              let reference = info["APFSContainerReference"] as? String,
              let containers = list["Containers"] as? [[String: Any]],
              let container = containers.first(where: { $0["ContainerReference"] as? String == reference }),
              let volumes = container["Volumes"] as? [[String: Any]],
              volumes.contains(where: { $0["DeviceIdentifier"] as? String == device }) else { return nil }
        return volumes.compactMap { item -> Volume? in
            guard let id = item["DeviceIdentifier"] as? String, id != device,
                  let size = item["CapacityInUse"] as? NSNumber else { return nil }
            let role = (item["Roles"] as? [String])?.first ?? "Other volume"
            return Volume(id: id, role: role, bytes: size.int64Value)
        }.sorted { $0.bytes > $1.bytes }
    }

    public static func inspect() async -> SystemStorage? {
        let data = "/System/Volumes/Data"
        guard let info = read(["info", "-plist", data]),
              let list = read(["apfs", "list", "-plist"]),
              let volumes = relatedVolumes(info: info, list: list) else { return nil }
        func count(_ path: String) -> Int? {
            (read(["apfs", "listSnapshots", path, "-plist"])?["Snapshots"] as? [Any])?.count
        }
        return SystemStorage(volumes: volumes, systemSnapshots: count("/"), dataSnapshots: count(data))
    }
}
