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
//  The important rule (design 6.7.2, decisions D3/D5/D9):
//  - the skin's outputFrame rectangles become a CustomScreenPlacement, which the
//    existing custom GPU presenter (ABI 8) + zk_present_custom_touch_map already
//    consume, so no runtime change is needed;
//  - the presenter keeps each console picture's native shape inside that
//    rectangle, so the background art must punch the fitted picture rectangle,
//    not the raw skin rectangle;
//  - skin artwork mode forces upright rotation, swap off, aspect ignored and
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

/// One console screen in skin artwork mode: the rectangle the skin designed
/// (placement, fed to the custom presenter) and the rectangle the presenter
/// actually fills with the console picture (picture, the placement rectangle
/// aspect-fitted to the console's native shape; the background hole).
struct SkinScreenRectPair: Equatable {
    /// The skin's outputFrame, normalised to the game view (0...1).
    let placement: SkinNormalizedRect
    /// The picture rectangle the presenter draws in, normalised to the game view.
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
    /// True when SkinGeometry corrected one screen's aspect (6.7.1).
    let correctedAspect: Bool

    init?(layout: SkinLayout) {
        guard let screens = layout.screens,
              screens.normalizedTop.width > 0, screens.normalizedTop.height > 0,
              screens.normalizedBottom.width > 0, screens.normalizedBottom.height > 0,
              layout.frame.containerSize.width > 0,
              layout.frame.containerSize.height > 0 else {
            return nil
        }
        let container = layout.frame.containerSize
        top = SkinScreenRectPair(
            placement: screens.normalizedTop,
            picture: SkinNormalizedRect(
                rect: SkinArtworkGeometry.aspectFittedRect(
                    screens.top,
                    nativeAspect: SkinArtworkGeometry.topScreenAspect
                ),
                container: container
            )
        )
        bottom = SkinScreenRectPair(
            placement: screens.normalizedBottom,
            picture: SkinNormalizedRect(
                rect: SkinArtworkGeometry.aspectFittedRect(
                    screens.bottom,
                    nativeAspect: SkinArtworkGeometry.bottomScreenAspect
                ),
                container: container
            )
        )
        correctedAspect = screens.correctedAspect
    }

    func pair(for slot: SkinScreenSlot) -> SkinScreenRectPair {
        slot == .top ? top : bottom
    }

    /// The two background holes (the picture rectangles), in game-view points.
    func pictureRects(in container: CGSize) -> [CGRect] {
        [top.pictureRect(in: container), bottom.pictureRect(in: container)]
    }

    /// The two presenter rectangles, in game-view points.
    func placementRects(in container: CGSize) -> (top: CGRect, bottom: CGRect) {
        (top.placementRect(in: container), bottom.placementRect(in: container))
    }
}

// MARK: - Presentation rules

/// What skin artwork mode enforces on the screen stage (design 6.7.2 / D5/D9).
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

    /// The v1 rules while skin artwork drives the screens.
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
    /// The "Use skin artwork" master switch (M3 AppSettings).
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

/// Why the screen-layout editor is unavailable in skin artwork mode.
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
