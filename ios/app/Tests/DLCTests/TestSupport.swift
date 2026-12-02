//
//  TestSupport.swift
//  DLC unit tests (run with swiftc on macOS; no simulator, no app target)
//
//  A tiny assertion harness plus synthetic DLC CIA fixtures. Every fixture is
//  generated here from scratch: the repository and the test build never contain a
//  commercial game, a ROM, a key or a real DLC file. The synthetic container
//  mirrors the decrypted CIA/TMD layout the reader and the runtime expect
//  (builder/pack/src/rom.rs, ios/zakuro-ios/docs/dlc.md): 0x2020-byte header,
//  aligned TMD, content records and the CIA content bitmap.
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

    func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition { fail(message()) }
    }

    func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "") {
        if actual != expected {
            fail("expected \(expected), got \(actual) \(message)")
        }
    }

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

// MARK: - Synthetic DLC CIA fixtures

enum DLCFixtures {
    static let baseTitleID = "0004000000055D00"
    static let dlcTitleIDText = "0004008C00055D00"
    static let dlcTitleID: UInt64 = 0x0004_008C_0005_5D00
    static let otherDLC: UInt64 = 0x0004_008C_0005_5E00
    static let baseGameTitle: UInt64 = 0x0004_0000_0005_5D00
    static let updateTitle: UInt64 = 0x0004_000E_0005_5D00

    /// A decrypted DLC CIA with contentRecordCount TMD contents, of which
    /// contentIndexes are selected in the CIA bitmap.
    static func cia(titleID: UInt64 = dlcTitleID,
                    version: UInt16 = 1056,
                    contentIndexes: [UInt16] = [0],
                    contentRecordCount: Int? = nil,
                    encryptedIndexes: Set<UInt16> = [],
                    signatureType: UInt32 = 0x0000_0000,
                    headerSize: UInt32 = 0x2020,
                    tmdSizeOverride: UInt32? = nil) -> Data {
        let count = contentRecordCount ?? max(contentIndexes.count, 1)
        let signatureSize = signatureBytes(for: signatureType)
        let tmdSize = signatureSize + 0xC4 + 0x900 + count * 0x30
        let tmdOffset = 0x2040 // align64(0x2020): no cert chain and no ticket
        var bytes = [UInt8](repeating: 0, count: tmdOffset + tmdSize)

        putUInt32LE(&bytes, 0, headerSize)
        putUInt16LE(&bytes, 0x04, 2) // CIA type: downloadable content
        putUInt32LE(&bytes, 0x08, 0) // cert chain size
        putUInt32LE(&bytes, 0x0C, 0) // ticket size
        putUInt32LE(&bytes, 0x10, tmdSizeOverride ?? UInt32(tmdSize))
        for index in contentIndexes {
            let i = Int(index)
            bytes[0x20 + i / 8] |= UInt8(0x80 >> (i % 8))
        }

        putUInt32BE(&bytes, tmdOffset, signatureType)
        let body = tmdOffset + signatureSize
        putUInt64BE(&bytes, body + 0x4C, titleID)
        putUInt16BE(&bytes, body + 0x9C, version)
        putUInt16BE(&bytes, body + 0x9E, UInt16(count))
        let records = body + 0xC4 + 0x900
        for index in 0..<count {
            let record = records + index * 0x30
            let contentIndex = UInt16(index)
            putUInt32BE(&bytes, record, UInt32(index + 1))
            putUInt16BE(&bytes, record + 4, contentIndex)
            putUInt16BE(&bytes, record + 6, encryptedIndexes.contains(contentIndex) ? 1 : 0)
            putUInt64BE(&bytes, record + 8, 0x1000)
        }

        // Append the declared content bytes, so the file length matches what the
        // TMD says (the reader itself only needs the header and TMD).
        bytes += [UInt8](repeating: 0xAA, count: 0x1000 * count)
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

    /// A fresh temporary directory (removed by the caller or left to the OS).
    static func temporaryDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("3ds2apple-dlc-tests-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes a game folder with an optional dlc/ subfolder. Returns the game
    /// folder; the caller removes the temporary root.
    @discardableResult
    static func makeGameFolder(baseTitleID: String = baseTitleID,
                               dlcFiles: [(name: String, data: Data)] = [],
                               otherFiles: [(name: String, data: Data)] = []) throws -> URL {
        let game = try temporaryDirectory("game")
        let dlcFolder = game.appendingPathComponent("dlc", isDirectory: true)
        if !dlcFiles.isEmpty {
            try FileManager.default.createDirectory(at: dlcFolder, withIntermediateDirectories: true)
        }
        for file in dlcFiles {
            try file.data.write(to: dlcFolder.appendingPathComponent(file.name))
        }
        for file in otherFiles {
            try file.data.write(to: game.appendingPathComponent(file.name))
        }
        return game
    }

    static func fileSize(_ url: URL) -> UInt64 {
        UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    // MARK: - Little/Big endian writers

    static func putUInt16LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    static func putUInt32LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        for index in 0..<4 {
            bytes[offset + index] = UInt8((value >> (8 * UInt32(index))) & 0xFF)
        }
    }

    static func putUInt16BE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    static func putUInt32BE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        for index in 0..<4 {
            bytes[offset + index] = UInt8((value >> (8 * UInt32(3 - index))) & 0xFF)
        }
    }

    static func putUInt64BE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64) {
        for index in 0..<8 {
            bytes[offset + index] = UInt8((value >> (8 * UInt64(7 - index))) & 0xFF)
        }
    }
}

// MARK: - Mock runtime bridge

/// Records what the launch planner does with the runtime, and can fail the
/// setter the way zk_set_dlc_paths() does (leaving the previous setting as it
/// was, so a failing apply must clear it explicitly).
final class MockDLCBridge: DLCBridge {
    private(set) var setCalls: [[String]] = []
    var failure: String?
    var statusText: String?

    func setPaths(_ paths: [String]) -> String? {
        setCalls.append(paths)
        if let failure { return failure }
        return nil
    }

    func status(for system: UnsafeMutableRawPointer?) -> String? {
        statusText
    }
}
