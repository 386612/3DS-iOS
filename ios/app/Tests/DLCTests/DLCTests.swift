//
//  DLCTests.swift
//  DLC unit tests (swiftc on the macOS VM; no simulator, no app target)
//
//  Covers the DLC model the iOS app uses (0.4.1 DLC3):
//    - the CIA/TMD metadata reader against synthetic decrypted fixtures;
//    - the dlc/ folder discovery, including old manifests without "dlc";
//    - the launch planner that calls zk_set_dlc_paths() through the mock bridge;
//    - the zk_dlc_status() parser, using the exact line formats documented in
//      ios/zakuro-ios/docs/dlc.md.
//  Every fixture is synthetic: no commercial game data, ROM or key is used or
//  committed.
//

import Foundation

// MARK: - Helpers

func installedDLC(path: String,
                  metadata: DLCFileMetadata? = nil,
                  problems: [DLCFileProblem] = [],
                  record: GameDLCInfo? = nil,
                  bytes: UInt64 = 4096) -> InstalledDLC {
    let url = URL(fileURLWithPath: path)
    return InstalledDLC(url: url,
                        fileName: url.lastPathComponent,
                        bytes: bytes,
                        metadata: metadata,
                        problems: problems,
                        record: record)
}

func sampleMetadata(titleID: UInt64 = DLCFixtures.dlcTitleID,
                    version: UInt16 = 1056,
                    indexes: [UInt16] = [0]) -> DLCFileMetadata {
    DLCFileMetadata(titleID: titleID,
                    version: version,
                    contentIndexes: indexes,
                    contentRecordCount: indexes.count,
                    encrypted: false,
                    bytes: 8192,
                    contentBytes: 4096)
}

func inspectFixture(_ data: Data,
                    baseTitleID: String? = DLCFixtures.baseTitleID) throws -> DLCFileInspection {
    let root = try DLCFixtures.temporaryDirectory("inspect")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("dlc.cia")
    try data.write(to: url)
    return DLCCIAReader.inspect(url, baseTitleID: baseTitleID)
}

func hasProblem(_ inspection: DLCFileInspection, _ kind: String) -> Bool {
    inspection.problems.contains { problem in
        switch problem {
        case .unreadable(_): return kind == "unreadable"
        case .notCIA: return kind == "notCIA"
        case .truncated(_): return kind == "truncated"
        case .empty: return kind == "empty"
        case .notDLC(_): return kind == "notDLC"
        case .encrypted: return kind == "encrypted"
        case .otherGame(_, _): return kind == "otherGame"
        case .noHeldContents(_, _): return kind == "noHeldContents"
        }
    }
}

// MARK: - Title helpers

func runTitleHelperTests() {
    tests.test("version names use the runtime's vMAJOR.MINOR.PATCH") {
        tests.expectEqual(DLCVersion.name(1056), "1.1.0")
        tests.expectEqual(DLCVersion.name(0), "0.0.0")
        tests.expectEqual(DLCVersion.name(1024), "1.0.0")
        tests.expectEqual(DLCVersion.label(1056), "v1.1.0")
        tests.expectEqual(DLCVersion.name(0xFFFF), "63.31.31")
    }

    tests.test("title ids parse, canonicalize and classify") {
        tests.expectEqual(DLCTitleID.canonical("0004008c00055d00"), "0004008C00055D00")
        tests.expectEqual(DLCTitleID.canonical("0x0004008C00055D00"), "0004008C00055D00")
        tests.expectNil(DLCTitleID.canonical("0004008C00055D0"))
        tests.expectNil(DLCTitleID.canonical(""))
        tests.expect(DLCTitleID.isDLC(DLCFixtures.dlcTitleID), "0004008C is a DLC title")
        tests.expect(!DLCTitleID.isDLC(DLCFixtures.baseGameTitle), "a base game is not DLC")
        tests.expectEqual(DLCTitleID.lowHalf(DLCFixtures.dlcTitleID), "00055D00")
        tests.expectEqual(DLCTitleID.baseTitleID(for: DLCFixtures.dlcTitleID) ?? 0,
                          DLCFixtures.baseGameTitle)
        tests.expectEqual(DLCTitleID.baseTitleID(for: DLCFixtures.updateTitle) ?? 0,
                          DLCFixtures.baseGameTitle)
        tests.expectNil(DLCTitleID.baseTitleID(for: 0x0004_008C_0000_0000 & 0xFFFF_FFFF),
                        "a malformed id is not a title family")
    }
}

