//
//  LauncherUpdateService.swift
//  3ds2apple macOS launcher
//
//  Launcher self-update (0.4.1 A): check the public GitHub releases, verified download
//  into <dataRoot>/launcher-updates, staging, and a detached POSIX helper that swaps the
//  .app bundle only AFTER the launcher process exits. The running app is never replaced
//  by itself; the previous bundle is kept for rollback and a failed swap restores it.
//

import Foundation
import AppKit

/// One previous .app bundle kept for rollback.
struct UpdateBackupInfo: Equatable {
    let version: String
    let appPath: String
    let hasExecutable: Bool
}

/// Pending apply/rollback helper plan (also the result of a prepared action).
struct UpdateApplyPlan: Codable, Equatable {
    var schemaVersion = 1
    var action: String
    var version: String
    var currentVersion: String
    var installAppPath: String
    var stagedAppPath: String
    var backupAppPath: String
    var discardAppPath: String
    var updateRoot: String
    var resultFile: String
    var logFile: String
    var launcherPID: Int32
    var createdAt: Date
}

/// Result written by the helper and consumed on the next launch.
struct UpdateApplyResult: Codable, Equatable {
    var action: String
    var status: String
    var version: String?
    var error: String?

    var ok: Bool { status == "applied" || status == "rolled_back" }

    var describe: String {
        switch status {
        case "applied": return "launcher updated to " + (version ?? "?")
        case "rolled_back": return "previous launcher version " + (version ?? "?") + " restored"
        default: return "the update helper failed" + (error.map { ": " + $0 } ?? "")
        }
    }
}

struct UpdateApplyPreparation {
    var ok: Bool
    var plan: UpdateApplyPlan?
    var scriptPath: String?
    var errorCode: String?
    var error: String?

    var describe: String {
        if ok { return (plan?.action ?? "?") + " prepared for " + (plan?.version ?? "?") }
        return "cannot prepare the update: " + (errorCode ?? "?") + (error.map { " - " + $0 } ?? "")
    }
}

struct UpdateDownloadOutcome: Equatable {
    var ok: Bool
    var reused: Bool
    var packagePath: String?
    var metadata: UpdatePackageMetadata?
    var failure: UpdateFailure = .none
    var error: String?

    var describe: String {
        if ok { return (reused ? "verified cached package: " : "downloaded and verified: ") + (packagePath ?? "?") }
        return "download failed: " + failure.rawValue + (error.map { " - " + $0 } ?? "")
    }
}

