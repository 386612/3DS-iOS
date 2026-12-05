//
//  Localization.swift
//  3ds2apple macOS launcher
//
//  Two languages, chosen from the macOS system UI language (Simplified Chinese
//  -> zh-Hans, everything else -> English) with a Settings override. All visible
//  UI strings live here so the views never contain user-facing literals and the
//  headless self-check can verify both tables. Pipeline text (logs, stage
//  details, Apple signing errors) is produced by the backends and stays in its
//  raw form by design; it is diagnostic output, not chrome.
//

import Foundation

// MARK: - Languages

enum ResolvedLanguage: String, CaseIterable, Codable {
    case english
    case chinese

    var localeIdentifier: String {
        switch self {
        case .english: return "en"
        case .chinese: return "zh-Hans"
        }
    }

    var isChinese: Bool { self == .chinese }
}

enum LauncherLanguage: String, CaseIterable, Codable, Identifiable {
    /// Follow the macOS UI language.
    case system
    case english
    case chinese

    var id: String { rawValue }

    /// Map the macOS preferred-language list to one of the two UI languages.
    /// Simplified Chinese variants win; every other language falls back to
    /// English, matching launcher/macos/README.md.
    static func resolveSystem(preferred: [String]) -> ResolvedLanguage {
        guard let first = preferred.first(where: { !$0.isEmpty }) else { return .english }
        let normalized = first.replacingOccurrences(of: "_", with: "-").lowercased()
        guard normalized.hasPrefix("zh") else { return .english }
        if normalized.contains("hans") { return .chinese }
        if normalized.contains("hant") { return .english }
        if normalized.contains("-cn") || normalized.contains("-sg") || normalized.contains("-my") {
            return .chinese
        }
        if normalized == "zh" { return .chinese }
        return .english
    }

    func resolved(preferred: [String] = Locale.preferredLanguages) -> ResolvedLanguage {
        switch self {
        case .system: return LauncherLanguage.resolveSystem(preferred: preferred)
        case .english: return .english
        case .chinese: return .chinese
        }
    }
}

// MARK: - Strings

struct LauncherStrings {
    let language: ResolvedLanguage

    // Identity and global chrome
    var appTagline: String
    var navLibrary: String
    var navDeploy: String
    var settings: String
    var close: String
    var done: String
    var cancel: String
    var refresh: String
    var export: String
    var clear: String
    var choose: String
    var versionLabel: String
    var modeLive: String
    var modeMock: String
    var busyWorking: String
    var busyCancelling: String
    var readinessChecking: String
    var readinessReady: String
    var readinessNotReady: String
    var readinessHelpChecking: String
    var readinessHelpReady: String
    var readinessHelpNotReady: String
    var statusReady: String
    var statusNeedsAttention: String
    var statusLabel: String

    // ROM SMDH metadata (read-only, supplied by the pack CLI)
    var publisherFormat: String
    var smdhMetadataBadge: String

    // Compile hardware line + portable data folder (launcher 0.2.4)
    var hardwareLabel: String
    var hardwareLineFormat: String
    var dataRootLabel: String
    var dataRootPortable: String
    var dataRootFallback: String
    var dataRootExplicit: String
    var dataRootTemporary: String
    var dataRootMigrationFormat: String

    // Library
    var librarySubtitle: String
    var libraryCountFormat: String
    var libraryIPALabel: String
    // Optional Citra/Azahar texture packs (Library user data, never in the IPA)
    var versionFormat: String
    var updateVersionFormat: String
    var dlcCountFormat: String
    var texturePackStatusFormat: String
    var texturePackNone: String
    var texturePackMenu: String
    var texturePackImport: String
    var texturePackImportFolder: String
    var texturePackImportZip: String
    var texturePackRemove: String
    var texturePackRepush: String
    var texturePackImportDone: String
    var texturePackImportFailed: String
    var texturePackRemoveDone: String
    var texturePackRepushDone: String
    var texturePackRepushFailed: String
    // Texture pack coverage diagnostics (T-D2; contract ios/zakuro-ios/docs/texture-coverage.md)
    var texturePackCoverageMenu: String
    var texturePackCoverageLinePack: String
    var texturePackCoverageLineRuntime: String
    var texturePackCoverageHealthy: String
    var texturePackCoverageWarning: String
    var texturePackCoverageError: String
    var texturePackCoverageDetailsTitle: String
    var texturePackCoverageDetailPictures: String
    var texturePackCoverageDetailRuntime: String
    var texturePackCoverageDetailMisses: String
    var texturePackCoverageDetailPackIssues: String
    var updateMenu: String
    var updateImport: String
    var updateReplace: String
    var updateRemove: String
    var updateNone: String
    var updateStatusFormat: String
    var updateImportDone: String
    var updateImportFailed: String
    var updateRemoveDone: String
    var updateBaseMismatch: String
    // Local AOT update build (the update executable is recompiled; never interpreted)
    var updateBuild: String
    var updateAotPending: String
    var updateAotBuiltFormat: String
    var updateBuildDone: String
    var updateBuildFailed: String
    var updateBuildFirst: String
    // Optional decrypted DLC (data-only; pushed to Documents/Games/<BASE_TITLEID>/dlc/)
    var dlcMenu: String
    var dlcImport: String
    var dlcReplace: String
    var dlcRemove: String
    var dlcNone: String
    var dlcStatusFormat: String
    var dlcImportDone: String
    var dlcImportFailed: String
    var dlcRemoveDone: String
    // Launcher-side Citra/Azahar cheat import (user-supplied <TITLEID>.txt)
    var cheatImport: String
    var cheatRemove: String
    var cheatImportTitle: String
    var cheatOverwriteTitle: String
    var cheatOverwriteBody: String
    var cheatOverwriteConfirm: String
    var cheatImportedTitle: String
    var cheatImportedBodyFormat: String
    var cheatImportFailed: String
    var cheatRemoved: String
    var deployCheatOverwriteTitle: String
    var deployCheatOverwriteBodyFormat: String
    var deployCheatOverwriteContinue: String
    var deployCheatCancelled: String
    // App-global launcher imports (skin inbox + console font)
    var skinImport: String
    var skinRemove: String
    var skinImportTitle: String
    var skinOverwriteTitle: String
    var skinOverwriteBodyFormat: String
    var skinOverwriteConfirm: String
    var skinImportDone: String
    var skinImportFailed: String
    var skinRemoveDone: String
    var fontImport: String
    var fontRemove: String
    var fontImportTitle: String
    var fontOverwriteTitle: String
    var fontOverwriteBody: String
    var fontOverwriteConfirm: String
    var fontImportDone: String
    var fontImportFailed: String
    var fontRestartHint: String
    var fontRemoveDone: String
    var fontRemoveHint: String
    var deployAssetsOverwriteTitle: String
    var deployAssetsOverwriteBodyFormat: String
    var deployAssetsOverwriteContinue: String
    var deployAssetsCancelled: String
    var dlcBaseMismatch: String
    var dlcTitleInvalid: String
    var dlcEncrypted: String
    // Portable .32a build packages (Library export/import; user data, never uploaded)
    var importPickerTitle: String
    var importUnsupportedFormat: String
    var buildPackageReplace: String
    var buildPackageNeedsPack: String
    var buildPackageExportedFormat: String
    var buildPackageImportedFormat: String
    var buildPackageExportFailedFormat: String
    var buildPackageImportFailedFormat: String
    var buildPackageConflictFormat: String
    // Library -> single Export dialog (format + destination + warnings)
    var exportButton: String
    var exportTitleFormat: String
    var exportFormatBuildPackage: String
    var exportFormatIpa: String
    var exportDestinationBuildPackage: String
    var exportDestinationIpa: String
    var exportWarningsBuildPackage: String
    var exportWarningsIpa: String
    var exportBrowse: String
    var exportConfirm: String
    var exportCancel: String
    // Unsigned single-game IPA export (result/log strings)
    var ipaExportedFormat: String
    var ipaExportedWithPayloadFormat: String
    var ipaExportFailedFormat: String
    var ipaNeedsRom: String
    // 0.6 single-game IPA: >4 GiB explicit confirmation and update/DLC data.
    var ipaSizeConfirmTitle: String
    var ipaSizeConfirmBodyFormat: String
    var ipaSizeConfirmContinue: String
    var ipaSizeConfirmCancel: String
    var emptyLibraryTitle: String
    var emptyLibraryMessage: String
    var importGame: String
    var importButton: String
    var importROMButton: String
    var openLibrary: String
    var addFirstGame: String
    var remove: String
    var removeConfirmTitle: String
    var removeConfirmMessage: String
    var removeConfirmAction: String
    var romSizeLabel: String
    var packSizeLabel: String
    var dataStaged: String
    var noDataStaged: String
    var lastErrorLabel: String
    var phaseQueued: String
    var phaseBuilding: String
    var phaseBuilt: String
    var phaseOnDevice: String
    var phaseFailed: String
    var inLibraryBadge: String
    var notInLibraryBadge: String
    var howToPlayTitle: String
    var howToPlayStep1: String
    var howToPlayStep2: String
    var howToPlayStep3: String
    var howToPlayStep4: String

