using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Tools;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>
/// What the library export dialog/status line can say about the update/DLC data
/// a .32a would carry (schema v2). Only an update the current GamePack was built
/// from is eligible; DLC is data-only and independent of the AOT build.
/// </summary>
public sealed record BuildPackagePayloadEstimate(
    bool UpdateEligible,
    bool UpdateImported,
    string? UpdateVersionText,
    long UpdateBytes,
    int DlcCount,
    long DlcBytes)
{
    /// <summary>Whether any payload would actually be carried.</summary>
    public bool HasPayload => UpdateBytes > 0 || DlcCount > 0;

    /// <summary>Extra bytes the schema-v2 payload adds to the .32a.</summary>
    public long PayloadBytes => UpdateBytes + DlcBytes;
}

/// <summary>Update/DLC data the import moved from the package into the workspace.</summary>
public sealed record BuildPackagePayloadLanding(
    bool UpdateLanded,
    int UpdateVersion,
    long UpdateBytes,
    int DlcFiles,
    long DlcBytes)
{
    public bool HasPayload => UpdateLanded || DlcFiles > 0;

    public long PayloadBytes => UpdateBytes + DlcBytes;
}

/// <summary>Result of exporting .32a build packages from the Library.</summary>
public sealed record BuildPackageExportOutcome(
    IReadOnlyList<ExportedBuildPackageInfo> Packages,
    IReadOnlyList<string> Errors,
    string OutputDirectory,
    string? Error,
    IReadOnlyList<string>? Warnings = null)
{
    public bool Ok => Error is null && Errors.Count == 0 && Packages.Count > 0;

    /// <summary>Launcher-side warnings (payload not carried, etc.); never null.</summary>
    public IReadOnlyList<string> WarningList => Warnings ?? Array.Empty<string>();
}

/// <summary>Result of importing one .32a build package.</summary>
public sealed record BuildPackageImportOutcome(
    ImportedBuildPackageInfo? Package,
    IReadOnlyList<string> Warnings,
    string? Error,
    BuildCacheImportStatus BuildCacheStatus = BuildCacheImportStatus.Missing,
    string? BuildCacheDetail = null,
    BuildPackagePayloadLanding? Payload = null)
{
    public bool Ok => Package is not null && Error is null;
}

/// <summary>
/// Library "Export .32a" / "Import .32a": composes the pack CLI arguments, parses
/// the JSON and keeps the launcher state in sync. The Rust CLI remains the single
/// manifest/format writer; importing additionally reads the manifest.json entry to
/// restore the build-cache record (0.2.2-beta6) and, for schema v2 packages, moves
/// the recovered update/DLC data into the portable workspace so the workspace is
/// the single copy the deploy path uses.
///
/// Export writes to &lt;portable data root&gt;/workspace/export/32a, a gitignored user-data
/// directory: a .32a can contain the user's ROM and game data, so the UI must tell
/// the user to keep it local and never upload or commit it.
/// </summary>
public sealed class BuildPackageService
{
    /// <summary>Fixed package entry name of the schema-v2 decrypted update CIA.</summary>
    public const string UpdateEntryFileName = "update.cia";

    /// <summary>Package directory of the schema-v2 decrypted DLC CIAs.</summary>
    public const string DlcDirectoryName = "dlc";

    private readonly LauncherWorkspace _workspace;
    private readonly PackCli? _packCli;

    public BuildPackageService(LauncherWorkspace workspace, PackCli? packCli)
    {
        _workspace = workspace;
        _packCli = packCli;
    }

    /// <summary>Portable data root workspace/export/32a (user data, gitignored).</summary>
    public string BuildsDirectory => ExportPaths.BuildPackageDirectory(_workspace.Root);

