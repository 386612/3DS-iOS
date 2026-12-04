//
//  SkinScreenSupport.swift
//  3ds2apple
//
//  M5: what the screen stage must do while skin artwork drives the picture.
//  Pure value types only (Foundation + CoreGraphics + the ControllerSkin
//  geometry), so the platform-specific bridge lives in
//  SkinScreenIntegration.swift and this file runs in the macOS swiftc test
//  runner.
//
//  The important rule (0.5.1 beta6 skin renderer):
//  - the skin's outputFrame rectangles become a CustomScreenPlacement, which the
//    existing custom GPU presenter (ABI 8) + zk_present_custom_touch_map already
//    consume, so no runtime/FFI change is needed;
//  - the console picture is stretched to the outputFrame exactly (DeltaSkin
//    semantics); there is no aspect-fit and the background is not punched with
//    holes: normal skins draw the background below the picture, translucent
//    overlay skins draw it above;
//  - the skin presentation forces upright rotation, swap off, aspect ignored and
//    integer scaling off, and disables the screen-layout editor.
//

import CoreGraphics
import Foundation

// MARK: - Screens

/// One of the two console screens.
enum SkinScreenSlot: String, CaseIterable, Equatable {
    case top
    case bottom
}

/// One console screen in the skin presentation. 0.5.1 beta6: the picture fills the
/// skin's outputFrame exactly (stretch, DeltaSkin semantics), so placement and
/// picture are the same rectangle. Kept as two properties because callers and
/// tests conceptually distinguish "where the skin puts the screen" from "where
/// the console picture is drawn".
struct SkinScreenRectPair: Equatable {
    /// The skin's outputFrame, normalised to the game view (0...1).
    let placement: SkinNormalizedRect
    /// The picture rectangle the presenter draws in, normalised to the game view.
    /// Equal to placement (the format stretches the inputFrame crop into it).
    let picture: SkinNormalizedRect

    func placementRect(in container: CGSize) -> CGRect {
        placement.cgRect(in: container)
    }

    func pictureRect(in container: CGSize) -> CGRect {
        picture.cgRect(in: container)
    }
}

/// The two console screens of one skin direction, derived from
/// SkinGeometry.layout(...).screens.
struct SkinScreenPresentation: Equatable {
    let top: SkinScreenRectPair
    let bottom: SkinScreenRectPair
    /// True when a skin outputFrame's aspect differs from the console screen.
    /// The picture is stretched to the skin rectangle either way; this is only
    /// diagnostic information carried from SkinGeometry.
    let hasAspectMismatch: Bool

    init?(layout: SkinLayout) {
        guard let screens = layout.screens,
              screens.normalizedTop.width > 0, screens.normalizedTop.height > 0,
              screens.normalizedBottom.width > 0, screens.normalizedBottom.height > 0,
              layout.frame.containerSize.width > 0,
              layout.frame.containerSize.height > 0 else {
            return nil
        }
        _ = layout.frame.containerSize
        top = SkinScreenRectPair(placement: screens.normalizedTop,
                                 picture: screens.normalizedTop)
        bottom = SkinScreenRectPair(placement: screens.normalizedBottom,
                                    picture: screens.normalizedBottom)
        hasAspectMismatch = screens.hasAspectMismatch
    }

    func pair(for slot: SkinScreenSlot) -> SkinScreenRectPair {
        slot == .top ? top : bottom
    }

    /// The two picture rectangles (the skin outputFrames), in game-view points.
    func pictureRects(in container: CGSize) -> [CGRect] {
        [top.pictureRect(in: container), bottom.pictureRect(in: container)]
    }

    /// The two presenter rectangles, in game-view points.
    func placementRects(in container: CGSize) -> (top: CGRect, bottom: CGRect) {
        (top.placementRect(in: container), bottom.placementRect(in: container))
    }
}

// MARK: - Presentation rules

/// What the skin presentation enforces on the screen stage (design 6.7.2 / D5/D9).
/// The app bridge maps these to the real ScreenRotation / ScreenAspect / settings
/// values; keeping them as flags here lets the rules be unit tested.
struct SkinScreenPresentationPolicy: Equatable {
    var forcesUprightRotation: Bool
    var forcesSwapScreensOff: Bool
    var ignoresScreenAspect: Bool
    var forcesIntegerScalingOff: Bool
    var disablesScreenLayoutEditing: Bool

