//
//  ControllerMappingStore.swift
//  3ds2apple
//
//  0.5.0-beta1 gamepad mapping model. The Settings -> Gamepad page and the
//  in-game virtual-control options page speak this model instead of the older
//  per-button rows in AppSettings:
//
//  - one binding per console input (A/B/X/Y/SELECT/START/HOME, the Circle Pad's
//    four directions, the C-stick's four directions, the D-pad's four
//    directions, L/R/ZL/ZR) to one physical controller input (a button, a
//    D-pad direction, or one direction of either thumbstick);
//  - a single-input hotkey per hotkey action (Hotkey Enable acts as the
//    optional modifier, exactly like the reference screenshot's note);
//  - the Combo Button's button set (A/B/X/Y/L/R/ZL/ZR/START/SELECT), which the
//    Combo Button hotkey injects while it is held;
//  - the Auto-Map switch: ON applies the standard gamepad layout and overrides
//    the per-row bindings, OFF uses them.
//
//  Everything persists in UserDefaults under its own ControllerMapping.* keys,
//  so the pages work without adding fields to AppSettings (the legacy
//  UI.controllerButtonMap / UI.hotkeys keys stay untouched). The live control
//  bridge (GameControllerManager) reads the store and reports captured
//  physical input for the binding sheet through ControllerInputCapturing.
//
//  App-side wiring is one line per surface:
//    ContentView.onAppear: model.setControllerMappingStore(ControllerMappingStore.shared)
//  (ROMSession forwards it to GameControllerManager.setMappingStore).
//
//  The store is a main-thread UI model like AppSettings: every mutation runs
//  on the main thread (an off-main call is bounced to it), and the shared
//  instance is created lazily by the runtime, which makes it thread-safe.
//

import Combine
import Foundation

// MARK: - Physical inputs

/// One input of a connected hardware controller that a row can be bound to.
///
/// The reference screenshots' binding sheet captures "press or move": every
/// button and every thumbstick direction is an addressable input here.
enum ControllerPhysicalInput: String, CaseIterable, Codable, Identifiable, Hashable {
    case buttonA
    case buttonB
    case buttonX
    case buttonY
    case buttonL
    case buttonR
    case buttonZL
    case buttonZR
    case buttonStart
    case buttonSelect
    case buttonHome
    case dpadUp
    case dpadDown
    case dpadLeft
    case dpadRight
    case leftStickUp
    case leftStickDown
    case leftStickLeft
    case leftStickRight
    case rightStickUp
    case rightStickDown
    case rightStickLeft
    case rightStickRight

    var id: String { rawValue }

    /// True for the eight thumbstick directions: those are analog axes; every
    /// other input is a digital button.
    var isStickDirection: Bool {
        switch self {
        case .leftStickUp, .leftStickDown, .leftStickLeft, .leftStickRight,
             .rightStickUp, .rightStickDown, .rightStickLeft, .rightStickRight:
            return true
        default:
            return false
        }
    }

    /// The label shown next to a bound row and in the hotkey list.
    var title: String {
        switch self {
        case .buttonA: return L10n.tr("A")
        case .buttonB: return L10n.tr("B")
        case .buttonX: return L10n.tr("X")
        case .buttonY: return L10n.tr("Y")
        case .buttonL: return L10n.tr("L")
        case .buttonR: return L10n.tr("R")
        case .buttonZL: return L10n.tr("ZL")
        case .buttonZR: return L10n.tr("ZR")
        case .buttonStart: return L10n.tr("START")
        case .buttonSelect: return L10n.tr("SELECT")
        case .buttonHome: return L10n.tr("HOME")
        case .dpadUp: return L10n.tr("D-pad Up")
        case .dpadDown: return L10n.tr("D-pad Down")
        case .dpadLeft: return L10n.tr("D-pad Left")
        case .dpadRight: return L10n.tr("D-pad Right")
        case .leftStickUp: return L10n.tr("Left stick up")
        case .leftStickDown: return L10n.tr("Left stick down")
        case .leftStickLeft: return L10n.tr("Left stick left")
        case .leftStickRight: return L10n.tr("Left stick right")
        case .rightStickUp: return L10n.tr("Right stick up")
        case .rightStickDown: return L10n.tr("Right stick down")
        case .rightStickLeft: return L10n.tr("Right stick left")
        case .rightStickRight: return L10n.tr("Right stick right")
        }
    }
}

// MARK: - Console inputs

