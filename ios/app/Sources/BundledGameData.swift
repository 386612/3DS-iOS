//
//  BundledGameData.swift
//  3ds2apple
//
//  In-bundle game data of a single-game IPA (0.6 DLC/update packaging).
//
//  A single-game IPA exported by the desktop launcher may carry the game's
//  decrypted update and DLC data inside the signed app bundle:
//
//    GameData/<TITLEID>/update.cia             optional, the game's update
//    GameData/<TITLEID>/dlc/<DLC_TITLE>.cia    optional, decrypted DLC files
//
//  The bundle GameCatalog.json is the only manifest of those files: the entry's
//  optional fields updateFile/updateAOT/updateVersion/updateSha256/dlcFiles/
//  dlcDir (GameCatalog.swift). The files are read IN PLACE, never copied into
//  Documents: an app update replaces them with the app, and the app does not
//  keep a second copy of data the user paid IPA size for. The update/DLC paths
//  are handed to the runtime exactly like the launcher-pushed files; update
//  data is executable content (AOT-compiled by the desktop build), DLC is data
//  only and is never compiled.
//
//  Two levels of checking, matching their cost:
//
//  1. CHEAP IDENTITY CHECK (BundledUpdateReader, a few KB of I/O at the library
//     scan): CIA header + TMD + content 0 NCCH header. It proves the file is a
//     decrypted update for this game, at the catalog's version, whose content 0
//     carries the NCCH NoCrypto bit. The launch gate refuses updateAOT entries
//     whose update is missing or fails this check, so the user sees a clear
//     reason instead of an AOT mismatch after the runtime starts.
//  2. FULL SHA-256 (BundledDataValidator, 4 MiB streaming blocks in the
//     background): compared with the catalog's updateSha256 /
//     dlcFiles[].sha256 and cached in
//     Documents/Library/bundledDataValidation.json, fingerprinted by title id +
//     expected SHA-256/size + app version, so a large update is hashed once per
//     app version rather than on every launch. A cached mismatch blocks an
//     updateAOT launch; the result is otherwise shown on the Game data page and
//     in the log.
//
//  DLC files are inspected with DLCCIAReader (DLCModels.swift), exactly like
//  launcher-pushed DLC: the files stay listed even when a problem makes the
//  runtime refuse them, and a refused DLC never stops the base game.
//
//  Foundation only (no UIKit/Metal/Zakuro) so the host unit tests compile it.
//

import Foundation

#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Contract

/// Fixed layout of the data the desktop launcher embeds in a single-game IPA
/// and the cache the app writes for the full-file checks.
enum BundledDataContract {
    /// Root folder inside the app bundle: GameData/<TITLEID>/...
    static let rootFolder = "GameData"
    /// Name of the update CIA inside the game's data folder.
    static let updateFileName = "update.cia"
    /// Name of the folder holding a game's DLC CIAs.
    static let dlcFolderName = "dlc"
    /// The runtime accepts at most this many DLC files for one load
    /// (shared with DLCContract.maxFiles in DLCModels.swift).
    static let maxDLCFiles = DLCContract.maxFiles
    /// High word of a game-update title id (0004000E + the base game's low half).
    static let updateTitlePrefix: UInt64 = 0x0004_000E
    /// High word of a base-game title id (00040000 + the low half).
    static let baseTitlePrefix: UInt64 = 0x0004_0000
    /// Cache file name in Documents/Library/.
    static let validationFileName = "bundledDataValidation.json"

    /// Root of the app bundle's GameData folder for a game's title id, e.g.
    /// GameData/0004000000055E00.
    static func gameFolder(catalogTitleID: String) -> String {
        rootFolder + "/" + catalogTitleID.uppercased()
    }
}

// MARK: - Path resolution

