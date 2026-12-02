//
//  TestSupport.swift
//  SettingsModel unit tests (swiftc on macOS; no simulator, no app target)
//
//  A tiny assertion harness plus the AppLog stub the real Localization.swift
//  needs (the real AppLog.swift imports UIKit and cannot join a command-line
//  test binary). Every value here is synthetic; the console country table is
//  public console data and no game, ROM or key is involved.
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

/// Minimal stand-in for the app's AppLog: the real one imports UIKit and
/// redirects the process streams, which a command-line test binary cannot do.
final class AppLog {
    static let shared = AppLog()
    private init() {}
    static func log(_ format: String, _ arguments: CVarArg...) {
        _ = String(format: format, arguments: arguments)
    }
}
