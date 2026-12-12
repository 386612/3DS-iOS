//
//  GameInfo.swift
//  3ds2apple
//
//  Documents/Games/<TITLEID>/GameInfo.json: the per-game manifest the desktop
//  launcher writes when it pushes a game's DATA into the app's Documents
//  folder. The AOT code is not here — iOS will not dlopen an unsigned dylib
//  from Documents — so GamePack.dylib ships inside the signed IPA and is listed
//  in the bundle GameCatalog.json. The layout the launcher pushes is:
//
//    Documents/Games/0004000000055E00/
//      GameInfo.json     this manifest (required; written last)
//      GameRom.cci       user's decrypted game data (required; "rom.file"; .3ds/.cia also accepted)
//      cover.png         optional cover image ("cover")
//
//  GameInfo.json is authoritative for the game's display title, save namespace
//  and the pushed game data's size/SHA-256. The "pack" object is informational
//  only: it describes the pack the launcher built into the IPA, which the shell
//  never loads from Documents.
//
//  Schema version 1:
//
//  {
//    "schemaVersion": 1,
//    "titleID": "0004000000055E00",                 // 16 upper-case hex digits
//    "displayName": "Pokémon Y",
//    "productCode": "CTR-P-EK2A",                   // optional
//    "displayNames": { "en": "Pokémon Y", "ja": "…" }, // optional SMDH titles
//    "publisher": "Nintendo",                      // optional SMDH publisher
//    "region": "EU",                               // optional SMDH region lockout
//    "aot": true,                                    // optional, default true
//    "aotVersion": 1,                                // optional, informational
//    "packABIVersion": 1,                            // optional, default 1
//    "registrationSymbol": "zk_gamepack_register",   // optional override
//    "saveNamespace": "0004000000055E00",            // optional, default titleID
//    "pack": { "file": "GamePack.dylib", "size": 1234567, "sha256": "…" },
//    "rom":  { "file": "GameRom.cci", "size": 1446201088, "sha256": "…" },
//    "dlc":  [                                       // optional, 0.4.1
//      { "file": "0004008C00055D00.cia", "titleID": "0004008C00055D00",
//        "version": 1056, "size": 123456, "sha256": "…", "contentCount": 1 }
//    ],
//    "update": {                                     // optional, 0.6
//      "file": "update.cia", "titleID": "0004000E00055D00",
//      "version": 4224, "bytes": 234567, "sha256": "…"
//    },
//    "cover": "cover.png",                           // optional
//    "launcherVersion": "3ds2apple-launcher-macos/0.1.0",   // optional
//    "pushedAt": "2026-11-14T14:00:00Z",             // optional, informational
//    "notes": ""                                     // optional
//  }
//
//  - Every field except the game data file is optional. The shell defaults the
//    game data to "GameRom.cci" (or "GameRom.3ds"/"GameRom.cia"), so a launcher that only
//    copies the ROM plus a bare manifest still produces a usable push.
//  - "rom.size" and "rom.sha256" are optional. When the launcher records them
//    the shell verifies them: a size mismatch is caught while scanning, a
//    SHA-256 mismatch by a background check. Either one turns the library card
//    into a per-game error and blocks launch; the shell never starts a game
//    whose data it cannot trust. (The pack in the IPA is validated separately
//    by AOTPackageLoader: title, ABI and registration hook.)
//  - Unknown fields are ignored, so a newer launcher can add fields without
//    breaking an older shell.
//  - "dlc" (0.4.1) lists the decrypted DLC CIAs the launcher pushed into the
//    game's dlc/ folder: file name, full DLC title id (0004008C + the base
//    game's low half), raw TMD version, size, SHA-256 and content count. The
//    field is additive and optional: an older launcher omits it and the app
//    still discovers the files from the folder itself (DLCDiscovery), so there
//    is no regression for a manifest without DLC. The files are authoritative;
//    the records are what the launcher measured.
//  - "update" (0.6) is the launcher's record of the decrypted update CIA it
//    pushed next to the game data: fixed file name "update.cia", full update
//    title id (0004000E + the base game's low half), raw TMD console version,
//    size under "bytes" (the DLC block keeps the older "size" spelling) and its
//    SHA-256. The app preflights that record before it attaches update.cia to a
//    launch: file name, title id, version, size and a cheap CIA/TMD/NCCH read
//    are checked while scanning; the SHA-256 is verified in the background like
//    rom.sha256. Any mismatch (or the recorded file missing) turns the card
//    into a per-game error with an actionable reason and update.cia is not
//    attached. A push from an older launcher has no "update" block: the app
//    still attaches update.cia (0.5.x compatibility, Lead decision #4) and
//    logs a warning. DLC records never block the base game: a mismatching
//    recorded size/title id only produces a warning.
//  - The folder name is the title ID. A manifest that names a different title
//    is rejected: a push that wrote one game's files under another title ID
//    must never run that game's code.
//

