//
//  GameView.swift
//  3ds2apple
//
//  The running game: the two 3DS screens on the CAMetalLayer (or the CGImage
//  readback fallback), the on-screen controls and the in-game overlay menu.
//
//  Round-1 layout redesign: the picture fills the whole game view (safe-area
//  aware, plain black around it) with no title bar, no rounded card and no
//  reserved control pad. The on-screen controls float over the picture as a
//  full-screen overlay from the user's layout profile. Round 4 adds the pause
//  menu's virtual-control options (per-row visibility and size) and the in-game
//  edit mode: the menu closes, the game stays paused, the HUD is hidden and the
//  controls are dragged directly over the frozen picture until the centered Done
//  pill saves the current direction and resumes the game. The FPS counter and the
//  pause/menu button are translucent floating controls: FPS in the top-trailing
//  safe-area corner in both orientations, pause next to it in portrait and
//  bottom-centre in landscape.
//
//  The screen arrangement comes from the split Settings choices: the landscape
//  preset (large / single / side / hybrid / original / custom) and the separate
//  portrait preset (default / original / custom). Every preset is a presenter
//  arrangement (round 3 adds LargeTopRight / Hybrid / TopFullWidth, ABI 5-7); only
//  the custom-layout rectangles are drawn by the app's readback path, which needs
//  the session to skip the presenter for the next load. The no-presenter
//  emergency fallback mirrors every arrangement in SwiftUI (hybrid draws the
//  upper screen twice).
//
//  Opening the in-game menu pauses emulation; the runtime and the last frame stay
//  until resume. When a title starts the 3DS software keyboard, the session stops
//  its frame loop and publishes the request; this view shows the keyboard overlay
//  on top of everything. Answering it resumes the game.
//
//  Debug launch hooks (`-previewGameView`, `-previewScreenLayout <layout>`,
//  `-previewLandscape`, see DebugLaunch.swift) render the same view without a
//  ROM: two synthetic test images (GameViewPreview.swift) go through the real
//  layout geometry, and the normal game path is untouched.
//

import Combine
import CoreGraphics
import Foundation
import SwiftUI
import UIKit

struct GameView: View {
    @ObservedObject var model: ROMSession
    @ObservedObject var settings: AppSettings

    @Environment(\.displayScale) private var displayScale
    /// Scene phase for the multi-tasking privacy cover: while the app is not
    /// active (app switcher, lock screen, Control Center) the game is covered so
    /// its picture never appears in a system snapshot.
    @Environment(\.scenePhase) private var scenePhase

    @State private var isMenuPresented = false
    /// Round-4 in-game control editing: the pause menu closes, the runtime stays
    /// paused and the on-screen controls are dragged over the frozen picture.
    @State private var isEditingControls = false
    @State private var controlDraft: ControlLayoutProfile?
    /// True while the app's default controls were hidden because a skin owns the
    /// look (0.5.1 beta6); turning the skin off restores them.
    @State private var autoHiddenControlsForSkin = false
    /// The direction whose profile is being edited (fixed when edit mode opens).
    @State private var editingOrientation: ControlLayoutOrientation = .portrait
    @State private var sheet: GameSheet?
    /// Navigation path for the Settings sheet, so a 3ds2apple://settings/skin
    /// deep link can push the Skin management category while a game runs.
    @State private var settingsPath = NavigationPath()
    /// Kept copy of the last diagnostics export (relative to Documents).
    @State private var diagnosticsHint: String?

    @State private var isConfirmationPresented = false
    @State private var confirmationKind: ConfirmationKind = .reset

    /// Round 0.1.6 app buttons: FF is a toggle (2x / the menu's normal speed)
    /// and the toast reports quick save/load results.
    @State private var fastForwardToggled = false
    @State private var quickSaveToast: String?
    /// The point size `screenStage` currently reports (the safe-area game-view
    /// box, or the whole screen while skin artwork expands the stage).
    @State private var screenStageSize: CGSize = .zero

    private let topScreen = ZakuroScreen(which: 0)
    private let bottomScreen = ZakuroScreen(which: 1)

    /// ROM-free preview launch (`-previewGameView`); never set in normal use.
    private let isPreviewingGame = DebugLaunch.previewGameView
    /// `-previewLandscape` forces the landscape arrangement for screenshots.
    private let forcedLandscape = DebugLaunch.previewLandscape

    private enum ConfirmationKind {
        case reset
        case exit
    }

    /// One sheet slot for the pages the game view can present.
    private enum GameSheet: Identifiable {
        case quickDisplaySettings
        case settings
        case saveManager
        case diagnostics(URL)

        var id: String {
            switch self {
            case .quickDisplaySettings: return "quick-display"
            case .settings: return "settings"
            case .saveManager: return "save-manager"
            case .diagnostics(let url): return "diagnostics-\(url.path)"
            }
        }
    }

    private var isLoaded: Bool {
        if case .loaded = model.phase { return true }
        return false
    }

    private var romName: String { model.currentGame?.title ?? L10n.tr("Game") }

