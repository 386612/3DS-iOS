//
//  DLCBridge.swift
//  3ds2apple
//
//  The real C ABI side of the DLC launch path: zk_set_dlc_paths() before the
//  next load and zk_dlc_status() after it (ios/ZakuroBridge.h,
//  ios/zakuro-ios/docs/dlc.md). DLCModels.swift owns the Foundation-only data
//  model and the DLCBridge protocol; the host tests mock this file instead of
//  linking the static library, so the two stay separate.
//
//  The setter is process-wide and read while a system loads:
//    - it copies the path strings, so the array only has to live for the call;
//    - NULL/0 clears the setting (the next load runs the base game alone);
//    - a failure leaves the previous setting unchanged, which is why the
//      planner clears it explicitly (a previous game's DLC must not leak into
//      this load);
//    - more than DLCContract.maxFiles paths are refused by the library, so the
//      planner caps the list before calling.
//
//  The status line belongs to the load that made the handle; it is copied into a
//  Swift String immediately (the pointer is library-owned and only valid until
//  the next status call on the same thread).
//
//  AOT-only: this file only hands file paths to the runtime. DLC is data read
//  through the emulated RomFS, never executed, so nothing here changes the
//  AOT-only launch gate.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// The runtime-side implementation of DLCBridge.
struct ZakuroDLCBridge: DLCBridge {
    /// zk_set_dlc_paths() for the next zk_create()/zk_create_presented().
    func setPaths(_ paths: [String]) -> String? {
        guard !paths.isEmpty else {
            return zk_set_dlc_paths(nil, 0) == 0 ? nil : Self.lastErrorMessage()
        }
        guard paths.count <= DLCContract.maxFiles else {
            return "the app passed \(paths.count) DLC files (the runtime accepts at most \(DLCContract.maxFiles))"
        }
        // The C ABI takes const char *const *: strdup one UTF-8 C string per
        // path, hand over the pointer array, then free the strings.
        let storage: [UnsafeMutablePointer<CChar>?] = paths.map { strdup($0) }
        defer {
            for pointer in storage {
                if let pointer { free(pointer) }
            }
        }
        let pointers: [UnsafePointer<CChar>?] = storage.map { pointer in
            pointer.map { UnsafePointer($0) }
        }
        let result = pointers.withUnsafeBufferPointer { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return -1 }
            return zk_set_dlc_paths(base, UInt32(buffer.count))
        }
        guard result == 0 else { return Self.lastErrorMessage() }
        return nil
    }

    /// zk_dlc_status() for a loaded system, copied immediately.
    func status(for system: UnsafeMutableRawPointer?) -> String? {
        guard let pointer = zk_dlc_status(system) else { return nil }
        let text = String(cString: pointer)
        return text.isEmpty ? nil : text
    }

    /// zk_last_error() on the calling thread, copied before anything else can
    /// replace it.
    private static func lastErrorMessage() -> String {
        guard let pointer = zk_last_error() else {
            return L10n.tr("the runtime did not explain")
        }
        let text = String(cString: pointer)
        return text.isEmpty ? L10n.tr("the runtime did not explain") : text
    }
}