import Foundation

/// One file of a pushed game (the AOT dylib or the game data) as recorded in
/// GameInfo.json. Every field is optional: a launcher may record only names,
/// only sizes, or sizes and a SHA-256.
struct GameFileInfo: Codable, Hashable {
    /// File name relative to the game's folder, e.g. "GamePack.dylib".
    let file: String?
    /// Size in bytes, checked against the file on disk when present.
    let size: UInt64?
    /// Lower-case hex SHA-256, checked in the background when present.
    let sha256: String?

    init(file: String? = nil, size: UInt64? = nil, sha256: String? = nil) {
        self.file = file
        self.size = size
        self.sha256 = sha256
    }
}

/// One decrypted DLC CIA of a pushed game as recorded in GameInfo.json
/// (schema-1 additive field, 0.4.1). Every field is optional: the files on disk
/// are authoritative (DLCDiscovery) and these records are what the launcher
/// measured, so an older push without them still works.
struct GameDLCInfo: Codable, Hashable {
    /// File name in the game's dlc/ folder, e.g. "0004008C00055D00.cia".
    let file: String?
    /// Full DLC title id: 0004008C + the base game's low 32 bits.
    let titleID: String?
    /// Raw TMD title version (16-bit console version, e.g. 1056 = v1.1.0).
    let version: Int?
    /// Size in bytes.
    let size: UInt64?
    /// Lower-case hex SHA-256, informational (the app re-reads the file header).
    let sha256: String?
    /// Number of contents the TMD lists.
    let contentCount: Int?

    init(file: String? = nil,
         titleID: String? = nil,
         version: Int? = nil,
         size: UInt64? = nil,
         sha256: String? = nil,
         contentCount: Int? = nil) {
        self.file = file
        self.titleID = titleID
        self.version = version
        self.size = size
        self.sha256 = sha256
        self.contentCount = contentCount
    }