/// Resolves catalog-declared bundle paths for the bundled data. The catalog is
/// input from the desktop build (untrusted in principle), so a path may never
/// escape the app bundle. This mirrors AOTPackageLoader's rule on purpose: this
/// file stays free of the loader's Darwin/Zakuro dependencies so the host tests
/// can exercise the resolution.
enum BundledDataPaths {
    /// Whether a catalog path is a safe relative path: not absolute, no '..',
    /// no empty components. Same rule as AOTPackageLoader.isValidRelativePath.
    static func isValidRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("\\") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." { return false }
        }
        return true
    }

    /// Absolute URL of a bundle-relative path, or nil when the path is unsafe,
    /// does not exist, or resolves (through a symlink) outside the bundle root.
    static func resolvedURL(forRelativePath path: String, root: URL) -> URL? {
        guard isValidRelativePath(path) else { return nil }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let candidate = base.appendingPathComponent(path, isDirectory: false)
        let url = candidate.resolvingSymlinksInPath()
        guard url.path.hasPrefix(base.path + "/") else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

// MARK: - Cheap update identity check

/// The facts the app reads from a bundled update CIA's header and TMD: the
/// update title id, its console version, its content table and the NCCH facts
/// of content 0 (the executable content the AOT GamePack was built from).
struct BundledUpdateMetadata: Hashable {
    /// TMD title id, e.g. 0004000E00055E00.
    let titleID: UInt64
    /// Raw TMD title version (e.g. 4224 = v4.4.0).
    let version: UInt16
    /// How many content records the TMD lists.
    let contentCount: Int
    /// Declared size of content 0 (the NCCH the pack was compiled from).
    let contentZeroBytes: UInt64
    /// Size of the CIA file on disk.
    let bytes: UInt64

    var titleIDText: String { DLCTitleID.text(titleID) }
    var versionLabel: String { DLCVersion.label(version) }
    var isUpdateTitle: Bool { (titleID >> 32) == BundledDataContract.updateTitlePrefix }
}

/// Why a bundled update cannot be used as the AOT pack's update. Every message
/// is user-facing (the launch gate shows it); the log keeps the technical form.
enum BundledUpdateProblem: Hashable {
    /// The catalog lists an updateFile the app bundle does not contain.
    case missing(String)
    /// The path resolves to something that is not a regular file.
    case notRegularFile(String)
    /// The file is empty.
    case empty(String)
    /// The file does not start with a CIA header.
    case notCIA
    /// The CIA header, TMD or content table is cut short or unreasonable.
    case truncated(String)
    /// The TMD title is not a game update title (0004000E...).
    case notUpdate(titleID: String)
    /// The update belongs to another game.
    case otherGame(expected: String, actual: String)
    /// The update's console version differs from the catalog's updateVersion.
    case versionMismatch(expected: Int, actual: Int)
    /// The CIA holds no selected content 0, so there is no executable content.
    case noContentZero(titleID: String)
    /// Content 0 is still encrypted (NCCH NoCrypto bit clear) or its TMD record
    /// is flagged encrypted.
    case encrypted
    /// Content 0 does not carry a valid NCCH header for this title.
    case contentInvalid(String)
    /// The full-file SHA-256 does not match the catalog.
    case hashMismatch(expected: String, actual: String)

    /// One localized sentence for the Game data page and the launch notice.
    var localizedMessage: String {
        switch self {
        case .missing(let file):
            return L10n.format("The update data “%@” this app needs is not in the app bundle. Install the app built for this game again.", file)
        case .notRegularFile(let file):
            return L10n.format("The update data “%@” is not a file.", file)
        case .empty(let file):
            return L10n.format("The update data “%@” is empty. Install the app built for this game again.", file)
        case .notCIA:
            return L10n.tr("The app's update data is not a CIA archive. Install the app built for this game again.")
        case .truncated(let detail):
            return L10n.format("The app's update data is truncated or damaged: %@. Install the app built for this game again.", detail)
        case .notUpdate(let titleID):
            return L10n.format("This file is title %@, not a game update (0004000E...).", titleID)
        case .otherGame(let expected, let actual):
            return L10n.format("The app's update data is for %@, not this game (%@).", actual, expected)
        case .versionMismatch(let expected, let actual):
            return L10n.format("The app's update data is version %ld but the catalog says %ld.", actual, expected)
        case .noContentZero(let titleID):
            return L10n.format("Update %@ holds no executable content. Install the app built for this game again.", titleID)
        case .encrypted:
            return L10n.tr("The app's update data is still encrypted. Decrypt it with 3DSFormat and rebuild the app.")
        case .contentInvalid(let detail):
            return L10n.format("The app's update data has no usable content: %@", detail)
        case .hashMismatch(let expected, let actual):
            return L10n.format("The app's update data does not match its record (expected SHA-256 %@, got %@). Install the app again.", expected, actual)
        }
    }

    /// Stable English reason for the device log (localized text stays in the UI).
    var logDescription: String {
        switch self {
        case .missing(let file): return "missing from the app bundle: \(file)"
        case .notRegularFile(let file): return "not a regular file: \(file)"
        case .empty(let file): return "empty file: \(file)"
        case .notCIA: return "not a CIA archive"
        case .truncated(let detail): return "truncated or damaged: \(detail)"
        case .notUpdate(let titleID): return "title \(titleID) is not an update title"
        case .otherGame(let expected, let actual): return "update is for \(actual), expected \(expected)"
        case .versionMismatch(let expected, let actual): return "version \(actual), catalog says \(expected)"
        case .noContentZero(let titleID): return "update \(titleID) holds no executable content"
        case .encrypted: return "content 0 is encrypted (NCCH NoCrypto bit clear)"
        case .contentInvalid(let detail): return "invalid content 0: \(detail)"
        case .hashMismatch(let expected, let actual): return "sha256 mismatch (expected \(expected), got \(actual))"
        }
    }
}

/// What the cheap check found in one bundled update.
struct BundledUpdateInspection: Hashable {
    let metadata: BundledUpdateMetadata?
    let problems: [BundledUpdateProblem]

    var isUsable: Bool { metadata != nil && problems.isEmpty }
}

/// Reads a bundled update CIA's header/TMD/content 0 NCCH header. Only a few KB
/// are read; this is the cheap identity check the launch gate relies on.
enum BundledUpdateReader {
    static let ciaHeaderSize = 0x2020
    static let contentBitmapOffset = 0x20
    static let contentBitmapSize = 0x2000
    static let ciaAlignment: UInt64 = 0x40
    static let maxTMDSize: UInt64 = 16 * 1024 * 1024
    static let minimumTMDSize = 0xC4
    static let ncchHeaderSize = 0x200
    static let ncchMagicOffset = 0x100
    static let ncchVersionOffset = 0x112
    static let ncchProgramIDOffset = 0x118
    /// NCCH NoCrypto flag: byte 0x18F bit 2 (same offset the builder uses;
    /// the TMD content flags are NOT a reliable encryption marker).
    static let ncchNoCryptoByte = 0x18F
    static let ncchNoCryptoMask: UInt8 = 0x04

    /// Inspects one update CIA. Never throws: every failure becomes a problem
    /// the UI can show.
    static func inspect(url: URL,
                        baseTitleID: String,
                        expectedVersion: Int? = nil) -> BundledUpdateInspection {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.notRegularFile(url.lastPathComponent)])
        }
        let fileBytes = UInt64(max(values?.fileSize ?? 0, 0))
        if fileBytes == 0 {
            return BundledUpdateInspection(metadata: nil, problems: [.empty(url.lastPathComponent)])
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("the file could not be opened"))])
        }
        defer { try? handle.close() }

        let header: Data
        do {
            header = try handle.read(upToCount: ciaHeaderSize) ?? Data()
        } catch {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(error.localizedDescription)])
        }
        guard header.count >= 0x14 else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("the file is too small to hold a CIA header"))])
        }
        guard readUInt32LE(header, 0) == UInt32(ciaHeaderSize) else {
            return BundledUpdateInspection(metadata: nil, problems: [.notCIA])
        }
        guard header.count >= ciaHeaderSize else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("the CIA header is shorter than 0x2020 bytes"))])
        }

        let certSize = UInt64(readUInt32LE(header, 0x08))
        let ticketSize = UInt64(readUInt32LE(header, 0x0C))
        let tmdSize = UInt64(readUInt32LE(header, 0x10))
        guard tmdSize >= UInt64(minimumTMDSize), tmdSize <= maxTMDSize else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("its TMD size is missing or unreasonable"))])
        }
        guard let tmdOffset = tmdOffset(certSize: certSize, ticketSize: ticketSize),
              let tmdEnd = adding(tmdOffset, tmdSize), tmdEnd <= fileBytes else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("its TMD is outside the file"))])
        }
        let tmd: Data
        do {
            try handle.seek(toOffset: tmdOffset)
            tmd = try handle.read(upToCount: Int(tmdSize)) ?? Data()
        } catch {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(error.localizedDescription)])
        }
        guard tmd.count >= minimumTMDSize else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("its TMD is truncated"))])
        }
        let contentsOffset = align64(tmdEnd)
        guard contentsOffset <= fileBytes else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("its content offset is outside the file"))])
        }

        // --- TMD header ---------------------------------------------------
        let signatureType = readUInt32BE(tmd, 0) & 0xFFFF
        let signatureSize: Int
        switch signatureType {
        case 0x0000, 0x0003: signatureSize = 0x240
        case 0x0001, 0x0004: signatureSize = 0x140
        case 0x0002, 0x0005: signatureSize = 0x80
        default:
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("its TMD signature type is unknown"))])
        }
        guard tmd.count >= signatureSize + 0xA0 else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("its TMD is truncated"))])
        }
        let titleID = readUInt64BE(tmd, signatureSize + 0x4C)
        let version = readUInt16BE(tmd, signatureSize + 0x9C)
        let contentCount = Int(readUInt16BE(tmd, signatureSize + 0x9E))
        let indexStart = signatureSize + 0xC4 + 64 * 0x24
        guard contentCount > 0,
              indexStart + contentCount * 0x30 <= tmd.count else {
            return BundledUpdateInspection(metadata: nil,
                                           problems: [.truncated(L10n.tr("its TMD content table is truncated or empty"))])
        }

        // --- Content table + content 0 NCCH header -------------------------
        var contentOffset = contentsOffset
        var contentZero: (offset: UInt64, bytes: UInt64)?
        var tmdFlagsEncrypted = false
        for index in 0..<contentCount {
            let record = indexStart + index * 0x30
            let contentIndex = readUInt16BE(tmd, record + 4)
            guard Int(contentIndex) < contentBitmapSize * 8 else {
                return BundledUpdateInspection(metadata: nil,
                                               problems: [.truncated(L10n.tr("its TMD names a content index outside the CIA bitmap"))])
            }
            let bitmapByte = header[contentBitmapOffset + Int(contentIndex) / 8]
            let selected = bitmapByte & (0x80 >> (Int(contentIndex) % 8)) != 0
            guard selected else { continue }
            let flags = readUInt16BE(tmd, record + 6)
            let size = readUInt64BE(tmd, record + 8)
            if flags & 1 != 0 { tmdFlagsEncrypted = true }
            if contentIndex == 0 { contentZero = (contentOffset, size) }
            guard let next = adding(contentOffset, size).map(align64) else {
                return BundledUpdateInspection(metadata: nil,
                                               problems: [.truncated(L10n.tr("its content offsets overflow"))])
            }
            contentOffset = next
        }

        var problems: [BundledUpdateProblem] = []
        let updateLow = UInt32(truncatingIfNeeded: titleID)
        let isUpdateTitle = (titleID >> 32) == BundledDataContract.updateTitlePrefix
        if !isUpdateTitle {
            problems.append(.notUpdate(titleID: DLCTitleID.text(titleID)))
        }
        if let base = DLCTitleID.parse(baseTitleID), isUpdateTitle {
            if updateLow != UInt32(truncatingIfNeeded: base) {
                problems.append(.otherGame(expected: DLCTitleID.text(base),
                                           actual: DLCTitleID.text(titleID)))
            }
        }
        if let expectedVersion, Int(version) != expectedVersion {
            problems.append(.versionMismatch(expected: expectedVersion, actual: Int(version)))
        }
        if tmdFlagsEncrypted {
            // Kept as a separate marker for diagnostics only: the NCCH bit below
            // is the real encryption test (same rule as builder/prc/update.rs).
            problems.append(.encrypted)
        }

        let metadata = BundledUpdateMetadata(titleID: titleID,
                                             version: version,
                                             contentCount: contentCount,
                                             contentZeroBytes: contentZero?.bytes ?? 0,
                                             bytes: fileBytes)
        guard let contentZero else {
            problems.append(.noContentZero(titleID: DLCTitleID.text(titleID)))
            return BundledUpdateInspection(metadata: metadata, problems: problems)
        }
        guard contentZero.bytes >= UInt64(ncchHeaderSize),
              contentZero.offset <= fileBytes,
              contentZero.bytes <= fileBytes - contentZero.offset else {
            problems.append(.truncated(L10n.tr("content 0 is truncated or outside the file")))
            return BundledUpdateInspection(metadata: metadata, problems: problems)
        }
        let ncch: Data
        do {
            try handle.seek(toOffset: contentZero.offset)
            ncch = try handle.read(upToCount: ncchHeaderSize) ?? Data()
        } catch {
            problems.append(.truncated(error.localizedDescription))
            return BundledUpdateInspection(metadata: metadata, problems: problems)
        }
        guard ncch.count >= ncchHeaderSize else {
            problems.append(.truncated(L10n.tr("content 0 is truncated")))
            return BundledUpdateInspection(metadata: metadata, problems: problems)
        }
        if !isNCCHMagic(ncch) {
            problems.append(.contentInvalid(L10n.tr("content 0 has no NCCH header")))
        } else {
            let programID = readUInt64LE(ncch, ncchProgramIDOffset)
            if programID != titleID {
                problems.append(.contentInvalid(
                    L10n.format("content 0 is for %@, the TMD title is %@",
                                DLCTitleID.text(programID), DLCTitleID.text(titleID))))
            }
            if ncch[ncchNoCryptoByte] & ncchNoCryptoMask == 0 {
                problems.append(.encrypted)
            }
        }
        _ = readUInt16LE(ncch, ncchVersionOffset)
        return BundledUpdateInspection(metadata: metadata, problems: problems)
    }

    // MARK: Byte helpers

    private static func tmdOffset(certSize: UInt64, ticketSize: UInt64) -> UInt64? {
        guard let certEnd = adding(UInt64(ciaHeaderSize), certSize) else { return nil }
        guard let ticketStart = align64Optional(certEnd),
              let ticketEnd = adding(ticketStart, ticketSize) else { return nil }
        return align64Optional(ticketEnd)
    }

    private static func align64(_ value: UInt64) -> UInt64 { align64Optional(value) ?? value }

    private static func align64Optional(_ value: UInt64) -> UInt64? {
        let remainder = value % ciaAlignment
        guard remainder != 0 else { return value }
        return adding(value, ciaAlignment - remainder)
    }

    private static func adding(_ lhs: UInt64, _ rhs: UInt64) -> UInt64? {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : sum
    }

    private static func isNCCHMagic(_ data: Data) -> Bool {
        guard data.count >= ncchMagicOffset + 4 else { return false }
        let base = data.startIndex
        return data[base + ncchMagicOffset] == 0x4E
            && data[base + ncchMagicOffset + 1] == 0x43
            && data[base + ncchMagicOffset + 2] == 0x43
            && data[base + ncchMagicOffset + 3] == 0x48
    }

    private static func readUInt16BE(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        let base = data.startIndex
        return UInt16(data[base + offset]) << 8 | UInt16(data[base + offset + 1])
    }

    private static func readUInt16LE(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        let base = data.startIndex
        return UInt16(data[base + offset]) | UInt16(data[base + offset + 1]) << 8
    }

    private static func readUInt32BE(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let base = data.startIndex
        return UInt32(data[base + offset]) << 24 | UInt32(data[base + offset + 1]) << 16
            | UInt32(data[base + offset + 2]) << 8 | UInt32(data[base + offset + 3])
    }

    private static func readUInt32LE(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let base = data.startIndex
        return UInt32(data[base + offset]) | UInt32(data[base + offset + 1]) << 8
            | UInt32(data[base + offset + 2]) << 16 | UInt32(data[base + offset + 3]) << 24
    }

    private static func readUInt64BE(_ data: Data, _ offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        var value: UInt64 = 0
        let base = data.startIndex
        for byte in 0..<8 { value = value << 8 | UInt64(data[base + offset + byte]) }
        return value
    }

    private static func readUInt64LE(_ data: Data, _ offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        var value: UInt64 = 0
        let base = data.startIndex
        for byte in 0..<8 {
            value |= UInt64(data[base + offset + byte]) << (8 * UInt64(byte))
        }
        return value
    }
}

