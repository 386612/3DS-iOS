import Darwin
import Foundation

/// Live numbers for the in-game performance overlay.
enum PerformanceMetrics {
    private static let cpuLock = NSLock()
    private static var previousCPUSeconds: Double?
    private static var previousWallTime: Double?
    private static var lastCPUQueryWallTime: Double?
    private static var lastCPUPercent: Int?
    private static let processorCount = max(ProcessInfo.processInfo.activeProcessorCount, 1)

    /// Resident memory of this process from Mach's task info.
    static func residentMemoryBytes() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.resident_size
    }

    /// Memory still available to this process (os_proc_available_memory).
    static func availableMemoryBytes() -> UInt64? {
        let bytes = os_proc_available_memory()
        return bytes > 0 ? UInt64(bytes) : nil
    }

    /// App-process CPU use as a percentage of the device's total CPU capacity.
    /// The first sample establishes a baseline; subsequent samples measure the
    /// change in task thread CPU time over monotonic wall time.
    static func processCPUPercent() -> Int? {
        let wallTime = ProcessInfo.processInfo.systemUptime
        cpuLock.lock()
        if let lastCPUQueryWallTime, wallTime - lastCPUQueryWallTime < 0.1 {
            let cached = lastCPUPercent
            cpuLock.unlock()
            return cached
        }
        lastCPUQueryWallTime = wallTime
        cpuLock.unlock()

        var info = task_thread_times_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_thread_times_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_THREAD_TIMES_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            cpuLock.lock()
            defer { cpuLock.unlock() }
            return lastCPUPercent
        }

        let user = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
        let system = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
        let cpuSeconds = user + system

        cpuLock.lock()
        defer { cpuLock.unlock() }
        guard let previousCPUSeconds, let previousWallTime else {
            self.previousCPUSeconds = cpuSeconds
            self.previousWallTime = wallTime
            return lastCPUPercent
        }
        let wallDelta = wallTime - previousWallTime
        guard wallDelta >= 0.1 else { return lastCPUPercent }
        let cpuDelta = max(0, cpuSeconds - previousCPUSeconds)
        self.previousCPUSeconds = cpuSeconds
        self.previousWallTime = wallTime
        let percent = (cpuDelta / wallDelta / Double(Self.processorCount)) * 100
        let measuredPercent = min(max(Int(percent.rounded()), 0), 100)
        lastCPUPercent = measuredPercent
        return measuredPercent
    }

    /// Estimated emulated-GPU command workload relative to one 60 Hz frame
    /// budget. This measures the emulator's software command-processing time,
    /// not the physical Metal GPU's utilization.
    static func emulatedGPUWorkloadPercent(commandMilliseconds: Double) -> Int? {
        guard commandMilliseconds.isFinite, commandMilliseconds >= 0 else { return nil }
        let frameBudgetMilliseconds = 1000.0 / 60.0
        return min(max(Int((commandMilliseconds / frameBudgetMilliseconds * 100).rounded()), 0), 100)
    }

    static func megabytes(_ bytes: UInt64) -> Int {
        Int(bytes / 1_048_576)
    }
}
