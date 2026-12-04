//
//  Screens.swift
//  3ds2apple macOS launcher
//
//  The two top-level sections from launcher/macos/README.md:
//
//    Library  import/add/list/remove only; SMDH name/publisher/cover are
//             read-only (no name input); no build/install/push buttons.
//    Deploy   select one or several library games -> one-click batch deploy:
//             compile -> compose one ROM-free IPA -> verify -> install -> push
//             -> verify -> Done. Per-step state and logs live on this page.
//
//  Import is a single Library button that opens the file picker and imports the
//  chosen ROM directly (no import sheet). Everything is pure SwiftUI so the
//  offscreen snapshot renderer can draw it on the headless build VM.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Formatting helpers

func humanBytes(_ bytes: Int64?) -> String {
    guard let bytes else { return "-" }
    return FileProbe.formatBytes(bytes)
}

// MARK: - Library

struct LibraryScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: LauncherSettings
    let strings: LauncherStrings

    private let columns = [GridItem(.adaptive(minimum: 330), spacing: 14)]

    var body: some View {
        ScreenContainer {
            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
            }
            header
            if model.buildPackageStatus != nil || model.pendingImportReplacePath != nil {
                buildPackageStatusView()
            }
            if model.games.isEmpty {
                emptyLibrary
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(model.games) { game in
                        GameCard(game: game, model: model, settings: settings, strings: strings)
                    }
                }
            }
        }
        .sheet(isPresented: $model.exportPresented) {
            LibraryExportSheet(model: model, strings: strings)
        }
    }

    /// The whole import area is exactly one button: one picker accepts decrypted
    /// ROMs (multi-select) and .32a build packages; the extension decides the path.
    /// No path field, name override, explanatory card or readiness panel here.
    private var header: some View {
        HStack(spacing: 10) {
            Text(strings.gamesCount(model.games.count))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LauncherTheme.mutedText)
            Spacer()
            Button {
                chooseImport()
            } label: {
                Label(strings.importButton, systemImage: "plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.isBusy)
        }
    }

    private var emptyLibrary: some View {
        EmptyStateView(
            symbol: "square.grid.2x2",
            title: strings.emptyLibraryTitle,
            message: ""
        )
    }

    /// .32a export/import result: the output path on success or the exact error;
    /// an import conflict offers the explicit replace action.
    private func buildPackageStatusView() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let status = model.buildPackageStatus {
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundStyle(model.buildPackageWarning ? LauncherTheme.danger : LauncherTheme.accentDeep)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.pendingImportReplacePath != nil {
                Button {
                    Task { await model.confirmReplaceBuildPackage() }
                } label: {
                    Text(strings.buildPackageReplace)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isBusy)
            }
        }
        .launcherCard()
    }

    /// One Library Import picker: decrypted ROMs (.3ds/.cci/.ncch/.cxi, multi-select)
    /// and portable .32a build packages. The view-model dispatches by extension.
    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        var types: [UTType] = ["3ds", "cci", "ncch", "cxi", "cia"].compactMap { UTType(filenameExtension: $0) }
        if let packageType = UTType(filenameExtension: "32a") {
            types.append(packageType)
        } else {
            // Unknown extension on this macOS: keep the picker usable for .32a files.
            types.append(.data)
        }
        panel.allowedContentTypes = types
        panel.message = strings.importPickerTitle
        panel.prompt = strings.choose
        if panel.runModal() == .OK {
            let paths = panel.urls.map { $0.path }
            Task { await model.importSelection(at: paths) }
        }
    }


}

/// Library "Export" dialog: one action, choose the format and the destination.
/// Both formats warn that the output contains the user's own game data, stays
/// local and is never uploaded; the IPA is unsigned and must be self-signed.
private struct LibraryExportSheet: View {
    @ObservedObject var model: AppModel
    let strings: LauncherStrings

