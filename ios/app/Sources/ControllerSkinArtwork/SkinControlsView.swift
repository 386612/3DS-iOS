//
//  SkinControlsView.swift
//  3ds2apple
//
//  M4: the interactive layer for the selected skin's artwork. It replaces the vector
//  overlay's hit geometry while the skin draws the controls:
//  - every item the skin draws is hit-tested with its own hitFrame (item frame +
//    extendedEdges, design 6.8.3), so the padding written into the skin works;
//  - buttons report the same ZK_BUTTON_* bits as VirtualControlsView and keep
//    the existing per-control gesture semantics (press on touch-down, release on
//    lift, slide off the control still held);
//  - the D-pad item maps its frame to the Delta 3x3 cells (corners press two
//    directions, the centre is neutral) and reports direction changes while the
//    finger slides;
//  - thumbstick items report the analog vector (with the Settings dead zone) and
//    publish it so the artwork layer moves the thumbstick art;
//  - items without artwork are left to VirtualControlsView at their skin-derived
//    positions (P1-A fill-in controls, design 6.6 item 2);
//  - the reverseScreens / swap-screens item keeps its artwork but never triggers
//    a swap while the skin supplies the artwork (D9).
//
//  GameView places SkinArtworkView below this layer and VirtualControlsView
//  (with skippedElements = the controls the skin draws) above it.
//

import CoreGraphics
import SwiftUI
import UIKit

// MARK: - Hit layer

/// The transparent hit layer over the skin artwork. Takes the same callbacks as
/// VirtualControlsView so GameView can wire both overlays identically.
struct SkinControlsView: View {
    let layout: SkinLayout
    /// Shared with the artwork layer: pressed controls and stick vectors.
    @Binding var interaction: SkinInteractionState
    /// Per-row visibility from the existing "Toggle controls" rows.
    var isItemVisible: (SkinLayoutItem) -> Bool = { _ in true }
    /// Analog-stick dead zone (Settings Gamepad page), 0...0.35.
    var deadzone: Double = 0.14
    var haptics: Bool = false
    /// "Show virtual controls" off: keep only the Settings/HOME item live so the
    /// in-game menu stays reachable (mirrors VirtualControlsView.showsOnlySettings).
    var showsOnlySettings: Bool = false
    /// Controls the skin presentation ignores even though the skin draws them.
    var excludedControls: Set<SkinControlKey> = [.swapScreens]
    /// QA aid: outline every live hitFrame.
    var debugShowsHitFrames: Bool = false

    var onButton: (UInt32, Bool) -> Void = { _, _ in }
    var onCirclePad: (Float, Float) -> Void = { _, _ in }
    var onCStick: (Float, Float) -> Void = { _, _ in }
    var onFastForward: (Bool) -> Void = { _ in }
    var onQuickSave: () -> Void = {}
    var onQuickLoad: () -> Void = {}
    var onSwapScreens: () -> Void = {}
    var onSettings: () -> Void = {}
    /// Played when a skin button is pressed, if the package has a root sound.caf.
    var onButtonSound: () -> Void = {}

    private var container: CGSize { layout.frame.containerSize }

    /// The items this layer owns, in skin order (later items are drawn on top
    /// and, like the skin format, the first item mapped to a control wins over a
    /// duplicate; design 6.8.5).
    private var interactiveItems: [SkinLayoutItem] {
        guard container.width >= 1, container.height >= 1 else { return [] }
        var claimed = Set<SkinControlKey>()
        var result: [SkinLayoutItem] = []
        for item in layout.items {
            let keys: [SkinControlKey]
            switch item.kind {
            case .touch, .passive:
                continue
            case .button(let key), .analog(let key):
                keys = [key]
            case .dpad:
                keys = [.dpadUp, .dpadDown, .dpadLeft, .dpadRight]
            }
            guard !keys.contains(where: { claimed.contains($0) }) else { continue }
            claimed.formUnion(keys)
            guard item.hasArtwork, !item.isHiddenByScreenOverlap, isItemVisible(item) else {
                continue
            }
            guard keys.allSatisfy({ isInteractive($0) }) else { continue }
            result.append(item)
        }
        return result
    }

