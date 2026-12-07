//
//  AppLog.swift
//  3ds2apple
//
//  In-app log capture and diagnostics export.
//

import Darwin
import Foundation
import UIKit

/// Independent capture filters for the in-app diagnostic log.
enum LogCategory: String, CaseIterable, Hashable {
    case cpu
    case gpu
    case timing
    case audio
    case memory
    case system
    case network

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .timing: return "FPS / Timing"
        case .audio: return "Audio"
        case .memory: return "Memory"
        case .system: return "System"
        case .network: return "Network"
        }
    }

    var description: String {
        switch self {
        case .cpu: return "CPU processing, AOT and interpreter activity."
        case .gpu: return "GPU rendering, shaders and graphics backend."
        case .timing: return "FPS, frame time, pacing and stutter."
        case .audio: return "Audio engine and buffer events."
        case .memory: return "Memory use and pressure warnings."
        case .system: return "App lifecycle, settings and errors."
        case .network: return "Network requests and connection errors."
        }
    }

    /// Runtime output is line-oriented and does not carry a structured category.
    /// Classify known diagnostic prefixes; unknown messages remain System logs.
    static func classify(source: String, message: String) -> LogCategory {
        let value = (source + " " + message).lowercased()
        func has(_ terms: [String]) -> Bool { terms.contains(where: value.contains) }
        if has(["zk_perf", "fps", "frame time", "frame_time", "stutter",
                "pacing", "pacewait", "turboextra", "timing_ms", "frame interval"]) {
            return .timing
        }
        if has(["cpu", "aot", "interpreter", "jit", "run-cpu", "run_cpu", "profiler"]) {
            return .cpu
        }
        if has(["gpu", "metal", "vulkan", "shader", "draw", "pipeline", "moltenvk", "presenter"]) {
            return .gpu
        }
        if has(["audio", "sound", "buffer", "speaker"]) { return .audio }
        if has(["memory", "ram", "alloc", "oom", "jetsam"]) { return .memory }
        if has(["network", "http", "https", "tls", "socket", "wifi", "connection", "api request"]) {
            return .network
        }
        return .system
    }
}

final class AppLog {
    static let shared = AppLog()

    private let queue = DispatchQueue(label: "com.kratos.3ds2apple.log")
    private let stateLock = NSLock()
    private let maxLines = 8000
    private let maxFileBytes: UInt64 = 2 * 1024 * 1024

    private var lines: [String] = []
    private var started = false
    private var enabledCategories: Set<LogCategory> = []
    private var fileHandle: FileHandle?
    private var fileBytes: UInt64 = 0
    private var pipe: Pipe?
    private var stdoutBackup: Int32 = -1
    private var stderrBackup: Int32 = -1
    private var latestURL: URL?
    private var previousURL: URL?
    private let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private init() {}