    private var isIpa: Bool { model.exportFormat == .ipa }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(strings.exportTitle(model.exportTargetTitle))
                .font(LauncherTheme.rounded(17, weight: .bold))
            Picker("", selection: Binding(
                get: { model.exportFormat },
                set: { model.setExportFormat($0) }
            )) {
                Text(strings.exportFormatBuildPackage).tag(LaunchExportFormat.buildPackage)
                Text(strings.exportFormatIpa).tag(LaunchExportFormat.ipa)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 4) {
                Text(isIpa ? strings.exportDestinationIpa : strings.exportDestinationBuildPackage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LauncherTheme.mutedText)
                HStack(spacing: 8) {
                    Text(model.exportDestination)
                        .font(LauncherTheme.mono(10.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button(strings.exportBrowse) {
                        model.chooseExportDestination()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(model.isBusy)
                }
            }
            Text(isIpa ? strings.exportWarningsIpa : strings.exportWarningsBuildPackage)
                .font(.system(size: 11))
                .foregroundStyle(LauncherTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(strings.exportCancel) {
                    model.cancelExport()
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isBusy)
                Button(strings.exportConfirm) {
                    Task { await model.confirmExport() }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.isBusy || model.exportDestination.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 520, maxWidth: 620)
    }
}

private struct GameCard: View {
    let game: GameEntry
    @ObservedObject var model: AppModel
    @ObservedObject var settings: LauncherSettings
    let strings: LauncherStrings

    @State private var showingRemove = false

    private var isInLibrary: Bool {
        model.isInInstalledLibrary(game.titleID)
    }

    /// The ROM's own SMDH name for the current UI language. There is no editable
    /// name input any more: the pack CLI is the only source of game names.
    private var localizedName: String {
        GameNames.resolve(
            displayNames: game.displayNames,
            displayName: game.displayName,
            uiLanguageTag: strings.language.localeIdentifier
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                GameArtwork(game: game, language: strings.language, size: 50)
                VStack(alignment: .leading, spacing: 3) {
                    Text(localizedName)
                        .font(LauncherTheme.rounded(14, weight: .semibold))
                        .lineLimit(1)
                    Text(game.productCode.isEmpty ? game.titleID : game.productCode)
                        .font(LauncherTheme.mono(10.5, weight: .medium))
                        .foregroundStyle(LauncherTheme.accentDeep)
                    if !game.publisher.isEmpty {
                        Text(strings.publisher(game.publisher))
                            .font(.system(size: 10))
                            .foregroundStyle(LauncherTheme.mutedText)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        GamePhaseBadge(phase: game.phase, strings: strings)
                        if isInLibrary {
                            Badge(text: strings.inLibraryBadge, tone: .success, symbol: "checkmark.seal.fill")
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 16) {
                metric(strings.romSizeLabel, humanBytes(game.romBytes))
                metric(strings.packSizeLabel, humanBytes(game.packBytes))
                metric(strings.statusLabel, game.romDataPath == nil ? strings.noDataStaged : strings.dataStaged)
            }
            // Positive-only status lines (0.5.1): base/update version, loaded texture pack and
            // the DLC count are shown only when they exist; no "none" placeholders.
            if let version = game.displayedVersionText {
                Text(game.update == nil
                    ? String(format: strings.versionFormat, version)
                    : String(format: strings.updateVersionFormat, version))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LauncherTheme.accentDeep)
                    .lineLimit(1)
            }
            if let texture = game.texturePack {
                Text(String(format: strings.texturePackStatusFormat, texture.name, texture.pngFiles, FileProbe.formatBytes(texture.bytes)))
                    .font(.system(size: 10.5))
                    .foregroundStyle(LauncherTheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !game.dlc.isEmpty {
                Text(String(format: strings.dlcCountFormat, game.dlc.count))
                    .font(.system(size: 10.5))
                    .foregroundStyle(LauncherTheme.mutedText)
            }
            if let error = game.lastError {
                Text(strings.lastErrorLabel + ": " + error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LauncherTheme.danger)
                    .lineLimit(2)
            }
            if game.isOnDevice {
                Text(strings.howToPlayStep4)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LauncherTheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !game.packIsReal {
                Text(strings.buildPackageNeedsPack)
                    .font(.system(size: 10))
                    .foregroundStyle(LauncherTheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Text-only actions keep the row inside the minimum card width; the single
            // Export button opens a format/location dialog, Remove is destructive red.
            HStack(spacing: 8) {
                Button {
                    Task {
                        await model.refreshLibrary()
                    }
                } label: {
                    Text(strings.refresh)
                        .lineLimit(1)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isBusy)
                Button {
                    model.openExport(for: game)
                } label: {
                    Text(strings.exportButton)
                        .lineLimit(1)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isBusy || !game.packIsReal)
                .help(game.packIsReal ? strings.exportButton : strings.buildPackageNeedsPack)
                // Texture/update/DLC actions moved to the card's right-click menu (0.5.1).
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    showingRemove = true
                } label: {
                    Text(strings.remove)
                        .lineLimit(1)
                        .foregroundStyle(LauncherTheme.danger)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isBusy)
            }
        }
        .launcherCard()
        // 0.5.1: same right-click entry as the Windows/Linux launcher. Update and DLC use
        // one availability rule (both replace-capable, disabled only while busy).
        .contextMenu {
            Button(strings.texturePackImport) { chooseTexturePackCombined() }
            if game.texturePack != nil {
                Button(strings.texturePackRemove) { model.removeTexturePack(titleID: game.titleID) }
            }
            if game.texturePack?.coverage != nil {
                Button(strings.texturePackCoverageMenu) { showTextureCoverageDetails() }
            }
            if game.texturePack != nil || game.isOnDevice {
                Button(strings.texturePackRepush) {
                    Task { await model.repushTexturePack(titleID: game.titleID) }
                }
            }
            Divider()
            Button(game.update == nil ? strings.updateImport : strings.updateReplace) { chooseUpdate() }
            if game.update != nil {
                Button(strings.updateBuild) {
                    Task { await model.buildUpdate(titleID: game.titleID) }
                }
                Button(strings.updateRemove) { model.removeUpdate(titleID: game.titleID) }
            }
            Divider()
            Button(game.dlc.isEmpty ? strings.dlcImport : strings.dlcReplace) { chooseDlc() }
            if !game.dlc.isEmpty {
                Button(strings.dlcRemove) { model.removeDlc(titleID: game.titleID) }
            }
            Divider()
            Button(strings.cheatImport) { chooseCheat() }
            if game.cheat != nil {
                Button(strings.cheatRemove) { model.removeCheats(titleID: game.titleID) }
            }
            Divider()
            Button(strings.skinImport) { chooseSkin() }
            if !model.pendingSkins.isEmpty {
                Button(strings.skinRemove) { model.removePendingSkin() }
            }
            Button(strings.fontImport) { chooseFont() }
            if model.localFont != nil {
                Button(strings.fontRemove) { model.removeFont() }
            }
        }
        .alert(strings.removeConfirmTitle, isPresented: $showingRemove) {
            Button(strings.cancel, role: .cancel) {}
            Button(strings.removeConfirmAction, role: .destructive) {
                model.removeGame(titleID: game.titleID)
            }
        } message: {
            Text(strings.removeConfirmMessage)
        }
    }

    private func metric(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(key)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(LauncherTheme.mutedText)
            Text(value)
                .font(LauncherTheme.mono(10.5, weight: .medium))
        }
    }

    /// Compact texture actions in one NSAlert (import folder/zip, remove, re-push).
    private func texturePackMenu() {
        let alert = NSAlert()
        alert.messageText = strings.texturePackMenu
        alert.informativeText = game.texturePack.map {
            String(format: strings.texturePackStatusFormat, $0.name, $0.pngFiles, FileProbe.formatBytes($0.bytes))
                + ($0.coverage.map { "\n" + strings.texturePackCoverageSummary($0) } ?? "")
        } ?? strings.texturePackNone
        alert.addButton(withTitle: strings.texturePackImportFolder)
        alert.addButton(withTitle: strings.texturePackImportZip)
        var actions: [() -> Void] = [
            { chooseTexturePack(zip: false) },
            { chooseTexturePack(zip: true) },
        ]
        if let coverage = game.texturePack?.coverage {
            alert.addButton(withTitle: strings.texturePackCoverageMenu)
            actions.append {
                let details = NSAlert()
                details.messageText = strings.texturePackCoverageDetailsTitle
                details.informativeText = strings.texturePackCoverageDetails(coverage)
                details.addButton(withTitle: strings.cancel)
                _ = details.runModal()
            }
        }
        if game.texturePack != nil {
            alert.addButton(withTitle: strings.texturePackRemove)
            actions.append { model.removeTexturePack(titleID: game.titleID) }
        }
        if game.texturePack != nil || game.isOnDevice {
            alert.addButton(withTitle: strings.texturePackRepush)
            actions.append { Task { await model.repushTexturePack(titleID: game.titleID) } }
        }
        alert.addButton(withTitle: strings.cancel)
        let response = alert.runModal()
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if index >= 0 && index < actions.count {
            actions[index]()
        }
    }

    /// Compact update actions: import a decrypted update .cia or remove the association.
    private func updateMenu() {
        let alert = NSAlert()
        alert.messageText = strings.updateMenu
        alert.informativeText = game.update.map {
            String(format: strings.updateStatusFormat, $0.updateTitleID, $0.version, FileProbe.formatBytes($0.bytes))
                + "\n" + strings.updateAotStatus($0)
        } ?? strings.updateNone
        var actions: [() -> Void] = []
        alert.addButton(withTitle: strings.updateImport)
        actions.append { chooseUpdate() }
        if game.update != nil {
            alert.addButton(withTitle: strings.updateBuild)
            actions.append { Task { await model.buildUpdate(titleID: game.titleID) } }
            alert.addButton(withTitle: strings.updateRemove)
            actions.append { model.removeUpdate(titleID: game.titleID) }
        }
        alert.addButton(withTitle: strings.cancel)
        let response = alert.runModal()
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if index >= 0 && index < actions.count {
            actions[index]()
        }
    }

    /// One texture entry point (0.5.1): the panel accepts a folder or a .zip. The selection is
    /// validated before it replaces the current pack, so a bad choice shows a banner error and
    /// keeps the previous pack + its right-click Remove item.
    private func chooseTexturePackCombined() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = strings.texturePackImport
        if panel.runModal() == .OK, let url = panel.urls.first {
            Task { await model.importTexturePack(titleID: game.titleID, sourcePath: url.path) }
        }
    }

    private func showTextureCoverageDetails() {
        guard let coverage = game.texturePack?.coverage else { return }
        let details = NSAlert()
        details.messageText = strings.texturePackCoverageDetailsTitle
        details.informativeText = strings.texturePackCoverageDetails(coverage)
        details.addButton(withTitle: strings.cancel)
        _ = details.runModal()
    }

    private func chooseUpdate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = strings.updateImport
        panel.allowedContentTypes = [UTType(filenameExtension: "cia") ?? .data]
        if panel.runModal() == .OK, let url = panel.urls.first {
            Task { await model.importUpdate(titleID: game.titleID, sourcePath: url.path) }
        }
    }

    /// Compact DLC actions: import a decrypted DLC .cia or remove the game's DLC.
    private func dlcMenu() {
        let alert = NSAlert()
        alert.messageText = strings.dlcMenu
        alert.informativeText = game.dlc.first.map {
            strings.dlcStatus($0.fileName, $0.version, $0.contentCount)
        } ?? strings.dlcNone
        var actions: [() -> Void] = []
        alert.addButton(withTitle: strings.dlcImport)
        actions.append { chooseDlc() }
        if !game.dlc.isEmpty {
            alert.addButton(withTitle: strings.dlcRemove)
            actions.append { model.removeDlc(titleID: game.titleID) }
        }
        alert.addButton(withTitle: strings.cancel)
        let response = alert.runModal()
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if index >= 0 && index < actions.count {
            actions[index]()
        }
    }

    /// Import a .manicskin/.deltaskin into the app's Skin Imports inbox (next deploy).
    private func chooseSkin() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = strings.skinImportTitle
        panel.allowedContentTypes = [UTType(filenameExtension: "manicskin") ?? .data, UTType(filenameExtension: "deltaskin") ?? .data]
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        if !model.pendingSkins.isEmpty {
            let alert = NSAlert()
            alert.messageText = strings.skinOverwriteTitle
            alert.informativeText = strings.skinOverwriteBody(model.pendingSkins.first?.fileName ?? "?")
            alert.addButton(withTitle: strings.skinOverwriteConfirm)
            alert.addButton(withTitle: strings.cancel)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { await model.importSkin(sourcePath: url.path) }
    }

    /// Import the console's shared_font.bin (validated 3 MiB CFNU block; next deploy).
    private func chooseFont() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = strings.fontImportTitle
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        if model.localFont != nil {
            let alert = NSAlert()
            alert.messageText = strings.fontOverwriteTitle
            alert.informativeText = strings.fontOverwriteBody
            alert.addButton(withTitle: strings.fontOverwriteConfirm)
            alert.addButton(withTitle: strings.cancel)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { await model.importFont(sourcePath: url.path) }
    }

    /// Import the user's own <TITLEID>.txt for this game (Citra/Azahar format validated
    /// by the launcher; the file is pushed to Documents/Cheats/<TITLEID>.txt on deploy).
    private func chooseCheat() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = strings.cheatImportTitle
        panel.allowedContentTypes = [UTType(filenameExtension: "txt") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        if game.cheat != nil {
            let alert = NSAlert()
            alert.messageText = strings.cheatOverwriteTitle
            alert.informativeText = strings.cheatOverwriteBody
            alert.addButton(withTitle: strings.cheatOverwriteConfirm)
            alert.addButton(withTitle: strings.cancel)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { await model.importCheats(titleID: game.titleID, sourcePath: url.path) }
    }

    private func chooseDlc() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = strings.dlcImport
        panel.allowedContentTypes = [UTType(filenameExtension: "cia") ?? .data]
        if panel.runModal() == .OK, let url = panel.urls.first {
            Task { await model.importDlc(titleID: game.titleID, sourcePath: url.path) }
        }
    }

    /// Pick a texture-pack folder or .zip, then hand it to the model for validation/storage.
    private func chooseTexturePack(zip: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = zip
        panel.canChooseDirectories = !zip
        panel.allowsMultipleSelection = false
        panel.message = zip ? strings.texturePackImportZip : strings.texturePackImportFolder
        if zip {
            panel.allowedContentTypes = [UTType(filenameExtension: "zip") ?? .data]
        }
        if panel.runModal() == .OK, let url = panel.urls.first {
            Task { await model.importTexturePack(titleID: game.titleID, sourcePath: url.path) }
        }
    }
}

// MARK: - Deploy

struct DeployScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: LauncherSettings
    let strings: LauncherStrings

    var body: some View {
        ScreenContainer {
            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
            }
            if model.games.isEmpty {
                emptyState
            } else {
                deviceCard
                selectionCard
                if let report = model.deployReport {
                    DeployReportCard(report: report, model: model, strings: strings)
                }
                logCard
            }
        }
    }

    private var emptyState: some View {
        Card {
            EmptyStateView(
                symbol: "iphone.and.arrow.forward",
                title: strings.deployNoGames,
                message: ""
            )
            Button(strings.openLibrary) {
                model.screen = .library
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private var deviceCard: some View {
        Card(title: strings.deployDeviceTitle) {
            HStack(spacing: 12) {
                if let device = model.selectedDevice {
                    Image(systemName: "iphone")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LauncherTheme.accentDeep)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(device.model + " · iOS " + device.iosVersion + " · " + device.connectionLabel)
                            .font(LauncherTheme.mono(10.5))
                            .foregroundStyle(LauncherTheme.mutedText)
                    }
                } else {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LauncherTheme.warning)
                    Text(strings.deployDeviceNone)
                        .font(.system(size: 11))
                        .foregroundStyle(LauncherTheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await model.detectDevices() }
                } label: {
                    Label(strings.deployDetectDevice, systemImage: "cable.connector")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.isBusy)
            }
            HStack(spacing: 12) {
                KeyValueRow(
                    key: strings.deployInstalledBundle,
                    value: settings.installedBundleID.isEmpty ? strings.deployNotInstalledBundle : settings.installedBundleID,
                    mono: true
                )
            }
        }
    }

    private var selectionCard: some View {
        Card(
            title: strings.deploySelectionTitle,
            subtitle: strings.deploySelected(model.selectedForDeploy.count),
            trailing: AnyView(
                HStack(spacing: 8) {
                    Button(strings.deploySelectAll) { model.selectAllDeploy() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(model.isBusy)
                    Button(strings.deployClearSelection) { model.clearDeploySelection() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(model.isBusy)
                }
            )
        ) {
            VStack(spacing: 8) {
                ForEach(model.games) { game in
                    DeployGameRow(
                        game: game,
                        model: model,
                        strings: strings,
                        selected: model.selectedForDeploy.contains(game.titleID)
                    )
                }
            }
            HStack(spacing: 12) {
                Text(strings.deploySelected(model.selectedForDeploy.count))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LauncherTheme.mutedText)
                Spacer()
                Button {
                    Task { await model.deploySelected() }
                } label: {
                    Label(strings.deployButton(model.selectedForDeploy.count), systemImage: "bolt.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.isBusy || model.selectedForDeploy.isEmpty)
            }
            .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Button(strings.refreshSigning) {
                        Task { await model.refreshSigning() }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!model.canRefreshSigning)
                    Text(strings.refreshSigningHint)
                        .font(.system(size: 10))
                        .foregroundStyle(LauncherTheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                if model.hasRefreshSigningStatus {
                    Text(model.refreshSigningStatus)
                        .font(.system(size: 10))
                        .foregroundStyle(LauncherTheme.accentDeep)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LauncherTheme.mutedText)
                Text(strings.hardwareLine(model.hardware))
                    .font(LauncherTheme.mono(9.5, weight: .medium))
                    .foregroundStyle(LauncherTheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .help(model.hardware.describe)
            Text(strings.deployNoteROMFree)
                .font(.system(size: 10.5))
                .foregroundStyle(LauncherTheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var logCard: some View {
        Card(title: strings.deployLogTitle) {
            LogConsole(
                entries: model.logs.filter { ["deploy", "build", "library", "install", "push", "devpush"].contains($0.category) },
                maximumLines: 12,
                strings: strings
            )
        }
    }
}

private struct DeployGameRow: View {
    let game: GameEntry
    @ObservedObject var model: AppModel
    let strings: LauncherStrings
    let selected: Bool

    private var plan: PushPlan? { model.pushPlans[game.titleID] }

    var body: some View {
        Button {
            model.toggleDeploySelection(game.titleID)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selected ? LauncherTheme.accentDeep : LauncherTheme.mutedText)
                GameArtwork(game: game, language: strings.language, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(GameNames.resolve(
                            displayNames: game.displayNames,
                            displayName: game.displayName,
                            uiLanguageTag: strings.language.localeIdentifier
                        ))
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        GamePhaseBadge(phase: game.phase, strings: strings)
                        if model.isInInstalledLibrary(game.titleID) {
                            Badge(text: strings.inLibraryBadge, tone: .success, symbol: "checkmark.seal.fill")
                        } else if plan?.verified == true {
                            Badge(text: strings.deployPushed(1), tone: .accent, symbol: "arrow.up.circle.fill")
                        }
                    }
                    Text(game.productCode.isEmpty ? game.titleID : game.productCode)
                        .font(LauncherTheme.mono(10))
                        .foregroundStyle(LauncherTheme.accentDeep)
                    Text(game.isAOTReady ? strings.deployEligible : strings.deployNeedsBuild)
                        .font(.system(size: 10))
                        .foregroundStyle(LauncherTheme.mutedText)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(humanBytes(game.romBytes))
                        .font(LauncherTheme.mono(10.5, weight: .medium))
                    Text(humanBytes(game.packBytes))
                        .font(LauncherTheme.mono(9.5))
                        .foregroundStyle(LauncherTheme.mutedText)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? LauncherTheme.accent.opacity(0.10) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(model.isBusy)
    }
}

struct DeployReportCard: View {
    let report: DeployReport
    @ObservedObject var model: AppModel
    let strings: LauncherStrings

    private var title: String {
        switch report.state {
        case .succeeded: return strings.deployDoneTitle
        case .failed, .cancelled: return strings.deployFailedTitle
        default: return strings.deployStepsTitle
        }
    }

    private var tone: BadgeTone {
        switch report.state {
        case .succeeded: return .success
        case .failed: return .danger
        case .cancelled: return .warning
        default: return .accent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: report.state == .succeeded ? "checkmark.seal.fill" : "iphone.and.arrow.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tone.foreground)
                Text(title)
                    .font(LauncherTheme.rounded(14, weight: .semibold))
                Spacer()
                Badge(text: strings.taskState(report.state), tone: tone)
                if let bundleID = report.installedBundleID, !bundleID.isEmpty {
                    Text(bundleID)
                        .font(LauncherTheme.mono(10))
                        .foregroundStyle(LauncherTheme.mutedText)
                }
            }
            ProgressBar(value: report.progress, tint: report.state == .failed ? LauncherTheme.danger : LauncherTheme.accent)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.steps) { stage in
                    StageRow(stage: stage)
                }
            }
            if report.state == .succeeded {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(LauncherTheme.success)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(strings.deployDoneMessage)
                            .font(.system(size: 13, weight: .semibold))
                        Text(strings.deployPushed(report.pushedTitles.count) + " · " + (report.inspection.map { strings.deployIPAVerified($0.packCount) } ?? ""))
                            .font(.system(size: 10.5))
                            .foregroundStyle(LauncherTheme.mutedText)
                        Text(strings.howToPlayStep4)
                            .font(.system(size: 10.5))
                            .foregroundStyle(LauncherTheme.mutedText)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(LauncherTheme.success.opacity(0.10)))
            }
            if report.state == .failed || report.state == .cancelled {
                VStack(alignment: .leading, spacing: 6) {
                    Text(report.failureMessage ?? strings.deployFailedTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LauncherTheme.danger)
                    if let hint = report.failureHint, !hint.isEmpty {
                        Text(hint)
                            .font(.system(size: 11))
                            .foregroundStyle(LauncherTheme.mutedText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(LauncherTheme.danger.opacity(0.08)))
                HStack {
                    Spacer()
                    Button(strings.deployRetry) {
                        Task { await model.deploySelected() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.isBusy)
                }
            }
        }
        .launcherCard()
    }
}
