//
//  SkinGeometry.swift
//  3ds2apple
//
//  Pure geometry for one skin orientation: how the skin's mappingSize lands in
//  the game view (skinFrame), where each item is drawn and hit-tested, where the
//  two console screens go, and (M3/P1-A) what ControlLayout placements the skin
//  geometry produces.
//
//  The format maps everything in points inside a "mappingSize" coordinate
//  space; the runtime wants normalised positions inside the whole game view and
//  normalised screen rectangles for the custom presenter. This file is that
//  conversion and nothing else: no UIKit, no files, no app types, so it can run
//  in the macOS unit tests unchanged.
//

import CoreGraphics
import Foundation

// MARK: - Device selection

/// What the running device looks like. The importer supplies this from UIKit
/// (idiom + safe area) so the geometry stays testable.
public struct SkinDeviceContext: Equatable {
    public var isPad: Bool
    public var isEdgeToEdge: Bool
    /// iPad multitasking (Split View / Slide Over / Stage Manager): the window is
    /// smaller than the physical screen and the skin may ship a splitView
    /// representation. iPhone always keeps this false.
    public var isSplitView: Bool

    public init(isPad: Bool, isEdgeToEdge: Bool, isSplitView: Bool = false) {
        self.isPad = isPad
        self.isEdgeToEdge = isEdgeToEdge
        self.isSplitView = isSplitView
    }
}

public struct SkinDeviceSelection: Equatable {
    public let device: SkinDeviceKind
    public let variant: SkinVariantKind
    public let orientations: [SkinOrientationName]

    public init(device: SkinDeviceKind,
                variant: SkinVariantKind,
                orientations: [SkinOrientationName]) {
        self.device = device
        self.variant = variant
        self.orientations = orientations
    }
}

public enum SkinSelection {
    /// Picks the representation for the current device: iPhone prefers
    /// edgeToEdge and falls back to standard; iPad only has standard. A
    /// representation with no orientation is skipped.
    public static func select(info: SkinInfo, context: SkinDeviceContext) -> SkinDeviceSelection? {
        if context.isPad {
            // iPad multitasking (Split View / Slide Over / Stage Manager) prefers
            // the splitView representation; a skin without one falls back to the
            // standard representation, and a skin with only splitView is still
            // usable in Split View.
            let preferred: [SkinVariantKind] = context.isSplitView
                ? [.splitView, .standard]
                : [.standard, .splitView]
            for kind in preferred {
                guard let variant = info.variant(device: .iPad, kind: kind) else { continue }
                let orientations = variant.availableOrientations
                guard !orientations.isEmpty else { continue }
                return SkinDeviceSelection(device: .iPad, variant: kind, orientations: orientations)
            }
            return nil
        }
        let preferred: [SkinVariantKind] = context.isEdgeToEdge
            ? [.edgeToEdge, .standard]
            : [.standard, .edgeToEdge]
        for kind in preferred {
            guard let variant = info.variant(device: .iPhone, kind: kind) else { continue }
            let orientations = variant.availableOrientations
            guard !orientations.isEmpty else { continue }
            return SkinDeviceSelection(device: .iPhone, variant: kind, orientations: orientations)
        }
        return nil
    }
}

// MARK: - Mapping frame

/// The mappingSize rectangle fitted into the game view: aspect-fit and centred,
/// the same rule Delta/Manic use for their skin frame.
public struct SkinFrame: Equatable {
    public let mappingSize: CGSize
    public let containerSize: CGSize
    public let scale: CGFloat
    public let origin: CGPoint
    public let size: CGSize

    public init(mappingSize: CGSize, container: CGSize) {
        self.mappingSize = mappingSize
        self.containerSize = container
        let mappingWidth = Double(mappingSize.width)
        let mappingHeight = Double(mappingSize.height)
        let containerWidth = Double(containerSize.width)
        let containerHeight = Double(containerSize.height)
        guard mappingWidth > 0, mappingHeight > 0,
              containerWidth > 0, containerHeight > 0 else {
            scale = 0
            origin = .zero
            size = .zero
            return
        }
        let fittedScale = min(containerWidth / mappingWidth, containerHeight / mappingHeight)
        let fittedWidth = CGFloat(mappingWidth * fittedScale)
        let fittedHeight = CGFloat(mappingHeight * fittedScale)
        scale = CGFloat(fittedScale)
        size = CGSize(width: fittedWidth, height: fittedHeight)
        origin = CGPoint(x: (containerSize.width - fittedWidth) / 2,
                         y: (containerSize.height - fittedHeight) / 2)
    }

