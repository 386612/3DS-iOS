//
//  SkinThumbnailPlanner.swift
//  3ds2apple
//
//  Pure planning for the controller-skin list/detail previews (0.3.4 M1-3):
//  which installed skin representation, orientation and artwork file a
//  thumbnail should render, and how large the artwork is drawn inside the
//  requested thumbnail box.
//
//  The plan is artwork-free: it only chooses names and sizes, so it can be
//  unit tested on macOS without UIKit/PDFKit. ControllerSkinIntegration runs
//  the plan through SkinAssetRenderer (NSCache, background queue); the SwiftUI
//  row only shows the result or a placeholder icon.
//
//  Rule (0.3.4 task): prefer the background asset (edgeToEdge portrait, else
//  landscape); if the package has no usable background fall back to its first
//  PNG, and finally to a placeholder.
//

import CoreGraphics
import Foundation

/// What a skin thumbnail should render and how big it is.
public struct SkinThumbnailPlan: Equatable {
    /// The orientation whose artwork is shown (the preferred one when the skin
    /// has it, otherwise the other one).
    public let orientation: SkinOrientationName
    /// The representation the artwork comes from (may be a device the current
    /// hardware is not, for a skin that is only available on the other family;
    /// the UI still shows its artwork with a badge).
    public let device: SkinDeviceKind
    public let variant: SkinVariantKind
    /// The artwork file inside the package, or nil when only a placeholder can
    /// be drawn.
    public let assetName: String?
    /// The orientation's mappingSize (the artwork's point aspect ratio).
    public let mappingSize: CGSize
    /// The artwork size to render inside the thumbnail box, in points, keeping
    /// the mapping aspect ratio. Always at least 1x1.
    public let pointSize: CGSize

    public var hasArtwork: Bool { assetName != nil }

    public init(orientation: SkinOrientationName,
                device: SkinDeviceKind,
                variant: SkinVariantKind,
                assetName: String?,
                mappingSize: CGSize,
                pointSize: CGSize) {
        self.orientation = orientation
        self.device = device
        self.variant = variant
        self.assetName = assetName
        self.mappingSize = mappingSize
        self.pointSize = pointSize
    }
}

public enum SkinThumbnailPlanner {
    /// Resolves a thumbnail plan.
    ///
    /// - Parameters:
    ///   - info: the decoded info.json of an installed skin.
    ///   - deviceContext: the current device (iPhone/iPad, edge-to-edge or not).
    ///   - preferredOrientation: portrait for list/detail previews; the plan
    ///     falls back to the skin's other orientation when it has no portrait.
    ///   - packageFiles: the installed package's flat file names (manifest);
    ///     an asset name that is not in the package is not used.
    ///   - box: the thumbnail box in points.
    ///   - assetSizeClass: the PNG size class to prefer when a skin has no
    ///     resizable PDF background.
    public static func plan(info: SkinInfo,
                            deviceContext: SkinDeviceContext,
                            preferredOrientation: SkinOrientationName,
                            packageFiles: Set<String>,
                            box: CGSize,
                            assetSizeClass: SkinAssetSizeClass = .large) -> SkinThumbnailPlan? {
        guard box.width.isFinite, box.height.isFinite, box.width >= 1, box.height >= 1 else {
            return nil
        }

        // The current device first; when the skin has no representation for it
        // (for example an iPhone-only skin on an iPad) fall back to the first
        // representation the package does have, so the row still previews the
        // artwork the user is about to install.
        let selections = candidateSelections(info: info, context: deviceContext)
        for selection in selections {
            guard let plan = plan(info: info,
                                  selection: selection,
                                  preferredOrientation: preferredOrientation,
                                  packageFiles: packageFiles,
                                  box: box,
                                  assetSizeClass: assetSizeClass) else {
                continue
            }
            return plan
        }
        return nil
    }

    // MARK: Selection candidates

