//
//  PluginBridge.swift
//  3ds2apple
//
//  One optional Luma 3GX plugin per title. Place it at
//  Documents/Plugins/<TITLEID>.3gx (or default.3gx); it is loaded after zk_create and before
//  the first emulated frame.
//

import Foundation

enum PluginBridge {
    private static let maximumPluginBytes = 64 * 1024 * 1024

    static func pluginURL(titleID: String) -> URL? {
        guard let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }
        let directory = documents.appendingPathComponent("Plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let candidates = [
            directory.appendingPathComponent(titleID.uppercased() + ".3gx", isDirectory: false),
            directory.appendingPathComponent("default.3gx", isDirectory: false)
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Loads the title's optional plugin on the runtime serial queue.
    /// Returns nil when no plugin file is installed, otherwise its file name.
    static func loadIfPresent(system: zk_system_t, titleID: String) throws -> String? {
        guard let url = pluginURL(titleID: titleID) else { return nil }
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
        let guestPath = url.lastPathComponent.lowercased() == "default.3gx"
            ? "/luma/plugins/default.3gx"
            : "/luma/plugins/\(titleID.uppercased())/\(url.lastPathComponent)"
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
