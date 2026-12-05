//
//  SingleGameIpaExport.swift
//  3ds2apple macOS launcher
//
//  Library "Export IPA": one unsigned single-game IPA composed from the pinned
//  shell template. The template is unpacked (unzip), the game's GamePack, its own
//  ROM (Roms/<TITLEID>.<ext>) and a single-game GameCatalog.json with autoLaunch +
//  romFile are written into the app bundle, the template AppIcon*.png files are
//  replaced with the ROM's SMDH cover (NSImage), and the result is zipped back
//  with ditto. Nothing is signed, installed or uploaded; the user signs it with
//  Sideloadly/AltStore. The IPA contains the user's own game data, so it stays in
//  the local portable workspace and must never be uploaded or shared.
//

import AppKit
import CryptoKit
import Foundation

/// Result of one unsigned single-game IPA export.
struct SingleGameIpaExportResult: Equatable {
    var ipaPath: String
    var sha256: String
    var bytes: Int64
    var replacedIcons: Int
    var warnings: [String]
    /// Size of the embedded game data (the user's own ROM).
    var romBytes: Int64 = 0
    /// Bundle-relative path of the embedded data (Roms/<TITLEID>.<ext>).
    var romRelativePath: String = ""
    /// Estimated final IPA size (template + pack + ROM + bundle data).
    var estimatedBytes: Int64 = 0
    /// True when the embedded update is the AOT GamePack's source.
    var updateIncluded: Bool = false
    /// Number of embedded decrypted DLC CIAs.
    var dlcCount: Int = 0
    /// Sum of the embedded update/DLC bytes.
    var bundleDataBytes: Int64 = 0
}

/// One decrypted update CIA to embed in the single-game IPA (0.6 bundle data).
/// It must be the update the AOT GamePack was compiled from.
struct SingleGameIpaUpdateFile: Equatable {
    var path: String
    var titleID: String
    var version: Int
    var bytes: Int64
    var sha256: String
}

/// One decrypted DLC CIA to embed in the single-game IPA (data-only).
struct SingleGameIpaDlcFile: Equatable {
    var path: String
    var titleID: String
    var version: Int
    var bytes: Int64
    var sha256: String
}

/// Optional update/DLC data a single-game IPA carries (0.6 GameData/ layout).
struct SingleGameIpaBundlePayload: Equatable {
    var update: SingleGameIpaUpdateFile?
    var dlcFiles: [SingleGameIpaDlcFile]

    static let none = SingleGameIpaBundlePayload(update: nil, dlcFiles: [])

    var hasPayload: Bool { update != nil || !dlcFiles.isEmpty }
    var payloadBytes: Int64 {
        (update?.bytes ?? 0) + dlcFiles.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
    }
}

/// Composes the unsigned single-game IPA on this Mac. The launcher only
/// orchestrates unzip/ditto and NSImage; the pack CLI writes the catalogue.
final class SingleGameIpaExporter {
    private let runner: CommandRunning
    private let fileManager = FileManager.default

    init(runner: CommandRunning) {
        self.runner = runner
    }

    /// "TITLE_ID-English game name.ipa" (0.2.2-beta4; no slug/version/"unsigned").
    /// A user-typed save file name is kept verbatim by the caller.
    static func outputFileName(displayName: String, titleID: String) -> String {
        GameFileNaming.ipaFileName(displayName: displayName, titleID: titleID)
    }

    /// ROM extensions the runtime boots and the builder catalogue accepts.
    static let romExtensions = ["cci", "3ds", "ncch", "cxi", "cia"]

    /// Canonical bundle-relative ROM path: Roms/<TITLEID>.<lowercase ext>.
    static func romRelativePath(titleID: String, extensionName: String) -> String {
        "Roms/" + titleID.uppercased() + "." + extensionName.lowercased()
    }

    /// 0.6 single-game IPA bundle data: GameData/<TITLEID>/{update.cia,dlc/}.
    static let gameDataDirectoryName = "GameData"
    /// First shell template version that understands bundle update/DLC data.
    static let bundleDataMinimumShellVersion = "0.6.0"
    /// A single-game IPA above this estimated size warns the user (2 GiB).
    static let warningIpaBytes: Int64 = 2 * 1024 * 1024 * 1024
    /// A single-game IPA above this estimated size needs explicit confirmation (4 GiB).
    static let confirmIpaBytes: Int64 = 4 * 1024 * 1024 * 1024
    /// Maximum DLC CIAs one IPA may embed (the runtime's load limit).
    static let maxBundledDlcFiles = 64