/// One emulated console input the Gamepad page binds to a physical input.
enum ControllerMappingTarget: String, CaseIterable, Codable, Identifiable, Hashable {
    case a
    case b
    case x
    case y
    case select
    case start
    case home
    case circleUp
    case circleDown
    case circleLeft
    case circleRight
    case cStickUp
    case cStickDown
    case cStickLeft
    case cStickRight
    case dpadUp
    case dpadDown
    case dpadLeft
    case dpadRight
    case l
    case r
    case zl
    case zr

    var id: String { rawValue }

    /// The screenshot's group this row belongs to.
    var section: ControllerMappingSection {
        switch self {
        case .a, .b, .x, .y, .select, .start, .home: return .buttons
        case .circleUp, .circleDown, .circleLeft, .circleRight: return .circlePad
        case .cStickUp, .cStickDown, .cStickLeft, .cStickRight: return .cStick
        case .dpadUp, .dpadDown, .dpadLeft, .dpadRight: return .dpad
        case .l, .r, .zl, .zr: return .shoulderButtons
        }
    }

    /// The row title inside its group. The four directions use the short
    /// Up/Down/Left/Right labels the screenshot shows under each stick.
    var title: String {
        switch self {
        case .a: return L10n.tr("A")
        case .b: return L10n.tr("B")
        case .x: return L10n.tr("X")
        case .y: return L10n.tr("Y")
        case .select: return L10n.tr("SELECT")
        case .start: return L10n.tr("START")
        case .home: return L10n.tr("HOME")
        case .circleUp, .cStickUp, .dpadUp: return L10n.tr("Up")
        case .circleDown, .cStickDown, .dpadDown: return L10n.tr("Down")
        case .circleLeft, .cStickLeft, .dpadLeft: return L10n.tr("Left")
        case .circleRight, .cStickRight, .dpadRight: return L10n.tr("Right")
        case .l: return L10n.tr("L")
        case .r: return L10n.tr("R")
        case .zl: return L10n.tr("ZL")
        case .zr: return L10n.tr("ZR")
        }
    }

    /// The physical input the standard (Auto-Map) layout uses for this row:
    /// buttons map to the same button, the Circle Pad to the left thumbstick,
    /// the C-stick to the right thumbstick and the D-pad to the D-pad.
    var standardInput: ControllerPhysicalInput {
        switch self {
        case .a: return .buttonA
        case .b: return .buttonB
        case .x: return .buttonX
        case .y: return .buttonY
        case .select: return .buttonSelect
        case .start: return .buttonStart
        case .home: return .buttonHome
        case .circleUp: return .leftStickUp
        case .circleDown: return .leftStickDown
        case .circleLeft: return .leftStickLeft
        case .circleRight: return .leftStickRight
        case .cStickUp: return .rightStickUp
        case .cStickDown: return .rightStickDown
        case .cStickLeft: return .rightStickLeft
        case .cStickRight: return .rightStickRight
        case .dpadUp: return .dpadUp
        case .dpadDown: return .dpadDown
        case .dpadLeft: return .dpadLeft
        case .dpadRight: return .dpadRight
        case .l: return .buttonL
        case .r: return .buttonR
        case .zl: return .buttonZL
        case .zr: return .buttonZR
        }
    }

    /// The 3DS HID bit this row reports; nil for HOME (a system button, not a
    /// HID input) and for the two analog sticks (they report a vector).
    var buttonBit: UInt32? {
        switch self {
        case .a: return ZKButton.a
        case .b: return ZKButton.b
        case .x: return ZKButton.x
        case .y: return ZKButton.y
        case .select: return ZKButton.select
        case .start: return ZKButton.start
        case .l: return ZKButton.l
        case .r: return ZKButton.r
        case .zl: return ZKButton.zl
        case .zr: return ZKButton.zr
        case .dpadUp: return ZKButton.up
        case .dpadDown: return ZKButton.down
        case .dpadLeft: return ZKButton.left
        case .dpadRight: return ZKButton.right
        case .home, .circleUp, .circleDown, .circleLeft, .circleRight,
             .cStickUp, .cStickDown, .cStickLeft, .cStickRight:
            return nil
        }
    }
}

/// One group of Gamepad-page rows, in the reference screenshot's order.
enum ControllerMappingSection: String, CaseIterable, Identifiable {
    case buttons
    case circlePad
    case cStick
    case dpad
    case shoulderButtons

    var id: String { rawValue }

