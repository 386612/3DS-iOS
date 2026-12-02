//
//  DLCModels.swift
//  3ds2apple
//
//  Downloadable content (DLC): the decrypted DLC CIA files the desktop launcher
//  pushes into Documents/Games/<BASE_TITLE_ID>/dlc/, the metadata the app reads
//  from those files, and the runtime's one-line DLC report.
//
//  Data contract (ios/zakuro-ios/docs/dlc.md):
//
//    Documents/Games/<BASE_TID>/dlc/*.cia   decrypted DLC CIAs, one or more
//
//  The app owns the folder layout: it discovers the files here and hands their
//  paths to the runtime with zk_set_dlc_paths() before the next load. The
//  runtime validates them (DLC title low 32 bits equal to the base game's, a
//  decrypted data-only CIA whose RomFS contents are readable) and reports what
//  attached and what it left out in zk_dlc_status(). A refused file never fails
//  the load: the base game runs without it.
//
//  This file is Foundation only, so the host unit tests compile it with swiftc
//  (no UIKit, no Metal, no C ABI). DLCBridge.swift holds the real zk_* calls;
//  the DLCBridge protocol lives here so the tests can inject a mock runtime.
//
//  AOT-only: DLC is data. Its bytes are read through the emulated RomFS and are
//  never executed, and nothing here creates executable pages or an interpreter
//  path.
//

import Foundation

// MARK: - Contract constants

/// The numbers of the DLC data contract shared with the launcher and the runtime.
enum DLCContract {
    /// Folder under Documents/Games/<BASE_TITLE_ID> that holds the DLC files.
    static let folderName = "dlc"
    /// The only file extension the app discovers there.
    static let fileExtension = "cia"
    /// The runtime accepts at most this many files for one load
    /// (zk_set_dlc_paths() documentation in ios/ZakuroBridge.h).
    static let maxFiles = 64
    /// Upper half of a DLC title id; base game is 00040000, update 0004000E.
    static let titlePrefix: UInt64 = 0x0004_008C
    /// Upper half of a base-game title id (00040000 + low half).
    static let baseTitlePrefix: UInt64 = 0x0004_0000
    /// Upper half of an update title id (0004000E + low half).
    static let updateTitlePrefix: UInt64 = 0x0004_000E
}

// MARK: - Title id helpers

/// Title id formatting shared by the DLC reads, the UI and the diagnostics.
enum DLCTitleID {
    /// Parses 16 hex digits (with or without a 0x prefix) into a title id.
    static func parse(_ text: String?) -> UInt64? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        var digits = raw
        if digits.lowercased().hasPrefix("0x") { digits.removeFirst(2) }
        guard digits.count == 16, digits.allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt64(digits, radix: 16)
    }

    /// Canonical 16 upper-case hex digits, nil for an unparsable value.
    static func canonical(_ text: String?) -> String? {
        parse(text).map { String(format: "%016llX", $0) }
    }

    /// Low 32 bits as 8 upper-case hex digits, the part shared by a game, its
    /// update and its DLC.
    static func lowHalf(_ titleID: UInt64) -> String {
        String(format: "%08llX", UInt64(UInt32(truncatingIfNeeded: titleID)))
    }

    static func text(_ titleID: UInt64) -> String {
        String(format: "%016llX", titleID)
    }

    /// Whether a title id names downloadable content (upper half 0004008C).
    static func isDLC(_ titleID: UInt64) -> Bool {
        (titleID >> 32) == DLCContract.titlePrefix
    }

    /// The base-game title id that owns a DLC/update title id, nil when the
    /// title id is not one of the 0004xxxx families.
    static func baseTitleID(for titleID: UInt64) -> UInt64? {
        let high = titleID >> 32
        guard high == DLCContract.titlePrefix
            || high == DLCContract.updateTitlePrefix
            || high == DLCContract.baseTitlePrefix else { return nil }
        return (DLCContract.baseTitlePrefix << 32) | (titleID & 0xFFFF_FFFF)
    }
}

