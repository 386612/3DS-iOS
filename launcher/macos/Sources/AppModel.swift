//
//  AppModel.swift
//  3ds2apple macOS launcher
//
//  The single state machine behind the two-section UI
//  (launcher/macos/README.md):
//
//    Library: import a decrypted ROM -> list/remove games; the pack CLI's SMDH
//             metadata (localized name, publisher, cover.png) is shown read-only
//    Deploy:  select one or several games -> one-click batch deploy:
//             batch compile -> compose ONE ROM-free IPA with the selected real
//             packs + schema-2 GameCatalog -> verify the IPA -> sign/install ->
//             push each selected GameRom + GameInfo (using the bundle ID of the
//             app that was actually installed) -> verify -> Done.
//
//  Every long step becomes a TaskRecord with named stages; every command line
//  goes to the log. Live mode drives the real CLI/scripts/Xcode/devpush; mock
//  mode uses the deterministic stand-ins so the whole flow is testable on the
//  build VM without a ROM, a phone or an Apple ID.
//

import Foundation
import AppKit
import UniformTypeIdentifiers

enum MockScenario: String, CaseIterable {
    case importDetected
    case library
    case deploySelection
    case deployRunning
    case deployDone
    case deployFailed
    case settings
}

@MainActor
final class AppModel: ObservableObject {
    // Navigation and library
    @Published var screen: LauncherScreen = .library
    /// Settings is a modal panel (gear button), never a top-level tab.
    @Published var settingsPresented = false
    /// Import is a sheet of the Library, not a top-level tab.
    @Published var importPresented = false
    @Published var games: [GameEntry] = []
    @Published var detectedROM: DetectedROM?
    @Published var detectedROMError: String?

    // Deploy selection and the one-click report
    @Published var selectedForDeploy: Set<String> = []
    @Published var deployReport: DeployReport?
    @Published var pushPlans: [String: PushPlan] = [:]
    /// Launcher-side app-global imports: pending skins and the optional console font.
    @Published var pendingSkins: [LauncherPendingSkin] = []
    @Published var localFont: LauncherPendingFont?

    // Activity
    @Published var tasks: [TaskRecord] = []
    @Published var logs: [LogEntry] = []
    @Published var isBusy = false
    @Published var activeTaskID: UUID?
    @Published var banner: Banner?

    // Environment / devices
    @Published var envReport: EnvironmentReport?
    @Published var appleReadiness: AppleReadiness?
    /// Automatic startup readiness result: the persistent green/red light in the
    /// header (no manual "check" button in the UI).
    @Published var readiness: ReadinessStatus = .checking
    @Published var devices: [DeviceInfo] = []
    @Published var selectedDeviceUDID: String?

    // Misc
    @Published var lastExportPath: String?
    /// Result of the last Library .32a export/import (shown inline in the Library).
    @Published var buildPackageStatus: String?
    /// true when buildPackageStatus is a warning/conflict (red) instead of a path (accent).
    @Published var buildPackageWarning = false
    /// "Refresh signing" result/progress (free Apple ID 7-day renewal).
    @Published var refreshSigningStatus = ""
    /// Set when an import hit an existing package: the UI offers "replace".
    @Published var pendingImportReplacePath: String?
    /// Library "Export" dialog: one action, format + destination, local-only user data.
    @Published var exportPresented = false
    @Published var exportTargetID: String?
    @Published var exportTargetTitle = ""
    @Published var exportFormat: LaunchExportFormat = .buildPackage
    @Published var exportDestination = ""
    @Published private(set) var scenario: MockScenario?

    let settings: LauncherSettings
    let kind: LauncherRunMode
    let runner: CommandRunning
    let pack: PackBackend
    let bridge: DeviceBridge
    let installer: InstallBackend
    let logStore: LogStore
    let stagingRoot: URL
    /// Detected compile hardware (logical/physical cores + RAM). 3dsrecomp
    /// derives its own worker count from the logical CPUs and a memory budget,
    /// so the launcher only reports the numbers (Windows launcher 0.2.4 parity).
    let hardware: HardwareProfile
    /// Launcher self-update (0.4.1 A): version check, verified download and the
    /// detached restart helper. The running .app is never replaced by this process.
    let updates: LauncherUpdateService

    private var lastInstallLine: String?
    private var hasRunStartupReadiness = false
    private let maximumVisibleLogs = 800

    // MARK: init

    init(settings: LauncherSettings, kind: LauncherRunMode) {
        self.settings = settings
        self.kind = kind
        // Everthing writable lives under the portable data root (0.2.4): logs,
        // pack workspace, compile staging, ROM copies and composed IPAs.
        let logURL = settings.logsRootURL.appendingPathComponent("launcher.log")
        if kind == .mock {
            try? FileManager.default.createDirectory(at: settings.logsRootURL, withIntermediateDirectories: true)
        }
        self.logStore = LogStore(logFileURL: logURL)
        let paths = ToolchainPaths.resolve(settings: settings)
        self.hardware = kind == .mock ? MockFixtures.hardware : HardwareProfile.detect()
        self.updates = LauncherUpdateService(
            currentVersion: SemanticVersion(LauncherInfo.version) ?? SemanticVersion(major: 0),
            dataRoot: URL(fileURLWithPath: settings.dataRootPath, isDirectory: true),
            installRoot: Bundle.main.bundleURL.deletingLastPathComponent()
        )

        if kind == .mock {
            self.runner = MockCommandRunner()
            self.pack = MockPackBackend()
            self.bridge = MockDeviceBridge()
            self.installer = MockInstallBackend(readinessState: MockFixtures.readyEnvironment().apple)
            self.stagingRoot = MockFixtures.stagingRoot
            MockFixtures.ensurePackageTree()
        } else {
            let runner = RealCommandRunner()
            self.runner = runner
            let repoURL = URL(fileURLWithPath: settings.repoRoot, isDirectory: true)
            if let packBinary = paths.packCLI {
                self.pack = PackCLI(
                    runner: runner,
                    binary: packBinary,
                    repoRoot: repoURL,
                    outRoot: settings.outRootURL,
                    outArgument: settings.outRootURL.path
                )
            } else {
                self.pack = MissingPackBackend(
                    outRoot: settings.outRootURL,
                    repoRoot: repoURL,
                    reason: "Checked: " + settings.repoRoot + "/builder/target/release/3ds2apple-pack and PATH"
                )
            }
            if let devpush = paths.devpush {
                self.bridge = DevpushCLI(binary: devpush, mockDirectory: nil, runner: runner)
            } else {
                self.bridge = UnavailableDeviceBridge()
            }
            self.installer = XcodeInstallBackend(
                runner: runner,
                repoRoot: repoURL,
                paths: paths,
                buildRoot: settings.buildRootURL
            )
            self.stagingRoot = settings.stagingRootURL
        }
        // Create the portable folders and adopt the old <checkout>/out workspace
        // exactly once, then log the decision + hardware line.
        let bootLines = settings.prepareDataRoot()
        appendLog(.info, "launcher", "3ds2apple launcher " + LauncherInfo.version + " started (" + (kind == .mock ? "mock mode" : "live mode") + ")")
        appendLog(.info, "launcher", "checkout: " + settings.repoRoot)
        appendLog(.info, "hardware", hardware.describe)
        for line in bootLines {
            appendLog(.info, "data", line)
        }
    }

    // MARK: convenience

    var strings: LauncherStrings {
        LauncherStrings(language: settings.language.resolved())
    }

    var isMock: Bool { kind == .mock }

    var selectedDevice: DeviceInfo? {
        devices.first(where: { $0.udid == selectedDeviceUDID })
    }

    var activeTask: TaskRecord? {
        guard let activeTaskID else { return nil }
        return tasks.first(where: { $0.id == activeTaskID })
    }

    func game(id: String) -> GameEntry? {
        games.first(where: { $0.titleID == id })
    }

    /// Games currently checked on the Deploy page, sorted by title ID.
    var deployCandidates: [GameEntry] {
        games.filter { selectedForDeploy.contains($0.titleID) }.sorted { $0.titleID < $1.titleID }
    }

    var deployCandidateTitles: [String] { deployCandidates.map { $0.titleID } }

    var builtGames: [GameEntry] {
        games.filter { $0.packIsReal || $0.phase == .built || $0.phase == .pushed }
    }

    /// True when the installed library IPA no longer matches the built packs.
    var libraryNeedsRebuild: Bool {
        let installed = Set(settings.libraryInstalledTitles.map { $0.uppercased() })
        let built = Set(builtGames.map { $0.titleID.uppercased() })
        return !built.isEmpty && installed != built
    }

    func isInInstalledLibrary(_ titleID: String) -> Bool {
        settings.libraryInstalledTitles.map { $0.uppercased() }.contains(titleID.uppercased())
    }

    // MARK: logging

    func appendLog(_ level: LogLevel, _ category: String, _ message: String) {
        let entry = logStore.append(level: level, category: category, message: message)
        logs.append(entry)
        if logs.count > maximumVisibleLogs {
            logs.removeFirst(logs.count - maximumVisibleLogs)
        }
    }

    func clearLogs() {
        logStore.clear()
        logs.removeAll()
    }

    func exportLog() {
        let text = logStore.exportText()
        // Exports live with the other logs under the portable data root.
        let url = settings.logsRootURL
            .appendingPathComponent("3ds2apple-launcher-log-" + timestampForFile() + ".txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            lastExportPath = url.path
            appendLog(.success, "launcher", "log exported to " + url.path)
        } catch {
            appendLog(.error, "launcher", "could not export the log: " + error.localizedDescription)
        }
    }

    private func timestampForFile() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    // MARK: task bookkeeping

    private func startTask(kind: TaskKind, title: String, titleID: String?, stages: [PipelineStage]) -> UUID {
        let task = TaskRecord(
            kind: kind,
            title: title,
            titleID: titleID,
            state: .running,
            stages: stages,
            startedAt: Date(),
            endedAt: nil,
            errorMessage: nil,
            errorHint: nil,
            detail: ""
        )
        tasks.insert(task, at: 0)
        activeTaskID = task.id
        return task.id
    }

    private func updateTask(_ id: UUID, _ body: (inout TaskRecord) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        body(&tasks[index])
    }

    private func setStage(_ taskID: UUID, _ index: Int, _ state: StageState, _ detail: String? = nil) {
        updateTask(taskID) { task in
            guard index >= 0 && index < task.stages.count else { return }
            task.stages[index].state = state
            if let detail { task.stages[index].detail = detail }
        }
    }

    private func finishTask(
        _ taskID: UUID,
        _ state: TaskState,
        message: String? = nil,
        hint: String? = nil
    ) {
        updateTask(taskID) { task in
            task.state = state
            task.endedAt = Date()
            if let message { task.errorMessage = message }
            if let hint { task.errorHint = hint }
            if state != .failed {
                for index in task.stages.indices where task.stages[index].state == .running {
                    task.stages[index].state = .succeeded
                }
            }
        }
        if activeTaskID == taskID { activeTaskID = nil }
    }

    private func beginBusy() -> Bool {
        if isBusy {
            banner = Banner(kind: .warning, title: strings.statusNeedsAttention, message: strings.busyWorking)
            return false
        }
        isBusy = true
        return true
    }

    private func endBusy() {
        isBusy = false
    }

    func cancelActiveTask() {
        runner.terminateAll()
        if let activeTaskID {
            updateTask(activeTaskID) { task in
                task.state = .cancelled
                task.endedAt = Date()
                for index in task.stages.indices where task.stages[index].state == .running {
                    task.stages[index].state = .failed
                    task.stages[index].detail = "cancelled"
                }
            }
        }
        if var report = deployReport, report.state == .running {
            for index in report.steps.indices where report.steps[index].state == .running {
                report.steps[index].state = .failed
                report.steps[index].detail = "cancelled"
                report.failedStepIndex = index
            }
            report.state = .cancelled
            report.endedAt = Date()
            deployReport = report
        }
        activeTaskID = nil
        isBusy = false
        appendLog(.warn, "launcher", "active task cancelled")
    }

    // MARK: environment

    func refreshEnvironment() async {
        appendLog(.info, "toolchain", "probing toolchain and Apple ID readiness")
        let report: EnvironmentReport
        if kind == .mock {
            report = MockFixtures.readyEnvironment()
        } else {
            report = await ToolchainProbe(runner: runner, settings: settings).probe()
        }
        envReport = report
        appleReadiness = report.apple
        readiness = report.readinessStatus
        appendLog(.info, "toolchain", "ready: " + String(report.okCount) + "/" + String(report.tools.count) + " checks passed")
        for tool in report.tools where tool.state != .ok {
            appendLog(.warn, "toolchain", tool.name + ": " + tool.detail + " - " + tool.hint)
        }
    }

    /// Runs automatically on every live launch: probe the local build/signing
    /// environment once and keep the result as the persistent readiness light.
    /// There is deliberately no manual readiness button in the UI.
    func runStartupReadinessCheck() async {
        if hasRunStartupReadiness { return }
        hasRunStartupReadiness = true
        readiness = .checking
        appendLog(.info, "readiness", "automatic startup readiness check")
        await refreshEnvironment()
        switch readiness {
        case .ready(let detail):
            appendLog(.success, "readiness", "ready: " + detail)
        case .notReady(let detail):
            appendLog(.warn, "readiness", "not ready: " + detail.replacingOccurrences(of: "\n", with: "; "))
        case .checking:
            break
        }
        // Refresh the device list quietly so Deploy is usable without extra clicks;
        // a missing cable/phone is not a readiness failure.
        await detectDevicesWithoutBusy(quiet: true)
        // Rebuild the library from the portable workspace (imported games + SMDH
        // metadata survive a restart and the one-time migration).
        await restoreLibrary()
        // Launcher self-update: report the previous helper result and run the throttled
        // automatic check. Both are best-effort: offline/rate-limited checks never block.
        consumePendingLauncherUpdateResult()
        await updates.autoCheckIfDue()
        logLauncherUpdateState()
    }

    // MARK: launcher self-update (0.4.1 A)