    // Import sheet
    var importTitle: String
    var importSubtitle: String
    var dropTitle: String
    var dropMessage: String
    var dropHint: String
    var dropChoose: String
    var dropUnsupported: String
    var detectedTitle: String
    var detectedBadge: String
    var fieldTitleID: String
    var fieldProductCode: String
    var fieldContainer: String
    var fieldROMSize: String
    var fieldContentSize: String
    var addGame: String
    var clearSelection: String
    var unrecognisedTitle: String
    var importStepsTitle: String
    var step1Title: String
    var step1Detail: String
    var step2Title: String
    var step2Detail: String
    var step3Title: String
    var step3Detail: String
    var step4Title: String
    var step4Detail: String
    var importLogsTitle: String

    // Deploy
    var deploySubtitle: String
    var deploySelectionTitle: String
    var deploySelectAll: String
    var deployClearSelection: String
    var deploySelectedFormat: String
    var deployButtonFormat: String
    var deployNoSelection: String
    var deployNoGames: String
    // Deploy -> Advanced build settings (AOT codegen options)
    var advancedBuildTitle: String
    var advancedBuildBody: String
    var advancedBuildOptLevel: String
    var advancedBuildOptLevelHint: String
    var advancedBuildOptLevelO1: String
    var advancedBuildOptLevelO2: String
    var advancedBuildOptLevelO3: String
    var advancedBuildOptLevelOz: String
    var advancedBuildLto: String
    var advancedBuildLtoHint: String
    var advancedBuildFastMath: String
    var advancedBuildFastMathHint: String
    var advancedBuildSummaryFormat: String
    var advancedBuildReset: String
    var deployDeviceTitle: String
    var deployDeviceNone: String
    var deployDetectDevice: String
    var deployStepsTitle: String
    var deployStepCheckDevice: String
    var deployStepCompileFormat: String
    var deployStepCompose: String
    var deployStepVerifyIPA: String
    var deployStepInstall: String
    var deployStepPush: String
    var deployStepDone: String
    var deployRunningForFormat: String
    var deployDoneTitle: String
    var deployDoneMessage: String
    var deployFailedTitle: String
    var deployRetry: String
    var refreshSigning: String
    var refreshSigningHint: String
    var refreshSigningRunning: String
    var refreshSigningDone: String
    var refreshSigningNoIpa: String
    var refreshSigningNeedsDeploy: String
    var refreshSigningFailedFormat: String
    var deployLogTitle: String
    var deployNoteROMFree: String
    var deployInstalledBundle: String
    var deployNotInstalledBundle: String
    var deployEligible: String
    var deployNeedsBuild: String
    var deployPushedFormat: String
    var deployIPAVerifiedFormat: String
    var deployCompileProgressFormat: String
    var deployInstallProgressFormat: String

    // Settings
    var settingsSubtitle: String
    var languageTitle: String
    var languageHint: String
    var languageSystem: String
    var languageEnglish: String
    var languageChinese: String
    var languageAppliesHint: String
    var languageDetectedFormat: String
    var signingTitle: String
    var signingStatusReady: String
    var signingStatusMissing: String
    var signingXcodeFormat: String
    var signingAssetsFormat: String
    var signingTeamFormat: String
    var signingTeamMissing: String
    var signingOpenXcode: String
    var signingExplanation: String
    var signingRefresh: String
    var deviceTitle: String
    var deviceNone: String
    var deviceRefresh: String
    var deviceBundleID: String
    var deviceBundleIDNone: String
    var logsTitle: String
    var logsNoLines: String
    var logsExport: String
    var logsClear: String
    var logsExportedFormat: String
    var logsRawNote: String
    var aboutTitle: String
    var aboutBodyFormat: String
    var aboutLicense: String
    var aboutIconCaption: String
    var aboutVersionFormat: String

    // Launcher self-update (0.4.1 A)
    var updateTitle: String
    var updateBody: String
    var updateCurrentFormat: String
    var updateChannel: String
    var updateChannelStable: String
    var updateChannelPrerelease: String
    var updateChannelHint: String
    var updateCheck: String
    var updateDownload: String
    var updateInstall: String
    var updateSkip: String
    var updateUnskip: String
    var updateRollbackFormat: String
    var updateManual: String
    var updateNeverChecked: String
    var updateLastCheckedFormat: String
    var updateUpToDate: String
    var updateAvailableFormat: String
    var updateAvailableSkippedFormat: String
    var updateUnavailableFormat: String
    var updateRateLimited: String
    var updateOffline: String
    var updateSkippedFormat: String
    var updateVerifiedFormat: String
    var updateVerificationFormat: String
    var updateVerifyFailed: String
    var updateReadyFormat: String
    var updatePreparing: String
    var updateLaunchFailed: String
    var updateRestartHint: String
    var diagnosticsChecksFormat: String
    var diagnosticsToolchainTitle: String

    // Task states
    var taskQueued: String
    var taskRunning: String
    var taskSucceeded: String
    var taskFailed: String
    var taskCancelled: String