    /// <summary>
    /// Estimate the update/DLC payload a .32a export could carry for a library
    /// entry. The update counts only when the current AOT GamePack was built from
    /// it (`Update.AotPackSha256` equals the pack SHA-256); DLC is data-only and
    /// always counts. Safe with a null entry (preview rows).
    /// </summary>
    public static BuildPackagePayloadEstimate EstimatePayload(LibraryEntry? entry)
    {
        if (entry is null)
        {
            return new BuildPackagePayloadEstimate(false, false, null, 0, 0, 0);
        }
        var packSha = entry.Pack?.Sha256;
        var update = entry.Update;
        var updateEligible = update is not null
                             && !string.IsNullOrWhiteSpace(packSha)
                             && !string.IsNullOrWhiteSpace(update.AotPackSha256)
                             && string.Equals(update.AotPackSha256, packSha, StringComparison.OrdinalIgnoreCase);
        var updateBytes = updateEligible ? Math.Max(0, update!.CiaBytes) : 0;
        var dlcCount = entry.Dlc?.Count ?? 0;
        var dlcBytes = entry.Dlc?.Sum(item => Math.Max(0, item.CiaBytes)) ?? 0;
        return new BuildPackagePayloadEstimate(
            updateEligible,
            update is not null,
            update is null ? null : TitleVersionFormatter.Format(update.Version),
            updateBytes,
            dlcCount,
            dlcBytes);
    }

    /// <summary>
    /// Export one or more built games into .32a files. The ROM bundled in the file
    /// is resolved by the CLI (package copy, then the queued ROM path, then
    /// workspace/launcher-roms); a title without a ROM still exports, with a
    /// warning that deploying it needs the original ROM.
    ///
    /// With <paramref name="includePayload"/> the service resolves the game's
    /// decrypted update/DLC data from the workspace and asks the CLI to write a
    /// schema-v2 package: the update CIA only when the current GamePack was built
    /// from it (identity cross-checked by the CLI), DLC data independently. Without
    /// it the exported package is byte-layout-compatible with the old v1 packages.
    /// </summary>
    public async Task<BuildPackageExportOutcome> ExportAsync(
        IReadOnlyList<string> titleIds,
        BuildCompatibility? compatibility,
        IReadOnlyList<string>? romDirectories = null,
        string? outputDirectory = null,
        bool includePayload = false,
        CancellationToken cancellationToken = default)
    {
        var targetDirectory = string.IsNullOrWhiteSpace(outputDirectory) ? BuildsDirectory : Path.GetFullPath(outputDirectory);
        var warnings = new List<string>();
        if (_packCli is null)
        {
            return new BuildPackageExportOutcome(
                Array.Empty<ExportedBuildPackageInfo>(),
                Array.Empty<string>(),
                targetDirectory,
                "3ds2apple-pack was not found; reinstall the launcher package so Bin/3ds2apple-pack.exe exists.");
        }
        try
        {
            Directory.CreateDirectory(targetDirectory);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or System.Security.SecurityException)
        {
            return new BuildPackageExportOutcome(
                Array.Empty<ExportedBuildPackageInfo>(),
                Array.Empty<string>(),
                targetDirectory,
                "The export folder could not be created: " + targetDirectory + ": " + exception.Message);
        }
        string? updatePath = null;
        string? aotUpdateIdentity = null;
        var dlcPaths = new List<string>();
        if (includePayload)
        {
            if (titleIds.Count != 1 || string.IsNullOrWhiteSpace(titleIds[0]))
            {
                return new BuildPackageExportOutcome(
                    Array.Empty<ExportedBuildPackageInfo>(),
                    Array.Empty<string>(),
                    targetDirectory,
                    "Carrying update/DLC data inside the .32a needs exactly one game; export one game at a time.");
            }
            var entry = _workspace.Find(titleIds[0].Trim().ToUpperInvariant());
            if (entry is null)
            {
                return new BuildPackageExportOutcome(
                    Array.Empty<ExportedBuildPackageInfo>(),
                    Array.Empty<string>(),
                    targetDirectory,
                    "Import the game into the library before exporting its update/DLC data.");
            }
            var payload = await BuildExportPayloadAsync(entry, warnings, cancellationToken).ConfigureAwait(false);
            if (payload.Error is not null)
            {
                return new BuildPackageExportOutcome(
                    Array.Empty<ExportedBuildPackageInfo>(),
                    Array.Empty<string>(),
                    targetDirectory,
                    payload.Error,
                    warnings);
            }
            updatePath = payload.UpdatePath;
            aotUpdateIdentity = payload.AotUpdateIdentity;
            dlcPaths = payload.DlcPaths;
        }
        // Only a real file can be statically inspected; a fake-runner test path is left
        // to the runner (a genuinely missing CLI fails the probe/process with its own message).
        var capabilityError = File.Exists(_packCli.ExecutablePath)
            ? PackCli.CapabilityError(_packCli.ExecutablePath)
            : null;
        if (capabilityError is not null)
        {
            return new BuildPackageExportOutcome(
                Array.Empty<ExportedBuildPackageInfo>(),
                Array.Empty<string>(),
                targetDirectory,
                capabilityError,
                warnings);
        }
        var clang = VersionOrEmpty(compatibility?.ClangVersion);
        var llvm = VersionOrEmpty(compatibility?.Ld64Version);
        var result = await _packCli.ExportBuildsAsync(
            titleIds,
            targetDirectory,
            LauncherInfo.Version,
            LauncherInfo.Version,
            clang,
            llvm,
            "O2",
            lto: false,
            fastMath: false,
            romDirectories ?? Array.Empty<string>(),
            updatePath,
            aotUpdateIdentity,
            dlcPaths,
            cancellationToken).ConfigureAwait(false);
        var error = result.Ok
            ? null
            : result.Errors.Count > 0
                ? null
                : PackCli.ActionableFailure(result.Process);
        return new BuildPackageExportOutcome(result.Packages, result.Errors, result.OutputDirectory ?? targetDirectory, error, warnings);
    }

