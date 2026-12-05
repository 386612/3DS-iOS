//
//  InstalledGame.swift
//  3ds2apple
//
//  The on-device half of the launcher-first model. The app's AOT code (the
//  per-game GamePack dylibs) is part of the signed IPA and listed in the
//  bundle's GameCatalog.json — iOS will not dlopen an unsigned dylib copied
//  into Documents, so packs cannot be pushed. What the desktop launcher pushes
//  after installing the build is the game data:
//
//    Documents/Games/<TITLEID>/GameInfo.json   launcher manifest
//    Documents/Games/<TITLEID>/GameRom.<cci|3ds|cia>  the user's decrypted game data
//    Documents/Games/<TITLEID>/cover.png       optional
//
//  This file scans that folder and validates what the launcher pushed:
//
//  1. scan() reads GameInfo.json and checks the cheap facts: the folder name is
//     a title ID, the manifest parses and names the same title, and the game
//     data exists as a non-empty regular file inside the game folder with the
//     recorded size.
//  2. When the manifest carries an "update" record (0.6) the pushed update CIA
//     is preflighted too: recorded file name, update title id (0004000E + the
//     base game's low half), raw TMD version, size and a cheap CIA/TMD/NCCH
//     read must all match. A mismatch keeps update.cia unattached and turns the
//     game's card into a per-game error with an actionable reason; the record
//     is never silently ignored. A push from an older launcher has no record:
//     update.cia is still attached (0.5.x compatibility) and a warning is
//     logged. DLC records are checked low-cost as well, but DLC is data only: a
//     disagreeing record is a warning and never stops the base game.
//  3. verifyHashes() streams the game data and the pushed update through
//     SHA-256 in the background when the manifest recorded a hash. Until that
//     finishes the card says "Checking"; the launch path waits for the result
//     and refuses a mismatch. Hashing a 1.4 GB ROM would block the UI, hence
//     the split.
//
//  A catalog game with no Documents data shows "Data missing" (the launcher
//  rebuild/reinstall carries the AOT pack; the ROM push is the second step).
//

import CryptoKit
import Foundation

/// One reason a pushed game's data cannot be used. Shown on the library card
/// and in the launch notice.
enum GameValidationIssue: Hashable {
    /// The game folder's name is not a 16 hex digit title ID.
    case invalidFolderName(String)
    /// GameInfo.json is not in the game folder.
    case manifestMissing(String)
    /// GameInfo.json could not be read or is not valid JSON.
    case manifestUnreadable(String)
    /// The manifest schema is newer than this shell understands.
    case unsupportedSchema(version: Int, supported: Int)
    /// The manifest's title ID disagrees with the folder name.
    case titleIDMismatch(declared: String, folder: String)
    /// A path in GameInfo.json escapes the game folder.
    case unsafeFilePath(String)
    /// A recorded SHA-256 is not 64 hex digits.
    case invalidDeclaredHash(String)
    case romMissing(String)
    case romEmpty(String)
    case romNotAFile(String)
    case romSizeMismatch(expected: UInt64, actual: UInt64)
    case romHashMismatch(expected: String, actual: String)
    /// The game data could not be read while hashing it.
    case hashUnreadable(String, String)
    /// The launcher has not pushed this catalog game's data yet.
    case gameDataMissing(String)
    /// The game folder disappeared between scans.
    case folderMissing(String)
    /// GameInfo.json's "update" record cannot be trusted (bad file name, update
    /// title id, version or size/SHA-256). The detail is the localized clause
    /// list; update.cia is not attached until the data is pushed again.
    case updateRecordInvalid(String)
    /// GameInfo.json records an update CIA, but the file is missing.
    case updateFileMissing(String)
    /// The pushed update CIA failed the cheap identity check (truncated,
    /// encrypted, another title, no executable content...). The detail is
    /// technical; update.cia is not attached.
    case updateNotUsable(String)
    /// The pushed update's size does not match GameInfo.json.
    case updateSizeMismatch(expected: UInt64, actual: UInt64)
    /// The pushed update's SHA-256 does not match GameInfo.json.
    case updateHashMismatch(expected: String, actual: String)

