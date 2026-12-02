//
//  Main.swift
//  DLC unit tests: @main entry point so the suite can be compiled with swiftc on
//  the macOS VM (no XCTest bundle, no simulator, no app target).
//

import Foundation

@main
struct DLCTestsMain {
    static func main() {
        runTitleHelperTests()
        runCIAReaderTests()
        runDiscoveryTests()
        runGameInfoTests()
        runLaunchPlannerTests()
        runReportParserTests()
        exit(tests.finish())
    }
}