    static func gameDataRelativePath(titleID: String) -> String {
        gameDataDirectoryName + "/" + titleID.uppercased()
    }

    static func updateRelativePath(titleID: String) -> String {
        gameDataRelativePath(titleID: titleID) + "/update.cia"
    }

    static func dlcDirectoryRelativePath(titleID: String) -> String {
        gameDataRelativePath(titleID: titleID) + "/dlc"
    }

    static func dlcRelativePath(titleID: String, dlcTitleID: String) -> String {
        dlcDirectoryRelativePath(titleID: titleID) + "/" + dlcTitleID.uppercased() + ".cia"
    }

    /// Whether the shell template version can run a single-game IPA with bundle
    /// update/DLC data (0.6+); older shells ignore the catalogue fields.
    static func shellVersionAllowsBundleData(_ version: String?) -> Bool {
        guard let version, let candidate = semverCore(version), let minimum = semverCore(bundleDataMinimumShellVersion) else {
            return false
        }
        if candidate.major != minimum.major { return candidate.major > minimum.major }
        if candidate.minor != minimum.minor { return candidate.minor > minimum.minor }
        return candidate.patch >= minimum.patch
    }

    private static func semverCore(_ version: String) -> (major: Int, minor: Int, patch: Int)? {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        if let dash = text.firstIndex(of: "-") { text = String(text[..<dash]) }
        let parts = text.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        return (parts[0], parts[1], parts[2])
    }

    /// Estimated final IPA size: template + pack + ROM + bundle data, plus a
    /// small (2% + 1 MiB) overhead, matching the Windows launcher's estimate.
    static func estimateBytes(
        templateBytes: Int64,
        packBytes: Int64,
        romBytes: Int64,
        bundleData: SingleGameIpaBundlePayload?
    ) -> Int64 {
        let total = max(0, templateBytes) + max(0, packBytes) + max(0, romBytes) + (bundleData?.payloadBytes ?? 0)
        return total + total / 50 + (1 << 20)
    }

    /// Catalogue fields the iOS shell's schema-2 contract expects for bundle data.
    /// Field names are fixed: updateFile/updateAOT/updateVersion/updateSha256,
    /// dlcFiles[file,titleID,version,bytes,sha256] and dlcDir.
    static func catalogBundleFields(titleID: String, bundleData: SingleGameIpaBundlePayload) -> [String: Any] {
        var fields: [String: Any] = [:]
        if let update = bundleData.update {
            fields["updateFile"] = updateRelativePath(titleID: titleID)
            fields["updateAOT"] = true
            fields["updateVersion"] = update.version
            fields["updateSha256"] = update.sha256.lowercased()
        }
        if !bundleData.dlcFiles.isEmpty {
            fields["dlcFiles"] = bundleData.dlcFiles.map { dlc in
                [
                    "file": dlcRelativePath(titleID: titleID, dlcTitleID: dlc.titleID),
                    "titleID": dlc.titleID.uppercased(),
                    "version": dlc.version,
                    "bytes": dlc.bytes,
                    "sha256": dlc.sha256.lowercased(),
                ] as [String: Any]
            }
            fields["dlcDir"] = dlcDirectoryRelativePath(titleID: titleID)
        }
        return fields
    }

    /// ditto arguments for the unsigned single-game IPA. Level 1 (Fastest) matches
    /// the Windows/Linux single-game compression policy; ditto exposes the level for
    /// the whole PKZip archive, so shell/pack entries also use level 1 (unlike the
    /// Windows per-entry override, which keeps them at Optimal). Measured on the
    /// macOS build VM: 304 MB ROM + 60 MB pack, level 1 saves ~11% wall over ditto's
    /// default level with ~0.5% IPA size growth on already-compressed ROM data.
    static func archiveArguments(outputPath: String) -> [String] {
        ["-c", "-k", "--zlibCompressionLevel", "1", "--sequesterRsrc", "--keepParent", "Payload", outputPath]
    }

