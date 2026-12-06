//
//  AOTPackageLoader.swift
//  3ds2apple
//
//  Resolves the AOT code of a catalog game and loads the per-game AOT package
//  dylib when the build carries one.
//
//  Two ways a build can contain AOT code for a game:
//
//  1. APP-BUNDLE GAME PACKAGE (the launcher-first product). The desktop launcher
//     rebuilds the app with Frameworks/GamePack-<TITLEID>.dylib and lists it as
//     "packFile" in GameCatalog.json, so the AOT code is signed as part of the
//     IPA. The user's game data (the decrypted ROM) is pushed separately into
//     Documents/Games/<TITLEID>/ and resolved at launch (InstalledGame.swift).
//     iOS refuses to dlopen unsigned code, which is exactly why the pack cannot
//     be pushed into Documents as well.
//
//  2. STATIC LINK (the 0.1.x single-game IPA). The game's recompiled code is
//     linked into the main binary; zk_linked_code() is 1 and
//     zk_linked_program_id() names the title.
//
//  The shell never launches a game without AOT code. The pushed game data is
//  validated by GameLibrary/InstalledGame before launch; every AOT failure
//  returns an AOTUnavailableReason the UI shows on the card or in a notice.
//
//  GamePack C ABI v1 (the pack's side; built by the desktop AOT pipeline):
//
//      #include <stdint.h>
//
//      /* Title this pack was built for (0x0004000000055E00). Optional
//         diagnostic: when exported, the shell compares it with the catalog
//         entry and refuses a pack built for another game. */
//      uint64_t zk_gamepack_title_id — returns the pack's title ID; no arguments.
//
//      /* ABI version the pack implements. Optional diagnostic: when exported it
//         must be ZK_GAMEPACK_ABI_VERSION (1); the shell refuses a mismatch. */
//      uint32_t zk_gamepack_abi_version — returns the pack's ABI version; no arguments.
//
//      /* Registration hook. REQUIRED. Called on the main thread after dlopen and
//         again whenever the runtime's single registration slot names another
//         title (launching A -> B -> A must run A's tables). 0 = accepted,
//         1 = host ABI mismatch, 2 = the runtime refused the recomp tables. Any
//         non-zero result makes the shell unregister and unload the pack and
//         report the game as unavailable; a pack that does not export the hook
//         is refused before it is cached. The catalog entry can point the loader
//         at a differently named symbol with "registrationSymbol". */
//      int32_t zk_gamepack_register — one uint32_t argument (host_abi_version).
//
//  The registration hook is where a pack hands its AOT code image to the runtime
//  (ios/zakuro-ios/src/gamepack.rs). This loader dlopen()s the pack, validates
//  its title/ABI, registers the tables, and then ROMSession.start() calls
//  zk_create() with the game data resolved from Documents/Games (or from the
//  bundle for an app updated from the previous self-contained build). See
//  builder/README.md (package layout) and scripts/README.md for the
//  verified contract.
//

import Darwin
import Foundation

/// Where the AOT code of a library game comes from.
enum AOTCodeSource: Equatable {
    /// Compiled into the app binary (the 0.1.x single-game linked build).
    case staticLinked
    /// A per-game dylib at this bundle-relative path, built into the signed
    /// IPA and listed in GameCatalog.json.
    case bundlePackage(String)
    /// A per-game dylib stored in LiveContainer's app-specific Tweak folder.
    case liveContainerPackage(String)
}

/// The result of asking the loader about a catalog game.
enum AOTResolution {
    /// The build has statically linked AOT code for the title.
    case staticLinked
    /// The pack was loaded and its AOT tables registered for this launch.
    case package(AOTPackage)
    /// The game cannot run: the UI reports the missing-AOT notice or, when a
    /// present pack failed to load, the pack load-failure notice.
    case unavailable(AOTUnavailableReason)
}

/// A loaded GamePack dylib. The pack registration hook is required: a pack
/// without it cannot hand its AOT code to the runtime, so it is refused before
/// it is cached (see `loadPackage`).
struct AOTPackage {
    let titleID: String
    /// The catalog's "packFile": path relative to the signed app bundle.
    let path: String
    /// Absolute on-disk location of the loaded dylib.
    let url: URL
    /// dlopen() handle; never closed for a pack that registered successfully.
    let handle: UnsafeMutableRawPointer
    /// Registration symbol the pack exports and accepted. Required: a pack
    /// without it is refused before it is cached (see `loadPackage`).
    let registrationSymbol: String?
}