// MARK: - CIA/TMD reader

func runCIAReaderTests() {
    tests.test("a decrypted DLC CIA reads title, version and contents") {
        let inspection = try? inspectFixture(DLCFixtures.cia())
        guard let inspection = tests.expectNotNil(inspection) else { return }
        tests.expect(inspection.isUsable, "a valid DLC fixture is usable")
        tests.expect(inspection.problems.isEmpty, "no problems")
        let metadata = tests.expectNotNil(inspection.metadata)
        tests.expectEqual(metadata?.titleIDText ?? "", DLCFixtures.dlcTitleIDText)
        tests.expectEqual(metadata?.versionText ?? "", "v1.1.0")
        tests.expectEqual(metadata?.contentIndexes ?? [], [0])
        tests.expectEqual(metadata?.contentRecordCount ?? -1, 1)
        tests.expect(metadata?.encrypted == false, "decrypted content")
        tests.expect(metadata?.isDLC == true, "the prefix is a DLC title")
        tests.expect((metadata?.bytes ?? 0) > 0, "the file size is recorded")
    }

    tests.test("sparse content indexes are read in TMD order") {
        let inspection = try? inspectFixture(DLCFixtures.cia(contentIndexes: [0, 3, 7],
                                                             contentRecordCount: 8))
        guard let metadata = inspection?.metadata else {
            tests.fail("expected metadata")
            return
        }
        tests.expectEqual(metadata.contentIndexes, [0, 3, 7])
        tests.expectEqual(metadata.contentRecordCount, 8)
        tests.expect(inspection?.problems.isEmpty == true, "no problems for sparse indexes")
    }

    tests.test("an encrypted content is refused with the encrypted reason") {
        let inspection = try? inspectFixture(DLCFixtures.cia(encryptedIndexes: [0]))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(!inspection.isUsable, "an encrypted DLC is not usable")
        tests.expect(hasProblem(inspection, "encrypted"), "the encrypted problem is reported")
        tests.expectEqual(inspection.metadata?.encrypted ?? false, true)
    }

    tests.test("a base game CIA offered as DLC is not DLC") {
        let inspection = try? inspectFixture(DLCFixtures.cia(titleID: DLCFixtures.baseGameTitle))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "notDLC"), "the notDLC problem is reported")
        tests.expect(!hasProblem(inspection, "otherGame"),
                     "the low half matches the base game, so only the prefix is wrong")
    }

    tests.test("an update CIA offered as DLC is not DLC") {
        let inspection = try? inspectFixture(DLCFixtures.cia(titleID: DLCFixtures.updateTitle))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "notDLC"), "the notDLC problem is reported")
    }

    tests.test("another game's DLC is refused by the low 32 bits") {
        let inspection = try? inspectFixture(DLCFixtures.cia(titleID: DLCFixtures.otherDLC))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "otherGame"), "the otherGame problem is reported")
        tests.expect(!hasProblem(inspection, "notDLC"), "it is a DLC title, just another game's")
    }

    tests.test("a DLC whose bitmap selects no content is incomplete") {
        let inspection = try? inspectFixture(DLCFixtures.cia(contentIndexes: [],
                                                             contentRecordCount: 2))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "noHeldContents"), "the incomplete problem is reported")
        tests.expectEqual(inspection.metadata?.contentIndexes ?? [0], [], "no held contents")
    }

    tests.test("a TMD with no content records is empty") {
        let inspection = try? inspectFixture(DLCFixtures.cia(contentIndexes: [],
                                                             contentRecordCount: 0))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "empty"), "the empty problem is reported")
    }

    tests.test("a non-CIA file is refused") {
        let data = Data(repeating: 0x41, count: 0x2000)
        let inspection = try? inspectFixture(data)
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "notCIA"), "the notCIA problem is reported")
        tests.expectNil(inspection.metadata)
    }

    tests.test("a truncated CIA header is refused") {
        let inspection = try? inspectFixture(DLCFixtures.cia().prefix(0x10))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "truncated"), "the truncated problem is reported")
    }

    tests.test("an unknown TMD signature type is refused") {
        let inspection = try? inspectFixture(DLCFixtures.cia(signatureType: 0x0000_0066))
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "truncated"), "the malformed TMD is reported")
    }

    tests.test("an empty file is refused") {
        let inspection = try? inspectFixture(Data())
        guard let inspection = inspection else {
            tests.fail("expected an inspection")
            return
        }
        tests.expect(hasProblem(inspection, "empty"), "the empty problem is reported")
    }

    tests.test("the base title id is optional for a standalone read") {
        let inspection = try? inspectFixture(DLCFixtures.cia(), baseTitleID: nil)
        tests.expect(inspection?.metadata != nil, "the file is read without a base game")
        tests.expect(inspection?.problems.isEmpty == true, "no low-half check without a base game")
    }
}