    /// One localized sentence the UI can show.
    var localizedMessage: String {
        switch self {
        case .invalidFolderName(let folder):
            return L10n.format(
                "“%@” is not named after a 16-digit title ID. The launcher must create one folder per game named <TITLEID>.",
                folder)
        case .manifestMissing(let file):
            return L10n.format(
                "“%@” is missing from this game's data folder. Push the game data with the desktop launcher.", file)
        case .manifestUnreadable(let detail):
            return L10n.format("GameInfo.json could not be read: %@", detail)
        case .unsupportedSchema(let version, let supported):
            return L10n.format(
                "GameInfo.json uses schema version %ld, but this app understands version %ld. Update the app.",
                version, supported)
        case .titleIDMismatch(let declared, let folder):
            return L10n.format(
                "GameInfo.json says this game is %@, but its folder is named %@. Push the game data again with the launcher.",
                declared, folder)
        case .unsafeFilePath(let path):
            return L10n.format(
                "The path “%@” in GameInfo.json points outside the game's data folder. Push the game data again with the launcher.",
                path)
        case .invalidDeclaredHash(let file):
            return L10n.format(
                "GameInfo.json records an invalid SHA-256 for “%@”. Push the game data again with the launcher.", file)
        case .romMissing(let file):
            return L10n.format(
                "The game data “%@” has not been pushed into this app yet. Push the game data with the desktop launcher.", file)
        case .romEmpty(let file):
            return L10n.format("The game data “%@” is empty. Push the game data again with the desktop launcher.", file)
        case .romNotAFile(let file):
            return L10n.format("“%@” is not a file, so the game cannot be loaded.", file)
        case .romSizeMismatch(let expected, let actual):
            return L10n.format(
                "The game data is %ld bytes but GameInfo.json records %ld. Push the game data again with the launcher.",
                actual, expected)
        case .romHashMismatch(let expected, let actual):
            return L10n.format(
                "The game data's SHA-256 does not match the manifest (expected %@, got %@). Push the game data again with the launcher.",
                expected, actual)
        case .hashUnreadable(let file, let detail):
            return L10n.format("Could not read “%@” to check it: %@", file, detail)
        case .gameDataMissing(let titleID):
            return L10n.format(
                "The game data of %@ has not been pushed yet. Install the build from the desktop launcher, then let it push the game's data.",
                titleID)
        case .folderMissing(let folder):
            return L10n.format(
                "The game data folder “%@” is no longer in Documents/Games. Pull down on the library to refresh it.", folder)
        case .updateRecordInvalid(let detail):
            return L10n.format(
                "GameInfo.json's update record cannot be trusted: %@. Push the game data again with the desktop launcher.",
                detail)
        case .updateFileMissing(let file):
            return L10n.format(
                "“%@” is missing from this game's data folder. Push the game data with the desktop launcher.",
                file)
        case .updateNotUsable(let detail):
            return L10n.format(
                "The pushed update data cannot be used: %@. Push a decrypted update with the desktop launcher.",
                detail)
        case .updateSizeMismatch(let expected, let actual):
            return L10n.format(
                "The pushed update is %ld bytes but GameInfo.json records %ld. Push the game data again with the launcher.",
                actual, expected)
        case .updateHashMismatch(let expected, let actual):
            return L10n.format(
                "The pushed update's SHA-256 does not match GameInfo.json (expected %@, got %@). Push the game data again with the launcher.",
                expected, actual)
        }
    }
}

/// SHA-256 verification state of one pushed game's data.
enum GameValidationState: Hashable {
    /// The game data exists and (when recorded) its size and SHA-256 match.
    case valid
    /// The game data exists; the recorded SHA-256 is being verified.
    case checking
    /// The data cannot be used; the issues say why.
    case invalid([GameValidationIssue])

    var issues: [GameValidationIssue] {
        if case .invalid(let issues) = self { return issues }
        return []
    }

