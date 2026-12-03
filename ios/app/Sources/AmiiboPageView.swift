//
//  AmiiboPageView.swift
//  3ds2apple
//
//  0.5.1: the in-game menu's Amiibo page. Documents/Amiibo is the folder of
//  already decrypted amiibo dumps (.bin, the tag's 540-byte NFC read); the page
//  lists every dump with one tap loading it, and the Files picker can copy
//  another one in. The runtime is pointed at the chosen file with
//  zk_set_amiibo_path / zk_clear_amiibo, so loading and removing work while the
//  game runs. The app does not decrypt anything and does not handle amiibo keys.
//
//  The list removes the old dependency on the Files picker (automation could not
//  reliably tap it): a 540-byte .bin dropped into Documents/Amiibo appears in the
//  list and loads on tap. The picker stays for importing and is a
//  UIDocumentPickerViewController in a sheet, because SwiftUI's fileImporter did
//  not present from the in-game overlay NavigationStack.
//
//  The page follows the in-game menu's card language (inset grouped cards, the
//  shared SettingsStyle icon tile, hairline dividers and semantic colours) and is
//  pushed inside InGameMenuView's NavigationStack, so it has no NavigationStack
//  of its own.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AmiiboPageView: View {
    /// Copies a picked .bin into Documents/Amiibo and loads it.
    let onLoad: (URL) -> String?
    /// Loads one of the dumps already in Documents/Amiibo (a tapped row).
    let onSelect: (URL) -> String?
    /// Removes the loaded dump (other dumps stay).
    let onRemove: () -> String?
    /// The dump the runtime currently has loaded, shown with a checkmark.
    let loadedName: String?

    @State private var files: [AmiiboFile] = []
    @State private var isPickerPresented = false
    @State private var errorMessage: String? = nil

    init(onLoad: @escaping (URL) -> String?,
         onSelect: @escaping (URL) -> String?,
         onRemove: @escaping () -> String?,
         loadedName: String?) {
        self.onLoad = onLoad
        self.onSelect = onSelect
        self.onRemove = onRemove
        self.loadedName = loadedName
    }

    private let rowHorizontalPadding: CGFloat = 16
    private let cardSpacing: CGFloat = 20

    private var cardBackground: Color { Color(.secondarySystemGroupedBackground) }
    private var primaryText: Color { Color.primary }
    private var secondaryText: Color { Color.secondary }
    private var dividerColor: Color { Color(.separator) }

    private var tintBlue: Color { Color(.systemBlue) }
    private var tintGreen: Color { Color(.systemGreen) }
    private var tintPink: Color { Color(.systemPink) }
    private var accentRed: Color { Color(.systemRed) }

    private var loadedFile: AmiiboFile? {
        guard let loadedName else { return nil }
        return files.first(where: { $0.name == loadedName })
            ?? AmiiboStore.file(named: loadedName, documents: StorageInspector.documentsURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            currentCard
            filesCard
            actionsCard
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(accentRed)
                    .lineLimit(SettingsStyle.explanationLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, rowHorizontalPadding)
                    .accessibilityIdentifier("amiibo-error")
            }
            Text(L10n.tr("Decrypted 540-byte .bin files in Documents/Amiibo; tap to load. Import copies here; no keys."))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .lineLimit(SettingsStyle.explanationLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, rowHorizontalPadding)
        }
        .onAppear(perform: refreshFiles)
        .sheet(isPresented: $isPickerPresented) {
            AmiiboDocumentPicker(
                onPick: { url in
                    isPickerPresented = false
                    importPicked(url)
                },
                onCancel: { isPickerPresented = false }
            )
            .ignoresSafeArea()
        }
        .accessibilityIdentifier("amiibo-page")
    }

    // MARK: - Cards

    private var currentCard: some View {
        card {
            HStack(spacing: SettingsStyle.iconTitleSpacing) {
                iconTile("dot.radiowaves.left.and.right", tint: tintPink)
                VStack(alignment: .leading, spacing: SettingsStyle.textSpacing) {
                    Text(loadedFile?.name ?? L10n.tr("No amiibo loaded"))
                        .font(.body)
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(loadedFile.map { StorageFormat.size(UInt64($0.bytes)) }
                         ?? L10n.tr("Tap a .bin below, put one in Documents/Amiibo, or import one."))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .lineLimit(SettingsStyle.explanationLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if loadedFile != nil {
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

    private var filesCard: some View {
        card {
            if files.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("No .bin files in Documents/Amiibo."))
                        .font(.body)
                        .foregroundStyle(primaryText)
                    Text(L10n.tr("Put a decrypted 540-byte .bin there, or import one below."))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .lineLimit(SettingsStyle.explanationLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, rowHorizontalPadding)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("amiibo-files-empty")
            } else {
                ForEach(files.indices, id: \.self) { index in
                    if index > 0 { rowDivider }
                    fileRow(files[index])
                }
            }
        }
        .accessibilityIdentifier("amiibo-files")
    }

    private func fileRow(_ file: AmiiboFile) -> some View {
        Button {
            select(file)
        } label: {
            HStack(spacing: SettingsStyle.iconTitleSpacing) {
                iconTile("dot.radiowaves.left.and.right", tint: tintBlue)
                VStack(alignment: .leading, spacing: SettingsStyle.textSpacing) {
                    Text(file.name)
                        .font(.body)
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(StorageFormat.size(UInt64(file.bytes)))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                }
                Spacer(minLength: 8)
                if loadedName == file.name {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(tintGreen)
                }
            }
            .padding(.horizontal, rowHorizontalPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("amiibo-file-" + file.name)
    }

    private var actionsCard: some View {
        card {
            actionRow(L10n.tr("Import .bin file"),
                      systemImage: "square.and.arrow.down",
                      tint: tintBlue,
                      identifier: "amiibo-import") {
                errorMessage = nil
                isPickerPresented = true
            }
            if loadedName != nil {
                rowDivider
                actionRow(L10n.tr("Remove amiibo"),
                          systemImage: "trash",
                          tint: accentRed,
                          identifier: "amiibo-remove",
                          destructive: true) {
                    removeLoaded()
                }
            }
        }
    }

    // MARK: - Actions

    private func refreshFiles() {
        files = AmiiboStore.availableFiles(documents: StorageInspector.documentsURL)
    }

    private func importPicked(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        if let error = onLoad(url) {
            errorMessage = error
        } else {
            errorMessage = nil
        }
        refreshFiles()
    }

    private func select(_ file: AmiiboFile) {
        if let error = onSelect(file.url) {
            errorMessage = error
        } else {
            errorMessage = nil
        }
        refreshFiles()
    }

    private func removeLoaded() {
        if let error = onRemove() {
            errorMessage = error
            return
        }
        errorMessage = nil
        refreshFiles()
    }

    // MARK: - Card pieces

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: SettingsStyle.cardCornerRadius, style: .continuous)
                .fill(cardBackground))
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(dividerColor)
            .frame(height: 0.5)
            .padding(.leading, rowHorizontalPadding + SettingsStyle.iconSize + SettingsStyle.iconTitleSpacing)
    }

    private func iconTile(_ systemImage: String, tint: Color) -> some View {
        RoundedRectangle(cornerRadius: SettingsStyle.iconCornerRadius, style: .continuous)
            .fill(tint)
            .frame(width: SettingsStyle.iconSize, height: SettingsStyle.iconSize)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: SettingsStyle.iconFontSize, weight: .medium))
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
            HStack(spacing: SettingsStyle.iconTitleSpacing) {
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

// MARK: - Files picker

/// A Files picker for the in-game Amiibo import. The picker is the sheet content
/// (SwiftUI's fileImporter did not present from the game menu's overlay), and
/// both picking and cancelling report back so the sheet always closes.
private struct AmiiboDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [UTType(filenameExtension: "bin") ?? .data],
            asCopy: true
        )
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController,
                                context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPick(url)
            } else {
                onCancel()
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
