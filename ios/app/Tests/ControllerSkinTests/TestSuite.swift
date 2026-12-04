//
//  TestSuite.swift
//  ControllerSkin unit tests
//

import CoreGraphics
import Foundation

private let portraitContainer = CGSize(width: 414, height: 896)
private let landscapeContainer = CGSize(width: 896, height: 414)
private let phoneContext = SkinDeviceContext(isPad: false, isEdgeToEdge: true)
private let tabletContext = SkinDeviceContext(isPad: true, isEdgeToEdge: false)

private func decoded(_ json: String) -> SkinInfo? {
    try? SkinParser.decodeInfoJSON(json)
}

private func report(_ json: String,
                    files: Set<String> = Fixtures.referencePackageFiles,
                    options: SkinValidationOptions = .standard) -> SkinValidationReport? {
    guard let data = json.data(using: .utf8) else { return nil }
    return try? SkinValidator.validate(infoJSON: data, packageFiles: files, options: options)
}

private func makeLayout(_ json: String = Fixtures.referenceSkin(),
                    context: SkinDeviceContext = phoneContext,
                    orientation: SkinOrientationName = .portrait,
                    container: CGSize = portraitContainer) -> SkinLayout? {
    guard let info = decoded(json),
          let selection = SkinSelection.select(info: info, context: context) else { return nil }
    return SkinGeometry.layout(info: info,
                               selection: selection,
                               orientation: orientation,
                               container: container)
}

private func placement(_ layout: SkinLayout?, _ key: SkinControlKey) -> SkinControlPlacement? {
    layout?.controlPlacements.first { $0.key == key }
}

private func issue(_ report: SkinValidationReport?, _ code: SkinIssueCode,
                   severity: SkinIssueSeverity? = nil) -> SkinIssue? {
    guard let report = report else { return nil }
    return report.allIssues.first { $0.code == code && (severity == nil || $0.severity == severity) }
}

private func item(_ layout: SkinLayout?, kind: SkinItemKind) -> SkinLayoutItem? {
    layout?.items.first { $0.kind == kind }
}

func runControllerSkinTests() {
    modelTests()
    validationTests()
    selectionTests()
    frameTests()
    geometryTests()
    screenTests()
    hitTestingTests()
    assetSelectorTests()
}

// MARK: - Model / parsing

private func modelTests() {
    tests.test("decode minimal skin") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896,
                                           items: [Fixtures.item(inputs: "[\"a\"]", x: 10, y: 10, width: 54, height: 54)]))))
        guard let info = decoded(json) else { tests.fail("decoding failed"); return }
        tests.expectEqual(info.name, "Test Skin")
        tests.expectEqual(info.identifier, "com.example.3ds.test")
        tests.expectEqual(info.gameTypeIdentifier, Fixtures.gameType)
        tests.expectEqual(info.representations?.iphone?.edgeToEdge?.portrait?.items.count, 1)
        tests.expectEqual(info.representations?.iphone?.edgeToEdge?.portrait?.mappingSize?.width, 414)
    }

    tests.test("decode all inputs shapes") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 1, y: 1, width: 10, height: 10),
                Fixtures.item(inputs: "\"menu\"", x: 2, y: 2, width: 10, height: 10),
                Fixtures.item(inputs: "{\"up\":\"up\",\"down\":\"down\",\"left\":\"left\",\"right\":\"right\"}",
                              x: 3, y: 3, width: 10, height: 10),
                Fixtures.item(inputs: "{\"up\":\"leftThumbstickUp\",\"down\":\"leftThumbstickDown\",\"left\":\"leftThumbstickLeft\",\"right\":\"leftThumbstickRight\"}",
                              x: 4, y: 4, width: 10, height: 10),
                Fixtures.item(inputs: "{\"x\":\"touchScreenX\",\"y\":\"touchScreenY\"}",
                              x: 5, y: 5, width: 10, height: 10),
                Fixtures.item(inputs: "{\"weird\":\"shape\"}", x: 6, y: 6, width: 10, height: 10)
            ]))))
        guard let items = decoded(json)?.representations?.iphone?.edgeToEdge?.portrait?.items else {
            tests.fail("decoding failed"); return
        }
        tests.expectEqual(items.count, 6)
        tests.expectEqual(items[0].inputs, .list(["a"]))
        tests.expectEqual(items[1].inputs, .list(["menu"]))
        tests.expectEqual(items[2].inputs, .directionMap([
            "up": "up", "down": "down", "left": "left", "right": "right"
        ]))
        tests.expectEqual(items[3].inputs, .directionMap([
            "up": "leftThumbstickUp", "down": "leftThumbstickDown",
            "left": "leftThumbstickLeft", "right": "leftThumbstickRight"
        ]))
        tests.expectEqual(items[4].inputs, .touch)
        tests.expectEqual(items[5].inputs, .unknown)
    }

    tests.test("decode item asset, thumbstick and extendedEdges") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 1, y: 1, width: 54, height: 54,
                              asset: "a.pdf",
                              edges: (top: 10, bottom: 0, left: 5, right: 5)),
                Fixtures.item(inputs: "{\"up\":\"leftThumbstickUp\",\"down\":\"leftThumbstickDown\",\"left\":\"leftThumbstickLeft\",\"right\":\"leftThumbstickRight\"}",
                              x: 1, y: 1, width: 100, height: 100,
                              thumbstick: (name: "stick.pdf", width: 60, height: 60))
            ]))))
        guard let items = decoded(json)?.representations?.iphone?.edgeToEdge?.portrait?.items else {
            tests.fail("decoding failed"); return
        }
        tests.expectEqual(items[0].asset?.normal, "a.pdf")
        tests.expectEqual(items[0].extendedEdges, SkinExtendedEdges(top: 10, bottom: 0, left: 5, right: 5))
        tests.expectEqual(items[1].thumbstick?.name, "stick.pdf")
        tests.expectEqual(items[1].thumbstick?.width, 60)
    }

    tests.test("decode rejects malformed json") {
        do {
            _ = try SkinParser.decodeInfoJSON("{ not json")
            tests.fail("expected a decoding error")
        } catch {
            tests.expect(error is SkinDocumentError, "expected SkinDocumentError")
        }
    }

    tests.test("decode rejects oversized info.json") {
        let data = Data(repeating: 0x20, count: SkinParser.maximumInfoBytes + 1)
        do {
            _ = try SkinParser.decodeInfoJSON(data)
            tests.fail("expected tooLarge")
        } catch let error as SkinDocumentError {
            tests.expectEqual(error, .tooLarge(data.count))
        } catch {
            tests.fail("unexpected error \(error)")
        }
    }

    tests.test("decode rejects missing frame") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: "{\"mappingSize\":{\"width\":414,\"height\":896},\"assets\":{\"resizable\":\"background.pdf\"},\"items\":[{\"inputs\":[\"a\"]}]}")))
        tests.expect(decoded(json) == nil, "a frame-less item must fail decoding")
    }
}

