//
//  SkinThumbnailTests.swift
//  ControllerSkin unit tests (0.3.4 M1-3): the pure thumbnail planner.
//

import CoreGraphics
import Foundation

private func thumbnailSkin(includePortrait: Bool = true,
                           includeLandscape: Bool = true,
                           includeIPad: Bool = false,
                           portraitAssets: String = "{\"resizable\":\"background.pdf\"}",
                           landscapeAssets: String = "{\"resizable\":\"landscape.pdf\"}") -> String {
    let portrait = Fixtures.orientation(mappingWidth: 414,
                                        mappingHeight: 896,
                                        items: [],
                                        assets: portraitAssets)
    let landscape = Fixtures.orientation(mappingWidth: 896,
                                         mappingHeight: 414,
                                         items: [],
                                         assets: landscapeAssets)
    let portraitJSON: String? = includePortrait ? portrait : nil
    let landscapeJSON: String? = includeLandscape ? landscape : nil
    let edgeToEdge = Fixtures.variant(portrait: portraitJSON, landscape: landscapeJSON)
    let iphone = Fixtures.device(edgeToEdge: edgeToEdge)
    let ipadJSON: String? = includeIPad ? Fixtures.device(standard: edgeToEdge) : nil
    let ipad = ipadJSON
    return Fixtures.skin(iphone: iphone, ipad: ipad)
}

private func thumbnailInfo(_ json: String) -> SkinInfo? {
    try? SkinParser.decodeInfoJSON(json)
}

private let phoneEdgeToEdge = SkinDeviceContext(isPad: false, isEdgeToEdge: true)

