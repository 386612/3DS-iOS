//
//  GameCatalog.swift
//  3ds2apple
//
//  The games this build carries AOT code for. The desktop launcher writes
//  Resources/GameCatalog.json into the signed app bundle together with one
//  Frameworks/GamePack-<TITLEID>.dylib per game; the shell reads the catalog as
//  the game list. A base shell may ship an empty (or no) catalog and then shows
//  its launcher empty state.
//
//  The game DATA is not in the bundle: the launcher pushes it into
//  Documents/Games/<TITLEID>/ after installing the build (InstalledGame.swift).
//  The catalog's "romFile" is only used by an app updated from the previous
//  self-contained build, whose ROM still sits inside the bundle; it is the
//  legacy fallback, not the launcher-first path.
//
//  Schema version 2 (this file). Version 1 catalogs still decode unchanged:
//
//  {
//    "schemaVersion": 2,
//    "autoLaunch": false,                       // optional; single-game IPA only
//    "games": [
//      { "titleID": "0004000000055E00",          // 16 upper-case hex digits
//        "displayName": "Pokémon Y",
//        "productCode": "CTR-P-EK2A",            // optional
//        "aot": true,                            // AOT code allocated for this game
//        "aotVersion": 1,                        // optional, >= 1 when aot is true
//        "packFile": "Frameworks/GamePack-0004000000055E00.dylib",  // optional
//        "packABIVersion": 1,                    // optional, default 1
//        "registrationSymbol": "zk_gamepack_register",  // optional override
//        "coverFile": "Covers/0004000000055E00.png",    // optional
//        "notes": "" }                           // optional
//    ]
//  }
//
//  - "packFile" is a path RELATIVE TO THE APP BUNDLE of the per-game AOT dylib.
//    When it is absent, the AOT code is statically linked into the app binary
//    (today's single-game IPA): that is the compatibility fallback.
//  - "romFile" (optional) is a path RELATIVE TO THE APP BUNDLE of the game data
//    (the user's decrypted ROM, e.g. "Roms/0004000000055E00.cci"). The shell
//    hands that file to the runtime, so a package that carries it needs no
//    on-device import. A package build without it cannot start; the legacy
//    Documents/roms cartridge is only used by statically linked builds.
//  - "aot": false lists a game the desktop build did not compile. It is shown
//    in the library as "No AOT" and cannot be started.
//  - "schemaVersion": 1 catalogs have no packFile, so every AOT entry is treated
//    as statically linked; that keeps every 0.1.x build working.
//  - "autoLaunch" (optional, default false) asks the shell to open the single
//    game right after the library scan. The desktop launcher writes true only
//    for an IPA exported for one game; a normal shell omits it and the home page
//    is unchanged. The shell starts at most once per process and only when the
//    pushed game data validated.
//  - "updateFile" / "updateAOT" / "updateVersion" / "updateSha256" (optional,
//    single-game IPA 0.6): the bundle-relative path of the decrypted update CIA
//    the launcher embedded (GameData/<TITLEID>/update.cia), whether the AOT
//    GamePack was compiled from that update, the update's raw console version
//    and its SHA-256. "updateAOT" true is a semantic switch: the app must load
//    that update or the AOT code cannot match (the launch gate refuses a
//    missing/unreadable/mismatched update with a clear reason). false/absent
//    means the pack is a plain base build; a bundled update is then not loaded.
//  - "dlcFiles" (optional, single-game IPA 0.6) lists the decrypted DLC CIAs
//    embedded in the app bundle: bundle-relative file path, full DLC title id
//    (0004008C + the base game's low half), raw TMD version, size and SHA-256.
//    "dlcDir" (optional) names the bundle-relative folder holding them
//    (GameData/<TITLEID>/dlc); it is only used to discover the files when the
//    list is absent. The files are read in place; DLC stays data only.
//  - These fields describe data inside the signed app, not the
//    Documents/Games push: GameInfo.json is still the push model's manifest.
//
//  A missing or unreadable GameCatalog.json is not an error: a base shell with
//  no games has an empty library, and the home page explains that games are
//  added from the desktop launcher.
//