    var title: String {
        switch self {
        case .buttons: return L10n.tr("Buttons")
        case .circlePad: return L10n.tr("Circle Pad")
        case .cStick: return L10n.tr("C-Stick")
        case .dpad: return L10n.tr("D-Pad")
        case .shoulderButtons: return L10n.tr("Shoulder Buttons")
        }
    }

    var targets: [ControllerMappingTarget] {
        ControllerMappingTarget.allCases.filter { $0.section == self }
    }
}

// MARK: - Hotkeys

/// One action in the Gamepad page's Hotkeys list. Unlike the legacy 2-4 button
/// combinations this is a single physical input; Hotkey Enable, when mapped,
/// must be held in addition to it (the reference screenshot's note).
enum ControllerHotkeyTarget: String, CaseIterable, Identifiable, Hashable {
    case hotkeyEnable
    case swapScreens
    case closeGame
    case pauseResume
    case quickSave
    case quickLoad
    case turboToggle
    case turboHold
    case comboButton

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hotkeyEnable: return L10n.tr("Hotkey Enable")
        case .swapScreens: return L10n.tr("Swap screens")
        case .closeGame: return L10n.tr("Close game")
        case .pauseResume: return L10n.tr("Pause/Resume")
        case .quickSave: return L10n.tr("Quick save")
        case .quickLoad: return L10n.tr("Quick load")
        case .turboToggle: return L10n.tr("Turbo (Toggle)")
        case .turboHold: return L10n.tr("Turbo (Hold)")
        case .comboButton: return L10n.tr("Combo Button")
        }
    }

    /// The existing in-game action this hotkey maps to, if GameView already
    /// handles it through the legacy HotkeyAction callback. The remaining
    /// targets (closeGame, pauseResume, turboHold) reach the game through
    /// GameControllerManager.onMappingHotkey instead.
    var legacyAction: HotkeyAction? {
        switch self {
        case .swapScreens: return .swapScreens
        case .quickSave: return .quickSave
        case .quickLoad: return .quickLoad
        case .turboToggle: return .toggleTurbo
        case .hotkeyEnable, .closeGame, .pauseResume, .turboHold, .comboButton:
            return nil
        }
    }

    /// Whether the action reports its release as well (Turbo Hold).
    var isHoldAction: Bool { self == .turboHold }
}

/// One 3DS button the Combo Button injects while it is held.
enum ControllerComboButton: String, CaseIterable, Identifiable, Hashable, Codable {
    case a
    case b
    case x
    case y
    case l
    case r
    case zl
    case zr
    case start
    case select

    var id: String { rawValue }

    var title: String {
        switch self {
        case .a: return L10n.tr("A")
        case .b: return L10n.tr("B")
        case .x: return L10n.tr("X")
        case .y: return L10n.tr("Y")
        case .l: return L10n.tr("L")
        case .r: return L10n.tr("R")
        case .zl: return L10n.tr("ZL")
        case .zr: return L10n.tr("ZR")
        case .start: return L10n.tr("START")
        case .select: return L10n.tr("SELECT")
        }
    }

    var buttonBit: UInt32 {
        switch self {
        case .a: return ZKButton.a
        case .b: return ZKButton.b
        case .x: return ZKButton.x
        case .y: return ZKButton.y
        case .l: return ZKButton.l
        case .r: return ZKButton.r
        case .zl: return ZKButton.zl
        case .zr: return ZKButton.zr
        case .start: return ZKButton.start
        case .select: return ZKButton.select
        }
    }
}

// MARK: - Live input capture

/// The live physical-controller input the binding sheet records.
/// GameControllerManager implements this; a page only talks to the store.
protocol ControllerInputCapturing: AnyObject {
    /// Whether a controller with an extended gamepad is connected right now.
    var isControllerConnected: Bool { get }
    /// The connected controller's name for the sheet's status line.
    var connectedControllerName: String? { get }
    /// Starts reporting the first pressed button or moved stick direction.
    /// The manager suppresses guest input while a capture is running.
    func beginInputCapture(_ handler: @escaping (ControllerPhysicalInput) -> Void)
    /// Stops reporting and restores normal controller input.
    func endInputCapture()
}

// MARK: - Store

/// Persisted gamepad mappings + hotkeys + Combo Button set + Auto-Map switch.
///
/// The store is the single writer: every mutation repersists the affected keys
/// and notifies changeHandler so a running GameControllerManager can rebuild
/// its mask immediately. It never touches AppSettings' legacy controller keys.
final class ControllerMappingStore: ObservableObject {
    /// Lazily created once by Swift's static-let rule, so every caller shares
    /// the same instance safely.
    static let shared = ControllerMappingStore()