    public var containerShortSide: CGFloat {
        min(containerSize.width, containerSize.height)
    }

    /// The mappingSize point rectangle as a game-view rectangle.
    public func rect(for rect: SkinRect) -> CGRect {
        CGRect(x: origin.x + CGFloat(rect.x) * scale,
               y: origin.y + CGFloat(rect.y) * scale,
               width: CGFloat(rect.width) * scale,
               height: CGFloat(rect.height) * scale)
    }

    /// A mappingSize point length as a game-view length.
    public func length(_ value: Double) -> CGFloat {
        CGFloat(value) * scale
    }
}

// MARK: - Screens

public struct SkinNormalizedRect: Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(rect: CGRect, container: CGSize) {
        guard container.width > 0, container.height > 0 else {
            self.init(x: 0, y: 0, width: 0, height: 0)
            return
        }
        self.init(x: Double(rect.minX / container.width),
                  y: Double(rect.minY / container.height),
                  width: Double(rect.width / container.width),
                  height: Double(rect.height / container.height))
    }

    public func cgRect(in container: CGSize) -> CGRect {
        CGRect(x: CGFloat(x) * container.width,
               y: CGFloat(y) * container.height,
               width: CGFloat(width) * container.width,
               height: CGFloat(height) * container.height)
    }
}

public struct SkinScreenLayout: Equatable {
    /// Game-view rectangles (points).
    public let top: CGRect
    public let bottom: CGRect
    /// The same rectangles normalised to the game view (what the custom screen
    /// layout / presenter ABI 8 consumes).
    public let normalizedTop: SkinNormalizedRect
    public let normalizedBottom: SkinNormalizedRect
    /// True when an outputFrame's aspect differs from the console screen. The
    /// geometry keeps the skin's rectangle (the picture is stretched to it, the
    /// format semantics); the flag only drives the importer warning.
    public let hasAspectMismatch: Bool
    /// CoreImage filter chains from the two decoded SkinScreen entries. The GPU
    /// presenter ignores them (the readback fallback applies them).
    public let topFilters: [SkinScreenFilter]?
    public let bottomFilters: [SkinScreenFilter]?

    public init(top: CGRect,
                bottom: CGRect,
                normalizedTop: SkinNormalizedRect,
                normalizedBottom: SkinNormalizedRect,
                hasAspectMismatch: Bool,
                topFilters: [SkinScreenFilter]? = nil,
                bottomFilters: [SkinScreenFilter]? = nil) {
        self.top = top
        self.bottom = bottom
        self.normalizedTop = normalizedTop
        self.normalizedBottom = normalizedBottom
        self.hasAspectMismatch = hasAspectMismatch
        self.topFilters = topFilters
        self.bottomFilters = bottomFilters
    }

    public var hasFilters: Bool {
        (topFilters?.isEmpty == false) || (bottomFilters?.isEmpty == false)
    }
}

// MARK: - Items

public enum SkinItemKind: Equatable {
    case button(SkinControlKey)
    case dpad
    case analog(SkinControlKey)
    case touch
    case passive

    /// The control this item drives, when it drives exactly one.
    public var controlKey: SkinControlKey? {
        switch self {
        case .button(let key), .analog(let key): return key
        case .dpad, .touch, .passive: return nil
        }
    }
}

public struct SkinLayoutItem: Equatable {
    public let index: Int
    public let kind: SkinItemKind
    public let inputs: SkinItemInputs
    /// Where the artwork is drawn (game-view points).
    public let frame: CGRect
    /// frame expanded by the orientation/item extendedEdges, in game-view points.
    public let hitFrame: CGRect
    public let assetName: String?
    public let selectedAssetName: String?
    public let thumbstick: SkinThumbstick?
    /// ManicEMU switch-button animation, when the skin declares one.
    public let animation: SkinItemAnimation?
    /// ManicEMU switch-button behaviour: the pressed state is latched.
    public let selfRetracting: Bool
    /// True when the item covers most of the bottom screen (for example a
    /// "reverse screens" button drawn over the touchscreen): it keeps its
    /// artwork but must not swallow touches.
    public let isHiddenByScreenOverlap: Bool