func runSkinThumbnailTests() {
    tests.test("thumbnail: portrait background is preferred") {
        guard let info = thumbnailInfo(thumbnailSkin()) else { tests.fail("decode"); return }
        let files: Set<String> = ["info.json", "background.pdf", "landscape.pdf"]
        guard let plan = SkinThumbnailPlanner.plan(info: info,
                                                  deviceContext: phoneEdgeToEdge,
                                                  preferredOrientation: .portrait,
                                                  packageFiles: files,
                                                  box: CGSize(width: 44, height: 72)) else {
            tests.fail("expected a plan"); return
        }
        tests.expectEqual(plan.orientation, .portrait)
        tests.expectEqual(plan.device, .iPhone)
        tests.expectEqual(plan.variant, .edgeToEdge)
        tests.expectEqual(plan.assetName, "background.pdf")
        tests.expectEqual(plan.pointSize, CGSize(width: 33, height: 72))
        tests.expectEqual(plan.hasArtwork, true)
    }

    tests.test("thumbnail: landscape is used when portrait is missing") {
        guard let info = thumbnailInfo(thumbnailSkin(includePortrait: false)) else {
            tests.fail("decode"); return
        }
        let files: Set<String> = ["info.json", "background.pdf", "landscape.pdf"]
        guard let plan = SkinThumbnailPlanner.plan(info: info,
                                                  deviceContext: phoneEdgeToEdge,
                                                  preferredOrientation: .portrait,
                                                  packageFiles: files,
                                                  box: CGSize(width: 44, height: 72)) else {
            tests.fail("expected a plan"); return
        }
        tests.expectEqual(plan.orientation, .landscape)
        tests.expectEqual(plan.assetName, "landscape.pdf")
        tests.expectEqual(plan.pointSize.height, 20)
    }

    tests.test("thumbnail: missing PDF falls back to a declared PNG") {
        let assets = "{\"resizable\":\"missing.pdf\",\"small\":\"leaf.png\"}"
        guard let info = thumbnailInfo(thumbnailSkin(portraitAssets: assets)) else {
            tests.fail("decode"); return
        }
        let files: Set<String> = ["info.json", "leaf.png", "landscape.pdf"]
        guard let plan = SkinThumbnailPlanner.plan(info: info,
                                                  deviceContext: phoneEdgeToEdge,
                                                  preferredOrientation: .portrait,
                                                  packageFiles: files,
                                                  box: CGSize(width: 44, height: 72)) else {
            tests.fail("expected a plan"); return
        }
        tests.expectEqual(plan.assetName, "leaf.png")
    }

    tests.test("thumbnail: any package PNG is the last artwork fallback") {
        guard let info = thumbnailInfo(thumbnailSkin(portraitAssets: "{}")) else {
            tests.fail("decode"); return
        }
        let files: Set<String> = ["info.json", "photo.png", "landscape.pdf"]
        guard let plan = SkinThumbnailPlanner.plan(info: info,
                                                  deviceContext: phoneEdgeToEdge,
                                                  preferredOrientation: .portrait,
                                                  packageFiles: files,
                                                  box: CGSize(width: 44, height: 72)) else {
            tests.fail("expected a plan"); return
        }
        tests.expectEqual(plan.assetName, "photo.png")
    }

    tests.test("thumbnail: no artwork gives a placeholder plan") {
        guard let info = thumbnailInfo(thumbnailSkin(portraitAssets: "{}")) else {
            tests.fail("decode"); return
        }
        let files: Set<String> = ["info.json"]
        guard let plan = SkinThumbnailPlanner.plan(info: info,
                                                  deviceContext: phoneEdgeToEdge,
                                                  preferredOrientation: .portrait,
                                                  packageFiles: files,
                                                  box: CGSize(width: 44, height: 72)) else {
            tests.fail("expected a plan"); return
        }
        tests.expectEqual(plan.assetName, nil)
        tests.expectEqual(plan.hasArtwork, false)
    }

    tests.test("thumbnail: an iPhone-only skin still previews on iPad") {
        guard let info = thumbnailInfo(thumbnailSkin()) else { tests.fail("decode"); return }
        let files: Set<String> = ["info.json", "background.pdf", "landscape.pdf"]
        guard let plan = SkinThumbnailPlanner.plan(info: info,
                                                  deviceContext: SkinDeviceContext(isPad: true, isEdgeToEdge: false),
                                                  preferredOrientation: .portrait,
                                                  packageFiles: files,
                                                  box: CGSize(width: 44, height: 72)) else {
            tests.fail("expected a plan"); return
        }
        tests.expectEqual(plan.device, .iPhone)
        tests.expectEqual(plan.assetName, "background.pdf")
    }

    tests.test("thumbnail: iPad skin uses its standard representation") {
        guard let info = thumbnailInfo(thumbnailSkin(includeIPad: true)) else {
            tests.fail("decode"); return
        }
        let files: Set<String> = ["info.json", "background.pdf", "landscape.pdf"]
        guard let plan = SkinThumbnailPlanner.plan(info: info,
                                                  deviceContext: SkinDeviceContext(isPad: true, isEdgeToEdge: false),
                                                  preferredOrientation: .portrait,
                                                  packageFiles: files,
                                                  box: CGSize(width: 44, height: 72)) else {
            tests.fail("expected a plan"); return
        }
        tests.expectEqual(plan.device, .iPad)
        tests.expectEqual(plan.variant, .standard)
    }

    tests.test("thumbnail: invalid boxes and mappings give no plan") {
        guard let info = thumbnailInfo(thumbnailSkin()) else { tests.fail("decode"); return }
        let files: Set<String> = ["info.json", "background.pdf"]
        tests.expect(SkinThumbnailPlanner.plan(info: info,
                                               deviceContext: phoneEdgeToEdge,
                                               preferredOrientation: .portrait,
                                               packageFiles: files,
                                               box: .zero) == nil,
                     "expected nil for a zero box")
        let badMapping = Fixtures.skin(iphone: Fixtures.device(edgeToEdge: Fixtures.variant(
            portrait: Fixtures.orientation(mappingWidth: 0, mappingHeight: 896,
                                           items: [],
                                           assets: "{\"resizable\":\"background.pdf\"}"))))
        guard let badInfo = thumbnailInfo(badMapping) else { tests.fail("decode bad"); return }
        tests.expect(SkinThumbnailPlanner.plan(info: badInfo,
                                               deviceContext: phoneEdgeToEdge,
                                               preferredOrientation: .portrait,
                                               packageFiles: files,
                                               box: CGSize(width: 44, height: 72)) == nil,
                     "expected nil for an invalid mapping")
    }

    tests.test("thumbnail: asset names must be flat and present") {
        let files: Set<String> = ["info.json", "background.pdf", "leaf.png"]
        tests.expectEqual(SkinThumbnailPlanner.isUsable("background.pdf", packageFiles: files), true)
        tests.expectEqual(SkinThumbnailPlanner.isUsable("../background.pdf", packageFiles: files), false)
        tests.expectEqual(SkinThumbnailPlanner.isUsable("a/background.pdf", packageFiles: files), false)
        tests.expectEqual(SkinThumbnailPlanner.isUsable("missing.pdf", packageFiles: files), false)
        tests.expectEqual(SkinThumbnailPlanner.isUsable("readme.md", packageFiles: files), false)
        tests.expectEqual(SkinThumbnailPlanner.isUsable(".DS_Store", packageFiles: files), false)
    }

    tests.test("thumbnail: fitted size keeps the mapping aspect") {
        let fitted = SkinThumbnailPlanner.fittedSize(mappingSize: CGSize(width: 414, height: 896),
                                                     in: CGSize(width: 100, height: 100))
        guard let fitted = fitted else { tests.fail("expected a size"); return }
        tests.expectEqual(fitted, CGSize(width: 46, height: 100))
        let wide = SkinThumbnailPlanner.fittedSize(mappingSize: CGSize(width: 896, height: 414),
                                                   in: CGSize(width: 100, height: 100))
        tests.expectEqual(wide, CGSize(width: 100, height: 46))
    }
}
