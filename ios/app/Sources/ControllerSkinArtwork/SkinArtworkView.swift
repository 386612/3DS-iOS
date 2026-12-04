//
//  SkinArtworkView.swift
//  3ds2apple
//
//  The skin artwork layers (0.5.1 beta6 renderer):
//  1. the background layer: one PDF/PNG scaled to the skin frame. Normal skins
//     draw it BELOW the game picture; translucent overlay skins draw it ABOVE
//     (Delta's translucent flag). It is never punched with holes: a normal skin
//     simply puts the picture over the background.
//  2. the item artwork layer: every item that has asset.normal/selected artwork
//     or a movable thumbstick knob, drawn at the item frame. Artless items draw
//     nothing: the skin's background art owns their look (items only define the
//     hit area).
//  The hit layer (SkinControlsView) is a separate view on top; this file is
//  non-interactive. Everything is laid out in the skin stage the layout was
//  computed for (the physical screen for edge-to-edge skins).
//
//  No GPL code or text is copied; the renderer follows the public DeltaSkin /
//  ManicSkin format documentation.
//

import CoreGraphics
import SwiftUI
import UIKit

// MARK: - Screen content

/// What the two console-screen rectangles do in the preview artwork layer.
enum SkinScreenContent: Equatable {
    /// Draw neutral placeholders in the screen rectangles (settings preview,
    /// QA screenshots without a running game).
    case placeholder
    /// Leave the skin art whole (the game picture is provided by the screen
    /// stage in game; the settings preview without placeholders).
    case none
}

// MARK: - Interaction state

/// The live press and analog state the hit layer publishes and the artwork layer
/// renders: pressed buttons/directions and the two stick vectors.
struct SkinInteractionState: Equatable {
    var pressedControls: Set<SkinControlKey> = []
    var stickVectors: [SkinControlKey: CGVector] = [:]
    /// Latched state of ManicEMU switch buttons, keyed by item index. A
    /// self-retracting switch is only on while its item is pressed; a normal
    /// switch toggles on each tap.
    var switchStates: [Int: Bool] = [:]

    /// True while the switch-button item is latched on (or pressed, for a
    /// self-retracting switch).
    func isSwitchOn(_ item: SkinLayoutItem) -> Bool {
        switchStates[item.index] == true
    }

    mutating func setSwitch(_ item: SkinLayoutItem, on: Bool) {
        if on {
            switchStates[item.index] = true
        } else {
            switchStates.removeValue(forKey: item.index)
        }
    }

    func isPressed(_ item: SkinLayoutItem) -> Bool {
        switch item.kind {
        case .button(let key):
            return pressedControls.contains(key)
        case .dpad:
            return pressedControls.contains(.dpadUp)
                || pressedControls.contains(.dpadDown)
                || pressedControls.contains(.dpadLeft)
                || pressedControls.contains(.dpadRight)
        case .analog(let key):
            let vector = stickVectors[key] ?? .zero
            return vector.dx != 0 || vector.dy != 0
        case .touch, .passive:
            return false
        }
    }

    func vector(for item: SkinLayoutItem) -> CGVector {
        guard case .analog(let key) = item.kind else { return .zero }
        return stickVectors[key] ?? .zero
    }

    mutating func setPressed(_ key: SkinControlKey, _ pressed: Bool) {
        if pressed {
            pressedControls.insert(key)
        } else {
            pressedControls.remove(key)
        }
    }

    mutating func setVector(_ vector: CGVector, for key: SkinControlKey) {
        if vector.dx == 0 && vector.dy == 0 {
            stickVectors.removeValue(forKey: key)
        } else {
            stickVectors[key] = vector
        }
    }
}

// MARK: - Composite artwork view (preview / settings)

