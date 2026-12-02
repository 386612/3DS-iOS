//
//  Updates.swift
//  3ds2apple macOS launcher
//
//  Launcher self-update (0.4.1 A) models and pure logic: Semantic Versioning 2.0
//  comparison, GitHub Releases parsing, platform asset selection, the release API
//  transport abstraction and the persisted channel/skip/staged state. Everything
//  here is testable headlessly (see SelfCheckUpdates.swift); the UI and the
//  apply/rollback helper live in LauncherUpdateService.swift.
//

import Foundation
import CryptoKit

// MARK: - Semantic version

/// Semantic Versioning 2.0.0 value used by the update check ("v0.4.1", "0.4.1-rc.1").
struct SemanticVersion: Comparable, Equatable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let preRelease: [String]

    init(major: Int, minor: Int = 0, patch: Int = 0, preRelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.preRelease = preRelease
    }

    /// Parse a release tag or plain version; nil when malformed.
    init?(_ text: String?) {
        guard var value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        for prefix in ["release-", "v", "V"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
            break
        }
        if let plus = value.firstIndex(of: "+") {
            let build = value[value.index(after: plus)...]
            guard !build.isEmpty else { return nil }
            value = String(value[..<plus])
        }
        var identifiers: [String] = []
        if let dash = value.firstIndex(of: "-") {
            let suffix = String(value[value.index(after: dash)...])
            guard !suffix.isEmpty else { return nil }
            identifiers = suffix.components(separatedBy: ".")
            for identifier in identifiers {
                guard !identifier.isEmpty else { return nil }
                let allowed = identifier.allSatisfy { character in
                    character.unicodeScalars.allSatisfy(\.isASCII) && (character.isLetter || character.isNumber || character == "-")
                }
                guard allowed else { return nil }
            }
            value = String(value[..<dash])
        }
        let numbers = value.components(separatedBy: ".")
        guard (1...3).contains(numbers.count) else { return nil }
        var values = [0, 0, 0]
        for (index, part) in numbers.enumerated() {
            guard let number = Int(part), number >= 0, String(number) == part || part == "0" else { return nil }
            values[index] = number
        }
        major = values[0]
        minor = values[1]
        patch = values[2]
        preRelease = identifiers
    }

    var isPreRelease: Bool { !preRelease.isEmpty }

    var description: String {
        var text = String(major) + "." + String(minor) + "." + String(patch)
        if !preRelease.isEmpty {
            text += "-" + preRelease.joined(separator: ".")
        }
        return text
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.preRelease.isEmpty { return false }
        if rhs.preRelease.isEmpty { return true }
        for (left, right) in zip(lhs.preRelease, rhs.preRelease) {
            if left == right { continue }
            let leftNumber = Int(left)
            let rightNumber = Int(right)
            switch (leftNumber, rightNumber) {
            case let (.some(a), .some(b)):
                return a < b
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return left < right
            }
        }
        return lhs.preRelease.count < rhs.preRelease.count
    }

    /// Lenient comparison of two tags (unparseable tags sort last).
    static func compareTags(_ left: String?, _ right: String?) -> Int {
        let leftVersion = SemanticVersion(left)
        let rightVersion = SemanticVersion(right)
        if let leftVersion, let rightVersion {
            if leftVersion < rightVersion { return -1 }
            if rightVersion < leftVersion { return 1 }
            return 0
        }
        if leftVersion != nil { return 1 }
        if rightVersion != nil { return -1 }
        return 0
    }
}

// MARK: - Channels and failures

enum LauncherUpdateChannel: String, CaseIterable, Identifiable {
    case stable
    case prerelease

    var id: String { rawValue }

    static func parse(_ value: String?) -> LauncherUpdateChannel {
        guard let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return .stable }
        switch normalized.replacingOccurrences(of: "_", with: "-") {
        case "prerelease", "pre-release", "beta", "preview", "rc":
            return .prerelease
        default:
            return .stable
        }
    }
}

enum UpdateFailure: String {
    case none
    case offline
    case timeout
    case rateLimited
    case httpStatus
    case invalidResponse
    case noAsset
    case verificationFailed
    case ioError
    case disabled
}

