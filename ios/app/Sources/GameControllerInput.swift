//
//  GameControllerInput.swift
//  3ds2apple
//
//  I3-T1: MFi / Xbox / DualSense controllers → InputState.
//
//  Every change recomputes the whole controller mask from each button's
//  isPressed state, so there is no per-bit bookkeeping that can get out of
//  sync when controllers connect, disconnect or repeat events.
//
//  0.2.0 C adds a radial stick dead zone and physical-button → 3DS-button
//  remapping. 0.2.0 final adds physical hotkey combinations: a 2–4 button
//  combination triggers a GameView action once and its buttons are suppressed
//  from the guest while the combination is held.
//
//  0.5.0-beta1 adds the controller-mapping model path. When the app connects a
//  ControllerMappingStore (ROMSession → setMappingStore) the manager uses that
//  store instead of AppSettings' legacy buttonMap/hotkeyMap:
//  - Auto-Map ON applies the standard layout (buttons/dpad identity, left
//    stick = Circle Pad, right stick = C-stick), exactly the stock behaviour;
//  - Auto-Map OFF applies the store's per-row bindings (a console input bound
//    to a button or a thumbstick direction, analog values pass through);
//  - the Hotkeys list is a single physical input per action with the optional
//    Hotkey Enable modifier; the Combo Button injects its configured 3DS
//    buttons while it is held;
//  - the binding sheet records the first new button press or stick movement.
//  A nil store keeps the legacy path unchanged, so older callers are
//  unaffected.
//

import Foundation
import GameController

