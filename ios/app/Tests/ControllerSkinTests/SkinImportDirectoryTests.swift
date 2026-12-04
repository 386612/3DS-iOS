//
//  SkinImportDirectoryTests.swift
//  ControllerSkin unit tests: the Documents/Skin Imports scanner.
//

import Foundation

func runSkinImportDirectoryTests() {
    tests.test("skin import inbox scans supported regular packages") {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("skin-inbox-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let directory = SkinImportDirectory.directory(documents: root)
        try? SkinImportDirectory.ensureDirectory(directory, fileManager: fileManager)
        tests.expect(fileManager.fileExists(atPath: directory.path),
                     "the inbox directory must be created")

        for name in ["b.deltaskin", "a.manicskin", "notes.txt", ".hidden.manicskin"] {
            fileManager.createFile(atPath: directory.appendingPathComponent(name).path,
                                   contents: Data("x".utf8))
        }
        try? fileManager.createDirectory(at: directory.appendingPathComponent("folder.manicskin"),
                                         withIntermediateDirectories: true)

        let archives = SkinImportDirectory.pendingArchives(in: directory, fileManager: fileManager)
        tests.expectEqual(archives.map { $0.lastPathComponent },
                          ["a.manicskin", "b.deltaskin"])
        tests.expectEqual(SkinImportDirectory.pendingArchives(in: URL(fileURLWithPath: "/does/not/exist"),
                                                              fileManager: fileManager).count,
                          0)
    }

    tests.test("skin import inbox recognises package extensions") {
        tests.expect(SkinImportDirectory.isSupportedArchive(URL(fileURLWithPath: "/tmp/a.manicskin")), "manicskin is supported")
        tests.expect(SkinImportDirectory.isSupportedArchive(URL(fileURLWithPath: "/tmp/a.DELTASKIN")), "deltaskin is supported case-insensitively")
        tests.expect(!SkinImportDirectory.isSupportedArchive(URL(fileURLWithPath: "/tmp/a.zip")), "zip is not a skin package")
        tests.expect(!SkinImportDirectory.isSupportedArchive(URL(fileURLWithPath: "/tmp/a")), "an extensionless file is not a skin package")
        tests.expectEqual(SkinImportDirectory.directory(documents: URL(fileURLWithPath: "/docs")).path,
                          "/docs/Skin Imports")
    }
}
