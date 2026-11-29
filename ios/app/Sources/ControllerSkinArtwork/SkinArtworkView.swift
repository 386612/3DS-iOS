//
//  SkinArtworkView.swift
//  3ds2apple
//
//  M4: the skin's background and item artwork, drawn between the Metal screen
//  stage and the controls overlay (design 6.6, level 1-2):
//  1. the background is drawn at the skinFrame and has the two console-screen
//     picture rectangles punched out with an even-odd mask, so the game picture
//     below shows through exactly where the GPU presenter draws it;
//  2. every item with artwork is drawn at its skin frame; a thumbstick's artwork
//     follows the live stick vector; pressed items get the pressed feedback;
//  3. an item whose asset cannot be loaded falls back to a small vector control
//     at the same frame instead of disappearing.
//
//  The artwork mode applies the global overlay-opacity multiplier only: per-item
//  size scales and opacities are deliberately ignored (design D8) so the art
//  keeps the skin's own geometry. Everything here is non-interactive; the hit
//  layer is SkinControlsView.
//
//  The view must be placed on the whole game view (the same container the skin
//  layout was computed for, full-bleed with no safe-area inset): skin geometry,
//  the background holes and the presenter rectangles all share that coordinate
//  space.
//

import CoreGraphics
import SwiftUI
import UIKit

// MARK: - Screen content

/// What the two console-screen rectangles do in an artwork layer.
enum SkinScreenContent: Equatable {
    /// Punch the screens out of the background so the game picture below shows
    /// through (the in-game artwork layer).
    case holes
    /// Draw neutral placeholders in the screen rectangles (settings preview,
    /// QA screenshots without a running game).
    case placeholder
    /// Leave the background whole (no game picture below).
    case none
}

// MARK: - Interaction state

/// The live press and analog state the hit layer publishes and the artwork layer
/// renders: pressed buttons/directions and the two stick vectors.
struct SkinInteractionState: Equatable {
    var pressedControls: Set<SkinControlKey> = []
    var stickVectors: [SkinControlKey: CGVector] = [:]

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

// MARK: - Artwork view

/// The static skin artwork: background with screen holes, item artwork and
/// thumbstick artwork. Never hit-testable; put SkinControlsView above it.
struct SkinArtworkView: View {
    let layout: SkinLayout
    /// The installed skin's package directory (the folder with info.json and the
    /// assets; M2 SkinStore supplies SkinInstalledSkin.skinDirectoryURL).
    let packageDirectory: URL
    var renderer: SkinAssetRenderer = .shared
    /// The global controls-opacity multiplier (Settings "overlay opacity").
    var opacityScale: Double = 1.0
    /// Per-row visibility from the existing "Toggle controls" rows (see
    /// SkinArtworkVisibility); a hidden item loses its artwork.
    var isItemVisible: (SkinLayoutItem) -> Bool = { _ in true }
    var screenContent: SkinScreenContent = .holes
    /// Press / stick state from SkinControlsView. Defaults to nothing pressed.
    var interaction: SkinInteractionState = SkinInteractionState()

    @Environment(\.displayScale) private var displayScale

