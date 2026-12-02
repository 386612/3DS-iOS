//
//  ControllerGamepadSettingsPage.swift
//  3ds2apple
//
//  Settings -> Gamepad (0.5.0-beta1). Reconstructed from the reference
//  screenshot: the Auto-Map switch, one row per console input
//  (Buttons / Circle Pad / C-Stick / D-Pad / Shoulder Buttons), the single-
//  input Hotkeys list (Hotkey Enable, swap screens, close game, pause/resume,
//  quick save/load, Turbo toggle/hold, Combo Button) and the Miscellaneous
//  section with Configure Combo Button. Artic Base and the circular layout
//  are deliberately not part of this page.
//
//  Every mapping or hotkey row opens the binding sheet: title Bind, the note
//  "Press or move to make an input.", Cancel and Clear. A captured physical
//  button or stick direction is assigned and the sheet closes; Clear unbinds
//  the row (or disables the hotkey). The page writes ControllerMappingStore,
//  which GameControllerInput applies to the live controller bridge.
//
//  Page scaffolding and rows are the existing Settings components
//  (SettingsPageScaffold, SettingsToggleRow) from SettingsPages.swift, so the
//  page matches the rest of Settings. This file must stay free of its own
//  NavigationStack: SettingsView pushes it.
//

import SwiftUI

// MARK: - Page

struct ControllerGamepadSettingsPage: View {
    @ObservedObject var mapping: ControllerMappingStore

    /// The sheet currently presented (a binding sheet or the Combo Button
    /// configuration). One item-driven sheet avoids stacking two sheet
    /// presentations on the same page.
    @State private var presentedSheet: GamepadSheet? = nil

    init(mapping: ControllerMappingStore = .shared) {
        _mapping = ObservedObject(wrappedValue: mapping)
    }

