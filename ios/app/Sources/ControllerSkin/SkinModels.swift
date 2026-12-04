//
//  SkinModels.swift
//  3ds2apple
//
//  Decodable model for a 3DS ManicSkin / DeltaSkin info.json.
//
//  A skin package is a flat ZIP with one info.json at the root plus PDF/PNG
//  artwork. The info.json describes representations: device (iphone / ipad),
//  variant (standard / edgeToEdge), orientation (portrait / landscape) and then
//  mappingSize, assets, items and screens. This file only models the document;
//  validation, geometry and the ZIP reader live in the other ControllerSkin
//  files.
//
//  Everything here is Foundation + CoreGraphics only (no UIKit, no app types),
//  so the model, the validator and the geometry can be compiled and tested on
//  macOS with swiftc without an iOS simulator or the app target
//  (see ios/app/Tests/ControllerSkinTests).
//

import CoreGraphics
import Foundation

// MARK: - Document errors

/// Why an info.json could not be decoded at all (before the schema validation
/// in SkinValidator runs).
public enum SkinDocumentError: Error, Equatable {
    case invalidJSON(String)
    case tooLarge(Int)
}

extension SkinDocumentError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail):
            return "The skin info.json is not valid: \(detail)"
        case .tooLarge(let bytes):
            return "The skin info.json is too large (\(bytes) bytes)."
        }
    }
}

// MARK: - Devices, variants, orientations

/// Which Apple device family a representation targets. ManicSkin also has a
/// "duo" iPhone variant; that is a ManicEMU multi-device mode we do not ship.
public enum SkinDeviceKind: String, CaseIterable {
    case iPhone
    case iPad

    public var displayName: String {
        switch self {
        case .iPhone: return "iPhone"
        case .iPad: return "iPad"
        }
    }
}

/// A representation variant. Only standard and edgeToEdge are supported by the
/// app; duo and splitView are decoded so the importer can explain that a skin
/// is not usable instead of failing as "not a skin".
public enum SkinVariantKind: String, CaseIterable {
    case standard
    case edgeToEdge
    case duo
    case splitView

    /// Whether this variant can be selected/validated for a device family.
    /// iPad multitasking uses the splitView representation; duo is a ManicEMU
    /// multi-device mode we do not ship.
    public func isSupported(on device: SkinDeviceKind) -> Bool {
        switch device {
        case .iPhone:
            return self == .standard || self == .edgeToEdge
        case .iPad:
            return self == .standard || self == .splitView
        }
    }

    public var isSupported: Bool {
        self != .duo
    }
}

public enum SkinOrientationName: String, CaseIterable {
    case portrait
    case landscape
}

/// Which hand a thumbstick item drives.
public enum SkinThumbstickHand: String, CaseIterable {
    case left
    case right
}

// MARK: - Our control keys

/// The controls a 3DS skin can drive, using the same raw values as the app's
/// ControlElement so the activation layer can build a ControlLayoutProfile
/// without a second mapping table. Kept free of app dependencies so the
/// geometry can be unit tested on its own.
public enum SkinControlKey: String, CaseIterable {
    case dpadUp
    case dpadDown
    case dpadLeft
    case dpadRight
    case buttonA
    case buttonB
    case buttonX
    case buttonY
    case buttonL
    case buttonR
    case buttonZL
    case buttonZR
    case buttonStart
    case buttonSelect
    case circlePad
    case cStick
    case fastForward
    case quickSave
    case quickLoad
    case swapScreens
    case settings

    public var isFaceButton: Bool {
        switch self {
        case .buttonA, .buttonB, .buttonX, .buttonY: return true
        default: return false
        }
    }

    public var isShoulder: Bool {
        switch self {
        case .buttonL, .buttonR, .buttonZL, .buttonZR: return true
        default: return false
        }
    }

    public var isAnalog: Bool {
        self == .circlePad || self == .cStick
    }

    public var isDpadDirection: Bool {
        switch self {
        case .dpadUp, .dpadDown, .dpadLeft, .dpadRight: return true
        default: return false
        }
    }

    public var isAppButton: Bool {
        switch self {
        case .fastForward, .quickSave, .quickLoad, .swapScreens, .settings: return true
        default: return false
        }
    }
}

// MARK: - Raw value types

