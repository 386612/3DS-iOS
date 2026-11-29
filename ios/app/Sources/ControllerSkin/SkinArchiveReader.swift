//
//  SkinArchiveReader.swift
//  3ds2apple
//
//  Reads a ManicSkin / DeltaSkin ZIP package (flat info.json + PDF/PNG/CAF
//  resources) into a staging directory with the safety rules from
//  .internal/skin-import-design.md:
//
//  - hard limits on archive size, entries, per-entry and total uncompressed
//    bytes, central directory size;
//  - stored/deflate only, no encryption, no multi-disk, no ZIP64;
//  - path safety (zip-slip, absolute paths, nested folders, duplicate names
//    after Unicode normalisation and case folding);
//  - file-type whitelist plus magic-number sniffing;
//  - CRC/size verification before a file is written through an atomic rename.
//
//  It is self-contained (Foundation + Compression + CryptoKit, no app types) so
//  the malicious-archive unit tests compile and run with swiftc on the macOS VM.
//

import Compression
import CryptoKit
import Foundation

// MARK: - Errors

public struct SkinImportError: Error, Equatable {
    public let issues: [SkinIssue]

    public init(issues: [SkinIssue]) {
        self.issues = issues
    }

    public init(_ issue: SkinIssue) {
        self.issues = [issue]
    }

    public var firstError: SkinIssue? {
        issues.first { $0.severity == .error } ?? issues.first
    }
}

extension SkinImportError: LocalizedError {
    public var errorDescription: String? {
        firstError?.detail
    }
}

// MARK: - Limits / results

public struct SkinArchiveLimits: Equatable {
    public var maximumArchiveBytes: UInt64
    public var maximumEntries: Int
    public var maximumEntryBytes: UInt64
    public var maximumTotalBytes: UInt64
    public var maximumCentralDirectoryBytes: Int
    public var maximumInfoBytes: Int
    public var allowedExtensions: Set<String>

    public init(maximumArchiveBytes: UInt64 = 64 * 1024 * 1024,
                maximumEntries: Int = 256,
                maximumEntryBytes: UInt64 = 32 * 1024 * 1024,
                maximumTotalBytes: UInt64 = 128 * 1024 * 1024,
                maximumCentralDirectoryBytes: Int = 4 * 1024 * 1024,
                maximumInfoBytes: Int = 1_048_576,
                allowedExtensions: Set<String> = ["json", "pdf", "png", "caf"]) {
        self.maximumArchiveBytes = maximumArchiveBytes
        self.maximumEntries = maximumEntries
        self.maximumEntryBytes = maximumEntryBytes
        self.maximumTotalBytes = maximumTotalBytes
        self.maximumCentralDirectoryBytes = maximumCentralDirectoryBytes
        self.maximumInfoBytes = maximumInfoBytes
        self.allowedExtensions = allowedExtensions
    }

    public static let standard = SkinArchiveLimits()
}

public struct SkinArchiveFile: Equatable {
    public let name: String
    public let bytes: UInt64
    public let sha256: String

    public init(name: String, bytes: UInt64, sha256: String) {
        self.name = name
        self.bytes = bytes
        self.sha256 = sha256
    }
}

public struct SkinArchiveContents: Equatable {
    public let fileNames: Set<String>
    public let files: [SkinArchiveFile]
    public let infoJSONData: Data
    public let totalBytes: UInt64
    public let skippedEntries: [String]

    public init(fileNames: Set<String>,
                files: [SkinArchiveFile],
                infoJSONData: Data,
                totalBytes: UInt64,
                skippedEntries: [String]) {
        self.fileNames = fileNames
        self.files = files
        self.infoJSONData = infoJSONData
        self.totalBytes = totalBytes
        self.skippedEntries = skippedEntries
    }
}

// MARK: - Hashing

public enum SkinHashing {
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(fileAt url: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not read the archive"))
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try? handle.read(upToCount: 1_048_576)
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Small CRC-32

private enum SkinCRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - Atomic file writer

private enum SkinFileWriter {
    static func write(_ data: Data, to url: URL, fileManager: FileManager) throws {
        let directory = url.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not create the staging folder"))
        }
        let temporary = directory.appendingPathComponent(".tmp-" + UUID().uuidString)
        do {
            try data.write(to: temporary, options: [])
            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: url)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw SkinImportError(.error(.ioFailure, "could not write a file inside the staging folder"))
        }
    }
}

// MARK: - Reader

public enum SkinArchiveReader {
    public static func isZipArchive(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else { return false }
        return magic == Data([0x50, 0x4B, 0x03, 0x04])
            || magic == Data([0x50, 0x4B, 0x05, 0x06])
    }

