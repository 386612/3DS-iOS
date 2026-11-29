//
//  Main.swift
//  Skin artwork unit tests: @main entry point so the suite can be compiled with
//  swiftc on macOS (no XCTest bundle, no simulator).
//

import Foundation

@main
struct ControllerSkinArtworkTestsMain {
    static func main() {
        runControllerSkinArtworkTests()
        exit(tests.finish())
    }
}