    private func isInteractive(_ key: SkinControlKey) -> Bool {
        guard !excludedControls.contains(key) else { return false }
        return showsOnlySettings ? key == .settings : true
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if container.width >= 1, container.height >= 1 {
                ForEach(interactiveItems, id: \.index) { item in
                    hitArea(for: item)
                        .frame(width: max(item.hitFrame.width, 1),
                               height: max(item.hitFrame.height, 1))
                        .position(x: item.hitFrame.midX, y: item.hitFrame.midY)
                }
                if debugShowsHitFrames {
                    ForEach(interactiveItems, id: \.index) { item in
                        Rectangle()
                            .stroke(Color.green.opacity(0.8), lineWidth: 1)
                            .frame(width: max(item.hitFrame.width, 1),
                                   height: max(item.hitFrame.height, 1))
                            .position(x: item.hitFrame.midX, y: item.hitFrame.midY)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(width: max(container.width, 1),
               height: max(container.height, 1),
               alignment: .topLeading)
        .accessibilityIdentifier("skin-controls")
    }

    @ViewBuilder
    private func hitArea(for item: SkinLayoutItem) -> some View {
        switch item.kind {
        case .button(let key):
            SkinButtonHitArea(item: item,
                              key: key,
                              interaction: $interaction,
                              haptics: haptics,
                              onButton: onButton,
                              onFastForward: onFastForward,
                              onQuickSave: onQuickSave,
                              onQuickLoad: onQuickLoad,
                              onSwapScreens: onSwapScreens,
                              onSettings: onSettings,
                              onButtonSound: onButtonSound)
        case .analog(let key):
            SkinAnalogHitArea(item: item,
                              key: key,
                              interaction: $interaction,
                              deadzone: deadzone,
                              haptics: haptics,
                              onChange: key == .circlePad ? onCirclePad : onCStick)
        case .dpad:
            SkinDpadHitArea(item: item,
                            interaction: $interaction,
                            haptics: haptics,
                            onButton: onButton)
        case .touch, .passive:
            EmptyView()
        }
    }
}


// MARK: - UIKit touch delivery

/// Direct touch delivery for controller-skin controls. A single tracked touch
/// receives immediate down/move/up callbacks without SwiftUI gesture arbitration.
private struct SkinControlTouchSurface: UIViewRepresentable {
    let onBegan: (CGPoint) -> Void
    let onMoved: (CGPoint) -> Void
    let onEnded: () -> Void

    func makeUIView(context: Context) -> SkinControlTouchView {
        let view = SkinControlTouchView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.onBegan = onBegan
        view.onMoved = onMoved
        view.onEnded = onEnded
        return view
    }

    func updateUIView(_ view: SkinControlTouchView, context: Context) {
        view.onBegan = onBegan
        view.onMoved = onMoved
        view.onEnded = onEnded
    }
}

private final class SkinControlTouchView: UIView {
    var onBegan: ((CGPoint) -> Void)?
    var onMoved: ((CGPoint) -> Void)?
    var onEnded: (() -> Void)?
    private var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = false
        isUserInteractionEnabled = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isMultipleTouchEnabled = false
        isUserInteractionEnabled = true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        onBegan?(touch.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch,
              let touch = touches.first(where: { $0 === activeTouch }) else { return }
        onMoved?(touch.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch,
              touches.contains(where: { $0 === activeTouch }) else { return }
        self.activeTouch = nil
        onEnded?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch,
              touches.contains(where: { $0 === activeTouch }) else { return }
        self.activeTouch = nil
        onEnded?()
    }
}

// MARK: - One button

/// One item-sized hit target. The gesture starts on touch-down, so a short tap
/// is not missed, and the release is always reported even when the finger slides
/// off the control (the same semantics as VirtualControlsView).
private struct SkinButtonHitArea: View {
    let item: SkinLayoutItem
    let key: SkinControlKey
    @Binding var interaction: SkinInteractionState
    let haptics: Bool
    let onButton: (UInt32, Bool) -> Void
    let onFastForward: (Bool) -> Void
    let onQuickSave: () -> Void
    let onQuickLoad: () -> Void
    let onSwapScreens: () -> Void
    let onSettings: () -> Void
    let onButtonSound: () -> Void

    @State private var isPressed = false

    /// ManicEMU switch button: an item with a spring animation and/or selected
    /// artwork latches a state on each tap (selfRetracting only while pressed).
    private var isSwitchButton: Bool {
        item.animation?.isSupported == true || item.selectedAssetName != nil
    }

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                SkinControlTouchSurface(
                    onBegan: { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        press()
                    },
                    onMoved: { _ in },
                    onEnded: {
                        guard isPressed else { return }
                        isPressed = false
                        release()
                    }
                )
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier("skin-control-\(key.rawValue)")
    }

    private var buttonBit: UInt32? {
        ControlElement(rawValue: key.rawValue)?.buttonBit
    }

    private var accessibilityLabel: String {
        ControlElement(rawValue: key.rawValue)?.accessibilityTitle ?? key.rawValue
    }

    private func press() {
        interaction.setPressed(key, true)
        if isSwitchButton, item.selfRetracting {
            interaction.setSwitch(item, on: true)
        }
        if haptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        onButtonSound()
        if let bit = buttonBit {
            onButton(bit, true)
        }
    }

    private func release() {
        interaction.setPressed(key, false)
        if isSwitchButton {
            if item.selfRetracting {
                interaction.setSwitch(item, on: false)
            } else {
                interaction.setSwitch(item, on: !interaction.isSwitchOn(item))
            }
        }
        if let bit = buttonBit {
            onButton(bit, false)
            return
        }
        switch key {
        case .fastForward:
            onFastForward(true)
        case .quickSave:
            onQuickSave()
        case .quickLoad:
            onQuickLoad()
        case .swapScreens:
            onSwapScreens()
        case .settings:
            onSettings()
        default:
            break
        }
    }
}

// MARK: - D-pad

/// The D-pad item: Delta semantics, the item frame is a 3x3 grid; the eight
/// border cells are directions (corners press two at once) and the centre is
/// neutral. Sliding between cells releases the old bits and presses the new ones.
private struct SkinDpadHitArea: View {
    let item: SkinLayoutItem
    @Binding var interaction: SkinInteractionState
    let haptics: Bool
    let onButton: (UInt32, Bool) -> Void

    @State private var pressedDirections: Set<SkinControlKey> = []

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                SkinControlTouchSurface(
                    onBegan: { update(at: globalPoint($0)) },
                    onMoved: { update(at: globalPoint($0)) },
                    onEnded: { releaseAll() }
                )
            }
            .accessibilityLabel(L10n.tr("D-pad"))
            .accessibilityIdentifier("skin-control-dpad")
    }

    private func globalPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: item.hitFrame.minX + location.x,
                y: item.hitFrame.minY + location.y)
    }

    private func keys(for cell: SkinDpadCell) -> Set<SkinControlKey> {
        switch cell {
        case .up: return [.dpadUp]
        case .down: return [.dpadDown]
        case .left: return [.dpadLeft]
        case .right: return [.dpadRight]
        case .upLeft: return [.dpadUp, .dpadLeft]
        case .upRight: return [.dpadUp, .dpadRight]
        case .downLeft: return [.dpadDown, .dpadLeft]
        case .downRight: return [.dpadDown, .dpadRight]
        case .neutral: return []
        }
    }

    private func update(at point: CGPoint) {
        let cell = SkinHitTesting.dpadCell(at: point, item: item) ?? .neutral
        let next = keys(for: cell)
        let removed = pressedDirections.subtracting(next)
        let added = next.subtracting(pressedDirections)
        pressedDirections = next
        for key in removed {
            interaction.setPressed(key, false)
            if let bit = ControlElement(rawValue: key.rawValue)?.buttonBit {
                onButton(bit, false)
            }
        }
        for key in added {
            interaction.setPressed(key, true)
            if haptics {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if let bit = ControlElement(rawValue: key.rawValue)?.buttonBit {
                onButton(bit, true)
            }
        }
    }

    private func releaseAll() {
        let pressed = pressedDirections
        pressedDirections = []
        for key in pressed {
            interaction.setPressed(key, false)
            if let bit = ControlElement(rawValue: key.rawValue)?.buttonBit {
                onButton(bit, false)
            }
        }
    }
}

