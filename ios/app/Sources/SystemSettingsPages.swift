//
//  SystemSettingsPages.swift
//  3ds2apple
//
//  0.5.0-beta1 settings pages that the first version did not have: the redone
//  System page (the emulated console's own region/country/language, system clock
//  and birthday), the country picker and the Camera page (a still picture for
//  the emulated cameras, or none).
//
//  Style: the same inset-grouped Settings cards as SettingsPages.swift; every
//  row uses the shared SettingsRowShell / SettingsChoiceRow / SettingsNavigationRow
//  helpers from that file. Text is localized through Localizable.strings / L10n.
//
//  Every value these pages write is read by the runtime while a system loads
//  (the C ABI setters in SystemSettingsBridge), so the pages say "applies after
//  the game is reloaded" where that matters. A change never restarts a running
//  game by itself.
//

import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - System

/// The emulated console's own data (0.5.0-beta1): region, country, language,
/// birthday and the system clock. The old page (appearance, device/version
/// facts) is gone: appearance moved to General and the device facts to Other.
struct SystemSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    var body: some View {
        SettingsPageScaffold(title: "System") {
            // 0.5.0 final: emulate a New Nintendo 3DS instead of an Old 3DS.
            Section {
                SettingsToggleRow(
                    title: "New 3DS mode",
                    description: "Emulate a New Nintendo 3DS instead of an Old 3DS. Applies after the game is reloaded.",
                    isOn: persistedBinding(settings, \.new3DSMode)
                )
                .accessibilityIdentifier("settings-new3ds-mode")
            } header: {
                Text("Emulation")
            }

            // 0.5.0 final: the character set of the bundled shared font the
            // console's own text uses (Japanese JIS X 0208 or Simplified Chinese
            // GB2312 for Chinese fan translations).
            Section {
                SettingsChoiceRow(
                    title: "Shared font language",
                    description: "The character set of the bundled font the console's own text uses.",
                    hint: settings.sharedFontLanguage.detail,
                    choices: SharedFontLanguage.allCases,
                    selection: persistedBinding(settings, \.sharedFontLanguage),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-shared-font-language")

                // 0.5.0 final: the user's own 3DS shared font block. The app
                // never bundles this file; it only copies the user's own
                // shared_font.bin and points the runtime at it with
                // ZAKURO_SHARED_FONT_BLOCK, which takes priority over the
                // bundled Noto subsets.
                SettingsInfoRow(
                    title: "Console font file",
                    value: consoleFontStatusValue,
                    description: LocalizedStringKey(consoleFontDescription)
                )
                .accessibilityIdentifier("settings-console-font-status")

                SettingsActionRow(
                    title: "Import console font file",
                    description: "Import your own 3ds shared_font.bin (about 3 MB). The app never bundles or downloads this file.",
                    systemImage: "square.and.arrow.down",
                    identifier: "settings-console-font-import"
                ) {
                    consoleFontError = nil
                    isConsoleFontImporterPresented = true
                }

                if consoleFontStatus.isValid {
                    SettingsActionRow(
                        title: "Remove console font file",
                        description: "Delete the imported file and use the bundled shared font again.",
                        systemImage: "trash",
                        identifier: "settings-console-font-remove"
                    ) {
                        removeConsoleFont()
                    }
                }

                SettingsToggleRow(
                    title: "Use console font file",
                    description: "Uses your own shared_font.bin for all console text, in place of the bundled fonts. Applies after the app is restarted.",
                    restartRequired: true,
                    hint: consoleFontStatus.isValid ? nil : L10n.tr("Import a console font file first."),
                    isOn: persistedBinding(settings, \.useConsoleFontFile)
                )
                .disabled(!consoleFontStatus.isValid)
                .opacity(consoleFontStatus.isValid ? 1 : 0.55)
                .accessibilityIdentifier("settings-console-font-toggle")
            } header: {
                Text("Shared font")
            } footer: {
                Text("The home menu, applets and titles draw their own text with this character set. A console font file you import takes priority over the bundled fonts. The runtime reads these fonts once per app launch: changes apply after the app is restarted.")
            }

            Section {
                SettingsChoiceRow(
                    title: "Region",
                    description: "The console region the game sees.",
                    hint: settings.region.detail,
                    choices: SystemRegion.allCases,
                    selection: persistedBinding(settings, \.region),
                    label: { $0.displayValue }
                )
                .accessibilityIdentifier("settings-system-region")

                SettingsNavigationRow(
                    title: "Country / Region",
                    description: "The console country code the games read.",
                    identifier: "settings-system-country"
                ) {
                    CountryPickerPage(settings: settings)
                }

                SettingsChoiceRow(
                    title: "Language",
                    description: "The console language; independent of the region.",
                    choices: SystemLanguage.allCases,
                    selection: persistedBinding(settings, \.consoleLanguage),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-system-language")
            } header: {
                Text("Profile data")
            } footer: {
                Text("These are the emulated console's own settings. They apply after the game is reloaded.")
            }

            // 0.5.0 final console profile: the cfg user name, the MAC address the
            // shared config page reports and the read-only device ID.
            Section {
                SystemTextEntryRow(
                    title: "User name",
                    hint: L10n.tr("Up to 10 characters, like the console's own user name. Applies after the game is reloaded."),
                    placeholder: SystemProfile.usernameDefault,
                    text: usernameBinding,
                    keyboardType: .default,
                    capitalization: .sentences,
                    identifier: "settings-system-username"
                )

                SystemTextEntryRow(
                    title: "MAC address",
                    hint: macHint,
                    placeholder: SystemProfile.macDefault,
                    text: macBinding,
                    keyboardType: .asciiCapable,
                    capitalization: .characters,
                    identifier: "settings-system-mac"
                )

                SettingsInfoRow(
                    title: "Device ID",
                    value: consoleIDText,
                    description: "Read-only: the console's own 64-bit device ID."
                )
                .accessibilityIdentifier("settings-system-device-id")
            } header: {
                Text("Console profile")
            } footer: {
                Text("The user name and MAC address the emulated console reports, and its read-only device ID. Changes apply after the game is reloaded.")
            }

            // 0.5.0 final play coins / step counter: written into the shared
            // extdata and returned by ptm; both apply to the next load.
            Section {
                SystemNumberEntryRow(
                    title: "Play coins",
                    description: L10n.tr("0 to 300 coins, the console's own limit. Applies after the game is reloaded."),
                    value: playCoinsBinding,
                    range: SystemProfile.playCoinsRange,
                    identifier: "settings-system-play-coins"
                )

                SystemNumberEntryRow(
                    title: "Steps per hour",
                    description: L10n.tr("0 to 65535 steps per hour, the value the console's step counter reports. Applies after the game is reloaded."),
                    value: stepsPerHourBinding,
                    range: SystemProfile.stepsPerHourRange,
                    identifier: "settings-system-steps-per-hour"
                )
            } header: {
                Text("Play coins & step counter")
            } footer: {
                Text("The console writes the play coins into gamecoin.dat and reports the step counter through ptm. Both apply after the game is reloaded; a running game keeps the values it started with.")
            }

            Section {
                SettingsChoiceRow(
                    title: "Month",
                    description: "The birthday the console reports to games and the eShop.",
                    choices: Array(SystemBirthday.months),
                    selection: persistedBinding(settings, \.birthdayMonth),
                    label: { SystemBirthday.monthTitle($0) }
                )
                .accessibilityIdentifier("settings-birthday-month")

                SettingsChoiceRow(
                    title: "Day",
                    description: "The day of the month; the console table has no year.",
                    choices: Array(SystemBirthday.days),
                    selection: persistedBinding(settings, \.birthdayDay),
                    label: { "\($0)" }
                )
                .accessibilityIdentifier("settings-birthday-day")
            } header: {
                Text("Birthday")
            }

            Section {
                SettingsChoiceRow(
                    title: "System clock type",
                    description: "Device clock follows this iPhone/iPad; the simulated clock is a fixed time you choose.",
                    choices: SystemClockType.allCases,
                    selection: persistedBinding(settings, \.clockType),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-system-clock-type")

                if settings.clockType == .simulated {
                    DatePicker(
                        selection: simulatedClockBinding,
                        displayedComponents: [.date, .hourAndMinute]
                    ) {
                        Text("Date and time")
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("settings-system-clock-date")
                }
            } header: {
                Text("Device clock")
            } footer: {
                Text("The console reads the clock when a game loads; a running game keeps the time it started with.")
            }
        }
        .onAppear {
            // The device ID is read from the runtime (zk_console_id), never
            // stored: it is a fact about the configured console.
            consoleIDState = SystemSettingsBridge.consoleIDText()
            refreshConsoleFontStatus()
        }
        .fileImporter(isPresented: $isConsoleFontImporterPresented,
                      allowedContentTypes: [UTType(filenameExtension: "bin") ?? .data],
                      allowsMultipleSelection: false) { result in
            importConsoleFont(result)
        }
    }

    private var simulatedClockBinding: Binding<Date> {
        Binding(
            get: { settings.simulatedClockDate },
            set: { newValue in
                settings.simulatedClockDate = newValue
                settings.persist()
            }
        )
    }

    // MARK: - Console profile (0.5.0 final)

    /// The user name is stored already clamped to the console's 10 UTF-16 units.
    private var usernameBinding: Binding<String> {
        Binding(
            get: { settings.username },
            set: { newValue in
                settings.username = SystemProfile.sanitizedUsername(newValue)
                settings.persist()
            }
        )
    }

    private var macBinding: Binding<String> {
        Binding(
            get: { settings.macAddress },
            set: { newValue in
                settings.macAddress = newValue
                settings.persist()
            }
        )
    }

    private var playCoinsBinding: Binding<Int> {
        Binding(
            get: { settings.playCoins },
            set: { newValue in
                settings.playCoins = SystemProfile.clampedPlayCoins(newValue)
                settings.persist()
            }
        )
    }

    private var stepsPerHourBinding: Binding<Int> {
        Binding(
            get: { settings.stepsPerHour },
            set: { newValue in
                settings.stepsPerHour = SystemProfile.clampedStepsPerHour(newValue)
                settings.persist()
            }
        )
    }

    /// Explains an invalid MAC while it is being edited; the runtime only gets
    /// the canonical value (an invalid stored value falls back to the default).
    private var macHint: String {
        let trimmed = settings.macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, SystemProfile.normalizedMAC(settings.macAddress) == nil {
            return L10n.tr("Enter six hex bytes, like 40:F4:07:00:00:01. The runtime keeps the previous address until this is valid.")
        }
        return L10n.tr("Six hex bytes, like 40:F4:07:00:00:01. Applies after the game is reloaded.")
    }

    /// The read-only device ID (zk_console_id), refreshed when the page opens.
    private var consoleIDText: String { consoleIDState }

    @State private var consoleIDState = SystemProfile.formattedConsoleID(0)

    // MARK: - Console font file (0.5.0 final)

    @State private var consoleFontStatus: ConsoleFontFileStatus = .missing
    @State private var consoleFontError: String? = nil
    @State private var isConsoleFontImporterPresented = false

    /// The status row's value: missing, invalid with the reason, or the loaded
    /// file's size and payload size.
    private var consoleFontStatusValue: String {
        switch consoleFontStatus {
        case .missing:
            return L10n.tr("No console font file loaded")
        case .invalid(let reason):
            return L10n.format("Invalid: %@", reason)
        case .valid(let file):
            return L10n.format("Loaded (%@, block %@)",
                               StorageFormat.size(UInt64(file.bytes)),
                               StorageFormat.size(UInt64(file.blockSize)))
        }
    }

    /// The status row's description: the import guidance, the last error, or
    /// the ready hint.
    private var consoleFontDescription: String {
        if let consoleFontError { return consoleFontError }
        switch consoleFontStatus {
        case .missing:
            return L10n.tr("Import your own 3ds shared_font.bin (about 3 MB). The app never bundles this file.")
        case .invalid:
            return L10n.tr("The file in Documents/Fonts/shared_font.bin is not a valid 3DS shared font block.")
        case .valid:
            return L10n.tr("Your own shared_font.bin is ready. Turn on Use console font file and restart the app to use it.")
        }
    }

    private func refreshConsoleFontStatus() {
        consoleFontStatus = ConsoleFontFileStore.status(documents: StorageInspector.documentsURL)
        // Never claim the console font is in use when the file is gone or
        // invalid: the runtime would silently fall back to the bundled fonts.
        if settings.useConsoleFontFile, !consoleFontStatus.isValid {
            settings.useConsoleFontFile = false
            settings.persist()
        }
    }

    private func importConsoleFont(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            switch ConsoleFontFileStore.importFile(from: url,
                                                   documents: StorageInspector.documentsURL) {
            case .success:
                consoleFontError = nil
            case .failure(let error):
                consoleFontError = error.message
            }
        case .failure(let error):
            consoleFontError = error.localizedDescription
        }
        refreshConsoleFontStatus()
    }

    private func removeConsoleFont() {
        if let error = ConsoleFontFileStore.remove(documents: StorageInspector.documentsURL) {
            consoleFontError = error
            return
        }
        consoleFontError = nil
        if settings.useConsoleFontFile {
            settings.useConsoleFontFile = false
            settings.persist()
        }
        refreshConsoleFontStatus()
    }
}

/// The console country table as a searchable radio list (133 entries).
struct CountryPickerPage: View {
    @ObservedObject var settings: AppSettings

    @State private var searchText = ""

    private var filteredCountries: [SystemCountry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SystemCountry.all }
        let lowered = query.lowercased()
        return SystemCountry.all.filter { country in
            country.title.lowercased().contains(lowered)
                || country.englishName.lowercased().contains(lowered)
                || country.isoCode.lowercased() == lowered
        }
    }

    var body: some View {
        SettingsPageScaffold(title: "Country / Region") {
            Section {
                ForEach(filteredCountries) { country in
                    Button {
                        settings.countryCode = country.code
                        settings.persist()
                    } label: {
                        HStack(spacing: 8) {
                            Text(country.title)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if country.code == settings.countryCode {
                                Image(systemName: "checkmark")
                                    .font(.body)
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-country-\(country.isoCode)")
                }
            } footer: {
                Text("The country the console reports. It is independent of the region.")
            }
        }
        .searchable(text: $searchText, prompt: Text("Search countries"))
    }
}

// MARK: - Camera

/// Settings -> Camera (0.5.0): the emulated cameras' picture source. Each of the
/// three cameras (inner, outer left, outer right) has its own source (blank, a
/// still picture or this device's real camera), its own picture/device and its
/// own flip. Still pictures live in Documents/Camera and are handed over before
/// a load; the real camera is captured live while the game runs.
struct CameraSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    var body: some View {
        SettingsPageScaffold(title: "Camera") {
            CameraSlotSection(settings: settings,
                              slot: .inner,
                              captureNote: model.cameraCaptureNote,
                              showsFooter: false)
            CameraSlotSection(settings: settings,
                              slot: .outerLeft,
                              captureNote: model.cameraCaptureNote,
                              showsFooter: false)
            CameraSlotSection(settings: settings,
                              slot: .outerRight,
                              captureNote: model.cameraCaptureNote,
                              showsFooter: true)
        }
    }
}

/// One camera's group: its image source, its flip and (for Picture) the chosen
/// picture with the pick/change/remove rows.
private struct CameraSlotSection: View {
    @ObservedObject var settings: AppSettings
    let slot: CameraSlot
    /// Why the live camera is not running (permission, no device), from the
    /// session; nil when it is running or no camera source is selected.
    let captureNote: String?
    let showsFooter: Bool

    @State private var pickerItem: PhotosPickerItem?
    @State private var preview: UIImage?
    @State private var hasPicture = false
    @State private var isImporting = false
    @State private var errorMessage: String?

    private var slotSettings: CameraSlotSettings { settings.cameraSettings[slot] }

    private var sourceBinding: Binding<CameraSource> {
        Binding(
            get: { slotSettings.source },
            set: { newValue in
                var camera = settings.cameraSettings
                camera[slot].source = newValue
                settings.cameraSettings = camera
                settings.persist()
            }
        )
    }

    private var flipBinding: Binding<CameraFlip> {
        Binding(
            get: { slotSettings.flip },
            set: { newValue in
                var camera = settings.cameraSettings
                camera[slot].flip = newValue
                settings.cameraSettings = camera
                settings.persist()
            }
        )
    }

    private var deviceBinding: Binding<CameraDevicePreference> {
        Binding(
            get: { slotSettings.device },
            set: { newValue in
                var camera = settings.cameraSettings
                camera[slot].device = newValue
                settings.cameraSettings = camera
                settings.persist()
            }
        )
    }

    private var cameraAccessDenied: Bool {
        let status = CameraCaptureService.authorizationStatus
        return status == .denied || status == .restricted
    }

    var body: some View {
        Section {
            SettingsChoiceRow(
                title: "Camera image source",
                description: "What this camera sees.",
                hint: slotSettings.source.detail,
                choices: CameraSource.allCases,
                selection: sourceBinding,
                label: { $0.title }
            )
            .accessibilityIdentifier("settings-camera-source-\(slot.rawValue)")

            SettingsChoiceRow(
                title: "Image flip",
                description: "How this camera's picture is turned before the game sees it.",
                hint: slotSettings.flip.detail,
                choices: CameraFlip.allCases,
                selection: flipBinding,
                label: { $0.title }
            )
            .accessibilityIdentifier("settings-camera-flip-\(slot.rawValue)")

            if slotSettings.source == .device {
                // 0.5.0 final: which physical camera this slot captures.
                SettingsChoiceRow(
                    title: "Camera device",
                    description: "Which physical camera this camera uses.",
                    hint: liveCameraHint,
                    choices: CameraCaptureService.availablePreferences(),
                    selection: deviceBinding,
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-camera-device-\(slot.rawValue)")

                SettingsInfoRow(
                    title: "Camera access",
                    value: CameraCaptureService.authorizationText,
                    description: captureNote.map { LocalizedStringKey($0) }
                )
                .accessibilityIdentifier("settings-camera-access-\(slot.rawValue)")

                if cameraAccessDenied {
                    SettingsActionRow(
                        title: "Open Settings",
                        description: "Allow camera access for 3ds2apple in the system Settings app.",
                        systemImage: "gearshape",
                        identifier: "settings-camera-open-settings-\(slot.rawValue)"
                    ) {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }

            if slotSettings.source == .picture {
                if hasPicture, let preview {
                    HStack(alignment: .center, spacing: 12) {
                        Image(uiImage: preview)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(width: 84, height: 63)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .scaleEffect(x: slotSettings.flip.flipsHorizontally ? -1 : 1,
                                         y: slotSettings.flip.flipsVertically ? -1 : 1)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Camera picture")
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text("Shown with the current flip. The runtime gets a copy at each load.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityIdentifier("settings-camera-preview-\(slot.rawValue)")
                }

                PhotosPicker(selection: $pickerItem, matching: .images,
                             photoLibrary: .shared()) {
                    HStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.body)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hasPicture ? "Change picture" : "Choose a picture")
                                .font(.body)
                                .foregroundStyle(Color.accentColor)
                            Text("Pick a photo from this device.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("settings-camera-pick-\(slot.rawValue)")

                if hasPicture {
                    Button(role: .destructive) {
                        CameraFrameStore.shared.removePicture(
                            slot: slot,
                            documents: StorageInspector.documentsURL
                        )
                        refresh()
                    } label: {
                        Text("Remove picture")
                    }
                    .accessibilityIdentifier("settings-camera-remove-\(slot.rawValue)")
                }

                if isImporting {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Reading the picture…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings-camera-error-\(slot.rawValue)")
                }
            }
        } header: {
            Text(slot.title)
        } footer: {
            if showsFooter {
                Text("Each camera can show its own picture, this device's camera live, or a blank frame. A picture applies after the game is reloaded; the live camera starts with the game and stops when it closes. This device captures one physical camera at a time, so when both the inner and an outer camera use the live camera the back camera wins.")
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            importPicture(item)
        }
        .onChange(of: slotSettings.source) { source in
            guard source == .device else { return }
            // First use shows the system camera permission prompt (the
            // Info.plist NSCameraUsageDescription); a denial is explained by
            // the access row, which then offers the Settings shortcut.
            CameraCaptureService.requestAccess { _ in }
        }
    }

    /// The live camera note under the device picker: the chosen physical
    /// camera's name, and the one-camera-at-a-time limit.
    private var liveCameraHint: String? {
        let role = slotSettings.device.resolved(for: slot)
        guard let name = CameraCaptureService.deviceName(for: role) else {
            return L10n.tr("This device does not have that camera; the default camera is used.")
        }
        return L10n.format("Using %@ while the game runs.", name)
    }

    private func refresh() {
        preview = CameraFrameStore.shared.previewImage(
            slot: slot,
            documents: StorageInspector.documentsURL
        )
        hasPicture = CameraFrameStore.shared.hasPicture(
            slot: slot,
            documents: StorageInspector.documentsURL
        )
    }

    private func importPicture(_ item: PhotosPickerItem) {
        isImporting = true
        errorMessage = nil
        Task { @MainActor in
            defer { isImporting = false }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    errorMessage = L10n.tr("That picture could not be read.")
                    return
                }
                let error = CameraFrameStore.shared.importPicture(
                    data,
                    slot: slot,
                    documents: StorageInspector.documentsURL
                )
                if let error {
                    errorMessage = error
                } else {
                    errorMessage = nil
                    refresh()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - System profile rows (0.5.0 final)

/// A text-entry row in the System page's console profile card (user name, MAC
/// address): the label on the left, the text field on the right and a footnote
/// under it. The caller owns validation and persistence through the binding.
private struct SystemTextEntryRow: View {
    let title: LocalizedStringKey
    let hint: String?
    let placeholder: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default
    var capitalization: TextInputAutocapitalization = .sentences
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                TextField(placeholder, text: $text)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(keyboardType)
                    .textInputAutocapitalization(capitalization)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier(identifier)
            }
            if let hint {
                Text(verbatim: hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

/// A numeric-entry row in the System page's play-coins / step-counter card. The
/// text field only accepts digits and the value is clamped to the console's own
/// range while typing; the binding persists it.
private struct SystemNumberEntryRow: View {
    let title: LocalizedStringKey
    let description: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let identifier: String

    @State private var text: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                TextField("0", text: $text)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad)
                    .frame(minWidth: 72, maxWidth: 140)
                    .accessibilityIdentifier(identifier)
                    .onChange(of: text) { newValue in
                        let digits = newValue.filter { $0.isNumber }
                        if digits.isEmpty {
                            value = range.lowerBound
                            if newValue != String(range.lowerBound) {
                                text = String(range.lowerBound)
                            }
                            return
                        }
                        let parsed = Int(digits) ?? range.lowerBound
                        let clamped = min(max(parsed, range.lowerBound), range.upperBound)
                        value = clamped
                        if text != String(clamped) {
                            text = String(clamped)
                        }
                    }
            }
            Text(verbatim: description)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .onAppear {
            text = String(value)
        }
        .onChange(of: value) { newValue in
            if text != String(newValue) {
                text = String(newValue)
            }
        }
    }
}
