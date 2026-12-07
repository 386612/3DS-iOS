//
//  DiagnosticsReport.swift
//  3ds2apple
//
//  Diagnostics export: one text report with the build, device, runtime state,
//  pipeline cache and frame timings, followed by the app log (previous and
//  current session).
//
//  The report is also the on-device record of the settings that change runtime
//  behaviour (frame cap, render scale, screen layout, audio), so a device run
//  can be checked against what the UI said it would do.
//
//  0.3.4 M1-4 (issue #1): the header also names the hardware model identifier
//  (e.g. iPhone10,3), the board code and the Metal GPU, so an external tester's
//  report identifies the device generation. Settings -> Debug can copy the
//  compact issue summary (issueSummary) and the file path, and the exported log
//  is stripped of a personalised device name (redactedForSharing). No Apple ID,
//  UDID, serial number or vendor identifier is ever written.
//

import CoreGraphics
import Darwin
import Foundation
import Metal
import UIKit

/// One 3DS screen as reported by the linked static library.
struct ZakuroScreen {
    let width: UInt32
    let height: UInt32

    init(which: UInt32) {
        width = zk_screen_width(which)
        height = zk_screen_height(which)
    }

    var label: String { "\(width) × \(height)" }

    /// Width / height. The known screens are 400x240 and 320x240; a zero size
    /// (no library) falls back to 4:3.
    var aspectRatio: CGFloat {
        guard height > 0 else { return 4.0 / 3.0 }
        return CGFloat(Int(width)) / CGFloat(Int(height))
    }
}

/// One diagnostics export: the share-sheet copy and the copy kept on the
/// device (visible in the Files app / pullable with `devpush get`).
struct DiagnosticsExport {
    /// Temporary file the share sheet shows (the pre-existing behaviour).
    let shareURL: URL
    /// `Documents/Diagnostics/<timestamp>.txt`, nil when it could not be written.
    let documentsURL: URL?
    /// Path relative to Documents for the UI hint, nil when not archived.
    let documentsPath: String?
}

enum DiagnosticsExporter {
    /// Diagnostics files kept in Documents/Diagnostics; older ones are pruned.
    static let retainedFiles = 5
    /// Subfolder of Documents the exports are kept in.
    static let folderName = "Diagnostics"