    func export(
        shellTemplateIpaPath: String,
        packPath: String,
        titleID: String,
        displayName: String,
        displayNames: [String: String]? = nil,
        coverPath: String?,
        romPath: String,
        version: String,
        outputDirectory: String,
        outputFileName: String? = nil,
        bundleData: SingleGameIpaBundlePayload? = nil,
        allowLargeIpa: Bool = false,
        writeCatalog: (String, String) async throws -> Void,
        onLine: @escaping (LogLevel, String) -> Void
    ) async throws -> SingleGameIpaExportResult {
        if !fileManager.fileExists(atPath: shellTemplateIpaPath) {
            throw LauncherFailure(
                code: "shell_missing",
                message: "The pinned shell template IPA is missing.",
                hint: "Rebuild the shell on this Mac or reinstall the launcher package.",
                detail: shellTemplateIpaPath,
                exitCode: nil
            )
        }
        if !fileManager.fileExists(atPath: packPath) {
            throw LauncherFailure(
                code: "pack_missing",
                message: "The GamePack for " + titleID + " is missing.",
                hint: "Build the game before exporting an IPA.",
                detail: packPath,
                exitCode: nil
            )
        }
        let romExtension = (romPath as NSString).pathExtension.lowercased()
        if !fileManager.fileExists(atPath: romPath) {
            throw LauncherFailure(
                code: "rom_missing",
                message: "The game's ROM is missing: " + (romPath.isEmpty ? "(no ROM path recorded)" : romPath),
                hint: "The single-game IPA embeds the game data, so import/re-add the ROM (or restore its file) and export again.",
                detail: romPath,
                exitCode: nil
            )
        }
        if !Self.romExtensions.contains(romExtension) {
            throw LauncherFailure(
                code: "rom_unsupported",
                message: "Cannot embed " + (romPath as NSString).lastPathComponent + ": only ." + Self.romExtensions.joined(separator: "/.") + " ROMs are supported.",
                hint: "Use the decrypted .3ds/.cci you imported, or export the .32a build package instead.",
                detail: romPath,
                exitCode: nil
            )
        }
        let romRelative = Self.romRelativePath(titleID: titleID, extensionName: romExtension)
        let romAttributes = try? fileManager.attributesOfItem(atPath: romPath)
        let romBytes = (romAttributes?[.size] as? NSNumber)?.int64Value ?? 0
        // 0.6 bundle data: validate the update/DLC files against the launcher state
        // and gate a >4 GiB IPA behind an explicit confirmation before composing.
        let resolvedBundle = bundleData ?? .none
        try validateBundlePayload(titleID: titleID, bundleData: resolvedBundle)
        let templateAttributes = try? fileManager.attributesOfItem(atPath: shellTemplateIpaPath)
        let templateBytes = (templateAttributes?[.size] as? NSNumber)?.int64Value ?? 0
        let packAttributes = try? fileManager.attributesOfItem(atPath: packPath)
        let packBytes = (packAttributes?[.size] as? NSNumber)?.int64Value ?? 0
        let estimatedBytes = Self.estimateBytes(
            templateBytes: templateBytes,
            packBytes: packBytes,
            romBytes: romBytes,
            bundleData: resolvedBundle
        )
        if estimatedBytes > Self.confirmIpaBytes && !allowLargeIpa {
            throw LauncherFailure(
                code: "ipa_size_confirmation_required",
                message: "The single-game IPA would be about " + FileProbe.formatBytes(estimatedBytes)
                    + " (over 4 GiB). Signing and installing a package this large takes much longer; confirm the export to continue.",
                hint: "Confirm the large IPA export, or export without update/DLC data.",
                detail: String(estimatedBytes),
                exitCode: nil
            )
        }
        try? fileManager.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
        let staging = (outputDirectory as NSString)
            .appendingPathComponent(".single-game-" + String(UUID().uuidString.prefix(8)))
        try fileManager.createDirectory(atPath: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(atPath: staging) }

        let templateRoot = (staging as NSString).appendingPathComponent("template")
        try fileManager.createDirectory(atPath: templateRoot, withIntermediateDirectories: true)
        onLine(.command, "unzip -q -o " + shellTemplateIpaPath)
        let unzip = try await run("/usr/bin/unzip", ["-q", "-o", shellTemplateIpaPath, "-d", templateRoot], workingDirectory: nil)
        if !unzip.succeeded {
            throw LauncherFailure(
                code: "template_unzip_failed",
                message: "Could not unpack the shell template IPA.",
                hint: "Rebuild the pinned shell template on this Mac.",
                detail: unzip.combined,
                exitCode: unzip.exitCode
            )
        }
        let payload = (templateRoot as NSString).appendingPathComponent("Payload")
        let payloadNames = (try? fileManager.contentsOfDirectory(atPath: payload)) ?? []
        guard let appName = payloadNames.first(where: { $0.hasSuffix(".app") }) else {
            throw LauncherFailure(
                code: "template_invalid",
                message: "The shell template has no Payload/*.app bundle.",
                hint: "Rebuild the pinned shell template from the current main.",
                detail: payload,
                exitCode: nil
            )
        }
        let appRoot = (payload as NSString).appendingPathComponent(appName)
        if !fileManager.fileExists(atPath: (appRoot as NSString).appendingPathComponent("Info.plist")) {
            throw LauncherFailure(
                code: "template_invalid",
                message: "The shell app bundle has no Info.plist.",
                hint: "Rebuild the pinned shell template from the current main.",
                detail: appRoot,
                exitCode: nil
            )
        }
        let shellVersion = Self.shellTemplateVersion(appRoot: appRoot)
        if resolvedBundle.hasPayload {
            guard Self.shellVersionAllowsBundleData(shellVersion) else {
                throw LauncherFailure(
                    code: "shell_too_old",
                    message: "Bundled update/DLC data needs a 0.6+ shell template; this shell is "
                        + (shellVersion ?? "unknown") + ".",
                    hint: "Rebuild the 0.6 shell template, or export the IPA without update/DLC data.",
                    detail: shellTemplateIpaPath,
                    exitCode: nil
                )
            }
            let templateGameData = (appRoot as NSString).appendingPathComponent(Self.gameDataDirectoryName)
            if fileManager.fileExists(atPath: templateGameData) {
                throw LauncherFailure(
                    code: "template_invalid",
                    message: "The shell template contains a GameData/ directory with files; a template must be bundle-data-free.",
                    hint: "Use the ROM-free 0.6 template; update/DLC data is embedded per single-game export.",
                    detail: templateGameData,
                    exitCode: nil
                )
            }
        }

        // 0.2.2-beta4: rename the home-screen app to the game and localize it from
        // the SMDH displayNames (en.lproj + every language; base Info.plist = English).
        try AppDisplayNameRewriter.rewrite(appRoot: appRoot, displayName: displayName, displayNames: displayNames)

        let frameworks = (appRoot as NSString).appendingPathComponent("Frameworks")
        try? fileManager.createDirectory(atPath: frameworks, withIntermediateDirectories: true)
        let packDestination = (frameworks as NSString).appendingPathComponent("GamePack-" + titleID + ".dylib")
        if fileManager.fileExists(atPath: packDestination) {
            try? fileManager.removeItem(atPath: packDestination)
        }
        try fileManager.copyItem(atPath: packPath, toPath: packDestination)

        // Embed the user's own game data: exactly one canonical Roms entry. The
        // template itself is ROM-free, so a stale Roms/ directory (if any) is
        // replaced; the resulting IPA is intentionally NOT ROM-free.
        let roms = (appRoot as NSString).appendingPathComponent("Roms")
        if fileManager.fileExists(atPath: roms) {
            try? fileManager.removeItem(atPath: roms)
        }
        try fileManager.createDirectory(atPath: roms, withIntermediateDirectories: true)
        let embeddedRom = (appRoot as NSString).appendingPathComponent(romRelative)
        if fileManager.fileExists(atPath: embeddedRom) {
            try? fileManager.removeItem(atPath: embeddedRom)
        }
        try fileManager.copyItem(atPath: romPath, toPath: embeddedRom)

        // 0.6 bundle data: GameData/<TITLEID>/update.cia + dlc/<DLC_TITLEID>.cia.
        // The template was checked to be GameData-free above; a stale directory is
        // replaced, the payload files are copied from the validated sources.
        if resolvedBundle.hasPayload {
            let gameData = (appRoot as NSString).appendingPathComponent(Self.gameDataDirectoryName)
            let titleData = (gameData as NSString).appendingPathComponent(titleID.uppercased())
            if fileManager.fileExists(atPath: gameData) {
                try? fileManager.removeItem(atPath: gameData)
            }
            try fileManager.createDirectory(atPath: titleData, withIntermediateDirectories: true)
            if let update = resolvedBundle.update {
                try fileManager.copyItem(
                    atPath: update.path,
                    toPath: (titleData as NSString).appendingPathComponent("update.cia")
                )
            }
            if !resolvedBundle.dlcFiles.isEmpty {
                let dlcDirectory = (titleData as NSString).appendingPathComponent("dlc")
                try fileManager.createDirectory(atPath: dlcDirectory, withIntermediateDirectories: true)
                for dlc in resolvedBundle.dlcFiles {
                    try fileManager.copyItem(
                        atPath: dlc.path,
                        toPath: (dlcDirectory as NSString).appendingPathComponent(dlc.titleID.uppercased() + ".cia")
                    )
                }
            }
        }

        let catalogPath = (appRoot as NSString).appendingPathComponent("GameCatalog.json")
        try await writeCatalog(catalogPath, romRelative)
        guard let catalogData = try? Data(contentsOf: URL(fileURLWithPath: catalogPath)),
              var catalogObject = (try? JSONSerialization.jsonObject(with: catalogData)) as? [String: Any],
              (catalogObject["autoLaunch"] as? Bool) == true,
              var catalogGames = catalogObject["games"] as? [[String: Any]],
              catalogGames.count == 1,
              (catalogGames[0]["romFile"] as? String) == romRelative else {
            throw LauncherFailure(
                code: "catalog_invalid",
                message: "The single-game GameCatalog.json is missing autoLaunch or the embedded romFile.",
                hint: "Update 3ds2apple-pack / the launcher; this is a tool mismatch.",
                detail: catalogPath,
                exitCode: nil
            )
        }
        if resolvedBundle.hasPayload {
            // The field names are the iOS shell's schema-2 contract; do not rename.
            for (key, value) in Self.catalogBundleFields(titleID: titleID, bundleData: resolvedBundle) {
                catalogGames[0][key] = value
            }
            catalogObject["games"] = catalogGames
            let rewritten = try JSONSerialization.data(
                withJSONObject: catalogObject,
                options: [.sortedKeys, .prettyPrinted]
            )
            try rewritten.write(to: URL(fileURLWithPath: catalogPath), options: .atomic)
            if resolvedBundle.update != nil {
                guard (catalogGames[0]["updateFile"] as? String) == Self.updateRelativePath(titleID: titleID),
                      (catalogGames[0]["updateAOT"] as? Bool) == true,
                      ((catalogGames[0]["updateSha256"] as? String) ?? "").lowercased()
                        == (resolvedBundle.update?.sha256 ?? "").lowercased() else {
                    throw LauncherFailure(
                        code: "catalog_bundle_invalid",
                        message: "The single-game GameCatalog.json does not describe the embedded update correctly.",
                        hint: "This is a launcher bug; retry the export and include the log when reporting.",
                        detail: catalogPath,
                        exitCode: nil
                    )
                }
            }
            if !resolvedBundle.dlcFiles.isEmpty {
                guard (catalogGames[0]["dlcDir"] as? String) == Self.dlcDirectoryRelativePath(titleID: titleID),
                      let dlcFiles = catalogGames[0]["dlcFiles"] as? [[String: Any]],
                      dlcFiles.count == resolvedBundle.dlcFiles.count else {
                    throw LauncherFailure(
                        code: "catalog_bundle_invalid",
                        message: "The single-game GameCatalog.json does not describe the embedded DLC correctly.",
                        hint: "This is a launcher bug; retry the export and include the log when reporting.",
                        detail: catalogPath,
                        exitCode: nil
                    )
                }
            }
        }

        var warnings: [String] = []
        var replacedIcons = 0
        if let coverPath, fileManager.fileExists(atPath: coverPath), let cover = NSImage(contentsOfFile: coverPath) {
            let names = (try? fileManager.contentsOfDirectory(atPath: appRoot)) ?? []
            for name in names where name.hasPrefix("AppIcon") && name.hasSuffix(".png") {
                let path = (appRoot as NSString).appendingPathComponent(name)
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let template = NSBitmapImageRep(data: data),
                      template.pixelsWide > 0, template.pixelsHigh > 0 else {
                    continue
                }
                let width = template.pixelsWide
                let height = template.pixelsHigh
                guard let icon = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: width,
                    pixelsHigh: height,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ), let context = NSGraphicsContext(bitmapImageRep: icon) else {
                    continue
                }
                icon.size = NSSize(width: width, height: height)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.imageInterpolation = .high
                cover.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
                context.flushGraphics()
                NSGraphicsContext.restoreGraphicsState()
                guard let png = icon.representation(using: .png, properties: [:]) else {
                    continue
                }
                if (try? png.write(to: URL(fileURLWithPath: path))) != nil {
                    replacedIcons += 1
                }
            }
            if replacedIcons == 0 {
                warnings.append("The template AppIcon*.png files could not be replaced; the template icons were kept.")
            }
        } else {
            warnings.append("The game has no readable SMDH cover (cover.png); the template app icon was kept.")
        }

