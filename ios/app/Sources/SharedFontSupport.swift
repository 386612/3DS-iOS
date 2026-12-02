//
//  SharedFontSupport.swift
//  3ds2apple
//
//  0.5.0 final: the bundled OFL shared fonts and the language the runtime uses
//  for the console's own text.
//
//  iOS ships neither a Japanese nor a Simplified Chinese console font, so the
//  runtime's shared-font loader previously fell back to its ASCII bitmap and
//  Japanese titles (0.5.0 task-45) and later Chinese fan translations showed
//  "?". The app bundles two OFL subsets (Noto Sans JP, JIS X 0208; Noto Sans SC,
//  GB2312) and points the runtime at them with, per gpu patch 0035:
//    ZAKURO_SHARED_FONT      = Japanese font path (always set when present)
//    ZAKURO_SHARED_FONT_CJK  = Simplified Chinese font path (sc mode)
//    ZAKURO_SHARED_FONT_LANG = "jp" or "sc" (default jp)
//
//  The environment must be in the process before the runtime reads the shared
//  font; App.init calls configure(language:) before anything can load a game.
//  The runtime caches the shared font once per app launch, so a Settings change
//  applies after the app is restarted. A missing resource never crashes the app:
//  it logs a warning and keeps the ASCII fallback (and a missing SC font falls
//  back to the Japanese font).
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

enum SharedFontSupport {
    // MARK: - Environment contract (gpu patch 0035)

    /// The Japanese font path the runtime reads (the existing 0.5.0 final key).
    static let environmentKey = "ZAKURO_SHARED_FONT"
    /// The Simplified Chinese font path the runtime reads in sc mode.
    static let cjkEnvironmentKey = "ZAKURO_SHARED_FONT_CJK"
    /// "jp" or "sc"; the runtime picks the character set with this and defaults
    /// to jp when it is unset or invalid.
    static let languageEnvironmentKey = "ZAKURO_SHARED_FONT_LANG"

    // MARK: - Bundled resources (Resources root, copied by XcodeGen)

    static let resourceName = "NotoSansJP-Regular-subset"
    static let simplifiedChineseResourceName = "NotoSansSC-Regular-subset"
    static let resourceExtension = "otf"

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

    /// The resolved shared-font setup: the requested language (the Settings
    /// value), the language the runtime will really use (SC falls back to JP
    /// when its resource is missing), the two bundled paths, the warnings and
    /// the environment commands that were applied.
    struct Configuration: Equatable {
        let requested: SharedFontLanguage
        let effective: SharedFontLanguage
        let japanesePath: String?
        let simplifiedChinesePath: String?
        let warnings: [String]
        let commands: [EnvironmentCommand]
    }

    // MARK: - Bundle lookup

    /// The bundled font path for one language, nil when the resource is not in
    /// the bundle (a build without Resources, a test binary).
    static func bundledFontPath(for language: SharedFontLanguage,
                                bundle: Bundle = .main) -> String? {
        let name = language == .japanese ? resourceName : simplifiedChineseResourceName
        return bundle.path(forResource: name, ofType: resourceExtension)
    }

    /// The bundled Japanese font path (kept for code that only needs that one).
    static func bundledFontPath(bundle: Bundle = .main) -> String? {
        bundledFontPath(for: .japanese, bundle: bundle)
    }

    // MARK: - Planning (pure; host-testable)

