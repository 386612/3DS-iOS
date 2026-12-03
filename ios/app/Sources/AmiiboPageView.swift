//
//  AmiiboPageView.swift
//  3ds2apple
//
//  0.5.1: the in-game menu's minimal Amiibo page. It shows one Load button and
//  the list of .bin dumps in Documents/Amiibo. Load opens the Files picker and
//  only copies the picked file into Documents/Amiibo; it does not apply it. A
//  tap on a list row is what loads/applies that amiibo to the running runtime.
//  Errors are shown only after a failed copy/load/remove. There is no
//  explanatory header or footer text.
//
//  The list removes the old dependency on the Files picker (automation could not
//  reliably tap it) and the Files picker remains only for copying new dumps in.
//  The picker is a UIDocumentPickerViewController in a sheet because SwiftUI's
//  fileImporter does not present from the in-game overlay NavigationStack.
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
    /// Copies a picked .bin into Documents/Amiibo only (does not load it).
    let onImport: (URL) -> String?
    /// Loads one of the dumps already in Documents/Amiibo (a tapped row).
    let onSelect: (URL) -> String?
    /// Removes the loaded dump (other dumps stay).
    let onRemove: () -> String?
    /// The dump the runtime currently has loaded, shown with a checkmark.
    let loadedName: String?

    @State private var files: [AmiiboFile] = []
    @State private var isPickerPresented = false
    @State private var errorMessage: String? = nil

    init(onImport: @escaping (URL) -> String?,
         onSelect: @escaping (URL) -> String?,
         onRemove: @escaping () -> String?,
         loadedName: String?) {
        self.onImport = onImport
        self.onSelect = onSelect
        self.onRemove = onRemove
        self.loadedName = loadedName
    }

    private let rowHorizontalPadding: CGFloat = 16
    private let cardSpacing: CGFloat = 20

    private var cardBackground: Color { Color(.secondarySystemGroupedBackground) }
    private var primaryText: Color { Color.primary }
    private var dividerColor: Color { Color(.separator) }

    private var tintBlue: Color { Color(.systemBlue) }
    private var tintGreen: Color { Color(.systemGreen) }
    private var accentRed: Color { Color(.systemRed) }

    var body: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            actionsCard
            if !files.isEmpty {
                filesCard
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(accentRed)
                    .lineLimit(SettingsStyle.explanationLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, rowHorizontalPadding)
                    .accessibilityIdentifier("amiibo-error")
            }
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

    private var actionsCard: some View {
        card {
            actionRow(L10n.tr("Load"),
                      systemImage: "square.and.arrow.down",
                      tint: tintBlue,
                      identifier: "amiibo-load") {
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

    private var filesCard: some View {
        card {
            ForEach(files.indices, id: \.self) { index in
                if index > 0 { rowDivider }
                fileRow(files[index])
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
                Text(file.name)
                    .font(.body)
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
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

    // MARK: - Actions

    private func refreshFiles() {
        files = AmiiboStore.availableFiles(documents: StorageInspector.documentsURL)
    }

    /// Copies the picked file into Documents/Amiibo; the list row is what loads
    /// it, so this never applies the amiibo to the runtime.
    private func importPicked(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        if let error = onImport(url) {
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

/// A Files picker for the Amiibo Load button. The picker is the sheet content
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
