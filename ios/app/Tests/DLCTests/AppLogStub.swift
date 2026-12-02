//
//  AppLogStub.swift
//  DLC unit tests (swiftc on macOS; no simulator, no app target)
//
//  The real AppLog.swift imports UIKit and redirects the process streams, so it
//  cannot be compiled into this command-line test binary. Localization.swift
//  (which the tests compile for its L10n lookups) logs one line when the locale
//  changes; this stub only satisfies that reference. The tests never start the
//  log or assert on it.
//

import Foundation

final class AppLog {
    static let shared = AppLog()

    private init() {}

    /// NSLog-compatible formatting; discards the message in the test binary.
    static func log(_ format: String, _ arguments: CVarArg...) {
        _ = String(format: format, arguments: arguments)
    }
}
