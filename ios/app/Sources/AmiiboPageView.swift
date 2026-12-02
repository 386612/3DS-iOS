//
//  AmiiboPageView.swift
//  3ds2apple
//
//  The in-game menu's Amiibo page (0.5.0 final): load one amiibo dump (.bin,
//  540-byte NFC read) from the Files app, or remove the loaded one. The file is
//  copied into Documents/Amiibo and handed to the runtime (zk_set_amiibo_path /
//  zk_clear_amiibo); the gpu patch makes both calls live, so loading and
//  removing work while the game runs.
//
//  Amiibo keys follow the Azahar design without shipping any key: the runtime
//  reads the user's own keys.bin (amiitool's 160-byte retail key file) from the
//  dump's folder. This page shows whether keys.bin exists and offers a Files
//  picker to copy the user's own keys.bin into Documents/Amiibo/; the app never
//  bundles or downloads keys.
//
//  The page follows the in-game menu's card language (inset grouped cards, 29 pt
//  coloured icon tiles, hairline dividers and semantic colours) and is pushed
//  inside InGameMenuView's NavigationStack, so it has no NavigationStack of its
//  own.
//

import SwiftUI
import UniformTypeIdentifiers

struct AmiiboPageView: View {
    /// Applies one picked .bin; returns a user-facing error, nil on success.
    let onLoad: (URL) -> String?
    /// Removes the current amiibo; returns a user-facing error, nil on success.
    let onRemove: () -> String?

    @State private var file: AmiiboFile? = nil
    @State private var keysFile: AmiiboFile? = nil
    @State private var isImporterPresented = false
    @State private var isKeysImporterPresented = false
    @State private var errorMessage: String? = nil

    init(onLoad: @escaping (URL) -> String?,
         onRemove: @escaping () -> String?) {
        self.onLoad = onLoad
        self.onRemove = onRemove
    }

    private let cardCornerRadius: CGFloat = 10
    private let iconTileSize: CGFloat = 29
    private let iconCornerRadius: CGFloat = 7
    private let rowHorizontalPadding: CGFloat = 16
    private let iconTitleSpacing: CGFloat = 12
    private let cardSpacing: CGFloat = 20

    private var cardBackground: Color { Color(.secondarySystemGroupedBackground) }
    private var primaryText: Color { Color.primary }
    private var secondaryText: Color { Color.secondary }
    private var dividerColor: Color { Color(.separator) }

    private var tintBlue: Color { Color(.systemBlue) }
    private var tintGreen: Color { Color(.systemGreen) }
    private var tintOrange: Color { Color(.systemOrange) }
    private var tintPink: Color { Color(.systemPink) }
    private var accentRed: Color { Color(.systemRed) }

