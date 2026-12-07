//
//  SettingsPages.swift
//  3ds2apple
//
//  The category pages of the 0.2.1 settings redesign. Everything here follows
//  the system Settings app: an inset-grouped List card per topic with the
//  system section header/footer styling, an iOS large title on every page, and
//  rows that use the system semantic text colours - body regular weight for a
//  row title (no custom bold or semibold), a footnote secondary explanation and
//  a secondary trailing value. Switches keep the system style, choice rows push
//  a radio selection page and navigation rows stay NavigationLink pushes.
//  Colours are semantic, so light
//  and dark appearance follow the system (Settings -> System -> Appearance can
//  still force one if the user asks for it).
//
//  Page layout: General (speed limit, default speed, turbo, update checks),
//  Layout (screens, the performance overlay and the Metal HUD), System
//  (appearance and the device/version facts), Gamepad (on-screen controls and
//  their subpages), Graphics (resolution/aspect plus the experimental GPU
//  switches), Sound (volume/mute/buffer), Debug (AOT verification and tools),
//  and Other (storage, version, language, About).
//
//  The General page order follows reference screenshots of another emulator's
//  settings app for the order only; every string below is our own and is
//  localized through Localizable.strings / L10n. No code or text was copied
//  from that project (it is GPL and reference-only for this repo).
//
//  The two experimental switches are next-launch settings: App.init applies
//  them before the renderer creates its first device, so the rows say that a
//  restart is required. Every existing settings row keeps its behaviour and
//  accessibility identifier.
//

import Foundation
import SwiftUI
import UIKit

// MARK: - Shared metrics (iOS 26 system Settings look)

/// One place for the system-Settings metrics every page uses: the 29 pt
/// coloured icon tile, its 7 pt corner, the icon/title spacing, the grouped-card
/// corner and the two-line cap on explanations. Keeping these here is what makes
/// the pages (and the in-game menu's card pages) look like one iOS 26 settings
/// app instead of each page carrying its own numbers.
enum SettingsStyle {
    static let iconSize: CGFloat = 29
    static let iconCornerRadius: CGFloat = 7
    static let iconFontSize: CGFloat = 16
    static let iconTitleSpacing: CGFloat = 12
    static let cardCornerRadius: CGFloat = 10
    static let rowSpacing: CGFloat = 12
    static let textSpacing: CGFloat = 2
    /// Explanations are capped at two lines on every settings row/footer.
    static let explanationLineLimit = 2
}

// MARK: - Categories

/// One row of the Settings main page.
enum SettingsCategory: String, CaseIterable, Identifiable, Hashable {
    case general
    case system
    /// 0.5.0-beta1: the emulated cameras' picture source (reference menu order).
    case camera
    case gamepad
    /// 0.5.2: top-level skin management (the old Layout -> Controller skin row
    /// moved here).
    case skin
    case graphics
    case layout
    case sound
    case debug
    case other

    var id: String { rawValue }

    /// The localized row title (and the page's navigation title).
    var title: String {
        switch self {
        case .general: return L10n.tr("General")
        case .system: return L10n.tr("System")
        case .camera: return L10n.tr("Camera")
        case .gamepad: return L10n.tr("Gamepad")
        case .skin: return L10n.tr("Skin management")
        case .graphics: return L10n.tr("Graphics")
        case .layout: return L10n.tr("Layout")
        case .sound: return L10n.tr("Sound")
        case .debug: return L10n.tr("Debug")
        case .other: return L10n.tr("Other")
        }
    }

    /// The white SF Symbol on the main page's rounded-square icon tile.
    var systemImage: String {
        switch self {
        case .general: return "gearshape.fill"
        case .system: return "iphone"
        case .camera: return "camera.fill"
        case .gamepad: return "gamecontroller.fill"
        case .skin: return "paintpalette.fill"
        case .graphics: return "square.grid.2x2.fill"
        case .layout: return "rectangle.split.2x1"
        case .sound: return "speaker.wave.2.fill"
        case .debug: return "chevron.left.forwardslash.chevron.right"
        case .other: return "ellipsis.circle.fill"
        }
    }

    /// The tile colour on the main page, like the system Settings app's icons.
    var iconTint: Color {
        switch self {
        case .general: return .gray
        case .system: return .blue
        case .camera: return .red
        case .gamepad: return .green
        case .skin: return .cyan
        case .graphics: return .purple
        case .layout: return .orange
        case .sound: return .pink
        case .debug: return .indigo
        case .other: return .teal
        }
    }
}

/// Routes one main-page category to its page. The settings are one shared,
/// persisted model, so every page observes the same instance.
struct SettingsCategoryPage: View {
    let category: SettingsCategory
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    var body: some View {
        Group {
            switch category {
            case .general:
                GeneralSettingsPage(settings: settings, model: model)
            case .system:
                SystemSettingsPage(settings: settings, model: model)
            case .camera:
                CameraSettingsPage(settings: settings, model: model)
            case .gamepad:
                // 0.5.0-beta1 (task-28): the whole gamepad page is the
                // ios-controls component; this is the only entry point.
                ControllerGamepadSettingsPage()
            case .skin:
                // 0.5.2: top-level skin management page (import, per-direction
                // selection and delete; the installed list moved out of here).
                SkinSettingsView(settings: settings)
            case .graphics:
                GraphicsSettingsPage(settings: settings, model: model)
            case .layout:
                LayoutSettingsPage(settings: settings, model: model)
            case .sound:
                SoundSettingsPage(settings: settings)
            case .debug:
                DebugSettingsPage(settings: settings, model: model)
            case .other:
                OtherSettingsPage(settings: settings, model: model)
            }
        }

    }
}