    /// Writes the report to a temporary file (share sheet) and keeps a copy in
    /// Documents/Diagnostics, so it can be taken from the Files app or pulled
    /// with `devpush get`. Returns nil only when the share-sheet copy fails; a
    /// failed on-device copy is logged and does not break the old flow.
    static func write(model: ROMSession, settings: AppSettings) -> DiagnosticsExport? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "3ds2apple-diagnostics-\(formatter.string(from: Date())).txt"
        let text = report(model: model, settings: settings)
        let temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try text.write(to: temporaryURL, atomically: true, encoding: .utf8)
        } catch {
            AppLog.log("[3ds2apple] diagnostics export failed: %@", error.localizedDescription)
            return nil
        }
        AppLog.log("[3ds2apple] diagnostics exported: %@", filename)
        let keptURL = keepInDocuments(text: text, filename: filename)
        if let keptURL {
            AppLog.log("[3ds2apple] diagnostics kept (Files app → 3ds2apple → %@): %@",
                  folderName, keptURL.lastPathComponent)
        }
        return DiagnosticsExport(
            shareURL: temporaryURL,
            documentsURL: keptURL,
            documentsPath: keptURL.map { "\(folderName)/\($0.lastPathComponent)" }
        )
    }

    /// Writes one copy into Documents/Diagnostics and prunes the folder to the
    /// newest `retainedFiles` exports (the names sort by their timestamp).
    private static func keepInDocuments(text: String, filename: String) -> URL? {
        let fileManager = FileManager.default
        let folder = StorageInspector.documentsURL.appendingPathComponent(folderName, isDirectory: true)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = uniqueURL(in: folder, filename: filename, fileManager: fileManager)
            try text.write(to: url, atomically: true, encoding: .utf8)
            prune(folder: folder, fileManager: fileManager)
            return url
        } catch {
            AppLog.log("[3ds2apple] diagnostics could not be kept on the device: %@",
                  error.localizedDescription)
            return nil
        }
    }

    /// Avoids overwriting an export made in the same second (`-2`, `-3`, ...).
    private static func uniqueURL(in folder: URL,
                                  filename: String,
                                  fileManager: FileManager) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = folder.appendingPathComponent(filename)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)"
            candidate = folder.appendingPathComponent(name)
            suffix += 1
        }
        return candidate
    }

    /// Keeps the newest `retainedFiles` exports (`yyyyMMdd-HHmmss` names sort
    /// chronologically).
    private static func prune(folder: URL, fileManager: FileManager) {
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return }
        let diagnostics = names
            .filter { $0.hasPrefix("3ds2apple-diagnostics-") && $0.hasSuffix(".txt") }
            .sorted()
        for name in diagnostics.dropLast(retainedFiles) {
            try? fileManager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The two 3DS screens at the console's own resolution for the chosen
    /// layout/rotation, e.g. "480x400" for the stacked console turned sideways.
    private static func nativePixelSizeDescription(settings: AppSettings) -> String {
        let size = ScreenGeometry.nativePixelSize(
            layout: settings.effectiveScreenLayout(isLandscape: false),
            rotation: settings.screenRotation
        )
        return "\(Int(size.width))x\(Int(size.height))"
    }

    /// The drawable the presenter renders into (the layout's own pixels times
    /// the render scale).
    private static func drawablePixelSizeDescription(model: ROMSession, settings: AppSettings) -> String {
        let scale = settings.effectiveRenderScale(
            isLandscape: GameViewDeviceMetrics.currentLayoutOrientation == .landscape
        )
        let size = ScreenGeometry.drawablePixelSize(
            layout: model.screenLayout,
            rotation: model.screenRotation,
            renderScale: CGFloat(scale)
        )
        return "\(Int(size.width))x\(Int(size.height))"
    }

    /// The CAMetalLayer's actual drawable size (what the presenter's swapchain is
    /// built from), or "-" before the Metal view exists.
    private static func drawableLayerPixelSizeDescription(model: ROMSession) -> String {
        guard let size = model.presentedDrawableLayerPixels else { return "-" }
        return "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
    }

    /// 1 when the loaded renderer measures its own GPU execution time (the
    /// diagnostic GPU profile set `ZAKURO_GPU_TIMES=1`), 0 otherwise.
    private static var gpuTimingEnabled: Bool {
        zk_gpu_timing_status() == 1
    }

    /// The GPU's real execution time per frame over the last 60-frame
    /// `zk_perf` window, in milliseconds, or why it is not measured.
    private static var gpuExecutionText: String {
        guard gpuTimingEnabled else { return "not measured (diagnostic GPU profile off)" }
        let micros = zk_gpu_exec_micros_per_frame()
        return String(format: "%.2f", Double(micros) / 1000.0)
    }

    /// The last window's full GPU breakdown (passes, barriers, draws, host
    /// waits, time per kind of work, shaded counts), or why it is not measured.
    private static var gpuTimesLine: String {
        guard gpuTimingEnabled else { return "not measured (diagnostic GPU profile off)" }
        var buffer = [CChar](repeating: 0, count: 1024)
        let written = buffer.withUnsafeMutableBufferPointer { pointer -> Int in
            guard let base = pointer.baseAddress else { return 0 }
            return zk_gpu_times_line(base, pointer.count)
        }
        guard written > 0 else { return "empty" }
        return String(cString: buffer)
    }
    // MARK: - Device / GPU facts for issue reports (0.3.4 M1-4)

    /// A sysctl string such as the hardware model identifier; empty when the
    /// key is unavailable.
    private static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let text = String(decoding: bytes, as: UTF8.self)
        return text.isEmpty ? "" : text
    }

    /// The hardware model class, e.g. iPhone10,3. It names a model generation,
    /// not a single unit: no serial number, UDID or vendor identifier.
    private static var deviceModelIdentifier: String {
        let value = sysctlString("hw.machine")
        return value.isEmpty ? "unknown" : value
    }

    /// The board code, e.g. D22AP.
    private static var deviceModelCode: String {
        let value = sysctlString("hw.model")
        return value.isEmpty ? "unknown" : value
    }

    /// The GPU the presented CAMetalLayer runs on, e.g. "Apple A11 GPU".
    private static var gpuName: String {
        MTLCreateSystemDefaultDevice()?.name ?? "unavailable"
    }

    /// The iOS build string, e.g. "Version 16.7.16 (Build 20H401)".
    private static var operatingSystemBuild: String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }

    private static var appBundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "unknown"
    }

    /// Issue #1 asks testers to redact personal data: the export is plain text
    /// with model/OS/GPU facts and settings only (the device model identifier is
    /// not a unit serial number or UDID).
    private static let privacyExplanation = "no Apple ID, Apple ID password, UDID, serial number, vendor identifier or customised device name is included; device_identifier is a model code (e.g. iPhone10,3), not a unit serial"

    /// The exported log's first line carries UIDevice.name, which a player may
    /// have personalised. Replace it unless it is just the generic model name.
    static func redactedForSharing(_ text: String) -> String {
        let device = UIDevice.current
        let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 3, name != device.model else { return text }
        return text.replacingOccurrences(of: name, with: "<device name>")
    }

    /// The report header: the current state facts, before the session logs.
    private static func reportHeader(model: ROMSession, settings: AppSettings) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        // The bundle version is numeric for Apple; this key carries the package
        // label (0.1.4-beta2, 0.1.4, ...) so an exported log identifies the exact
        // build the tester installed.
        let packageVersion = info["ThreeDS2ApplePackageVersion"] as? String ?? "-"
        let device = UIDevice.current
        let screen = UIScreen.main
        let timing = model.frameStats.timing
        let stutter = model.frameStats.stutter
        // Read the cache directory at export time with the same function the
        // AppLog lines use: the session snapshot only changes on a load or a
        // zk_destroy, so a report exported from a fresh app session used to say
        // `unknown`/`cold` while the app log named the directory and its files.
        let cache = PipelineCacheStats.read()
        let cacheAtLoad = model.pipelineCacheAtLoad
        let pauses = model.framePauseStats
        let aot = model.aotDiagnostics
        // DLC (0.4.1): the installed files, the state the app read from each
        // file, the runtime's report for the current load and any launch-path
        // warning. DLC is data-only, so nothing here is part of the AOT proof.
        let dlcFiles = model.currentGame?.dlcFiles ?? []
        let dlcUsable = dlcFiles.filter { $0.isUsable }.count
        let dlcFilesText = dlcFiles.isEmpty
            ? "none"
            : dlcFiles.map { file in
                let identity = file.titleIDText ?? "unknown"
                let state = file.problems.isEmpty ? "usable" : "problem"
                return "\(file.fileName)(\(identity),\(state))"
            }.joined(separator: ",")
        let dlcRuntimeText = model.dlcLoadReport?.raw ?? "no load in this session"
        let dlcWarningText = model.dlcLaunchWarning ?? "none"
        let aotPercentText = aot.aotPercent.map { String(format: "%.2f", $0) } ?? "-"
        let interpretedPercentText = aot.interpretedPercent.map { String(format: "%.2f", $0) } ?? "-"
        let fallbacksText = aot.instructionFallbacks.map(String.init) ?? "-"
        // Round-2 split layouts: each direction has its own choice. The old
        // screen_layout field keeps reporting the current direction's
        // arrangement (or the readback choice) for existing readers.
        let layoutIsLandscape = GameViewDeviceMetrics.currentLayoutOrientation == .landscape
        let activeLayoutValue = settings.screenLayoutRawValue(isLandscape: layoutIsLandscape)
        // A custom layout's GPU path can still fall back to readback at runtime
        // (presenter unavailable); report that too, not just the rotation fallback.
        let customActive = settings.usesCustomLayout(
            for: layoutIsLandscape ? .landscape : .portrait
        )
        let presenterFallback = customActive && model.isRuntimeActive
            && !model.displayPath.usesMetalLayer
        let layoutUsesReadback = settings.usesReadbackPresentation(isLandscape: layoutIsLandscape)
            || presenterFallback
        let screenLayoutText = layoutUsesReadback
            ? "readback-\(activeLayoutValue)"
            : model.screenLayout.rawValue
        // Round-4 in-game virtual-control options (global, not per direction).
        let hiddenForDiagnostics = layoutIsLandscape
            ? settings.hiddenControlItemsLandscape
            : settings.hiddenControlItemsPortrait
        let hiddenControlsText = hiddenForDiagnostics.isEmpty
            ? "none"
            : hiddenForDiagnostics.map(\.rawValue).sorted().joined(separator: ",")
        let hiddenPortraitText = settings.hiddenControlItemsPortrait.map(\.rawValue).sorted().joined(separator: ",")
        let hiddenLandscapeText = settings.hiddenControlItemsLandscape.map(\.rawValue).sorted().joined(separator: ",")
        let controlSizeScalesText = settings.controlSizeScales.isEmpty
            ? "-"
            : settings.controlSizeScales
                .sorted { $0.key < $1.key }
                .map { "\($0.key):\(String(format: "%.2f", $0.value))" }
                .joined(separator: ",")
        // Frame budget of a 60 Hz presentation, and each measured phase as a
        // share of the whole render work item. A single glance at the report
        // then says whether the frame is CPU-bound (run), presentation-bound
        // (present/read) or stalled on a pipeline compile (the max columns).
        let frameBudgetMs = 1000.0 / 60.0
        let renderTotalAvg = timing.renderTotal.average
        func share(_ milliseconds: Double) -> String {
            guard renderTotalAvg > 0 else { return "-" }
            return String(format: "%.1f", min(100, max(0, milliseconds / renderTotalAvg * 100)))
        }
        let screenReadAvg = timing.topScreenRead.average + timing.bottomScreenRead.average
        let budgetUsedText = renderTotalAvg > 0
            ? String(format: "%.1f", renderTotalAvg / frameBudgetMs * 100)
            : "-"
        // 0.2.2 experimental renderer optimisations: the switches App.init wrote
        // into this process's environment (a Settings change applies on the
        // next launch) and whether the running path can use them at all.
        let advancedPairs = AdvancedGraphics.appliedEnvironment
        let advancedText = advancedPairs.isEmpty ? "none" : advancedPairs.joined(separator: ",")
        let advancedHardware = MetalBackend.isMoltenVKEmbedded
            && (!model.isRuntimeLoaded || model.displayPath.usesMetalLayer)
        let advancedEffective = (!advancedPairs.isEmpty && advancedHardware) ? "1" : "0"
        let advancedNote: String
        if advancedPairs.isEmpty {
            advancedNote = "all six are off"
        } else if advancedHardware {
            advancedNote = "effective: the hardware Vulkan/MoltenVK path runs"
        } else if !MetalBackend.isMoltenVKEmbedded {
            advancedNote = "inert: MoltenVK is not embedded in this app, the software PICA200 renderer never reads the switches"
        } else {
            advancedNote = "inert: this game load fell back to the software renderer"
        }
        let header = """
        3ds2apple diagnostics
        date=\(Date())
        app=\(version) (\(build))
        package_version=\(packageVersion)
        device=\(device.model) · \(device.systemName) \(device.systemVersion)
        device_identifier=\(deviceModelIdentifier)
        device_model_code=\(deviceModelCode)
        ios_build=\(operatingSystemBuild)
        gpu_name=\(gpuName)
        app_bundle=\(appBundleIdentifier)
        diagnostics_privacy=\(privacyExplanation)
        diagnostics_how_to_report=attach this .txt to the GitHub issue, or paste Settings -> Debug -> Copy diagnostics summary; never attach ROMs, keys, BIOS, generated C, game-art screenshots/recordings or signed IPAs/packs
        screen=\(Int(screen.bounds.width * screen.scale))x\(Int(screen.bounds.height * screen.scale)) @\(screen.scale)x
        phase=\(phaseDescription(model.phase))
        game=\(model.currentGame.map { "\($0.title) (\($0.titleID))" } ?? "none")
        single_game_build=\(GameCatalog.bundled.autoLaunch ? 1 : 0)
        single_game_build_definition=1 when the bundled GameCatalog.json asks for autoLaunch (a single-game IPA export): ContentView shows the launch/error screen instead of the home page, the game is started automatically and the in-game menu omits Per-Application Settings and Close game. 0 for a normal multi-game shell
        auto_launch=\(AutoLaunch.diagnosticsLine)
        auto_launch_definition=the optional "autoLaunch" flag in the bundle GameCatalog.json marks a single-game IPA: single_game_build=1, the app starts its one game after the Documents scan and the ROM SHA-256 check and there is no home page (a failed game-data check or AOT gate stays on the single-game launch/error screen and this line says why). A normal multi-game shell has single_game_build=0 and keeps its home page, where auto_launch is "not requested"
        cheats_file=\(CheatManager.diagnosticsLine(titleID: model.currentGame?.titleID))
        cheats_runtime=\(CheatRuntime.shared.snapshot.diagnosticsLine)
        dlc_files=\(dlcFiles.count)
        dlc_files_usable=\(dlcUsable)
        dlc_files_detail=\(dlcFilesText)
        dlc_launch_warning=\(dlcWarningText)
        dlc_runtime=\(dlcRuntimeText != "" ? dlcRuntimeText : "empty")
        dlc_definition=decrypted DLC CIAs pushed into Documents/Games/<TITLEID>/dlc/ and handed to the runtime with zk_set_dlc_paths() before the load; zk_dlc_status() reports what attached and what the runtime left out. DLC is data-only (read through the emulated RomFS, never executed), so it does not change the AOT-only path; a refused file never fails the load and the base game runs without it.
        cheats_definition=cheat codes are the player's own Citra/Azahar text file at Documents/Cheats/<TITLEID>.txt, loaded through zk_cheats_load() at game start; the file is the authority (no code database ships in the app). cheats_file is the file on disk (entries, enabled, lines the runtime keeps but does not run), cheats_runtime is the loaded runtime list (loaded/enabled counts), both absent when no game is loaded. cheats_runtime is published by the game load and by an in-game toggle, which also calls zk_cheats_save()
        paused=\(model.isPaused ? 1 : 0)
        background_suspended=\(model.isBackgroundSuspended ? 1 : 0)
        background_snapshot=\(model.backgroundSnapshotDiagnostics)
        memory_warnings=\(AppMemoryPressure.shared.count)
        aot=\(model.aotStatus.label)
        aot_diagnostics=\(model.aotDiagnostics.label)
        aot_linked_code=\(model.aotDiagnostics.linkedCode ? 1 : 0)
        aot_recompiled=\(model.aotDiagnostics.recompiled ? 1 : 0)
        aot_recompiled_status=\(model.aotDiagnostics.status.isEmpty ? "-" : model.aotDiagnostics.status)
        aot_percent=\(aotPercentText)
        aot_interpreted_percent=\(interpretedPercentText)
        aot_fallbacks=\(fallbacksText)
        aot_pack=\(model.aotDiagnostics.packPath.isEmpty ? "none" : model.aotDiagnostics.packPath)
        metal_moltenvk_embedded=\(MetalBackend.isMoltenVKEmbedded ? 1 : 0)
        metal_hud_enabled=\(model.isSystemMetalHUDEnabled ? 1 : 0)
        renderer_software=\(model.displayPath == .metalDirect ? 0 : 1)
        graphics_advanced=\(advancedText)
        graphics_advanced_effective=\(advancedEffective)
        graphics_advanced_definition=the six experimental Settings -> Graphics renderer optimisations (ZAKURO_SAFE_SKIPS, ZAKURO_DEDUPE_CAPTURE, ZAKURO_MERGE_PASSES, ZAKURO_FAST_CLEARS, ZAKURO_SORT_OPAQUE, ZAKURO_FAST_BARRIERS) are read once by the Vulkan/MoltenVK renderer while it builds the device: App.init writes the enabled ones before the first game load and a Settings change applies on the next app launch. \(advancedNote)
        display=\(model.displayPath.label)
        hardware=\(model.hardwareStatus)
        loop=\(model.frameLoopLabel)
        frame_cap=\(model.frameRateCapValue)
        screen_layout=\(screenLayoutText)
        landscape_layout=\(settings.landscapeScreenLayout.rawValue)
        portrait_layout=\(settings.portraitScreenLayout.rawValue)
        screen_rotation=\(model.screenRotation.rawValue)
        screen_aspect=\(settings.screenAspect.rawValue)
        integer_scale=\(settings.integerScale ? 1 : 0)
        render_resolution=\(settings.renderResolution.rawValue)
        render_scale=\(settings.effectiveRenderScale(isLandscape: layoutIsLandscape))x
        render_scale_applies=pause_boundary
        region=\(settings.region.code) region_value=\(settings.region.rawValue)
        country=\(settings.countryCode) country_name=\(settings.country?.isoCode ?? "-")
        console_language=\(settings.consoleLanguage.rawValue)
        system_clock=\(settings.clockType.rawValue) system_clock_millis=\(settings.simulatedClockMillis)
        birthday=\(settings.birthdayMonth)/\(settings.birthdayDay)
        texture_sampling=\(settings.textureSampling.rawValue)
        disable_right_eye=\(settings.disableRightEye ? 1 : 0)
        \(SharedFontSupport.diagnosticsLine())
        shared_font_block=\(ConsoleFontFileStore.diagnosticsLine(enabled: ConsoleFontFileStore.status(documents: StorageInspector.documentsURL).isValid, documents: StorageInspector.documentsURL))
        small_screen_position=\(settings.smallScreenPosition.rawValue)
        new3ds_mode=\(settings.new3DSMode ? 1 : 0)
        username=\(settings.systemSettingsSnapshot.username)
        mac_address=\(settings.systemSettingsSnapshot.macAddress)
        console_id=\(SystemSettingsBridge.consoleIDText())
        play_coins=\(settings.systemSettingsSnapshot.playCoins)
        steps_per_hour=\(settings.systemSettingsSnapshot.stepsPerHour)
        amiibo=\(model.amiiboFileName ?? "none")
        live_camera=\(model.cameraCaptureNote ?? "off/ready")
        camera_inner_source=\(settings.cameraSettings[.inner].source.rawValue) camera_outer_left_source=\(settings.cameraSettings[.outerLeft].source.rawValue) camera_outer_right_source=\(settings.cameraSettings[.outerRight].source.rawValue)
        camera_inner=\(settings.cameraSettings[.inner].source.rawValue)/\(settings.cameraSettings[.inner].flip.rawValue)
        camera_outer_left=\(settings.cameraSettings[.outerLeft].source.rawValue)/\(settings.cameraSettings[.outerLeft].flip.rawValue)
        camera_outer_right=\(settings.cameraSettings[.outerRight].source.rawValue)/\(settings.cameraSettings[.outerRight].flip.rawValue)
        log_capture=\(settings.logCapture ? 1 : 0)
        log_categories=\(settings.enabledLogCategories.map(\.rawValue).sorted().joined(separator: ","))
        presented_native_pixels=\(nativePixelSizeDescription(settings: settings))
        presented_drawable_pixels=\(drawablePixelSizeDescription(model: model, settings: settings))
        presented_drawable_layer_pixels=\(drawableLayerPixelSizeDescription(model: model))
        presented_drawable_size_corrections=\(model.presentedDrawableSizeCorrections)
        presented_drawable_definition=presented_drawable_pixels is the drawable size the app asked the presenter for; presented_drawable_layer_pixels is the CAMetalLayer.drawableSize read back at export time and must equal it (a different value means Core Animation rewrote the drawable, the issue #2 drawable-size bug). presented_drawable_size_corrections counts how often the layer's drawableSize had to be re-asserted since launch (expected 0 with the container sizing).
        screen_direction=\(settings.screenDirection.rawValue)
        rotate_screen_clockwise=\(settings.rotateScreenClockwise ? 1 : 0)
        fps=\(String(format: "%.1f", model.frameStats.fps))
        frames=\(model.frameStats.frames)
        speed=\(String(format: "%.1f%%", model.frameStats.fps / 60.0 * 100))
        last_result=\(model.frameStats.lastResult)
        audio=\(model.audioState.label)
        audio_volume=\(String(format: "%.2f", settings.audioVolume))
        audio_muted=\(settings.audioMuted ? 1 : 0)
        audio_buffer_ms=\(String(format: "%.1f", settings.audioBuffer.duration * 1000))
        touch_controls=\(settings.showTouchControls ? 1 : 0)
        controls_opacity=\(String(format: "%.2f", settings.controlsOpacity))
        haptics=\(settings.haptics ? 1 : 0)
        screen_layout_readback=\(layoutUsesReadback ? 1 : 0)
        custom_screen_layout=\(settings.usesCustomLayout(for: .landscape) || settings.usesCustomLayout(for: .portrait) ? 1 : 0)
        virtual_controls_hidden=\(hiddenControlsText)
        virtual_controls_hidden_portrait=\(hiddenPortraitText.isEmpty ? "none" : hiddenPortraitText)
        virtual_controls_hidden_landscape=\(hiddenLandscapeText.isEmpty ? "none" : hiddenLandscapeText)
        control_size_scales=\(controlSizeScalesText)
        control_layout_mode=\(settings.controlLayoutMode.rawValue)
        control_layout_portrait_version=\(settings.storedControlLayout(for: .portrait).version)
        control_layout_landscape_version=\(settings.storedControlLayout(for: .landscape).version)
        \(ControllerSkins.shared.diagnosticsLines(settings: settings))
        playback_speed=\(settings.playbackSpeed.rawValue)
        playback_speed_effective=\(model.effectivePlaybackSpeed)
        playback_speed_auto_reduced=\(model.playbackSpeedAutoReduced ? 1 : 0)
        fps_counter=\(settings.performanceOverlayEnabled ? 1 : 0)
        fps_counter_definition=1 when the performance overlay master switch is on. The overlay replaced the old FPS pill and is OFF by default since 0.2.2-beta3, with only the frame-rate line enabled; the legacy "UI.showFPS" key mirrors the master switch. The per-line switches are the ShowFPS/ShowFrameTime/ShowSpeed/ShowProcessMemory/ShowAvailableMemory defaults and the overlay itself is drawn by GameView
        warmup_enabled=0
        warmup_note=removed-in-0.1.1 (the optional first-load graphics warm-up was removed; pipeline-cache persistence is unchanged)
        system_metal_hud=\(settings.systemMetalHUD ? 1 : 0)
        system_metal_hud_build_enabled=\(model.buildEnablesSystemMetalHUD ? 1 : 0)
        system_metal_hud_env=\(MetalHUD.isEnvironmentEnabled ? 1 : 0)
        system_metal_hud_plist=\(MetalHUD.buildGateEnabled ? 1 : 0)
        \(L10n.diagnosticsLine)
        controller=\(model.controllerName ?? "none")
        pipeline_cache_dir=\(cache.directoryPath.isEmpty ? "unknown" : cache.directoryPath)
        pipeline_cache_dir_state=\(cache.directoryState)
        pipeline_cache=\(cache.summary)
        pipeline_cache_files=\(cache.fileCount)
        pipeline_cache_bytes=\(cache.byteCount)
        pipeline_cache_at_load=\(cacheAtLoad.directoryPath.isEmpty ? "unknown (no load in this session)" : cacheAtLoad.summary)
        pipeline_cache_at_load_files=\(cacheAtLoad.fileCount)
        pipeline_cache_at_load_bytes=\(cacheAtLoad.byteCount)
        frame_pause_count=\(pauses.count)
        frame_pause_ms_total=\(String(format: "%.1f", pauses.totalMilliseconds))
        frame_pause_ms_last=\(String(format: "%.1f", pauses.lastMilliseconds))
        frame_pause_definition=paused wall time (software keyboard, in-game menu, save states, scene transitions, background) is excluded from fps, stutter and start-to-start timing; a pause stops or restarts the loop instead of counting as a frame
        background_definition=0.1.4: a move to the background pauses the frame loop, the audio engine and the timing windows but keeps the runtime handle, so the return to the active scene continues the same console with its statistics preserved. background_snapshot is the recovery snapshot written on the way out; it is only used after a cold launch (the process was jettisoned) and is discarded when the running session returns to the foreground. memory_warnings counts the system's low-memory warnings during this app run
        timing_ms_total=\(String(format: "%.2f/%.2f/%.2f", timing.renderTotal.average, timing.renderTotal.maximum, timing.renderTotal.last))
        timing_ms_run=\(String(format: "%.2f/%.2f/%.2f", timing.runFrame.average, timing.runFrame.maximum, timing.runFrame.last))
        timing_ms_run_gpu=\(String(format: "%.2f/%.2f/%.2f", timing.runGPU.average, timing.runGPU.maximum, timing.runGPU.last))
        timing_ms_run_cpu=\(String(format: "%.2f/%.2f/%.2f", timing.runCPU.average, timing.runCPU.maximum, timing.runCPU.last))
        timing_ms_frame_other=\(String(format: "%.2f/%.2f/%.2f", timing.frameOther.average, timing.frameOther.maximum, timing.frameOther.last))
        timing_ms_interval=\(String(format: "%.2f/%.2f/%.2f", timing.frameInterval.average, timing.frameInterval.maximum, timing.frameInterval.last))
        timing_ms_present=\(String(format: "%.2f/%.2f/%.2f", timing.present.average, timing.present.maximum, timing.present.last))
        timing_ms_read_top=\(String(format: "%.2f/%.2f/%.2f", timing.topScreenRead.average, timing.topScreenRead.maximum, timing.topScreenRead.last))
        timing_ms_read_bottom=\(String(format: "%.2f/%.2f/%.2f", timing.bottomScreenRead.average, timing.bottomScreenRead.maximum, timing.bottomScreenRead.last))
        timing_ms_cgimage=\(String(format: "%.2f/%.2f/%.2f", timing.cgImage.average, timing.cgImage.maximum, timing.cgImage.last))
        timing_ms_audio=\(String(format: "%.2f/%.2f/%.2f", timing.audioPump.average, timing.audioPump.maximum, timing.audioPump.last))
        timing_share_run_pct=\(share(timing.runFrame.average))
        timing_share_run_gpu_pct=\(share(timing.runGPU.average))
        timing_share_run_cpu_pct=\(share(timing.runCPU.average))
        timing_share_frame_other_pct=\(share(timing.frameOther.average))
        timing_share_present_pct=\(share(timing.present.average))
        timing_share_read_pct=\(share(screenReadAvg))
        timing_share_audio_pct=\(share(timing.audioPump.average))
        frame_budget_ms=\(String(format: "%.2f", frameBudgetMs))
        frame_budget_used_pct=\(budgetUsedText)
        \(stutterLines(stutter))
        perf_log=zk_perf window every 60 frames on stderr (ios/zakuro-ios/README.md)
        metal_moltenvk_env=\(MoltenVKTuning.diagnosticsLine)
        gpu_profile=\(MoltenVKTuning.profile ?? "none")
        gpu_profile_definition=diagnostic builds only (scripts/build-gpu-diagnostic-ipa.sh): baseline measures the GPU's own execution time and changes nothing else; baseline3 adds the third-round report (per-pass GPU time, draws and break reasons, work-operation counts); sort2 adds the relaxed opaque front-to-back sort with its sorted/draw/reason counters; merge adds render-pass merging (a depth-less draw into a depth-buffered pass keeps that pass); capture adds duplicate-capture skipping; mvk adds the MoltenVK performance parameters; renderer adds the 0.1.3 renderer A/B switches (image clears where they can be, a narrower barrier between render passes); combo both. none on a normal build
        gpu_timing_enabled=\(gpuTimingEnabled ? 1 : 0)
        gpu_exec_ms_per_frame=\(gpuExecutionText)
        gpu_exec_definition=real GPU execution time from the renderer's own Vulkan timestamp queries (ZAKURO_GPU_TIMES=1), averaged over the last 60-frame zk_perf window: the number the system Metal HUD shows as GPU time. timing_ms_run_gpu is the host command-walk time instead. A/B: compare this field, timing_ms_interval and a Metal HUD screenshot between profile IPAs in the same scene for the same duration
        gpu_times_line=\(gpuTimesLine)
        """
        return header
    }

    /// The full report: the header above plus the previous and current session
    /// logs, with a personalised device name removed before the file is shared.
    static func report(model: ROMSession, settings: AppSettings) -> String {
        let text = AppLog.shared.exportReport(header: reportHeader(model: model, settings: settings))
        return redactedForSharing(text)
    }

    /// A compact key=value block for pasting into an issue: the facts a
    /// maintainer needs first, without the session logs or the long definition
    /// lines. The full report is still attached as the .txt file.
    static func issueSummary(model: ROMSession, settings: AppSettings) -> String {
        let wantedKeys: Set<String> = [
            "date", "app", "package_version", "app_bundle",
            "device", "device_identifier", "device_model_code", "ios_build",
            "screen", "gpu_name", "metal_moltenvk_embedded", "display", "hardware",
            "phase", "game", "single_game_build", "memory_warnings",
            "aot", "aot_percent", "aot_interpreted_percent", "aot_fallbacks",
            "screen_layout", "render_scale", "touch_controls",
            "fps", "frames", "speed", "last_result"
        ]
        var lines = [
            "3ds2apple diagnostics summary",
            "summary=compact list for a GitHub issue; the attached .txt has the full logs and timing tables"
        ]
        for line in reportHeader(model: model, settings: settings).split(separator: "\n") {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<separator])
            guard wantedKeys.contains(key) || key.hasPrefix("controller_skin") else { continue }
            lines.append(String(line))
        }
        return lines.joined(separator: "\n")
    }

    /// The stutter block of the header: thresholds, counters, per-phase
    /// attribution and the recent spikes (one line each).
    private static func stutterLines(_ stutter: StutterSnapshot) -> String {
        func share(_ phase: StutterPhase) -> String {
            String(format: "%.1f", stutter.share(for: phase))
        }
        var lines = [
            "stutter_definition=a presented frame the work item or a scheduling gap held over 33.3 ms (>100 ms severe); the gap is start-to-start minus the previous frame's work, so one hitch counts once (run-gpu: software GPU command walk / pipeline-compile suspect; run-cpu: emulated CPU/HLE; other: scheduling gap). Paused wall time (frame_pause_count/ms_total) is excluded: a pause stops or restarts the loop instead of counting as a frame.",
            "stutter_count=\(stutter.count)",
            "stutter_per_min=\(String(format: "%.2f", stutter.perMinute))",
            "stutter_severe_count=\(stutter.severeCount)",
            "stutter_worst_ms=\(String(format: "%.2f", stutter.worstMilliseconds))",
            "stutter_top_phase=\(stutter.count > 0 ? stutter.topPhase.label : "-")",
            "stutter_gpu_walk_bound_frames=\(stutter.gpuWalkBoundFrames)",
            "stutter_pipeline_compile_suspects=\(stutter.pipelineCompileSuspects)",
            "stutter_phase_share=run-gpu:\(share(.runGPU)),run-cpu:\(share(.runCPU)),present:\(share(.present)),read:\(share(.read)),cgImage:\(share(.cgImage)),audio:\(share(.audio)),other:\(share(.other))",
            "stutter_events=\(stutter.events.count) recent (t since loop start, interval = start to start, ms = how long the player was held up, work = measured work item, gpu = command walk inside it, phase, presented frame)"
        ]
        for event in stutter.events {
            lines.append(String(
                format: "stutter_event=t=%.3fs interval=%.2f ms=%.2f work=%.2f gpu=%.2f phase=%@ frame=%llu",
                event.atMilliseconds / 1000.0,
                event.intervalMilliseconds,
                event.milliseconds,
                event.workMilliseconds,
                event.gpuBusyMilliseconds,
                event.phase.label,
                event.frame
            ))
        }
        return lines.joined(separator: "\n")
    }

    /// One line for the current session phase (also shown on the home page).
    static func phaseDescription(_ phase: ROMSession.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .starting(let name): return "starting \(name)"
        case .preparing(let name): return "preparing graphics: \(name)"
        case .loaded(let name): return "loaded \(name)"
        case .failed(let message): return "failed: \(message)"
        case .finished(let message): return "finished: \(message)"
        }
    }
}