//
//  SkinValidation.swift
//  3ds2apple
//
//  Schema and safety validation for a decoded 3DS ManicSkin / DeltaSkin
//  info.json. The validator never touches the filesystem: the caller passes the
//  set of file names the ZIP contains, so the same rules can run on a staging
//  directory, on an installed package, or in a unit test with synthetic data.
//
//  Errors block the import; warnings are shown in the import report and let the
//  skin work with a degraded feature (for example a screen mapping that falls
//  back to the user's own screen layout).
//

import CoreGraphics
import Foundation

// MARK: - Issues

public enum SkinIssueSeverity: String {
    case error
    case warning
}

public enum SkinIssueCode: String {
    // ZIP reader (SkinArchiveReader in M2)
    case notZip
    case zipDamaged
    case zipTooLarge
    case zipTooManyEntries
    case unsafePath
    case unsupportedCompression
    case missingInfoJSON
    case ioFailure
    case quotaExceeded

    // info.json
    case invalidJSON
    case invalidName
    case invalidIdentifier
    case duplicateIdentifier
    case wrongGameType
    case unsupportedDevice
    case noUsableOrientation
    case missingOrientation
    case badMappingSize
    case badScreens
    case screenAspectMismatch
    case screenOverlap
    case screenOutsideMapping
    case tooManyItems
    case badItemFrame
    case badItemInputs
    case itemOutsideMapping
    case badThumbstick
    case badExtendedEdges
    case missingAsset
    case badAssetName
    case badAssetType

    // Items that are legal but not fully imported
    case unsupportedInput
    case ignoredMenu
    case multiInput
    case itemOverlapsScreen
    case noControls
    /// A screen filter is present. The readback fallback applies it; the GPU
    /// presenter draws frames as-is, so the filter is reported as ignored there.
    case ignoredFilters
}

public struct SkinIssue: Equatable {
    public let code: SkinIssueCode
    public let severity: SkinIssueSeverity
    /// Dotted path inside info.json, for example
    /// "representations.iphone.edgeToEdge.portrait.items[3].frame".
    public let field: String?
    /// Human-readable technical detail (the UI maps the code to a localized
    /// sentence and shows this below it).
    public let detail: String

    public init(code: SkinIssueCode,
                severity: SkinIssueSeverity,
                field: String? = nil,
                detail: String) {
        self.code = code
        self.severity = severity
        self.field = field
        self.detail = detail
    }

    static func error(_ code: SkinIssueCode, _ field: String?, _ detail: String) -> SkinIssue {
        SkinIssue(code: code, severity: .error, field: field, detail: detail)
    }

    static func warning(_ code: SkinIssueCode, _ field: String?, _ detail: String) -> SkinIssue {
        SkinIssue(code: code, severity: .warning, field: field, detail: detail)
    }

    /// Convenience for import/storage failures that have no info.json field.
    static func error(_ code: SkinIssueCode, _ detail: String) -> SkinIssue {
        SkinIssue(code: code, severity: .error, field: nil, detail: detail)
    }

    static func warning(_ code: SkinIssueCode, _ detail: String) -> SkinIssue {
        SkinIssue(code: code, severity: .warning, field: nil, detail: detail)
    }
}

// MARK: - Options and report

public struct SkinValidationOptions {
    /// 3DS skins use the ManicEMU identifier or the Delta-compatible one.
    public var supportedGameTypeIdentifiers: Set<String>
    public var minimumMappingSide: Double
    public var maximumMappingSide: Double
    public var maximumItemsPerOrientation: Int
    /// Relative tolerance for a screen outputFrame that does not keep the
    /// console screen's 5:3 / 4:3 shape.
    public var screenAspectTolerance: Double
    public var maximumExtendedEdge: Double
    public var allowedAssetExtensions: Set<String>

