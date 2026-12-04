//
//  CheatStore.swift
//  3ds2apple macOS launcher
//
//  Launcher-side Citra/Azahar cheat archive. The user imports their own
//  <TITLEID>.txt; the file is validated with the same format/limits the iOS app
//  and runtime enforce, stored as
//      cheats/<TITLEID> - <SMDH English name>/<TITLEID>.txt
//  and pushed by Deploy to the app's Documents/Cheats/<TITLEID>.txt.
//
//  Nothing is enabled automatically and no codes are bundled.
//

import Foundation

enum LauncherCheatError: LocalizedError {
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

struct LauncherCheatEntry: Equatable {
    var name: String
    var enabled: Bool
    var codeLines: Int
    var noteLines: Int
}

struct LauncherCheatDocument: Equatable {
    var entries: [LauncherCheatEntry]
    var text: String

    var cheatCount: Int { entries.count }
    var codeLines: Int { entries.reduce(0) { $0 + $1.codeLines } }
}

struct LauncherCheatFile: Equatable {
    var titleID: String
    var folderPath: String
    var filePath: String
    var bytes: Int64
    var sha256: String
    var cheatCount: Int
    var codeLines: Int

    var fileName: String { (filePath as NSString).lastPathComponent }
}

enum LauncherCheatStore {
    static let maxFileBytes = 256 * 1024
    static let maxCheats = 128
    static let maxLinesPerCheat = 1024

    private static let titleIDPattern = try! NSRegularExpression(pattern: "^[0-9A-F]{16}$")
    private static let codeLinePattern = try! NSRegularExpression(pattern: "^[0-9A-Fa-f]{8}[ \t]+[0-9A-Fa-f]{8}$")
    private static let invalidFolderChars = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)

    /// <workspace>/cheats, next to the pack CLI's out/ directory.
    static func root(workspaceRoot: String) -> URL {
        URL(fileURLWithPath: workspaceRoot).appendingPathComponent("cheats", isDirectory: true)
    }

    static func root(launcherDataRoot: URL) -> URL {
        launcherDataRoot.appendingPathComponent("cheats", isDirectory: true)
    }

    static func normalizeTitleID(_ titleID: String) throws -> String {
        let normalized = titleID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !matches(normalized, titleIDPattern) {
            throw LauncherCheatError.failure(code: "cheat_title_invalid", message: "A cheat file name must be a 16-digit hexadecimal title ID (got: \(titleID)).")
        }
        return normalized
    }

    static func folderName(titleID: String, englishName: String?) throws -> String {
        let normalized = try normalizeTitleID(titleID)
        let cleaned = sanitize(englishName ?? "")
        return normalized + " - " + (cleaned.isEmpty ? "Game" : cleaned)
    }

    static func validateFileName(_ sourcePath: String, expectedTitleID: String) throws {
        let expected = try normalizeTitleID(expectedTitleID)
        let name = (sourcePath as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        guard ext.caseInsensitiveCompare("txt") == .orderedSame else {
            throw LauncherCheatError.failure(code: "cheat_filename_invalid",
                message: "Choose a .txt cheat file named after the game's title ID (\(expected).txt). Got: \(name)")
        }
        let stem = (name as NSString).deletingPathExtension
        guard matches(stem.uppercased(), titleIDPattern) else {
            throw LauncherCheatError.failure(code: "cheat_filename_invalid",
                message: "The cheat file name must be exactly the 16-digit title ID plus .txt (\(expected).txt). Got: \(name)")
        }
        guard stem.caseInsensitiveCompare(expected) == .orderedSame else {
            throw LauncherCheatError.failure(code: "cheat_title_mismatch",
                message: "This cheat file belongs to \(stem.uppercased()), but the selected game is \(expected). Rename the file to \(expected).txt or open the matching game's card.")
        }
    }

    static func validateSource(_ sourcePath: String, expectedTitleID: String) throws -> LauncherCheatDocument {
        try validateFileName(sourcePath, expectedTitleID: expectedTitleID)
        guard FileProbe.exists(sourcePath) else {
            throw LauncherCheatError.failure(code: "cheat_source_missing", message: "The cheat file does not exist: \(sourcePath)")
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: sourcePath)) else {
            throw LauncherCheatError.failure(code: "cheat_source_unreadable", message: "Could not read the cheat file.")
        }
        return try parse(data: data, label: sourcePath)
    }

