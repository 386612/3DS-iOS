//
//  TestSupport.swift
//  BundledGameData unit tests (swiftc on the macOS VM or a Linux host; no
//  simulator, no app target)
//
//  A tiny assertion harness, synthetic update/DLC CIA fixtures and the two
//  stubs the Foundation-only sources need. Every fixture is generated here from
//  scratch: the repository and the test binary never contain a commercial game,
//  a ROM, a key or a real update/DLC file. The synthetic container mirrors the
//  decrypted CIA/TMD/NCCH layout the reader and the builder's update::inspect
//  expect (builder/pack/src/update.rs, builder/pack/src/dlc.rs).
//

import Foundation

// MARK: - Harness

final class TestHarness {
    static let shared = TestHarness()

    private(set) var failures: [String] = []
    private(set) var testsRun = 0
    private var currentTest = "?"
    private var currentTestFailed = false

    func test(_ name: String, _ body: () throws -> Void) {
        currentTest = name
        currentTestFailed = false
        testsRun += 1
        do {
            try body()
        } catch {
            fail("threw \(error)")
        }
        if currentTestFailed {
            print("FAIL \(name)")
        } else {
            print("ok   \(name)")
        }
    }

    func fail(_ message: String) {
        currentTestFailed = true
        failures.append("\(currentTest): \(message)")
    }

    func expect(_ condition: Bool, _ message: @autoclosure () -> String = "") {
        if !condition { fail(message()) }
    }

    func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "") {
        if actual != expected {
            fail("expected \(expected), got \(actual) \(message)")
        }
    }

    @discardableResult
    func expectNotNil<T>(_ value: T?, _ message: String = "") -> T? {
        if value == nil { fail("expected a value \(message)") }
        return value
    }

    func expectNil<T>(_ value: T?, _ message: String = "") {
        if value != nil { fail("expected nil \(message)") }
    }

    func finish() -> Int32 {
        print("")
        if failures.isEmpty {
            print("PASS \(testsRun) tests")
            return 0
        }
        print("FAILED \(failures.count) of \(testsRun) tests:")
        for failure in failures {
            print(" - \(failure)")
        }
        return 1
    }
}

let tests = TestHarness.shared

// MARK: - Test-only stubs

/// Stand-in for the real AppLog.swift (imports UIKit and redirects the process
/// streams). The sources under test only pass format strings through it.
final class AppLog {
    static let shared = AppLog()
    private init() {}

    static func log(_ format: String, _ arguments: CVarArg...) {
        _ = String(format: format, arguments: arguments)
    }
}

/// Stand-in for AOTPackageLoader (imports Darwin/Zakuro): GameCatalog only uses
/// its path rule at decode time. Kept identical to the loader's rule so the
/// catalog tests exercise the same acceptance/refusal.
enum AOTPackageLoader {
    static func isValidRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("\\") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." { return false }
        }
        return true
    }
}

// MARK: - Fixtures

enum TestFixtures {
    static let gameTitleID = "0004000000055D00"
    static let gameTitle: UInt64 = 0x0004_0000_0005_5D00
    static let updateTitle: UInt64 = 0x0004_000E_0005_5D00
    static let otherUpdateTitle: UInt64 = 0x0004_000E_0005_5E00
    static let dlcTitle: UInt64 = 0x0004_008C_0005_5D00
    static let updateVersion: UInt16 = 4224
    static let contentZeroBytes: UInt64 = 0x1000

