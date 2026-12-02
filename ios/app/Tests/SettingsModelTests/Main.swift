//
//  Main.swift
//  SettingsModel unit tests: @main entry point so the suite can be compiled with
//  swiftc on the macOS VM (no XCTest bundle, no simulator, no app target).
//

import Foundation

@main
struct SettingsModelTestsMain {
    static func main() {
        runSettingsModelTests()
        exit(tests.finish())
    }
}
