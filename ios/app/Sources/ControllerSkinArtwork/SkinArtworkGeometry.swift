//
//  SkinArtworkGeometry.swift
//  3ds2apple
//
//  Pure geometry for the M4 skin artwork layer:
//  - the pixel budgets the PDF/PNG renderer must respect (design 6.5/6.13),
//  - how an info.json asset name becomes a file URL inside the skin's own
//    package directory (untrusted names never escape it),
//  - the even-odd mask that punches the two console screens out of the skin
//    background (6.6/6.7, decision D4),
//  - where the GPU custom presenter actually draws a screen picture inside a
//    skin screen rectangle (the skin rectangle aspect-fitted to the console's
//    native 5:3 / 4:3 shape), and
//  - the canvas one item's artwork needs (static asset + movable thumbstick).
//
//  Foundation + CoreGraphics only, no UIKit/SwiftUI: this file compiles and runs
//  unchanged in the macOS swiftc test runner
//  (ios/app/Tests/ControllerSkinArtworkTests).
//

import CoreGraphics
import Foundation

// MARK: - Pixel budgets

/// The pixel caps for one rendered bitmap (design 6.5, 6.13). The renderer
/// never allocates or decodes more than this, whatever an untrusted PDF/PNG
/// declares.
struct SkinPixelBudget: Equatable {
    /// Longest side, in pixels.
    let maximumDimension: Int
    /// Total pixels (RGBA bytes / 4) for one bitmap.
    let maximumPixels: Int

    init(maximumDimension: Int, maximumPixels: Int) {
        self.maximumDimension = maximumDimension
        self.maximumPixels = maximumPixels
    }

    /// The background is the only full-screen-sized asset: 4096 px / 16 MP.
    static let background = SkinPixelBudget(maximumDimension: 4096, maximumPixels: 16_000_000)

    /// Item and thumbstick artwork is small; a lower cap keeps a hostile item
    /// asset from inflating the artwork cache.
    static let item = SkinPixelBudget(maximumDimension: 2048, maximumPixels: 4_194_304)
}

// MARK: - Geometry

enum SkinArtworkGeometry {

    // MARK: Console screen shapes

    /// The console's upper screen is 400x240 (5:3), the lower one 320x240 (4:3).
    static let topScreenAspect: CGFloat = 400.0 / 240.0
    static let bottomScreenAspect: CGFloat = 320.0 / 240.0

    /// PDF media boxes and PNG source bitmaps may not exceed this (design 6.5).
    static let maximumSourceDimension: CGFloat = 4096
    static let maximumSourcePixels: Double = 16_000_000

    // MARK: Render pixel sizes

    /// The bitmap size the renderer should target for a point size and display
    /// scale, clamped to the budget while keeping the aspect ratio. Returns nil
    /// when the input is empty, non-finite or the budget itself is invalid.
    static func pixelSize(forPointSize pointSize: CGSize,
                          displayScale: CGFloat,
                          budget: SkinPixelBudget) -> CGSize? {
        let pointWidth = Double(pointSize.width)
        let pointHeight = Double(pointSize.height)
        let scale = Double(displayScale)
        guard pointWidth.isFinite, pointHeight.isFinite, scale.isFinite,
              pointWidth > 0, pointHeight > 0, scale > 0,
              budget.maximumDimension > 0, budget.maximumPixels > 0 else {
            return nil
        }
        var width = pointWidth * scale
        var height = pointHeight * scale
        guard width.isFinite, height.isFinite else { return nil }

        let dimensionFactor = min(1.0, Double(budget.maximumDimension) / max(width, height))
        let areaFactor = min(1.0, (Double(budget.maximumPixels) / (width * height)).squareRoot())
        let factor = min(dimensionFactor, areaFactor)
        width = max(1, (width * factor).rounded())
        height = max(1, (height * factor).rounded())

        // Integer rounding can push a huge bitmap just past the pixel cap.
        if Double(width * height) > Double(budget.maximumPixels) {
            let shrink = (Double(budget.maximumPixels) / Double(width * height)).squareRoot()
            width = max(1, (width * shrink).rounded(.down))
            height = max(1, (height * shrink).rounded(.down))
        }
        guard width >= 1, height >= 1,
              width <= Double(budget.maximumDimension),
              height <= Double(budget.maximumDimension) else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    /// Whether a PDF page / PNG source bitmap is small enough to decode at all
    /// (design 6.5: reject a source over 4096 points/pixels per side or over
    /// 16 million pixels instead of letting ImageIO/PDFKit explode).
    static func isSourceSizeAllowed(_ size: CGSize) -> Bool {
        let width = Double(size.width)
        let height = Double(size.height)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return false }
        guard max(width, height) <= Double(maximumSourceDimension) else { return false }
        return width * height <= maximumSourcePixels
    }

    // MARK: Asset files