    public init(index: Int,
                kind: SkinItemKind,
                inputs: SkinItemInputs,
                frame: CGRect,
                hitFrame: CGRect,
                assetName: String?,
                selectedAssetName: String?,
                thumbstick: SkinThumbstick?,
                animation: SkinItemAnimation? = nil,
                selfRetracting: Bool = false,
                isHiddenByScreenOverlap: Bool) {
        self.index = index
        self.kind = kind
        self.inputs = inputs
        self.frame = frame
        self.hitFrame = hitFrame
        self.assetName = assetName
        self.selectedAssetName = selectedAssetName
        self.thumbstick = thumbstick
        self.animation = animation
        self.selfRetracting = selfRetracting
        self.isHiddenByScreenOverlap = isHiddenByScreenOverlap
    }

    public var hasArtwork: Bool {
        assetName != nil || thumbstick != nil
    }
}

// MARK: - Switch-button animation

/// A ManicEMU switch-button animation resolved into game-view points. The
/// begin/end frames in info.json are relative to the parent (item) frame, in
/// mappingSize points; the renderer scales them with the skin frame and lerps
/// between them while the switch animates.
public struct SkinSwitchAnimationRects: Equatable {
    public let begin: CGRect
    public let end: CGRect

    /// The interpolated artwork rectangle for progress 0...1 (clamped).
    public func rect(progress: Double) -> CGRect {
        let t = min(max(progress, 0), 1)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            a + (b - a) * CGFloat(t)
        }
        return CGRect(x: lerp(begin.minX, end.minX),
                      y: lerp(begin.minY, end.minY),
                      width: lerp(begin.width, end.width),
                      height: lerp(begin.height, end.height))
    }
}

extension SkinLayoutItem {
    /// The switch animation rectangles in game-view coordinates, or nil when
    /// this item has no usable spring animation.
    public func switchAnimationRects(skinScale: CGFloat) -> SkinSwitchAnimationRects? {
        guard let animation = animation,
              animation.isSupported,
              let begin = animation.begin,
              let end = animation.end,
              skinScale > 0,
              begin.width > 0, begin.height > 0,
              end.width > 0, end.height > 0 else {
            return nil
        }
        func resolved(_ rect: SkinRect) -> CGRect {
            CGRect(x: frame.minX + CGFloat(rect.x) * skinScale,
                   y: frame.minY + CGFloat(rect.y) * skinScale,
                   width: CGFloat(rect.width) * skinScale,
                   height: CGFloat(rect.height) * skinScale)
        }
        return SkinSwitchAnimationRects(begin: resolved(begin), end: resolved(end))
    }
}

// MARK: - P1-A placements

/// One ControlLayout placement produced from the skin geometry. The activation
/// layer turns these into the app's ControlPlacement and merges the app's
/// shipped fill-in positions for controls the skin does not draw.
public struct SkinControlPlacement: Equatable {
    public let key: SkinControlKey
    /// Centre in the game view, 0...1.
    public let centerX: Double
    public let centerY: Double
    /// Diameter as a fraction of the game view's shorter side.
    public let size: Double
    public let opacity: Double

    public init(key: SkinControlKey,
                centerX: Double,
                centerY: Double,
                size: Double,
                opacity: Double) {
        self.key = key
        self.centerX = centerX
        self.centerY = centerY
        self.size = size
        self.opacity = opacity
    }
}

// MARK: - Result

