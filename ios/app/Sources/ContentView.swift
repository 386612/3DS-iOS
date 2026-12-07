//
//  ContentView.swift
//  3ds2apple
//
//  Root of the app: shows the home page (or, in a single-game IPA, the
//  launch/error screen) or the running game for the current session phase, and
//  keeps the runtime in step with the persisted settings.
//
//  Phase-driven navigation: the home page is shown while nothing is loaded;
//  from the moment a game starts loading, the game view owns the screen. Unload /
//  exit returns to the home page. A single-game IPA (GameCatalog.json
//  "autoLaunch": true) has no home page: it shows SingleGameLaunchView instead
//  of the library and AutoLaunch starts its one game.
//
//  The persisted settings are pushed into the session here (a settings change
//  while a game is running is safe: the session applies what can apply live and
//  remembers the rest for the next load).
//

import Combine
import CoreGraphics
import SwiftUI
import UIKit

/// The persisted Settings appearance as a SwiftUI colour scheme, applied at the
/// app root so the home, settings and game sheets all follow it.
extension AppAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct ContentView: View {
    /// The persisted multi-game library, shared by the whole app.
    @StateObject private var library = GameLibrary.shared
    @StateObject private var model = ROMSession()
    @StateObject private var settings = AppSettings.shared
    /// Rebuilds the view tree when iOS reports a locale change, so the
    /// localized texts and formatters are read again.
    @StateObject private var localization = LocalizationStore.shared
    /// The single-game auto launch's one-shot state (single-game IPA builds).
    @ObservedObject private var autoLaunchState = AutoLaunchState.shared
    @Environment(\.scenePhase) private var scenePhase
    /// Headless screenshot hooks for the layout pages; never set in normal use.
    @State private var layoutSheet: LayoutSheet?
    @State private var layoutEditorLaunch: LayoutEditorLaunch?

    /// A screen-layout page a headless launch asked to open: the Settings ->
    /// Layout page, one direction's layout radio picker, or the numeric custom
    /// layout page of one direction.
    private enum LayoutSheet: Identifiable {
        /// The Settings -> Layout page (the headless -openLayoutPage screenshot).
        case settings
        /// One direction's screen layout radio picker (-openLayoutPicker).
        case picker(ControlLayoutOrientation)
        case customPage(ControlLayoutOrientation)

        var id: String {
            switch self {
            case .settings: return "layout-settings"
            case .picker(let orientation): return "layout-picker-\(orientation.rawValue)"
            case .customPage(let orientation): return "custom-\(orientation.rawValue)"
            }
        }
    }

    /// A full-screen layout editor a `-openLayoutEditor` launch opens directly,
    /// for headless screenshots. Every editor opens for one device direction.
    private struct LayoutEditorLaunch: Identifiable {
        enum Kind {
            case screen
            case control
        }

        let id = UUID()
        let kind: Kind
        let orientation: ControlLayoutOrientation
    }

    /// Explicit internal init: the stored properties are private and App.swift
    /// constructs ContentView() from another file.
    init() {}