    var body: some View {
        SettingsPageScaffold(title: "Gamepad") {
            autoMapSection
            ForEach(ControllerMappingSection.allCases) { section in
                Section {
                    ForEach(section.targets) { target in
                        mappingRow(target)
                    }
                } header: {
                    Text(section.title)
                }
            }
            hotkeysSection
            miscellaneousSection
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .binding(let subject):
                GamepadBindingSheet(subject: subject, mapping: mapping)
                    .presentationDetents([.height(300)])
                    .presentationDragIndicator(.visible)
            case .comboButton:
                ConfigureComboButtonSheet(mapping: mapping)
            }
        }
    }

    // MARK: - Auto-Map

    private var autoMapSection: some View {
        Section {
            SettingsToggleRow(
                title: "Auto-Map Controller",
                description: "Apply standard gamepad mapping for all buttons and axes",
                hint: L10n.tr("When on, the standard gamepad mapping overrides the mappings below. Recording a mapping turns Auto-Map off."),
                isOn: Binding(
                    get: { mapping.autoMapController },
                    set: { mapping.setAutoMap($0) }
                )
            )
            .accessibilityIdentifier("gamepad-auto-map")
        }
    }

    // MARK: - Mapping rows

    private func mappingRow(_ target: ControllerMappingTarget) -> some View {
        Button {
            presentedSheet = .binding(.mapping(target))
        } label: {
            GamepadRowLabel(
                title: target.title,
                detail: nil,
                value: mapping.bindingTitle(for: target)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gamepad-bind-" + target.rawValue)
    }

    // MARK: - Hotkeys

    private var hotkeysSection: some View {
        Section {
            ForEach(ControllerHotkeyTarget.allCases) { target in
                Button {
                    presentedSheet = .binding(.hotkey(target))
                } label: {
                    GamepadRowLabel(
                        title: target.title,
                        detail: nil,
                        value: mapping.hotkeyTitle(for: target)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("gamepad-hotkey-" + target.rawValue)
            }
        } header: {
            Text(L10n.tr("Hotkeys"))
        } footer: {
            Text(L10n.tr("If the Hotkey Enable key is mapped, that key must be pressed in addition to the mapped hotkey. A mapped hotkey's input is not sent to the game."))
        }
    }

    // MARK: - Miscellaneous

    private var miscellaneousSection: some View {
        Section {
            Button {
                presentedSheet = .comboButton
            } label: {
                GamepadRowLabel(
                    title: L10n.tr("Configure Combo Button"),
                    detail: nil,
                    value: nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("gamepad-configure-combo")
        } header: {
            Text(L10n.tr("Miscellaneous"))
        } footer: {
            Text(L10n.tr("Select which buttons are triggered by the Combo Button."))
        }
    }
}

// MARK: - Rows

/// One Gamepad row: title, optional footnote, optional trailing value and the
/// disclosure chevron SettingsNavigationRow draws. The List draws the row
/// inset; this view only lays the content out.
private struct GamepadRowLabel: View {
    let title: String
    let detail: String?
    let value: String?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Image(systemName: "chevron.forward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Sheets

/// The Gamepad page's single item-driven sheet.
private enum GamepadSheet: Identifiable {
    case binding(GamepadBindingSubject)
    case comboButton

    var id: String {
        switch self {
        case .binding(let subject): return "binding." + subject.id
        case .comboButton: return "comboButton"
        }
    }
}

/// One Gamepad row the binding sheet records a physical input for.
private enum GamepadBindingSubject: Identifiable {
    case mapping(ControllerMappingTarget)
    case hotkey(ControllerHotkeyTarget)

    var id: String {
        switch self {
        case .mapping(let target): return "mapping." + target.rawValue
        case .hotkey(let target): return "hotkey." + target.rawValue
        }
    }

    var title: String {
        switch self {
        case .mapping(let target): return target.title
        case .hotkey(let target): return target.title
        }
    }
}

/// The reference screenshot's bottom sheet: Bind, "Press or move to make an
/// input.", Cancel and Clear. The first new physical input assigns the binding
/// and closes the sheet; Cancel keeps the current value; Clear removes it.
private struct GamepadBindingSheet: View {
    let subject: GamepadBindingSubject
    @ObservedObject var mapping: ControllerMappingStore

    @Environment(\.dismiss) private var dismiss
    @State private var didCapture = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 18)
            VStack(spacing: 6) {
                Text(L10n.tr("Bind"))
                    .font(.title3.weight(.semibold))
                Text(subject.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(L10n.tr("Press or move to make an input."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .accessibilityIdentifier("gamepad-binding-status")
            }
            .padding(.horizontal, 24)
            Spacer(minLength: 16)
            Divider()
            HStack {
                Button(L10n.tr("Cancel")) { dismiss() }
                    .accessibilityIdentifier("gamepad-binding-cancel")
                Spacer()
                Button(L10n.tr("Clear")) { clear() }
                    .accessibilityIdentifier("gamepad-binding-clear")
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemBackground))
        .onAppear {
            mapping.beginCapture { input in
                assign(input)
            }
        }
        .onDisappear {
            mapping.endCapture()
        }
        .accessibilityIdentifier("gamepad-binding-sheet")
    }

    private var statusText: String {
        mapping.isControllerConnected
            ? L10n.tr("Waiting for controller input…")
            : L10n.tr("No controller connected.")
    }

    private func assign(_ input: ControllerPhysicalInput) {
        guard !didCapture else { return }
        didCapture = true
        switch subject {
        case .mapping(let target):
            mapping.setBoundInput(input, for: target)
        case .hotkey(let target):
            mapping.setHotkeyInput(input, for: target)
        }
        mapping.endCapture()
        dismiss()
    }

    private func clear() {
        switch subject {
        case .mapping(let target):
            mapping.setBoundInput(nil, for: target)
        case .hotkey(let target):
            mapping.setHotkeyInput(nil, for: target)
        }
        mapping.endCapture()
        dismiss()
    }
}

// MARK: - Combo Button sheet

/// The Configure Combo Button dialog: one checkbox row per 3DS button, with
/// the reference description. Every toggle writes through immediately, so
/// Done only closes the sheet.
private struct ConfigureComboButtonSheet: View {
    @ObservedObject var mapping: ControllerMappingStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ControllerComboButton.allCases) { button in
                        comboRow(button)
                    }
                } footer: {
                    Text(L10n.tr("Select which buttons are triggered by the Combo Button."))
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L10n.tr("Configure Combo Button"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Done")) { dismiss() }
                }
            }
        }
    }

    private func comboRow(_ button: ControllerComboButton) -> some View {
        let isSelected = mapping.comboButtons.contains(button)
        return Button {
            mapping.setComboButton(button, enabled: !isSelected)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                Text(button.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gamepad-combo-" + button.rawValue)
    }
}
