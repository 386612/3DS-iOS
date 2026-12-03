//
//  SkinStore.swift
//  3ds2apple
//
//  Installed-skin storage: import a ZIP through SkinArchiveReader, validate the
//  info.json, write a manifest with hashes, install atomically (staging folder
//  renamed into place, the previous version moved to a trash folder), list,
//  verify and delete packages, and enforce the skin quota.
//
//  The store never reads or writes anything outside its root directory and the
//  source archive the caller passes in.
//

import Foundation

// MARK: - Limits

public struct SkinStoreLimits: Equatable {
    public var maximumSkins: Int
    public var maximumTotalBytes: UInt64
    public var archiveLimits: SkinArchiveLimits

    public init(maximumSkins: Int = 50,
                maximumTotalBytes: UInt64 = 256 * 1024 * 1024,
                archiveLimits: SkinArchiveLimits = .standard) {
        self.maximumSkins = maximumSkins
        self.maximumTotalBytes = maximumTotalBytes
        self.archiveLimits = archiveLimits
    }

    public static let standard = SkinStoreLimits()
}

// MARK: - Installed skin

public struct SkinInstalledSkin: Equatable {
    public let manifest: SkinManifest
    public let containerURL: URL

    public init(manifest: SkinManifest, containerURL: URL) {
        self.manifest = manifest
        self.containerURL = containerURL
    }

    public var identifier: String { manifest.identifier }
    public var name: String { manifest.name }
    public var skinDirectoryURL: URL {
        containerURL.appendingPathComponent("skin", isDirectory: true)
    }
    public var manifestURL: URL {
        containerURL.appendingPathComponent(SkinManifest.fileName, isDirectory: false)
    }

    public func assetURL(for name: String) -> URL? {
        guard Self.isSafeAssetName(name) else { return nil }
        return skinDirectoryURL.appendingPathComponent(name, isDirectory: false)
    }

    public static func isSafeAssetName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 255,
              !name.contains("/"), !name.contains("\\"),
              name != ".", name != ".." else { return false }
        return !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    }
}

public struct SkinVerifyReport: Equatable {
    public let identifier: String
    public let issues: [SkinIssue]

    public init(identifier: String, issues: [SkinIssue]) {
        self.identifier = identifier
        self.issues = issues
    }

    public var isValid: Bool { issues.isEmpty }
}

public struct SkinImportResult {
    public let installed: SkinInstalledSkin
    public let report: SkinValidationReport
    public let archive: SkinArchiveContents
    public let replacedExisting: Bool

    public init(installed: SkinInstalledSkin,
                report: SkinValidationReport,
                archive: SkinArchiveContents,
                replacedExisting: Bool) {
        self.installed = installed
        self.report = report
        self.archive = archive
        self.replacedExisting = replacedExisting
    }
}

// MARK: - Store

public final class SkinStore {
    public let rootDirectory: URL
    public let limits: SkinStoreLimits
    private let fileManager: FileManager

    public init(rootDirectory: URL,
                limits: SkinStoreLimits = .standard,
                fileManager: FileManager = .default) {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.limits = limits
        self.fileManager = fileManager
    }

    public var stagingRoot: URL {
        rootDirectory.appendingPathComponent(".staging", isDirectory: true)
    }

    public var trashRoot: URL {
        rootDirectory.appendingPathComponent(".trash", isDirectory: true)
    }

    // MARK: Listing