// MARK: - Validation

private func validationTests() {
    tests.test("valid reference skin is usable") {
        guard let report = report(Fixtures.referenceSkin()) else { tests.fail("validation failed"); return }
        if !report.errors.isEmpty {
            tests.fail("errors: " + report.errors.map { $0.code.rawValue + " [" + ($0.field ?? "-") + "] " + $0.detail }.joined(separator: " | "))
        }
        tests.expect(report.isUsable, "expected usable")
        tests.expectEqual(report.errors.count, 0)
        tests.expectEqual(report.usableVariants.count, 2)
        let phone = report.usableVariants.first { $0.device == .iPhone }
        tests.expectEqual(phone?.variant, .edgeToEdge)
        tests.expectEqual(phone?.orientations, [.portrait, .landscape])
    }

    tests.test("wrong game type is an error") {
        let json = Fixtures.skin(gameType: "com.rileytestut.delta.game.ds",
                                 iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
                                     portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: []))))
        let report = report(json)
        tests.expect(issue(report, .wrongGameType) != nil, "expected wrongGameType")
        tests.expectEqual(report?.isUsable, false)
    }

    tests.test("invalid identifiers are errors") {
        for identifier in ["nodots", "bad/id", ".leading", "has space", "..double", "-leading"] {
            let json = Fixtures.skin(identifier: identifier,
                                     iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
                                         portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: []))))
            let report = report(json)
            tests.expect(issue(report, .invalidIdentifier) != nil, "expected invalidIdentifier for \(identifier)")
        }
    }

    tests.test("missing name is an error") {
        let json = Fixtures.skin(name: "",
                                 iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
                                     portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: []))))
        tests.expect(issue(report(json), .invalidName) != nil, "expected invalidName")
    }

    tests.test("bad mapping size is an error") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 0, mappingHeight: 896, items: []))))
        tests.expect(issue(report(json), .badMappingSize) != nil, "expected badMappingSize")
    }

    tests.test("missing background artwork is an error") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [], assets: "{}"))))
        tests.expect(issue(report(json), .missingAsset) != nil, "expected missingAsset")
    }

    tests.test("missing referenced asset is an error") {
        let json = Fixtures.referenceSkin()
        guard let report = report(json, files: ["background.pdf"]) else { tests.fail("validation failed"); return }
        tests.expect(issue(report, .missingAsset, severity: .error) != nil, "expected missingAsset")
        tests.expectEqual(report.isUsable, false)
    }

    tests.test("screen count rules") {
        let three = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [],
                                           screens: [Fixtures.screen(x: 0, y: 0, width: 400, height: 240),
                                                     Fixtures.screen(x: 0, y: 300, width: 320, height: 240),
                                                     Fixtures.screen(x: 0, y: 600, width: 320, height: 240)]))))
        tests.expect(issue(report(three), .badScreens, severity: .error) != nil, "3 screens must be an error")

        let one = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [],
                                           screens: [Fixtures.screen(x: 0, y: 0, width: 400, height: 240)]))))
        tests.expect(issue(report(one), .badScreens, severity: .warning) != nil, "1 screen must be a warning")

        let zero = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: []))))
        tests.expect(issue(report(zero), .badScreens, severity: .warning) != nil, "0 screens must be a warning")
    }

    tests.test("only unsupported variants is an error") {
        let json = Fixtures.skin(iphone: Fixtures.device(duo: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 609, mappingHeight: 866, items: []))))
        tests.expect(issue(report(json), .unsupportedDevice) != nil, "expected unsupportedDevice")
    }

    tests.test("unsupported input is a warning, not an error") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"volume\"]", x: 10, y: 10, width: 20, height: 20)
            ]))))
        guard let report = report(json) else { tests.fail("validation failed"); return }
        tests.expect(issue(report, .unsupportedInput, severity: .warning) != nil, "expected unsupportedInput warning")
        tests.expect(report.isUsable, "a warning must not block the import")
    }

    tests.test("bad frames and thumbstick are errors") {
        let badFrame = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 0, y: 0, width: 0, height: 54)
            ]))))
        tests.expect(issue(report(badFrame), .badItemFrame) != nil, "expected badItemFrame")

        let badStick = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"up\":\"leftThumbstickUp\",\"down\":\"leftThumbstickDown\",\"left\":\"leftThumbstickLeft\",\"right\":\"leftThumbstickRight\"}",
                              x: 10, y: 10, width: 100, height: 100,
                              thumbstick: (name: "stick.pdf", width: 0, height: 0))
            ], assets: "{\"resizable\":\"background.pdf\"}"))))
        tests.expect(issue(report(badStick), .badThumbstick) != nil, "expected badThumbstick")
    }

    tests.test("oversized extendedEdges are an error") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 10, y: 10, width: 54, height: 54,
                              edges: (top: 2000, bottom: 0, left: 0, right: 0))
            ]))))
        tests.expect(issue(report(json), .badExtendedEdges) != nil, "expected badExtendedEdges")
    }
}