        // Structure gate before zipping: exactly one non-empty embedded game-data
        // file, named exactly as the catalogue says.
        let romEntries = ((try? fileManager.contentsOfDirectory(atPath: roms)) ?? [])
            .filter { $0 == (romRelative as NSString).lastPathComponent }
        if romEntries.count != 1 {
            throw LauncherFailure(
                code: "rom_embed_failed",
                message: "The single-game IPA must contain exactly one embedded game-data file.",
                hint: "This is a launcher bug; retry the export and include the log when reporting.",
                detail: romRelative,
                exitCode: nil
            )
        }
        let embeddedAttributes = try? fileManager.attributesOfItem(atPath: embeddedRom)
        let embeddedBytes = (embeddedAttributes?[.size] as? NSNumber)?.int64Value ?? 0
        if embeddedBytes <= 0 || embeddedBytes != romBytes {
            throw LauncherFailure(
                code: "rom_embed_failed",
                message: "The embedded game data is incomplete (" + String(embeddedBytes) + " of " + String(romBytes) + " bytes).",
                hint: "Check free disk space in the portable data folder and retry.",
                detail: embeddedRom,
                exitCode: nil
            )
        }
        warnings.append("This IPA contains your own game data (" + romRelative + ", "
            + FileProbe.formatBytes(romBytes) + "). Keep it local, never upload or share it, and sign it yourself (Sideloadly/AltStore).")