    /// Trimmed file name, nil when the launcher recorded none.
    var normalizedFile: String? {
        guard let value = file?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

/// The optional decrypted update CIA the launcher pushed next to the game data
/// (schema-1 additive field, 0.6). The launcher's GameInfoUpdate: "bytes"
/// (not "size") is the CIA's size, "version" is the raw TMD console version
/// and "sha256" its lower-case hex hash. Every field is optional so an
/// older/partial manifest still decodes; the app refuses a record that is not
/// complete (see recordProblems) and never attaches the file in that case.
struct GameUpdateInfo: Codable, Hashable {
    /// File name next to the game data; the launcher writes "update.cia".
    let file: String?
    /// Full update title id: 0004000E + the base game's low 32 bits.
    let titleID: String?
    /// Raw TMD console version (e.g. 4224 = v4.4.0).
    let version: Int?
    /// Size of the pushed update CIA in bytes (the DLC block uses "size").
    let bytes: UInt64?
    /// Lower-case hex SHA-256 of the pushed update CIA.
    let sha256: String?

    init(file: String? = nil,
         titleID: String? = nil,
         version: Int? = nil,
         bytes: UInt64? = nil,
         sha256: String? = nil) {
        self.file = file
        self.titleID = titleID
        self.version = version
        self.bytes = bytes
        self.sha256 = sha256
    }

    /// Trimmed file name, nil when the launcher recorded none.
    var normalizedFile: String? { Self.trimmed(file) }

    /// 16 upper-case hex digits, nil when the value is not a title id (a "0x"
    /// prefix is accepted like the launcher accepts it).
    var normalizedTitleID: String? {
        guard var digits = Self.trimmed(titleID) else { return nil }
        if digits.lowercased().hasPrefix("0x") { digits.removeFirst(2) }
        guard digits.count == 16, digits.allSatisfy({ $0.isHexDigit }) else { return nil }
        return digits.uppercased()
    }

    /// Parsed title id, nil for an unparsable value.
    var titleIDValue: UInt64? { normalizedTitleID.flatMap { UInt64($0, radix: 16) } }

    /// Raw console version, nil unless it is a plausible TMD version (>= 1).
    var versionValue: Int? {
        guard let version, version >= 1, version <= Int(UInt16.max) else { return nil }
        return version
    }

    /// Declared CIA size, nil unless positive.
    var bytesValue: UInt64? {
        guard let bytes, bytes > 0 else { return nil }
        return bytes
    }

    /// 64 lower-case hex digits, nil when absent or not a SHA-256.
    var normalizedSHA256: String? {
        guard let digits = Self.trimmed(sha256)?.lowercased() else { return nil }
        guard digits.count == 64, digits.allSatisfy({ $0.isHexDigit }) else { return nil }
        return digits
    }

    /// Problems with the launcher's record itself (not with the file): the app
    /// checks these before it attaches update.cia. File existence/size and the
    /// cheap CIA/TMD/NCCH read are the scan's job (InstalledGame.scanGame).
    func recordProblems(baseTitleID: String) -> [GameUpdateRecordProblem] {
        var problems: [GameUpdateRecordProblem] = []

        if let file = normalizedFile {
            let name = (file as NSString).lastPathComponent.lowercased()
            if name != "update.cia" {
                problems.append(.fileNotUpdateCIA(file))
            }
        } else {
            problems.append(.fileMissing)
        }

        guard let normalizedTitleID else {
            problems.append(.titleIDInvalid(Self.trimmed(titleID) ?? ""))
            return problems
        }
        guard let titleValue = UInt64(normalizedTitleID, radix: 16) else {
            problems.append(.titleIDInvalid(normalizedTitleID))
            return problems
        }
        if (titleValue >> 32) != 0x0004_000E {
            problems.append(.notUpdateTitle(normalizedTitleID))
        } else if let baseValue = Self.titleIDValue(baseTitleID),
                  UInt32(truncatingIfNeeded: titleValue) != UInt32(truncatingIfNeeded: baseValue) {
            problems.append(.otherGame(recordTitleID: normalizedTitleID,
                                       baseTitleID: String(format: "%016llX", baseValue)))
        }

        if version == nil {
            problems.append(.versionMissing)
        } else if let version, versionValue == nil {
            problems.append(.versionInvalid(version))
        }
        if bytesValue == nil {
            problems.append(.bytesMissing)
        }
        if Self.trimmed(sha256) != nil, normalizedSHA256 == nil {
            problems.append(.sha256Invalid)
        }
        return problems
    }

    /// 16 upper-case hex digits, nil for anything else (a "0x" prefix is
    /// accepted). Local to GameInfo so this file stays Foundation-only.
    static func titleIDValue(_ raw: String?) -> UInt64? {
        guard var digits = trimmed(raw) else { return nil }
        if digits.lowercased().hasPrefix("0x") { digits.removeFirst(2) }
        guard digits.count == 16, digits.allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt64(digits, radix: 16)
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// One reason the launcher's pushed-update record cannot be trusted. The
/// messages are lowercase clauses because they are joined into one
/// user-facing "the update record cannot be trusted: …" sentence.
enum GameUpdateRecordProblem: Hashable {
    /// The record does not name a file.
    case fileMissing
    /// The record names something other than the fixed update.cia.
    case fileNotUpdateCIA(String)
    /// The recorded update title id is not 16 hex digits.
    case titleIDInvalid(String)
    /// The recorded title is not an update title (0004000E...).
    case notUpdateTitle(String)
    /// The recorded update belongs to another base game.
    case otherGame(recordTitleID: String, baseTitleID: String)
    /// The record has no raw TMD version.
    case versionMissing
    /// The recorded version is not a plausible TMD version.
    case versionInvalid(Int)
    /// The record has no positive CIA size.
    case bytesMissing
    /// The recorded SHA-256 is not 64 hex digits.
    case sha256Invalid

    /// One localized clause for the user-facing record error.
    var localizedMessage: String {
        switch self {
        case .fileMissing:
            return L10n.tr("it does not name a file")
        case .fileNotUpdateCIA(let file):
            return L10n.format("it names “%@” instead of update.cia", file)
        case .titleIDInvalid(let titleID):
            return titleID.isEmpty
                ? L10n.tr("it does not record the update title id")
                : L10n.format("its update title id “%@” is not 16 hex digits", titleID)
        case .notUpdateTitle(let titleID):
            return L10n.format("its title %@ is not an update title (0004000E…)", titleID)
        case .otherGame(let recordTitleID, let baseTitleID):
            return L10n.format("it is for %@, not this game (%@)", recordTitleID, baseTitleID)
        case .versionMissing:
            return L10n.tr("it does not record the update's TMD version")
        case .versionInvalid(let version):
            return L10n.format("its recorded update version %ld is not a valid TMD version", version)
        case .bytesMissing:
            return L10n.tr("it does not record the update CIA's size")
        case .sha256Invalid:
            return L10n.tr("its recorded SHA-256 is not 64 hex digits")
        }
    }
}

/// Documents/Games/<TITLEID>/GameInfo.json: the launcher's record of one game.
struct GameInfo: Codable, Hashable {
    /// The manifest schema this shell understands.
    static let supportedSchemaVersion = 1
    static let manifestFileName = "GameInfo.json"
    static let defaultPackFileName = "GamePack.dylib"
    /// Defaults when the manifest has no "rom.file": the launcher's canonical
    /// name first, then the .3ds spelling some dumps use, then the .cia spelling
    /// for a decrypted base-game CIA push.
    static let defaultROMFileNames = ["GameRom.cci", "GameRom.3ds", "GameRom.cia"]

    let schemaVersion: Int?
    /// 16 upper-case hex digits; must match the folder name.
    let titleID: String?
    /// Name shown on the library card; falls back to the title ID.
    let displayName: String?
    let productCode: String?
    /// Localized short titles from the ROM SMDH, keyed by language (`en`,
    /// `ja`, `zh-Hans`, ...). Additive optional field: older launchers omit it
    /// and the card falls back to `displayName` / the catalog name.
    let displayNames: [String: String]?
    /// Publisher from the ROM SMDH; optional additive field.
    let publisher: String?
    /// Regions from the ROM SMDH region lockout (`EU`, `US`, `JP+US`,
    /// `region-free`); optional additive field.
    let region: String?
    /// Whether the launcher built AOT code for this game. Default true.
    let aot: Bool?
    let aotVersion: Int?
    /// GamePack ABI version the pack was built against (the host speaks 1).
    let packABIVersion: Int?
    /// Override of the registration symbol the pack exports.
    let registrationSymbol: String?
    /// Save-data folder name; defaults to the title ID.
    let saveNamespace: String?
    /// The AOT dylib: name, optional size and SHA-256.
    let pack: GameFileInfo?
    /// The game data: name, optional size and SHA-256.
    let rom: GameFileInfo?
    /// Decrypted DLC CIAs pushed into the game's dlc/ folder (0.4.1 additive
    /// field). nil for an older manifest; the app then discovers the files from
    /// the folder only.
    let dlc: [GameDLCInfo]?
    /// The pushed update CIA's record (0.6 additive field): the file name, the
    /// update title id, its raw TMD version, size and SHA-256. The app checks it
    /// before attaching update.cia to a launch. nil for an older launcher (the
    /// app then keeps the 0.5.x compatible attach + warning) or a base-only
    /// push.
    let update: GameUpdateInfo?
    /// Optional cover image, relative to the game's folder.
    let cover: String?
    /// Free-form launcher identity, e.g. "3ds2apple-launcher-macos/0.1.0".
    let launcherVersion: String?
    /// Informational push timestamp (ISO 8601, UTC).
    let pushedAt: String?
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case titleID
        case displayName
        case productCode
        case displayNames
        case publisher
        case region
        case aot
        case aotVersion
        case packABIVersion
        case registrationSymbol
        case saveNamespace
        case pack
        case rom
        case dlc
        case update
        case cover
        case launcherVersion
        case pushedAt
        case notes
    }

    init(schemaVersion: Int? = GameInfo.supportedSchemaVersion,
         titleID: String? = nil,
         displayName: String? = nil,
         productCode: String? = nil,
         displayNames: [String: String]? = nil,
         publisher: String? = nil,
         region: String? = nil,
         aot: Bool? = true,
         aotVersion: Int? = nil,
         packABIVersion: Int? = nil,
         registrationSymbol: String? = nil,
         saveNamespace: String? = nil,
         pack: GameFileInfo? = nil,
         rom: GameFileInfo? = nil,
         dlc: [GameDLCInfo]? = nil,
         update: GameUpdateInfo? = nil,
         cover: String? = nil,
         launcherVersion: String? = nil,
         pushedAt: String? = nil,
         notes: String? = nil) {
        self.schemaVersion = schemaVersion
        self.titleID = titleID
        self.displayName = displayName
        self.productCode = productCode
        self.displayNames = displayNames
        self.publisher = publisher
        self.region = region
        self.aot = aot
        self.aotVersion = aotVersion
        self.packABIVersion = packABIVersion
        self.registrationSymbol = registrationSymbol
        self.saveNamespace = saveNamespace
        self.pack = pack
        self.rom = rom
        self.dlc = dlc
        self.update = update
        self.cover = cover
        self.launcherVersion = launcherVersion
        self.pushedAt = pushedAt
        self.notes = notes
    }

    /// Reads and decodes a manifest. Throws with a user-facing description when
    /// the file cannot be read or is not valid schema-1 JSON.
    static func load(from url: URL, maxBytes: Int = 1 << 20) throws -> GameInfo {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize, size > maxBytes {
            throw GameInfoError.unreadable(
                L10n.format("the manifest is %ld bytes (limit %ld)", size, maxBytes)
            )
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw GameInfoError.unreadable(error.localizedDescription)
        }
        do {
            return try JSONDecoder().decode(GameInfo.self, from: data)
        } catch {
            throw GameInfoError.unreadable(error.localizedDescription)
        }
    }

    /// Trimmed display name as the launcher wrote it, nil when empty.
    var trimmedDisplayName: String? { Self.trimmed(displayName) }

    /// Trimmed publisher, nil when the launcher did not record one.
    var trimmedPublisher: String? { Self.trimmed(publisher) }

    /// Trimmed region codes, nil when the launcher did not record any.
    var regionCodes: String? { Self.trimmed(region) }

    /// Title to show on the library card. The SMDH name for the app's own
    /// language wins (the launcher records every language), then English, then
    /// the launcher's displayName; the catalog name is the caller's fallback.
    func preferredDisplayName(languageTag: String? = L10n.currentLanguage.rawValue) -> String? {
        let language = Self.normalizeLanguage(languageTag)
        let preferred = language == "en" ? ["en"] : [language, "en"]
        for key in preferred {
            if let name = Self.trimmed(displayNames?[key]) { return name }
        }
        return trimmedDisplayName
    }

    /// The languages the app ships: Japanese, Simplified Chinese or English.
    static func normalizeLanguage(_ tag: String?) -> String {
        guard let raw = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "en"
        }
        let normalized = raw.replacingOccurrences(of: "_", with: "-").lowercased()
        if normalized.hasPrefix("ja") { return "ja" }
        guard normalized.hasPrefix("zh") else { return "en" }
        if normalized.contains("hant") || normalized.contains("-tw")
            || normalized.contains("-hk") || normalized.contains("-mo") {
            return "en"
        }
        return "zh-Hans"
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Why GameInfo.json could not be used; the message is user-facing.
enum GameInfoError: LocalizedError {
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let detail): return detail
        }
    }
}
