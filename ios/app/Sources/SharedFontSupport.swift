//
//  SharedFontSupport.swift
//  3ds2apple
//
//  The runtime ships its own built-in character set for the console's own text
//  (home menu, applets and titles). The app deliberately does NOT bundle any
//  Noto JP/SC subsets and has no font-language setting: the built-in character
//  set is the default.
//
//  The only optional override is a user-supplied 3DS shared font block:
//    ZAKURO_SHARED_FONT_BLOCK = Documents/Fonts/shared_font.bin
//  It is set only while ConsoleFontFileStore validates the user's file (a valid
//  3DS BCFNT/CFNU block, 3,145,728 B); removing the file unsets the variable so
//  the runtime falls back to its built-in character set. No other shared-font
//  environment variables are set.
//
//  The environment must be in the process before the runtime reads the shared
//  font; App.init calls configure() before anything can load a game. The runtime
//  reads the block once per app launch, so an import/uninstall applies to the
//  next app launch.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

enum SharedFontSupport {
    /// The only shared-font environment variable the app owns: the user's own
    /// 3DS shared font block (gpu patch 0036). It is unset when there is no
    /// valid file, so the runtime keeps its built-in character set.
    static let blockEnvironmentKey = "ZAKURO_SHARED_FONT_BLOCK"

    /// One environment change the configuration applies.
    enum EnvironmentCommand: Equatable {
        case set(key: String, value: String)
        case unset(key: String)

        /// Applies the command to this process; true when the C call succeeded.
        @discardableResult
        func apply() -> Bool {
            switch self {
            case .set(let key, let value):
                return setenv(key, value, 1) == 0
            case .unset(let key):
                return unsetenv(key) == 0
            }
        }
    }

    /// The resolved shared-font setup: the user's block state, the warnings and
    /// the environment commands that were applied.
    struct Configuration: Equatable {
        let consoleFontBlockEnabled: Bool
        let consoleFontBlockPath: String?
        let warnings: [String]
        let commands: [EnvironmentCommand]
    }

    // MARK: - Planning (pure; host-testable)

    /// The user-block part of the environment. Off, or a missing/invalid file,
    /// unsets ZAKURO_SHARED_FONT_BLOCK; the runtime then uses its built-in
    /// character set. No other font environment variable is touched.
    static func consoleFontBlockPlan(enabled: Bool,
                                     path: String?) -> (commands: [EnvironmentCommand],
                                                        warnings: [String]) {
        guard enabled else {
            return ([.unset(key: blockEnvironmentKey)], [])
        }
        guard let path else {
            return ([.unset(key: blockEnvironmentKey)],
                    ["the console font file is enabled but missing or invalid; the runtime's built-in character set is used"])
        }
        return ([.set(key: blockEnvironmentKey, value: path)], [])
    }

    /// Applies the only shared-font environment variable. Call before the first
    /// zk_create (App.init) and after a font import/uninstall so the next game
    /// load in this process sees the block when the runtime has not cached its
    /// font yet.
    @discardableResult
    static func configure(consoleFontBlockPath: String? = nil,
                          consoleFontBlockEnabled: Bool = false) -> Configuration {
        let plan = consoleFontBlockPlan(enabled: consoleFontBlockEnabled,
                                        path: consoleFontBlockPath)
        for command in plan.commands {
            command.apply()
        }
        return Configuration(consoleFontBlockEnabled: consoleFontBlockEnabled,
                             consoleFontBlockPath: consoleFontBlockPath,
                             warnings: plan.warnings,
                             commands: plan.commands)
    }

    // MARK: - Diagnostics

    /// One diagnostics line: the runtime always uses its built-in character set
    /// and the user block is either applied or unset.
    static func diagnosticsLine(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let path = environment[blockEnvironmentKey], !path.isEmpty {
            return "shared_font=builtin shared_font_block=applied:\(path)"
        }
        return "shared_font=builtin shared_font_block=unset"
    }
}
