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

    public UpdatePackageService(LauncherWorkspace workspace, PackCli packCli)
    {
        _workspace = workspace;
        _packCli = packCli;
    }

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
        var contentZeroPath = _workspace.UpdateContentZeroPath(entry.TitleID);
        if (!File.Exists(contentZeroPath))
        {
            throw new LauncherToolException(
                "update_content_missing",
                "The extracted update content 0 is missing from the workspace.",
                "Re-import the update archive.");
        }
        var request = new PackBuildRequest(
            GameInfoWriter.NormalizeTitleId(entry.TitleID),
            string.IsNullOrWhiteSpace(entry.DisplayName) ? entry.TitleID : entry.DisplayName,
            entry.ProductCode,
            contentZeroPath,
            _workspace.WorkDirectory);
        var outcome = await provider.BuildAsync(request, progress, log, cancellationToken).ConfigureAwait(false);
        if (outcome.Success)
        {
            update.AotBuiltAt = DateTimeOffset.UtcNow;
            update.AotPackSha256 = outcome.Pack?.Sha256;
            _workspace.SaveState();
        }
        return outcome;
    }
}
