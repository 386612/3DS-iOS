//
//  SkinSettingsView.swift
//  3ds2apple
//
//  Settings -> Skin management: import ManicSkin/DeltaSkin packages, choose the
//  package used for each screen direction and delete installed packages. The
//  page is a top-level Settings category since 0.5.2 (it used to live under
//  Layout as "Controller skin"). There is no installed-package list on the main
//  page: the two direction rows and the delete page are the entry points.
//
//  A selected skin always draws its artwork and screen layout and plays its
//  switch animations/sounds; there is no artwork switch any more. The package
//  parsing/validation lives in ControllerSkinIntegration.swift and the
//  ControllerSkin module; this file is only the iOS-style UI.
//
//  "Documents/Skin Imports/" is the desktop-launcher inbox: files dropped there
//  are imported automatically on app launch and whenever this page appears,
//  and a successfully imported source file is deleted (failures are kept and
//  logged). The Files app "Open in 3ds2apple" path still queues a URL through
//  SkinImportInbox.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Management page

struct SkinSettingsView: View {
    @ObservedObject var settings: AppSettings

    @State private var skins: [SkinInstalledSkin] = []
    @State private var isPickerPresented = false
    @State private var isWorking = false
    @State private var workingText = ""
    @State private var alert: SkinAlert?