// MARK: - Analog stick

/// A thumbstick item: the touch point relative to the item frame becomes the
/// vector (already clamped to the unit circle by SkinHitTesting), the Settings
/// dead zone is removed from the magnitude, and the vector is published so the
/// thumbstick artwork follows the finger. Releasing recentres it.
private struct SkinAnalogHitArea: View {
    let item: SkinLayoutItem
    let key: SkinControlKey
    @Binding var interaction: SkinInteractionState
    let deadzone: Double
    let haptics: Bool
    let onChange: (Float, Float) -> Void

    @State private var isActive = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                SkinControlTouchSurface(
                    onBegan: { point in
                        beginIfNeeded()
                        update(at: globalPoint(point))
                    },
                    onMoved: { point in update(at: globalPoint(point)) },
                    onEnded: {
                        isActive = false
                        interaction.setVector(.zero, for: key)
                        onChange(0, 0)
                    }
                )
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier("skin-control-\(key.rawValue)")
    }

    private var accessibilityLabel: String {
        ControlElement(rawValue: key.rawValue)?.accessibilityTitle ?? key.rawValue
    }

    private func beginIfNeeded() {
        guard !isActive else { return }
        isActive = true
        if haptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func globalPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: item.hitFrame.minX + location.x,
                y: item.hitFrame.minY + location.y)
    }

    private func update(at point: CGPoint) {
        let raw = SkinHitTesting.stickVector(at: point, frame: item.frame)
        let magnitude = (raw.dx * raw.dx + raw.dy * raw.dy).squareRoot()
        let zone = CGFloat(min(max(deadzone, 0), 0.9))
        guard magnitude > zone else {
            interaction.setVector(.zero, for: key)
            onChange(0, 0)
            return
        }
        let normalised = (magnitude - zone) / (1 - zone)
        let scale = normalised / magnitude
        let vector = CGVector(dx: raw.dx * scale, dy: raw.dy * scale)
        interaction.setVector(vector, for: key)
        onChange(Float(vector.dx), Float(vector.dy))
    }
}