    /// A fresh temporary directory (the caller removes it).
    static func temporaryDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("3ds2apple-bundled-tests-\(label)-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A directory that behaves like an app bundle root: the caller creates
    /// GameData/<TITLEID>/... inside it.
    static func appBundleRoot(_ label: String) throws -> URL {
        try temporaryDirectory(label)
    }

    /// A synthetic decrypted update CIA. Defaults describe a valid update for
    /// TestFixtures.gameTitleID at updateVersion. Each parameter breaks one
    /// fact so a test can assert the reader's matching problem.
    static func updateCIA(titleID: UInt64 = updateTitle,
                          version: UInt16 = updateVersion,
                          ncchProgramID: UInt64? = nil,
                          encrypted: Bool = false,
                          tmdFlagsEncrypted: Bool = false,
                          ncchMagic: Bool = true,
                          selectContent: Bool = true,
                          signatureType: UInt32 = 0,
                          ciaHeaderSize: UInt32 = 0x2020,
                          tmdSizeOverride: UInt32? = nil,
                          truncateTo: Int? = nil) -> Data {
        let signatureSize = signatureBytes(for: signatureType)
        let contentRecords = 1
        let tmdSize = signatureSize + 0xC4 + 0x900 + contentRecords * 0x30
        let tmdOffset = 0x2040 // align64(0x2020) with no cert chain/ticket
        let contentsOffset = align64(tmdOffset + tmdSize)
        let contentZeroBytes = Int(TestFixtures.contentZeroBytes)
        var bytes = [UInt8](repeating: 0, count: contentsOffset + contentZeroBytes)

        putUInt32LE(&bytes, 0, ciaHeaderSize)
        putUInt32LE(&bytes, 0x04, 0) // CIA type: application (base/update)
        putUInt32LE(&bytes, 0x08, 0) // cert chain size
        putUInt32LE(&bytes, 0x0C, 0) // ticket size
        putUInt32LE(&bytes, 0x10, tmdSizeOverride ?? UInt32(tmdSize))
        if selectContent {
            bytes[0x20] |= 0x80 // content index 0 selected in the CIA bitmap
        }

        putUInt32BE(&bytes, tmdOffset, signatureType)
        let body = tmdOffset + signatureSize
        putUInt64BE(&bytes, body + 0x4C, titleID)
        putUInt16BE(&bytes, body + 0x9C, version)
        putUInt16BE(&bytes, body + 0x9E, UInt16(contentRecords))
        let records = body + 0xC4 + 0x900
        putUInt32BE(&bytes, records, 0) // content id
        putUInt16BE(&bytes, records + 4, 0) // content index
        putUInt16BE(&bytes, records + 6, tmdFlagsEncrypted ? 1 : 0)
        putUInt64BE(&bytes, records + 8, TestFixtures.contentZeroBytes)

        // Content 0: the NCCH header the AOT pack was compiled from.
        if ncchMagic {
            bytes[contentsOffset + 0x100] = 0x4E // N
            bytes[contentsOffset + 0x101] = 0x43 // C
            bytes[contentsOffset + 0x102] = 0x43 // C
            bytes[contentsOffset + 0x103] = 0x48 // H
        }
        putUInt16LE(&bytes, contentsOffset + 0x112, version)
        putUInt64LE(&bytes, contentsOffset + 0x118, ncchProgramID ?? titleID)
        if !encrypted {
            bytes[contentsOffset + 0x18F] |= 0x04 // NCCH NoCrypto bit
        }
        for index in (contentsOffset + 0x200)..<(contentsOffset + contentZeroBytes) {
            bytes[index] = 0xAA // declared content bytes (never parsed)
        }

        var data = Data(bytes)
        if let truncateTo, truncateTo >= 0, truncateTo < data.count {
            data = data.prefix(truncateTo)
        }
        return data
    }

    /// A synthetic decrypted DLC CIA, enough for DLCCIAReader.inspect.
    static func dlcCIA(titleID: UInt64 = dlcTitle,
                       version: UInt16 = 0,
                       contentIndexes: [UInt16] = [0],
                       encrypted: Bool = false) -> Data {
        let count = max(contentIndexes.count, 1)
        let signatureSize = 0x240
        let tmdSize = signatureSize + 0xC4 + 0x900 + count * 0x30
        let tmdOffset = 0x2040
        let contentsOffset = align64(tmdOffset + tmdSize)
        var bytes = [UInt8](repeating: 0, count: contentsOffset + 0x1000)

        putUInt32LE(&bytes, 0, 0x2020)
        putUInt32LE(&bytes, 0x04, 2) // CIA type: downloadable content
        putUInt32LE(&bytes, 0x08, 0)
        putUInt32LE(&bytes, 0x0C, 0)
        putUInt32LE(&bytes, 0x10, UInt32(tmdSize))
        for index in contentIndexes {
            let position = Int(index)
            bytes[0x20 + position / 8] |= UInt8(0x80 >> (position % 8))
        }

        putUInt32BE(&bytes, tmdOffset, 0)
        let body = tmdOffset + signatureSize
        putUInt64BE(&bytes, body + 0x4C, titleID)
        putUInt16BE(&bytes, body + 0x9C, version)
        putUInt16BE(&bytes, body + 0x9E, UInt16(count))
        let records = body + 0xC4 + 0x900
        for index in 0..<count {
            let record = records + index * 0x30
            putUInt32BE(&bytes, record, UInt32(index + 1))
            putUInt16BE(&bytes, record + 4, UInt16(index))
            putUInt16BE(&bytes, record + 6, encrypted ? 1 : 0)
            putUInt64BE(&bytes, record + 8, 0x400)
        }
        for index in (contentsOffset + 0x200)..<bytes.count {
            bytes[index] = 0x55
        }
        return Data(bytes)
    }

    static func signatureBytes(for type: UInt32) -> Int {
        switch type & 0xFFFF {
        case 0x0000, 0x0003: return 0x240
        case 0x0001, 0x0004: return 0x140
        case 0x0002, 0x0005: return 0x80
        default: return 0x240
        }
    }

    static func align64(_ value: Int) -> Int {
        let remainder = value % 0x40
        return remainder == 0 ? value : value + (0x40 - remainder)
    }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// Writes a synthetic valid update/DLC pair under GameData/<TITLEID>/ in a
    /// fake app bundle root. Returns the paths the catalog would list.
    @discardableResult
    static func writeBundledData(root: URL,
                                 gameTitleID: String = TestFixtures.gameTitleID,
                                 update: Data? = nil,
                                 updatePath: String? = nil,
                                 dlcFiles: [(name: String, data: Data)] = [],
                                 dlcPath: String? = nil) throws -> (updatePath: String?, dlcPaths: [String]) {
        let folder = BundledDataContract.gameFolder(catalogTitleID: gameTitleID)
        var updateRelative: String?
        if let updateData = update {
            let relative = updatePath ?? (folder + "/" + BundledDataContract.updateFileName)
            try write(updateData, to: root.appendingPathComponent(relative))
            updateRelative = relative
        }
        var dlcRelative: [String] = []
        for file in dlcFiles {
            let relative = dlcPath ?? (folder + "/" + BundledDataContract.dlcFolderName + "/" + file.name)
            try write(file.data, to: root.appendingPathComponent(relative))
            dlcRelative.append(relative)
        }
        return (updateRelative, dlcRelative)
    }

    static func updateProblemKinds(_ inspection: BundledUpdateInspection) -> [String] {
        inspection.problems.map { problem in
            switch problem {
            case .missing: return "missing"
            case .notRegularFile: return "notRegularFile"
            case .empty: return "empty"
            case .notCIA: return "notCIA"
            case .truncated: return "truncated"
            case .notUpdate: return "notUpdate"
            case .otherGame: return "otherGame"
            case .versionMismatch: return "versionMismatch"
            case .noContentZero: return "noContentZero"
            case .encrypted: return "encrypted"
            case .contentInvalid: return "contentInvalid"
            case .hashMismatch: return "hashMismatch"
            }
        }
    }

    // MARK: - Byte writers

    static func putUInt16BE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    static func putUInt16LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    static func putUInt32BE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        for index in 0..<4 {
            bytes[offset + index] = UInt8((value >> (8 * UInt32(3 - index))) & 0xFF)
        }
    }

    static func putUInt32LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        for index in 0..<4 {
            bytes[offset + index] = UInt8((value >> (8 * UInt32(index))) & 0xFF)
        }
    }

    static func putUInt64BE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64) {
        for index in 0..<8 {
            bytes[offset + index] = UInt8((value >> (8 * UInt64(7 - index))) & 0xFF)
        }
    }

    static func putUInt64LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64) {
        for index in 0..<8 {
            bytes[offset + index] = UInt8((value >> (8 * UInt64(index))) & 0xFF)
        }
    }
}
