//
//  InGameMenuView.swift
//  3ds2apple
//
//  In-game menu (0.2.1-beta2). The menu now speaks the same iOS-native grouped
//  language as the 0.2.1 Settings redesign: inset-grouped cards on a
//  system-grouped page, one 29 pt coloured rounded-square SF Symbol tile per row
//  with a white glyph, body-weight regular row titles, footnote secondary
//  explanations, secondary trailing values and the system chevron / Toggle /
//  menu picker / segmented control instead of hand-drawn look-alikes. Every
//  colour is semantic (systemGroupedBackground, secondarySystemGroupedBackground,
//  label, secondaryLabel, the system fills), so light and dark follow the system.
//
//  Presentation is unchanged: portrait shows a bottom sheet, landscape a centred
//  card, tapping outside the panel resumes the game, the header keeps the running
//  game's name and the power / restart / close buttons, and every sub-page is a
//  NavigationStack push with the system pop animation.
//
//  0.2.1-beta2 animation fix: the landscape card could stutter for one frame when
//  it popped up because the insertion transaction animated two transitions at
//  once (GameView's container transition plus the sheet's own scale/opacity
//  transition), the old dimmed backdrop faded on its own, and the onAppear save-state
//  refresh published new observable state in the middle of the spring. The menu
//  now keeps exactly one transition of its own (the portrait card's bottom-edge
//  move; the landscape container spring belongs to GameView), adds no implicit
//  animation around the content, and applies the appearance state update in a
//  transaction that disables animation, so row layout can never animate during
//  the pop. Push/pop keeps the NavigationStack's system animation.
//
//  Rows follow the reference emulator's in-game menu option set: Save state,
//  Virtual controls, Landscape screen layout, Portrait screen layout, Swap
//  screens, Rotate screen clockwise, Global Settings, Per-Application Settings
//  (per-game overrides keyed by title ID) and Close game. The Landscape screen
//  layout page is the six-choice radio list (0.5.1 second round); the numeric
//  custom layout pages live in Settings -> Layout only. Save Manager / Export /
//  Fast-forward / Sound intentionally stay in Settings/Debug instead of this
//  menu; Amiibo and Cheats have their own in-game pages, and Multiplayer is
//  recorded in TODO.md, not shown as a fake row.
//
//  Layout ideas only were taken from reference screenshots; all text/code here
//  is ours and no GPL code/text is copied.
//

import SwiftUI
import UIKit

struct InGameMenuView: View {
    let romName: String
    /// The running game's title ID (per-application overrides).
    let titleID: String?
    /// The running game's library entry: its pushed data and DLC files. The
    /// Game data page is only offered while this game has DLC.
    let game: GameEntry?
    /// What the runtime did with this game's DLC at the load that made the
    /// current handle (nil before a load / with a pre-0.4.1 runtime).
    let dlcReport: DLCLoadReport?
    /// A warning from the DLC launch path, nil when the list applied cleanly.
    let dlcWarning: String?
    /// 0.5.1 Amiibo page: imports a picked .bin (copy + load), loads one of the
    /// files already in Documents/Amiibo, removes the loaded dump, and the loaded
    /// file name for the list's checkmark.
    let onImportAmiibo: (URL) -> String?
    let onSelectAmiibo: (URL) -> String?
    let onRemoveAmiibo: () -> String?
    let amiiboFileName: String?
    let orientation: ControlLayoutOrientation
    @ObservedObject var settings: AppSettings
    @ObservedObject var saveStates: SaveStateSupport
    let onResume: () -> Void
    let onEditControls: () -> Void
    let onReset: () -> Void
    let onSettings: () -> Void
    let onExit: () -> Void
    let onLoadStateCompleted: () -> Void

    private enum MenuPage: Hashable {
        case root
        case virtualControls
        case saveState
        case screenLayout
        /// Multi-game shells only: a single-game IPA has no other game to
        /// override, so this page is never pushed there (see rootContent).
        case perApplication
        case cheats
        case gameData
        /// 0.5.0-beta1: the portrait layout choices, one of the in-game menu's
        /// root rows (the landscape choices stay on the Landscape screen layout
        /// page).
        case portraitLayout
        /// 0.5.0 final: load/remove an amiibo dump while the game runs.
        case amiibo
    }

    /// NavigationStack path: [] = root, one element = a sub-page. Native
    /// push/pop animations replace the old ScrollView transition.
    @State private var pagePath: [MenuPage] = []

    private var currentPage: MenuPage { pagePath.last ?? .root }
    @State private var controlOptionsSheet: ControlOptionsPage?
    @State private var isResetControlsConfirmationPresented = false
    @State private var didHandleDebugOptions = false
    /// The in-game Cheats page's state: the running game's cheat list, the last
    /// toggle error and the one-time refresh when the page opens.
    @ObservedObject private var cheats = CheatRuntime.shared
    @State private var cheatError: String?
    @State private var didRequestCheats = false
    @State private var isCheatImporterPresented = false
    @State private var extractName = ""
    @State private var isExtractRecording = false
    @State private var extractResult: ExtractResult?

    // MARK: - Grouped style

    /// Page background of the card (the system Settings page colour).
    private var sheetBackground: Color { Color(.systemGroupedBackground) }
    /// Background of one inset-grouped card (the system Settings card colour).
    private var rowBackground: Color { Color(.secondarySystemGroupedBackground) }
    private var primaryText: Color { Color.primary }
    private var secondaryText: Color { Color.secondary }
    private var dividerColor: Color { Color(.separator) }
    private var chevronColor: Color { Color(.tertiaryLabel) }
    private var controlFill: Color { Color(.tertiarySystemFill) }
    private var accentRed: Color { Color(.systemRed) }

