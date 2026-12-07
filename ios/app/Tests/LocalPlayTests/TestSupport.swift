//
//  TestSupport.swift
//  LocalPlay unit tests (swiftc on the macOS VM or a Linux host; no simulator,
//  no app target)
//
//  Tiny assertion harness shared by the Local Play model/error-message tests.
//  The tested sources are Foundation-only (LocalPlayModel.swift,
//  LocalPlayErrorMessage.swift); the coordinator/view need Network/UIKit/FFI
//  and are covered by the macOS VM build, not by these host tests.
//

import Foundation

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

// MARK: - Fixtures

enum LocalPlayFixtures {
    /// A complete schema-2 status document as the runtime emits it.
    static func statusJSON(state: String = "connected",
                           role: String = "guest",
                           roomName: String = "3ds2apple",
                           port: Int = 24873,
                           protocolVersion: Int = 1,
                           passwordRequired: Bool = false,
                           address: String = "192.168.1.11:24873",
                           members: String = "[{\"nickname\":\"host\",\"game\":\"\",\"mac\":\"02:5A:4B:00:00:01\"}]",
                           errorKind: String = "none",
                           errorMessage: String = "",
                           elapsedMs: Int = 0,
                           echo: String = "{\"sent\":0,\"received\":0,\"verified\":0,\"bytes\":0}") -> String {
        return """
        {"schema":2,"state":\(quoted(state)),"role":\(quoted(role)),
         "room":{"name":\(quoted(roomName)),"port":\(port),"protocol":\(protocolVersion),"passwordRequired":\(passwordRequired)},
         "address":\(quoted(address)),"members":\(members),
         "error":{"kind":\(quoted(errorKind)),"message":\(quoted(errorMessage))},
         "elapsedMs":\(elapsedMs),"echo":\(echo)}
        """
    }

    /// JSON string literal escaping for the fixtures (no control characters are
    /// needed; titles/nicknames in these tests are ASCII).
    static func quoted(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\t": escaped += "\\t"
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"" + escaped + "\""
    }
}