    public init(
        supportedGameTypeIdentifiers: Set<String> = [
            "public.aoshuang.game.3ds",
            "com.rileytestut.delta.game.3ds"
        ],
        minimumMappingSide: Double = 100,
        maximumMappingSide: Double = 4096,
        maximumItemsPerOrientation: Int = 96,
        screenAspectTolerance: Double = 0.03,
        maximumExtendedEdge: Double = 1024,
        allowedAssetExtensions: Set<String> = ["pdf", "png"]
    ) {
        self.supportedGameTypeIdentifiers = supportedGameTypeIdentifiers
        self.minimumMappingSide = minimumMappingSide
        self.maximumMappingSide = maximumMappingSide
        self.maximumItemsPerOrientation = maximumItemsPerOrientation
        self.screenAspectTolerance = screenAspectTolerance
        self.maximumExtendedEdge = maximumExtendedEdge
        self.allowedAssetExtensions = allowedAssetExtensions
    }

    public static let standard = SkinValidationOptions()
}

public struct SkinValidatedVariant: Equatable {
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

public struct SkinValidationReport {
    public let info: SkinInfo
    public let errors: [SkinIssue]
    public let warnings: [SkinIssue]
    /// Device variants that could be used (warnings allowed).
    public let usableVariants: [SkinValidatedVariant]

    public init(info: SkinInfo,
                errors: [SkinIssue],
                warnings: [SkinIssue],
                usableVariants: [SkinValidatedVariant]) {
        self.info = info
        self.errors = errors
        self.warnings = warnings
        self.usableVariants = usableVariants
    }

    public var isUsable: Bool {
        errors.isEmpty && !usableVariants.isEmpty
    }

    public var allIssues: [SkinIssue] {
        errors + warnings
    }
}

// MARK: - Validator

public enum SkinValidator {
    public static func validate(
        info: SkinInfo,
        packageFiles: Set<String>,
        options: SkinValidationOptions = .standard
    ) -> SkinValidationReport {
        var errors: [SkinIssue] = []
        var warnings: [SkinIssue] = []
        var usableVariants: [SkinValidatedVariant] = []

        validateIdentity(info: info,
                         options: options,
                         errors: &errors,
                         warnings: &warnings)

        for device in SkinDeviceKind.allCases {
            guard let representations = info.representations?.device(device) else { continue }
            for variantKind in SkinVariantKind.allCases
            where variantKind.isSupported(on: device) {
                guard let variant = representations.variant(variantKind) else { continue }
                let orientations = variant.availableOrientations
                if orientations.isEmpty {
                    warnings.append(.warning(
                        .missingOrientation,
                        "representations.\(device.rawValue).\(variantKind.rawValue)",
                        "the variant has no portrait or landscape item and is ignored"
                    ))
                    continue
                }
                for orientationName in orientations {
                    guard let orientation = variant.orientation(orientationName) else { continue }
                    validateOrientation(
                        orientation,
                        device: device,
                        variant: variantKind,
                        orientationName: orientationName,
                        packageFiles: packageFiles,
                        options: options,
                        errors: &errors,
                        warnings: &warnings
                    )
                }
                usableVariants.append(
                    SkinValidatedVariant(device: device,
                                         variant: variantKind,
                                         orientations: orientations)
                )
            }
        }

        if usableVariants.isEmpty {
            errors.append(.error(
                .unsupportedDevice,
                "representations",
                "the skin has no iPhone (edgeToEdge/standard) or iPad (standard) layout"
            ))
        }

        return SkinValidationReport(info: info,
                                    errors: errors,
                                    warnings: warnings,
                                    usableVariants: usableVariants)
    }

    /// Decodes and validates in one call (the importer and the tests use this;
    /// the store validates an already decoded copy).
    public static func validate(
        infoJSON data: Data,
        packageFiles: Set<String>,
        options: SkinValidationOptions = .standard
    ) throws -> SkinValidationReport {
        let info = try SkinParser.decodeInfoJSON(data)
        return validate(info: info, packageFiles: packageFiles, options: options)
    }

    // MARK: Identity

    public static func identifierIsValid(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, identifier.count <= 128 else { return false }
        guard identifier.contains(".") else { return false }
        guard !identifier.hasPrefix("."), !identifier.hasPrefix("-") else { return false }
        guard !identifier.contains("..") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard identifier.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        return true
    }

    public static func sanitizedName(_ name: String?) -> String? {
        guard let name = name else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { return nil }
        let hasControl = trimmed.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        guard !hasControl else { return nil }
        return trimmed
    }