// MARK: - Release models

struct UpdateAsset: Equatable {
    let name: String
    let size: Int64
    let digestSha256: String?
    let downloadURL: URL?
}

struct UpdateRelease: Equatable {
    let tagName: String
    let version: SemanticVersion
    let isPrerelease: Bool
    let isDraft: Bool
    let publishedAt: Date?
    let htmlURL: URL?
    let assets: [UpdateAsset]
}

enum UpdateCheckStatus: Equatable {
    case upToDate
    case available
    case unavailable
    case notDue
}

struct UpdateCheckResult: Equatable {
    let status: UpdateCheckStatus
    let currentVersion: SemanticVersion
    let channel: LauncherUpdateChannel
    let checkedAt: Date
    var latestVersion: SemanticVersion?
    var release: UpdateRelease?
    var asset: UpdateAsset?
    var failure: UpdateFailure = .none
    var error: String?
    var throttled = false
    var skipped = false
    var httpStatusCode: Int?

    var isUpdateAvailable: Bool { status == .available && latestVersion != nil }

    var hasAsset: Bool { isUpdateAvailable && asset?.downloadURL != nil }

    var describe: String {
        switch status {
        case .upToDate:
            return "up to date (" + currentVersion.description + ")"
        case .available:
            return "update available: " + currentVersion.description + " -> " + (latestVersion?.description ?? "?")
                + (skipped ? " (skipped)" : "")
        case .unavailable:
            return "check unavailable: " + failure.rawValue + (error.map { " - " + $0 } ?? "")
        case .notDue:
            return "check not due yet"
        }
    }
}

struct UpdatePackageMetadata: Codable, Equatable {
    var version: String
    var assetName: String
    var bytes: Int64
    var sha256: String
    var digestVerified: Bool
    var sourceURL: String?
    var downloadedAt: Date
}

// MARK: - GitHub Releases parsing

enum GitHubReleaseParser {
    /// Parse the releases REST payload; malformed input returns an empty list (never throws).
    static func parse(data: Data) -> [UpdateRelease] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var releases: [UpdateRelease] = []
        for object in root {
            guard let tag = object["tag_name"] as? String, let version = SemanticVersion(tag) else { continue }
            var assets: [UpdateAsset] = []
            for asset in (object["assets"] as? [[String: Any]]) ?? [] {
                guard let name = asset["name"] as? String, !name.isEmpty else { continue }
                let downloadURL = (asset["browser_download_url"] as? String).flatMap(URL.init(string:))
                let digest = parseDigest(asset["digest"] as? String)
                let size = (asset["size"] as? NSNumber)?.int64Value ?? 0
                assets.append(UpdateAsset(name: name, size: size, digestSha256: digest, downloadURL: downloadURL))
            }
            releases.append(UpdateRelease(
                tagName: tag,
                version: version,
                isPrerelease: object["prerelease"] as? Bool ?? false,
                isDraft: object["draft"] as? Bool ?? false,
                publishedAt: parseDate(object["published_at"] as? String),
                htmlURL: (object["html_url"] as? String).flatMap(URL.init(string:)),
                assets: assets
            ))
        }
        return releases
    }

    /// "sha256:abc..." or a bare 64-hex digest; nil for other algorithms.
    static func parseDigest(_ digest: String?) -> String? {
        guard var value = digest?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if let colon = value.firstIndex(of: ":") {
            guard value[..<colon].lowercased() == "sha256" else { return nil }
            value = String(value[value.index(after: colon)...])
        }
        value = value.lowercased()
        guard value.count == 64, value.allSatisfy({ $0.isHexDigit }) else { return nil }
        return value
    }

    private static func parseDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }
}

// MARK: - Asset selection

enum UpdateAssetSelector {
    static let maxOsToken = "macos"
    static let universalToken = "universal"
    private static let sidecarSuffixes = [".sha256", ".sha512", ".sha1", ".md5", ".sig", ".asc", ".minisig", ".txt", ".json", ".sbom", ".spdx"]

