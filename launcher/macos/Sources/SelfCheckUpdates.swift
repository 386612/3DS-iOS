//
//  SelfCheckUpdates.swift
//  3ds2apple macOS launcher
//
//  Headless self-checks for the launcher self-update (0.4.1 A): semver comparison,
//  GitHub Releases parsing, macOS asset selection, the seven acceptance states
//  (newest / behind / offline / rate-limited / prerelease / checksum failure /
//  skipped version), verified download, staging validation and the real detached
//  apply/rollback helper (fake .app bundles under /tmp, no network, no ROM data).
//

import Foundation
import Darwin

@MainActor
enum SelfCheckUpdates {
    static func checks() async -> [SelfCheck.Check] {
        var checks: [SelfCheck.Check] = []
        func expect(_ name: String, _ condition: Bool, _ detail: String = "") {
            checks.append(SelfCheck.Check(name: name, passed: condition, detail: condition ? "" : detail))
        }

        // 1. Semantic version parsing and ordering.
        expect("update: semver parses v0.4.1", SemanticVersion("v0.4.1")?.description == "0.4.1")
        expect("update: semver parses rc tag", SemanticVersion("0.4.1-rc.1")?.isPreRelease == true)
        expect("update: semver rejects malformed tags", SemanticVersion("latest") == nil && SemanticVersion("1.2.3.4") == nil)
        expect("update: semver orders 0.4.0 < 0.4.1-rc.1 < 0.4.1",
               SemanticVersion("0.4.0")! < SemanticVersion("0.4.1-rc.1")!
               && SemanticVersion("0.4.1-rc.1")! < SemanticVersion("0.4.1")!)
        expect("update: semver orders rc.2 < rc.10", SemanticVersion("0.4.1-rc.2")! < SemanticVersion("0.4.1-rc.10")!)

        // 2. Release parsing + asset selection.
        let fixture = """
        [{"tag_name":"v0.4.1","draft":false,"prerelease":false,"published_at":"2026-12-02T00:00:00Z",
          "assets":[{"name":"3ds2apple-0.4.1-macos-universal.zip","size":42,
                     "digest":"sha256:\(String(repeating: "a", count: 64))",
                     "browser_download_url":"https://example.invalid/mac.zip"},
                    {"name":"3ds2apple-0.4.1-macos-universal.zip.sha256","size":1,
                     "browser_download_url":"https://example.invalid/mac.zip.sha256"}]}]
        """
        let releases = GitHubReleaseParser.parse(data: Data(fixture.utf8))
        expect("update: parses GitHub releases", releases.count == 1 && releases.first?.version.description == "0.4.1")
        expect("update: parses asset digest and size", releases.first?.assets.first?.digestSha256 == String(repeating: "a", count: 64)
               && releases.first?.assets.first?.size == 42)
        let selection = UpdateAssetSelector.select(releases.first?.assets ?? [])
        expect("update: selects the macOS universal zip", selection.asset?.name == "3ds2apple-0.4.1-macos-universal.zip")
        expect("update: never selects checksum sidecars", selection.asset?.name.hasSuffix(".sha256") == false)
        let foreign = UpdateAssetSelector.select([UpdateAsset(name: "3ds2apple-0.4.1-windows-x64.zip", size: 1, digestSha256: nil,
                                                              downloadURL: URL(string: "https://example.invalid/w.zip"))])
        expect("update: rejects non-macOS packages", foreign.asset == nil && foreign.failure == .noAsset)
        expect("update: stable ignores pre-releases", LauncherUpdateCheck.chooseLatest(
            [release("v0.4.1-rc.1", preRelease: true), release("v0.4.0")], channel: .stable)?.version.description == "0.4.0")
        expect("update: prerelease channel offers the rc", LauncherUpdateCheck.chooseLatest(
            [release("v0.4.1-rc.1", preRelease: true), release("v0.4.0")], channel: .prerelease)?.version.description == "0.4.1-rc.1")

        // 3. The seven acceptance states through the real check service with a fake transport.
        let newest = await stateCheck(name: "newest", releases: [release("v0.4.0")], channel: .stable)
        expect("update: newest -> up to date", newest.status == .upToDate, newest.describe)
        let behind = await stateCheck(name: "behind", releases: [release("v0.4.1", macAsset: true)], channel: .stable)
        expect("update: behind -> available", behind.status == .available && behind.latestVersion?.description == "0.4.1", behind.describe)
        expect("update: behind offers the macOS asset", behind.hasAsset, behind.describe)
        let offline = await stateCheck(name: "offline", releases: [], channel: .stable, failure: .offline)
        expect("update: offline -> unavailable/offline", offline.status == .unavailable && offline.failure == .offline, offline.describe)
        let limited = await stateCheck(name: "rate-limited", releases: [], channel: .stable, statusCode: 403,
                                       headers: ["x-ratelimit-remaining": "0"])
        expect("update: rate limited -> unavailable/rate-limited",
               limited.status == .unavailable && limited.failure == .rateLimited, limited.describe)
        let pre = await stateCheck(name: "prerelease", releases: [release("v0.4.1-rc.1", preRelease: true), release("v0.4.0")],
                                   channel: .prerelease)
        expect("update: prerelease channel offers the rc", pre.status == .available && pre.latestVersion?.description == "0.4.1-rc.1", pre.describe)
        let stable = await stateCheck(name: "stable", releases: [release("v0.4.1-rc.1", preRelease: true), release("v0.4.0")],
                                      channel: .stable)
        expect("update: stable channel ignores the rc", stable.status == .upToDate, stable.describe)
        let skipDefaults = isolatedDefaults()
        let skipCheck = LauncherUpdateCheck(transport: FakeTransport(releases: [release("v0.4.1", macAsset: true)]),
                                            defaults: skipDefaults,
                                            releasesURL: URL(string: "https://example.invalid/releases")!,
                                            clock: { fixedNow })
        LauncherUpdateSettings.skip(SemanticVersion("0.4.1")!, skipDefaults)
        let skipped = await skipCheck.check(current: SemanticVersion("0.4.0")!, channel: .stable, manual: true)
        LauncherUpdateSettings.clearSkip(skipDefaults)
        let afterUnskip = await skipCheck.check(current: SemanticVersion("0.4.0")!, channel: .stable, manual: true)
        expect("update: skipped version is flagged then cleared", skipped.skipped && !afterUnskip.skipped,
               skipped.describe + " / " + afterUnskip.describe)

        // 4. Automatic check throttle.
        let throttleDefaults = isolatedDefaults()
        LauncherUpdateSettings.recordCheck(fixedNow, throttleDefaults)
        let throttleTransport = FakeTransport(releases: [release("v0.4.1", macAsset: true)])
        let throttleCheck = LauncherUpdateCheck(transport: throttleTransport, defaults: throttleDefaults,
                                                releasesURL: URL(string: "https://example.invalid/releases")!, clock: { fixedNow })
        let throttled = await throttleCheck.check(current: SemanticVersion("0.4.0")!, channel: .stable, manual: false)
        let forced = await throttleCheck.check(current: SemanticVersion("0.4.0")!, channel: .stable, manual: true)
        expect("update: automatic check is throttled, manual check is not",
               throttled.status == .notDue && forced.status == .available && throttleTransport.fetchCount == 1,
               "notDue=\(throttled.throttled) fetchCount=\(throttleTransport.fetchCount)")

        // 5. Verified download (real temp files, fake transport).
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("zl-update-selfcheck-" + UUID().uuidString.prefix(8), isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let payload = Data("3ds2apple self-check update package".utf8)
        let digest = UpdateFile.sha256(data: payload)
        let downloadDefaults = isolatedDefaults()
        let downloadTransport = FakeTransport(releases: [release("v0.4.1", macAsset: true, digest: digest, size: Int64(payload.count))])
        downloadTransport.downloads["https://example.invalid/download/mac.zip"] = payload
        let downloadService = LauncherUpdateService(
            currentVersion: SemanticVersion("0.4.0")!, dataRoot: tempRoot,
            installRoot: tempRoot.appendingPathComponent("install", isDirectory: true),
            defaults: downloadDefaults, transport: downloadTransport, clock: { fixedNow })
        await downloadService.check(manual: true)
        await downloadService.download()
        let metadata = downloadService.downloadMetadata
        let packagePath = metadata.map { _ in downloadService.updateRoot.appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("0.4.1", isDirectory: true)
            .appendingPathComponent(LauncherUpdateService.sanitizeFileName("3ds2apple-0.4.1-macos-universal.zip")) }
        expect("update: download is verified and cached",
               downloadService.phase == .downloaded && metadata?.sha256 == digest && metadata?.digestVerified == true
               && packagePath.map { FileManager.default.fileExists(atPath: $0.path) } == true,
               downloadService.lastError ?? "phase=\(downloadService.phase)")
        if let packagePath {
            expect("update: cached package hash matches", UpdateFile.sha256(packagePath) == digest)
        }
        // Corrupt digest must fail AND leave no verified package behind.
        let badDefaults = isolatedDefaults()
        let badTransport = FakeTransport(releases: [release("v0.4.1", macAsset: true, digest: String(repeating: "b", count: 64),
                                                           size: Int64(payload.count))])
        badTransport.downloads["https://example.invalid/download/mac.zip"] = payload
        let badService = LauncherUpdateService(currentVersion: SemanticVersion("0.4.0")!, dataRoot: tempRoot.appendingPathComponent("bad"),
                                               installRoot: tempRoot.appendingPathComponent("install", isDirectory: true),
                                               defaults: badDefaults, transport: badTransport, clock: { fixedNow })
        await badService.check(manual: true)
        await badService.download()
        let badCache = badService.updateRoot.appendingPathComponent("cache", isDirectory: true).appendingPathComponent("0.4.1")
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: badCache.path)) ?? []
        expect("update: checksum failure is rejected and deleted",
               badService.phase == .failed && leftovers.isEmpty, "phase=\(badService.phase) leftovers=\(leftovers)")

