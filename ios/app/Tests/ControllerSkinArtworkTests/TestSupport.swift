//
//  TestSupport.swift
//  Skin artwork unit tests (run with swiftc on macOS; no simulator, no app target)
//
//  A tiny assertion harness plus programmatic skin fixtures. Every fixture is
//  built in code (no third-party skin package or artwork is ever in the repo).
//

import CoreGraphics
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

    func expectNotNil<T>(_ value: T?, _ message: String = "") -> T? {
        if value == nil { fail("expected a value \(message)") }
        return value
    }

    func expectNil<T>(_ value: T?, _ message: String = "") {
        if value != nil { fail("expected nil \(message)") }
    }

    func expectClose(_ actual: Double, _ expected: Double,
                     tolerance: Double = 0.001, _ message: String = "") {
        if !(abs(actual - expected) <= tolerance) {
            fail("expected \(expected) +/- \(tolerance), got \(actual) \(message)")
        }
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

enum Fixtures {
    static let container = CGSize(width: 414, height: 896)

    static func info(portrait: SkinOrientation? = nil,
                     landscape: SkinOrientation? = nil) -> SkinInfo {
        let variant = SkinVariant(portrait: portrait, landscape: landscape)
        let device = SkinDeviceRepresentations(standard: variant)
        let representations = SkinRepresentations(iphone: device, ipad: nil)
        return SkinInfo(name: "Fixture",
                        identifier: "com.example.skin.fixture",
                        gameTypeIdentifier: "public.aoshuang.game.3ds",
                        debug: false,
                        representations: representations)
    }

    static func selection(for info: SkinInfo) -> SkinDeviceSelection? {
        SkinSelection.select(info: info,
                             context: SkinDeviceContext(isPad: false, isEdgeToEdge: true))
    }

    static func orientation(mappingSize: SkinSize = SkinSize(width: 414, height: 896),
                            items: [SkinItem] = [],
                            screens: [SkinScreen]? = nil,
                            assets: SkinAssets? = SkinAssets(resizable: nil,
                                                             small: nil,
                                                             medium: nil,
                                                             large: "background.png")) -> SkinOrientation {
        SkinOrientation(mappingSize: mappingSize,
                        assets: assets,
                        items: items,
                        screens: screens,
                        translucent: false,
                        extendedEdges: nil)
    }

    static func layout(portrait: SkinOrientation,
                       container: CGSize = Fixtures.container,
                       options: SkinGeometryOptions = SkinGeometryOptions()) -> SkinLayout? {
        let info = Fixtures.info(portrait: portrait)
        guard let selection = selection(for: info) else { return nil }
        return SkinGeometry.layout(info: info,
                                   selection: selection,
                                   orientation: .portrait,
                                   container: container,
                                   options: options)
    }

    static func screen(x: Double, y: Double, width: Double, height: Double,
                       inputWidth: Double? = nil, inputHeight: Double? = nil) -> SkinScreen {
        let output = SkinRect(x: x, y: y, width: width, height: height)
        guard let inputWidth = inputWidth, let inputHeight = inputHeight else {
            return SkinScreen(outputFrame: output)
        }
        return SkinScreen(outputFrame: output,
                          inputFrame: SkinRect(x: 0, y: 0,
                                               width: inputWidth, height: inputHeight))
    }

    static func buttonItem(x: Double, y: Double, width: Double, height: Double,
                           input: String,
                           asset: String? = nil,
                           edges: SkinExtendedEdges? = nil) -> SkinItem {
        SkinItem(frame: SkinRect(x: x, y: y, width: width, height: height),
                 inputs: .list([input]),
                 asset: asset.map { SkinItemAsset(normal: $0) },
                 thumbstick: nil,
                 extendedEdges: edges)
    }

    static func stickItem(x: Double, y: Double, width: Double, height: Double,
                          inputMap: [String: String],
                          thumbstickName: String,
                          thumbstickWidth: Double,
                          thumbstickHeight: Double) -> SkinItem {
        SkinItem(frame: SkinRect(x: x, y: y, width: width, height: height),
                 inputs: .directionMap(inputMap),
                 asset: nil,
                 thumbstick: SkinThumbstick(name: thumbstickName,
                                            width: thumbstickWidth,
                                            height: thumbstickHeight),
                 extendedEdges: nil)
    }

    /// The two 3DS screens of the user skins' geometry, in mappingSize points.
    static var consoleScreens: [SkinScreen] {
        [screen(x: 0, y: 64, width: 414, height: 248),
         screen(x: 0, y: 312, width: 414, height: 311)]
    }
}