    /// Resolves an info.json asset name against the skin's package directory.
    ///
    /// Asset names come from an untrusted info.json, so only a flat file name
    /// ending in .pdf or .png is accepted: no path separators, no parent
    /// directory references, no control characters, no absolute paths. The
    /// standardized result must still be inside the directory.
    static func assetURL(named rawName: String, in directory: URL) -> URL? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 255 else { return nil }
        let lowered = name.lowercased()
        guard lowered.hasSuffix(".pdf") || lowered.hasSuffix(".png") else { return nil }
        guard !name.hasPrefix("."), !name.contains("..") else { return nil }
        let forbidden: Set<Character> = ["/", "\\", "\0", ":"]
        guard !name.contains(where: { forbidden.contains($0) || $0.isNewline }) else { return nil }
        guard !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        guard directory.isFileURL else { return nil }

        let url = directory.appendingPathComponent(name, isDirectory: false)
        let base = directory.standardizedFileURL.path
        let candidate = url.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard candidate.hasPrefix(prefix) else { return nil }
        return url
    }

    // MARK: Background screen holes

    /// The path that keeps the whole background except the screen holes. Callers
    /// fill it with the even-odd rule: the full rectangle is drawn, each screen
    /// rectangle turns into a transparent hole, so the Metal picture below the
    /// artwork layer shows through exactly where the presenter puts it.
    static func backgroundMaskPath(in bounds: CGRect, holes: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        guard bounds.width > 0, bounds.height > 0,
              bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.size.width.isFinite, bounds.size.height.isFinite else {
            return path
        }
        path.addRect(bounds)
        for hole in holes {
            guard hole.origin.x.isFinite, hole.origin.y.isFinite,
                  hole.size.width.isFinite, hole.size.height.isFinite,
                  hole.width > 0, hole.height > 0 else { continue }
            let clipped = hole.intersection(bounds)
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { continue }
            path.addRect(clipped)
        }
        return path
    }

    // MARK: Screen picture fitting

    /// Fits a console picture of nativeAspect inside a skin screen rectangle,
    /// centred. This is the same rule CustomScreenGeometry.presenterNormalisedViewports
    /// applies inside the user's custom rectangle, so the background holes line
    /// up with what the GPU presenter (ABI 8) actually draws and with the touch
    /// mapping zk_present_custom_touch_map uses.
    static func aspectFittedRect(_ rect: CGRect, nativeAspect: CGFloat) -> CGRect {
        let width = Double(rect.width)
        let height = Double(rect.height)
        let aspect = Double(nativeAspect)
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              width.isFinite, height.isFinite, aspect.isFinite,
              width > 0, height > 0, aspect > 0 else {
            return rect
        }
        let fittedWidth = min(width, height * aspect)
        let fittedHeight = fittedWidth / aspect
        return CGRect(x: Double(rect.midX) - fittedWidth / 2,
                      y: Double(rect.midY) - fittedHeight / 2,
                      width: fittedWidth,
                      height: fittedHeight)
    }

    // MARK: Item artwork canvas

    /// The size of a movable thumbstick's artwork in game-view points: the
    /// format stores it in mappingSize points, so it scales with the skin frame.
    static func thumbstickArtSize(_ thumbstick: SkinThumbstick, skinScale: CGFloat) -> CGSize {
        let scale = max(skinScale, 0)
        return CGSize(width: CGFloat(thumbstick.width) * scale,
                      height: CGFloat(thumbstick.height) * scale)
    }

    /// How far a movable thumbstick's knob artwork can travel inside the item
    /// frame, per axis, in game-view points.
    ///
    /// The PDF/PNG knob usually carries transparent padding (AtomicPurple: a
    /// 220 pt page whose visible knob is about 90 pt), so the renderer measures
    /// the visible content and passes it here. If the knob is larger than the
    /// frame (or the size is not known yet) the per-axis range clamps to 0 /
    /// half the frame, never negative.
    static func thumbstickTravel(frame: CGRect, knobSize: CGSize?) -> CGSize {
        guard let knobSize,
              knobSize.width.isFinite, knobSize.height.isFinite,
              knobSize.width > 0, knobSize.height > 0 else {
            return CGSize(width: max(frame.width, 1) / 2,
                          height: max(frame.height, 1) / 2)
        }
        return CGSize(width: max(0, (frame.width - knobSize.width) / 2),
                      height: max(0, (frame.height - knobSize.height) / 2))
    }

    /// One item's artwork extent in game-view points: the item's own frame
    /// unioned with its movable thumbstick artwork over its whole travel (a
    /// thumbstick may be larger than its range frame, e.g. the Atomic circle
    /// pad, and the knob moves half the frame per axis when it follows a finger).
    static func artworkExtent(for item: SkinLayoutItem, skinScale: CGFloat) -> CGRect {
        var extent = item.frame
        if let thumbstick = item.thumbstick, thumbstick.isValid {
            let artSize = thumbstickArtSize(thumbstick, skinScale: skinScale)
            let center = SkinHitTesting.thumbstickArtCenter(frame: item.frame, vector: .zero)
            let travel = CGSize(width: max(item.frame.width, 1) / 2,
                                height: max(item.frame.height, 1) / 2)
            let artRect = CGRect(
                x: center.x - artSize.width / 2 - travel.width,
                y: center.y - artSize.height / 2 - travel.height,
                width: artSize.width + travel.width * 2,
                height: artSize.height + travel.height * 2
            )
            extent = extent.union(artRect)
        }
        guard extent.width.isFinite, extent.height.isFinite else { return item.frame }
        return extent
    }
}