    var body: some View {
        GeometryReader { geometry in
            let isLandscape = forcedLandscape || geometry.size.width > geometry.size.height
            ZStack {
                gameBackground

                gameContent(isLandscape: isLandscape)

                if isMenuPresented {
                    InGameMenuView(
                        romName: romName,
                        titleID: model.currentGame?.titleID,
                        game: model.currentGame,
                        dlcReport: model.dlcLoadReport,
                        dlcWarning: model.dlcLaunchWarning,
                        onImportAmiibo: { model.importAmiibo($0) },
                        onSelectAmiibo: { model.loadAmiiboFile($0) },
                        onRemoveAmiibo: { model.removeAmiibo() },
                        amiiboFileName: model.amiiboFileName,
                        orientation: isLandscape ? .landscape : .portrait,
                        settings: settings,
                        saveStates: model.saveStates,
                        onResume: resumeGame,
                        onEditControls: { beginControlEditing(isLandscape: isLandscape) },
                        onReset: { requestConfirmation(.reset) },
                        onSettings: { sheet = .settings },
                        onExit: { requestConfirmation(.exit) },
                        onLoadStateCompleted: resumeAfterStateLoad
                    )
                    // One container animation only: the whole menu slides up from
                    // the bottom edge and fades in (the in-game menu itself keeps
                    // no transition, so nothing animates twice and stutters).
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(1)
                }

                // The 3DS software keyboard: the title waits on the applet and
                // the session has stopped the frame loop, so this overlay is the
                // only interactive surface. It covers the on-screen controls and
                // the pause button on purpose.
                if let request = model.keyboardRequest {
                    KeyboardOverlayView(request: request) { text, button in
                        model.answerKeyboard(text: text, button: button)
                    }
                    .zIndex(10)
                }

                // Multi-tasking privacy: the app switcher's snapshot and the
                // lock screen must not show the game. The opaque cover sits
                // above the menu and the keyboard overlay and disappears when
                // the scene is active again.
                if scenePhase != .active {
                    privacyCover
                        .zIndex(20)
                }
            }
            .onAppear {
                model.onHotkey = { action in
                    handleHotkey(action)
                }
                // task-28: the mapping store's non-HotkeyAction hotkeys.
                model.onMappingHotkey = { target, pressed in
                    handleMappingHotkey(target, pressed: pressed)
                }
                syncPresentedLayout(isLandscape)
                autoHideDefaultControlsForSkinIfNeeded(isLandscape: isLandscape)
                logSkinRendererDiagnostics(isLandscape: isLandscape)
                // Headless screenshot hooks; inert in normal launches.
                if DebugLaunch.previewPauseMenu {
                    isMenuPresented = true
                }
                if DebugLaunch.previewControlEdit {
                    beginControlEditing(isLandscape: isLandscape)
                }
                UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            }
            .onChange(of: isLandscape) { newValue in
                syncPresentedLayout(newValue)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.orientationDidChangeNotification
            )) { _ in
                // The interface can finish rotating a moment after the device
                // does. Resync once with the direction the interface is really
                // in; the captured direction of the last layout pass may belong
                // to the old orientation (0.5.1 beta3 swapped-layout report).
                DispatchQueue.main.async {
                    syncPresentedLayout(currentLayoutIsLandscape)
                }
            }
            .onChange(of: model.currentGame?.titleID) { _ in
                syncPresentedLayout(isLandscape)
            }
            .onChange(of: settings.landscapeScreenLayout) { _ in
                syncPresentedLayout(isLandscape)
            }
            .onChange(of: settings.portraitScreenLayout) { _ in
                syncPresentedLayout(isLandscape)
            }
            .onChange(of: settings.skinPortraitIdentifier) { _ in
                syncPresentedLayout(isLandscape)
                skinControlsModeDidChange(isLandscape: isLandscape)
            }
            .onChange(of: settings.skinLandscapeIdentifier) { _ in
                syncPresentedLayout(isLandscape)
                skinControlsModeDidChange(isLandscape: isLandscape)
            }
            .onChange(of: settings.showTouchControls) { shown in
                // The user turned the app's controls on manually: the next skin
                // deselection must not "restore" them again.
                if shown { autoHiddenControlsForSkin = false }
            }
            .onChange(of: settings.customScreenLayout) { _ in
                syncPresentedLayout(isLandscape)
            }
            .onChange(of: settings.smallScreenPosition) { _ in
                // 0.5.0-beta1: the Large screen layout places its small screen
                // through the custom viewport path, so a place change is a
                // presentation change.
                syncPresentedLayout(isLandscape)
            }
            .onChange(of: settings.playbackSpeed) { _ in
                // The menu's default speed overrides an active Turbo toggle.
                fastForwardToggled = false
                model.setTurboUnlimited(false)
                model.setPlaybackSpeed(settings.playbackSpeedValue)
            }
            .onChange(of: settings.turboSpeed) { _ in
                if fastForwardToggled {
                    if settings.turboLimit {
                        model.setTurboUnlimited(false)
                        model.setPlaybackSpeed(settings.turboSpeedValue)
                    } else {
                        model.setTurboUnlimited(true)
                    }
                }
            }
            .onChange(of: settings.turboLimit) { enabled in
                guard fastForwardToggled else { return }
                if enabled {
                    model.setTurboUnlimited(false)
                    model.setPlaybackSpeed(settings.turboSpeedValue)
                } else {
                    model.setTurboUnlimited(true)
                }
            }
            .onChange(of: settings.runSpeedLimit) { enabled in
                if !enabled {
                    fastForwardToggled = false
                    model.setTurboUnlimited(false)
                }
                model.setRunSpeedLimitEnabled(enabled)
            }
            .onChange(of: model.phase) { phase in
                switch phase {
                case .idle, .failed, .finished: fastForwardToggled = false
                default: break
                }
            }
            .onDisappear {
                model.onHotkey = nil
                model.onMappingHotkey = nil
                UIDevice.current.endGeneratingDeviceOrientationNotifications()
            }
        }
        .sheet(item: $sheet) { presentedSheet in
            switch presentedSheet {
            case .quickDisplaySettings:
                QuickDisplaySettingsView(settings: settings)
            case .settings:
                NavigationStack(path: $settingsPath) {
                    SettingsView(settings: settings, model: model)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { sheet = nil }
                            }
                        }
                }
            case .saveManager:
                NavigationStack {
                    SaveManagerView(
                        model: model,
                        saveStates: model.saveStates,
                        onLoadStateCompleted: resumeAfterStateLoad
                    )
                }
            case .diagnostics(let url):
                ShareSheet(items: [url])
            }
        }
        .alert(confirmationTitle, isPresented: $isConfirmationPresented) {
            Button(confirmationButtonTitle, role: .destructive) {
                performConfirmedAction()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmationMessage)
        }
        // The game owns the whole screen: hide the clock, battery and signal
        // (the skin's SAVE/LOAD chips sit next to the notch at the very top).
        .statusBarHidden(true)
        .onAppear {
            openPendingSkinManagement()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSkinManagement)) { _ in
            openPendingSkinManagement()
        }
    }

    /// Opens Settings -> Skin management for a 3ds2apple://settings/skin deep
    /// link received while a game is running (the request is consumed once and
    /// the category is pushed after the Settings navigation destination exists).
    private func openPendingSkinManagement() {
        guard SkinManagementRouter.shared.consume() else { return }
        settingsPath = NavigationPath()
        sheet = .settings
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            settingsPath.append(SettingsCategory.skin)
        }
    }

    // MARK: - Full-bleed layout

    /// The picture and the floating controls over it. Both orientations are the
    /// same ZStack: the screens fill the game view and everything else floats.
    private func gameContent(isLandscape: Bool) -> some View {
        let orientation = presentationOrientation(isLandscape)
        let skinArtwork = isSkinArtworkActive(isLandscape)
        let skinLayout = skinArtwork ? activeSkinArtworkLayout(isLandscape) : nil
        let skinDirectory = skinArtwork ? activeSkinInstalledSkin(isLandscape)?.skinDirectoryURL : nil
        return ZStack {
            // 0.5.1 beta6 skin renderer: the picture stage first (its Metal layer
            // is opaque, so it must be the bottom-most skin layer). The skin
            // background is drawn ABOVE the stage: a normal skin punches the two
            // outputFrame rectangles out of it (the game picture shows through
            // exactly where the skin's screens are), a translucent overlay skin
            // keeps its own alpha instead. The skin item artwork is added later
            // in this ZStack, so it stays above both.
            screenStage(isLandscape: isLandscape)

            if skinArtwork, let layout = skinLayout, let directory = skinDirectory {
                skinBackgroundLayer(layout: layout,
                                    packageDirectory: directory,
                                    holes: SkinBackgroundComposition.holes(for: layout))
            }

            if isEditingControls, let controlDraft {
                InGameControlEditOverlay(
                    profile: controlDraft,
                    isVisible: {
                        settings.isControlVisible($0, orientation: editingOrientation)
                    },
                    sizeScale: { settings.controlSizeScale(for: $0) },
                    opacityScale: settings.controlsBackgroundOpacity,
                    haptics: settings.haptics,
                    onMove: { element, point in moveControl(element, to: point) },
                    onDone: { finishControlEditing() }
                )
            } else if isLoaded || isRuntimeStarting || isPreviewingGame {
                if skinArtwork, let layout = skinLayout, let directory = skinDirectory {
                    // 0.5.1 beta6: the skin owns the whole look. Its item layer
                    // draws every item with artwork; an item WITHOUT artwork draws
                    // nothing (the skin's background art owns its look) and its
                    // hit area still works. The app's own controls are off while
                    // the skin is active (see the switch-off below).
                    skinControllerOverlay(layout: layout,
                                          packageDirectory: directory,
                                          orientation: orientation)
                    // 0.5.1 beta6: while the skin owns the look the app's own
                    // controls stay hidden (selecting a skin turns the
                    // "Show virtual controls" switch off). If the user turns it
                    // back on manually, the shipped defaults appear as one
                    // centred cluster on top of the skin art and can be edited;
                    // a skin input that the skin does not declare at all simply
                    // has no control while the app's buttons are hidden.
                    if settings.showTouchControls {
                        controlsOverlay(isLandscape: isLandscape,
                                        skippedElements: [],
                                        profile: skinVectorControlsProfile(isLandscape: isLandscape))
                    }
                } else {
                    controlsOverlay(isLandscape: isLandscape)
                }
            }

            // The pause/FPS HUD is hidden while the controls are edited.
            if !isEditingControls {
                floatingHUD(isLandscape: isLandscape)
            }

            // Round 0.1.6 quick-save confirmation toast (never intercepts input).
            if let quickSaveToast, !isEditingControls {
                Text(quickSaveToast)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 76)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("quick-save-toast")
            }
        }
        .accessibilityIdentifier("screens")
    }

    // MARK: - Controller skin artwork (0.3.3 P1-B)

    /// The resolved skin layout for the current direction and stage when the
    /// active skin draws its own artwork here; nil keeps the normal path.
    private func activeSkinArtworkLayout(_ isLandscape: Bool) -> SkinLayout? {
        let orientation = presentationOrientation(isLandscape)
        guard let identifier = settings.storedSkinIdentifier(for: orientation) else { return nil }
        let stage = presentationStage(isLandscape)
        guard stage.width >= 1, stage.height >= 1 else { return nil }
        return ControllerSkins.shared.artworkLayout(identifier: identifier,
                                                    orientation: orientation,
                                                    stage: stage)
    }

    private func activeSkinInstalledSkin(_ isLandscape: Bool) -> SkinInstalledSkin? {
        let orientation = presentationOrientation(isLandscape)
        guard let identifier = settings.storedSkinIdentifier(for: orientation) else { return nil }
        return ControllerSkins.shared.installedSkin(identifier: identifier)
    }

    /// The app's default controls while a skin owns the look: the shipped
    /// defaults centred as one cluster (the skin art already occupies the
    /// skin-declared positions), or the user's custom profile once they have
    /// edited it (the editor saves controlLayoutMode = .custom).
    private func skinVectorControlsProfile(isLandscape: Bool) -> ControlLayoutProfile {
        let orientation: ControlLayoutOrientation = isLandscape ? .landscape : .portrait
        if settings.controlLayoutMode == .custom {
            return settings.storedControlLayout(for: orientation)
        }
        return ControlLayoutProfile.centeredDefault(for: orientation)
    }

    /// Selecting a skin turns the app's own controls off (the skin is the whole
    /// look). The switch state is persisted so the in-game virtual
    /// controls page shows it off; the user can turn it back on at any time.
    private func autoHideDefaultControlsForSkinIfNeeded(isLandscape: Bool) {
        guard isSkinArtworkActive(isLandscape), settings.showTouchControls else { return }
        autoHiddenControlsForSkin = true
        settings.showTouchControls = false
        settings.persist()
    }

    /// One syslog line per direction change that explains whether the skin
    /// renderer is active and why not: selected skin, usable report, screens and
    /// stage. QA uses it when a skin does not draw on the device.
    private func logSkinRendererDiagnostics(isLandscape: Bool) {
        let orientation: ControlLayoutOrientation = isLandscape ? .landscape : .portrait
        let stored = settings.storedSkinIdentifier(for: orientation)
        guard stored != nil else { return }
        let stage = presentationStage(isLandscape)
        let selected = stored.flatMap {
            ControllerSkins.shared.selectedSkin(identifier: $0, orientation: orientation)
        }
        let layout = stored.flatMap {
            ControllerSkins.shared.artworkLayout(identifier: $0,
                                                 orientation: orientation,
                                                 stage: stage)
        }
        let errors = selected?.report.errors.map(\.code.rawValue).joined(separator: ",") ?? "-"
        let warnings = selected?.report.warnings.map(\.code.rawValue).joined(separator: ",") ?? "-"
        let variant = selected.map { selectedSkin -> String in
            selectedSkin.selection.device.rawValue + "/" + selectedSkin.selection.variant.rawValue
        } ?? "-"
        AppLog.log(
            "[3ds2apple] skin renderer: direction=%@ stored=%@ selected=%@ variant=%@ reportErrors=%@ reportWarnings=%@ stage=%.0fx%.0f layout=%@ screens=%ld translucent=%@ background=%@ active=%@",
            orientation.rawValue,
            stored ?? "none",
            selected == nil ? "nil" : "ok",
            variant,
            errors,
            warnings,
            Double(stage.width), Double(stage.height),
            layout == nil ? "nil" : "ok",
            layout?.screens == nil ? 0 : 2,
            layout?.translucent == true ? "yes" : "no",
            layout?.backgroundAssetName ?? "-",
            isSkinArtworkActive(isLandscape) ? "yes" : "no"
        )
    }

    /// A skin was selected/deselected or its artwork was toggled: hide the app's
    /// controls when skin artwork becomes active, and restore them when it goes
    /// away if they were only hidden automatically.
    private func skinControlsModeDidChange(isLandscape: Bool) {
        if isSkinArtworkActive(isLandscape) {
            autoHideDefaultControlsForSkinIfNeeded(isLandscape: isLandscape)
        } else if autoHiddenControlsForSkin {
            autoHiddenControlsForSkin = false
            settings.showTouchControls = true
            settings.persist()
        }
        logSkinRendererDiagnostics(isLandscape: isLandscape)
    }

    /// The skin background layer: below the picture for normal skins, above it
    /// for translucent overlay skins. It shares the skin stage and opacity with
    /// the item artwork layer.
    @ViewBuilder
    private func skinBackgroundLayer(layout: SkinLayout,
                                     packageDirectory: URL,
                                     holes: [CGRect]) -> some View {
        if let assetName = layout.backgroundAssetName {
            SkinBackgroundLayerView(layout: layout,
                                    assetName: assetName,
                                    packageDirectory: packageDirectory,
                                    opacityScale: settings.controlsBackgroundOpacity,
                                    holes: holes)
                .ignoresSafeArea()
                .accessibilityIdentifier("skin-background-layer")
        }
    }

    /// The skin's artwork plus its own interactive controls on the full-screen
    /// stage. The artwork itself is never hit-tested; only the skin's item frames
    /// are, so a control drawn over the picture does not swallow the touchscreen.
    private func skinControllerOverlay(layout: SkinLayout,
                                       packageDirectory: URL,
                                       orientation: ControlLayoutOrientation) -> some View {
        SkinControllerOverlay(
            layout: layout,
            packageDirectory: packageDirectory,
            opacityScale: settings.controlsBackgroundOpacity,
            isItemVisible: { item in
                switch item.kind {
                case .touch, .passive:
                    return true
                case .button(let key), .analog(let key):
                    guard let element = key.controlElement else { return true }
                    return settings.isControlVisible(element, orientation: orientation)
                case .dpad:
                    return settings.isControlVisible(.dpadUp, orientation: orientation)
                }
            },
            // The artwork stays visible while the menu is open; the hit layer
            // follows the vector overlay's rule so the skin's Settings control
            // remains reachable when "Show virtual controls" is off (its hit
            // layer only responds to .settings in that case).
            hitTestingEnabled: !model.isPaused,
            deadzone: settings.effectiveAnalogDeadzone(titleID: presentationTitleID),
            haptics: settings.haptics,
            // 0.5.1 beta6: "Show virtual controls" now only controls the APP's
            // own buttons; the skin's hit layer is always live (the skin is the
            // whole control UI while the skin supplies the artwork).
            showsOnlySettings: false,
            // info.json debug=true outlines the skin's hit frames (the layer
            // already draws them); there is no app-wide debug switch.
            debugShowsHitFrames: layout.debugHitboxes,
            onButton: { bit, pressed in model.setOverlayButton(bit, pressed: pressed) },
            onCirclePad: { x, y in model.setOverlayStick(x: x, y: y) },
            onCStick: { x, y in model.setOverlayCStick(x: x, y: y) },
            onFastForward: { _ in toggleFastForward() },
            onQuickSave: { performQuickSave() },
            onQuickLoad: { performQuickLoad() },
            onSwapScreens: { performSwapScreens() },
            onSettings: { openInGameMenu() },
            // ManicEMU v1.9.0: one root sound.caf shared by the skin's buttons.
            onButtonSound: {
                guard let identifier = settings.storedSkinIdentifier(for: orientation),
                      let url = ControllerSkins.shared.buttonSoundURL(identifier: identifier) else {
                    return
                }
                SkinButtonSoundPlayer.shared.play(url: url)
            }
        )
        .ignoresSafeArea()
        .accessibilityIdentifier("skin-controls-overlay")
    }

    /// The picture area: the whole game view, plain black, with no card styling.
    private func screenStage(isLandscape: Bool) -> some View {
        GeometryReader { geometry in
            let skinArtwork = isSkinArtworkActive(isLandscape)
            // 0.5.3 Plan A: the picture box is the same unified stage in both
            // modes (skin or app preset). The measured frame is logged only.
            let available = presentationStage(isLandscape)
            screenContent(available: available, isLandscape: isLandscape)
                .onAppear {
                    updateScreenStageSize(geometry.size)
                    if skinArtwork,
                       !SkinArtworkPictureStage.isAligned(pictureBox: available,
                                                          artworkStage: geometry.size) {
                        AppLog.log(
                            "[3ds2apple] skin picture box: %.0fx%.0f measured frame %.0fx%.0f",
                            Double(available.width), Double(available.height),
                            Double(geometry.size.width), Double(geometry.size.height)
                        )
                    }
                }
                .onChange(of: geometry.size) { updateScreenStageSize($0) }
        }
        .background(Color.black)
        // Edge-to-edge stage for both modes so the unified stage box starts at
        // the physical screen origin (the artwork/preset boxes are computed in
        // that space).
        .ignoresSafeArea()
        .accessibilityIdentifier("screens-area")
    }

    /// Keeps the stage size the presentation values are derived from. The first
    /// layout pass can report the stage before the parent's onAppear, so a resync
    /// follows the first known size (skin rectangles depend on the stage).
    ///
    /// The direction is derived from the size that just arrived, NOT from the
    /// value captured when this body was built: during a rotation the old body's
    /// callback can run after the new body's onAppear, and re-applying the old
    /// direction's layout left the portrait arrangement on the landscape screen
    /// (and the other way round) — the 0.5.1 beta3 report.
    private func updateScreenStageSize(_ size: CGSize) {
        guard size.width >= 1, size.height >= 1, size != screenStageSize else { return }
        screenStageSize = size
        let directionIsLandscape = forcedLandscape || size.width > size.height
        if isSkinArtworkActive(directionIsLandscape) {
            let physical = GameViewDeviceMetrics.current()
                .screenPointSize(for: presentationOrientation(directionIsLandscape))
            AppLog.log("[3ds2apple] skin artwork stage: %@ measured %.0fx%.0f physical %.0fx%.0f",
                       directionIsLandscape ? "landscape" : "portrait",
                       Double(size.width), Double(size.height),
                       Double(physical.width), Double(physical.height))
        }
        // The stage changes size when skin artwork is toggled (safe-area box vs
        // whole screen) and when the device rotates. Re-derive the presenter
        // rectangles from the new stage; the session also re-normalises the
        // custom viewports against the new drawable (presentedDrawableSizeChanged).
        DispatchQueue.main.async {
            syncPresentedLayout(directionIsLandscape)
        }
    }

    /// The full-screen floating on-screen controls. They take no layout space, so
    /// hiding them never moves the picture. `skippedElements` is passed through
    /// while skin artwork draws those controls itself (P1-B).
    private func controlsOverlay(isLandscape: Bool,
                                 skippedElements: Set<ControlElement> = [],
                                 profile: ControlLayoutProfile? = nil) -> some View {
        // Turning "Show virtual controls" off hides every button except the
        // Settings button: it stays in its HOME slot and keeps opening the
        // in-game menu. While the menu is paused the whole layer stays hidden.
        let settingsOnly = !settings.showTouchControls
        return VirtualControlsView(
            profile: profile ?? settings.controlLayout(for: isLandscape ? .landscape : .portrait),
            opacityScale: settings.controlsBackgroundOpacity,
            deadzone: settings.effectiveAnalogDeadzone(titleID: presentationTitleID),
            highContrast: settings.effectiveControlAppearance(titleID: presentationTitleID) == .highContrast,
            haptics: settings.haptics,
            onButton: { bit, pressed in model.setOverlayButton(bit, pressed: pressed) },
            onCirclePad: { x, y in model.setOverlayStick(x: x, y: y) },
            onCStick: { x, y in model.setOverlayCStick(x: x, y: y) },
            isVisible: {
                settings.isControlVisible($0, orientation: isLandscape ? .landscape : .portrait)
            },
            sizeScale: { settings.controlSizeScale(for: $0) },
            onFastForward: { _ in toggleFastForward() },
            onQuickSave: { performQuickSave() },
            onQuickLoad: { performQuickLoad() },
            onSwapScreens: { performSwapScreens() },
            onSettings: { openInGameMenu() },
            fastForwardActive: fastForwardToggled,
            showsOnlySettings: settingsOnly,
            skippedElements: skippedElements
        )
        .ignoresSafeArea()
        .opacity(showsTouchControls ? 1 : (settingsOnly && !model.isPaused ? 1 : 0))
        .allowsHitTesting(showsTouchControls || (settingsOnly && !model.isPaused))
        .accessibilityIdentifier("touch-controls-overlay")
    }

    /// The performance overlay plus the floating pause fallback. The overlay
    /// position (six corners) and its lines come from the Performance overlay
    /// settings; portrait clears the notch and the home indicator, landscape
    /// only needs the small stage insets.
    @ViewBuilder
    private func floatingHUD(isLandscape: Bool) -> some View {
        if isLoaded || isPreviewingGame {
            PerformanceOverlayView(model: model, settings: settings, isPreview: isPreviewingGame)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: settings.performanceOverlayPosition.alignment)
                .padding(.horizontal, 10)
                .padding(.top, isLandscape ? 6 : 0)
                .padding(.bottom, isLandscape ? 22 : 34)
            // The Settings button is always visible (0.2.1-beta5), so there is
            // no floating pause fallback any more.
        }
    }

    private var gameBackground: some View {
        Color.black.ignoresSafeArea()
    }

    /// Records the arrangement of this device direction in the session: the
    /// presenter arrangement, or the requirement to skip the presenter and draw
    /// the picture through the readback path.
    /// The running game's title ID and its effective (per-game override or
    /// global) presentation values. 0.2.0 MVP overrides are keyed by title ID.
    private var presentationTitleID: String? { model.currentGame?.titleID }

    private func presentationOrientation(_ isLandscape: Bool) -> ControlLayoutOrientation {
        isLandscape ? .landscape : .portrait
    }

    /// The direction the interface is in right now, read from the live scene.
    /// Late callbacks (orientation changes, a deferred stage resync) must use
    /// this rather than a direction captured when an older body was built.
    private var currentLayoutIsLandscape: Bool {
        forcedLandscape || GameViewDeviceMetrics.currentLayoutOrientation == .landscape
    }

    /// True while the active controller skin drives the picture through its own
    /// artwork in this direction (0.3.3 P1-B). The skin's screen rectangles are
    /// fixed, so the picture is upright, not swapped and keeps its native shape.
    private func isSkinArtworkActive(_ isLandscape: Bool) -> Bool {
        settings.isSkinArtworkActive(for: presentationOrientation(isLandscape))
    }

    /// The point space the current direction is laid out in: the game view's
    /// safe-area box normally (what `screenStage`'s GeometryReader reports),
    /// the whole physical screen while a selected skin expands the stage to
    /// edge-to-edge (skin mappings are designed against the full screen).
    /// The unified picture/skin stage. 0.5.3 Plan A: both a selected skin and
    /// the app's own screen presets use the same stage (the window content size,
    /// which is the physical screen on a full-screen phone and the smaller window
    /// in iPad Split View). Saved custom layouts are normalised, so they keep
    /// their fractions; presets and skins finally agree on one box. Never use the
    /// measured GeometryReader frame here: it can be inflated by the safe-area
    /// expansion (0.5.1 beta4 device log: 375x856 / 856x375 instead of
    /// 375x812 / 812x375).
    private func presentationStage(_ isLandscape: Bool) -> CGSize {
        let orientation = presentationOrientation(isLandscape)
        let metrics = GameViewDeviceMetrics.current()
        let stage = metrics.stagePointSize(for: orientation)
        if stage.width >= 1, stage.height >= 1 { return stage }
        if screenStageSize.width >= 1, screenStageSize.height >= 1 {
            return screenStageSize
        }
        return metrics.screenPointSize(for: orientation)
    }

    /// A selected skin forces the picture presentation its rectangles were drawn
    /// for (design D5/D9); otherwise the user's settings apply.
    private func presentedScreenRotation(_ isLandscape: Bool) -> ScreenRotation {
        if let skin = settings.skinPresentationOverride(for: presentationOrientation(isLandscape)) {
            return skin.rotation
        }
        return settings.effectiveScreenRotation(titleID: presentationTitleID)
    }
    private func presentedIntegerScale(_ isLandscape: Bool) -> Bool {
        if let skin = settings.skinPresentationOverride(for: presentationOrientation(isLandscape)) {
            return skin.integerScale
        }
        return settings.effectiveIntegerScale(titleID: presentationTitleID)
    }
    private func presentedSwapScreens(_ isLandscape: Bool) -> Bool {
        if let skin = settings.skinPresentationOverride(for: presentationOrientation(isLandscape)) {
            return skin.swapScreens
        }
        return settings.effectiveSwapScreens(titleID: presentationTitleID)
    }
    private func presentedScreenAspect(_ isLandscape: Bool) -> ScreenAspect {
        if let skin = settings.skinPresentationOverride(for: presentationOrientation(isLandscape)) {
            return skin.screenAspect
        }
        return settings.effectiveScreenAspect(titleID: presentationTitleID)
    }

    private func syncPresentedLayout(_ isLandscape: Bool) {
        let orientation = presentationOrientation(isLandscape)
        let layout = settings.effectiveScreenLayout(isLandscape: isLandscape)
        if model.screenLayout != layout {
            model.setScreenLayout(layout)
        }
        model.setReadbackPresentationRequired(
            settings.usesReadbackPresentation(isLandscape: isLandscape)
        )
        model.setScreenSwap(presentedSwapScreens(isLandscape))
        model.setScreenRotation(presentedScreenRotation(isLandscape))
        model.setIntegerScaling(presentedIntegerScale(isLandscape))
        // The GPU custom layout needs the current direction's rectangles; every
        // other preset ignores this. One source of truth for the presenter, the
        // readback fallback and the skin artwork holes: the effective placement
        // (the skin rectangles while a skin supplies the artwork, the user's layout else).
        let stage = presentationStage(isLandscape)
        let placement = settings.effectiveCustomScreenPlacement(for: orientation,
                                                                stage: stage)
        // 0.5.1 beta6: skin outputFrames are the exact picture rectangles
        // (stretched); the user's own custom layout keeps the native-shape fit.
        let skinArtwork = isSkinArtworkActive(isLandscape)
        model.setCustomScreenStretch(skinArtwork)
        model.setCustomScreenPlacement(placement)
        if skinArtwork,
           let skinLayout = activeSkinArtworkLayout(isLandscape),
           skinLayout.screens?.hasFilters == true,
           model.displayPath.usesMetalLayer {
            AppLog.log("[3ds2apple] skin screen filters: the GPU presenter draws screens unfiltered; the readback fallback would apply them")
        }
        if skinArtwork {
            // Device diagnosis for the skin screen-rectangle report: the two
            // normalised rectangles the presenter and the artwork mask share,
            // and the stage they were computed against.
            AppLog.log(
                "[3ds2apple] skin screens %@ stage %.0fx%.0f measured %.0fx%.0f drawable %@: top %.3f,%.3f %.3fx%.3f bottom %.3f,%.3f %.3fx%.3f",
                orientation.rawValue,
                Double(stage.width), Double(stage.height),
                Double(screenStageSize.width), Double(screenStageSize.height),
                String(format: "%.0fx%.0f", model.presentedDrawableSize.width,
                       model.presentedDrawableSize.height),
                placement.top.x, placement.top.y, placement.top.width, placement.top.height,
                placement.bottom.x, placement.bottom.y, placement.bottom.width, placement.bottom.height
            )
        }
    }

    // MARK: - Menu

    /// Opens the in-game menu: one slide-up spring for the card, and the runtime
    /// pause (frame-loop/audio teardown on the main thread) runs after the
    /// animation starts so it cannot delay the first animated frame. The guard
    /// keeps a fast Resume from leaving the runtime paused behind a closed menu.
    private func openInGameMenu() {
        guard !isMenuPresented, !isEditingControls else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) {
            isMenuPresented = true
        }
        if !isPreviewingGame {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard isMenuPresented else { return }
                model.pauseForMenu()
            }
        }
    }

    /// Glass pause button; opens the in-game menu and pauses the runtime.
    private func pauseButton(size: CGFloat) -> some View {
        Button {
            openInGameMenu()
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundColor(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.black.opacity(0.38)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        }
        .accessibilityIdentifier("in-game-menu")
    }

    // MARK: - In-game control editing (round 4)

    /// Opens the in-game control edit mode. The pause menu already paused the
    /// runtime, so this only closes the menu and keeps that pause in place.
    private func beginControlEditing(isLandscape: Bool) {
        let orientation: ControlLayoutOrientation = isLandscape ? .landscape : .portrait
        if isSkinArtworkActive(isLandscape) {
            // A selected skin draws its own full look and turns the app's
            // controls off. To move/resize the default buttons the user must
            // turn Show virtual controls back on first (they appear as one
            // centred cluster); while they are hidden there is nothing to edit.
            guard settings.showTouchControls else {
                quickSaveToast = L10n.tr("Show virtual controls first, then the default controls can be moved and resized.")
                return
            }
            editingOrientation = orientation
            controlDraft = skinVectorControlsProfile(isLandscape: isLandscape)
        } else {
            editingOrientation = orientation
            controlDraft = settings.controlLayout(for: orientation)
        }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            isMenuPresented = false
        }
        isEditingControls = true
    }

    /// One control was dragged: update the draft placement (normalised to the
    /// overlay container).
    private func moveControl(_ element: ControlElement, to point: CGPoint) {
        guard let draft = controlDraft else { return }
        if element.isDpadDirection {
            // The D-pad is one cross: drag any of its arms and the four
            // directional placements translate together.
            controlDraft = draft.movingDpadGroupNormalized(to: point)
            return
        }
        var next = draft
        var placement = next.placement(for: element)
        placement.x = Double(min(max(point.x, 0), 1))
        placement.y = Double(min(max(point.y, 0), 1))
        next.setPlacement(placement, for: element)
        controlDraft = next
    }

    /// Done: save the edited profile as the Custom layout for the direction,
    /// leave edit mode and resume the game directly (it stayed paused since the
    /// menu opened it, so there is no extra pause/resume).
    private func finishControlEditing() {
        guard isEditingControls else { return }
        if let draft = controlDraft {
            settings.setControlLayout(draft, for: editingOrientation)
            settings.controlLayoutMode = .custom
            settings.persist()
        }
        controlDraft = nil
        isEditingControls = false
        if !isPreviewingGame {
            model.resumeFromMenu()
        }
    }

    // MARK: - Physical controller hotkeys

    /// Executes a physical 2–4 button hotkey. The GameControllerManager has
    /// already suppressed the combination from the guest while it is held.
    private func handleHotkey(_ action: HotkeyAction) {
        switch action {
        case .toggleTurbo:
            toggleFastForward()
        case .quickSave:
            performQuickSave()
        case .quickLoad:
            performQuickLoad()
        case .swapScreens:
            performSwapScreens()
        case .rotateScreen:
            rotateScreensClockwise()
        case .openMenu:
            openInGameMenu()
        }
    }

    /// task-28: the mapping store's hotkeys that are not HotkeyAction cases.
    /// Close game uses the same confirmation as the menu's close row, pause and
    /// resume keep the in-game menu closed, and Turbo Hold applies the fast
    /// forward speed while the mapped input is held.
    private func handleMappingHotkey(_ target: ControllerHotkeyTarget, pressed: Bool) {
        switch target {
        case .closeGame:
            guard pressed, !isPreviewingGame else { return }
            requestConfirmation(.exit)
        case .pauseResume:
            guard pressed, !isMenuPresented, !isEditingControls, isLoaded else { return }
            if model.isPaused {
                model.resumeFromMenu()
            } else {
                model.pauseForMenu()
            }
        case .turboHold:
            setTurboHoldActive(pressed)
        default:
            // The other targets are delivered through onHotkey as legacy
            // HotkeyAction values; nothing left to route here.
            break
        }
    }

    /// Turbo Hold: hold the mapped input for fast forward, release to restore
    /// the selected speed. A latched fast-forward (the HUD button) keeps its
    /// speed when the hold ends.
    private func setTurboHoldActive(_ active: Bool) {
        guard settings.runSpeedLimit, isLoaded else { return }
        if active {
            if settings.turboLimit {
                model.setTurboUnlimited(false)
                model.setPlaybackSpeed(settings.turboSpeedValue)
            } else {
                model.setTurboUnlimited(true)
            }
        } else if fastForwardToggled {
            if settings.turboLimit {
                model.setTurboUnlimited(false)
                model.setPlaybackSpeed(settings.turboSpeedValue)
            } else {
                model.setTurboUnlimited(true)
            }
        } else {
            model.setTurboUnlimited(false)
            model.setPlaybackSpeed(settings.playbackSpeedValue)
        }
    }

    /// True while the active skin pins the picture to its own screen rectangles
    /// in the interface direction that is on screen (rotation, swapping, aspect
    /// and integer scaling are disabled then, design D5/D9).
    private var isSkinScreenLayoutLocked: Bool {
        isSkinArtworkActive(GameViewDeviceMetrics.currentLayoutOrientation == .landscape)
    }

    /// The physical-controller "Rotate screen" hotkey. 0.5.1 replaced the global
    /// four-way rotation setting with the "Rotate screen clockwise" switch, so the
    /// hotkey toggles that switch (and a per-app override, when the running game
    /// has one, between upright and clockwise; the per-application page still
    /// edits the four-way override).
    private func rotateScreensClockwise() {
        guard !isSkinScreenLayoutLocked else {
            showToast(L10n.tr("Screen layout and screen rotation are controlled by the active skin."))
            return
        }
        if let titleID = presentationTitleID,
           var overrides = settings.overrides(for: titleID) {
            let current = settings.effectiveScreenRotation(titleID: titleID)
            overrides.screenRotationRaw = (current == .clockwise
                ? ScreenRotation.upright
                : ScreenRotation.clockwise).rawValue
            settings.setPerGameOverrides(overrides, for: titleID)
        } else {
            settings.rotateScreenClockwise.toggle()
            settings.persist()
        }
    }

    /// Round 0.1.6-beta2 Turbo button: one tap switches the runtime to the
    /// configured Turbo speed (or unlimited guest frames when Turbo limit is
    /// off), the next tap restores the menu's Default speed. With Run speed
    /// limit off the runtime is already unlimited, so the button does nothing.
    private func toggleFastForward() {
        guard settings.runSpeedLimit else { return }
        fastForwardToggled.toggle()
        if fastForwardToggled {
            if settings.turboLimit {
                model.setTurboUnlimited(false)
                model.setPlaybackSpeed(settings.turboSpeedValue)
            } else {
                model.setTurboUnlimited(true)
            }
        } else {
            model.setTurboUnlimited(false)
            model.setPlaybackSpeed(settings.playbackSpeedValue)
        }
        if settings.haptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    /// A quick load of the quick slot, with a short toast on success.
    private func performQuickLoad() {
        guard model.saveStates.canLoad else { return }
        model.saveStates.load(slot: SaveStateSupport.quickSlot) { result in
            guard case .success = result else { return }
            if settings.haptics {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            showToast(L10n.tr("Quick loaded"))
        }
    }

    /// Swap screens: toggles the persisted setting; the session applies it to
    /// the GPU presenter immediately (the readback fallback swaps the images).
    private func performSwapScreens() {
        guard !isSkinScreenLayoutLocked else {
            showToast(L10n.tr("Screen layout and screen rotation are controlled by the active skin."))
            return
        }
        let current = settings.effectiveSwapScreens(titleID: presentationTitleID)
        if var overrides = settings.overrides(for: presentationTitleID) {
            overrides.swapScreens = !current
            settings.setPerGameOverrides(overrides, for: presentationTitleID ?? "")
        } else {
            settings.swapScreens = !current
            settings.persist()
        }
        model.setScreenSwap(!current)
        if settings.haptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.12)) {
            quickSaveToast = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(.easeIn(duration: 0.18)) {
                quickSaveToast = nil
            }
        }
    }

    /// Round 0.1.6 Quick-save button: save to the existing quick slot and show a
    /// short toast; an unavailable save is a silent no-op.
    private func performQuickSave() {
        guard model.saveStates.canSave else { return }
        model.saveStates.save(slot: SaveStateSupport.quickSlot)
        if settings.haptics {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        showToast(L10n.tr("Quick saved"))
    }

    private func resumeGame() {
        // A save or load is mid-serialization on the runtime queue; let it
        // finish (the menu disables Resume meanwhile, this is the guard).
        guard !model.saveStates.busy else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            isMenuPresented = false
        }
        model.resumeFromMenu()
    }

    /// A state load succeeded: close the menu/sheet and continue the restored
    /// console. The game view keeps the last frame on screen until the next
    /// frame draws, and SaveStateSupport already dropped the audio buffered
    /// before the load.
    private func resumeAfterStateLoad() {
        sheet = nil
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            isMenuPresented = false
        }
        model.resumeFromMenu()
    }

    private func requestConfirmation(_ kind: ConfirmationKind) {
        confirmationKind = kind
        isConfirmationPresented = true
    }

    private func performConfirmedAction() {
        guard !model.saveStates.busy else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            isMenuPresented = false
        }
        switch confirmationKind {
        case .reset:
            model.resetRuntime()
        case .exit:
            model.unload()
        }
    }

    private var confirmationTitle: String {
        switch confirmationKind {
        case .reset: return L10n.tr("Reset the game?")
        case .exit: return L10n.tr("Exit to home?")
        }
    }

    private var confirmationButtonTitle: String {
        switch confirmationKind {
        case .reset: return L10n.tr("Reset")
        case .exit: return L10n.tr("Exit")
        }
    }

    private var confirmationMessage: String {
        switch confirmationKind {
        case .reset:
            return L10n.tr("The game restarts from the beginning. Battery saves are kept.")
        case .exit:
            return L10n.tr("The runtime is released and the game closes. Save data stays on the device.")
        }
    }

    // MARK: - Multi-tasking privacy

    /// Opaque cover shown while the scene is not active: the app switcher's
    /// snapshot and the lock screen show this instead of the game.
    private var privacyCover: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 46, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Text(L10n.tr("Paused"))
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .accessibilityIdentifier("background-privacy-cover")
    }

    // MARK: - Screens

    /// True while the screens should come from the CAMetalLayer: a presented
    /// load is running, or one is about to and the Metal view already exists.
    private var usesPresentedSurface: Bool {
        model.displayPath.usesMetalLayer
            || (isRuntimeStarting && model.metalScreenView != nil)
    }

    /// The screens inside `available`: the presented layer for the presenter
    /// arrangements, and the app's own placement for the custom layouts or the
    /// preview/emergency-fallback path.
    @ViewBuilder
    private func screenContent(available: CGSize, isLandscape: Bool) -> some View {
        if available.width >= 1, available.height >= 1 {
            if usesPresentedSurface, let metalView = model.metalScreenView {
                // A1: the presenter draws the chosen arrangement into the app's
                // CAMetalLayer; SwiftUI centres the layer and CoreAnimation
                // scales it into the box.
                let layout = settings.effectiveScreenLayout(isLandscape: isLandscape)
                // A custom GPU layout fills the whole game-view stage (the
                // presenter draws the two screens at their user rectangles); the
                // arrangements keep their fitted box.
                let box = layout == .custom
                    ? available
                    : contentSize(in: available, layout: layout, isLandscape: isLandscape)
                ZStack {
                    presentedSurface(view: metalView, size: box)
                }
                // The picture box is top-aligned in the stage in both
                // directions: portrait shows the console stack at the top and
                // landscape removes the black band above the screens (the
                // full-stage custom layout fills the box either way).
                .frame(width: available.width,
                       height: available.height,
                       alignment: .top)
            } else {
                readbackArrangement(in: available, isLandscape: isLandscape)
            }
        } else {
            Color.black
        }
    }

    private func presentedSurface(view: MetalScreenView, size: CGSize) -> some View {
        MetalScreenRepresentable(view: view)
            .frame(width: size.width, height: size.height)
            .overlay { metalFirstFramePlaceholder }
            .overlay { presentedTouchOverlay }
            .accessibilityIdentifier("metal-screen")
    }

    /// Readback path: the screen images placed by the same geometry the layout
    /// editors preview. A custom layout uses the whole game view as its
    /// placement stage; the emergency/preview path mirrors the presenter
    /// arrangement (fit/stretch, rotation, centring and, for hybrid, the second
    /// copy of the upper screen).
    @ViewBuilder
    private func readbackArrangement(in area: CGSize, isLandscape: Bool) -> some View {
        let orientation = presentationOrientation(isLandscape)
        let rotation = presentedScreenRotation(isLandscape)
        if isSkinArtworkActive(isLandscape) {
            // P1-B fallback: the skin's own rectangles keep the picture and the
            // custom touch map aligned when the Metal presenter is unavailable.
            let placement = settings.effectiveCustomScreenPlacement(for: orientation, stage: area)
            let viewports = CustomScreenGeometry.viewports(
                available: area,
                placement: placement,
                rotation: rotation,
                displayScale: displayScale,
                integerScale: presentedIntegerScale(isLandscape)
            )
            let skinLayout = activeSkinArtworkLayout(isLandscape)
            readbackScreens((top: viewports.top, bottom: viewports.bottom, topSmall: nil),
                            layoutBox: area, area: area,
                            stretches: false, alignTop: true, isLandscape: isLandscape,
                            topFilters: skinLayout?.screens?.topFilters,
                            bottomFilters: skinLayout?.screens?.bottomFilters)
        } else if let viewports = PresetScreenGeometry.readbackViewports(
            settings: settings,
            orientation: orientation,
            stage: area,
            rotation: rotation,
            displayScale: displayScale,
            integerScale: presentedIntegerScale(isLandscape)
        ) {
            readbackScreens(viewports, layoutBox: area, area: area,
                            stretches: false, alignTop: true, isLandscape: isLandscape)
        } else {
            let layout = settings.effectiveScreenLayout(isLandscape: isLandscape)
            let stretch = presentedScreenAspect(isLandscape) == .stretch
            let arrangementAspect = ScreenGeometry.contentAspect(
                layout: layout,
                rotation: rotation
            )
            // Fit/4:3 and integer scaling: the content box from the settings,
            // which keeps the arrangement's aspect and may be snapped to whole
            // pixels. Stretch places the arrangement first and scales it to the
            // area after (CoreAnimation does the same to the presented layer).
            let layoutBox: CGSize = stretch
                ? ScreenGeometry.fittedSize(aspect: arrangementAspect, in: area)
                : contentSize(in: area, layout: layout, isLandscape: isLandscape)
            let viewports = ScreenGeometry.layoutViewports(
                available: layoutBox,
                layout: layout,
                rotation: rotation
            )
            // The arrangement box is top-aligned in both directions, like the
            // presented layer; a stretched arrangement always fills the area.
            readbackScreens(viewports, layoutBox: layoutBox, area: area,
                            stretches: stretch, alignTop: true, isLandscape: isLandscape)
        }
    }

    /// Draws the screen images at their viewports. The hybrid arrangement draws
    /// the upper screen twice (the large one and the small one in the right
    /// column); every other arrangement has one upper and one lower viewport.
    /// The presenter-mirror path passes `stretches: true` only for the Stretch
    /// aspect setting (the arrangement is fitted first and then fills the area,
    /// like CoreAnimation scaling the presented layer); every other mode shows
    /// the fitted box centred in the area with black around it.
    private func readbackScreens(_ viewports: (top: CGRect?, bottom: CGRect?, topSmall: CGRect?),
                                 layoutBox: CGSize,
                                 area: CGSize,
                                 stretches: Bool,
                                 alignTop: Bool,
                                 isLandscape: Bool,
                                 topFilters: [SkinScreenFilter]? = nil,
                                 bottomFilters: [SkinScreenFilter]? = nil) -> some View {
        let stretchX = stretches && layoutBox.width > 0 ? area.width / layoutBox.width : 1
        let stretchY = stretches && layoutBox.height > 0 ? area.height / layoutBox.height : 1
        return ZStack(alignment: .topLeading) {
            Color.clear
            let swapped = presentedSwapScreens(isLandscape)
            if let top = viewports.top {
                readbackScreen(
                    image: screenImage(isUpper: !swapped),
                    screen: swapped ? bottomScreen : topScreen,
                    identifier: "top-screen",
                    isTouchscreen: swapped,
                    isLandscape: isLandscape,
                    filters: swapped ? bottomFilters : topFilters
                )
                .frame(width: top.width, height: top.height)
                .offset(x: top.minX, y: top.minY)
            }
            // Hybrid draws the upper screen a second time as the small top
            // screen above the small bottom screen in the right column.
            if let topSmall = viewports.topSmall {
                readbackScreen(
                    image: screenImage(isUpper: !swapped),
                    screen: swapped ? bottomScreen : topScreen,
                    identifier: "top-small-screen",
                    isTouchscreen: false,
                    isLandscape: isLandscape
                )
                .frame(width: topSmall.width, height: topSmall.height)
                .offset(x: topSmall.minX, y: topSmall.minY)
            }
            if let bottom = viewports.bottom {
                readbackScreen(
                    image: screenImage(isUpper: swapped),
                    screen: swapped ? topScreen : bottomScreen,
                    identifier: "bottom-screen",
                    isTouchscreen: !swapped,
                    isLandscape: isLandscape,
                    filters: swapped ? topFilters : bottomFilters
                )
                .frame(width: bottom.width, height: bottom.height)
                .offset(x: bottom.minX, y: bottom.minY)
            }
        }
        .frame(width: layoutBox.width, height: layoutBox.height, alignment: .topLeading)
        .scaleEffect(x: stretchX, y: stretchY)
        .frame(width: area.width, height: area.height,
               alignment: alignTop ? .top : .center)
    }

    /// The frame the readback path (and the preview) shows for one screen.
    private func screenImage(isUpper: Bool) -> CGImage? {
        if isPreviewingGame {
            return isUpper ? DebugPreviewScreens.upper : DebugPreviewScreens.lower
        }
        return isUpper ? model.topScreenImage : model.bottomScreenImage
    }

    /// One screen's image in its viewport, turned with the screen rotation
    /// setting. The gesture on the lower screen is attached inside the turn, so
    /// the touch position is reported in the 3DS screen's own upright pixels.
    private func readbackScreen(
        image: CGImage?,
        screen: ZakuroScreen,
        identifier: String,
        isTouchscreen: Bool,
        isLandscape: Bool,
        filters: [SkinScreenFilter]? = nil
    ) -> some View {
        let rotation = presentedScreenRotation(isLandscape)
        let displayImage = image.map { SkinScreenFilters.applied($0, filters: filters) }
        return ZStack {
            Color.black
            if let displayImage {
                rotatedScreenImage(displayImage, rotation: rotation)
            }
            if isTouchscreen {
                bottomTouchOverlay(rotation: rotation)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    /// The screen picture turned by `rotation`. The inner frame uses the
    /// unrotated shape, so a quarter turn fills the (swapped) viewport.
    private func rotatedScreenImage(_ image: CGImage, rotation: ScreenRotation) -> some View {
        GeometryReader { geometry in
            let quarterTurn = rotation == .clockwise || rotation == .counterClockwise
            let innerWidth = quarterTurn ? geometry.size.height : geometry.size.width
            let innerHeight = quarterTurn ? geometry.size.width : geometry.size.height
            Image(decorative: image, scale: 1.0)
                .resizable()
                .scaledToFit()
                .frame(width: innerWidth, height: innerHeight)
                .rotationEffect(.degrees(rotationDegrees(rotation)))
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .clipped()
    }

    private func rotationDegrees(_ rotation: ScreenRotation) -> Double {
        switch rotation {
        case .upright: return 0
        case .clockwise: return 90
        case .upsideDown: return 180
        case .counterClockwise: return -90
        }
    }

    /// No placeholder text is drawn while the first frame is pending
    /// (0.1.6-beta3 removed the last startup placeholder label).
    private var metalFirstFramePlaceholder: some View {
        EmptyView()
    }

    // MARK: - Screen geometry

    /// The picture's box inside `available`, from the display settings (used for
    /// the presenter arrangements; the custom layouts place their screens
    /// explicitly in the whole game view).
    private func contentSize(in available: CGSize, layout: ScreenLayout, isLandscape: Bool) -> CGSize {
        ScreenGeometry.contentSize(
            available: available,
            layout: layout,
            rotation: presentedScreenRotation(isLandscape),
            aspect: presentedScreenAspect(isLandscape),
            integerScale: presentedIntegerScale(isLandscape),
            displayScale: displayScale
        )
    }

    // MARK: - Touchscreen

    /// A1: touch on the presented layer. The layer shows the whole arrangement
    /// the display settings chose; the runtime maps the normalised point with the
    /// same layout/rotation and ignores touches that are not on the lower screen.
    private var presentedTouchOverlay: some View {
        GeometryReader { geometry in
            TouchInputSurface(
                onTouch: { point in
                    guard isTouchscreenEnabled else { return }
                    let width = max(geometry.size.width, 1)
                    let height = max(geometry.size.height, 1)
                    model.setPresentedTouch(
                        normalisedX: point.x / width,
                        normalisedY: point.y / height
                    )
                },
                onEnd: {
                    model.setTouchPoint(x: nil, y: nil)
                }
            )
        }
    }

    /// Drag/tap on a readback lower-screen image sends 3DS touchscreen
    /// coordinates in lower-screen pixels while a runtime is loaded. `rotation`
    /// is the screen's display turn: the touch is mapped back into the screen's
    /// own upright pixels, like the presented path does in the runtime.
    private func bottomTouchOverlay(rotation: ScreenRotation) -> some View {
        GeometryReader { geometry in
            TouchInputSurface(
                onTouch: { location in
                    guard isTouchscreenEnabled else { return }
                    let point = bottomScreenPoint(
                        location,
                        in: geometry.size,
                        rotation: rotation
                    )
                    model.setTouchPoint(x: point.x, y: point.y)
                },
                onEnd: {
                    model.setTouchPoint(x: nil, y: nil)
                }
            )
        }
    }

    private var isTouchscreenEnabled: Bool { isLoaded }

    private func bottomScreenPoint(
        _ location: CGPoint,
        in size: CGSize,
        rotation: ScreenRotation
    ) -> (x: UInt16, y: UInt16) {
        let width = max(size.width, 1)
        let height = max(size.height, 1)
        let shownX = min(max(location.x / width, 0), 1)
        let shownY = min(max(location.y / height, 0), 1)
        // Undo the display turn: the same mapping the presenter uses for a
        // rotated screen, so a touch lands where the picture shows it.
        let normalisedX: CGFloat
        let normalisedY: CGFloat
        switch rotation {
        case .upright:
            normalisedX = shownX
            normalisedY = shownY
        case .clockwise:
            normalisedX = shownY
            normalisedY = 1 - shownX
        case .upsideDown:
            normalisedX = 1 - shownX
            normalisedY = 1 - shownY
        case .counterClockwise:
            normalisedX = 1 - shownY
            normalisedY = shownX
        }
        let pixelsX = normalisedX * CGFloat(Int(bottomScreen.width))
        let pixelsY = normalisedY * CGFloat(Int(bottomScreen.height))
        return (
            UInt16(clamping: Int(pixelsX.rounded())),
            UInt16(clamping: Int(pixelsY.rounded()))
        )
    }

    // MARK: - Derived state

    /// Whether the on-screen controls are visible right now.
    private var showsTouchControls: Bool {
        settings.showTouchControls && !model.isPaused
    }

    /// True while a ROM is being loaded: zk_create runs, or the first frames
    /// arrive. The legacy `.preparing` phase is accepted too (unreachable since
    /// the warm-up option was removed in 0.1.1).
    private var isRuntimeStarting: Bool {
        if case .starting = model.phase { return true }
        if case .preparing = model.phase { return true }
        return false
    }

    // MARK: - Diagnostics

    private func exportDiagnostics() {
        guard let export = DiagnosticsExporter.write(model: model, settings: settings) else { return }
        // The share sheet keeps working exactly as before; the same file is also
        // kept in Documents/Diagnostics and its path is shown in the paused menu
        // (and the app log) so it can be fetched later from the Files app.
        diagnosticsHint = export.documentsPath.map { "Saved to Documents/\($0)" }
        sheet = .diagnostics(export.shareURL)
    }
}

// MARK: - Skin artwork stage (0.3.3 P1-B)

/// A selected skin lays its artwork out edge-to-edge over the whole physical
/// screen (the skin's mappingSize space); every other mode keeps the game view's
/// safe-area box, unchanged.
private struct SkinEdgeToEdgeStageModifier: ViewModifier {
    let active: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.ignoresSafeArea()
        } else {
            content
        }
    }
}

// MARK: - UIKit touch input surface

/// Receives touch-down immediately through UIKit instead of SwiftUI's gesture
/// recognizer, while continuing to report every move and a definitive release.
/// Keep touch delivery independent of SwiftUI gesture recognition.
private struct TouchInputSurface: UIViewRepresentable {
    let onTouch: (CGPoint) -> Void
    let onEnd: () -> Void

    func makeUIView(context: Context) -> TouchInputUIView {
        let view = TouchInputUIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.onTouch = onTouch
        view.onEnd = onEnd
        return view
    }

    func updateUIView(_ view: TouchInputUIView, context: Context) {
        view.onTouch = onTouch
        view.onEnd = onEnd
    }
}

private final class TouchInputUIView: UIView {
    var onTouch: ((CGPoint) -> Void)?
    var onEnd: (() -> Void)?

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

    private func report(_ touch: UITouch) {
        let point = touch.location(in: self)
        onTouch?(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        report(touch)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        report(touch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        onEnd?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        onEnd?()
    }
}