/// Whether this build can start a catalog game, and from where.
enum AOTAvailability: Equatable {
    case available(AOTCodeSource)
    case unavailable(AOTUnavailableReason)

    /// Whether this build can start the game (launch gate; the home card shows no
    /// AOT badge, the AOT state is in the log and the diagnostics).
    var isAvailable: Bool {
        if case .unavailable = self { return false }
        return true
    }
}

/// Resolves catalog games to runnable AOT code (see the file header for the
/// GamePack C ABI).
final class AOTPackageLoader {
    static let shared = AOTPackageLoader()
    static let hostABIVersion: UInt32 = 1
    static let defaultRegistrationSymbol = "zk_gamepack_register"
    static let titleIDSymbol = "zk_gamepack_title_id"
    static let abiVersionSymbol = "zk_gamepack_abi_version"

    /// UI preview only (UI test fixture): title IDs treated
    /// as statically linked. The shipping app never sets it.
    var previewStaticTitleIDs: Set<String> = []

    private var packages: [String: AOTPackage] = [:]
    private let lock = NSLock()
    private init() {}

    // MARK: - Queries
    /// Cheap check for the home-page badge and launch gating: no dlopen, no
    /// registration, only catalog/file checks.
    ///
    /// "Available" means this build allocated AOT code for the title **and** the
    /// package's dylib and bundled game data are present in the app bundle with a
    /// compatible catalog ABI. It does not promise that the dylib loads and
    /// registers - `resolve(for:)` does that and can still refuse a corrupt,
    /// wrong-title or wrong-ABI pack - but the card then describes a game this
    /// build can actually try to start.
    func availability(for game: GameEntry) -> AOTAvailability {
        guard game.aot else { return .unavailable(.noAOTAllocated) }
        if let packFile = game.packFile, !packFile.isEmpty {
            guard let url = Self.bundleURL(forBundleRelativePath: packFile),
                  FileManager.default.fileExists(atPath: url.path) else {
                guard Self.liveContainerPackageIsAvailable(titleID: game.titleID) else {
                    return .unavailable(.packageMissing(packFile))
                }
                if let catalogABI = game.packABIVersion,
                   catalogABI != Int(Self.hostABIVersion) {
                    return .unavailable(.packageInvalid(
                        L10n.format(
                            "the catalog says the pack uses ABI version %ld, this app speaks %ld",
                            catalogABI,
                            Self.hostABIVersion
                        )
                    ))
                }
                return .available(.liveContainerPackage(packFile))
            }
            if let catalogABI = game.packABIVersion, catalogABI != Int(Self.hostABIVersion) {
                return .unavailable(.packageInvalid(
                    L10n.format(
                        "the catalog says the pack uses ABI version %ld, this app speaks %ld",
                        catalogABI,
                        Self.hostABIVersion
                    )
                ))
            }
            if let catalogABI = game.packABIVersion, catalogABI != Int(Self.hostABIVersion) {
                return .unavailable(.packageInvalid(
                    L10n.format(
                        "the catalog says the pack uses ABI version %ld, this app speaks %ld",
                        catalogABI,
                        Self.hostABIVersion
                    )
                ))
            }
            // The pack itself is enough for availability: the game data lives
            // in Documents/Games and its validation is a separate, per-game
            // state (missing data shows "Data missing", not a broken pack).
            // Only an app updated from the previous self-contained build has a
            // bundled ROM, and then that file must still be there.
            if let romFile = game.romFile?.trimmingCharacters(in: .whitespacesAndNewlines),
               !romFile.isEmpty {
                guard let romURL = Self.bundleURL(forBundleRelativePath: romFile),
                      FileManager.default.fileExists(atPath: romURL.path) else {
                    return .unavailable(.packageGameDataMissing(romFile))
                }
            }
            // Single-game IPA 0.6: the catalog can say its AOT pack was built
            // from a bundled update. Without that exact update the runtime's
            // AOT check cannot match (there is no interpreter fallback), so
            // refuse here with the update-specific reason instead of starting
            // the runtime and failing afterwards.
            if game.updateAOT {
                guard let bundledUpdate = game.bundledData?.update else {
                    let expectedPath = BundledDataContract.gameFolder(catalogTitleID: game.titleID)
                        + "/" + BundledDataContract.updateFileName
                    return .unavailable(.bundledUpdateMissing(expectedPath))
                }
                guard bundledUpdate.url != nil, bundledUpdate.isUsable else {
                    return .unavailable(.bundledUpdateInvalid(bundledUpdate.problemSummary))
                }
                if case .mismatch(let expected, let actual) = bundledUpdate.hashValidation {
                    let detail = L10n.format(
                        "its SHA-256 is %@ but the catalog records %@",
                        actual.isEmpty ? L10n.tr("unreadable") : actual,
                        expected
                    )
                    return .unavailable(.bundledUpdateInvalid(detail))
                }
            }
            return .available(.bundlePackage(packFile))
        }
        let linked = staticallyLinkedTitleIDs()
        if linked.contains(game.titleID) { return .available(.staticLinked) }
        if let other = linked.first {
            return .unavailable(.linkedTitleMismatch(expected: game.titleID, linked: other))
        }
        return .unavailable(.noLinkedCode)
    }