    private static func candidateSelections(info: SkinInfo,
                                            context: SkinDeviceContext) -> [SkinDeviceSelection] {
        var candidates: [SkinDeviceSelection] = []
        if let selection = SkinSelection.select(info: info, context: context) {
            candidates.append(selection)
        }
        // Fallbacks for previews only: the UI badges say the skin is not
        // available on this device, but the thumbnail can still show its art.
        let fallbackContexts = [
            SkinDeviceContext(isPad: false, isEdgeToEdge: true),
            SkinDeviceContext(isPad: false, isEdgeToEdge: false),
            SkinDeviceContext(isPad: true, isEdgeToEdge: false)
        ]
        for fallback in fallbackContexts {
            guard let selection = SkinSelection.select(info: info, context: fallback) else { continue }
            if candidates.contains(where: { $0.device == selection.device && $0.variant == selection.variant }) {
                continue
            }
            candidates.append(selection)
        }
        return candidates
    }

    private static func plan(info: SkinInfo,
                             selection: SkinDeviceSelection,
                             preferredOrientation: SkinOrientationName,
                             packageFiles: Set<String>,
                             box: CGSize,
                             assetSizeClass: SkinAssetSizeClass) -> SkinThumbnailPlan? {
        guard let variant = info.variant(device: selection.device, kind: selection.variant) else {
            return nil
        }
        let orientation: SkinOrientationName
        if selection.orientations.contains(preferredOrientation) {
            orientation = preferredOrientation
        } else if let first = selection.orientations.first {
            orientation = first
        } else {
            return nil
        }
        guard let node = variant.orientation(orientation),
              let mapping = node.mappingSize,
              mapping.isValidMapping else {
            return nil
        }
        let mappingSize = mapping.cgSize
        let assetName = backgroundAssetName(node: node,
                                            packageFiles: packageFiles,
                                            sizeClass: assetSizeClass)
        guard let pointSize = fittedSize(mappingSize: mappingSize, in: box) else {
            return nil
        }
        return SkinThumbnailPlan(orientation: orientation,
                                 device: selection.device,
                                 variant: selection.variant,
                                 assetName: assetName,
                                 mappingSize: mappingSize,
                                 pointSize: pointSize)
    }

    // MARK: Artwork

    /// The background artwork file: the resizable PDF / PNG size class the
    /// orientation declares first, then any declared PNG, then any PNG in the
    /// package (a skin with a broken/absent background declaration can still
    /// show something), then nil for the placeholder icon.
    public static func backgroundAssetName(node: SkinOrientation,
                                           packageFiles: Set<String>,
                                           sizeClass: SkinAssetSizeClass) -> String? {
        if let declared = SkinAssetSelector.backgroundName(in: node.assets, sizeClass: sizeClass),
           isUsable(declared, packageFiles: packageFiles) {
            return declared
        }
        let declaredPNGs = (node.assets?.allNames ?? [])
            .filter { $0.lowercased().hasSuffix(".png") }
            .filter { isUsable($0, packageFiles: packageFiles) }
        if let first = declaredPNGs.first {
            return first
        }
        // Last resort: the first PNG the package contains. Sorted so the same
        // package always previews the same file.
        return packageFiles
            .filter { $0.lowercased().hasSuffix(".png") }
            .filter { isUsable($0, packageFiles: packageFiles) }
            .sorted()
            .first
    }

    /// Fits the mapping aspect ratio into the thumbnail box, keeping the whole
    /// artwork visible (letterboxed inside the box).
    public static func fittedSize(mappingSize: CGSize, in box: CGSize) -> CGSize? {
        let mappingWidth = Double(mappingSize.width)
        let mappingHeight = Double(mappingSize.height)
        let boxWidth = Double(box.width)
        let boxHeight = Double(box.height)
        guard mappingWidth.isFinite, mappingHeight.isFinite,
              boxWidth.isFinite, boxHeight.isFinite,
              mappingWidth > 0, mappingHeight > 0,
              boxWidth >= 1, boxHeight >= 1 else {
            return nil
        }
        let scale = min(boxWidth / mappingWidth, boxHeight / mappingHeight)
        let width = max(1, (mappingWidth * scale).rounded())
        let height = max(1, (mappingHeight * scale).rounded())
        guard width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    /// A flat, safe artwork file name that is present in the package.
    public static func isUsable(_ name: String, packageFiles: Set<String>) -> Bool {
        guard !name.isEmpty, name.count <= 255,
              !name.contains("/"), !name.contains("\\"),
              name != ".", name != ".." else {
            return false
        }
        guard !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        let ext = (name as NSString).pathExtension.lowercased()
        guard ext == "pdf" || ext == "png" else { return false }
        return packageFiles.contains(name)
    }
}