/// 3DS title version formatting: the runtime prints v<major>.<minor>.<patch>
/// (zakuro_fs::version_name), derived the same way the console does.
enum DLCVersion {
    static func name(_ version: UInt16) -> String {
        let major = Int(version >> 10) & 0x3F
        let minor = Int(version >> 5) & 0x1F
        let patch = Int(version) & 0x1F
        return "\(major).\(minor).\(patch)"
    }

    /// "v1.1.0", the spelling the runtime's status line uses.
    static func label(_ version: UInt16) -> String {
        "v" + name(version)
    }
}

// MARK: - Metadata read from one DLC CIA

/// The facts the app reads from a DLC CIA's header and TMD: the full title id,
/// the title version, the content indexes the file holds, the encryption flag
/// and the sizes. The runtime repeats these in zk_dlc_status() after a load; the
/// app uses them for the list before any load has happened.
struct DLCFileMetadata: Hashable {
    /// TMD title id, e.g. 0004008C00055D00.
    let titleID: UInt64
    /// TMD title version (raw 16-bit console version, e.g. 1056 = v1.1.0).
    let version: UInt16
    /// Content indexes selected by the CIA bitmap, in TMD order.
    let contentIndexes: [UInt16]
    /// How many content records the TMD lists.
    let contentRecordCount: Int
    /// True when a selected content carries the encrypted-content flag.
    let encrypted: Bool
    /// Size of the CIA file on disk.
    let bytes: UInt64
    /// Sum of the selected contents' declared sizes (may differ from bytes while
    /// a push is incomplete).
    let contentBytes: UInt64

    var titleIDText: String { DLCTitleID.text(titleID) }
    var versionText: String { DLCVersion.label(version) }
    var isDLC: Bool { DLCTitleID.isDLC(titleID) }
    var lowHalf: String { DLCTitleID.lowHalf(titleID) }
}

/// Why one DLC file cannot be used the way it is. Every message is user-facing;
/// the runtime refuses the same cases and names the same reason in its status
/// line, so the app shows this before a launch and the runtime's wording after
/// one.
enum DLCFileProblem: Hashable {
    case unreadable(String)
    case notCIA
    case truncated(String)
    case empty
    case notDLC(titleID: String)
    case encrypted
    case otherGame(dlcTitleID: String, baseTitleID: String)
    case noHeldContents(titleID: String, listed: Int)

    /// One localized sentence for the DLC list.
    var localizedMessage: String {
        switch self {
        case .unreadable(let detail):
            return L10n.format("The DLC file could not be read: %@", detail)
        case .notCIA:
            return L10n.tr("This file is not a CIA archive. The launcher must push the decrypted DLC CIA.")
        case .truncated(let detail):
            return L10n.format("The DLC CIA is truncated or damaged: %@. Push the file again with the desktop launcher.", detail)
        case .empty:
            return L10n.tr("The DLC CIA is empty. Push the file again with the desktop launcher.")
        case .notDLC(let titleID):
            return L10n.format("This file is title %@, not downloadable content (0004008C…). A base game or update CIA cannot be used as DLC.", titleID)
        case .encrypted:
            return L10n.tr("The DLC CIA is encrypted. Decrypt it with 3DSFormat and push it again.")
        case .otherGame(let dlcTitleID, let baseTitleID):
            return L10n.format("This DLC belongs to title %@, not to this game (%@). Push the right DLC with the desktop launcher.", dlcTitleID, baseTitleID)
        case .noHeldContents(let titleID, let listed):
            return L10n.format("DLC %@ lists %ld content(s) but this file holds none of them. Push the complete file again.", titleID, listed)
        }
    }

    /// Stable English reason for the device log (localized text stays in the UI).
    var logDescription: String {
        switch self {
        case .unreadable(let detail): return "unreadable: \(detail)"
        case .notCIA: return "not a CIA archive"
        case .truncated(let detail): return "truncated or damaged: \(detail)"
        case .empty: return "empty file"
        case .notDLC(let titleID): return "title \(titleID) is not a DLC title"
        case .encrypted: return "the .cia is encrypted"
        case .otherGame(let dlcTitleID, let baseTitleID):
            return "DLC \(dlcTitleID) belongs to another game, not \(baseTitleID)"
        case .noHeldContents(let titleID, let listed):
            return "DLC \(titleID) lists \(listed) content(s) but holds none of them"
        }
    }
}