    var body: some View {
        ZStack {
            if showsGame {
                GameView(model: model, settings: settings)
            } else if isSingleGameBuild {
                // A single-game IPA has no home page: the launch/error screen
                // stands in and the library is never rendered there.
                SingleGameLaunchView(model: model,
                                     settings: settings,
                                     library: library,
                                     autoLaunch: autoLaunchState)
            } else {
                HomeView(model: model, settings: settings, library: library)
            }
        }
        // A locale change while the app runs re-reads the localized texts.
        .id(localization.revision)
        .sheet(item: $layoutSheet) { sheet in
            switch sheet {
            case .settings:
                NavigationStack {
                    LayoutSettingsPage(settings: settings, model: model)
                }
            case .picker(let orientation):
                LayoutPresetPickerView(settings: settings, orientation: orientation)
            case .customPage(let orientation):
                NavigationStack {
                    CustomScreenLayoutValuesView(settings: settings, orientation: orientation)
                }
            }
        }
        .fullScreenCover(item: $layoutEditorLaunch) { launch in
            switch launch.kind {
            case .screen:
                ScreenLayoutEditorView(settings: settings, orientation: launch.orientation)
            case .control:
                ControlLayoutEditorView(settings: settings, orientation: launch.orientation)
            }
        }
        .confirmationDialog(
            L10n.tr("Choose a 3GX plugin"),
            isPresented: Binding(
                get: { model.pluginChoiceRequest != nil },
                set: { if !$0 { model.cancelPluginChoice() } }
            ),
            titleVisibility: .visible
        ) {
            if let request = model.pluginChoiceRequest {
                ForEach(Array(request.names.enumerated()), id: \.offset) { index, name in
                    Button(name) { model.choosePlugin(at: index) }
                }
                Button(L10n.tr("Don't load a plugin")) { model.choosePlugin(at: nil) }
                Button(L10n.tr("Cancel"), role: .cancel) { model.cancelPluginChoice() }
            }
        }
        .onAppear {
            // Preview-only display values (`-previewGameView`,
            // `-previewScreenLayout <preset>`, `-previewLandscape`): written to the
            // in-memory settings, never persisted. Inert in normal launches.
            DebugLaunch.applyPreviewSettings(to: settings)
            // 0.5.0-beta1 (task-28): the controller mapping store owns the
            // physical controller bindings, hotkeys and combo buttons; the
            // legacy AppSettings maps above remain for paths where no store is
            // installed.
            model.setControllerMappingStore(ControllerMappingStore.shared)
            model.startControllerSupport(
                deadzone: settings.effectiveAnalogDeadzone(titleID: model.currentGame?.titleID),
                buttonMap: settings.effectiveControllerButtonMap(titleID: model.currentGame?.titleID),
                hotkeyMap: settings.hotkeys
            )
            applySettings()
            // Rescan Documents/Games before the home page is measured: the
            // desktop launcher can add or replace games while the app is not
            // running.
            library.refresh()
            logRuntimeProbe()
            // Automated launch for the Simulator / diagnostics
            // (`-openAOTTitleID <TITLEID>`); inert in normal use.
            DebugLaunch.startIfRequested(model: model, library: library)
            // Single-game IPA export: the catalog can ask the shell to open its
            // one game right after the library scan and its ROM check. Inert for
            // a normal multi-game shell and runs at most once per process
            // (AutoLaunch.swift).
            AutoLaunch.startIfRequested(model: model, library: library)
            // Headless screenshot of the layout pages; inert otherwise.
            switch DebugLaunch.requestedLayoutPage {
            case .screenLayout:
                layoutSheet = .settings
            case .controlEditorPortrait:
                layoutEditorLaunch = LayoutEditorLaunch(kind: .control, orientation: .portrait)
            case .controlEditorLandscape:
                layoutEditorLaunch = LayoutEditorLaunch(kind: .control, orientation: .landscape)
            case .screenEditorPortrait:
                layoutEditorLaunch = LayoutEditorLaunch(kind: .screen, orientation: .portrait)
            case .screenEditorLandscape:
                layoutEditorLaunch = LayoutEditorLaunch(kind: .screen, orientation: .landscape)
            case nil:
                break
            }
            // The picker hook presents the requested direction's layout radio
            // picker straight away. Inert otherwise.
            if let orientation = DebugLaunch.requestedLayoutPicker, layoutSheet == nil {
                layoutSheet = .picker(orientation)
            }
            if let orientation = DebugLaunch.requestedCustomLayoutPage {
                layoutSheet = .customPage(orientation)
            }
        }
        .onChange(of: settings.cameraSettings) { _ in
            // 0.5.0 final: a live-camera source/device/flip change restarts the
            // capture to match; still pictures apply on the next game load.
            model.cameraSettingsDidChange()
        }
        .onChange(of: settings.renderResolution) { _ in
            model.applyRenderScale(CGFloat(SettingsScreenMetrics.currentRenderScale(
                for: settings.renderResolution)))
        }
        // 0.5.0-beta1: the automatic resolution fits the current device
        // direction, so a turn re-resolves it (the runtime reads the scale on the
        // next load; the drawable resizes at once).
        .onReceive(NotificationCenter.default.publisher(
            for: UIDevice.orientationDidChangeNotification)) { _ in
            guard settings.renderResolution == .auto else { return }
            model.applyRenderScale(CGFloat(SettingsScreenMetrics.currentRenderScale(
                for: settings.renderResolution)))
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .background:
                // 0.1.4: keep the runtime and pause. Returning to the foreground
                // continues the same game; the session writes a recovery
                // snapshot in case iOS jettisons the process while it is
                // backgrounded.
                model.suspendForBackground()
            case .inactive:
                // Control Center, the app switcher, an incoming call or a system
                // alert: pause the loop so the inactive time is excluded from
                // fps/stutter (ROMSession.applyPendingPauseResume).
                model.pauseForInactiveScene()
            case .active:
                // Returned from a scene transition or from the background:
                // continue the same session with its running statistics kept.
                model.resumeAfterInactiveScene()
                // 0.5.0 final: the live camera was stopped when the app went to
                // the background; restart it for the loaded game now (the
                // resume path has a few early returns, so ask directly).
                model.cameraSettingsDidChange()
                // The launcher (or the Files app) can add or replace games while
                // the app is not in front: rescan Documents/Games on return.
                library.refresh()
                // A recovery snapshot may have appeared or been dropped while
                // the app was in the background.
                model.refreshBackgroundSnapshot()
            @unknown default:
                break
            }
        }
        .onChange(of: settings.audioMuted) { muted in
            model.setAudioMuted(muted)
        }
        .onChange(of: settings.audioVolume) { volume in
            model.setAudioVolume(Float(volume))
        }
        .onChange(of: settings.audioBuffer) { buffer in
            model.setAudioBufferDuration(buffer.duration)
        }
        .onChange(of: settings.frameCap) { cap in
            model.setFrameRateCap(cap.rawValue)
        }
        .onChange(of: settings.rotateScreenClockwise) { _ in
            model.setScreenRotation(sessionScreenRotation(titleID: model.currentGame?.titleID))
        }
        .onChange(of: settings.landscapeScreenLayout) { _ in
            let isLandscape = GameViewDeviceMetrics.currentLayoutOrientation == .landscape
            model.setReadbackPresentationRequired(
                settings.usesReadbackPresentation(isLandscape: isLandscape)
            )
            if !isSkinScreenLayoutPinned {
                model.setCustomScreenPlacement(
                    settings.customScreenLayout.placement(for: isLandscape ? .landscape : .portrait)
                )
            }
        }
        .onChange(of: settings.portraitScreenLayout) { _ in
            let isLandscape = GameViewDeviceMetrics.currentLayoutOrientation == .landscape
            model.setReadbackPresentationRequired(
                settings.usesReadbackPresentation(isLandscape: isLandscape)
            )
            if !isSkinScreenLayoutPinned {
                model.setCustomScreenPlacement(
                    settings.customScreenLayout.placement(for: isLandscape ? .landscape : .portrait)
                )
            }
        }
        .onChange(of: settings.customScreenLayout) { _ in
            let isLandscape = GameViewDeviceMetrics.currentLayoutOrientation == .landscape
            if !isSkinScreenLayoutPinned {
                model.setCustomScreenPlacement(
                    settings.customScreenLayout.placement(for: isLandscape ? .landscape : .portrait)
                )
            }
        }
        .onChange(of: settings.integerScale) { _ in
            model.setIntegerScaling(sessionIntegerScale(titleID: model.currentGame?.titleID))
        }
        .onChange(of: settings.screenDirection) { direction in
            AppOrientation.apply(direction)
        }
        .onChange(of: settings.playbackSpeed) { speed in
            model.setPlaybackSpeed(speed.rawValue)
        }
        .onChange(of: settings.swapScreens) { _ in
            model.setScreenSwap(sessionSwapScreens(titleID: model.currentGame?.titleID))
        }
        .onChange(of: settings.perGameOverrides) { _ in
            let titleID = model.currentGame?.titleID
            model.setScreenRotation(sessionScreenRotation(titleID: titleID))
            model.setIntegerScaling(sessionIntegerScale(titleID: titleID))
            model.setScreenSwap(sessionSwapScreens(titleID: titleID))
            model.setControllerDeadzone(settings.effectiveAnalogDeadzone(titleID: titleID))
            model.setControllerButtonMap(settings.effectiveControllerButtonMap(titleID: titleID))
        }
        .onChange(of: model.currentGame?.titleID) { _ in
            let titleID = model.currentGame?.titleID
            model.setScreenRotation(sessionScreenRotation(titleID: titleID))
            model.setIntegerScaling(sessionIntegerScale(titleID: titleID))
            model.setScreenSwap(sessionSwapScreens(titleID: titleID))
            model.setControllerDeadzone(settings.effectiveAnalogDeadzone(titleID: titleID))
            model.setControllerButtonMap(settings.effectiveControllerButtonMap(titleID: titleID))
        }
        .onChange(of: settings.systemMetalHUD) { enabled in
            model.setSystemMetalHUD(enabled)
        }
        .onChange(of: settings.turboLimit) { enabled in
            model.setTurboLimitEnabled(enabled)
        }
        .onChange(of: settings.runSpeedLimit) { enabled in
            model.setRunSpeedLimitEnabled(enabled)
        }
        .onChange(of: settings.analogDeadzone) { value in
            model.setControllerDeadzone(
                settings.effectiveAnalogDeadzone(titleID: model.currentGame?.titleID)
            )
        }
        .onChange(of: settings.controlAppearance) { _ in
            // On-screen controls read the effective appearance in GameView.
        }
        .onChange(of: settings.controllerButtonMap) { _ in
            model.setControllerButtonMap(
                settings.effectiveControllerButtonMap(titleID: model.currentGame?.titleID)
            )
        }
        .onChange(of: settings.hotkeys) { hotkeys in
            model.setControllerHotkeys(hotkeys)
        }
        .preferredColorScheme(settings.appearance.colorScheme)
        .task {
            await UpdateChecker.shared.backgroundCheckIfDue(settings: settings)
        }
    }

    // MARK: - Controller skin presentation locks

    /// The interface direction the running game view is in (the Settings sheets
    /// and menus write for the same direction).
    private var sessionLayoutOrientation: ControlLayoutOrientation {
        GameViewDeviceMetrics.currentLayoutOrientation
    }

    /// True while the active skin pins the picture to its own screen rectangles
    /// in this direction: the presentation values below must not be overridden
    /// from Settings, menus or per-app overrides (design D5/D9). GameView's
    /// syncPresentedLayout uses the same rule.
    private var isSkinScreenLayoutPinned: Bool {
        settings.isSkinArtworkActive(for: sessionLayoutOrientation)
    }

    private func sessionScreenRotation(titleID: String?) -> ScreenRotation {
        if let skin = settings.skinPresentationOverride(for: sessionLayoutOrientation) {
            return skin.rotation
        }
        return settings.effectiveScreenRotation(titleID: titleID)
    }

    private func sessionIntegerScale(titleID: String?) -> Bool {
        if let skin = settings.skinPresentationOverride(for: sessionLayoutOrientation) {
            return skin.integerScale
        }
        return settings.effectiveIntegerScale(titleID: titleID)
    }

    private func sessionSwapScreens(titleID: String?) -> Bool {
        if let skin = settings.skinPresentationOverride(for: sessionLayoutOrientation) {
            return skin.swapScreens
        }
        return settings.effectiveSwapScreens(titleID: titleID)
    }

    // MARK: - State

    /// A single-game IPA marks its bundled GameCatalog.json with autoLaunch:
    /// the launcher expects the app to open its one game and there is no library
    /// to show. A normal multi-game shell never sets the flag.
    private var isSingleGameBuild: Bool { GameCatalog.bundled.autoLaunch }

    private var showsGame: Bool {
        // The debug preview shows the running-game view without a session
        // (`-previewGameView`); inert in normal launches.
        if DebugLaunch.previewGameView { return true }
        switch model.phase {
        case .starting, .preparing, .loaded:
            return true
        case .idle, .failed, .finished:
            return false
        }
    }

    /// Pushes every persisted setting into the session once at launch.
    private func applySettings() {
        model.setAudioMuted(settings.audioMuted)
        model.setAudioVolume(Float(settings.audioVolume))
        model.setAudioBufferDuration(settings.audioBuffer.duration)
        model.setFrameRateCap(settings.frameCap.rawValue)
        model.setScreenLayout(settings.effectiveScreenLayout(isLandscape: false))
        if !isSkinScreenLayoutPinned {
            model.setCustomScreenPlacement(
                settings.customScreenLayout.placement(
                    for: GameViewDeviceMetrics.currentLayoutOrientation == .landscape
                        ? .landscape : .portrait
                )
            )
        }
        let titleID = model.currentGame?.titleID
        model.setScreenRotation(sessionScreenRotation(titleID: titleID))
        model.setScreenSwap(sessionSwapScreens(titleID: titleID))
        model.setIntegerScaling(sessionIntegerScale(titleID: titleID))
        model.applyRenderScale(CGFloat(SettingsScreenMetrics.currentRenderScale(
            for: settings.renderResolution)))
        model.setControllerDeadzone(settings.effectiveAnalogDeadzone(titleID: model.currentGame?.titleID))
        model.setControllerButtonMap(settings.effectiveControllerButtonMap(titleID: model.currentGame?.titleID))
        model.setControllerHotkeys(settings.hotkeys)
        model.setPlaybackSpeed(settings.playbackSpeed.rawValue)
        model.setSystemMetalHUD(settings.systemMetalHUD)
        model.setTurboLimitEnabled(settings.turboLimit)
        model.setRunSpeedLimitEnabled(settings.runSpeedLimit)
        model.setTurboUnlimited(false)
        model.setReadbackPresentationRequired(
            settings.usesReadbackPresentation(
                isLandscape: GameViewDeviceMetrics.currentLayoutOrientation == .landscape
            )
        )
    }

    /// Re-applies the shared-font environment (bundled language fonts and the
    /// optional user-provided console font block) for the next game load. Called
    /// from the two Settings onChange handlers; App.init sets the same values for
    /// the first load.
    private func applySharedFontEnvironment() {
        let documents = StorageInspector.documentsURL
        let status = ConsoleFontFileStore.status(documents: documents)
        let blockPath = status.isValid
            ? ConsoleFontFileStore.fileURL(documents: documents).path
            : nil
        SharedFontSupport.configure(consoleFontBlockPath: blockPath,
                                    consoleFontBlockEnabled: status.isValid)
    }

    // MARK: - Diagnostics

    /// One line in `idevicesyslog` that proves the static library was linked and
    /// called on device, plus the catalog/library state at launch.
    private func logRuntimeProbe() {
        let top = ZakuroScreen(which: 0)
        let bottom = ZakuroScreen(which: 1)
        AppLog.log(
            "[3ds2apple] zk_screen_width(0)=%u zk_screen_height(0)=%u "
                + "zk_screen_width(1)=%u zk_screen_height(1)=%u",
            top.width,
            top.height,
            bottom.width,
            bottom.height
        )
        AppLog.log("[3ds2apple] language: %@", L10n.diagnosticsLine)
        AppLog.log("[3ds2apple] documents: %@", StorageInspector.documentsURL.path)
        AppLog.log("[3ds2apple] library: %ld catalog game(s) (%ld with pushed game data, %ld from the previous build, %ld checking)",
                   library.entries.count,
                   library.entries.filter { $0.hasPushedData }.count,
                   library.entries.filter { $0.isLegacyBundled }.count,
                   library.entries.filter { $0.validation == .checking }.count)
        for entry in library.entries {
            AppLog.log("[3ds2apple] library entry: %@ (%@) from %@", entry.title, entry.titleID, entry.sourceDescription)
            for issue in entry.validation.issues {
                AppLog.log("[3ds2apple] library entry %@: %@", entry.titleID, issue.localizedMessage)
            }
        }
        if let game = model.currentGame {
            AppLog.log("[3ds2apple] current game: %@ (%@)", game.title, game.titleID)
        } else {
            AppLog.log("[3ds2apple] no game loaded yet")
        }
    }
}