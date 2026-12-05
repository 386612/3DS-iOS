//
//  BundledGameDataTests.swift
//  BundledGameData unit tests (swiftc on the macOS VM or a Linux host; no
//  simulator, no app target)
//
//  Covers the 0.6 single-game IPA in-bundle update/DLC model:
//    - the cheap update identity check (CIA/TMD/content 0 NCCH header);
//    - the bundle path rule and containment;
//    - GameCatalog decode of the new optional fields and of old catalogs;
//    - BundledGameDataReader resolution (update, DLC, dlcDir discovery);
//    - the full-file SHA-256 check and its persisted cache fingerprint;
//    - AOTUnavailableReason's bundled-update classification.
//  Every fixture is synthetic: no commercial game data, ROM or key is used or
//  committed.
//

import Foundation

// MARK: - Helpers

func inspectUpdate(_ data: Data,
                   baseTitleID: String = TestFixtures.gameTitleID,
                   expectedVersion: Int? = nil) throws -> BundledUpdateInspection {
    let root = try TestFixtures.temporaryDirectory("update-reader")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("update.cia")
    try data.write(to: url)
    return BundledUpdateReader.inspect(url: url,
                                       baseTitleID: baseTitleID,
                                       expectedVersion: expectedVersion)
}

func loadCatalog(_ json: String) throws -> GameCatalog {
    let root = try TestFixtures.temporaryDirectory("catalog")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("GameCatalog.json")
    try Data(json.utf8).write(to: url)
    return try GameCatalog.load(from: url)
}

func makeCatalogGame(updateFile: String? = nil,
                     updateAOT: Bool = false,
                     updateVersion: Int? = nil,
                     updateSha256: String? = nil,
                     dlcFiles: [GameCatalogDLCFile]? = nil,
                     dlcDir: String? = nil) -> GameCatalogGame {
    GameCatalogGame(titleID: TestFixtures.gameTitleID,
                    displayName: "Example Game",
                    aot: true,
                    packFile: "Frameworks/GamePack-\(TestFixtures.gameTitleID).dylib",
                    romFile: "Roms/\(TestFixtures.gameTitleID).cia",
                    updateFile: updateFile,
                    updateAOT: updateAOT,
                    updateVersion: updateVersion,
                    updateSha256: updateSha256,
                    dlcFiles: dlcFiles,
                    dlcDir: dlcDir)
}

// MARK: - Update reader

func runUpdateReaderTests() {
    tests.test("valid update CIA: metadata, NCCH content and no problems") {
        let data = TestFixtures.updateCIA()
        let inspection = try inspectUpdate(data)
        let metadata = tests.expectNotNil(inspection.metadata)
        tests.expectEqual(metadata?.titleID ?? 0, TestFixtures.updateTitle)
        tests.expectEqual(metadata?.version ?? 0, TestFixtures.updateVersion)
        tests.expectEqual(metadata?.contentCount ?? 0, 1)
        tests.expectEqual(metadata?.contentZeroBytes ?? 0, TestFixtures.contentZeroBytes)
        tests.expectEqual(metadata?.bytes ?? 0, UInt64(data.count))
        tests.expectEqual(TestFixtures.updateProblemKinds(inspection), [])
        tests.expect(inspection.isUsable, "a valid decrypted update must be usable")
        tests.expect(metadata?.isUpdateTitle == true, "title must classify as an update")
    }

    tests.test("encrypted content 0 (NCCH NoCrypto clear) is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(encrypted: true))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("encrypted"),
                     "expected an encrypted problem, got \(TestFixtures.updateProblemKinds(inspection))")
        tests.expect(!inspection.isUsable, "an encrypted update must not be usable")
    }

    tests.test("TMD-flagged encrypted content is refused too") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(tmdFlagsEncrypted: true))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("encrypted"),
                     "expected an encrypted problem")
    }

    tests.test("base-game title is not an update") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(titleID: TestFixtures.gameTitle))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("notUpdate"),
                     "expected notUpdate, got \(TestFixtures.updateProblemKinds(inspection))")
    }

    tests.test("an update of another game is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(titleID: TestFixtures.otherUpdateTitle))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("otherGame"),
                     "expected otherGame, got \(TestFixtures.updateProblemKinds(inspection))")
    }

    tests.test("catalog updateVersion mismatch is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(), expectedVersion: 1024)
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("versionMismatch"),
                     "expected versionMismatch")
    }

    tests.test("a non-CIA file is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(ciaHeaderSize: 0x1234))
        tests.expectEqual(TestFixtures.updateProblemKinds(inspection), ["notCIA"])
    }

    tests.test("a truncated update is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(truncateTo: 0x2100))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("truncated"),
                     "expected truncated, got \(TestFixtures.updateProblemKinds(inspection))")
    }

    tests.test("an empty update file is refused") {
        let inspection = try inspectUpdate(Data())
        tests.expectEqual(TestFixtures.updateProblemKinds(inspection), ["empty"])
    }

    tests.test("a missing update file is refused") {
        let root = try TestFixtures.temporaryDirectory("missing")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("update.cia")
        let inspection = BundledUpdateReader.inspect(url: url,
                                                     baseTitleID: TestFixtures.gameTitleID)
        tests.expectEqual(TestFixtures.updateProblemKinds(inspection), ["notRegularFile"])
        tests.expectNil(inspection.metadata)
    }

    tests.test("an update without an executable content 0 is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(selectContent: false))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("noContentZero"),
                     "expected noContentZero, got \(TestFixtures.updateProblemKinds(inspection))")
    }

    tests.test("content 0 without an NCCH header is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(ncchMagic: false))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("contentInvalid"),
                     "expected contentInvalid")
    }

    tests.test("content 0 for another program id is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(ncchProgramID: TestFixtures.gameTitle))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("contentInvalid"),
                     "expected contentInvalid")
    }

    tests.test("an unknown TMD signature type is refused") {
        let inspection = try inspectUpdate(TestFixtures.updateCIA(signatureType: 0x0099))
        tests.expect(TestFixtures.updateProblemKinds(inspection).contains("truncated"),
                     "expected truncated, got \(TestFixtures.updateProblemKinds(inspection))")
    }
}