    /// System Settings colours for the row icon tiles. They are all semantic, so
    /// the tiles keep their contrast in dark mode.
    private var tintBlue: Color { Color(.systemBlue) }
    private var tintGreen: Color { Color(.systemGreen) }
    private var tintIndigo: Color { Color(.systemIndigo) }
    private var tintOrange: Color { Color(.systemOrange) }
    private var tintPink: Color { Color(.systemPink) }
    private var tintPurple: Color { Color(.systemPurple) }
    private var tintTeal: Color { Color(.systemTeal) }
    private var tintGray: Color { Color(.systemGray) }
    private var tintYellow: Color { Color(.systemYellow) }

    private let cardCornerRadius: CGFloat = 10
    private let iconTileSize: CGFloat = 29
    private let iconCornerRadius: CGFloat = 7
    private let rowHorizontalPadding: CGFloat = 16
    private let iconTitleSpacing: CGFloat = 12
    private let cardSpacing: CGFloat = 20

    /// A single-game IPA (GameCatalog.json "autoLaunch") has no library to
    /// return to and no second game whose settings could differ, so its in-game
    /// menu drops "Per-Application Settings" and "Close game". A normal
    /// multi-game shell keeps both.
    private var isSingleGameBuild: Bool { GameCatalog.bundled.autoLaunch }

    /// True while the active controller skin pins the picture to its own screen
    /// rectangles in this direction; the screen-layout rows are then read-only
    /// (design D5/D9, the same rule GameView enforces when syncing).
    private var skinScreenLayoutPinned: Bool {
        settings.isSkinArtworkActive(for: orientation)
    }