// MARK: - Resolved bundled data

/// One bundled update of a catalog game: the catalog's declaration plus what
/// the cheap check found.
struct BundledUpdate: Hashable {
    /// The catalog game's title id.
    let titleID: String
    /// Bundle-relative path from the catalog's updateFile.
    let catalogPath: String
    /// Absolute location in the app bundle, nil when the catalog path is unsafe
    /// or the file is not there.
    let url: URL?
    /// The catalog's updateAOT: the AOT GamePack was built from this update, so
    /// the game cannot start without it.
    let aot: Bool
    /// The catalog's updateVersion (raw console version).
    let declaredVersion: Int?
    /// The catalog's updateSha256 (64 lower-case hex digits).
    let declaredSHA256: String?
    let inspection: BundledUpdateInspection
    /// Full-file SHA-256 state (background verification/cache).
    var hashValidation: BundledDataValidationState = .unverified

    var metadata: BundledUpdateMetadata? { inspection.metadata }
    var version: UInt16? { metadata?.version }
    var versionText: String? { version.map { DLCVersion.label($0) } }
    var bytes: UInt64? { metadata?.bytes }
    var problems: [BundledUpdateProblem] { inspection.problems }
    var isUsable: Bool { url != nil && inspection.isUsable }
    var problemSummary: String { problems.map { $0.localizedMessage }.joined(separator: " ") }
    var logDescription: String {
        let identity = metadata.map { $0.titleIDText } ?? "unreadable"
        var text = "update " + identity
        if let versionText { text += " " + versionText }
        if let bytes { text += " (\(bytes) B)" }
        if problems.isEmpty { return text }
        return text + ": " + problems.map { $0.logDescription }.joined(separator: "; ")
    }
}

