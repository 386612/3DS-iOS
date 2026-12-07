//
//  PluginBridge.swift
//  3ds2apple
//
//  The 3GX plugins installed for a title: .3gx files (any file name)
//  directly inside the title's sdmc/plugins folder on its emulated SD
//  card. A launch loads at most one of them — the user's pick when
//  several are installed, chosen before the game starts. The guest path
//  told to the plugin matches that location (/plugins/<name>), so files
//  the plugin keeps beside itself land in the same folder. The folder
//  is created at launch so there is always somewhere to put the files.
//  The plugin is loaded after zk_create and before the first emulated
//  frame.
//

import Foundation

enum PluginBridge {
    private static let maximumPluginBytes = 64 * 1024 * 1024

    /// Which of the installed plugins a launch loads.
    enum Selection {
        /// The first .3gx by name, the standing behavior when there is
        /// nothing to choose between.
        case automatic
        /// The file the user picked from the installed plugins.
        case file(URL)
        /// The user chose to run without a plugin.
        case none
    }

    /// Every installed plugin for a title, by name: the .3gx files
    /// directly inside its sdmc/plugins folder (created on the way).
    static func candidates(dataDirectory: URL) -> [URL] {
        let pluginsDirectory = dataDirectory
            .appendingPathComponent("sdmc", isDirectory: true)
            .appendingPathComponent("plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: pluginsDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        return entries
            .filter { $0.pathExtension.lowercased() == "3gx" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The plugin file a selection resolves to and the guest path it is
    /// told it lives at, or nil when the launch loads no plugin.
    static func candidate(dataDirectory: URL, selection: Selection) -> (url: URL, guestPath: String)? {
        let url: URL?
        switch selection {
        case .automatic:
            url = candidates(dataDirectory: dataDirectory).first
        case .file(let picked):
            url = picked
        case .none:
            url = nil
        }
        guard let url else { return nil }
        return (url, "/plugins/\(url.lastPathComponent)")
    }

    /// Loads the title's selected plugin on the runtime serial queue.
    /// Returns nil when no plugin is loaded, otherwise its file name.
    static func loadIfPresent(system: zk_system_t, titleID: String, dataDirectory: URL, selection: Selection) throws -> String? {
        guard let (url, guestPath) = candidate(dataDirectory: dataDirectory, selection: selection) else { return nil }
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
