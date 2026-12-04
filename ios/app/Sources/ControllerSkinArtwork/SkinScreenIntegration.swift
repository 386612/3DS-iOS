//
//  SkinScreenIntegration.swift
//  3ds2apple
//
//  M5: the bridge between the pure skin screen rules (SkinScreenSupport.swift)
//  and the app's existing screen stage. Nothing here draws a new picture path:
//  the game view already has everything the skin presentation needs,
//  - the custom GPU presenter layout (ABI 8) with two arbitrary normalised
//    viewports, and
//  - zk_present_custom_touch_map() for the touchscreen inside those viewports.
//  This file only turns SkinGeometry.layout(...).screens into a
//  CustomScreenPlacement, and reads the forced presentation values so GameView
//  can keep the user's own settings untouched and restore them when the skin is
//  disabled (design 6.7.2, D5/D9).
//

import CoreGraphics
import Foundation

// MARK: - Orientation bridge

extension ControlLayoutOrientation {
    var skinOrientation: SkinOrientationName {
        self == .portrait ? .portrait : .landscape
    }
}

extension SkinOrientationName {
    var layoutOrientation: ControlLayoutOrientation {
        self == .portrait ? .portrait : .landscape
    }
}

// MARK: - Custom presenter rectangles

extension SkinScreenRectPair {
    /// The skin rectangle as the app's normalised screen rectangle. The clamped
    /// form is accepted by CustomScreenGeometry and the custom presenter.
    var screenRect: ScreenRect {
        ScreenRect(x: placement.x, y: placement.y, width: placement.width, height: placement.height)
    }
}

extension SkinScreenPresentation {
    /// The two skin output frames as a CustomScreenPlacement for the existing
    /// custom GPU presenter (ABI 8), its touch map and the readback fallback.
    /// Both screens are shown and keepsNativeAspect is off: the skin rectangle is
    /// used as-is (the aspect correction already happened in SkinGeometry and the
    /// presenter keeps the picture's own shape inside the rectangle).
    var customScreenPlacement: CustomScreenPlacement {
        CustomScreenPlacement(top: top.screenRect,
                              bottom: bottom.screenRect,
                              showsTop: true,
                              showsBottom: true,
                              keepsNativeAspect: false).clamped()
    }
}

// MARK: - Mode → screen stage values

extension SkinScreenMode {
    func presentation(for orientation: ControlLayoutOrientation) -> SkinScreenPresentation? {
        presentation(for: orientation.skinOrientation)
    }

    func isArtworkActive(for orientation: ControlLayoutOrientation) -> Bool {
        isArtworkActive(for: orientation.skinOrientation)
    }

    func policy(for orientation: ControlLayoutOrientation) -> SkinScreenPresentationPolicy {
        policy(for: orientation.skinOrientation)
    }

    /// The artwork layout for this direction when the skin drives it; nil means
    /// the app's normal screen path and the vector controls are unaffected.
    func artworkLayout(for orientation: ControlLayoutOrientation) -> SkinLayout? {
        guard isArtworkActive(for: orientation) else { return nil }
        return layout(for: orientation.skinOrientation)
    }

    /// The presenter arrangement for this direction: .custom while the skin
    /// drives the screens, otherwise the caller's existing choice.
    func screenLayout(_ fallback: ScreenLayout,
                      for orientation: ControlLayoutOrientation) -> ScreenLayout {
        isArtworkActive(for: orientation) ? .custom : fallback
    }

    /// The custom presenter rectangles: the skin's screens while active, the
    /// caller's stored custom placement otherwise.
    func customScreenPlacement(_ fallback: CustomScreenPlacement,
                               for orientation: ControlLayoutOrientation) -> CustomScreenPlacement {
        presentation(for: orientation)?.customScreenPlacement ?? fallback
    }

    func screenRotation(_ fallback: ScreenRotation,
                        for orientation: ControlLayoutOrientation) -> ScreenRotation {
        policy(for: orientation).forcesUprightRotation ? .upright : fallback
    }

    func swapScreens(_ fallback: Bool, for orientation: ControlLayoutOrientation) -> Bool {
        policy(for: orientation).forcesSwapScreensOff ? false : fallback
    }

    func screenAspect(_ fallback: ScreenAspect,
                      for orientation: ControlLayoutOrientation) -> ScreenAspect {
        policy(for: orientation).ignoresScreenAspect ? .fit : fallback
    }

    func integerScale(_ fallback: Bool, for orientation: ControlLayoutOrientation) -> Bool {
        policy(for: orientation).forcesIntegerScalingOff ? false : fallback
    }