/// What one DLC file offers: the metadata that could be read and the problems
/// that make the runtime refuse it (empty when it is usable).
struct DLCFileInspection: Hashable {
    let metadata: DLCFileMetadata?
    let problems: [DLCFileProblem]

    var isUsable: Bool { problems.isEmpty && metadata != nil }
}

// MARK: - CIA/TMD reader

/// Reads a DLC CIA's header and TMD the same way the builder and the runtime do
/// (builder/pack/src/rom.rs, ios/zakuro-ios/src/dlc.rs): a 0x2020-byte CIA
/// header, cert chain, ticket and TMD aligned to 64 bytes, then the contents.
/// Only the header and the TMD are read, never game data.
enum DLCCIAReader {
    static let ciaHeaderSize = 0x2020
    static let ciaContentBitmapOffset = 0x20
    static let ciaContentBitmapSize = 0x2000
    static let ciaAlignment: UInt64 = 0x40
    static let maxTMDSize = 16 * 1024 * 1024
    /// Smallest meaningful TMD (signature + header + index table).
    static let minimumTMDSize = 0xC4

    /// Reads one file. A file that cannot be read at all has metadata == nil.
    static func inspect(_ url: URL, baseTitleID: String?) -> DLCFileInspection {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else {
            return DLCFileInspection(metadata: nil, problems: [.unreadable(L10n.tr("it is not a regular file"))])
        }
        let fileBytes = UInt64(max(values?.fileSize ?? 0, 0))
        if fileBytes == 0 {
            return DLCFileInspection(metadata: nil, problems: [.empty])
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return DLCFileInspection(metadata: nil, problems: [.unreadable(L10n.tr("the file could not be opened"))])
        }
        defer { try? handle.close() }

        let headerData: Data
        do {
            headerData = try handle.read(upToCount: ciaHeaderSize) ?? Data()
        } catch {
            return DLCFileInspection(metadata: nil, problems: [.unreadable(error.localizedDescription)])
        }
        guard headerData.count >= 0x14 else {
            return DLCFileInspection(metadata: nil, problems: [.truncated(L10n.tr("the file is too small to hold a CIA header"))])
        }
        guard readUInt32LE(headerData, 0) == UInt32(ciaHeaderSize) else {
            return DLCFileInspection(metadata: nil, problems: [.notCIA])
        }
        guard headerData.count >= ciaHeaderSize else {
            return DLCFileInspection(metadata: nil, problems: [.truncated(L10n.tr("the CIA header is shorter than 0x2020 bytes"))])
        }

        let certSize = UInt64(readUInt32LE(headerData, 0x08))
        let ticketSize = UInt64(readUInt32LE(headerData, 0x0C))
        let tmdSize = UInt64(readUInt32LE(headerData, 0x10))
        guard tmdSize >= UInt64(minimumTMDSize), tmdSize <= UInt64(maxTMDSize) else {
            return DLCFileInspection(metadata: nil, problems: [.truncated(L10n.tr("its TMD size is missing or unreasonable"))])
        }
        guard let tmdOffset = tmdOffset(certSize: certSize, ticketSize: ticketSize),
              let tmdEnd = adding(tmdOffset, tmdSize), tmdEnd <= fileBytes else {
            return DLCFileInspection(metadata: nil, problems: [.truncated(L10n.tr("its TMD is outside the file"))])
        }
        let tmdData: Data
        do {
            try handle.seek(toOffset: tmdOffset)
            tmdData = try handle.read(upToCount: Int(tmdSize)) ?? Data()
        } catch {
            return DLCFileInspection(metadata: nil, problems: [.unreadable(error.localizedDescription)])
        }
        guard tmdData.count >= minimumTMDSize else {
            return DLCFileInspection(metadata: nil, problems: [.truncated(L10n.tr("its TMD is truncated"))])
        }

        let parsed = parseMetadata(header: headerData, tmd: tmdData, fileBytes: fileBytes)
        guard let metadata = parsed.metadata else {
            return DLCFileInspection(metadata: nil,
                                     problems: [parsed.problem ?? .truncated(L10n.tr("its TMD is malformed"))])
        }
        var problems: [DLCFileProblem] = []
        if !metadata.isDLC {
            problems.append(.notDLC(titleID: metadata.titleIDText))
        }
        if let base = DLCTitleID.parse(baseTitleID) {
            let baseLow = UInt32(truncatingIfNeeded: base)
            if UInt32(truncatingIfNeeded: metadata.titleID) != baseLow {
                problems.append(.otherGame(dlcTitleID: metadata.titleIDText,
                                           baseTitleID: DLCTitleID.text(base)))
            }
        }
        if metadata.encrypted {
            problems.append(.encrypted)
        }
        if metadata.contentRecordCount == 0 {
            problems.append(.empty)
        } else if metadata.contentIndexes.isEmpty {
            problems.append(.noHeldContents(titleID: metadata.titleIDText,
                                            listed: metadata.contentRecordCount))
        }
        return DLCFileInspection(metadata: metadata, problems: problems)
    }

