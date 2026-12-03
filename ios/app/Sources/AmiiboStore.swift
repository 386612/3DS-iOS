//
//  AmiiboStore.swift
//  3ds2apple
//
//  0.5.1: the in-game Amiibo page's file side. Documents/Amiibo is a folder of
//  already decrypted amiibo dumps (.bin, the tag's 540-byte NFC read); the page
//  lists them and taps load one, and the Files picker can copy another one in.
//  The runtime is pointed at the chosen file with zk_set_amiibo_path; "Remove"
//  deletes the loaded file and calls zk_clear_amiibo.
//
//  The app does not decrypt anything and does not handle amiibo keys: the
//  runtime accepts a decrypted 540-byte dump directly. Unlike the 0.5.0 page the
//  folder may keep several dumps (the page lists them all); importing only adds
//  or replaces one file, it never deletes the others.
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
struct AmiiboFile: Equatable, Identifiable {
    let url: URL
    let bytes: Int

    var name: String { url.lastPathComponent }
    var id: String { name }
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

    /// Every .bin dump in Documents/Amiibo, sorted by file name.
    static func availableFiles(documents: URL) -> [AmiiboFile] {
        let folder = folderURL(documents: documents)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return []
        }
        return names
            .filter { $0.lowercased().hasSuffix(".bin") }
            .sorted()
            .map { name in
                let url = folder.appendingPathComponent(name, isDirectory: false)
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return AmiiboFile(url: url, bytes: bytes)
            }
    }

    /// The first dump (the next-load fallback when no file name is stored).
    static func currentFile(documents: URL) -> AmiiboFile? {
        availableFiles(documents: documents).first
    }

    /// One named dump, nil when it does not exist.
    static func file(named name: String, documents: URL) -> AmiiboFile? {
        let safeName = (name as NSString).lastPathComponent
        guard safeName.lowercased().hasSuffix(".bin") else { return nil }
        let url = folderURL(documents: documents).appendingPathComponent(safeName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return AmiiboFile(url: url, bytes: bytes)
    }

    /// Whether url is one of the .bin files in Documents/Amiibo (the page only
    /// loads files from that folder, never an arbitrary URL).
    static func contains(url: URL, documents: URL) -> Bool {
        let folder = folderURL(documents: documents).standardizedFileURL.path
        let candidate = url.standardizedFileURL.path
        guard candidate.hasPrefix(folder + "/") else { return false }
        return candidate.lowercased().hasSuffix(".bin")
    }

    /// Copies the picked .bin into Documents/Amiibo. The folder keeps the other
    /// dumps: an import adds or replaces the picked file name only. Returns the
    /// stored file, or a user-facing error.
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
            return .failure(AmiiboImportError(message: L10n.format("The amiibo file is %ld bytes; read a 540-byte .bin dump from your tag.", data.count)))
        }
        let folder = folderURL(documents: documents)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return .failure(AmiiboImportError(message: error.localizedDescription))
        }
        let name = sanitizedName(source.lastPathComponent)
        let destination = folder.appendingPathComponent(name, isDirectory: false)
        do {
            try data.write(to: destination, options: Data.WritingOptions.atomic)
        } catch {
            return .failure(AmiiboImportError(message: error.localizedDescription))
        }
        return .success(AmiiboFile(url: destination, bytes: data.count))
    }

    /// Deletes one named dump (the runtime is cleared by the caller); other
    /// dumps stay.
    @discardableResult
    static func removeFile(named name: String, documents: URL) -> String? {
        let safeName = (name as NSString).lastPathComponent
        guard safeName.lowercased().hasSuffix(".bin") else { return nil }
        let url = folderURL(documents: documents).appendingPathComponent(safeName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            try FileManager.default.removeItem(at: url)
            return nil
        } catch {
            return error.localizedDescription
        }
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