public struct SkinSize: Equatable, Decodable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public var cgSize: CGSize {
        CGSize(width: CGFloat(width), height: CGFloat(height))
    }

    public var isFinite: Bool {
        width.isFinite && height.isFinite
    }

    /// 100...4096 points: the range the validator accepts for a mappingSize.
    public var isValidMapping: Bool {
        isFinite && width >= 100 && height >= 100 && width <= 4096 && height <= 4096
    }
}

public struct SkinRect: Equatable, Decodable {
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

    public var cgRect: CGRect {
        CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
    }

    public var isFinite: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite
    }

    public var hasPositiveSize: Bool {
        width > 0 && height > 0
    }

    public var center: CGPoint {
        CGPoint(x: CGFloat(x + width / 2), y: CGFloat(y + height / 2))
    }

    public var area: Double {
        max(0, width) * max(0, height)
    }

    public var aspect: Double {
        height > 0 ? width / height : 0
    }

    public func expanded(by edges: SkinExtendedEdges) -> SkinRect {
        SkinRect(
            x: x - edges.left,
            y: y - edges.top,
            width: width + edges.left + edges.right,
            height: height + edges.top + edges.bottom
        )
    }
}

/// Touch-target padding around an item. The format has an orientation-level
/// object and an item-level object that overrides it; missing sides are 0.
public struct SkinExtendedEdges: Equatable {
    public let top: Double
    public let bottom: Double
    public let left: Double
    public let right: Double

    public init(top: Double = 0, bottom: Double = 0, left: Double = 0, right: Double = 0) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    public static let zero = SkinExtendedEdges()

    public var isZero: Bool {
        top == 0 && bottom == 0 && left == 0 && right == 0
    }

    public var isFinite: Bool {
        top.isFinite && bottom.isFinite && left.isFinite && right.isFinite
    }

    public var maximum: Double {
        [top, bottom, left, right].reduce(0, max)
    }

    private enum CodingKeys: String, CodingKey {
        case top
        case bottom
        case left
        case right
    }
}

extension SkinExtendedEdges: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        top = try container.decodeIfPresent(Double.self, forKey: .top) ?? 0
        bottom = try container.decodeIfPresent(Double.self, forKey: .bottom) ?? 0
        left = try container.decodeIfPresent(Double.self, forKey: .left) ?? 0
        right = try container.decodeIfPresent(Double.self, forKey: .right) ?? 0
    }
}

// MARK: - Item inputs

/// The "inputs" field of one item. The format uses three shapes:
/// - a list of button names ([ "a" ]) or a single string for Manic switches,
/// - a dictionary for a D-pad ({ up: "up", down: "down", ... }),
/// - a dictionary with x and y for the touchscreen.
/// Unknown shapes are kept as .unknown so validation can report them instead of
/// failing the whole document.
public enum SkinItemInputs: Equatable {
    case list([String])
    case directionMap([String: String])
    case touch
    case unknown

    /// Every input name mentioned by the item (direction map values included).
    public var allInputNames: [String] {
        switch self {
        case .list(let names): return names
        case .directionMap(let map): return SkinItemInputs.orderedDirectionValues(map)
        case .touch: return ["touchScreenX", "touchScreenY"]
        case .unknown: return []
        }
    }

    public var isTouch: Bool {
        if case .touch = self { return true }
        return false
    }

    public var isDirectionMap: Bool {
        if case .directionMap = self { return true }
        return false
    }

    public static let directionKeys = ["up", "down", "left", "right"]

    public static func orderedDirectionValues(_ map: [String: String]) -> [String] {
        directionKeys.compactMap { map[$0] }
    }
}

extension SkinItemInputs: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let name = try? container.decode(String.self) {
            self = .list([name])
            return
        }
        if let names = try? container.decode([String].self) {
            self = .list(names)
            return
        }
        if let map = try? container.decode([String: String].self) {
            if map["x"] != nil, map["y"] != nil {
                self = .touch
                return
            }
            // D-pad direction maps may spell the four keys up/down/left/right or
            // dpadUp/dpadDown/dpadLeft/dpadRight (0.5.1 beta4 report). Rewrite
            // them to the canonical keys; the values keep the skin's spelling and
            // are normalised by SkinInputVocabulary.isStandardDpad.
            if let directionMap = SkinInputVocabulary.canonicalDirectionMap(map) {
                self = .directionMap(directionMap)
                return
            }
            self = .unknown
            return
        }
        self = .unknown
    }
}

// MARK: - Item decoration

/// The pressed-state artwork of an item. ManicEMU adds "selected" for switch
/// buttons; we only draw normal in this version.
public struct SkinItemAsset: Equatable, Decodable {
    public let normal: String?
    public let selected: String?