    init(forcesUprightRotation: Bool = false,
         forcesSwapScreensOff: Bool = false,
         ignoresScreenAspect: Bool = false,
         forcesIntegerScalingOff: Bool = false,
         disablesScreenLayoutEditing: Bool = false) {
        self.forcesUprightRotation = forcesUprightRotation
        self.forcesSwapScreensOff = forcesSwapScreensOff
        self.ignoresScreenAspect = ignoresScreenAspect
        self.forcesIntegerScalingOff = forcesIntegerScalingOff
        self.disablesScreenLayoutEditing = disablesScreenLayoutEditing
    }

    /// No skin artwork for this direction: the user's settings apply unchanged.
    static let inactive = SkinScreenPresentationPolicy()

    /// The v1 rules while the selected skin drives the screens.
    static let skinArtwork = SkinScreenPresentationPolicy(
        forcesUprightRotation: true,
        forcesSwapScreensOff: true,
        ignoresScreenAspect: true,
        forcesIntegerScalingOff: true,
        disablesScreenLayoutEditing: true
    )
}

// MARK: - Mode

/// The active skin's screen layouts, one per device direction. A direction with
/// no layout (no representation, no screens, or artwork disabled) keeps the
/// user's own screen settings.
struct SkinScreenMode: Equatable {
    var portraitLayout: SkinLayout?
    var landscapeLayout: SkinLayout?
    /// Whether the skin presentation is active. 0.5.2 removed the app switch:
    /// the app always passes true when a skin supplies screens. The field stays
    /// as the resolver's/testable on-off for the pure mode.
    var artworkEnabled: Bool
    /// For the "controlled by <name>" notice.
    var skinName: String?

    init(portraitLayout: SkinLayout? = nil,
         landscapeLayout: SkinLayout? = nil,
         artworkEnabled: Bool = false,
         skinName: String? = nil) {
        self.portraitLayout = portraitLayout
        self.landscapeLayout = landscapeLayout
        self.artworkEnabled = artworkEnabled
        self.skinName = skinName
    }

    static let inactive = SkinScreenMode()

    func layout(for orientation: SkinOrientationName) -> SkinLayout? {
        orientation == .portrait ? portraitLayout : landscapeLayout
    }

    /// The screen rectangles when the skin drives this direction, otherwise nil.
    func presentation(for orientation: SkinOrientationName) -> SkinScreenPresentation? {
        guard artworkEnabled, let layout = layout(for: orientation) else { return nil }
        return SkinScreenPresentation(layout: layout)
    }

    func isArtworkActive(for orientation: SkinOrientationName) -> Bool {
        presentation(for: orientation) != nil
    }

    var isArtworkActive: Bool {
        // Qualify the cases: SkinScreenIntegration adds a ControlLayoutOrientation
        // overload of this method in the app target and the shorthand would be
        // ambiguous there.
        isArtworkActive(for: SkinOrientationName.portrait)
            || isArtworkActive(for: SkinOrientationName.landscape)
    }

    func policy(for orientation: SkinOrientationName) -> SkinScreenPresentationPolicy {
        isArtworkActive(for: orientation) ? .skinArtwork : .inactive
    }

    /// The read-only explanation shown instead of the screen-layout editor. Only
    /// set for a direction the skin actually controls.
    func screenEditingNotice(for orientation: SkinOrientationName) -> SkinScreenEditingNotice? {
        guard isArtworkActive(for: orientation) else { return nil }
        return .controlledBySkin(skinName: skinName)
    }
}

/// Why the screen-layout editor is unavailable while a skin supplies the screens.
enum SkinScreenEditingNotice: Equatable {
    case controlledBySkin(skinName: String?)

    var skinName: String? {
        switch self {
        case .controlledBySkin(let name): return name
        }
    }
}

// MARK: - Layout resolution

extension SkinScreenMode {
    /// Resolves one direction's geometry from an imported skin. Mirrors what the
    /// M3 activation layer does; kept here so GameView can rebuild the mode from
    /// the current container size (the geometry is a pure function of it).
    static func layout(info: SkinInfo?,
                       selection: SkinDeviceSelection?,
                       orientation: SkinOrientationName,
                       container: CGSize,
                       options: SkinGeometryOptions = SkinGeometryOptions()) -> SkinLayout? {
        guard let info, let selection,
              selection.orientations.contains(orientation),
              container.width > 0, container.height > 0 else {
            return nil
        }
        return SkinGeometry.layout(info: info,
                                   selection: selection,
                                   orientation: orientation,
                                   container: container,
                                   options: options)
    }