/// Background + optional screen placeholders + item artwork. This composite is
/// used by the settings preview; the in-game renderer composes the background
/// layer, the picture and the item layer separately (so the background can be
/// below or above the picture and the item layer stays on top of both).
struct SkinArtworkView: View {
    let layout: SkinLayout
    /// The installed skin's package directory (the folder with info.json and the
    /// assets; SkinStore supplies SkinInstalledSkin.skinDirectoryURL).
    let packageDirectory: URL
    var renderer: SkinAssetRenderer = .shared
    /// The global controls-opacity multiplier (Settings "overlay opacity").
    var opacityScale: Double = 1.0
    /// Per-row visibility from the existing "Toggle controls" rows.
    var isItemVisible: (SkinLayoutItem) -> Bool = { _ in true }
    var screenContent: SkinScreenContent = .none
    /// Press / stick state from SkinControlsView. Defaults to nothing pressed.
    var interaction: SkinInteractionState = SkinInteractionState()

    private var container: CGSize { layout.frame.containerSize }
    private var presentation: SkinScreenPresentation? { SkinScreenPresentation(layout: layout) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if container.width >= 1, container.height >= 1 {
                Color.clear
                if layout.translucent {
                    // Overlay skin: the skin art sits above the picture, so in
                    // the preview the placeholders go below the background.
                    placeholderIfNeeded
                    background
                } else {
                    background
                    placeholderIfNeeded
                }
                SkinItemsLayerView(layout: layout,
                                   packageDirectory: packageDirectory,
                                   renderer: renderer,
                                   opacityScale: opacityScale,
                                   isItemVisible: isItemVisible,
                                   interaction: interaction)
            }
        }
        .frame(width: max(container.width, 1),
               height: max(container.height, 1),
               alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityIdentifier("skin-artwork")
    }

    @ViewBuilder
    private var background: some View {
        if let backgroundName = layout.backgroundAssetName {
            SkinBackgroundLayerView(layout: layout,
                                    assetName: backgroundName,
                                    packageDirectory: packageDirectory,
                                    renderer: renderer,
                                    opacityScale: opacityScale)
        }
    }

    @ViewBuilder
    private var placeholderIfNeeded: some View {
        if screenContent == .placeholder {
            SkinScreenPlaceholderView(presentation: presentation, container: container)
        }
    }
}

// MARK: - Background layer

/// The background artwork alone. Normal skins draw it below the game picture
/// (no holes: the picture is the top layer); translucent overlay skins draw it
/// above the picture, so its own alpha lets the console picture show through.
struct SkinBackgroundLayerView: View {
    let layout: SkinLayout
    let assetName: String
    let packageDirectory: URL
    var renderer: SkinAssetRenderer = .shared
    var opacityScale: Double = 1.0
    /// The skin outputFrames to punch out of the background (normal skins: the
    /// skin art is an opaque overlay around the game picture, so the picture
    /// must show through those holes). Empty means "draw the whole background"
    /// (translucent overlay skins: their own alpha lets the picture through).
    var holes: [CGRect] = []

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var container: CGSize { layout.frame.containerSize }
    private var clampedOpacity: Double { min(max(opacityScale, 0), 1) }
    private var clampedHoles: [CGRect] {
        holes.filter { $0.width > 0.5 && $0.height > 0.5 && $0.width.isFinite && $0.height.isFinite }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: layout.frame.size.width, height: layout.frame.size.height)
                    .offset(x: layout.frame.origin.x, y: layout.frame.origin.y)
                    .transition(.opacity)
            } else {
                Color.clear
            }
        }
        .frame(width: max(container.width, 1),
               height: max(container.height, 1),
               alignment: .topLeading)
        .mask(SkinBackgroundHoleMask(holes: clampedHoles))
        .opacity(clampedOpacity)
        .animation(.easeOut(duration: 0.12), value: image != nil)
        .task(id: loadKey) { await load() }
        .allowsHitTesting(false)
        .accessibilityIdentifier("skin-background")
    }

    private var loadKey: String {
        let scale = Int((displayScale * 100).rounded())
        let width = Int(container.width.rounded())
        let height = Int(container.height.rounded())
        return "\(assetName)|\(width)x\(height)|\(scale)"
    }

    private func load() async {
        let rendered = await renderer.backgroundImage(for: layout,
                                                      packageDirectory: packageDirectory,
                                                      displayScale: displayScale)
        guard !Task.isCancelled else { return }
        image = rendered
    }
}