    public func listSkins() -> [SkinInstalledSkin] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var skins: [SkinInstalledSkin] = []
        for entry in entries {
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDirectory else { continue }
            let name = entry.lastPathComponent
            guard !name.hasPrefix(".") else { continue }
            guard let manifest = try? SkinManifestIO.load(
                from: entry.appendingPathComponent(SkinManifest.fileName, isDirectory: false)
            ) else {
                continue
            }
            guard manifest.identifier == name,
                  SkinValidator.identifierIsValid(manifest.identifier) else {
                continue
            }
            skins.append(SkinInstalledSkin(manifest: manifest, containerURL: entry))
        }
        skins.sort { lhs, rhs in
            let left = lhs.manifest.name.lowercased()
            let right = rhs.manifest.name.lowercased()
            if left != right { return left < right }
            return lhs.identifier < rhs.identifier
        }
        return skins
    }

    public func skin(identifier: String) -> SkinInstalledSkin? {
        guard SkinValidator.identifierIsValid(identifier) else { return nil }
        let containerURL = rootDirectory.appendingPathComponent(identifier, isDirectory: true)
        let manifestURL = containerURL.appendingPathComponent(SkinManifest.fileName, isDirectory: false)
        guard fileManager.fileExists(atPath: manifestURL.path),
              let manifest = try? SkinManifestIO.load(from: manifestURL),
              manifest.identifier == identifier else {
            return nil
        }
        return SkinInstalledSkin(manifest: manifest, containerURL: containerURL)
    }

    public func packageFiles(identifier: String) -> Set<String>? {
        skin(identifier: identifier).map { Set($0.manifest.files.map { $0.name }) }
    }

    /// The directory holding the extracted info.json and the artwork, for a
    /// renderer that already validated the skin.
    public func packageDirectory(identifier: String) -> URL? {
        skin(identifier: identifier)?.skinDirectoryURL
    }

    public func totalInstalledBytes() -> UInt64 {
        listSkins().reduce(0) { $0 + $1.manifest.totalBytes }
    }

    // MARK: Import

    public func importSkin(from archiveURL: URL,
                           sourceFileName: String? = nil,
                           appVersion: String = "0") throws -> SkinImportResult {
        try ensureDirectories()
        try cleanupStaleFolders()

        let sourceBytes: UInt64
        do {
            let values = try archiveURL.resourceValues(forKeys: [.fileSizeKey])
            sourceBytes = UInt64(values.fileSize ?? 0)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not read the selected file"))
        }
        guard sourceBytes > 0 else {
            throw SkinImportError(.error(.notZip, "the selected file is empty"))
        }
        guard sourceBytes <= limits.archiveLimits.maximumArchiveBytes else {
            throw SkinImportError(.error(.zipTooLarge, "the skin archive is too large"))
        }

        let staging = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not create the staging folder"))
        }
        var committed = false
        defer {
            if !committed { try? fileManager.removeItem(at: staging) }
        }

        let skinDirectory = staging.appendingPathComponent("skin", isDirectory: true)
        let contents = try SkinArchiveReader.extract(from: archiveURL,
                                                     to: skinDirectory,
                                                     limits: limits.archiveLimits,
                                                     fileManager: fileManager)

        let info: SkinInfo
        do {
            info = try SkinParser.decodeInfoJSON(contents.infoJSONData)
        } catch let error as SkinDocumentError {
            throw SkinImportError(.error(.invalidJSON, error.localizedDescription))
        } catch {
            throw SkinImportError(.error(.invalidJSON, "the skin info.json could not be decoded"))
        }

        let report = SkinValidator.validate(info: info, packageFiles: contents.fileNames)
        guard report.isUsable else {
            var issues = report.errors
            if issues.isEmpty {
                issues.append(.error(.unsupportedDevice, "the skin has no usable layout"))
            }
            throw SkinImportError(issues: issues)
        }
        guard let identifier = info.identifier, SkinValidator.identifierIsValid(identifier) else {
            throw SkinImportError(.error(.invalidIdentifier, "the skin identifier is not usable"))
        }

        let installed = listSkins()
        let alreadyInstalled = installed.contains { $0.identifier == identifier }
        if !alreadyInstalled, installed.count >= limits.maximumSkins {
            throw SkinImportError(.error(.quotaExceeded,
                                         "at most " + String(limits.maximumSkins) + " skins can be installed"))
        }
        let usedBytes = installed
            .filter { $0.identifier != identifier }
            .reduce(UInt64(0)) { $0 + $1.manifest.totalBytes }
        guard usedBytes + contents.totalBytes <= limits.maximumTotalBytes else {
            throw SkinImportError(.error(.quotaExceeded, "the skins folder has reached its size limit"))
        }

        let sourceHash: String
        do {
            sourceHash = try SkinHashing.sha256(fileAt: archiveURL)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not checksum the skin archive"))
        }

        var variants: [String: [String]] = [:]
        for validated in report.usableVariants {
            let deviceKey = validated.device == .iPhone ? "iphone" : "ipad"
            variants[deviceKey + "." + validated.variant.rawValue] =
                validated.orientations.map { $0.rawValue }
        }
        let manifest = SkinManifest(
            identifier: identifier,
            name: SkinValidator.sanitizedName(info.name) ?? identifier,
            gameTypeIdentifier: info.gameTypeIdentifier ?? "",
            sourceFileName: sourceFileName ?? archiveURL.lastPathComponent,
            sourceSHA256: sourceHash,
            sourceBytes: sourceBytes,
            importedAt: Date(),
            importAppVersion: appVersion,
            infoSHA256: SkinHashing.sha256(contents.infoJSONData),
            variants: variants,
            files: contents.files.map { SkinManifestFile(name: $0.name, bytes: $0.bytes, sha256: $0.sha256) },
            warnings: report.warnings.map { $0.code.rawValue + ": " + $0.detail },
            unsupportedInputs: Self.unsupportedInputs(in: info),
            debugFlag: info.debug ?? false,
            skippedEntries: contents.skippedEntries
        )
        try SkinManifestIO.write(manifest,
                                 to: staging.appendingPathComponent(SkinManifest.fileName, isDirectory: false),
                                 fileManager: fileManager)

        let finalURL = rootDirectory.appendingPathComponent(identifier, isDirectory: true)
        var replacedExisting = false
        var backupURL: URL?
        if fileManager.fileExists(atPath: finalURL.path) {
            let backup = trashRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try fileManager.moveItem(at: finalURL, to: backup)
            } catch {
                throw SkinImportError(.error(.ioFailure, "could not replace the installed skin"))
            }
            backupURL = backup
            replacedExisting = true
        }
        do {
            try fileManager.moveItem(at: staging, to: finalURL)
            committed = true
        } catch {
            if let backup = backupURL {
                try? fileManager.moveItem(at: backup, to: finalURL)
            }
            throw SkinImportError(.error(.ioFailure, "could not install the skin"))
        }
        if let backup = backupURL {
            try? fileManager.removeItem(at: backup)
        }

        return SkinImportResult(
            installed: SkinInstalledSkin(manifest: manifest, containerURL: finalURL),
            report: report,
            archive: contents,
            replacedExisting: replacedExisting
        )
    }

    // MARK: Delete

    public func deleteSkin(identifier: String) throws {
        guard SkinValidator.identifierIsValid(identifier) else {
            throw SkinImportError(.error(.invalidIdentifier, "the skin identifier is not usable"))
        }
        let containerURL = rootDirectory.appendingPathComponent(identifier, isDirectory: true)
        guard fileManager.fileExists(atPath: containerURL.path) else { return }
        do {
            try fileManager.removeItem(at: containerURL)
        } catch {
            throw SkinImportError(.error(.ioFailure, "could not delete the skin"))
        }
    }

    // MARK: Verify

    public func verify(identifier: String) throws -> SkinVerifyReport {
        guard let installed = skin(identifier: identifier) else {
            return SkinVerifyReport(identifier: identifier,
                                    issues: [.error(.ioFailure, "the skin is not installed")])
        }
        var issues: [SkinIssue] = []
        for file in installed.manifest.files {
            guard installed.assetURL(for: file.name) != nil else {
                issues.append(.error(.badAssetName, "the manifest contains an unsafe file name"))
                continue
            }
            let url = installed.skinDirectoryURL.appendingPathComponent(file.name, isDirectory: false)
            guard fileManager.fileExists(atPath: url.path) else {
                issues.append(.error(.missingAsset, "the package is missing " + file.name))
                continue
            }
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let bytes = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            guard bytes == file.bytes else {
                issues.append(.error(.missingAsset, file.name + " has the wrong size"))
                continue
            }
            if file.name == "info.json",
               let data = try? Data(contentsOf: url),
               SkinHashing.sha256(data) != file.sha256 {
                issues.append(.error(.missingAsset, "info.json changed since it was imported"))
            }
        }
        return SkinVerifyReport(identifier: identifier, issues: issues)
    }

    // MARK: Private

    private func ensureDirectories() throws {
        for directory in [rootDirectory, stagingRoot, trashRoot] {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw SkinImportError(.error(.ioFailure, "could not create the skins folder"))
            }
        }
    }

    private func cleanupStaleFolders() throws {
        for directory in [stagingRoot, trashRoot] {
            guard let entries = try? fileManager.contentsOfDirectory(at: directory,
                                                                     includingPropertiesForKeys: nil) else {
                continue
            }
            for entry in entries {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    private static func unsupportedInputs(in info: SkinInfo) -> [String] {
        var names = Set<String>()
        for device in SkinDeviceKind.allCases {
            guard let representations = info.representations?.device(device) else { continue }
            for kind in SkinVariantKind.allCases where kind.isSupported {
                guard let variant = representations.variant(kind) else { continue }
                for orientationName in variant.availableOrientations {
                    guard let orientation = variant.orientation(orientationName) else { continue }
                    for item in orientation.items {
                        for name in item.inputs.allInputNames {
                            if SkinInputVocabulary.isDpadDirection(name) { continue }
                            if SkinInputVocabulary.control(for: name) == nil,
                               SkinInputVocabulary.analogControl(for: name) == nil,
                               !SkinInputVocabulary.isTouchInput(name) {
                                names.insert(name)
                            }
                        }
                    }
                }
            }
        }
        return names.sorted()
    }
}