    init(language: ResolvedLanguage) {
        self.language = language
        let zh = language == .chinese
        func t(_ en: String, _ cn: String) -> String { zh ? cn : en }

        appTagline = t("macOS launcher", "macOS 启动器")
        navLibrary = t("Library", "游戏库")
        navDeploy = t("Deploy", "导入手机")
        settings = t("Settings", "设置")
        close = t("Close", "关闭")
        done = t("Done", "完成")
        cancel = t("Cancel", "取消")
        refresh = t("Refresh", "刷新")
        export = t("Export", "导出")
        clear = t("Clear", "清除")
        choose = t("Choose", "选择")
        versionLabel = t("Version", "版本")
        modeLive = t("LIVE", "实机")
        modeMock = t("MOCK / DRY RUN", "模拟 / 试运行")
        busyWorking = t("Working...", "正在处理...")
        busyCancelling = t("Cancelling...", "正在取消...")
        readinessChecking = t("Checking...", "正在检查...")
        readinessReady = t("Ready", "已完成准备")
        readinessNotReady = t("Not ready", "未完成准备")
        readinessHelpChecking = t("Running the automatic startup readiness check...", "正在运行启动自动检查...")
        readinessHelpReady = t(
            "The local toolchain and Apple ID signing are ready. The check runs automatically on every launch.",
            "本机工具链与 Apple ID 签名均已就绪。每次启动都会自动检查。",
        )
        readinessHelpNotReady = t(
            "Some local tools are missing or Xcode is not signed in. Details are in the tooltip/log; fix them and relaunch.",
            "缺少本机工具，或 Xcode 尚未登录。详情见提示/日志；修复后重新启动即可。",
        )
        statusReady = t("Ready", "就绪")
        statusNeedsAttention = t("Needs attention", "需要处理")
        statusLabel = t("Status", "状态")
        publisherFormat = t("Publisher: %@", "发行商：%@")
        smdhMetadataBadge = t("SMDH", "SMDH")
        hardwareLabel = t("Compile hardware", "编译硬件")
        hardwareLineFormat = t(
            "%d logical cores · %@ GB RAM · 3dsrecomp auto-parallelizes (%d jobs, memory-budgeted)",
            "%d 个逻辑核心 · %@ GB 内存 · 3dsrecomp 自动全核并行（%d 个任务，受内存预算约束）"
        )
        dataRootLabel = t("Data folder", "数据目录")
        dataRootPortable = t("portable, beside the app", "便携模式，位于 App 旁")
        dataRootFallback = t("Application Support fallback", "回退到 Application Support")
        dataRootExplicit = t("custom location", "自定义位置")
        dataRootTemporary = t("temporary fallback", "临时目录回退")
        dataRootMigrationFormat = t("Adopted %d file(s) from the previous location", "已从旧位置迁移 %d 个文件")

        librarySubtitle = t("Your own games, one shell", "你自己的游戏，一个外壳")
        libraryCountFormat = t("%d game(s) in the library", "游戏库中有 %d 个游戏")
        libraryIPALabel = t("Library IPA", "游戏库 IPA")
        versionFormat = t("Version: %@", "版本：%@")
        updateVersionFormat = t("Updated version: %@", "更新后版本：%@")
        dlcCountFormat = t("DLC: %d installed", "DLC：已安装 %d 个")
        texturePackStatusFormat = t("Texture pack: %@ · %d PNG · %@", "纹理包：%@ · %d 张 PNG · %@")
        texturePackNone = t("No texture pack imported", "未导入纹理包")
        texturePackMenu = t("Texture pack", "纹理包")
        texturePackImport = t("Import texture…", "导入纹理…")
        texturePackImportFolder = t("Import texture folder", "导入纹理文件夹")
        texturePackImportZip = t("Import texture .zip", "导入纹理 .zip")
        texturePackRemove = t("Remove texture pack", "移除纹理包")
        texturePackRepush = t("Re-push textures", "重推纹理")
        texturePackImportDone = t("Texture pack imported", "纹理包已导入")
        texturePackImportFailed = t("Texture pack import failed", "纹理包导入失败")
        texturePackRemoveDone = t("Texture pack removed", "纹理包已移除")
        texturePackRepushDone = t("Texture pack re-pushed", "纹理包已重推")
        texturePackRepushFailed = t("Texture pack re-push failed", "纹理包重推失败")
        texturePackCoverageMenu = t("Coverage details", "覆盖率详情")
        texturePackCoverageLinePack = t("Coverage: %@ · %d picture(s)", "覆盖率：%@ · %d 张图片")
        texturePackCoverageLineRuntime = t("Coverage: %@ · %.1f%% matched (%d/%d) · %d picture(s)", "覆盖率：%@ · 命中 %.1f%%（%d/%d）· %d 张图片")
        texturePackCoverageHealthy = t("healthy", "健康")
        texturePackCoverageWarning = t("needs attention", "需要关注")
        texturePackCoverageError = t("error", "错误")
        texturePackCoverageDetailsTitle = t("Texture pack coverage", "纹理包覆盖率")
        texturePackCoverageDetailPictures = t("Pack: %d picture(s), %d duplicate file(s), %d flipped", "包内容：%d 张图片，%d 个重复文件，%d 张翻转")
        texturePackCoverageDetailRuntime = t("Runtime: matched %d of %d lookups (%.1f%%)", "运行时：%d/%d 次查找命中（%.1f%%）")
        texturePackCoverageDetailMisses = t("Misses: shape %d, format %d, HD A4/font atlas %d, too big %d, no picture %d", "未命中：尺寸 %d，格式 %d，HD A4/字体图集 %d，过大 %d，无对应图片 %d")
        texturePackCoverageDetailPackIssues = t("Pack issues: %d other-format, %d oversized, %d missing mapped file(s)", "包问题：%d 个其他格式，%d 张超大，%d 个缺失映射文件")
        updateMenu = t("Game update", "游戏更新")
        updateImport = t("Import update…", "导入更新…")
        updateReplace = t("Replace update…", "替换更新…")
        updateRemove = t("Remove update", "移除更新")
        updateNone = t("No update imported", "未导入更新")
        updateStatusFormat = t("Update: %@ v%u · %@", "更新：%@ v%u · %@")
        updateImportDone = t("Update imported", "更新已导入")
        updateImportFailed = t("Update import failed", "更新导入失败")
        updateRemoveDone = t("Update removed", "更新已移除")
        updateBaseMismatch = t("This update belongs to a different base game.", "这个更新属于另一个基础游戏。")
        updateBuild = t("Build update (AOT)", "构建更新（AOT）")
        updateAotPending = t("Update AOT: not built yet — deploy refuses an unbuilt update (no interpreter fallback)", "更新 AOT：尚未构建 — 未构建的更新不允许部署（绝不回退解释器）")
        updateAotBuiltFormat = t("Update AOT: built (%@)", "更新 AOT：已构建（%@）")
        updateBuildDone = t("Update AOT-built", "更新已完成 AOT 构建")
        updateBuildFailed = t("Update AOT build failed", "更新 AOT 构建失败")
        updateBuildFirst = t("Build the update first (Update menu → Build update). An update is never run through the CPU interpreter.", "请先构建更新（更新菜单 → 构建更新）。更新绝不通过 CPU 解释器运行。")
        dlcMenu = t("DLC", "DLC 内容")
        dlcImport = t("Import DLC…", "导入 DLC…")
        dlcReplace = t("Replace DLC…", "替换 DLC…")
        dlcRemove = t("Remove DLC", "移除 DLC")
        cheatImport = t("Import cheats…", "导入金手指…")
        cheatRemove = t("Remove cheats", "移除金手指")
        cheatImportTitle = t("Import a cheat file", "导入金手指文件")
        cheatOverwriteTitle = t("Replace imported cheats?", "替换已导入的金手指？")
        cheatOverwriteBody = t("A cheat file is already stored for this game. Replace it with the selected file?", "该游戏已有金手指文件。要替换为所选文件吗？")
        cheatOverwriteConfirm = t("Replace cheats", "替换金手指")
        cheatImportedTitle = t("Cheats imported", "金手指已导入")
        cheatImportedBodyFormat = t("Cheats imported: %d cheat(s), %d code line(s).", "金手指已导入：%d 条，%d 行代码。")
        cheatImportFailed = t("Cheat import failed", "金手指导入失败")
        cheatRemoved = t("Cheat file removed from the launcher (the phone copy stays until a later deploy).", "启动器侧金手指文件已移除（手机副本要等下次部署才会更新）。")
        deployCheatOverwriteTitle = t("Cheats will be written to the device", "金手指将写入设备")
        deployCheatOverwriteBodyFormat = t("This deploy writes cheat files for %d game(s) to Documents/Cheats and replaces any existing files. Continue?", "本次部署会把 %d 个游戏的金手指写入 Documents/Cheats，并覆盖已有文件。继续？")
        deployCheatOverwriteContinue = t("Deploy and replace", "部署并覆盖")
        deployCheatCancelled = t("Deploy cancelled: cheat files were not pushed.", "部署已取消：金手指未推送。")
        skinImport = t("Import skin…", "导入皮肤…")
        skinRemove = t("Remove pending skin", "移除待导入皮肤")
        skinImportTitle = t("Import a controller skin", "导入控制器皮肤")
        skinOverwriteTitle = t("Replace pending skin?", "替换待导入皮肤？")
        skinOverwriteBodyFormat = t("A skin is already waiting for the next deploy (%@). Replace it with the selected file?", "已有一个皮肤等待下次部署（%@）。要替换为所选文件吗？")
        skinOverwriteConfirm = t("Replace skin", "替换皮肤")
        skinImportDone = t("Skin queued for the next deploy", "皮肤已加入待部署队列")
        skinImportFailed = t("Skin import failed", "皮肤导入失败")
        skinRemoveDone = t("Pending skin removed", "待导入皮肤已移除")
        fontImport = t("Import font…", "导入字体…")
        fontRemove = t("Remove font", "移除字体")
        fontImportTitle = t("Import the console font", "导入主机字体")
        fontOverwriteTitle = t("Replace the launcher's console font?", "替换启动器里的主机字体？")
        fontOverwriteBody = t("A shared_font.bin is already imported. Replace it with the selected file?", "启动器已导入 shared_font.bin。要替换为所选文件吗？")
        fontOverwriteConfirm = t("Replace font", "替换字体")
        fontImportDone = t("Console font imported", "主机字体已导入")
        fontImportFailed = t("Font import failed", "字体导入失败")
        fontRestartHint = t("It is pushed on the next deploy and applies after the app restarts.", "下次部署推送，App 重启后生效。")
        fontRemoveDone = t("Launcher console font removed", "启动器主机字体已移除")
        fontRemoveHint = t("The device copy is kept until a later cleanup.", "设备上的副本等到后续清理。")
        deployAssetsOverwriteTitle = t("Skin/font imports will be written to the device", "皮肤/字体将写入设备")
        deployAssetsOverwriteBodyFormat = t("This deploy writes %d pending skin(s) and/or shared_font.bin to the app container, replacing any existing font. Continue?", "本次部署会把 %d 个待导入皮肤和/或 shared_font.bin 写入 App 容器，并覆盖已有字体。继续？")
        deployAssetsOverwriteContinue = t("Deploy and replace", "部署并替换")
        deployAssetsCancelled = t("Deploy cancelled: skin/font imports were not pushed.", "部署已取消：皮肤/字体未推送。")
        dlcNone = t("No DLC imported", "未导入 DLC")
        dlcStatusFormat = t("DLC: %@ v%u · %d content(s)", "DLC：%@ v%u · %d 个内容")
        dlcImportDone = t("DLC imported", "DLC 已导入")
        dlcImportFailed = t("DLC import failed", "DLC 导入失败")
        dlcRemoveDone = t("DLC removed", "DLC 已移除")
        dlcBaseMismatch = t("This DLC belongs to a different base game.", "这个 DLC 属于另一个基础游戏。")
        dlcTitleInvalid = t("This is not a DLC title (expected the 0004008C high word).", "这不是 DLC 标题（应以 0004008C 开头）。")
        dlcEncrypted = t("This DLC archive is encrypted; decrypt it first.", "这个 DLC 归档是加密的，请先解密。")
        importPickerTitle = t("Import ROM or build package", "导入 ROM 或构建包")
        importUnsupportedFormat = t(
            "Nothing was imported: choose a decrypted .3ds/.cci/.ncch/.cxi/.cia ROM or a .32a build package.",
            "未导入任何内容：请选择解密的 .3ds/.cci/.ncch/.cxi ROM 或 .32a 构建包。"
        )
        buildPackageReplace = t("Replace existing package", "覆盖现有包")
        buildPackageNeedsPack = t(
            "Not built yet — Deploy builds it automatically.\nBuild it early; afterwards the GamePack and IPA can be exported.",
            "尚未构建——部署时可自动构建。\n可提前构建，构建后可导出GamePack和ipa文件。"
        )
        buildPackageExportedFormat = t("Exported: %@", "已导出：%@")
        buildPackageImportedFormat = t("Imported %@ into %@", "已导入 %@ 到 %@")
        buildPackageExportFailedFormat = t("Export failed: %@", "导出失败：%@")
        buildPackageImportFailedFormat = t("Import failed: %@", "导入失败：%@")
        buildPackageConflictFormat = t(
            "A package for this game already exists. %@",
            "该游戏已存在构建包。%@"
        )
        exportButton = t("Export", "导出")
        exportTitleFormat = t("Export %@", "导出 %@")
        exportFormatBuildPackage = t("Finished build package", "已完成构建包")
        exportFormatIpa = t("Ready-to-sign package", "可自签安装包")
        exportDestinationBuildPackage = t("Export folder (default: workspace/export/32a)", "导出文件夹（默认 workspace/export/32a）")
        exportDestinationIpa = t("Save IPA as (default: workspace/export/ipa)", "保存 IPA 到（默认 workspace/export/ipa）")
        exportWarningsBuildPackage = t(
            "May contain your own game data. Keep the file local; never upload, share or commit it.",
            "可能包含你自己的游戏数据；仅保存在本地，切勿上传、外传或提交。"
        )
        exportWarningsIpa = t(
            "Contains your own game data and is NOT signed: sign it yourself with Sideloadly or AltStore. Keep it local; never upload or share it.",
            "包含你自己的游戏数据且未签名：请自行用 Sideloadly 或 AltStore 签名；仅保存在本地，切勿上传或外传。"
        )
        exportBrowse = t("Choose…", "选择…")
        exportConfirm = t("Export", "导出")
        exportCancel = t("Cancel", "取消")
        ipaExportedFormat = t("Exported: %@", "已导出：%@")
        ipaExportedWithPayloadFormat = t("Exported with update/DLC data: %@", "已导出（含 update/DLC 数据）：%@")
        ipaExportFailedFormat = t("IPA export failed: %@", "IPA 导出失败：%@")
        ipaSizeConfirmTitle = t("Large single-game IPA", "单游戏 IPA 体积较大")
        ipaSizeConfirmBodyFormat = t(
            "The IPA is estimated at %@ (over 4 GiB). Signing and installing will take much longer. Export it anyway?",
            "预计 IPA 约 %@（超过 4 GiB）。签名和安装会明显更慢。仍要导出吗？"
        )
        ipaSizeConfirmContinue = t("Export anyway", "仍要导出")
        ipaSizeConfirmCancel = t("Cancel", "取消")
        ipaNeedsRom = t(
            "The game's ROM is required: the single-game IPA embeds the game data. Re-import the ROM (or restore its file) and export again.",
            "需要该游戏的 ROM：单游戏 IPA 会内嵌游戏数据。请重新导入 ROM（或恢复原文件）后再导出。"
        )
        emptyLibraryTitle = t("Your library is empty", "游戏库还是空的")
        emptyLibraryMessage = t(
            "Import a decrypted .3ds/.cci/.cia file that you own. The Deploy tab compiles one native AOT pack per game and installs a single shell on the iPhone/iPad.",
            "导入你自己拥有的解密 .3ds/.cci 文件。在“导入手机”页里，启动器会为每个游戏编译原生 AOT 包，并在 iPhone/iPad 上安装一个统一的外壳。"
        )
        importGame = t("Import game", "导入游戏")
        importButton = t("Import", "导入")
        importROMButton = t("Import ROM", "导入 ROM")
        openLibrary = t("Go to Library", "去游戏库导入")
        addFirstGame = t("Import your first game", "导入第一个游戏")
        remove = t("Remove", "移除")
        removeConfirmTitle = t("Remove this game?", "移除这个游戏？")
        removeConfirmMessage = t(
            "The game is removed from the library. Files in out/ are local build data and can be rebuilt; nothing on the phone is deleted until you deploy again.",
            "游戏会从游戏库中移除。out/ 里的文件是本地构建数据，可以重新生成；手机上的内容要等你再次部署时才会变化。"
        )
        removeConfirmAction = t("Remove", "移除")
        romSizeLabel = t("ROM size", "ROM 大小")
        packSizeLabel = t("AOT pack", "AOT 包")
        dataStaged = t("Game data staged for push", "游戏数据已暂存待推送")
        noDataStaged = t("Game data not staged yet", "游戏数据尚未暂存")
        lastErrorLabel = t("Last error", "上次错误")
        phaseQueued = t("Queued", "已排队")
        phaseBuilding = t("Building", "构建中")
        phaseBuilt = t("AOT ready", "AOT 就绪")
        phaseOnDevice = t("On device", "已上设备")
        phaseFailed = t("Failed", "失败")
        inLibraryBadge = t("IN INSTALLED APP", "已在安装的 App 中")
        notInLibraryBadge = t("NOT INSTALLED", "未安装")
        howToPlayTitle = t("How to play", "如何游玩")
        howToPlayStep1 = t("Select the game here in Deploy and press the one-click deploy button.", "在“导入手机”页勾选游戏，按一键部署。")
        howToPlayStep2 = t("The launcher compiles the AOT packs, composes one ROM-free IPA and installs it with your own Apple ID.", "启动器会编译 AOT 包，组装一个无 ROM 的 IPA，并用你自己的 Apple ID 安装。")
        howToPlayStep3 = t("It then pushes only GameRom.cci/GameRom.cia + GameInfo.json into the shell's Documents folder.", "随后只把 GameRom.cci/GameRom.cia + GameInfo.json 推送到外壳的 Documents 目录。")
        howToPlayStep4 = t("Open the 3ds2apple app on the device and pick the game from its library.", "在设备上打开 3ds2apple App，在游戏库中选择该游戏。")

        importTitle = t("Import a game", "导入游戏")
        importSubtitle = t("Add your own decrypted .3ds / .cci / .cia files", "添加你自己拥有的解密 .3ds / .cci / .cia 文件")
        dropTitle = t("Import a game you own", "导入你拥有的游戏")
        dropMessage = t(
            "The launcher reads only the NCSD/NCCH header (a few KiB) to detect the title, then keeps a gitignored copy of your ROM for the device push. The ROM is never uploaded and never bundled into the signed app.",
            "启动器只读取 NCSD/NCCH 文件头（几 KiB）来识别游戏，然后在本地保留一份被 git 忽略的 ROM 副本用于推送。ROM 不会被上传，也不会被打进签名 App。"
        )
        dropHint = t("Drag a decrypted .3ds / .cci / .ncch / .cxi / .cia file here", "将解密的 .3ds / .cci / .ncch / .cxi / .cia 文件拖到这里")
        dropChoose = t("Choose ROM...", "选择 ROM...")
        dropUnsupported = t("That file type is not supported. Choose a decrypted 3DS ROM.", "不支持该文件类型，请选择解密的 3DS ROM。")
        detectedTitle = t("Detected game", "检测到的游戏")
        detectedBadge = t("HEADER ONLY", "仅文件头")
        fieldTitleID = t("Title ID", "Title ID")
        fieldProductCode = t("Product code", "产品代码")
        fieldContainer = t("Container", "容器")
        fieldROMSize = t("ROM size", "ROM 大小")
        fieldContentSize = t("Content size", "内容大小")
        addGame = t("Add to library", "添加到游戏库")
        clearSelection = t("Clear", "清除")
        unrecognisedTitle = t("That file was not recognised", "无法识别该文件")
        importStepsTitle = t("What happens next", "接下来会发生什么")
        step1Title = t("Import", "导入")
        step1Detail = t("Header only: title ID, product code, display name; a gitignored local ROM copy is kept for the push.", "只读文件头：Title ID、产品代码、显示名称；同时保留一份被 git 忽略的本地 ROM 副本用于推送。")
        step2Title = t("Deploy", "部署")
        step2Detail = t("Select one or several games on the Deploy tab and press one-click deploy.", "在“导入手机”页勾选一个或多个游戏，按一键部署。")
        step3Title = t("Install the library", "安装游戏库")
        step3Detail = t("A ROM-free IPA with your real GamePacks and a schema-2 GameCatalog is signed with your Apple ID and installed.", "包含真实 GamePack 和 schema-2 GameCatalog 的无 ROM IPA 会用你的 Apple ID 签名并安装。")
        step4Title = t("Push game data", "推送游戏数据")
        step4Detail = t("GameRom.cci/GameRom.cia + GameInfo.json go to Documents/Games/TITLEID, verified by size/sha.", "GameRom.cci/GameRom.cia + GameInfo.json 写入 Documents/Games/TITLEID，并校验大小与 sha。")
        importLogsTitle = t("Import log", "导入日志")

        deploySubtitle = t("Pick games, deploy them to the phone in one action", "勾选游戏，一键部署到手机")
        deploySelectionTitle = t("Deploy game selection", "选择要部署的游戏")
        deploySelectAll = t("Select all", "全选")
        deployClearSelection = t("Clear", "清空")
        deploySelectedFormat = t("%d selected", "已选择 %d 个")
        deployButtonFormat = t("Deploy %d game(s) to phone", "一键部署（%d 个游戏）")
        deployNoSelection = t("Select at least one game to deploy.", "请至少勾选一个游戏再部署。")
        deployNoGames = t("Your library is empty. Import a game first.", "游戏库还是空的，请先导入游戏。")
        advancedBuildTitle = t("Advanced build settings", "高级构建设置")
        advancedBuildBody = t(
            "Applied to the next build. The defaults keep the current behaviour; changing an option invalidates the build cache for the affected games. The same options are part of the Windows launcher's build-cache key.",
            "应用于下一次构建。默认值保持现有行为；改动选项会让受影响游戏的构建缓存失效。这些选项也是 Windows 启动器构建缓存 key 的一部分。"
        )
        advancedBuildOptLevel = t("Optimization level (default O2)", "优化级别（默认 O2）")
        advancedBuildOptLevelHint = t(
            "O1 / O2 / O3 favor speed as the number grows (slower builds, usually larger packs); Oz favors the smallest pack (usually slower than O2/O3). Measure on device.",
            "O1/O2/O3：数字越大越偏向性能（构建更慢、包通常更大）；Oz：优先包体最小（通常慢于 O2/O3）。请按真机实测选择。"
        )
        advancedBuildOptLevelO1 = t("O1 · Fast build", "O1 · 快速构建")
        advancedBuildOptLevelO2 = t("O2 · Recommended (default)", "O2 · 推荐（默认）")
        advancedBuildOptLevelO3 = t("O3 · Speed first", "O3 · 性能优先")
        advancedBuildOptLevelOz = t("Oz · Size first", "Oz · 体积优先")
        advancedBuildLto = t("Link-time optimization (LTO, default off)", "链接时优化 LTO（默认关）")
        advancedBuildLtoHint = t(
            "Enables -flto: the build/link takes longer; performance may improve slightly.",
            "启用 -flto：构建/链接时间更长，性能可能略有提升。"
        )
        advancedBuildFastMath = t("Fast-math (default off)", "fast-math（默认关）")
        advancedBuildFastMathHint = t(
            "Changes guest floating-point results; use for measurement/experiments only. The shipped default build does not enable it.",
            "会改变 guest 浮点结果，仅用于测量/实验；默认发布构建不会开启。"
        )
        advancedBuildSummaryFormat = t("Current: %@. Applied to the next build (build-cache key included).", "当前：%@。应用于下一次构建（已计入构建缓存 key）。")
        advancedBuildReset = t("Reset to defaults", "恢复默认值")
        deployDeviceTitle = t("Target device", "目标设备")
        deployDeviceNone = t("No iPhone/iPad detected. Connect it, unlock it and tap Trust.", "未检测到 iPhone/iPad。请连接、解锁并点按信任。")
        deployDetectDevice = t("Detect device", "检测设备")
        deployStepsTitle = t("Deploy progress", "部署进度")
        deployStepCheckDevice = t("Check device & Apple ID", "检查设备与 Apple ID")
        deployStepCompileFormat = t("Compile GamePacks (%d)", "编译 GamePack（%d 个）")
        deployStepCompose = t("Compose one ROM-free IPA", "组装无 ROM IPA")
        deployStepVerifyIPA = t("Verify IPA (packs + GameCatalog)", "校验 IPA（包 + GameCatalog）")
        deployStepInstall = t("Sign & install", "签名并安装")
        deployStepPush = t("Push game data", "推送游戏数据")
        deployStepDone = t("Done", "完成")
        deployRunningForFormat = t("Deploying %d game(s)...", "正在部署 %d 个游戏...")
        deployDoneTitle = t("Ready to play", "可以开始游玩")
        deployDoneMessage = t("可以打开手机 App 游玩", "可以打开手机 App 游玩")
        deployFailedTitle = t("Deploy failed", "部署失败")
        deployRetry = t("Retry deploy", "重试部署")
        refreshSigning = t("Refresh signing", "续签")
        refreshSigningHint = t(
            "Re-signs the last deployed or exported IPA in place (renews the 7-day free Apple ID signature). It does not add games or update GamePacks — use Deploy for that. Disabled until an IPA exists.",
            "对最近一次部署或导出的 IPA 原地重签并覆盖安装（续上免费 Apple ID 的 7 天签名）。不会新增游戏或更新 GamePack（需要时请点“部署”）。没有可用 IPA 时不可用。"
        )
        refreshSigningRunning = t("Re-signing the last IPA...", "正在重签最近的 IPA...")
        refreshSigningDone = t("Signature renewed and installed — app data kept.", "签名已续期并完成安装，数据保留。")
        refreshSigningNoIpa = t("No IPA to re-sign yet. Press Deploy once (or export a ready-to-sign package) first.", "暂无可续签的 IPA：请先部署一次，或导出“可自签安装包”。")
        refreshSigningNeedsDeploy = t(
            "The last signed shell app is missing, so entitlements cannot be reused. Run Deploy once and retry.",
            "上次签名用的 shell App 已不存在，无法复用签名权限。请先部署一次再重试。"
        )
        refreshSigningFailedFormat = t("Refresh signing failed: %@", "续签失败：%@")
        deployLogTitle = t("Deploy log", "部署日志")
        deployNoteROMFree = t(
            "Only AOT code goes into the signed app: the IPA is verified to contain the real GamePacks and a schema-2 GameCatalog, and no ROM/game data.",
            "签名 App 里只有 AOT 代码：IPA 会校验包含真实 GamePack 和 schema-2 GameCatalog，且不包含任何 ROM/游戏数据。"
        )
        deployInstalledBundle = t("Installed app", "已安装 App")
        deployNotInstalledBundle = t("Not installed yet", "尚未安装")
        deployEligible = t("Ready to deploy", "可部署")
        deployNeedsBuild = t("Will be compiled during deploy", "部署时会自动编译")
        deployPushedFormat = t("%d game(s) pushed", "已推送 %d 个游戏")
        deployIPAVerifiedFormat = t("%d pack(s), schema-2 catalogue, no ROM", "%d 个包，schema-2 目录，无 ROM")
        deployCompileProgressFormat = t("Compiling %d/%d", "正在编译 %d/%d")
        deployInstallProgressFormat = t("Installing... %@", "正在安装... %@")

        settingsSubtitle = t("Language, Apple ID signing, device, logs and about", "语言、Apple ID 签名、设备、日志与关于")
        languageTitle = t("Language", "语言")
        languageHint = t(
            "Follows the macOS UI language by default: Simplified Chinese uses the Chinese interface, every other language uses English.",
            "默认跟随 macOS 系统语言：简体中文使用中文界面，其他语言使用英文。"
        )
        languageSystem = t("System", "跟随系统")
        languageEnglish = t("English", "English")
        languageChinese = t("简体中文", "简体中文")
        languageAppliesHint = t("The interface switches immediately.", "界面会立即切换。")
        languageDetectedFormat = t("System language: %@", "系统语言：%@")
        signingTitle = t("Apple ID & Xcode signing", "Apple ID 与 Xcode 签名")
        signingStatusReady = t("Signing ready", "签名已就绪")
        signingStatusMissing = t("Sign in to Xcode", "请登录 Xcode")
        signingXcodeFormat = t("Xcode %@", "Xcode %@")
        signingAssetsFormat = t("%d certificate(s) / %d profile(s)", "%d 个证书 / %d 个描述文件")
        signingTeamFormat = t("Detected Team ID: %@", "检测到的 Team ID：%@")
        signingTeamMissing = t("No Team ID detected yet", "尚未检测到 Team ID")
        signingOpenXcode = t("Open Xcode Accounts...", "打开 Xcode 账户设置...")
        signingExplanation = t(
            "The launcher never asks for your Apple ID or password. Sign in once in Xcode > Settings > Accounts; the launcher detects the Team ID and Xcode manages the certificate and profile.",
            "启动器不会索取你的 Apple ID 或密码。只需在 Xcode > 设置 > 账户中登录一次；启动器会自动检测 Team ID，证书与描述文件由 Xcode 管理。"
        )
        signingRefresh = t("Check again", "重新检查")
        deviceTitle = t("Device", "设备")
        deviceNone = t("No device detected. Connect the iPhone/iPad, unlock it and tap Trust.", "未检测到设备。请连接 iPhone/iPad，解锁并点按信任。")
        deviceRefresh = t("Detect again", "重新检测")
        deviceBundleID = t("Installed app ID", "已安装 App ID")
        deviceBundleIDNone = t("No app installed yet", "尚未安装 App")
        logsTitle = t("Logs", "日志")
        logsNoLines = t("No log lines yet.", "暂无日志。")
        logsExport = t("Export log", "导出日志")
        logsClear = t("Clear log", "清空日志")
        logsExportedFormat = t("Exported to %@", "已导出到 %@")
        logsRawNote = t("Logs are raw engineering output and are not translated.", "日志是原始工程输出，不做翻译。")
        aboutTitle = t("About", "关于")
        aboutBodyFormat = t(
            "3ds2apple macOS launcher %@ - Apache-2.0. The launcher orchestrates the local AOT build, Xcode signing and the device bridge. It never bundles Impactor, ROMs or game data.",
            "3ds2apple macOS 启动器 %@ - Apache-2.0。启动器负责调度本机 AOT 构建、Xcode 签名与设备桥。它不捆绑 Impactor、ROM 或游戏数据。"
        )
        aboutLicense = t("License: Apache-2.0. No ROMs, keys or game data are included.", "许可证：Apache-2.0。不包含 ROM、密钥或游戏数据。")
        aboutIconCaption = t("Same icon as the iPhone/iPad shell app", "与 iPhone/iPad 外壳 App 使用同一图标")
        aboutVersionFormat = t("Version %@ (%@)", "版本 %@ (%@)")

        // Launcher self-update (0.4.1 A)
        updateTitle = t("Launcher updates", "启动器更新")
        updateBody = t(
            "Checks the public GitHub releases for a newer launcher. A verified package is downloaded into the launcher data folder; the running app is replaced only after it quits, and the previous version is kept for rollback. Offline or rate-limited checks never block the launcher.",
            "检查 GitHub 公开 Release 是否有更新启动器。校验通过的安装包会下载到启动器数据目录；只有在启动器退出后才会替换正在运行的 App，并保留旧版本用于回滚。离线或限流时不会阻塞启动器。"
        )
        updateCurrentFormat = t("Current version: %@", "当前版本：%@")
        updateChannel = t("Channel", "更新通道")
        updateChannelStable = t("Stable", "稳定版")
        updateChannelPrerelease = t("Pre-release", "预发布版")
        updateChannelHint = t("The pre-release channel also offers release candidates.", "预发布通道也会提供候选版本（RC）。")
        updateCheck = t("Check for updates", "检查更新")
        updateDownload = t("Download update", "下载更新")
        updateInstall = t("Restart & install", "重启并安装")
        updateSkip = t("Skip this version", "跳过此版本")
        updateUnskip = t("Do not skip", "不再跳过")
        updateRollbackFormat = t("Roll back to %@", "回滚到 %@")
        updateManual = t("Download from the releases page", "打开发布页面手动下载")
        updateNeverChecked = t("Not checked yet.", "尚未检查。")
        updateLastCheckedFormat = t("Last checked: %@", "上次检查：%@")
        updateUpToDate = t("You are up to date.", "已是最新版本。")
        updateAvailableFormat = t("Version %@ is available.", "有新版本 %@ 可用。")
        updateAvailableSkippedFormat = t("Version %@ is available (previously skipped).", "有新版本 %@ 可用（此前已跳过）。")
        updateUnavailableFormat = t("Could not check for updates: %@", "无法检查更新：%@")
        updateRateLimited = t("GitHub rate limit reached. Try again later; the launcher keeps working normally.", "已触发 GitHub 接口限流。请稍后再试；启动器可正常使用。")
        updateOffline = t("No network connection. The launcher keeps working normally.", "网络不可用。启动器可正常使用。")
        updateSkippedFormat = t("Version %@ is skipped.", "已跳过版本 %@。")
        updateVerifiedFormat = t("Version %@ downloaded and verified.", "版本 %@ 已下载并通过校验。")
        updateVerificationFormat = t("SHA-256: %@", "SHA-256：%@")
        updateVerifyFailed = t("The download failed verification and was deleted. Nothing was installed.", "下载未通过校验，已删除，未安装任何内容。")
        updateReadyFormat = t("Version %@ is ready. Restart the launcher to finish the update.", "版本 %@ 已就绪。重启启动器即可完成更新。")
        updatePreparing = t("Preparing the update helper…", "正在准备更新助手…")
        updateLaunchFailed = t("The update helper could not be started. Nothing was changed.", "无法启动更新助手，未做任何更改。")
        updateRestartHint = t("The launcher closes and reopens automatically to finish the update.", "启动器将自动关闭并重新打开以完成更新。")
        diagnosticsChecksFormat = t("%d/%d checks passed", "%d/%d 项检查通过")
        diagnosticsToolchainTitle = t("Toolchain", "工具链")

        taskQueued = t("Queued", "排队中")
        taskRunning = t("Running", "进行中")
        taskSucceeded = t("Succeeded", "成功")
        taskFailed = t("Failed", "失败")
        taskCancelled = t("Cancelled", "已取消")
    }

