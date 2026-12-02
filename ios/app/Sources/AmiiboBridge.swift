//
//  AmiiboBridge.swift
//  3ds2apple
//
//  0.5.0 final: the C ABI side of the in-game Amiibo page. The app copies the
//  picked .bin into Documents/Amiibo and points the runtime at it; the runtime
//  reads the dump into memory and serves it as an amiibo tag. Both calls can be
//  made while a game runs (gpu patch: the next scan/tag read sees the change).
//  Returning -1 leaves the previous amiibo (or none) in place; the reason is in
//  zk_last_error() on the calling thread.
//
//  Contract (ios/ZakuroBridge.h, task-37):
//    int32_t zk_set_amiibo_path(const char *path);
//    int32_t zk_clear_amiibo(void);
//

import Foundation

enum AmiiboBridge {
    /// Points the runtime at one amiibo dump file; nil on success.
    static func setPath(_ path: String) -> String? {
        let result = path.withCString { pointer in
            zk_set_amiibo_path(pointer)
        }
        return result == 0 ? nil : lastErrorMessage()
    }

    /// Removes the active amiibo from the runtime; nil on success.
    static func clear() -> String? {
        zk_clear_amiibo() == 0 ? nil : lastErrorMessage()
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