        // 0.6 bundle-data structure gate: the declared update/DLC files exist at
        // the exact GameData/ paths, have the expected sizes and no undeclared
        // entry sits beside them.
        var bundleDataBytes: Int64 = 0
        if resolvedBundle.hasPayload {
            let gameData = (appRoot as NSString).appendingPathComponent(Self.gameDataDirectoryName)
            let titleData = (gameData as NSString).appendingPathComponent(titleID.uppercased())
            var declaredFiles: [String: Int64] = [:]
            if let update = resolvedBundle.update {
                declaredFiles["update.cia"] = update.bytes
            }
            for dlc in resolvedBundle.dlcFiles {
                declaredFiles["dlc/" + dlc.titleID.uppercased() + ".cia"] = dlc.bytes
            }
            for (relative, expected) in declaredFiles {
                let path = (titleData as NSString).appendingPathComponent(relative)
                let attributes = try? fileManager.attributesOfItem(atPath: path)
                let bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
                if bytes <= 0 || bytes != expected {
                    throw LauncherFailure(
                        code: "bundle_embed_failed",
                        message: "The embedded update/DLC data is incomplete (" + relative + ": "
                            + String(bytes) + " of " + String(expected) + " bytes).",
                        hint: "Check free disk space in the portable data folder and retry.",
                        detail: path,
                        exitCode: nil
                    )
                }
            }
            let present = (try? fileManager.subpathsOfDirectory(atPath: titleData)) ?? []
            let presentFiles = Set(present.filter { relative in
                var isDirectory: ObjCBool = false
                let path = (titleData as NSString).appendingPathComponent(relative)
                return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            })
            let declared = Set(declaredFiles.keys)
            if presentFiles != declared {
                throw LauncherFailure(
                    code: "bundle_embed_failed",
                    message: "The embedded GameData/ entries do not match the catalogue.",
                    hint: "This is a launcher bug; retry the export and include the log when reporting.",
                    detail: presentFiles.sorted().joined(separator: ","),
                    exitCode: nil
                )
            }
            bundleDataBytes = resolvedBundle.payloadBytes
            warnings.append("This IPA carries the game's decrypted update/DLC data under "
                + Self.gameDataDirectoryName + "/" + titleID.uppercased()
                + " (data only; the update is the AOT pack's source, DLC is never executed).")
        }
        if estimatedBytes > Self.warningIpaBytes {
            warnings.append("The estimated single-game IPA size is " + FileProbe.formatBytes(estimatedBytes)
                + " (over 2 GiB); signing and installing will take longer than a ROM-only package.")
        }