    // MARK: - Formatting helpers

    func gamesCount(_ count: Int) -> String {
        String(format: libraryCountFormat, count)
    }

    func refreshSigningFailed(_ message: String) -> String {
        String(format: refreshSigningFailedFormat, message)
    }

    func deploySelected(_ count: Int) -> String {
        String(format: deploySelectedFormat, count)
    }

    func deployButton(_ count: Int) -> String {
        String(format: deployButtonFormat, count)
    }

    func deployCompileStep(_ count: Int) -> String {
        String(format: deployStepCompileFormat, count)
    }

    func deployRunningFor(_ count: Int) -> String {
        String(format: deployRunningForFormat, count)
    }

    func deployPushed(_ count: Int) -> String {
        String(format: deployPushedFormat, count)
    }

    func deployIPAVerified(_ packs: Int) -> String {
        String(format: deployIPAVerifiedFormat, packs)
    }

    func deployCompileProgress(_ done: Int, _ total: Int) -> String {
        String(format: deployCompileProgressFormat, done, total)
    }

    func deployInstallProgress(_ line: String) -> String {
        String(format: deployInstallProgressFormat, line)
    }

    func signingAssets(_ certificates: Int, _ profiles: Int) -> String {
        String(format: signingAssetsFormat, certificates, profiles)
    }