/// One bundled DLC CIA: the catalog's record plus the file facts and the
/// full-file SHA-256 state. The file field reuses InstalledDLC so the Game data
/// page and the in-game menu render bundled and pushed DLC the same way.
struct BundledDLC: Hashable {
    /// Bundle-relative path from the catalog's dlcFiles[].file.
    let catalogPath: String
    /// The catalog's recorded title id, nil when the catalog did not name one.
    let declaredTitleID: String?
    /// The catalog's recorded raw console version.
    let declaredVersion: Int?
    /// The catalog's recorded size.
    let declaredBytes: UInt64?
    /// The catalog's recorded SHA-256.
    let declaredSHA256: String?
    /// The file on disk and the metadata read from it (DLCCIAReader).
    let file: InstalledDLC
    /// Full-file SHA-256 state (background verification/cache).
    var hashValidation: BundledDataValidationState = .unverified

    var titleIDText: String? { file.titleIDText ?? declaredTitleID }
    var versionText: String? {
        if let text = file.versionText { return text }
        guard let declaredVersion, declaredVersion >= 0, declaredVersion <= Int(UInt16.max) else {
            return nil
        }
        return DLCVersion.label(UInt16(declaredVersion))
    }
    var problemSummary: String { file.problemSummary }
    var logDescription: String { file.logDescription }
}

