//
//  LayoutPresetPickerView.swift
//  3ds2apple
//
//  The radio picker of one screen direction's layout choices.
//
//  The Settings -> Layout page now shows the landscape layout choice inline
//  (its system choice row pushes the same radio page the choice rows use), and
//  the in-game menu's Landscape screen layout page uses a menu picker, so this
//  sheet is the headless-screenshot host: `-openLayoutPicker landscape|portrait`
//  presents it straight away for layout screenshots (see ContentView and
//  DebugLaunch). A normal launch never shows it.
//

import Foundation
import SwiftUI

/// The radio picker of one direction's layout choices. Presented as a sheet by
/// the headless screenshot hook.
struct LayoutPresetPickerView: View {
    @ObservedObject var settings: AppSettings
    let orientation: ControlLayoutOrientation

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                switch orientation {
                case .landscape:
                    ForEach(LandscapeScreenLayout.allCases) { layout in
                        row(title: layout.title,
                            selected: settings.landscapeScreenLayout == layout) {
                            settings.landscapeScreenLayout = layout
                            settings.persist()
                        }
                    }
                case .portrait:
                    ForEach(PortraitScreenLayout.allCases) { layout in
                        row(title: layout.title,
                            selected: settings.portraitScreenLayout == layout) {
                            settings.portraitScreenLayout = layout
                            settings.persist()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Done")) { dismiss() }
                        .accessibilityIdentifier("layout-picker-done")
                }
            }
        }
    }

    private var navigationTitle: String {
        orientation == .landscape
            ? L10n.tr("Landscape screen layout")
            : L10n.tr("Portrait screen layout")
    }

    private func row(title: String,
                     selected: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundColor(.primary)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("layout-row-\(orientation.rawValue)-\(title)")
    }
}
