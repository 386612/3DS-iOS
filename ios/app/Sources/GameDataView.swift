//
//  GameDataView.swift
//  3ds2apple
//
//  "Game data" page of the library detail (0.4.1 DLC, 0.6 bundled data). It
//  lists what is installed for one game, from the two places game data can come
//  from:
//
//    Pushed data (Documents/Games/<TITLEID>/):
//      GameRom.<cci|3ds|cia>   the base game data
//      update.cia              the optional decrypted update
//      dlc/*.cia               the decrypted DLC data packs
//
//    Bundled data (inside the signed app, single-game IPA 0.6):
//      GameData/<TITLEID>/update.cia           the update the AOT pack needs
//      GameData/<TITLEID>/dlc/<DLC_TITLE>.cia  decrypted DLC data packs
//
//  Bundled files are read in place: they are part of the signed app and are
//  replaced when the app is updated, so the page says so instead of offering a
//  delete. The channel that owns every DLC fact is:
//
//    DLCDiscovery / DLCCIAReader  the files on disk + the metadata read from each
//    BundledGameDataReader       the in-app files + their cheap identity check
//    BundledDataValidationStore the full-file SHA-256 result and its cache
//    DLCLoadReport               what the runtime did with them at the last load
//
//  A file with a problem stays listed with the reason; a refused DLC never
//  blocks the game (the runtime loads the base game without it). A bundled
//  update that the AOT pack was built from (catalog updateAOT) is different:
//  the launch gate refuses the game and this page shows why.
//
//  No game picture, cover or data is shown here: sizes, title ids, versions and
//  states only.
//

import Foundation
import SwiftUI

/// The grouped "Game data" page of one library game.
struct GameDataView: View {
    let entry: GameEntry
    /// What the runtime did with this game's DLC at the last load; nil when the
    /// game has not been loaded in this app session.
    var loadReport: DLCLoadReport? = nil
    /// A warning from the DLC launch path (list not applied, too many files);
    /// nil when the last load took the list as it was.
    var launchWarning: String? = nil

    var body: some View {
        SettingsPageScaffold(title: "Game data") {
            summarySection
            if entry.hasPushedData {
                pushedSection
            }
            if let bundled = entry.bundledData, bundled.isPresent {
                bundledSection(bundled)
            }
            if !entry.pushedDLC.isEmpty {
                pushedDLCSection
            }
        }
        .accessibilityIdentifier("game-data-view")
    }

    // MARK: - Summary

    private var summarySection: some View {
        Section {
            SettingsInfoRow(title: "Game", value: entry.title)
            SettingsInfoRow(title: "Title ID", value: entry.titleID)
            if let bytes = entry.romBytes, bytes > 0 {
                SettingsInfoRow(title: "Game data", value: StorageFormat.size(bytes))
            }
        }
    }

    // MARK: - Pushed data (Documents)