    /// Plans the environment for one language. Pure: no setenv, so the tests can
    /// cover the jp/sc mapping and the SC-missing fallback on any machine.
    static func configuration(language: SharedFontLanguage,
                              japanesePath: String?,
                              simplifiedChinesePath: String?) -> Configuration {
        var effective = language
        var warnings: [String] = []
        var commands: [EnvironmentCommand] = []

        switch language {
        case .japanese:
            if let japanesePath {
                commands.append(.set(key: environmentKey, value: japanesePath))
            } else {
                warnings.append("the bundled Japanese shared font is missing; the runtime will use its ASCII fallback")
            }
            commands.append(.set(key: languageEnvironmentKey,
                                 value: SharedFontLanguage.japanese.rawValue))
            commands.append(.unset(key: cjkEnvironmentKey))
        case .simplifiedChinese:
            if let simplifiedChinesePath {
                commands.append(.set(key: cjkEnvironmentKey, value: simplifiedChinesePath))
                // Keep the Japanese path in the environment too: the runtime
                // falls back to it for glyphs outside the GB2312 subset.
                if let japanesePath {
                    commands.append(.set(key: environmentKey, value: japanesePath))
                } else {
                    warnings.append("the bundled Japanese shared font is missing; only the Simplified Chinese font is available")
                }
                commands.append(.set(key: languageEnvironmentKey,
                                     value: SharedFontLanguage.simplifiedChinese.rawValue))
            } else {
                effective = .japanese
                warnings.append("the bundled Simplified Chinese shared font is missing; falling back to Japanese")
                if let japanesePath {
                    commands.append(.set(key: environmentKey, value: japanesePath))
                }
                commands.append(.set(key: languageEnvironmentKey,
                                     value: SharedFontLanguage.japanese.rawValue))
                commands.append(.unset(key: cjkEnvironmentKey))
            }
        }

        return Configuration(requested: language,
                             effective: effective,
                             japanesePath: japanesePath,
                             simplifiedChinesePath: simplifiedChinesePath,
                             warnings: warnings,
                             commands: commands)
    }

    // MARK: - Apply

    /// Resolves the bundled fonts, plans the environment and applies it. Call
    /// before the first zk_create (App.init) so the runtime's shared-font loader
    /// sees it; also called when the Settings value changes so a game loaded
    /// before the runtime caches the font can still use the new language.
    @discardableResult
    static func configure(language: SharedFontLanguage,
                          bundle: Bundle = .main) -> Configuration {
        let configuration = configuration(
            language: language,
            japanesePath: bundledFontPath(for: .japanese, bundle: bundle),
            simplifiedChinesePath: bundledFontPath(for: .simplifiedChinese, bundle: bundle)
        )
        for command in configuration.commands {
            command.apply()
        }
        return configuration
    }

    // MARK: - Diagnostics

    /// One diagnostics line: the Settings language, the language the runtime
    /// really uses and the state of both bundled paths and environment values.
    static func diagnosticsLine(language: SharedFontLanguage,
                                bundle: Bundle = .main) -> String {
        let environment = ProcessInfo.processInfo.environment
        return diagnosticsLine(
            language: language,
            japanesePath: bundledFontPath(for: .japanese, bundle: bundle),
            simplifiedChinesePath: bundledFontPath(for: .simplifiedChinese, bundle: bundle),
            environment: environment
        )
    }

    /// The pure form the host tests cover.
    static func diagnosticsLine(language: SharedFontLanguage,
                                japanesePath: String?,
                                simplifiedChinesePath: String?,
                                environment: [String: String]) -> String {
        let languageValue = environment[languageEnvironmentKey] ?? "unset"
        let effective = languageValue == SharedFontLanguage.simplifiedChinese.rawValue
            ? SharedFontLanguage.simplifiedChinese.rawValue
            : SharedFontLanguage.japanese.rawValue
        return "shared_font_lang=\(language.rawValue) effective=\(effective)"
            + " jp=\(pathStatus(bundledPath: japanesePath, environmentValue: environment[environmentKey]))"
            + " sc=\(pathStatus(bundledPath: simplifiedChinesePath, environmentValue: environment[cjkEnvironmentKey]))"
    }

    private static func pathStatus(bundledPath: String?, environmentValue: String?) -> String {
        guard let bundledPath else { return "missing" }
        guard let environmentValue, !environmentValue.isEmpty else { return "not applied:\(bundledPath)" }
        return environmentValue == bundledPath ? "applied:\(bundledPath)" : "different:\(environmentValue)"
    }
}