        // 6. Staging + real apply/rollback helper (fake .app bundles, fake waiting PID).
        let applyRoot = tempRoot.appendingPathComponent("apply", isDirectory: true)
        let installRoot = applyRoot.appendingPathComponent("app", isDirectory: true)
        try? FileManager.default.createDirectory(at: installRoot, withIntermediateDirectories: true)
        makeFakeApp(at: installRoot.appendingPathComponent(LauncherUpdateService.appBundleName),
                    version: "0.4.0", marker: "old-version")
        let stagingDefaults = isolatedDefaults()
        let applyTransport = FakeTransport(releases: [release("v0.4.1", macAsset: true)])
        let applyService = LauncherUpdateService(currentVersion: SemanticVersion("0.4.0")!, dataRoot: applyRoot,
                                                 installRoot: installRoot, defaults: stagingDefaults,
                                                 transport: applyTransport, clock: { fixedNow })
        // A verified fake package (zip created with ditto, the same layout the release ships).
        let packageRoot = applyRoot.appendingPathComponent("package", isDirectory: true)
        try? FileManager.default.createDirectory(at: packageRoot, withIntermediateDirectories: true)
        makeFakeApp(at: packageRoot.appendingPathComponent(LauncherUpdateService.appBundleName),
                    version: "0.4.1", marker: "new-version")
        let zipURL = applyRoot.appendingPathComponent("package.zip")
        _ = runProcess("/usr/bin/ditto", ["-c", "-k", "--keepParent",
                                         packageRoot.appendingPathComponent(LauncherUpdateService.appBundleName).path, zipURL.path])
        let zipData = (try? Data(contentsOf: zipURL)) ?? Data()
        let zipSha = UpdateFile.sha256(data: zipData)
        let cacheDir = applyService.updateRoot.appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("0.4.1", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cachedZip = cacheDir.appendingPathComponent("package.zip")
        try? zipData.write(to: cachedZip)
        let metadataDocument = UpdatePackageMetadata(version: "0.4.1", assetName: "package.zip", bytes: Int64(zipData.count),
                                                     sha256: zipSha, digestVerified: false, sourceURL: nil, downloadedAt: fixedNow)
        try? UpdateFile.writeJSON(metadataDocument, to: cacheDir.appendingPathComponent("package.json"))
        LauncherUpdateSettings.markStaged(version: SemanticVersion("0.4.1")!, package: cachedZip.path, stagingDefaults)
        let preparation = applyService.prepareApply()
        expect("update: prepareApply validates and stages the .app", preparation.ok, preparation.describe)
        let stagedPlan = preparation.plan
        let installMarkerBefore = readMarker(at: installRoot.appendingPathComponent(LauncherUpdateService.appBundleName))
        expect("update: preparing never touches the running app", installMarkerBefore == "old-version",
               "marker=\(installMarkerBefore ?? "nil")")
        // A throttled automatic check must not replace the prepared state with "checking"
        // and must not touch the network (QA1 D2 on macOS).
        LauncherUpdateSettings.recordCheck(fixedNow, stagingDefaults)
        let fetchBefore = applyTransport.fetchCount
        await applyService.check(manual: false)
        expect("update: throttled auto check keeps the prepared state",
               applyService.phase == .prepared && applyTransport.fetchCount == fetchBefore,
               "phase=\(applyService.phase) fetches=\(applyTransport.fetchCount - fetchBefore)")
        expect("update: helper script waits for the launcher PID before the swap",
               preparation.scriptPath.map { script in
                   guard let text = try? String(contentsOfFile: script, encoding: .utf8) else { return false }
                   let wait = text.range(of: "while kill -0")
                   let move = text.range(of: "mv \"$INSTALL\" \"$BACKUP\"")
                   return wait != nil && move != nil && wait!.lowerBound < move!.lowerBound
                       && text.contains("open \"$INSTALL\"")
               } == true)
        // Run the helper for real with a fake "launcher" PID (a sleeping shell process).
        if let plan = stagedPlan, preparation.ok {
            let runningPID = startSleepProcess()
            var realPlan = plan
            realPlan.launcherPID = runningPID
            if let scriptURL = preparation.scriptPath {
                try? LauncherUpdateService.posixScript(plan: realPlan).write(toFile: scriptURL, atomically: true, encoding: .utf8)
            }
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = [preparation.scriptPath!]
            try? helper.run()
            usleep(1_200_000)
            expect("update: running app untouched until the helper PID exits",
                   readMarker(at: installRoot.appendingPathComponent(LauncherUpdateService.appBundleName)) == "old-version")
            killSleepProcess(runningPID)
            let applied = await waitForApplyResult(applyService, timeout: 30)
            expect("update: helper applies the staged app after the launcher exits", applied?.status == "applied", applied?.describe ?? "no result")
            expect("update: new app bundle installed",
                   readMarker(at: installRoot.appendingPathComponent(LauncherUpdateService.appBundleName)) == "new-version")
            let backupBundle = applyService.updateRoot.appendingPathComponent("backup", isDirectory: true)
                .appendingPathComponent("0.4.0", isDirectory: true)
                .appendingPathComponent(LauncherUpdateService.appBundleName)
            expect("update: previous app bundle kept for rollback",
                   FileManager.default.fileExists(atPath: backupBundle.appendingPathComponent(LauncherUpdateService.executableRelativePath).path))

            // Rollback through the same helper mechanism; remove the applied result first.
            try? FileManager.default.removeItem(at: applyService.updateRoot.appendingPathComponent("apply-result.json"))
            let rollbackService = LauncherUpdateService(currentVersion: SemanticVersion("0.4.1")!, dataRoot: applyRoot,
                                                        installRoot: installRoot, defaults: stagingDefaults,
                                                        transport: applyTransport, clock: { fixedNow })
            let rollback = rollbackService.prepareRollback()
            expect("update: rollback prepares from the kept backup", rollback.ok, rollback.describe)
            if let rollbackPlan = rollback.plan, let rollbackScript = rollback.scriptPath {
                let runningPID2 = startSleepProcess()
                var realRollbackPlan = rollbackPlan
                realRollbackPlan.launcherPID = runningPID2
                try? LauncherUpdateService.posixScript(plan: realRollbackPlan).write(toFile: rollbackScript, atomically: true, encoding: .utf8)
                let rollbackHelper = Process()
                rollbackHelper.executableURL = URL(fileURLWithPath: "/bin/sh")
                rollbackHelper.arguments = [rollbackScript]
                try? rollbackHelper.run()
                usleep(800_000)
                killSleepProcess(runningPID2)
                let rolledBack = await waitForApplyResult(rollbackService, timeout: 30)
                expect("update: helper rolls back to the previous version", rolledBack?.status == "rolled_back", rolledBack?.describe ?? "no result")
                expect("update: old app bundle restored",
                       readMarker(at: installRoot.appendingPathComponent(LauncherUpdateService.appBundleName)) == "old-version")
            }
        }

        // 7. Apply result parsing.
        let appliedResult = LauncherUpdateService.parseApplyResult(Data("{\"action\":\"apply\",\"status\":\"applied\",\"version\":\"0.4.1\"}".utf8))
        let failedResult = LauncherUpdateService.parseApplyResult(Data("{\"action\":\"apply\",\"status\":\"failed\",\"version\":\"0.4.1\"}".utf8))
        expect("update: apply result parsing", appliedResult?.ok == true && failedResult?.ok == false)

        return checks
    }