    // MARK: - TMD parsing

    private static func parseMetadata(header: Data,
                                      tmd: Data,
                                      fileBytes: UInt64) -> (metadata: DLCFileMetadata?, problem: DLCFileProblem?) {
        guard tmd.count >= 4 else {
            return (nil, .truncated(L10n.tr("its TMD is truncated")))
        }
        let signatureType = readUInt32BE(tmd, 0) & 0xFFFF
        let signatureSize: Int
        switch signatureType {
        case 0x0000, 0x0003: signatureSize = 0x240
        case 0x0001, 0x0004: signatureSize = 0x140
        case 0x0002, 0x0005: signatureSize = 0x80
        default:
            return (nil, .truncated(L10n.tr("its TMD signature type is unknown")))
        }
        guard tmd.count >= signatureSize + 0xA0 else {
            return (nil, .truncated(L10n.tr("its TMD is truncated")))
        }
        let titleID = readUInt64BE(tmd, signatureSize + 0x4C)
        let version = readUInt16BE(tmd, signatureSize + 0x9C)
        let contentCount = Int(readUInt16BE(tmd, signatureSize + 0x9E))
        // TMD header is 0xC4 bytes after the signature, then one 0x24-byte
        // content-info record per content index (0x1000 max), then the content
        // records (0x30 bytes each).
        let indexStart = signatureSize + 0xC4 + 64 * 0x24
        guard contentCount >= 0, indexStart >= 0,
              indexStart + contentCount * 0x30 >= indexStart,
              indexStart + contentCount * 0x30 <= tmd.count else {
            return (nil, .truncated(L10n.tr("its TMD content table is truncated")))
        }
        var indexes: [UInt16] = []
        var encrypted = false
        var contentBytes: UInt64 = 0
        for index in 0..<contentCount {
            let record = indexStart + index * 0x30
            let contentIndex = readUInt16BE(tmd, record + 4)
            guard Int(contentIndex) < ciaContentBitmapSize * 8 else {
                return (nil, .truncated(L10n.tr("its TMD names a content index outside the CIA bitmap")))
            }
            let bitmapByte = Int(header[ciaContentBitmapOffset + Int(contentIndex) / 8])
            let selected = bitmapByte & (0x80 >> (Int(contentIndex) % 8)) != 0
            let flags = readUInt16BE(tmd, record + 6)
            let size = readUInt64BE(tmd, record + 8)
            if selected {
                indexes.append(contentIndex)
                if flags & 1 != 0 { encrypted = true }
                contentBytes = contentBytes &+ size
            }
        }
        let metadata = DLCFileMetadata(
            titleID: titleID,
            version: version,
            contentIndexes: indexes,
            contentRecordCount: contentCount,
            encrypted: encrypted,
            bytes: fileBytes,
            contentBytes: contentBytes
        )
        return (metadata, nil)
    }