// MARK: - Discovery

func runDiscoveryTests() {
    tests.test("an absent dlc folder is an empty list") {
        guard let game = try? DLCFixtures.makeGameFolder() else {
            tests.fail("could not make a game folder")
            return
        }
        defer { try? FileManager.default.removeItem(at: game) }
        let files = DLCDiscovery.scan(gameDirectory: game,
                                      baseTitleID: DLCFixtures.baseTitleID,
                                      records: nil)
        tests.expectEqual(files, [])
    }

    tests.test("discovery lists only .cia files, sorted, and skips hidden ones") {
        guard let game = try? DLCFixtures.makeGameFolder(
            dlcFiles: [
                (name: "b.cia", data: DLCFixtures.cia(titleID: DLCFixtures.dlcTitleID)),
                (name: "a.CIA", data: DLCFixtures.cia(titleID: DLCFixtures.dlcTitleID)),
                (name: "notes.txt", data: Data("not dlc".utf8)),
                (name: ".hidden.cia", data: DLCFixtures.cia(titleID: DLCFixtures.dlcTitleID)),
            ]
        ) else {
            tests.fail("could not make a game folder")
            return
        }
        defer { try? FileManager.default.removeItem(at: game) }
        let files = DLCDiscovery.scan(gameDirectory: game,
                                      baseTitleID: DLCFixtures.baseTitleID,
                                      records: nil)
        tests.expectEqual(files.map(\.fileName), ["a.CIA", "b.cia"])
        tests.expectEqual(files.filter { $0.isUsable }.count, 2)
    }

    tests.test("discovery merges the launcher's GameInfo.json records by file name") {
        let record = GameDLCInfo(file: "b.cia",
                                 titleID: DLCFixtures.dlcTitleIDText,
                                 version: 1056,
                                 size: 999,
                                 sha256: String(repeating: "a", count: 64),
                                 contentCount: 1)
        guard let game = try? DLCFixtures.makeGameFolder(
            dlcFiles: [(name: "b.cia", data: DLCFixtures.cia())]
        ) else {
            tests.fail("could not make a game folder")
            return
        }
        defer { try? FileManager.default.removeItem(at: game) }
        let files = DLCDiscovery.scan(gameDirectory: game,
                                      baseTitleID: DLCFixtures.baseTitleID,
                                      records: [record])
        tests.expectEqual(files.first?.record?.titleID ?? "", DLCFixtures.dlcTitleIDText)
        tests.expectEqual(files.first?.record?.contentCount ?? 0, 1)
        tests.expectEqual(files.first?.versionText ?? "", "v1.1.0")
    }

    tests.test("discovery falls back to a relative GameInfo record path") {
        let record = GameDLCInfo(file: "dlc/one.cia", titleID: DLCFixtures.dlcTitleIDText)
        let match = DLCDiscovery.record(for: "one.cia", in: [record])
        tests.expectEqual(match?.titleID ?? "", DLCFixtures.dlcTitleIDText)
        tests.expectNil(DLCDiscovery.record(for: "two.cia", in: [record]))
    }

    tests.test("discovery refuses a symlink that leaves the dlc folder") {
        guard let game = try? DLCFixtures.makeGameFolder(
            dlcFiles: [(name: "real.cia", data: DLCFixtures.cia())]
        ) else {
            tests.fail("could not make a game folder")
            return
        }
        defer { try? FileManager.default.removeItem(at: game) }
        let outside = try? DLCFixtures.temporaryDirectory("outside")
        guard let outside else {
            tests.fail("could not make the outside folder")
            return
        }
        defer { try? FileManager.default.removeItem(at: outside) }
        let target = outside.appendingPathComponent("other.cia")
        try? DLCFixtures.cia(titleID: DLCFixtures.otherDLC).write(to: target)
        let link = game.appendingPathComponent("dlc/link.cia")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let files = DLCDiscovery.scan(gameDirectory: game,
                                      baseTitleID: DLCFixtures.baseTitleID,
                                      records: nil)
        tests.expectEqual(files.map(\.fileName), ["real.cia"],
                          "a symlink outside dlc/ is not trusted")
    }

    tests.test("discovery keeps an encrypted file as a problem entry") {
        guard let game = try? DLCFixtures.makeGameFolder(
            dlcFiles: [(name: "encrypted.cia", data: DLCFixtures.cia(encryptedIndexes: [0]))]
        ) else {
            tests.fail("could not make a game folder")
            return
        }
        defer { try? FileManager.default.removeItem(at: game) }
        let files = DLCDiscovery.scan(gameDirectory: game,
                                      baseTitleID: DLCFixtures.baseTitleID,
                                      records: nil)
        tests.expectEqual(files.count, 1)
        tests.expect(files.first?.isUsable == false, "the encrypted file is not usable")
        tests.expect(files.first?.problems.contains(.encrypted) == true, "the reason is kept")
        tests.expectEqual(files.first?.displayTitle ?? "", DLCFixtures.dlcTitleIDText)
    }
}