/// Bridges hardware controllers into the shared `InputState`.
final class GameControllerManager {
    private let input: InputState
    private let onConnectionChange: (String?) -> Void
    /// Called once per hotkey press cycle on the main thread.
    private let onHotkey: ((HotkeyAction) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var running = false
    /// Radial dead zone applied to both thumbsticks (0...0.35).
    private var deadzone: Float = 0.14
    /// Physical button raw value -> GamepadAction raw value (legacy path).
    private var buttonMap: [String: String] = AppSettings.defaultControllerButtonMap
    /// Hotkey action raw value -> physical button raw values, parsed on refresh.
    private var hotkeyMap: [String: [String]] = [:]
    /// Buttons of the hotkey currently being held (suppressed from the guest).
    private var activeHotkeyButtons: Set<String> = []
    /// UI hotkey recorder: receives the currently pressed physical buttons.
    private var recordingHandler: (([PhysicalControllerButton]) -> Void)?

    // MARK: 0.5.0-beta1 mapping model

    /// The Gamepad page's persisted mappings/hotkeys. nil keeps the legacy
    /// AppSettings path above; GameControllerInput never creates one itself.
    private var mappingStore: ControllerMappingStore?
    /// Binding-sheet recorder: receives the first new physical input.
    private var inputCaptureHandler: ((ControllerPhysicalInput) -> Void)?
    /// Inputs already reported to the current capture handler.
    private var capturedInputs: Set<ControllerPhysicalInput> = []
    /// Hotkeys currently held in the mapping model, for edge detection.
    private var activeMappingHotkeys: Set<ControllerHotkeyTarget> = []
    /// Whether the Combo Button hotkey is held this refresh.
    private var comboButtonActive = false
    /// HOME edge detection: fires the in-game menu once per press.
    private var homeWasActive = false
    /// Human-readable name of the connected controller, if any.
    private(set) var connectedControllerName: String?

    /// Extra hotkey callbacks for the mapping model's actions that have no
    /// legacy HotkeyAction equivalent: close game, pause/resume and Turbo Hold
    /// (pressed true on the press and false on the release). GameView sets
    /// this through ROMSession; nil drops those actions.
    var onMappingHotkey: ((ControllerHotkeyTarget, Bool) -> Void)?

    init(input: InputState,
         onHotkey: ((HotkeyAction) -> Void)? = nil,
         onConnectionChange: @escaping (String?) -> Void) {
        self.input = input
        self.onHotkey = onHotkey
        self.onConnectionChange = onConnectionChange
    }

    /// Updates the radial stick dead zone (main thread).
    func setDeadzone(_ value: Double) {
        deadzone = Float(min(max(value, 0), 0.35))
        refresh()
    }

    /// Replaces the physical button mapping (main thread, legacy path).
    func setButtonMap(_ map: [String: String]) {
        buttonMap = map
        refresh()
    }

    /// Replaces the hotkey combinations (main thread, legacy path).
    func setHotkeyMap(_ map: [String: [String]]) {
        hotkeyMap = map
        activeHotkeyButtons = []
        refresh()
    }

    /// Connects (or disconnects, with nil) the Gamepad page's mapping store.
    /// The store becomes the source of truth for the controller mask and
    /// hotkeys; nil restores the legacy AppSettings path. The manager wires the
    /// store's change notification and capture delegate so the pages work
    /// without further coupling.
    func setMappingStore(_ store: ControllerMappingStore?) {
        if mappingStore !== store {
            mappingStore?.changeHandler = nil
            mappingStore?.updateControllerName(nil)
        }
        mappingStore = store
        if let store {
            store.changeHandler = { [weak self] in
                self?.refresh()
            }
            store.captureDelegate = self
        }
        activeMappingHotkeys = []
        comboButtonActive = false
        homeWasActive = false
        refresh()
    }

    /// Starts reporting the first new physical input for the Gamepad page's
    /// binding sheet. Guest input stays released until endInputCapture.
    func beginInputCapture(_ handler: @escaping (ControllerPhysicalInput) -> Void) {
        inputCaptureHandler = handler
        capturedInputs = []
        refresh()
    }

    /// Stops reporting a capture and restores normal controller input.
    func endInputCapture() {
        inputCaptureHandler = nil
        capturedInputs = []
        refresh()
    }

    /// Starts/stops the UI recorder; while recording, controller input is
    /// suppressed and no hotkey fires, and the pressed buttons are published.
    func beginRecording(_ handler: @escaping ([PhysicalControllerButton]) -> Void) {
        recordingHandler = handler
        activeHotkeyButtons = []
        refresh()
    }

    func endRecording() {
        recordingHandler = nil
        refresh()
    }

    /// Observes connections and attaches paddles that are already connected.
    /// Main thread.
    func start() {
        guard !running else { return }
        running = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            if let controller = note.object as? GCController {
                self.attach(controller)
            }
            self.refresh()
        })
        observers.append(center.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh()
        })
        GCController.controllers().forEach(attach)
        refresh()
        AppLog.log("[3ds2apple] controller support started")
    }

    /// Main thread.
    func stop() {
        guard running else { return }
        running = false
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        recordingHandler = nil
        inputCaptureHandler = nil
        capturedInputs = []
        activeHotkeyButtons = []
        activeMappingHotkeys = []
        comboButtonActive = false
        homeWasActive = false
        connectedControllerName = nil
        if let mappingStore {
            mappingStore.changeHandler = nil
            mappingStore.captureDelegate = nil
            mappingStore.updateControllerName(nil)
        }
        input.clearController()
    }

    // MARK: - Wiring

    private func attach(_ controller: GCController) {
        guard let gamepad = controller.extendedGamepad else { return }
        let handler: (GCControllerButtonInput, Float, Bool) -> Void = { [weak self] _, _, _ in
            self?.refresh()
        }
        for button in Self.allInputs(of: gamepad) {
            button.valueChangedHandler = handler
        }
        if let options = gamepad.buttonOptions {
            options.valueChangedHandler = handler
        }
        if let home = gamepad.buttonHome {
            home.valueChangedHandler = handler
        }
        gamepad.leftThumbstick.valueChangedHandler = { [weak self] _, _, _ in
            self?.refresh()
        }
        gamepad.rightThumbstick.valueChangedHandler = { [weak self] _, _, _ in
            self?.refresh()
        }
    }

    /// Recomputes buttons + sticks from the currently connected pads.
    /// Runs on the main thread (notification queue and input handlers).
    private func refresh() {
        var pressed: Set<PhysicalControllerButton> = []
        var gamepads: [GCExtendedGamepad] = []
        var controllerName: String?
        var stickX: Float = 0
        var stickY: Float = 0
        var cStickX: Float = 0
        var cStickY: Float = 0

        for controller in GCController.controllers() {
            guard let gamepad = controller.extendedGamepad else { continue }
            gamepads.append(gamepad)
            pressed.formUnion(pressedButtons(on: gamepad))
            if controllerName == nil {
                controllerName = controller.vendorName
            }
            if stickX == 0 && stickY == 0 {
                (stickX, stickY) = Self.applyDeadzone(
                    x: gamepad.leftThumbstick.xAxis.value,
                    y: gamepad.leftThumbstick.yAxis.value,
                    deadzone: deadzone
                )
            }
            if cStickX == 0 && cStickY == 0 {
                (cStickX, cStickY) = Self.applyDeadzone(
                    x: gamepad.rightThumbstick.xAxis.value,
                    y: gamepad.rightThumbstick.yAxis.value,
                    deadzone: deadzone
                )
            }
        }
        connectedControllerName = controllerName
        // Mirror the connection so the Gamepad page's binding sheet can show
        // whether a controller can feed it right now.
        mappingStore?.updateControllerName(controllerName)

        // Gamepad page binding sheet: publish the first new button/stick input,
        // but do not send any controller input to the guest while it is open.
        if let inputCaptureHandler {
            let active = Self.activePhysicalInputs(on: gamepads)
            let newlyActive = active.subtracting(capturedInputs)
            capturedInputs = active
            input.setControllerButtons(0)
            input.setControllerStick(x: 0, y: 0)
            input.setControllerCStick(x: 0, y: 0)
            onConnectionChange(controllerName)
            if let captured = Self.preferredCapture(from: newlyActive) {
                inputCaptureHandler(captured)
            }
            return
        }

        // Legacy hotkey recorder: publish the pressed set to the recorder UI,
        // but do not send controller input to the guest and do not fire
        // hotkeys.
        if let recordingHandler {
            recordingHandler(Array(pressed))
            input.setControllerButtons(0)
            input.setControllerStick(x: 0, y: 0)
            input.setControllerCStick(x: 0, y: 0)
            onConnectionChange(controllerName)
            return
        }

        // The 0.5.0-beta1 Gamepad page model replaces the legacy mapping when
        // the app connects it; otherwise the legacy path below is unchanged.
        if let mappingStore {
            refresh(mappingStore: mappingStore,
                    gamepads: gamepads,
                    controllerName: controllerName)
            return
        }

        // Release the active hotkey once any of its buttons is up.
        if !activeHotkeyButtons.isEmpty {
            let stillHeld = activeHotkeyButtons.allSatisfy { raw in
                pressed.contains { $0.rawValue == raw }
            }
            if !stillHeld {
                activeHotkeyButtons = []
            }
        }

        // Fire the longest matching 2–4 button combination once per hold.
        if activeHotkeyButtons.isEmpty {
            let pressedRaw = Set(pressed.map { $0.rawValue })
            let matches = hotkeyMap
                .compactMap { action, buttons -> (HotkeyAction, [String])? in
                    guard let action = HotkeyAction(rawValue: action),
                          buttons.count >= 2, buttons.count <= 4,
                          buttons.allSatisfy({ pressedRaw.contains($0) }) else { return nil }
                    return (action, buttons)
                }
                .sorted { $0.1.count > $1.1.count }
            if let match = matches.first {
                activeHotkeyButtons = Set(match.1)
                onHotkey?(match.0)
            }
        }

        var mask: UInt32 = 0
        for gamepad in gamepads {
            mask |= buttonMask(from: gamepad)
        }
        input.setControllerButtons(mask)
        input.setControllerStick(x: stickX, y: stickY)
        input.setControllerCStick(x: cStickX, y: cStickY)
        onConnectionChange(controllerName)
    }

    // MARK: - 0.5.0-beta1 mapping model

    /// Builds the guest input from the Gamepad page's mapping store.
    ///
    /// Auto-Map ON: standard layout (buttons/D-pad identity, left stick is the
    /// Circle Pad, right stick the C-stick) with the store's hotkeys applied.
    /// Auto-Map OFF: every console input reads its own binding; a stick
    /// direction binding passes its analog value through, a button binding
    /// presses the input fully. Hotkey inputs are suppressed from the guest,
    /// the Combo Button injects its button set while held, and a bound HOME
    /// opens the in-game menu once per press.
    private func refresh(mappingStore store: ControllerMappingStore,
                         gamepads: [GCExtendedGamepad],
                         controllerName: String?) {
        let active = Self.activePhysicalInputs(on: gamepads)
        var suppressed: Set<ControllerPhysicalInput> = []
        var activeTargets: Set<ControllerHotkeyTarget> = []

        let enableInput = store.hotkeyInput(for: .hotkeyEnable)
        let enableHeld = enableInput.map { active.contains($0) } ?? true
        if let enableInput, enableHeld {
            suppressed.insert(enableInput)
        }

        for target in ControllerHotkeyTarget.allCases where target != .hotkeyEnable {
            guard let physical = store.hotkeyInput(for: target) else { continue }
            let triggered = active.contains(physical) && enableHeld
            if triggered {
                activeTargets.insert(target)
                suppressed.insert(physical)
                let wasActive = activeMappingHotkeys.contains(target)
                if target.isHoldAction {
                    if !wasActive { onMappingHotkey?(target, true) }
                } else if target != .comboButton, !wasActive {
                    if let legacy = target.legacyAction {
                        onHotkey?(legacy)
                    } else {
                        onMappingHotkey?(target, true)
                    }
                }
            } else if activeMappingHotkeys.contains(target), target.isHoldAction {
                onMappingHotkey?(target, false)
            }
        }
        activeMappingHotkeys = activeTargets
        comboButtonActive = activeTargets.contains(.comboButton)

        var mask: UInt32 = 0
        var circleX: Float = 0
        var circleY: Float = 0
        var cStickX: Float = 0
        var cStickY: Float = 0
        var homeActive = false

        if store.autoMapController {
            // Standard layout: the stock 0.2.0+ behaviour, with hotkey inputs
            // suppressed.
            for gamepad in gamepads {
                for button in PhysicalControllerButton.allCases where Self.isPressed(button, on: gamepad) {
                    let physical = Self.physicalInput(for: button)
                    guard !suppressed.contains(physical) else { continue }
                    mask |= button.defaultAction.buttonBit
                }
                let left = Self.filterSuppressedStick(
                    Self.applyDeadzone(x: gamepad.leftThumbstick.xAxis.value,
                                       y: gamepad.leftThumbstick.yAxis.value,
                                       deadzone: deadzone),
                    negativeX: .leftStickLeft,
                    positiveX: .leftStickRight,
                    negativeY: .leftStickDown,
                    positiveY: .leftStickUp,
                    suppressed: suppressed
                )
                if circleX == 0 && circleY == 0 {
                    circleX = left.0
                    circleY = left.1
                }
                let right = Self.filterSuppressedStick(
                    Self.applyDeadzone(x: gamepad.rightThumbstick.xAxis.value,
                                       y: gamepad.rightThumbstick.yAxis.value,
                                       deadzone: deadzone),
                    negativeX: .rightStickLeft,
                    positiveX: .rightStickRight,
                    negativeY: .rightStickDown,
                    positiveY: .rightStickUp,
                    suppressed: suppressed
                )
                if cStickX == 0 && cStickY == 0 {
                    cStickX = right.0
                    cStickY = right.1
                }
            }
            homeActive = active.contains(.buttonHome) && !suppressed.contains(.buttonHome)
        } else {
            for target in ControllerMappingTarget.allCases {
                guard let physical = store.boundInput(for: target) else { continue }
                guard !suppressed.contains(physical) else { continue }
                switch target {
                case .circleUp:
                    circleY += Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .circleDown:
                    circleY -= Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .circleLeft:
                    circleX -= Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .circleRight:
                    circleX += Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .cStickUp:
                    cStickY += Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .cStickDown:
                    cStickY -= Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .cStickLeft:
                    cStickX -= Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .cStickRight:
                    cStickX += Self.analogValue(for: physical, on: gamepads, deadzone: deadzone)
                case .home:
                    homeActive = Self.isPhysicalInputActive(physical, on: gamepads)
                default:
                    guard let bit = target.buttonBit else { continue }
                    if Self.isPhysicalInputActive(physical, on: gamepads) {
                        mask |= bit
                    }
                }
            }
        }

        if comboButtonActive {
            for button in store.comboButtons {
                mask |= button.buttonBit
            }
        }

        if homeActive && !homeWasActive {
            onHotkey?(.openMenu)
        }
        homeWasActive = homeActive

        input.setControllerButtons(mask)
        input.setControllerStick(x: Self.clampAxis(circleX),
                                 y: Self.clampAxis(circleY))
        input.setControllerCStick(x: Self.clampAxis(cStickX),
                                  y: Self.clampAxis(cStickY))
        onConnectionChange(controllerName)
    }

    /// Radius below `deadzone` reports (0,0); above it the vector is rescaled so
    /// full deflection still reaches 1.0 on both sticks.
    private static func applyDeadzone(x: Float, y: Float,
                                      deadzone: Float) -> (Float, Float) {
        let magnitude = sqrt(x * x + y * y)
        guard magnitude > 0.0001 else { return (0, 0) }
        guard magnitude > deadzone else { return (0, 0) }
        let scaled = (magnitude - deadzone) / (1 - deadzone)
        let scale = scaled / magnitude
        return (x * scale, y * scale)
    }

    /// Removes the directions of a stick vector that a mapping hotkey holds:
    /// a mapped hotkey's input is never sent to the guest, even when it is a
    /// thumbstick direction.
    private static func filterSuppressedStick(_ vector: (Float, Float),
                                              negativeX: ControllerPhysicalInput,
                                              positiveX: ControllerPhysicalInput,
                                              negativeY: ControllerPhysicalInput,
                                              positiveY: ControllerPhysicalInput,
                                              suppressed: Set<ControllerPhysicalInput>) -> (Float, Float) {
        var x = vector.0
        var y = vector.1
        if x < 0 && suppressed.contains(negativeX) { x = 0 }
        if x > 0 && suppressed.contains(positiveX) { x = 0 }
        if y < 0 && suppressed.contains(negativeY) { y = 0 }
        if y > 0 && suppressed.contains(positiveY) { y = 0 }
        return (x, y)
    }

    private func buttonMask(from gamepad: GCExtendedGamepad) -> UInt32 {
        var mask: UInt32 = 0
        for button in PhysicalControllerButton.allCases {
            guard Self.isPressed(button, on: gamepad) else { continue }
            // A triggered hotkey's buttons are never sent to the guest.
            if activeHotkeyButtons.contains(button.rawValue) { continue }
            let raw = buttonMap[button.rawValue]
            let action = raw.flatMap(GamepadAction.init(rawValue:)) ?? button.defaultAction
            mask |= action.buttonBit
        }
        return mask
    }

    private func pressedButtons(on gamepad: GCExtendedGamepad) -> Set<PhysicalControllerButton> {
        var set: Set<PhysicalControllerButton> = []
        for button in PhysicalControllerButton.allCases where Self.isPressed(button, on: gamepad) {
            set.insert(button)
        }
        return set
    }

    // MARK: - Physical input lookup

    private static func allInputs(of gamepad: GCExtendedGamepad) -> [GCControllerButtonInput] {
        var inputs: [GCControllerButtonInput] = [
            gamepad.buttonA, gamepad.buttonB, gamepad.buttonX, gamepad.buttonY,
            gamepad.leftShoulder, gamepad.rightShoulder,
            gamepad.leftTrigger, gamepad.rightTrigger,
            gamepad.dpad.up, gamepad.dpad.down, gamepad.dpad.left, gamepad.dpad.right
        ]
        inputs.append(gamepad.buttonMenu)
        if let options = gamepad.buttonOptions { inputs.append(options) }
        if let home = gamepad.buttonHome { inputs.append(home) }
        return inputs
    }

    private static func isPressed(_ button: PhysicalControllerButton,
                                  on gamepad: GCExtendedGamepad) -> Bool {
        switch button {
        case .a: return gamepad.buttonA.isPressed
        case .b: return gamepad.buttonB.isPressed
        case .x: return gamepad.buttonX.isPressed
        case .y: return gamepad.buttonY.isPressed
        case .l: return gamepad.leftShoulder.isPressed
        case .r: return gamepad.rightShoulder.isPressed
        case .zl: return gamepad.leftTrigger.isPressed
        case .zr: return gamepad.rightTrigger.isPressed
        case .start: return gamepad.buttonMenu.isPressed
        case .select: return gamepad.buttonOptions?.isPressed == true
        case .dpadUp: return gamepad.dpad.up.isPressed
        case .dpadDown: return gamepad.dpad.down.isPressed
        case .dpadLeft: return gamepad.dpad.left.isPressed
        case .dpadRight: return gamepad.dpad.right.isPressed
        }
    }

    /// The mapping-model input for one legacy physical button.
    private static func physicalInput(for button: PhysicalControllerButton) -> ControllerPhysicalInput {
        switch button {
        case .a: return .buttonA
        case .b: return .buttonB
        case .x: return .buttonX
        case .y: return .buttonY
        case .l: return .buttonL
        case .r: return .buttonR
        case .zl: return .buttonZL
        case .zr: return .buttonZR
        case .start: return .buttonStart
        case .select: return .buttonSelect
        case .dpadUp: return .dpadUp
        case .dpadDown: return .dpadDown
        case .dpadLeft: return .dpadLeft
        case .dpadRight: return .dpadRight
        }
    }

    /// Whether a button-like physical input is pressed. Stick directions are
    /// analog and go through analogValue/isPhysicalInputActive instead.
    private static func isPressed(_ input: ControllerPhysicalInput,
                                  on gamepad: GCExtendedGamepad) -> Bool {
        switch input {
        case .buttonA: return gamepad.buttonA.isPressed
        case .buttonB: return gamepad.buttonB.isPressed
        case .buttonX: return gamepad.buttonX.isPressed
        case .buttonY: return gamepad.buttonY.isPressed
        case .buttonL: return gamepad.leftShoulder.isPressed
        case .buttonR: return gamepad.rightShoulder.isPressed
        case .buttonZL: return gamepad.leftTrigger.isPressed
        case .buttonZR: return gamepad.rightTrigger.isPressed
        case .buttonStart: return gamepad.buttonMenu.isPressed
        case .buttonSelect: return gamepad.buttonOptions?.isPressed == true
        case .buttonHome: return gamepad.buttonHome?.isPressed == true
        case .dpadUp: return gamepad.dpad.up.isPressed
        case .dpadDown: return gamepad.dpad.down.isPressed
        case .dpadLeft: return gamepad.dpad.left.isPressed
        case .dpadRight: return gamepad.dpad.right.isPressed
        case .leftStickUp, .leftStickDown, .leftStickLeft, .leftStickRight,
             .rightStickUp, .rightStickDown, .rightStickLeft, .rightStickRight:
            return false
        }
    }

    /// Every physical input currently active across the connected pads.
    /// Thumbstick directions count once the axis passes the capture threshold,
    /// so the binding sheet reacts to "move" as well as to a button press.
    private static func activePhysicalInputs(on gamepads: [GCExtendedGamepad]) -> Set<ControllerPhysicalInput> {
        let stickThreshold: Float = 0.55
        var result: Set<ControllerPhysicalInput> = []
        for gamepad in gamepads {
            for button in PhysicalControllerButton.allCases where isPressed(button, on: gamepad) {
                result.insert(physicalInput(for: button))
            }
            if gamepad.buttonHome?.isPressed == true {
                result.insert(.buttonHome)
            }
            let leftX = gamepad.leftThumbstick.xAxis.value
            let leftY = gamepad.leftThumbstick.yAxis.value
            if leftY > stickThreshold { result.insert(.leftStickUp) }
            if leftY < -stickThreshold { result.insert(.leftStickDown) }
            if leftX > stickThreshold { result.insert(.leftStickRight) }
            if leftX < -stickThreshold { result.insert(.leftStickLeft) }
            let rightX = gamepad.rightThumbstick.xAxis.value
            let rightY = gamepad.rightThumbstick.yAxis.value
            if rightY > stickThreshold { result.insert(.rightStickUp) }
            if rightY < -stickThreshold { result.insert(.rightStickDown) }
            if rightX > stickThreshold { result.insert(.rightStickRight) }
            if rightX < -stickThreshold { result.insert(.rightStickLeft) }
        }
        return result
    }

    /// The first newly active input for the binding sheet: buttons win over
    /// stick directions, and the declaration order keeps it deterministic.
    private static func preferredCapture(from inputs: Set<ControllerPhysicalInput>) -> ControllerPhysicalInput? {
        let buttons = ControllerPhysicalInput.allCases.filter {
            inputs.contains($0) && !$0.isStickDirection
        }
        if let first = buttons.first { return first }
        return ControllerPhysicalInput.allCases.first { inputs.contains($0) }
    }

    /// The 0...1 amount a physical input contributes to an analog target.
    /// A stick direction returns its deadzoned axis component; a digital
    /// button returns 1 while it is pressed. Values from several controllers
    /// merge with max.
    private static func analogValue(for input: ControllerPhysicalInput,
                                    on gamepads: [GCExtendedGamepad],
                                    deadzone: Float) -> Float {
        var value: Float = 0
        for gamepad in gamepads {
            switch input {
            case .leftStickUp:
                value = max(value, positiveAxis(gamepad.leftThumbstick.yAxis.value, deadzone: deadzone))
            case .leftStickDown:
                value = max(value, positiveAxis(-gamepad.leftThumbstick.yAxis.value, deadzone: deadzone))
            case .leftStickLeft:
                value = max(value, positiveAxis(-gamepad.leftThumbstick.xAxis.value, deadzone: deadzone))
            case .leftStickRight:
                value = max(value, positiveAxis(gamepad.leftThumbstick.xAxis.value, deadzone: deadzone))
            case .rightStickUp:
                value = max(value, positiveAxis(gamepad.rightThumbstick.yAxis.value, deadzone: deadzone))
            case .rightStickDown:
                value = max(value, positiveAxis(-gamepad.rightThumbstick.yAxis.value, deadzone: deadzone))
            case .rightStickLeft:
                value = max(value, positiveAxis(-gamepad.rightThumbstick.xAxis.value, deadzone: deadzone))
            case .rightStickRight:
                value = max(value, positiveAxis(gamepad.rightThumbstick.xAxis.value, deadzone: deadzone))
            default:
                value = max(value, isPressed(input, on: gamepad) ? 1 : 0)
            }
        }
        return min(value, 1)
    }

    /// One direction of an axis after the radial dead zone, 0...1.
    private static func positiveAxis(_ raw: Float, deadzone: Float) -> Float {
        let clamped = max(raw, 0)
        guard clamped > deadzone else { return 0 }
        let span = max(1 - deadzone, 0.001)
        return min((clamped - deadzone) / span, 1)
    }

    /// Whether a physical input is active for a digital console target: a
    /// button is pressed, or a stick direction is pushed at least halfway.
    private static func isPhysicalInputActive(_ input: ControllerPhysicalInput,
                                              on gamepads: [GCExtendedGamepad]) -> Bool {
        if input.isStickDirection {
            return analogValue(for: input, on: gamepads, deadzone: 0.2) >= 0.5
        }
        for gamepad in gamepads where isPressed(input, on: gamepad) {
            return true
        }
        return false
    }

    private static func clampAxis(_ value: Float) -> Float {
        min(max(value, -1), 1)
    }
}

// MARK: - Binding-sheet capture

extension GameControllerManager: ControllerInputCapturing {
    /// A controller whose extended gamepad is attached can feed the binding
    /// sheet; a controller without one (a remote or a keyboard) cannot.
    var isControllerConnected: Bool {
        GCController.controllers().contains { $0.extendedGamepad != nil }
    }
}
