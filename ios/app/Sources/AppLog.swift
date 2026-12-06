//
//  AppLog.swift
//  3ds2apple
//
//  In-app log capture and diagnostics export.
//

import Darwin
import Foundation
import UIKit

final class AppLog {
    static let shared = AppLog()

    private let queue = DispatchQueue(label: "com.kratos.3ds2apple.log")
    private let stateLock = NSLock()
    private let maxLines = 8000
    private let maxFileBytes: UInt64 = 2 * 1024 * 1024

    private var lines: [String] = []
    private var started = false
    private var captureEnabled = false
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
        return captureEnabled
    }

    private func setCaptureEnabledState(_ enabled: Bool) {
        stateLock.lock()
        captureEnabled = enabled
        stateLock.unlock()
    }

    /// Call once, as early as possible (App.init), before any Rust/UI logging.
    func start(enabled: Bool) {
        queue.sync {
            guard !started else { return }
            started = true
            guard enabled else { return }
            setCaptureEnabledState(true)
            setUpFile()
            redirectStandardStreams()
        }
        if enabled {
            append("app", "3ds2apple log started; \(deviceSummary())")
        }
    }

    /// Switches collection immediately. OFF restores the process's original
    /// stdout/stderr descriptors and stops in-app buffering and file writes.
    func setEnabled(_ enabled: Bool) {
        queue.sync {
            guard started, isCaptureEnabled != enabled else { return }
            if enabled {
                if fileHandle == nil {
                    setUpFile()
                }
                setCaptureEnabledState(true)
                redirectStandardStreams()
            } else {
                setCaptureEnabledState(false)
                restoreStandardStreams()
                fileHandle?.closeFile()
                fileHandle = nil
            }
        }
        if enabled {
            append("app", "log collection enabled")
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
        let text = message.trimmingCharacters(in: .newlines)
        guard !text.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, self.isCaptureEnabled else { return }
            let stamp = self.timestampFormatter.string(from: Date())
            let block = "\(stamp) [\(source)] \(text)"
            self.lines.append(block)
            if self.lines.count > self.maxLines {
                self.lines.removeFirst(self.lines.count - self.maxLines)
            }
            self.writeToFile(block)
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