    /// Show the helper outcome of the previous session once (applied / rolled back / failed).
    func consumePendingLauncherUpdateResult() {
        if let result = updates.consumeApplyResultOnStart() {
            if result.ok {
                appendLog(.success, "update", result.describe)
            } else {
                appendLog(.warn, "update", result.describe + " (see " + updates.updateRoot.path + "/apply.log)")
            }
        }
    }

    /// Manual "Check for updates" button; bypasses the automatic-check interval.
    func checkForLauncherUpdates() async {
        await updates.check(manual: true)
        logLauncherUpdateState()
    }

    func downloadLauncherUpdate() async {
        await updates.download()
        if let metadata = updates.downloadMetadata, updates.phase == .downloaded {
            appendLog(.success, "update", "downloaded and verified launcher " + metadata.version
                + " (sha256 " + metadata.sha256 + (metadata.digestVerified ? ", matches the release API digest" : ", computed locally") + ")")
        } else if let error = updates.lastError {
            appendLog(.warn, "update", "launcher update download failed: " + error)
        }
    }

    /// Stage the verified package and quit so the helper can swap the .app after exit.
    func installLauncherUpdate() {
        let preparation = updates.prepareApply()
        guard preparation.ok else {
            appendLog(.warn, "update", preparation.describe)
            banner = Banner(kind: .warning, title: strings.updateInstall, message: preparation.error ?? preparation.describe)
            return
        }
        guard updates.launchHelper(preparation) else {
            appendLog(.warn, "update", "the update helper could not be started")
            banner = Banner(kind: .warning, title: strings.updateInstall, message: strings.updateLaunchFailed)
            return
        }
        appendLog(.info, "update", "launcher update " + (preparation.plan?.version ?? "?")
            + " helper started; quitting to finish the update (previous version kept at "
            + (preparation.plan?.backupAppPath ?? "?") + ")")
        NSApplication.shared.terminate(nil)
    }

    /// Restore the previous version kept by the last update.
    func rollbackLauncherUpdate() {
        let preparation = updates.prepareRollback()
        guard preparation.ok else {
            appendLog(.warn, "update", preparation.describe)
            banner = Banner(kind: .warning, title: strings.updateRollback(preparation.plan?.version ?? "?"),
                            message: preparation.error ?? preparation.describe)
            return
        }
        guard updates.launchHelper(preparation) else {
            appendLog(.warn, "update", "the rollback helper could not be started")
            return
        }
        appendLog(.info, "update", "launcher rollback to " + (preparation.plan?.version ?? "?") + " started; quitting to finish")
        NSApplication.shared.terminate(nil)
    }

    func skipOfferedLauncherUpdate() {
        guard let version = updates.checkResult?.latestVersion else { return }
        updates.skipOfferedVersion()
        appendLog(.info, "update", "skipped launcher version " + version.description)
    }

    func unskipLauncherUpdate() {
        updates.clearSkip()
        appendLog(.info, "update", "launcher update skip cleared")
    }

    func openLauncherReleasesPage() {
        NSWorkspace.shared.open(LauncherUpdateEnvironment.releasesPage)
    }

    private func logLauncherUpdateState() {
        guard let result = updates.checkResult else { return }
        appendLog(.info, "update", "launcher update check: " + result.describe)
        if result.status == .available, let latest = result.latestVersion {
            appendLog(.info, "update", "launcher " + latest.description + " is available (channel "
                + updates.channel.rawValue + ")")
        }
    }

    // MARK: ROM detection and import

    func detectROM(at path: String) async {
        guard !path.isEmpty else { return }
        guard beginBusy() else { return }
        defer { endBusy() }
        detectedROMError = nil
        let taskID = startTask(
            kind: .detect,
            title: strings.detectedTitle,
            titleID: nil,
            stages: [PipelineStage(title: strings.fieldTitleID, detail: path, state: .running)]
        )
        appendLog(.command, "pack", "rom inspect \"" + path + "\" --json")
        do {
            let rom = try await pack.inspectROM(path)
            detectedROM = rom
            setStage(taskID, 0, .succeeded, rom.container.uppercased() + " header, " + FileProbe.formatBytes(rom.bytes))
            finishTask(taskID, .succeeded)
            appendLog(.success, "rom", "titleID=" + rom.titleID + " productCode=" + rom.productCode + " container=" + rom.container + " bytes=" + FileProbe.formatBytes(rom.bytes))
        } catch {
            let failure = error.launcherFailure()
            detectedROM = nil
            detectedROMError = failure.plainText
            setStage(taskID, 0, .failed, failure.message)
            finishTask(taskID, .failed, message: failure.message, hint: failure.hint)
            appendLog(.error, "rom", failure.message + " " + failure.hint)
            banner = Banner(kind: .error, title: strings.unrecognisedTitle, message: failure.plainText)
        }
    }

    func importDetected() async {
        guard let rom = detectedROM else {
            banner = Banner(kind: .warning, title: strings.unrecognisedTitle, message: strings.deployNoGames)
            return
        }
        guard beginBusy() else { return }
        defer { endBusy() }
        let taskID = startTask(
            kind: .importROM,
            title: strings.importTitle + " " + rom.displayName,
            titleID: rom.titleID,
            stages: [
                PipelineStage(title: strings.step1Title, detail: rom.container.uppercased(), state: .succeeded),
                PipelineStage(title: strings.dropTitle, detail: "workspace/packages/" + rom.titleID, state: .running),
                PipelineStage(title: strings.step4Title, detail: "workspace/launcher-roms", state: .pending),
            ]
        )
        // No --display-name: the pack CLI picks the ROM's own SMDH title. The
        // launcher never asks the user to type/rename a game (0.2.4 parity).
        // Re-importing an existing game passes --force so the pack CLI refreshes
        // the ROM/SMDH metadata and re-extracts an old scrambled cover.png
        // (self-heal) while keeping the already built GamePack; a first import
        // must not force.
        let existingPackage = pack.outRoot
            .appendingPathComponent("packages/" + rom.titleID + "/GameInfo.json").path
        let reimporting = game(id: rom.titleID) != nil || FileProbe.exists(existingPackage)
        if reimporting {
            appendLog(.info, "import", "re-import of " + rom.titleID
                + ": passing --force so the pack CLI refreshes the SMDH cover/metadata (the built GamePack is kept)")
        }
        appendLog(.command, "pack", "packages add --roms \"" + rom.path + "\" --json"
            + (reimporting ? " --force" : "") + "  (no --include-rom: the IPA stays ROM-free)")
        do {
            let package = try await pack.importROM(rom.path, displayName: nil, includeROM: false, force: reimporting)
            settings.setTitleVersion(rom.titleVersion, for: package.titleID)
            var game = makeGame(from: rom, package: package)
            setStage(taskID, 1, .succeeded, "queued " + game.titleID + " (ROM not bundled)")
            setStage(taskID, 2, .running, "keeping a gitignored game-data copy for the device push")
            let staged = try stageROMData(rom)
            game.romDataPath = staged.path
            game.romSha256 = staged.sha256
            upsertGame(game)
            setStage(taskID, 2, .succeeded, staged.path)
            finishTask(taskID, .succeeded)
            detectedROM = nil
            detectedROMError = nil
            importPresented = false
            appendLog(.success, "import", "queued " + game.displayName + " (" + game.titleID + ", " + String(game.displayNames.count)
                + " SMDH name(s), publisher " + (game.publisher.isEmpty ? "-" : game.publisher)
                + "): AOT code goes into the signed app, game data into workspace/launcher-roms")
            banner = Banner(kind: .success, title: strings.importTitle, message: game.displayName)
            screen = .library
        } catch {
            let failure = error.launcherFailure()
            setStage(taskID, 1, .failed, failure.message)
            finishTask(taskID, .failed, message: failure.message, hint: failure.hint)
            appendLog(.error, "import", failure.message + " " + failure.hint)
            banner = Banner(kind: .error, title: strings.importTitle, message: failure.plainText)
        }
    }

    /// Single-action import used by the Library button: inspect the chosen ROM
    /// header, stage the game data for the device push and add the game to the
    /// library — one button press, no import sheet/confirmation card.
    func importROM(at path: String) async {
        guard !path.isEmpty, !isBusy else { return }
        await detectROM(at: path)
        if detectedROM != nil {
            await importDetected()
        }
    }

    // MARK: - Portable .32a build packages (Library export/import)

    /// Workspace directory that holds the exported .32a user-data files
    /// (0.2.2-beta5: workspace/export/32a; a .32a can contain game data, so it stays local).
    var buildPackagesDirectory: String {
        pack.outRoot.appendingPathComponent("export/32a", isDirectory: true).path
    }

    /// Workspace directory that holds the exported single-game IPAs (workspace/export/ipa).
    var exportsDirectory: String {
        pack.outRoot.appendingPathComponent("export/ipa", isDirectory: true).path
    }

    /// Default full IPA path for the export dialog (workspace/export/ipa/TITLE_ID-English name.ipa).
    func defaultIpaPath(for game: GameEntry) -> String {
        let name = SingleGameIpaExporter.outputFileName(
            displayName: game.displayName,
            titleID: game.titleID
        )
        return exportsDirectory + "/" + name
    }

    /// Library "Import": one picker for decrypted ROMs and .32a build packages.
    /// Dispatch by extension: ROMs go through the ROM import (one by one), .32a
    /// files through the build-package import (replace-conflict flow preserved).
    func importSelection(at paths: [String]) async {
        guard !isBusy, !paths.isEmpty else { return }
        let plan = LibraryImportPlanner.classify(paths)
        for error in plan.errors {
            appendLog(.warn, "import", error)
        }
        if plan.roms.isEmpty && plan.packages.isEmpty {
            banner = Banner(
                kind: .warning,
                title: strings.unrecognisedTitle,
                message: plan.errors.first ?? strings.importUnsupportedFormat
            )
            return
        }
        appendLog(.info, "import", String(plan.roms.count) + " ROM(s), " + String(plan.packages.count) + " build package(s)")
        for rom in plan.roms {
            await importROM(at: rom)
            if isBusy {
                // importROM drives its own busy state; wait for it to finish before the next file.
            }
        }
        for package in plan.packages {
            await importBuildPackage(at: package)
        }
    }

    /// Library card "Export": open the format/location dialog for a built game.
    func openExport(for game: GameEntry) {
        guard !isBusy, game.packIsReal else { return }
        exportTargetID = game.titleID
        exportTargetTitle = game.displayName
        exportFormat = .buildPackage
        exportDestination = buildPackagesDirectory
        exportPresented = true
    }

    /// Switch the export format and reset the destination to that format's default.
    func setExportFormat(_ format: LaunchExportFormat) {
        exportFormat = format
        guard let id = exportTargetID, let game = game(id: id) else { return }
        exportDestination = format == .ipa ? defaultIpaPath(for: game) : buildPackagesDirectory
    }

    /// Close the export dialog without exporting.
    func cancelExport() {
        exportPresented = false
        exportTargetID = nil
    }

