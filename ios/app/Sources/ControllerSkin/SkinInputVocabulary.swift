//
//  SkinInputVocabulary.swift
//  3ds2apple
//
//  Input names a 3DS skin can carry in its items. The base names come from the
//  DeltaSkin format; ManicEMU adds l1/r1/l2/r2 names and a list of extended
//  function keys. Only the names in controlByInput / analog / touch drive our
//  controls; every other name is reported as unsupported by the importer and
//  never fails the import.
//

import Foundation

public enum SkinInputVocabulary {
    /// Simple button names mapped to our control keys.
    public static let controlByInput: [String: SkinControlKey] = [
        "a": .buttonA,
        "b": .buttonB,
        "x": .buttonX,
        "y": .buttonY,
        // Delta writes l/r, the 3DS skins in the wild use l1/r1 and l2/r2.
        "l": .buttonL,
        "r": .buttonR,
        "l1": .buttonL,
        "r1": .buttonR,
        "l2": .buttonZL,
        "r2": .buttonZR,
        "start": .buttonStart,
        "select": .buttonSelect,
        "homeMenu": .settings,
        "menu": .settings,
        "quickSave": .quickSave,
        "quickLoad": .quickLoad,
        "reverseScreens": .swapScreens,
        "fastForward": .fastForward,
        "toggleFastForward": .fastForward
    ]

    /// Thumbstick directions mapped to our two analog sticks.
    public static let analogByInput: [String: SkinControlKey] = [
        "leftThumbstickUp": .circlePad,
        "leftThumbstickDown": .circlePad,
        "leftThumbstickLeft": .circlePad,
        "leftThumbstickRight": .circlePad,
        "rightThumbstickUp": .cStick,
        "rightThumbstickDown": .cStick,
        "rightThumbstickLeft": .cStick,
        "rightThumbstickRight": .cStick
    ]

    public static let touchInputs: Set<String> = ["touchScreenX", "touchScreenY"]

    /// ManicEMU extended function keys. They are recognised so the import report
    /// can say "supported by ManicEMU, ignored here" instead of "unknown name".
    public static let extendedFunctionInputs: Set<String> = [
        "flex", "volume", "saveStates", "cheatCodes", "skins", "filters",
        "screenshot", "haptics", "controllers", "orientation", "functionLayout",
        "restart", "resolution", "quit", "amiibo", "blowing", "palette",
        "swapDisk", "shake", "toggleAnalog", "retroAchievements", "fastForward2x",
        "fastForward3x", "fastForward4x", "airPlayScaling", "airPlayLayout",
        "gameplayManuals", "triggerPro", "tvType", "leftDifficulty",
        "rightDifficulty", "screenScaling", "j2meSettings", "dosSettings",
        "insertDisc", "coreSettings", "rewind", "slowMotion", "wswanRotation",
        "ndsLidToggle", "skinButtonBinding", "mode"
    ]

    public static func control(for input: String) -> SkinControlKey? {
        controlByInput[input]
    }

    public static func analogControl(for input: String) -> SkinControlKey? {
        analogByInput[input]
    }

    public static func isTouchInput(_ input: String) -> Bool {
        touchInputs.contains(input)
    }

    /// True for names we know what they mean (even if we ignore them): used by
    /// the validator to choose the warning text.
    public static func isRecognised(_ input: String) -> Bool {
        controlByInput[input] != nil
            || analogByInput[input] != nil
            || touchInputs.contains(input)
            || extendedFunctionInputs.contains(input)
    }

    /// The control an input drives, or nil for unsupported/unknown names.
    public static func mappedControl(for input: String) -> SkinControlKey? {
        controlByInput[input]
    }

    /// The analog control a thumbstick input drives, or nil.
    public static func mappedAnalog(for inputs: [String]) -> SkinControlKey? {
        let controls = inputs.compactMap { analogByInput[$0] }
        guard controls.count == inputs.count, let first = controls.first else { return nil }
        return controls.allSatisfy { $0 == first } ? first : nil
    }

    /// True when the four direction values describe a standard D-pad
    /// (up -> up, down -> down, left -> left, right -> right). Only that shape
    /// is imported; a D-pad mapped to other buttons is reported and skipped.
    public static func isStandardDpad(_ map: [String: String]) -> Bool {
        guard let up = map["up"], let down = map["down"],
              let left = map["left"], let right = map["right"] else {
            return false
        }
        return up == "up" && down == "down" && left == "left" && right == "right"
    }
}