    private var pushedSection: some View {
        Section {
            if let update = entry.pushedData?.updateURL {
                SettingsInfoRow(title: "Update", value: update.lastPathComponent)
            }
            if entry.pushedData?.romURL == nil {
                Text("The launcher pushed this game's metadata but its game data is missing.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Pushed data")
        } footer: {
            Text("Launcher-pushed files in Documents/Games/<TITLEID>/; read in place, never copied or modified.")
                .lineLimit(2)
        }
    }

    /// The launcher-pushed DLC files (Documents/Games/<TITLEID>/dlc/).
    private var pushedDLCSection: some View {
        let pushed = entry.pushedDLC
        let usable = pushed.filter { $0.isUsable }.count
        return Section {
            ForEach(pushed, id: \.url) { file in
                GameDataDLCFileRow(file: file, status: loadReport?.status(for: file))
            }
        } header: {
            Text("Downloadable content")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.format("%ld DLC file(s) installed, %ld usable as pushed.", pushed.count, usable))
                if let launchWarning {
                    Text(launchWarning)
                        .foregroundStyle(.orange)
                }
                Text("DLC adds data, never code; changes apply on the next game launch.").lineLimit(2)
                if loadReport == nil {
                    Text("Start the game once to see whether the runtime attached these files.")
                }
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("game-data-dlc-section")
    }

    // MARK: - Bundled data (signed app)

    /// The in-app update/DLC files of a single-game IPA. Read in place: the app
    /// never copies them into Documents and they cannot be deleted here.
    private func bundledSection(_ bundled: BundledGameData) -> some View {
        Section {
            if let update = bundled.update {
                SettingsInfoRow(title: "Bundled update", value: bundledUpdateValue(update))
                if update.aot {
                    Text("The app's AOT code was built from this update, so the game needs it to start.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("The app's AOT code is a plain base build, so this bundled update is not loaded.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !update.problems.isEmpty {
                    Text(update.problemSummary)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("bundled-update-problem")
                }
                bundledUpdateHashRow(update)
                    .accessibilityIdentifier("bundled-update-hash")
            }
            ForEach(bundled.dlc, id: \.catalogPath) { dlc in
                GameDataDLCFileRow(file: dlc.file,
                                   status: loadReport?.status(for: dlc.file),
                                   hashValidation: dlc.hashValidation,
                                   identifier: "bundled-dlc-file-row")
            }
        } header: {
            Text("Bundled data (in app)")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bundled data ships inside the signed app: it is replaced when the app is updated and is never copied into Documents/Games.")
                    .lineLimit(2)
                if !bundled.dlc.isEmpty {
                    Text(L10n.format("%ld bundled DLC file(s), %@.", bundled.dlc.count, StorageFormat.size(bundled.dlcBytes)))
                }
                Text("DLC adds data, never code; changes apply on the next game launch.").lineLimit(2)
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("game-data-bundled-section")
    }

    /// "v4.4.0 · 234 MB": the pieces that could be read from the CIA.
    private func bundledUpdateValue(_ update: BundledUpdate) -> String {
        var parts: [String] = []
        if let version = update.versionText { parts.append(version) }
        if let bytes = update.bytes { parts.append(StorageFormat.size(bytes)) }
        return parts.isEmpty ? L10n.tr("Unreadable") : parts.joined(separator: " · ")
    }

    /// One line for the update's full-file SHA-256 state.
    @ViewBuilder
    private func bundledUpdateHashRow(_ update: BundledUpdate) -> some View {
        if update.declaredSHA256?.isEmpty == false {
            switch update.hashValidation {
            case .verified:
                Text("SHA-256 verified")
                    .font(.footnote)
                    .foregroundStyle(.green)
            case .checking:
                Text("Checking SHA-256…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .mismatch(let recorded, let actual):
                Text(L10n.format("SHA-256 mismatch: the catalog says %@, this file is %@.", recorded, actual))
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let detail):
                Text(L10n.format("The SHA-256 check could not run: %@", detail))
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .unverified:
                Text("The SHA-256 check has not run yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("No SHA-256 was recorded for the update; only its header was checked.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One DLC file row: title id (or file name), version, size, content count and
/// the state (attached by the runtime, refused with its reason, or not part of
/// the last load), plus the problems the app already found in the file. A
/// bundled file also shows its full-file SHA-256 state.
private struct GameDataDLCFileRow: View {
    let file: InstalledDLC
    let status: DLCFileRuntimeStatus?
    /// Full-file SHA-256 state for a bundled DLC file; nil for pushed files.
    var hashValidation: BundledDataValidationState? = nil
    /// Accessibility identifier so QA can tell pushed and bundled rows apart.
    var identifier: String = "dlc-file-row"

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.displayTitle)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("dlc-file-title")
                Text(detailLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if !file.problems.isEmpty {
                    Text(file.problemSummary)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("dlc-file-problem")
                } else if case .rejected(let reason)? = status {
                    Text(L10n.format("Runtime: %@", reason))
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("dlc-file-problem")
                }
                if let hashValidation, hashValidation.isProblem {
                    Text(hashValidationMessage(hashValidation))
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("dlc-file-hash-problem")
                } else if hashValidation?.isVerified == true {
                    Text("SHA-256 verified")
                        .font(.footnote)
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("dlc-file-hash-verified")
                }
            }
            Spacer(minLength: 8)
            Text(stateLabel)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(stateTint)
                .lineLimit(1)
                .accessibilityIdentifier("dlc-file-status")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(identifier)
    }

    /// "v1.1.0 · 1 content · 6.0 MB"; the pieces that are known are shown, an
    /// unreadable file shows just its file name and size.
    private var detailLine: String {
        var parts: [String] = []
        if let version = file.versionText { parts.append(version) }
        if let contents = file.contentCountText {
            parts.append(contents == 1 ? L10n.tr("1 content") : L10n.format("%ld contents", contents))
        }
        if file.bytes > 0 { parts.append(StorageFormat.size(file.bytes)) }
        return parts.joined(separator: " · ")
    }

    private func hashValidationMessage(_ state: BundledDataValidationState) -> String {
        switch state {
        case .mismatch(let expected, let actual):
            return L10n.format("SHA-256 mismatch: the catalog says %@, this file is %@.", expected, actual)
        case .failed(let detail):
            return L10n.format("The SHA-256 check could not run: %@", detail)
        case .unverified, .checking, .verified:
            return ""
        }
    }

    private var stateLabel: String {
        guard file.problems.isEmpty else { return L10n.tr("Not usable") }
        switch status {
        case .loaded?: return L10n.tr("Loaded")
        case .rejected?: return L10n.tr("Rejected")
        case .notLoaded?, nil: return L10n.tr("Not loaded")
        }
    }

    private var stateTint: Color {
        guard file.problems.isEmpty else { return .red }
        switch status {
        case .loaded?: return .green
        case .rejected?: return .red
        case .notLoaded?, nil: return .secondary
        }
    }
}
