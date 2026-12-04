//
//  TestSupport.swift
//  ControllerSkin unit tests (run with swiftc on macOS; no simulator, no app target)
//
//  A tiny assertion harness plus JSON fixture builders. Every fixture is
//  generated here: the repository never contains a third-party skin package or
//  its artwork.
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

    func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition { fail(message()) }
    }

    func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "") {
        if actual != expected {
            fail("expected \(expected), got \(actual) \(message)")
        }
    }

    func expectNotEqual<T: Equatable>(_ actual: T, _ unexpected: T, _ message: String = "") {
        if actual == unexpected {
            fail("did not expect \(unexpected) \(message)")
        }
    }

    func expectClose(_ actual: Double, _ expected: Double,
                     tolerance: Double = 0.0005, _ message: String = "") {
        if !(abs(actual - expected) <= tolerance) {
            fail("expected \(expected) +/- \(tolerance), got \(actual) \(message)")
        }
    }

    func expectNotNil<T>(_ value: T?, _ message: String = "") -> T? {
        if value == nil { fail("expected a value \(message)") }
        return value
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
    static let gameType = "public.aoshuang.game.3ds"
    static let infoFileName = "info.json"

    static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1_000_000 {
            return String(Int(value))
        }
        return String(value)
    }

    static func jsonObject(_ fields: [(String, String)]) -> String {
        "{" + fields.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}"
    }

    static func item(inputs: String,
                     x: Double, y: Double, width: Double, height: Double,
                     asset: String? = nil,
                     selectedAsset: String? = nil,
                     thumbstick: (name: String, width: Double, height: Double)? = nil,
                     edges: (top: Double, bottom: Double, left: Double, right: Double)? = nil,
                     animation: String? = nil,
                     selfRetracting: Bool? = nil,
                     sound: String? = nil) -> String {
        var fields: [(String, String)] = [
            ("frame", jsonObject([
                ("x", number(x)), ("y", number(y)),
                ("width", number(width)), ("height", number(height))
            ])),
            ("inputs", inputs)
        ]
        if let asset = asset {
            var assetFields: [(String, String)] = [("normal", "\"\(asset)\"")]
            if let selectedAsset = selectedAsset {
                assetFields.append(("selected", "\"\(selectedAsset)\""))
            }
            fields.append(("asset", jsonObject(assetFields)))
        }
        if let animation = animation {
            fields.append(("animation", animation))
        }
        if let selfRetracting = selfRetracting {
            fields.append(("selfRetracting", selfRetracting ? "true" : "false"))
        }
        if let sound = sound {
            fields.append(("sound", "\"\(sound)\""))
        }
        if let thumbstick = thumbstick {
            fields.append(("thumbstick", jsonObject([
                ("name", "\"\(thumbstick.name)\""),
                ("width", number(thumbstick.width)),
                ("height", number(thumbstick.height))
            ])))
        }
        if let edges = edges {
            fields.append(("extendedEdges", jsonObject([
                ("top", number(edges.top)),
                ("bottom", number(edges.bottom)),
                ("left", number(edges.left)),
                ("right", number(edges.right))
            ])))
        }
        return jsonObject(fields)
    }

    static func screen(x: Double, y: Double, width: Double, height: Double,
                       inputWidth: Double? = nil, inputHeight: Double? = nil,
                       inputY: Double = 0,
                       filters: String? = nil) -> String {
        var fields: [(String, String)] = [
            ("outputFrame", jsonObject([
                ("x", number(x)), ("y", number(y)),
                ("width", number(width)), ("height", number(height))
            ]))
        ]
        if let inputWidth = inputWidth, let inputHeight = inputHeight {
            fields.append(("inputFrame", jsonObject([
                ("x", "0"), ("y", number(inputY)),
                ("width", number(inputWidth)), ("height", number(inputHeight))
            ])))
        }
        if let filters = filters {
            fields.append(("filters", filters))
        }
        return jsonObject(fields)
    }

    static func orientation(mappingWidth: Double,
                            mappingHeight: Double,
                            items: [String],
                            screens: [String]? = nil,
                            assets: String? = nil,
                            extendedEdges: String? = nil,
                            translucent: Bool? = nil) -> String {
        var fields: [(String, String)] = [
            ("mappingSize", jsonObject([
                ("width", number(mappingWidth)), ("height", number(mappingHeight))
            ])),
            ("assets", assets ?? jsonObject([("resizable", "\"background.pdf\"")])),
            ("items", "[" + items.joined(separator: ",") + "]")
        ]
        if let screens = screens {
            fields.append(("screens", "[" + screens.joined(separator: ",") + "]"))
        }
        if let extendedEdges = extendedEdges {
            fields.append(("extendedEdges", extendedEdges))
        }
        if let translucent = translucent {
            fields.append(("translucent", translucent ? "true" : "false"))
        }
        return jsonObject(fields)
    }

    static func variant(portrait: String? = nil, landscape: String? = nil) -> String {
        var fields: [(String, String)] = []
        if let portrait = portrait { fields.append(("portrait", portrait)) }
        if let landscape = landscape { fields.append(("landscape", landscape)) }
        return jsonObject(fields)
    }

    static func device(standard: String? = nil,
                       edgeToEdge: String? = nil,
                       duo: String? = nil,
                       splitView: String? = nil) -> String {
        var fields: [(String, String)] = []
        if let standard = standard { fields.append(("standard", standard)) }
        if let edgeToEdge = edgeToEdge { fields.append(("edgeToEdge", edgeToEdge)) }
        if let duo = duo { fields.append(("duo", duo)) }
        if let splitView = splitView { fields.append(("splitView", splitView)) }
        return jsonObject(fields)
    }

    static func skin(name: String = "Test Skin",
                     identifier: String = "com.example.3ds.test",
                     gameType: String = Fixtures.gameType,
                     debug: Bool? = nil,
                     iphone: String? = nil,
                     ipad: String? = nil) -> String {
        var representations: [(String, String)] = []
        if let iphone = iphone { representations.append(("iphone", iphone)) }
        if let ipad = ipad { representations.append(("ipad", ipad)) }
        var fields: [(String, String)] = [
            ("name", "\"\(name)\""),
            ("identifier", "\"\(identifier)\""),
            ("gameTypeIdentifier", "\"\(gameType)\"")
        ]
        if let debug = debug {
            fields.append(("debug", debug ? "true" : "false"))
        }
        fields.append(("representations", jsonObject(representations)))
        return jsonObject(fields)
    }

    // MARK: Reference-shaped fixture

    /// A geometry-shaped 3DS skin (numbers only, no artwork): both iPhone
    /// edgeToEdge orientations plus an iPad standard portrait. The item frames
    /// match the shape of the skins the shipped defaults were derived from, so
    /// the conversion rules can be asserted against known values.
    static func referenceOrientation(landscape: Bool) -> String {
        let touch = item(inputs: "{\"x\":\"touchScreenX\",\"y\":\"touchScreenY\"}",
                         x: landscape ? 641 : 0,
                         y: landscape ? 0 : 312,
                         width: landscape ? 209 : 414,
                         height: landscape ? 157 : 311)
        let circle = item(inputs: "{\"up\":\"leftThumbstickUp\",\"down\":\"leftThumbstickDown\",\"left\":\"leftThumbstickLeft\",\"right\":\"leftThumbstickRight\"}",
                          x: landscape ? 109 : 18,
                          y: landscape ? 278 : 690,
                          width: landscape ? 115 : 100,
                          height: landscape ? 113 : 100,
                          thumbstick: landscape
                              ? (name: "thumbstick_landscape.pdf", width: 90, height: 90)
                              : (name: "thumbstick.pdf", width: 100, height: 100))
        let dpad = item(inputs: "{\"up\":\"up\",\"down\":\"down\",\"left\":\"left\",\"right\":\"right\"}",
                        x: landscape ? 261 : 134,
                        y: landscape ? 292 : 717,
                        width: landscape ? 105 : 102,
                        height: landscape ? 97 : 102)
        let a = item(inputs: "[\"a\"]",
                     x: landscape ? 772 : 352, y: landscape ? 286 : 713,
                     width: landscape ? 63 : 54, height: landscape ? 63 : 54,
                     asset: "a.pdf")
        let b = item(inputs: "[\"b\"]",
                     x: landscape ? 717 : 300, y: landscape ? 341 : 764,
                     width: landscape ? 63 : 54, height: landscape ? 63 : 54)
        let x = item(inputs: "[\"x\"]",
                     x: landscape ? 717 : 301, y: landscape ? 230 : 662,
                     width: landscape ? 63 : 53, height: landscape ? 63 : 53)
        let y = item(inputs: "[\"y\"]",
                     x: landscape ? 661 : 249, y: landscape ? 286 : 713,
                     width: landscape ? 64 : 54, height: landscape ? 63 : 54)
        let l = item(inputs: "[\"l1\"]",
                     x: landscape ? 648 : 5, y: landscape ? 231 : 626,
                     width: landscape ? 57 : 130, height: landscape ? 31 : 32)
        let r = item(inputs: "[\"r1\"]",
                     x: landscape ? 792 : 280, y: landscape ? 230 : 626,
                     width: landscape ? 57 : 128, height: landscape ? 31 : 32)
        let start = item(inputs: "[\"start\"]",
                         x: landscape ? 473 : 235, y: landscape ? 356 : 625,
                         width: 34, height: 34)
        let select = item(inputs: "[\"select\"]",
                          x: landscape ? 388 : 146, y: landscape ? 356 : 625,
                          width: 34, height: 34)
        let home = item(inputs: "[\"homeMenu\"]",
                        x: landscape ? 430 : 191, y: landscape ? 356 : 625,
                        width: 34, height: 34)
        let quickSave = item(inputs: "[\"quickSave\"]",
                             x: landscape ? 3 : 292, y: landscape ? 54 : 46,
                             width: landscape ? 46 : 31, height: landscape ? 28 : 18)
        let quickLoad = item(inputs: "[\"quickLoad\"]",
                             x: landscape ? 3 : 91, y: landscape ? 86 : 46,
                             width: landscape ? 46 : 31, height: landscape ? 28 : 18)
        let screens = landscape
            ? [screen(x: 52, y: 0, width: 589, height: 353, inputWidth: 400, inputHeight: 240),
               screen(x: 641, y: 0, width: 209, height: 157, inputWidth: 320, inputHeight: 240, inputY: 192)]
            : [screen(x: 0, y: 64, width: 414, height: 248, inputWidth: 400, inputHeight: 240),
               screen(x: 0, y: 312, width: 414, height: 311, inputWidth: 320, inputHeight: 240, inputY: 192)]
        return orientation(mappingWidth: landscape ? 896 : 414,
                           mappingHeight: landscape ? 414 : 896,
                           items: [touch, circle, dpad, a, b, x, y, l, r, start, select, home, quickSave, quickLoad],
                           screens: screens)
    }

    static func referenceSkin() -> String {
        let phoneVariants = jsonObject([
            ("portrait", referenceOrientation(landscape: false)),
            ("landscape", referenceOrientation(landscape: true))
        ])
        let phone = device(edgeToEdge: phoneVariants)
        let tablet = device(standard: jsonObject([("portrait", referenceOrientation(landscape: false))]))
        return skin(iphone: phone, ipad: tablet)
    }

    static let referencePackageFiles: Set<String> = ["background.pdf", "a.pdf", "thumbstick.pdf", "thumbstick_landscape.pdf"]
}