public struct SkinLayout: Equatable {
    public let frame: SkinFrame
    public let device: SkinDeviceKind
    public let variant: SkinVariantKind
    public let orientation: SkinOrientationName
    public let items: [SkinLayoutItem]
    public let screens: SkinScreenLayout?
    public let controlPlacements: [SkinControlPlacement]
    /// The background asset the renderer should draw behind the items
    /// (resizable PDF or the PNG chosen for the device size class), or nil when
    /// the orientation has no usable background.
    public let backgroundAssetName: String?
    /// The orientation-level assets, for callers that need the raw names.
    public let assets: SkinAssets?
    /// True when the skin is an overlay above the game picture (Delta's
    /// "controller opacity" skins): the renderer draws the background above the
    /// picture. False/absent draws it below the picture.
    public let translucent: Bool
    /// The skin's info.json debug flag: draw the item hit frames as green
    /// rectangles (an app setting can force this on even for release skins).
    public let debugHitboxes: Bool
    /// Geometry-level warnings that the schema validator does not report (for
    /// example "menu ignored because HOME exists", "D-pad shape unsupported").
    public let warnings: [SkinIssue]

    public init(frame: SkinFrame,
                device: SkinDeviceKind,
                variant: SkinVariantKind,
                orientation: SkinOrientationName,
                items: [SkinLayoutItem],
                screens: SkinScreenLayout?,
                controlPlacements: [SkinControlPlacement],
                backgroundAssetName: String?,
                assets: SkinAssets?,
                translucent: Bool = false,
                debugHitboxes: Bool = false,
                warnings: [SkinIssue]) {
        self.frame = frame
        self.device = device
        self.variant = variant
        self.orientation = orientation
        self.items = items
        self.screens = screens
        self.controlPlacements = controlPlacements
        self.backgroundAssetName = backgroundAssetName
        self.assets = assets
        self.translucent = translucent
        self.debugHitboxes = debugHitboxes
        self.warnings = warnings
    }

    /// Every control any item declares, independent of whether the item carries
    /// artwork. The skin artwork layer uses this to keep the app's own vector
    /// controls away from skin-declared controls (the hit layer still owns the
    /// input; an artless item relies on the skin's background art).
    public var declaredControlKeys: Set<SkinControlKey> {
        var keys = Set<SkinControlKey>()
        for item in items {
            switch item.kind {
            case .button(let key), .analog(let key):
                keys.insert(key)
            case .dpad:
                keys.formUnion([.dpadUp, .dpadDown, .dpadLeft, .dpadRight])
            case .touch, .passive:
                continue
            }
        }
        return keys
    }
}

public struct SkinGeometryOptions: Equatable {
    public var screenAspectTolerance: Double
    public var minimumQuickChipSize: Double
    public var defaultOpacity: Double
    public var minimumControlSize: Double
    public var maximumControlSize: Double
    /// Which PNG size class to pick when the skin has no resizable PDF.
    /// The app supplies the class that matches the current device.
    public var assetSizeClass: SkinAssetSizeClass

    public init(screenAspectTolerance: Double = 0.03,
                minimumQuickChipSize: Double = 0.07,
                defaultOpacity: Double = 0.85,
                minimumControlSize: Double = 0.05,
                maximumControlSize: Double = 0.60,
                assetSizeClass: SkinAssetSizeClass = .large) {
        self.screenAspectTolerance = screenAspectTolerance
        self.minimumQuickChipSize = minimumQuickChipSize
        self.defaultOpacity = defaultOpacity
        self.minimumControlSize = minimumControlSize
        self.maximumControlSize = maximumControlSize
        self.assetSizeClass = assetSizeClass
    }
}

// MARK: - Geometry

public enum SkinGeometry {
    public static let topScreenAspect: CGFloat = 400.0 / 240.0
    public static let bottomScreenAspect: CGFloat = 320.0 / 240.0