// MARK: - GameInfo.json compatibility

func runGameInfoTests() {
    tests.test("an older GameInfo.json without dlc decodes with no DLC") {
        let json = """
        {"schemaVersion":1,"titleID":"0004000000055D00","displayName":"Example Game","rom":{"file":"GameRom.cci","size":10}}
        """
        guard let info = try? JSONDecoder().decode(GameInfo.self, from: Data(json.utf8)) else {
            tests.fail("an old manifest must still decode")
            return
        }
        tests.expectNil(info.dlc, "no dlc field means no DLC records")
        tests.expectEqual(info.displayName ?? "", "Example Game")
    }

    tests.test("a 0.4.1 GameInfo.json dlc list decodes") {
        let json = """
        {"schemaVersion":1,"titleID":"0004000000055D00","dlc":[{"file":"0004008C00055D00.cia","titleID":"0004008C00055D00","version":1056,"size":1234,"sha256":"\(String(repeating: "b", count: 64))","contentCount":2}]}
        """
        guard let info = try? JSONDecoder().decode(GameInfo.self, from: Data(json.utf8)) else {
            tests.fail("a 0.4.1 manifest must decode")
            return
        }
        let record = tests.expectNotNil(info.dlc?.first)
        tests.expectEqual(record?.file ?? "", "0004008C00055D00.cia")
        tests.expectEqual(record?.normalizedTitleID ?? "", DLCFixtures.dlcTitleIDText)
        tests.expectEqual(record?.versionLabel ?? "", "v1.1.0")
        tests.expectEqual(record?.contentCount ?? 0, 2)
        tests.expectEqual(record?.size ?? 0, 1234)
    }

    tests.test("an unreadable DLC file still shows the launcher's recorded facts") {
        let record = GameDLCInfo(file: "x.cia",
                                 titleID: "0004008C00055D00",
                                 version: 1056,
                                 size: 4096,
                                 contentCount: 3)
        let file = installedDLC(path: "/tmp/x.cia",
                                metadata: nil,
                                problems: [.unreadable("unreadable")],
                                record: record)
        tests.expectEqual(file.displayTitle, DLCFixtures.dlcTitleIDText)
        tests.expectEqual(file.versionText ?? "", "v1.1.0")
        tests.expectEqual(file.contentCountText ?? 0, 3)
        tests.expectEqual(file.titleIDText ?? "", DLCFixtures.dlcTitleIDText)
        tests.expect(!file.isUsable, "a file with a problem is not usable")
    }
}

// MARK: - Launch planner