// MARK: - Recommended composition

/// The recommended M4/M5 integration view: the skin artwork with the live hit
/// layer on top, sharing the press/analog state. GameView adds it between its
/// screen stage and the fill-in VirtualControlsView:
///
///   screenStage(...)
///   SkinControllerOverlay(layout: skinLayout,
///                         packageDirectory: installedSkin.skinDirectoryURL,
///                         isItemVisible: { SkinArtworkVisibility.isVisible($0) { element in
///                             settings.isControlVisible(element, orientation: orientation)
///                         } },
///                         hitTestingEnabled: true,
///                         deadzone: settings.effectiveAnalogDeadzone(titleID:),
///                         haptics: settings.haptics,
///                         showsOnlySettings: !settings.showTouchControls,
///                         onButton: { bit, pressed in model.setOverlayButton(bit, pressed: pressed) },
///                         ...)
///   VirtualControlsView(profile: settings.controlLayout(for:),
///                       ...,
///                       skippedElements: skinMode.skinDrawnControlElements(for: orientation))
///
/// The artwork itself stays visible while the hit layer is disabled (paused
/// menu), because it is the skin, not a virtual control.
struct SkinControllerOverlay: View {
    let layout: SkinLayout
    let packageDirectory: URL
    var renderer: SkinAssetRenderer = .shared
    var opacityScale: Double = 1.0
    var isItemVisible: (SkinLayoutItem) -> Bool = { _ in true }
    var hitTestingEnabled: Bool = true
    var deadzone: Double = 0.14
    var haptics: Bool = false
    var showsOnlySettings: Bool = false
    var excludedControls: Set<SkinControlKey> = [.swapScreens]
    /// QA aid: outline every live skin hitFrame.
    var debugShowsHitFrames: Bool = false

    var onButton: (UInt32, Bool) -> Void = { _, _ in }
    var onCirclePad: (Float, Float) -> Void = { _, _ in }
    var onCStick: (Float, Float) -> Void = { _, _ in }
    var onFastForward: (Bool) -> Void = { _ in }
    var onQuickSave: () -> Void = {}
    var onQuickLoad: () -> Void = {}
    var onSwapScreens: () -> Void = {}
    var onSettings: () -> Void = {}
    var onButtonSound: () -> Void = {}

    @State private var interaction = SkinInteractionState()

    var body: some View {
        ZStack {
            // 0.5.1 beta6: this overlay now carries only the item artwork; the
            // background layer is composed around the game picture by GameView
            // (below for normal skins, above for translucent overlay skins).
            SkinItemsLayerView(layout: layout,
                               packageDirectory: packageDirectory,
                               renderer: renderer,
                               opacityScale: opacityScale,
                               isItemVisible: isItemVisible,
                               interaction: interaction)
            if hitTestingEnabled {
                SkinControlsView(layout: layout,
                                 interaction: $interaction,
                                 isItemVisible: isItemVisible,
                                 deadzone: deadzone,
                                 haptics: haptics,
                                 showsOnlySettings: showsOnlySettings,
                                 excludedControls: excludedControls,
                                 debugShowsHitFrames: debugShowsHitFrames,
                                 onButton: onButton,
                                 onCirclePad: onCirclePad,
                                 onCStick: onCStick,
                                 onFastForward: onFastForward,
                                 onQuickSave: onQuickSave,
                                 onQuickLoad: onQuickLoad,
                                 onSwapScreens: onSwapScreens,
                                 onSettings: onSettings,
                                 onButtonSound: onButtonSound)
            }
        }
        .accessibilityIdentifier("skin-controller-overlay")
    }
}