// MARK: - Paths

func runPathTests() {
    tests.test("bundle-relative path rule rejects escapes") {
        tests.expect(BundledDataPaths.isValidRelativePath("GameData/0004000000055D00/update.cia"))
        tests.expect(!BundledDataPaths.isValidRelativePath("/GameData/update.cia"))
        tests.expect(!BundledDataPaths.isValidRelativePath("../update.cia"))
        tests.expect(!BundledDataPaths.isValidRelativePath("GameData/../update.cia"))
        tests.expect(!BundledDataPaths.isValidRelativePath("GameData//update.cia"))
        tests.expect(!BundledDataPaths.isValidRelativePath("GameData/./update.cia"))
        tests.expect(!BundledDataPaths.isValidRelativePath(""))
    }

    tests.test("resolvedURL keeps resolved files inside the bundle root") {
        let root = try TestFixtures.temporaryDirectory("resolve")
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = root.appendingPathComponent("GameData/0004000000055D00/update.cia")
        try TestFixtures.write(Data([0x01, 0x02]), to: inside)
        let resolved = BundledDataPaths.resolvedURL(
            forRelativePath: "GameData/0004000000055D00/update.cia",
            root: root)
        tests.expectNotNil(resolved, "a path inside the root must resolve")
        tests.expectNil(BundledDataPaths.resolvedURL(forRelativePath: "../escape.cia", root: root))
        tests.expectNil(BundledDataPaths.resolvedURL(forRelativePath: "/etc/hostname", root: root))

        let outside = try TestFixtures.temporaryDirectory("outside")
        defer { try? FileManager.default.removeItem(at: outside) }
        let secret = outside.appendingPathComponent("secret.txt")
        try Data([0x03]).write(to: secret)
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(atPath: link.path,
                                                   withDestinationPath: secret.path)
        tests.expectNil(BundledDataPaths.resolvedURL(forRelativePath: "link.txt", root: root),
                        "a symlink escaping the root must not resolve")
    }
}

// MARK: - Catalog decode