    var body: some View {
        SettingsPageScaffold(title: "Skin management") {
            Section {
                SettingsActionRow(
                    title: "Import skin…",
                    description: "Choose a .manicskin or .deltaskin package.",
                    systemImage: "square.and.arrow.down",
                    identifier: "skin-import",
                    isEnabled: !isWorking
                ) {
                    isPickerPresented = true
                }
                if isWorking {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(workingText)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Import")
            } footer: {
                Text("Skins stay on this device; the app bundles/downloads none. Use only skins you have rights to.").lineLimit(2)
            }

            Section {
                NavigationLink {
                    SkinSelectionView(settings: settings,
                                      orientation: .portrait,
                                      onChanged: refresh)
                } label: {
                    directionRow(
                        title: "Portrait",
                        description: "Choose the skin used when the device is upright.",
                        value: settings.skinSourceName(for: .portrait) ?? L10n.tr("Built-in")
                    )
                }
                .accessibilityIdentifier("skin-direction-portrait")

                NavigationLink {
                    SkinSelectionView(settings: settings,
                                      orientation: .landscape,
                                      onChanged: refresh)
                } label: {
                    directionRow(
                        title: "Landscape",
                        description: "Choose the skin used when the device is sideways.",
                        value: settings.skinSourceName(for: .landscape) ?? L10n.tr("Built-in")
                    )
                }
                .accessibilityIdentifier("skin-direction-landscape")
            } header: {
                Text("Screen directions")
            } footer: {
                Text("A selected skin always draws its artwork and screen layout. Built-in keeps the app's own layout.").lineLimit(2)
            }

            Section {
                NavigationLink {
                    DeleteSkinsView(settings: settings,
                                    onChanged: refresh)
                } label: {
                    directionRow(
                        title: "Delete installed skins",
                        description: "Remove packages from this device.",
                        value: skins.isEmpty
                            ? L10n.tr("None")
                            : L10n.format("%ld skin(s)", skins.count)
                    )
                }
                .accessibilityIdentifier("skin-delete-installed")
            } header: {
                Text("Manage")
            }
        }
        .onAppear {
            refresh()
            // "Open with 3ds2apple" (Files / AirDrop) leaves the skin package in
            // the URL inbox; consume it here so the pending import starts without
            // the user having to pick the same file again.
            if let url = SkinImportInbox.shared.take() {
                importSkin(from: url)
            }
            scanInbox()
        }
        .onReceive(SkinImportInbox.shared.$pendingArchiveURL.compactMap { $0 }) { _ in
            guard !isWorking, let url = SkinImportInbox.shared.take() else { return }
            importSkin(from: url)
        }
        .sheet(isPresented: $isPickerPresented) {
            SkinArchivePicker { url in
                isPickerPresented = false
                if let url = url { importSkin(from: url) }
            }
        }
        .alert(item: $alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("OK")))
        }
    }

    /// One navigation row with a trailing current value (the system Settings
    /// look used by the rest of this page family).
    @ViewBuilder
    private func directionRow(title: LocalizedStringKey,
                              description: LocalizedStringKey,
                              value: String) -> some View {
        SettingsRowShell(title: title, description: description) {
            Text(value)
                .font(.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func refresh() {
        skins = ControllerSkins.shared.installedSkins()
        let before = (settings.skinPortraitIdentifier, settings.skinLandscapeIdentifier)
        settings.reconcileControllerSkins()
        if before != (settings.skinPortraitIdentifier, settings.skinLandscapeIdentifier) {
            settings.persist()
        }
    }

    /// Imports anything the launcher left in Documents/Skin Imports (and on a
    /// first launch also creates the directory so the launcher can push now).
    private func scanInbox() {
        SkinImportDirectoryInbox.shared.scanAndImport(appVersion: ControllerSkins.appVersion) { result in
            guard !result.isEmpty else { return }
            if result.importedCount > 0 {
                refresh()
            }
            if !result.failures.isEmpty {
                alert = SkinAlert(
                    title: L10n.tr("Some skins could not be imported"),
                    message: result.failures.joined(separator: "\n")
                )
            }
        }
        // The launch scan may still be running when the page appears; the
        // service ignores a second concurrent scan, so refresh once it can have
        // finished to pick up anything it imported.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            refresh()
        }
    }

    private func importSkin(from url: URL) {
        isWorking = true
        workingText = L10n.tr("Importing…")
        let appVersion = ControllerSkins.appVersion
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try ControllerSkins.shared.importSkin(from: url, appVersion: appVersion)
                DispatchQueue.main.async {
                    isWorking = false
                    refresh()
                    alert = SkinAlert(
                        title: result.replacedExisting
                            ? L10n.tr("Skin replaced")
                            : L10n.tr("Skin imported"),
                        message: importMessage(result)
                    )
                }
            } catch let error as SkinImportError {
                DispatchQueue.main.async {
                    isWorking = false
                    alert = SkinAlert(title: L10n.tr("Import failed"),
                                      message: SkinAlertText.message(for: error))
                }
            } catch {
                DispatchQueue.main.async {
                    isWorking = false
                    alert = SkinAlert(title: L10n.tr("Import failed"),
                                      message: error.localizedDescription)
                }
            }
        }
    }

    private func importMessage(_ result: SkinImportResult) -> String {
        var parts: [String] = []
        parts.append(result.installed.name)
        let photos = result.report.usableVariants.map { variant in
            variant.device.displayName + " " + variant.orientations.map { $0.rawValue }.joined(separator: "/")
        }
        if !photos.isEmpty {
            parts.append(photos.joined(separator: ", "))
        }
        if !result.installed.manifest.unsupportedInputs.isEmpty {
            parts.append(L10n.format("Ignored inputs: %@",
                                     result.installed.manifest.unsupportedInputs.joined(separator: ", ")))
        }
        return parts.joined(separator: "\n")
    }
}

// MARK: - Direction selection

/// Picks the skin used for one screen direction. The first row is Built-in (no
/// skin, the app's own layout); installed packages follow with their thumbnail,
/// name and a checkmark when selected. Packages without a layout for this
/// direction stay listed but cannot be selected.
private struct SkinSelectionView: View {
    @ObservedObject var settings: AppSettings
    let orientation: ControlLayoutOrientation
    let onChanged: () -> Void

    @State private var skins: [SkinInstalledSkin] = []

    private var selectedIdentifier: String? {
        settings.storedSkinIdentifier(for: orientation)
    }