func runLaunchPlannerTests() {
    tests.test("a game without DLC clears the runtime setting") {
        let bridge = MockDLCBridge()
        let plan = DLCLaunchPlanner.apply(files: [], bridge: bridge)
        tests.expectEqual(bridge.setCalls, [[]])
        tests.expectEqual(plan.paths, [])
        tests.expectNil(plan.warning)
    }

    tests.test("the launch passes every file path in discovery order") {
        let bridge = MockDLCBridge()
        let first = installedDLC(path: "/tmp/a.cia", metadata: sampleMetadata())
        let second = installedDLC(path: "/tmp/b.cia", metadata: sampleMetadata())
        let plan = DLCLaunchPlanner.apply(files: [first, second], bridge: bridge)
        tests.expectEqual(plan.paths, ["/tmp/a.cia", "/tmp/b.cia"])
        tests.expectEqual(bridge.setCalls.count, 1)
        tests.expectEqual(bridge.setCalls.first ?? [], ["/tmp/a.cia", "/tmp/b.cia"])
        tests.expectNil(plan.warning)
    }

    tests.test("more than 64 DLC files are capped with a warning") {
        let bridge = MockDLCBridge()
        let files = (0..<70).map { index in
            installedDLC(path: "/tmp/\(index).cia", metadata: sampleMetadata())
        }
        let plan = DLCLaunchPlanner.apply(files: files, bridge: bridge)
        tests.expectEqual(plan.paths.count, DLCContract.maxFiles)
        tests.expectEqual(bridge.setCalls.first?.count ?? 0, DLCContract.maxFiles)
        _ = tests.expectNotNil(plan.warning, "the cap is explained to the user")
    }

    tests.test("a failed setter is followed by a clear") {
        let bridge = MockDLCBridge()
        bridge.failure = "bad path"
        let plan = DLCLaunchPlanner.apply(files: [installedDLC(path: "/tmp/a.cia")],
                                          bridge: bridge)
        tests.expectEqual(bridge.setCalls.count, 2)
        tests.expectEqual(bridge.setCalls.last ?? ["not empty"], [])
        tests.expectEqual(plan.paths, [])
        _ = tests.expectNotNil(plan.warning)
    }

    tests.test("a failed clear is named in the warning") {
        let bridge = FailingThenFailingBridge()
        let plan = DLCLaunchPlanner.apply(files: [installedDLC(path: "/tmp/a.cia")],
                                          bridge: bridge)
        _ = tests.expectNotNil(plan.warning)
        tests.expect(plan.warning?.isEmpty == false, "the warning is not empty")
    }
}

/// Fails both the set and the clear, so the warning mentions both errors.
final class FailingThenFailingBridge: DLCBridge {
    private(set) var calls = 0
    func setPaths(_ paths: [String]) -> String? {
        calls += 1
        return "failure \(calls)"
    }

    func status(for system: UnsafeMutableRawPointer?) -> String? { nil }
}

// MARK: - Runtime report

