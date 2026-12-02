//
//  SettingsScreenMetrics.swift
//  3ds2apple
//
//  The screen sizes the 0.5.0-beta1 settings need: the automatic internal
//  resolution ("largest whole 400x240 multiple that still fits the screen") and
//  the effective render scale the launch path applies. Kept out of AppSettings
//  so the stored model stays Foundation-only and host-testable.
//

import UIKit

enum SettingsScreenMetrics {
    /// The device screen in pixels for the given presentation direction.
    ///
    /// nativeBounds is always portrait; a landscape presentation swaps the two
    /// sides, which is what the automatic resolution has to fit.
    static func screenPixels(isLandscape: Bool) -> CGSize {
        let native = UIScreen.main.nativeBounds.size
        guard native.width >= 1, native.height >= 1 else {
            return isLandscape ? CGSize(width: 2436, height: 1125) : CGSize(width: 1125, height: 2436)
        }
        return isLandscape
            ? CGSize(width: native.height, height: native.width)
            : native
    }

    /// The internal render scale the resolution choice resolves to right now.
    static func effectiveRenderScale(for resolution: RenderResolution, isLandscape: Bool) -> Int {
        let pixels = screenPixels(isLandscape: isLandscape)
        return resolution.effectiveScale(screenWidth: Int(pixels.width),
                                        screenHeight: Int(pixels.height))
    }

    /// The current direction's scale (the game view reports which direction the
    /// interface is in).
    static func currentRenderScale(for resolution: RenderResolution) -> Int {
        effectiveRenderScale(for: resolution,
                             isLandscape: GameViewDeviceMetrics.currentLayoutOrientation == .landscape)
    }
}