func runCatalogDecodeTests() {
    tests.test("a catalog without the 0.6 fields decodes unchanged") {
        let catalog = try loadCatalog("""
        {
          "schemaVersion": 2,
          "games": [
            {
              "titleID": "0004000000055D00",
              "displayName": "Example Game",
              "aot": true,
              "packFile": "Frameworks/GamePack-0004000000055D00.dylib",
              "romFile": "Roms/0004000000055D00.cia"
            }
          ]
        }
        """)
        tests.expectEqual(catalog.games.count, 1)
        let game = catalog.games[0]
        tests.expect(!game.updateAOT, "updateAOT must default to false")
        tests.expectNil(game.updateFile)
        tests.expectNil(game.updateSha256)
        tests.expectNil(game.dlcFiles)
        tests.expectNil(game.dlcDir)
        tests.expect(!game.hasBundledData)
        tests.expectEqual(game.romFile, "Roms/0004000000055D00.cia")
    }

    tests.test("the 0.6 update/DLC fields decode with their values") {
        let sha = String(repeating: "a", count: 64)
        let catalog = try loadCatalog("""
        {
          "schemaVersion": 2,
          "autoLaunch": true,
          "games": [
            {
              "titleID": "0004000000055D00",
              "displayName": "Example Game",
              "aot": true,
              "packFile": "Frameworks/GamePack-0004000000055D00.dylib",
              "romFile": "Roms/0004000000055D00.cia",
              "updateFile": "GameData/0004000000055D00/update.cia",
              "updateAOT": true,
              "updateVersion": 4224,
              "updateSha256": "\(sha)",
              "dlcDir": "GameData/0004000000055D00/dlc",
              "dlcFiles": [
                { "file": "GameData/0004000000055D00/dlc/0004008C00055D00.cia",
                  "titleID": "0004008c00055d00", "version": 0,
                  "bytes": 1024, "sha256": "\(sha)" }
              ]
            }
          ]
        }
        """)
        let game = catalog.games[0]
        tests.expect(catalog.autoLaunch, "autoLaunch must survive")
        tests.expectEqual(game.updateFile, "GameData/0004000000055D00/update.cia")
        tests.expect(game.updateAOT, "updateAOT must decode")
        tests.expectEqual(game.updateVersion ?? 0, 4224)
        tests.expectEqual(game.updateSha256, sha)
        tests.expectEqual(game.dlcDir, "GameData/0004000000055D00/dlc")
        let dlc = tests.expectNotNil(game.dlcFiles?.first)
        tests.expectEqual(dlc?.file, "GameData/0004000000055D00/dlc/0004008C00055D00.cia")
        tests.expectEqual(dlc?.titleID, "0004008C00055D00", "the title id must be upper-cased")
        tests.expectEqual(dlc?.version ?? -1, 0)
        tests.expectEqual(dlc?.bytes ?? 0, 1024)
        tests.expectEqual(dlc?.sha256, sha)
        tests.expect(game.hasBundledData, "the entry must report bundled data")
    }

    tests.test("unsafe bundle paths are dropped, never opened") {
        let catalog = try loadCatalog("""
        {
          "schemaVersion": 2,
          "games": [
            {
              "titleID": "0004000000055D00",
              "displayName": "Example Game",
              "aot": true,
              "updateFile": "../escape.cia",
              "updateAOT": true,
              "updateVersion": 4224,
              "dlcDir": "Gamedata/../../outside",
              "dlcFiles": [
                { "file": "../evil.cia", "titleID": "0004008C00055D00" }
              ]
            }
          ]
        }
        """)
        let game = catalog.games[0]
        tests.expectNil(game.updateFile, "an escaping updateFile must be dropped")
        tests.expectNil(game.dlcDir, "an escaping dlcDir must be dropped")
        tests.expectNil(game.dlcFiles, "a dlc record with an escaping path must be dropped")
        tests.expect(game.updateAOT, "the catalog's updateAOT flag itself is kept")
        tests.expect(!game.hasBundledData, "no usable bundled data is left")
    }

    tests.test("invalid hashes and versions are dropped, the files stay listed") {
        let catalog = try loadCatalog("""
        {
          "schemaVersion": 2,
          "games": [
            {
              "titleID": "0004000000055D00",
              "displayName": "Example Game",
              "aot": true,
              "updateFile": "GameData/0004000000055D00/update.cia",
              "updateVersion": 70000,
              "updateSha256": "not-a-sha",
              "dlcFiles": [
                { "file": "GameData/0004000000055D00/dlc/0004008C00055D00.cia",
                  "titleID": "0004008C00055D00", "version": -1, "bytes": 0, "sha256": "short" }
              ]
            }
          ]
        }
        """)
        let game = catalog.games[0]
        tests.expectNil(game.updateVersion, "an impossible version must be dropped")
        tests.expectNil(game.updateSha256, "an invalid SHA-256 must be dropped")
        let dlc = tests.expectNotNil(game.dlcFiles?.first)
        tests.expectEqual(dlc?.titleID, "0004008C00055D00")
        tests.expectNil(dlc?.version, "an impossible DLC version must be dropped")
        tests.expectNil(dlc?.bytes, "a zero DLC size must be dropped")
        tests.expectNil(dlc?.sha256, "an invalid DLC SHA-256 must be dropped")
    }

    tests.test("duplicate DLC title ids are de-duplicated") {
        let sha = String(repeating: "b", count: 64)
        let catalog = try loadCatalog("""
        {
          "schemaVersion": 2,
          "games": [
            {
              "titleID": "0004000000055D00",
              "displayName": "Example Game",
              "aot": true,
              "dlcFiles": [
                { "file": "GameData/0004000000055D00/dlc/a.cia", "titleID": "0004008C00055D00", "sha256": "\(sha)" },
                { "file": "GameData/0004000000055D00/dlc/b.cia", "titleID": "0004008C00055D00", "sha256": "\(sha)" }
              ]
            }
          ]
        }
        """)
        tests.expectEqual(catalog.games[0].dlcFiles?.count ?? -1, 1)
        tests.expectEqual(catalog.games[0].dlcFiles?.first?.file,
                          "GameData/0004000000055D00/dlc/a.cia",
                          "the first record must win")
    }

    tests.test("the DLC list is capped at the runtime limit") {
        let sha = String(repeating: "c", count: 64)
        var records: [String] = []
        for index in 0..<70 {
            let title = String(format: "0004008C%08X", index)
            let file = "GameData/0004000000055D00/dlc/\(title).cia"
            records.append("{\"file\": \"\(file)\", \"titleID\": \"\(title)\", \"sha256\": \"\(sha)\"}")
        }
        let json = "{\"schemaVersion\": 2, \"games\": [{\"titleID\": \"0004000000055D00\", \"displayName\": \"Example Game\", \"aot\": true, \"dlcFiles\": [\(records.joined(separator: ","))]}]}"
        let catalog = try loadCatalog(json)
        tests.expectEqual(catalog.games[0].dlcFiles?.count ?? -1, DLCContract.maxFiles)
    }

    tests.test("a schema-1 catalog still decodes") {
        let catalog = try loadCatalog("""
        {
          "schemaVersion": 1,
          "games": [
            { "titleID": "0004000000055D00", "displayName": "Example Game", "aot": true }
          ]
        }
        """)
        tests.expectEqual(catalog.games.count, 1)
        tests.expectNil(catalog.games[0].packFile)
        tests.expect(!catalog.games[0].hasBundledData)
    }
}