    /// Resolves one orientation of a skin for the game-view size. Returns nil
    /// when the skin has no usable representation for this device/orientation
    /// or the mappingSize is invalid (the validator reports why).
    public static func layout(info: SkinInfo,
                              selection: SkinDeviceSelection,
                              orientation name: SkinOrientationName,
                              container: CGSize,
                              options: SkinGeometryOptions = SkinGeometryOptions()) -> SkinLayout? {
        guard container.width > 0, container.height > 0,
              let variant = info.variant(device: selection.device, kind: selection.variant),
              let orientation = variant.orientation(name),
              let mapping = orientation.mappingSize,
              mapping.isValidMapping else {
            return nil
        }

        let frame = SkinFrame(mappingSize: mapping.cgSize, container: container)
        var warnings: [SkinIssue] = []
        let screens = screenLayout(orientation: orientation,
                                   frame: frame,
                                   container: container,
                                   options: options,
                                   warnings: &warnings)
        let hasHomeMenu = orientation.items.contains { item in
            item.inputs.allInputNames.contains("homeMenu")
        }
        let items = orientation.items.enumerated().map { index, item in
            layoutItem(index: index,
                       item: item,
                       orientation: orientation,
                       frame: frame,
                       screens: screens,
                       hasHomeMenu: hasHomeMenu,
                       options: options,
                       warnings: &warnings)
        }
        let placements = controlPlacements(items: items,
                                           frame: frame,
                                           options: options)
        let background = SkinAssetSelector.backgroundName(in: orientation.assets,
                                                          sizeClass: options.assetSizeClass)
        return SkinLayout(frame: frame,
                          device: selection.device,
                          variant: selection.variant,
                          orientation: name,
                          items: items,
                          screens: screens,
                          controlPlacements: placements,
                          backgroundAssetName: background,
                          assets: orientation.assets,
                          translucent: orientation.translucent ?? false,
                          debugHitboxes: info.debug ?? false,
                          warnings: warnings)
    }

    // MARK: Items

    private static func layoutItem(index: Int,
                                   item: SkinItem,
                                   orientation: SkinOrientation,
                                   frame: SkinFrame,
                                   screens: SkinScreenLayout?,
                                   hasHomeMenu: Bool,
                                   options: SkinGeometryOptions,
                                   warnings: inout [SkinIssue]) -> SkinLayoutItem {
        let field = "items[\(index)]"
        var itemFrame = frame.rect(for: item.frame)
        let edges = item.extendedEdges ?? orientation.extendedEdges ?? .zero
        var hitFrame = SkinHitTesting.extendedRect(itemFrame, edges: edges, scale: frame.scale)

        var kind: SkinItemKind = .passive
        switch item.inputs {
        case .touch:
            kind = .touch
        case .directionMap(let map):
            let values = SkinItemInputs.orderedDirectionValues(map)
            if values.count == 4, let analog = SkinInputVocabulary.mappedAnalog(for: values) {
                kind = .analog(analog)
            } else if SkinInputVocabulary.isStandardDpad(map) {
                kind = .dpad
            } else {
                warnings.append(.warning(
                    .unsupportedInput,
                    field + ".inputs",
                    "the D-pad maps to non-direction inputs; only a standard up/down/left/right pad is imported"
                ))
            }
        case .list(let names):
            let mapped = names.compactMap { SkinInputVocabulary.control(for: $0) }
            if names.contains("menu"), hasHomeMenu {
                warnings.append(.warning(
                    .ignoredMenu,
                    field + ".inputs",
                    "the HOME item already drives Settings; 'menu' is ignored"
                ))
            } else if let first = mapped.first, !first.isAnalog {
                kind = .button(first)
            }
            if names.count > 1, mapped.count > 1 {
                warnings.append(.warning(
                    .multiInput,
                    field + ".inputs",
                    "the item maps several inputs; only the first one is imported"
                ))
            }
        case .unknown:
            warnings.append(.warning(
                .unsupportedInput,
                field + ".inputs",
                "the inputs use an unsupported shape"
            ))
        }

        // 0.5.1 beta6: the touchscreen item's hit area is the lower screen's
        // outputFrame, never the item frame: the picture, the presenter touch
        // map and the hit area must share one rect (a skin's touch item frame
        // is expected to equal that outputFrame, and older skins occasionally
        // round it). The item frame is still validated/clamped by the importer.
        if kind == .touch, let screens = screens {
            itemFrame = screens.bottom
            hitFrame = screens.bottom
        }

        var hiddenByScreenOverlap = false
        if let screens = screens, kind != .touch {
            let bottom = screens.bottom
            let intersection = itemFrame.intersection(bottom)
            if !intersection.isNull, bottom.width > 0, bottom.height > 0 {
                let ratio = (intersection.width * intersection.height) / (bottom.width * bottom.height)
                if ratio >= 0.6 {
                    hiddenByScreenOverlap = true
                    warnings.append(.warning(
                        .itemOverlapsScreen,
                        field,
                        "the item is drawn over the bottom screen; it keeps its artwork but does not intercept touches"
                    ))
                }
            }
        }

        return SkinLayoutItem(
            index: index,
            kind: kind,
            inputs: item.inputs,
            frame: itemFrame,
            hitFrame: hitFrame,
            assetName: item.asset?.normal,
            selectedAssetName: item.asset?.selected,
            thumbstick: item.thumbstick,
            animation: item.animation,
            selfRetracting: item.selfRetracting,
            isHiddenByScreenOverlap: hiddenByScreenOverlap
        )
    }