    func signingTeam(_ team: String) -> String {
        String(format: signingTeamFormat, team)
    }

    func signingXcode(_ version: String) -> String {
        String(format: signingXcodeFormat, version)
    }

    func languageDetected(_ label: String) -> String {
        String(format: languageDetectedFormat, label)
    }

    func logsExported(_ path: String) -> String {
        String(format: logsExportedFormat, path)
    }

    /// Display-only label for one AOT optimization value (the build still receives the raw value).
    func advancedBuildOptLevelLabel(_ level: String) -> String {
        switch level {
        case "O1": return advancedBuildOptLevelO1
        case "O2": return advancedBuildOptLevelO2
        case "O3": return advancedBuildOptLevelO3
        case "Oz": return advancedBuildOptLevelOz
        default: return level
        }
    }

    func aboutBody(_ version: String) -> String {
        String(format: aboutBodyFormat, version)
    }

    func skinOverwriteBody(_ fileName: String) -> String {
        String(format: skinOverwriteBodyFormat, fileName)
    }

    func deployAssetsOverwriteBody(_ skins: Int, _ hasFont: Bool) -> String {
        _ = hasFont
        return String(format: deployAssetsOverwriteBodyFormat, skins)
    }

    func cheatImportedBody(_ cheats: Int, _ lines: Int) -> String {
        String(format: cheatImportedBodyFormat, cheats, lines)
    }

