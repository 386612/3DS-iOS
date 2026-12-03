//
//  CustomTexturesPage.swift
//  3ds2apple
//
//  0.5.1: Settings -> Graphics -> Custom textures. Lists the games that have a
//  replacement texture pack installed in Documents/data/<TITLEID>/mods/<TITLEID>/
//  textures (the Citra/Azahar layout the launcher pushes) and lets the user
//  enable or disable one per game. Disabling renames the folder to
//  textures.disabled, which the runtime never reads; the state is therefore
//  persisted on disk and applies when the game is loaded/reloaded next.
//

import SwiftUI

struct CustomTexturesPage: View {
    @State private var packs: [TexturePackStatus] = []
    @State private var errorMessage: String? = nil
    @State private var isErrorPresented = false

    private let documents = StorageInspector.documentsURL

    var body: some View {
        SettingsPageScaffold(title: "Custom textures") {
            if packs.isEmpty {
                Section {
                    Text("No game has a replacement texture pack installed.")
                        .font(.body)
                        .foregroundStyle(.primary)
                } footer: {
                    Text("The desktop launcher pushes packs into Documents/data; import one there first.").lineLimit(2)
                }
            } else {
                Section {
                    ForEach(packs) { pack in
                        SettingsToggleRow(
                            title: LocalizedStringKey(gameTitle(for: pack)),
                            description: LocalizedStringKey(packDescription(pack)),
                            isOn: toggleBinding(for: pack)
                        )
                        .accessibilityIdentifier("settings-texture-pack-" + pack.titleID)
                    }
                } header: {
                    Text("Installed packs")
                } footer: {
                    Text("Packs load from Documents/data at game start; changes apply on the next game load.").lineLimit(2)
                }
            }
        }
        .onAppear(perform: refresh)
        .alert("Texture pack", isPresented: $isErrorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func refresh() {
        packs = TexturePackStatus.installed(documents: documents)
    }

    private func gameTitle(for pack: TexturePackStatus) -> String {
        GameLibrary.shared.entry(titleID: pack.titleID)?.title ?? pack.titleID
    }

    private func packDescription(_ pack: TexturePackStatus) -> String {
        let pictures = pack.pictureCount == 1
            ? L10n.tr("1 texture")
            : L10n.format("%ld textures", pack.pictureCount)
        if pack.hasManifest {
            return pictures + " · " + L10n.tr("pack.json")
        }
        return pictures
    }

    private func toggleBinding(for pack: TexturePackStatus) -> Binding<Bool> {
        Binding(
            get: {
                self.packs.first(where: { $0.titleID == pack.titleID })?.isEnabled
                    ?? pack.isEnabled
            },
            set: { enabled in
                if let error = pack.setEnabled(enabled, documents: documents) {
                    errorMessage = error
                    isErrorPresented = true
                }
                refresh()
            }
        )
    }
}
