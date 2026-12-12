import Darwin
import Foundation
import UIKit

/// Live numbers for the in-game performance overlay.
///
/// Every accessor is optional: when the platform does not expose a metric the
/// overlay skips that line instead of printing a fake value (battery
/// temperature is the public example on iOS).
enum PerformanceMetrics {
    /// Resident memory of this process from Mach's task info. This is the
    /// "app memory usage" the overlay reports.
    static func residentMemoryBytes() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(
                    mach_task_self_,
                    task_flavor_t(MACH_TASK_BASIC_INFO),
                    rebound,
                    &count
                )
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

    static func megabytes(_ bytes: UInt64) -> Int {
        Int(bytes / 1_048_576)
    }

    // MARK: - CPU usage

    /// Last sampled task CPU time (user + system, seconds) and wall time,
    /// plus the percentage computed from them. Read/written only from the
    /// overlay's refresh on the main queue.
    private static var lastCPUSample: (cpuSeconds: Double, wallSeconds: Double)?
    private static var lastCPUPercent: Int?

    /// Process CPU usage as a percentage where 100% is one fully busy core.
    /// Emulation runs on one host thread, so this reads almost directly as
    /// that core's load. Sampled at most twice a second (the value is a
    /// one-second average); nil until the first interval has elapsed.
    static func cpuUsagePercent() -> Int? {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastCPUSample, now - last.wallSeconds < 0.5 {
            return lastCPUPercent
        }
        guard let cpuSeconds = taskCPUTimeSeconds() else { return lastCPUPercent }
        defer { lastCPUSample = (cpuSeconds, now) }
        guard let last = lastCPUSample, now > last.wallSeconds else {
            return lastCPUPercent
        }
        let percent = (cpuSeconds - last.cpuSeconds) / (now - last.wallSeconds) * 100
        lastCPUPercent = Int(percent.rounded())
        return lastCPUPercent
    }

    private static func taskCPUTimeSeconds() -> Double? {
        // MACH_TASK_BASIC_INFO's user/system times count terminated threads
        // only; the emulation thread lives for the whole session, so on its
        // own that reads ~0%. TASK_THREAD_TIMES_INFO covers the live
        // threads. The sum is the task's total CPU time.
        var basic = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let basicResult = withUnsafeMutablePointer(to: &basic) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { rebound in
                task_info(
                    mach_task_self_,
                    task_flavor_t(MACH_TASK_BASIC_INFO),
                    rebound,
                    &basicCount
                )
            }
        }
        guard basicResult == KERN_SUCCESS else { return nil }

        var live = task_thread_times_info()
        var liveCount = mach_msg_type_number_t(
            MemoryLayout<task_thread_times_info>.size / MemoryLayout<natural_t>.size)
        let liveResult = withUnsafeMutablePointer(to: &live) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(liveCount)) { rebound in
                task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_THREAD_TIMES_INFO),
                    rebound,
                    &liveCount
                )
            }
        }
        guard liveResult == KERN_SUCCESS else { return nil }

        func seconds(_ value: time_value_t) -> Double {
            Double(value.seconds) + Double(value.microseconds) / 1_000_000
        }
        return seconds(basic.user_time) + seconds(basic.system_time)
            + seconds(live.user_time) + seconds(live.system_time)
    }

    /// Battery level as a whole percent, or nil when the platform does not
    /// report one. Reading it is a cached value from the system, so the
    /// overlay can ask on every refresh at no measurable cost.
    static func batteryLevelPercent() -> Int? {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled {
            device.isBatteryMonitoringEnabled = true
        }
        let level = device.batteryLevel
        guard level >= 0 else { return nil }
        return Int((level * 100).rounded())
    }
}