    public init(normal: String? = nil, selected: String? = nil) {
        self.normal = normal
        self.selected = selected
    }
}

/// ManicEMU's optional switch-button animation: a spring whose begin/end
/// frames are relative to the item frame (mapping points). Decoded so the
/// importer can report it; the 3DS skins in the wild do not use it yet.
public struct SkinItemAnimation: Equatable, Decodable {
    public let type: String?
    public let begin: SkinRect?
    public let end: SkinRect?

    public init(type: String? = nil, begin: SkinRect? = nil, end: SkinRect? = nil) {
        self.type = type
        self.begin = begin
        self.end = end
    }

    public var isSupported: Bool {
        (type ?? "spring") == "spring" && begin != nil && end != nil
    }
}

/// A movable thumbstick: the artwork is drawn at this size and follows the
/// finger inside the item frame.
public struct SkinThumbstick: Equatable, Decodable {
    public let name: String
    public let width: Double
    public let height: Double

    public init(name: String, width: Double, height: Double) {
        self.name = name
        self.width = width
        self.height = height
    }

    public var cgSize: CGSize {
        CGSize(width: CGFloat(width), height: CGFloat(height))
    }

    public var isValid: Bool {
        !name.isEmpty && width.isFinite && height.isFinite && width > 0 && height > 0
    }
}

// MARK: - Items / screens / representations

public struct SkinItem: Equatable {
    public let frame: SkinRect
    public let inputs: SkinItemInputs
    public let asset: SkinItemAsset?
    public let thumbstick: SkinThumbstick?
    public let extendedEdges: SkinExtendedEdges?
    /// ManicEMU switch-button animation (optional, not used by 3DS skins yet).
    public let animation: SkinItemAnimation?
    /// ManicEMU switch-button behaviour: the pressed state lasts until the next
    /// press (optional; only meaningful with a switch animation/selected art).
    public let selfRetracting: Bool
    /// Per-item sound name. The public ManicEMU schema does not use this field:
    /// a skin ships one root sound.caf shared by its buttons. Decoded for
    /// forward compatibility only; the renderer plays the root sound.caf.
    public let sound: String?

    public init(frame: SkinRect,
                inputs: SkinItemInputs,
                asset: SkinItemAsset? = nil,
                thumbstick: SkinThumbstick? = nil,
                extendedEdges: SkinExtendedEdges? = nil,
                animation: SkinItemAnimation? = nil,
                selfRetracting: Bool = false,
                sound: String? = nil) {
        self.frame = frame
        self.inputs = inputs
        self.asset = asset
        self.thumbstick = thumbstick
        self.extendedEdges = extendedEdges
        self.animation = animation
        self.selfRetracting = selfRetracting
        self.sound = sound
    }

    private enum CodingKeys: String, CodingKey {
        case frame
        case inputs
        case asset
        case thumbstick
        case extendedEdges
        case animation
        case selfRetracting
        case sound
    }
}

extension SkinItem: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        frame = try container.decode(SkinRect.self, forKey: .frame)
        inputs = try container.decode(SkinItemInputs.self, forKey: .inputs)
        asset = try container.decodeIfPresent(SkinItemAsset.self, forKey: .asset)
        thumbstick = try container.decodeIfPresent(SkinThumbstick.self, forKey: .thumbstick)
        extendedEdges = try container.decodeIfPresent(SkinExtendedEdges.self, forKey: .extendedEdges)
        animation = try container.decodeIfPresent(SkinItemAnimation.self, forKey: .animation)
        selfRetracting = try container.decodeIfPresent(Bool.self, forKey: .selfRetracting) ?? false
        sound = try container.decodeIfPresent(String.self, forKey: .sound)
    }
}