// MARK: - Page scaffolding

/// Shared page body: an inset-grouped List with the system large title every
/// Settings page uses. Each page builds its own sections and system headers.
struct SettingsPageScaffold<Content: View>: View {
    let title: LocalizedStringKey
    private let content: () -> Content

    init(title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        List {
            content()
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Rows

/// One settings row: a body-weight title, a footnote explanation and a trailing
/// control, matching a row inside a system Settings grouped card.
struct SettingsRowShell<Control: View>: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let restartRequired: Bool
    let hint: String?
    private let control: Control

    init(
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        restartRequired: Bool = false,
        hint: String? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.description = description
        self.restartRequired = restartRequired
        self.hint = hint
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: SettingsStyle.rowSpacing) {
            VStack(alignment: .leading, spacing: SettingsStyle.textSpacing) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(SettingsStyle.explanationLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                if restartRequired {
                    SettingsRestartBadge()
                        .padding(.top, 1)
                }
                if let hint {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(SettingsStyle.explanationLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A settings row with a trailing switch.
struct SettingsToggleRow: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let restartRequired: Bool
    let hint: String?
    @Binding var isOn: Bool

    init(
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        restartRequired: Bool = false,
        hint: String? = nil,
        isOn: Binding<Bool>
    ) {
        self.title = title
        self.description = description
        self.restartRequired = restartRequired
        self.hint = hint
        self._isOn = isOn
    }

    var body: some View {
        SettingsRowShell(
            title: title,
            description: description,
            restartRequired: restartRequired,
            hint: hint
        ) {
            Toggle(isOn: $isOn) { EmptyView() }
                .labelsHidden()
                .accessibilityLabel(Text(title))
        }
    }
}

/// A settings row that pushes a radio selection page, the system Settings app's
/// way of choosing one value: the row shows the current value in secondary text
/// and the pushed page lists every choice with a blue checkmark on the selected
/// one. Choosing a value updates the binding and stays on the page.
struct SettingsChoiceRow<Choice: Hashable>: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let hint: String?
    let choices: [Choice]
    @Binding var selection: Choice
    let label: (Choice) -> String

    init(
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        hint: String? = nil,
        choices: [Choice],
        selection: Binding<Choice>,
        label: @escaping (Choice) -> String
    ) {
        self.title = title
        self.description = description
        self.hint = hint
        self.choices = choices
        self._selection = selection
        self.label = label
    }

    var body: some View {
        NavigationLink {
            SettingsChoicePage(
                title: title,
                description: description,
                choices: choices,
                selection: $selection,
                label: label
            )
        } label: {
            SettingsRowShell(title: title, description: description, hint: hint) {
                Text(label(selection))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(.plain)
    }
}

/// The radio selection page a choice row pushes: one row per choice with the
/// system blue checkmark on the selected one. Selecting a value updates the
/// setting and keeps the page open, like the system Settings app.
struct SettingsChoicePage<Choice: Hashable>: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let choices: [Choice]
    @Binding var selection: Choice
    let label: (Choice) -> String

    var body: some View {
        SettingsPageScaffold(title: title) {
            Section {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        selection = choice
                    } label: {
                        HStack(spacing: 8) {
                            Text(label(choice))
                                .font(.body)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if choice == selection {
                                Image(systemName: "checkmark")
                                    .font(.body)
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text(description)
            }
        }
    }
}

/// A settings row with a segmented control below the explanation (used for the
/// resolution choices, which read better side by side than in a menu).
struct SettingsSegmentedRow<Choice: Hashable>: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let restartRequired: Bool
    let hint: String?
    let choices: [Choice]
    @Binding var selection: Choice
    let label: (Choice) -> String

    init(
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        restartRequired: Bool = false,
        hint: String? = nil,
        choices: [Choice],
        selection: Binding<Choice>,
        label: @escaping (Choice) -> String
    ) {
        self.title = title
        self.description = description
        self.restartRequired = restartRequired
        self.hint = hint
        self.choices = choices
        self._selection = selection
        self.label = label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRowShell(
                title: title,
                description: description,
                restartRequired: restartRequired,
                hint: hint
            ) {
                Text(label(selection))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Picker(title, selection: $selection) {
                ForEach(choices, id: \.self) { choice in
                    Text(label(choice)).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

/// A settings row with a slider below the explanation and the current value in
/// the trailing position.
struct SettingsSliderRow: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRowShell(title: title, description: description) {
                Text(valueText)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
                .tint(.accentColor)
        }
    }
}

/// A read-only facts row: title on the left, value on the right, optionally
/// with a two-line explanation.
struct SettingsInfoRow: View {
    let title: LocalizedStringKey
    let value: String
    let description: LocalizedStringKey?

    init(title: LocalizedStringKey,
         value: String,
         description: LocalizedStringKey? = nil) {
        self.title = title
        self.value = value
        self.description = description
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsStyle.rowSpacing) {
            VStack(alignment: .leading, spacing: SettingsStyle.textSpacing) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                if let description {
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(SettingsStyle.explanationLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }
}

/// A warning row for settings that can heat the device or drain the battery.
struct SettingsWarningRow: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row that opens another page.
struct SettingsNavigationRow<Destination: View>: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let identifier: String
    private let destination: Destination

    init(
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        identifier: String,
        @ViewBuilder destination: () -> Destination
    ) {
        self.title = title
        self.description = description
        self.identifier = identifier
        self.destination = destination()
    }

    var body: some View {
        NavigationLink {
            destination
        } label: {
            // The List/NavigationLink already draws the disclosure chevron;
            // adding our own made the two chevrons from the user screenshot.
            SettingsRowShell(title: title, description: description) {
                EmptyView()
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// A row that performs an action (export, clear cache).
struct SettingsActionRow: View {
    let title: LocalizedStringKey
    /// Optional: a missing description renders only the action title (the
    /// font page keeps its two operations free of explanatory text).
    let description: LocalizedStringKey?
    let systemImage: String
    let identifier: String
    let isEnabled: Bool
    let action: () -> Void

    init(
        title: LocalizedStringKey,
        description: LocalizedStringKey? = nil,
        systemImage: String,
        identifier: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.description = description
        self.systemImage = systemImage
        self.identifier = identifier
        self.isEnabled = isEnabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: SettingsStyle.rowSpacing) {
                VStack(alignment: .leading, spacing: SettingsStyle.textSpacing) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
                    if let description {
                        Text(description)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(SettingsStyle.explanationLineLimit)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityIdentifier(identifier)
    }
}

/// The small orange note on rows whose setting is read once at launch.
struct SettingsRestartBadge: View {
    var body: some View {
        Text("Restart required")
            .font(.footnote)
            .foregroundStyle(.orange)
    }
}

// MARK: - General

struct GeneralSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession
    @ObservedObject private var updateChecker = UpdateChecker.shared

    var body: some View {
        SettingsPageScaffold(title: "General") {
            Section {
                SettingsToggleRow(
                    title: "Run speed limit",
                    description: "On: capped speed. Off: uncapped — hot, fast drain, muted.",
                    isOn: persistedBinding(settings, \.runSpeedLimit)
                )
                .accessibilityIdentifier("settings-run-speed-limit")

                SettingsChoiceRow(
                    title: "Frame rate limit",
                    description: "Maximum emulation frame rate. 30 fps can reduce workload.",
                    choices: FrameRateCap.allCases,
                    selection: persistedBinding(settings, \.frameCap),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-frame-rate-limit")

                if !settings.runSpeedLimit || !settings.turboLimit {
                    SettingsWarningRow(
                        title: "High power use",
                        message: !settings.runSpeedLimit
                            ? "Unlimited speed: device heats up, battery drains fast, audio muted."
                            : "Turbo limit off: holding Turbo is uncapped — hot, fast drain, muted."
                    )
                    .accessibilityIdentifier("settings-unlimited-warning")
                }

                SettingsChoiceRow(
                    title: "Default speed",
                    description: "Normal speed; 1× is native, higher adds frames.",
                    hint: model.playbackSpeedAutoReduced ? autoReducedText : nil,
                    choices: PlaybackSpeed.allCases,
                    selection: persistedBinding(settings, \.playbackSpeed),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-default-speed")

                SettingsToggleRow(
                    title: "Turbo limit",
                    description: "On: Turbo speed, auto-lowered under 20 fps. Off: uncapped.",
                    isOn: persistedBinding(settings, \.turboLimit)
                )
                .accessibilityIdentifier("settings-turbo-limit")

                SettingsChoiceRow(
                    title: "Turbo speed",
                    description: "Turbo button speed while Turbo limit is on.",
                    choices: [PlaybackSpeed.double, .triple, .quadruple],
                    selection: persistedBinding(settings, \.turboSpeed),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-turbo-speed")
            } header: {
                Text("Speed")
            }

            // 0.5.0-beta1: the old System page's appearance choice moved here
            // (the System page now holds the emulated console's own data).
            Section {
                SettingsChoiceRow(
                    title: "Appearance",
                    description: "Follow the system, or force light/dark.",
                    choices: AppAppearance.allCases,
                    selection: persistedBinding(settings, \.appearance),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-appearance")
            } header: {
                Text("Display")
            }

            Section {
                SettingsToggleRow(
                    title: "Check for updates",
                    description: "Check GitHub on open and daily; notify on a new release.",
                    isOn: persistedBinding(settings, \.checkForUpdates)
                )
                .accessibilityIdentifier("settings-check-for-updates")

                SettingsChoiceRow(
                    title: "Update channel",
                    description: "Stable: full releases only. Beta: pre-releases too.",
                    choices: UpdateChannel.allCases,
                    selection: persistedBinding(settings, \.updateChannel),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-update-channel")

                SettingsInfoRow(
                    title: "Update status",
                    value: updateStatusText,
                    description: LocalizedStringKey(updateStatusDescription)
                )
                .accessibilityIdentifier("settings-update-status")
            } header: {
                Text("Updates")
            }
        }
        .task {
            model.setFrameRateCap(settings.frameCap.rawValue)
            await refreshUpdateStatus()
        }
        .onChange(of: settings.frameCap) { cap in
            model.setFrameRateCap(cap.rawValue)
        }
        .onChange(of: settings.checkForUpdates) { enabled in
            if enabled {
                Task { await refreshUpdateStatus() }
            }
        }
        .onChange(of: settings.updateChannel) { _ in
            Task { await refreshUpdateStatus() }
        }
    }

    private var updateStatusText: String {
        guard settings.checkForUpdates else { return L10n.tr("Not checked yet") }
        switch updateChecker.status {
        case .idle: return L10n.tr("Not checked yet")
        case .checking: return L10n.tr("Checking…")
        case .upToDate(let version): return L10n.format("Up to date (%@)", version)
        case .available(let version): return L10n.format("Update available: %@", version)
        case .failed: return L10n.tr("Check failed")
        }
    }

    private var updateStatusDescription: String {
        guard settings.checkForUpdates else {
            return L10n.tr("Enable Check for updates to look up releases.")
        }
        switch updateChecker.status {
        case .idle:
            return L10n.tr("Enable Check for updates to look up releases.")
        case .checking:
            return L10n.tr("Contacting GitHub…")
        case .upToDate:
            return L10n.tr("This build is the latest release.")
        case .available:
            return L10n.tr("A newer release is available on GitHub.")
        case .failed:
            return L10n.tr("Could not reach GitHub. Try again later.")
        }
    }

    private func refreshUpdateStatus() async {
        guard settings.checkForUpdates else { return }
        await updateChecker.refresh(channel: settings.updateChannel)
    }

    private var autoReducedText: String {
        L10n.format(
            "Lowered automatically from %@ because frames stayed below 20 fps.",
            L10n.speedLabel(settings.playbackSpeed.rawValue)
        )
    }
}

// MARK: - Layout

struct LayoutSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    var body: some View {
        SettingsPageScaffold(title: "Layout") {
            Section {
                // 0.5.1 second UI round (user screenshot 2): the card follows the
                // requested 1-8 order:
                //   1 screen direction, 2 landscape layout, 3 rotate clockwise,
                //   4 portrait layout, 5 small-screen position,
                //   6 landscape custom layout, 7 portrait custom layout,
                //   8 controller skin.
                // The old "Orientation lock" row is gone: the same interface
                // direction setting is now the first row, "Screen direction"
                // (Auto/Portrait/Landscape, stored as UI.screenDirection). The old
                // four-way "Screen rotation" row is replaced by the clockwise
                // switch. The "Swap screens" row is removed from this page only;
                // the feature stays in the in-game menu, hotkeys and per-game
                // overrides.
                SettingsChoiceRow(
                    title: "Screen direction",
                    description: "Follow the device orientation, or stay portrait/landscape.",
                    choices: ScreenDirection.allCases,
                    selection: persistedBinding(settings, \.screenDirection),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-screen-direction")

                SettingsChoiceRow(
                    title: "Landscape screen layout",
                    description: "How the two screens are arranged in landscape.",
                    choices: LandscapeScreenLayout.allCases,
                    selection: persistedBinding(settings, \.landscapeScreenLayout),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-screen-layout")

                SettingsToggleRow(
                    title: "Rotate screen clockwise",
                    description: "Turn the picture 90° clockwise.",
                    isOn: persistedBinding(settings, \.rotateScreenClockwise)
                )
                .accessibilityIdentifier("settings-rotate-clockwise")

                SettingsChoiceRow(
                    title: "Portrait screen layout",
                    description: "How the two screens are arranged when the device is portrait.",
                    choices: PortraitScreenLayout.allCases,
                    selection: persistedBinding(settings, \.portraitScreenLayout),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-portrait-screen-layout")

                SettingsChoiceRow(
                    title: "Small screen position",
                    description: "Where the small screen sits in the Large screen layout.",
                    hint: smallScreenPositionHint,
                    choices: SmallScreenPosition.allCases,
                    selection: persistedBinding(settings, \.smallScreenPosition),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-small-screen-position")

                SettingsNavigationRow(
                    title: "Landscape custom layout",
                    description: "Place both screens by percentage.",
                    identifier: "custom-layout-landscape"
                ) {
                    CustomScreenLayoutValuesView(settings: settings, orientation: .landscape)
                }

                SettingsNavigationRow(
                    title: "Portrait custom layout",
                    description: "Place both screens by percentage.",
                    identifier: "custom-layout-portrait"
                ) {
                    CustomScreenLayoutValuesView(settings: settings, orientation: .portrait)
                }

            } header: {
                Text("Screens")
            }

            Section {
                SettingsNavigationRow(
                    title: "Performance overlay",
                    description: "Frame rate, frame time, speed and memory over the game.",
                    identifier: "settings-performance-overlay"
                ) {
                    PerformanceOverlaySettingsView(settings: settings)
                }

                SettingsToggleRow(
                    title: "System Metal HUD",
                    description: "Apple's GPU performance overlay on the presented Metal layer.",
                    hint: hudUnavailableText,
                    isOn: persistedBinding(settings, \.systemMetalHUD)
                )
                .accessibilityIdentifier("settings-system-metal-hud")
            } header: {
                Text("Performance monitoring")
            }
        }
    }

    /// The small-screen place only changes the landscape "Large screen" layout;
    /// elsewhere the row says so instead of pretending it applies.
    private var smallScreenPositionHint: String? {
        guard settings.landscapeScreenLayout != .large else { return nil }
        return L10n.tr("Only the Large screen landscape layout uses this place.")
    }

    /// Why the system Metal HUD switch cannot work right now, if it cannot.
    private var hudUnavailableText: String? {
        if !model.buildEnablesSystemMetalHUD {
            return L10n.tr("No Metal HUD in this build; rebuild the shell with scripts/build-ios-app.sh.")
        }
        if settings.systemMetalHUD && model.isRuntimeLoaded && !model.displayPath.usesMetalLayer {
            return L10n.tr("The game uses the CPU readback path, so the HUD has no Metal layer.")
        }
        return nil
    }
}

// MARK: - Performance overlay

/// The performance overlay page (0.2.1-beta4). It replaces the old FPS pill
/// row: two groups, Visibility (the master switch, the background behind the
/// text and the place on screen, which pushes a radio selection page) and
/// Information (one switch per line the overlay can show).
///
/// The page order follows reference screenshots of another emulator's settings
/// app; every string here is our own and is localized through
/// Localizable.strings / L10n. Since 0.2.2-beta3 the shipped default is off with
/// only the frame-rate line on (an install still on the old default combination
/// is migrated once in AppSettings.init). The overlay itself is drawn by
/// GameView; this page only stores the choices in AppSettings.
struct PerformanceOverlaySettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        SettingsPageScaffold(title: "Performance overlay") {
            Section {
                SettingsToggleRow(
                    title: "Enable performance overlay",
                    description: "Draw the overlay over the game picture.",
                    isOn: persistedBinding(settings, \.performanceOverlayEnabled)
                )
                .accessibilityIdentifier("settings-performance-overlay-enabled")

                SettingsToggleRow(
                    title: "Overlay background",
                    description: "Add a background behind the overlay so it is easier to read.",
                    isOn: persistedBinding(settings, \.performanceOverlayBackground)
                )
                .accessibilityIdentifier("settings-performance-overlay-background")

                SettingsChoiceRow(
                    title: "Overlay position",
                    description: "Which place over the game the overlay uses.",
                    choices: PerformanceOverlayPosition.allCases,
                    selection: persistedBinding(settings, \.performanceOverlayPosition),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-performance-overlay-position")
            } header: {
                Text("Visibility")
            }

            Section {
                SettingsToggleRow(
                    title: "Show frame rate",
                    description: "Show the current frames per second.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowFPS)
                )
                .accessibilityIdentifier("settings-performance-overlay-fps")

                SettingsToggleRow(
                    title: "Show frame time",
                    description: "Show how long the current frame took to draw.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowFrameTime)
                )
                .accessibilityIdentifier("settings-performance-overlay-frame-time")

                SettingsToggleRow(
                    title: "Show speed",
                    description: "Show the emulation speed as a percentage of real time.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowSpeed)
                )
                .accessibilityIdentifier("settings-performance-overlay-speed")

                SettingsToggleRow(
                    title: "Show app memory usage",
                    description: "Show how much memory the emulator is using.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowProcessMemory)
                )
                .accessibilityIdentifier("settings-performance-overlay-process-memory")

                SettingsToggleRow(
                    title: "Show available memory",
                    description: "Show how much memory the device still has free.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowAvailableMemory)
                )
                .accessibilityIdentifier("settings-performance-overlay-available-memory")

                SettingsToggleRow(
                    title: "Show CPU usage",
                    description: "Show this app’s CPU usage as a percentage of total device CPU capacity.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowCPU)
                )
                .accessibilityIdentifier("settings-performance-overlay-cpu")

                SettingsToggleRow(
                    title: "Show GPU workload estimate",
                    description: "Estimate the emulated GPU command workload against a 60 fps frame budget. This is not physical Metal GPU utilization.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowGPU)
                )
                .accessibilityIdentifier("settings-performance-overlay-gpu")

                SettingsToggleRow(
                    title: "Show SoC and battery temperatures",
                    description: "Show average PMU die and battery sensor temperatures. Requires private iOS sensor access.",
                    isOn: persistedBinding(settings, \.performanceOverlayShowTemperature)
                )
                .accessibilityIdentifier("settings-performance-overlay-temperature")
            } header: {
                Text("Information")
            }
        }
    }
}

// MARK: - Other

/// Storage, version, language and the About page (moved from System in
/// 0.1.7-beta5; the main category is now called Other with an ellipsis icon).
struct OtherSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    @State private var storage = StorageSnapshot.empty

    var body: some View {
        SettingsPageScaffold(title: "Other") {
            Section {
                SettingsInfoRow(
                    title: "Installed games",
                    value: StorageFormat.size(storage.gamesBytes)
                )
                SettingsInfoRow(
                    title: "Save data",
                    value: StorageFormat.size(storage.saveDataBytes)
                )
                if storage.romBytes > 0 {
                    // 0.1.x shell cartridges: only present on an updated install.
                    SettingsInfoRow(
                        title: "Legacy game files",
                        value: StorageFormat.size(storage.romBytes)
                    )
                }
                SettingsInfoRow(
                    title: "App logs",
                    value: StorageFormat.size(storage.logBytes)
                )
                SettingsInfoRow(
                    title: "Skins",
                    value: storage.skinCount == 0
                        ? StorageFormat.size(0)
                        : StorageFormat.size(storage.skinBytes),
                    description: storage.skinCount == 0
                        ? nil
                        : LocalizedStringKey(L10n.format("%ld skin(s)", storage.skinCount))
                )
            } header: {
                Text("Storage")
            }

            // 0.5.0-beta1: the device/version facts moved here from the old
            // System page (which now holds the emulated console's own data).
            Section {
                SettingsInfoRow(
                    title: "Device",
                    value: UIDevice.current.model,
                    description: "The device this build is running on."
                )
                .accessibilityIdentifier("settings-device")

                SettingsInfoRow(
                    title: "System version",
                    value: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
                )
                .accessibilityIdentifier("settings-system-version")

                SettingsInfoRow(
                    title: "App version",
                    value: versionText
                )
                .accessibilityIdentifier("settings-app-version")

                SettingsInfoRow(
                    title: "Package",
                    value: packageVersionText
                )
                .accessibilityIdentifier("settings-package-version")

                SettingsInfoRow(title: "Version", value: versionText)
                SettingsInfoRow(title: "Language", value: L10n.languageSummary)
            } header: {
                Text("Device")
            }

            Section {
                SettingsNavigationRow(
                    title: "About",
                    description: "App version, links, acknowledgements and the legal notice.",
                    identifier: "settings-about"
                ) {
                    AboutView(model: model)
                }
            }
        }
        .onAppear(perform: refreshStorage)
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return L10n.format("Version %@ · build %@", version, build)
    }

    /// The package label the build script writes next to the version (e.g.
    /// "0.5.0-beta1"); moved here with the other device facts from the old
    /// System page in 0.5.0-beta1.
    private var packageVersionText: String {
        Bundle.main.object(forInfoDictionaryKey: "ThreeDS2ApplePackageVersion") as? String
            ?? L10n.tr("Unknown")
    }

    private func refreshStorage() {
        DispatchQueue.global(qos: .userInitiated).async {
            let snapshot = StorageInspector.snapshot()
            DispatchQueue.main.async {
                self.storage = snapshot
            }
        }
    }

}

// MARK: - Graphics

/// Settings -> Graphics (0.5.0-beta1 rework): the internal resolution (auto /
/// native / 2x...8x), the global texture sampler override, the right-eye
/// toggle, the Custom textures sub-page and the disk shader cache entry that
/// moved here from Other.
///
/// Every row that the runtime reads while it loads a system says "applies after
/// the game is reloaded".
struct GraphicsSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    @State private var cacheBytes: UInt64 = 0
    @State private var isClearCacheConfirmationPresented = false

    var body: some View {
        SettingsPageScaffold(title: "Graphics") {
            Section {
                SettingsChoiceRow(
                    title: "Internal resolution",
                    description: "Applies while paused",
                    choices: RenderResolution.selectableCases,
                    selection: persistedBinding(settings, \.renderResolution),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-resolution")

                SettingsToggleRow(
                    title: "Integer scaling",
                    description: "Whole-pixel scaling for the picture; presets only.",
                    isOn: persistedBinding(settings, \.integerScale)
                )
                .accessibilityIdentifier("settings-integer-scaling")
            } header: {
                Text("Display")
            }

            Section {
                SettingsChoiceRow(
                    title: "Texture sampling",
                    description: "Overrides the sampler filter the game asks for.",
                    hint: settings.textureSampling.detail,
                    choices: TextureSampling.allCases,
                    selection: persistedBinding(settings, \.textureSampling),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-texture-sampling")

                SettingsToggleRow(
                    title: "Disable right eye rendering",
                    description: "Render the left eye only; the 3D stays off. Applies after the game is reloaded.",
                    isOn: persistedBinding(settings, \.disableRightEye)
                )
                .accessibilityIdentifier("settings-disable-right-eye")
            } header: {
                Text("3D and textures")
            }

            Section {
                SettingsNavigationRow(
                    title: "Custom textures",
                    description: "Installed replacement texture packs; enable or disable one per game.",
                    identifier: "settings-custom-textures"
                ) {
                    CustomTexturesPage()
                }
            } header: {
                Text("Textures")
            }

            Section {
                SettingsInfoRow(
                    title: "Disk shader cache",
                    value: cacheBytes == 0
                        ? L10n.tr("Empty")
                        : StorageFormat.size(cacheBytes),
                    description: "Compiled pipelines are cached, so later loads and first uses skip the compiles."
                )
                .accessibilityIdentifier("settings-shader-cache")

                SettingsActionRow(
                    title: "Clear graphics pipeline cache",
                    description: "Rebuilt next load (one slow load); saves untouched.",
                    systemImage: "trash",
                    identifier: "settings-clear-cache",
                    isEnabled: !model.isRuntimeActive
                ) {
                    isClearCacheConfirmationPresented = true
                }
            } header: {
                Text("Shader cache")
            } footer: {
                if model.isRuntimeActive {
                    Text("Available when no game is running.")
                }
            }

            Section {
                SettingsToggleRow(
                    title: "GPU vertex shading",
                    description: "Default: vertex stage on GPU; fastest for heavy scenes. Restart to apply.",
                    restartRequired: true,
                    isOn: persistedBinding(settings, \.gpuVertexShaders)
                )
                .accessibilityIdentifier("settings-gpu-vertex-shaders")

                SettingsToggleRow(
                    title: "Precise shading",
                    description: "Experimental: precise fragment math; needs restart.",
                    restartRequired: true,
                    isOn: persistedBinding(settings, \.preciseShading)
                )
                .accessibilityIdentifier("settings-precise-shading")
            } header: {
                Text("Experimental")
            }

            // 0.2.2: the six renderer optimisations are their own section (not
            // an Advanced sub-page): all off, Experimental and next-launch. The
            // order is the risk order from the R&D contract, lowest first.
            Section {
                ForEach(AdvancedGraphics.Toggle.allCases) { toggle in
                    SettingsToggleRow(
                        title: LocalizedStringKey(toggle.titleKey),
                        description: LocalizedStringKey(toggle.descriptionKey),
                        restartRequired: true,
                        isOn: advancedGraphicsBinding(toggle)
                    )
                    .accessibilityIdentifier(toggle.accessibilityIdentifier)
                }
                Button {
                    resetAdvancedGraphics()
                } label: {
                    Text("Reset")
                }
                .accessibilityIdentifier("settings-graphics-advanced-reset")
            } header: {
                Text("Renderer optimisations")
            } footer: {
                Text("Six renderer switches, off by default; relaunch applies. Turn off one by one if graphics differ.").lineLimit(2)
            }

            if model.isRuntimeLoaded {
                Section {
                    SettingsInfoRow(
                        title: "Active path",
                        value: model.displayPath.title
                    )
                    .accessibilityIdentifier("settings-active-path")
                }
            }
        }
        .onAppear(perform: refreshStatus)
        .alert("Clear the graphics pipeline cache?", isPresented: $isClearCacheConfirmationPresented) {
            Button("Clear", role: .destructive) {
                clearPipelineCache()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Rebuilt next load (one slow load); saves untouched.")
        }
    }

    // MARK: - Status

    private func refreshStatus() {
        cacheBytes = StorageInspector.snapshot().cacheBytes
    }

    private func clearPipelineCache() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = StorageInspector.clearPipelineCache()
            let bytes = StorageInspector.snapshot().cacheBytes
            DispatchQueue.main.async {
                self.cacheBytes = bytes
            }
        }
    }

    // MARK: - Resolution text

    // MARK: - Experimental renderer switches

    /// One of the six experimental renderer switches. The group is one Codable
    /// value: each toggle writes the whole group back through AppSettings and
    /// persists it, so the six stay consistent.
    private func advancedGraphicsBinding(_ toggle: AdvancedGraphics.Toggle) -> Binding<Bool> {
        Binding(
            get: { toggle.isEnabled(in: settings.advancedGraphics) },
            set: { enabled in
                var options = settings.advancedGraphics
                toggle.setEnabled(enabled, in: &options)
                settings.advancedGraphics = options
                settings.persist()
            }
        )
    }

    /// Reset writes the shipped default (all six off). The renderer already read
    /// the previous state, so the app has to be relaunched for the reset to take
    /// effect; every row shows the restart badge.
    private func resetAdvancedGraphics() {
        settings.advancedGraphics = .none
        settings.persist()
        AppLog.log("[3ds2apple] settings: reset the six experimental renderer optimisations to off")
    }
}

// MARK: - Sound

struct SoundSettingsPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        SettingsPageScaffold(title: "Sound") {
            Section {
                SettingsSliderRow(
                    title: "Volume",
                    description: "Game audio volume.",
                    valueText: settingsPercentText(settings.audioVolume),
                    value: persistedBinding(settings, \.audioVolume),
                    range: 0...1,
                    step: 0.05
                )
                .accessibilityIdentifier("settings-volume")

                SettingsToggleRow(
                    title: "Mute",
                    description: "Silence all game audio.",
                    isOn: persistedBinding(settings, \.audioMuted)
                )
                .accessibilityIdentifier("settings-mute")

                SettingsChoiceRow(
                    title: "Buffer size",
                    description: "Latency vs dropouts; change restarts audio once.",
                    choices: AudioBufferSize.allCases,
                    selection: persistedBinding(settings, \.audioBuffer),
                    label: { $0.title }
                )
                .accessibilityIdentifier("settings-buffer-size")
            } header: {
                Text("Audio")
            }
        }
    }
}

// MARK: - Log category settings

/// Dedicated subpage for independent diagnostic log filters.
struct LogSettingsPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        SettingsPageScaffold(title: "Logging") {
            Section {
                ForEach(LogCategory.allCases, id: \.self) { category in
                    SettingsToggleRow(
                        title: LocalizedStringKey(category.title),
                        description: LocalizedStringKey(category.description),
                        isOn: Binding(
                            get: { settings.enabledLogCategories.contains(category) },
                            set: { enabled in
                                if enabled {
                                    settings.enabledLogCategories.insert(category)
                                } else {
                                    settings.enabledLogCategories.remove(category)
                                }
                                settings.persist()
                                AppLog.shared.setEnabledCategories(settings.enabledLogCategories)
                            }
                        )
                    )
                    .accessibilityIdentifier("settings-log-category-\(category.rawValue)")
                }
            } footer: {
                Text("Each category is independent. When all are OFF, no logs are captured or written.")
            }
        }
    }
}

// MARK: - Debug

struct DebugSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: ROMSession

    @State private var shareItem: SettingsShareItem?
    /// "Saved to Documents/<path>" after an export (and kept up to date when a
    /// path is copied).
    @State private var diagnosticsHint: String?
    /// Documents-relative path of the last diagnostics export, if one was made
    /// in this session (Settings -> Debug -> Copy diagnostics path).
    @State private var lastDiagnosticsPath: String?
    /// "Copied to the clipboard" feedback for the copy rows.
    @State private var clipboardHint: String?

    var body: some View {
        SettingsPageScaffold(title: "Debug") {
            // Read-only proof that the loaded game really executes AOT code: the
            // build's linked-code state, the runtime's recompiled flag and the
            // interpreted percentage it reports (see AOTDiagnostics).
            Section {
                SettingsInfoRow(
                    title: "AOT status",
                    value: model.aotStatus.title
                )
                .accessibilityIdentifier("settings-aot-status")
                SettingsInfoRow(
                    title: "AOT coverage",
                    value: settingsAOTPercentText(model.aotDiagnostics.aotPercent)
                )
                .accessibilityIdentifier("settings-aot-coverage")
                SettingsInfoRow(
                    title: "Interpreted code",
                    value: settingsAOTPercentText(model.aotDiagnostics.interpretedPercent)
                )
                .accessibilityIdentifier("settings-aot-interpreted")
                if let fallbacks = model.aotDiagnostics.instructionFallbacks {
                    SettingsInfoRow(
                        title: "Instruction fallbacks",
                        value: L10n.format("%ld", fallbacks)
                    )
                    .accessibilityIdentifier("settings-aot-fallbacks")
                }
            } header: {
                Text("AOT verification")
            }

            Section {
                SettingsNavigationRow(
                    title: "Save Manager",
                    description: "Battery saves and instant save states for each game.",
                    identifier: "settings-save-manager"
                ) {
                    SaveManagerView(model: model, saveStates: model.saveStates)
                }

                SettingsNavigationRow(
                    title: "CPU profiler",
                    description: "Record where the frame time goes while a game runs.",
                    identifier: "settings-cpu-profiler"
                ) {
                    CPUProfilerView(model: model)
                }
            } header: {
                Text("Tools")
            }

            Section {
                SettingsNavigationRow(
                    title: "Logging",
                    description: "Choose which diagnostic log categories are collected.",
                    identifier: "settings-logging"
                ) {
                    LogSettingsPage(settings: settings)
                }
            } header: {
                Text("Logging")
            }

            // 0.3.4 M1-4: the diagnostics export for user reports (issue #1 asks
            // external testers to attach the app report). Export shares the .txt
            // and keeps a copy in Documents/Diagnostics; the two copy rows make
            // the path and a compact summary easy to paste into an issue without
            // a Mac-side pull.
            Section {
                SettingsActionRow(
                    title: "Export logs",
                    description: "Write the diagnostics report and session log, then share them.",
                    systemImage: "square.and.arrow.up",
                    identifier: "settings-export-logs"
                ) {
                    exportDiagnostics()
                }

                SettingsActionRow(
                    title: "Copy diagnostics path",
                    description: "Copy the path of the last report for an issue.",
                    systemImage: "doc.on.doc",
                    identifier: "settings-copy-diagnostics-path"
                ) {
                    copyDiagnosticsPath()
                }

                SettingsActionRow(
                    title: "Copy diagnostics summary",
                    description: "Copy a short report for pasting into an issue.",
                    systemImage: "doc.plaintext",
                    identifier: "settings-copy-diagnostics-summary"
                ) {
                    copyDiagnosticsSummary()
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let diagnosticsHint {
                        Text(diagnosticsHint)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings-diagnostics-hint")
                    }
                    if let clipboardHint {
                        Text(clipboardHint)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings-diagnostics-clipboard-hint")
                    }
                    Text("Version/device/GPU, AOT/runtime, skins, settings, logs; no Apple ID/UDID, serial/vendor ID.").lineLimit(2)
                        .accessibilityIdentifier("settings-diagnostics-privacy")
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func exportDiagnostics() {
        guard let export = DiagnosticsExporter.write(model: model, settings: settings) else {
            clipboardHint = L10n.tr("The diagnostics report could not be written.")
            return
        }
        lastDiagnosticsPath = export.documentsPath
        diagnosticsHint = export.documentsPath.map { L10n.format("Saved to Documents/%@", $0) }
        clipboardHint = nil
        shareItem = SettingsShareItem(url: export.shareURL)
    }

    /// Copies the Documents-relative path of the newest report, writing one first
    /// when this session has not exported yet, so the path can be pasted into an
    /// issue.
    private func copyDiagnosticsPath() {
        var path = lastDiagnosticsPath
        if path == nil, let export = DiagnosticsExporter.write(model: model, settings: settings) {
            path = export.documentsPath
            diagnosticsHint = export.documentsPath.map { L10n.format("Saved to Documents/%@", $0) }
        }
        guard let path else {
            clipboardHint = L10n.tr("The diagnostics report could not be written.")
            return
        }
        lastDiagnosticsPath = path
        UIPasteboard.general.string = "Documents/" + path
        clipboardHint = L10n.tr("Diagnostics path copied to the clipboard.")
    }

    /// Copies the compact issue summary (no session logs) to the clipboard.
    private func copyDiagnosticsSummary() {
        UIPasteboard.general.string = DiagnosticsExporter.issueSummary(model: model, settings: settings)
        clipboardHint = L10n.tr("Diagnostics summary copied to the clipboard.")
    }

    /// "99.79%" for an AOT percentage, or "Not measured" when the runtime did
    /// not report it (no game loaded, or its status text has no figure).
    private func settingsAOTPercentText(_ value: Double?) -> String {
        guard let value else { return L10n.tr("Not measured") }
        return L10n.format("%.2f%%", value)
    }
}

/// Share-sheet payload for the diagnostics export from the Debug page.
private struct SettingsShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Small helpers

/// "42%" for a 0...1 setting value.
private func settingsPercentText(_ value: Double) -> String {
    L10n.format("%ld%%", Int((value * 100).rounded()))
}

/// The caption under the old resolution control, kept for any caller that still
/// wants the pixel arithmetic (the 0.5.0 Graphics page builds its own labels).
func resolutionCaption(for renderScale: Int) -> String {
    guard renderScale > 1 else {
        return L10n.tr("1x is the 3DS's native 400×240.")
    }
    return L10n.format("%ldx is %ld×%ld.", renderScale, 400 * renderScale, 240 * renderScale)
}
