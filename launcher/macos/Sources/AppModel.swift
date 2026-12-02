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
        guard beginBusy() else { return }
        defer { endBusy() }
        let template = settings.repoRoot + "/" + ShellRuntime.pinnedTemplateRelativePath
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
            + ", embedded game data " + romSource)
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
                writeCatalog: { catalogOut, romFile in
                    try await packBackend.writeAutoLaunchCatalog(titleID: titleID, romFile: romFile, catalogOut: catalogOut)
                },
                onLine: { [weak self] level, line in
                    Task { @MainActor in self?.appendLog(level, "ipa", line) }
                }
            )
            settings.recordInstallableIpa(result.ipaPath)
            setBuildPackageStatus(strings.ipaExported(result.ipaPath), warning: false)
            appendLog(.success, "ipa", "exported unsigned single-game IPA " + result.ipaPath
                + " (" + FileProbe.formatBytes(result.bytes) + ", sha256 " + result.sha256
                + ", icons replaced " + String(result.replacedIcons)
                + ", embedded game data " + result.romRelativePath + " " + FileProbe.formatBytes(result.romBytes)
                + ") - contains the user's own game data; sign it yourself (Sideloadly/AltStore), keep it local, never upload it")
            for warning in result.warnings {
                appendLog(.warn, "ipa", warning)
            }
        } catch {
            let failure = error.launcherFailure()
            setBuildPackageStatus(strings.ipaExportFailed(failure.message), warning: true)
            appendLog(.error, "ipa", "single-game IPA export failed: " + failure.message + " " + failure.hint)
        }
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