    /// <summary>
    /// Resolve and verify the workspace update/DLC files an included-payload export
    /// would carry. The update is only eligible when the CLI-visible identity
    /// matches the current GamePack; DLC is data-only and independent.
    /// </summary>
    private async Task<(string? Error, string? UpdatePath, string? AotUpdateIdentity, List<string> DlcPaths)> BuildExportPayloadAsync(
        LibraryEntry entry,
        List<string> warnings,
        CancellationToken cancellationToken)
    {
        var dlcPaths = new List<string>();
        string? updatePath = null;
        string? aotUpdateIdentity = null;
        if (entry.Update is { } update && !string.IsNullOrWhiteSpace(entry.Update.UpdateTitleID))
        {
            var estimate = EstimatePayload(entry);
            if (!estimate.UpdateEligible)
            {
                warnings.Add("the imported update is not the source of the current GamePack (AOT pack SHA-256 differs); the update data is not carried — build the update AOT first");
            }
            else
            {
                var path = _workspace.UpdateCiaPath(entry.TitleID);
                if (!File.Exists(path))
                {
                    return ("The imported update CIA is missing from the workspace: " + path + "; re-import the update.", null, null, dlcPaths);
                }
                var (sha256, bytes) = await FileHashes.Sha256WithSizeAsync(path, cancellationToken).ConfigureAwait(false);
                if (bytes != update.CiaBytes || !string.Equals(sha256, update.CiaSha256, StringComparison.OrdinalIgnoreCase))
                {
                    return ("The workspace update CIA changed since it was imported (SHA-256/size mismatch); re-import the update.", null, null, dlcPaths);
                }
                updatePath = path;
                aotUpdateIdentity = update.UpdateTitleID.ToUpperInvariant()
                                    + ":" + update.Version.ToString(System.Globalization.CultureInfo.InvariantCulture)
                                    + ":" + sha256.ToLowerInvariant();
            }
        }
        foreach (var dlc in entry.Dlc)
        {
            if (!DlcPackageService.IsDlcTitle(dlc.DlcTitleID)
                || !DlcPackageService.MatchesBaseTitle(dlc.DlcTitleID, entry.TitleID))
            {
                return ("The imported DLC " + dlc.DlcTitleID + " does not belong to " + entry.TitleID + "; re-import the DLC.", null, null, dlcPaths);
            }
            var path = _workspace.DlcCiaPath(entry.TitleID, dlc.DlcTitleID);
            if (!File.Exists(path))
            {
                return ("The imported DLC CIA is missing from the workspace: " + path + "; re-import the DLC.", null, null, dlcPaths);
            }
            var (sha256, bytes) = await FileHashes.Sha256WithSizeAsync(path, cancellationToken).ConfigureAwait(false);
            if (bytes != dlc.CiaBytes || !string.Equals(sha256, dlc.CiaSha256, StringComparison.OrdinalIgnoreCase))
            {
                return ("The workspace DLC CIA " + path + " changed since it was imported; re-import the DLC.", null, null, dlcPaths);
            }
            dlcPaths.Add(path);
        }
        if (updatePath is null && dlcPaths.Count == 0)
        {
            warnings.Add("no update/DLC data was carried; the .32a keeps the legacy v1 layout");
        }
        return (null, updatePath, aotUpdateIdentity, dlcPaths);
    }

