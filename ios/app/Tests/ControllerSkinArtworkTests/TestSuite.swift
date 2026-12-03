//
//  TestSuite.swift
//  Skin artwork unit tests: pure geometry, asset path safety, the even-odd
//  background mask, the screen picture rectangles and the M5 presentation rules.
//

import CoreGraphics
import Foundation

func runControllerSkinArtworkTests() {

    // MARK: Render pixel budget

    tests.test("pixelSize: full-screen background at 3x fits the budget exactly") {
        let size = SkinArtworkGeometry.pixelSize(
            forPointSize: CGSize(width: 414, height: 896),
            displayScale: 3,
            budget: .background
        )
        tests.expectEqual(size, CGSize(width: 1242, height: 2688))
    }

    tests.test("pixelSize: an oversized target is clamped to 4096 px / 16 MP") {
        guard let size = SkinArtworkGeometry.pixelSize(
            forPointSize: CGSize(width: 2000, height: 6000),
            displayScale: 3,
            budget: .background
        ) else { return tests.fail("expected a clamped size") }
        tests.expect(max(size.width, size.height) <= 4096,
                     "long side \(size.width)x\(size.height) exceeds 4096")
        tests.expect(size.width * size.height <= 16_000_000,
                     "pixels \(size.width * size.height) exceed the cap")
        let aspect = size.width / size.height
        tests.expectClose(Double(aspect), 2000.0 / 6000.0, tolerance: 0.01)
    }

    tests.test("pixelSize: item artwork uses the smaller cap") {
        guard let size = SkinArtworkGeometry.pixelSize(
            forPointSize: CGSize(width: 1000, height: 1000),
            displayScale: 3,
            budget: .item
        ) else { return tests.fail("expected a size") }
        tests.expect(max(size.width, size.height) <= 2048,
                     "item long side \(size.width)x\(size.height) exceeds 2048")
        tests.expect(size.width * size.height <= 4_194_304,
                     "item pixels \(size.width * size.height) exceed 4 MP")
    }

    tests.test("pixelSize: empty or non-finite input is rejected") {
        let invalid: [CGSize] = [.zero,
                                 CGSize(width: -10, height: 20),
                                 CGSize(width: CGFloat.nan, height: 20),
                                 CGSize(width: 20, height: CGFloat.infinity)]
        for pointSize in invalid {
            tests.expectNil(SkinArtworkGeometry.pixelSize(forPointSize: pointSize,
                                                          displayScale: 3,
                                                          budget: .item),
                            "pointSize \(pointSize)")
        }
        tests.expectNil(SkinArtworkGeometry.pixelSize(
            forPointSize: CGSize(width: 10, height: 10),
            displayScale: 0,
            budget: .item
        ))
    }

    tests.test("isSourceSizeAllowed: 4096 px sides but <= 16 MP; bigger sources rejected") {
        tests.expect(SkinArtworkGeometry.isSourceSizeAllowed(CGSize(width: 4000, height: 4000)))
        tests.expect(!SkinArtworkGeometry.isSourceSizeAllowed(CGSize(width: 4096, height: 4096)),
                     "16.7 MP source should be rejected")
        tests.expect(!SkinArtworkGeometry.isSourceSizeAllowed(CGSize(width: 5000, height: 10)),
                     "5000 px side should be rejected")
        tests.expect(!SkinArtworkGeometry.isSourceSizeAllowed(.zero))
        tests.expect(!SkinArtworkGeometry.isSourceSizeAllowed(CGSize(width: CGFloat.nan, height: 10)))
    }

    // MARK: Asset path safety

    tests.test("assetURL: flat PDF/PNG names resolve inside the package directory") {
        let directory = URL(fileURLWithPath: "/tmp/3ds2apple-skin-fixture", isDirectory: true)
        for name in ["A.pdf", "thumbstick.png", "btn-a.PDF", "iphone_edgetoedge_portrait.png"] {
            guard let url = SkinArtworkGeometry.assetURL(named: name, in: directory) else {
                tests.fail("expected \(name) to resolve")
                continue
            }
            tests.expectEqual(url.lastPathComponent, name)
            tests.expect(url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path))
        }
    }

    tests.test("assetURL: path traversal, absolute paths and other types are rejected") {
        let directory = URL(fileURLWithPath: "/tmp/3ds2apple-skin-fixture", isDirectory: true)
        let rejected = ["", "   ", "../evil.pdf", "sub/A.pdf", "/etc/evil.pdf",
                        "a\\b.pdf", ".hidden.pdf", "x.svg", "x.pdf.enc", ".."]
        for name in rejected {
            tests.expectNil(SkinArtworkGeometry.assetURL(named: name, in: directory),
                            "name \(name)")
        }
    }

    tests.test("SkinScreenPresentation: placements match the normalised skin screens") {
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(
            screens: Fixtures.consoleScreens
        )), let presentation = SkinScreenPresentation(layout: layout) else {
            return tests.fail("expected a presentation")
        }
        guard let screens = layout.screens else { return tests.fail("expected screens") }
        tests.expectClose(presentation.top.placement.x, screens.normalizedTop.x)
        tests.expectClose(presentation.top.placement.y, screens.normalizedTop.y)
        tests.expectClose(presentation.top.placement.width, screens.normalizedTop.width)
        tests.expectClose(presentation.top.placement.height, screens.normalizedTop.height)
        tests.expectClose(presentation.bottom.placement.y, screens.normalizedBottom.y)

        // 0.5.1 beta6: the console picture is stretched to the skin outputFrame,
        // so the picture rectangle is the placement rectangle (no aspect fit).
        let container = Fixtures.container
        tests.expectEqual(presentation.top.pictureRect(in: container),
                          presentation.top.placementRect(in: container))
        tests.expectEqual(presentation.bottom.pictureRect(in: container),
                          presentation.bottom.placementRect(in: container))
        let topPicture = presentation.top.pictureRect(in: container)
        tests.expectClose(Double(topPicture.width), Double(screens.top.width))
        tests.expectClose(Double(topPicture.height), Double(screens.top.height))
    }

    tests.test("SkinScreenPresentation: a skin without screens has no presentation") {
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(screens: nil)) else {
            return tests.fail("expected a layout")
        }
        tests.expectNil(SkinScreenPresentation(layout: layout))
    }

    tests.test("SkinScreenPresentation: aspect mismatch is reported but stretched, not corrected") {
        // 0.5.1 beta6: a 414x300 top screen (far from 5:3) keeps its rectangle;
        // the picture is stretched into it and the flag only reports the mismatch.
        let screens = [Fixtures.screen(x: 0, y: 40, width: 414, height: 300),
                       Fixtures.screen(x: 0, y: 400, width: 414, height: 311)]
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(screens: screens)),
              let presentation = SkinScreenPresentation(layout: layout) else {
            return tests.fail("expected a presentation")
        }
        tests.expect(presentation.hasAspectMismatch, "expected the aspect mismatch flag")
        let container = Fixtures.container
        tests.expectClose(Double(presentation.top.pictureRect(in: container).height), 300)
        tests.expectEqual(presentation.top.pictureRect(in: container),
                          presentation.top.placementRect(in: container))
    }

    tests.test("SkinScreenPresentation: pictureRects returns both holes in stage points") {
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(
            screens: Fixtures.consoleScreens
        )), let presentation = SkinScreenPresentation(layout: layout) else {
            return tests.fail("expected a presentation")
        }
        let holes = presentation.pictureRects(in: Fixtures.container)
        tests.expectEqual(holes.count, 2)
        tests.expect(holes[0].height > 0 && holes[1].height > 0)
        tests.expect(holes[0].maxY <= holes[1].minY,
                     "the top picture should stay above the bottom one")
    }

    tests.test("SkinScreenPresentation: real AtomicPurple screens stretch to the outputFrame") {
        // Real ManicSkin 3DS values: DS-style inputFrames (400x240 / 300x400)
        // must not affect the picture. The presentation must exist and the
        // picture rectangles must be the skin outputFrames, so a background
        // layer can punch exactly those rectangles.
        let screens = [Fixtures.screen(x: 11, y: 51, width: 392, height: 234,
                                       inputWidth: 400, inputHeight: 240),
                       Fixtures.screen(x: 11, y: 285, width: 392, height: 293,
                                       inputWidth: 300, inputHeight: 400)]
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(screens: screens)),
              let presentation = SkinScreenPresentation(layout: layout) else {
            return tests.fail("the AtomicPurple presentation must exist")
        }
        let container = Fixtures.container
        let holes = presentation.pictureRects(in: container)
        tests.expectEqual(holes.count, 2)
        let scale = layout.frame.scale
        let origin = layout.frame.origin
        tests.expectClose(Double(holes[0].minX), Double(origin.x + 11 * scale), tolerance: 0.01)
        tests.expectClose(Double(holes[0].minY), Double(origin.y + 51 * scale), tolerance: 0.01)
        tests.expectClose(Double(holes[0].width), Double(392 * scale), tolerance: 0.01)
        tests.expectClose(Double(holes[1].minY), Double(origin.y + 285 * scale), tolerance: 0.01)
        tests.expectClose(Double(holes[1].height), Double(293 * scale), tolerance: 0.01)
        tests.expect(!presentation.hasAspectMismatch,
                     "a 4:3 outputFrame must not be flagged when the inputFrame is DS-shaped")
    }

    tests.test("SkinBackgroundComposition: normal skins punch the outputFrames, translucent skins keep the layer") {
        // Normal skin: the background is above the opaque picture stage, so the
        // two outputFrames are the holes that let the picture through.
        guard let normal = Fixtures.layout(portrait: Fixtures.orientation(
            screens: Fixtures.consoleScreens
        )) else { return tests.fail("expected a layout") }
        let holes = SkinBackgroundComposition.holes(for: normal)
        tests.expectEqual(holes.count, 2)
        guard let presentation = SkinScreenPresentation(layout: normal) else {
            return tests.fail("expected a presentation")
        }
        tests.expectEqual(holes, presentation.pictureRects(in: Fixtures.container))

        // Translucent overlay skin: its own alpha is the mask, no holes.
        let translucent = SkinLayout(frame: normal.frame,
                                     device: normal.device,
                                     variant: normal.variant,
                                     orientation: normal.orientation,
                                     items: normal.items,
                                     screens: normal.screens,
                                     controlPlacements: normal.controlPlacements,
                                     backgroundAssetName: normal.backgroundAssetName,
                                     assets: normal.assets,
                                     translucent: true,
                                     warnings: normal.warnings)
        tests.expect(SkinBackgroundComposition.holes(for: translucent).isEmpty,
                     "a translucent skin keeps its whole background layer")
    }

    // MARK: M5 presentation rules

    tests.test("SkinScreenMode: inactive by default and when artwork is off") {
        tests.expect(!SkinScreenMode.inactive.isArtworkActive)
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(
            screens: Fixtures.consoleScreens
        )) else { return tests.fail("expected a layout") }
        let disabled = SkinScreenMode(portraitLayout: layout, artworkEnabled: false)
        tests.expect(!disabled.isArtworkActive)
        tests.expectNil(disabled.presentation(for: .portrait))
        tests.expectEqual(disabled.policy(for: .portrait), SkinScreenPresentationPolicy.inactive)
        tests.expectNil(disabled.screenEditingNotice(for: .portrait))
    }

    tests.test("SkinScreenMode: the skin forces upright, no swap, no aspect, no integer scale") {
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(
            screens: Fixtures.consoleScreens
        )) else { return tests.fail("expected a layout") }
        let mode = SkinScreenMode(portraitLayout: layout,
                                  artworkEnabled: true,
                                  skinName: "Fixture")
        tests.expect(mode.isArtworkActive(for: .portrait))
        tests.expectNil(mode.presentation(for: .landscape), "no landscape layout")
        let policy = mode.policy(for: .portrait)
        tests.expect(policy.forcesUprightRotation)
        tests.expect(policy.forcesSwapScreensOff)
        tests.expect(policy.ignoresScreenAspect)
        tests.expect(policy.forcesIntegerScalingOff)
        tests.expect(policy.disablesScreenLayoutEditing)
        guard let notice = mode.screenEditingNotice(for: .portrait) else {
            return tests.fail("expected the screen editing notice")
        }
        tests.expectEqual(notice.skinName, "Fixture")
    }

    tests.test("SkinScreenMode: resolve builds both directions from the imported skin") {
        let portrait = Fixtures.orientation(screens: Fixtures.consoleScreens)
        let landscape = Fixtures.orientation(mappingSize: SkinSize(width: 896, height: 414),
                                             screens: [Fixtures.screen(x: 52, y: 0, width: 589, height: 353),
                                                       Fixtures.screen(x: 641, y: 0, width: 209, height: 157)])
        let info = Fixtures.info(portrait: portrait, landscape: landscape)
        guard let selection = Fixtures.selection(for: info) else {
            return tests.fail("expected a device selection")
        }
        let mode = SkinScreenMode.resolve(
            info: info,
            selection: selection,
            artworkEnabled: true,
            skinName: "Fixture",
            portraitContainer: CGSize(width: 414, height: 896),
            landscapeContainer: CGSize(width: 896, height: 414)
        )
        tests.expect(mode.isArtworkActive(for: .portrait))
        tests.expect(mode.isArtworkActive(for: .landscape))
        tests.expectNotNil(mode.presentation(for: .portrait))
        tests.expectNotNil(mode.presentation(for: .landscape))
    }

    tests.test("SkinScreenMode: layout(info:selection:orientation:container:) guards") {
        let info = Fixtures.info(portrait: Fixtures.orientation(screens: Fixtures.consoleScreens))
        guard let selection = Fixtures.selection(for: info) else {
            return tests.fail("expected a device selection")
        }
        tests.expectNotNil(SkinScreenMode.layout(
            info: info,
            selection: selection,
            orientation: .portrait,
            container: Fixtures.container
        ))
        tests.expectNil(SkinScreenMode.layout(
            info: info,
            selection: selection,
            orientation: .landscape,
            container: Fixtures.container
        ))
        tests.expectNil(SkinScreenMode.layout(
            info: info,
            selection: selection,
            orientation: .portrait,
            container: .zero
        ))
        tests.expectNil(SkinScreenMode.layout(
            info: nil,
            selection: selection,
            orientation: .portrait,
            container: Fixtures.container
        ))
    }

    // MARK: Item artwork canvas

    tests.test("artworkExtent: a thumbstick larger than its range frame widens the canvas") {
        let item = Fixtures.stickItem(
            x: 59, y: 663, width: 98, height: 98,
            inputMap: ["up": "leftThumbstickUp", "down": "leftThumbstickDown",
                       "left": "leftThumbstickLeft", "right": "leftThumbstickRight"],
            thumbstickName: "thumbstick.pdf",
            thumbstickWidth: 175,
            thumbstickHeight: 175
        )
        guard let layout = Fixtures.layout(portrait: Fixtures.orientation(items: [item])),
              let layoutItem = layout.items.first else {
            return tests.fail("expected a layout item")
        }
        let extent = SkinArtworkGeometry.artworkExtent(for: layoutItem, skinScale: layout.frame.scale)
        // The artwork canvas now covers the knob's whole travel (half the 98 pt
        // frame per axis), so it is 175 + 2 * 49 wide and tall.
        tests.expectClose(Double(extent.width), 273, tolerance: 0.01)
        tests.expectClose(Double(extent.height), 273, tolerance: 0.01)
        tests.expectClose(Double(extent.midX), 59 + 49, tolerance: 0.01)
        tests.expectClose(Double(extent.midY), 663 + 49, tolerance: 0.01)
        tests.expect(extent.contains(layoutItem.frame))
    }

    tests.test("thumbstickArtCenter: the knob follows the stick vector over the frame") {
        // The Atomic-purple/ManicSkin case: a 175 pt knob inside a 98 pt frame.
        // The old (frame - art) / 2 travel was negative for this shape, so the
        // knob never moved (0.5.1 beta3 report).
        let frame = CGRect(x: 59, y: 663, width: 98, height: 98)
        let centre = SkinHitTesting.thumbstickArtCenter(frame: frame, vector: .zero)
        tests.expectClose(Double(centre.x), frame.midX, tolerance: 0.01)
        tests.expectClose(Double(centre.y), frame.midY, tolerance: 0.01)
        let right = SkinHitTesting.thumbstickArtCenter(frame: frame,
                                                       vector: CGVector(dx: 1, dy: 0))
        tests.expectClose(Double(right.x), frame.midX + 49, tolerance: 0.01)
        tests.expectClose(Double(right.y), frame.midY, tolerance: 0.01)
        let up = SkinHitTesting.thumbstickArtCenter(frame: frame,
                                                    vector: CGVector(dx: 0, dy: 1))
        tests.expectClose(Double(up.x), frame.midX, tolerance: 0.01)
        tests.expectClose(Double(up.y), frame.midY - 49, tolerance: 0.01)
        let diagonal = SkinHitTesting.thumbstickArtCenter(
            frame: frame,
            vector: SkinHitTesting.stickVector(at: CGPoint(x: frame.maxX, y: frame.minY),
                                               frame: frame)
        )
        tests.expect(diagonal.x > frame.midX && diagonal.y < frame.midY,
                     "diagonal stick vector should move the knob right and up")
    }

    tests.test("thumbstickArtSize: scales the mappingSize artwork with the skin frame") {
        let thumbstick = SkinThumbstick(name: "thumbstick.pdf", width: 175, height: 90)
        tests.expectEqual(SkinArtworkGeometry.thumbstickArtSize(thumbstick, skinScale: 1),
                          CGSize(width: 175, height: 90))
        tests.expectEqual(SkinArtworkGeometry.thumbstickArtSize(thumbstick, skinScale: 0.5),
                          CGSize(width: 87.5, height: 45))
        tests.expectEqual(SkinArtworkGeometry.thumbstickArtSize(thumbstick, skinScale: 0),
                          CGSize(width: 0, height: 0))
    }

    tests.test("thumbstickTravel: uses the visible knob size inside the item frame") {
        // AtomicPurple landscape: 118 pt touch frame, a 220 pt PDF page whose
        // visible knob is about 90 pt. The knob may travel (118-90)/2 = 14 pt.
        let frame = CGRect(x: 49, y: 72, width: 118, height: 118)
        let travel = SkinArtworkGeometry.thumbstickTravel(
            frame: frame,
            knobSize: CGSize(width: 90, height: 90)
        )
        tests.expectClose(Double(travel.width), 14, tolerance: 0.01)
        tests.expectClose(Double(travel.height), 14, tolerance: 0.01)
        // A knob larger than the frame never gets a negative range.
        let clamped = SkinArtworkGeometry.thumbstickTravel(
            frame: frame,
            knobSize: CGSize(width: 200, height: 200)
        )
        tests.expectEqual(clamped, CGSize(width: 0, height: 0))
        // Without a measured knob the fallback is half the touch frame (the
        // beta3/beta4 behaviour that keeps the knob following a finger).
        let fallback = SkinArtworkGeometry.thumbstickTravel(frame: frame, knobSize: nil)
        tests.expectClose(Double(fallback.width), 59, tolerance: 0.01)
    }

    tests.test("SkinDefaultControlCluster: centres the shipped default cluster") {
        // Shipped defaults use edge positions (e.g. portrait x 0.02...0.98,
        // y 0.03...0.95); the translation moves the bbox centre to the middle.
        let translation = SkinDefaultControlCluster.centeringTranslation(
            xs: [0.1, 0.9, 0.5],
            ys: [0.2, 0.8]
        )
        tests.expectClose(translation.dx, 0, tolerance: 0.001)
        tests.expectClose(translation.dy, 0, tolerance: 0.001)
        let offCentre = SkinDefaultControlCluster.centeringTranslation(xs: [0.2, 0.4], ys: [0.1, 0.3])
        tests.expectClose(offCentre.dx, 0.2, tolerance: 0.001)
        tests.expectClose(offCentre.dy, 0.3, tolerance: 0.001)
        let empty = SkinDefaultControlCluster.centeringTranslation(xs: [], ys: [])
        tests.expectEqual(empty.dx, 0)
        tests.expectEqual(empty.dy, 0)
    }

    tests.test("thumbstickArtCenter: travel-aware centre follows the stick vector") {
        let frame = CGRect(x: 49, y: 72, width: 118, height: 118)
        let centre = SkinHitTesting.thumbstickArtCenter(
            frame: frame,
            travel: CGSize(width: 14, height: 14),
            vector: CGVector(dx: 1, dy: 1)
        )
        tests.expectClose(Double(centre.x), 49 + 59 + 14, tolerance: 0.01)
        tests.expectClose(Double(centre.y), 72 + 59 - 14, tolerance: 0.01)
    }

    // MARK: Picture stage (0.5.1 beta4 bottom-screen misalignment)

    tests.test("SkinArtworkPictureStage: the physical stage wins over an inflated measured frame") {
        // Device log from beta4: the skin artwork and its screen rectangles are
        // laid out against the physical 812x375, while the edge-to-edge
        // GeometryReader reported 856x375 (safe-area expansion). The presenter
        // must use the physical box or the normalized corners scale by 856/812.
        let physical = CGSize(width: 812, height: 375)
        let measured = CGSize(width: 856, height: 375)
        tests.expectEqual(SkinArtworkPictureStage.pictureBox(physicalStage: physical,
                                                             measuredFrame: measured),
                          physical)
        tests.expect(SkinArtworkPictureStage.isAligned(pictureBox: physical,
                                                       artworkStage: physical))
        tests.expect(!SkinArtworkPictureStage.isAligned(pictureBox: measured,
                                                        artworkStage: physical),
                     "the inflated frame is not aligned with the artwork stage")
    }

    tests.test("SkinArtworkPictureStage: measured frame is only a fallback") {
        let measured = CGSize(width: 375, height: 856)
        tests.expectEqual(SkinArtworkPictureStage.pictureBox(physicalStage: .zero,
                                                             measuredFrame: measured),
                          measured)
        tests.expectEqual(SkinArtworkPictureStage.pictureBox(
                            physicalStage: CGSize(width: -1, height: 10),
                            measuredFrame: measured),
                          measured)
        tests.expect(SkinArtworkPictureStage.isAligned(pictureBox: measured,
                                                       artworkStage: measured))
    }

    tests.test("SkinArtworkPictureStage: the 856/812 box error moves the bottom screen 35.6 pt") {
        // 0.810 is the AtomicPurple landscape bottom-screen x from the device
        // log; normalising it against the inflated 856 box instead of the
        // physical 812 box moves the picture 35.64 pt to the right (107 device
        // pixels at 3x), which matches the qa screenshot gap.
        let physical = CGSize(width: 812, height: 375)
        let measured = CGSize(width: 856, height: 375)
        let normalizedX = 0.810
        let alignedX = normalizedX * physical.width
        let misalignedX = normalizedX * measured.width
        tests.expectClose(Double(misalignedX - alignedX), 35.64, tolerance: 0.02)
    }
}