    // MARK: - Byte helpers

    private static func tmdOffset(certSize: UInt64, ticketSize: UInt64) -> UInt64? {
        guard let certEnd = adding(UInt64(ciaHeaderSize), certSize) else { return nil }
        guard let ticketStart = align64(certEnd), let ticketEnd = adding(ticketStart, ticketSize) else {
            return nil
        }
        return align64(ticketEnd)
    }

    private static func align64(_ value: UInt64) -> UInt64? {
        let remainder = value % ciaAlignment
        guard remainder != 0 else { return value }
        return adding(value, ciaAlignment - remainder)
    }

    private static func adding(_ lhs: UInt64, _ rhs: UInt64) -> UInt64? {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : sum
    }

    private static func readUInt16BE(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return UInt16(data[base]) << 8 | UInt16(data[base + 1])
    }

    private static func readUInt32BE(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return UInt32(data[base]) << 24 | UInt32(data[base + 1]) << 16
            | UInt32(data[base + 2]) << 8 | UInt32(data[base + 3])
    }

    private static func readUInt64BE(_ data: Data, _ offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        var value: UInt64 = 0
        for byte in 0..<8 {
            value = value << 8 | UInt64(data[data.startIndex + offset + byte])
        }
        return value
    }

    private static func readUInt32LE(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return UInt32(data[base]) | UInt32(data[base + 1]) << 8
            | UInt32(data[base + 2]) << 16 | UInt32(data[base + 3]) << 24
    }
}

// MARK: - Files found on the device

/// One file in Documents/Games/<BASE_TITLE_ID>/dlc/: the file on disk, what
/// could be read from it, the GameInfo.json record the launcher wrote for it
/// (additive; older launchers do not write one) and the problems that make the
/// runtime refuse it.
struct InstalledDLC: Hashable {
    let url: URL
    let fileName: String
    let bytes: UInt64
    let metadata: DLCFileMetadata?
    let problems: [DLCFileProblem]
    let record: GameDLCInfo?

    /// 16 upper-case hex title id: read from the file first, else the launcher's
    /// GameInfo.json record, else nil.
    var titleIDText: String? {
        metadata?.titleIDText ?? record.flatMap { DLCTitleID.canonical($0.titleID) }
    }

    /// "v1.1.0": read from the file first, else the launcher's record.
    var versionText: String? {
        metadata.map(\.versionText) ?? record?.versionLabel
    }

    /// The launcher's recorded content count, used when the file cannot be read.
    var contentCountText: Int? {
        if let metadata { return metadata.contentIndexes.count }
        return record?.contentCount
    }

    /// Title the list shows: the title id, or the file name when nothing could
    /// be parsed.
    var displayTitle: String { titleIDText ?? fileName }

    /// False while a problem makes the runtime refuse the file.
    var isUsable: Bool { metadata != nil && problems.isEmpty }

    var problemSummary: String {
        problems.map(\.localizedMessage).joined(separator: " ")
    }

    var logDescription: String {
        let identity = titleIDText ?? "unknown title"
        if problems.isEmpty {
            return "\(fileName) (\(identity))"
        }
        return "\(fileName) (\(identity)): " + problems.map(\.logDescription).joined(separator: "; ")
    }
}

// MARK: - Discovery

/// Scans Documents/Games/<BASE_TITLE_ID>/dlc/. Never throws; a file that cannot
/// be used still becomes an entry with its reason so the UI and the log can say
/// why.
enum DLCDiscovery {
    static func folderURL(in gameDirectory: URL) -> URL {
        gameDirectory.appendingPathComponent(DLCContract.folderName, isDirectory: true)
    }

