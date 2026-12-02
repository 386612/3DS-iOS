//
//  SystemSettingsBridge.swift
//  3ds2apple
//
//  0.5.0-beta1: applies the System/Graphics settings and the camera picture to
//  the runtime for the next load. Every setter is process-wide and read while a
//  system loads (ios/ZakuroBridge.h, patch 0030), so the app calls them right
//  before zk_create()/zk_create_presented() on the runtime serial queue and a
//  running game keeps the values it loaded with.
//
//  These are all data/configuration settings: none of them introduces code
//  execution or an interpreter path, so the AOT-only launch gate is unchanged.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

enum SystemSettingsBridge {
    /// Applies one snapshot (and the camera frame when the camera source is a
    /// picture) for the next load. Returns user-facing warnings for any setter
    /// the runtime refused; a refusal only means that one setting keeps the
    /// previous value, never that the game cannot start.
    @discardableResult
    static func apply(_ snapshot: SystemSettingsSnapshot,
                      cameraFrames: [CameraSlot: CameraRGBAFrame]) -> [String] {
        var warnings: [String] = []

        func check(_ result: Int32, _ name: String) {
            guard result != 0 else { return }
            warnings.append("\(name): \(lastErrorMessage())")
        }

        check(zk_set_region(Int32(snapshot.region.rawValue)), "zk_set_region")
        check(zk_set_country(Int32(snapshot.countryCode)), "zk_set_country")
        check(zk_set_language(Int32(snapshot.language.rawValue)), "zk_set_language")
        check(zk_set_clock(snapshot.clockMillis), "zk_set_clock")
        let birthday = SystemBirthday.clamped(month: snapshot.birthdayMonth,
                                              day: snapshot.birthdayDay)
        check(zk_set_birthday(Int32(birthday.month), Int32(birthday.day)), "zk_set_birthday")
        check(zk_set_texture_sampling(Int32(snapshot.textureSampling.rawValue)),
              "zk_set_texture_sampling")
        check(zk_set_disable_right_eye(snapshot.disableRightEye ? 1 : 0), "zk_set_disable_right_eye")
        // 0.5.0 final: New 3DS emulation mode, read by the next load.
        check(zk_set_new3ds(snapshot.new3DS ? 1 : 0), "zk_set_new3ds")

        // The three cameras are set separately (0 = inner, 1 = outer left,
        // 2 = outer right). Clear all of them first, then hand over the picture
        // of every camera whose source is Picture; a Blank camera stays cleared
        // and sees a black frame.
        check(zk_clear_camera_frame(-1), "zk_clear_camera_frame")
        for slot in CameraSlot.allCases {
            guard let frame = cameraFrames[slot], !frame.data.isEmpty,
                  frame.width > 0, frame.height > 0 else { continue }
            let result = frame.data.withUnsafeBytes { buffer -> Int32 in
                let pointer = buffer.bindMemory(to: UInt8.self).baseAddress
                return zk_set_camera_frame(Int32(slot.rawValue),
                                           pointer,
                                           UInt32(frame.width),
                                           UInt32(frame.height))
            }
            check(result, "zk_set_camera_frame(\(slot.rawValue))")
        }
        return warnings
    }

    /// One line for the device log: the values the next load will use.
    static func diagnosticsLine(_ snapshot: SystemSettingsSnapshot,
                                cameraFrames: [CameraSlot: CameraRGBAFrame]) -> String {
        let camera = CameraSlot.allCases.map { slot -> String in
            if let frame = cameraFrames[slot] {
                return "\(slot.rawValue):picture \(frame.width)x\(frame.height)"
            }
            return "\(slot.rawValue):blank"
        }.joined(separator: ",")
        return "region=\(snapshot.region.rawValue) country=\(snapshot.countryCode)"
            + " language=\(snapshot.language.rawValue) clock=\(snapshot.clockMillis)"
            + " birthday=\(snapshot.birthdayMonth)/\(snapshot.birthdayDay)"
            + " sampling=\(snapshot.textureSampling.rawValue)"
            + " right_eye=\(snapshot.disableRightEye ? 1 : 0) new3ds=\(snapshot.new3DS ? 1 : 0)"
            + " camera=\(camera)"
    }

    /// 0.5.0 final live camera: pushes one captured frame for one camera while a
    /// game runs (the runtime reads the latest frame without a reload). Returns
    /// a user-facing error, nil on success. Must run on the runtime queue, like
    /// the other zk_* calls.
    static func setLiveCameraFrame(_ frame: CameraRGBAFrame, slot: CameraSlot) -> String? {
        guard !frame.data.isEmpty, frame.width > 0, frame.height > 0 else {
            return "empty camera frame"
        }
        let result = frame.data.withUnsafeBytes { buffer -> Int32 in
            let pointer = buffer.bindMemory(to: UInt8.self).baseAddress
            return zk_set_camera_frame(Int32(slot.rawValue),
                                       pointer,
                                       UInt32(frame.width),
                                       UInt32(frame.height))
        }
        return result == 0 ? nil : lastErrorMessage()
    }

    /// zk_last_error() on the calling thread, copied immediately.
    private static func lastErrorMessage() -> String {
        guard let pointer = zk_last_error() else {
            return L10n.tr("the runtime did not explain")
        }
        let text = String(cString: pointer)
        return text.isEmpty ? L10n.tr("the runtime did not explain") : text
    }
}
