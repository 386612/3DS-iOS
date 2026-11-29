//
//  SkinManifest.swift
//  3ds2apple
//
//  The app's own record of an installed skin package: where it came from, the
//  hash of every file, which device variants/orientations it supports and the
//  import-time warnings. Written next to the extracted skin directory
//  (Application Support/ControllerSkins/<identifier>/manifest.json).
//
//  The manifest has its own schemaVersion so a later app can evolve the format
//  without re-importing the user's skins.
//

import Foundation

public struct SkinManifestFile: Codable, Equatable {
    public let name: String
    public let bytes: UInt64
    public let sha256: String

    public init(name: String, bytes: UInt64, sha256: String) {
        self.name = name
        self.bytes = bytes
        self.sha256 = sha256
    }
}

public struct SkinManifest: Codable, Equatable {
    public static let currentSchemaVersion = 1
    public static let fileName = "manifest.json"

    public var schemaVersion: Int
    public var identifier: String
    public var name: String
    public var gameTypeIdentifier: String
    public var sourceFileName: String
    public var sourceSHA256: String
    public var sourceBytes: UInt64
    public var importedAt: Date
    public var importAppVersion: String
    public var infoSHA256: String
    /// Keys are "device.variant" (for example "iphone.edgeToEdge"); values are
    /// the orientation raw values the skin provides there.
    public var variants: [String: [String]]
    public var files: [SkinManifestFile]
    public var warnings: [String]
    public var unsupportedInputs: [String]
    public var debugFlag: Bool
    public var skippedEntries: [String]

    public init(schemaVersion: Int = SkinManifest.currentSchemaVersion,
                identifier: String,
                name: String,
                gameTypeIdentifier: String,
                sourceFileName: String,
                sourceSHA256: String,
                sourceBytes: UInt64,
                importedAt: Date,
                importAppVersion: String,
                infoSHA256: String,
                variants: [String: [String]],
                files: [SkinManifestFile],
                warnings: [String] = [],
                unsupportedInputs: [String] = [],
                debugFlag: Bool = false,
                skippedEntries: [String] = []) {
        self.schemaVersion = schemaVersion
        self.identifier = identifier
        self.name = name
        self.gameTypeIdentifier = gameTypeIdentifier
        self.sourceFileName = sourceFileName
        self.sourceSHA256 = sourceSHA256
        self.sourceBytes = sourceBytes
        self.importedAt = importedAt
        self.importAppVersion = importAppVersion
        self.infoSHA256 = infoSHA256
        self.variants = variants
        self.files = files
        self.warnings = warnings
        self.unsupportedInputs = unsupportedInputs
        self.debugFlag = debugFlag
        self.skippedEntries = skippedEntries
    }

    public var totalBytes: UInt64 {
        files.reduce(0) { $0 + $1.bytes }
    }

    /// The orientations a device variant supports, e.g. ["portrait", "landscape"].
    /// The importer writes the device part lower-case ("iphone.edgeToEdge"); the
    /// enum's own spelling is accepted too so older/handwritten manifests keep
    /// working. (Before 0.3.3 the reader used only `device.rawValue`, so every
    /// list row showed "Not available on this device".)
    public func orientations(device: SkinDeviceKind, variant: SkinVariantKind) -> [String] {
        let lower = (device == .iPhone ? "iphone" : "ipad") + "." + variant.rawValue
        if let values = variants[lower] { return values }
        return variants[device.rawValue + "." + variant.rawValue] ?? []
    }

    public func supports(device: SkinDeviceKind, variant: SkinVariantKind,
                         orientation: SkinOrientationName) -> Bool {
        orientations(device: device, variant: variant).contains(orientation.rawValue)
    }
}

public enum SkinManifestIO {
    public static func encode(_ manifest: SkinManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return try encoder.encode(manifest)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not encode the skin manifest"))
        }
    }

    public static func decode(_ data: Data) throws -> SkinManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let manifest = try decoder.decode(SkinManifest.self, from: data)
            guard manifest.schemaVersion >= 1,
                  manifest.schemaVersion <= SkinManifest.currentSchemaVersion else {
                throw SkinImportError(.error(.ioFailure, "the skin manifest needs a newer version of this app"))
            }
            return manifest
        } catch let error as SkinImportError {
            throw error
        } catch {
            throw SkinImportError(.error(.ioFailure, "the skin manifest is damaged"))
        }
    }

    public static func load(from url: URL) throws -> SkinManifest {
        do {
            return try decode(Data(contentsOf: url))
        } catch let error as SkinImportError {
            throw error
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not read the skin manifest"))
        }
    }

    public static func write(_ manifest: SkinManifest,
                             to url: URL,
                             fileManager: FileManager = .default) throws {
        let data = try encode(manifest)
        let directory = url.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not create the skin folder"))
        }
        let temporary = directory.appendingPathComponent(".manifest-" + UUID().uuidString)
        do {
            try data.write(to: temporary, options: [])
            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: url)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw SkinImportError(.error(.ioFailure, "could not write the skin manifest"))
        }
    }
}
