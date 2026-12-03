//
//  AmiiboPageView.swift
//  3ds2apple
//
//  0.5.1: the in-game menu's Amiibo page. One action loads an already decrypted
//  amiibo dump (.bin, the tag's 540-byte NFC read) from the Files app; the file
//  is copied into Documents/Amiibo and handed to the runtime (zk_set_amiibo_path
//  / zk_clear_amiibo), so loading and removing work while the game runs. The app
//  does not decrypt anything and does not handle amiibo keys.
//
//  The Files picker is a UIDocumentPickerViewController presented in a sheet.
//  SwiftUI's fileImporter silently did nothing inside the in-game menu's overlay
//  NavigationStack (the reported "tapping Load does nothing"), so the page owns
//  the picker directly and always reports a visible error when a file cannot be
//  used.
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
    /// Applies one picked .bin; returns a user-facing error, nil on success.
    let onLoad: (URL) -> String?
    /// Removes the current amiibo; returns a user-facing error, nil on success.
    let onRemove: () -> String?

    @State private var file: AmiiboFile? = nil
    @State private var isPickerPresented = false
    @State private var errorMessage: String? = nil

    init(onLoad: @escaping (URL) -> String?,
         onRemove: @escaping () -> String?) {
        self.onLoad = onLoad
        self.onRemove = onRemove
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

    var body: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            currentCard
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
            Text(L10n.tr("Load a decrypted 540-byte .bin; copied to Documents/Amiibo, applies live. No keys."))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .lineLimit(SettingsStyle.explanationLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, rowHorizontalPadding)
        }
        .onAppear(perform: refresh)
        .sheet(isPresented: $isPickerPresented) {
            AmiiboDocumentPicker(
                onPick: { url in
                    isPickerPresented = false
                    handlePicked(url)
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
                    Text(file?.name ?? L10n.tr("No amiibo loaded"))
                        .font(.body)
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(file.map { StorageFormat.size(UInt64($0.bytes)) }
                         ?? L10n.tr("Load a decrypted 540-byte .bin from the Files app."))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .lineLimit(SettingsStyle.explanationLineLimit)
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

    private var actionsCard: some View {
        card {
            actionRow(L10n.tr("Load amiibo"),
                      systemImage: "square.and.arrow.down",
                      tint: tintBlue,
                      identifier: "amiibo-load") {
                errorMessage = nil
                isPickerPresented = true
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
        file = AmiiboStore.currentFile(documents: StorageInspector.documentsURL)
    }

    /// The picker's result. asCopy true hands over a local copy, so the copy
    /// into Documents/Amiibo never depends on a still-valid security scope.
    private func handlePicked(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        if let error = onLoad(url) {
            errorMessage = error
        } else {
            errorMessage = nil
            refresh()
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

/// A Files picker for the in-game Amiibo page. The picker is the sheet content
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