    private var container: CGSize { layout.frame.containerSize }
    private var presentation: SkinScreenPresentation? { SkinScreenPresentation(layout: layout) }
    private var clampedOpacity: Double { min(max(opacityScale, 0), 1) }
    private var artworkItems: [SkinLayoutItem] {
        guard container.width >= 1, container.height >= 1 else { return [] }
        return layout.items.filter { $0.hasArtwork && isItemVisible($0) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if container.width >= 1, container.height >= 1 {
                Color.clear
                if let backgroundName = layout.backgroundAssetName {
                    SkinBackgroundArtworkView(layout: layout,
                                              assetName: backgroundName,
                                              packageDirectory: packageDirectory,
                                              renderer: renderer,
                                              screenContent: screenContent)
                }
                if screenContent == .placeholder {
                    SkinScreenPlaceholderView(presentation: presentation, container: container)
                }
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
        .accessibilityIdentifier("skin-artwork")
    }

    private func artworkView(for item: SkinLayoutItem) -> some View {
        let extent = SkinArtworkGeometry.artworkExtent(for: item, skinScale: layout.frame.scale)
        return SkinItemArtworkView(item: item,
                                   skinScale: layout.frame.scale,
                                   extent: extent,
                                   packageDirectory: packageDirectory,
                                   renderer: renderer,
                                   isPressed: interaction.isPressed(item),
                                   stickVector: interaction.vector(for: item))
            .frame(width: max(extent.width, 1), height: max(extent.height, 1))
            .position(x: extent.midX, y: extent.midY)
    }
}

// MARK: - Background

/// The background artwork with the two screen pictures masked out. The image is
/// loaded on a background task and fades in within 120 ms (design 6.6).
private struct SkinBackgroundArtworkView: View {
    let layout: SkinLayout
    let assetName: String
    let packageDirectory: URL
    let renderer: SkinAssetRenderer
    let screenContent: SkinScreenContent

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var container: CGSize { layout.frame.containerSize }
    private var holes: [CGRect] {
        guard screenContent == .holes,
              let presentation = SkinScreenPresentation(layout: layout) else {
            return []
        }
        return presentation.pictureRects(in: container)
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
        .mask(SkinScreenHoleShape(holes: holes)
                .fill(Color.white, style: FillStyle(eoFill: true)))
        .animation(.easeOut(duration: 0.12), value: image != nil)
        .task(id: loadKey) { await load() }
        .accessibilityIdentifier("skin-background")
    }

    private var loadKey: String {
        let scale = Int((displayScale * 100).rounded())
        return "\(assetName)|\(Int(container.width.rounded()))x\(Int(container.height.rounded()))|\(scale)"
    }

    private func load() async {
        let rendered = await renderer.backgroundImage(for: layout,
                                                      packageDirectory: packageDirectory,
                                                      displayScale: displayScale)
        guard !Task.isCancelled else { return }
        image = rendered
    }
}

/// The even-odd mask: the whole container minus the screen picture rectangles.
private struct SkinScreenHoleShape: Shape {
    let holes: [CGRect]

    func path(in rect: CGRect) -> Path {
        Path(SkinArtworkGeometry.backgroundMaskPath(in: rect, holes: holes))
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

/// One item's artwork: the static asset at the item frame and/or the movable
/// thumbstick artwork. A failed asset load falls back to a small vector control
/// at the same geometry so the control never disappears (design 6.5).
private struct SkinItemArtworkView: View {
    let item: SkinLayoutItem
    let skinScale: CGFloat
    /// The artwork canvas in game-view points (item frame union thumbstick art).
    let extent: CGRect
    let packageDirectory: URL
    let renderer: SkinAssetRenderer
    let isPressed: Bool
    let stickVector: CGVector

    @Environment(\.displayScale) private var displayScale
    @State private var baseImage: UIImage?
    @State private var baseFailed = false
    @State private var thumbstickImage: UIImage?
    @State private var thumbstickFailed = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let baseImage {
                Image(uiImage: baseImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: max(item.frame.width, 1), height: max(item.frame.height, 1))
                    .position(x: localFrame.midX, y: localFrame.midY)
            } else if baseFailed {
                SkinFallbackControlView(item: item,
                                        localFrame: localFrame,
                                        isPressed: isPressed,
                                        stickVector: stickVector)
            }
            if let thumbstickImage, let artSize = thumbstickArtSize, let center = thumbstickCenter {
                Image(uiImage: thumbstickImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: artSize.width, height: artSize.height)
                    .position(x: center.x, y: center.y)
            } else if thumbstickFailed, let center = thumbstickCenter, let size = fallbackKnobSize {
                Circle()
                    .fill(Color.white.opacity(isPressed ? 0.42 : 0.24))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.30), lineWidth: 1))
                    .frame(width: size.width, height: size.height)
                    .position(x: center.x, y: center.y)
            }
        }
        .frame(width: max(extent.width, 1), height: max(extent.height, 1), alignment: .topLeading)
        // Design 6.6 item 4: presses highlight buttons and the D-pad; the two
        // thumbsticks have no pressed artwork (their art already follows the
        // finger), so they keep a steady brightness and scale.
        .brightness(isAnalog ? 0 : (isPressed ? 0.18 : 0))
        .scaleEffect(isAnalog ? 1 : (isPressed ? 0.97 : 1))
        .animation(.easeOut(duration: 0.08), value: isPressed)
        .task(id: loadKey) { await loadArtwork() }
    }

