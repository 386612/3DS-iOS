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

// MARK: - System

/// The emulated console's own data (0.5.0-beta1): region, country, language,
/// birthday and the system clock. The old page (appearance, device/version
/// facts) is gone: appearance moved to General and the device facts to Other.
struct SystemSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    var body: some View {
        SettingsPageScaffold(title: "System") {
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

/// Settings -> Camera (0.5.0-beta1): the emulated cameras' picture source. Each
/// of the three cameras (inner, outer left, outer right) has its own picture and
/// its own flip; a camera can also stay blank. The picture is copied into
/// Documents/Camera/<camera>.png, decoded to RGBA before a load, flipped by the
/// app and handed to the runtime for that camera. A real camera device is not
/// implemented in this version.
struct CameraSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    var body: some View {
        SettingsPageScaffold(title: "Camera") {
            CameraSlotSection(settings: settings, slot: .inner, showsFooter: false)
            CameraSlotSection(settings: settings, slot: .outerLeft, showsFooter: false)
            CameraSlotSection(settings: settings, slot: .outerRight, showsFooter: true)
        }
    }
}

/// One camera's group: its image source, its flip and (for Picture) the chosen
/// picture with the pick/change/remove rows.
private struct CameraSlotSection: View {
    @ObservedObject var settings: AppSettings
    let slot: CameraSlot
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
                Text("Each camera can show its own picture; a real camera device is supported in a later version. A picture applies after the game is reloaded, and a camera with no picture sees a blank frame.")
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            importPicture(item)
        }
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