import Foundation

/// One decrypted DLC CIA embedded in a single-game IPA, as listed by the
/// catalog's optional "dlcFiles". The file on disk is authoritative; these are
/// the records the desktop export measured, used for the cheap size check and
/// the background SHA-256 verification.
struct GameCatalogDLCFile: Codable, Hashable {
    /// Bundle-relative path, e.g. "GameData/0004000000055E00/dlc/0004008C00055E00.cia".
    let file: String
    /// Full DLC title id: 0004008C + the base game's low 32 bits.
    let titleID: String?
    /// Raw TMD title version (16-bit console version, e.g. 1056 = v1.1.0).
    let version: Int?
    /// Size in bytes.
    let bytes: UInt64?
    /// Lower-case hex SHA-256.
    let sha256: String?

    enum CodingKeys: String, CodingKey {
        case file
        case titleID
        case version
        case bytes
        case sha256
    }

    init(file: String,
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        file = try container.decodeIfPresent(String.self, forKey: .file) ?? ""
        titleID = try container.decodeIfPresent(String.self, forKey: .titleID)
        version = try container.decodeIfPresent(Int.self, forKey: .version)
        bytes = try container.decodeIfPresent(UInt64.self, forKey: .bytes)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
    }
}

/// One game this build carries AOT code for, as written by the desktop build.
struct GameCatalogGame: Codable, Hashable, Identifiable {
    /// 16 upper-case hex digits, e.g. "0004000000055E00".
    let titleID: String
    /// Name shown on the library card, e.g. "Pokémon Y".
    let displayName: String
    /// 3DS product code, e.g. "CTR-P-EK2A".
    let productCode: String?
    /// Whether the desktop build allocated AOT code for this game.
    let aot: Bool
    /// Version of the AOT artifact itself (informational, >= 1 when aot).
    let aotVersion: Int?
    /// Bundle-relative path of the per-game AOT dylib, nil when the AOT code is
    /// statically linked into the app binary (today's single-game builds).
    let packFile: String?
    /// Bundle-relative path of the game data the pack runs, e.g.
    /// "Roms/0004000000055E00.cci". nil when this build does not bundle the ROM.
    let romFile: String?
    /// Bundle-relative path of the decrypted update CIA embedded in a
    /// single-game IPA (e.g. "GameData/<TITLEID>/update.cia"). nil when the
    /// build carries no update data.
    let updateFile: String?
    /// Whether the AOT GamePack was compiled from the bundled update. true means
    /// the game cannot start unless that update is loaded (AOT identity); false
    /// means a plain base pack and the bundled update is not used.
    let updateAOT: Bool
    /// Raw console version of the bundled update (e.g. 4224).
    let updateVersion: Int?
    /// Lower-case hex SHA-256 of the bundled update CIA.
    let updateSha256: String?
    /// Decrypted DLC CIAs embedded in the app bundle (single-game IPA 0.6).
    let dlcFiles: [GameCatalogDLCFile]?
    /// Bundle-relative folder holding the bundled DLC files
    /// (e.g. "GameData/<TITLEID>/dlc").
    let dlcDir: String?
    /// ABI version of the GamePack dylib contract (AOTPackageLoader.hostABIVersion).
    let packABIVersion: Int?
    /// Optional override of the registration symbol the loader looks up.
    let registrationSymbol: String?
    /// Optional bundle-relative cover image.
    let coverFile: String?
    /// Free-form note from the build pipeline (informational).
    let notes: String?

    var id: String { titleID }

    /// Whether the catalog entry describes data inside the signed app bundle
    /// (single-game IPA 0.6): an update CIA, DLC CIAs, or both.
    var hasBundledData: Bool {
        updateFile != nil || !(dlcFiles?.isEmpty ?? true)
    }