    /// Select the macOS package: a .zip whose name carries "macos" (universal or host arch).
    static func select(_ assets: [UpdateAsset], architecture: String? = nil) -> (asset: UpdateAsset?, failure: UpdateFailure, error: String?) {
        let architecture = architecture ?? currentArchitecture
        var sawPlatform = false
        var candidates: [(score: Int, asset: UpdateAsset)] = []
        for asset in assets {
            let name = asset.name.lowercased()
            guard let downloadURL = asset.downloadURL, !sidecarSuffixes.contains(where: { name.hasSuffix($0) }) else { continue }
            guard name.contains(maxOsToken) else { continue }
            sawPlatform = true
            guard name.hasSuffix(".zip") else { continue }
            var score = 3
            if name.contains(universalToken) { score += 2 }
            if name.contains(architecture) { score += 1 }
            candidates.append((score, asset))
        }
        if let best = candidates.sorted(by: { $0.score > $1.score || ($0.score == $1.score && $0.asset.name < $1.asset.name) }).first {
            return (best.asset, .none, nil)
        }
        return (nil, .noAsset, sawPlatform ? "no macOS .zip package in this release" : "no macOS package in this release")
    }

    static var currentArchitecture: String {
        #if arch(arm64)
        return "universal"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "universal"
        #endif
    }
}

// MARK: - Settings (UserDefaults-backed)

enum LauncherUpdateSettings {
    static let channelKey = "zl.updateChannel"
    static let skippedKey = "zl.updateSkippedVersion"
    static let lastCheckKey = "zl.updateLastCheck"
    static let stagedVersionKey = "zl.updateStagedVersion"
    static let stagedPackageKey = "zl.updateStagedPackage"
    static let lastApplyKey = "zl.updateLastApplyResult"

    static func channel(_ defaults: UserDefaults) -> LauncherUpdateChannel {
        LauncherUpdateChannel.parse(defaults.string(forKey: channelKey))
    }

    static func setChannel(_ channel: LauncherUpdateChannel, _ defaults: UserDefaults) {
        defaults.set(channel.rawValue, forKey: channelKey)
    }

    static func skippedVersion(_ defaults: UserDefaults) -> SemanticVersion? {
        SemanticVersion(defaults.string(forKey: skippedKey))
    }

    static func skip(_ version: SemanticVersion, _ defaults: UserDefaults) {
        defaults.set(version.description, forKey: skippedKey)
    }

    static func clearSkip(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: skippedKey)
    }

    static func lastCheck(_ defaults: UserDefaults) -> Date? {
        let interval = defaults.double(forKey: lastCheckKey)
        return interval > 0 ? Date(timeIntervalSince1970: interval) : nil
    }

    static func recordCheck(_ date: Date, _ defaults: UserDefaults) {
        defaults.set(date.timeIntervalSince1970, forKey: lastCheckKey)
    }

    static func stagedVersion(_ defaults: UserDefaults) -> SemanticVersion? {
        SemanticVersion(defaults.string(forKey: stagedVersionKey))
    }

    static func stagedPackage(_ defaults: UserDefaults) -> String? {
        defaults.string(forKey: stagedPackageKey)
    }

    static func markStaged(version: SemanticVersion, package: String, _ defaults: UserDefaults) {
        defaults.set(version.description, forKey: stagedVersionKey)
        defaults.set(package, forKey: stagedPackageKey)
    }

    static func clearStaged(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: stagedVersionKey)
        defaults.removeObject(forKey: stagedPackageKey)
    }

    /// Automatic check interval: 24 h default, 0 disables it (THREEDS2APPLE_UPDATE_INTERVAL_HOURS).
    static func intervalHours(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
        Int(environment["THREEDS2APPLE_UPDATE_INTERVAL_HOURS"] ?? "") ?? 24
    }

    static func shouldAutoCheck(_ defaults: UserDefaults, now: Date, intervalHours: Int? = nil) -> Bool {
        let hours = intervalHours ?? LauncherUpdateSettings.intervalHours()
        guard hours > 0 else { return false }
        guard let last = lastCheck(defaults) else { return true }
        return now.timeIntervalSince(last) >= Double(hours) * 3600
    }
}