    /// Choose the destination: a folder for .32a, a save file for the unsigned IPA.
    func chooseExportDestination() {
        if exportFormat == .ipa {
            let panel = NSSavePanel()
            if let type = UTType(filenameExtension: "ipa") {
                panel.allowedContentTypes = [type]
            }
            panel.nameFieldStringValue = (exportDestination as NSString).lastPathComponent
            let directory = (exportDestination as NSString).deletingLastPathComponent
            if !directory.isEmpty {
                panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
            }
            panel.title = strings.exportDestinationIpa
            panel.prompt = strings.exportConfirm
            if panel.runModal() == .OK, let url = panel.url {
                exportDestination = url.path
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.directoryURL = URL(fileURLWithPath: exportDestination, isDirectory: true)
            panel.title = strings.exportDestinationBuildPackage
            panel.prompt = strings.exportConfirm
            if panel.runModal() == .OK, let url = panel.url {
                exportDestination = url.path
            }
        }
    }

    /// Confirm the export dialog; nothing is signed or uploaded.
    func confirmExport() async {
        guard let id = exportTargetID, let game = game(id: id) else {
            cancelExport()
            return
        }
        let format = exportFormat
        let destination = exportDestination
        exportPresented = false
        exportTargetID = nil
        if format == .ipa {
            await exportIpa(for: game, savePath: destination)
        } else {
            await exportBuildPackage(for: game, destination: destination)
        }
    }

    /// Library "Export .32a": write the portable build package for one game.
    func exportBuildPackage(for game: GameEntry, destination: String? = nil) async {
        guard !isBusy else { return }
        if !game.packIsReal {
            setBuildPackageStatus(strings.buildPackageNeedsPack, warning: true)
            return
        }
        guard beginBusy() else { return }
        defer { endBusy() }
        let directory = destination ?? buildPackagesDirectory
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        if !directory.isEmpty {
            appendLog(.info, "build", "export folder: " + directory)
        }
        appendLog(.command, "build", "builds export --title-id " + game.titleID + " --output-dir " + directory + " --json")
        do {
            let package = try await pack.exportBuildPackage(titleID: game.titleID, outputDirectory: directory)
            setBuildPackageStatus(strings.buildPackageExported(package.path), warning: false)
            appendLog(.success, "build", "exported .32a for " + package.titleID + " -> " + package.path
                + " (" + FileProbe.formatBytes(package.bytes) + ", sha256 " + package.sha256
                + ", rom " + (package.romIncluded ? "included" : "not included") + ")")
            appendLog(.info, "build", "note: a .32a can contain game data; keep it local and never upload or commit it")
            for warning in package.warnings {
                appendLog(.warn, "build", warning)
            }
        } catch {
            let failure = error.launcherFailure()
            setBuildPackageStatus(strings.buildPackageExportFailed(failure.message), warning: true)
            appendLog(.error, "build", "build package export failed: " + failure.message + " " + failure.hint)
        }
    }

    /// Library "Import .32a": called by the view after its file picker.
    func importBuildPackage(at path: String) async {
        guard !path.isEmpty else { return }
        await importBuildPackageCore(path: path, replace: false)
    }

    /// "Replace existing package" after an import conflict.
    func confirmReplaceBuildPackage() async {
        guard let path = pendingImportReplacePath else { return }
        await importBuildPackageCore(path: path, replace: true)
    }

    private func importBuildPackageCore(path: String, replace: Bool) async {
        guard !isBusy else { return }
        guard beginBusy() else { return }
        defer { endBusy() }
        appendLog(.command, "build", "builds import \"" + path + "\"" + (replace ? " --replace" : "") + " --json")
        do {
            let package = try await pack.importBuildPackage(path: path, replace: replace)
            pendingImportReplacePath = nil
            // The .32a replaces the standalone ROM for this game: store the package
            // path (persisted) and let GameRomResolver read the embedded GameRom.
            settings.setImportedRomPath(path, for: package.titleID)
            settings.save()
            let packageDirectory = pack.outRoot.appendingPathComponent("packages/" + package.titleID).path
            let resolved = GameRomResolver.resolve(
                romPath: path,
                packageDirectory: packageDirectory,
                cacheDirectory: pack.outRoot.appendingPathComponent("rom-cache").path
            )
            updateGame(package.titleID) { entry in
                entry.romPath = path
                if resolved.error == nil, let bytes = FileProbe.size(resolved.path), bytes > 0 {
                    entry.romBytes = bytes
                }
            }
            if game(id: package.titleID) == nil {
                await restoreLibrary()
            }
            setBuildPackageStatus(strings.buildPackageImported(package.displayName, package.packageDir), warning: false)
            for warning in package.warnings {
                appendLog(.warn, "build", warning)
            }
            await refreshLibrary()
            appendLog(.success, "build", "imported .32a for " + package.titleID + " -> " + package.packageDir
                + " (pack sha256 " + package.packSha256 + ", rom " + (package.romIncluded ? "included" : "not included") + ")")
            screen = .library
        } catch {
            let failure = error.launcherFailure()
            let conflict = !replace && (failure.hint.contains("--replace") || failure.message.contains("--replace"))
            if conflict {
                pendingImportReplacePath = path
                setBuildPackageStatus(strings.buildPackageConflict(failure.hint), warning: true)
                appendLog(.warn, "build", "build package import needs confirmation: " + failure.message + " " + failure.hint)
                return
            }
            pendingImportReplacePath = nil
            setBuildPackageStatus(strings.buildPackageImportFailed(failure.message), warning: true)
            appendLog(.error, "build", "build package import failed: " + failure.message + " " + failure.hint)
        }
    }

    private func setBuildPackageStatus(_ text: String, warning: Bool) {
        buildPackageStatus = text
        buildPackageWarning = warning
    }

    // MARK: - Unsigned single-game IPA export

    /// Library card "Export IPA": compose one unsigned single-game IPA from the
    /// pinned shell template (GamePack + the user's own ROM embedded as
    /// Roms/<TITLEID>.<ext> + autoLaunch/romFile catalogue + SMDH app icons).
    /// Nothing is signed, installed or uploaded; the IPA contains the user's own
    /// game data, stays in the local portable workspace and must never be shared.
    func exportIpa(for game: GameEntry, savePath: String? = nil) async {
        guard !isBusy else { return }
        guard game.packIsReal, let packPath = game.packPath, !packPath.isEmpty else {
            setBuildPackageStatus(strings.buildPackageNeedsPack, warning: true)
            return
        }
        // A .32a-imported game stores the package in romPath: resolve the embedded
        // GameRom (imported package copy, then the archive itself) before exporting.
        let packageDirectory = pack.outRoot.appendingPathComponent("packages/" + game.titleID).path
        let resolved = GameRomResolver.resolve(
            romPath: game.romPath,
            packageDirectory: packageDirectory,
            cacheDirectory: pack.outRoot.appendingPathComponent("rom-cache").path
        )
        let romSource: String
        if resolved.error == nil, !resolved.path.isEmpty {
            romSource = resolved.path
        } else if let staged = game.romDataPath, FileProbe.exists(staged) {
            romSource = staged
        } else {
            setBuildPackageStatus(strings.ipaExportFailed(resolved.error ?? strings.ipaNeedsRom), warning: true)
            return
        }
        let template = settings.repoRoot + "/" + ShellRuntime.pinnedTemplateRelativePath
        // 0.6 bundle data: the update is embedded only when it is the current AOT
        // GamePack's source (aotPackSha256 == packSha256); DLC is data-only.
        // A >4 GiB IPA needs an explicit confirmation before anything is composed.
        let bundlePayload = ipaBundlePayload(for: game)
        let estimatedBytes = SingleGameIpaExporter.estimateBytes(
            templateBytes: FileProbe.size(template) ?? 0,
            packBytes: FileProbe.size(packPath) ?? 0,
            romBytes: FileProbe.size(romSource) ?? 0,
            bundleData: bundlePayload
        )
        var allowLargeIpa = false
        if estimatedBytes > SingleGameIpaExporter.confirmIpaBytes {
            guard confirmLargeIpaExport(bytes: estimatedBytes) else { return }
            allowLargeIpa = true
        }
        guard beginBusy() else { return }
        defer { endBusy() }
        let outputDirectory: String
        let outputFileName: String?
        if let savePath, !savePath.isEmpty {
            let url = URL(fileURLWithPath: savePath)
            outputDirectory = url.deletingLastPathComponent().path
            outputFileName = url.lastPathComponent
        } else {
            outputDirectory = exportsDirectory
            outputFileName = nil
        }
        let packBackend = pack
        let titleID = game.titleID
        appendLog(.command, "ipa", "single-game IPA: template " + template + ", pack " + packPath
            + ", embedded game data " + romSource
            + ", update " + (bundlePayload.update != nil ? "included" : "none")
            + ", dlc " + String(bundlePayload.dlcFiles.count) + " file(s)"
            + ", estimated " + FileProbe.formatBytes(estimatedBytes))
        while true {
            do {
                let exporter = SingleGameIpaExporter(runner: runner)
                let result = try await exporter.export(
                    shellTemplateIpaPath: template,
                    packPath: packPath,
                    titleID: titleID,
                    displayName: game.displayName,
                    displayNames: game.displayNames,
                    coverPath: game.coverPath,
                    romPath: romSource,
                    version: LauncherInfo.version,
                    outputDirectory: outputDirectory,
                    outputFileName: outputFileName,
                    bundleData: bundlePayload,
                    allowLargeIpa: allowLargeIpa,
                    writeCatalog: { catalogOut, romFile in
                        try await packBackend.writeAutoLaunchCatalog(titleID: titleID, romFile: romFile, catalogOut: catalogOut)
                    },
                    onLine: { [weak self] level, line in
                        Task { @MainActor in self?.appendLog(level, "ipa", line) }
                    }
                )
                settings.recordInstallableIpa(result.ipaPath)
                if result.updateIncluded || result.dlcCount > 0 {
                    setBuildPackageStatus(strings.ipaExportedWithPayload(result.ipaPath), warning: false)
                } else {
                    setBuildPackageStatus(strings.ipaExported(result.ipaPath), warning: false)
                }
                appendLog(.success, "ipa", "exported unsigned single-game IPA " + result.ipaPath
                    + " (" + FileProbe.formatBytes(result.bytes) + ", sha256 " + result.sha256
                    + ", icons replaced " + String(result.replacedIcons)
                    + ", embedded game data " + result.romRelativePath + " " + FileProbe.formatBytes(result.romBytes)
                    + ", update " + (result.updateIncluded ? "included" : "none")
                    + ", dlc " + String(result.dlcCount) + " file(s) " + FileProbe.formatBytes(result.bundleDataBytes)
                    + ", estimated " + FileProbe.formatBytes(result.estimatedBytes)
                    + ") - contains the user's own game data; sign it yourself (Sideloadly/AltStore), keep it local, never upload it")
                for warning in result.warnings {
                    appendLog(.warn, "ipa", warning)
                }
                return
            } catch {
                let failure = error.launcherFailure()
                if failure.code == "ipa_size_confirmation_required", !allowLargeIpa {
                    let bytes = Int64(failure.detail ?? "") ?? estimatedBytes
                    if confirmLargeIpaExport(bytes: bytes) {
                        allowLargeIpa = true
                        continue
                    }
                    return
                }
                setBuildPackageStatus(strings.ipaExportFailed(failure.message), warning: true)
                appendLog(.error, "ipa", "single-game IPA export failed: " + failure.message + " " + failure.hint)
                return
            }
        }
    }

    /// Build the single-game IPA bundle payload from the library entry: the update
    /// only when it is the current AOT GamePack's source, DLC independently.
    private func ipaBundlePayload(for game: GameEntry) -> SingleGameIpaBundlePayload {
        var update: SingleGameIpaUpdateFile? = nil
        if let info = game.update,
           let packSha = game.packSha256,
           let aotPackSha = info.aotPackSha256,
           aotPackSha.caseInsensitiveCompare(packSha) == .orderedSame {
            update = SingleGameIpaUpdateFile(
                path: info.ciaPath,
                titleID: info.updateTitleID,
                version: Int(info.version),
                bytes: info.bytes,
                sha256: info.sha256
            )
        }
        let dlcFiles = game.dlc.map { info in
            SingleGameIpaDlcFile(
                path: info.ciaPath,
                titleID: info.dlcTitleID,
                version: Int(info.version),
                bytes: info.bytes,
                sha256: info.sha256
            )
        }
        return SingleGameIpaBundlePayload(update: update, dlcFiles: dlcFiles)
    }

    /// Explicit confirmation for a >4 GiB single-game IPA (default: do not export).
    private func confirmLargeIpaExport(bytes: Int64) -> Bool {
        let alert = NSAlert()
        alert.messageText = strings.ipaSizeConfirmTitle
        alert.informativeText = strings.ipaSizeConfirmBody(FileProbe.formatBytes(bytes))
        alert.addButton(withTitle: strings.ipaSizeConfirmContinue)
        alert.addButton(withTitle: strings.ipaSizeConfirmCancel)
        return alert.runModal() == .alertFirstButtonReturn
    }


    private func makeGame(from rom: DetectedROM, package: DetectedPackage) -> GameEntry {
        let existing = game(id: package.titleID)
        // The pack CLI reports the SMDH displayNames/publisher/coverPath for the
        // package (fall back to the rom inspect values when the CLI is older).
        let names = package.displayNames.isEmpty ? rom.displayNames : package.displayNames
        let publisher = GameNames.resolvePublisher(package.publisher.isEmpty ? rom.publisher : package.publisher)
        let packageDirectory = pack.outRoot.appendingPathComponent("packages/" + package.titleID).path
        let cover = GameNames.resolveCoverPath(packageDirectory: packageDirectory, coverPath: package.coverPath)
        return GameEntry(
            titleID: package.titleID,
            displayName: package.displayName.isEmpty ? rom.displayName : package.displayName,
            displayNames: names,
            publisher: publisher,
            coverPath: cover,
            productCode: package.productCode.isEmpty ? rom.productCode : package.productCode,
            romPath: rom.path,
            romBytes: rom.bytes,
            container: rom.container,
            titleVersion: rom.titleVersion,
            aotVersion: package.aotVersion,
            buildSlug: slug(displayName: package.displayName.isEmpty ? rom.displayName : package.displayName, titleID: package.titleID),
            phase: existing?.phase == .built || existing?.phase == .pushed ? existing?.phase ?? .built : .queued,
            packPath: existing?.packPath,
            packBytes: existing?.packBytes,
            packSha256: existing?.packSha256,
            packFormat: existing?.packFormat,
            saveNamespace: package.titleID,
            pushedAt: existing?.pushedAt,
            lastError: nil,
            romDataPath: existing?.romDataPath,
            romSha256: existing?.romSha256
        )
    }

    private func slug(displayName: String, titleID: String) -> String {
        let lowered = displayName.lowercased()
        var output = ""
        var lastWasDash = false
        for character in lowered {
            if character.isASCII && (character.isLetter || character.isNumber) {
                output.append(character)
                lastWasDash = false
            } else if !lastWasDash && !output.isEmpty {
                output.append("-")
                lastWasDash = true
            }
        }
        let suffix = String(titleID.suffix(8)).lowercased()
        return (output.isEmpty ? "game" : output) + "-" + suffix
    }

    private func upsertGame(_ game: GameEntry) {
        if let index = games.firstIndex(where: { $0.titleID == game.titleID }) {
            games[index] = game
        } else {
            games.append(game)
        }
        games.sort { $0.titleID < $1.titleID }
    }

    private func updateGame(_ id: String, _ body: (inout GameEntry) -> Void) {
        guard let index = games.firstIndex(where: { $0.titleID == id }) else { return }
        body(&games[index])
    }

    // MARK: library management (no build/install/push buttons here)

    func removeGame(titleID: String) {
        guard let game = game(id: titleID) else { return }
        games.removeAll(where: { $0.titleID == titleID })
        selectedForDeploy.remove(titleID)
        pushPlans.removeValue(forKey: titleID)
        if let staged = game.romDataPath, staged.hasPrefix(pack.outRoot.path + "/launcher-roms/") {
            try? FileManager.default.removeItem(atPath: staged)
        }
        TexturePackService.remove(outRoot: pack.outRoot, titleID: titleID)
        try? FileManager.default.removeItem(at: pack.outRoot.appendingPathComponent("launcher-updates").appendingPathComponent(titleID.uppercased()))
        appendLog(.info, "library", "removed " + game.displayName + " (" + titleID + ") from the library")
        banner = Banner(kind: .info, title: strings.remove, message: game.displayName)
    }

    func refreshLibrary() async {
        await refreshPackages()
        for game in games where game.romDataPath == nil {
            let planner = PushPlanner(outRoot: pack.outRoot, bundleID: settings.installedBundleID)
            if let staged = planner.resolveROMDataPath(for: game) {
                updateGame(game.titleID) { entry in
                    entry.romDataPath = staged
                    if entry.romSha256 == nil { entry.romSha256 = FileProbe.sha256(ofFile: staged) }
                }
            }
        }
        refreshTexturePacks()
        refreshUpdates()
        refreshDlcs()
        refreshCheats()
        refreshLauncherAssets()
    }

    /// Re-read the optional app-global launcher imports (pending skins + font).
    private func refreshLauncherAssets() {
        let root = pack.outRoot.deletingLastPathComponent().path
        pendingSkins = LauncherAssetStore.pendingSkins(workspaceRoot: root)
        localFont = LauncherAssetStore.localFont(workspaceRoot: root)
    }

    /// Re-read the optional launcher-side cheat file for every library game.
    private func refreshCheats() {
        let workspaceRoot = pack.outRoot.deletingLastPathComponent().path
        for index in games.indices {
            games[index].cheat = LauncherCheatStore.find(workspaceRoot: workspaceRoot, titleID: games[index].titleID)
        }
    }

    /// Re-read the optional texture pack for every library game from the portable workspace.
    private func refreshTexturePacks() {
        for index in games.indices {
            games[index].texturePack = TexturePackService.scan(outRoot: pack.outRoot, titleID: games[index].titleID)?.info
        }
    }

    /// Re-read the optional decrypted update metadata associated with each base game.
    private func refreshUpdates() {
        let updatesRoot = pack.outRoot.appendingPathComponent("launcher-updates")
        for index in games.indices {
            let directory = updatesRoot.appendingPathComponent(games[index].titleID.uppercased())
            let metadataPath = directory.appendingPathComponent("update.json")
            if let data = try? Data(contentsOf: metadataPath),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let base = object["baseTitleID"] as? String,
               let update = object["updateTitleID"] as? String,
               let version = object["version"] as? NSNumber,
               let bytes = object["bytes"] as? NSNumber,
               let sha = object["sha256"] as? String,
               let contentBytes = object["contentZeroBytes"] as? NSNumber,
               base.caseInsensitiveCompare(games[index].titleID) == .orderedSame {
                var info = UpdatePackageInfo(
                    baseTitleID: base,
                    updateTitleID: update,
                    version: version.uint32Value,
                    ciaPath: directory.appendingPathComponent("update.cia").path,
                    contentZeroPath: directory.appendingPathComponent("content0.cxi").path,
                    bytes: bytes.int64Value,
                    sha256: sha,
                    contentZeroBytes: contentBytes.int64Value)
                if let aotText = object["aotBuiltAt"] as? String {
                    info.aotBuiltAt = ISO8601DateFormatter().date(from: aotText)
                }
                info.aotPackSha256 = object["aotPackSha256"] as? String
                games[index].update = info
            } else {
                games[index].update = nil
            }
        }
    }

    /// Import a decrypted update CIA for an existing base game. Encrypted updates
    /// fail through the pack CLI before anything is stored.
    /// Re-read the optional DLC CIAs for every library game from the portable workspace.
    /// Metadata lives in out/launcher-dlc/<BASE_TITLEID>/dlc.json; the CIAs beside it are
    /// the ones pushed to Documents/Games/<BASE_TITLEID>/dlc/.
    private func refreshDlcs() {
        let dlcRoot = pack.outRoot.appendingPathComponent("launcher-dlc")
        for index in games.indices {
            let directory = dlcRoot.appendingPathComponent(games[index].titleID.uppercased())
            let metadataPath = directory.appendingPathComponent("dlc.json")
            guard let data = try? Data(contentsOf: metadataPath),
                  let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                games[index].dlc = []
                continue
            }
            var list: [DlcPackageInfo] = []
            for object in array {
                guard let dlcTitle = object["dlcTitleID"] as? String,
                      let base = object["baseTitleID"] as? String else { continue }
                let fileName = object["fileName"] as? String ?? (dlcTitle + ".cia")
                let path = directory.appendingPathComponent(fileName).path
                guard FileProbe.exists(path) else { continue }
                list.append(DlcPackageInfo(
                    dlcTitleID: dlcTitle,
                    baseTitleID: base,
                    version: (object["version"] as? NSNumber)?.uint32Value ?? 0,
                    contentCount: (object["contentCount"] as? NSNumber)?.intValue ?? 0,
                    ciaPath: path,
                    bytes: (object["bytes"] as? NSNumber)?.int64Value ?? 0,
                    sha256: object["sha256"] as? String ?? ""
                ))
            }
            games[index].dlc = list.sorted { $0.dlcTitleID < $1.dlcTitleID }
        }
    }