/// One generic JSON value inside a screen filter's parameters (DeltaSkin allows
/// any CIFilter input: numbers, strings, booleans, objects such as CICrop's
/// inputRectangle, or arrays).
public indirect enum SkinFilterValue: Equatable, Decodable {
    case number(Double)
    case bool(Bool)
    case string(String)
    case object([String: SkinFilterValue])
    case array([SkinFilterValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .number(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([String: SkinFilterValue].self) {
            self = .object(value)
            return
        }
        if let value = try? container.decode([SkinFilterValue].self) {
            self = .array(value)
            return
        }
        throw DecodingError.dataCorruptedError(in: container,
                                               debugDescription: "unsupported filter parameter")
    }

    public var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

/// One CoreImage filter a skin applies to a screen (DeltaSkin screens[].filters).
public struct SkinScreenFilter: Equatable, Decodable {
    public let name: String
    public let parameters: [String: SkinFilterValue]?

    public init(name: String, parameters: [String: SkinFilterValue]? = nil) {
        self.name = name
        self.parameters = parameters
    }
}

public struct SkinScreen: Equatable, Decodable {
    /// Where the console screen is shown on the skin. This is the field the
    /// renderer and the custom screen layout need.
    public let outputFrame: SkinRect
    /// The source region inside the emulator's video frame. 3DS skins disagree
    /// on it, so it is decoded but never used for geometry.
    public let inputFrame: SkinRect?
    /// DeltaSkin CoreImage filters applied to this screen. 3DS skins in the
    /// wild do not use them; the app applies them on the readback fallback path
    /// only (the GPU presenter does not post-process frames) and reports that in
    /// the import report.
    public let filters: [SkinScreenFilter]?

    public init(outputFrame: SkinRect,
                inputFrame: SkinRect? = nil,
                filters: [SkinScreenFilter]? = nil) {
        self.outputFrame = outputFrame
        self.inputFrame = inputFrame
        self.filters = filters
    }
}

/// The background artwork of one representation: one scalable PDF ("resizable")
/// or three PNG sizes chosen for the device class.
public struct SkinAssets: Equatable, Decodable {
    public let resizable: String?
    public let small: String?
    public let medium: String?
    public let large: String?

    public init(resizable: String? = nil,
                small: String? = nil,
                medium: String? = nil,
                large: String? = nil) {
        self.resizable = resizable
        self.small = small
        self.medium = medium
        self.large = large
    }

    public var allNames: [String] {
        [resizable, small, medium, large].compactMap { $0 }
    }
}

/// One orientation of a device variant.
public struct SkinOrientation: Equatable {
    public let mappingSize: SkinSize?
    public let assets: SkinAssets?
    public let items: [SkinItem]
    public let screens: [SkinScreen]?
    public let translucent: Bool?
    public let extendedEdges: SkinExtendedEdges?

    public init(mappingSize: SkinSize?,
                assets: SkinAssets?,
                items: [SkinItem] = [],
                screens: [SkinScreen]? = nil,
                translucent: Bool? = nil,
                extendedEdges: SkinExtendedEdges? = nil) {
        self.mappingSize = mappingSize
        self.assets = assets
        self.items = items
        self.screens = screens
        self.translucent = translucent
        self.extendedEdges = extendedEdges
    }

    private enum CodingKeys: String, CodingKey {
        case mappingSize
        case assets
        case items
        case screens
        case translucent
        case extendedEdges
    }
}

extension SkinOrientation: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mappingSize = try container.decodeIfPresent(SkinSize.self, forKey: .mappingSize)
        assets = try container.decodeIfPresent(SkinAssets.self, forKey: .assets)
        items = try container.decodeIfPresent([SkinItem].self, forKey: .items) ?? []
        screens = try container.decodeIfPresent([SkinScreen].self, forKey: .screens)
        translucent = try container.decodeIfPresent(Bool.self, forKey: .translucent)
        extendedEdges = try container.decodeIfPresent(SkinExtendedEdges.self, forKey: .extendedEdges)
    }
}

/// Both orientations of one device variant.
public struct SkinVariant: Equatable, Decodable {
    public let portrait: SkinOrientation?
    public let landscape: SkinOrientation?

    public init(portrait: SkinOrientation? = nil, landscape: SkinOrientation? = nil) {
        self.portrait = portrait
        self.landscape = landscape
    }

    public var availableOrientations: [SkinOrientationName] {
        var result: [SkinOrientationName] = []
        if portrait != nil { result.append(.portrait) }
        if landscape != nil { result.append(.landscape) }
        return result
    }

    public func orientation(_ name: SkinOrientationName) -> SkinOrientation? {
        switch name {
        case .portrait: return portrait
        case .landscape: return landscape
        }
    }
}

/// The variants of one device family. iphone uses standard / edgeToEdge (and a
/// ManicEMU-only duo in some skins); ipad uses standard / splitView.
public struct SkinDeviceRepresentations: Equatable, Decodable {
    public let standard: SkinVariant?
    public let edgeToEdge: SkinVariant?
    public let duo: SkinVariant?
    public let splitView: SkinVariant?

    public init(standard: SkinVariant? = nil,
                edgeToEdge: SkinVariant? = nil,
                duo: SkinVariant? = nil,
                splitView: SkinVariant? = nil) {
        self.standard = standard
        self.edgeToEdge = edgeToEdge
        self.duo = duo
        self.splitView = splitView
    }

    public func variant(_ kind: SkinVariantKind) -> SkinVariant? {
        switch kind {
        case .standard: return standard
        case .edgeToEdge: return edgeToEdge
        case .duo: return duo
        case .splitView: return splitView
        }
    }
}

public struct SkinRepresentations: Equatable, Decodable {
    public let iphone: SkinDeviceRepresentations?
    public let ipad: SkinDeviceRepresentations?

    public init(iphone: SkinDeviceRepresentations? = nil,
                ipad: SkinDeviceRepresentations? = nil) {
        self.iphone = iphone
        self.ipad = ipad
    }

    public func device(_ kind: SkinDeviceKind) -> SkinDeviceRepresentations? {
        switch kind {
        case .iPhone: return iphone
        case .iPad: return ipad
        }
    }
}

/// The decoded info.json. Every required-looking field is optional here so the
/// validator can report a precise error (a missing gameType is a wrong-game
/// error, not "invalid JSON").
public struct SkinInfo: Equatable, Decodable {
    public let name: String?
    public let identifier: String?
    public let gameTypeIdentifier: String?
    public let debug: Bool?
    public let representations: SkinRepresentations?

    public init(name: String? = nil,
                identifier: String? = nil,
                gameTypeIdentifier: String? = nil,
                debug: Bool? = nil,
                representations: SkinRepresentations? = nil) {
        self.name = name
        self.identifier = identifier
        self.gameTypeIdentifier = gameTypeIdentifier
        self.debug = debug
        self.representations = representations
    }

    public func variant(device: SkinDeviceKind, kind: SkinVariantKind) -> SkinVariant? {
        representations?.device(device)?.variant(kind)
    }
}

// MARK: - Parsing

public enum SkinParser {
    /// The format has no size cap of its own; this keeps a hostile info.json
    /// from being decoded on import.
    public static let maximumInfoBytes = 1_048_576

    public static func decodeInfoJSON(_ string: String) throws -> SkinInfo {
        guard let data = string.data(using: .utf8) else {
            throw SkinDocumentError.invalidJSON("not UTF-8")
        }
        return try decodeInfoJSON(data)
    }

    public static func decodeInfoJSON(_ data: Data) throws -> SkinInfo {
        guard !data.isEmpty else {
            throw SkinDocumentError.invalidJSON("the file is empty")
        }
        guard data.count <= maximumInfoBytes else {
            throw SkinDocumentError.tooLarge(data.count)
        }
        do {
            return try JSONDecoder().decode(SkinInfo.self, from: data)
        } catch {
            throw SkinDocumentError.invalidJSON(describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else {
            return error.localizedDescription
        }
        switch decoding {
        case .dataCorrupted(let context):
            return "\(path(context.codingPath)): \(context.debugDescription)"
        case .keyNotFound(let key, let context):
            return "\(path(context.codingPath + [key])) is missing"
        case .typeMismatch(let type, let context):
            return "\(path(context.codingPath)) does not hold \(type)"
        case .valueNotFound(let type, let context):
            return "\(path(context.codingPath)) needs \(type)"
        @unknown default:
            return "unknown decoding error"
        }
    }

    private static func path(_ codingPath: [CodingKey]) -> String {
        let parts = codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
        return parts.isEmpty ? "info.json" : parts.joined(separator: ".")
    }
}

// MARK: - Background asset selection

/// The PNG sizes the format defines for the three iPhone classes. The renderer
/// passes the class that matches the current device; PDF ("resizable") wins
/// whenever the skin provides one.
public enum SkinAssetSizeClass: String, CaseIterable {
    case small
    case medium
    case large
}

public enum SkinAssetSelector {
    public static func backgroundName(in assets: SkinAssets?,
                                      sizeClass: SkinAssetSizeClass) -> String? {
        guard let assets = assets else { return nil }
        if let resizable = assets.resizable, !resizable.isEmpty {
            return resizable
        }
        switch sizeClass {
        case .small: return assets.small ?? assets.medium ?? assets.large
        case .medium: return assets.medium ?? assets.large ?? assets.small
        case .large: return assets.large ?? assets.medium ?? assets.small
        }
    }
}
