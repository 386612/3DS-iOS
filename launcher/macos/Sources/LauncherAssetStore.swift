//
//  LauncherAssetStore.swift
//  3ds2apple macOS launcher
//
//  App-global launcher imports:
//    skin: .manicskin/.deltaskin -> Documents/Skin Imports/<filename>
//          (the app auto-imports the inbox and deletes the source file)
//    font: shared_font.bin (3,145,728 B, CFNU at 0x80, same validation as the
//          App's ConsoleFontFile) -> Documents/Fonts/shared_font.bin
//
//  Files are kept under the portable data root
//    <data root>/skin-imports/<file>.manicskin|.deltaskin
//    <data root>/fonts/shared_font.bin
//  and pushed on the next Deploy. No skin or font content is bundled.
//

import Foundation

enum LauncherAssetError: LocalizedError {
    case failure(code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .failure(_, let message): return message
        }
    }

    var code: String {
        switch self {
        case .failure(let code, _): return code
        }
    }

    var launcherFailure: LauncherFailure {
        switch self {
        case .failure(let code, let message):
            return LauncherFailure(code: code, message: message, hint: "", detail: "", exitCode: nil)
        }
    }
}

struct LauncherPendingSkin: Equatable {
    var fileName: String
    var filePath: String
    var bytes: Int64
    var sha256: String
}

struct LauncherPendingFont: Equatable {
    var fileName: String
    var filePath: String
    var bytes: Int64
    var sha256: String
}

struct LauncherAssetFile: Equatable {
    var remotePath: String
    var localPath: String
    var bytes: Int64
    var sha256: String
    var removeLocalAfterPush: Bool
}

enum LauncherAssetStore {
    static let maxSkinBytes: Int64 = 100 * 1024 * 1024
    static let fontBytes = 3_145_728
    static let fontHeaderSize = 0x80
    static let fontMaximumBlockSize: UInt32 = 0x332000
    static let fontFileName = "shared_font.bin"
    static let fontMagic = "CFNU"

    static let skinExtensions = [".manicskin", ".deltaskin"]

    static func skinImportsRoot(workspaceRoot: String) -> URL {
        URL(fileURLWithPath: workspaceRoot).appendingPathComponent("skin-imports", isDirectory: true)
    }

    static func fontsRoot(workspaceRoot: String) -> URL {
        URL(fileURLWithPath: workspaceRoot).appendingPathComponent("fonts", isDirectory: true)
    }

    static func fontPath(workspaceRoot: String) -> URL {
        fontsRoot(workspaceRoot: workspaceRoot).appendingPathComponent(fontFileName)
    }

    static func remoteSkinPath(_ fileName: String) -> String {
        "Documents/Skin Imports/" + (fileName as NSString).lastPathComponent
    }

    static var remoteFontPath: String { "Documents/Fonts/" + fontFileName }

    static func isSkinExtension(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "manicskin" || ext == "deltaskin"
    }

    static func validateSkin(_ sourcePath: String) throws {
        guard isSkinExtension(sourcePath) else {
            throw LauncherAssetError.failure(code: "skin_extension_invalid",
                message: "Choose a .manicskin or .deltaskin control-skin package (got: \((sourcePath as NSString).lastPathComponent)).")
        }
        guard FileProbe.exists(sourcePath) else {
            throw LauncherAssetError.failure(code: "skin_source_missing", message: "The skin file does not exist: \(sourcePath)")
        }
        let size = FileProbe.size(sourcePath) ?? 0
        guard size > 0 else {
            throw LauncherAssetError.failure(code: "skin_empty", message: "The skin file is empty.")
        }
        guard size <= maxSkinBytes else {
            throw LauncherAssetError.failure(code: "skin_too_large",
                message: "The skin file is \(FileProbe.formatBytes(size)); the limit is \(FileProbe.formatBytes(maxSkinBytes)).")
        }
        guard isValidZip(sourcePath) else {
            throw LauncherAssetError.failure(code: "skin_zip_invalid",
                message: "The skin package is not a readable ZIP archive.")
        }
    }