    /// Every *.cia file in the game's dlc/ folder, sorted by file name. An
    /// absent folder (the usual case) is an empty list, never an error.
    static func scan(gameDirectory: URL,
                     baseTitleID: String,
                     records: [GameDLCInfo]?) -> [InstalledDLC] {
        let fileManager = FileManager.default
        let folder = folderURL(in: gameDirectory)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return []
        }
        let resolvedFolder = folder.resolvingSymlinksInPath().standardizedFileURL
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let children = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var files: [InstalledDLC] = []
        for child in children {
            guard child.pathExtension.lowercased() == DLCContract.fileExtension else { continue }
            let candidate = child.resolvingSymlinksInPath().standardizedFileURL
            // A symlink inside dlc/ may point elsewhere on the device; only
            // files that resolve inside the game's own dlc folder are trusted.
            guard candidate.path.hasPrefix(resolvedFolder.path + "/") else { continue }
            let values = try? candidate.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true else { continue }
            let bytes = UInt64(max(values?.fileSize ?? 0, 0))
            let inspection = DLCCIAReader.inspect(candidate, baseTitleID: baseTitleID)
            let record = record(for: candidate.lastPathComponent, in: records)
            files.append(InstalledDLC(
                url: candidate,
                fileName: candidate.lastPathComponent,
                bytes: bytes,
                metadata: inspection.metadata,
                problems: inspection.problems,
                record: record
            ))
        }
        return files.sorted { lhs, rhs in
            if lhs.fileName.lowercased() == rhs.fileName.lowercased() {
                return lhs.fileName < rhs.fileName
            }
            return lhs.fileName.lowercased() < rhs.fileName.lowercased()
        }
    }

    static func record(for fileName: String, in records: [GameDLCInfo]?) -> GameDLCInfo? {
        guard let records, !records.isEmpty else { return nil }
        let lowered = fileName.lowercased()
        if let match = records.first(where: {
            ($0.file ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered
        }) {
            return match
        }
        // A launcher may record a path relative to dlc/ or an absolute path;
        // compare last path components as a fallback.
        return records.first { record in
            guard let file = record.file?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !file.isEmpty else { return false }
            return URL(fileURLWithPath: file).lastPathComponent.lowercased() == lowered
        }
    }
}

// MARK: - Runtime bridge

/// The subset of the runtime the DLC launch path needs; the real implementation
/// (DLCBridge.swift) calls zk_set_dlc_paths()/zk_dlc_status(), the host tests
/// inject a mock.
protocol DLCBridge {
    /// Hands the paths for the next load to the runtime. Returns nil on success,
    /// else the user-facing reason (zk_last_error()).
    func setPaths(_ paths: [String]) -> String?

    /// The runtime's report for the load that made the system; nil when the
    /// runtime has no text.
    func status(for system: UnsafeMutableRawPointer?) -> String?
}

/// What the app did with one game's DLC before zk_create(): the paths handed
/// over and a warning for the UI/log when the list could not be applied in
/// full.
struct DLCLaunchPlan: Hashable {
    /// The paths the runtime's next load actually uses (empty when the setter
    /// failed and the app cleared the setting).
    let paths: [String]
    /// User-facing warning, nil when everything was applied.
    let warning: String?
}

/// Applies one game's DLC files to the runtime before zk_create().
enum DLCLaunchPlanner {
    /// Path strings the runtime receives: every discovered file, in discovery
    /// order, capped at the runtime's limit.
    static func paths(for files: [InstalledDLC]) -> [String] {
        Array(files.prefix(DLCContract.maxFiles)).map { $0.url.path }
    }

    /// Calls the runtime setter. On failure the setter keeps the previous
    /// setting (a previous game's DLC would otherwise leak into this load), so
    /// the app explicitly clears it and reports why.
    static func apply(files: [InstalledDLC], bridge: DLCBridge) -> DLCLaunchPlan {
        var warning: String?
        var paths = files.map { $0.url.path }
        if paths.count > DLCContract.maxFiles {
            warning = L10n.format(
                "Only the first %ld of %ld DLC files are passed to the runtime.",
                DLCContract.maxFiles, paths.count
            )
            paths = Array(paths.prefix(DLCContract.maxFiles))
        }
        if let error = bridge.setPaths(paths) {
            let clearError = bridge.setPaths([])
            var message = L10n.format("The runtime did not accept this game's DLC list: %@", error)
            if let clearError {
                message += " " + L10n.format("The previous DLC list could not be cleared either: %@", clearError)
            } else {
                message += " " + L10n.tr("This load runs the base game without DLC.")
            }
            warning = [warning, message].compactMap { $0 }.joined(separator: " ")
            return DLCLaunchPlan(paths: [], warning: warning)
        }
        return DLCLaunchPlan(paths: paths, warning: warning)
    }
}