    enum CodingKeys: String, CodingKey {
        case titleID
        case displayName
        case productCode
        case aot
        case aotVersion
        case packFile
        case romFile
        case updateFile
        case updateAOT
        case updateVersion
        case updateSha256
        case dlcFiles
        case dlcDir
        case packABIVersion
        case registrationSymbol
        case coverFile
        case notes
    }

    init(
        titleID: String,
        displayName: String,
        productCode: String? = nil,
        aot: Bool,
        aotVersion: Int? = nil,
        packFile: String? = nil,
        romFile: String? = nil,
        updateFile: String? = nil,
        updateAOT: Bool = false,
        updateVersion: Int? = nil,
        updateSha256: String? = nil,
        dlcFiles: [GameCatalogDLCFile]? = nil,
        dlcDir: String? = nil,
        packABIVersion: Int? = nil,
        registrationSymbol: String? = nil,
        coverFile: String? = nil,
        notes: String? = nil
    ) {
        self.titleID = titleID.uppercased()
        self.displayName = displayName
        self.productCode = productCode
        self.aot = aot
        self.aotVersion = aotVersion
        self.packFile = packFile
        self.romFile = romFile
        self.updateFile = updateFile
        self.updateAOT = updateAOT
        self.updateVersion = updateVersion
        self.updateSha256 = updateSha256
        self.dlcFiles = dlcFiles
        self.dlcDir = dlcDir
        self.packABIVersion = packABIVersion
        self.registrationSymbol = registrationSymbol
        self.coverFile = coverFile
        self.notes = notes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTitleID = try container.decodeIfPresent(String.self, forKey: .titleID) ?? ""
        titleID = rawTitleID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let rawName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        displayName = trimmedName.isEmpty ? titleID : trimmedName
        productCode = try container.decodeIfPresent(String.self, forKey: .productCode)
        // Version 1 wrote "aot" for every entry; a value this shell cannot see
        // means "not built", never "assume AOT".
        aot = try container.decodeIfPresent(Bool.self, forKey: .aot) ?? false
        aotVersion = try container.decodeIfPresent(Int.self, forKey: .aotVersion)
        packFile = try container.decodeIfPresent(String.self, forKey: .packFile)
        romFile = try container.decodeIfPresent(String.self, forKey: .romFile)
        // Single-game IPA 0.6 in-bundle update/DLC. Every field is optional so
        // a catalog from a 0.5.x (or base-only) build decodes unchanged.
        updateFile = try container.decodeIfPresent(String.self, forKey: .updateFile)
        updateAOT = try container.decodeIfPresent(Bool.self, forKey: .updateAOT) ?? false
        updateVersion = try container.decodeIfPresent(Int.self, forKey: .updateVersion)
        updateSha256 = try container.decodeIfPresent(String.self, forKey: .updateSha256)
        dlcFiles = try container.decodeIfPresent([GameCatalogDLCFile].self, forKey: .dlcFiles)
        dlcDir = try container.decodeIfPresent(String.self, forKey: .dlcDir)
        packABIVersion = try container.decodeIfPresent(Int.self, forKey: .packABIVersion)
        registrationSymbol = try container.decodeIfPresent(String.self, forKey: .registrationSymbol)
        coverFile = try container.decodeIfPresent(String.self, forKey: .coverFile)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
    }
}

/// The AOT game manifest of this build.
struct GameCatalog: Codable {
    /// Schema this shell understands. Version 1 catalogs decode as a version 2
    /// catalog whose entries have no packFile (static-link fallback).
    static let supportedSchemaVersion = 2

    /// Used when no catalog is bundled (a shell build with no AOT games).
    static let empty = GameCatalog(schemaVersion: GameCatalog.supportedSchemaVersion, games: [])