// MARK: - Device selection

private func selectionTests() {
    tests.test("iPhone prefers edgeToEdge") {
        guard let info = decoded(Fixtures.referenceSkin()) else { tests.fail("decode"); return }
        let selection = SkinSelection.select(info: info, context: phoneContext)
        tests.expectEqual(selection?.variant, .edgeToEdge)
        tests.expectEqual(selection?.device, .iPhone)
        tests.expectEqual(selection?.orientations, [.portrait, .landscape])
    }

    tests.test("iPhone falls back to standard") {
        let json = Fixtures.skin(iphone: Fixtures.device(standard: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 375, mappingHeight: 667, items: []))))
        guard let info = decoded(json) else { tests.fail("decode"); return }
        tests.expectEqual(SkinSelection.select(info: info, context: phoneContext)?.variant, .standard)
    }

    tests.test("iPad uses standard and ignores iPhone-only skins") {
        guard let reference = decoded(Fixtures.referenceSkin()) else { tests.fail("decode"); return }
        tests.expectEqual(SkinSelection.select(info: reference, context: tabletContext)?.variant, .standard)

        let phoneOnly = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: []))))
        guard let info = decoded(phoneOnly) else { tests.fail("decode"); return }
        tests.expect(SkinSelection.select(info: info, context: tabletContext) == nil,
                     "a phone-only skin must not be selected on iPad")
    }

    tests.test("orientation availability follows the JSON") {
        let portraitOnly = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: []))))
        guard let info = decoded(portraitOnly),
              let selection = SkinSelection.select(info: info, context: phoneContext) else {
            tests.fail("decode"); return
        }
        tests.expectEqual(selection.orientations, [.portrait])
    }

    tests.test("iPad Split View prefers the splitView representation") {
        let json = Fixtures.skin(ipad: Fixtures.device(
            standard: Fixtures.variant(portrait: Fixtures.orientation(mappingWidth: 609, mappingHeight: 812, items: [])),
            splitView: Fixtures.variant(portrait: Fixtures.orientation(mappingWidth: 375, mappingHeight: 667, items: []))))
        guard let info = decoded(json) else { return tests.fail("decode failed") }
        let split = SkinSelection.select(info: info,
                                         context: SkinDeviceContext(isPad: true,
                                                                    isEdgeToEdge: false,
                                                                    isSplitView: true))
        tests.expectEqual(split?.variant, .splitView)
        tests.expectEqual(split?.device, .iPad)
        let full = SkinSelection.select(info: info,
                                        context: SkinDeviceContext(isPad: true,
                                                                   isEdgeToEdge: false,
                                                                   isSplitView: false))
        tests.expectEqual(full?.variant, .standard)
        tests.expectEqual(SkinSelection.select(info: info, context: tabletContext)?.variant, .standard)
    }

    tests.test("a splitView-only iPad skin validates as usable") {
        let json = Fixtures.skin(ipad: Fixtures.device(
            splitView: Fixtures.variant(portrait: Fixtures.orientation(mappingWidth: 375, mappingHeight: 667, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 300, y: 600, width: 40, height: 40)
            ]))))
        guard let report = report(json) else { return tests.fail("validation failed") }
        tests.expect(report.isUsable, "an iPad splitView representation must be usable")
        guard let info = decoded(json) else { return tests.fail("decode failed") }
        tests.expectEqual(SkinSelection.select(info: info,
                                               context: SkinDeviceContext(isPad: true,
                                                                          isEdgeToEdge: false,
                                                                          isSplitView: true))?.variant,
                          .splitView)
    }
}

// MARK: - Frame

private func frameTests() {
    tests.test("skin frame is identity when the container equals the mapping") {
        let frame = SkinFrame(mappingSize: CGSize(width: 414, height: 896),
                              container: CGSize(width: 414, height: 896))
        tests.expectClose(Double(frame.scale), 1)
        tests.expectEqual(frame.origin, .zero)
        tests.expectEqual(frame.size, CGSize(width: 414, height: 896))
    }

    tests.test("skin frame letterboxes and centres") {
        let frame = SkinFrame(mappingSize: CGSize(width: 414, height: 896),
                              container: CGSize(width: 393, height: 852))
        tests.expectClose(Double(frame.scale), 393.0 / 414.0)
        tests.expectClose(Double(frame.size.width), 393)
        tests.expectClose(Double(frame.size.height), 896.0 * 393.0 / 414.0)
        tests.expectClose(Double(frame.origin.x), 0)
        tests.expectClose(Double(frame.origin.y), (852 - 896.0 * 393.0 / 414.0) / 2)
    }

    tests.test("skin frame handles a wider container") {
        let frame = SkinFrame(mappingSize: CGSize(width: 414, height: 896),
                              container: CGSize(width: 430, height: 932))
        tests.expectClose(Double(frame.scale), 430.0 / 414.0)
        tests.expectClose(Double(frame.origin.x), 0)
        tests.expectClose(Double(frame.origin.y), (932 - 896.0 * 430.0 / 414.0) / 2)
    }

    tests.test("invalid frame inputs produce an empty frame") {
        let frame = SkinFrame(mappingSize: .zero, container: CGSize(width: 100, height: 100))
        tests.expectEqual(frame.scale, 0)
        tests.expectEqual(frame.size, .zero)
    }
}

// MARK: - Geometry