    static func parse(data: Data, label: String) throws -> LauncherCheatDocument {
        if data.count > maxFileBytes {
            throw LauncherCheatError.failure(code: "cheat_file_too_large",
                message: "The cheat file is \(data.count) bytes; the limit is \(maxFileBytes / 1024) KiB.")
        }
        let utf8 = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        guard let text = String(data: utf8, encoding: .utf8) else {
            throw LauncherCheatError.failure(code: "cheat_not_utf8", message: "The cheat file must be UTF-8 text (\(label)).")
        }
        let cleanedText = text.replacingOccurrences(of: "\0", with: "")
        var entries: [LauncherCheatEntry] = []
        var current: (name: String, enabled: Bool, codeLines: Int, noteLines: Int)?
        var lineNumber = 0
        func finish() {
            if let section = current, section.codeLines > 0 {
                entries.append(LauncherCheatEntry(name: section.name, enabled: section.enabled, codeLines: section.codeLines, noteLines: section.noteLines))
            }
            current = nil
        }
        for rawLine in cleanedText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                finish()
                guard line.count >= 3, line.hasSuffix("]") else {
                    throw LauncherCheatError.failure(code: "cheat_section_invalid",
                        message: "Line \(lineNumber): a cheat name must be written as [name] (found: \(line)).")
                }
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else {
                    throw LauncherCheatError.failure(code: "cheat_section_invalid",
                        message: "Line \(lineNumber): the [name] section has an empty name.")
                }
                current = (name, false, 0, 0)
                continue
            }
            if line.hasPrefix("*") {
                if var section = current {
                    if line == "*citra_enabled" { section.enabled = true } else { section.noteLines += 1 }
                    current = section
                }
                continue
            }
            if line.hasPrefix("//") || line.hasPrefix("#") { continue }
            guard var section = current else {
                throw LauncherCheatError.failure(code: "cheat_code_outside_section",
                    message: "Line \(lineNumber): a code line must be inside a [name] section (\(line)).")
            }
            guard matches(line, codeLinePattern) else {
                throw LauncherCheatError.failure(code: "cheat_code_invalid",
                    message: "Line \(lineNumber): expected a Citra/Azahar code line as XXXXXXXX YYYYYYYY (two 8-digit hex values), found: \(line)")
            }
            section.codeLines += 1
            guard section.codeLines <= maxLinesPerCheat else {
                throw LauncherCheatError.failure(code: "cheat_too_many_lines",
                    message: "The cheat [\(section.name)] has more than \(maxLinesPerCheat) code lines.")
            }
            current = section
        }
        finish()
        guard !entries.isEmpty else {
            throw LauncherCheatError.failure(code: "cheat_no_entries",
                message: "The file defines no cheat. Add at least one [name] section with XXXXXXXX YYYYYYYY code lines.")
        }
        guard entries.count <= maxCheats else {
            throw LauncherCheatError.failure(code: "cheat_too_many_cheats",
                message: "The file defines \(entries.count) cheats; the limit is \(maxCheats).")
        }
        return LauncherCheatDocument(entries: entries, text: cleanedText)
    }

    static func importFile(workspaceRoot: String, titleID: String, englishName: String?, sourcePath: String, overwrite: Bool) throws -> LauncherCheatFile {
        let normalized = try normalizeTitleID(titleID)
        let document = try validateSource(sourcePath, expectedTitleID: normalized)
        if let existing = find(workspaceRoot: workspaceRoot, titleID: normalized), !overwrite {
            throw LauncherCheatError.failure(code: "cheat_already_imported",
                message: "A cheat file for \(normalized) is already imported (\(existing.filePath)). Replace it?")
        }
        let root = root(workspaceRoot: workspaceRoot)
        let folder = root.appendingPathComponent(try folderName(titleID: normalized, englishName: englishName), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(normalized + ".txt")
        do {
            try Data(document.text.utf8).write(to: destination, options: .atomic)
        } catch {
            throw LauncherCheatError.failure(code: "cheat_save_failed", message: "Could not save the cheat file: \(error.localizedDescription)")
        }
        // Keep exactly one archive folder per title when the SMDH English name changes.
        for old in findFolders(workspaceRoot: root, titleID: normalized) where old.standardizedFileURL != folder.standardizedFileURL {
            try? FileManager.default.removeItem(at: old)
        }
        guard let stored = find(workspaceRoot: workspaceRoot, titleID: normalized) else {
            throw LauncherCheatError.failure(code: "cheat_save_failed", message: "The cheat file was written but could not be read back.")
        }
        return stored
    }

    static func find(workspaceRoot: String, titleID: String) -> LauncherCheatFile? {
        guard let normalized = try? normalizeTitleID(titleID) else { return nil }
        let root = root(workspaceRoot: workspaceRoot)
        for folder in findFolders(workspaceRoot: root, titleID: normalized) {
            guard let file = findFile(folder, titleID: normalized) else { continue }
            let bytes = FileProbe.size(file.path) ?? 0
            let sha = FileProbe.sha256(ofFile: file.path) ?? ""
            guard let data = try? Data(contentsOf: file),
                  let document = try? parse(data: data, label: file.path) else { continue }
            return LauncherCheatFile(titleID: normalized, folderPath: folder.path, filePath: file.path,
                                     bytes: bytes, sha256: sha, cheatCount: document.cheatCount, codeLines: document.codeLines)
        }
        return nil
    }

    static func remove(workspaceRoot: String, titleID: String) -> Bool {
        guard let normalized = try? normalizeTitleID(titleID) else { return false }
        let root = root(workspaceRoot: workspaceRoot)
        var removed = false
        for folder in findFolders(workspaceRoot: root, titleID: normalized) {
            do { try FileManager.default.removeItem(at: folder); removed = true } catch { }
        }
        return removed
    }

    private static func findFolders(workspaceRoot: URL, titleID: String) -> [URL] {
        guard let children = try? FileManager.default.contentsOfDirectory(at: workspaceRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        let prefix = titleID + " - "
        return children.filter { url in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
            let name = url.lastPathComponent
            return name.uppercased().hasPrefix(prefix) || name.caseInsensitiveCompare(titleID) == .orderedSame
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func findFile(_ folder: URL, titleID: String) -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        return files.first {
            $0.pathExtension.caseInsensitiveCompare("txt") == .orderedSame
                && ($0.deletingPathExtension().lastPathComponent).caseInsensitiveCompare(titleID) == .orderedSame
        }
    }

    private static func sanitize(_ name: String) -> String {
        let mapped = String(name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.map { scalar in
            invalidFolderChars.contains(scalar) ? "_" : String(scalar)
        }.joined())
        var cleaned = mapped.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if cleaned.count > 120 { cleaned = String(cleaned.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: " .")) }
        return cleaned
    }

    private static func matches(_ text: String, _ regex: NSRegularExpression) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)) != nil
    }
}