/// Everything the app knows about one catalog game's in-bundle data.
struct BundledGameData: Hashable {
    let titleID: String
    var update: BundledUpdate?
    var dlc: [BundledDLC]
    /// Absolute URL of the game's bundled dlc folder, when the catalog names one
    /// and it exists (diagnostics only; the catalog lists the files).
    let dlcDirectoryURL: URL?

    var isPresent: Bool { update != nil || !dlc.isEmpty }
    var updateAOT: Bool { update?.aot ?? false }
    var dlcBytes: UInt64 { dlc.reduce(0) { $0 + $1.file.bytes } }
    var totalBytes: UInt64 { (update?.bytes ?? 0) + dlcBytes }

    /// The full-file checks this data asks for (only files the catalog recorded
    /// a SHA-256 for). Empty when nothing needs a background check.
    var verificationTargets: [BundledDataVerificationTarget] {
        var targets: [BundledDataVerificationTarget] = []
        if let update, update.isUsable, let sha = update.declaredSHA256, let url = update.url {
            targets.append(BundledDataVerificationTarget(
                titleID: titleID,
                kind: .update,
                catalogPath: update.catalogPath,
                url: url,
                expectedSHA256: sha,
                expectedBytes: nil
            ))
        }
        for dlc in self.dlc where dlc.file.problems.isEmpty {
            guard let sha = dlc.declaredSHA256, !sha.isEmpty else { continue }
            targets.append(BundledDataVerificationTarget(
                titleID: titleID,
                kind: .dlc,
                catalogPath: dlc.catalogPath,
                url: dlc.file.url,
                expectedSHA256: sha,
                expectedBytes: dlc.declaredBytes
            ))
        }
        return targets
    }
}

