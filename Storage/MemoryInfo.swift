import Foundation
import Darwin
import os

/// How much memory iOS lets this app use (for the Settings row and SDXL checks).
enum MemoryInfo {
    /// Bytes the app can still allocate before iOS closes it.
    static var available: Int64 { Int64(os_proc_available_memory()) }

    /// Bytes the app uses right now (what iOS counts against its limit).
    static var footprint: Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    /// The app's total memory limit (used + still available).
    static var limit: Int64 { available + footprint }

    /// True when the limit is well above the normal one, i.e. the extra-memory
    /// entitlement is active.
    static var extraMemoryActive: Bool {
        let physical = Double(ProcessInfo.processInfo.physicalMemory)
        return physical > 0 && Double(limit) > physical * 0.55
    }

    /// e.g. "5.4 GB free of 6.1 GB · extra memory off"
    static var summary: String {
        guard available > 0 else { return "Unknown" }
        return "\(AppPaths.formatBytes(available)) free of \(AppPaths.formatBytes(limit)) · extra memory \(extraMemoryActive ? "on" : "off")"
    }
}