    /// The localized read-only explanation shown where the screen rows are
    /// disabled by a skin.
    private var skinScreenLayoutNotice: String {
        L10n.tr("Screen layout and screen rotation are controlled by the active skin.")
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Transparent tap-outside catcher. There is deliberately no dim
                // layer: it used to slide up as a black block over the game
                // picture with the panel. The clear layer keeps the tap-outside
                // resume hit area (the sheet and its controls sit above it) and
                // has no visual effect of its own. The single container
                // animation is still owned by GameView.
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onResume() }
                if orientation == .portrait {
                    VStack(spacing: 0) {
                        Spacer(minLength: 24)
                        sheet(height: min(geometry.size.height * 0.68,
                                          geometry.size.height - 60),
                              width: geometry.size.width,
                              topCornersOnly: true)
                    }
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    // The landscape card has no transition here on purpose: the
                    // one opacity + scale spring is applied by GameView to the
                    // whole overlay container, so the card cannot animate twice.
                    sheet(height: min(geometry.size.height * 0.90, 820),
                          width: min(580, geometry.size.width * 0.64),
                          topCornersOnly: false)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .sheet(item: $controlOptionsSheet) { page in
            switch page {
            case .visibility:
                ControlVisibilitySheet(settings: settings, orientation: orientation)
            case .size:
                ControlSizeSheet(settings: settings)
            case .opacity:
                ControlOpacitySheet(settings: settings)
            }
        }
        .alert(L10n.tr("Reset virtual controls?"), isPresented: $isResetControlsConfirmationPresented) {
            Button(L10n.tr("Reset"), role: .destructive) {
                settings.resetVirtualControls()
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("Restores default positions and toggled-off controls; sizes return to 100% in both orientations."))
        }
        .onAppear {
            // The slot refresh publishes new @Published state. Doing it inside
            // the presentation transaction made the rows lay out again in the
            // middle of the pop-up spring; disabling animation for this update
            // keeps the card still while it animates in.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                saveStates.refresh()
                saveStates.clearMessages()
            }
            if !didHandleDebugOptions {
                didHandleDebugOptions = true
                if let requested = DebugLaunch.requestedControlOptions {
                    controlOptionsSheet = requested
                }
            }
            // Headless screenshot hook: push the Virtual control options page
            // over the preview pause menu (-previewGameView -previewPauseMenu
            // -openVirtualControlsPage); inert in normal launches.
            if DebugLaunch.openVirtualControlsPage, pagePath.isEmpty {
                pagePath = [.virtualControls]
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("in-game-menu-overlay")
    }

    // MARK: - Sheet

    private func sheet(height: CGFloat, width: CGFloat, topCornersOnly: Bool) -> some View {
        VStack(spacing: 0) {
            header
            NavigationStack(path: $pagePath) {
                scrollable(rootContent)
                    .navigationDestination(for: MenuPage.self) { destination in
                        destinationView(for: destination)
                            .navigationBarBackButtonHidden(true)
                            .toolbar(.hidden, for: .navigationBar)
                    }
            }
            .background(sheetBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
        .frame(width: width, height: max(height, 340))
        .background(sheetBackground)
        .clipShape(MenuSheetShape(radius: cardCornerRadius, topCornersOnly: topCornersOnly))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
    }

    private var header: some View {
        VStack(spacing: 8) {
            if orientation == .portrait {
                Capsule()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 38, height: 5)
                    .padding(.top, 8)
            }
            HStack(spacing: 10) {
                if currentPage == .root {
                    Text(romName)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                } else {
                    Button {
                        popPage()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 30, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("menu-back")
                    Text(pageTitle(for: currentPage))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                topButtons
            }
            .padding(.horizontal, rowHorizontalPadding)
            .padding(.top, orientation == .portrait ? 2 : 14)
            .padding(.bottom, 10)
        }
    }

    private func pageTitle(for page: MenuPage) -> String {
        switch page {
        case .root: return romName
        case .virtualControls: return L10n.tr("Virtual control options")
        case .saveState: return L10n.tr("Save state")
        case .screenLayout: return L10n.tr("Landscape screen layout")
        case .perApplication: return isSingleGameBuild ? "" : L10n.tr("Per-Application Settings")
        case .cheats: return L10n.tr("Cheats")
        case .gameData: return L10n.tr("Game data")
        case .portraitLayout: return L10n.tr("Portrait screen layout")
        case .amiibo: return L10n.tr("Amiibo")
        }
    }

    private func pushPage(_ page: MenuPage) {
        // The NavigationStack runs its native push/pop transition; the path change
        // only needs the transaction that lets the stack animate it (same curve as
        // before, no custom page transition is layered on top).
        _ = withAnimation(.easeInOut(duration: 0.28)) {
            pagePath.append(page)
        }
    }

    private func popPage() {
        guard !pagePath.isEmpty else { return }
        _ = withAnimation(.easeInOut(duration: 0.28)) {
            pagePath.removeLast()
        }
    }

    private func scrollable<Content: View>(_ content: Content) -> some View {
        ScrollView(showsIndicators: false) {
            content
                .padding(.horizontal, rowHorizontalPadding)
                .padding(.top, 4)
                .padding(.bottom, 28)
        }
    }

    /// Only power (exit), restart (reset) and X (resume) live in the header;
    /// quick save/load are in the Save state sub-page.
    private var topButtons: some View {
        HStack(spacing: 8) {
            topIcon("power", color: accentRed, identifier: "menu-exit", action: onExit)
            topIcon("arrow.clockwise", identifier: "menu-reset", action: onReset)
            Button(action: onResume) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(primaryText)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(controlFill))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("menu-resume")
        }
    }

    private func topIcon(_ systemImage: String,
                         color: Color? = nil,
                         identifier: String,
                         enabled: Bool = true,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(color ?? primaryText)
                .frame(width: 34, height: 34)
                .background(Circle().fill(controlFill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Pages

    /// One pushed page. Every card page keeps the menu's outer ScrollView (the
    /// virtual-control options page, task-28, included: a bare push left its
    /// taller card stack unscrollable, the 0.5.1 fix). The two numeric custom
    /// layout pages are Forms with their own scrolling and are pushed directly.
    @ViewBuilder
    private func destinationView(for page: MenuPage) -> some View {
        switch page {
        case .virtualControls:
            // 0.5.1 fix: the page is a stack of cards taller than the menu
            // sheet, so it needs the same outer ScrollView as every other page.
            // Pushed on its own the lower cards could not be reached and the
            // content overflowed the sheet. onEditLayout keeps the 0.4.1 "Edit
            // layout" entry (the vector control editor).
            scrollable(VirtualControlsOptionsPage(settings: settings,
                                                 orientation: orientation,
                                                 onEditLayout: onEditControls))
        default:
            scrollable(content(for: page))
        }
    }

    @ViewBuilder
    private func content(for page: MenuPage) -> some View {
        switch page {
        case .root: rootContent
        case .virtualControls: EmptyView()
        case .saveState: saveStateContent
        case .screenLayout: screenLayoutContent
        case .perApplication:
            if !isSingleGameBuild { perApplicationContent }
        case .cheats: cheatsContent
        case .gameData:
            if game?.hasDLC == true { gameDataContent }
        case .portraitLayout:
            portraitLayoutContent
        case .amiibo:
            AmiiboPageView(onImport: onImportAmiibo,
                           onSelect: onSelectAmiibo,
                           onRemove: onRemoveAmiibo,
                           loadedName: amiiboFileName)
        }
    }

    private var rootContent: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            rowGroup {
                actionRow(L10n.tr("Save state"),
                          systemImage: "archivebox",
                          tint: tintBlue,
                          identifier: "menu-save-state-page") {
                    pushPage(.saveState)
                }
                rowDivider
                actionRow(L10n.tr("Virtual control options"),
                          systemImage: "gamecontroller",
                          tint: tintPurple,
                          identifier: "menu-virtual-controls") {
                    pushPage(.virtualControls)
                }
                rowDivider
                // 0.5.0 final: load/remove an amiibo while the game runs.
                actionRow(L10n.tr("Amiibo"),
                          systemImage: "dot.radiowaves.left.and.right",
                          tint: tintPink,
                          identifier: "menu-amiibo") {
                    pushPage(.amiibo)
                }
            }
            rowGroup {
                // 0.5.1: renamed from "Screen layout"; the page is the same
                // six-choice radio list as Settings -> Layout (the numeric
                // custom layout pages stay in Settings only).
                actionRow(L10n.tr("Landscape screen layout"),
                          systemImage: "rectangle.split.2x1",
                          tint: tintIndigo,
                          identifier: "menu-screen-layout") {
                    pushPage(.screenLayout)
                }
                rowDivider
                // 0.5.0-beta1: the portrait layout entry and the clockwise
                // rotation switch, as in the reference in-game menu.
                actionRow(L10n.tr("Portrait screen layout"),
                          systemImage: "rectangle.portrait",
                          tint: tintBlue,
                          identifier: "menu-portrait-layout-entry") {
                    pushPage(.portraitLayout)
                }
                rowDivider
                toggleRow(L10n.tr("Swap screens"),
                          systemImage: "arrow.left.arrow.right",
                          tint: tintTeal,
                          identifier: "menu-swap-screens",
                          isOn: swapScreensBinding)
                rowDivider
                // 0.5.1: the same global switch as Settings -> Layout
                // ("Rotate screen clockwise"); toggling one updates the other.
                toggleRow(L10n.tr("Rotate screen clockwise"),
                          systemImage: "rotate.right",
                          tint: tintOrange,
                          identifier: "menu-rotate-screen",
                          isOn: persistedBinding(settings, \.rotateScreenClockwise))
            }
            .disabled(skinScreenLayoutPinned)
            if skinScreenLayoutPinned {
                Text(skinScreenLayoutNotice)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, rowHorizontalPadding)
                    // Stable identifier for QA: the same notice must exist in
                    // portrait and landscape while a skin's artwork pins the
                    // picture (see the 0.3.4 M1-1 verification steps).
                    .accessibilityIdentifier("menu-skin-screen-lock")
            }
            // DLC (0.4.1): only a game the launcher pushed DLC for grows this
            // page; a game without DLC keeps exactly the pre-0.4.1 menu.
            if game?.hasDLC == true {
                rowGroup {
                    actionRow(L10n.tr("Game data"),
                              systemImage: "externaldrive.fill",
                              tint: tintTeal,
                              identifier: "menu-game-data") {
                        pushPage(.gameData)
                    }
                }
            }
            rowGroup {
                actionRow(L10n.tr("Cheats"),
                          systemImage: "wand.and.stars",
                          tint: tintYellow,
                          identifier: "menu-cheats") {
                    pushPage(.cheats)
                }
                rowDivider
                actionRow(L10n.tr("Global Settings"),
                          systemImage: "gearshape",
                          tint: tintGray,
                          identifier: "menu-global-settings",
                          action: onSettings)
                if !isSingleGameBuild {
                    rowDivider
                    actionRow(L10n.tr("Per-Application Settings"),
                              systemImage: "app.badge",
                              tint: tintGreen,
                              identifier: "menu-per-application") {
                        pushPage(.perApplication)
                    }
                }
            }
            if !isSingleGameBuild {
                rowGroup {
                    actionRow(L10n.tr("Close game"),
                              systemImage: "power",
                              tint: accentRed,
                              identifier: "menu-close-game",
                              destructive: true,
                              action: onExit)
                }
            }
        }
    }

    private var saveStateContent: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            saveStateStatus
            rowGroup {
                actionRow(L10n.tr("Save state"),
                          systemImage: "square.and.arrow.down",
                          tint: tintBlue,
                          identifier: "menu-save-state-row",
                          enabled: saveStates.canSave) {
                    saveStates.save(slot: SaveStateSupport.quickSlot)
                }
                rowDivider
                actionRow(L10n.tr("Load state"),
                          systemImage: "arrow.down.doc",
                          tint: tintGreen,
                          identifier: "menu-load-state-row",
                          enabled: saveStates.canLoad) {
                    saveStates.load(slot: SaveStateSupport.quickSlot) { result in
                        if case .success = result { onLoadStateCompleted() }
                    }
                }
            }
        }
    }

    private var screenLayoutContent: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            rowGroup {
                // 0.5.1 second round: the same six-option radio list as
                // Settings -> Layout's "Landscape screen layout" choice — the
                // same stored value, the same default and the same immediate
                // apply. A checkmark shows the current choice.
                ForEach(Array(LandscapeScreenLayout.allCases.enumerated()), id: \.element) { pair in
                    if pair.offset > 0 { rowDivider }
                    actionRow(pair.element.title,
                              systemImage: settings.landscapeScreenLayout == pair.element
                                  ? "checkmark.circle.fill" : "circle",
                              tint: settings.landscapeScreenLayout == pair.element
                                  ? tintGreen : tintGray,
                              identifier: "menu-landscape-layout-\(pair.element.rawValue)") {
                        settings.landscapeScreenLayout = pair.element
                        settings.persist()
                    }
                }
            }
            .disabled(skinScreenLayoutPinned)
            if skinScreenLayoutPinned {
                Text(skinScreenLayoutNotice)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, rowHorizontalPadding)
                    // Stable identifier for QA: the same notice must exist in
                    // portrait and landscape while a skin's artwork pins the
                    // picture (see the 0.3.4 M1-1 verification steps).
                    .accessibilityIdentifier("menu-skin-screen-lock")
            }
        }
    }

    /// 0.5.0-beta1: the portrait layout choices as their own page (the root
    /// row the reference in-game menu shows).
    private var portraitLayoutContent: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            rowGroup {
                ForEach(Array(PortraitScreenLayout.allCases.enumerated()), id: \.element) { pair in
                    if pair.offset > 0 { rowDivider }
                    actionRow(pair.element.title,
                              systemImage: settings.portraitScreenLayout == pair.element
                                  ? "checkmark.circle.fill" : "circle",
                              tint: settings.portraitScreenLayout == pair.element
                                  ? tintGreen : tintGray,
                              identifier: "menu-portrait-layout-\(pair.element.rawValue)") {
                        settings.portraitScreenLayout = pair.element
                        settings.persist()
                    }
                }
            }
            .disabled(skinScreenLayoutPinned)
            if skinScreenLayoutPinned {
                Text(skinScreenLayoutNotice)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, rowHorizontalPadding)
                    .accessibilityIdentifier("menu-skin-screen-lock")
            }
            Text(L10n.tr("Applies in portrait; the landscape layout stays on the Screen layout page."))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var perApplicationContent: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(romName)
                    .font(.body)
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(titleID.map { L10n.format("Title ID %@", $0) }
                     ?? L10n.tr("No running game data"))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let titleID {
                rowGroup {
                    pickerRow(title: L10n.tr("Screen rotation"),
                              systemImage: "rotate.right",
                              tint: tintOrange,
                              identifier: "per-app-rotation") {
                        Picker("Screen rotation", selection: rotationOverrideBinding) {
                            Text(L10n.tr("Use global")).tag("")
                            ForEach(ScreenRotation.allCases) { rotation in
                                Text(rotation.title).tag(rotation.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    rowDivider
                    pickerRow(title: L10n.tr("Swap screens"),
                              systemImage: "arrow.left.arrow.right",
                              tint: tintTeal,
                              identifier: "per-app-swap") {
                        Picker("Swap screens", selection: swapOverrideBinding) {
                            Text(L10n.tr("Use global")).tag("")
                            Text(L10n.tr("On")).tag("on")
                            Text(L10n.tr("Off")).tag("off")
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    rowDivider
                    pickerRow(title: L10n.tr("Integer scaling"),
                              systemImage: "square.grid.2x2",
                              tint: tintBlue,
                              identifier: "per-app-integer-scaling") {
                        Picker("Integer scaling", selection: integerOverrideBinding) {
                            Text(L10n.tr("Use global")).tag("")
                            Text(L10n.tr("On")).tag("on")
                            Text(L10n.tr("Off")).tag("off")
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
                .disabled(skinScreenLayoutPinned)
                if skinScreenLayoutPinned {
                    Text(skinScreenLayoutNotice)
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, rowHorizontalPadding)
                        .accessibilityIdentifier("menu-skin-screen-lock")
                }
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader(L10n.tr("Gamepad profile"))
                    rowGroup {
                        pickerRow(title: L10n.tr("Deadzone"),
                                  systemImage: "circle.dashed",
                                  tint: tintTeal,
                                  identifier: "per-app-deadzone") {
                            Picker("Deadzone", selection: deadzoneOverrideBinding) {
                                Text(L10n.tr("Use global")).tag("")
                                ForEach(["0", "5", "10", "15", "20", "25", "30"], id: \.self) { percent in
                                    Text("\(percent)%").tag(percent)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                        rowDivider
                        pickerRow(title: L10n.tr("Control appearance"),
                                  systemImage: "circle.lefthalf.filled",
                                  tint: tintIndigo,
                                  identifier: "per-app-control-appearance") {
                            Picker("Control appearance", selection: appearanceOverrideBinding) {
                                Text(L10n.tr("Use global")).tag("")
                                ForEach(ControlAppearance.allCases) { appearance in
                                    Text(appearance.title).tag(appearance.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                        rowDivider
                        pickerRow(title: L10n.tr("Button mapping"),
                                  systemImage: "gamecontroller",
                                  tint: tintGreen,
                                  identifier: "per-app-button-mapping") {
                            Picker("Button mapping", selection: buttonMapOverrideBinding) {
                                Text(L10n.tr("Use global")).tag("")
                                Text(L10n.tr("Custom (copy current mapping)")).tag("custom")
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                    }
                }
                rowGroup {
                    actionRow(L10n.tr("Clear per-application overrides"),
                              systemImage: "arrow.counterclockwise",
                              tint: accentRed,
                              identifier: "per-app-clear",
                              destructive: true) {
                        settings.setPerGameOverrides(nil, for: titleID)
                    }
                }
                Text(L10n.tr("Only for this game; Use global rows fall back to the global settings."))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(L10n.tr("Per-application settings are available while a game is running."))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                        .fill(rowBackground))
            }
        }
    }

    // MARK: - Per-application override bindings

    private var currentOverrides: PerGameOverrides {
        settings.overrides(for: titleID) ?? PerGameOverrides(
            screenRotationRaw: nil, swapScreens: nil,
            integerScale: nil, screenAspectRaw: nil
        )
    }

    private func mutateOverrides(_ mutate: (inout PerGameOverrides) -> Void) {
        guard let titleID else { return }
        var overrides = currentOverrides
        mutate(&overrides)
        // The picture-aspect override is no longer edited anywhere (0.5.0
        // removed the setting); an old stored value stays in the archive but
        // does not keep the other overrides from being cleared.
        let empty = overrides.screenRotationRaw == nil && overrides.swapScreens == nil
            && overrides.integerScale == nil
            && overrides.analogDeadzone == nil && overrides.controlAppearanceRaw == nil
            && overrides.controllerButtonMap == nil
        settings.setPerGameOverrides(empty ? nil : overrides, for: titleID)
    }

    private var rotationOverrideBinding: Binding<String> {
        Binding(get: { currentOverrides.screenRotationRaw ?? "" },
                set: { newValue in
                    mutateOverrides {
                        $0.screenRotationRaw = newValue.isEmpty ? nil : newValue
                    }
                })
    }

    private var swapOverrideBinding: Binding<String> {
        Binding(get: {
            guard let value = currentOverrides.swapScreens else { return "" }
            return value ? "on" : "off"
        }, set: { newValue in
            mutateOverrides {
                $0.swapScreens = newValue.isEmpty ? nil : (newValue == "on")
            }
        })
    }

    private var integerOverrideBinding: Binding<String> {
        Binding(get: {
            guard let value = currentOverrides.integerScale else { return "" }
            return value ? "on" : "off"
        }, set: { newValue in
            mutateOverrides {
                $0.integerScale = newValue.isEmpty ? nil : (newValue == "on")
            }
        })
    }

    private var deadzoneOverrideBinding: Binding<String> {
        Binding(
            get: {
                guard let value = currentOverrides.analogDeadzone else { return "" }
                return String(Int((value * 100).rounded()))
            },
            set: { newValue in
                mutateOverrides {
                    $0.analogDeadzone = newValue.isEmpty
                        ? nil
                        : (Double(newValue) ?? 15) / 100
                }
            }
        )
    }

    private var appearanceOverrideBinding: Binding<String> {
        Binding(
            get: { currentOverrides.controlAppearanceRaw ?? "" },
            set: { newValue in
                mutateOverrides {
                    $0.controlAppearanceRaw = newValue.isEmpty ? nil : newValue
                }
            }
        )
    }

    private var buttonMapOverrideBinding: Binding<String> {
        Binding(
            get: { currentOverrides.controllerButtonMap == nil ? "" : "custom" },
            set: { newValue in
                mutateOverrides {
                    $0.controllerButtonMap = newValue.isEmpty
                        ? nil
                        : settings.controllerButtonMap
                }
            }
        )
    }

    private var swapScreensBinding: Binding<Bool> {
        Binding(
            get: { settings.effectiveSwapScreens(titleID: titleID) },
            set: { newValue in
                if let titleID, var overrides = settings.overrides(for: titleID) {
                    overrides.swapScreens = newValue
                    settings.setPerGameOverrides(overrides, for: titleID)
                } else {
                    settings.swapScreens = newValue
                    settings.persist()
                }
            }
        )
    }

    // MARK: - Cheats

    /// The running game's cheat codes: the entries zk_cheats_json() reports for
    /// the loaded title, each with its runtime switch. A toggle applies from the
    /// next frame and writes the file back through zk_cheats_save(); Import cheat
    /// file replaces the same Documents/Cheats/<TITLEID>.txt.
    private var cheatsContent: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            if !cheats.snapshot.cheats.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Cheat codes"))
                        .font(.body)
                        .foregroundStyle(primaryText)
                    Text(cheatSummaryText)
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("menu-cheats-status")
            }

            if let error = cheatError ?? cheats.snapshot.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(accentRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("menu-cheats-error")
            }

            if cheats.snapshot.cheats.isEmpty {
                if cheats.isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(L10n.tr("Reading the cheat file…"))
                            .font(.footnote)
                            .foregroundStyle(secondaryText)
                    }
                } else if cheats.snapshot.fileExists {
                    // No file exists yet: the import action below is the only
                    // empty-state UI; we deliberately show no path or how-to
                    // text here.
                    Text(L10n.tr("The cheat file has no entries the runtime can run."))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                rowGroup {
                    ForEach(cheats.snapshot.cheats) { cheat in
                        cheatToggleRow(cheat)
                        if cheat.id < cheats.snapshot.cheats.count - 1 {
                            rowDivider
                        }
                    }
                }
            }

            rowGroup {
                actionRow(L10n.tr("Import cheat file"),
                          systemImage: "square.and.arrow.down",
                          tint: tintBlue,
                          identifier: "menu-cheats-import") {
                    cheatError = nil
                    isCheatImporterPresented = true
                }
            }

            extractContent
        }
        .onAppear {
            guard !didRequestCheats else { return }
            didRequestCheats = true
            cheats.refresh()
        }
        .sheet(isPresented: $isCheatImporterPresented) {
            CheatFilePicker { url in
                isCheatImporterPresented = false
                if let url { importCheatFile(url) }
            }
        }
    }

    /// Cheat extraction from the running 3GX plugin: record what one of its
    /// cheats writes while it is on, convert the recording to Gateway lines,
    /// and append them to this title's cheat file as a new entry. The name is
    /// asked up front because a recording of writes cannot know it.
    @ViewBuilder
    private var extractContent: some View {
        sectionHeader(L10n.tr("Extract from a 3GX plugin"))
        if isExtractRecording {
            Text(L10n.tr("Recording… Close this menu, turn the cheat on in the plugin's menu, play for a few seconds, then come back and stop the recording."))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            rowGroup {
                actionRow(L10n.tr("Stop and convert"),
                          systemImage: "stop.circle",
                          tint: tintBlue,
                          identifier: "menu-cheats-extract-stop",
                          enabled: !cheats.isBusy) {
                    stopExtract()
                }
                rowDivider
                actionRow(L10n.tr("Cancel recording"),
                          systemImage: "xmark.circle",
                          tint: tintBlue,
                          identifier: "menu-cheats-extract-cancel",
                          enabled: !cheats.isBusy,
                          destructive: true) {
                    cancelExtract()
                }
            }
        } else if let result = extractResult {
            Text(extractSummaryText(result))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !result.lines.isEmpty {
                rowGroup {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(result.lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(primaryText)
                        }
                    }
                    .padding(.horizontal, rowHorizontalPadding)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !result.unconvertible.isEmpty {
                Text(L10n.format("%ld writes could not be converted: their value changes as they run, so no fixed code can reproduce them.", result.unconvertible.count))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if result.overflowed {
                Text(L10n.tr("The recording filled up and stopped early; the cheat may be incomplete."))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            rowGroup {
                actionRow(L10n.tr("Add to cheats"),
                          systemImage: "plus.circle",
                          tint: tintBlue,
                          identifier: "menu-cheats-extract-add",
                          enabled: !result.lines.isEmpty) {
                    addExtracted()
                }
                rowDivider
                actionRow(L10n.tr("Discard"),
                          systemImage: "trash",
                          tint: tintBlue,
                          identifier: "menu-cheats-extract-discard",
                          destructive: true) {
                    extractResult = nil
                }
            }
        } else {
            rowGroup {
                TextField(L10n.tr("Cheat name"), text: $extractName)
                    .font(.body)
                    .padding(.horizontal, rowHorizontalPadding)
                    .padding(.vertical, 10)
            }
            rowGroup {
                actionRow(L10n.tr("Start recording"),
                          systemImage: "record.circle",
                          tint: tintBlue,
                          identifier: "menu-cheats-extract-start",
                          enabled: !cheats.isBusy) {
                    startExtract()
                }
            }
        }
    }

    private func extractSummaryText(_ result: ExtractResult) -> String {
        L10n.format("%ld writes recorded · %ld converted", result.writes, result.converted)
    }

    private func startExtract() {
        cheatError = nil
        cheats.extract(.begin) { _, error in
            if let error {
                cheatError = error
            } else {
                isExtractRecording = true
            }
        }
    }

    private func stopExtract() {
        cheats.extract(.finish) { result, error in
            isExtractRecording = false
            if let error {
                cheatError = error
            } else {
                extractResult = result
            }
        }
    }

    private func cancelExtract() {
        cheats.extract(.cancel) { _, error in
            isExtractRecording = false
            if let error {
                cheatError = error
            }
        }
    }

    /// Appends the converted lines to this title's cheat file as a new entry
    /// (named before the recording, or a placeholder) and reloads the runtime.
    private func addExtracted() {
        guard let result = extractResult, !result.lines.isEmpty, let titleID else { return }
        do {
            var document = CheatManager.snapshot(titleID: titleID).document ?? CheatDocument()
            let name = extractName.trimmingCharacters(in: .whitespacesAndNewlines)
            document.entries.append(CheatEntry(
                name: name.isEmpty ? L10n.tr("Extracted cheat") : name,
                enabled: false,
                notes: [],
                lines: result.lines
            ))
            try CheatManager.write(document, titleID: titleID)
            extractResult = nil
            extractName = ""
            cheatError = nil
            cheats.refresh()
            AppLog.log("[3ds2apple] cheats: extracted %ld lines for %@", result.lines.count, titleID)
        } catch {
            cheatError = error.localizedDescription
        }
    }

    private var cheatSummaryText: String {
        L10n.format("%ld cheats · %ld on", cheats.snapshot.cheats.count,
                    cheats.snapshot.enabledCount)
    }

    /// Import a user-supplied Citra/Azahar text file into this title's cheat
    /// file and make the runtime reload it. The picked file is validated against
    /// the runtime limits before anything is written.
    private func importCheatFile(_ url: URL) {
        guard let titleID else {
            cheatError = L10n.tr("The game is not running.")
            return
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= CheatDocument.maxFileBytes else {
                throw CheatFileError.limit(
                    CheatLimitIssue.fileTooLarge(bytes: data.count).localizedMessage
                )
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw CheatFileError.notUTF8
            }
            let parsed = CheatDocument(text: text)
            let issues = parsed.limitIssues(fileBytes: data.count)
            guard issues.isEmpty else {
                throw CheatFileError.limit(issues.map(\.localizedMessage).joined(separator: " "))
            }
            try CheatManager.write(parsed, titleID: titleID)
            cheatError = nil
            cheats.refresh()
            AppLog.log("[3ds2apple] cheats: imported %@ for %@", url.lastPathComponent, titleID)
        } catch {
            cheatError = error.localizedDescription
        }
    }


    private func cheatToggleRow(_ cheat: RuntimeCheat) -> some View {
        HStack(spacing: iconTitleSpacing) {
            iconTile("wand.and.stars", tint: tintYellow)
            VStack(alignment: .leading, spacing: 2) {
                Text(cheat.name.isEmpty ? L10n.tr("(unnamed)") : cheat.name)
                    .font(.body)
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                Text(cheat.lines == 1
                     ? L10n.tr("1 code")
                     : L10n.format("%ld codes", cheat.lines))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
            }
            Spacer(minLength: 8)
            Toggle(isOn: cheatBinding(cheat)) { EmptyView() }
                .labelsHidden()
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("menu-cheat-\(cheat.index)")
    }

    private func cheatBinding(_ cheat: RuntimeCheat) -> Binding<Bool> {
        Binding(
            get: {
                cheats.snapshot.cheats.first(where: { $0.index == cheat.index })?.enabled
                    ?? cheat.enabled
            },
            set: { enabled in
                cheats.setEnabled(index: cheat.index, enabled: enabled) { error in
                    if let error {
                        cheatError = error
                    }
                }
            }
        )
    }

    // MARK: - Game data (DLC)

    private var gameDataContent: some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            if let game, game.hasDLC {
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader(L10n.tr("Downloadable content"))
                    Text(game.dlcCount == 1
                         ? L10n.tr("1 DLC file installed.")
                         : L10n.format("%ld DLC files installed.", game.dlcCount))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                    rowGroup {
                        ForEach(Array(game.dlcFiles.enumerated()), id: \.element.url) { pair in
                            if pair.offset > 0 { rowDivider }
                            dlcRow(pair.element)
                        }
                    }
                }
                if let dlcReport {
                    Text(dlcReport.summary)
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("menu-dlc-summary")
                } else {
                    Text(L10n.tr("Start the game once to see whether the runtime attached these files."))
                        .font(.footnote)
                        .foregroundStyle(secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let dlcWarning {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(tintOrange)
                        Text(dlcWarning)
                            .font(.footnote)
                            .foregroundStyle(secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("menu-dlc-warning")
                }
                Text(L10n.tr("DLC adds data, never code; changes apply on the next game launch."))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(L10n.tr("This game has no downloadable content."))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
            }
        }
    }

    private func dlcRow(_ file: InstalledDLC) -> some View {
        let status = dlcReport?.status(for: file)
        let state = dlcState(for: file, status: status)
        return HStack(alignment: .top, spacing: iconTitleSpacing) {
            iconTile("externaldrive.fill", tint: tintTeal)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.displayTitle)
                    .font(.body)
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(dlcDetailLine(for: file))
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if !file.problems.isEmpty {
                    Text(file.problemSummary)
                        .font(.footnote)
                        .foregroundStyle(accentRed)
                        .fixedSize(horizontal: false, vertical: true)
                } else if case .rejected(let reason)? = status {
                    Text(L10n.format("Runtime: %@", reason))
                        .font(.footnote)
                        .foregroundStyle(accentRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(state.label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(state.tint)
                .lineLimit(1)
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("menu-dlc-row")
    }

    private func dlcDetailLine(for file: InstalledDLC) -> String {
        var parts: [String] = []
        if let version = file.versionText { parts.append(version) }
        if let contents = file.contentCountText {
            parts.append(contents == 1 ? L10n.tr("1 content") : L10n.format("%ld contents", contents))
        }
        if file.bytes > 0 { parts.append(StorageFormat.size(file.bytes)) }
        return parts.joined(separator: " · ")
    }

    private func dlcState(for file: InstalledDLC,
                          status: DLCFileRuntimeStatus?) -> (label: String, tint: Color) {
        guard file.problems.isEmpty else { return (L10n.tr("Not usable"), accentRed) }
        switch status {
        case .loaded?: return (L10n.tr("Loaded"), tintGreen)
        case .rejected?: return (L10n.tr("Rejected"), accentRed)
        case .notLoaded?, nil: return (L10n.tr("Not loaded"), secondaryText)
        }
    }

    // MARK: - Save state status

    @ViewBuilder
    private var saveStateStatus: some View {
        if saveStates.busy {
            HStack(spacing: 8) {
                ProgressView()
                Text(saveStates.statusText)
                    .font(.footnote)
                    .foregroundStyle(secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("menu-save-state-progress")
        } else if let error = saveStates.errorMessage {
            Text(error)
                .font(.footnote)
                .foregroundStyle(accentRed)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("menu-save-state-error")
        } else if !saveStates.isRuntimeLoaded {
            Text(L10n.tr("Save states are available while a game is running."))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(L10n.format("Slot %ld · %@", SaveStateSupport.quickSlot,
                            saveStates.quickSlotInfo.detail))
                .font(.footnote)
                .foregroundStyle(secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("menu-save-state-detail")
        }
    }

    // MARK: - Grouped card pieces

    /// One inset-grouped card: system Settings background, 10 pt continuous
    /// corners, rows divided by a hairline inset to the row titles.
    private func rowGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .fill(rowBackground))
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(dividerColor)
            .frame(height: 0.5)
            .padding(.leading, rowHorizontalPadding + iconTileSize + iconTitleSpacing)
    }

    /// Footnote uppercase section header, like the system grouped-list section.
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .foregroundStyle(secondaryText)
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The 29 pt coloured rounded-square icon tile of a Settings row: a tile
    /// filled with a system colour and a white SF Symbol glyph.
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

    private func actionRow(_ title: String,
                           systemImage: String,
                           tint: Color,
                           identifier: String,
                           enabled: Bool = true,
                           destructive: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: iconTitleSpacing) {
                iconTile(systemImage, tint: tint)
                Text(title)
                    .font(.body)
                    .foregroundStyle(destructive ? accentRed : primaryText)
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
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityIdentifier(identifier)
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

    private func valueRow<Trailing: View>(title: String,
                                          systemImage: String,
                                          tint: Color,
                                          identifier: String,
                                          @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: iconTitleSpacing) {
            iconTile(systemImage, tint: tint)
            Text(title)
                .font(.body)
                .foregroundStyle(primaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, rowHorizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(identifier)
    }

    private func pickerRow<Trailing: View>(title: String,
                                           systemImage: String,
                                           tint: Color,
                                           identifier: String,
                                           @ViewBuilder trailing: () -> Trailing) -> some View {
        valueRow(title: title,
                 systemImage: systemImage,
                 tint: tint,
                 identifier: identifier,
                 trailing: trailing)
    }
}

/// The menu card's shape: all corners, or only the top two for the portrait
/// bottom sheet.
private struct MenuSheetShape: Shape {
    let radius: CGFloat
    let topCornersOnly: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(radius, min(rect.width, rect.height) / 2)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY),
                          control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r),
                          control: CGPoint(x: rect.maxX, y: rect.minY))
        if topCornersOnly {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY),
                              control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r),
                              control: CGPoint(x: rect.minX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}
