//
//  VirtualControlsOptionsPage.swift
//  3ds2apple
//
//  The in-game menu's Virtual controls page (0.5.0-beta1): the existing
//  on-screen-control settings collected on one page - show/hide the overlay,
//  the per-control hidden list, overlay opacity, haptics, stick deadzone,
//  control appearance and the controller skin.
//
//  The page reuses the in-game menu's card language (the same inset grouped
//  cards, 29 pt coloured icon tiles, hairline dividers and system semantic
//  colours as InGameMenuView) and deliberately has no NavigationStack or
//  ScrollView of its own: InGameMenuView pushes it inside its NavigationStack
//  and gives it the same outer ScrollView as every other page. 0.5.1 fixed that
//  wrapper (before it the page was pushed bare, so a card stack taller than the
//  sheet could not scroll: the lower cards and the back button were
//  unreachable). Its first card keeps the 0.4.1 in-game "Edit layout" entry (the
//  vector control editor), so the ControlLayoutEditorView stays reachable from
//  the normal UI. The existing ControlVisibilitySheet (per-control hide toggles)
//  and SkinSettingsView (skin import/selection) are reused unchanged, so every
//  setting keeps its old behaviour and Localizable.strings keys.
//

import SwiftUI

struct VirtualControlsOptionsPage: View {
    @ObservedObject var settings: AppSettings
    /// The direction the in-game menu was opened in: the hidden-control set is
    /// per direction, so the Toggle controls sheet edits this one.
    let orientation: ControlLayoutOrientation
    /// 0.4.1 kept the control-layout editor on the in-game menu's virtual
    /// controls page ("Edit layout"); 0.5.0-beta1 moved that page into this
    /// component, so the action comes in as a callback. InGameMenuView passes
    /// GameView's beginControlEditing(isLandscape:) - the caller keeps the skin
    /// artwork refusal and the menu close/editor transition.
    let onEditLayout: () -> Void

    @State private var presentedSheet: VirtualControlsSheet? = nil

    // The in-game card pages use the same metrics as the Settings pages, so the
    // two surfaces look like one iOS 26 settings design.
    private let cardCornerRadius = SettingsStyle.cardCornerRadius
    private let iconTileSize = SettingsStyle.iconSize
    private let iconCornerRadius = SettingsStyle.iconCornerRadius
    private let rowHorizontalPadding: CGFloat = 16
    private let iconTitleSpacing = SettingsStyle.iconTitleSpacing
    private let cardSpacing: CGFloat = 20

    // MARK: - In-game menu colours

    private var cardBackground: Color { Color(.secondarySystemGroupedBackground) }
    private var primaryText: Color { Color.primary }
    private var secondaryText: Color { Color.secondary }
    private var dividerColor: Color { Color(.separator) }
    private var chevronColor: Color { Color(.tertiaryLabel) }

    private var tintBlue: Color { Color(.systemBlue) }
    private var tintGreen: Color { Color(.systemGreen) }
    private var tintIndigo: Color { Color(.systemIndigo) }
    private var tintOrange: Color { Color(.systemOrange) }
    private var tintPink: Color { Color(.systemPink) }
    private var tintPurple: Color { Color(.systemPurple) }
    private var tintTeal: Color { Color(.systemTeal) }

    /// The page's item-driven sheets: the per-control hidden list and the
    /// controller skin management page.
    private enum VirtualControlsSheet: String, Identifiable {
        case hiddenControls
        case skins

        var id: String { rawValue }
    }

    init(settings: AppSettings,
         orientation: ControlLayoutOrientation,
         onEditLayout: @escaping () -> Void) {
        _settings = ObservedObject(wrappedValue: settings)
        self.orientation = orientation
        self.onEditLayout = onEditLayout
    }