    private var isAnalog: Bool {
        if case .analog = item.kind { return true }
        return false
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
        let center = SkinHitTesting.thumbstickArtCenter(frame: item.frame,
                                                        artSize: artSize,
                                                        vector: stickVector)
        return CGPoint(x: center.x - extent.minX, y: center.y - extent.minY)
    }

    private var fallbackKnobSize: CGSize? {
        guard let artSize = thumbstickArtSize else { return nil }
        let side = max(min(artSize.width, artSize.height) * 0.34, 6)
        return CGSize(width: side, height: side)
    }

    private var loadKey: String {
        let scale = Int((displayScale * 100).rounded())
        let width = Int(extent.width.rounded())
        let height = Int(extent.height.rounded())
        return "\(item.index)|\(item.assetName ?? "-")|\(item.thumbstick?.name ?? "-")|\(width)x\(height)|\(scale)"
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
            baseFailed = rendered == nil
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
            thumbstickFailed = rendered == nil
        }
    }
}

// MARK: - Fallback artwork

/// A minimal vector control at the skin item's own frame, used only when the
/// item's asset is missing or unreadable (design 6.5 fallback). The hit layer
/// still owns input; this only keeps the control visible.
private struct SkinFallbackControlView: View {
    let item: SkinLayoutItem
    let localFrame: CGRect
    let isPressed: Bool
    let stickVector: CGVector

    var body: some View {
        switch item.kind {
        case .analog:
            analogFallback
        default:
            buttonFallback
        }
    }

    private var symbol: String {
        if case .button(let key) = item.kind {
            return ControlElement(rawValue: key.rawValue)?.symbol ?? "?"
        }
        if case .dpad = item.kind { return "✛" }
        return "◉"
    }

    private var buttonFallback: some View {
        let side = max(min(localFrame.width, localFrame.height), 1)
        return RoundedRectangle(cornerRadius: side * 0.42, style: .continuous)
            .fill(Color.black.opacity(isPressed ? 0.62 : 0.42))
            .overlay(
                RoundedRectangle(cornerRadius: side * 0.42, style: .continuous)
                    .strokeBorder(Color.white.opacity(isPressed ? 0.55 : 0.25), lineWidth: 1)
            )
            .overlay(
                Text(symbol)
                    .font(.system(size: max(min(side * 0.42, 20), 8),
                                  weight: .semibold,
                                  design: .rounded))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            )
            .frame(width: max(localFrame.width, 1), height: max(localFrame.height, 1))
            .position(x: localFrame.midX, y: localFrame.midY)
    }

    private var analogFallback: some View {
        let side = max(min(localFrame.width, localFrame.height), 1)
        let knobSide = side * 0.42
        let travel = max((side - knobSide) / 2, 0)
        let offset = CGSize(width: stickVector.dx * travel, height: -stickVector.dy * travel)
        return ZStack {
            Circle()
                .fill(Color.black.opacity(isPressed ? 0.62 : 0.42))
            Circle()
                .strokeBorder(Color.white.opacity(isPressed ? 0.55 : 0.28), lineWidth: 1)
            Circle()
                .fill(Color.white.opacity(0.26))
                .frame(width: knobSide, height: knobSide)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1))
                .offset(offset)
        }
        .frame(width: side, height: side)
        .position(x: localFrame.midX, y: localFrame.midY)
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