/// Update checks can be disabled for offline builds and mock/self-check runs.
enum LauncherUpdateEnvironment {
    static let apiOverride = "THREEDS2APPLE_UPDATE_API"
    static let disable = "THREEDS2APPLE_UPDATE_DISABLE"

    static var defaultReleasesURL: String { "https://api.github.com/repos/HFYKratos/3ds2apple/releases?per_page=30" }
    static let releasesPage = URL(string: "https://github.com/HFYKratos/3ds2apple/releases")!

    static func releasesURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let override = environment[apiOverride]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(string: (override?.isEmpty == false ? override! : defaultReleasesURL)) ?? URL(string: defaultReleasesURL)!
    }

    static func isDisabled(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let value = environment[disable]?.lowercased()
        return value == "1" || value == "true"
    }

    /// Update root under the portable data root: <dataRoot>/launcher-updates.
    static func updateRoot(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("launcher-updates", isDirectory: true)
    }
}

// MARK: - Transport

struct UpdateHTTPResponse {
    var statusCode: Int
    var body: Data
    var headers: [String: String]
    var failure: UpdateFailure = .none
    var error: String?

    var ok: Bool { failure == .none && (200..<300).contains(statusCode) }

    func header(_ name: String) -> String? {
        headers.first(where: { $0.key.lowercased() == name.lowercased() })?.value
    }
}

protocol UpdateTransport {
    func fetch(_ url: URL) async -> UpdateHTTPResponse
    func download(_ url: URL, to destination: URL) async -> UpdateHTTPResponse
}

/// URLSession transport with the launcher User-Agent and GitHub API headers.
final class URLSessionUpdateTransport: UpdateTransport {
    private let session: URLSession
    private let userAgent: String

    init(userAgent: String = "3ds2apple-launcher/" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0")) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: configuration)
        self.userAgent = userAgent
    }

    func fetch(_ url: URL) async -> UpdateHTTPResponse {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return UpdateHTTPResponse(statusCode: 0, body: Data(), headers: [:], failure: .invalidResponse, error: "no HTTP response")
            }
            return UpdateHTTPResponse(statusCode: http.statusCode, body: data, headers: headers(http))
        } catch {
            return UpdateHTTPResponse(statusCode: 0, body: Data(), headers: [:], failure: failure(for: error), error: error.localizedDescription)
        }
    }

    func download(_ url: URL, to destination: URL) async -> UpdateHTTPResponse {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return UpdateHTTPResponse(statusCode: 0, body: Data(), headers: [:], failure: .invalidResponse, error: "no HTTP response")
            }
            guard (200..<300).contains(http.statusCode) else {
                return UpdateHTTPResponse(statusCode: http.statusCode, body: Data(), headers: headers(http), failure: .httpStatus, error: "HTTP \(http.statusCode)")
            }
            try data.write(to: destination, options: .atomic)
            return UpdateHTTPResponse(statusCode: http.statusCode, body: data, headers: headers(http))
        } catch {
            return UpdateHTTPResponse(statusCode: 0, body: Data(), headers: [:], failure: failure(for: error), error: error.localizedDescription)
        }
    }

    private func headers(_ response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            result[String(describing: key)] = String(describing: value)
        }
        return result
    }

    private func failure(for error: Error) -> UpdateFailure {
        guard let urlError = error as? URLError else { return .ioError }
        switch urlError.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed:
            return .offline
        case .timedOut:
            return .timeout
        default:
            return .ioError
        }
    }
}

// MARK: - Check service

/// Fetches the public GitHub releases, applies the channel/throttle/skip policy and
/// picks the macOS package. Failures are returned as data: a check never blocks a launch.
struct LauncherUpdateCheck {
    let transport: UpdateTransport
    let defaults: UserDefaults
    let clock: () -> Date
    let releasesURL: URL

    init(transport: UpdateTransport, defaults: UserDefaults = .standard,
         releasesURL: URL? = nil, clock: @escaping () -> Date = Date.init) {
        self.transport = transport
        self.defaults = defaults
        self.clock = clock
        self.releasesURL = releasesURL ?? LauncherUpdateEnvironment.releasesURL()
    }