    /// Builds the mode for both directions from the imported skin (the M3
    /// activation layer can also construct it directly with two layouts).
    static func resolve(info: SkinInfo?,
                        selection: SkinDeviceSelection?,
                        artworkEnabled: Bool,
                        skinName: String?,
                        portraitContainer: CGSize,
                        landscapeContainer: CGSize,
                        options: SkinGeometryOptions = SkinGeometryOptions()) -> SkinScreenMode {
        guard info != nil, let selection else { return .inactive }
        return SkinScreenMode(
            portraitLayout: layout(info: info,
                                   selection: selection,
                                   orientation: .portrait,
                                   container: portraitContainer,
                                   options: options),
            landscapeLayout: layout(info: info,
                                    selection: selection,
                                    orientation: .landscape,
                                    container: landscapeContainer,
                                    options: options),
            artworkEnabled: artworkEnabled,
            skinName: skinName
        )
    }
}

// MARK: - Picture stage

/// The stage the GPU picture must use while a skin's artwork drives the screens.
///
/// The skin mappingSize is authored against the physical screen of its device
/// size class, and the skin artwork layer is laid out in exactly that box. The
/// SwiftUI screen-stage frame can report a larger box than the physical screen:
/// the edge-to-edge modifier expands a GeometryReader by a safe-area inset on
/// the long axis (0.5.1 beta4 device log: portrait 375x856, landscape 856x375,
/// physical 375x812 / 812x375). Normalising the presenter viewports against the
/// larger measured box scaled the picture by 856/812 along that axis and moved
/// the bottom screen off the skin's screen hole.
///
/// The physical stage always wins when it is valid; the measured frame is only
/// a fallback for a missing metrics value (for example before the first layout
/// pass has completed).
enum SkinArtworkPictureStage {
    static func pictureBox(physicalStage: CGSize, measuredFrame: CGSize) -> CGSize {
        guard physicalStage.width >= 1, physicalStage.height >= 1 else {
            return measuredFrame
        }
        return physicalStage
    }

    /// True when the picture box and the artwork container are the same box
    /// (within tolerance points). QA and diagnostics use this to detect the
    /// safe-area expansion mismatch without a screenshot.
    static func isAligned(pictureBox: CGSize,
                          artworkStage: CGSize,
                          tolerance: CGFloat = 0.5) -> Bool {
        abs(pictureBox.width - artworkStage.width) <= tolerance
            && abs(pictureBox.height - artworkStage.height) <= tolerance
    }
}


// MARK: - Background composition

/// How the skin background is composited around the game picture (0.5.1 beta6).
///
/// The picture stage's Metal layer is opaque, so the skin background must be
/// drawn ABOVE it. A normal skin is an opaque overlay around the picture, so the
/// two outputFrame rectangles are punched out of the background (the picture
/// shows through exactly where the skin's screens are). A translucent overlay
/// skin keeps the whole layer and lets its own alpha show the picture through.
enum SkinBackgroundComposition {
    /// The rectangles to punch out of the background for this layout.
    /// Empty for translucent overlay skins (or a layout without screens).
    static func holes(for layout: SkinLayout) -> [CGRect] {
        guard !layout.translucent,
              let presentation = SkinScreenPresentation(layout: layout) else {
            return []
        }
        return presentation.pictureRects(in: layout.frame.containerSize)
    }
}

// MARK: - Default controls while a skin owns the look

/// Position maths for the app's default controls when a skin owns the look and
/// the user manually turns the app's controls back on (0.5.1 beta6). The skin's
/// own artwork already occupies the skin-declared control positions, so the
/// app's defaults are shown as one cluster centred on the screen; the user can
/// then move/resize them with the normal layout editor.
enum SkinDefaultControlCluster {
    /// The normalised translation that moves the centre of the placements'
    /// bounding box to (0.5, 0.5). The caller clamps the results.
    static func centeringTranslation(xs: [Double], ys: [Double]) -> (dx: Double, dy: Double) {
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else {
            return (0, 0)
        }
        return (0.5 - (minX + maxX) / 2, 0.5 - (minY + maxY) / 2)
    }
}