/// The even-odd mask for a normal skin's background: the whole layer minus the
/// two skin outputFrame rectangles (where the stretched game picture is drawn).
/// Translucent overlay skins pass no holes and keep the whole layer so their own
/// alpha shows the picture through.
private struct SkinBackgroundHoleMask: View {
    let holes: [CGRect]

    var body: some View {
        if holes.isEmpty {
            Rectangle().fill(Color.white)
        } else {
            SkinHolesShape(holes: holes).fill(Color.white, style: FillStyle(eoFill: true))
        }
    }
}

private struct SkinHolesShape: Shape {
    let holes: [CGRect]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        for hole in holes {
            let clipped = hole.intersection(rect)
            if !clipped.isNull, clipped.width > 0, clipped.height > 0 {
                path.addRect(clipped)
            }
        }
        return path
    }
}

// MARK: - Item artwork layer

/// Every skin item that carries artwork, plus its movable thumbstick knob.
/// Artless items draw nothing (the background art / game picture is their look);
/// the hit layer still handles their input.
struct SkinItemsLayerView: View {
    let layout: SkinLayout
    let packageDirectory: URL
    var renderer: SkinAssetRenderer = .shared
    var opacityScale: Double = 1.0
    var isItemVisible: (SkinLayoutItem) -> Bool = { _ in true }
    var interaction: SkinInteractionState = SkinInteractionState()

    private var container: CGSize { layout.frame.containerSize }
    private var clampedOpacity: Double { min(max(opacityScale, 0), 1) }
    private var artworkItems: [SkinLayoutItem] {
        guard container.width >= 1, container.height >= 1 else { return [] }
        return layout.items.filter { $0.hasArtwork && isItemVisible($0) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if container.width >= 1, container.height >= 1 {
                Color.clear
                ForEach(artworkItems, id: \.index) { item in
                    artworkView(for: item)
                }
            }
        }
        .frame(width: max(container.width, 1),
               height: max(container.height, 1),
               alignment: .topLeading)
        .opacity(clampedOpacity)
        .allowsHitTesting(false)
        .accessibilityIdentifier("skin-item-artwork")
    }

    private func artworkView(for item: SkinLayoutItem) -> some View {
        let extent = SkinArtworkGeometry.artworkExtent(for: item, skinScale: layout.frame.scale)
        return SkinItemArtworkView(item: item,
                                   skinScale: layout.frame.scale,
                                   extent: extent,
                                   packageDirectory: packageDirectory,
                                   renderer: renderer,
                                   isPressed: interaction.isPressed(item),
                                   switchOn: interaction.isSwitchOn(item),
                                   stickVector: interaction.vector(for: item))
            .frame(width: max(extent.width, 1), height: max(extent.height, 1))
            .position(x: extent.midX, y: extent.midY)
    }
}

// MARK: - Screen placeholders

/// Neutral stand-ins for the two console screens (settings preview/QA): the
/// screen layout is visible without a running game or any game picture.
private struct SkinScreenPlaceholderView: View {
    let presentation: SkinScreenPresentation?
    let container: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let presentation {
                placeholder(presentation.top.pictureRect(in: container),
                            label: L10n.tr("Top screen"))
                placeholder(presentation.bottom.pictureRect(in: container),
                            label: L10n.tr("Bottom screen"))
            }
        }
        .frame(width: max(container.width, 1),
               height: max(container.height, 1),
               alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityIdentifier("skin-screen-placeholders")
    }

    private func placeholder(_ rect: CGRect, label: String) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(white: 0.16))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            )
            .overlay(
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white.opacity(0.45))
            )
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .position(x: rect.midX, y: rect.midY)
    }
}