    func isScreenLayoutEditingEnabled(for orientation: ControlLayoutOrientation) -> Bool {
        !policy(for: orientation).disablesScreenLayoutEditing
    }

    /// The localized read-only explanation for the screen-layout page or the
    /// in-game menu's display entry; nil when the user's own screen layout is
    /// still editable. The English source text is also the L10n key.
    func screenLayoutEditingNotice(for orientation: ControlLayoutOrientation) -> String? {
        guard let notice = screenEditingNotice(for: orientation.skinOrientation) else {
            return nil
        }
        let name = notice.skinName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty {
            return L10n.format("Screen layout and screen rotation are controlled by the skin “%@”.", name)
        }
        return L10n.tr("Screen layout and screen rotation are controlled by the active skin.")
    }

    /// Legacy query for callers outside GameView. While a skin supplies the
    /// artwork the app's controls are hidden; if the user turns "Show virtual
    /// controls" back on they are shown as a centred default cluster and can be
    /// edited, so editing depends on that switch rather than on the skin alone.
    /// This value only says whether a skin is active; callers must also check
    /// the Show virtual controls state.
    func isControlEditingEnabled(for orientation: ControlLayoutOrientation) -> Bool {
        !isArtworkActive(for: orientation)
    }

    /// Legacy prompt for callers outside GameView; GameView decides the actual
    /// editing availability from the "Show virtual controls" switch.
    func controlEditingNotice(for orientation: ControlLayoutOrientation) -> String? {
        guard isArtworkActive(for: orientation) else { return nil }
        return L10n.tr("Show virtual controls first, then the default controls can be moved and resized.")
    }

    /// Whether the screen rotation / swap-screen controls may be used. The skin
    /// picture rectangles and the touch map are defined upright, so rotating or
    /// swapping would move the picture out of the skin's holes (design D5/D9).
    func isScreenRotationControlEnabled(for orientation: ControlLayoutOrientation) -> Bool {
        !isArtworkActive(for: orientation)
    }

    /// Every control the skin declares (with or without artwork) and hit-tests.
    /// 0.5.1 beta6: the skin is the whole look while it supplies the artwork; the
    /// app's vector controls are hidden automatically and only appear (centred)
    /// when the user turns them back on. An input the skin does not declare at
    /// all has no control while the app's buttons are hidden.
    func skinDrawnControlElements(for orientation: ControlLayoutOrientation) -> Set<ControlElement> {
        // Every control the skin declares, with or without artwork: the skin's
        // hit layer owns all of them, and an artless item's look comes from the
        // skin's background art.
        guard let layout = artworkLayout(for: orientation) else { return [] }
        return Set(layout.declaredControlKeys.compactMap {
            ControlElement(rawValue: $0.rawValue)
        })
    }

    /// Controls the skin presentation deliberately ignores even when the skin
    /// has an item for them: the skin's swap-screens / reverseScreens item keeps its
    /// artwork but never swaps (D9), so the vector overlay must not show a live
    /// swap button either.
    func ignoredControlElements(for orientation: ControlLayoutOrientation) -> Set<ControlElement> {
        isArtworkActive(for: orientation) ? [.swapScreens] : []
    }

    /// The lower-screen picture rectangle in game-view points (the 3DS touch
    /// surface). The runtime's transparent touch overlay covers the whole stage;
    /// this is only for guides/clamping, the touch mapping itself stays in
    /// zk_present_custom_touch_map.
    func bottomScreenTouchRect(in container: CGSize,
                               for orientation: ControlLayoutOrientation) -> CGRect? {
        guard let presentation = presentation(for: orientation) else { return nil }
        return presentation.bottom.pictureRect(in: container)
    }
}

// MARK: - Toggle controls visibility

/// Maps the existing per-row "Toggle controls" visibility to one skin item.
/// A skinned item is drawn and hit-tested together with its row; the D-pad item
/// follows its four directions (the row hides them as one group); artwork with
/// no mapped control (a decorative item) has no row and always stays.
enum SkinArtworkVisibility {
    static func isVisible(_ item: SkinLayoutItem,
                          isControlVisible: (ControlElement) -> Bool) -> Bool {
        switch item.kind {
        case .button(let key), .analog(let key):
            guard let element = ControlElement(rawValue: key.rawValue) else { return true }
            return isControlVisible(element)
        case .dpad:
            let directions: [ControlElement] = [.dpadUp, .dpadDown, .dpadLeft, .dpadRight]
            return directions.contains(where: isControlVisible)
        case .touch, .passive:
            return true
        }
    }
}
