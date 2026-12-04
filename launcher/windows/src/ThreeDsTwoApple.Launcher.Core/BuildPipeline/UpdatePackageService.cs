using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Tools;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>
/// Inspects/copies a decrypted update CIA for one existing base game, extracts
/// its content 0 for local AOT compilation, and builds that GamePack under the
/// BASE title identity (the runtime shim/install_name uses the base title).
/// </summary>
public sealed class UpdatePackageService
{
    private readonly LauncherWorkspace _workspace;
    private readonly PackCli _packCli;
    private readonly IBuildCompatibilityProvider? _compatibility;

    public UpdatePackageService(LauncherWorkspace workspace, PackCli packCli, IBuildCompatibilityProvider? compatibility = null)
    {
        _workspace = workspace;
        _packCli = packCli;
        _compatibility = compatibility;
    }

    /// <summary>Where the update AOT build keeps the previous base package for rollback.</summary>
    public static string AotBackupDirectory(LauncherWorkspace workspace, string baseTitleId) =>
        Path.Combine(workspace.WorkDirectory, "update-aot-backup", GameInfoWriter.NormalizeTitleId(baseTitleId));

    /// <summary>Inspect without writing; encrypted updates surface the pack CLI error.</summary>
    public async Task<UpdateInspectResult> InspectAsync(string updatePath, CancellationToken cancellationToken = default)
    {
        var info = await _packCli.InspectUpdateAsync(updatePath, cancellationToken).ConfigureAwait(false);
        if (!info.Ok)
        {
            var detail = string.Join(" ", info.Process.StdErrLines.Concat(info.Process.StdOutLines));
            throw new LauncherToolException(
                "update_inspect_failed",
                string.IsNullOrWhiteSpace(detail) ? "The update archive could not be inspected." : detail,
                "Choose a decrypted update .cia (or extracted update .cxi); encrypted updates must be decrypted first.");
        }
        return info;
    }

    /// <summary>Associate/import a decrypted update with an existing base game.</summary>
    public async Task<UpdatePackageInfo> ImportAsync(
        LibraryEntry entry,
        string updatePath,
        CancellationToken cancellationToken = default)
    {
        var baseTitle = GameInfoWriter.NormalizeTitleId(entry.TitleID);
        var inspected = await InspectAsync(updatePath, cancellationToken).ConfigureAwait(false);
        if (!string.Equals(inspected.BaseTitleID, baseTitle, StringComparison.OrdinalIgnoreCase))
        {
            throw new LauncherToolException(
                "update_base_mismatch",
                "The update belongs to base title " + inspected.BaseTitleID + ", not " + baseTitle + ".",
                "Import the update from its matching base game's card.");
        }
        var updateDirectory = _workspace.UpdateDirectory(baseTitle);
        try
        {
            if (Directory.Exists(updateDirectory))
            {
                Directory.Delete(updateDirectory, recursive: true);
            }
            Directory.CreateDirectory(updateDirectory);
            var ciaPath = _workspace.UpdateCiaPath(baseTitle);
            File.Copy(updatePath, ciaPath, overwrite: true);
            var contentZeroPath = _workspace.UpdateContentZeroPath(baseTitle);
            var extract = await _packCli.ExtractUpdateContentAsync(ciaPath, contentZeroPath, cancellationToken).ConfigureAwait(false);
            if (!extract.Ok || !File.Exists(contentZeroPath))
            {
                var detail = string.Join(" ", extract.StdErrLines.Concat(extract.StdOutLines));
                throw new LauncherToolException(
                    "update_extract_failed",
                    string.IsNullOrWhiteSpace(detail) ? "The update content 0 could not be extracted." : detail,
                    "Choose a decrypted update .cia; encrypted updates must be decrypted first.");
            }
            var (ciaSha, ciaBytes) = await FileHashes.Sha256WithSizeAsync(ciaPath, cancellationToken).ConfigureAwait(false);
            var contentZeroBytes = new FileInfo(contentZeroPath).Length;
            var info = new UpdatePackageInfo
            {
                BaseTitleID = baseTitle,
                UpdateTitleID = inspected.UpdateTitleID,
                Version = (uint)inspected.Version,
                ContentCount = inspected.Contents.Count,
                CiaFileName = Path.GetFileName(ciaPath),
                CiaBytes = ciaBytes,
                CiaSha256 = ciaSha,
                ContentZeroFileName = Path.GetFileName(contentZeroPath),
                ContentZeroBytes = contentZeroBytes,
                ImportedAt = DateTimeOffset.UtcNow,
            };
            entry.Update = info;
            // The active GamePack may still be the previous update's code (or the base
            // build): a freshly imported update must be AOT-built again before deploy.
            entry.Build = null;
            _workspace.SaveState();
            return info;
        }
        catch
        {
            if (Directory.Exists(updateDirectory))
            {
                try { Directory.Delete(updateDirectory, recursive: true); } catch { }
            }
            throw;
        }
    }

