//
//  SharedFontSupport.swift
//  3ds2apple
//
//  0.5.0 final: the bundled OFL Japanese font for the runtime's shared font.
//
//  iOS ships no Japanese system font, so the runtime's shared-font loader fell
//  back to its ASCII bitmap and Japanese home-menu titles and applet text showed
//  "?" (the shared font files the console reads from nand are unavailable on a
//  phone). The app bundles a JIS X 0208 subset of Noto Sans JP (OFL-1.1) and
//  points the runtime at it with ZAKURO_SHARED_FONT (patch 0034): the runtime
//  reads the variable once, before a load, and caches the font.
//
//  The variable must be in the process environment before the first zk_create;
//  App.init calls configure() before anything else can load a game. When the
//  font resource is missing (a build without Resources, a test binary) the app
//  keeps the runtime's ASCII fallback and only logs a warning; it never crashes.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

enum SharedFontSupport {
    /// The environment variable patch 0034 reads (once) before a load.
    static let environmentKey = "ZAKURO_SHARED_FONT"
    /// The resource XcodeGen copies from Resources into the app bundle root.
    static let resourceName = "NotoSansJP-Regular-subset"
    static let resourceExtension = "otf"

    /// The bundled font's path, nil when the resource is not in the bundle.
    static func bundledFontPath(bundle: Bundle = .main) -> String? {
        bundle.path(forResource: resourceName, ofType: resourceExtension)
    }

    /// Sets ZAKURO_SHARED_FONT to the bundled font. Returns the applied path, or
    /// nil when the font is missing (the ASCII fallback stays) or the variable
    /// could not be set.
    @discardableResult
    static func configure(bundle: Bundle = .main) -> String? {
        guard let path = bundledFontPath(bundle: bundle) else { return nil }
        guard setenv(environmentKey, path, 1) == 0 else { return nil }
        return path
    }

    /// One line for the diagnostics report: whether the font is in the bundle,
    /// where it is and whether the environment variable points at it.
    static func diagnosticsLine(bundle: Bundle = .main) -> String {
        diagnosticsLine(bundledPath: bundledFontPath(bundle: bundle),
                        environmentPath: ProcessInfo.processInfo.environment[environmentKey])
    }

    /// The pure form the host tests cover.
    static func diagnosticsLine(bundledPath: String?, environmentPath: String?) -> String {
        guard let bundledPath else {
            return "shared_font=missing expected=\(resourceName).\(resourceExtension)"
        }
        guard let environmentPath, !environmentPath.isEmpty else {
            return "shared_font=not applied path=\(bundledPath)"
        }
        return "shared_font=applied path=\(bundledPath) env=\(environmentPath)"
    }
}