// MARK: - Bundled data resolution

func runBundledDataResolutionTests() {
    tests.test("a catalog entry resolves its bundled update and DLC files") {
        let root = try TestFixtures.appBundleRoot("bundled")
        defer { try? FileManager.default.removeItem(at: root) }
        let updateData = TestFixtures.updateCIA()
        let dlcData = TestFixtures.dlcCIA()
        let written = try TestFixtures.writeBundledData(
            root: root,
            update: updateData,
            dlcFiles: [("0004008C00055D00.cia", dlcData)])
        let updatePath = tests.expectNotNil(written.updatePath)
        let dlcPath = tests.expectNotNil(written.dlcPaths.first)
        let updateURL = root.appendingPathComponent(updatePath ?? "")
        let dlcURL = root.appendingPathComponent(dlcPath ?? "")
        let updateSHA = try BundledDataHash.sha256(of: updateURL)
        let dlcSHA = try BundledDataHash.sha256(of: dlcURL)
        let game = makeCatalogGame(
            updateFile: updatePath,
            updateAOT: true,
            updateVersion: Int(TestFixtures.updateVersion),
            updateSha256: updateSHA,
            dlcFiles: [GameCatalogDLCFile(file: dlcPath ?? "",
                                          titleID: "0004008C00055D00",
                                          version: 0,
                                          bytes: UInt64(dlcData.count),
                                          sha256: dlcSHA)],
            dlcDir: "GameData/\(TestFixtures.gameTitleID)/dlc")
        let bundled = tests.expectNotNil(BundledGameDataReader.load(game: game, bundleRoot: root))
        guard let bundled else { return }
        tests.expect(bundled.isPresent, "the bundled data must be present")
        let update = tests.expectNotNil(bundled.update)
        tests.expect(update?.isUsable == true, "the bundled update must pass the cheap check")
        tests.expect(update?.aot == true, "updateAOT must be carried")
        guard let update else { return }
        tests.expectEqual(update.version ?? 0, TestFixtures.updateVersion)
        tests.expectEqual(update.versionText, "v4.4.0")
        tests.expectNotNil(update.url)
        tests.expectEqual(bundled.dlc.count, 1)
        tests.expect(bundled.dlc.first?.file.isUsable == true, "the bundled DLC must be usable")
        tests.expectNotNil(bundled.dlcDirectoryURL, "the dlcDir folder must resolve")
        tests.expectEqual(bundled.verificationTargets.count, 2, "update + one DLC need a hash check")
        let updateTarget = bundled.verificationTargets.first { $0.kind == .update }
        tests.expectNil(updateTarget?.expectedBytes, "the update catalog block has no size")
    }

    tests.test("a catalog updateFile missing from the bundle is a problem") {
        let root = try TestFixtures.appBundleRoot("missing-update")
        defer { try? FileManager.default.removeItem(at: root) }
        let game = makeCatalogGame(
            updateFile: "GameData/\(TestFixtures.gameTitleID)/update.cia",
            updateAOT: true,
            updateVersion: 4224)
        let bundled = tests.expectNotNil(BundledGameDataReader.load(game: game, bundleRoot: root))
        let update = tests.expectNotNil(bundled?.update)
        tests.expect(update?.isUsable == false, "a missing update must not be usable")
        tests.expectNil(update?.url)
        tests.expect(TestFixtures.updateProblemKinds(update?.inspection ?? BundledUpdateInspection(metadata: nil, problems: []) ).contains("missing"),
                     "expected a missing problem")
    }

    tests.test("the dlcDir folder is discovered when the catalog lists no files") {
        let root = try TestFixtures.appBundleRoot("dlc-dir")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("GameData/\(TestFixtures.gameTitleID)/dlc")
        try TestFixtures.write(TestFixtures.dlcCIA(titleID: TestFixtures.dlcTitle),
                               to: folder.appendingPathComponent("0004008C00055D00.cia"))
        try TestFixtures.write(TestFixtures.dlcCIA(titleID: 0x0004_008C_0005_5D01),
                               to: folder.appendingPathComponent("0004008C00055D01.cia"))
        try TestFixtures.write(Data("notes".utf8),
                               to: folder.appendingPathComponent("notes.txt"))
        let game = makeCatalogGame(dlcDir: "GameData/\(TestFixtures.gameTitleID)/dlc")
        let bundled = tests.expectNotNil(BundledGameDataReader.load(game: game, bundleRoot: root))
        tests.expectEqual(bundled?.dlc.count ?? -1, 2, "only the two .cia files must be discovered")
        tests.expect(bundled?.update == nil, "no update is listed or discovered")
    }

    tests.test("an unsafe DLC path yields no bundled data") {
        let root = try TestFixtures.appBundleRoot("unsafe-dlc")
        defer { try? FileManager.default.removeItem(at: root) }
        let game = makeCatalogGame(dlcFiles: [GameCatalogDLCFile(file: "../evil.cia")])
        tests.expectNil(BundledGameDataReader.load(game: game, bundleRoot: root))
    }

    tests.test("only files with a catalog SHA-256 need a full-file check") {
        let root = try TestFixtures.appBundleRoot("no-hash")
        defer { try? FileManager.default.removeItem(at: root) }
        let written = try TestFixtures.writeBundledData(
            root: root,
            update: TestFixtures.updateCIA(),
            dlcFiles: [("0004008C00055D00.cia", TestFixtures.dlcCIA())])
        let game = makeCatalogGame(
            updateFile: written.updatePath,
            updateAOT: true,
            updateVersion: Int(TestFixtures.updateVersion),
            dlcFiles: [GameCatalogDLCFile(file: written.dlcPaths.first ?? "",
                                          titleID: "0004008C00055D00")])
        let bundled = tests.expectNotNil(BundledGameDataReader.load(game: game, bundleRoot: root))
        tests.expectEqual(bundled?.verificationTargets.count ?? -1, 0,
                          "nothing recorded a SHA-256, so nothing is checked")
    }
}