    /// <summary>Remove the local update association (the base game is untouched).</summary>
    public void Remove(LibraryEntry entry)
    {
        var baseTitle = GameInfoWriter.NormalizeTitleId(entry.TitleID);
        var directory = _workspace.UpdateDirectory(baseTitle);
        if (Directory.Exists(directory))
        {
            Directory.Delete(directory, recursive: true);
        }
        entry.Update = null;
        // The active pack may be the removed update's code; a null build marker makes
        // the next deploy rebuild the base GamePack instead of reusing update code.
        entry.Build = null;
        _workspace.SaveState();
    }

    /// <summary>
    /// Build the update executable into a GamePack recorded under the base title.
    /// The existing provider/3dsrecomp/clang/ld64 pipeline is reused; the request's
    /// title ID (shim ZK_GAMEPACK_TITLE_ID + install_name) is the BASE title.
    /// </summary>
    public async Task<PackBuildOutcome> BuildAotAsync(
        IPackBuildProvider provider,
        LibraryEntry entry,
        IProgress<BuildProgress>? progress = null,
        Action<string>? log = null,
        CancellationToken cancellationToken = default)
    {
        var update = entry.Update ?? throw new LauncherToolException(
            "update_missing", "No decrypted update is imported for this game.", "Import the update first.");
        var baseTitle = GameInfoWriter.NormalizeTitleId(entry.TitleID);
        var contentZeroPath = _workspace.UpdateContentZeroPath(baseTitle);
        if (!File.Exists(contentZeroPath))
        {
            throw new LauncherToolException(
                "update_content_missing",
                "The extracted update content 0 is missing from the workspace.",
                "Re-import the update archive.");
        }
        var packageDir = Path.Combine(_workspace.OutRoot, "packages", baseTitle);
        var packPath = Path.Combine(packageDir, GameInfoWriter.GamePackFileName);
        var gameInfoPath = Path.Combine(packageDir, GameInfoWriter.GameInfoFileName);
        var backupDir = AotBackupDirectory(_workspace, baseTitle);
        // Keep the current (base or previous-update) package so a failed/refused
        // update build cannot leave a placeholder or interpreter-fallback pack active.
        var previousPack = entry.Pack;
        var previousPackPath = entry.PackPath;
        var previousBuild = entry.Build;
        var previousPackageDir = entry.PackageDir;
        var previousAotBuiltAt = update.AotBuiltAt;
        var previousAotSha = update.AotPackSha256;
        var hadPackage = Directory.Exists(packageDir);
        BackupDirectory(packageDir, backupDir);
        try
        {
            var request = new PackBuildRequest(
                baseTitle,
                string.IsNullOrWhiteSpace(entry.DisplayName) ? entry.TitleID : entry.DisplayName,
                entry.ProductCode,
                contentZeroPath,
                _workspace.WorkDirectory);
            var outcome = await provider.BuildAsync(request, progress, log, cancellationToken).ConfigureAwait(false);
            var gate = ValidateAotOnly(outcome, packPath, gameInfoPath);
            if (!gate.Ok)
            {
                RestorePackage(packageDir, backupDir, hadPackage);
                entry.Pack = previousPack;
                entry.PackPath = previousPackPath;
                entry.Build = previousBuild;
                entry.PackageDir = previousPackageDir;
                update.AotBuiltAt = previousAotBuiltAt;
                update.AotPackSha256 = previousAotSha;
                _workspace.SaveState();
                log?.Invoke("update AOT gate refused the build: " + gate.Error);
                return PackBuildOutcome.Failure(gate.ErrorCode!, gate.Error!);
            }
            var compatibility = _compatibility is null
                ? null
                : await _compatibility.ResolveAsync(cancellationToken).ConfigureAwait(false);
            var artifact = await BuildArtifacts.CaptureAsync(outcome, compatibility, entry.RomPath, DateTimeOffset.UtcNow, cancellationToken).ConfigureAwait(false);
            // The deploy cache keys on the BASE game's ROM identity while the pack bytes
            // are the update code: keep the existing base ROM sha/bytes (or hash the base
            // ROM once) so a later deploy does not rebuild the base pack over the update.
            if (!string.IsNullOrWhiteSpace(previousBuild?.RomSha256))
            {
                artifact.RomSha256 = previousBuild!.RomSha256!;
            }
            else if (File.Exists(entry.RomPath))
            {
                artifact.RomSha256 = await Util.FileHashes.Sha256Async(entry.RomPath, cancellationToken).ConfigureAwait(false);
                artifact.RomBytes = new FileInfo(entry.RomPath).Length;
                artifact.RomLastWriteUtc = File.GetLastWriteTimeUtc(entry.RomPath);
            }
            else if (previousBuild is not null && previousBuild.RomBytes > 0)
            {
                artifact.RomBytes = previousBuild.RomBytes;
            }
            entry.Pack = outcome.Pack;
            entry.PackPath = string.IsNullOrWhiteSpace(outcome.PackPath) ? packPath : outcome.PackPath;
            entry.PackageDir = packageDir;
            entry.State = "built";
            entry.BuiltAt = artifact.BuiltAt;
            entry.LastBuildName = outcome.BuildName;
            entry.LastError = null;
            entry.Build = artifact;
            update.AotBuiltAt = artifact.BuiltAt;
            update.AotPackSha256 = outcome.Pack?.Sha256;
            // The out package GameInfo is written by the pack provider from the update
            // content; add the update identity so a composed/app package records which
            // update this AOT code belongs to (base-only metadata is not enough to match
            // a runtime that also loads update.cia).
            await RecordUpdateMetadataAsync(gameInfoPath, baseTitle, update, log, cancellationToken).ConfigureAwait(false);
            _workspace.SaveState();
            log?.Invoke("update AOT build ok: " + baseTitle + " pack " + (outcome.Pack?.Sha256 ?? "?")
                        + " (base ROM identity " + BuildCachePolicy.ShortHash(artifact.RomSha256) + ")");
            return outcome;
        }
        catch (LauncherToolException)
        {
            RestorePackage(packageDir, backupDir, hadPackage);
            entry.Pack = previousPack;
            entry.PackPath = previousPackPath;
            entry.Build = previousBuild;
            entry.PackageDir = previousPackageDir;
            update.AotBuiltAt = previousAotBuiltAt;
            update.AotPackSha256 = previousAotSha;
            _workspace.SaveState();
            throw;
        }
    }

