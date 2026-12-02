//
//  PackBackend.swift
//  3ds2apple macOS launcher
//
//  The import/build half of the pipeline: a typed wrapper over the existing
//  desktop CLI (builder/pack -> 3ds2apple-pack) plus the package manifest reader.
//  The Rust CLI stays the single writer of GameInfo.json / GameCatalog.json; the
//  launcher only reads its JSON and never invents package metadata.
//

import Foundation

/// Result of allocating built GamePacks into the ROM-free shell IPA
/// (Frameworks/GamePack-<TITLEID>.dylib + bundle GameCatalog.json).
struct LibraryIPAResult: Equatable {
    var ipaPath: String?
    var titles: [String]
    var executed: Bool
    var command: [String]
    var summary: String?
}

/// One exported .32a build package (Library "Export .32a").
struct ExportedBuildPackage: Identifiable, Equatable {
    var id: String { titleID }
    var titleID: String
    var displayName: String
    var path: String
    var bytes: Int64
    var sha256: String
    var romIncluded: Bool
    var packBytes: Int64
    var packSha256: String
    var warnings: [String]
}

/// One imported .32a build package (Library "Import .32a").
struct ImportedBuildPackage: Equatable {
    var titleID: String
    var displayName: String
    var path: String
    var packageDir: String
    var packBytes: Int64
    var packSha256: String
    var romIncluded: Bool
    var replaced: Bool
    var warnings: [String]
}

/// Parsed "builds import --json" output.
struct BuildPackageImportParseResult: Equatable {
    var package: ImportedBuildPackage?
    var error: String?
}

protocol PackBackend: AnyObject {
    var mode: LauncherRunMode { get }
    var outRoot: URL { get }
    var repoRoot: URL { get }

    func inspectROM(_ path: String) async throws -> DetectedROM
    /// Import one ROM. "force" re-imports an already existing package: the CLI
    /// refreshes the ROM/SMDH metadata (and re-extracts cover.png) while keeping
    /// an already built GamePack. First imports must not force.
    func importROM(_ path: String, displayName: String?, includeROM: Bool, force: Bool) async throws -> DetectedPackage
    func listPackages() async throws -> [DetectedPackage]
    /// Batch build; the advanced AOT codegen options are passed to the pack CLI
    /// (which forwards the THREEDS2APPLE_AOT_* variables to the scripts) and apply to this build.
    func build(titleIDs: [String], mode: BuildMode, advancedOptions: AdvancedBuildOptions, onLine: @escaping (LogLevel, String) -> Void) async throws -> [DetectedPackage]
    func verify() async throws -> [String]
    func readManifest(titleID: String) async throws -> PackageManifest
    /// Inspect a decrypted update CIA/CXI (update title, base title, version, contents).
    func inspectUpdate(_ path: String) async throws -> UpdateInspection
    /// Extract content 0 of a decrypted update for the local AOT build.
    func extractUpdateContentZero(_ path: String, output: String) async throws -> UpdateInspection
    /// Inspect one decrypted DLC CIA (data-only; rejects encrypted/non-DLC archives).
    func inspectDlc(_ path: String) async throws -> DlcInspection
    /// Build the decrypted update executable into an AOT GamePack recorded under the
    /// BASE title (macOS: recomp -> build-game-pack scripts). The result must be real
    /// Mach-O AOT code; a placeholder/interpreter fallback is refused by the caller.
    func buildUpdate(titleID: String, displayName: String, productCode: String?, update: UpdatePackageInfo,
                     advancedOptions: AdvancedBuildOptions, onLine: @escaping (LogLevel, String) -> Void) async throws -> DetectedPackage
    /// Export one game's portable .32a build package into workspace/builds. The
    /// Rust CLI owns the manifest format and bundles the ROM it can find (the
    /// package copy, the queued ROM path or workspace/launcher-roms).
    func exportBuildPackage(titleID: String, outputDirectory: String) async throws -> ExportedBuildPackage
    /// Validate and install one .32a build package into workspace/packages.
    /// An existing package is only replaced when replace is true.
    func importBuildPackage(path: String, replace: Bool) async throws -> ImportedBuildPackage
    /// Write a single-game schema-2 GameCatalog.json with autoLaunch=true through
    /// the pack CLI (the single catalogue schema writer) for a single-game IPA and
    /// inject the canonical romFile of the embedded game data (Roms/<TITLEID>.<ext>).
    func writeAutoLaunchCatalog(titleID: String, romFile: String, catalogOut: String) async throws
    /// Allocate the selected built GamePacks into one shell app/IPA. The app is
    /// ROM-free by construction (packages hold no bundled GameRom); the IPA only
    /// carries Frameworks/GamePack-<TITLEID>.dylib + GameCatalog.json.
    func buildLibraryIPA(
        titleIDs: [String],
        baseAppPath: String,
        ipaOutDir: String,
        ipaName: String,
        dryRun: Bool,
        onLine: @escaping (LogLevel, String) -> Void
    ) async throws -> LibraryIPAResult
}