    static func importSkin(workspaceRoot: String, sourcePath: String, overwrite: Bool) throws -> LauncherPendingSkin {
        try validateSkin(sourcePath)
        let fileName = (sourcePath as NSString).lastPathComponent
        let root = skinImportsRoot(workspaceRoot: workspaceRoot)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destination.path), !overwrite {
            throw LauncherAssetError.failure(code: "skin_already_imported",
                message: "A skin with this file name is already waiting to be imported (\(fileName)). Replace it?")
        }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: sourcePath))
            try data.write(to: destination, options: .atomic)
        } catch {
            throw LauncherAssetError.failure(code: "skin_save_failed", message: "Could not save the skin: \(error.localizedDescription)")
        }
        guard let pending = pendingSkin(destination) else {
            throw LauncherAssetError.failure(code: "skin_save_failed", message: "The skin was written but could not be read back.")
        }
        return pending
    }

    static func pendingSkins(workspaceRoot: String) -> [LauncherPendingSkin] {
        let root = skinImportsRoot(workspaceRoot: workspaceRoot)
        guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return files.filter { isSkinExtension($0.path) }.compactMap(pendingSkin).sorted { $0.fileName < $1.fileName }
    }

    @discardableResult
    static func removePendingSkins(workspaceRoot: String) -> Int {
        var removed = 0
        for skin in pendingSkins(workspaceRoot: workspaceRoot) {
            do { try FileManager.default.removeItem(atPath: skin.filePath); removed += 1 } catch { }
        }
        return removed
    }

    static func validateFont(_ sourcePath: String) throws {
        guard (sourcePath as NSString).lastPathComponent.caseInsensitiveCompare(fontFileName) == .orderedSame else {
            throw LauncherAssetError.failure(code: "font_filename_invalid",
                message: "Choose the console's \(fontFileName) file (got: \((sourcePath as NSString).lastPathComponent)).")
        }
        guard FileProbe.exists(sourcePath) else {
            throw LauncherAssetError.failure(code: "font_source_missing", message: "The font file does not exist: \(sourcePath)")
        }
        let size = FileProbe.size(sourcePath) ?? 0
        guard size == Int64(fontBytes) else {
            throw LauncherAssetError.failure(code: "font_size_invalid",
                message: "The font file is \(size) bytes; the 3DS shared font must be exactly \(fontBytes) bytes (3 MiB).")
        }
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: sourcePath)) else {
            throw LauncherAssetError.failure(code: "font_source_unreadable", message: "Could not read the font file.")
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: fontHeaderSize + 4), header.count >= fontHeaderSize + 4 else {
            throw LauncherAssetError.failure(code: "font_header_invalid", message: "The font file is too short.")
        }
        let status = uint32(header, 0)
        let version = uint32(header, 4)
        let blockSize = uint32(header, 8)
        guard status == 2, version == 1 else {
            throw LauncherAssetError.failure(code: "font_header_invalid",
                message: "The font file is not a 3DS shared font block (status/version mismatch).")
        }
        guard blockSize > 0, blockSize <= fontMaximumBlockSize, fontHeaderSize + Int(blockSize) <= fontBytes else {
            throw LauncherAssetError.failure(code: "font_block_invalid", message: "The font file's block size is invalid.")
        }
        guard let magic = String(data: header.subdata(in: fontHeaderSize..<fontHeaderSize + 4), encoding: .ascii), magic == fontMagic else {
            throw LauncherAssetError.failure(code: "font_magic_invalid",
                message: "The font file does not contain the CFNU header at 0x80.")
        }
    }

    static func importFont(workspaceRoot: String, sourcePath: String) throws -> LauncherPendingFont {
        try validateFont(sourcePath)
        let root = fontsRoot(workspaceRoot: workspaceRoot)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = fontPath(workspaceRoot: workspaceRoot)
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: sourcePath))
            try data.write(to: destination, options: .atomic)
        } catch {
            throw LauncherAssetError.failure(code: "font_save_failed", message: "Could not save the font: \(error.localizedDescription)")
        }
        guard let pending = pendingFont(destination) else {
            throw LauncherAssetError.failure(code: "font_save_failed", message: "The font was written but could not be read back.")
        }
        return pending
    }

    static func localFont(workspaceRoot: String) -> LauncherPendingFont? {
        pendingFont(fontPath(workspaceRoot: workspaceRoot))
    }

    static func removeFont(workspaceRoot: String) -> Bool {
        let path = fontPath(workspaceRoot: workspaceRoot).path
        guard FileManager.default.fileExists(atPath: path) else { return false }
        do { try FileManager.default.removeItem(atPath: path); return true } catch { return false }
    }

    static func buildPendingPushFiles(workspaceRoot: String) throws -> [LauncherAssetFile] {
        var files = [LauncherAssetFile]()
        for skin in pendingSkins(workspaceRoot: workspaceRoot) {
            try validateSkin(skin.filePath)
            files.append(LauncherAssetFile(remotePath: remoteSkinPath(skin.fileName), localPath: skin.filePath,
                                           bytes: skin.bytes, sha256: skin.sha256, removeLocalAfterPush: true))
        }
        if let font = localFont(workspaceRoot: workspaceRoot) {
            try validateFont(font.filePath)
            files.append(LauncherAssetFile(remotePath: remoteFontPath, localPath: font.filePath,
                                           bytes: font.bytes, sha256: font.sha256, removeLocalAfterPush: false))
        }
        return files
    }

    private static func pendingSkin(_ url: URL) -> LauncherPendingSkin? {
        let path = url.path
        guard let size = FileProbe.size(path), let sha = FileProbe.sha256(ofFile: path) else { return nil }
        return LauncherPendingSkin(fileName: url.lastPathComponent, filePath: path, bytes: size, sha256: sha)
    }

    private static func pendingFont(_ url: URL) -> LauncherPendingFont? {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path),
              let size = FileProbe.size(path), let sha = FileProbe.sha256(ofFile: path) else { return nil }
        return LauncherPendingFont(fileName: url.lastPathComponent, filePath: path, bytes: size, sha256: sha)
    }

    /// macOS ships /usr/bin/unzip; use it for a real readability test of the package.
    private static func isValidZip(_ path: String) -> Bool {
        let executable = "/usr/bin/unzip"
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            return hasZipSignature(path)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-tqq", path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return hasZipSignature(path)
        }
    }

    private static func hasZipSignature(_ path: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)),
              let head = try? handle.read(upToCount: 4) else { return false }
        defer { try? handle.close() }
        return head == Data([0x50, 0x4B, 0x03, 0x04]) || head == Data([0x50, 0x4B, 0x05, 0x06])
    }

    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        guard data.count >= offset + 4 else { return 0 }
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(data[data.startIndex + offset + index]) << (8 * index)
        }
        return value
    }
}