    /// <summary>
    /// Validate and install a .32a into the portable workspace, then refresh the
    /// launcher's library entry so the imported game is immediately deployable.
    /// An existing package is left untouched unless <paramref name="replace"/> is true.
    ///
    /// Schema-v2 packages also carry decrypted update/DLC data: the pack CLI
    /// recovers it into the package directory, and this method moves it into the
    /// workspace (`updates/&lt;BASE_TITLE_ID&gt;/`, `dlc/&lt;BASE_TITLE_ID&gt;/`) as the
    /// single copy, verifies every hash, commits the library state once and only
    /// then removes the package-directory copies. Any failure rolls the workspace
    /// files and the state back and keeps the package-directory copies (no data
    /// loss; the user can retry the import).
    /// </summary>
    public async Task<BuildPackageImportOutcome> ImportAsync(
        string packagePath,
        bool replace,
        BuildCompatibility? currentCompatibility = null,
        CancellationToken cancellationToken = default)
    {
        if (_packCli is null)
        {
            return new BuildPackageImportOutcome(null, Array.Empty<string>(),
                "3ds2apple-pack was not found; reinstall the launcher package so Bin/3ds2apple-pack.exe exists.");
        }
        if (string.IsNullOrWhiteSpace(packagePath) || !File.Exists(packagePath))
        {
            return new BuildPackageImportOutcome(null, Array.Empty<string>(),
                "The build package does not exist: " + packagePath);
        }
        var result = await _packCli.ImportBuildAsync(packagePath, replace, cancellationToken).ConfigureAwait(false);
        if (!result.Ok)
        {
            return new BuildPackageImportOutcome(result.Package, result.Warnings,
                result.Error ?? PackCli.FirstMeaningfulLine(result.Process));
        }
        var package = result.Package!;
        var previousEntry = _workspace.Find(package.TitleID) is { } existing ? CloneLibraryEntry(existing) : null;
        var entry = await BuildLibraryEntryAsync(package.TitleID, cancellationToken).ConfigureAwait(false);
        if (entry is null)
        {
            return new BuildPackageImportOutcome(package, result.Warnings,
                "The package was imported, but the launcher could not refresh its library entry (3ds2apple-pack packages list failed).");
        }
        // 0.2.2-beta4: the imported .32a replaces the standalone ROM path. Every ROM
        // consumer resolves the package's embedded GameRom through GameRomResolver.
        entry.RomPath = Path.GetFullPath(packagePath);
        // 0.2.2-beta6: restore the build-cache record from the package manifest so
        // Deploy reuses the GamePack instead of recompiling it. A missing or
        // mismatched manifest clears any stale record (never pretend reuse).
        var cacheStatus = BuildCacheImportStatus.Missing;
        string? cacheDetail = null;
        if (currentCompatibility is not null)
        {
            var recorded = BuildPackageManifestReader.TryCreateArtifact(
                packagePath, currentCompatibility, out var artifact, out cacheStatus, out cacheDetail);
            if (recorded && artifact is not null)
            {
                entry.Build = artifact;
                entry.BuiltAt = artifact.BuiltAt;
                entry.LastBuildName = artifact.BuildName;
            }
            else
            {
                entry.Build = null;
                entry.BuiltAt = null;
                entry.LastBuildName = null;
            }
        }
        else
        {
            entry.Build = null;
            entry.BuiltAt = null;
            entry.LastBuildName = null;
            cacheStatus = BuildCacheImportStatus.Mismatch;
            cacheDetail = "the current build recipe/toolchain could not be resolved; the next deploy will recompile";
        }
        var warnings = result.Warnings.ToList();
        BuildPackagePayloadLanding? payload = null;
        if (package.HasPayload)
        {
            var landed = await ApplyImportedPayloadAsync(entry, previousEntry, package, cancellationToken).ConfigureAwait(false);
            if (landed.Error is not null)
            {
                return new BuildPackageImportOutcome(package, warnings, landed.Error, cacheStatus, cacheDetail);
            }
            warnings.AddRange(landed.Warnings);
            payload = landed.Landing;
        }
        else
        {
            // Schema v1 (or a schema-v2 package without payloads): the old import
            // behaviour is unchanged, including any update/DLC the user associated
            // with the game earlier by importing it directly.
            _workspace.Upsert(entry);
            _workspace.SaveState();
        }
        return new BuildPackageImportOutcome(package, warnings, null, cacheStatus, cacheDetail, payload);
    }