/// Resolves a catalog entry's optional bundled update/DLC fields into files and
/// the cheap identity check. No hash verification happens here (see
/// BundledDataValidator).
enum BundledGameDataReader {
    /// nil when the catalog entry bundles no update and no DLC.
    static func load(game: GameCatalogGame, bundleRoot: URL) -> BundledGameData? {
        let update = loadUpdate(game: game, bundleRoot: bundleRoot)
        let dlc = loadDLC(game: game, bundleRoot: bundleRoot)
        guard update != nil || !dlc.isEmpty else { return nil }
        let dlcFolderPath = game.dlcDir?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dlcFolderURL = dlcFolderPath.flatMap {
            BundledDataPaths.resolvedURL(forRelativePath: $0, root: bundleRoot)
        }
        return BundledGameData(titleID: game.titleID,
                               update: update,
                               dlc: dlc,
                               dlcDirectoryURL: dlcFolderURL)
    }

    /// The catalog's update declaration, resolved and cheaply checked.
    static func loadUpdate(game: GameCatalogGame, bundleRoot: URL) -> BundledUpdate? {
        guard let rawPath = game.updateFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty else {
            return nil
        }
        guard let url = BundledDataPaths.resolvedURL(forRelativePath: rawPath, root: bundleRoot) else {
            return BundledUpdate(titleID: game.titleID,
                                 catalogPath: rawPath,
                                 url: nil,
                                 aot: game.updateAOT,
                                 declaredVersion: game.updateVersion,
                                 declaredSHA256: game.updateSha256,
                                 inspection: BundledUpdateInspection(
                                    metadata: nil,
                                    problems: [.missing(rawPath)]))
        }
        let inspection = BundledUpdateReader.inspect(url: url,
                                                     baseTitleID: game.titleID,
                                                     expectedVersion: game.updateVersion)
        return BundledUpdate(titleID: game.titleID,
                             catalogPath: rawPath,
                             url: url,
                             aot: game.updateAOT,
                             declaredVersion: game.updateVersion,
                             declaredSHA256: game.updateSha256,
                             inspection: inspection)
    }

    /// The catalog's DLC records, resolved and read with DLCCIAReader. When the
    /// records are missing but the catalog names a dlcDir, the folder itself is
    /// discovered (it is still inside the signed app).
    static func loadDLC(game: GameCatalogGame, bundleRoot: URL) -> [BundledDLC] {
        var files: [BundledDLC] = []
        let records = game.dlcFiles ?? []
        for record in records {
            if files.count >= BundledDataContract.maxDLCFiles { break }
            let rawPath = record.file.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = BundledDataPaths.resolvedURL(forRelativePath: rawPath, root: bundleRoot) else {
                continue
            }
            files.append(bundledDLC(url: url,
                                    catalogPath: rawPath,
                                    declaredTitleID: record.titleID,
                                    declaredVersion: record.version,
                                    declaredBytes: record.bytes,
                                    declaredSHA256: record.sha256,
                                    titleID: game.titleID))
        }
        guard files.isEmpty, records.isEmpty,
              let rawDir = game.dlcDir?.trimmingCharacters(in: .whitespacesAndNewlines),
              let folder = BundledDataPaths.resolvedURL(forRelativePath: rawDir, root: bundleRoot) else {
            return files
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let children = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles])) ?? []
        let root = bundleRoot.resolvingSymlinksInPath().standardizedFileURL
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard child.pathExtension.lowercased() == "cia" else { continue }
            guard files.count < BundledDataContract.maxDLCFiles else { break }
            let resolved = child.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(root.path + "/") else { continue }
            let relative = String(resolved.path.dropFirst(root.path.count + 1))
            files.append(bundledDLC(url: resolved,
                                    catalogPath: relative,
                                    declaredTitleID: nil,
                                    declaredVersion: nil,
                                    declaredBytes: nil,
                                    declaredSHA256: nil,
                                    titleID: game.titleID))
        }
        return files
    }

    private static func bundledDLC(url: URL,
                                   catalogPath: String,
                                   declaredTitleID: String?,
                                   declaredVersion: Int?,
                                   declaredBytes: UInt64?,
                                   declaredSHA256: String?,
                                   titleID: String) -> BundledDLC {
        let size = UInt64(max((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, 0))
        let inspection = DLCCIAReader.inspect(url, baseTitleID: titleID)
        let file = InstalledDLC(url: url,
                                fileName: url.lastPathComponent,
                                bytes: size,
                                metadata: inspection.metadata,
                                problems: inspection.problems,
                                record: nil)
        return BundledDLC(catalogPath: catalogPath,
                          declaredTitleID: declaredTitleID,
                          declaredVersion: declaredVersion,
                          declaredBytes: declaredBytes,
                          declaredSHA256: declaredSHA256,
                          file: file)
    }
}