    var isValid: Bool { self == .valid }
}

/// One game's data found in Documents/Games.
struct InstalledGame: Hashable {
    /// 16 upper-case hex digits (the folder name when it is valid).
    let titleID: String
    /// The folder name exactly as it is on disk.
    let folderName: String
    /// Documents/Games/<folderName>.
    let directoryURL: URL
    /// Save-data / save-state folder name, defaults to the title ID.
    let saveNamespace: String
    /// The pushed game data, nil when missing or unsafe.
    let romURL: URL?
    let romBytes: UInt64
    /// Optional decrypted update CIA pushed beside the ROM (`update.cia`).
    let updateURL: URL?
    /// Decrypted DLC CIAs in the game's dlc/ folder (0.4.1). Empty when the
    /// launcher pushed none: the library, home page and detail pages then show
    /// no DLC at all, exactly like before 0.4.1.
    let dlc: [InstalledDLC]
    let coverURL: URL?
    /// Size and hash the manifest recorded; nil when not recorded.
    let declaredROMSize: UInt64?
    let declaredROMSHA256: String?
    /// The decoded manifest, nil when it was missing or unreadable.
    let manifest: GameInfo?
    /// The launcher's rolled-in update record (GameInfo.json "update", 0.6),
    /// nil for an older launcher or a base-only push. When present, updateURL is
    /// only set after the record and the file matched (see scanUpdate).
    let updateRecord: GameUpdateInfo?
    /// Non-fatal scan warnings: an update.cia attached without a record from an
    /// older launcher, DLC records that disagree with their files. Logged; they
    /// never block the base game.
    let warnings: [String]
    /// Scan issues plus the hash-check result.
    var validation: GameValidationState

    var issues: [GameValidationIssue] { validation.issues }
    /// The pushed update's hash to verify in the background: only recorded for
    /// an attached file (an invalid record keeps updateURL nil, and the game
    /// does not reach the hash check at all).
    var declaredUpdateSHA256: String? {
        guard updateURL != nil, let record = updateRecord else { return nil }
        return record.normalizedSHA256
    }
    var hasDeclaredHashes: Bool { declaredROMSHA256 != nil || declaredUpdateSHA256 != nil }

    /// Launcher-written title for the app's language: the SMDH `displayNames`
    /// map first, then the manifest's `displayName`. nil when the manifest is
    /// missing/unreadable (the caller then uses the catalog name).
    var localizedDisplayName: String? { manifest?.preferredDisplayName() }

    /// Publisher recorded in the pushed manifest, nil when the launcher did not
    /// record one (older launchers, ROMs without SMDH metadata).
    var publisher: String? { manifest?.trimmedPublisher }

    /// Region codes recorded in the pushed manifest, nil when unknown.
    var regionCodes: String? { manifest?.regionCodes }
    var storageBytes: UInt64 { romBytes + dlcBytes }
    var issueSummary: String { issues.map { $0.localizedMessage }.joined(separator: " ") }

    /// Total size of the DLC files on disk.
    var dlcBytes: UInt64 { dlc.reduce(0) { $0 + $1.bytes } }
    var hasDLC: Bool { !dlc.isEmpty }
    /// DLC files the runtime will accept as they are (readable, decrypted,
    /// matching the base game's low half). The runtime re-checks them at load,
    /// so this is the UI's pre-launch view.
    var usableDLC: [InstalledDLC] { dlc.filter { $0.isUsable } }

    /// Stable key for the background-verification cache: any push that
    /// replaces the data (new path, size or recorded hash) gets a new key.
    /// The pushed update's path/record is part of it, so a re-push with a new
    /// update re-runs the SHA-256 check.
    var verificationFingerprint: String {
        var parts: [String] = [
            titleID,
            folderName,
            directoryURL.path,
            romURL?.path ?? "-",
            String(romBytes),
            declaredROMSHA256 ?? "-",
            declaredROMSize.map(String.init) ?? "-",
        ]
        parts.append(updateURL?.path ?? "-")
        parts.append(updateRecord?.normalizedSHA256 ?? "-")
        parts.append(updateRecord?.bytesValue.map(String.init) ?? "-")
        parts.append(updateRecord?.normalizedTitleID ?? "-")
        parts.append(updateRecord?.versionValue.map(String.init) ?? "-")
        return parts.joined(separator: "|")
    }