    let schemaVersion: Int
    /// Open the build's single game right after the library scan (single-game
    /// IPA export). Optional in the file and false for every normal shell.
    let autoLaunch: Bool
    let games: [GameCatalogGame]

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case autoLaunch
        case games
    }

    init(schemaVersion: Int = GameCatalog.supportedSchemaVersion,
         autoLaunch: Bool = false,
         games: [GameCatalogGame] = []) {
        self.schemaVersion = schemaVersion
        self.autoLaunch = autoLaunch
        self.games = games
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? Self.supportedSchemaVersion
        // An unreadable value means "do not auto launch": the flag only ever
        // makes a one-game IPA skip its one-card home page.
        autoLaunch = try container.decodeIfPresent(Bool.self, forKey: .autoLaunch) ?? false
        games = try container.decodeIfPresent([GameCatalogGame].self, forKey: .games) ?? []
    }

    // MARK: - Queries

    /// The catalog entry for a title id, nil for a game this build has no data
    /// for. Comparisons are case-insensitive and ignore surrounding spaces.
    func game(titleID: String?) -> GameCatalogGame? {
        guard let normalized = GameCatalog.normalizedTitleID(titleID) else { return nil }
        return games.first { $0.titleID == normalized }
    }

    /// Whether the manifest allocates AOT code for the title id.
    func isAOTBuilt(titleID: String?) -> Bool {
        guard let game = game(titleID: titleID) else { return false }
        return game.aot
    }

    /// The games the manifest marks as built.
    var aotGames: [GameCatalogGame] {
        games.filter { $0.aot }
    }

    // MARK: - Loading

    /// 16 upper-case hex digits, or nil when the value is not a title id.
    static func normalizedTitleID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 16, trimmed.allSatisfy({ $0.isHexDigit }) else { return nil }
        return trimmed
    }

    /// Decodes a catalog file, drops entries the shell cannot use and logs why.
    /// Throws only when the JSON itself is unreadable so the caller can fall
    /// back to an empty catalog.
    static func load(from url: URL) throws -> GameCatalog {
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(GameCatalog.self, from: data)
        return sanitized(decoded, source: url.lastPathComponent)
    }

    /// Drops invalid entries and normalizes the catalog. Keeps every valid
    /// entry, including "aot": false ones, so the library can show them as
    /// unavailable instead of silently hiding data a build intended to ship.
    private static func sanitized(_ decoded: GameCatalog, source: String) -> GameCatalog {
        if decoded.schemaVersion > supportedSchemaVersion {
            AppLog.log(
                "[3ds2apple] game catalog: %@ uses schemaVersion %ld, newer than the %ld this shell understands; decoding the fields it knows",
                source,
                decoded.schemaVersion,
                supportedSchemaVersion
            )
        } else if decoded.schemaVersion < supportedSchemaVersion {
            AppLog.log(
                "[3ds2apple] game catalog: %@ uses legacy schemaVersion %ld; AOT entries without packFile are treated as statically linked",
                source,
                decoded.schemaVersion
            )
        }

        var games: [GameCatalogGame] = []
        var seen = Set<String>()
        for game in decoded.games {
            guard normalizedTitleID(game.titleID) != nil else {
                AppLog.log(
                    "[3ds2apple] game catalog: skipping an entry with invalid titleID '%@'",
                    game.titleID
                )
                continue
            }
            guard !seen.contains(game.titleID) else {
                AppLog.log(
                    "[3ds2apple] game catalog: skipping duplicate titleID %@",
                    game.titleID
                )
                continue
            }
            seen.insert(game.titleID)

            var packFile = game.packFile?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let rawPackFile = packFile, !rawPackFile.isEmpty {
                if AOTPackageLoader.isValidRelativePath(rawPackFile) {
                    packFile = rawPackFile
                } else {
                    AppLog.log(
                        "[3ds2apple] game catalog: %@ has an invalid packFile '%@' (must be a relative path inside the app bundle); treating it as statically linked",
                        game.titleID,
                        rawPackFile
                    )
                    packFile = nil
                }
            } else {
                packFile = nil
            }

            // Same untrusted-path rule as packFile: a romFile that escapes the
            // bundle is dropped, never opened.
            var romFile = game.romFile?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let rawROMFile = romFile, !rawROMFile.isEmpty {
                if AOTPackageLoader.isValidRelativePath(rawROMFile) {
                    romFile = rawROMFile
                } else {
                    AppLog.log(
                        "[3ds2apple] game catalog: %@ has an invalid romFile '%@' (must be a relative path inside the app bundle); the game data is treated as missing",
                        game.titleID,
                        rawROMFile
                    )
                    romFile = nil
                }
            } else {
                romFile = nil
            }

            var coverFile = game.coverFile?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let rawCover = coverFile, rawCover.isEmpty || !AOTPackageLoader.isValidRelativePath(rawCover) {
                coverFile = nil
            }

            // Single-game IPA 0.6 in-bundle update/DLC: every path goes through
            // the same untrusted-input rule as packFile/romFile, and a record the
            // shell cannot trust is dropped instead of opened.
            let updateFile = sanitizedBundlePath(game.updateFile,
                                                 titleID: game.titleID,
                                                 field: "updateFile")
            var updateVersion = game.updateVersion
            if let version = updateVersion, version < 1 || version > Int(UInt16.max) {
                AppLog.log(
                    "[3ds2apple] game catalog: %@ has an invalid updateVersion %ld; ignoring it",
                    game.titleID,
                    version
                )
                updateVersion = nil
            }
            let updateSha256 = sanitizedSHA256(game.updateSha256,
                                               titleID: game.titleID,
                                               field: "updateSha256")
            if game.updateAOT && updateFile == nil {
                AppLog.log(
                    "[3ds2apple] game catalog: %@ says its AOT pack was built from an update, but it lists no usable updateFile; the launch gate will refuse this game",
                    game.titleID
                )
            }
            var dlcFiles: [GameCatalogDLCFile]? = nil
            if let records = game.dlcFiles, !records.isEmpty {
                var sanitizedRecords: [GameCatalogDLCFile] = []
                var seenDLC = Set<String>()
                for record in records {
                    guard let safe = sanitizedDLCFile(record, titleID: game.titleID) else { continue }
                    if let dlcTitleID = safe.titleID {
                        guard !seenDLC.contains(dlcTitleID) else {
                            AppLog.log(
                                "[3ds2apple] game catalog: %@ lists DLC %@ twice; keeping the first entry",
                                game.titleID,
                                dlcTitleID
                            )
                            continue
                        }
                        seenDLC.insert(dlcTitleID)
                    }
                    sanitizedRecords.append(safe)
                }
                if sanitizedRecords.count > DLCContract.maxFiles {
                    AppLog.log(
                        "[3ds2apple] game catalog: %@ lists %ld bundled DLC files; the runtime accepts %ld",
                        game.titleID,
                        sanitizedRecords.count,
                        DLCContract.maxFiles
                    )
                    sanitizedRecords = Array(sanitizedRecords.prefix(DLCContract.maxFiles))
                }
                dlcFiles = sanitizedRecords.isEmpty ? nil : sanitizedRecords
            }
            let dlcDir = sanitizedBundlePath(game.dlcDir,
                                             titleID: game.titleID,
                                             field: "dlcDir")

            games.append(GameCatalogGame(
                titleID: game.titleID,
                displayName: game.displayName,
                productCode: game.productCode,
                aot: game.aot,
                aotVersion: game.aotVersion,
                packFile: packFile,
                romFile: romFile,
                updateFile: updateFile,
                updateAOT: game.updateAOT,
                updateVersion: updateVersion,
                updateSha256: updateSha256,
                dlcFiles: dlcFiles,
                dlcDir: dlcDir,
                packABIVersion: game.packABIVersion,
                registrationSymbol: game.registrationSymbol,
                coverFile: coverFile,
                notes: game.notes
            ))
        }
        return GameCatalog(
            schemaVersion: decoded.schemaVersion,
            autoLaunch: decoded.autoLaunch,
            games: games
        )
    }

    /// The catalog shipped in the app bundle (bundle root or Resources/),
    /// written by the desktop build. Missing or unreadable means no games.
    static let bundled: GameCatalog = loadBundled()

    private static func loadBundled(bundle: Bundle = .main) -> GameCatalog {
        guard let url = bundle.url(forResource: "GameCatalog", withExtension: "json")
            ?? bundle.url(forResource: "GameCatalog", withExtension: "json", subdirectory: "Resources")
        else {
            AppLog.log(
                "[3ds2apple] game catalog: no GameCatalog.json in the app bundle (base shell with no AOT games)"
            )
            return .empty
        }
        do {
            let catalog = try load(from: url)
            AppLog.log(
                "[3ds2apple] game catalog: %@ · schemaVersion %ld · %ld game(s), %ld built%@",
                url.lastPathComponent,
                catalog.schemaVersion,
                catalog.games.count,
                catalog.aotGames.count,
                catalog.autoLaunch ? " · autoLaunch" : ""
            )
            return catalog
        } catch {
            AppLog.log(
                "[3ds2apple] game catalog: could not read GameCatalog.json: %@",
                error.localizedDescription
            )
            return .empty
        }
    }

    // MARK: - Bundled update/DLC sanitizing (single-game IPA 0.6)

    /// A trimmed bundle-relative path, or nil when the catalog value is empty or
    /// could escape the app bundle (logged, never opened).
    private static func sanitizedBundlePath(_ raw: String?,
                                            titleID: String,
                                            field: String) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard AOTPackageLoader.isValidRelativePath(trimmed) else {
            AppLog.log(
                "[3ds2apple] game catalog: %@ has an invalid %@ '%@' (must be a relative path inside the app bundle); ignoring it",
                titleID,
                field,
                trimmed
            )
            return nil
        }
        return trimmed
    }

    /// 64 lower-case hex digits, nil for anything else (logged). The value is a
    /// comparison target only, never a path or a command.
    private static func sanitizedSHA256(_ raw: String?,
                                        titleID: String,
                                        field: String) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count == 64, trimmed.allSatisfy({ $0.isHexDigit }) else {
            AppLog.log(
                "[3ds2apple] game catalog: %@ has an invalid %@ (not a 64-digit hex SHA-256); ignoring it",
                titleID,
                field
            )
            return nil
        }
        return trimmed
    }

    /// One catalog DLC record made safe: a bad path drops the entry; bad
    /// optional identity fields are dropped but the file stays listed.
    private static func sanitizedDLCFile(_ raw: GameCatalogDLCFile,
                                         titleID: String) -> GameCatalogDLCFile? {
        guard let file = sanitizedBundlePath(raw.file, titleID: titleID, field: "dlcFiles[].file") else {
            return nil
        }
        var dlcTitleID: String? = nil
        if let rawTitleID = raw.titleID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTitleID.isEmpty {
            if let normalized = normalizedTitleID(rawTitleID) {
                dlcTitleID = normalized
            } else {
                AppLog.log(
                    "[3ds2apple] game catalog: %@ has a DLC record with an invalid titleID '%@'; keeping the file without it",
                    titleID,
                    rawTitleID
                )
            }
        }
        var version: Int? = raw.version
        if let value = version, value < 0 || value > Int(UInt16.max) {
            AppLog.log(
                "[3ds2apple] game catalog: %@ has a DLC record with an invalid version %ld; keeping the file without it",
                titleID,
                value
            )
            version = nil
        }
        let bytes: UInt64? = (raw.bytes ?? 0) > 0 ? raw.bytes : nil
        let sha256 = sanitizedSHA256(raw.sha256,
                                     titleID: titleID,
                                     field: "dlcFiles[].sha256")
        return GameCatalogDLCFile(file: file,
                                  titleID: dlcTitleID,
                                  version: version,
                                  bytes: bytes,
                                  sha256: sha256)
    }
}