    func deployCheatOverwriteBody(_ games: Int) -> String {
        String(format: deployCheatOverwriteBodyFormat, games)
    }

    func aboutVersion(_ version: String, _ build: String) -> String {
        String(format: aboutVersionFormat, version, build)
    }

    func diagnosticsChecks(_ ok: Int, _ total: Int) -> String {
        String(format: diagnosticsChecksFormat, ok, total)
    }

    /// "Publisher: Nintendo" line on a Library card.
    func publisher(_ value: String) -> String {
        String(format: publisherFormat, value)
    }

    // MARK: - Portable .32a build packages

    func buildPackageExported(_ path: String) -> String {
        String(format: buildPackageExportedFormat, path)
    }

    func buildPackageImported(_ name: String, _ packageDir: String) -> String {
        String(format: buildPackageImportedFormat, name, packageDir)
    }

    func buildPackageExportFailed(_ message: String) -> String {
        String(format: buildPackageExportFailedFormat, message)
    }

    func buildPackageImportFailed(_ message: String) -> String {
        String(format: buildPackageImportFailedFormat, message)
    }

    func buildPackageConflict(_ message: String) -> String {
        String(format: buildPackageConflictFormat, message)
    }

    func ipaExported(_ path: String) -> String {
        String(format: ipaExportedFormat, path)
    }

