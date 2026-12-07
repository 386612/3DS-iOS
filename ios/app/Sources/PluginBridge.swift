//
//  PluginBridge.swift
//  3ds2apple
//
//  One optional Luma 3GX plugin per title, at the console location: a
//  .3gx (any file name) inside the title's luma/plugins/<TITLEID> folder
//  on its emulated SD card. The folder is created at launch so there is
//  always somewhere to put the file. The plugin is loaded after
//  zk_create and before the first emulated frame.
//

import Foundation

enum PluginBridge {
    private static let maximumPluginBytes = 64 * 1024 * 1024

    /// The installed plugin file and the guest path it is told it lives
    /// at: the first .3gx, by name, in the title's luma/plugins folder.
    static func candidate(titleID: String, dataDirectory: URL) -> (url: URL, guestPath: String)? {
        let upper = titleID.uppercased()
        let lumaDirectory = dataDirectory
            .appendingPathComponent("user", isDirectory: true)
            .appendingPathComponent("sdmc", isDirectory: true)
            .appendingPathComponent("luma", isDirectory: true)
            .appendingPathComponent("plugins", isDirectory: true)
            .appendingPathComponent(upper, isDirectory: true)
        try? FileManager.default.createDirectory(at: lumaDirectory, withIntermediateDirectories: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: lumaDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }
        let plugins = entries
            .filter { $0.pathExtension.lowercased() == "3gx" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let first = plugins.first else { return nil }
        return (first, "/luma/plugins/\(upper)/\(first.lastPathComponent)")
    }

    /// Loads the title's optional plugin on the runtime serial queue.
    /// Returns nil when no plugin file is installed, otherwise its file name.
    static func loadIfPresent(system: zk_system_t, titleID: String, dataDirectory: URL) throws -> String? {
        guard let (url, guestPath) = candidate(titleID: titleID, dataDirectory: dataDirectory) else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true,
              let size = values.fileSize,
              size > 0,
              size <= maximumPluginBytes else {
            throw PluginBridgeError.invalidFile
        }

        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        let header = data.prefix(8).map { String(format: "%02X", $0) }.joined(separator: " ")
        NSLog("[3ds2apple] 3GX input: path=%@ size=%ld header=%@", url.path, data.count, header)
        let result = data.withUnsafeBytes { rawBuffer -> Int32 in
            guard let bytes = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return -1
            }
            return guestPath.withCString { path in
                zk_plugin_load(system, bytes, data.count, path, 0)
            }
        }
        guard result == 0 else {
            let detail = zk_last_error().map { String(cString: $0) } ?? "No runtime error was reported."
            throw PluginBridgeError.loadFailed(detail)
        }
        return url.lastPathComponent
    }
}

private enum PluginBridgeError: LocalizedError {
    case invalidFile
    case loadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFile:
            return "The 3GX plugin file is empty, too large, or not a regular file."
        case .loadFailed(let detail):
            return detail
        }
    }
}
