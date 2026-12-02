//
//  GameDataView.swift
//  3ds2apple
//
//  "Game data" page of the library detail (0.4.1 DLC). It lists what the desktop
//  launcher pushed for one game:
//
//    GameRom.<cci|3ds|cia>   the base game data
//    update.cia              the optional decrypted update
//    dlc/*.cia               the decrypted DLC data packs
//
//  The page opens from the library card's context menu only for a game that has
//  DLC, and the in-game menu shows the same facts in its own grouped style. The
//  channel that owns every DLC fact is:
//
//    DLCDiscovery      the files on disk + the metadata read from each CIA
//    DLCLoadReport     what the runtime did with them at the last load
//                      (zk_dlc_status())
//
//  A file with a problem stays listed with the reason; a refused DLC never
//  blocks the game (the runtime loads the base game without it). The page says
//  when a change needs the next launch because the runtime reads the DLC set
//  while a system loads.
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
            Section {
                SettingsInfoRow(title: "Game", value: entry.title)
                SettingsInfoRow(title: "Title ID", value: entry.titleID)
                if let bytes = entry.romBytes, bytes > 0 {
                    SettingsInfoRow(title: "Game data", value: StorageFormat.size(bytes))
                }
                if let update = entry.pushedData?.updateURL {
                    SettingsInfoRow(title: "Update", value: update.lastPathComponent)
                }
            } header: {
                Text("Pushed data")
            } footer: {
                Text("The desktop launcher pushes these files into Documents/Games/<TITLEID>/. The app reads them in place; nothing is copied or modified.")
            }

            if entry.hasDLC {
                Section {
                    ForEach(entry.dlcFiles, id: \.url) { file in
                        GameDataDLCFileRow(file: file, status: loadReport?.status(for: file))
                    }
                } header: {
                    Text("Downloadable content")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.format("%ld DLC file(s) installed, %ld usable as pushed.", entry.dlcCount, entry.usableDLC.count))
                        if let launchWarning {
                            Text(launchWarning)
                                .foregroundStyle(.orange)
                        }
                        Text("DLC is data the game reads; it never adds code. The runtime attaches it when a game loads, so a change to these files applies on the next launch.")
                        if loadReport == nil {
                            Text("Start the game once to see whether the runtime attached these files.")
                        }
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("game-data-dlc-section")
            }
        }
        .accessibilityIdentifier("game-data-view")
    }
}

/// One DLC file row: title id (or file name), version, size, content count and
/// the state (attached by the runtime, refused with its reason, or not part of
/// the last load), plus the problem the app already found in the file.
private struct GameDataDLCFileRow: View {
    let file: InstalledDLC
    let status: DLCFileRuntimeStatus?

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
            }
            Spacer(minLength: 8)
            Text(stateLabel)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(stateTint)
                .lineLimit(1)
                .accessibilityIdentifier("dlc-file-status")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("dlc-file-row")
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
