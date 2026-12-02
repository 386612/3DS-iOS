//
//  UpdatePackage.swift
//  3ds2apple macOS launcher
//
//  Optional decrypted game-update CIA associated with an existing base game.
//  The original update CIA is pushed to Documents/Games/<BASE_TITLEID>/update.cia;
//  content 0 (extracted CXI) is used for the local AOT build under the base title.
//

import Foundation

struct UpdatePackageInfo: Equatable {
    var baseTitleID: String
    var updateTitleID: String
    var version: UInt32
    var ciaPath: String
    var contentZeroPath: String
    var bytes: Int64
    var sha256: String
    var contentZeroBytes: Int64
    /// Set after the local AOT update build; deploy refuses an unbuilt update.
    var aotBuiltAt: Date? = nil
    /// SHA-256 of the update GamePack recorded under the base title.
    var aotPackSha256: String? = nil
}

/// One decrypted DLC CIA associated with a base game (data-only; pushed to
/// Documents/Games/<BASE_TITLE_ID>/dlc/*.cia and discovered by the iOS app).
struct DlcPackageInfo: Equatable {
    var dlcTitleID: String
    var baseTitleID: String
    var version: UInt32
    var contentCount: Int
    var ciaPath: String
    var bytes: Int64
    var sha256: String

    /// Remote file name inside Documents/Games/<BASE_TITLE_ID>/dlc/.
    var fileName: String { (ciaPath as NSString).lastPathComponent }
}

/// Result of "3ds2apple-pack dlc inspect --json".
struct DlcInspection: Equatable {
    var dlcTitleID: String
    var baseTitleID: String
    var version: UInt32
    var contents: [UpdateContentInfo]
    var encrypted: Bool
}

struct UpdateContentInfo: Equatable {
    var index: UInt16
    var bytes: Int64
    var encrypted: Bool
}

struct UpdateInspection: Equatable {
    var baseTitleID: String
    var updateTitleID: String
    var version: UInt32
    var contents: [UpdateContentInfo]
    var contentZeroBytes: Int64
    var encrypted: Bool
}