    // MARK: Screens

    /// 3DS screen rectangles. Only outputFrame is authoritative: the format's
    /// inputFrame describes a crop of a single emulator framebuffer (DS-style
    /// values appear in real 3DS ManicSkins, e.g. a 300x400 bottom inputFrame),
    /// while the 3DS renders the two screens as independent textures. The
    /// inputFrame is therefore decoded for diagnostics and never used for
    /// geometry or aspect checks (0.5.1 beta6 regression: an inputFrame aspect
    /// must never reject an otherwise valid skin).
    private static func screenLayout(orientation: SkinOrientation,
                                     frame: SkinFrame,
                                     container: CGSize,
                                     options: SkinGeometryOptions,
                                     warnings: inout [SkinIssue]) -> SkinScreenLayout? {
        guard let screens = orientation.screens, screens.count >= 2 else { return nil }
        var top = frame.rect(for: screens[0].outputFrame)
        var bottom = frame.rect(for: screens[1].outputFrame)
        guard top.width > 0, top.height > 0, bottom.width > 0, bottom.height > 0 else {
            return nil
        }

        var mismatch = false
        noteAspectMismatch(top,
                           nativeAspect: topScreenAspect,
                           tolerance: options.screenAspectTolerance,
                           field: "screens[0].outputFrame",
                           mismatch: &mismatch,
                           warnings: &warnings)
        noteAspectMismatch(bottom,
                           nativeAspect: bottomScreenAspect,
                           tolerance: options.screenAspectTolerance,
                           field: "screens[1].outputFrame",
                           mismatch: &mismatch,
                           warnings: &warnings)
        top = clampedToStage(top, container: container, field: "screens[0].outputFrame", warnings: &warnings)
        bottom = clampedToStage(bottom, container: container, field: "screens[1].outputFrame", warnings: &warnings)

        let intersection = top.intersection(bottom)
        if !intersection.isNull {
            let smaller = min(top.width * top.height, bottom.width * bottom.height)
            let ratio = smaller > 0 ? (intersection.width * intersection.height) / smaller : 0
            if ratio > 0.05 {
                warnings.append(.warning(
                    .screenOverlap,
                    "screens",
                    "the two screen rectangles overlap; skin screens are not used"
                ))
                return nil
            }
        }

        return SkinScreenLayout(
            top: top,
            bottom: bottom,
            normalizedTop: SkinNormalizedRect(rect: top, container: container),
            normalizedBottom: SkinNormalizedRect(rect: bottom, container: container),
            hasAspectMismatch: mismatch,
            topFilters: screens[0].filters,
            bottomFilters: screens[1].filters
        )
    }

    /// 0.5.1 beta6: the format puts the inputFrame crop into outputFrame, i.e.
    /// the picture is stretched to the skin's rectangle (Delta's own docs only
    /// "strongly recommend" keeping the console aspect, they do not correct it).
    /// Report a mismatch as a warning but never adjust the rectangle: adjusting
    /// it would move the picture away from the skin's screen hole.
    private static func noteAspectMismatch(_ rect: CGRect,
                                           nativeAspect: CGFloat,
                                           tolerance: Double,
                                           field: String,
                                           mismatch: inout Bool,
                                           warnings: inout [SkinIssue]) {
        guard rect.height > 0, nativeAspect > 0 else { return }
        let aspect = rect.width / rect.height
        if abs(Double(aspect / nativeAspect) - 1) <= tolerance {
            return
        }
        mismatch = true
        warnings.append(.warning(
            .screenAspectMismatch,
            field,
            "the outputFrame aspect differs from the console screen; the picture is stretched to the skin rectangle"
        ))
    }