// MARK: - Full-file SHA-256 and cache

func runHashAndCacheTests() {
    tests.test("SHA-256 matches known answers") {
        let root = try TestFixtures.temporaryDirectory("sha")
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = root.appendingPathComponent("empty.bin")
        try Data().write(to: empty)
        tests.expectEqual(try BundledDataHash.sha256(of: empty),
                          "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let abc = root.appendingPathComponent("abc.bin")
        try Data("abc".utf8).write(to: abc)
        tests.expectEqual(try BundledDataHash.sha256(of: abc),
                          "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    tests.test("the validator records verification, mismatch and size mismatch") {
        let root = try TestFixtures.temporaryDirectory("validator")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("f.bin")
        try Data("abc".utf8).write(to: url)
        let knownSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        func target(_ sha: String, bytes: UInt64?) -> BundledDataVerificationTarget {
            BundledDataVerificationTarget(titleID: TestFixtures.gameTitleID,
                                          kind: .update,
                                          catalogPath: "GameData/\(TestFixtures.gameTitleID)/update.cia",
                                          url: url,
                                          expectedSHA256: sha,
                                          expectedBytes: bytes)
        }
        let verified = BundledDataValidator.verify(target(knownSHA, bytes: nil), appVersion: "0.6.0")
        tests.expect(verified.verified, "the matching file must verify")
        tests.expectEqual(verified.state, .verified)
        tests.expectEqual(verified.actualSHA256, knownSHA)
        tests.expectEqual(verified.actualBytes ?? 0, 3)

        let badSHA = String(repeating: "0", count: 64)
        let mismatch = BundledDataValidator.verify(target(badSHA, bytes: nil), appVersion: "0.6.0")
        tests.expect(!mismatch.verified, "a wrong SHA-256 must not verify")
        tests.expectEqual(mismatch.state, .mismatch(expected: badSHA, actual: knownSHA))
        tests.expect(mismatch.state.isProblem, "a mismatch is a problem")

        let sizeMismatch = BundledDataValidator.verify(target(knownSHA, bytes: 999), appVersion: "0.6.0")
        tests.expect(!sizeMismatch.verified, "a wrong size must not verify")

        let missingURL = root.appendingPathComponent("missing.bin")
        let unreadable = BundledDataValidator.verify(
            BundledDataVerificationTarget(titleID: TestFixtures.gameTitleID,
                                          kind: .dlc,
                                          catalogPath: "missing.cia",
                                          url: missingURL,
                                          expectedSHA256: knownSHA,
                                          expectedBytes: nil),
            appVersion: "0.6.0")
        tests.expect(!unreadable.verified)
        tests.expect(unreadable.error != nil, "a read failure must be recorded")
        tests.expect(unreadable.state.isProblem, "a read failure is a problem")
    }

    tests.test("the validation cache persists and re-checks on a new fingerprint") {
        let library = try TestFixtures.temporaryDirectory("cache-library")
        defer { try? FileManager.default.removeItem(at: library) }
        let files = try TestFixtures.temporaryDirectory("cache-files")
        defer { try? FileManager.default.removeItem(at: files) }
        let url = files.appendingPathComponent("f.bin")
        try Data("abc".utf8).write(to: url)
        let knownSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let target = BundledDataVerificationTarget(
            titleID: TestFixtures.gameTitleID,
            kind: .update,
            catalogPath: "GameData/\(TestFixtures.gameTitleID)/update.cia",
            url: url,
            expectedSHA256: knownSHA,
            expectedBytes: nil)

        let store = BundledDataValidationStore(libraryDirectory: library, appVersion: "0.6.0")
        tests.expectNil(store.save(), "an empty cache must save")
        let record = BundledDataValidator.verify(target, appVersion: "0.6.0")
        store.insert(record)
        let saveError = store.save()
        tests.expectNil(saveError, "cache save failed: \(saveError ?? "")")
        let cacheURL = library.appendingPathComponent(BundledDataContract.validationFileName)
        tests.expect(FileManager.default.fileExists(atPath: cacheURL.path),
                     "the cache file must exist at Documents/Library/bundledDataValidation.json")

        let reloaded = BundledDataValidationStore(libraryDirectory: library, appVersion: "0.6.0")
        tests.expectEqual(reloaded.state(for: target), .verified)

        let otherApp = BundledDataValidationStore(libraryDirectory: library, appVersion: "0.6.1")
        tests.expectEqual(otherApp.state(for: target), .unverified,
                          "a new app version must re-check the bundled files")
        tests.expect(otherApp.hasRecord(for: target), "the stored record itself stays cached")

        let changedCatalog = BundledDataVerificationTarget(
            titleID: target.titleID,
            kind: .update,
            catalogPath: target.catalogPath,
            url: url,
            expectedSHA256: String(repeating: "d", count: 64),
            expectedBytes: nil)
        tests.expectEqual(reloaded.state(for: changedCatalog), .unverified,
                          "a changed catalog SHA-256 must re-check")

        let mismatchTarget = BundledDataVerificationTarget(
            titleID: target.titleID,
            kind: .dlc,
            catalogPath: "GameData/\(TestFixtures.gameTitleID)/dlc/0004008C00055D00.cia",
            url: url,
            expectedSHA256: String(repeating: "e", count: 64),
            expectedBytes: nil)
        let mismatchRecord = BundledDataValidator.verify(mismatchTarget, appVersion: "0.6.0")
        store.insert(mismatchRecord)
        store.save()
        let reloadedMismatch = BundledDataValidationStore(libraryDirectory: library, appVersion: "0.6.0")
        tests.expectEqual(reloadedMismatch.state(for: mismatchTarget),
                          .mismatch(expected: String(repeating: "e", count: 64), actual: knownSHA))
    }
}

// MARK: - AOT unavailable reason

func runAOTReasonTests() {
    tests.test("bundled update failures use the update-specific notice copy") {
        let missing = AOTUnavailableReason.bundledUpdateMissing(
            "GameData/\(TestFixtures.gameTitleID)/update.cia")
        tests.expect(missing.isBundledUpdateFailure)
        tests.expect(!missing.isPackageLoadFailure)
        tests.expectEqual(missing.userNoticeTitle, L10n.tr("This game cannot be started"))
        tests.expect(missing.localizedMessage.contains("update"),
                     "the technical message must name the update data")

        let invalid = AOTUnavailableReason.bundledUpdateInvalid("the CIA is encrypted")
        tests.expect(invalid.isBundledUpdateFailure)
        tests.expect(invalid.localizedMessage.contains("encrypted"),
                     "the detail must be kept in the technical message")
        tests.expect(invalid.userNoticeMessage.contains("update data"),
                     "the short user copy must name the update data")

        tests.expect(!AOTUnavailableReason.packageInvalid("x").isBundledUpdateFailure)
        tests.expect(!AOTUnavailableReason.noAOTAllocated.isBundledUpdateFailure)
        tests.expect(!AOTUnavailableReason.noLinkedCode.isBundledUpdateFailure)
    }
}

// MARK: - GameInfo.json pushed update record

func loadGameInfo(_ json: String) throws -> GameInfo {
    let root = try TestFixtures.temporaryDirectory("gameinfo")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent(GameInfo.manifestFileName)
    try Data(json.utf8).write(to: url)
    return try GameInfo.load(from: url)
}

func runGameInfoUpdateRecordTests() {
    tests.test("a launcher GameInfo.json update block decodes (bytes, not size)") {
        let sha = String(repeating: "a", count: 64)
        let manifest = try loadGameInfo("""
        {
          "schemaVersion": 1,
          "titleID": "0004000000055D00",
          "displayName": "Example Game",
          "aot": true,
          "update": {
            "file": "update.cia",
            "titleID": "0004000E00055D00",
            "version": 4224,
            "bytes": 234567,
            "sha256": "\(sha)"
          }
        }
        """)
        let update = tests.expectNotNil(manifest.update)
        tests.expectEqual(update?.file, "update.cia")
        tests.expectEqual(update?.normalizedTitleID, "0004000E00055D00")
        tests.expectEqual(update?.versionValue ?? 0, 4224)
        tests.expectEqual(update?.bytesValue ?? 0, 234567)
        tests.expectEqual(update?.normalizedSHA256, sha)
    }

    tests.test("a GameInfo.json without an update block keeps update nil") {
        let manifest = try loadGameInfo("""
        {
          "schemaVersion": 1,
          "titleID": "0004000000055D00",
          "displayName": "Example Game",
          "rom": { "file": "GameRom.cci", "size": 1024 }
        }
        """)
        tests.expectNil(manifest.update)
    }

    tests.test("the update record normalizes its values and ignores unknown fields") {
        let manifest = try loadGameInfo("""
        {
          "schemaVersion": 1,
          "titleID": "0004000000055D00",
          "update": {
            "file": "  update.cia  ",
            "titleID": "0x0004000e00055d00",
            "version": 4224,
            "bytes": 234567,
            "sha256": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
            "futureField": true
          }
        }
        """)
        let update = tests.expectNotNil(manifest.update)
        tests.expectEqual(update?.normalizedFile, "update.cia")
        tests.expectEqual(update?.normalizedTitleID, "0004000E00055D00")
        tests.expectEqual(update?.normalizedSHA256, String(repeating: "a", count: 64))
    }

    tests.test("a complete update record for this game has no problems") {
        let record = GameUpdateInfo(file: "update.cia",
                                    titleID: "0004000E00055D00",
                                    version: 4224,
                                    bytes: 234567,
                                    sha256: String(repeating: "a", count: 64))
        tests.expectEqual(record.recordProblems(baseTitleID: TestFixtures.gameTitleID), [])
    }

    tests.test("a record without a SHA-256 is allowed (hash check is optional)") {
        let record = GameUpdateInfo(file: "update.cia",
                                    titleID: "0004000E00055D00",
                                    version: 4224,
                                    bytes: 234567)
        tests.expectEqual(record.recordProblems(baseTitleID: TestFixtures.gameTitleID), [])
    }

    tests.test("record problems: file name") {
        let missing = GameUpdateInfo(titleID: "0004000E00055D00", version: 4224, bytes: 1)
        tests.expectEqual(missing.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.fileMissing])
        let wrong = GameUpdateInfo(file: "other.cia",
                                   titleID: "0004000E00055D00",
                                   version: 4224,
                                   bytes: 1)
        tests.expectEqual(wrong.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.fileNotUpdateCIA("other.cia")])
    }

    tests.test("record problems: update title id") {
        let invalid = GameUpdateInfo(file: "update.cia", titleID: "not-a-title", version: 4224, bytes: 1)
        tests.expectEqual(invalid.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.titleIDInvalid("not-a-title")])
        let baseTitle = GameUpdateInfo(file: "update.cia",
                                       titleID: TestFixtures.gameTitleID,
                                       version: 4224,
                                       bytes: 1)
        tests.expectEqual(baseTitle.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.notUpdateTitle(TestFixtures.gameTitleID)])
        let otherGame = GameUpdateInfo(file: "update.cia",
                                       titleID: "0004000E00055E00",
                                       version: 4224,
                                       bytes: 1)
        tests.expectEqual(otherGame.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.otherGame(recordTitleID: "0004000E00055E00",
                                      baseTitleID: TestFixtures.gameTitleID)])
    }

    tests.test("record problems: version, size and hash") {
        let noVersion = GameUpdateInfo(file: "update.cia",
                                       titleID: "0004000E00055D00",
                                       bytes: 1)
        tests.expectEqual(noVersion.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.versionMissing])
        let zeroVersion = GameUpdateInfo(file: "update.cia",
                                         titleID: "0004000E00055D00",
                                         version: 0,
                                         bytes: 1)
        tests.expectEqual(zeroVersion.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.versionInvalid(0)])
        let noBytes = GameUpdateInfo(file: "update.cia",
                                     titleID: "0004000E00055D00",
                                     version: 4224)
        tests.expectEqual(noBytes.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.bytesMissing])
        let badHash = GameUpdateInfo(file: "update.cia",
                                     titleID: "0004000E00055D00",
                                     version: 4224,
                                     bytes: 1,
                                     sha256: "short")
        tests.expectEqual(badHash.recordProblems(baseTitleID: TestFixtures.gameTitleID),
                          [.sha256Invalid])
    }

    tests.test("every record problem has a localized clause") {
        let problems: [GameUpdateRecordProblem] = [
            .fileMissing,
            .fileNotUpdateCIA("x.cia"),
            .titleIDInvalid("x"),
            .notUpdateTitle("x"),
            .otherGame(recordTitleID: "a", baseTitleID: "b"),
            .versionMissing,
            .versionInvalid(0),
            .bytesMissing,
            .sha256Invalid,
        ]
        for problem in problems {
            tests.expect(!problem.localizedMessage.isEmpty,
                         "\(problem) needs a localized clause")
        }
    }
}