    private var title: LocalizedStringKey {
        orientation == .portrait ? "Portrait skin" : "Landscape skin"
    }

    var body: some View {
        SettingsPageScaffold(title: title) {
            Section {
                Button {
                    select(nil)
                } label: {
                    SkinChoiceRow(name: L10n.tr("Built-in"),
                                  subtitle: L10n.tr("No skin; the app's own screen layout and controls."),
                                  skin: nil,
                                  preferredOrientation: orientation,
                                  selected: selectedIdentifier == nil,
                                  supported: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("skin-select-builtin")

                ForEach(skins, id: \.identifier) { skin in
                    let supported = supports(skin)
                    Button {
                        if supported { select(skin.identifier) }
                    } label: {
                        SkinChoiceRow(name: skin.name,
                                      subtitle: skin.identifier,
                                      skin: skin,
                                      preferredOrientation: orientation,
                                      selected: selectedIdentifier == skin.identifier,
                                      supported: supported)
                    }
                    .buttonStyle(.plain)
                    .disabled(!supported)
                    .accessibilityIdentifier("skin-select-" + skin.identifier)
                }
            } footer: {
                Text("Tap a skin to use it in this direction. Built-in keeps the app's own layout.").lineLimit(2)
            }

            if skins.isEmpty {
                Section {
                    Text("No skins installed.")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("Import a ManicSkin/DeltaSkin package from the Skin management page.").lineLimit(2)
                }
            }
        }
        .onAppear {
            skins = ControllerSkins.shared.installedSkins()
        }
    }

    private func supports(_ skin: SkinInstalledSkin) -> Bool {
        ControllerSkins.shared.selectedSkin(identifier: skin.identifier,
                                            orientation: orientation) != nil
    }

    private func select(_ identifier: String?) {
        settings.setSkinIdentifier(identifier, for: orientation)
        settings.persist()
        onChanged()
    }
}

/// One row of the direction picker: thumbnail (or a neutral placeholder for
/// Built-in), name, package identifier/badges and the current-selection
/// checkmark. Unsupported packages show the reason instead of a checkmark.
private struct SkinChoiceRow: View {
    let name: String
    let subtitle: String
    let skin: SkinInstalledSkin?
    let preferredOrientation: ControlLayoutOrientation
    let selected: Bool
    let supported: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let skin {
                SkinThumbnailView(identifier: skin.identifier,
                                  preferredOrientation: preferredOrientation,
                                  box: CGSize(width: 44, height: 72))
            } else {
                builtInThumbnail
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.body)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let skin {
                    SkinBadgeRow(skin: skin)
                }
                if !supported {
                    Text("This skin has no layout for this direction.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(Text(L10n.tr("In use")))
            }
        }
        .padding(.vertical, 4)
        .opacity(supported ? 1 : 0.55)
        .contentShape(Rectangle())
    }

    private var builtInThumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            Image(systemName: "rectangle.dashed")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.secondary)
        }
        .frame(width: 44, height: 72)
        .accessibilityHidden(true)
    }
}

// MARK: - Delete page

/// Lists every installed package with a destructive action. Deleting clears the
/// direction references that pointed at the package (through the same
/// setSkinIdentifier/reconcile path as the rest of the app) and persists.
private struct DeleteSkinsView: View {
    @ObservedObject var settings: AppSettings
    let onChanged: () -> Void

    @State private var skins: [SkinInstalledSkin] = []
    @State private var pendingDeletion: SkinInstalledSkin?
    @State private var isWorking = false
    @State private var alert: SkinAlert?