// MARK: - Runtime report

/// One DLC the runtime attached at the load, copied from zk_dlc_status().
struct DLCAttachedDLC: Hashable {
    let titleID: String
    let version: String
    let path: String
    let heldContents: Int
    let totalContents: Int
    let indexes: [String]
}

/// One file the runtime left out at the load, with the runtime's reason.
struct DLCLeftOut: Hashable {
    let path: String
    let reason: String
}

/// How one installed file fared in the last load.
enum DLCFileRuntimeStatus: Hashable {
    /// The runtime attached it.
    case loaded
    /// The runtime refused it; the reason is the runtime's own text.
    case rejected(String)
    /// Not part of the last load (no load yet, or it was not passed).
    case notLoaded
}

/// The parsed zk_dlc_status() line of one load. The runtime reports in one line;
/// the UI shows the per-file facts, so the app parses the documented formats
/// (ios/zakuro-ios/docs/dlc.md) and keeps the raw line for the log/diagnostics.
struct DLCLoadReport: Hashable {
    enum Kind: Hashable {
        /// No DLC paths were set for the load.
        case notRequested
        /// At least one DLC attached.
        case loaded
        /// Paths were set but nothing attached.
        case noneAttached
        /// A format this app does not know (a newer runtime): show the raw line.
        case unknown
    }

    let kind: Kind
    let attached: [DLCAttachedDLC]
    let leftOut: [DLCLeftOut]
    let notes: [String]
    /// The runtime's exact text (device log/diagnostics).
    let raw: String

    var attachedCount: Int { attached.count }
    var leftOutCount: Int { leftOut.count }

    /// One localized sentence for the DLC page header.
    var summary: String {
        switch kind {
        case .notRequested:
            return L10n.tr("No DLC was passed to the runtime for this load.")
        case .loaded:
            return attachedCount == 1
                ? L10n.tr("1 DLC attached at launch.")
                : L10n.format("%ld DLC attached at launch.", attachedCount)
        case .noneAttached:
            return leftOutCount == 0
                ? L10n.tr("No DLC is attached to this load.")
                : L10n.format("No DLC is attached; the runtime left out %ld file(s).", leftOutCount)
        case .unknown:
            return raw
        }
    }

    /// What the runtime did with one installed file.
    func status(for file: InstalledDLC) -> DLCFileRuntimeStatus {
        let path = file.url.standardizedFileURL.path
        if attached.contains(where: { $0.path == path }) {
            return .loaded
        }
        if let refusal = leftOut.first(where: { $0.path == path }) {
            return refusal.reason.isEmpty
                ? .rejected(L10n.tr("the runtime did not explain"))
                : .rejected(refusal.reason)
        }
        return .notLoaded
    }