private func geometryTests() {
    tests.test("layout resolves the reference portrait skin") {
        guard let layout = makeLayout() else { tests.fail("layout failed"); return }
        tests.expectEqual(layout.items.count, 14)
        tests.expectEqual(layout.orientation, .portrait)
        tests.expectEqual(layout.device, .iPhone)
        tests.expectEqual(layout.variant, .edgeToEdge)
        tests.expect(layout.screens != nil, "expected skin screens")
        tests.expectEqual(item(layout, kind: .touch) != nil, true)
        tests.expectEqual(item(layout, kind: .dpad) != nil, true)
    }

    tests.test("face buttons share one cluster size") {
        guard let layout = makeLayout() else { tests.fail("layout failed"); return }
        for key in [SkinControlKey.buttonA, .buttonB, .buttonX, .buttonY] {
            guard let placement = placement(layout, key) else {
                tests.fail("missing placement for \(key)"); continue
            }
            tests.expectClose(placement.size, 54.0 / 414.0, "size of \(key)")
        }
    }

    tests.test("shoulder buttons use the frame height") {
        guard let layout = makeLayout() else { tests.fail("layout failed"); return }
        tests.expectClose(placement(layout, .buttonL)?.size ?? 0, 32.0 / 414.0)
        tests.expectClose(placement(layout, .buttonR)?.size ?? 0, 32.0 / 414.0)
        let landscape = makeLayout(Fixtures.referenceSkin(), orientation: .landscape, container: landscapeContainer)
        tests.expectClose(placement(landscape, .buttonL)?.size ?? 0, 31.0 / 414.0)
    }

    tests.test("quick chips keep a tappable minimum") {
        guard let layout = makeLayout() else { tests.fail("layout failed"); return }
        tests.expectClose(placement(layout, .quickSave)?.size ?? 0, 0.07)
        tests.expectClose(placement(layout, .quickLoad)?.size ?? 0, 0.07)
        tests.expectClose(placement(layout, .quickSave)?.centerX ?? 0, 307.5 / 414.0)
        tests.expectClose(placement(layout, .quickSave)?.centerY ?? 0, 55.0 / 896.0)
    }

    tests.test("analog sticks use the longest side") {
        guard let layout = makeLayout() else { tests.fail("layout failed"); return }
        tests.expectClose(placement(layout, .circlePad)?.size ?? 0, 100.0 / 414.0)
        let landscape = makeLayout(orientation: .landscape, container: landscapeContainer)
        tests.expectClose(placement(landscape, .circlePad)?.size ?? 0, 115.0 / 414.0)
        tests.expectClose(placement(landscape, .circlePad)?.centerY ?? 0, 334.5 / 414.0)
    }

    tests.test("D-pad portraits use half width arms and quarter width offsets") {
        guard let layout = makeLayout() else { tests.fail("layout failed"); return }
        guard let up = placement(layout, .dpadUp),
              let down = placement(layout, .dpadDown),
              let left = placement(layout, .dpadLeft),
              let right = placement(layout, .dpadRight) else {
            tests.fail("missing D-pad arms"); return
        }
        tests.expectClose(up.centerX, 185.0 / 414.0)
        tests.expectClose(up.centerY, 742.5 / 896.0)
        tests.expectClose(down.centerY, 793.5 / 896.0)
        tests.expectClose(left.centerX, 159.5 / 414.0)
        tests.expectClose(right.centerX, 210.5 / 414.0)
        tests.expectClose(up.size, 51.0 / 414.0)
        tests.expectClose(up.opacity, 0.85)
    }

    tests.test("D-pad landscape uses the item width on both axes") {
        guard let landscape = makeLayout(orientation: .landscape, container: landscapeContainer) else {
            tests.fail("layout failed"); return
        }
        guard let up = placement(landscape, .dpadUp),
              let left = placement(landscape, .dpadLeft) else {
            tests.fail("missing D-pad arms"); return
        }
        tests.expectClose(up.centerX, 313.5 / 896.0)
        tests.expectClose(up.centerY, 314.25 / 414.0)
        tests.expectClose(left.centerX, 287.25 / 896.0)
        tests.expectClose(up.size, 52.5 / 414.0)
    }

    tests.test("menu is ignored when the skin also has HOME") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"homeMenu\"]", x: 100, y: 600, width: 34, height: 34),
                Fixtures.item(inputs: "[\"menu\"]", x: 200, y: 600, width: 34, height: 34)
            ]))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expectEqual(placement(layout, .settings)?.centerX, 117.0 / 414.0)
        let menuItem = layout.items.first { $0.inputs.allInputNames.contains("menu") }
        tests.expectEqual(menuItem?.kind, .passive)
        tests.expect(layout.warnings.contains { $0.code == .ignoredMenu }, "expected ignoredMenu warning")
    }

    tests.test("unsupported D-pad shape becomes passive") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"up\":\"a\",\"down\":\"b\",\"left\":\"x\",\"right\":\"y\"}",
                              x: 100, y: 700, width: 100, height: 100)
            ]))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expectEqual(layout.items.first?.kind, .passive)
        tests.expect(layout.warnings.contains { $0.code == .unsupportedInput }, "expected warning")
        tests.expectEqual(layout.controlPlacements.count, 0)
    }

    tests.test("D-pad direction names are recognised, not unsupported inputs") {
        // The AtomicPurple-shaped item: a direction map whose values are the
        // Delta direction names up/down/left/right. These are the D-pad's own
        // directions, not unknown controls (0.5.1 beta4 report).
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"up\":\"up\",\"down\":\"down\",\"left\":\"left\",\"right\":\"right\"}",
                              x: 134, y: 717, width: 102, height: 102)
            ]))))
        guard let report = report(json) else { tests.fail("validation failed"); return }
        tests.expect(report.isUsable, "the D-pad item must stay usable")
        tests.expect(issue(report, .unsupportedInput) == nil,
                     "D-pad direction names are not unsupported inputs")
        tests.expect(issue(report, .noControls) == nil, "the D-pad counts as a control")
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expectEqual(layout.items.first?.kind, .dpad)
        tests.expectEqual(layout.controlPlacements.count, 4)
    }

    tests.test("D-pad accepts the dpadUp/dpadDown/dpadLeft/dpadRight values") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"up\":\"dpadUp\",\"down\":\"dpadDown\",\"left\":\"dpadLeft\",\"right\":\"dpadRight\"}",
                              x: 134, y: 717, width: 102, height: 102)
            ]))))
        guard let report = report(json) else { tests.fail("validation failed"); return }
        tests.expect(report.isUsable, "the D-pad item must stay usable")
        tests.expect(issue(report, .unsupportedInput) == nil,
                     "the dpad-prefixed direction names are known")
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expectEqual(layout.items.first?.kind, .dpad)
        tests.expectEqual(layout.controlPlacements.count, 4)
    }

    tests.test("D-pad direction map keys accept the dpadUp spelling") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"dpadUp\":\"up\",\"dpadDown\":\"down\",\"dpadLeft\":\"left\",\"dpadRight\":\"right\"}",
                              x: 134, y: 717, width: 102, height: 102)
            ]))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expectEqual(layout.items.first?.kind, .dpad)
        tests.expect(!layout.warnings.contains { $0.code == .unsupportedInput },
                     "the aliased direction keys are not unknown inputs")
        tests.expectEqual(layout.controlPlacements.count, 4)
    }

    tests.test("D-pad directions used as list items map to the D-pad controls") {
        // A ManicSkin may declare the four D-pad directions as separate items
        // instead of one direction map; the names in both spellings must reach
        // the D-pad controls, not become passive items (0.5.1 beta4 report).
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"up\"]", x: 150, y: 700, width: 40, height: 40),
                Fixtures.item(inputs: "[\"down\"]", x: 150, y: 780, width: 40, height: 40),
                Fixtures.item(inputs: "[\"left\"]", x: 110, y: 740, width: 40, height: 40),
                Fixtures.item(inputs: "[\"right\"]", x: 190, y: 740, width: 40, height: 40)
            ]))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        let kinds = layout.items.map { $0.kind }
        tests.expect(kinds.contains(.button(.dpadUp)), "up should map to dpadUp")
        tests.expect(kinds.contains(.button(.dpadDown)), "down should map to dpadDown")
        tests.expect(kinds.contains(.button(.dpadLeft)), "left should map to dpadLeft")
        tests.expect(kinds.contains(.button(.dpadRight)), "right should map to dpadRight")
        tests.expectEqual(layout.controlPlacements.count, 4)
        tests.expect(!layout.warnings.contains { $0.code == .unsupportedInput },
                     "the direction names are known controls")
    }

    tests.test("an unknown input name only warns and never blocks the skin") {
        // 0.5.1 beta4: unknown names must stay warnings (the import report shows
        // them as notes), never a user-visible error that blocks the skin.
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 300, y: 700, width: 54, height: 54),
                Fixtures.item(inputs: "[\"mysteryInput\"]", x: 10, y: 10, width: 20, height: 20)
            ]))))
        guard let report = report(json) else { tests.fail("validation failed"); return }
        tests.expect(report.isUsable, "unknown inputs must not fail the import")
        let unknown = report.allIssues.first { $0.code == .unsupportedInput }
        guard let unknown else {
            tests.fail("expected an unsupportedInput note"); return
        }
        tests.expectEqual(unknown.severity, .warning)
    }

    tests.test("multi-input items import the first control") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\",\"b\"]", x: 300, y: 700, width: 54, height: 54)
            ]))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expectEqual(layout.items.first?.kind, .button(.buttonA))
        tests.expect(layout.warnings.contains { $0.code == .multiInput }, "expected multiInput warning")
        tests.expectEqual(layout.controlPlacements.count, 1)
    }

    tests.test("duplicate controls keep the first placement") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 100, y: 700, width: 54, height: 54),
                Fixtures.item(inputs: "[\"a\"]", x: 300, y: 700, width: 54, height: 54)
            ]))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expectEqual(layout.controlPlacements.count, 1)
        tests.expectClose(placement(layout, .buttonA)?.centerX ?? 0, 127.0 / 414.0)
    }

    tests.test("items over the bottom screen keep artwork but no touches") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            landscape: Fixtures.orientation(mappingWidth: 896, mappingHeight: 414, items: [
                Fixtures.item(inputs: "[\"reverseScreens\"]", x: 726, y: 271, width: 141, height: 105)
            ], screens: [
                Fixtures.screen(x: 193, y: 36, width: 512, height: 306),
                Fixtures.screen(x: 726, y: 271, width: 141, height: 105)
            ]))))
        guard let layout = makeLayout(json, orientation: .landscape, container: landscapeContainer) else {
            tests.fail("layout failed"); return
        }
        let reversing = layout.items.first
        tests.expectEqual(reversing?.isHiddenByScreenOverlap, true)
        tests.expect(layout.warnings.contains { $0.code == .itemOverlapsScreen }, "expected itemOverlapsScreen")
        tests.expect(placement(layout, .swapScreens) == nil, "the button must not intercept the touchscreen")
    }

    tests.test("layout returns nil for a missing orientation") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: []))))
        tests.expect(makeLayout(json, orientation: .landscape, container: landscapeContainer) == nil,
                     "landscape is not in the skin")
    }

    tests.test("layout keeps item artwork names") {
        guard let layout = makeLayout() else { tests.fail("layout failed"); return }
        let a = layout.items.first { $0.kind == .button(.buttonA) }
        tests.expectEqual(a?.assetName, "a.pdf")
        let circle = layout.items.first { $0.kind == .analog(.circlePad) }
        tests.expectEqual(circle?.thumbstick?.name, "thumbstick.pdf")
        tests.expectEqual(layout.backgroundAssetName, "background.pdf")
        tests.expectEqual(layout.assets?.resizable, "background.pdf")
    }

    tests.test("selected item artwork is kept for the pressed state") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 300, y: 700, width: 54, height: 54,
                              asset: "a.pdf", selectedAsset: "a-selected.pdf")
            ]))))
        guard let layout = makeLayout(json), let item = layout.items.first else {
            tests.fail("layout failed"); return
        }
        tests.expectEqual(item.assetName, "a.pdf")
        tests.expectEqual(item.selectedAssetName, "a-selected.pdf")
        tests.expect(item.hasArtwork, "the item with an asset must report artwork")
    }

    tests.test("layout exposes translucent and every declared control") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 300, y: 700, width: 54, height: 54),
                Fixtures.item(inputs: "[\"l2\"]", x: 10, y: 10, width: 30, height: 30),
                Fixtures.item(inputs: "{\"up\":\"up\",\"down\":\"down\",\"left\":\"left\",\"right\":\"right\"}",
                              x: 100, y: 700, width: 100, height: 100),
                Fixtures.item(inputs: "{\"up\":\"leftThumbstickUp\",\"down\":\"leftThumbstickDown\",\"left\":\"leftThumbstickLeft\",\"right\":\"leftThumbstickRight\"}",
                              x: 20, y: 600, width: 100, height: 100),
                Fixtures.item(inputs: "{\"x\":\"touchScreenX\",\"y\":\"touchScreenY\"}",
                              x: 0, y: 300, width: 400, height: 400)
            ], screens: [
                Fixtures.screen(x: 0, y: 64, width: 414, height: 248),
                Fixtures.screen(x: 0, y: 312, width: 414, height: 311)
            ], translucent: true))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expect(layout.translucent, "translucent must reach the renderer")
        let declared = layout.declaredControlKeys
        tests.expect(declared.contains(.buttonA), "the A button item declares buttonA")
        tests.expect(declared.contains(.buttonZL), "an artless item still declares its control")
        tests.expect(declared.contains(.dpadUp) && declared.contains(.dpadLeft), "the dpad item declares the dpad directions")
        tests.expect(declared.contains(.circlePad), "the stick item declares the circle pad")
        tests.expect(!declared.contains(.cStick), "nothing declares the C-stick")
    }

    tests.test("touch item hit area uses the lower screen outputFrame") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"x\":\"touchScreenX\",\"y\":\"touchScreenY\"}",
                              x: 10, y: 10, width: 50, height: 50)
            ], screens: [
                Fixtures.screen(x: 0, y: 64, width: 414, height: 248),
                Fixtures.screen(x: 40, y: 312, width: 295, height: 221)
            ]))))
        guard let layout = makeLayout(json), let touch = layout.items.first,
              let bottom = layout.screens?.bottom else {
            tests.fail("layout failed"); return
        }
        tests.expectEqual(touch.kind, .touch)
        tests.expectEqual(touch.frame, bottom)
        tests.expectEqual(touch.hitFrame, bottom)
    }

    tests.test("ManicEMU switch animation and sound fields are decoded") {
        let animation = "{\"type\":\"spring\",\"begin\":{\"x\":0,\"y\":2,\"width\":20,\"height\":20},\"end\":{\"x\":0,\"y\":18,\"width\":20,\"height\":20}}"
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"menu\"]", x: 200, y: 700, width: 40, height: 20,
                              animation: animation, selfRetracting: true, sound: "click")
            ]))))
        guard let layout = makeLayout(json), let item = layout.items.first else {
            tests.fail("layout failed"); return
        }
        tests.expectEqual(item.animation?.type, "spring")
        tests.expectEqual(item.animation?.isSupported, true)
        tests.expectEqual(item.selfRetracting, true)
        tests.expectEqual(item.animation?.end?.y, 18)
    }

    tests.test("a splitView skin lays out in the window stage") {
        let json = Fixtures.skin(ipad: Fixtures.device(
            splitView: Fixtures.variant(portrait: Fixtures.orientation(mappingWidth: 375, mappingHeight: 667, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 300, y: 600, width: 40, height: 40)
            ]))))
        guard let info = decoded(json),
              let selection = SkinSelection.select(info: info,
                                                   context: SkinDeviceContext(isPad: true,
                                                                              isEdgeToEdge: false,
                                                                              isSplitView: true)) else {
            return tests.fail("selection failed")
        }
        let layout = SkinGeometry.layout(info: info,
                                         selection: selection,
                                         orientation: .portrait,
                                         container: CGSize(width: 375, height: 667))
        guard let layout else { return tests.fail("layout failed") }
        tests.expectEqual(layout.frame.containerSize, CGSize(width: 375, height: 667))
        tests.expectClose(Double(layout.frame.scale), 1, tolerance: 0.001)
        tests.expectEqual(layout.items.first?.kind, .button(.buttonA))
    }

    tests.test("the skin debug flag enables hitbox debugging") {
        let json = Fixtures.skin(debug: true,
                                 iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
                                    portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                                        Fixtures.item(inputs: "[\"a\"]", x: 300, y: 700,
                                                      width: 54, height: 54)
                                    ]))))
        guard let layout = makeLayout(json) else { return tests.fail("layout failed") }
        tests.expect(layout.debugHitboxes, "info.json debug must reach the renderer")
    }

    tests.test("switch animation resolves begin/end frames relative to the item") {
        let animation = "{\"type\":\"spring\",\"begin\":{\"x\":0,\"y\":2,\"width\":20,\"height\":20},\"end\":{\"x\":0,\"y\":18,\"width\":20,\"height\":20}}"
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "[\"menu\"]", x: 100, y: 200, width: 40, height: 20,
                              animation: animation, selfRetracting: true)
            ]))))
        guard let layout = makeLayout(json), let item = layout.items.first else {
            return tests.fail("layout failed")
        }
        guard let animationRects = item.switchAnimationRects(skinScale: layout.frame.scale) else {
            return tests.fail("missing switch animation")
        }
        tests.expectClose(Double(animationRects.begin.minX), 100, tolerance: 0.01)
        tests.expectClose(Double(animationRects.begin.minY), 202, tolerance: 0.01)
        tests.expectClose(Double(animationRects.begin.width), 20, tolerance: 0.01)
        tests.expectClose(Double(animationRects.end.minY), 218, tolerance: 0.01)
        let middle = animationRects.rect(progress: 0.5)
        tests.expectClose(Double(middle.minY), 210, tolerance: 0.01)
        tests.expectEqual(item.selfRetracting, true)
    }
}