    /// <summary>
    /// Move the schema-v2 payload recovered by the CLI from the package directory
    /// into the workspace and commit it with the library entry. On any failure the
    /// workspace targets are restored and the previous entry/state are kept; the
    /// package-directory copies are left untouched (the data is never lost).
    /// </summary>
    private async Task<(string? Error, BuildPackagePayloadLanding? Landing, IReadOnlyList<string> Warnings)> ApplyImportedPayloadAsync(
        LibraryEntry entry,
        LibraryEntry? previousEntry,
        ImportedBuildPackageInfo package,
        CancellationToken cancellationToken)
    {
        var warnings = new List<string>();
        var journal = new PayloadLandingJournal();
        var landing = new BuildPackagePayloadLanding(false, 0, 0, 0, 0);
        try
        {
            if (package.Update is { } update)
            {
                var source = Path.Combine(package.PackageDir, update.File.Replace('/', Path.DirectorySeparatorChar));
                var target = _workspace.UpdateCiaPath(entry.TitleID);
                await LandPayloadFileAsync(source, target, update.Bytes, update.Sha256, journal, cancellationToken).ConfigureAwait(false);
                var aotPackSha256 = string.IsNullOrWhiteSpace(update.AotPackSha256)
                    ? null
                    : update.AotPackSha256.Trim().ToLowerInvariant();
                entry.Update = new UpdatePackageInfo
                {
                    BaseTitleID = entry.TitleID,
                    UpdateTitleID = update.TitleID,
                    Version = (uint)Math.Max(0, update.Version),
                    ContentCount = update.ContentCount,
                    CiaFileName = UpdateEntryFileName,
                    CiaBytes = update.Bytes,
                    CiaSha256 = update.Sha256.Trim().ToLowerInvariant(),
                    ContentZeroFileName = "content0.cxi",
                    ContentZeroBytes = update.ContentZeroBytes,
                    AotPackSha256 = aotPackSha256,
                    AotBuiltAt = aotPackSha256 is not null ? entry.Build?.BuiltAt : null,
                    ImportedAt = DateTimeOffset.UtcNow,
                };
                landing = landing with
                {
                    UpdateLanded = true,
                    UpdateVersion = update.Version,
                    UpdateBytes = update.Bytes,
                };
            }
            if (package.DlcEntries.Count > 0)
            {
                var dlcEntries = new List<DlcPackageInfo>();
                foreach (var dlc in package.DlcEntries)
                {
                    var source = Path.Combine(package.PackageDir, dlc.File.Replace('/', Path.DirectorySeparatorChar));
                    var target = _workspace.DlcCiaPath(entry.TitleID, dlc.TitleID);
                    await LandPayloadFileAsync(source, target, dlc.Bytes, dlc.Sha256, journal, cancellationToken).ConfigureAwait(false);
                    dlcEntries.Add(new DlcPackageInfo
                    {
                        DlcTitleID = dlc.TitleID,
                        BaseTitleID = entry.TitleID,
                        Version = (uint)Math.Max(0, dlc.Version),
                        ContentCount = dlc.ContentCount,
                        CiaFileName = Path.GetFileName(dlc.File),
                        CiaBytes = dlc.Bytes,
                        CiaSha256 = dlc.Sha256.Trim().ToLowerInvariant(),
                        ImportedAt = DateTimeOffset.UtcNow,
                    });
                }
                entry.Dlc = dlcEntries;
                landing = landing with
                {
                    DlcFiles = dlcEntries.Count,
                    DlcBytes = dlcEntries.Sum(item => item.CiaBytes),
                };
            }
            // Commit point: workspace files are verified and the library entry is
            // updated; a failed save restores both below.
            _workspace.Upsert(entry);
            _workspace.SaveState();
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException
                                              or InvalidOperationException or System.Security.SecurityException
                                              or ArgumentException)
        {
            journal.Rollback();
            if (previousEntry is null)
            {
                _workspace.Remove(entry.TitleID);
            }
            else
            {
                _workspace.Upsert(previousEntry);
            }
            try
            {
                _workspace.SaveState();
            }
            catch (Exception saveException) when (saveException is IOException or UnauthorizedAccessException)
            {
                // Best effort: the pre-import state is still the previous on-disk state
                // unless the failed save already replaced it; the package keeps its copies.
            }
            return ("The package was imported, but its update/DLC data could not be moved into the launcher workspace: " + exception.Message
                    + " (the package-directory copies were kept; retry the import)", null, warnings);
        }
        journal.Commit();
        warnings.Add("moved the decrypted update/DLC data into the launcher workspace (updates/ and dlc/); the workspace is the single copy used by deploy");
        // Only after the state commit: drop the package-directory copies so the
        // workspace stays the single copy. A failure here only warns (the copies
        // are harmless and the next import replaces them).
        DeletePackagePayloadCopies(package, warnings);
        return (null, landing, warnings);
    }