// MARK: - JSON parsing (kept as static functions so the self-checks can drive them)

enum PackJSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func parseROMs(_ data: Data) -> (roms: [DetectedROM], errors: [String]) {
        guard let root = object(data) else { return ([], ["Could not parse the ROM inspector output."]) }
        var roms: [DetectedROM] = []
        for item in root["roms"] as? [[String: Any]] ?? [] {
            roms.append(DetectedROM(
                path: item["path"] as? String ?? "",
                titleID: item["titleID"] as? String ?? "",
                displayName: item["displayName"] as? String ?? "",
                displayNames: stringMap(item["displayNames"]),
                publisher: item["publisher"] as? String ?? "",
                productCode: item["productCode"] as? String ?? "",
                container: item["container"] as? String ?? "unknown",
                bytes: int64(item["bytes"]),
                contentBytes: item["contentBytes"].map { int64($0) },
                titleVersion: item["titleVersion"] as? Int
            ))
        }
        let errors = (root["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
        return (roms, errors)
    }

    static func parsePackages(_ data: Data) -> (packages: [DetectedPackage], errors: [String]) {
        guard let root = object(data) else { return ([], ["Could not parse the package list output."]) }
        var packages: [DetectedPackage] = []
        for item in root["packages"] as? [[String: Any]] ?? [] {
            var pack: PackFileInfo?
            if let packObject = item["pack"] as? [String: Any] {
                pack = PackFileInfo(
                    sha256: packObject["sha256"] as? String ?? "",
                    bytes: int64(packObject["bytes"]),
                    format: packObject["format"] as? String ?? ""
                )
            }
            packages.append(DetectedPackage(
                titleID: item["titleID"] as? String ?? "",
                displayName: item["displayName"] as? String ?? "",
                productCode: item["productCode"] as? String ?? "",
                displayNames: stringMap(item["displayNames"]),
                publisher: item["publisher"] as? String ?? "",
                coverPath: item["coverPath"] as? String,
                aotVersion: item["aotVersion"] as? Int ?? 1,
                state: item["state"] as? String ?? "queued",
                pack: pack,
                issues: item["issues"] as? [String] ?? []
            ))
        }
        let errors = (root["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
        return (packages, errors)
    }

    static func parseManifest(_ data: Data, fallbackTitleID: String) -> PackageManifest? {
        guard let root = object(data) else { return nil }
        var packSha: String?
        var packBytes: Int64?
        var packFormat: String?
        if let pack = root["pack"] as? [String: Any] {
            packSha = pack["sha256"] as? String
            if let bytes = pack["bytes"] { packBytes = int64(bytes) }
            packFormat = pack["format"] as? String
        }
        var romSha: String?
        var romBytes: Int64?
        if let rom = root["rom"] as? [String: Any], rom["bytes"] != nil {
            romBytes = int64(rom["bytes"])
            romSha = rom["sha256"] as? String
        }
        if let bytes = root["romBytes"] { romBytes = int64(bytes) }
        if let sha = root["romSha256"] as? String { romSha = sha }
        let romPath = (root["rom"] as? [String: Any])?["path"] as? String
        return PackageManifest(
            schemaVersion: root["schemaVersion"] as? Int ?? 1,
            titleID: root["titleID"] as? String ?? fallbackTitleID,
            displayName: root["displayName"] as? String ?? fallbackTitleID,
            productCode: root["productCode"] as? String ?? "",
            aotVersion: root["aotVersion"] as? Int ?? 1,
            saveNamespace: root["saveNamespace"] as? String ?? fallbackTitleID,
            packFile: root["packFile"] as? String,
            packSha256: packSha,
            packBytes: packBytes,
            packFormat: packFormat,
            romFile: root["romFile"] as? String,
            romSha256: romSha,
            romBytes: romBytes,
            displayNames: stringMap(root["displayNames"]),
            publisher: root["publisher"] as? String ?? "",
            region: root["region"] as? String ?? "",
            coverPath: root["coverPath"] as? String,
            romPath: romPath
        )
    }

    static func parseBuildsExport(_ data: Data) -> (builds: [ExportedBuildPackage], errors: [String]) {
        guard let root = object(data) else { return ([], ["Could not parse the build package export output."]) }
        var builds: [ExportedBuildPackage] = []
        for item in root["builds"] as? [[String: Any]] ?? [] {
            let titleID = item["titleID"] as? String ?? ""
            let path = item["path"] as? String ?? ""
            if titleID.isEmpty || path.isEmpty { continue }
            builds.append(ExportedBuildPackage(
                titleID: titleID.uppercased(),
                displayName: item["displayName"] as? String ?? titleID,
                path: path,
                bytes: int64(item["bytes"]),
                sha256: item["sha256"] as? String ?? "",
                romIncluded: item["romIncluded"] as? Bool ?? false,
                packBytes: int64(item["packBytes"]),
                packSha256: item["packSha256"] as? String ?? "",
                warnings: item["warnings"] as? [String] ?? []
            ))
        }
        let errors = (root["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
        return (builds, errors)
    }

    static func parseBuildImport(_ data: Data) -> BuildPackageImportParseResult {
        guard let root = object(data) else {
            return BuildPackageImportParseResult(package: nil, error: "Could not parse the build package import output.")
        }
        guard let item = root["imported"] as? [String: Any] else {
            return BuildPackageImportParseResult(package: nil, error: "The import output has no imported build package.")
        }
        let titleID = item["titleID"] as? String ?? ""
        if titleID.isEmpty {
            return BuildPackageImportParseResult(package: nil, error: "The imported build package has no title ID.")
        }
        return BuildPackageImportParseResult(
            package: ImportedBuildPackage(
                titleID: titleID.uppercased(),
                displayName: item["displayName"] as? String ?? titleID,
                path: item["path"] as? String ?? "",
                packageDir: item["packageDir"] as? String ?? "",
                packBytes: int64(item["packBytes"]),
                packSha256: item["packSha256"] as? String ?? "",
                romIncluded: item["romIncluded"] as? Bool ?? false,
                replaced: item["replaced"] as? Bool ?? false,
                warnings: item["warnings"] as? [String] ?? []
            ),
            error: nil
        )
    }

    /// "displayNames" object -> [language: name]; missing/empty maps to [:].
    static func stringMap(_ value: Any?) -> [String: String] {
        guard let object = value as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (key, raw) in object {
            if let text = raw as? String, !text.isEmpty {
                result[key] = text
            }
        }
        return result
    }

    static func int64(_ value: Any?) -> Int64 {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) ?? 0 }
        return 0
    }
}

// MARK: - Real implementation

final class PackCLI: PackBackend {
    let runner: CommandRunning
    let binary: String
    let repoRoot: URL
    let outRoot: URL
    let outArgument: String
    let mode: LauncherRunMode = .live

    init(runner: CommandRunning, binary: String, repoRoot: URL, outRoot: URL, outArgument: String) {
        self.runner = runner
        self.binary = binary
        self.repoRoot = repoRoot
        self.outRoot = outRoot
        self.outArgument = outArgument
    }

    func inspectROM(_ path: String) async throws -> DetectedROM {
        let result = try await run(["rom", "inspect", path, "--json"])
        let parsed = PackJSON.parseROMs(Data(result.stdout.utf8))
        if let rom = parsed.roms.first { return rom }
        throw LauncherFailure(
            code: "rom_inspect_failed",
            message: "Could not read the ROM header.",
            hint: parsed.errors.first ?? "The file is not a decrypted .3ds/.cci/.ncch image accepted by the desktop pipeline.",
            detail: result.combined,
            exitCode: result.exitCode
        )
    }

    func importROM(_ path: String, displayName: String?, includeROM: Bool, force: Bool) async throws -> DetectedPackage {
        var arguments = ["packages", "add", "--roms", path, "--json"]
        if let displayName, !displayName.isEmpty {
            arguments.append(contentsOf: ["--display-name", displayName])
        }
        if includeROM { arguments.append("--include-rom") }
        if force { arguments.append("--force") }
        let result = try await run(arguments)
        let parsed = PackJSON.parsePackages(Data(result.stdout.utf8))
        guard let package = parsed.packages.first else {
            throw LauncherFailure(
                code: "rom_import_failed",
                message: "The desktop CLI did not queue this ROM.",
                hint: parsed.errors.first ?? "Check that the ROM is a decrypted .3ds/.cci file that you own.",
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        return package
    }

    func listPackages() async throws -> [DetectedPackage] {
        let result = try await run(["packages", "list", "--json"])
        return PackJSON.parsePackages(Data(result.stdout.utf8)).packages
    }

    func build(titleIDs: [String], mode: BuildMode, advancedOptions: AdvancedBuildOptions, onLine: @escaping (LogLevel, String) -> Void) async throws -> [DetectedPackage] {
        var arguments = ["build", "--queued"]
        switch mode {
        case .dryRun: break
        case .fake: arguments.append("--fake")
        case .real: arguments.append("--execute")
        }
        let codegen = advancedOptions.normalized
        if !codegen.isDefault {
            arguments.append(contentsOf: ["--opt-level", codegen.optLevel])
            if codegen.lto { arguments.append("--lto") }
            if codegen.fastMath { arguments.append("--fast-math") }
        }
        arguments.append("--json")
        let result = try await run(arguments, onLine: onLine)
        if !result.succeeded {
            throw LauncherFailure(
                code: "build_failed",
                message: "The GamePack build failed.",
                hint: tailHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        let built = PackJSON.parsePackages(Data(result.stdout.utf8)).packages
        if mode == .dryRun { return [] }
        return built
    }

    func verify() async throws -> [String] {
        let result = try await run(["packages", "verify", "--json"])
        let parsed = PackJSON.parsePackages(Data(result.stdout.utf8))
        var issues = parsed.packages.flatMap { $0.issues }
        issues.append(contentsOf: parsed.errors)
        if !result.succeeded && issues.isEmpty {
            issues.append(tailHint(result))
        }
        return issues
    }

    func buildLibraryIPA(
        titleIDs: [String],
        baseAppPath: String,
        ipaOutDir: String,
        ipaName: String,
        dryRun: Bool,
        onLine: @escaping (LogLevel, String) -> Void
    ) async throws -> LibraryIPAResult {
        var arguments = ["pack"]
        if titleIDs.isEmpty {
            arguments.append("--all")
        } else {
            for titleID in titleIDs {
                arguments.append(contentsOf: ["--title-id", titleID])
            }
        }
        arguments.append(contentsOf: [
            "--base-app", baseAppPath,
            "--ipa-out", ipaOutDir,
            "--ipa-name", ipaName,
        ])
        if !dryRun {
            arguments.append("--execute")
        }
        arguments.append("--json")
        let result = try await run(arguments, onLine: onLine)
        if !result.succeeded {
            throw LauncherFailure(
                code: "library_ipa_failed",
                message: "Could not allocate the GamePacks into the library IPA.",
                hint: tailHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        let root = PackJSON.object(Data(result.stdout.utf8)) ?? [:]
        let executed = root["executed"] as? Bool ?? false
        let command = root["command"] as? [String] ?? []
        let summary = root["summary"] as? String
        guard executed, !dryRun else {
            return LibraryIPAResult(ipaPath: nil, titles: titleIDs, executed: false, command: command, summary: summary)
        }
        let ipaPath = (ipaOutDir as NSString).appendingPathComponent(ipaName + ".ipa")
        guard FileProbe.exists(ipaPath) else {
            throw LauncherFailure(
                code: "library_ipa_missing",
                message: "The packaging script finished but the library IPA is missing.",
                hint: "Check that scripts/build-multi-game-ipa.sh and scripts/package-ipa.sh can run on this Mac.",
                detail: ipaPath,
                exitCode: nil
            )
        }
        return LibraryIPAResult(ipaPath: ipaPath, titles: titleIDs, executed: true, command: command, summary: summary)
    }

    /// Actionable hint when the pack CLI rejects a command: a stale 0.2.0 CLI
    /// (the 0.2.2-beta2 packaging bug) lacks builds / catalog --auto-launch.
    func legacyCliHint(_ result: CommandResult) -> String {
        let text = result.combined
        if text.contains("For more information, try") || text.contains("unexpected argument") {
            return "The 3ds2apple-pack CLI is out of date: it must support 'builds' and 'catalog --auto-launch'. "
                + "Rebuild it from the current sources on this Mac (cd builder && cargo build --release) and retry."
        }
        return tailHint(result)
    }

    func exportBuildPackage(titleID: String, outputDirectory: String) async throws -> ExportedBuildPackage {
        let arguments = [
            "builds", "export",
            "--title-id", titleID,
            "--output-dir", outputDirectory,
            "--platform", "macos",
            "--app-version", LauncherInfo.version,
            "--launcher-version", LauncherInfo.version,
            "--json",
        ]
        let result = try await run(arguments)
        let parsed = PackJSON.parseBuildsExport(Data(result.stdout.utf8))
        guard result.succeeded, let package = parsed.builds.first else {
            throw LauncherFailure(
                code: "build_package_export_failed",
                message: "Could not export the .32a build package.",
                hint: parsed.errors.first ?? legacyCliHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        return package
    }

    func writeAutoLaunchCatalog(titleID: String, romFile: String, catalogOut: String) async throws {
        let arguments = ["catalog", "--title-id", titleID, "--catalog-out", catalogOut, "--auto-launch", "--json"]
        let result = try await run(arguments)
        if !result.succeeded {
            throw LauncherFailure(
                code: "catalog_failed",
                message: "Could not write the single-game GameCatalog.json.",
                hint: legacyCliHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        // The builder CLI owns the catalogue schema; the launcher adds the embedded
        // game-data path to the single game entry (canonical Roms/<TITLEID>.<ext>).
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: catalogOut)),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var games = root["games"] as? [[String: Any]],
              games.count == 1 else {
            throw LauncherFailure(
                code: "catalog_failed",
                message: "Could not read the single-game GameCatalog.json.",
                hint: "Update 3ds2apple-pack; this is a tool mismatch.",
                detail: catalogOut,
                exitCode: nil
            )
        }
        games[0]["romFile"] = romFile
        root["games"] = games
        do {
            let updated = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            try updated.write(to: URL(fileURLWithPath: catalogOut))
        } catch {
            throw LauncherFailure(
                code: "catalog_failed",
                message: "Could not write the embedded romFile into GameCatalog.json.",
                hint: "Check that the launcher can write the export staging folder.",
                detail: catalogOut,
                exitCode: nil
            )
        }
    }

    func importBuildPackage(path: String, replace: Bool) async throws -> ImportedBuildPackage {
        var arguments = ["builds", "import", path]
        if replace { arguments.append("--replace") }
        arguments.append("--json")
        let result = try await run(arguments)
        let parsed = PackJSON.parseBuildImport(Data(result.stdout.utf8))
        guard result.succeeded, let package = parsed.package else {
            throw LauncherFailure(
                code: "build_package_import_failed",
                message: "Could not import the .32a build package.",
                hint: parsed.error ?? tailHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        return package
    }

    func inspectUpdate(_ path: String) async throws -> UpdateInspection {
        let result = try await run(["update", "inspect", path, "--json"])
        guard result.succeeded, let inspection = parseUpdateInspection(result.stdout) else {
            throw LauncherFailure(
                code: "update_inspect_failed",
                message: "Could not read the update archive. It must be a decrypted update CIA or extracted CXI.",
                hint: tailHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        return inspection
    }

    func extractUpdateContentZero(_ path: String, output: String) async throws -> UpdateInspection {
        let result = try await run(["update", "extract", path, "--out", output, "--json"])
        guard result.succeeded, let inspection = parseUpdateInspection(result.stdout) else {
            throw LauncherFailure(
                code: "update_extract_failed",
                message: "Could not extract update content 0.",
                hint: tailHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        return inspection
    }

    func inspectDlc(_ path: String) async throws -> DlcInspection {
        let result = try await run(["dlc", "inspect", path, "--json"])
        guard result.succeeded, let inspection = parseDlcInspection(result.stdout) else {
            throw LauncherFailure(
                code: "dlc_inspect_failed",
                message: "Could not read the DLC archive. It must be a decrypted DLC CIA (data-only, not a base game or update).",
                hint: tailHint(result),
                detail: result.combined,
                exitCode: result.exitCode
            )
        }
        return inspection
    }

    private func parseDlcInspection(_ text: String) -> DlcInspection? {
        guard let data = text.data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        guard let dlcTitle = parsed["dlcTitleID"] as? String,
              let base = parsed["baseTitleID"] as? String else { return nil }
        let version = (parsed["version"] as? NSNumber)?.uint32Value ?? 0
        let encrypted = parsed["encrypted"] as? Bool ?? false
        let contents = (parsed["contents"] as? [[String: Any]] ?? []).compactMap { item -> UpdateContentInfo? in
            guard let index = (item["index"] as? NSNumber)?.uint16Value,
                  let bytes = (item["bytes"] as? NSNumber)?.int64Value else { return nil }
            return UpdateContentInfo(index: index, bytes: bytes, encrypted: item["encrypted"] as? Bool ?? false)
        }
        return DlcInspection(dlcTitleID: dlcTitle, baseTitleID: base, version: version, contents: contents, encrypted: encrypted)
    }

    /// macOS local AOT update build: reuse the repository scripts
    /// (build-recomp-ios.sh -> build-game-pack.sh). The pack is recorded under the BASE
    /// title; no interpreter fallback is possible because the scripts only emit AOT code,
    /// and the resulting manifest must be a real Mach-O pack.
    func buildUpdate(titleID: String, displayName: String, productCode: String?, update: UpdatePackageInfo,
                     advancedOptions: AdvancedBuildOptions, onLine: @escaping (LogLevel, String) -> Void) async throws -> DetectedPackage {
        let slug = "update-" + titleID.uppercased()
        let recompScript = repoRoot.appendingPathComponent("scripts/build-recomp-ios.sh").path
        let packScript = repoRoot.appendingPathComponent("scripts/build-game-pack.sh").path
        guard FileProbe.exists(recompScript), FileProbe.exists(packScript) else {
            throw LauncherFailure(code: "update_build_scripts_missing",
                                  message: "The repository build scripts are missing, so the update cannot be AOT-built.",
                                  hint: "Run the macOS launcher from the 3ds2apple checkout (scripts/build-recomp-ios.sh + scripts/build-game-pack.sh).",
                                  detail: repoRoot.path, exitCode: nil)
        }
        var environment = ["THREEDS2APPLE_AOT_OPT": advancedOptions.optLevel]
        if advancedOptions.lto { environment["THREEDS2APPLE_AOT_LTO"] = "1" }
        if advancedOptions.fastMath { environment["THREEDS2APPLE_AOT_FAST_MATH"] = "1" }
        onLine(.info, "[update-aot] " + update.updateTitleID + " -> base " + titleID + " (AOT only, no interpreter)")
        let recomp = CommandSpec(
            executable: "/bin/bash",
            arguments: [recompScript, update.contentZeroPath, slug, "--title-id", titleID],
            workingDirectory: repoRoot.path,
            environment: environment
        )
        let recompResult = try await runner.run(recomp) { level, line in onLine(level, line) }
        guard recompResult.succeeded else {
            throw LauncherFailure(code: "update_recomp_failed",
                                  message: "The update executable could not be recompiled to AOT C code.",
                                  hint: tailHint(recompResult) + " — an update is never run through the interpreter, so it cannot be enabled.",
                                  detail: recompResult.combined, exitCode: recompResult.exitCode)
        }
        var packArguments = [packScript, slug, "--title-id", titleID, "--out", outRoot.path, "--pack-bin", binary]
        if !displayName.isEmpty { packArguments.append(contentsOf: ["--display-name", displayName]) }
        if let productCode, !productCode.isEmpty { packArguments.append(contentsOf: ["--product-code", productCode]) }
        let pack = CommandSpec(executable: "/bin/bash", arguments: packArguments, workingDirectory: repoRoot.path,
                               environment: environment)
        let packResult = try await runner.run(pack) { level, line in onLine(level, line) }
        guard packResult.succeeded else {
            throw LauncherFailure(code: "update_pack_failed",
                                  message: "The update AOT GamePack could not be linked/recorded.",
                                  hint: tailHint(packResult) + " — the update stays disabled; the base GamePack is kept.",
                                  detail: packResult.combined, exitCode: packResult.exitCode)
        }
        let manifest = try await readManifest(titleID: titleID)
        guard manifest.packFormat == "macho" else {
            throw LauncherFailure(code: "update_aot_gate",
                                  message: "The update build produced no real Mach-O AOT GamePack; refusing to enable it (no interpreter fallback).",
                                  hint: "Open the build log; the base GamePack is kept.",
                                  detail: manifest.packFormat ?? "nil", exitCode: nil)
        }
        onLine(.success, "[update-aot] update " + update.updateTitleID + " recorded as " + titleID + " GamePack (" + (manifest.packSha256 ?? "?") + ")")
        return DetectedPackage(
            titleID: manifest.titleID,
            displayName: manifest.displayName,
            productCode: manifest.productCode,
            displayNames: manifest.displayNames,
            publisher: manifest.publisher,
            coverPath: manifest.coverPath,
            aotVersion: manifest.aotVersion,
            state: "built",
            pack: PackFileInfo(sha256: manifest.packSha256 ?? "", bytes: manifest.packBytes ?? 0, format: manifest.packFormat ?? "macho"),
            issues: []
        )
    }

    private func parseUpdateInspection(_ text: String) -> UpdateInspection? {
        guard let data = text.data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        // update inspect returns the update object; update extract wraps it as
        // {"update": {...}, "output": "..."}.
        let root = (parsed["update"] as? [String: Any]) ?? parsed
        guard let base = root["baseTitleID"] as? String,
              let update = root["updateTitleID"] as? String else { return nil }
        let version = (root["version"] as? NSNumber)?.uint32Value ?? 0
        let contentZero = (root["contentZeroBytes"] as? NSNumber)?.int64Value ?? 0
        let encrypted = root["encrypted"] as? Bool ?? false
        let contents = (root["contents"] as? [[String: Any]] ?? []).compactMap { item -> UpdateContentInfo? in
            guard let index = (item["index"] as? NSNumber)?.uint16Value,
                  let bytes = (item["bytes"] as? NSNumber)?.int64Value else { return nil }
            return UpdateContentInfo(index: index, bytes: bytes, encrypted: item["encrypted"] as? Bool ?? false)
        }
        return UpdateInspection(
            baseTitleID: base,
            updateTitleID: update,
            version: version,
            contents: contents,
            contentZeroBytes: contentZero,
            encrypted: encrypted
        )
    }

    func readManifest(titleID: String) async throws -> PackageManifest {
        let url = outRoot.appendingPathComponent("packages/\(titleID)/GameInfo.json")
        guard let data = try? Data(contentsOf: url) else {
            throw LauncherFailure(
                code: "manifest_missing",
                message: "GameInfo.json is missing for " + titleID + ".",
                hint: "Import the ROM first; the desktop CLI writes the manifest.",
                detail: url.path,
                exitCode: nil
            )
        }
        guard let manifest = PackJSON.parseManifest(data, fallbackTitleID: titleID) else {
            throw LauncherFailure(
                code: "manifest_invalid",
                message: "GameInfo.json could not be parsed for " + titleID + ".",
                hint: "Re-run the import; if it persists, run packages verify.",
                detail: url.path,
                exitCode: nil
            )
        }
        return manifest
    }

    // MARK: internals

    private func run(
        _ arguments: [String],
        onLine: ((LogLevel, String) -> Void)? = nil
    ) async throws -> CommandResult {
        let spec = CommandSpec(
            executable: binary,
            arguments: ["--out", outArgument] + arguments,
            workingDirectory: repoRoot.path
        )
        return try await runner.run(spec, onLine: onLine)
    }

    private func tailHint(_ result: CommandResult) -> String {
        let lines = result.combined
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.suffix(2).joined(separator: " ")
    }
}

extension PackBackend {
    func inspectUpdate(_ path: String) async throws -> UpdateInspection {
        throw LauncherFailure(code: "update_unavailable", message: "Update inspection is unavailable in this backend.", hint: "Use the live launcher with the desktop pack CLI.", detail: path, exitCode: nil)
    }

    func extractUpdateContentZero(_ path: String, output: String) async throws -> UpdateInspection {
        throw LauncherFailure(code: "update_unavailable", message: "Update extraction is unavailable in this backend.", hint: "Use the live launcher with the desktop pack CLI.", detail: path, exitCode: nil)
    }

    func inspectDlc(_ path: String) async throws -> DlcInspection {
        throw LauncherFailure(code: "dlc_unavailable", message: "DLC inspection is unavailable in this backend.", hint: "Use the live launcher with the desktop pack CLI.", detail: path, exitCode: nil)
    }

    func buildUpdate(titleID: String, displayName: String, productCode: String?, update: UpdatePackageInfo,
                     advancedOptions: AdvancedBuildOptions, onLine: @escaping (LogLevel, String) -> Void) async throws -> DetectedPackage {
        throw LauncherFailure(code: "update_build_unavailable", message: "The update AOT build is unavailable in this backend.",
                              hint: "Use the macOS launcher with the repository scripts.", detail: titleID, exitCode: nil)
    }
}