    /// ON ships by default: the standard gamepad layout applies for all
    /// buttons and axes. Recording any mapping switches it off (the page says
    /// so).
    @Published private(set) var autoMapController: Bool
    /// Custom binding per console input; missing = not bound. Used while
    /// Auto-Map is off.
    @Published private(set) var bindings: [ControllerMappingTarget: ControllerPhysicalInput]
    /// Single physical input per hotkey action; missing = disabled.
    @Published private(set) var hotkeys: [ControllerHotkeyTarget: ControllerPhysicalInput]
    /// The buttons the Combo Button injects while it is held.
    @Published private(set) var comboButtons: Set<ControllerComboButton>

    /// Set by GameControllerManager when the app connects the store; weak so
    /// the manager keeps its own lifetime.
    weak var captureDelegate: ControllerInputCapturing?
    /// Called after every change. GameControllerManager sets this to refresh
    /// the live input mask without waiting for the next controller event.
    var changeHandler: (() -> Void)?

    private let defaults: UserDefaults
    private var captureCompletion: ((ControllerPhysicalInput) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedAutoMap = defaults.object(forKey: Keys.autoMap) != nil
            ? defaults.bool(forKey: Keys.autoMap)
            : true
        autoMapController = storedAutoMap
        // A stored bindings table is authoritative (a cleared row stays
        // cleared); without one this is a fresh install and the standard
        // mapping seeds the rows the page shows while Auto-Map is on.
        bindings = Self.decodeBindings(defaults) ?? Self.standardBindings
        hotkeys = Self.decodeHotkeys(defaults)
        comboButtons = Set(Self.decodeComboButtons(defaults))
    }

    // MARK: Reads

    /// The binding the live controller bridge uses for a console input: the
    /// standard layout while Auto-Map is on, the custom table otherwise.
    func effectiveInput(for target: ControllerMappingTarget) -> ControllerPhysicalInput? {
        autoMapController ? target.standardInput : bindings[target]
    }

    /// The custom binding for a console input (what the row edits).
    func boundInput(for target: ControllerMappingTarget) -> ControllerPhysicalInput? {
        bindings[target]
    }

    func hotkeyInput(for target: ControllerHotkeyTarget) -> ControllerPhysicalInput? {
        hotkeys[target]
    }

    /// The connected controller's name, mirrored by GameControllerManager on
    /// every refresh so the binding sheet's status line follows a controller
    /// that connects while the sheet is open.
    @Published private(set) var controllerName: String? = nil

    var isControllerConnected: Bool { controllerName != nil }

    /// The title a row shows for its current binding (localized input name, or
    /// the standard Not set phrase when the row is unbound).
    func bindingTitle(for target: ControllerMappingTarget) -> String {
        effectiveInput(for: target)?.title ?? L10n.tr("Not set")
    }

    /// The title a hotkey row shows for its current input.
    func hotkeyTitle(for target: ControllerHotkeyTarget) -> String {
        hotkeyInput(for: target)?.title ?? L10n.tr("Not set")
    }

    /// Mirrors the controller bridge's connection state. Called by
    /// GameControllerManager on every refresh; this is not a mapping change, so
    /// it does not notify changeHandler.
    func updateControllerName(_ name: String?) {
        perform { [weak self] in
            guard let self, self.controllerName != name else { return }
            self.controllerName = name
        }
    }

    // MARK: Writes

    /// Turns Auto-Map on (restoring the standard mapping) or off (keeping the
    /// current custom table, which starts out standard).
    func setAutoMap(_ enabled: Bool) {
        perform { [weak self] in
            guard let self, self.autoMapController != enabled else { return }
            self.autoMapController = enabled
            if enabled {
                self.bindings = Self.standardBindings
                self.persistBindings()
            } else {
                self.persistAutoMap()
            }
            self.notifyChange()
        }
    }

    /// Binds (or unbinds, with nil) one console input. Recording a binding is
    /// a manual edit, so it turns Auto-Map off; the page explains this.
    func setBoundInput(_ input: ControllerPhysicalInput?, for target: ControllerMappingTarget) {
        perform { [weak self] in
            guard let self else { return }
            if let input {
                self.bindings[target] = input
            } else {
                self.bindings.removeValue(forKey: target)
            }
            self.autoMapController = false
            self.persistBindings()
            self.notifyChange()
        }
    }