    var body: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            currentCard
            keysCard
            actionsCard
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(accentRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, rowHorizontalPadding)
                    .accessibilityIdentifier("amiibo-error")
            }
            Text(L10n.tr("An amiibo is the tag's 540-byte .bin dump copied into Documents/Amiibo. Loading or removing it applies while the game runs. Amiibo keys are your own console's keys.bin (amiitool's retail key file) next to the dump; this app never bundles or downloads keys."))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, rowHorizontalPadding)
        }
        .onAppear(perform: refresh)
        .fileImporter(isPresented: $isImporterPresented,
                      allowedContentTypes: [UTType(filenameExtension: "bin") ?? .data],
                      allowsMultipleSelection: false) { result in
            importPicked(result)
        }
        .fileImporter(isPresented: $isKeysImporterPresented,
                      allowedContentTypes: [UTType(filenameExtension: "bin") ?? .data],
                      allowsMultipleSelection: false) { result in
            importKeysPicked(result)
        }
        .accessibilityIdentifier("amiibo-page")
    }

    // MARK: - Cards

    private var currentCard: some View {
        card {
            HStack(spacing: iconTitleSpacing) {
                iconTile("dot.radiowaves.left.and.right", tint: tintPink)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file?.name ?? L10n.tr("No amiibo loaded"))
                        .font(.body)
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(file.map { StorageFormat.size(UInt64($0.bytes)) }
                         ?? L10n.tr("Load a .bin dump from the Files app to use an amiibo."))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if file != nil {
                    Text(L10n.tr("Loaded"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(tintGreen)
                }
            }
            .padding(.horizontal, rowHorizontalPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("amiibo-current")
        }
    }

    /// The user's own keys: found or missing, with the Files import action.
    /// The app never ships a key; without keys the runtime refuses to load a
    /// dump and the page shows that error.
    private var keysCard: some View {
        card {
            HStack(spacing: iconTitleSpacing) {
                iconTile("key.fill", tint: tintOrange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Amiibo keys"))
                        .font(.body)
                        .foregroundStyle(primaryText)
                    Text(keysFile == nil
                         ? L10n.tr("No keys.bin found. Import your own amiibo keys file to load a dump.")
                         : L10n.format("Using your own %@.", keysFile?.name ?? AmiiboStore.keysFileName))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(keysFile == nil ? L10n.tr("Not found") : L10n.tr("Found"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(keysFile == nil ? accentRed : tintGreen)
            }
            .padding(.horizontal, rowHorizontalPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("amiibo-keys")

            rowDivider
            actionRow(L10n.tr("Import keys.bin"),
                      systemImage: "square.and.arrow.down",
                      tint: tintOrange,
                      identifier: "amiibo-keys-import") {
                errorMessage = nil
                isKeysImporterPresented = true
            }
        }
    }

    private var actionsCard: some View {
        card {
            actionRow(L10n.tr("Load amiibo"),
                      systemImage: "square.and.arrow.down",
                      tint: tintBlue,
                      identifier: "amiibo-load") {
                errorMessage = nil
                isImporterPresented = true
            }
            if file != nil {
                rowDivider
                actionRow(L10n.tr("Remove amiibo"),
                          systemImage: "trash",
                          tint: accentRed,
                          identifier: "amiibo-remove",
                          destructive: true) {
                    remove()
                }
            }
        }
    }

    // MARK: - Actions

    private func refresh() {
        let documents = StorageInspector.documentsURL
        file = AmiiboStore.currentFile(documents: documents)
        keysFile = AmiiboStore.keysFile(documents: documents)
    }

    /// Copies the user's keys.bin next to the dump. A dump that is already
    /// loaded is re-applied so the runtime reads the new keys; without a dump
    /// the keys are only stored for the next load.
    private func importKeysPicked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            switch AmiiboStore.importKeys(from: url, documents: StorageInspector.documentsURL) {
            case .failure(let error):
                errorMessage = error.message
            case .success:
                refresh()
                if let file {
                    if let error = onLoad(file.url) {
                        errorMessage = error
                    } else {
                        errorMessage = nil
                    }
                } else {
                    errorMessage = nil
                }
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func importPicked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            if let error = onLoad(url) {
                errorMessage = error
                return
            }
            errorMessage = nil
            refresh()
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func remove() {
        if let error = onRemove() {
            errorMessage = error
            return
        }
        errorMessage = nil
        refresh()
    }

    // MARK: - Card pieces

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(cardBackground))
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(dividerColor)
            .frame(height: 0.5)
            .padding(.leading, rowHorizontalPadding + iconTileSize + iconTitleSpacing)
    }

    private func iconTile(_ systemImage: String, tint: Color) -> some View {
        RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous)
            .fill(tint)
            .frame(width: iconTileSize, height: iconTileSize)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }

    private func actionRow(_ title: String,
                           systemImage: String,
                           tint: Color,
                           identifier: String,
                           destructive: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: iconTitleSpacing) {
                iconTile(systemImage, tint: tint)
                Text(title)
                    .font(.body)
                    .foregroundStyle(destructive ? accentRed : primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
            .padding(.horizontal, rowHorizontalPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