    /// One line for the log: the non-fatal scan warnings, nil when clean.
    var warningSummary: String? { warnings.isEmpty ? nil : warnings.joined(separator: " ") }
}

/// Scans and validates Documents/Games; the only code that reads that folder.
enum DocumentsGames {
    /// The folder under Documents the desktop launcher fills with game data.
    static let folderName = "Games"

    /// Documents/Games, or the `-gamesRoot` debug override (simulator fixtures).
    static var rootURL: URL { DebugLaunch.gamesRootOverride ?? StorageInspector.gamesURL }

    struct ScanResult {
        let games: [InstalledGame]
        /// Set when Documents/Games itself cannot be read.
        let directoryProblem: String?
    }

    /// Scans every subfolder of Documents/Games. Never throws: an unreadable
    /// game becomes an entry with an invalid state so the user sees why.
    static func scan() -> ScanResult {
        let fileManager = FileManager.default
        let root = rootURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            // A fresh install has no pushed game data yet: not an error. The
            // home page explains how the launcher fills it.
            return ScanResult(games: [], directoryProblem: nil)
        }
        guard isDirectory.boolValue else {
            return ScanResult(games: [], directoryProblem: L10n.format("“%@” is not a folder.", root.path))
        }
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: root.path)
        } catch {
            return ScanResult(games: [], directoryProblem: error.localizedDescription)
        }
        var games: [InstalledGame] = []
        for name in names.sorted() {
            if name.hasPrefix(".") { continue }
            let directory = root.appendingPathComponent(name, isDirectory: true)
            var childIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: directory.path, isDirectory: &childIsDirectory),
                  childIsDirectory.boolValue else { continue }
            games.append(scanGame(folderName: name, directory: directory))
        }
        return ScanResult(games: games, directoryProblem: nil)
    }

    /// Streams one game's data (and its pushed update, when the manifest
    /// recorded that hash) through SHA-256 and compares it with the manifest.
    /// Runs on a background queue; calls completion on the main queue. Empty
    /// issues means the recorded hashes match (or none were recorded).
    static func verifyHashes(of game: InstalledGame,
                            completion: @escaping ([GameValidationIssue]) -> Void) {
        let romCheck: (url: URL, expected: String)? = {
            guard let expected = game.declaredROMSHA256, let url = game.romURL else { return nil }
            return (url, expected)
        }()
        let updateCheck: (url: URL, expected: String)? = {
            guard let expected = game.declaredUpdateSHA256, let url = game.updateURL else { return nil }
            return (url, expected)
        }()
        guard romCheck != nil || updateCheck != nil else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            var issues: [GameValidationIssue] = []
            if let check = romCheck {
                do {
                    let actual = try sha256(of: check.url)
                    if actual != check.expected {
                        issues.append(.romHashMismatch(expected: check.expected, actual: actual))
                    }
                } catch {
                    issues.append(.hashUnreadable(check.url.lastPathComponent, error.localizedDescription))
                }
            }
            if let check = updateCheck {
                do {
                    let actual = try sha256(of: check.url)
                    if actual != check.expected {
                        issues.append(.updateHashMismatch(expected: check.expected, actual: actual))
                    }
                } catch {
                    issues.append(.hashUnreadable(check.url.lastPathComponent, error.localizedDescription))
                }
            }
            let result = issues
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - Scanning

    private struct FileCheck {
        var url: URL?
        var bytes: UInt64 = 0
        var declaredSize: UInt64?
        var declaredSHA256: String?
        var issues: [GameValidationIssue] = []
    }

    private static func scanGame(folderName: String, directory: URL) -> InstalledGame {
        let fileManager = FileManager.default
        var issues: [GameValidationIssue] = []
        var warnings: [String] = []

        let normalizedFolder = GameCatalog.normalizedTitleID(folderName)
        if normalizedFolder == nil {
            issues.append(.invalidFolderName(folderName))
        }
        let titleID = normalizedFolder ?? folderName.uppercased()

        // --- GameInfo.json -------------------------------------------------
        let manifestURL = directory.appendingPathComponent(GameInfo.manifestFileName,
                                                          isDirectory: false)
        var manifest: GameInfo?
        if fileManager.fileExists(atPath: manifestURL.path) {
            do {
                manifest = try GameInfo.load(from: manifestURL)
            } catch {
                issues.append(.manifestUnreadable(error.localizedDescription))
            }
        } else {
            // The launcher writes GameInfo.json LAST, so a folder without one
            // is a partial/stale push: show it as an error, never as a game.
            issues.append(.manifestMissing(GameInfo.manifestFileName))
        }

        if let version = manifest?.schemaVersion, version > GameInfo.supportedSchemaVersion {
            issues.append(.unsupportedSchema(version: version,
                                             supported: GameInfo.supportedSchemaVersion))
        }
        if let declaredTitle = manifest?.titleID {
            if let normalizedDeclared = GameCatalog.normalizedTitleID(declaredTitle) {
                if let normalizedFolder, normalizedDeclared != normalizedFolder {
                    issues.append(.titleIDMismatch(declared: normalizedDeclared, folder: folderName))
                }
            } else {
                issues.append(.titleIDMismatch(declared: declaredTitle, folder: folderName))
            }
        }

        // --- game data (the only file the launcher pushes here) -------------
        let romRecording = manifest?.rom
        var romName = trimmed(romRecording?.file)
        if romName == nil {
            romName = GameInfo.defaultROMFileNames.first {
                fileManager.fileExists(atPath: directory.appendingPathComponent($0).path)
            } ?? GameInfo.defaultROMFileNames[0]
        }
        let rom = checkROM(romName ?? GameInfo.defaultROMFileNames[0],
                           recording: romRecording,
                           in: directory)
        issues.append(contentsOf: rom.issues)

        // --- optional update CIA (a decrypted base-game patch) ---------------
        // The launcher records the update's identity/size/hash in GameInfo.json
        // (0.6). A present record must match the file exactly: a mismatch keeps
        // update.cia unattached and turns the card into an actionable error. A
        // push from an older launcher has no record: keep the 0.5.x compatible
        // attach and log a warning (Lead decision #4).
        let updateScan = scanUpdate(directory: directory,
                                    titleID: titleID,
                                    record: manifest?.update)
        issues.append(contentsOf: updateScan.issues)
        warnings.append(contentsOf: updateScan.warnings)
        let updateURL = updateScan.url

        // --- decrypted DLC CIAs (optional, 0.4.1) --------------------------
        // Documents/Games/<TITLEID>/dlc/*.cia; the launcher may also have
        // recorded them in GameInfo.json. The files are authoritative; a
        // disagreeing record is a warning (DLC is data only) and never fails
        // the base game.
        let dlc = DLCDiscovery.scan(gameDirectory: directory,
                                    baseTitleID: titleID,
                                    records: manifest?.dlc)
        warnings.append(contentsOf: dlcRecordWarnings(for: dlc, manifest: manifest))
        for warning in warnings {
            AppLog.log("[3ds2apple] game scan: %@: %@", titleID, warning)
        }

        // --- cover (optional, display only) --------------------------------
        var coverURL: URL?
        if let coverName = trimmed(manifest?.cover), AOTPackageLoader.isValidRelativePath(coverName) {
            let base = directory.resolvingSymlinksInPath().standardizedFileURL
            let candidate = base.appendingPathComponent(coverName, isDirectory: false)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            if candidate.path.hasPrefix(base.path + "/"),
               fileManager.fileExists(atPath: candidate.path) {
                coverURL = candidate
            }
        }

        // --- save namespace ------------------------------------------------
        let rawNamespace = trimmed(manifest?.saveNamespace) ?? titleID

        let declaredROMSize = rom.declaredSize
        let declaredROMSHA256 = rom.declaredSHA256
        let declaredUpdateSHA256 = updateURL.flatMap { _ in manifest?.update?.normalizedSHA256 }
        let validation: GameValidationState
        if !issues.isEmpty {
            validation = .invalid(issues)
        } else if declaredROMSHA256 != nil || declaredUpdateSHA256 != nil {
            validation = .checking
        } else {
            validation = .valid
        }

        return InstalledGame(
            titleID: titleID,
            folderName: folderName,
            directoryURL: directory,
            saveNamespace: rawNamespace,
            romURL: rom.url,
            romBytes: rom.bytes,
            updateURL: updateURL,
            dlc: dlc,
            coverURL: coverURL,
            declaredROMSize: declaredROMSize,
            declaredROMSHA256: declaredROMSHA256,
            manifest: manifest,
            updateRecord: manifest?.update,
            warnings: warnings,
            validation: validation
        )
    }

    /// What the scan found for the pushed update CIA: the file to attach (nil
    /// when absent/rejected), launch-blocking issues and non-fatal warnings.
    private struct UpdateScan {
        var url: URL?
        var issues: [GameValidationIssue] = []
        var warnings: [String] = []
    }

    /// Validates the pushed update CIA against GameInfo.json's record (0.6).
    ///
    /// - Record present: the launcher promised a specific decrypted update. Its
    ///   file name, update title id (0004000E + the base game's low half), raw
    ///   TMD version and size are checked immediately, then the file is read
    ///   cheaply (CIA/TMD/NCCH). Any mismatch keeps update.cia unattached and
    ///   adds an issue, so the launch gate explains what to re-push instead of
    ///   letting the runtime fail its AOT check. The SHA-256 is verified later
    ///   by verifyHashes(), on the same checking -> invalid path as the ROM.
    /// - No record and no file: nothing to attach.
    /// - No record but update.cia exists: 0.5.x compatibility (Lead decision
    ///   #4): attach the file as before and record a warning (logged).
    private static func scanUpdate(directory: URL,
                                   titleID: String,
                                   record: GameUpdateInfo?) -> UpdateScan {
        var result = UpdateScan()
        let fileManager = FileManager.default
        let base = directory.resolvingSymlinksInPath().standardizedFileURL
        let candidate = base.appendingPathComponent("update.cia", isDirectory: false)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        // A symlink inside the game folder may point elsewhere on the device;
        // only a file that resolves inside the game's own folder is trusted. A
        // recorded update whose path escapes counts as missing (actionable),
        // never as a silently ignored record.
        let isInside = candidate.path.hasPrefix(base.path + "/")
        let values = isInside
            ? try? candidate.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            : nil
        let exists = isInside
            && fileManager.fileExists(atPath: candidate.path)
            && values?.isRegularFile == true
        let fileBytes = exists ? UInt64(max(values?.fileSize ?? 0, 0)) : nil

        guard let record else {
            if exists {
                result.url = candidate
                result.warnings.append(
                    "update.cia is attached without a GameInfo.json update record (push from an older launcher); it is passed to the runtime unverified")
            }
            return result
        }

        // A record is a promise: never silently fall back to an unverified attach.
        let problems = record.recordProblems(baseTitleID: titleID)
        guard problems.isEmpty,
              let recordBytes = record.bytesValue,
              let recordVersion = record.versionValue else {
            let detail = problems.isEmpty
                ? "its update record is incomplete"
                : problems.map { $0.localizedMessage }.joined(separator: " ")
            result.issues.append(.updateRecordInvalid(detail))
            return result
        }
        guard exists, let fileBytes else {
            result.issues.append(.updateFileMissing(record.normalizedFile ?? "update.cia"))
            return result
        }
        guard fileBytes == recordBytes else {
            result.issues.append(.updateSizeMismatch(expected: recordBytes, actual: fileBytes))
            return result
        }
        // Cheap CIA/TMD/NCCH read: title, version, decryption (NCCH NoCrypto)
        // and content 0 must all describe this game's update.
        let inspection = BundledUpdateReader.inspect(url: candidate,
                                                     baseTitleID: titleID,
                                                     expectedVersion: recordVersion)
        if let metadata = inspection.metadata,
           let recordedTitle = record.normalizedTitleID,
           metadata.titleIDText != recordedTitle {
            result.issues.append(.updateNotUsable(
                "the CIA's TMD title is \(metadata.titleIDText), GameInfo.json records \(recordedTitle)"))
            return result
        }
        guard inspection.problems.isEmpty else {
            result.issues.append(.updateNotUsable(
                inspection.problems.map { $0.logDescription }.joined(separator: "; ")))
            return result
        }
        result.url = candidate
        return result
    }

    /// Low-cost checks of the launcher's DLC records against the files on disk.
    /// DLC is data only: a disagreement is a warning and never fails the base
    /// game (the files stay authoritative, exactly like 0.4.1).
    private static func dlcRecordWarnings(for files: [InstalledDLC],
                                          manifest: GameInfo?) -> [String] {
        guard let records = manifest?.dlc, !records.isEmpty else { return [] }
        var warnings: [String] = []
        for file in files {
            guard let record = file.record else { continue }
            if let recordedSize = record.size, recordedSize > 0, recordedSize != file.bytes {
                warnings.append(
                    "GameInfo.json records \(recordedSize) bytes for DLC \(file.fileName), the file is \(file.bytes) bytes; push the game data again")
            }
            if let recordedTitle = DLCTitleID.canonical(record.titleID),
               let actualTitle = file.metadata?.titleIDText,
               recordedTitle != actualTitle {
                warnings.append(
                    "GameInfo.json records DLC \(recordedTitle) for \(file.fileName), the CIA is \(actualTitle); push the game data again")
            }
            if let rawHash = record.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawHash.isEmpty {
                let validHash = rawHash.count == 64 && rawHash.allSatisfy({ $0.isHexDigit })
                if !validHash {
                    warnings.append(
                        "GameInfo.json records an invalid SHA-256 for DLC \(file.fileName)")
                }
            }
        }
        return warnings
    }

    /// Validates the pushed game data file and returns its facts.
    private static func checkROM(_ rawName: String,
                                 recording: GameFileInfo?,
                                 in directory: URL) -> FileCheck {
        var result = FileCheck()
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AOTPackageLoader.isValidRelativePath(name) else {
            result.issues.append(.unsafeFilePath(name))
            return result
        }
        let fileManager = FileManager.default
        let base = directory.resolvingSymlinksInPath().standardizedFileURL
        let url = base.appendingPathComponent(name, isDirectory: false)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        // A symlink inside the game folder may point elsewhere on the device;
        // only files that resolve inside the game's own folder are trusted.
        guard url.path.hasPrefix(base.path + "/") else {
            result.issues.append(.unsafeFilePath(name))
            return result
        }
        guard fileManager.fileExists(atPath: url.path) else {
            result.issues.append(.romMissing(name))
            return result
        }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else {
            result.issues.append(.romNotAFile(name))
            return result
        }
        let bytes = UInt64(max(values?.fileSize ?? 0, 0))
        result.url = url
        result.bytes = bytes
        if bytes == 0 {
            result.issues.append(.romEmpty(name))
            return result
        }
        if let declared = recording?.size {
            result.declaredSize = declared
            if declared != bytes {
                result.issues.append(.romSizeMismatch(expected: declared, actual: bytes))
            }
        }
        if let rawHash = trimmed(recording?.sha256) {
            if rawHash.count == 64, rawHash.allSatisfy({ $0.isHexDigit }) {
                result.declaredSHA256 = rawHash.lowercased()
            } else {
                result.issues.append(.invalidDeclaredHash(name))
            }
        }
        return result
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Hashing

    /// Lower-case hex SHA-256 of a file, streamed in 4 MiB blocks so a 1.4 GB
    /// game data file never sits in memory.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 4 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
