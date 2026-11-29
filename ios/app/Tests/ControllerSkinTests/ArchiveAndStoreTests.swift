//
//  ArchiveAndStoreTests.swift
//  ControllerSkin unit tests (M2): hostile-archive safety and the skin store.
//

import Foundation

// MARK: - Fixtures

private let minimalPDF = Data("%PDF-1.4\n% ControllerSkin test fixture\n".utf8)
private let minimalPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [0, 0, 0, 0])

private func minimalSkinJSON(identifier: String = "com.example.minimal.3ds",
                             name: String = "Minimal",
                             gameType: String = Fixtures.gameType,
                             extraItems: [String] = []) -> String {
    let item = Fixtures.item(inputs: "[\"a\"]", x: 10, y: 10, width: 54, height: 54)
    let screens = [Fixtures.screen(x: 0, y: 64, width: 414, height: 248),
                   Fixtures.screen(x: 0, y: 312, width: 414, height: 311)]
    let orientation = Fixtures.orientation(mappingWidth: 414,
                                           mappingHeight: 896,
                                           items: [item] + extraItems,
                                           screens: screens)
    return Fixtures.skin(name: name,
                         identifier: identifier,
                         gameType: gameType,
                         iphone: Fixtures.device(edgeToEdge: Fixtures.variant(portrait: orientation)))
}

private func packageEntries(identifier: String = "com.example.minimal.3ds",
                            name: String = "Minimal",
                            gameType: String = Fixtures.gameType,
                            extraItems: [String] = [],
                            background: Data = minimalPDF) -> [TestZipEntry] {
    [
        TestZipEntry(name: "info.json",
                     data: Data(minimalSkinJSON(identifier: identifier,
                                                name: name,
                                                gameType: gameType,
                                                extraItems: extraItems).utf8)),
        TestZipEntry(name: "background.pdf", data: background)
    ]
}

private func writeArchive(_ entries: [TestZipEntry],
                             to directory: URL,
                             name: String = "skin.zip") throws -> URL {
    let url = directory.appendingPathComponent(name)
    try TestZipWriter.write(entries, to: url)
    return url
}

private func withTemporaryDirectory(_ body: (URL) throws -> Void) {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("3ds2apple-skin-tests-" + UUID().uuidString, isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
        tests.fail("could not create the test directory")
        return
    }
    defer { try? FileManager.default.removeItem(at: url) }
    do {
        try body(url)
    } catch {
        tests.fail("threw \(error)")
    }
}

private func expectArchiveFailure(_ code: SkinIssueCode,
                                  entries: [TestZipEntry],
                                  limits: SkinArchiveLimits = .standard) {
    withTemporaryDirectory { directory in
        let archive = try writeArchive(entries, to: directory)
        let staging = directory.appendingPathComponent("staging")
        do {
            _ = try SkinArchiveReader.extract(from: archive, to: staging, limits: limits)
            tests.fail("expected \(code.rawValue) but the archive was accepted")
        } catch let error as SkinImportError {
            let codes = error.issues.map { $0.code }
            tests.expect(codes.contains(code),
                         "expected \(code.rawValue), got \(codes.map { $0.rawValue })")
        } catch {
            tests.fail("unexpected error \(error)")
        }
    }
}

// MARK: - Tests

func runArchiveAndStoreTests() {
    archiveTests()
    storeTests()
}

