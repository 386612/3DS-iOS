//
//  Main.swift
//  BundledGameData unit tests: @main entry point so the suite compiles with
//  swiftc on the macOS build VM or a Linux host (no XCTest, no simulator).
//

import Foundation

@main
struct BundledGameDataTestsMain {
    static func main() {
        runUpdateReaderTests()
        runPathTests()
        runCatalogDecodeTests()
        runBundledDataResolutionTests()
        runHashAndCacheTests()
        runAOTReasonTests()
        runGameInfoUpdateRecordTests()
        exit(tests.finish())
    }
}