    func ipaExportedWithPayload(_ path: String) -> String {
        String(format: ipaExportedWithPayloadFormat, path)
    }

    func ipaSizeConfirmBody(_ bytes: String) -> String {
        String(format: ipaSizeConfirmBodyFormat, bytes)
    }

    func ipaExportFailed(_ message: String) -> String {
        String(format: ipaExportFailedFormat, message)
    }

    func advancedBuildSummary(_ describe: String) -> String {
        String(format: advancedBuildSummaryFormat, describe)
    }

    /// "Export <game name>" title of the single Library export dialog.
    func exportTitle(_ name: String) -> String {
        String(format: exportTitleFormat, name)
    }

    /// Compile hardware line: cores + RAM + 3dsrecomp's automatic parallelism.
    func hardwareLine(_ profile: HardwareProfile) -> String {
        String(format: hardwareLineFormat, profile.logicalCores, profile.totalMemoryGBText, profile.compileJobs)
    }

    /// Detail shown on the compile step while the batch build runs.
    func deployCompileHardware(_ profile: HardwareProfile) -> String {
        hardwareLine(profile)
    }

    /// Localized description of the resolved portable data-root kind.
    func dataRootKind(_ kind: DataRootKind) -> String {
        switch kind {
        case .portable: return dataRootPortable
        case .applicationSupport: return dataRootFallback
        case .explicit: return dataRootExplicit
        case .tempFallback: return dataRootTemporary
        }
    }

