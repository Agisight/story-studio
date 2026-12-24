import Darwin
import Foundation

/// How much memory this Mac has and how much a new job can get without swapping.
enum MemoryInfo {
    static var total: UInt64 { ProcessInfo.processInfo.physicalMemory }
    static var isSmallMac: Bool { total <= 17 * 1_073_741_824 }

    /// Free, inactive, purgeable and speculative pages: memory macOS can hand out right away.
    static var available: UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count)
            + UInt64(stats.purgeable_count) + UInt64(stats.speculative_count)
        return pages * UInt64(vm_kernel_page_size)
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }
}

/// Stops on-device generation when macOS reports critical memory pressure,
/// before the Mac freezes or restarts.
@MainActor
final class MemoryPressureGuard {
    private var source: DispatchSourceMemoryPressure?
    var onCritical: (() -> Void)?

    func start() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.onCritical?() }
        }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
    }
}

/// Asked before an on-device animation starts when little memory is free.
struct MemoryWarning: Identifiable {
    let id = UUID()
    let sceneID: UUID
    let available: UInt64
}