// MARK: - Screens

private func screenTests() {
    tests.test("reference screens map to normalised rectangles") {
        guard let screens = makeLayout()?.screens else { tests.fail("missing screens"); return }
        tests.expectClose(screens.normalizedTop.x, 0)
        tests.expectClose(screens.normalizedTop.y, 64.0 / 896.0)
        tests.expectClose(screens.normalizedTop.width, 1)
        tests.expectClose(screens.normalizedTop.height, 248.0 / 896.0)
        tests.expectClose(screens.normalizedBottom.y, 312.0 / 896.0)
        tests.expectClose(screens.normalizedBottom.height, 311.0 / 896.0)
        tests.expectEqual(screens.hasAspectMismatch, false)
        tests.expectEqual(screens.top, CGRect(x: 0, y: 64, width: 414, height: 248))
    }

    tests.test("an aspect mismatch is reported but the skin rectangle is kept") {
        // 0.5.1 beta6: the format stretches the picture into outputFrame; the
        // importer must never move/resize the skin's rectangle (that moved the
        // picture away from the skin art). A warning is still recorded.
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [], screens: [
                Fixtures.screen(x: 0, y: 0, width: 400, height: 300),
                Fixtures.screen(x: 0, y: 400, width: 400, height: 300)
            ]))))
        guard let layout = makeLayout(json), let screens = layout.screens else {
            tests.fail("layout failed"); return
        }
        tests.expectEqual(screens.hasAspectMismatch, true)
        tests.expectClose(Double(screens.top.width), 400, "the skin rectangle width is kept")
        tests.expectClose(Double(screens.top.height), 300, "the skin rectangle height is kept")
        tests.expectClose(Double(screens.top.minY), 0, "the skin rectangle origin is kept")
        tests.expect(layout.warnings.contains { $0.code == .screenAspectMismatch }, "expected aspect warning")
    }

    tests.test("AtomicPurple portrait screens with DS-style inputFrames are accepted") {
        // 0.5.1 beta6 regression fixture: a real ManicSkin 3DS package mixes DS
        // template inputFrames (top 400x240, bottom 300x400) with 4:3
        // outputFrames. 3DS uses only the outputFrame: the inputFrame aspect must
        // never reject the screens or the skin artwork.
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"x\":\"touchScreenX\",\"y\":\"touchScreenY\"}",
                              x: 11, y: 285, width: 392, height: 293)
            ], screens: [
                Fixtures.screen(x: 11, y: 51, width: 392, height: 234,
                                inputWidth: 400, inputHeight: 240),
                Fixtures.screen(x: 11, y: 285, width: 392, height: 293,
                                inputWidth: 300, inputHeight: 400, inputY: 240)
            ]))))
        guard let layout = makeLayout(json, container: CGSize(width: 375, height: 812)),
              let screens = layout.screens else {
            tests.fail("the AtomicPurple screens must be accepted"); return
        }
        guard let report = report(json) else {
            tests.fail("the AtomicPurple skin must validate"); return
        }
        tests.expect(report.isUsable, "the DS-style inputFrames must not make the skin unusable")
        tests.expect(!report.errors.contains { $0.code == .badScreens },
                     "the inputFrame shape must not raise a screens error")
        tests.expectEqual(screens.hasAspectMismatch, false)
        tests.expectClose(Double(screens.top.width), 392 * (375.0 / 414.0), tolerance: 0.01)
        tests.expectClose(Double(screens.bottom.height), 293 * (375.0 / 414.0), tolerance: 0.01)
        // The touch item hit area follows the lower outputFrame.
        tests.expectEqual(layout.items.first?.hitFrame, screens.bottom)
    }

    tests.test("AtomicPurple landscape screens with DS-style inputFrames are accepted") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            landscape: Fixtures.orientation(mappingWidth: 896, mappingHeight: 414, items: [
                Fixtures.item(inputs: "[\"a\"]", x: 827, y: 109, width: 46, height: 46)
            ], screens: [
                Fixtures.screen(x: 193, y: 36, width: 512, height: 306,
                                inputWidth: 256, inputHeight: 192),
                Fixtures.screen(x: 726, y: 271, width: 141, height: 105,
                                inputWidth: 400, inputHeight: 300, inputY: 192)
            ]))))
        guard let layout = makeLayout(json,
                                      orientation: .landscape,
                                      container: landscapeContainer),
              let screens = layout.screens else {
            tests.fail("the AtomicPurple landscape screens must be accepted"); return
        }
        tests.expectEqual(screens.hasAspectMismatch, false)
        tests.expectClose(Double(screens.normalizedTop.width), 512.0 / 896.0, tolerance: 0.001)
        tests.expectClose(Double(screens.normalizedBottom.height), 105.0 / 414.0, tolerance: 0.001)
    }

    tests.test("overlapping screens disable the skin screen layout") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [], screens: [
                Fixtures.screen(x: 0, y: 100, width: 400, height: 240),
                Fixtures.screen(x: 0, y: 200, width: 320, height: 240)
            ]))))
        guard let layout = makeLayout(json) else { tests.fail("layout failed"); return }
        tests.expect(layout.screens == nil, "overlapping screens must not be used")
        tests.expect(layout.warnings.contains { $0.code == .screenOverlap }, "expected screenOverlap")
    }

    tests.test("screen filters are decoded and reported as ignored on the GPU path") {
        let filters = "[{\"name\":\"CIGaussianBlur\",\"parameters\":{\"inputRadius\":12}},{\"name\":\"CIColorControls\",\"parameters\":{\"inputBrightness\":-0.15}}]"
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [], screens: [
                Fixtures.screen(x: 0, y: 64, width: 414, height: 248, filters: filters),
                Fixtures.screen(x: 0, y: 312, width: 414, height: 311)
            ]))))
        guard let info = decoded(json),
              let variant = info.variant(device: .iPhone, kind: .edgeToEdge),
              let screen = variant.orientation(.portrait)?.screens?.first else {
            return tests.fail("decode failed")
        }
        tests.expectEqual(screen.filters?.count, 2)
        tests.expectEqual(screen.filters?.first?.name, "CIGaussianBlur")
        tests.expectEqual(screen.filters?.first?.parameters?["inputRadius"]?.doubleValue, 12)
        guard let report = report(json) else { return tests.fail("validation failed") }
        tests.expect(report.isUsable, "an ignored filter must not block the import")
        tests.expect(issue(report, .ignoredFilters, severity: .warning) != nil,
                     "expected the ignoredFilters warning")
        tests.expect(makeLayout(json)?.screens != nil, "the screen layout must still be usable")
    }
}

