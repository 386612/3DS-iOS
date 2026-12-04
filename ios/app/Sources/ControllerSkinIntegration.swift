//
//  ControllerSkinIntegration.swift
//  3ds2apple
//
//  App-level glue between the icon-free ControllerSkin module (models,
//  validation, geometry, ZIP reader and store) and the runtime settings:
//
//  - where the installed skin packages live (Application Support/ControllerSkins,
//    excluded from iCloud backup);
//  - a small cache of decoded info.json documents keyed by their import hash;
//  - the current device context (iPad or iPhone, edge-to-edge or not);
//  - the conversions the runtime needs: a ControlLayoutProfile for the vector
//    controls (P1-A) and a CustomScreenPlacement for the skin's screen
//    rectangles (P1-B, normalised to the whole game-view stage);
//  - the import/delete entry points the Settings page calls.
//
//  GameView/ScreenGeometry integration is done by the Lead: this file only
//  exposes the values, it never touches the renderer.
//

import Combine
import CoreGraphics
import Foundation
import UIKit

/// A read-only preview source for the skin list/detail pages: the layout
/// computed for the requested preview box plus the package directory its
/// assets live in.
struct SkinPreviewSource {
    let layout: SkinLayout
    let packageDirectory: URL
}

// MARK: - Orientation bridge

extension SkinOrientationName {
    init(_ orientation: ControlLayoutOrientation) {
        switch orientation {
        case .portrait: self = .portrait
        case .landscape: self = .landscape
        }
    }
}

extension SkinControlKey {
    /// The runtime control with the same raw value, when there is one.
    var controlElement: ControlElement? {
        ControlElement(rawValue: rawValue)
    }
}

// MARK: - Presentation override

/// The presentation values a skin forces while its artwork is shown (design doc
/// D5/D9): the skin's screen rectangles are fixed, so rotation, screen swapping,
/// aspect and integer scaling must not move the picture away from them. GameView
/// applies these (Lead integration).
struct SkinPresentationOverride: Equatable {
    let rotation: ScreenRotation
    let swapScreens: Bool
    let screenAspect: ScreenAspect
    let integerScale: Bool
}

// MARK: - Selected skin

/// One skin resolved for the running device and direction: the installed
/// package, its decoded document, the chosen representation and the rows the
/// skin draws.
struct SelectedSkin {
    let installed: SkinInstalledSkin
    let info: SkinInfo
    let report: SkinValidationReport
    let selection: SkinDeviceSelection
    let orientation: SkinOrientationName

    /// The controls this skin draws in this direction. Used for the one-time
    /// hidden-row migration when the skin is activated.
    var providedOptionItems: Set<ControlOptionItem> {
        var items = Set<ControlOptionItem>()
        guard let variant = info.variant(device: selection.device, kind: selection.variant),
              let node = variant.orientation(orientation) else {
            return items
        }
        for item in node.items {
            switch item.inputs {
            case .touch:
                continue
            case .directionMap(let map):
                if SkinInputVocabulary.isStandardDpad(map) {
                    items.insert(.dpad)
                } else if let key = SkinInputVocabulary.mappedAnalog(for: SkinItemInputs.orderedDirectionValues(map)) {
                    if let element = key.controlElement {
                        items.insert(ControlOptionItem.item(containing: element))
                    }
                }
            case .list(let names):
                for name in names {
                    guard let key = SkinInputVocabulary.control(for: name),
                          let element = key.controlElement else { continue }
                    items.insert(ControlOptionItem.item(containing: element))
                }
            case .unknown:
                continue
            }
        }
        return items
    }
}

// MARK: - Inbox for "Open in 3ds2apple"

/// A short-lived inbox between the app delegate's open-URL callback and the
/// Settings UI. The document types in Info.plist are added by the Lead; this
/// class only carries the URL so the import sheet can pick it up.
final class SkinImportInbox: ObservableObject {
    static let shared = SkinImportInbox()

    @Published var pendingArchiveURL: URL?

    func enqueue(_ url: URL) {
        pendingArchiveURL = url
    }

