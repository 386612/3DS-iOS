//
//  Main.swift
//  ControllerSkin unit tests: @main entry point so the suite can be compiled
//  with swiftc on macOS (no XCTest bundle, no simulator).
//

import Foundation

@main
struct ControllerSkinTestsMain {
    static func main() {
        runControllerSkinTests()
        runArchiveAndStoreTests()
        runSkinThumbnailTests()
        runSkinImportDirectoryTests()
        exit(tests.finish())
    }
}