    private var isCaptureEnabled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !enabledCategories.isEmpty
    }

    private func isCategoryEnabled(_ category: LogCategory) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return enabledCategories.contains(category)
    }

    private func setEnabledCategoriesState(_ categories: Set<LogCategory>) {
        stateLock.lock()
        enabledCategories = categories
        stateLock.unlock()
    }

    /// Call once, as early as possible (App.init), before any Rust/UI logging.
    func start(categories: Set<LogCategory>) {
        queue.sync {
            guard !started else { return }
            started = true
            setEnabledCategoriesState(categories)
            guard !categories.isEmpty else { return }
            setUpFile()
            redirectStandardStreams()
        }
        if categories.contains(.system) {
            append("app", "3ds2apple log started; \(deviceSummary())")
        }
    }

    /// Updates the independent category filters. When the last category is
    /// disabled, stdout/stderr are restored and all capture/file writes stop.
    func setEnabledCategories(_ categories: Set<LogCategory>) {
        queue.sync {
            guard started else {
                setEnabledCategoriesState(categories)
                return
            }
            let wasEnabled = isCaptureEnabled
            setEnabledCategoriesState(categories)
            let isEnabled = !categories.isEmpty
            if wasEnabled && !isEnabled {
                restoreStandardStreams()
                fileHandle?.closeFile()
                fileHandle = nil
            } else if !wasEnabled && isEnabled {
                if fileHandle == nil { setUpFile() }
                redirectStandardStreams()
            }
        }
        if categories.contains(.system) {
            append("app", "log categories enabled: \(categories.map(\.rawValue).sorted().joined(separator: ","))")
        }
    }

    /// NSLog-compatible formatting; avoids formatting work when collection is off.
    static func log(_ format: String, _ arguments: CVarArg...) {
        guard shared.isCaptureEnabled else { return }
        let message = String(format: format, arguments: arguments)
        shared.append("app", message)
    }

    func append(_ source: String, _ message: String) {
        guard isCaptureEnabled else { return }
        for rawLine in message.components(separatedBy: .newlines) {
            let text = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let category = LogCategory.classify(source: source, message: text)
            guard isCategoryEnabled(category) else { continue }
            queue.async { [weak self] in
                guard let self, self.isCategoryEnabled(category) else { return }
                let stamp = self.timestampFormatter.string(from: Date())
                let block = "\(stamp) [\(source)][\(category.rawValue)] \(text)"
                self.lines.append(block)
                if self.lines.count > self.maxLines {
                    self.lines.removeFirst(self.lines.count - self.maxLines)
                }
                self.writeToFile(block)
            }
        }
    }

    /// Current process log, newest last.
    func snapshot() -> String {
        queue.sync { lines.joined(separator: "\n") }
    }

    /// Full report used by the export button: header, previous session, current
    /// session. File writes happen on the log queue; call from the main queue.
    func exportReport(header: String) -> String {
        let previous = queue.sync { () -> String in
            guard let previousURL else { return "" }
            return (try? String(contentsOf: previousURL, encoding: .utf8)) ?? ""
        }
        let current = snapshot()
        var report = header
        report += "\n\n=== previous session log ===\n"
        report += previous.isEmpty ? "(none)\n" : previous
        report += "\n=== current session log ===\n"
        report += current.isEmpty ? "(none)\n" : current
        report += "\n"
        return report
    }

    // MARK: - Files

    private func setUpFile() {
        let fileManager = FileManager.default
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let logs = documents.appendingPathComponent("logs", isDirectory: true)
        try? fileManager.createDirectory(at: logs, withIntermediateDirectories: true)
        let latest = logs.appendingPathComponent("latest.log")
        let previous = logs.appendingPathComponent("previous.log")
        if fileManager.fileExists(atPath: latest.path) {
            try? fileManager.removeItem(at: previous)
            try? fileManager.moveItem(at: latest, to: previous)
        }
        fileManager.createFile(atPath: latest.path, contents: nil)
        fileHandle = try? FileHandle(forWritingTo: latest)
        latestURL = latest
        previousURL = previous
        fileBytes = 0
    }

    private func writeToFile(_ block: String) {
        guard let fileHandle, let data = (block + "\n").data(using: .utf8) else { return }
        if fileBytes + UInt64(data.count) > maxFileBytes {
            try? fileHandle.truncate(atOffset: 0)
            try? fileHandle.seek(toOffset: 0)
            fileBytes = 0
        }
        do {
            try fileHandle.write(contentsOf: data)
            fileBytes += UInt64(data.count)
        } catch {
            // Logging must never break the runtime.
        }
    }

    // MARK: - Standard stream capture

    private func redirectStandardStreams() {
        if pipe == nil {
            pipe = Pipe()
        }
        guard let pipe else { return }

        stdoutBackup = dup(STDOUT_FILENO)
        stderrBackup = dup(STDERR_FILENO)
        _ = dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        _ = dup2(pipe.fileHandleForWriting.fileDescriptor, STDERR_FILENO)

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            if let text = String(data: data, encoding: .utf8) {
                self?.append("runtime", text)
            }
        }
    }

    private func restoreStandardStreams() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        fflush(nil)
        if stdoutBackup >= 0 {
            _ = dup2(stdoutBackup, STDOUT_FILENO)
            close(stdoutBackup)
            stdoutBackup = -1
        }
        if stderrBackup >= 0 {
            _ = dup2(stderrBackup, STDERR_FILENO)
            close(stderrBackup)
            stderrBackup = -1
        }
    }

    // MARK: - Report helpers

    private func deviceSummary() -> String {
        let device = UIDevice.current
        return "\(device.systemName) \(device.systemVersion) · \(device.model) · \(device.name)"
    }
}