// MARK: - Full-file SHA-256

/// Status of one bundled file's full SHA-256 check.
enum BundledDataValidationState: Hashable {
    /// Not checked yet (or the catalog recorded no SHA-256 to check against).
    case unverified
    /// The background check is running.
    case checking
    /// The file's SHA-256 and size match the catalog.
    case verified
    /// The file's SHA-256 does not match the catalog.
    case mismatch(expected: String, actual: String)
    /// The file could not be read to hash it.
    case failed(String)

    var isVerified: Bool { self == .verified }
    var isChecking: Bool { self == .checking }
    var isMismatch: Bool {
        if case .mismatch = self { return true }
        return false
    }
    /// True when the known state makes the data unusable (shown in red).
    var isProblem: Bool {
        switch self {
        case .mismatch, .failed: return true
        case .unverified, .checking, .verified: return false
        }
    }
}

/// One file the background SHA-256 check covers.
struct BundledDataVerificationTarget: Hashable {
    enum Kind: String, Codable, Hashable {
        case update
        case dlc
    }

    let titleID: String
    let kind: Kind
    /// Bundle-relative path from the catalog (also the cache's identity).
    let catalogPath: String
    /// Absolute location in the app bundle.
    let url: URL
    let expectedSHA256: String
    /// Catalog-recorded size when it recorded one (DLC only; the update's
    /// catalog block carries version+sha but no size).
    let expectedBytes: UInt64?

    /// Stable cache key: title id + file kind + bundle path.
    var key: String { titleID + "|" + kind.rawValue + "|" + catalogPath }
}

/// SHA-256 of a file, streamed in 4 MiB blocks so a multi-GB update never sits
/// in memory. CryptoKit is used on device; host test builds on Linux fall back
/// to a small pure-Swift implementation.
enum BundledDataHash {
    static let chunkSize = 4 << 20

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        #if canImport(CryptoKit)
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        var hasher = BundledSHA256Fallback()
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(chunk)
        }
        return hasher.finalizedHex()
        #endif
    }
}

#if !canImport(CryptoKit)
/// Minimal incremental SHA-256 for host builds without CryptoKit (Linux).
/// Only the bundled-data host tests use it; the app takes the CryptoKit path.
struct BundledSHA256Fallback {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private var state: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    private var buffer: [UInt8] = []
    private var totalBytes: UInt64 = 0

    mutating func update(_ data: Data) {
        totalBytes &+= UInt64(data.count)
        buffer.append(contentsOf: data)
        var offset = 0
        while buffer.count - offset >= 64 {
            process(Array(buffer[offset..<(offset + 64)]))
            offset += 64
        }
        if offset > 0 { buffer.removeFirst(offset) }
    }

    mutating func finalizedHex() -> String {
        let bitLength = totalBytes &* 8
        buffer.append(0x80)
        while buffer.count % 64 != 56 { buffer.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            buffer.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }
        var offset = 0
        while offset + 64 <= buffer.count {
            process(Array(buffer[offset..<(offset + 64)]))
            offset += 64
        }
        buffer = []
        return state.map { String(format: "%08x", $0) }.joined()
    }

    private mutating func process(_ block: [UInt8]) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            w[i] = (UInt32(block[4 * i]) << 24)
                | (UInt32(block[4 * i + 1]) << 16)
                | (UInt32(block[4 * i + 2]) << 8)
                | UInt32(block[4 * i + 3])
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        var e = state[4]
        var f = state[5]
        var g = state[6]
        var h = state[7]
        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ ch &+ BundledSHA256Fallback.k[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj
            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }
        state[0] = state[0] &+ a
        state[1] = state[1] &+ b
        state[2] = state[2] &+ c
        state[3] = state[3] &+ d
        state[4] = state[4] &+ e
        state[5] = state[5] &+ f
        state[6] = state[6] &+ g
        state[7] = state[7] &+ h
    }

    private func rotr(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value >> count) | (value << (32 - count))
    }
}
#endif

// MARK: - Validation cache