    func take() -> URL? {
        let url = pendingArchiveURL
        pendingArchiveURL = nil
        return url
    }
}

// MARK: - ControllerSkins

final class ControllerSkins {
    static let shared = ControllerSkins()

    /// Folder under Application Support that holds the installed packages.
    static let folderName = "ControllerSkins"

    let store: SkinStore

    private struct CachedDocument {
        let infoSHA256: String
        let info: SkinInfo
        let report: SkinValidationReport
    }

    private var documents: [String: CachedDocument] = [:]

    private let fileManager: FileManager

    init(rootDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let root = rootDirectory ?? ControllerSkins.defaultRoot(fileManager: fileManager)
        store = SkinStore(rootDirectory: root, fileManager: fileManager)
        prepareRootDirectory()
    }

    /// Application Support/3ds2apple/ControllerSkins. Documents is the fallback
    /// only if Application Support is unavailable (it never is in the app).
    static func defaultRoot(fileManager: FileManager) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("3ds2apple", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    private func prepareRootDirectory() {
        do {
            try fileManager.createDirectory(at: store.rootDirectory, withIntermediateDirectories: true)
        } catch {
            return
        }
        var directory = store.rootDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
    }

    // MARK: Installed skins

    func installedSkins() -> [SkinInstalledSkin] {
        store.listSkins()
    }

    func installedSkinExists(_ identifier: String?) -> Bool {
        guard let identifier = identifier else { return false }
        return store.skin(identifier: identifier) != nil
    }

    func installedSkin(identifier: String) -> SkinInstalledSkin? {
        store.skin(identifier: identifier)
    }

    func totalBytes() -> UInt64 {
        store.totalInstalledBytes()
    }

    /// The skin's optional button sound: a root sound.caf shared by all buttons
    /// (ManicEMU v1.9.0 schema). nil when the package has none.
    func buttonSoundURL(identifier: String) -> URL? {
        guard let installed = installedSkin(identifier: identifier) else { return nil }
        let url = installed.skinDirectoryURL.appendingPathComponent("sound.caf",
                                                                    isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Whether the installed package ships a button sound (diagnostics/UI hint).
    func hasButtonSound(identifier: String) -> Bool {
        buttonSoundURL(identifier: identifier) != nil
    }

    // MARK: Device

    /// The current device shape. Called from the main thread only (it reads the
    /// key window's safe area to tell edge-to-edge devices from older iPhones).
    var deviceContext: SkinDeviceContext {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        var isEdgeToEdge = false
        var isSplitView = false
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first {
            let window = scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
            if let window = window {
                isEdgeToEdge = window.safeAreaInsets.top > 20 || window.safeAreaInsets.bottom > 0
                // iPad multitasking: the window is smaller than the physical
                // screen (Split View / Slide Over / Stage Manager).
                let screen = scene.screen.bounds
                let bounds = window.bounds
                if isPad {
                    isSplitView = bounds.width < screen.width - 1
                        || bounds.height < screen.height - 1
                }
            }
        }
        return SkinDeviceContext(isPad: isPad,
                                 isEdgeToEdge: isEdgeToEdge,
                                 isSplitView: isSplitView)
    }

    // MARK: Documents

    /// Decodes the installed info.json (cached by import hash) and validates it
    /// against the package's manifest file list.
    func document(for identifier: String) -> (installed: SkinInstalledSkin, info: SkinInfo, report: SkinValidationReport)? {
        guard let installed = store.skin(identifier: identifier) else { return nil }
        let hash = installed.manifest.infoSHA256
        if let cached = documents[identifier], cached.infoSHA256 == hash {
            return (installed, cached.info, cached.report)
        }
        let infoURL = installed.skinDirectoryURL.appendingPathComponent("info.json", isDirectory: false)
        guard let data = try? Data(contentsOf: infoURL),
              let info = try? SkinParser.decodeInfoJSON(data) else {
            return nil
        }
        let packageFiles = Set(installed.manifest.files.map { $0.name })
        let report = SkinValidator.validate(info: info, packageFiles: packageFiles)
        documents[identifier] = CachedDocument(infoSHA256: hash, info: info, report: report)
        return (installed, info, report)
    }

    /// The skin usable right now for a direction: installed, validated, has a
    /// representation for this device and a layout for this orientation.
    func selectedSkin(identifier: String, orientation: ControlLayoutOrientation) -> SelectedSkin? {
        guard let document = document(for: identifier),
              document.report.isUsable,
              let selection = SkinSelection.select(info: document.info, context: deviceContext) else {
            return nil
        }
        let name = SkinOrientationName(orientation)
        guard selection.orientations.contains(name) else { return nil }
        return SelectedSkin(installed: document.installed,
                            info: document.info,
                            report: document.report,
                            selection: selection,
                            orientation: name)
    }

    // MARK: P1-A control layout

    /// The skin geometry as a ControlLayoutProfile. Positions are normalised to
    /// the mappingSize (not the window), which keeps the layout stable on every
    /// device size. Controls the skin does not draw keep the app's shipped
    /// fill-in placements, exactly like the hand-derived 0.2.1 defaults.
    func controlLayout(identifier: String, orientation: ControlLayoutOrientation) -> ControlLayoutProfile? {
        guard let selected = selectedSkin(identifier: identifier, orientation: orientation),
              let variant = selected.info.variant(device: selected.selection.device,
                                                  kind: selected.selection.variant),
              let node = variant.orientation(selected.orientation),
              let mapping = node.mappingSize,
              mapping.isValidMapping else {
            return nil
        }
        guard let layout = SkinGeometry.layout(info: selected.info,
                                               selection: selected.selection,
                                               orientation: selected.orientation,
                                               container: mapping.cgSize) else {
            return nil
        }
        var placements = ControlLayoutProfile.defaultPlacements(for: orientation)
        for placement in layout.controlPlacements {
            placements[placement.key.rawValue] = ControlPlacement(x: placement.centerX,
                                                                  y: placement.centerY,
                                                                  size: placement.size,
                                                                  opacity: placement.opacity)
        }
        return ControlLayoutProfile(placements: placements)
    }

    // MARK: Settings previews (0.3.4)

    /// The plan for one list/detail thumbnail: which representation and
    /// artwork file to render, and at what size. Pure apart from the device
    /// context (UIKit reads the key window's safe area; callers are on the
    /// main thread, like the rest of this class).
    func thumbnailPlan(identifier: String,
                       preferredOrientation: ControlLayoutOrientation,
                       box: CGSize,
                       assetSizeClass: SkinAssetSizeClass = .large) -> SkinThumbnailPlan? {
        guard let document = document(for: identifier) else { return nil }
        let packageFiles = Set(document.installed.manifest.files.map { $0.name })
        return SkinThumbnailPlanner.plan(info: document.info,
                                         deviceContext: deviceContext,
                                         preferredOrientation: SkinOrientationName(preferredOrientation),
                                         packageFiles: packageFiles,
                                         box: box,
                                         assetSizeClass: assetSizeClass)
    }

    /// Renders (or returns the cached) thumbnail bitmap for one skin. The
    /// bitmap comes from the skin's background artwork through
    /// SkinAssetRenderer (its own NSCache, background render queue, pixel caps
    /// and memory-warning purge). Returns nil for a missing/corrupt package or
    /// a skin without artwork, so the row shows its placeholder icon.
    func thumbnailImage(identifier: String,
                        preferredOrientation: ControlLayoutOrientation,
                        box: CGSize,
                        displayScale: CGFloat) async -> UIImage? {
        guard displayScale > 0,
              let plan = thumbnailPlan(identifier: identifier,
                                       preferredOrientation: preferredOrientation,
                                       box: box),
              let assetName = plan.assetName,
              let installed = installedSkin(identifier: identifier) else {
            return nil
        }
        return await SkinAssetRenderer.shared.image(named: assetName,
                                                    in: installed.skinDirectoryURL,
                                                    pointSize: plan.pointSize,
                                                    displayScale: displayScale,
                                                    role: .background)
    }

    /// The orientation a thumbnail/preview should show: portrait when the skin
    /// has it, otherwise landscape.
    func previewOrientation(identifier: String) -> ControlLayoutOrientation? {
        guard let plan = thumbnailPlan(identifier: identifier,
                                       preferredOrientation: .portrait,
                                       box: CGSize(width: 72, height: 128)) else {
            return nil
        }
        return plan.orientation == .landscape ? .landscape : .portrait
    }

    /// The layout plus package directory for the detail page's large preview.
    /// The caller passes the exact stage size it will draw the preview in.
    func previewSource(identifier: String,
                       orientation: ControlLayoutOrientation,
                       stage: CGSize) -> SkinPreviewSource? {
        guard stage.width >= 1, stage.height >= 1,
              let installed = installedSkin(identifier: identifier),
              let layout = previewLayout(identifier: identifier,
                                         orientation: orientation,
                                         stage: stage) else {
            return nil
        }
        return SkinPreviewSource(layout: layout, packageDirectory: installed.skinDirectoryURL)
    }

    /// Like artworkLayout, but for a skin the current device cannot use (an
    /// iPhone-only skin on an iPad) it falls back to the representation the
    /// thumbnail plan picked, so the detail preview still shows its artwork.
    /// In-game artwork always uses artworkLayout and never falls back.
    private func previewLayout(identifier: String,
                               orientation: ControlLayoutOrientation,
                               stage: CGSize) -> SkinLayout? {
        if let layout = artworkLayout(identifier: identifier,
                                      orientation: orientation,
                                      stage: stage) {
            return layout
        }
        guard let document = document(for: identifier),
              let plan = thumbnailPlan(identifier: identifier,
                                       preferredOrientation: orientation,
                                       box: CGSize(width: 72, height: 128)) else {
            return nil
        }
        let selection = SkinDeviceSelection(device: plan.device,
                                            variant: plan.variant,
                                            orientations: [plan.orientation])
        return SkinGeometry.layout(info: document.info,
                                   selection: selection,
                                   orientation: plan.orientation,
                                   container: stage,
                                   options: SkinGeometryOptions())
    }

    // MARK: P1-B art and screen layout

    /// The skin layout at a given game-view stage size: skinFrame, item frames,
    /// background asset and screen rectangles. The renderer uses this; the Lead
    /// wires it into GameView.
    func artworkLayout(identifier: String,
                       orientation: ControlLayoutOrientation,
                       stage: CGSize,
                       assetSizeClass: SkinAssetSizeClass = .large) -> SkinLayout? {
        guard stage.width > 0, stage.height > 0,
              let selected = selectedSkin(identifier: identifier, orientation: orientation) else {
            return nil
        }
        var options = SkinGeometryOptions()
        options.assetSizeClass = assetSizeClass
        return SkinGeometry.layout(info: selected.info,
                                   selection: selected.selection,
                                   orientation: selected.orientation,
                                   container: stage,
                                   options: options)
    }

    /// The skin's two screens as the custom screen placement the GPU presenter
    /// and the readback path consume, normalised to the whole game-view stage
    /// (the skin art mode uses the full screen, see the design doc section
    /// 6.7.5). nil when the skin artwork mode cannot supply both screens.
    /// Whether the skin supplies both console screen rectangles for a
    /// direction. The artwork mode's screen takeover needs them; a skin that
    /// only draws controls keeps the user's screen layout (validation reports
    /// the missing screens as a warning).
    func hasScreenLayout(identifier: String, orientation: ControlLayoutOrientation) -> Bool {
        guard let selected = selectedSkin(identifier: identifier, orientation: orientation),
              let variant = selected.info.variant(device: selected.selection.device,
                                                  kind: selected.selection.variant),
              let node = variant.orientation(selected.orientation) else { return false }
        return (node.screens?.count ?? 0) >= 2
    }

    func screenPlacement(identifier: String,
                         orientation: ControlLayoutOrientation,
                         stage: CGSize) -> CustomScreenPlacement? {
        guard let layout = artworkLayout(identifier: identifier, orientation: orientation, stage: stage),
              let screens = layout.screens else {
            return nil
        }
        let top = ScreenRect(x: screens.normalizedTop.x,
                             y: screens.normalizedTop.y,
                             width: screens.normalizedTop.width,
                             height: screens.normalizedTop.height).clamped()
        let bottom = ScreenRect(x: screens.normalizedBottom.x,
                                y: screens.normalizedBottom.y,
                                width: screens.normalizedBottom.width,
                                height: screens.normalizedBottom.height).clamped()
        return CustomScreenPlacement(top: top,
                                     bottom: bottom,
                                     showsTop: true,
                                     showsBottom: true,
                                     keepsNativeAspect: false)
    }

    // MARK: Import / delete / verify

    @discardableResult
    func importSkin(from url: URL, appVersion: String) throws -> SkinImportResult {
        let result = try store.importSkin(from: url,
                                          sourceFileName: url.lastPathComponent,
                                          appVersion: appVersion)
        documents.removeValue(forKey: result.installed.identifier)
        // The renderer cache is keyed by file path and pixel size; a replaced
        // package has the same paths, so drop its decoded artwork (rare
        // settings-only action; the in-game layer re-renders on the next load).
        SkinAssetRenderer.shared.clearCache()
        return result
    }

    func deleteSkin(identifier: String) throws {
        try store.deleteSkin(identifier: identifier)
        documents.removeValue(forKey: identifier)
        SkinAssetRenderer.shared.clearCache()
    }

    func verify(identifier: String) throws -> SkinVerifyReport {
        try store.verify(identifier: identifier)
    }

    func invalidateCaches() {
        documents.removeAll()
    }

    // MARK: Diagnostics

    /// The skin block of the diagnostics report (names, identifiers, sizes and
    /// the selected direction only; no artwork data).
    func diagnosticsLines(settings: AppSettings) -> String {
        var lines: [String] = []
        lines.append("controller_skin_portrait=" + (settings.skinPortraitIdentifier ?? "none"))
        lines.append("controller_skin_landscape=" + (settings.skinLandscapeIdentifier ?? "none"))
        lines.append("controller_skin_artwork=" + (settings.skinArtworkEnabled ? "1" : "0"))
        let installed = installedSkins()
        lines.append("controller_skins_installed=" + String(installed.count))
        lines.append("controller_skins_bytes=" + String(totalBytes()))
        // 0.5.1 beta3: the skin screen-rectangle report. The two normalised
        // rectangles the presenter and the artwork mask share, with the stage
        // they were computed against, so a device report can tell whether a
        // skin's screen holes and the game picture disagree.
        let metrics = GameViewDeviceMetrics.current()
        for orientation in ControlLayoutOrientation.allCases {
            let name = orientation.rawValue
            guard let identifier = settings.storedSkinIdentifier(for: orientation),
                  let placement = screenPlacement(identifier: identifier,
                                                  orientation: orientation,
                                                  stage: metrics.screenPointSize(for: orientation)) else {
                lines.append("controller_skin_screens_" + name + "=none")
                continue
            }
            let stage = metrics.screenPointSize(for: orientation)
            let text = String(
                format: "stage %.0fx%.0f top %.3f,%.3f %.3fx%.3f bottom %.3f,%.3f %.3fx%.3f",
                Double(stage.width), Double(stage.height),
                placement.top.x, placement.top.y, placement.top.width, placement.top.height,
                placement.bottom.x, placement.bottom.y, placement.bottom.width, placement.bottom.height
            )
            lines.append("controller_skin_screens_" + name + "=" + text)
            lines.append("controller_skin_artwork_active_" + name + "="
                         + (settings.isSkinArtworkActive(for: orientation) ? "1" : "0"))
        }
        for skin in installed {
            let orientations = skin.manifest.variants.keys.sorted().map {
                $0 + ":" + (skin.manifest.variants[$0] ?? []).joined(separator: "/")
            }.joined(separator: ",")
            lines.append("controller_skin=" + skin.identifier
                         + " name=" + skin.name
                         + " bytes=" + String(skin.manifest.totalBytes)
                         + " variants=" + (orientations.isEmpty ? "none" : orientations))
        }
        return lines.joined(separator: "\n")
    }

    /// App version recorded in a new manifest.
    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
    }
}
