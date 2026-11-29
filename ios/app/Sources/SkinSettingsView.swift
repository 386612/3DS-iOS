//
//  SkinSettingsView.swift
//  3ds2apple
//
//  Settings -> Layout -> Controller skin: import ManicSkin/DeltaSkin packages,
//  choose which package supplies each direction's control layout, turn the
//  artwork on, inspect a package and delete it.
//
//  The package parsing/validation lives in ControllerSkinIntegration.swift and
//  the ControllerSkin module; this file is only the iOS-style UI. The picker is
//  a plain document picker (asCopy) and the import runs off the main thread.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Page

struct SkinSettingsView: View {
    @ObservedObject var settings: AppSettings

    @State private var skins: [SkinInstalledSkin] = []
    @State private var isPickerPresented = false
    @State private var isWorking = false
    @State private var workingText = ""
    @State private var alert: SkinAlert?

    var body: some View {
        SettingsPageScaffold(title: "Controller skins") {
            Section {
                ForEach(skins, id: \.identifier) { skin in
                    NavigationLink {
                        SkinDetailView(settings: settings,
                                       identifier: skin.identifier,
                                       onChanged: refresh)
                    } label: {
                        SkinRow(skin: skin,
                                isPortrait: settings.skinPortraitIdentifier == skin.identifier,
                                isLandscape: settings.skinLandscapeIdentifier == skin.identifier)
                    }
                    .accessibilityIdentifier("skin-row-" + skin.identifier)
                }
                if skins.isEmpty {
                    Text("No skins installed.")
                        .foregroundStyle(.secondary)
                }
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
                Text("Installed")
            } footer: {
                Text("Skin files stay on this device. The app does not include or download any skins; make sure you have the right to use the ones you import.")
            }

            Section {
                SettingsToggleRow(
                    title: "Use skin artwork",
                    description: "Draw the skin's artwork and its screen layout in game. When off, the skin only supplies the control layout.",
                    isOn: Binding(
                        get: { settings.skinArtworkEnabled },
                        set: { settings.skinArtworkEnabled = $0; settings.persist() }
                    )
                )
                .accessibilityIdentifier("skin-artwork-toggle")
                SettingsInfoRow(title: "Storage used",
                                value: StorageFormat.size(ControllerSkins.shared.totalBytes()))
                SettingsInfoRow(title: "Skin layout",
                                value: layoutSummary)
            } header: {
                Text("Behaviour")
            } footer: {
                Text("A skin's artwork mode places both console screens where the skin draws them; screen rotation, screen swapping, aspect and integer scaling are disabled while it is on.")
            }
        }
        .onAppear {
            refresh()
            // "Open with 3ds2apple" (Files / AirDrop) leaves the skin package in
            // the inbox; consume it here so the pending import starts without the
            // user having to pick the same file again.
            if let url = SkinImportInbox.shared.take() {
                importSkin(from: url)
            }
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

    private var layoutSummary: String {
        let portrait = settings.skinSourceName(for: .portrait) ?? L10n.tr("Built-in")
        let landscape = settings.skinSourceName(for: .landscape) ?? L10n.tr("Built-in")
        return L10n.format("Portrait: %@ · Landscape: %@", portrait, landscape)
    }

    private func refresh() {
        skins = ControllerSkins.shared.installedSkins()
        let before = (settings.skinPortraitIdentifier, settings.skinLandscapeIdentifier)
        settings.reconcileControllerSkins()
        if before != (settings.skinPortraitIdentifier, settings.skinLandscapeIdentifier) {
            settings.persist()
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

// MARK: - Row

private struct SkinRow: View {
    let skin: SkinInstalledSkin
    let isPortrait: Bool
    let isLandscape: Bool

    private var activeText: String? {
        var parts: [String] = []
        if isPortrait { parts.append(L10n.tr("Portrait")) }
        if isLandscape { parts.append(L10n.tr("Landscape")) }
        return parts.isEmpty ? nil : L10n.format("Using in %@", parts.joined(separator: " · "))
    }

    /// Whether the skin has a representation for the device family this app is
    /// running on (the badges show everything the package supports; this flag
    /// only drives the "not available" note).
    private var availableOnThisDevice: Bool {
        let variants = skin.manifest.variants.keys
        if UIDevice.current.userInterfaceIdiom == .pad {
            return variants.contains { $0.hasPrefix("ipad.") }
        }
        return variants.contains { $0.hasPrefix("iphone.") }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SkinThumbnailView(identifier: skin.identifier,
                              preferredOrientation: .portrait,
                              box: CGSize(width: 44, height: 72))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(skin.name)
                        .font(.body)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if isPortrait || isLandscape {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel(Text(L10n.tr("In use")))
                    }
                }
                Text(skin.identifier)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                SkinBadgeRow(skin: skin)
                if let activeText {
                    Text(activeText)
                        .font(.footnote)
                        .foregroundStyle(Color.accentColor)
                } else if !availableOnThisDevice {
                    Text("Not available on this device")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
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

// MARK: - Detail

private struct SkinDetailView: View {
    @ObservedObject var settings: AppSettings
    let identifier: String
    let onChanged: () -> Void

    @State private var isWorking = false
    @State private var confirmDelete = false
    @State private var alert: SkinAlert?

    private var skin: SkinInstalledSkin? {
        ControllerSkins.shared.installedSkin(identifier: identifier)
    }

    var body: some View {
        SettingsPageScaffold(title: LocalizedStringKey(skin?.name ?? L10n.tr("Skin details"))) {
            if let skin = skin {
                previewSection
                Section {
                    SettingsInfoRow(title: "Identifier", value: skin.identifier)
                    SettingsInfoRow(title: "Source", value: skin.manifest.sourceFileName)
                    SettingsInfoRow(title: "Size", value: StorageFormat.size(skin.manifest.totalBytes))
                    SettingsInfoRow(title: "Imported", value: importedText(skin))
                    SettingsInfoRow(title: "Supports", value: supportsText(skin))
                    SettingsInfoRow(title: "Unsupported inputs",
                                    value: skin.manifest.unsupportedInputs.isEmpty
                                        ? L10n.tr("None")
                                        : skin.manifest.unsupportedInputs.joined(separator: ", "))
                } header: {
                    Text("Package")
                }

                Section {
                    orientationToggle(skin: skin, portrait: true)
                    orientationToggle(skin: skin, portrait: false)
                } header: {
                    Text("Use as control layout")
                } footer: {
                    Text("The selected skin supplies the control positions (and, when artwork is on, the on-screen art and the screen layout) for that direction.")
                }

                Section {
                    SettingsActionRow(title: "Verify integrity",
                                      description: "Check that the installed files still match the import.",
                                      systemImage: "checkmark.shield",
                                      identifier: "skin-verify",
                                      isEnabled: !isWorking) {
                        verify()
                    }
                    SettingsActionRow(title: "Delete skin",
                                      description: "Remove the package from this device.",
                                      systemImage: "trash",
                                      identifier: "skin-delete",
                                      isEnabled: !isWorking) {
                        confirmDelete = true
                    }
                    if isWorking {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(L10n.tr("Working…"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !skin.manifest.warnings.isEmpty {
                    Section {
                        ForEach(skin.manifest.warnings, id: \.self) { warning in
                            Text(warning)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Import notes")
                    }
                }
            } else {
                Text("This skin is no longer installed.")
                    .foregroundStyle(.secondary)
            }
        }
        .alert(item: $alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("OK")))
        }
        .alert("Delete this skin?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The package is removed from this device; the game and save data are not touched.")
        }
    }

    /// The large read-only artwork preview at the top of the detail page: the
    /// skin's own background and item artwork with neutral screen placeholders,
    /// rendered by the shared SkinArtworkView/SkinAssetRenderer path.
    @ViewBuilder
    private var previewSection: some View {
        if let orientation = ControllerSkins.shared.previewOrientation(identifier: identifier) {
            Section {
                GeometryReader { proxy in
                    let stage = CGSize(width: max(proxy.size.width, 1),
                                       height: max(proxy.size.height, 1))
                    if let source = ControllerSkins.shared.previewSource(identifier: identifier,
                                                                          orientation: orientation,
                                                                          stage: stage) {
                        SkinLayoutPreview(layout: source.layout,
                                          packageDirectory: source.packageDirectory)
                            .frame(width: stage.width, height: stage.height)
                    } else {
                        previewPlaceholder
                    }
                }
                .frame(height: 300)
            } header: {
                Text("Preview")
            } footer: {
                Text("Preview only: no game picture and no input.")
            }
        }
    }

    private var previewPlaceholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            VStack(spacing: 6) {
                Image(systemName: "gamecontroller")
                    .font(.title3)
                Text("Preview unavailable")
                    .font(.footnote)
            }
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func orientationToggle(skin: SkinInstalledSkin, portrait: Bool) -> some View {
        let supported = skinSupports(skin, portrait: portrait)
        SettingsToggleRow(
            title: portrait ? "Use in portrait" : "Use in landscape",
            description: supported
                ? (portrait ? "Apply this skin's layout when the device is upright."
                            : "Apply this skin's layout when the device is sideways.")
                : "This skin has no layout for this direction.",
            isOn: Binding(
                get: {
                    portrait ? settings.skinPortraitIdentifier == skin.identifier
                             : settings.skinLandscapeIdentifier == skin.identifier
                },
                set: { isOn in
                    settings.setSkinIdentifier(isOn ? skin.identifier : nil,
                                               for: portrait ? .portrait : .landscape)
                    settings.persist()
                }
            )
        )
        .disabled(!supported || isWorking)
    }

    private func skinSupports(_ skin: SkinInstalledSkin, portrait: Bool) -> Bool {
        let orientation = portrait ? "portrait" : "landscape"
        return skin.manifest.variants.values.contains { $0.contains(orientation) }
    }

    private func importedText(_ skin: SkinInstalledSkin) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: skin.manifest.importedAt)
    }

    private func supportsText(_ skin: SkinInstalledSkin) -> String {
        let keys = skin.manifest.variants.keys.sorted()
        if keys.isEmpty {
            return L10n.tr("Not available on this device")
        }
        return keys.map { key in
            key + " " + (skin.manifest.variants[key] ?? []).joined(separator: "/")
        }.joined(separator: ", ")
    }

    private func verify() {
        isWorking = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let report = try ControllerSkins.shared.verify(identifier: identifier)
                DispatchQueue.main.async {
                    isWorking = false
                    alert = SkinAlert(
                        title: report.isValid ? L10n.tr("Skin is complete") : L10n.tr("Skin needs attention"),
                        message: report.isValid
                            ? L10n.tr("Every installed file matches the import.")
                            : report.issues.map { $0.detail }.joined(separator: "\n")
                    )
                }
            } catch {
                DispatchQueue.main.async {
                    isWorking = false
                    alert = SkinAlert(title: L10n.tr("Verify failed"), message: error.localizedDescription)
                }
            }
        }
    }

    private func delete() {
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
                    onChanged()
                    alert = SkinAlert(title: L10n.tr("Skin deleted"),
                                      message: L10n.tr("The package was removed from this device."))
                }
            } catch {
                DispatchQueue.main.async {
                    isWorking = false
                    alert = SkinAlert(title: L10n.tr("Delete failed"), message: error.localizedDescription)
                }
            }
        }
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
        // The skin extensions have no system UTType; the picker accepts any file
        // and the importer validates the ZIP and the info.json. The Lead adds the
        // document type declarations for Files app "Open in" support.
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