func runReportParserTests() {
    tests.test("the no-paths report is notRequested") {
        let report = DLCLoadReport.parse("no DLC: no DLC paths were set for the load that made this system")
        tests.expectEqual(report.kind, .notRequested)
        tests.expectEqual(report.attachedCount, 0)
        tests.expectEqual(report.leftOutCount, 0)
        tests.expect(report.raw.contains("no DLC paths were set"), "the raw line is kept")
    }

    tests.test("one attached DLC is parsed with its fields") {
        let path = "/var/mobile/Documents/Games/0004000000055D00/dlc/0004008C00055D00.cia"
        let raw = "1 DLC attached; 0004008C00055D00 v1.1.0 from \(path) (1 of 1 contents, indexes [0])"
        let report = DLCLoadReport.parse(raw)
        tests.expectEqual(report.kind, .loaded)
        tests.expectEqual(report.attachedCount, 1)
        let entry = tests.expectNotNil(report.attached.first)
        tests.expectEqual(entry?.titleID ?? "", "0004008C00055D00")
        tests.expectEqual(entry?.version ?? "", "v1.1.0")
        tests.expectEqual(entry?.path ?? "", path)
        tests.expectEqual(entry?.heldContents ?? 0, 1)
        tests.expectEqual(entry?.totalContents ?? 0, 1)
        tests.expectEqual(entry?.indexes ?? [], ["0"])
    }

    tests.test("two attached DLC are both parsed") {
        let raw = "2 DLC attached; 0004008C00055D00 v1.1.0 from /a/one.cia (2 of 3 contents, indexes [0,2]); 0004008C00055D01 v0.0.1 from /a/two.cia (1 of 1 contents, indexes [1])"
        let report = DLCLoadReport.parse(raw)
        tests.expectEqual(report.attachedCount, 2)
        tests.expectEqual(report.attached.last?.indexes ?? [], ["1"])
        tests.expectEqual(report.attached.first?.indexes ?? [], ["0", "2"])
    }

    tests.test("a refusal is parsed with its reason and notes") {
        let badPath = "/var/mobile/Documents/Games/0004000000055D00/dlc/encrypted.cia"
        let goodPath = "/var/mobile/Documents/Games/0004000000055D00/dlc/partial.cia"
        let raw = "no DLC attached; left out: \(badPath): the .cia is encrypted, DLC must be a decrypted CIA; note: \(goodPath): DLC 0004008C00055D00 v1.1.0 holds 1 of its 2 contents; missing indexes [1]"
        let report = DLCLoadReport.parse(raw)
        tests.expectEqual(report.kind, .noneAttached)
        tests.expectEqual(report.leftOutCount, 1)
        let refusal = tests.expectNotNil(report.leftOut.first)
        tests.expectEqual(refusal?.path ?? "", badPath)
        tests.expect(refusal?.reason.contains("encrypted") == true, "the runtime reason is kept")
        tests.expectEqual(report.notes.count, 1)
        tests.expect(report.notes.first?.contains("missing indexes") == true, "the note is kept")
    }

    tests.test("multiple refusals are separate entries") {
        let raw = "no DLC attached; left out: /a/one.cia: the .cia is encrypted; /a/two.cia: it is not DLC"
        let report = DLCLoadReport.parse(raw)
        tests.expectEqual(report.leftOutCount, 2)
        tests.expectEqual(report.leftOut.first?.path ?? "", "/a/one.cia")
        tests.expectEqual(report.leftOut.last?.path ?? "", "/a/two.cia")
    }

    tests.test("the per-file status matches attached, refused and absent files") {
        let attachedPath = "/a/attached.cia"
        let refusedPath = "/a/refused.cia"
        let raw = "1 DLC attached; 0004008C00055D00 v1.1.0 from \(attachedPath) (1 of 1 contents, indexes [0]); left out: \(refusedPath): it is DLC for another game"
        let report = DLCLoadReport.parse(raw)
        let attached = installedDLC(path: attachedPath, metadata: sampleMetadata())
        let refused = installedDLC(path: refusedPath)
        let absent = installedDLC(path: "/a/absent.cia")
        tests.expectEqual(report.status(for: attached), .loaded)
        if case .rejected(let reason) = report.status(for: refused) {
            tests.expect(reason.contains("another game"), "the refusal reason is shown")
        } else {
            tests.fail("expected a rejected status")
        }
        tests.expectEqual(report.status(for: absent), .notLoaded)
    }

    tests.test("unknown text is kept as unknown") {
        let report = DLCLoadReport.parse("DLC attached in a future format")
        tests.expectEqual(report.kind, .unknown)
        tests.expectEqual(report.raw, "DLC attached in a future format")
        tests.expectEqual(report.summary, "DLC attached in a future format")
    }

    tests.test("an empty report is unknown and does not crash") {
        let report = DLCLoadReport.parse("")
        tests.expectEqual(report.kind, .unknown)
        tests.expectEqual(report.attachedCount, 0)
        tests.expectEqual(report.leftOutCount, 0)
    }

    tests.test("summary lines are localized sentences") {
        let notRequested = DLCLoadReport.parse("no DLC: no DLC paths were set for the load that made this system")
        tests.expect(notRequested.summary.contains("No DLC"), "notRequested summary")
        let loaded = DLCLoadReport.parse("1 DLC attached; 0004008C00055D00 v1.1.0 from /a.cia (1 of 1 contents, indexes [0])")
        tests.expect(loaded.summary.contains("1 DLC"), "loaded summary")
    }
}