    private static func clampedToStage(_ rect: CGRect,
                                       container: CGSize,
                                       field: String,
                                       warnings: inout [SkinIssue]) -> CGRect {
        var result = rect
        if result.width > container.width { result.size.width = container.width }
        if result.height > container.height { result.size.height = container.height }
        let clampedX = min(max(result.minX, 0), max(0, container.width - result.width))
        let clampedY = min(max(result.minY, 0), max(0, container.height - result.height))
        if clampedX != result.minX || clampedY != result.minY {
            warnings.append(.warning(
                .screenOutsideMapping,
                field,
                "the screen was moved inside the game view"
            ))
            result.origin = CGPoint(x: clampedX, y: clampedY)
        }
        return result
    }

    // MARK: Control placements (P1-A)

    private static func controlPlacements(items: [SkinLayoutItem],
                                          frame: SkinFrame,
                                          options: SkinGeometryOptions) -> [SkinControlPlacement] {
        let container = frame.containerSize
        let shortSide = Double(frame.containerShortSide)
        guard container.width > 0, container.height > 0, shortSide > 0 else { return [] }

        func normalized(_ length: CGFloat) -> Double {
            Double(length) / shortSide
        }
        func clampSize(_ size: Double) -> Double {
            min(max(size, options.minimumControlSize), options.maximumControlSize)
        }
        func clamp(_ value: Double) -> Double {
            min(max(value, 0), 1)
        }

        let faceItems = items.filter { item in
            guard !item.isHiddenByScreenOverlap else { return false }
            if case .button(let key) = item.kind { return key.isFaceButton }
            return false
        }
        let faceClusterSide = faceItems.map { min($0.frame.width, $0.frame.height) }.max() ?? 0
        let faceClusterSize = normalized(faceClusterSide)

        var placements: [SkinControlPlacement] = []
        var seen = Set<SkinControlKey>()

        func append(_ key: SkinControlKey,
                    centerX: CGFloat,
                    centerY: CGFloat,
                    size: Double) {
            guard !seen.contains(key) else { return }
            seen.insert(key)
            placements.append(
                SkinControlPlacement(key: key,
                                     centerX: clamp(Double(centerX / container.width)),
                                     centerY: clamp(Double(centerY / container.height)),
                                     size: clampSize(size),
                                     opacity: options.defaultOpacity)
            )
        }

        for item in items where !item.isHiddenByScreenOverlap {
            let rect = item.frame
            switch item.kind {
            case .touch, .passive:
                continue
            case .button(let key):
                let size: Double
                if key.isFaceButton {
                    size = faceClusterSize
                } else if key.isShoulder {
                    size = normalized(rect.height)
                } else if key.isAnalog {
                    size = normalized(max(rect.width, rect.height))
                } else if key == .quickSave || key == .quickLoad {
                    size = max(options.minimumQuickChipSize,
                               normalized(min(rect.width, rect.height)))
                } else {
                    size = normalized(min(rect.width, rect.height))
                }
                append(key, centerX: rect.midX, centerY: rect.midY, size: size)
            case .analog(let key):
                append(key,
                       centerX: rect.midX,
                       centerY: rect.midY,
                       size: normalized(max(rect.width, rect.height)))
            case .dpad:
                // Matches the shipped defaults derived from these same skins:
                // the cross spans the item width, the arm is half the width and
                // the arm offsets are a quarter of the width on both axes.
                let arm = normalized(rect.width / 2)
                let offsetX = Double(rect.width / 4) / Double(container.width)
                let offsetY = Double(rect.width / 4) / Double(container.height)
                let centerX = Double(rect.midX / container.width)
                let centerY = Double(rect.midY / container.height)
                let arms: [(SkinControlKey, Double, Double)] = [
                    (.dpadUp, centerX, centerY - offsetY),
                    (.dpadDown, centerX, centerY + offsetY),
                    (.dpadLeft, centerX - offsetX, centerY),
                    (.dpadRight, centerX + offsetX, centerY)
                ]
                for (key, x, y) in arms {
                    append(key,
                           centerX: CGFloat(x) * container.width,
                           centerY: CGFloat(y) * container.height,
                           size: arm)
                }
            }
        }
        return placements
    }
}