@MainActor
final class LauncherUpdateService: ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available
        case unavailable
        case downloading
        case downloaded
        case prepared
        case failed
    }

    static let appBundleName = "3ds2apple-launcher.app"
    static let expectedBundleID = "com.kratos.3ds2apple.launcher"
    static let executableRelativePath = "Contents/MacOS/3ds2apple-launcher"

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var checkResult: UpdateCheckResult?
    @Published private(set) var progress: Double = 0
    @Published private(set) var lastError: String?
    @Published private(set) var lastApplyResult: UpdateApplyResult?
    @Published private(set) var downloadMetadata: UpdatePackageMetadata?
    @Published private(set) var channel: LauncherUpdateChannel

    let currentVersion: SemanticVersion
    let dataRoot: URL
    let installRoot: URL
    let defaults: UserDefaults
    let transport: UpdateTransport
    let clock: () -> Date
    let environment: [String: String]

    init(
        currentVersion: SemanticVersion,
        dataRoot: URL,
        installRoot: URL,
        defaults: UserDefaults = .standard,
        transport: UpdateTransport? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        clock: @escaping () -> Date = Date.init
    ) {
        self.currentVersion = currentVersion
        self.dataRoot = dataRoot
        self.installRoot = installRoot
        self.defaults = defaults
        self.transport = transport ?? URLSessionUpdateTransport(userAgent: "3ds2apple-launcher/" + currentVersion.description)
        self.environment = environment
        self.clock = clock
        self.channel = LauncherUpdateSettings.channel(defaults)
        // The helper result is consumed explicitly on the next startup (see
        // consumeApplyResultOnStart) so the UI/logs can report it exactly once.
        if LauncherUpdateService.pendingPlan(updateRoot: LauncherUpdateEnvironment.updateRoot(dataRoot: dataRoot)) != nil {
            phase = .prepared
        }
    }

    var updateRoot: URL { LauncherUpdateEnvironment.updateRoot(dataRoot: dataRoot) }

    var installAppPath: URL { installRoot.appendingPathComponent(Self.appBundleName, isDirectory: true) }

    var isUpdateAvailable: Bool { checkResult?.isUpdateAvailable == true }

    var hasAsset: Bool { checkResult?.hasAsset == true }

    var skipped: Bool { checkResult?.skipped == true }

    var latestVersionText: String? { checkResult?.latestVersion?.description }

    var backups: [UpdateBackupInfo] {
        LauncherUpdateService.backups(updateRoot: updateRoot, appName: Self.appBundleName)
    }

    var canInstall: Bool { phase == .downloaded || phase == .prepared }

    var lastCheckedText: String? {
        LauncherUpdateSettings.lastCheck(defaults).map {
            DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short)
        }
    }

    func setChannel(_ channel: LauncherUpdateChannel) {
        self.channel = channel
        LauncherUpdateSettings.setChannel(channel, defaults)
        if let result = checkResult, result.status == .available {
            phase = .available
        }
    }

    /// Do not prompt for the offered version again (manual checks still offer it).
    func skipOfferedVersion() {
        guard var result = checkResult, let version = result.latestVersion else { return }
        LauncherUpdateSettings.skip(version, defaults)
        result.skipped = true
        checkResult = result
    }

    func clearSkip() {
        LauncherUpdateSettings.clearSkip(defaults)
        if var result = checkResult {
            result.skipped = false
            checkResult = result
        }
    }

    /// Automatic startup check: throttled by the persisted interval, never throws.
    func autoCheckIfDue() async {
        guard LauncherUpdateEnvironment.isDisabled(environment: environment) == false else { return }
        guard LauncherUpdateSettings.shouldAutoCheck(defaults, now: clock()) else { return }
        await check(manual: false)
    }

    /// Channel-aware release check; a manual check ignores the throttle. The "checking"
    /// phase exists only while the request runs: a throttled (notDue) check restores the
    /// previous phase, and an automatic check never replaces a downloaded/prepared state
    /// (QA1 D2; the status text itself is rendered from the active language by SwiftUI).
    func check(manual: Bool) async {
        guard phase != .checking && phase != .downloading else { return }
        let previous = phase
        let terminal = previous == .downloaded || previous == .prepared
        if manual || !terminal {
            phase = .checking
        }
        lastError = nil
        let result = await LauncherUpdateCheck(
            transport: transport,
            defaults: defaults,
            releasesURL: LauncherUpdateEnvironment.releasesURL(environment: environment),
            clock: clock
        ).check(current: currentVersion, channel: channel, manual: manual)
        checkResult = result
        switch result.status {
        case .available:
            phase = terminal ? previous : .available
        case .upToDate:
            phase = terminal ? previous : .upToDate
        case .unavailable:
            if terminal {
                phase = previous
            } else {
                phase = .unavailable
                lastError = result.error
            }
        case .notDue:
            phase = previous
        }
    }

    /// Download + verify the package; nothing is installed and no running file is touched.
    func download() async {
        guard let result = checkResult, let asset = result.asset, let version = result.latestVersion,
              let url = asset.downloadURL else {
            lastError = "there is no downloadable macOS package"
            return
        }
        phase = .downloading
        progress = 0
        lastError = nil
        let cacheDirectory = updateRoot.appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent(version.description, isDirectory: true)
        let target = cacheDirectory.appendingPathComponent(Self.sanitizeFileName(asset.name))
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            if let metadata = LauncherUpdateService.verifyCached(package: target, version: version, asset: asset) {
                downloadMetadata = metadata
                phase = .downloaded
                return
            }
            let partial = target.appendingPathExtension("part")
            try? FileManager.default.removeItem(at: partial)
            let response = await transport.download(url, to: partial)
            guard response.ok else {
                try? FileManager.default.removeItem(at: partial)
                lastError = response.error ?? "the download failed with HTTP \(response.statusCode)"
                phase = .failed
                return
            }
            let bytes = UpdateFile.fileSize(partial)
            let sha = UpdateFile.sha256(partial)
            guard let sha else {
                try? FileManager.default.removeItem(at: partial)
                lastError = "the downloaded package could not be hashed"
                phase = .failed
                return
            }
            if asset.size > 0 && bytes != asset.size {
                try? FileManager.default.removeItem(at: partial)
                lastError = "size mismatch: expected \(asset.size) bytes, got \(bytes)"
                phase = .failed
                return
            }
            if let expected = asset.digestSha256, expected != sha {
                try? FileManager.default.removeItem(at: partial)
                lastError = "SHA-256 mismatch: expected \(expected), got \(sha)"
                phase = .failed
                return
            }
            let metadata = UpdatePackageMetadata(
                version: version.description,
                assetName: asset.name,
                bytes: bytes,
                sha256: sha,
                digestVerified: asset.digestSha256 != nil,
                sourceURL: url.absoluteString,
                downloadedAt: clock()
            )
            try UpdateFile.writeJSON(metadata, to: cacheDirectory.appendingPathComponent("package.json"))
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.moveItem(at: partial, to: target)
            downloadMetadata = metadata
            LauncherUpdateSettings.markStaged(version: version, package: target.path, defaults)
            phase = .downloaded
            progress = 1
        } catch {
            lastError = error.localizedDescription
            phase = .failed
        }
    }

    /// Extract the verified package, validate the .app bundle and write the apply plan +
    /// detached helper script. The running bundle is only renamed by the helper later.
    func prepareApply() -> UpdateApplyPreparation {
        let root = updateRoot
        let metadata = downloadMetadata ?? LauncherUpdateService.stagedMetadata(updateRoot: root, defaults: defaults)
        guard let metadata, let version = SemanticVersion(metadata.version) else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "no-package",
                                          error: "no verified update package is staged; download the update first")
        }
        guard currentVersion < version else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "no-package",
                                          error: "the staged version \(version) is not newer than the running \(currentVersion)")
        }
        guard let packagePath = LauncherUpdateSettings.stagedPackage(defaults) ?? downloadMetadata?.packagePathForCache(root: root) else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "no-package",
                                          error: "the staged package path is missing")
        }
        let packageURL = URL(fileURLWithPath: packagePath)
        guard FileManager.default.fileExists(atPath: packageURL.path) else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "verification-failed",
                                          error: "the cached update package is missing: " + packagePath)
        }
        // Re-verify the cached package before anything is extracted or offered.
        guard UpdateFile.fileSize(packageURL) == metadata.bytes, UpdateFile.sha256(packageURL) == metadata.sha256 else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "verification-failed",
                                          error: "the cached package changed since it was verified")
        }
        guard FileManager.default.fileExists(atPath: installAppPath.path) else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "install-missing",
                                          error: "the running app bundle is missing: " + installAppPath.path)
        }
        let stagingRoot = root.appendingPathComponent("staging", isDirectory: true).appendingPathComponent(version.description, isDirectory: true)
        let stagedApp = stagingRoot.appendingPathComponent(Self.appBundleName, isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: stagingRoot.path) {
                try FileManager.default.removeItem(at: stagingRoot)
            }
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", packageURL.path, stagingRoot.path]
            ditto.standardOutput = Pipe()
            ditto.standardError = Pipe()
            try ditto.run()
            ditto.waitUntilExit()
            let validation = LauncherUpdateService.validateStagedApp(stagedApp, expectedVersion: version)
            guard ditto.terminationStatus == 0, validation?.ok == true else {
                return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "extract-failed",
                                              error: validation?.error ?? "the package did not extract into a launcher app bundle")
            }
        } catch {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "extract-failed", error: error.localizedDescription)
        }
        let backupPath = root.appendingPathComponent("backup", isDirectory: true)
            .appendingPathComponent(currentVersion.description, isDirectory: true)
            .appendingPathComponent(Self.appBundleName, isDirectory: true)
        if FileManager.default.fileExists(atPath: backupPath.path) {
            try? FileManager.default.removeItem(at: backupPath.deletingLastPathComponent())
        }
        let plan = UpdateApplyPlan(
            action: "apply",
            version: version.description,
            currentVersion: currentVersion.description,
            installAppPath: installAppPath.path,
            stagedAppPath: stagedApp.path,
            backupAppPath: backupPath.path,
            discardAppPath: "",
            updateRoot: root.path,
            resultFile: root.appendingPathComponent("apply-result.json").path,
            logFile: root.appendingPathComponent("apply.log").path,
            launcherPID: Int32(ProcessInfo.processInfo.processIdentifier),
            createdAt: clock()
        )
        do {
            try UpdateFile.writeJSON(plan, to: root.appendingPathComponent("apply-plan.json"))
            let scriptURL = root.appendingPathComponent("update-apply-" + version.description + ".sh")
            try LauncherUpdateService.posixScript(plan: plan).write(to: scriptURL, atomically: true, encoding: .utf8)
            phase = .prepared
            return UpdateApplyPreparation(ok: true, plan: plan, scriptPath: scriptURL.path)
        } catch {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "io-error", error: error.localizedDescription)
        }
    }

    /// Restore the most recent kept bundle after a failed/buggy update.
    func prepareRollback() -> UpdateApplyPreparation {
        let root = updateRoot
        let kept = LauncherUpdateService.backups(updateRoot: root, appName: Self.appBundleName)
        guard let backup = kept.first, backup.hasExecutable else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "no-backup",
                                          error: "there is no previous launcher version to restore")
        }
        guard let restoreVersion = SemanticVersion(backup.version) else {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "no-backup",
                                          error: "the backup folder name is not a version: " + backup.version)
        }
        let discard = root.appendingPathComponent("backup", isDirectory: true)
            .appendingPathComponent("failed-" + currentVersion.description + "-" + String(Int(clock().timeIntervalSince1970)), isDirectory: true)
            .appendingPathComponent(Self.appBundleName, isDirectory: true)
        let plan = UpdateApplyPlan(
            action: "rollback",
            version: restoreVersion.description,
            currentVersion: currentVersion.description,
            installAppPath: installAppPath.path,
            stagedAppPath: "",
            backupAppPath: backup.appPath,
            discardAppPath: discard.path,
            updateRoot: root.path,
            resultFile: root.appendingPathComponent("apply-result.json").path,
            logFile: root.appendingPathComponent("apply.log").path,
            launcherPID: Int32(ProcessInfo.processInfo.processIdentifier),
            createdAt: clock()
        )
        do {
            try UpdateFile.writeJSON(plan, to: root.appendingPathComponent("apply-plan.json"))
            let scriptURL = root.appendingPathComponent("update-rollback-" + restoreVersion.description + ".sh")
            try LauncherUpdateService.posixScript(plan: plan).write(to: scriptURL, atomically: true, encoding: .utf8)
            phase = .prepared
            return UpdateApplyPreparation(ok: true, plan: plan, scriptPath: scriptURL.path)
        } catch {
            return UpdateApplyPreparation(ok: false, plan: nil, scriptPath: nil, errorCode: "io-error", error: error.localizedDescription)
        }
    }

    /// Start the helper detached; the caller then quits the app so the swap can run.
    func launchHelper(_ preparation: UpdateApplyPreparation) -> Bool {
        guard preparation.ok, let scriptPath = preparation.scriptPath else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptPath]
        process.currentDirectoryURL = URL(fileURLWithPath: preparation.plan?.updateRoot ?? updateRoot.path)
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Read (and clear) the helper result on the next launch, plus the finished staged state.
    func consumeApplyResultOnStart() -> UpdateApplyResult? {
        let result = LauncherUpdateService.consumeApplyResult(updateRoot: updateRoot, defaults: defaults)
        if result != nil {
            phase = .idle
        }
        return result
    }

    // MARK: - Static helpers (also used by the headless self-check)

    static func sanitizeFileName(_ name: String) -> String {
        let base = (name as NSString).lastPathComponent
        let allowed = base.map { character -> Character in
            let ascii = character.unicodeScalars.allSatisfy(\.isASCII)
            if ascii && (character.isLetter || character.isNumber || character == "." || character == "-" || character == "_") {
                return character
            }
            return "_"
        }
        let cleaned = String(allowed).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return cleaned.isEmpty ? "update-package" : String(cleaned.prefix(120))
    }

    static func verifyCached(package: URL, version: SemanticVersion, asset: UpdateAsset) -> UpdatePackageMetadata? {
        guard FileManager.default.fileExists(atPath: package.path) else { return nil }
        let metadataURL = package.deletingLastPathComponent().appendingPathComponent("package.json")
        guard let metadata = UpdateFile.readJSON(UpdatePackageMetadata.self, from: metadataURL) else { return nil }
        guard metadata.version == version.description, metadata.assetName == asset.name else { return nil }
        guard UpdateFile.fileSize(package) == metadata.bytes, UpdateFile.sha256(package) == metadata.sha256 else { return nil }
        if let expected = asset.digestSha256, expected != metadata.sha256 { return nil }
        return metadata
    }

    static func stagedMetadata(updateRoot: URL, defaults: UserDefaults) -> UpdatePackageMetadata? {
        guard let version = LauncherUpdateSettings.stagedVersion(defaults) else { return nil }
        let path = updateRoot.appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent(version.description, isDirectory: true)
            .appendingPathComponent("package.json")
        return UpdateFile.readJSON(UpdatePackageMetadata.self, from: path)
    }

    static func validateStagedApp(_ app: URL, expectedVersion: SemanticVersion) -> (ok: Bool, error: String?)? {
        let executable = app.appendingPathComponent(Self.executableRelativePath)
        guard FileManager.default.fileExists(atPath: executable.path) else {
            return (false, "the staged app has no launcher executable")
        }
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = object as? [String: Any] else {
            return (false, "the staged app has no readable Info.plist")
        }
        let bundleID = plist["CFBundleIdentifier"] as? String
        guard bundleID == expectedBundleID else {
            return (false, "the staged app has a different bundle id: " + (bundleID ?? "?"))
        }
        let versionText = plist["CFBundleShortVersionString"] as? String
        guard versionText == expectedVersion.description else {
            return (false, "the staged app version \(versionText ?? "?") does not match \(expectedVersion)")
        }
        return (true, nil)
    }

    static func backups(updateRoot: URL, appName: String) -> [UpdateBackupInfo] {
        let root = updateRoot.appendingPathComponent("backup", isDirectory: true)
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var backups: [UpdateBackupInfo] = []
        for entry in entries {
            guard SemanticVersion(entry.lastPathComponent) != nil else { continue }
            let app = entry.appendingPathComponent(appName, isDirectory: true)
            let executable = app.appendingPathComponent(Self.executableRelativePath)
            backups.append(UpdateBackupInfo(version: entry.lastPathComponent, appPath: app.path,
                                            hasExecutable: FileManager.default.fileExists(atPath: executable.path)))
        }
        return backups.sorted { (SemanticVersion($0.version) ?? SemanticVersion(major: 0)) > (SemanticVersion($1.version) ?? SemanticVersion(major: 0)) }
    }

    static func pendingPlan(updateRoot: URL) -> UpdateApplyPlan? {
        UpdateFile.readJSON(UpdateApplyPlan.self, from: updateRoot.appendingPathComponent("apply-plan.json"))
    }

    static func consumeApplyResult(updateRoot: URL, defaults: UserDefaults) -> UpdateApplyResult? {
        let resultURL = updateRoot.appendingPathComponent("apply-result.json")
        guard let result = UpdateFile.readJSON(UpdateApplyResult.self, from: resultURL) else { return nil }
        try? FileManager.default.removeItem(at: resultURL)
        try? FileManager.default.removeItem(at: updateRoot.appendingPathComponent("apply-plan.json"))
        try? FileManager.default.removeItem(at: updateRoot.appendingPathComponent("staging"))
        LauncherUpdateSettings.clearStaged(defaults)
        return result
    }

    /// Parse the helper JSON result; nil when malformed.
    static func parseApplyResult(_ data: Data) -> UpdateApplyResult? {
        try? JSONDecoder().decode(UpdateApplyResult.self, from: data)
    }

    /// POSIX helper script for apply and rollback; waits for the launcher PID first, so the
    /// running .app is never modified by its own process. Exposed for the self-check.
    static func posixScript(plan: UpdateApplyPlan) -> String {
        let install = shellQuote(plan.installAppPath)
        let backup = shellQuote(plan.backupAppPath)
        let staged = shellQuote(plan.stagedAppPath)
        let discard = shellQuote(plan.discardAppPath)
        let result = shellQuote(plan.resultFile)
        let log = shellQuote(plan.logFile)
        let applied = "{\"action\":\"\(plan.action)\",\"status\":\"applied\",\"version\":\"\(plan.version)\"}"
        let rolledBack = "{\"action\":\"rollback\",\"status\":\"rolled_back\",\"version\":\"\(plan.version)\"}"
        let failed = "{\"action\":\"\(plan.action)\",\"status\":\"failed\",\"version\":\"\(plan.version)\"}"
        var lines: [String] = []
        lines.append("#!/bin/sh")
        lines.append("# 3ds2apple launcher update helper (\(plan.action) \(plan.version)). Generated by the launcher; safe to delete after it runs.")
        lines.append("trap '' HUP")
        lines.append("exec >>\(log) 2>&1")
        lines.append("echo \"[update-helper] $(date -u +%Y-%m-%dT%H:%M:%SZ) \(plan.action) \(plan.version) waiting for launcher pid \(plan.launcherPID)\"")
        lines.append("while kill -0 \(plan.launcherPID) 2>/dev/null; do sleep 1; done;")
        lines.append("sleep 1")
        lines.append("INSTALL=\(install)")
        lines.append("BACKUP=\(backup)")
        lines.append("RESULT=\(result)")
        lines.append("write_result() { printf '%s\\n' \"$1\" > \"$RESULT\"; }")
        lines.append("mkdir -p \"$(dirname \(backup))\" || true")
        if plan.action == "rollback" {
            lines.append("DISCARD=\(discard)")
            lines.append("mkdir -p \"$(dirname \(discard))\" || true")
            lines.append("if [ -e \"$DISCARD\" ]; then rm -rf \"$DISCARD\"; fi")
            lines.append("if mv \"$INSTALL\" \"$DISCARD\"; then")
            lines.append("  if mv \"$BACKUP\" \"$INSTALL\"; then")
            lines.append("    write_result \(shellQuote(rolledBack))")
            lines.append("    echo \"[update-helper] restored \(plan.version); relaunching\"")
            lines.append("    open \"$INSTALL\" >/dev/null 2>&1 &")
            lines.append("    exit 0")
            lines.append("  fi")
            lines.append("  mv \"$DISCARD\" \"$INSTALL\" 2>/dev/null || true")
            lines.append("fi")
            lines.append("write_result \(shellQuote(failed))")
            lines.append("echo \"[update-helper] rollback failed; the current launcher was left in place\"")
            lines.append("exit 1")
        } else {
            lines.append("STAGED=\(staged)")
            lines.append("if [ -e \"$BACKUP\" ]; then rm -rf \"$BACKUP\"; fi")
            lines.append("if [ -e \"$INSTALL\" ] && [ -e \"$STAGED\" ]; then")
            lines.append("  if mv \"$INSTALL\" \"$BACKUP\"; then")
            lines.append("    if mv \"$STAGED\" \"$INSTALL\"; then")
            lines.append("      write_result \(shellQuote(applied))")
            lines.append("      echo \"[update-helper] applied \(plan.version); relaunching\"")
            lines.append("      open \"$INSTALL\" >/dev/null 2>&1 &")
            lines.append("      exit 0")
            lines.append("    fi")
            lines.append("    mv \"$BACKUP\" \"$INSTALL\" 2>/dev/null || true")
            lines.append("  fi")
            lines.append("fi")
            lines.append("write_result \(shellQuote(failed))")
            lines.append("echo \"[update-helper] apply failed; the previous launcher is still in place\"")
            lines.append("open \"$INSTALL\" >/dev/null 2>&1 &")
            lines.append("exit 1")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private extension UpdatePackageMetadata {
    /// Cache path for a verified package (same layout the downloader writes). The
    /// sanitizer is main-actor isolated, and every caller lives on the service actor.
    @MainActor
    func packagePathForCache(root: URL) -> String {
        root.appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent(version, isDirectory: true)
            .appendingPathComponent(LauncherUpdateService.sanitizeFileName(assetName)).path
    }
}