    func dataRootMigration(_ files: Int) -> String {
        String(format: dataRootMigrationFormat, files)
    }

    // MARK: - Enum labels

    func phase(_ phase: GamePhase) -> String {
        switch phase {
        case .queued: return phaseQueued
        case .building: return phaseBuilding
        case .built: return phaseBuilt
        case .pushed: return phaseOnDevice
        case .failed: return phaseFailed
        }
    }

    func taskState(_ state: TaskState) -> String {
        switch state {
        case .queued: return taskQueued
        case .running: return taskRunning
        case .succeeded: return taskSucceeded
        case .failed: return taskFailed
        case .cancelled: return taskCancelled
        }
    }

    /// Language picker row title.
    func languageTitle(_ language: LauncherLanguage) -> String {
        switch language {
        case .system: return languageSystem
        case .english: return languageEnglish
        case .chinese: return languageChinese
        }
    }

    /// Language picker row detail.
    func languageDetail(_ language: LauncherLanguage) -> String {
        switch language {
        case .system:
            return self.language == .chinese
                ? "使用 macOS 系统语言（当前解析为中文）"
                : "Use the macOS system language (currently English)"
        case .english:
            return self.language == .chinese ? "始终使用英文界面" : "Always use the English interface"
        case .chinese:
            return self.language == .chinese ? "始终使用简体中文界面" : "Always use the Simplified Chinese interface"
        }
    }

    // MARK: - Launcher self-update helpers

    func updateChannelLabel(_ channel: LauncherUpdateChannel) -> String {
        channel == .prerelease ? updateChannelPrerelease : updateChannelStable
    }

    /// One-line coverage summary for the texture pack menu/card.
    func texturePackCoverageSummary(_ coverage: TexturePackCoverage) -> String {
        let health: String
        switch coverage.health {
        case "healthy": health = texturePackCoverageHealthy
        case "warning": health = texturePackCoverageWarning
        default: health = texturePackCoverageError
        }
        if coverage.runtime {
            return String(format: texturePackCoverageLineRuntime, health, coverage.coveragePercent, coverage.matched, coverage.lookups, coverage.pictures)
        }
        return String(format: texturePackCoverageLinePack, health, coverage.pictures)
    }

    /// Multi-line coverage breakdown for the details alert.
    func texturePackCoverageDetails(_ coverage: TexturePackCoverage) -> String {
        let health: String
        switch coverage.health {
        case "healthy": health = texturePackCoverageHealthy
        case "warning": health = texturePackCoverageWarning
        default: health = texturePackCoverageError
        }
        var lines = [
            String(format: texturePackCoverageLinePack, health, coverage.pictures),
            String(format: texturePackCoverageDetailPictures, coverage.pictures, coverage.duplicateFiles, coverage.flippedPictures),
        ]
        if coverage.runtime {
            lines.append(String(format: texturePackCoverageDetailRuntime, coverage.matched, coverage.lookups, coverage.coveragePercent))
            lines.append(String(format: texturePackCoverageDetailMisses, coverage.missedShape, coverage.missedFormat,
                                coverage.missedHdA4FontAtlas, coverage.missedTooBig, coverage.missedNoPicture))
        }
        if coverage.otherFormatFiles > 0 || coverage.oversizePictures > 0 || coverage.mappedMissingFiles > 0 {
            lines.append(String(format: texturePackCoverageDetailPackIssues,
                                coverage.otherFormatFiles, coverage.oversizePictures, coverage.mappedMissingFiles))
        }
        for issue in coverage.issues where issue != "duplicate-hash" && issue != "other-format"
            && issue != "oversize" && issue != "mapping-missing" && issue != "no-pack-json" {
            lines.append("· " + issue)
        }
        return lines.joined(separator: "\n")
    }

    func updateAotStatus(_ update: UpdatePackageInfo) -> String {
        if update.aotBuiltAt == nil {
            return updateAotPending
        }
        let short = String((update.aotPackSha256 ?? "").prefix(12))
        return String(format: updateAotBuiltFormat, short.isEmpty ? "?" : short)
    }

    func updateLastChecked(_ date: Date?) -> String {
        guard let date else { return updateNeverChecked }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return String(format: updateLastCheckedFormat, formatter.string(from: date))
    }

    func dlcStatus(_ fileName: String, _ version: UInt32, _ contentCount: Int) -> String {
        String(format: dlcStatusFormat, fileName, version, contentCount)
    }

    func updateRollback(_ version: String) -> String {
        String(format: updateRollbackFormat, version)
    }

    func updateCurrent(_ version: String) -> String {
        String(format: updateCurrentFormat, version)
    }

    func updateAvailable(_ version: String, skipped: Bool) -> String {
        String(format: skipped ? updateAvailableSkippedFormat : updateAvailableFormat, version)
    }

    func updateUnavailable(_ detail: String) -> String {
        String(format: updateUnavailableFormat, detail)
    }

    func updateSkipped(_ version: String) -> String {
        String(format: updateSkippedFormat, version)
    }

    func updateVerified(_ version: String) -> String {
        String(format: updateVerifiedFormat, version)
    }

    func updateReady(_ version: String) -> String {
        String(format: updateReadyFormat, version)
    }

    // MARK: - Self-check helper

    /// All localized String fields (used by the headless self-check to prove both
    /// tables are complete). Enum fields such as language are skipped.
    func localizedStringFields() -> [(String, String)] {
        var fields: [(String, String)] = []
        for child in Mirror(reflecting: self).children {
            guard let label = child.label, let value = child.value as? String else { continue }
            fields.append((label, value))
        }
        return fields
    }
}
