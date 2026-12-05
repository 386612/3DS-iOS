//
//  AOTUnavailableReason.swift
//  3ds2apple
//
//  Why a catalog game cannot be started by this build. Pure Foundation so the
//  host unit tests can cover the user-facing classification: a missing/not
//  built pack is different from a pack that exists but failed to load.
//

import Foundation

/// Why a catalog game cannot be started by this build.
enum AOTUnavailableReason: Equatable {
    /// The catalog says the desktop build did not allocate AOT code.
    case noAOTAllocated
    /// The catalog lists a packFile that is not in the app bundle.
    case packageMissing(String)
    /// dlopen()/registration/title/ABI validation failed; detail is technical.
    case packageInvalid(String)
    /// The catalog entry is a package but does not name bundled game data.
    case noBundledGameData
    /// The catalog names bundled game data that is not in the app bundle.
    case packageGameDataMissing(String)
    /// The linked AOT code belongs to another title.
    case linkedTitleMismatch(expected: String, linked: String)
    /// The catalog expects static AOT code but the binary has none.
    case noLinkedCode
    /// The catalog says its AOT pack was built from a bundled update, but the
    /// app bundle does not contain (or cannot use) that update. The path is the
    /// catalog's updateFile.
    case bundledUpdateMissing(String)
    /// The bundled update exists but failed the cheap identity check (CIA/TMD/
    /// NCCH header, version, or a cached SHA-256 mismatch); the detail is
    /// user-facing and already localized.
    case bundledUpdateInvalid(String)

    /// The pack is present in the bundle but dlopen/registration/title/ABI
    /// validation failed. This is a load failure, not a missing AOT build.
    var isPackageLoadFailure: Bool {
        if case .packageInvalid = self { return true }
        return false
    }

    /// The game is blocked by the bundled update data (single-game IPA 0.6):
    /// the AOT pack was built from that update, so without a usable update the
    /// runtime's AOT check could never match. The UI shows the update-specific
    /// copy, not the missing-AOT or pack-load-failure copy.
    var isBundledUpdateFailure: Bool {
        switch self {
        case .bundledUpdateMissing, .bundledUpdateInvalid: return true
        default: return false
        }
    }

    /// One localized technical sentence for logs and diagnostics. The UI uses
    /// userNoticeTitle/userNoticeMessage for the short user-facing copy.
    var localizedMessage: String {
        switch self {
        case .noAOTAllocated:
            return L10n.tr("The desktop build did not allocate AOT code for this game. Build it on your computer and install that build.")
        case .packageMissing(let path):
            return L10n.format("The game package “%@” is missing from this app. Repackage the app on your computer and reinstall it.", path)
        case .packageInvalid(let detail):
            return L10n.format("The game package could not be loaded: %@", detail)
        case .noBundledGameData:
            return L10n.tr("This game package does not bundle its game data. Build it on your computer with the ROM included and install that build.")
        case .packageGameDataMissing(let path):
            return L10n.format("The game data “%@” is missing from this app. Repackage the app on your computer with the ROM included and reinstall it.", path)
        case .linkedTitleMismatch(let expected, let linked):
            return L10n.format("The AOT code linked into this app is for title %@, not %@. Rebuild the app for this game.", linked, expected)
        case .noLinkedCode:
            return L10n.tr("This app contains no linked AOT code. Build the game on your computer and install that build.")
        case .bundledUpdateMissing(let path):
            return L10n.format("The app's AOT code was built from an update, but the update data “%@” is missing from the app bundle.", path)
        case .bundledUpdateInvalid(let detail):
            return L10n.format("The app's AOT code was built from an update, but the app's update data cannot be used: %@", detail)
        }
    }

    /// The short user-facing title: a missing/not-built pack keeps the "No AOT
    /// build" notice; a pack that exists but failed to load gets its own
    /// load-failure title.
    var userNoticeTitle: String {
        if isPackageLoadFailure || isBundledUpdateFailure {
            return L10n.tr("This game cannot be started")
        }
        return L10n.tr("No AOT build for this game")
    }

    /// The short user-facing message. A load failure never claims that the game
    /// has no AOT build: it asks the user to fully quit and reopen the app.
    var userNoticeMessage: String {
        if isPackageLoadFailure {
            return L10n.tr("The game pack failed to load. Quit and reopen the app, then try again.")
        }
        if isBundledUpdateFailure {
            return L10n.tr("The app's update data does not match its AOT build, so the game cannot start. Install the single-game app built by the desktop launcher again.")
        }
        return localizedMessage
    }
}