// MARK: - One item

/// One item's artwork: the normal or selected asset at the item frame and/or
/// the movable thumbstick knob. A missing/unreadable asset draws nothing (the
/// skin's own background is the look; we never paint our own button over a
/// skin-declared item).
private struct SkinItemArtworkView: View {
    let item: SkinLayoutItem
    let skinScale: CGFloat
    /// The artwork canvas in game-view points (item frame union thumbstick art).
    let extent: CGRect
    let packageDirectory: URL
    let renderer: SkinAssetRenderer
    let isPressed: Bool
    /// ManicEMU switch-button latched state (only meaningful when the item has
    /// an animation/selected art).
    let switchOn: Bool
    let stickVector: CGVector

    @Environment(\.displayScale) private var displayScale
    @State private var baseImage: UIImage?
    @State private var selectedImage: UIImage?
    @State private var thumbstickImage: UIImage?
    /// The visible (non-transparent) part of the knob artwork, in points. The
    /// PDF/PNG pages carry transparent padding; the travel uses the visible
    /// content so the knob stays inside the item frame like in Delta/ManicEMU.
    @State private var knobVisibleSize: CGSize?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image = displayedBaseImage {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: max(baseArtRect.width, 1), height: max(baseArtRect.height, 1))
                    .position(x: baseArtCenter.x, y: baseArtCenter.y)
            }
            if let thumbstickImage, let artSize = thumbstickArtSize, let center = thumbstickCenter {
                Image(uiImage: thumbstickImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: artSize.width, height: artSize.height)
                    .position(x: center.x, y: center.y)
            }
        }
        .frame(width: max(extent.width, 1), height: max(extent.height, 1), alignment: .topLeading)
        // A skin with selected artwork gets the real selected/pressed state; the
        // press feedback below only applies when the skin has neither selected
        // artwork nor a switch animation (the thumbsticks follow the finger).
        .brightness(isAnalog || hasSelectedArtwork || hasSwitchAnimation ? 0 : (isPressed ? 0.18 : 0))
        .scaleEffect(isAnalog || hasSelectedArtwork || hasSwitchAnimation ? 1 : (isPressed ? 0.97 : 1))
        .animation(.easeOut(duration: 0.08), value: isPressed)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: switchProgress)
        .task(id: loadKey) { await loadArtwork() }
    }

    private var isAnalog: Bool {
        if case .analog = item.kind { return true }
        return false
    }

    private var hasSelectedArtwork: Bool {
        item.selectedAssetName != nil
    }

    private var hasSwitchAnimation: Bool {
        item.switchAnimationRects(skinScale: skinScale) != nil
    }

    /// The artwork rectangle in canvas coordinates: the item frame normally, or
    /// the interpolated ManicEMU switch animation begin/end rectangle when this
    /// is a switch button.
    private var baseArtRect: CGRect {
        let rect = animationRects?.rect(progress: switchProgress) ?? item.frame
        return rect.offsetBy(dx: -extent.minX, dy: -extent.minY)
    }

    private var baseArtCenter: CGPoint {
        CGPoint(x: baseArtRect.midX, y: baseArtRect.midY)
    }

    private var animationRects: SkinSwitchAnimationRects? {
        item.switchAnimationRects(skinScale: skinScale)
    }

    /// 0 = begin frame (off), 1 = end frame (on). A self-retracting switch is
    /// on only while the item is pressed; a normal switch follows the latch.
    private var switchProgress: Double {
        guard item.animation?.isSupported == true else { return 0 }
        if item.selfRetracting {
            return isPressed ? 1 : 0
        }
        return switchOn ? 1 : 0
    }

    private var isSelectedArtworkState: Bool {
        isPressed || switchOn
    }

    private var displayedBaseImage: UIImage? {
        if isSelectedArtworkState, let selectedImage { return selectedImage }
        return baseImage
    }

    private var localFrame: CGRect {
        item.frame.offsetBy(dx: -extent.minX, dy: -extent.minY)
    }

    private var thumbstickArtSize: CGSize? {
        guard let thumbstick = item.thumbstick else { return nil }
        return SkinArtworkGeometry.thumbstickArtSize(thumbstick, skinScale: skinScale)
    }

    private var thumbstickCenter: CGPoint? {
        guard let artSize = thumbstickArtSize else { return nil }
        let travel = SkinArtworkGeometry.thumbstickTravel(frame: item.frame,
                                                         knobSize: knobVisibleSize)
        let center = SkinHitTesting.thumbstickArtCenter(frame: item.frame,
                                                        travel: travel,
                                                        vector: stickVector)
        return CGPoint(x: center.x - extent.minX, y: center.y - extent.minY)
    }

    private var loadKey: String {
        let scale = Int((displayScale * 100).rounded())
        let width = Int(extent.width.rounded())
        let height = Int(extent.height.rounded())
        return "\(item.index)|\(item.assetName ?? "-")|\(item.selectedAssetName ?? "-")|\(item.thumbstick?.name ?? "-")|\(width)x\(height)|\(scale)"
    }

    private func loadArtwork() async {
        if let assetName = item.assetName {
            let rendered = await renderer.image(named: assetName,
                                                in: packageDirectory,
                                                pointSize: item.frame.size,
                                                displayScale: displayScale,
                                                role: .item)
            guard !Task.isCancelled else { return }
            baseImage = rendered
        }
        if let selectedAssetName = item.selectedAssetName, selectedAssetName != item.assetName {
            let rendered = await renderer.image(named: selectedAssetName,
                                                in: packageDirectory,
                                                pointSize: item.frame.size,
                                                displayScale: displayScale,
                                                role: .item)
            guard !Task.isCancelled else { return }
            selectedImage = rendered
        }
        if let thumbstick = item.thumbstick {
            let artSize = SkinArtworkGeometry.thumbstickArtSize(thumbstick, skinScale: skinScale)
            let rendered = await renderer.image(named: thumbstick.name,
                                                in: packageDirectory,
                                                pointSize: artSize,
                                                displayScale: displayScale,
                                                role: .item)
            guard !Task.isCancelled else { return }
            thumbstickImage = rendered
            knobVisibleSize = rendered.flatMap {
                Self.visibleContentSize(of: $0, displayScale: displayScale)
            }
        }
    }

    /// The visible (alpha > threshold) content of a rendered knob bitmap, in
    /// game-view points. The skin PDFs/PNGs include large transparent margins
    /// (AtomicPurple: a 220 pt page with a ~90 pt knob), so the travel must use
    /// the real knob, not the page. Only called once per loaded knob; the 4 MP
    /// cap matches the item pixel budget.
    private static func visibleContentSize(of image: UIImage, displayScale: CGFloat) -> CGSize? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0, width * height <= 4_000_000 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where pixels[row + x * 4 + 3] > 8 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let scale = max(displayScale, 0.001)
        return CGSize(width: CGFloat(maxX - minX + 1) / scale,
                      height: CGFloat(maxY - minY + 1) / scale)
    }
}

// MARK: - Preview

/// A read-only skin layout preview: background and item artwork with neutral
/// screen placeholders. Used by the skin detail/list pages and by QA (no game
/// picture, no input). The container is the whole preview box; the caller should
/// pass a layout computed for exactly that size.
struct SkinLayoutPreview: View {
    let layout: SkinLayout
    let packageDirectory: URL

    var body: some View {
        SkinArtworkView(layout: layout,
                        packageDirectory: packageDirectory,
                        screenContent: .placeholder)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityIdentifier("skin-layout-preview")
    }
}
