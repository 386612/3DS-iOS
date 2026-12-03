//
//  AmiiboStore.swift
//  3ds2apple
//
//  0.5.1: the in-game Amiibo page's file side. The user picks one already
//  decrypted amiibo dump (.bin, a 540-byte NFC tag read) from the Files app,
//  the app copies it into Documents/Amiibo and the runtime is pointed at it with
//  zk_set_amiibo_path; "Remove" deletes the copy and calls zk_clear_amiibo.
//
//  The app does not decrypt anything and does not handle amiibo keys: the
//  runtime accepts a decrypted 540-byte dump directly. The folder keeps exactly
//  one dump (the current one), so the page can always show a single loaded file;
//  importing a new dump replaces the old one. The runtime reads the dump into
//  memory itself, so the file only has to exist when the App calls
//  zk_set_amiibo_path.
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
    /// A decrypted amiibo dump is the tag's 540-byte NFC read (the runtime takes
    /// that format). Anything else is refused with an explanatory message.
    static let expectedDumpBytes = 540
    /// Cheap upper bound before reading a picked file into memory (a dump can
    /// carry a little padding, but a multi-megabyte file is not a dump).
    static let maximumDumpBytes = 4096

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
            .sorted()
            .first
        guard let binName else { return nil }
        let url = folder.appendingPathComponent(binName, isDirectory: false)
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return AmiiboFile(url: url, bytes: bytes)
    }

    /// Copies the picked .bin into Documents/Amiibo (replacing the current
    /// dump). Returns the stored file, or a user-facing error.
    /// The caller (the Files picker page) owns the file access; this helper only
    /// reads and copies it, so it stays Foundation-only and host-testable.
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

    /// Deletes the current dump (the runtime is cleared by the caller).
    @discardableResult
    static func removeCurrent(documents: URL) -> String? {
        let folder = folderURL(documents: documents)
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else {
            return nil
        }
        for name in names where name.lowercased().hasSuffix(".bin") {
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