// MARK: - Hit testing

public enum SkinDpadCell: Equatable {
    case up
    case down
    case left
    case right
    case upLeft
    case upRight
    case downLeft
    case downRight
    case neutral
}

public enum SkinHitTesting {
    /// The item frame expanded by touch padding (mappingSize points scaled into
    /// game-view points).
    public static func extendedRect(_ rect: CGRect,
                                    edges: SkinExtendedEdges,
                                    scale: CGFloat) -> CGRect {
        guard !edges.isZero else { return rect }
        return CGRect(
            x: rect.minX - CGFloat(edges.left) * scale,
            y: rect.minY - CGFloat(edges.top) * scale,
            width: rect.width + CGFloat(edges.left + edges.right) * scale,
            height: rect.height + CGFloat(edges.top + edges.bottom) * scale
        )
    }

    public static func isInside(_ point: CGPoint, item: SkinLayoutItem) -> Bool {
        item.hitFrame.contains(point)
    }

    /// Maps a touch on a D-pad item to its 3x3 cell (Delta semantics): the item
    /// frame is divided in three columns and three rows; the corners are
    /// diagonal directions, the edge centres the four directions and the centre
    /// cell is neutral. Points in the extended padding pick the nearest cell.
    public static func dpadCell(at point: CGPoint, item: SkinLayoutItem) -> SkinDpadCell? {
        guard item.hitFrame.contains(point) else { return nil }
        let frame = item.frame
        guard frame.width > 0, frame.height > 0 else { return nil }
        let relativeX = min(max((point.x - frame.minX) / frame.width, 0), 1)
        let relativeY = min(max((point.y - frame.minY) / frame.height, 0), 1)
        let column = relativeX < 1.0 / 3.0 ? 0 : (relativeX < 2.0 / 3.0 ? 1 : 2)
        let row = relativeY < 1.0 / 3.0 ? 0 : (relativeY < 2.0 / 3.0 ? 1 : 2)
        switch (row, column) {
        case (0, 1): return .up
        case (2, 1): return .down
        case (1, 0): return .left
        case (1, 2): return .right
        case (0, 0): return .upLeft
        case (0, 2): return .upRight
        case (2, 0): return .downLeft
        case (2, 2): return .downRight
        default: return .neutral
        }
    }

    /// The thumbstick vector at a touch, -1...1 per axis with +x right and
    /// +y up (the convention the runtime's analog input uses).
    public static func stickVector(at point: CGPoint, frame: CGRect) -> CGVector {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        var x = Double((point.x - frame.midX) / (frame.width / 2))
        var y = Double(-(point.y - frame.midY) / (frame.height / 2))
        x = min(max(x, -1), 1)
        y = min(max(y, -1), 1)
        let length = (x * x + y * y).squareRoot()
        if length > 1, length > 0 {
            x /= length
            y /= length
        }
        return CGVector(dx: x, dy: y)
    }

    /// Where the movable thumbstick artwork is drawn for a stick vector and a
    /// known travel range.
    ///
    /// 0.5.1 beta6: the knob artwork is a PDF/PNG that usually has transparent
    /// padding, so the renderer measures the visible content and passes the
    /// travel it allows inside the item frame. A zero travel still keeps the
    /// knob centred (a skin whose knob is larger than its frame).
    public static func thumbstickArtCenter(frame: CGRect,
                                           travel: CGSize,
                                           vector: CGVector) -> CGPoint {
        CGPoint(x: frame.midX + CGFloat(vector.dx) * max(travel.width, 0),
                y: frame.midY - CGFloat(vector.dy) * max(travel.height, 0))
    }

    /// Backwards-compatible centre when the knob's visible size is not known
    /// yet: travel is half the touch frame per axis (a touch can reach the frame
    /// edge), which also fixed the 0.5.1 beta3 zero-travel bug.
    public static func thumbstickArtCenter(frame: CGRect,
                                           vector: CGVector) -> CGPoint {
        thumbstickArtCenter(frame: frame,
                            travel: CGSize(width: max(frame.width, 1) / 2,
                                           height: max(frame.height, 1) / 2),
                            vector: vector)
    }
}
