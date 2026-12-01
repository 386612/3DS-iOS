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