    private static func validateIdentity(info: SkinInfo,
                                         options: SkinValidationOptions,
                                         errors: inout [SkinIssue],
                                         warnings: inout [SkinIssue]) {
        if sanitizedName(info.name) == nil {
            errors.append(.error(.invalidName, "name",
                                 "the name must be 1...80 characters without control characters"))
        }

        let identifier = info.identifier ?? ""
        if !identifierIsValid(identifier) {
            errors.append(.error(
                .invalidIdentifier,
                "identifier",
                "expected a reverse-DNS identifier made of letters, digits, '.', '_' and '-' (1...128 characters)"
            ))
        }

        let gameType = (info.gameTypeIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !options.supportedGameTypeIdentifiers.contains(gameType) {
            errors.append(.error(
                .wrongGameType,
                "gameTypeIdentifier",
                "expected one of \(options.supportedGameTypeIdentifiers.sorted().joined(separator: ", ")), got '\(gameType)'"
            ))
        }

        if info.debug == true {
            warnings.append(.warning(.invalidJSON, "debug",
                                     "debug mode is ignored; the app never draws debug hit boxes"))
        }
    }

    // MARK: Orientations

    private static func validateOrientation(
        _ orientation: SkinOrientation,
        device: SkinDeviceKind,
        variant: SkinVariantKind,
        orientationName: SkinOrientationName,
        packageFiles: Set<String>,
        options: SkinValidationOptions,
        errors: inout [SkinIssue],
        warnings: inout [SkinIssue]
    ) {
        let base = "representations.\(device.rawValue).\(variant.rawValue).\(orientationName.rawValue)"

        guard let mapping = orientation.mappingSize else {
            errors.append(.error(.badMappingSize, base + ".mappingSize", "mappingSize is missing"))
            return
        }
        guard mapping.isValidMapping else {
            errors.append(.error(
                .badMappingSize,
                base + ".mappingSize",
                "mappingSize must be finite and between \(Int(options.minimumMappingSide)) and \(Int(options.maximumMappingSide))"
            ))
            return
        }

        validateAssets(orientation.assets,
                       field: base + ".assets",
                       packageFiles: packageFiles,
                       options: options,
                       errors: &errors,
                       warnings: &warnings)

        validateItems(orientation.items,
                      orientation: orientation,
                      mapping: mapping,
                      field: base + ".items",
                      packageFiles: packageFiles,
                      options: options,
                      errors: &errors,
                      warnings: &warnings)

        validateScreens(orientation.screens,
                        mapping: mapping,
                        field: base + ".screens",
                        options: options,
                        errors: &errors,
                        warnings: &warnings)
    }

    // MARK: Assets

    private static func validateAssets(_ assets: SkinAssets?,
                                       field: String,
                                       packageFiles: Set<String>,
                                       options: SkinValidationOptions,
                                       errors: inout [SkinIssue],
                                       warnings: inout [SkinIssue]) {
        guard let assets = assets else {
            errors.append(.error(.missingAsset, field, "the orientation has no background artwork"))
            return
        }
        if assets.resizable == nil, assets.small == nil, assets.medium == nil, assets.large == nil {
            errors.append(.error(.missingAsset, field, "the orientation has no background artwork"))
            return
        }
        if let resizable = assets.resizable {
            checkAsset(name: resizable,
                       expectedExtensions: ["pdf"],
                       field: field + ".resizable",
                       packageFiles: packageFiles,
                       options: options,
                       errors: &errors)
        }
        for (name, key) in [(assets.small, "small"), (assets.medium, "medium"), (assets.large, "large")] {
            guard let name = name else { continue }
            checkAsset(name: name,
                       expectedExtensions: ["png"],
                       field: field + "." + key,
                       packageFiles: packageFiles,
                       options: options,
                       errors: &errors)
        }
    }

    // MARK: Items

    private static func validateItems(_ items: [SkinItem],
                                      orientation: SkinOrientation,
                                      mapping: SkinSize,
                                      field: String,
                                      packageFiles: Set<String>,
                                      options: SkinValidationOptions,
                                      errors: inout [SkinIssue],
                                      warnings: inout [SkinIssue]) {
        if items.count > options.maximumItemsPerOrientation {
            errors.append(.error(.tooManyItems, field,
                                 "the orientation has \(items.count) items; the limit is \(options.maximumItemsPerOrientation)"))
        }

        var recognisedControls = 0
        for (index, item) in items.enumerated() {
            let itemField = field + "[\(index)]"
            let frame = item.frame
            if !frame.isFinite || !frame.hasPositiveSize {
                errors.append(.error(.badItemFrame, itemField + ".frame",
                                     "frame must be finite with a positive width and height"))
                continue
            }
            let margin = 0.25
            if frame.x < -mapping.width * margin || frame.y < -mapping.height * margin
                || frame.x + frame.width > mapping.width * (1 + margin)
                || frame.y + frame.height > mapping.height * (1 + margin) {
                warnings.append(.warning(
                    .itemOutsideMapping, itemField + ".frame",
                    "the item lies mostly outside mappingSize and will be clamped"
                ))
            }

            let names = item.inputs.allInputNames
            if names.isEmpty {
                errors.append(.error(.badItemInputs, itemField + ".inputs",
                                     "the item has no usable inputs"))
            }
            for name in names {
                if SkinInputVocabulary.isTouchInput(name) { continue }
                if SkinInputVocabulary.control(for: name) != nil
                    || SkinInputVocabulary.analogControl(for: name) != nil {
                    recognisedControls += 1
                    continue
                }
                // A standard D-pad's values are direction names ("up","down" and
                // the dpadUp spelling), not button names: they are part of the
                // D-pad item, not an unsupported input (0.5.1 beta4 report).
                if SkinInputVocabulary.isDpadDirection(name) {
                    recognisedControls += 1
                    continue
                }
                let text: String
                if SkinInputVocabulary.extendedFunctionInputs.contains(name) {
                    text = "'\(name)' is a ManicEMU function key; this app ignores it"
                } else {
                    text = "'\(name)' is not a control this app knows"
                }
                warnings.append(.warning(.unsupportedInput, itemField + ".inputs", text))
            }

            if let asset = item.asset {
                if let normal = asset.normal {
                    checkAsset(name: normal,
                               expectedExtensions: options.allowedAssetExtensions,
                               field: itemField + ".asset.normal",
                               packageFiles: packageFiles,
                               options: options,
                               errors: &errors)
                }
                if let selected = asset.selected {
                    checkAsset(name: selected,
                               expectedExtensions: options.allowedAssetExtensions,
                               field: itemField + ".asset.selected",
                               packageFiles: packageFiles,
                               options: options,
                               errors: &errors)
                }
            }

            if let thumbstick = item.thumbstick {
                if !thumbstick.isValid {
                    errors.append(.error(.badThumbstick, itemField + ".thumbstick",
                                         "the thumbstick needs a name and positive width/height"))
                } else {
                    checkAsset(name: thumbstick.name,
                               expectedExtensions: options.allowedAssetExtensions,
                               field: itemField + ".thumbstick.name",
                               packageFiles: packageFiles,
                               options: options,
                               errors: &errors)
                }
            }

            if let edges = item.extendedEdges {
                if !edges.isFinite || edges.maximum > options.maximumExtendedEdge {
                    errors.append(.error(
                        .badExtendedEdges, itemField + ".extendedEdges",
                        "extendedEdges must be finite and at most \(Int(options.maximumExtendedEdge)) points"
                    ))
                }
            }
        }

        if recognisedControls == 0 {
            warnings.append(.warning(.noControls, field,
                                     "no control of this orientation could be mapped"))
        }

        if let edges = orientation.extendedEdges,
           !edges.isFinite || edges.maximum > options.maximumExtendedEdge {
            let base = field.replacingOccurrences(of: ".items", with: "")
            errors.append(.error(
                .badExtendedEdges, base + ".extendedEdges",
                "extendedEdges must be finite and at most \(Int(options.maximumExtendedEdge)) points"
            ))
        }
    }

    // MARK: Screens

    public static let topScreenAspect: Double = 400.0 / 240.0
    public static let bottomScreenAspect: Double = 320.0 / 240.0

    private static func validateScreens(_ screens: [SkinScreen]?,
                                        mapping: SkinSize,
                                        field: String,
                                        options: SkinValidationOptions,
                                        errors: inout [SkinIssue],
                                        warnings: inout [SkinIssue]) {
        let screens = screens ?? []
        if screens.isEmpty {
            warnings.append(.warning(.badScreens, field,
                                     "no screen mapping: skin artwork can still be drawn but the game screens keep the user's layout"))
            return
        }
        if screens.count > 2 {
            errors.append(.error(.badScreens, field,
                                 "a 3DS skin needs at most two screens (top and bottom)"))
            return
        }
        if screens.count == 1 {
            warnings.append(.warning(.badScreens, field,
                                     "only one screen is mapped; the artwork screen layout is unavailable"))
        }

        // 3DS: only outputFrame is validated/used. inputFrame is a DS-style
        // framebuffer crop in many 3DS skins (e.g. 300x400) and must never be
        // compared with the console aspect or reject the skin (0.5.1 beta6
        // regression).
        for (index, screen) in screens.enumerated() {
            let screenField = field + "[\(index)].outputFrame"
            let rect = screen.outputFrame
            if !rect.isFinite || !rect.hasPositiveSize {
                errors.append(.error(.badScreens, screenField,
                                     "outputFrame must be finite with a positive width and height"))
                continue
            }
            let margin = 0.02
            if rect.x < -mapping.width * margin || rect.y < -mapping.height * margin
                || rect.x + rect.width > mapping.width * (1 + margin)
                || rect.y + rect.height > mapping.height * (1 + margin) {
                warnings.append(.warning(
                    .screenOutsideMapping, screenField,
                    "outputFrame extends past mappingSize and will be clamped"
                ))
            }
            if let filters = screen.filters, !filters.isEmpty {
                warnings.append(.warning(
                    .ignoredFilters,
                    field + "[\(index)].filters",
                    "screen filters are applied only on the readback fallback path; the GPU presenter draws the screen unfiltered"
                ))
            }
            let expected = index == 0 ? topScreenAspect : bottomScreenAspect
            if rect.aspect > 0, abs(rect.aspect / expected - 1) > options.screenAspectTolerance {
                warnings.append(.warning(
                    .screenAspectMismatch, screenField,
                    "aspect \(String(format: "%.3f", rect.aspect)) differs from the console's \(String(format: "%.3f", expected)); the picture is stretched to the skin rectangle"
                ))
            }
        }

        if screens.count >= 2 {
            let first = screens[0].outputFrame.cgRect
            let second = screens[1].outputFrame.cgRect
            let intersection = first.intersection(second)
            if !intersection.isNull {
                let smaller = min(first.width * first.height, second.width * second.height)
                let ratio = smaller > 0 ? (intersection.width * intersection.height) / smaller : 0
                if ratio > 0.05 {
                    warnings.append(.warning(.screenOverlap, field,
                                             "the two screen rectangles overlap; the importer will not use them"))
                }
            }
        }
    }

    // MARK: Asset names

    private static func checkAsset(name: String,
                                   expectedExtensions: Set<String>,
                                   field: String,
                                   packageFiles: Set<String>,
                                   options: SkinValidationOptions,
                                   errors: inout [SkinIssue]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed != name {
            errors.append(.error(.badAssetName, field, "the asset name is empty or padded with whitespace"))
            return
        }
        guard trimmed.count <= 255,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains(":"),
              trimmed != ".",
              trimmed != "..",
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 }) else {
            errors.append(.error(.badAssetName, field, "the asset name is not a safe flat file name"))
            return
        }
        let ext = (trimmed as NSString).pathExtension.lowercased()
        guard expectedExtensions.contains(ext) else {
            errors.append(.error(.badAssetType, field,
                                 "expected \(expectedExtensions.sorted().joined(separator: "/")), got '.\(ext)'"))
            return
        }
        guard options.allowedAssetExtensions.contains(ext) else {
            errors.append(.error(.badAssetType, field, "the file type '.\(ext)' is not allowed"))
            return
        }
        if !packageFiles.contains(trimmed) {
            errors.append(.error(.missingAsset, field, "the package does not contain '\(trimmed)'"))
        }
    }
}
