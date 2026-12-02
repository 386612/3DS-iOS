//
//  ConsoleFontFile.swift
//  3ds2apple
//
//  0.5.0 final: the user's own 3DS shared font block (shared_font.bin).
//
//  A retail console keeps its shared font as a CFNU block in NAND
//  (sysdata/shared_font.bin); the runtime normally builds the shared font from
//  the bundled Noto subsets, but a user can drop the console's own block on the
//  device to get every glyph the console has (needed by some Chinese fan
//  translations). The app only copies the user's file, never ships one:
//  Documents/Fonts/shared_font.bin, with the console's own 3,145,728-byte dump
//  format:
//    0x00 u32 status   == 2
//    0x04 u32 version  == 1
//    0x08 u32 block size (the payload length after the 0x80-byte header)
//    0x80      "CFNU"  magic
//    file length >= 0x80 + block size
//  gpu patch 0036 validates the same header and points the runtime at the file
//  with ZAKURO_SHARED_FONT_BLOCK; it truncates the payload by the header size.
//
//  Foundation only: import/validation/diagnostics are host-testable; the Files
//  picker itself lives in SystemSettingsPage, and the caller owns the
//  security-scoped access to the picked URL.
//

import Foundation

/// A validated user-provided console shared font block.
struct ConsoleFontFile: Equatable {
    let url: URL
    let bytes: Int
    let blockSize: Int
}

/// A user-facing console-font import failure.
struct ConsoleFontImportError: Error, Equatable {
    let message: String
}

/// The state of Documents/Fonts/shared_font.bin.
enum ConsoleFontFileStatus: Equatable {
    case missing
    case invalid(String)
    case valid(ConsoleFontFile)

    var isValid: Bool {
        if case .valid = self { return true }
        return false
    }

    var file: ConsoleFontFile? {
        if case .valid(let file) = self { return file }
        return nil
    }
}

enum ConsoleFontFileStore {
    static let folderName = "Fonts"
    static let fileName = "shared_font.bin"
    static let headerSize = 0x80
    /// The largest payload the runtime accepts (0x332000 from the 3DS shared
    /// font format); the user's retail block is 0x2CD28C.
    static let maximumBlockSize = 0x332000
    /// A generous upper bound for the picked file (the retail dump is 0x300000,
    /// padded past 0x80 + block size).
    static let maximumFileBytes = 0x400000

    static func folderURL(documents: URL) -> URL {
        documents.appendingPathComponent(folderName, isDirectory: true)
    }

    static func fileURL(documents: URL) -> URL {
        folderURL(documents: documents).appendingPathComponent(fileName, isDirectory: false)
    }

    /// The current file's state; validates the header and file length.
    static func status(documents: URL) -> ConsoleFontFileStatus {
        let url = fileURL(documents: documents)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return .missing }
        let fileSize = ((try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .invalid(L10n.tr("The console font file could not be read."))
        }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: headerSize + 4)) ?? Data()
        switch validate(header: header, fileSize: fileSize, url: url) {
        case .success(let file): return .valid(file)
        case .failure(let error): return .invalid(error.message)
        }
    }

    /// Copies the picked file to Documents/Fonts/shared_font.bin after checking
    /// the header. The caller owns the security-scoped access to source.
    static func importFile(from source: URL,
                           documents: URL) -> Result<ConsoleFontFile, ConsoleFontImportError> {
        let data: Data
        do {
            data = try Data(contentsOf: source)
        } catch {
            return .failure(ConsoleFontImportError(
                message: L10n.format("The console font file could not be read: %@", error.localizedDescription)))
        }
        guard data.count <= maximumFileBytes else {
            return .failure(ConsoleFontImportError(
                message: L10n.tr("The console font file is too large.")))
        }
        let destination = fileURL(documents: documents)
        switch validate(header: data, fileSize: data.count, url: destination) {
        case .failure(let error):
            return .failure(error)
        case .success:
            do {
                try FileManager.default.createDirectory(at: folderURL(documents: documents),
                                                        withIntermediateDirectories: true)
                try data.write(to: destination, options: Data.WritingOptions.atomic)
            } catch {
                return .failure(ConsoleFontImportError(message: error.localizedDescription))
            }
            return .success(ConsoleFontFile(url: destination,
                                            bytes: data.count,
                                            blockSize: blockSize(in: data) ?? 0))
        }
    }

    /// Deletes Documents/Fonts/shared_font.bin; the bundled font is used after
    /// the next app launch (the caller turns the setting off).
    @discardableResult
    static func remove(documents: URL) -> String? {
        let url = fileURL(documents: documents)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            try fileManager.removeItem(at: url)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// One diagnostics suffix for the settings toggle and the runtime env:
    /// off / applied:/path / invalid:reason / missing.
    static func diagnosticsLine(enabled: Bool, documents: URL) -> String {
        guard enabled else { return "off" }
        switch status(documents: documents) {
        case .missing:
            return "missing"
        case .invalid(let reason):
            return "invalid:\(reason)"
        case .valid:
            return "applied:\(fileURL(documents: documents).path)"
        }
    }

    // MARK: - Validation

    static func validate(header: Data,
                         fileSize: Int,
                         url: URL) -> Result<ConsoleFontFile, ConsoleFontImportError> {
        guard fileSize >= headerSize + 4 else {
            return .failure(ConsoleFontImportError(
                message: L10n.tr("The console font file is too short.")))
        }
        guard let status = littleEndianUInt32(header, at: 0),
              let version = littleEndianUInt32(header, at: 4),
              let blockSize = littleEndianUInt32(header, at: 8) else {
            return .failure(ConsoleFontImportError(
                message: L10n.tr("The console font file is too short.")))
        }
        guard status == 2, version == 1 else {
            return .failure(ConsoleFontImportError(
                message: L10n.tr("The console font file is not a 3DS shared font block (status/version mismatch).")))
        }
        guard blockSize > 0, Int(blockSize) <= maximumBlockSize else {
            return .failure(ConsoleFontImportError(
                message: L10n.tr("The console font file's block size is invalid.")))
        }
        guard headerSize + Int(blockSize) <= fileSize else {
            return .failure(ConsoleFontImportError(
                message: L10n.tr("The console font file's block size does not fit the file.")))
        }
        guard let magic = String(bytes: header[headerSize..<headerSize + 4], encoding: .ascii),
              magic == "CFNU" else {
            return .failure(ConsoleFontImportError(
                message: L10n.tr("The console font file does not contain the CFNU header at 0x80.")))
        }
        return .success(ConsoleFontFile(url: url,
                                        bytes: fileSize,
                                        blockSize: Int(blockSize)))
    }

    /// The block size field of an already validated file.
    static func blockSize(in data: Data) -> Int? {
        littleEndianUInt32(data, at: 8).map(Int.init)
    }

    private static func littleEndianUInt32(_ data: Data, at offset: Int) -> UInt32? {
        guard data.count >= offset + 4 else { return nil }
        var value: UInt32 = 0
        let base = data.startIndex + offset
        for index in 0..<4 {
            value |= UInt32(data[base + index]) << (8 * index)
        }
        return value
    }
}