    /// Whether this build can start the game (launch gate; no AOT badge on the
    /// home card).
    func isAOTAvailable(_ game: GameEntry) -> Bool {
        if case .unavailable = availability(for: game) { return false }
        return true
    }

    /// Full resolution: loads, validates and registers the game package when the
    /// catalog lists one. Safe to call more than once; a loaded pack is cached,
    /// but its registration hook is re-run when the runtime's registration slot
    /// names another title (launching A -> B -> A must run A's AOT tables).
    func resolve(for game: GameEntry) -> AOTResolution {
        switch availability(for: game) {
        case .unavailable(let reason):
            return .unavailable(reason)
        case .available(.staticLinked):
            return .staticLinked
        case .available(.bundlePackage(let packFile)):
            guard let url = Self.bundleURL(forBundleRelativePath: packFile) else {
                return .unavailable(.packageMissing(packFile))
            }
            return loadPackage(for: game, path: packFile, url: url)
        case .available(.liveContainerPackage):
            return loadLiveContainerPackage(for: game)
        }
    }

    /// Packages loaded during this app run, for diagnostics.
    var loadedPackages: [AOTPackage] {
        lock.lock()
        defer { lock.unlock() }
        return packages.values.sorted { $0.titleID < $1.titleID }
    }

    // MARK: - Paths
    /// Whether a manifest/catalog path is a safe relative path inside its
    /// root: not absolute, no "..", no empty components. Used for both the
    /// app bundle (previous build) and Documents/Games (launcher installs).
    static func isValidRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("\\") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." { return false }
        }
        return true
    }

    /// Absolute URL of a bundle-relative path, or nil when the path escapes the
    /// app bundle (a catalog from the desktop build is still untrusted input).
    ///
    /// Symlinks are resolved before the containment check, so a link placed in
    /// the bundle cannot make the loader read a file outside it.
    static func bundleURL(forBundleRelativePath path: String,
                          bundle: Bundle = .main) -> URL? {
        guard isValidRelativePath(path) else { return nil }
        let base = bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let candidate = base.appendingPathComponent(path, isDirectory: false)
        let url = candidate.resolvingSymlinksInPath()
        guard url.path.hasPrefix(base.path + "/") else { return nil }
        return url
    }

    /// Absolute URL of a catalog game's bundled game data (the packaged ROM).
    ///
    /// `romFile` comes from GameCatalog.json like `packFile`, so it is untrusted
    /// input and goes through the same bundle-relative check: a path from the
    /// catalog can never escape the app bundle. Returns nil when the catalog has
    /// no romFile, the path is unsafe, or the file is not in the bundle.
    static func bundleROMURL(for game: GameEntry, bundle: Bundle = .main) -> URL? {
        guard let romFile = game.romFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !romFile.isEmpty,
              let url = bundleURL(forBundleRelativePath: romFile, bundle: bundle),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    /// The game data a launch hands to the runtime: the ROM pushed into
    /// Documents/Games for a launcher install, the bundled ROM for an app
    /// updated from the previous self-contained build.
    static func launchROMURL(for game: GameEntry) -> URL? {
        if let pushed = game.pushedData {
            return pushed.romURL
        }
        return bundleROMURL(for: game)
    }

    /// Absolute URL of a catalog game's bundled update CIA (single-game IPA
    /// 0.6), nil when the catalog lists none or the cheap identity check failed.
    /// The file is read in place from the signed app bundle.
    static func bundleUpdateURL(for game: GameEntry) -> URL? {
        guard let update = game.bundledData?.update, update.isUsable else { return nil }
        return update.url
    }

    /// The bundled DLC CIAs of a catalog game (single-game IPA 0.6), read in
    /// place from the signed app bundle. Empty when the catalog lists none.
    static func bundleDLCFiles(for game: GameEntry) -> [InstalledDLC] {
        game.bundledData?.dlc.map { $0.file } ?? []
    }

    /// The update CIA a launch hands to the runtime: the launcher-pushed
    /// Documents/Games/<TITLEID>/update.cia first (the 0.4.1 push model), the
    /// bundled update as the single-game IPA fallback. A bundled update is only
    /// used when the catalog says the AOT pack was built from it ("updateAOT"):
    /// loading an unrelated update would make the runtime's AOT check fail.
    static func launchUpdateURL(for game: GameEntry) -> URL? {
        if let pushed = game.pushedData?.updateURL {
            return pushed
        }
        guard game.updateAOT else { return nil }
        return bundleUpdateURL(for: game)
    }

    /// Decrypted DLC CIAs a launch hands to the runtime: the pushed
    /// Documents/Games/<TITLEID>/dlc/ files first, the bundled ones as the
    /// single-game IPA fallback (DLC is data only either way).
    static func launchDLCFiles(for game: GameEntry) -> [InstalledDLC] {
        if let pushed = game.pushedData?.dlc, !pushed.isEmpty {
            return pushed
        }
        return bundleDLCFiles(for: game)
    }

    // MARK: - Static link

    /// Title IDs whose AOT code is statically linked into this binary.
    private func staticallyLinkedTitleIDs() -> Set<String> {
        if !previewStaticTitleIDs.isEmpty { return previewStaticTitleIDs }
        guard zk_linked_code() == 1 else { return [] }
        let programID = zk_linked_program_id()
        guard programID != 0 else { return [] }
        return [String(format: "%016llX", programID)]
    }

    // MARK: - LiveContainer external GamePacks

    /// Resolve the small C API exported by GamePackLoader.dylib. The tweak is
    /// loaded RTLD_GLOBAL by LiveContainer's TweakLoader.
    private static func liveContainerFunction<T>(_ name: String, as type: T.Type) -> T? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    /// Builds a transient catalog entry for a pushed game whose matching
    /// GamePack is present in LiveContainer. This lets a ROM and its AOT dylib
    /// be added without rebuilding GameCatalog.json into the IPA.
    static func externalCatalogEntry(for installed: InstalledGame) -> GameCatalogGame? {
        let titleID = installed.titleID.uppercased()
        guard normalizedExternalTitleID(titleID),
              installed.manifest?.aot ?? true,
              liveContainerPackageIsAvailable(titleID: titleID) else {
            return nil
        }
        let manifest = installed.manifest
        return GameCatalogGame(
            titleID: titleID,
            displayName: installed.localizedDisplayName
                ?? manifest?.trimmedDisplayName
                ?? titleID,
            productCode: manifest?.productCode,
            aot: true,
            aotVersion: manifest?.aotVersion ?? 1,
            packFile: "LiveContainer/GamePack-\(titleID).dylib.disabled",
            romFile: nil,
            packABIVersion: manifest?.packABIVersion ?? Int(hostABIVersion),
            registrationSymbol: manifest?.registrationSymbol,
            coverFile: nil,
            notes: manifest?.notes
        )
    }

    private static func normalizedExternalTitleID(_ value: String) -> Bool {
        guard value.count == 16 else { return false }
        return value.unicodeScalars.allSatisfy {
            (48...57).contains($0.value) || (65...70).contains($0.value)
        }
    }

    private static func liveContainerPackageIsAvailable(titleID: String) -> Bool {
        typealias ExistsFunction = @convention(c) (UnsafePointer<CChar>) -> Int32
        guard let exists = liveContainerFunction("lc_gamepack_is_available", as: ExistsFunction.self) else {
            return false
        }
        return titleID.withCString { exists($0) == 1 }
    }

    private func loadLiveContainerPackage(for game: GameEntry) -> AOTResolution {
        typealias ActivateFunction = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
        typealias PathFunction = @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?
        typealias ErrorFunction = @convention(c) () -> UnsafePointer<CChar>?

        guard let activate = Self.liveContainerFunction("lc_gamepack_activate_title", as: ActivateFunction.self),
              let pathForTitle = Self.liveContainerFunction("lc_gamepack_path_for_title", as: PathFunction.self) else {
            return .unavailable(.packageInvalid("GamePackLoader.dylib is not loaded by LiveContainer"))
        }

        let handle = game.titleID.withCString { activate($0) }
        guard let handle else {
            let detail = Self.liveContainerFunction("lc_gamepack_last_error", as: ErrorFunction.self)?()
                .map { String(cString: $0) } ?? "LiveContainer could not activate this GamePack"
            AppLog.log("[3ds2apple] LiveContainer GamePack %@: %@", game.titleID, detail)
            return .unavailable(.packageInvalid(detail))
        }
        guard let rawPath = game.titleID.withCString({ pathForTitle($0) }) else {
            return .unavailable(.packageInvalid("LiveContainer activated the GamePack but did not return its path"))
        }
        let path = String(cString: rawPath)
        let package = AOTPackage(
            titleID: game.titleID,
            path: path,
            url: URL(fileURLWithPath: path),
            handle: handle,
            registrationSymbol: game.registrationSymbol ?? Self.defaultRegistrationSymbol
        )
        lock.lock()
        packages[game.titleID] = package
        lock.unlock()
        AppLog.log("[3ds2apple] LiveContainer GamePack registered: %@ (%@)", game.titleID, path)
        return .package(package)
    }

    // MARK: - Game package loading

    private func loadPackage(for game: GameEntry,
                             path: String,
                             url: URL) -> AOTResolution {
        if let loaded = cachedPackage(for: game.titleID) {
            switch register(package: loaded) {
            case .registered:
                return .package(loaded)
            case .failed(let detail):
                // A cached pack that no longer registers must not be reused:
                // drop it from the cache and unload it so a later resolve() can
                // retry from a clean dlopen. register() already unregistered the
                // tables before reporting the failure.
                invalidatePackage(titleID: game.titleID)
                dlclose(loaded.handle)
                return .unavailable(.packageInvalid(detail))
            }
        }

        // dlopen errors are per-call state on the calling thread; clear a stale
        // message first so it cannot be attributed to this pack.
        _ = dlerror()
        guard let handle = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) else {
            let detail = dlerror().map { String(cString: $0) } ?? L10n.tr("dlopen failed")
            AppLog.log("[3ds2apple] game package %@: dlopen failed: %@", path, detail)
            return .unavailable(.packageInvalid(detail))
        }

        // A pack can state which title it was built for; a mismatch must never
        // run code meant for another game.
        if let symbol = dlsym(handle, Self.titleIDSymbol) {
            typealias TitleIDFunction = @convention(c) () -> UInt64
            let packed = unsafeBitCast(symbol, to: TitleIDFunction.self)()
            let packedTitleID = String(format: "%016llX", packed)
            guard packedTitleID == game.titleID else {
                dlclose(handle)
                AppLog.log(
                    "[3ds2apple] game package %@: pack is for %@, catalog says %@",
                    path,
                    packedTitleID,
                    game.titleID
                )
                return .unavailable(.linkedTitleMismatch(expected: game.titleID, linked: packedTitleID))
            }
        }
        if let symbol = dlsym(handle, Self.abiVersionSymbol) {
            typealias ABIVersionFunction = @convention(c) () -> UInt32
            let packABI = unsafeBitCast(symbol, to: ABIVersionFunction.self)()
            guard packABI == Self.hostABIVersion else {
                dlclose(handle)
                let detail = L10n.format(
                    "the pack uses ABI version %ld, this app speaks %ld",
                    packABI,
                    Self.hostABIVersion
                )
                AppLog.log("[3ds2apple] game package %@: %@", path, detail)
                return .unavailable(.packageInvalid(detail))
            }
        }
        // The hook is REQUIRED. A pack without it can only make the runtime fall
        // back to the interpreter, and this shell never runs interpreted code.
        let registrationName = game.registrationSymbol ?? Self.defaultRegistrationSymbol
        guard dlsym(handle, registrationName) != nil else {
            dlclose(handle)
            let detail = L10n.format(
                "the game package “%@” does not export the required registration hook “%@”, so it cannot hand its AOT code to the runtime",
                path,
                registrationName
            )
            AppLog.log("[3ds2apple] game package %@: %@", path, detail)
            return .unavailable(.packageInvalid(detail))
        }
        let package = AOTPackage(
            titleID: game.titleID,
            path: path,
            url: url,
            handle: handle,
            registrationSymbol: registrationName
        )
        switch register(package: package) {
        case .failed(let detail):
            // Refused: unload and do not cache, so a retry cannot use it either.
            dlclose(handle)
            return .unavailable(.packageInvalid(detail))
        case .registered:
            break
        }
        lock.lock()
        packages[game.titleID] = package
        lock.unlock()
        return .package(package)
    }

    // MARK: - Registration

    /// Outcome of (re-)running a pack's registration hook.
    private enum RegistrationResult {
        case registered
        case failed(String)
    }

    /// Makes the runtime's single GamePack registration slot name this pack.
    ///
    /// `zk_register_gamepack()` replaces the previous pack, so the hook is safe to
    /// re-run. The shell checks the registered title first and re-runs the hook
    /// when another game is in the slot: launching A, then B, then A again must
    /// leave A's AOT tables registered, never B's. A pack whose hook fails is
    /// unregistered again before it is reported unavailable, so a refusal leaves
    /// no half-registered state behind.
    private func register(package: AOTPackage) -> RegistrationResult {
        let expectedTitle = UInt64(package.titleID, radix: 16) ?? 0
        if expectedTitle != 0, zk_registered_gamepack_title_id() == expectedTitle {
            // Already in the slot: the normal case for a re-launch of this game.
            return .registered
        }
        guard let registrationName = package.registrationSymbol,
              let symbol = dlsym(package.handle, registrationName) else {
            return .failed(L10n.format(
                "the game package “%@” does not export its registration hook any more",
                package.path
            ))
        }
        typealias RegisterFunction = @convention(c) (UInt32) -> Int32
        _ = dlerror()
        let result = unsafeBitCast(symbol, to: RegisterFunction.self)(Self.hostABIVersion)
        guard result == 0 else {
            _ = zk_unregister_gamepack()
            let detail = L10n.format(
                "“%@” refused this app (result %ld)",
                registrationName,
                result
            )
            AppLog.log("[3ds2apple] game package %@: %@", package.path, detail)
            return .failed(detail)
        }
        let registeredTitle = zk_registered_gamepack_title_id()
        guard expectedTitle != 0, registeredTitle == expectedTitle else {
            _ = zk_unregister_gamepack()
            let detail = L10n.format(
                "registering “%@” left title %016llX in the runtime, expected %@",
                registrationName,
                registeredTitle,
                package.titleID
            )
            AppLog.log("[3ds2apple] game package %@: %@", package.path, detail)
            return .failed(detail)
        }
        AppLog.log(
            "[3ds2apple] game package %@: registered for %@ (abi %ld)",
            package.path,
            package.titleID,
            Self.hostABIVersion
        )
        return .registered
    }

    /// A pack already loaded in this app run, if any.
    private func cachedPackage(for titleID: String) -> AOTPackage? {
        lock.lock()
        defer { lock.unlock() }
        return packages[titleID]
    }

    /// Drops a cached pack that failed to (re-)register.
    private func invalidatePackage(titleID: String) {
        lock.lock()
        packages.removeValue(forKey: titleID)
        lock.unlock()
    }
}
