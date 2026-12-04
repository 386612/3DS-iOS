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
            } footer: {
                Text("Skins stay on this device; the app bundles/downloads none. Use only skins you have rights to.").lineLimit(2)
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

// MARK: - Direction selection (visual gallery)

/// Picks the skin used for one screen direction as a pure visual gallery: large
/// artwork previews only, no names, identifiers, badges or explanatory text.
/// Built-in is the first card (the app's own screen arrangement); installed
/// packages follow. The current choice gets an accent border and a checkmark;
/// a package without a layout for this direction is dimmed and not selectable.
/// Screen-reader users still hear the skin name through the accessibility label.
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

    private var columns: [GridItem] {
        // Portrait skins are tall: two preview columns on a phone (more on an
        // iPad). Landscape skins are wide: one large card per row.
        orientation == .portrait
            ? [GridItem(.adaptive(minimum: 150), spacing: 12)]
            : [GridItem(.adaptive(minimum: 280), spacing: 16)]
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                Button {
                    select(nil)
                } label: {
                    SkinGalleryCard(preview: .builtIn,
                                    orientation: orientation,
                                    selected: selectedIdentifier == nil,
                                    enabled: true,
                                    accessibilityName: L10n.tr("Built-in"))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("skin-select-builtin")

                ForEach(skins, id: \.identifier) { skin in
                    let supported = supports(skin)
                    Button {
                        if supported { select(skin.identifier) }
                    } label: {
                        SkinGalleryCard(preview: .skin(skin.identifier),
                                        orientation: orientation,
                                        selected: selectedIdentifier == skin.identifier,
                                        enabled: supported,
                                        accessibilityName: skin.name)
                    }
                    .buttonStyle(.plain)
                    .disabled(!supported)
                    .accessibilityIdentifier("skin-select-" + skin.identifier)
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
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

/// One gallery card: a large direction-specific preview, an accent border and
/// checkmark when selected. No visible title or description (the name is only
/// exposed to VoiceOver).
private struct SkinGalleryCard: View {
    enum Preview: Equatable {
        case builtIn
        case skin(String)
    }

    let preview: Preview
    let orientation: ControlLayoutOrientation
    let selected: Bool
    let enabled: Bool
    let accessibilityName: String

    private var cardHeight: CGFloat {
        orientation == .portrait ? 330 : 200
    }

    var body: some View {
        ZStack {
            SkinGalleryPreview(preview: preview, orientation: orientation)
                .frame(maxWidth: .infinity)
                .frame(height: cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 3)

            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .accessibilityHidden(true)
            }
        }
        .opacity(enabled ? 1 : 0.35)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityName))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text(L10n.tr("Double-tap to use this skin in this direction.")))
    }
}

/// The preview inside one gallery card: the skin's own artwork and screen
/// placeholders for an installed package, or a drawn app-screen arrangement for
/// Built-in. A package the current device/orientation cannot render (or a
/// failed thumbnail) shows a neutral placeholder instead.
private struct SkinGalleryPreview: View {
    let preview: SkinGalleryCard.Preview
    let orientation: ControlLayoutOrientation

    var body: some View {
        GeometryReader { proxy in
            let stage = CGSize(width: max(proxy.size.width, 1),
                               height: max(proxy.size.height, 1))
            Group {
                switch preview {
                case .builtIn:
                    BuiltInSkinPreview(orientation: orientation)
                case .skin(let identifier):
                    if let source = ControllerSkins.shared.previewSource(identifier: identifier,
                                                                          orientation: orientation,
                                                                          stage: stage) {
                        SkinLayoutPreview(layout: source.layout,
                                          packageDirectory: source.packageDirectory)
                    } else {
                        galleryPlaceholder
                    }
                }
            }
        }
        .background(Color.black)
    }

    private var galleryPlaceholder: some View {
        ZStack {
            Color.black
            Image(systemName: "rectangle.dashed")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.secondary)
        }
    }
}

/// Drawn preview of the app's own (no skin) screen arrangement, so Built-in is
/// recognisable in the gallery without any label.
private struct BuiltInSkinPreview: View {
    let orientation: ControlLayoutOrientation

    private let topAspect: CGFloat = 400.0 / 240.0
    private let bottomAspect: CGFloat = 320.0 / 240.0

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = max(proxy.size.height, 1)
            ZStack {
                Color.black
                if orientation == .portrait {
                    let widthScale = min(height * 0.85, width * 1.6)
                    VStack(spacing: max(6, widthScale * 0.025)) {
                        screen(width: widthScale * 0.74,
                               aspect: topAspect)
                        screen(width: widthScale * 0.58,
                               aspect: bottomAspect)
                    }
                } else {
                    let gap = max(8, width * 0.025)
                    let available = max(width * 0.9 - gap, 1)
                    let screenHeight = available / (topAspect + bottomAspect)
                    HStack(spacing: gap) {
                        screen(width: screenHeight * topAspect,
                               aspect: topAspect)
                        screen(width: screenHeight * bottomAspect,
                               aspect: bottomAspect)
                    }
                }
            }
        }
    }

    private func screen(width: CGFloat, aspect: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(white: 0.16))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .frame(width: width, height: width / aspect)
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