    var body: some View {
        SettingsPageScaffold(title: "Delete installed skins") {
            Section {
                ForEach(skins, id: \.identifier) { skin in
                    HStack(alignment: .top, spacing: 12) {
                        SkinThumbnailView(identifier: skin.identifier,
                                          preferredOrientation: .portrait,
                                          box: CGSize(width: 44, height: 72))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(skin.name)
                                .font(.body)
                                .lineLimit(1)
                            Text(skin.identifier)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            SkinBadgeRow(skin: skin)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button(role: .destructive) {
                            pendingDeletion = skin
                        } label: {
                            Image(systemName: "trash")
                                .font(.body)
                        }
                        .buttonStyle(.borderless)
                        .disabled(isWorking)
                        .accessibilityIdentifier("skin-delete-" + skin.identifier)
                        .accessibilityLabel(Text(L10n.tr("Delete skin")))
                    }
                    .padding(.vertical, 4)
                }
                if skins.isEmpty {
                    Text("No skins installed.")
                        .foregroundStyle(.secondary)
                }
                if isWorking {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.tr("Working…"))
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Deleting a package removes it from this device; games and saves are untouched.").lineLimit(2)
            }
        }
        .onAppear {
            skins = ControllerSkins.shared.installedSkins()
        }
        .confirmationDialog(
            "Delete this skin?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let skin = pendingDeletion { delete(skin) }
            }
            Button("Cancel", role: .cancel) {
                pendingDeletion = nil
            }
        } message: {
            if let skin = pendingDeletion {
                Text(L10n.format("Remove %@ from this device? Games and saves are untouched.", skin.name))
            }
        }
        .alert(item: $alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("OK")))
        }
    }

    private func delete(_ skin: SkinInstalledSkin) {
        let identifier = skin.identifier
        pendingDeletion = nil
        isWorking = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try ControllerSkins.shared.deleteSkin(identifier: identifier)
                DispatchQueue.main.async {
                    isWorking = false
                    if settings.skinPortraitIdentifier == identifier {
                        settings.setSkinIdentifier(nil, for: .portrait)
                    }
                    if settings.skinLandscapeIdentifier == identifier {
                        settings.setSkinIdentifier(nil, for: .landscape)
                    }
                    settings.persist()
                    skins = ControllerSkins.shared.installedSkins()
                    onChanged()
                    alert = SkinAlert(title: L10n.tr("Skin deleted"),
                                      message: L10n.tr("The package was removed from this device."))
                }
            } catch {
                DispatchQueue.main.async {
                    isWorking = false
                    alert = SkinAlert(title: L10n.tr("Delete failed"),
                                      message: error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - Thumbnail

/// One async-rendered skin thumbnail. The bitmap comes from the skin's
/// background artwork through SkinAssetRenderer's shared NSCache (background
/// queue, pixel caps, memory-warning purge); until it arrives, or when the
/// package has no renderable artwork, a neutral placeholder icon is shown.
private struct SkinThumbnailView: View {
    let identifier: String
    let preferredOrientation: ControlLayoutOrientation
    /// Fixed thumbnail box in points; the artwork is letterboxed inside it.
    let box: CGSize

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .transition(.opacity)
            } else {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: box.width, height: box.height)
        .task(id: loadKey) { await load() }
        .animation(.easeOut(duration: 0.12), value: image != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("skin-thumbnail-" + identifier)
        .accessibilityLabel(Text(L10n.tr("Skin preview")))
    }

    private var loadKey: String {
        let scale = Int((displayScale * 100).rounded())
        return "\(identifier)|\(Int(box.width))x\(Int(box.height))|\(scale)"
    }

    private func load() async {
        let rendered = await ControllerSkins.shared.thumbnailImage(
            identifier: identifier,
            preferredOrientation: preferredOrientation,
            box: box,
            displayScale: displayScale
        )
        guard !Task.isCancelled else { return }
        image = rendered
    }
}

// MARK: - Badges

/// One compact device/orientation badge (icon, optional short text).
private struct SkinBadge: View {
    let systemImage: String
    let text: String?
    let accessibilityText: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
            if let text {
                Text(text)
                    .font(.caption2.weight(.semibold))
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.secondary.opacity(0.14)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }
}

/// The device families and screen directions a skin supports, as small
/// badges under its name: iPhone/iPad plus portrait/landscape.
private struct SkinBadgeRow: View {
    let skin: SkinInstalledSkin

    private var variantKeys: [String] { Array(skin.manifest.variants.keys) }
    private var hasIPhone: Bool { variantKeys.contains { $0.hasPrefix("iphone.") } }
    private var hasIPad: Bool { variantKeys.contains { $0.hasPrefix("ipad.") } }
    private var hasPortrait: Bool {
        skin.manifest.variants.values.contains { $0.contains("portrait") }
    }
    private var hasLandscape: Bool {
        skin.manifest.variants.values.contains { $0.contains("landscape") }
    }

    var body: some View {
        HStack(spacing: 4) {
            if hasIPhone {
                SkinBadge(systemImage: "iphone", text: "iPhone", accessibilityText: "iPhone")
            }
            if hasIPad {
                SkinBadge(systemImage: "ipad", text: "iPad", accessibilityText: "iPad")
            }
            if hasPortrait {
                SkinBadge(systemImage: "rectangle.portrait", text: nil,
                          accessibilityText: L10n.tr("Portrait"))
            }
            if hasLandscape {
                SkinBadge(systemImage: "rectangle", text: nil,
                          accessibilityText: L10n.tr("Landscape"))
            }
        }
        .accessibilityIdentifier("skin-badges-" + skin.identifier)
    }
}

// MARK: - Helpers

private struct SkinAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// User-facing text for the import error codes (the technical detail is shown
/// below the sentence).
private enum SkinAlertText {
    static func message(for error: SkinImportError) -> String {
        guard let issue = error.firstError else {
            return L10n.tr("The skin could not be imported.")
        }
        let text: String
        switch issue.code {
        case .notZip:
            text = L10n.tr("The selected file is not a skin package.")
        case .zipDamaged:
            text = L10n.tr("The skin package is damaged.")
        case .zipTooLarge, .zipTooManyEntries:
            text = L10n.tr("The skin package is too large.")
        case .unsafePath:
            text = L10n.tr("The skin package contains an unsafe file name.")
        case .unsupportedCompression:
            text = L10n.tr("The skin package uses a compression type the app cannot read.")
        case .missingInfoJSON:
            text = L10n.tr("The skin package has no info.json.")
        case .invalidJSON:
            text = L10n.tr("The skin's info.json is not valid.")
        case .wrongGameType:
            text = L10n.tr("This skin is not for a 3DS game.")
        case .invalidIdentifier, .invalidName:
            text = L10n.tr("The skin's identifier or name is not valid.")
        case .unsupportedDevice, .noUsableOrientation, .missingOrientation:
            text = L10n.tr("This skin has no layout for this device.")
        case .badMappingSize, .badItemFrame, .badScreens, .badItemInputs,
             .badThumbstick, .badExtendedEdges, .badAssetName, .badAssetType,
             .screenAspectMismatch, .screenOverlap, .screenOutsideMapping,
             .itemOutsideMapping, .missingAsset:
            text = L10n.tr("The skin package has an invalid layout or a missing file.")
        case .quotaExceeded:
            text = L10n.tr("The skins folder has reached its limit. Delete a skin first.")
        default:
            text = L10n.tr("The skin could not be imported.")
        }
        if issue.detail.isEmpty {
            return text
        }
        return text + "\n" + issue.detail
    }
}

// MARK: - Document picker

private struct SkinArchivePicker: UIViewControllerRepresentable {
    private let onPick: (URL?) -> Void

    init(onPick: @escaping (URL?) -> Void) {
        self.onPick = onPick
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // The skin extensions have no system UTType of their own; the picker
        // accepts any file and the importer validates the ZIP and the info.json.
        // The document type / URL scheme declarations live in project.yml.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL?) -> Void

        init(onPick: @escaping (URL?) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            onPick(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}