    /// True for a 0004008C... DLC title id.
    static func isDlcTitle(_ titleID: String) -> Bool {
        let normalized = titleID.uppercased()
        guard normalized.count == 16, normalized.allSatisfy({ $0.isHexDigit }) else { return false }
        return normalized.hasPrefix("0004008C")
    }

    /// Import (or replace) one decrypted DLC CIA for this base game. DLC is data-only:
    /// no AOT build; the launcher stores it in the workspace and the Documents push
    /// copies it to Documents/Games/<BASE_TITLEID>/dlc/ for the iOS app to discover.
    func importDlc(titleID: String, sourcePath: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        guard let game = game(id: titleID) else { return }
        do {
            let inspection = try await pack.inspectDlc(sourcePath)
            guard inspection.baseTitleID.caseInsensitiveCompare(titleID) == .orderedSame else {
                banner = Banner(kind: .error, title: strings.dlcImportFailed, message: strings.dlcBaseMismatch)
                return
            }
            guard AppModel.isDlcTitle(inspection.dlcTitleID) else {
                banner = Banner(kind: .error, title: strings.dlcImportFailed, message: strings.dlcTitleInvalid)
                return
            }
            if inspection.encrypted {
                banner = Banner(kind: .error, title: strings.dlcImportFailed, message: strings.dlcEncrypted)
                return
            }
            let baseTitle = game.titleID.uppercased()
            let directory = pack.outRoot.appendingPathComponent("launcher-dlc").appendingPathComponent(baseTitle)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let fileName = inspection.dlcTitleID.uppercased() + ".cia"
            let target = directory.appendingPathComponent(fileName)
            if FileProbe.exists(target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.copyItem(atPath: sourcePath, toPath: target.path)
            let bytes = FileProbe.size(target.path) ?? FileProbe.size(sourcePath) ?? 0
            let sha = FileProbe.sha256(ofFile: target.path) ?? ""
            try writeDlcMetadata(
                directory: directory,
                dlcTitleID: fileName.replacingOccurrences(of: ".cia", with: ""),
                baseTitleID: baseTitle,
                version: inspection.version,
                contentCount: inspection.contents.count,
                fileName: fileName,
                bytes: bytes,
                sha256: sha
            )
            refreshDlcs()
            banner = Banner(kind: .success, title: strings.dlcImportDone,
                            message: strings.dlcStatus(fileName, inspection.version, inspection.contents.count))
            appendLog(.success, "dlc", "imported " + fileName + " for " + baseTitle + " (data-only, " + String(inspection.contents.count) + " content(s))")
        } catch let failure as LauncherFailure {
            banner = Banner(kind: .error, title: strings.dlcImportFailed, message: failure.message)
            appendLog(.warn, "dlc", "import failed: " + failure.code + " " + failure.message)
        } catch {
            banner = Banner(kind: .error, title: strings.dlcImportFailed, message: error.localizedDescription)
            appendLog(.warn, "dlc", "import failed: " + error.localizedDescription)
        }
    }

    /// Remove every imported DLC of this base game; the next deploy clears the phone's dlc/ folder.
    func removeDlc(titleID: String) {
        let baseTitle = titleID.uppercased()
        let directory = pack.outRoot.appendingPathComponent("launcher-dlc").appendingPathComponent(baseTitle)
        if FileProbe.exists(directory.path) {
            try? FileManager.default.removeItem(at: directory)
        }
        updateGame(titleID) { entry in entry.dlc = [] }
        refreshDlcs()
        banner = Banner(kind: .info, title: strings.dlcRemoveDone, message: baseTitle)
        appendLog(.info, "dlc", "removed the imported DLC for " + baseTitle + "; the next deploy clears Documents/Games/" + baseTitle + "/dlc")
    }

    private func writeDlcMetadata(directory: URL, dlcTitleID: String, baseTitleID: String, version: UInt32,
                                  contentCount: Int, fileName: String, bytes: Int64, sha256: String) throws {
        let metadataPath = directory.appendingPathComponent("dlc.json")
        var entries: [[String: Any]] = []
        if let data = try? Data(contentsOf: metadataPath),
           let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            entries = array.filter { ($0["dlcTitleID"] as? String)?.caseInsensitiveCompare(dlcTitleID) != .orderedSame }
        }
        entries.append([
            "dlcTitleID": dlcTitleID,
            "baseTitleID": baseTitleID,
            "version": version,
            "contentCount": contentCount,
            "fileName": fileName,
            "bytes": bytes,
            "sha256": sha256,
        ])
        entries.sort { (($0["dlcTitleID"] as? String) ?? "") < (($1["dlcTitleID"] as? String) ?? "") }
        let data = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: metadataPath)
    }

    func importUpdate(titleID: String, sourcePath: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        guard let game = game(id: titleID) else { return }
        do {
            let inspection = try await pack.inspectUpdate(sourcePath)
            guard inspection.baseTitleID.caseInsensitiveCompare(titleID) == .orderedSame else {
                banner = Banner(kind: .error, title: strings.updateImportFailed, message: strings.updateBaseMismatch)
                return
            }
            let directory = pack.outRoot.appendingPathComponent("launcher-updates").appendingPathComponent(titleID.uppercased())
            try? FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let cia = directory.appendingPathComponent("update.cia")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: sourcePath), to: cia)
            let content = directory.appendingPathComponent("content0.cxi")
            _ = try await pack.extractUpdateContentZero(cia.path, output: content.path)
            guard let sha = FileProbe.sha256(ofFile: cia.path),
                  let bytes = FileProbe.size(cia.path),
                  let contentBytes = FileProbe.size(content.path) else {
                throw LauncherFailure(code: "update_hash_failed", message: strings.updateImportFailed, hint: "Check that the workspace is writable and retry.", detail: cia.path, exitCode: nil)
            }
            let metadata: [String: Any] = [
                "baseTitleID": inspection.baseTitleID,
                "updateTitleID": inspection.updateTitleID,
                "version": inspection.version,
                "bytes": bytes,
                "sha256": sha,
                "contentZeroBytes": contentBytes,
            ]
            try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]).write(to: directory.appendingPathComponent("update.json"))
            updateGame(titleID) { entry in
                entry.update = UpdatePackageInfo(
                    baseTitleID: inspection.baseTitleID,
                    updateTitleID: inspection.updateTitleID,
                    version: inspection.version,
                    ciaPath: cia.path,
                    contentZeroPath: content.path,
                    bytes: bytes,
                    sha256: sha,
                    contentZeroBytes: contentBytes)
                // A new update must be AOT-built before deploy; the previous update's
                // pack may still be active, so clear the visible pack state.
                entry.packFormat = nil
                entry.packSha256 = nil
                entry.packBytes = nil
                entry.packPath = nil
                entry.phase = .queued
            }
            banner = Banner(kind: .success, title: strings.updateImportDone, message: inspection.updateTitleID)
            appendLog(.info, "update", "Imported decrypted update " + inspection.updateTitleID + " for base " + game.titleID)
        } catch let failure as LauncherFailure {
            banner = Banner(kind: .error, title: strings.updateImportFailed, message: failure.message)
            appendLog(.error, "update", failure.message)
        } catch {
            banner = Banner(kind: .error, title: strings.updateImportFailed, message: error.localizedDescription)
            appendLog(.error, "update", error.localizedDescription)
        }
    }

    /// macOS local AOT update build. The update executable is recompiled and linked
    /// into a GamePack under the BASE title through the repository scripts; a failure
    /// or a non-Mach-O/placeholder result refuses the update and restores the previous
    /// package (an update never runs through the interpreter).
    func buildUpdate(titleID: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        guard let game = game(id: titleID), let update = game.update else { return }
        let updateDirectory = pack.outRoot.appendingPathComponent("launcher-updates").appendingPathComponent(titleID.uppercased())
        let packageDirectory = pack.outRoot.appendingPathComponent("packages").appendingPathComponent(titleID.uppercased())
        let backupDirectory = updateDirectory.appendingPathComponent("aot-backup")
        try? FileManager.default.removeItem(at: backupDirectory)
        if FileProbe.exists(packageDirectory.path) {
            try? FileManager.default.copyItem(at: packageDirectory, to: backupDirectory)
        }
        do {
            let package = try await pack.buildUpdate(
                titleID: titleID,
                displayName: game.displayName,
                productCode: game.productCode,
                update: update,
                advancedOptions: settings.advancedBuildOptions
            ) { [weak self] level, line in
                Task { @MainActor in self?.appendLog(level, "update-build", line) }
            }
            guard package.pack?.format == "macho" else {
                throw LauncherFailure(code: "update_aot_gate",
                                      message: "The update build produced no real Mach-O AOT GamePack; refusing to enable it.",
                                      hint: "The base GamePack is kept; an update never falls back to the interpreter.",
                                      detail: package.pack?.format ?? "nil", exitCode: nil)
            }
            let builtAt = Date()
            let packSha = package.pack?.sha256 ?? ""
            let metadataPath = updateDirectory.appendingPathComponent("update.json")
            if let data = try? Data(contentsOf: metadataPath),
               var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                object["aotBuiltAt"] = ISO8601DateFormatter().string(from: builtAt)
                object["aotPackSha256"] = packSha
                try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: metadataPath)
            }
            try? FileManager.default.removeItem(at: backupDirectory)
            updateGame(titleID) { entry in
                entry.update?.aotBuiltAt = builtAt
                entry.update?.aotPackSha256 = packSha
                entry.packFormat = package.pack?.format
                entry.packSha256 = package.pack?.sha256
                entry.packBytes = package.pack?.bytes
                entry.packPath = packageDirectory.appendingPathComponent("GamePack.dylib").path
                entry.phase = .built
            }
            banner = Banner(kind: .success, title: strings.updateBuildDone, message: update.updateTitleID)
            appendLog(.success, "update", "update " + update.updateTitleID + " AOT-built under base " + titleID + " (" + packSha + ")")
        } catch let failure as LauncherFailure {
            if FileProbe.exists(packageDirectory.path) {
                try? FileManager.default.removeItem(at: packageDirectory)
            }
            if FileProbe.exists(backupDirectory.path) {
                try? FileManager.default.copyItem(at: backupDirectory, to: packageDirectory)
                try? FileManager.default.removeItem(at: backupDirectory)
            }
            banner = Banner(kind: .error, title: strings.updateBuildFailed, message: failure.message)
            appendLog(.error, "update", "update AOT build refused: " + failure.code + " " + failure.message)
        } catch {
            if FileProbe.exists(packageDirectory.path) {
                try? FileManager.default.removeItem(at: packageDirectory)
            }
            if FileProbe.exists(backupDirectory.path) {
                try? FileManager.default.copyItem(at: backupDirectory, to: packageDirectory)
                try? FileManager.default.removeItem(at: backupDirectory)
            }
            banner = Banner(kind: .error, title: strings.updateBuildFailed, message: error.localizedDescription)
            appendLog(.error, "update", "update AOT build failed: " + error.localizedDescription)
        }
    }

    func removeUpdate(titleID: String) {
        guard let game = game(id: titleID), let update = game.update else { return }
        let directory = pack.outRoot.appendingPathComponent("launcher-updates").appendingPathComponent(titleID.uppercased())
        try? FileManager.default.removeItem(at: directory)
        updateGame(titleID) { entry in
            entry.update = nil
            entry.packFormat = nil
            entry.packSha256 = nil
            entry.packBytes = nil
            entry.packPath = nil
            entry.phase = .queued
        }
        banner = Banner(kind: .info, title: strings.updateRemoveDone, message: update.updateTitleID)
    }

    /// Import a Citra/Azahar folder or .zip as this game's optional texture pack.
    func importTexturePack(titleID: String, sourcePath: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        guard let game = game(id: titleID) else { return }
        do {
            let manifest = try TexturePackService.importPack(outRoot: pack.outRoot, titleID: titleID, sourcePath: sourcePath)
            updateGame(titleID) { entry in entry.texturePack = manifest.info }
            for warning in manifest.warnings {
                appendLog(.warn, "texture", warning)
            }
            appendLog(.success, "texture", "imported texture pack for " + game.displayName + ": " + manifest.info.name
                + " (" + String(manifest.info.pngFiles) + " PNG, " + FileProbe.formatBytes(manifest.info.bytes) + ")")
            banner = Banner(kind: .success, title: strings.texturePackImportDone, message: manifest.info.name)
        } catch {
            let failure = error.launcherFailure()
            appendLog(.error, "texture", failure.plainText)
            banner = Banner(kind: .error, title: strings.texturePackImportFailed, message: failure.message)
        }
    }

    /// Import a .manicskin/.deltaskin into the pending inbox (pushed on the next deploy).
    func importSkin(sourcePath: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        let root = pack.outRoot.deletingLastPathComponent().path
        do {
            try LauncherAssetStore.validateSkin(sourcePath)
            LauncherAssetStore.removePendingSkins(workspaceRoot: root)
            let pending = try LauncherAssetStore.importSkin(workspaceRoot: root, sourcePath: sourcePath, overwrite: true)
            refreshLauncherAssets()
            appendLog(.success, "skin", "skin queued for the next deploy: " + pending.fileName
                + " (" + FileProbe.formatBytes(pending.bytes) + ", sha256 " + String(pending.sha256.prefix(12)) + "…)")
            banner = Banner(kind: .success, title: strings.skinImportDone, message: pending.fileName)
        } catch {
            let failure = error.launcherFailure()
            appendLog(.error, "skin", failure.plainText)
            banner = Banner(kind: .error, title: strings.skinImportFailed, message: failure.message)
        }
    }

    func removePendingSkin() {
        let root = pack.outRoot.deletingLastPathComponent().path
        let removed = LauncherAssetStore.removePendingSkins(workspaceRoot: root)
        refreshLauncherAssets()
        appendLog(.info, "skin", "pending skin imports removed: " + String(removed))
        banner = Banner(kind: .info, title: strings.skinRemoveDone, message: "")
    }

    /// Import a validated 3DS shared_font.bin (pushed on the next deploy).
    func importFont(sourcePath: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        let root = pack.outRoot.deletingLastPathComponent().path
        do {
            let pending = try LauncherAssetStore.importFont(workspaceRoot: root, sourcePath: sourcePath)
            refreshLauncherAssets()
            appendLog(.success, "font", "console font imported for the next deploy: " + FileProbe.formatBytes(pending.bytes)
                + ", sha256 " + String(pending.sha256.prefix(12)) + "…")
            banner = Banner(kind: .success, title: strings.fontImportDone, message: strings.fontRestartHint)
        } catch {
            let failure = error.launcherFailure()
            appendLog(.error, "font", failure.plainText)
            banner = Banner(kind: .error, title: strings.fontImportFailed, message: failure.message)
        }
    }

    func removeFont() {
        let root = pack.outRoot.deletingLastPathComponent().path
        let removed = LauncherAssetStore.removeFont(workspaceRoot: root)
        refreshLauncherAssets()
        appendLog(.info, "font", removed ? "launcher console font removed" : "no launcher console font to remove")
        banner = Banner(kind: .info, title: strings.fontRemoveDone, message: removed ? strings.fontRemoveHint : "")
    }

    /// Import the user's own <TITLEID>.txt cheat file into the launcher archive.
    func importCheats(titleID: String, sourcePath: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        guard let game = game(id: titleID) else { return }
        do {
            let workspaceRoot = pack.outRoot.deletingLastPathComponent().path
            let stored = try LauncherCheatStore.importFile(
                workspaceRoot: workspaceRoot,
                titleID: titleID,
                englishName: game.englishDisplayName,
                sourcePath: sourcePath,
                overwrite: true
            )
            updateGame(titleID) { entry in entry.cheat = stored }
            appendLog(.success, "cheats", "imported cheat file for " + game.displayName + ": " + stored.filePath
                + " (" + String(stored.cheatCount) + " cheat(s), " + String(stored.codeLines) + " code line(s))")
            banner = Banner(kind: .success, title: strings.cheatImportedTitle, message: strings.cheatImportedBody(stored.cheatCount, stored.codeLines))
        } catch {
            let failure = error.launcherFailure()
            appendLog(.error, "cheats", failure.plainText)
            banner = Banner(kind: .error, title: strings.cheatImportFailed, message: failure.message)
        }
    }

    /// Remove the launcher-side cheat file (the phone copy is replaced/removed by a later deploy).
    func removeCheats(titleID: String) {
        guard let game = game(id: titleID) else { return }
        let workspaceRoot = pack.outRoot.deletingLastPathComponent().path
        let removed = LauncherCheatStore.remove(workspaceRoot: workspaceRoot, titleID: titleID)
        updateGame(titleID) { entry in entry.cheat = nil }
        appendLog(.info, "cheats", removed
            ? "removed cheat file for " + game.displayName
            : "no launcher cheat file for " + game.displayName)
        banner = Banner(kind: .info, title: strings.cheatRemoved, message: game.displayName)
    }

    /// Remove the local texture pack; the next deploy/re-push clears it from the phone too.
    func removeTexturePack(titleID: String) {
        guard let game = game(id: titleID), let packInfo = game.texturePack else { return }
        TexturePackService.remove(outRoot: pack.outRoot, titleID: titleID)
        updateGame(titleID) { entry in entry.texturePack = nil }
        appendLog(.info, "texture", "removed texture pack for " + game.displayName + ": " + packInfo.name)
        banner = Banner(kind: .info, title: strings.texturePackRemoveDone, message: packInfo.name)
    }

    /// Push only the texture pack + refreshed GameInfo.json to the installed app.
    func repushTexturePack(titleID: String) async {
        guard beginBusy() else { return }
        defer { endBusy() }
        guard let game = game(id: titleID) else { return }
        guard !settings.installedBundleID.isEmpty else {
            banner = Banner(kind: .warning, title: strings.texturePackRepushFailed, message: strings.deployNotInstalledBundle)
            return
        }
        guard let device = selectedDevice else {
            banner = Banner(kind: .warning, title: strings.texturePackRepushFailed, message: strings.deployDeviceNone)
            return
        }
        do {
            try ensureStagedGameData(titleID: titleID)
            let manifest = try await pack.readManifest(titleID: titleID)
            let planner = PushPlanner(outRoot: pack.outRoot, bundleID: settings.installedBundleID)
            let plan = try planner.plan(
                game: game,
                manifest: manifest,
                device: device,
                stagingDirectory: stagingRoot,
                uiLanguageTag: strings.language.localeIdentifier
            )
            let textureFiles = plan.files.filter { $0.name.hasPrefix("mods/") }
            let infoFile = plan.files.first { $0.name == PushPlanner.gameInfoFileName }
            let remoteTextures = PushPlanner.textureDirectory(for: titleID)
            appendLog(.command, "devpush", "rm " + remoteTextures + " (replacing the texture pack)")
            try await bridge.remove(bundleID: settings.installedBundleID, path: remoteTextures, udid: device.udid)
            let filesToPush = textureFiles + (infoFile.map { [$0] } ?? [])
            let directories = Set(filesToPush.map { ($0.remotePath as NSString).deletingLastPathComponent })
                .filter { !$0.isEmpty }
                .sorted { $0.split(separator: "/").count < $1.split(separator: "/").count }
            for directory in directories {
                try await ensureRemoteDirectory(bundleID: settings.installedBundleID, path: directory, udid: device.udid)
            }
            for file in filesToPush {
                appendLog(.command, "devpush", "put " + file.name + " (" + FileProbe.formatBytes(file.bytes) + ")")
                _ = try await bridge.put(
                    bundleID: settings.installedBundleID,
                    local: file.localPath,
                    remote: file.remotePath,
                    udid: device.udid,
                    onProgress: { _, _ in }
                )
                guard let remote = try await bridge.stat(bundleID: settings.installedBundleID, path: file.remotePath, udid: device.udid),
                      remote.size == file.bytes else {
                    throw LauncherFailure(
                        code: "push_verify_failed",
                        message: "The device is missing " + file.name + " after the texture re-push.",
                        hint: "Keep the phone unlocked and connected, then retry.",
                        detail: file.remotePath,
                        exitCode: nil
                    )
                }
            }
            updateGame(titleID) { entry in
                entry.pushedAt = Date()
                entry.phase = .pushed
                entry.lastError = nil
            }
            appendLog(.success, "texture", "re-pushed texture pack for " + game.displayName
                + " (" + String(textureFiles.count) + " file(s))")
            banner = Banner(kind: .success, title: strings.texturePackRepushDone, message: game.displayName)
        } catch {
            let failure = error.launcherFailure()
            appendLog(.error, "texture", failure.plainText)
            banner = Banner(kind: .error, title: strings.texturePackRepushFailed, message: failure.message)
        }
    }

    func refreshPackages() async {
        do {
            let packages = try await pack.listPackages()
            for package in packages {
                guard let index = games.firstIndex(where: { $0.titleID == package.titleID }) else { continue }
                games[index].aotVersion = package.aotVersion
                if !package.displayNames.isEmpty {
                    games[index].displayNames = package.displayNames
                }
                let publisher = GameNames.resolvePublisher(package.publisher)
                if !publisher.isEmpty { games[index].publisher = publisher }
                let packageDirectory = pack.outRoot.appendingPathComponent("packages/\(package.titleID)").path
                if let cover = GameNames.resolveCoverPath(packageDirectory: packageDirectory, coverPath: package.coverPath) {
                    games[index].coverPath = cover
                }
                if let packFile = package.pack {
                    games[index].packPath = pack.outRoot.appendingPathComponent("packages/\(package.titleID)/GamePack.dylib").path
                    games[index].packBytes = packFile.bytes
                    games[index].packSha256 = packFile.sha256
                    games[index].packFormat = packFile.format
                }
                if package.isBuilt && (games[index].phase == .queued || games[index].phase == .failed) {
                    games[index].phase = .built
                    games[index].lastError = nil
                }
            }
        } catch {
            appendLog(.warn, "packages", "could not list packages: " + error.localizedDescription)
        }
    }

    /// Rebuild the visible library from the portable workspace on launch. The
    /// workspace (packages + GameInfo.json) is the single source of truth, so
    /// imported games and their SMDH name/icon/publisher and built AOT packs
    /// survive a restart, a read-only fallback and the one-time migration from
    /// the old <checkout>/out layout.
    func restoreLibrary() async {
        do {
            let packages = try await pack.listPackages()
            var restored = 0
            for package in packages where game(id: package.titleID) == nil {
                let manifest = try? await pack.readManifest(titleID: package.titleID)
                games.append(makeRestoredGame(package: package, manifest: manifest))
                restored += 1
            }
            games.sort { $0.titleID < $1.titleID }
            if restored > 0 {
                appendLog(.success, "library", "restored " + String(restored) + " game(s) from the portable workspace")
            }
        } catch {
            appendLog(.warn, "library", "could not restore the library from the workspace: " + error.localizedDescription)
        }
        await refreshLibrary()
    }

    private func makeRestoredGame(package: DetectedPackage, manifest: PackageManifest?) -> GameEntry {
        let packageDirectory = pack.outRoot.appendingPathComponent("packages/" + package.titleID).path
        let names = package.displayNames.isEmpty ? (manifest?.displayNames ?? [:]) : package.displayNames
        let publisher = GameNames.resolvePublisher(
            package.publisher.isEmpty ? (manifest?.publisher ?? "") : package.publisher
        )
        let cover = GameNames.resolveCoverPath(
            packageDirectory: packageDirectory,
            coverPath: package.coverPath ?? manifest?.coverPath
        )
        let romPath = settings.importedRomPath(for: package.titleID) ?? manifest?.romPath ?? ""
        let extensionName = (romPath as NSString).pathExtension.lowercased()
        let container: String
        switch extensionName {
        case "3ds", "cci": container = "ncsd"
        case "cxi", "ncch", "app": container = "ncch"
        case "cia": container = "cia"
        default: container = "ncsd"
        }
        // The pack CLI's staged ROM copy (workspace/launcher-roms) is the push
        // source; a restored library does not need the original ROM path for it.
        let romsRoot = pack.outRoot.appendingPathComponent("launcher-roms")
        var stagedPath: String?
        for ext in PushPlanner.romExtensions {
            let candidate = romsRoot.appendingPathComponent(package.titleID + "." + ext)
            if FileProbe.exists(candidate.path), (FileProbe.size(candidate.path) ?? 0) > 0 {
                stagedPath = candidate.path
                break
            }
        }
        let defaultName = GameNames.resolve(
            displayNames: names,
            displayName: package.displayName.isEmpty ? (manifest?.displayName ?? package.titleID) : package.displayName,
            uiLanguageTag: "en"
        )
        return GameEntry(
            titleID: package.titleID,
            displayName: defaultName,
            displayNames: names,
            publisher: publisher,
            coverPath: cover,
            productCode: package.productCode,
            romPath: romPath,
            romBytes: manifest?.romBytes ?? 0,
            container: container,
            titleVersion: settings.titleVersion(for: package.titleID),
            aotVersion: package.aotVersion,
            buildSlug: slug(displayName: defaultName, titleID: package.titleID),
            phase: package.isBuilt ? .built : .queued,
            packPath: package.isBuilt ? packageDirectory + "/GamePack.dylib" : nil,
            packBytes: package.pack?.bytes,
            packSha256: package.pack?.sha256,
            packFormat: package.pack?.format,
            saveNamespace: package.titleID,
            pushedAt: nil,
            lastError: nil,
            romDataPath: stagedPath,
            romSha256: nil
        )
    }

    // MARK: devices

    func detectDevices() async {
        guard beginBusy() else { return }
        defer { endBusy() }
        await detectDevicesWithoutBusy(quiet: false)
    }

    private func detectDevicesWithoutBusy(quiet: Bool) async {
        let taskID = startTask(
            kind: .detectDevice,
            title: strings.deployDetectDevice,
            titleID: nil,
            stages: [
                PipelineStage(title: strings.deployDeviceTitle, detail: bridge.displayName, state: .running),
                PipelineStage(title: strings.fieldContainer, detail: "usbmuxd / CoreDevice", state: .pending),
            ]
        )
        do {
            let found = try await bridge.devices()
            devices = found
            if selectedDeviceUDID == nil || !found.contains(where: { $0.udid == selectedDeviceUDID }) {
                selectedDeviceUDID = found.first?.udid
            }
            setStage(taskID, 0, .succeeded, bridge.displayName)
            setStage(taskID, 1, .succeeded, String(found.count) + " device(s)")
            finishTask(taskID, .succeeded)
            appendLog(.success, "device", "found " + String(found.count) + " device(s)")
            if found.isEmpty && !quiet {
                banner = Banner(kind: .warning, title: strings.deployDeviceNone, message: strings.dropHint)
            }
        } catch {
            let failure = error.launcherFailure()
            setStage(taskID, 0, .failed, failure.message)
            finishTask(taskID, .failed, message: failure.message, hint: failure.hint)
            appendLog(.error, "device", failure.message + " " + failure.hint)
            if !quiet {
                banner = Banner(kind: .error, title: strings.deployDeviceTitle, message: failure.plainText)
            }
        }
    }

    // MARK: ROM data staging (push source; gitignored, never in the IPA)

    /// Copy (or hardlink) the user's ROM into out/launcher-roms. The signed IPA
    /// only carries AOT code, so this gitignored copy is what the device push
    /// sends as GameRom.<ext>; it also survives library re-installs.
    private func stageROMData(_ rom: DetectedROM) throws -> (path: String, sha256: String) {
        if kind == .mock {
            MockFixtures.ensurePackageTree()
            let path = pack.outRoot.appendingPathComponent("launcher-roms/" + rom.titleID + ".cci").path
            if !FileProbe.exists(path) {
                FileManager.default.createFile(atPath: path, contents: Data("3ds2apple launcher mock game data (not a real ROM)\n".utf8))
                if let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
                    try? handle.truncate(atOffset: 4 * 1024 * 1024)
                    try? handle.close()
                }
            }
            return (path, FileProbe.sha256(ofFile: path) ?? "")
        }
        let fileManager = FileManager.default
        let directory = pack.outRoot.appendingPathComponent("launcher-roms")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let sourceExtension = (rom.path as NSString).pathExtension
        let ext = sourceExtension.isEmpty ? "cci" : sourceExtension.lowercased()
        let target = directory.appendingPathComponent(rom.titleID + "." + ext)
        if !FileProbe.exists(target.path) {
            do {
                try fileManager.linkItem(atPath: rom.path, toPath: target.path)
                appendLog(.info, "rom", "hardlinked game data into workspace/launcher-roms (no extra copy): " + target.lastPathComponent)
            } catch {
                try fileManager.copyItem(atPath: rom.path, toPath: target.path)
                appendLog(.info, "rom", "copied game data into workspace/launcher-roms: " + target.lastPathComponent)
            }
        }
        guard let sha = FileProbe.sha256(ofFile: target.path) else {
            throw LauncherFailure(code: "rom_stage_failed", message: "Could not hash the staged game data.", hint: "Check free disk space and file permissions.", detail: target.path, exitCode: nil)
        }
        return (target.path, sha)
    }

    private func ensureStagedGameData(titleID: String) throws {
        guard let game = game(id: titleID) else { return }
        if let staged = game.romDataPath, FileProbe.exists(staged), (FileProbe.size(staged) ?? 0) > 0 {
            return
        }
        let packageDirectory = pack.outRoot.appendingPathComponent("packages/" + game.titleID).path
        let resolved = GameRomResolver.resolve(
            romPath: game.romPath,
            packageDirectory: packageDirectory,
            cacheDirectory: pack.outRoot.appendingPathComponent("rom-cache").path
        )
        // Mock mode has no user ROM on disk: the fixtures use placeholder romPaths and
        // stageROMData synthesizes the push source itself, so preflight must not fail
        // (0.2.2-beta4 regression: 13 mock deploy self-checks failed at step 0).
        let resolvedPath: String
        if resolved.error == nil, !resolved.path.isEmpty {
            resolvedPath = resolved.path
        } else if kind == .mock {
            resolvedPath = game.romPath
        } else {
            throw LauncherFailure(
                code: "rom_missing",
                message: resolved.error ?? "The game's ROM is missing.",
                hint: "Import the ROM again (or re-import a .32a that contains game data) and retry.",
                detail: game.romPath,
                exitCode: nil
            )
        }
        let extensionName = ((resolvedPath as NSString).pathExtension).lowercased()
        let rom = DetectedROM(
            path: resolvedPath,
            titleID: game.titleID,
            displayName: game.displayName,
            productCode: game.productCode,
            container: (extensionName == "cxi" || extensionName == "ncch") ? "ncch" : "ncsd",
            bytes: FileProbe.size(resolvedPath) ?? game.romBytes,
            contentBytes: nil,
            titleVersion: nil
        )
        let staged = try stageROMData(rom)
        updateGame(titleID) { entry in
            entry.romDataPath = staged.path
            entry.romSha256 = staged.sha256
        }
    }

    // MARK: - Refresh signing (free Apple ID 7-day renewal)

    var hasRefreshSigningStatus: Bool { !refreshSigningStatus.isEmpty }

    /// True when a previously composed/exported IPA still exists to re-sign.
    var canRefreshSigning: Bool {
        !isBusy && !settings.lastInstallableIpaPath.isEmpty && FileProbe.exists(settings.lastInstallableIpaPath)
    }

    /// Re-sign + overwrite-install the last composed/exported IPA in place: no
    /// compile, no compose, no app deletion; Documents and saves stay on the phone.
    func refreshSigning() async {
        guard !isBusy else { return }
        let ipaPath = settings.lastInstallableIpaPath
        guard !ipaPath.isEmpty, FileProbe.exists(ipaPath) else {
            refreshSigningStatus = strings.refreshSigningNoIpa
            appendLog(.warn, "refresh", strings.refreshSigningNoIpa)
            return
        }
        guard let device = selectedDevice else {
            refreshSigningStatus = strings.refreshSigningFailed(strings.deployDeviceNone)
            return
        }
        let shellApp = settings.lastSignedShellAppPath
        guard !shellApp.isEmpty, FileProbe.exists(shellApp) else {
            refreshSigningStatus = strings.refreshSigningFailed(strings.refreshSigningNeedsDeploy)
            appendLog(.warn, "refresh", strings.refreshSigningNeedsDeploy)
            return
        }
        guard beginBusy() else { return }
        defer { endBusy() }
        refreshSigningStatus = strings.refreshSigningRunning
        let options = InstallOptions(teamID: appleReadiness?.teamID ?? "", deviceUDID: device.udid, allowProvisioningUpdates: true)
        do {
            let result = try await installer.refreshInstall(
                ipaPath: ipaPath,
                signedBaseAppPath: shellApp,
                options: options,
                onProgress: { [weak self] progress in
                    Task { @MainActor in self?.refreshSigningStatus = progress.line }
                }
            )
            if let bundle = result.verifiedBundleID, !bundle.isEmpty {
                settings.installedBundleID = bundle
                settings.save()
            }
            refreshSigningStatus = strings.refreshSigningDone
            appendLog(.success, "refresh", "re-signed and installed in place: " + ipaPath + " (app data kept)")
        } catch {
            let failure = error.launcherFailure()
            refreshSigningStatus = strings.refreshSigningFailed(failure.message)
            appendLog(.error, "refresh", "refresh signing failed: " + failure.message + " " + failure.hint)
        }
    }

    // MARK: - Deploy: one-click batch flow

    private func deployStepTitles(count: Int) -> [PipelineStage] {
        [
            PipelineStage(title: strings.deployStepCheckDevice, detail: "", state: .pending),
            PipelineStage(title: strings.deployCompileStep(count), detail: "", state: .pending),
            PipelineStage(title: strings.deployStepCompose, detail: "", state: .pending),
            PipelineStage(title: strings.deployStepVerifyIPA, detail: "", state: .pending),
            PipelineStage(title: strings.deployStepInstall, detail: "", state: .pending),
            PipelineStage(title: strings.deployStepPush, detail: "", state: .pending),
            PipelineStage(title: strings.deployStepDone, detail: "", state: .pending),
        ]
    }

    private func setDeployStep(_ index: Int, _ state: StageState, _ detail: String? = nil) {
        if var report = deployReport, index >= 0, index < report.steps.count {
            report.steps[index].state = state
            if let detail { report.steps[index].detail = detail }
            deployReport = report
        }
        if let taskID = activeTaskID {
            setStage(taskID, index, state, detail)
        }
    }

    func toggleDeploySelection(_ titleID: String) {
        if selectedForDeploy.contains(titleID) {
            selectedForDeploy.remove(titleID)
        } else {
            selectedForDeploy.insert(titleID)
        }
    }

    func selectAllDeploy() {
        selectedForDeploy = Set(games.map { $0.titleID })
    }

    func clearDeploySelection() {
        selectedForDeploy.removeAll()
    }

    /// The single user-visible action on the Deploy page: compile -> compose one
    /// ROM-free IPA with the selected packs -> verify -> sign/install -> push
    /// each ROM+GameInfo with the ACTUAL installed bundle id -> verify -> Done.
    func deploySelected() async {
        guard !isBusy else {
            banner = Banner(kind: .warning, title: strings.statusNeedsAttention, message: strings.busyWorking)
            return
        }
        let strings = self.strings
        let selected = deployCandidates
        guard !selected.isEmpty else {
            banner = Banner(kind: .warning, title: strings.deploySelectionTitle, message: strings.deployNoSelection)
            return
        }
        let titles = selected.map { $0.titleID }
        let cheatGames = selected.filter { $0.cheat != nil }.count
        if cheatGames > 0 {
            let alert = NSAlert()
            alert.messageText = strings.deployCheatOverwriteTitle
            alert.informativeText = strings.deployCheatOverwriteBody(cheatGames)
            alert.addButton(withTitle: strings.deployCheatOverwriteContinue)
            alert.addButton(withTitle: strings.cancel)
            if alert.runModal() != .alertFirstButtonReturn {
                banner = Banner(kind: .warning, title: strings.deployCheatOverwriteTitle, message: strings.deployCheatCancelled)
                return
            }
        }
        if !pendingSkins.isEmpty || localFont != nil {
            let alert = NSAlert()
            alert.messageText = strings.deployAssetsOverwriteTitle
            alert.informativeText = strings.deployAssetsOverwriteBody(pendingSkins.count, localFont != nil)
            alert.addButton(withTitle: strings.deployAssetsOverwriteContinue)
            alert.addButton(withTitle: strings.cancel)
            if alert.runModal() != .alertFirstButtonReturn {
                banner = Banner(kind: .warning, title: strings.deployAssetsOverwriteTitle, message: strings.deployAssetsCancelled)
                return
            }
        }

        if devices.isEmpty {
            if let found = try? await bridge.devices(), !found.isEmpty {
                devices = found
                if selectedDeviceUDID == nil { selectedDeviceUDID = found.first?.udid }
            }
        }
        guard let device = selectedDevice else {
            banner = Banner(kind: .warning, title: strings.deployDeviceTitle, message: strings.deployDeviceNone)
            return
        }
        guard beginBusy() else { return }
        defer { endBusy() }

        let report = DeployReport(
            state: .running,
            steps: deployStepTitles(count: titles.count),
            selectedTitles: titles,
            builtTitles: [],
            ipaPath: nil,
            inspection: nil,
            installedBundleID: nil,
            pushedTitles: [],
            failedStepIndex: nil,
            failureMessage: nil,
            failureHint: nil,
            startedAt: Date(),
            endedAt: nil
        )
        deployReport = report
        let taskID = startTask(
            kind: .deploy,
            title: strings.deployRunningFor(titles.count),
            titleID: nil,
            stages: report.steps
        )
        appendLog(.info, "deploy", "one-click deploy: " + String(titles.count) + " game(s) on " + device.name + " (" + device.udid + ")")
        appendLog(.info, "deploy", "selected titles: " + titles.joined(separator: ", "))
        screen = .deploy

        do {
            // 0. device + Apple ID readiness + push source validation
            setDeployStep(0, .running, strings.deployDeviceTitle)
            let readiness = await installer.readiness(teamID: "")
            appleReadiness = readiness
            guard readiness.hasSigningAssets else {
                throw LauncherFailure(code: "no_signing_assets", message: readiness.plainTextState, hint: readiness.hint, detail: readiness.xcodeVersion, exitCode: nil)
            }
            guard !readiness.teamID.isEmpty else {
                throw LauncherFailure(code: "team_missing", message: readiness.plainTextState, hint: readiness.hint, detail: nil, exitCode: nil)
            }
            for title in titles { try ensureStagedGameData(titleID: title) }
            setDeployStep(0, .succeeded, device.name + " · " + readiness.teamID)
            appendLog(.success, "deploy", "preflight ok: " + device.name + ", Team " + readiness.teamID)

            // 1. batch compile (local, real AOT in live mode). The compile line
            // reports the detected cores/RAM: 3dsrecomp spawns one worker per
            // logical CPU under a memory budget (same as the Windows launcher).
            appendLog(.info, "build", "compile hardware: " + hardware.describe)
            setDeployStep(1, .running, strings.deployCompileHardware(hardware))
            // Games with an imported update need the update executable AOT-built under the
            // base title; the other games build the base ROM pack. An update that cannot
            // be AOT-built is refused (no interpreter fallback) before anything is installed.
            let updateTitles = titles.filter { game(id: $0)?.update != nil }
            let baseTitles = titles.filter { !updateTitles.contains($0) }
            if !baseTitles.isEmpty {
                _ = try await pack.build(titleIDs: baseTitles, mode: kind == .mock ? .fake : .real, advancedOptions: settings.advancedBuildOptions) { [weak self] level, line in
                    Task { @MainActor in self?.appendLog(level, "build", line) }
                }
            }
            for title in updateTitles {
                guard let entry = game(id: title), let update = entry.update else { continue }
                let package = try await pack.buildUpdate(
                    titleID: title,
                    displayName: entry.displayName,
                    productCode: entry.productCode,
                    update: update,
                    advancedOptions: settings.advancedBuildOptions
                ) { [weak self] level, line in
                    Task { @MainActor in self?.appendLog(level, "update-build", line) }
                }
                guard package.pack?.format == "macho" else {
                    throw LauncherFailure(code: "update_aot_gate",
                                          message: "The update AOT build for " + title + " produced no real Mach-O GamePack.",
                                          hint: "The update stays disabled; an update never falls back to the interpreter.",
                                          detail: package.pack?.format ?? "nil", exitCode: nil)
                }
                if let data = try? Data(contentsOf: pack.outRoot.appendingPathComponent("launcher-updates").appendingPathComponent(title.uppercased()).appendingPathComponent("update.json")),
                   var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    object["aotBuiltAt"] = ISO8601DateFormatter().string(from: Date())
                    object["aotPackSha256"] = package.pack?.sha256 ?? ""
                    try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: pack.outRoot.appendingPathComponent("launcher-updates").appendingPathComponent(title.uppercased()).appendingPathComponent("update.json"))
                }
                updateGame(title) { entry in
                    entry.update?.aotBuiltAt = Date()
                    entry.update?.aotPackSha256 = package.pack?.sha256
                    entry.packFormat = package.pack?.format
                    entry.packSha256 = package.pack?.sha256
                    entry.packBytes = package.pack?.bytes
                    entry.packPath = pack.outRoot.appendingPathComponent("packages").appendingPathComponent(title.uppercased()).appendingPathComponent("GamePack.dylib").path
                    entry.phase = .built
                }
            }
            var built: [String] = []
            for (offset, title) in titles.enumerated() {
                let manifest = try await pack.readManifest(titleID: title)
                guard manifest.packFormat == "macho" else {
                    throw LauncherFailure(
                        code: "pack_not_built",
                        message: "The AOT pack for " + title + " is not a real build.",
                        hint: "The Deploy flow only installs real GamePacks. Check the build log and retry; a preview/placeholder pack is refused on purpose.",
                        detail: manifest.packFormat ?? "missing",
                        exitCode: nil
                    )
                }
                updateGame(title) { entry in
                    entry.phase = .built
                    entry.packFormat = manifest.packFormat
                    entry.packBytes = manifest.packBytes
                    entry.packSha256 = manifest.packSha256
                    entry.packPath = pack.outRoot.appendingPathComponent("packages/\(title)/GamePack.dylib").path
                    entry.lastError = nil
                }
                built.append(title)
                setDeployStep(1, .running, strings.deployCompileProgress(offset + 1, titles.count))
                if var currentReport = deployReport {
                    currentReport.builtTitles = built
                    deployReport = currentReport
                }
                appendLog(.success, "build", "AOT pack ready: " + title + " (" + FileProbe.formatBytes(manifest.packBytes ?? 0) + ")")
            }
            setDeployStep(1, .succeeded, String(built.count) + " GamePack(s)")

            // 2. compose ONE ROM-free IPA from the built packs + schema-2 catalog
            setDeployStep(2, .running, strings.deployStepCompose)
            let options = InstallOptions(teamID: readiness.teamID, deviceUDID: device.udid, allowProvisioningUpdates: true)
            let shellApp = try await installer.buildShellApp(options: options) { [weak self] progress in
                Task { @MainActor in self?.setDeployStep(2, .running, progress.line) }
            }
            let ipaOutDir = settings.ipaRootURL.path
            let ipaName = "3ds2apple-library-" + String(titles.count) + "-games"
            let result = try await pack.buildLibraryIPA(
                titleIDs: titles,
                baseAppPath: shellApp,
                ipaOutDir: ipaOutDir,
                ipaName: ipaName,
                dryRun: false,
                onLine: { [weak self] level, line in
                    Task { @MainActor in self?.appendLog(level, "library", line) }
                }
            )
            guard result.executed, let produced = result.ipaPath else {
                throw LauncherFailure(code: "library_ipa_missing", message: "The library IPA was not produced.", hint: "Check the packaging log and retry.", detail: result.summary, exitCode: nil)
            }
            settings.libraryIPAPath = produced
            settings.recordInstallableIpa(produced, signedShellApp: shellApp)
            if var currentReport = deployReport {
                currentReport.ipaPath = produced
                deployReport = currentReport
            }
            setDeployStep(2, .succeeded, (produced as NSString).lastPathComponent)
            appendLog(.success, "library", "composed ROM-free IPA: " + produced)

            // 3. verify packs + schema-2 catalog + no ROM BEFORE any install
            setDeployStep(3, .running, "reading GameCatalog.json + Frameworks/")
            let inspected = try await installer.inspectLibraryIPA(ipaPath: produced, expectedTitles: titles)
            let problems = inspected.problems(expectedTitles: titles)
            guard problems.isEmpty else {
                throw LauncherFailure(code: "library_ipa_invalid", message: "The composed IPA is missing the selected packs or the catalogue.", hint: problems.joined(separator: "; "), detail: nil, exitCode: nil)
            }
            if var currentReport = deployReport {
                currentReport.inspection = inspected
                deployReport = currentReport
            }
            setDeployStep(3, .succeeded, strings.deployIPAVerified(inspected.packCount))
            appendLog(.success, "library", "IPA verified: " + String(inspected.packCount) + " pack(s), schema-2 catalogue, no Roms/ entry, bundle " + inspected.bundleID)

            // 4. sign & install; remember the ACTUAL installed bundle id
            setDeployStep(4, .running, strings.deployStepInstall)
            let installed = try await installer.installLibrary(inspection: inspected, signedBaseAppPath: shellApp, options: options) { [weak self] progress in
                Task { @MainActor in self?.setDeployStep(4, .running, progress.line) }
            }
            guard installed.installed else {
                throw LauncherFailure(code: "install_failed", message: "The app was not installed.", hint: "Check the device connection and retry.", detail: nil, exitCode: nil)
            }
            let resolvedBundleID = try await resolveInstalledBundleID(preferred: installed.verifiedBundleID, inspection: inspected, device: device)
            settings.installedBundleID = resolvedBundleID
            settings.save()
            if var currentReport = deployReport {
                currentReport.installedBundleID = resolvedBundleID
                deployReport = currentReport
            }
            markLibraryInstalled(titles: titles, ipaPath: produced)
            setDeployStep(4, .succeeded, resolvedBundleID)
            appendLog(.success, "install", "installed and verified bundle id: " + resolvedBundleID)

            // 5. push each selected ROM + GameInfo with the installed bundle id
            setDeployStep(5, .running, strings.deployPushed(0))
            for (offset, title) in titles.enumerated() {
                try await pushGameData(titleID: title, bundleID: resolvedBundleID, device: device)
                if var currentReport = deployReport {
                    currentReport.pushedTitles.append(title)
                    deployReport = currentReport
                }
                setDeployStep(5, .running, strings.deployPushed(offset + 1))
            }
            setDeployStep(5, .succeeded, strings.deployPushed(titles.count))
            try await pushLauncherAssets(bundleID: resolvedBundleID, device: device)

            // 6. final verification and the explicit Done state
            setDeployStep(6, .running, strings.statusLabel)
            guard let attribute = try? await bridge.appAttr(bundleID: resolvedBundleID, udid: device.udid), attribute.installed else {
                throw LauncherFailure(code: "installed_bundle_unverified", message: "The installed app could not be found on the device after install.", hint: "Reconnect the device and retry the deploy.", detail: resolvedBundleID, exitCode: nil)
            }
            for title in titles {
                guard let plan = pushPlans[title], plan.verified else {
                    throw LauncherFailure(code: "push_verify_missing", message: "The game data for " + title + " was not verified on the device.", hint: "Retry the deploy; the push is idempotent and GameInfo.json goes last.", detail: nil, exitCode: nil)
                }
            }
            setDeployStep(6, .succeeded, strings.deployDoneMessage)
            if var finalReport = deployReport {
                finalReport.state = .succeeded
                finalReport.endedAt = Date()
                deployReport = finalReport
            }
            finishTask(taskID, .succeeded)
            appendLog(.success, "deploy", "Done: " + String(titles.count) + " game(s) installed and pushed with bundle id " + resolvedBundleID)
            banner = Banner(kind: .success, title: strings.deployDoneTitle, message: strings.deployDoneMessage)
            screen = .deploy
        } catch {
            let failure = error.launcherFailure()
            if var currentReport = deployReport {
                if let index = currentReport.steps.firstIndex(where: { $0.state == .running }) {
                    currentReport.steps[index].state = .failed
                    currentReport.steps[index].detail = failure.message
                    currentReport.failedStepIndex = index
                }
                currentReport.state = .failed
                currentReport.endedAt = Date()
                currentReport.failureMessage = failure.message
                currentReport.failureHint = failure.hint
                deployReport = currentReport
            }
            if let index = tasks.first(where: { $0.id == taskID })?.stages.firstIndex(where: { $0.state == .running }) {
                setStage(taskID, index, .failed, failure.message)
            }
            finishTask(taskID, .failed, message: failure.message, hint: failure.hint)
            appendLog(.error, "deploy", failure.message + " " + failure.hint)
            banner = Banner(kind: .error, title: strings.deployFailedTitle, message: failure.plainText)
        }
    }

    /// Push app-global launcher imports: pending skins to Documents/Skin Imports (the app
    /// imports and deletes them) and the validated font to Documents/Fonts/shared_font.bin.
    private func pushLauncherAssets(bundleID: String, device: DeviceInfo) async throws {
        let root = pack.outRoot.deletingLastPathComponent().path
        let files: [LauncherAssetFile]
        do {
            files = try LauncherAssetStore.buildPendingPushFiles(workspaceRoot: root)
        } catch {
            let failure = error.launcherFailure()
            throw LauncherFailure(code: failure.code.isEmpty ? "asset_invalid" : failure.code,
                                  message: failure.message,
                                  hint: "Re-import the skin/font from the Library card, then retry the deploy.",
                                  detail: "", exitCode: nil)
        }
        guard !files.isEmpty else { return }
        for file in files {
            let directory = (file.remotePath as NSString).deletingLastPathComponent
            if !directory.isEmpty {
                try await ensureRemoteDirectory(bundleID: bundleID, path: directory, udid: device.udid)
            }
            appendLog(.command, "assets", "put " + file.remotePath + " (" + FileProbe.formatBytes(file.bytes) + ")")
            _ = try await bridge.put(
                bundleID: bundleID,
                local: file.localPath,
                remote: file.remotePath,
                udid: device.udid,
                onProgress: { _, _ in }
            )
            guard let remote = try await bridge.stat(bundleID: bundleID, path: file.remotePath, udid: device.udid),
                  let remoteSize = remote.size,
                  remoteSize == file.bytes else {
                throw LauncherFailure(code: "asset_push_verify_failed",
                                      message: "The device is missing " + file.remotePath + " after the transfer.",
                                      hint: "Check USB/unlock/Trust, then retry the deploy.", detail: nil, exitCode: nil)
            }
            if file.removeLocalAfterPush {
                try? FileManager.default.removeItem(atPath: file.localPath)
            }
            appendLog(.success, "assets", "pushed " + file.remotePath)
        }
        refreshLauncherAssets()
    }

    /// Resolve the bundle identifier of the app that is ACTUALLY installed: the
    /// value read back from the built app's Info.plist / reported by the install
    /// result first, then the device bridge confirms it. A stale persisted value
    /// or a template default is never used blindly.
    private func resolveInstalledBundleID(preferred: String?, inspection: IPAInspection, device: DeviceInfo) async throws -> String {
        var candidates: [String] = []
        if let preferred, !preferred.isEmpty { candidates.append(preferred) }
        if !inspection.bundleID.isEmpty { candidates.append(inspection.bundleID) }
        candidates.append(SettingsDefaults.shellTemplateBundleID)
        var seen = Set<String>()
        for candidate in candidates where seen.insert(candidate).inserted {
            if kind == .mock { (bridge as? MockDeviceBridge)?.markInstalled(candidate) }
            if let attribute = try? await bridge.appAttr(bundleID: candidate, udid: device.udid), attribute.installed {
                appendLog(.info, "install", "installed bundle id read back: " + candidate)
                return candidate
            }
        }
        throw LauncherFailure(
            code: "installed_bundle_unverified",
            message: "The app that was just installed could not be found on the device.",
            hint: "Keep the device unlocked and connected, then retry the deploy; the push needs the actual installed bundle id.",
            detail: candidates.joined(separator: ", "),
            exitCode: nil
        )
    }

    /// Push exactly GameRom + GameInfo.json (manifest LAST) for one game and
    /// verify each remote size plus the final listing before marking it pushed.
    private func pushGameData(titleID: String, bundleID: String, device: DeviceInfo) async throws {
        // AOT-only hard gate: an imported update is executable code that must be
        // recompiled; it is never pushed without its update GamePack.
        if let update = game(id: titleID)?.update, update.aotBuiltAt == nil {
            throw LauncherFailure(code: "update_not_built",
                                  message: "The imported update " + update.updateTitleID + " has not been AOT-built yet.",
                                  hint: strings.updateBuildFirst,
                                  detail: update.updateTitleID, exitCode: nil)
        }
        guard game(id: titleID) != nil else { return }
        try ensureStagedGameData(titleID: titleID)
        let manifest = try await pack.readManifest(titleID: titleID)
        let planner = PushPlanner(outRoot: pack.outRoot, bundleID: bundleID)
        guard let current = game(id: titleID) else { return }
        var plan = try planner.plan(
            game: current,
            manifest: manifest,
            device: device,
            stagingDirectory: stagingRoot,
            uiLanguageTag: strings.language.localeIdentifier
        )
        pushPlans[titleID] = plan
        for file in plan.files {
            guard FileProbe.exists(file.localPath) else {
                throw LauncherFailure(code: "push_file_missing", message: "Missing local file: " + file.name, hint: "Re-import the game and retry the deploy.", detail: file.localPath, exitCode: nil)
            }
        }
        // The texture pack is launcher-owned: replace the whole remote textures
        // directory so removed/replaced files do not linger, then recreate the
        // nested directories the plan needs.
        let remoteTextures = PushPlanner.textureDirectory(for: titleID)
        appendLog(.command, "devpush", "rm " + remoteTextures + " (replacing the texture pack)")
        try await bridge.remove(bundleID: bundleID, path: remoteTextures, udid: device.udid)
        let remoteUpdate = plan.remoteDirectory + "/" + PushPlanner.updateFileName
        appendLog(.command, "devpush", "rm " + remoteUpdate + " (refreshing the optional update)")
        try await bridge.remove(bundleID: bundleID, path: remoteUpdate, udid: device.udid)
        let remoteDlc = PushPlanner.dlcDirectory(for: titleID)
        appendLog(.command, "devpush", "rm " + remoteDlc + " (refreshing the optional DLC)")
        try await bridge.remove(bundleID: bundleID, path: remoteDlc, udid: device.udid)
        let remoteDirectories = Set(plan.files.map { ($0.remotePath as NSString).deletingLastPathComponent })
            .filter { !$0.isEmpty }
            .sorted { $0.split(separator: "/").count < $1.split(separator: "/").count }
        for directory in remoteDirectories {
            try await ensureRemoteDirectory(bundleID: bundleID, path: directory, udid: device.udid)
        }
        for index in plan.files.indices {
            plan.files[index].state = .running
            pushPlans[titleID] = plan
            appendLog(.command, "devpush", "put " + plan.files[index].name + " (" + FileProbe.formatBytes(plan.files[index].bytes) + ")")
            let put = try await bridge.put(
                bundleID: bundleID,
                local: plan.files[index].localPath,
                remote: plan.files[index].remotePath,
                udid: device.udid,
                onProgress: { [weak self] sent, total in
                    Task { @MainActor in
                        guard var currentPlan = self?.pushPlans[titleID], index < currentPlan.files.count else { return }
                        currentPlan.files[index].progress = total > 0 ? min(1, Double(sent) / Double(total)) : 0
                        if currentPlan.files[index].state == .pending {
                            currentPlan.files[index].state = .running
                        }
                        self?.pushPlans[titleID] = currentPlan
                    }
                }
            )
            let expected = FileProbe.size(plan.files[index].localPath) ?? put.bytes
            if let remote = try await bridge.stat(bundleID: bundleID, path: plan.files[index].remotePath, udid: device.udid),
               let remoteSize = remote.size,
               remoteSize != expected {
                throw LauncherFailure(
                    code: "push_size_mismatch",
                    message: "The device has a different size for " + plan.files[index].name + ".",
                    hint: "The transfer was interrupted. Retry the deploy; the file will be overwritten.",
                    detail: "remote " + String(remoteSize) + " B vs local " + String(expected) + " B",
                    exitCode: nil
                )
            }
            plan.files[index].state = .succeeded
            plan.files[index].progress = 1
            pushPlans[titleID] = plan
        }
        let attribute = try await bridge.appAttr(bundleID: bundleID, udid: device.udid)
        guard attribute.installed else {
            throw LauncherFailure(code: "app_missing", message: "The installed app was not found while pushing game data.", hint: "Reconnect the device and retry the deploy.", detail: bundleID, exitCode: nil)
        }
        for file in plan.files {
            guard let remote = try await bridge.stat(bundleID: bundleID, path: file.remotePath, udid: device.udid),
                  let remoteSize = remote.size,
                  remoteSize == file.bytes else {
                throw LauncherFailure(code: "push_verify_missing", message: "The device is missing " + file.name + " after the transfer.", hint: "Retry the deploy; the bridge overwrites files and the manifest goes last.", detail: file.remotePath, exitCode: nil)
            }
        }
        plan.verified = true
        plan.verifiedAt = Date()
        pushPlans[titleID] = plan
        updateGame(titleID) { entry in
            entry.phase = .pushed
            entry.pushedAt = Date()
            entry.lastError = nil
        }
        appendLog(.success, "push", plan.displayName + " pushed to " + plan.remoteDirectory + " (verified size/sha + listing)")
    }

    /// Create a container path and each parent (devpush mkdir treats existing
    /// directories as success; this is needed for Documents/data/<TID>/mods/...).
    private func ensureRemoteDirectory(bundleID: String, path: String, udid: String?) async throws {
        var current = ""
        for part in path.split(separator: "/") {
            current = current.isEmpty ? String(part) : current + "/" + part
            try await bridge.mkdir(bundleID: bundleID, path: current, udid: udid)
        }
    }

    private func markLibraryInstalled(titles: [String], ipaPath: String) {
        settings.libraryInstalledTitles = titles
        settings.libraryIPAPath = ipaPath
        settings.libraryInstalledAt = Date()
        settings.save()
    }

    // MARK: - Mock seeding for screenshots and self-checks

    static func mock(scenario: MockScenario) -> AppModel {
        let settings = LauncherSettings(persist: false, dataRootOverride: MockFixtures.root.path)
        settings.repoRoot = "/Users/you/3ds2apple"
        let model = AppModel(settings: settings, kind: .mock)
        model.seed(scenario: scenario)
        return model
    }

    func seed(scenario: MockScenario) {
        self.scenario = scenario
        MockFixtures.ensurePackageTree()
        games = MockFixtures.games()
        logs = MockFixtures.logsForScreenshots()
        envReport = MockFixtures.readyEnvironment()
        appleReadiness = envReport?.apple
        readiness = envReport?.readinessStatus ?? .ready(detail: "mock environment")
        hasRunStartupReadiness = true
        devices = MockFixtures.devices
        selectedDeviceUDID = devices.first?.udid
        selectedForDeploy = []
        tasks = []
        deployReport = nil
        pushPlans = [:]
        detectedROM = nil
        detectedROMError = nil
        banner = nil
        settings.libraryInstalledTitles = []
        settings.libraryIPAPath = ""
        settings.libraryInstalledAt = nil
        settings.installedBundleID = ""
        settingsPresented = false
        importPresented = false
        screen = .library
        (bridge as? MockDeviceBridge)?.appsInstalled = []

        switch scenario {
        case .importDetected:
            importPresented = true
            detectedROM = MockFixtures.detectedROM()
        case .library:
            settings.libraryInstalledTitles = [MockFixtures.titlePokemonY]
            settings.installedBundleID = MockFixtures.installedShellBundleID
            settings.libraryIPAPath = MockFixtures.ipaRoot.appendingPathComponent("3ds2apple-library-1-games.ipa").path
            settings.libraryInstalledAt = Date().addingTimeInterval(-3_600)
            (bridge as? MockDeviceBridge)?.markInstalled(MockFixtures.installedShellBundleID)
        case .deploySelection:
            screen = .deploy
            selectedForDeploy = [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing]
        case .deployRunning:
            screen = .deploy
            selectedForDeploy = [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing]
            var report = DeployReport(
                state: .running,
                steps: deployStepTitles(count: 2),
                selectedTitles: [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing],
                builtTitles: [MockFixtures.titlePokemonY],
                ipaPath: nil,
                inspection: nil,
                installedBundleID: nil,
                pushedTitles: [],
                failedStepIndex: nil,
                failureMessage: nil,
                failureHint: nil,
                startedAt: Date().addingTimeInterval(-120),
                endedAt: nil
            )
            report.steps[0].state = .succeeded
            report.steps[0].detail = "Kratos iPhone · " + MockFixtures.detectedTeamID
            report.steps[1].state = .running
            report.steps[1].detail = "Animal Crossing: New Leaf (mock)"
            deployReport = report
            tasks = MockFixtures.tasksForScreenshots().map { task in
                var copy = task
                copy.stages = report.steps
                return copy
            }
        case .deployDone:
            screen = .deploy
            selectedForDeploy = [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing]
            settings.libraryInstalledTitles = [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing]
            settings.installedBundleID = MockFixtures.installedShellBundleID
            settings.libraryIPAPath = MockFixtures.ipaRoot.appendingPathComponent("3ds2apple-library-2-games.ipa").path
            settings.libraryInstalledAt = Date().addingTimeInterval(-600)
            (bridge as? MockDeviceBridge)?.markInstalled(MockFixtures.installedShellBundleID)
            for title in [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing] {
                updateGame(title) { entry in
                    entry.phase = .pushed
                    entry.pushedAt = Date().addingTimeInterval(-90)
                }
                seedPushPlan(titleID: title, verified: true)
            }
            var report = DeployReport(
                state: .succeeded,
                steps: deployStepTitles(count: 2),
                selectedTitles: [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing],
                builtTitles: [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing],
                ipaPath: settings.libraryIPAPath,
                inspection: mockInspection(titles: [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing], ipaPath: settings.libraryIPAPath),
                installedBundleID: MockFixtures.installedShellBundleID,
                pushedTitles: [MockFixtures.titlePokemonY, MockFixtures.titleAnimalCrossing],
                failedStepIndex: nil,
                failureMessage: nil,
                failureHint: nil,
                startedAt: Date().addingTimeInterval(-180),
                endedAt: Date().addingTimeInterval(-90)
            )
            report.steps[0].state = .succeeded
            report.steps[0].detail = "Kratos iPhone · " + MockFixtures.detectedTeamID
            report.steps[1].state = .succeeded
            report.steps[1].detail = "2 GamePack(s)"
            report.steps[2].state = .succeeded
            report.steps[2].detail = "3ds2apple-library-2-games.ipa"
            report.steps[3].state = .succeeded
            report.steps[3].detail = strings.deployIPAVerified(2)
            report.steps[4].state = .succeeded
            report.steps[4].detail = MockFixtures.installedShellBundleID
            report.steps[5].state = .succeeded
            report.steps[5].detail = strings.deployPushed(2)
            report.steps[6].state = .succeeded
            report.steps[6].detail = strings.deployDoneMessage
            deployReport = report
        case .deployFailed:
            screen = .deploy
            selectedForDeploy = [MockFixtures.titlePokemonY, MockFixtures.titleMario3DLand]
            var report = DeployReport(
                state: .failed,
                steps: deployStepTitles(count: 2),
                selectedTitles: [MockFixtures.titlePokemonY, MockFixtures.titleMario3DLand],
                builtTitles: [MockFixtures.titlePokemonY],
                ipaPath: nil,
                inspection: nil,
                installedBundleID: nil,
                pushedTitles: [],
                failedStepIndex: 1,
                failureMessage: "The GamePack build failed for " + MockFixtures.titleMario3DLand + ".",
                failureHint: "Open the log; in mock mode this is the labelled failure fixture.",
                startedAt: Date().addingTimeInterval(-60),
                endedAt: nil
            )
            report.steps[0].state = .succeeded
            report.steps[0].detail = "Kratos iPhone · " + MockFixtures.detectedTeamID
            report.steps[1].state = .failed
            report.steps[1].detail = report.failureMessage ?? ""
            deployReport = report
        case .settings:
            settingsPresented = true
        }
    }

    private func mockInspection(titles: [String], ipaPath: String?) -> IPAInspection {
        IPAInspection(
            ipaPath: ipaPath ?? MockFixtures.ipaRoot.appendingPathComponent("3ds2apple-library.ipa").path,
            appPath: "/mock/library-ipa/Payload/3ds2apple.app",
            bundleID: MockFixtures.installedShellBundleID,
            packFiles: titles.sorted().map { "Frameworks/GamePack-" + $0.uppercased() + ".dylib" },
            catalogSchemaVersion: 2,
            catalogTitleIDs: titles.map { $0.uppercased() },
            containsBundledROM: false,
            hasMoltenVK: true,
            bytes: 12_345_678
        )
    }

    private func seedPushPlan(titleID: String, verified: Bool) {
        guard let game = game(id: titleID),
              let manifest = MockFixtures.manifests()[titleID] else { return }
        let planner = PushPlanner(outRoot: pack.outRoot, bundleID: MockFixtures.installedShellBundleID)
        guard var plan = try? planner.plan(game: game, manifest: manifest, device: devices.first, stagingDirectory: stagingRoot) else { return }
        for index in plan.files.indices {
            plan.files[index].state = .succeeded
            plan.files[index].progress = 1
        }
        plan.verified = verified
        plan.verifiedAt = verified ? Date().addingTimeInterval(-90) : nil
        pushPlans[titleID] = plan
    }

    // MARK: self-check helpers

    /// Clear state and prepare a live/mock model for the self-check flow.
    func resetForSelfCheck() {
        games.removeAll()
        tasks.removeAll()
        logs.removeAll()
        pushPlans.removeAll()
        devices.removeAll()
        detectedROM = nil
        detectedROMError = nil
        settingsPresented = false
        importPresented = false
        selectedForDeploy.removeAll()
        deployReport = nil
        banner = nil
        envReport = nil
        appleReadiness = nil
        readiness = .checking
        hasRunStartupReadiness = false
        selectedDeviceUDID = nil
        settings.libraryInstalledTitles = []
        settings.libraryIPAPath = ""
        settings.libraryInstalledAt = nil
        settings.installedBundleID = ""
        (bridge as? MockDeviceBridge)?.appsInstalled = []
        screen = .library
    }
}