    func check(current: SemanticVersion, channel: LauncherUpdateChannel, manual: Bool) async -> UpdateCheckResult {
        let now = clock()
        if LauncherUpdateEnvironment.isDisabled() {
            return UpdateCheckResult(status: .unavailable, currentVersion: current, channel: channel, checkedAt: now,
                                     failure: .disabled, error: "update checks are disabled by " + LauncherUpdateEnvironment.disable)
        }
        if !manual && !LauncherUpdateSettings.shouldAutoCheck(defaults, now: now) {
            return UpdateCheckResult(status: .notDue, currentVersion: current, channel: channel, checkedAt: now, throttled: true)
        }
        let response = await transport.fetch(releasesURL)
        if response.failure != .none {
            return UpdateCheckResult(status: .unavailable, currentVersion: current, channel: channel, checkedAt: now,
                                     failure: response.failure, error: response.error, httpStatusCode: response.statusCode)
        }
        if response.statusCode == 403 || response.statusCode == 429 {
            let rateLimited = response.statusCode == 429 || response.header("x-ratelimit-remaining") == "0"
            return UpdateCheckResult(status: .unavailable, currentVersion: current, channel: channel, checkedAt: now,
                                     failure: rateLimited ? .rateLimited : .httpStatus,
                                     error: rateLimited ? "GitHub API rate limit reached (HTTP \(response.statusCode))" : "GitHub API answered HTTP \(response.statusCode)",
                                     httpStatusCode: response.statusCode)
        }
        guard response.ok else {
            return UpdateCheckResult(status: .unavailable, currentVersion: current, channel: channel, checkedAt: now,
                                     failure: .httpStatus, error: "GitHub API answered HTTP \(response.statusCode)", httpStatusCode: response.statusCode)
        }
        // A valid empty releases array is legal; an unparsable body is not.
        guard let json = try? JSONSerialization.jsonObject(with: response.body), json is [Any] else {
            return UpdateCheckResult(status: .unavailable, currentVersion: current, channel: channel, checkedAt: now,
                                     failure: .invalidResponse, error: "the releases response is not valid JSON", httpStatusCode: response.statusCode)
        }
        let releases = GitHubReleaseParser.parse(data: response.body)
        let latest = Self.chooseLatest(releases, channel: channel)
        let checkTime = clock()
        LauncherUpdateSettings.recordCheck(checkTime, defaults)
        guard let latest else {
            return UpdateCheckResult(status: .upToDate, currentVersion: current, channel: channel, checkedAt: checkTime,
                                     latestVersion: current, httpStatusCode: response.statusCode)
        }
        if !(current < latest.version) {
            return UpdateCheckResult(status: .upToDate, currentVersion: current, channel: channel, checkedAt: checkTime,
                                     latestVersion: latest.version, release: latest, httpStatusCode: response.statusCode)
        }
        let selection = UpdateAssetSelector.select(latest.assets)
        let skipped = LauncherUpdateSettings.skippedVersion(defaults).map { $0 == latest.version } ?? false
        return UpdateCheckResult(status: .available, currentVersion: current, channel: channel, checkedAt: checkTime,
                                 latestVersion: latest.version, release: latest, asset: selection.asset,
                                 failure: selection.failure, error: selection.error, skipped: skipped,
                                 httpStatusCode: response.statusCode)
    }

    /// Highest matching release: drafts ignored; stable skips pre-releases.
    static func chooseLatest(_ releases: [UpdateRelease], channel: LauncherUpdateChannel) -> UpdateRelease? {
        var latest: UpdateRelease?
        for release in releases {
            if release.isDraft { continue }
            if channel == .stable && release.isPrerelease { continue }
            if latest == nil || latest!.version < release.version {
                latest = release
            }
        }
        return latest
    }
}

// MARK: - File helpers

enum UpdateFile {
    /// Streaming SHA-256 of a file (CryptoKit); nil when it cannot be read.
    static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 1 << 20)) ?? nil
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func fileSize(_ url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}
