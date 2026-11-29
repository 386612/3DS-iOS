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

    // MARK: Device

    /// The current device shape. Called from the main thread only (it reads the
    /// key window's safe area to tell edge-to-edge devices from older iPhones).
    var deviceContext: SkinDeviceContext {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        var isEdgeToEdge = false
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first {
            let window = scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
            if let window = window {
                isEdgeToEdge = window.safeAreaInsets.top > 20 || window.safeAreaInsets.bottom > 0
            }
        }
        return SkinDeviceContext(isPad: isPad, isEdgeToEdge: isEdgeToEdge)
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
        return result
    }

    func deleteSkin(identifier: String) throws {
        try store.deleteSkin(identifier: identifier)
        documents.removeValue(forKey: identifier)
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