    var body: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            visibilityCard
            opacityCard
            inputCard
            layoutCard
            skinCard
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .hiddenControls:
                ControlVisibilitySheet(settings: settings, orientation: orientation)
            case .skins:
                NavigationStack {
                    SkinSettingsView(settings: settings)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(L10n.tr("Done")) { presentedSheet = nil }
                            }
                        }
                }
            }
        }
        .accessibilityIdentifier("virtual-controls-options")
    }

    // MARK: - Cards

    private var visibilityCard: some View {
        card {
            toggleRow(
                L10n.tr("Show virtual controls"),
                systemImage: "gamecontroller.fill",
                tint: tintBlue,
                identifier: "virtual-controls-show",
                isOn: persisted(\.showTouchControls)
            )
            rowDivider
            actionRow(
                L10n.tr("Toggle controls"),
                systemImage: "eye.slash",
                tint: tintTeal,
                identifier: "virtual-controls-hidden"
            ) {
                presentedSheet = .hiddenControls
            }
        }
    }

    private var opacityCard: some View {
        card {
            sliderRow(
                L10n.tr("Overlay opacity"),
                systemImage: "circle.lefthalf.filled",
                tint: tintPurple,
                identifier: "virtual-controls-opacity",
                valueText: percentText(settings.controlsOpacity),
                value: persisted(\.controlsOpacity),
                range: 0.15...1.0,
                step: 0.05
            )
        }
    }

    private var inputCard: some View {
        card {
            toggleRow(
                L10n.tr("Haptics"),
                systemImage: "hand.tap",
                tint: tintPink,
                identifier: "virtual-controls-haptics",
                isOn: persisted(\.haptics)
            )
            rowDivider
            sliderRow(
                L10n.tr("Deadzone"),
                systemImage: "arrow.up.and.down.and.arrow.left.and.right",
                tint: tintOrange,
                identifier: "virtual-controls-deadzone",
                valueText: percentText(settings.analogDeadzone),
                value: persisted(\.analogDeadzone),
                range: 0...0.35,
                step: 0.01
            )
            rowDivider
            appearanceRow
        }
    }

    /// The 0.4.1 "Edit layout" entry: enters the vector control-layout editor
    /// (ControlLayoutEditorView) for the direction the menu was opened in. The
    /// callback is GameView's beginControlEditing, which keeps the skin-artwork
    /// refusal and the pause/editor transition unchanged.
    private var layoutCard: some View {
        card {
            actionRow(
                L10n.tr("Edit layout"),
                systemImage: "slider.horizontal.3",
                tint: tintIndigo,
                identifier: "menu-edit-controls",
                action: onEditLayout
            )
        }
    }

    private var skinCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            card {
                skinRow
                rowDivider
                toggleRow(
                    L10n.tr("Use skin artwork"),
                    systemImage: "photo.fill",
                    tint: tintGreen,
                    identifier: "virtual-controls-skin-artwork",
                    isOn: persisted(\.skinArtworkEnabled)
                )
                rowDivider
                toggleRow(
                    L10n.tr("Show skin hitboxes (debug)"),
                    systemImage: "rectangle.dashed",
                    tint: tintGray,
                    identifier: "virtual-controls-skin-debug-hitboxes",
                    isOn: persisted(\.skinDebugHitFrames)
                )
                .disabled(!settings.skinArtworkEnabled)
            }
            Text(L10n.tr("Artwork mode: screens follow the skin; rotation, swap, aspect and scaling are off."))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, rowHorizontalPadding)
        }
    }

    // MARK: - Rows

    private var appearanceRow: some View {
        HStack(spacing: iconTitleSpacing) {
            iconTile("paintbrush.fill", tint: tintIndigo)
            Text(L10n.tr("Control appearance"))
                .font(.body)
                .foregroundStyle(primaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            Picker("Control appearance", selection: persisted(\.controlAppearance)) {
                ForEach(ControlAppearance.allCases) { appearance in
                    Text(appearance.title).tag(appearance)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("virtual-controls-appearance")
    }

    private var skinRow: some View {
        Button {
            presentedSheet = .skins
        } label: {
            HStack(spacing: iconTitleSpacing) {
                iconTile("paintpalette.fill", tint: tintGreen)
                Text(L10n.tr("Controller skins"))
                    .font(.body)
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(currentSkinName)
                    .font(.body)
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(chevronColor)
            }
            .padding(.horizontal, rowHorizontalPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("virtual-controls-skins")
    }

    private var currentSkinName: String {
        settings.skinSourceName(for: orientation) ?? L10n.tr("Built-in")
    }

    private func percentText(_ value: Double) -> String {
        L10n.format("%ld%%", Int((value * 100).rounded()))
    }

    // MARK: - Card pieces

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(cardBackground))
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(dividerColor)
            .frame(height: 0.5)
            .padding(.leading, rowHorizontalPadding + iconTileSize + iconTitleSpacing)
    }

    private func iconTile(_ systemImage: String, tint: Color) -> some View {
        RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous)
            .fill(tint)
            .frame(width: iconTileSize, height: iconTileSize)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }

    private func toggleRow(_ title: String,
                           systemImage: String,
                           tint: Color,
                           identifier: String,
                           isOn: Binding<Bool>) -> some View {
        HStack(spacing: iconTitleSpacing) {
            iconTile(systemImage, tint: tint)
            Text(title)
                .font(.body)
                .foregroundStyle(primaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            Toggle(isOn: isOn) { EmptyView() }
                .labelsHidden()
                .accessibilityLabel(Text(title))
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(identifier)
    }

    private func actionRow(_ title: String,
                           systemImage: String,
                           tint: Color,
                           identifier: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: iconTitleSpacing) {
                iconTile(systemImage, tint: tint)
                Text(title)
                    .font(.body)
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(chevronColor)
            }
            .padding(.horizontal, rowHorizontalPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func sliderRow(_ title: String,
                           systemImage: String,
                           tint: Color,
                           identifier: String,
                           valueText: String,
                           value: Binding<Double>,
                           range: ClosedRange<Double>,
                           step: Double) -> some View {
        HStack(alignment: .center, spacing: iconTitleSpacing) {
            iconTile(systemImage, tint: tint)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(primaryText)
                    Spacer(minLength: 8)
                    Text(valueText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(secondaryText)
                }
                Slider(value: value, in: range, step: step)
                    .tint(.accentColor)
            }
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Persistence

    /// Binding for one AppSettings value that stores the new value whenever a
    /// control changes (the same contract as SettingsView's persistedBinding).
    private func persisted<T>(_ keyPath: ReferenceWritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                settings[keyPath: keyPath] = newValue
                settings.persist()
            }
        )
    }
}
