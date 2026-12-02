//
//  AmiiboStore.swift
//  3ds2apple
//
//  The in-game Amiibo page's file side (0.5.0 final): the user picks one amiibo
//  dump (.bin, a 540-byte NFC tag read) from the Files app, the app copies it
//  into Documents/Amiibo and the runtime is pointed at it with
//  zk_set_amiibo_path; "Remove" deletes the copy and calls zk_clear_amiibo.
//
//  The folder keeps exactly one dump (the current one), so the page can always
//  show a single loaded file; importing a new dump replaces the old one. The
//  runtime reads the dump into memory itself, so the file only has to exist when
//  the App calls zk_set_amiibo_path.
//
//  Foundation only: the file handling is host-testable and the picker UI lives
//  in AmiiboPageView (the in-game menu).
//

import Foundation

/// A user-facing amiibo import failure (the message is localized when shown).
struct AmiiboImportError: Error, Equatable {
    let message: String
}

/// One amiibo dump the user loaded.
struct AmiiboFile: Equatable {
    let url: URL
    let bytes: Int

    var name: String { url.lastPathComponent }
}

enum AmiiboStore {
    static let folderName = "Amiibo"
    /// A real amiibo dump is the tag's 540-byte NFC read (the runtime takes that
    /// format). Anything else is refused with an explanatory message.
    static let expectedDumpBytes = 540
    /// Cheap upper bound before reading a picked file into memory (a converted
    /// dump can carry padding, but a multi-megabyte file is not a dump).
    static let maximumDumpBytes = 4096
    /// The user's own amiibo keys file the runtime reads from the dump's folder
    /// (amiitool's 160-byte retail key file, raw or as 320 hex characters). The
    /// app never ships keys; the user imports their own.
    static let keysFileName = "keys.bin"
    static let expectedKeysBytes = 160
    static let hexKeysBytes = 320
    static let maximumKeysBytes = 4096

    static func folderURL(documents: URL) -> URL {
        documents.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The single current dump, nil when the user has not loaded one.
    static func currentFile(documents: URL) -> AmiiboFile? {
        let folder = folderURL(documents: documents)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return nil
        }
        let binName = names
            .filter { $0.lowercased().hasSuffix(".bin") }
            .filter { $0.lowercased() != keysFileName }
            .sorted()
            .first
        guard let binName else { return nil }
        let url = folder.appendingPathComponent(binName, isDirectory: false)
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return AmiiboFile(url: url, bytes: bytes)
    }

    /// Copies the picked .bin into Documents/Amiibo (replacing the current
    /// dump). Returns the stored file, or a user-facing error.
    /// The caller (the Files picker page) owns the security-scoped access to
    /// the picked URL; this helper only reads and copies it, so it stays
    /// Foundation-only and host-testable.
    static func importFile(from source: URL, documents: URL) -> Result<AmiiboFile, AmiiboImportError> {
        let data: Data
        do {
            data = try Data(contentsOf: source)
        } catch {
            return .failure(AmiiboImportError(message: L10n.format("The amiibo file could not be read: %@", error.localizedDescription)))
        }
        guard !data.isEmpty, data.count <= maximumDumpBytes else {
            return .failure(AmiiboImportError(message: L10n.format("The amiibo file is %ld bytes; a 540-byte .bin dump is expected.", data.count)))
        }
        guard data.count == expectedDumpBytes else {
            return .failure(AmiiboImportError(message: L10n.format("The amiibo file is %ld bytes; a 540-byte .bin dump is expected. Read the tag with an amiibo dump tool first.", data.count)))
        }
        let folder = folderURL(documents: documents)
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return .failure(AmiiboImportError(message: error.localizedDescription))
        }
        // Keep exactly one dump: drop previous .bin files first.
        removeCurrent(documents: documents)
        let name = sanitizedName(source.lastPathComponent)
        let destination = folder.appendingPathComponent(name, isDirectory: false)
        do {
            try data.write(to: destination, options: Data.WritingOptions.atomic)
        } catch {
            return .failure(AmiiboImportError(message: error.localizedDescription))
        }
        return .success(AmiiboFile(url: destination, bytes: data.count))
    }

    /// The user's own amiibo keys file, nil when it was not imported yet.
    static func keysFile(documents: URL) -> AmiiboFile? {
        let url = folderURL(documents: documents).appendingPathComponent(keysFileName,
                                                                        isDirectory: false)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return AmiiboFile(url: url, bytes: bytes)
    }

    /// Copies the picked keys file to Documents/Amiibo/keys.bin. The runtime
    /// reads amiitool's 160-byte retail key file, raw or as 320 hex characters;
    /// anything else is refused. The caller (the picker page) owns the
    /// security-scoped access to the picked URL.
    static func importKeys(from source: URL,
                           documents: URL) -> Result<AmiiboFile, AmiiboImportError> {
        let data: Data
        do {
            data = try Data(contentsOf: source)
        } catch {
            return .failure(AmiiboImportError(message: L10n.format("The amiibo keys file could not be read: %@", error.localizedDescription)))
        }
        guard isKeysData(data) else {
            return .failure(AmiiboImportError(message: L10n.format("The amiibo keys file is %ld bytes; amiitool's 160-byte keys.bin (raw or 320 hex characters) is expected.", data.count)))
        }
        let folder = folderURL(documents: documents)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return .failure(AmiiboImportError(message: error.localizedDescription))
        }
        let destination = folder.appendingPathComponent(keysFileName, isDirectory: false)
        do {
            try data.write(to: destination, options: Data.WritingOptions.atomic)
        } catch {
            return .failure(AmiiboImportError(message: error.localizedDescription))
        }
        return .success(AmiiboFile(url: destination, bytes: data.count))
    }

    /// Whether the bytes are a raw 160-byte key file or 320 hex characters
    /// (whitespace/newlines around the hex are tolerated).
    static func isKeysData(_ data: Data) -> Bool {
        if data.count == expectedKeysBytes { return true }
        if data.count > maximumKeysBytes { return false }
        guard let text = String(data: data, encoding: .utf8) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == hexKeysBytes else { return false }
        return trimmed.allSatisfy { $0.isHexDigit }
    }

    /// Deletes the current dump (the runtime is cleared by the caller); the
    /// user's keys.bin is kept because it is not part of the dump.
    @discardableResult
    static func removeCurrent(documents: URL) -> String? {
        let folder = folderURL(documents: documents)
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else {
            return nil
        }
        for name in names where name.lowercased().hasSuffix(".bin") && name.lowercased() != keysFileName {
            do {
                try fileManager.removeItem(at: folder.appendingPathComponent(name, isDirectory: false))
            } catch {
                return error.localizedDescription
            }
        }
        return nil
    }

    /// A safe file name for the copy: the picked name reduced to ASCII letters,
    /// digits, dots, dashes and underscores, ending in .bin.
    static func sanitizedName(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
        var stem = (base as NSString).deletingPathExtension
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        stem = String(stem.unicodeScalars.filter { allowed.contains($0) })
        if stem.isEmpty { stem = "amiibo" }
        if stem.count > 64 { stem = String(stem.prefix(64)) }
        return stem + ".bin"
    }
}