    /// Parses the runtime's line. Unknown text becomes .unknown and is shown as
    /// it came, never dropped.
    static func parse(_ raw: String) -> DLCLoadReport {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return DLCLoadReport(kind: .unknown, attached: [], leftOut: [], notes: [], raw: raw)
        }
        if trimmed.hasPrefix("no DLC:") {
            return DLCLoadReport(kind: .notRequested, attached: [], leftOut: [], notes: [], raw: trimmed)
        }
        var head = trimmed
        var notesText: String?
        var leftOutText: String?
        if let range = head.range(of: "; note: ") {
            notesText = String(head[range.upperBound...])
            head = String(head[..<range.lowerBound])
        }
        if let range = head.range(of: "; left out: ") {
            leftOutText = String(head[range.upperBound...])
            head = String(head[..<range.lowerBound])
        }
        let attached = attachedEntries(in: head)
        let leftOut = leftOutEntries(in: leftOutText ?? "")
        // The runtime joins the notes of one load with "; ", and a note can
        // itself contain "; " ("... holds 1 of its 2 contents; missing indexes
        // [1]"). Keep the note block as one string; the UI shows it as-is.
        let notes: [String]
        if let notesText = notesText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !notesText.isEmpty {
            notes = [notesText]
        } else {
            notes = []
        }
        let kind: Kind
        if !attached.isEmpty {
            kind = .loaded
        } else if head.contains("no DLC attached") {
            kind = .noneAttached
        } else {
            kind = .unknown
        }
        return DLCLoadReport(kind: kind,
                             attached: attached,
                             leftOut: leftOut,
                             notes: notes,
                             raw: trimmed)
    }

    // MARK: - Field parsing

    /// One attached entry:
    /// "0004008C00055D00 v1.1.0 from /path (1 of 1 contents, indexes [0])".
    private static func attachedEntries(in text: String) -> [DLCAttachedDLC] {
        let pattern = "([0-9A-Fa-f]{16}) v([0-9][0-9.]*) from (.*?) \\((\\d+) of (\\d+) contents, indexes \\[([^\\]]*)\\]\\)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var entries: [DLCAttachedDLC] = []
        regex.enumerateMatches(in: text, options: [], range: range) { match, _, _ in
            guard let match, match.numberOfRanges == 7,
                  let titleRange = Range(match.range(at: 1), in: text),
                  let versionRange = Range(match.range(at: 2), in: text),
                  let pathRange = Range(match.range(at: 3), in: text),
                  let heldRange = Range(match.range(at: 4), in: text),
                  let totalRange = Range(match.range(at: 5), in: text),
                  let indexesRange = Range(match.range(at: 6), in: text) else { return }
            let indexes = String(text[indexesRange])
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            entries.append(DLCAttachedDLC(
                titleID: String(text[titleRange]).uppercased(),
                version: "v" + String(text[versionRange]),
                path: String(text[pathRange]),
                heldContents: Int(String(text[heldRange])) ?? 0,
                totalContents: Int(String(text[totalRange])) ?? 0,
                indexes: indexes
            ))
        }
        return entries
    }

    /// One refusal: "/path: the .cia is encrypted, ...". A reason may itself
    /// contain "; ", so a chunk that does not start a new absolute path is
    /// appended to the previous reason.
    private static func leftOutEntries(in text: String) -> [DLCLeftOut] {
        let chunks = text.components(separatedBy: "; ")
        var entries: [DLCLeftOut] = []
        for chunk in chunks {
            let piece = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            let startsPath = piece.hasPrefix("/")
            if startsPath || entries.isEmpty {
                if let range = piece.range(of: ": ") {
                    entries.append(DLCLeftOut(
                        path: String(piece[..<range.lowerBound]),
                        reason: String(piece[range.upperBound...])
                    ))
                } else if let range = piece.range(of: ":") {
                    entries.append(DLCLeftOut(
                        path: String(piece[..<range.lowerBound]),
                        reason: String(piece[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    ))
                } else {
                    entries.append(DLCLeftOut(path: piece, reason: ""))
                }
            } else if var last = entries.popLast() {
                last = DLCLeftOut(path: last.path,
                                  reason: last.reason.isEmpty ? piece : last.reason + "; " + piece)
                entries.append(last)
            } else {
                entries.append(DLCLeftOut(path: piece, reason: ""))
            }
        }
        return entries
    }
}

// MARK: - GameInfo.json DLC records

/// The additive schema-1 "dlc" records seen through the DLC model: canonical
/// title id and console version label.
extension GameDLCInfo {
    /// 16 upper-case hex title id, nil for an unparsable record.
    var normalizedTitleID: String? {
        DLCTitleID.canonical(titleID)
    }

    /// "v1.1.0" from the raw TMD version, nil when the launcher recorded none
    /// (or an impossible value).
    var versionLabel: String? {
        guard let version, version >= 0, version <= Int(UInt16.max) else { return nil }
        return DLCVersion.label(UInt16(version))
    }
}