private func archiveTests() {
    tests.test("archive: valid stored package extracts") {
        withTemporaryDirectory { directory in
            let archive = try writeArchive(packageEntries(), to: directory)
            let staging = directory.appendingPathComponent("staging")
            let contents = try SkinArchiveReader.extract(from: archive, to: staging)
            tests.expectEqual(contents.fileNames, Set(["info.json", "background.pdf"]))
            tests.expectEqual(contents.files.count, 2)
            tests.expect(contents.infoJSONData.count > 0, "expected info.json bytes")
            tests.expect(FileManager.default.fileExists(
                atPath: staging.appendingPathComponent("info.json").path), "info.json written")
            tests.expect(FileManager.default.fileExists(
                atPath: staging.appendingPathComponent("background.pdf").path), "background written")
            let report = try SkinValidator.validate(infoJSON: contents.infoJSONData,
                                                    packageFiles: contents.fileNames)
            tests.expect(report.isUsable, "extracted skin must validate")
        }
    }

    tests.test("archive: deflated entries extract") {
        withTemporaryDirectory { directory in
            let compressed = TestZipWriter.deflate(minimalPDF)
            tests.expect(compressed != nil, "deflate helper failed")
            guard let compressed = compressed else { return }
            let archive = try writeArchive([
                TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8)),
                TestZipEntry(name: "background.pdf",
                             data: minimalPDF,
                             method: 8,
                             storedPayload: compressed,
                             declaredUncompressedSize: UInt32(minimalPDF.count))
            ], to: directory)
            let staging = directory.appendingPathComponent("staging")
            let contents = try SkinArchiveReader.extract(from: archive, to: staging)
            let extracted = try Data(contentsOf: staging.appendingPathComponent("background.pdf"))
            tests.expectEqual(extracted, minimalPDF)
            tests.expectEqual(contents.files.count, 2)
        }
    }

    tests.test("archive: wrapper folder is stripped") {
        withTemporaryDirectory { directory in
            var entries = packageEntries()
            entries = entries.map { entry in
                var copy = entry
                copy.name = "ModernFS/" + entry.name
                return copy
            }
            let archive = try writeArchive(entries, to: directory)
            let contents = try SkinArchiveReader.extract(from: archive,
                                                         to: directory.appendingPathComponent("staging"))
            tests.expectEqual(contents.fileNames, Set(["info.json", "background.pdf"]))
        }
    }

    tests.test("archive: macOS junk is skipped") {
        withTemporaryDirectory { directory in
            var entries = packageEntries()
            entries.append(TestZipEntry(name: "__MACOSX/._background.pdf", data: Data([0x00])))
            entries.append(TestZipEntry(name: ".DS_Store", data: Data([0x00])))
            entries.append(TestZipEntry(name: "folder/._background.pdf", data: Data([0x00])))
            let archive = try writeArchive(entries, to: directory)
            let contents = try SkinArchiveReader.extract(from: archive,
                                                         to: directory.appendingPathComponent("staging"))
            tests.expectEqual(contents.fileNames, Set(["info.json", "background.pdf"]))
            tests.expectEqual(contents.skippedEntries.count, 3)
        }
    }

    tests.test("archive: zip-slip and absolute paths are rejected") {
        for name in ["../evil.pdf", "/etc/evil.pdf", "..\\evil.pdf", "assets/evil.pdf", "Skin/../evil.pdf"] {
            expectArchiveFailure(.unsafePath, entries: [
                TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8)),
                TestZipEntry(name: "background.pdf", data: minimalPDF),
                TestZipEntry(name: name, data: minimalPDF)
            ])
        }
    }

    tests.test("archive: duplicate names are rejected") {
        expectArchiveFailure(.unsafePath, entries: packageEntries() + [
            TestZipEntry(name: "background.pdf", data: minimalPDF)
        ])
        expectArchiveFailure(.unsafePath, entries: packageEntries() + [
            TestZipEntry(name: "BACKGROUND.pdf", data: minimalPDF)
        ])
    }

    tests.test("archive: missing or incomplete info.json is rejected") {
        expectArchiveFailure(.missingInfoJSON, entries: [
            TestZipEntry(name: "background.pdf", data: minimalPDF)
        ])
        expectArchiveFailure(.missingInfoJSON, entries: [
            TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8))
        ])
    }

    tests.test("archive: unexpected file types are rejected") {
        expectArchiveFailure(.badAssetType, entries: packageEntries() + [
            TestZipEntry(name: "manifest.json", data: Data("{}".utf8))
        ])
        expectArchiveFailure(.badAssetType, entries: packageEntries() + [
            TestZipEntry(name: "readme.md", data: Data("# hi".utf8))
        ])
    }

    tests.test("archive: magic numbers are checked") {
        expectArchiveFailure(.badAssetType, entries: [
            TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8)),
            TestZipEntry(name: "background.pdf", data: Data("not a pdf".utf8))
        ])
        expectArchiveFailure(.badAssetType, entries: [
            TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8)),
            TestZipEntry(name: "background.png", data: Data("not a png".utf8))
        ])
    }

    tests.test("archive: bad crc is rejected") {
        expectArchiveFailure(.zipDamaged, entries: [
            TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8)),
            TestZipEntry(name: "background.pdf", data: minimalPDF, declaredCRC: 0x1234_5678)
        ])
    }

    tests.test("archive: encryption and unsupported methods are rejected") {
        expectArchiveFailure(.unsupportedCompression, entries: [
            TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8)),
            TestZipEntry(name: "background.pdf", data: minimalPDF, flags: 0x0001)
        ])
        expectArchiveFailure(.unsupportedCompression, entries: [
            TestZipEntry(name: "info.json", data: Data(minimalSkinJSON().utf8)),
            TestZipEntry(name: "background.pdf", data: minimalPDF, method: 12)
        ])
    }

    tests.test("archive: limits are enforced") {
        expectArchiveFailure(.zipTooManyEntries,
                             entries: packageEntries() + [
                                TestZipEntry(name: "a.pdf", data: minimalPDF),
                                TestZipEntry(name: "b.pdf", data: minimalPDF)
                             ],
                             limits: SkinArchiveLimits(maximumEntries: 3))
        expectArchiveFailure(.zipTooLarge,
                             entries: packageEntries(),
                             limits: SkinArchiveLimits(maximumArchiveBytes: 32))
        expectArchiveFailure(.zipTooLarge,
                             entries: packageEntries(),
                             limits: SkinArchiveLimits(maximumEntryBytes: 4))
        expectArchiveFailure(.zipTooLarge,
                             entries: packageEntries(),
                             limits: SkinArchiveLimits(maximumTotalBytes: 4))
        expectArchiveFailure(.zipDamaged,
                             entries: packageEntries(),
                             limits: SkinArchiveLimits(maximumCentralDirectoryBytes: 4))
    }

    tests.test("archive: not a zip is rejected") {
        withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("noise.bin")
            try Data((0..<64).map { UInt8($0) }).write(to: url)
            do {
                _ = try SkinArchiveReader.extract(from: url,
                                                  to: directory.appendingPathComponent("staging"))
                tests.fail("random bytes accepted as a ZIP")
            } catch let error as SkinImportError {
                tests.expect(error.issues.contains { $0.code == .notZip }, "expected notZip")
            }
        }
    }

    tests.test("archive: mixed wrapper folder and root files are rejected") {
        expectArchiveFailure(.unsafePath, entries: [
            TestZipEntry(name: "Skin/info.json", data: Data(minimalSkinJSON().utf8)),
            TestZipEntry(name: "background.pdf", data: minimalPDF)
        ])
    }
}