    /// <summary>
    /// Copy one package payload file into the workspace through a `.part` file,
    /// verify size + SHA-256 against the import report, then atomically replace the
    /// target (the previous target is journaled for rollback).
    /// </summary>
    private static async Task LandPayloadFileAsync(
        string sourcePath,
        string targetPath,
        long expectedBytes,
        string expectedSha256,
        PayloadLandingJournal journal,
        CancellationToken cancellationToken)
    {
        if (!File.Exists(sourcePath))
        {
            throw new InvalidOperationException("the imported package is missing " + sourcePath + "; retry the import");
        }
        var directory = Path.GetDirectoryName(Path.GetFullPath(targetPath));
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }
        var part = targetPath + ".part";
        journal.TrackPart(part);
        TryDeleteFile(part);
        File.Copy(sourcePath, part, overwrite: true);
        var (sha256, bytes) = await FileHashes.Sha256WithSizeAsync(part, cancellationToken).ConfigureAwait(false);
        if (bytes != expectedBytes || !string.Equals(sha256, expectedSha256, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException(
                "the imported payload file " + Path.GetFileName(sourcePath)
                + " does not match the package manifest (" + bytes + " bytes / " + sha256
                + ", expected " + expectedBytes + " bytes / " + expectedSha256 + "); retry the import");
        }
        var backup = targetPath + ".bak";
        TryDeleteFile(backup);
        var hadTarget = File.Exists(targetPath);
        if (hadTarget)
        {
            File.Move(targetPath, backup);
        }
        journal.TrackTarget(targetPath, hadTarget ? backup : null);
        File.Move(part, targetPath);
    }