/// The cached result of one full-file check, persisted in
/// Documents/Library/bundledDataValidation.json.
struct BundledDataValidationRecord: Codable, Hashable {
    let titleID: String
    /// update or dlc (BundledDataVerificationTarget.Kind.rawValue).
    let kind: String
    /// Bundle-relative catalog path.
    let path: String
    /// The catalog's expected SHA-256 the check compared against.
    let expectedSHA256: String
    /// The catalog's expected size, when it recorded one.
    let expectedBytes: UInt64?
    /// App version the check ran under; an app update re-runs the check.
    let appVersion: String
    /// True when the file matched the catalog.
    let verified: Bool
    /// The file's measured SHA-256 (also on failure, so the UI can say what it got).
    let actualSHA256: String?
    /// The file's measured size.
    let actualBytes: UInt64?
    /// Why the file could not be hashed (verified == false and this set).
    let error: String?
    let verifiedAt: Date

    var key: String { titleID + "|" + kind + "|" + path }

    /// Whether this record still describes the target for this app version. A
    /// new app version (new bundled files) or a new catalog record invalidates it.
    func matches(_ target: BundledDataVerificationTarget, appVersion: String) -> Bool {
        titleID == target.titleID
            && kind == target.kind.rawValue
            && path == target.catalogPath
            && expectedSHA256 == target.expectedSHA256
            && expectedBytes == target.expectedBytes
            && self.appVersion == appVersion
    }

    var state: BundledDataValidationState {
        if verified { return .verified }
        if let error { return .failed(error) }
        return .mismatch(expected: expectedSHA256, actual: actualSHA256 ?? "")
    }
}

/// Documents/Library/bundledDataValidation.json: the persisted full-file check
/// results. Loading is best effort (an unreadable cache just re-runs the
/// checks); saving is atomic so a crash cannot leave half a cache.
final class BundledDataValidationStore {
    static let supportedSchemaVersion = 1

    /// The app's short version: part of the cache fingerprint, so the first
    /// launch after an app update re-checks the (replaced) bundled files.
    static var currentAppVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
    }

    let appVersion: String
    private let url: URL
    private(set) var records: [String: BundledDataValidationRecord] = [:]

    private struct FileFormat: Codable {
        var schemaVersion: Int
        var records: [String: BundledDataValidationRecord]
    }

    init(libraryDirectory: URL, appVersion: String = BundledDataValidationStore.currentAppVersion) {
        self.url = libraryDirectory.appendingPathComponent(BundledDataContract.validationFileName,
                                                           isDirectory: false)
        self.appVersion = appVersion
        load()
    }

    /// The cached state for a target, .unverified when there is no matching
    /// record (stale cache included).
    func state(for target: BundledDataVerificationTarget) -> BundledDataValidationState {
        guard let record = records[target.key], record.matches(target, appVersion: appVersion) else {
            return .unverified
        }
        return record.state
    }

    func insert(_ record: BundledDataValidationRecord) {
        records[record.key] = record
    }

    /// Whether a record for the target exists at all (for diagnostics).
    func hasRecord(for target: BundledDataVerificationTarget) -> Bool {
        records[target.key] != nil
    }

    /// Writes the cache. Failures are not fatal (the next launch re-checks).
    @discardableResult
    func save() -> String? {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(FileFormat(schemaVersion: Self.supportedSchemaVersion,
                                                     records: records))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func load() {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(FileFormat.self, from: data)
            guard decoded.schemaVersion <= Self.supportedSchemaVersion else { return }
            records = decoded.records.filter { !$0.key.isEmpty }
        } catch {
            records = [:]
        }
    }
}

/// Runs the full-file SHA-256 check for one target. Call it on a background
/// queue; it does not touch the UI.
enum BundledDataValidator {
    static func verify(_ target: BundledDataVerificationTarget,
                       appVersion: String) -> BundledDataValidationRecord {
        let actualBytes = (try? target.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            .map { UInt64(max($0, 0)) }
        do {
            let actual = try BundledDataHash.sha256(of: target.url)
            let sizeMatches = target.expectedBytes == nil || target.expectedBytes == actualBytes
            let verified = actual == target.expectedSHA256 && sizeMatches
            return BundledDataValidationRecord(
                titleID: target.titleID,
                kind: target.kind.rawValue,
                path: target.catalogPath,
                expectedSHA256: target.expectedSHA256,
                expectedBytes: target.expectedBytes,
                appVersion: appVersion,
                verified: verified,
                actualSHA256: actual,
                actualBytes: actualBytes,
                error: nil,
                verifiedAt: Date()
            )
        } catch {
            return BundledDataValidationRecord(
                titleID: target.titleID,
                kind: target.kind.rawValue,
                path: target.catalogPath,
                expectedSHA256: target.expectedSHA256,
                expectedBytes: target.expectedBytes,
                appVersion: appVersion,
                verified: false,
                actualSHA256: nil,
                actualBytes: actualBytes,
                error: error.localizedDescription,
                verifiedAt: Date()
            )
        }
    }
}