// MARK: - Hit testing

private func hitTestingTests() {
    tests.test("D-pad 3x3 cell mapping") {
        guard let layout = makeLayout(), let dpad = item(layout, kind: .dpad) else {
            tests.fail("missing D-pad"); return
        }
        let frame = dpad.frame
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.midX, y: frame.midY), item: dpad), .neutral)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.midX, y: frame.minY + 1), item: dpad), .up)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.midX, y: frame.maxY - 1), item: dpad), .down)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.minX + 1, y: frame.midY), item: dpad), .left)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.maxX - 1, y: frame.midY), item: dpad), .right)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.minX + 1, y: frame.minY + 1), item: dpad), .upLeft)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.maxX - 1, y: frame.maxY - 1), item: dpad), .downRight)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: frame.minX - 20, y: frame.midY), item: dpad), nil)
    }

    tests.test("extended edges widen the hit frame") {
        let json = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 414, mappingHeight: 896, items: [
                Fixtures.item(inputs: "{\"up\":\"up\",\"down\":\"down\",\"left\":\"left\",\"right\":\"right\"}",
                              x: 100, y: 700, width: 100, height: 100,
                              edges: (top: 10, bottom: 10, left: 10, right: 10))
            ], screens: [Fixtures.screen(x: 0, y: 0, width: 400, height: 240),
                          Fixtures.screen(x: 0, y: 300, width: 320, height: 240)]))))
        guard let layout = makeLayout(json), let dpad = layout.items.first else {
            tests.fail("layout failed"); return
        }
        tests.expectEqual(dpad.hitFrame, CGRect(x: 90, y: 690, width: 120, height: 120))
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: 150, y: 695), item: dpad), .up)
        tests.expectEqual(SkinHitTesting.dpadCell(at: CGPoint(x: 150, y: 685), item: dpad), nil)
    }

    tests.test("stick vector is normalised and clamped") {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let centre = SkinHitTesting.stickVector(at: CGPoint(x: 50, y: 50), frame: frame)
        tests.expectClose(Double(centre.dx), 0)
        tests.expectClose(Double(centre.dy), 0)
        let right = SkinHitTesting.stickVector(at: CGPoint(x: 100, y: 50), frame: frame)
        tests.expectClose(Double(right.dx), 1)
        let up = SkinHitTesting.stickVector(at: CGPoint(x: 50, y: 0), frame: frame)
        tests.expectClose(Double(up.dy), 1)
        let corner = SkinHitTesting.stickVector(at: CGPoint(x: 150, y: 150), frame: frame)
        let length = (Double(corner.dx * corner.dx + corner.dy * corner.dy)).squareRoot()
        tests.expectClose(length, 1.0, tolerance: 0.001)
        tests.expect(Double(corner.dx) > 0, "corner points down-right")
        tests.expect(Double(corner.dy) < 0, "corner points down-right")
    }

    tests.test("thumbstick artwork follows the stick") {
        // The knob travels half the touch frame per axis (the touch can reach
        // the frame edge). 0.5.1: the old (frame - art)/2 travel was zero for a
        // knob as large as its frame, so the artwork never moved.
        let frame = CGRect(x: 18, y: 690, width: 100, height: 100)
        let centre = SkinHitTesting.thumbstickArtCenter(frame: frame, vector: .zero)
        tests.expectEqual(centre, CGPoint(x: 68, y: 740))
        let right = SkinHitTesting.thumbstickArtCenter(frame: frame, vector: CGVector(dx: 1, dy: 0))
        tests.expectEqual(right, CGPoint(x: 118, y: 740))
        let up = SkinHitTesting.thumbstickArtCenter(frame: frame, vector: CGVector(dx: 0, dy: 1))
        tests.expectEqual(up, CGPoint(x: 68, y: 690))
    }
}

// MARK: - Asset selector

private func assetSelectorTests() {
    tests.test("resizable pdf wins over png sizes") {
        let assets = SkinAssets(resizable: "bg.pdf", small: "s.png", medium: "m.png", large: "l.png")
        tests.expectEqual(SkinAssetSelector.backgroundName(in: assets, sizeClass: .small), "bg.pdf")
        tests.expectEqual(SkinAssetSelector.backgroundName(in: assets, sizeClass: .large), "bg.pdf")
    }

    tests.test("png size classes fall back") {
        let assets = SkinAssets(resizable: nil, small: nil, medium: nil, large: "l.png")
        tests.expectEqual(SkinAssetSelector.backgroundName(in: assets, sizeClass: .small), "l.png")
        tests.expectEqual(SkinAssetSelector.backgroundName(in: nil, sizeClass: .small), nil)
    }
}