    /// <summary>Remove the package-directory copies of the schema-v2 payload (best effort).</summary>
    private static void DeletePackagePayloadCopies(ImportedBuildPackageInfo package, List<string> warnings)
    {
        if (string.IsNullOrWhiteSpace(package.PackageDir))
        {
            return;
        }
        try
        {
            if (package.Update is { } update)
            {
                TryDeleteFile(Path.Combine(package.PackageDir, update.File.Replace('/', Path.DirectorySeparatorChar)));
            }
            foreach (var dlc in package.DlcEntries)
            {
                TryDeleteFile(Path.Combine(package.PackageDir, dlc.File.Replace('/', Path.DirectorySeparatorChar)));
            }
            var dlcDirectory = Path.Combine(package.PackageDir, DlcDirectoryName);
            if (Directory.Exists(dlcDirectory) && !Directory.EnumerateFileSystemEntries(dlcDirectory).Any())
            {
                Directory.Delete(dlcDirectory);
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            warnings.Add("could not remove the package-directory copy of the update/DLC data: " + exception.Message + " (harmless; the next import replaces it)");
        }
    }

    private static void TryDeleteFile(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch (IOException)
        {
            // Best effort; a leftover .part/.bak file is replaced on the next attempt.
        }
    }

    private static LibraryEntry CloneLibraryEntry(LibraryEntry entry) =>
        System.Text.Json.JsonSerializer.Deserialize<LibraryEntry>(
            System.Text.Json.JsonSerializer.Serialize(entry, Json.WriteOptions), Json.ReadOptions) ?? entry;

    /// <summary>
    /// Read the imported package back from the CLI and build the library entry (the
    /// caller upserts and saves it once, together with any payload landing).
    /// </summary>
    private async Task<LibraryEntry?> BuildLibraryEntryAsync(string titleId, CancellationToken cancellationToken)
    {
        if (_packCli is null)
        {
            return null;
        }
        var list = await _packCli.ListAsync(cancellationToken).ConfigureAwait(false);
        var info = list.Packages.FirstOrDefault(package =>
            string.Equals(package.TitleID, titleId, StringComparison.OrdinalIgnoreCase));
        if (info is null)
        {
            return null;
        }
        var entry = _workspace.Find(info.TitleID) ?? new LibraryEntry
        {
            TitleID = info.TitleID,
            ImportedAt = DateTimeOffset.UtcNow,
        };
        entry.DisplayName = info.DisplayName;
        if (info.DisplayNames is { Count: > 0 })
        {
            entry.DisplayNames = new Dictionary<string, string>(info.DisplayNames, StringComparer.OrdinalIgnoreCase);
        }
        if (!string.IsNullOrWhiteSpace(info.Publisher))
        {
            entry.Publisher = GameNames.ResolvePublisher(info.Publisher);
        }
        if (!string.IsNullOrWhiteSpace(info.Region))
        {
            entry.Region = info.Region.Trim();
        }
        entry.ProductCode = info.ProductCode;
        entry.State = info.State;
        entry.Pack = info.Pack;
        entry.PackageDir ??= Path.Combine(_workspace.OutRoot, "packages", info.TitleID);
        entry.CoverPath = GameNames.ResolveCoverPath(entry.PackageDir, info.CoverPath ?? entry.CoverPath);
        if (info.Pack is not null)
        {
            entry.PackPath = Path.Combine(_workspace.OutRoot, "packages", info.TitleID, Deploy.GameInfoWriter.GamePackFileName);
        }
        return entry;
    }

    private static string? VersionOrEmpty(string? version) =>
        string.IsNullOrWhiteSpace(version) || string.Equals(version, BuildCompatibility.UnknownVersion, StringComparison.OrdinalIgnoreCase)
            ? null
            : version.Trim();

    /// <summary>Journal of the workspace files replaced by one payload landing.</summary>
    private sealed class PayloadLandingJournal
    {
        private readonly List<(string Target, string? Backup)> _targets = new();
        private readonly List<string> _parts = new();

        public void TrackPart(string part) => _parts.Add(part);

        public void TrackTarget(string target, string? backup) => _targets.Add((target, backup));

        /// <summary>Delete the backups after the state commit succeeded.</summary>
        public void Commit()
        {
            foreach (var (_, backup) in _targets)
            {
                if (backup is not null)
                {
                    TryDeleteFile(backup);
                }
            }
        }

        /// <summary>Restore the previous workspace files (reverse order).</summary>
        public void Rollback()
        {
            for (var index = _targets.Count - 1; index >= 0; index--)
            {
                var (target, backup) = _targets[index];
                try
                {
                    if (backup is not null && File.Exists(backup))
                    {
                        if (File.Exists(target))
                        {
                            File.Delete(target);
                        }
                        File.Move(backup, target);
                    }
                    else if (backup is null && File.Exists(target))
                    {
                        File.Delete(target);
                    }
                }
                catch (IOException)
                {
                    // Best effort; the next import/landing replaces these files.
                }
            }
            foreach (var part in _parts)
            {
                TryDeleteFile(part);
            }
        }
    }
}