    // MARK: - Helpers

    private static let fixedNow = Date(timeIntervalSince1970: 1_798_000_000)

    private static func isolatedDefaults() -> UserDefaults {
        let suite = "com.kratos.3ds2apple.selfcheck." + UUID().uuidString.prefix(8)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private static func release(_ tag: String, preRelease: Bool = false, macAsset: Bool = false,
                                digest: String? = nil, size: Int64 = 10) -> UpdateRelease {
        var assets: [UpdateAsset] = []
        if macAsset {
            assets.append(UpdateAsset(name: "3ds2apple-0.4.1-macos-universal.zip", size: size, digestSha256: digest,
                                      downloadURL: URL(string: "https://example.invalid/download/mac.zip")))
        }
        return UpdateRelease(tagName: tag, version: SemanticVersion(tag)!, isPrerelease: preRelease, isDraft: false,
                             publishedAt: fixedNow, htmlURL: nil, assets: assets)
    }

    private static func stateCheck(name: String, releases: [UpdateRelease], channel: LauncherUpdateChannel,
                                   failure: UpdateFailure = .none, statusCode: Int = 200,
                                   headers: [String: String] = [:]) async -> UpdateCheckResult {
        _ = name
        let transport = FakeTransport(releases: releases)
        transport.failure = failure
        transport.statusCode = statusCode
        transport.headers = headers
        let defaults = isolatedDefaults()
        let check = LauncherUpdateCheck(transport: transport, defaults: defaults,
                                        releasesURL: URL(string: "https://example.invalid/releases")!, clock: { fixedNow })
        return await check.check(current: SemanticVersion("0.4.0")!, channel: channel, manual: true)
    }

    private static func makeFakeApp(at url: URL, version: String, marker: String) {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        // The installed version marker exists from creation; the executable only records a
        // relaunch so the "old/new app installed" assertions cannot race the relaunch.
        try? marker.write(to: url.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
        let executable = macOS.appendingPathComponent("3ds2apple-launcher")
        try? ("#!/bin/sh\nprintf 'relaunched' > \"" + url.appendingPathComponent("relaunched.txt").path + "\"\n")
            .write(to: executable, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>com.kratos.3ds2apple.launcher</string>
        <key>CFBundleShortVersionString</key><string>\(version)</string>
        <key>CFBundleVersion</key><string>1</string>
        <key>CFBundleExecutable</key><string>3ds2apple-launcher</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        </dict></plist>
        """
        try? plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    }

    private static func readMarker(at app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("marker.txt"), encoding: .utf8)
    }

    private static func runProcess(_ executable: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    private static func startSleepProcess() -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 60"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            return process.processIdentifier
        } catch {
            return 0
        }
    }

    private static func killSleepProcess(_ pid: Int32) {
        guard pid > 0 else { return }
        kill(pid, SIGTERM)
        usleep(300_000)
        kill(pid, SIGKILL)
    }

    private static func waitForApplyResult(_ service: LauncherUpdateService, timeout: TimeInterval) async -> UpdateApplyResult? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let result = UpdateFile.readJSON(UpdateApplyResult.self,
                                                from: service.updateRoot.appendingPathComponent("apply-result.json")) {
                return result
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return nil
    }
}

/// Fake transport for the headless update self-checks: canned releases, status/headers and downloads.
final class FakeTransport: UpdateTransport {
    private let releases: [UpdateRelease]
    var statusCode = 200
    var failure: UpdateFailure = .none
    var headers: [String: String] = [:]
    var fetchCount = 0
    var downloads: [String: Data] = [:]
    var downloadFailure: UpdateFailure = .none

    init(releases: [UpdateRelease]) {
        self.releases = releases
    }

    func fetch(_ url: URL) async -> UpdateHTTPResponse {
        fetchCount += 1
        if failure != .none {
            return UpdateHTTPResponse(statusCode: 0, body: Data(), headers: [:], failure: failure, error: "fake failure")
        }
        let objects: [[String: Any]] = releases.map { release in
            [
                "tag_name": release.tagName,
                "draft": release.isDraft,
                "prerelease": release.isPrerelease,
                "assets": release.assets.map { asset in
                    [
                        "name": asset.name,
                        "size": asset.size,
                        "digest": asset.digestSha256.map { "sha256:" + $0 } ?? NSNull(),
                        "browser_download_url": asset.downloadURL?.absoluteString ?? NSNull(),
                    ] as [String: Any]
                },
            ]
        }
        let data = (try? JSONSerialization.data(withJSONObject: objects)) ?? Data("[]".utf8)
        return UpdateHTTPResponse(statusCode: statusCode, body: data, headers: headers)
    }

    func download(_ url: URL, to destination: URL) async -> UpdateHTTPResponse {
        if downloadFailure != .none {
            return UpdateHTTPResponse(statusCode: 0, body: Data(), headers: [:], failure: downloadFailure, error: "fake download failure")
        }
        guard let payload = downloads[url.absoluteString] else {
            return UpdateHTTPResponse(statusCode: 404, body: Data(), headers: [:], failure: .httpStatus, error: "not found")
        }
        do {
            try payload.write(to: destination, options: .atomic)
            return UpdateHTTPResponse(statusCode: 200, body: payload, headers: [:])
        } catch {
            return UpdateHTTPResponse(statusCode: 0, body: Data(), headers: [:], failure: .ioError, error: error.localizedDescription)
        }
    }
}