    func setHotkeyInput(_ input: ControllerPhysicalInput?, for target: ControllerHotkeyTarget) {
        perform { [weak self] in
            guard let self else { return }
            if let input {
                self.hotkeys[target] = input
            } else {
                self.hotkeys.removeValue(forKey: target)
            }
            self.persistHotkeys()
            self.notifyChange()
        }
    }

    func setComboButton(_ button: ControllerComboButton, enabled: Bool) {
        perform { [weak self] in
            guard let self else { return }
            if enabled {
                self.comboButtons.insert(button)
            } else {
                self.comboButtons.remove(button)
            }
            self.persistComboButtons()
            self.notifyChange()
        }
    }

    // MARK: Binding sheet capture

    /// Starts reporting the first new physical input to completion. The call
    /// is a no-op while no manager is connected (the sheet then shows "No
    /// controller connected." and the Cancel button still works).
    func beginCapture(_ completion: @escaping (ControllerPhysicalInput) -> Void) {
        perform { [weak self] in
            guard let self else { return }
            self.captureCompletion = completion
            guard let captureDelegate = self.captureDelegate else { return }
            captureDelegate.beginInputCapture { [weak self] input in
                guard let self, let completion = self.captureCompletion else { return }
                self.captureCompletion = nil
                completion(input)
            }
        }
    }

    /// Stops the capture started by beginCapture and drops a pending handler.
    func endCapture() {
        perform { [weak self] in
            guard let self else { return }
            self.captureCompletion = nil
            self.captureDelegate?.endInputCapture()
        }
    }

    // MARK: Persistence

    /// Runs a mutation on the main thread; the pages and the controller bridge
    /// already live there, and bouncing an off-main caller keeps the published
    /// state single-threaded.
    private func perform(_ mutation: @escaping () -> Void) {
        if Thread.isMainThread {
            mutation()
        } else {
            DispatchQueue.main.async(execute: mutation)
        }
    }

    private func notifyChange() {
        changeHandler?()
    }

    private func persistBindings() {
        var raw: [String: String] = [:]
        for (target, input) in bindings {
            raw[target.rawValue] = input.rawValue
        }
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: Keys.bindings)
        }
        persistAutoMap()
    }

    private func persistAutoMap() {
        defaults.set(autoMapController, forKey: Keys.autoMap)
    }

    private func persistHotkeys() {
        var raw: [String: String] = [:]
        for (target, input) in hotkeys {
            raw[target.rawValue] = input.rawValue
        }
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: Keys.hotkeys)
        }
    }

    private func persistComboButtons() {
        let raw = comboButtons.map(\.rawValue).sorted()
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: Keys.comboButtons)
        }
    }

    private static func decodeBindings(_ defaults: UserDefaults) -> [ControllerMappingTarget: ControllerPhysicalInput]? {
        guard let data = defaults.data(forKey: Keys.bindings),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        var result: [ControllerMappingTarget: ControllerPhysicalInput] = [:]
        for (targetRaw, inputRaw) in raw {
            guard let target = ControllerMappingTarget(rawValue: targetRaw),
                  let input = ControllerPhysicalInput(rawValue: inputRaw) else { continue }
            result[target] = input
        }
        return result
    }

    private static func decodeHotkeys(_ defaults: UserDefaults) -> [ControllerHotkeyTarget: ControllerPhysicalInput] {
        guard let data = defaults.data(forKey: Keys.hotkeys),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        var result: [ControllerHotkeyTarget: ControllerPhysicalInput] = [:]
        for (targetRaw, inputRaw) in raw {
            guard let target = ControllerHotkeyTarget(rawValue: targetRaw),
                  let input = ControllerPhysicalInput(rawValue: inputRaw) else { continue }
            result[target] = input
        }
        return result
    }

    private static func decodeComboButtons(_ defaults: UserDefaults) -> [ControllerComboButton] {
        guard let data = defaults.data(forKey: Keys.comboButtons),
              let raw = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return raw.compactMap(ControllerComboButton.init(rawValue:))
    }

    /// The standard gamepad layout the Auto-Map switch applies.
    static var standardBindings: [ControllerMappingTarget: ControllerPhysicalInput] {
        var result: [ControllerMappingTarget: ControllerPhysicalInput] = [:]
        for target in ControllerMappingTarget.allCases {
            result[target] = target.standardInput
        }
        return result
    }

    private enum Keys {
        static let autoMap = "ControllerMapping.autoMap"
        static let bindings = "ControllerMapping.bindings.v1"
        static let hotkeys = "ControllerMapping.hotkeys.v1"
        static let comboButtons = "ControllerMapping.comboButtons.v1"
    }
}