    public static func extract(from archiveURL: URL,
                               to directory: URL,
                               limits: SkinArchiveLimits = .standard,
                               fileManager: FileManager = .default) throws -> SkinArchiveContents {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: archiveURL)
        } catch {
            throw failure(.ioFailure, "could not open the skin archive")
        }
        defer { try? handle.close() }

        let fileSize: UInt64
        do {
            fileSize = try handle.seekToEnd()
        } catch {
            throw failure(.zipDamaged, "could not read the skin archive")
        }
        guard fileSize >= 22 else {
            throw failure(.notZip, "the selected file is not a ZIP archive")
        }
        guard fileSize <= limits.maximumArchiveBytes else {
            throw failure(.zipTooLarge, "the archive is larger than " + String(limits.maximumArchiveBytes / (1024 * 1024)) + " MB")
        }

        let tailSize = Int(min(fileSize, UInt64(22 + 0xFFFF)))
        let tailStart = fileSize - UInt64(tailSize)
        let tail = try readBytes(handle: handle, offset: tailStart, count: tailSize, fileSize: fileSize)
        guard let endRecord = findEndOfCentralDirectory(in: tail) else {
            throw failure(.notZip, "the selected file is not a ZIP archive")
        }

        let entryCount = Int(try readUInt16(tail, endRecord + 10))
        let centralSize = UInt64(try readUInt32(tail, endRecord + 12))
        let centralOffset = UInt64(try readUInt32(tail, endRecord + 16))
        guard entryCount <= limits.maximumEntries else {
            throw failure(.zipTooManyEntries, "the archive has " + String(entryCount) + " entries; the limit is " + String(limits.maximumEntries))
        }
        guard centralSize <= UInt64(limits.maximumCentralDirectoryBytes),
              centralOffset <= fileSize,
              centralSize <= fileSize - centralOffset else {
            throw failure(.zipDamaged, "the ZIP central directory is damaged")
        }
        let central = try readBytes(handle: handle, offset: centralOffset, count: Int(centralSize), fileSize: fileSize)

        var parsed: [CentralEntry] = []
        var position = 0
        for _ in 0..<entryCount {
            guard position + 46 <= central.count,
                  try readUInt32(central, position) == 0x0201_4B50 else {
                throw failure(.zipDamaged, "the ZIP central directory is damaged")
            }
            let flags = try readUInt16(central, position + 8)
            let method = try readUInt16(central, position + 10)
            let crc = try readUInt32(central, position + 16)
            let compressedSize = UInt64(try readUInt32(central, position + 20))
            let uncompressedSize = UInt64(try readUInt32(central, position + 24))
            let nameLength = Int(try readUInt16(central, position + 28))
            let extraLength = Int(try readUInt16(central, position + 30))
            let commentLength = Int(try readUInt16(central, position + 32))
            let diskStart = try readUInt16(central, position + 34)
            let localOffset = UInt64(try readUInt32(central, position + 42))
            let recordLength = 46 + nameLength + extraLength + commentLength
            guard position + recordLength <= central.count else {
                throw failure(.zipDamaged, "the ZIP central directory is damaged")
            }
            if flags & 0x0001 != 0 || flags & 0x0040 != 0 {
                throw failure(.unsupportedCompression, "encrypted skin archives are not supported")
            }
            guard diskStart == 0 else {
                throw failure(.zipDamaged, "multi-disk ZIP archives are not supported")
            }
            guard compressedSize != 0xFFFF_FFFF,
                  uncompressedSize != 0xFFFF_FFFF,
                  localOffset != 0xFFFF_FFFF else {
                throw failure(.zipDamaged, "ZIP64 skin archives are not supported")
            }
            guard method == 0 || method == 8 else {
                throw failure(.unsupportedCompression, "the archive uses an unsupported compression method")
            }
            let nameData = central.subdata(in: (position + 46)..<(position + 46 + nameLength))
            guard let name = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: .isoLatin1) else {
                throw failure(.unsafePath, "the archive contains a file name that is not valid text")
            }
            parsed.append(CentralEntry(name: name,
                                       isDirectory: name.hasSuffix("/"),
                                       method: method,
                                       crc: crc,
                                       compressedSize: compressedSize,
                                       uncompressedSize: uncompressedSize,
                                       localOffset: localOffset))
            position += recordLength
        }

        var skippedEntries: [String] = []
        var candidates: [CentralEntry] = []
        for entry in parsed {
            if entry.isDirectory { continue }
            if isJunkEntry(entry.name) {
                skippedEntries.append(entry.name)
                continue
            }
            guard let safeName = validatedRelativeName(entry.name) else {
                throw failure(.unsafePath, "the archive contains an unsafe file name")
            }
            candidates.append(entry.withName(safeName))
        }
        guard !candidates.isEmpty else {
            throw failure(.notZip, "the archive does not contain any files")
        }

        let wrapper = commonWrapper(candidates.map { $0.name })
        var totalBytes: UInt64 = 0
        var filesToExtract: [CentralEntry] = []
        var seen = Set<String>()

        for candidate in candidates {
            var entry = candidate
            if let wrapper = wrapper {
                let prefix = wrapper + "/"
                guard entry.name.hasPrefix(prefix) else {
                    throw failure(.unsafePath, "the archive mixes a wrapper folder and root files")
                }
                entry = entry.withName(String(entry.name.dropFirst(prefix.count)))
            }
            guard !entry.name.contains("/") else {
                throw failure(.unsafePath, "nested folders are not supported; the skin files must be flat")
            }
            guard !entry.name.isEmpty, entry.name != ".", entry.name != ".." else {
                throw failure(.unsafePath, "the archive contains an unsafe file name")
            }
            guard entry.name.count <= 255 else {
                throw failure(.unsafePath, "the archive contains a file name that is too long")
            }
            let folded = entry.name.precomposedStringWithCanonicalMapping.lowercased()
            guard seen.insert(folded).inserted else {
                throw failure(.unsafePath, "the archive contains two files with the same name")
            }
            let ext = (entry.name as NSString).pathExtension.lowercased()
            guard limits.allowedExtensions.contains(ext) else {
                throw failure(.badAssetType, "the archive contains a file type this app cannot import")
            }
            if ext == "json", entry.name != "info.json" {
                throw failure(.badAssetType, "only info.json is allowed at the package root")
            }
            if entry.name == "info.json" {
                guard entry.uncompressedSize <= UInt64(limits.maximumInfoBytes) else {
                    throw failure(.zipTooLarge, "info.json is too large")
                }
            }
            guard entry.uncompressedSize <= limits.maximumEntryBytes else {
                throw failure(.zipTooLarge, "a file in the archive is too large to import")
            }
            totalBytes += entry.uncompressedSize
            guard totalBytes <= limits.maximumTotalBytes else {
                throw failure(.zipTooLarge, "the skin unpacks to more than " + String(limits.maximumTotalBytes / (1024 * 1024)) + " MB")
            }
            filesToExtract.append(entry)
        }

        var infoJSONData: Data?
        var extractedFiles: [SkinArchiveFile] = []
        for entry in filesToExtract {
            let payload = try readPayload(for: entry, handle: handle, fileSize: fileSize)
            guard UInt64(payload.count) == entry.uncompressedSize else {
                throw failure(.zipDamaged, "a file inside the archive has the wrong size")
            }
            guard SkinCRC32.checksum(payload) == entry.crc else {
                throw failure(.zipDamaged, "a file inside the archive failed its checksum")
            }
            if entry.name != "info.json" {
                try validateMagic(name: entry.name, payload: payload)
            }
            let target = directory.appendingPathComponent(entry.name, isDirectory: false)
            let basePath = directory.standardizedFileURL.path
            guard target.standardizedFileURL.path.hasPrefix(basePath + "/") else {
                throw failure(.unsafePath, "the archive writes outside the staging folder")
            }
            try SkinFileWriter.write(payload, to: target, fileManager: fileManager)
            extractedFiles.append(SkinArchiveFile(name: entry.name,
                                                  bytes: UInt64(payload.count),
                                                  sha256: SkinHashing.sha256(payload)))
            if entry.name == "info.json" {
                infoJSONData = payload
            }
        }

        guard let infoData = infoJSONData else {
            throw failure(.missingInfoJSON, "the archive has no info.json at its root")
        }
        guard extractedFiles.count > 1 else {
            throw failure(.missingInfoJSON, "the archive only contains info.json")
        }

        return SkinArchiveContents(fileNames: Set(extractedFiles.map { $0.name }),
                                   files: extractedFiles.sorted { $0.name < $1.name },
                                   infoJSONData: infoData,
                                   totalBytes: totalBytes,
                                   skippedEntries: skippedEntries)
    }

    // MARK: Types

    private struct CentralEntry {
        let name: String
        let isDirectory: Bool
        let method: UInt16
        let crc: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localOffset: UInt64

        func withName(_ newName: String) -> CentralEntry {
            CentralEntry(name: newName,
                         isDirectory: isDirectory,
                         method: method,
                         crc: crc,
                         compressedSize: compressedSize,
                         uncompressedSize: uncompressedSize,
                         localOffset: localOffset)
        }
    }

    // MARK: Names

    private static func validatedRelativeName(_ rawName: String) -> String? {
        let name = rawName.replacingOccurrences(of: "\\", with: "/")
        guard !name.isEmpty, !name.hasPrefix("/"), !name.hasPrefix("~") else { return nil }
        guard name.count <= 255 else { return nil }
        guard !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        let pieces = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !pieces.isEmpty else { return nil }
        guard pieces.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return name
    }

    private static func commonWrapper(_ names: [String]) -> String? {
        guard !names.isEmpty, names.allSatisfy({ $0.contains("/") }) else { return nil }
        var tops = Set<String>()
        for name in names {
            guard let first = name.split(separator: "/").first else { return nil }
            tops.insert(String(first))
        }
        guard tops.count == 1, let top = tops.first, !top.isEmpty else { return nil }
        return top
    }

    private static func isJunkEntry(_ name: String) -> Bool {
        let components = name.split(separator: "/").map(String.init)
        if components.contains("__MACOSX") { return true }
        guard let last = components.last else { return true }
        return last == ".DS_Store" || last.hasPrefix("._")
    }

    // MARK: Payload

    private static func readPayload(for entry: CentralEntry,
                                    handle: FileHandle,
                                    fileSize: UInt64) throws -> Data {
        let localHeader = try readBytes(handle: handle, offset: entry.localOffset, count: 30, fileSize: fileSize)
        guard try readUInt32(localHeader, 0) == 0x0403_4B50 else {
            throw failure(.zipDamaged, "the ZIP local header is damaged")
        }
        let localNameLength = UInt64(try readUInt16(localHeader, 26))
        let localExtraLength = UInt64(try readUInt16(localHeader, 28))
        let dataOffset = entry.localOffset + 30 + localNameLength + localExtraLength
        guard dataOffset <= fileSize, entry.compressedSize <= fileSize - dataOffset else {
            throw failure(.zipDamaged, "the ZIP entry is truncated")
        }
        let compressed = try readBytes(handle: handle,
                                       offset: dataOffset,
                                       count: Int(entry.compressedSize),
                                       fileSize: fileSize)
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else {
                throw failure(.zipDamaged, "the ZIP entry has the wrong size")
            }
            return compressed
        default:
            return try inflate(compressed, uncompressedSize: Int(entry.uncompressedSize))
        }
    }

    private static func inflate(_ data: Data, uncompressedSize: Int) throws -> Data {
        guard uncompressedSize > 0 else {
            guard data.isEmpty else {
                throw failure(.zipDamaged, "the ZIP archive contains an empty entry")
            }
            return Data()
        }
        var output = Data(count: uncompressedSize)
        let decoded: Int = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                      let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(destinationBase,
                                                 uncompressedSize,
                                                 sourceBase,
                                                 data.count,
                                                 nil,
                                                 COMPRESSION_ZLIB)
            }
        }
        guard decoded == uncompressedSize else {
            throw failure(.zipDamaged, "a file inside the archive could not be decompressed")
        }
        return output
    }

    // MARK: Magic

    private static func validateMagic(name: String, payload: Data) throws {
        let ext = (name as NSString).pathExtension.lowercased()
        let prefix: [UInt8]
        switch ext {
        case "pdf": prefix = Array("%PDF-".utf8)
        case "png": prefix = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        case "caf": prefix = Array("caff".utf8)
        default: return
        }
        guard payload.count >= prefix.count else {
            throw failure(.badAssetType, name + " is not a valid " + ext.uppercased() + " file")
        }
        let head = [UInt8](payload.prefix(prefix.count))
        guard head == prefix else {
            throw failure(.badAssetType, name + " is not a valid " + ext.uppercased() + " file")
        }
    }

    // MARK: Low-level reads

    private static func findEndOfCentralDirectory(in tail: Data) -> Int? {
        guard tail.count >= 22 else { return nil }
        var index = tail.count - 22
        while index >= 0 {
            if let signature = try? readUInt32(tail, index), signature == 0x0605_4B50 {
                let commentLength = (try? readUInt16(tail, index + 20)).map { Int($0) } ?? -1
                if commentLength >= 0, index + 22 + commentLength == tail.count {
                    return index
                }
            }
            index -= 1
        }
        return nil
    }

    private static func readBytes(handle: FileHandle,
                                  offset: UInt64,
                                  count: Int,
                                  fileSize: UInt64) throws -> Data {
        guard count >= 0, offset <= fileSize, UInt64(count) <= fileSize - offset else {
            throw failure(.zipDamaged, "the ZIP archive is truncated")
        }
        if count == 0 { return Data() }
        do {
            try handle.seek(toOffset: offset)
        } catch {
            throw failure(.zipDamaged, "could not read the ZIP archive")
        }
        guard let data = try? handle.read(upToCount: count), data.count == count else {
            throw failure(.zipDamaged, "could not read the ZIP archive")
        }
        return data
    }

    private static func readUInt16(_ data: Data, _ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else {
            throw failure(.zipDamaged, "the ZIP archive is damaged")
        }
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else {
            throw failure(.zipDamaged, "the ZIP archive is damaged")
        }
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func failure(_ code: SkinIssueCode, _ detail: String) -> SkinImportError {
        SkinImportError(.error(code, detail))
    }
}