        let defaultName = Self.outputFileName(displayName: displayName, titleID: titleID)
        let fileName = (outputFileName?.isEmpty == false) ? outputFileName! : defaultName
        if !fileName.lowercased().hasSuffix(".ipa") {
            throw LauncherFailure(
                code: "ipa_name_invalid",
                message: "The IPA file name must end with .ipa (got " + fileName + ").",
                hint: "Choose a file name ending in .ipa in the export dialog.",
                detail: outputDirectory,
                exitCode: nil
            )
        }
        let outputPath = (outputDirectory as NSString).appendingPathComponent(fileName)
        // .part first: an interrupted/failed compose never replaces a good IPA.
        let partialPath = outputPath + ".part"
        try? fileManager.removeItem(atPath: partialPath)
        var committed = false
        defer {
            if !committed {
                try? fileManager.removeItem(atPath: partialPath)
            }
        }
        let archiveArguments = Self.archiveArguments(outputPath: partialPath)
        onLine(.command, "ditto " + archiveArguments.joined(separator: " "))
        let zip = try await run(
            "/usr/bin/ditto",
            archiveArguments,
            workingDirectory: templateRoot
        )
        if !zip.succeeded || !fileManager.fileExists(atPath: partialPath) {
            throw LauncherFailure(
                code: "ipa_zip_failed",
                message: "Could not zip the single-game IPA.",
                hint: "Check that ditto can run from the launcher.",
                detail: zip.combined,
                exitCode: zip.exitCode
            )
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: partialPath))
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if fileManager.fileExists(atPath: outputPath) {
            try? fileManager.removeItem(atPath: outputPath)
        }
        try fileManager.moveItem(atPath: partialPath, toPath: outputPath)
        committed = true
        onLine(.success, "single-game IPA: " + outputPath + " (" + FileProbe.formatBytes(Int64(data.count))
            + ", sha256 " + sha + ", " + String(replacedIcons) + " icon(s), embedded game data "
            + romRelative + " " + FileProbe.formatBytes(romBytes)
            + ", update " + (resolvedBundle.update != nil ? "included" : "none")
            + ", dlc " + String(resolvedBundle.dlcFiles.count) + " file(s) "
            + FileProbe.formatBytes(bundleDataBytes) + ", estimated " + FileProbe.formatBytes(estimatedBytes)
            + ") - contains the user's own game data; keep it local, sign it yourself")
        return SingleGameIpaExportResult(
            ipaPath: outputPath,
            sha256: sha,
            bytes: Int64(data.count),
            replacedIcons: replacedIcons,
            warnings: warnings,
            romBytes: romBytes,
            romRelativePath: romRelative,
            estimatedBytes: estimatedBytes,
            updateIncluded: resolvedBundle.update != nil,
            dlcCount: resolvedBundle.dlcFiles.count,
            bundleDataBytes: bundleDataBytes
        )
    }

    private func run(_ executable: String, _ arguments: [String], workingDirectory: String?) async throws -> CommandResult {
        let spec = CommandSpec(executable: executable, arguments: arguments, workingDirectory: workingDirectory)
        return try await runner.run(spec, onLine: nil)
    }

    // MARK: - 0.6 bundle data

    /// Read CFBundleShortVersionString from the template app's Info.plist.
    static func shellTemplateVersion(appRoot: String) -> String? {
        let plistPath = (appRoot as NSString).appendingPathComponent("Info.plist")
        guard let data = FileManager.default.contents(atPath: plistPath),
              let propertyList = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let plist = propertyList as? [String: Any] else {
            return nil
        }
        return plist["CFBundleShortVersionString"] as? String
    }

    /// Validate the bundle payload files against the launcher state (size + SHA-256)
    /// and the update/DLC title families before anything is composed.
    private func validateBundlePayload(titleID: String, bundleData: SingleGameIpaBundlePayload) throws {
        let baseTitle = titleID.uppercased()
        if let update = bundleData.update {
            if !Self.isUpdateTitle(update.titleID, of: baseTitle) {
                throw LauncherFailure(
                    code: "bundle_update_invalid",
                    message: "The update titleID " + update.titleID + " is not an update of base title " + baseTitle + ".",
                    hint: "Re-import the update from its matching base game's card.",
                    detail: update.path,
                    exitCode: nil
                )
            }
            if update.version <= 0 || update.version > 0xFFFF {
                throw LauncherFailure(
                    code: "bundle_update_invalid",
                    message: "The update version must be 1..65535.",
                    hint: "Re-import the update.",
                    detail: update.path,
                    exitCode: nil
                )
            }
            try validatePayloadFile(update.path, bytes: update.bytes, sha256: update.sha256, what: "update CIA")
        }
        if bundleData.dlcFiles.count > Self.maxBundledDlcFiles {
            throw LauncherFailure(
                code: "bundle_dlc_invalid",
                message: "A single-game IPA may embed at most " + String(Self.maxBundledDlcFiles) + " DLC files.",
                hint: "Re-import the DLC; 0.6 launchers keep one DLC CIA per game.",
                detail: String(bundleData.dlcFiles.count),
                exitCode: nil
            )
        }
        var seenTitles = Set<String>()
        for dlc in bundleData.dlcFiles {
            let dlcTitle = dlc.titleID.uppercased()
            if !Self.isDlcTitle(dlcTitle, of: baseTitle) {
                throw LauncherFailure(
                    code: "bundle_dlc_invalid",
                    message: "The DLC titleID " + dlcTitle + " is not downloadable content of base title " + baseTitle + ".",
                    hint: "Re-import the DLC from its matching base game's card.",
                    detail: dlc.path,
                    exitCode: nil
                )
            }
            if !seenTitles.insert(dlcTitle).inserted {
                throw LauncherFailure(
                    code: "bundle_dlc_invalid",
                    message: "The DLC title " + dlcTitle + " was passed more than once.",
                    hint: "This is a launcher bug; retry the export.",
                    detail: dlc.path,
                    exitCode: nil
                )
            }
            if dlc.version < 0 || dlc.version > 0xFFFF {
                throw LauncherFailure(
                    code: "bundle_dlc_invalid",
                    message: "The DLC version must be 0..65535 (" + dlcTitle + ").",
                    hint: "Re-import the DLC.",
                    detail: dlc.path,
                    exitCode: nil
                )
            }
            try validatePayloadFile(dlc.path, bytes: dlc.bytes, sha256: dlc.sha256, what: "DLC CIA")
        }
    }

    private func validatePayloadFile(_ path: String, bytes expectedBytes: Int64, sha256 expectedSha256: String, what: String) throws {
        guard fileManager.fileExists(atPath: path) else {
            throw LauncherFailure(
                code: "bundle_payload_missing",
                message: "The " + what + " to embed is missing.",
                hint: "Re-import the update/DLC, or export the IPA without bundle data.",
                detail: path,
                exitCode: nil
            )
        }
        let attributes = try? fileManager.attributesOfItem(atPath: path)
        let bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let sha = (try? Self.sha256File(path)) ?? ""
        if bytes != expectedBytes || sha.lowercased() != expectedSha256.lowercased() {
            throw LauncherFailure(
                code: "bundle_payload_changed",
                message: "The " + what + " changed since the launcher state was recorded (SHA-256/size mismatch).",
                hint: "Re-import the update/DLC and export again.",
                detail: path,
                exitCode: nil
            )
        }
    }

    /// Streaming SHA-256 of a file (multi-GB CIAs never load into memory).
    private static func sha256File(_ path: String) throws -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw LauncherFailure(
                code: "bundle_payload_unreadable",
                message: "Could not read the update/DLC file to embed.",
                hint: "Re-import the update/DLC and retry.",
                detail: path,
                exitCode: nil
            )
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func parseTitleID(_ value: String) -> UInt64? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 16, let parsed = UInt64(trimmed, radix: 16) else {
            return nil
        }
        return parsed
    }

    private static func isUpdateTitle(_ titleID: String, of baseTitleID: String) -> Bool {
        guard let update = parseTitleID(titleID), let baseGame = parseTitleID(baseTitleID) else {
            return false
        }
        return (update >> 32) == 0x0004_000E
            && (update & 0xFFFF_FFFF) == (baseGame & 0xFFFF_FFFF)
    }

    private static func isDlcTitle(_ titleID: String, of baseTitleID: String) -> Bool {
        guard let dlc = parseTitleID(titleID), let baseGame = parseTitleID(baseTitleID) else {
            return false
        }
        return (dlc >> 32) == 0x0004_008C
            && (dlc & 0xFFFF_FFFF) == (baseGame & 0xFFFF_FFFF)
    }
}
