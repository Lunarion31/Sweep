import Foundation
import Darwin

public struct DiskInfo: Sendable, Equatable {
    public var name: String
    public var total: Int64
    public var free: Int64
    public var used: Int64 { total - free }

    public static func current() -> DiskInfo {
        let url = URL(fileURLWithPath: "/")
        // Important-usage capacity includes reclaimable bytes that are still on disk.
        let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeLocalizedNameKey])
        return DiskInfo(name: v?.volumeLocalizedName ?? "Macintosh HD",
                        total: Int64(v?.volumeTotalCapacity ?? 0),
                        free: Int64(v?.volumeAvailableCapacity ?? 0))
    }
}

public struct MemoryInfo: Sendable {
    public var used: UInt64
    public var total: UInt64

    /// Same idea as Activity Monitor's "Memory Used": app memory + wired + compressed.
    public static func current() -> MemoryInfo {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        guard r == KERN_SUCCESS else { return MemoryInfo(used: 0, total: total) }
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count)
        let used = (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        return MemoryInfo(used: min(used, total), total: total)
    }
}

public final class CPUMonitor {
    private var prev: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    public init() {}

    /// Overall CPU use since the last call, 0...1.
    public func sample() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return 0 }
        let t = (user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
        defer { prev = t }
        guard let p = prev else { return 0 }
        let busy = Double((t.user &- p.user) &+ (t.system &- p.system) &+ (t.nice &- p.nice))
        let idle = Double(t.idle &- p.idle)
        return busy + idle > 0 ? busy / (busy + idle) : 0
    }
}

public enum Permissions {
    /// Full Disk Access is granted if the protected TCC database is readable.
    public static var hasFullDiskAccess: Bool {
        FileHandle(forReadingAtPath: "/Library/Application Support/com.apple.TCC/TCC.db") != nil
    }
}