    /// <summary>Record the update identity in the built package's GameInfo.json (best-effort).</summary>
    private static async Task RecordUpdateMetadataAsync(
        string gameInfoPath,
        string baseTitle,
        UpdatePackageInfo update,
        Action<string>? log,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(gameInfoPath) || !File.Exists(gameInfoPath))
        {
            return;
        }
        try
        {
            await GameInfoWriter.RecordUpdateMetadataAsync(gameInfoPath, update, baseTitle, cancellationToken).ConfigureAwait(false);
            var metadata = GameInfoWriter.UpdateMetadata(update, baseTitle);
            log?.Invoke("update AOT metadata recorded in " + GameInfoWriter.GameInfoFileName
                        + (metadata is null ? string.Empty : " (update " + metadata.TitleID + " v" + metadata.Version + ")"));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            // The build itself passed the AOT gate; do not turn a metadata write into a
            // failed build. The deploy path rewrites GameInfo from state on push anyway.
            log?.Invoke("warning: could not record update metadata in " + GameInfoWriter.GameInfoFileName + ": " + exception.Message);
        }
    }

    /// <summary>
    /// AOT-only hard gate for the update build (requirement: an update whose code could
    /// not be AOT-compiled, or which fell back to a placeholder/interpreter shell, must
    /// be refused explicitly; the launcher never enables an interpreted update).
    /// </summary>
    public static (bool Ok, string? ErrorCode, string? Error) ValidateAotOnly(PackBuildOutcome outcome, string packPath, string? gameInfoPath = null)
    {
        if (!outcome.Success)
        {
            return (false, outcome.ErrorCode ?? "update_build_failed",
                string.IsNullOrWhiteSpace(outcome.ErrorMessage) ? "The update AOT build failed." : outcome.ErrorMessage);
        }
        if (!outcome.Installable || outcome.Pack is null || outcome.Pack.IsPlaceholder)
        {
            return (false, "update_aot_gate",
                "The update build produced no installable AOT GamePack; it would need the CPU interpreter, which this product never enables. The previous GamePack was kept.");
        }
        if (!string.Equals(outcome.Pack.Format, "gamepack-macho", StringComparison.OrdinalIgnoreCase))
        {
            return (false, "update_aot_gate",
                "The update build produced a '" + outcome.Pack.Format + "' pack instead of a real Mach-O AOT GamePack; refusing to enable it. The previous GamePack was kept.");
        }
        if (!File.Exists(packPath))
        {
            return (false, "update_aot_gate",
                "The update AOT build did not write " + GameInfoWriter.GamePackFileName + "; refusing to enable it. The previous GamePack was kept.");
        }
        try
        {
            using var stream = File.OpenRead(packPath);
            var magic = new byte[4];
            if (stream.Read(magic, 0, 4) != 4 || !IsMachOMagic(magic))
            {
                return (false, "update_aot_gate",
                    "The update AOT build wrote a non-Mach-O pack; refusing to enable it. The previous GamePack was kept.");
            }
        }
        catch (IOException exception)
        {
            return (false, "update_aot_gate", "The update AOT pack cannot be read: " + exception.Message);
        }
        if (!string.IsNullOrWhiteSpace(gameInfoPath) && File.Exists(gameInfoPath))
        {
            var aot = Util.Json.ParseBoolProperty(File.ReadAllText(gameInfoPath), "aot");
            if (aot == false)
            {
                return (false, "update_aot_gate",
                    "The recorded GameInfo.json says the update GamePack is not AOT code; refusing to enable it. The previous GamePack was kept.");
            }
        }
        return (true, null, null);
    }

    private static bool IsMachOMagic(byte[] magic) =>
        (magic[0] == 0xCF && magic[1] == 0xFA && magic[2] == 0xED && magic[3] == 0xFE)
        || (magic[0] == 0xCE && magic[1] == 0xFA && magic[2] == 0xED && magic[3] == 0xFE)
        || (magic[0] == 0xCA && magic[1] == 0xFE && magic[2] == 0xBA && magic[3] == 0xBE);

    private static void BackupDirectory(string source, string backup)
    {
        try
        {
            if (Directory.Exists(backup))
            {
                Directory.Delete(backup, recursive: true);
            }
            if (!Directory.Exists(source))
            {
                return;
            }
            CopyDirectory(source, backup);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // A backup failure must not corrupt the active package; the caller falls back
            // to refusing the update instead of silently replacing the base GamePack.
            throw new LauncherToolException("update_backup_failed",
                "Could not back up the current GamePack before the update build: " + exception.Message,
                "Check free disk space in the workspace, then retry the update build.");
        }
    }

    private static void RestorePackage(string packageDir, string backupDir, bool hadPackage)
    {
        try
        {
            if (Directory.Exists(packageDir))
            {
                Directory.Delete(packageDir, recursive: true);
            }
            if (hadPackage && Directory.Exists(backupDir))
            {
                CopyDirectory(backupDir, packageDir);
            }
            if (Directory.Exists(backupDir))
            {
                Directory.Delete(backupDir, recursive: true);
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // Best effort: the failure is already reported; keep the backup folder for support.
        }
    }

    private static void CopyDirectory(string source, string destination)
    {
        Directory.CreateDirectory(destination);
        foreach (var file in Directory.GetFiles(source))
        {
            File.Copy(file, Path.Combine(destination, Path.GetFileName(file)), overwrite: true);
        }
        foreach (var directory in Directory.GetDirectories(source))
        {
            CopyDirectory(directory, Path.Combine(destination, Path.GetFileName(directory)));
        }
    }
}