private func storeTests() {
    tests.test("store: import installs, lists and verifies a skin") {
        withTemporaryDirectory { directory in
            let archive = try writeArchive(packageEntries(), to: directory)
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true))
            let result = try store.importSkin(from: archive,
                                              sourceFileName: "minimal.deltaskin",
                                              appVersion: "0.3.3")
            tests.expectEqual(result.replacedExisting, false)
            tests.expectEqual(result.installed.identifier, "com.example.minimal.3ds")
            tests.expectEqual(result.installed.name, "Minimal")
            tests.expectEqual(result.installed.manifest.files.count, 2)
            tests.expectEqual(result.installed.manifest.sourceFileName, "minimal.deltaskin")
            tests.expectEqual(result.installed.manifest.importAppVersion, "0.3.3")
            tests.expect(result.installed.manifest.infoSHA256.count == 64, "expected a sha256")
            tests.expect(result.installed.manifest.variants["iphone.edgeToEdge"] == ["portrait"],
                         "expected the variant record")
            tests.expect(FileManager.default.fileExists(
                atPath: result.installed.skinDirectoryURL.appendingPathComponent("info.json").path),
                "info.json on disk")
            tests.expectEqual(store.listSkins().count, 1)
            tests.expect(store.totalInstalledBytes() > 0, "expected bytes")
            tests.expectEqual(try store.verify(identifier: "com.example.minimal.3ds").isValid, true)
            tests.expectEqual(store.packageFiles(identifier: "com.example.minimal.3ds"),
                              Set(["info.json", "background.pdf"]))
            tests.expect(store.packageDirectory(identifier: "com.example.minimal.3ds") != nil,
                         "expected the package directory")
        }
    }

    tests.test("store: importing the same identifier replaces the skin") {
        withTemporaryDirectory { directory in
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true))
            let first = try writeArchive(packageEntries(name: "First"), to: directory)
            _ = try store.importSkin(from: first)
            let second = try writeArchive(packageEntries(name: "Second"), to: directory)
            let result = try store.importSkin(from: second)
            tests.expectEqual(result.replacedExisting, true)
            tests.expectEqual(store.listSkins().count, 1)
            tests.expectEqual(store.skin(identifier: "com.example.minimal.3ds")?.name, "Second")
        }
    }

    tests.test("store: delete removes the package") {
        withTemporaryDirectory { directory in
            let archive = try writeArchive(packageEntries(), to: directory)
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true))
            _ = try store.importSkin(from: archive)
            try store.deleteSkin(identifier: "com.example.minimal.3ds")
            tests.expectEqual(store.listSkins().count, 0)
            tests.expectEqual(store.skin(identifier: "com.example.minimal.3ds") == nil, true)
            tests.expectEqual(try store.verify(identifier: "com.example.minimal.3ds").isValid, false)
        }
    }

    tests.test("store: an invalid skin installs nothing") {
        withTemporaryDirectory { directory in
            let entries = packageEntries(gameType: "com.rileytestut.delta.game.ds")
            let archive = try writeArchive(entries, to: directory)
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true))
            do {
                _ = try store.importSkin(from: archive)
                tests.fail("a DS skin was accepted")
            } catch let error as SkinImportError {
                tests.expect(error.issues.contains { $0.code == .wrongGameType }, "expected wrongGameType")
            }
            tests.expectEqual(store.listSkins().count, 0)
        }
    }

    tests.test("store: quota limits are enforced") {
        withTemporaryDirectory { directory in
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true),
                                  limits: SkinStoreLimits(maximumSkins: 1))
            let first = try writeArchive(packageEntries(identifier: "com.example.one.3ds"),
                                         to: directory, name: "one.zip")
            let second = try writeArchive(packageEntries(identifier: "com.example.two.3ds"),
                                          to: directory, name: "two.zip")
            _ = try store.importSkin(from: first)
            do {
                _ = try store.importSkin(from: second)
                tests.fail("the skin quota was not enforced")
            } catch let error as SkinImportError {
                tests.expect(error.issues.contains { $0.code == .quotaExceeded }, "expected quotaExceeded")
            }
        }
        withTemporaryDirectory { directory in
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true),
                                  limits: SkinStoreLimits(maximumTotalBytes: 4))
            let archive = try writeArchive(packageEntries(), to: directory)
            do {
                _ = try store.importSkin(from: archive)
                tests.fail("the size quota was not enforced")
            } catch let error as SkinImportError {
                tests.expect(error.issues.contains { $0.code == .quotaExceeded }, "expected quotaExceeded")
            }
        }
    }

    tests.test("store: verify detects a changed info.json") {
        withTemporaryDirectory { directory in
            let archive = try writeArchive(packageEntries(), to: directory)
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true))
            let result = try store.importSkin(from: archive)
            try Data("{}".utf8).write(to: result.installed.skinDirectoryURL.appendingPathComponent("info.json"))
            let report = try store.verify(identifier: "com.example.minimal.3ds")
            tests.expectEqual(report.isValid, false)
        }
    }

    tests.test("store: unsafe identifiers never touch the filesystem") {
        withTemporaryDirectory { directory in
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true))
            tests.expect(store.skin(identifier: "../evil") == nil, "path traversal must not resolve")
            tests.expect(store.packageDirectory(identifier: "a/b") == nil, "path traversal must not resolve")
            do {
                try store.deleteSkin(identifier: "../evil")
                tests.fail("deleteSkin accepted a path traversal")
            } catch let error as SkinImportError {
                tests.expect(error.issues.contains { $0.code == .invalidIdentifier }, "expected invalidIdentifier")
            }
        }
    }

    tests.test("store: corrupt manifests are skipped by the listing") {
        withTemporaryDirectory { directory in
            let root = directory.appendingPathComponent("Skins", isDirectory: true)
            let broken = root.appendingPathComponent("com.example.broken.3ds", isDirectory: true)
            try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
            try Data("not json".utf8).write(to: broken.appendingPathComponent(SkinManifest.fileName))
            let store = SkinStore(rootDirectory: root)
            tests.expectEqual(store.listSkins().count, 0)
        }
    }

    tests.test("store: unsupported inputs are recorded in the manifest") {
        withTemporaryDirectory { directory in
            let volume = Fixtures.item(inputs: "[\"volume\"]", x: 200, y: 700, width: 30, height: 30)
            let entries = packageEntries(extraItems: [volume])
            let archive = try writeArchive(entries, to: directory)
            let store = SkinStore(rootDirectory: directory.appendingPathComponent("Skins", isDirectory: true))
            let result = try store.importSkin(from: archive)
            tests.expectEqual(result.installed.manifest.unsupportedInputs, ["volume"])
        }
    }

    tests.test("manifest: orientations reads the importer's lower-case device keys") {
        let zero = String(repeating: "0", count: 64)
        var manifest = SkinManifest(identifier: "com.example.skin.3ds",
                                    name: "Example",
                                    gameTypeIdentifier: "com.rileytestut.delta.game.3ds",
                                    sourceFileName: "Example.deltaskin",
                                    sourceSHA256: zero,
                                    sourceBytes: 1,
                                    importedAt: Date(timeIntervalSince1970: 0),
                                    importAppVersion: "0.3.3",
                                    infoSHA256: zero,
                                    variants: ["iphone.edgeToEdge": ["portrait", "landscape"]],
                                    files: [])
        tests.expectEqual(manifest.orientations(device: .iPhone, variant: .edgeToEdge),
                          ["portrait", "landscape"],
                          "the importer's lower-case key must resolve")
        tests.expect(manifest.supports(device: .iPhone, variant: .edgeToEdge,
                                       orientation: .landscape),
                     "landscape must be reported as supported")
        // Older or handwritten manifests may use the enum's own spelling.
        manifest.variants = ["iPhone.edgeToEdge": ["portrait"]]
        tests.expectEqual(manifest.orientations(device: .iPhone, variant: .edgeToEdge),
                          ["portrait"],
                          "the enum spelling must resolve too")
    }
}
