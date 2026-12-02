using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Tools;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>
/// Inspects and stores decrypted DLC CIAs for one existing base game. DLC is
/// data-only (the runtime never executes it), so there is no AOT build; the
/// launcher validates the archive, associates it by the title id's low 32 bits,
/// keeps it in the workspace and pushes it to Documents/Games/&lt;BASE_TID&gt;/dlc/.
/// </summary>
public sealed class DlcPackageService
{
    private readonly LauncherWorkspace _workspace;
    private readonly PackCli _packCli;

    public DlcPackageService(LauncherWorkspace workspace, PackCli packCli)
    {
        _workspace = workspace;
        _packCli = packCli;
    }

    /// <summary>Inspect without writing; encrypted or non-DLC archives surface the pack CLI error.</summary>
    public async Task<DlcInspectResult> InspectAsync(string dlcPath, CancellationToken cancellationToken = default)
    {
        var info = await _packCli.InspectDlcAsync(dlcPath, cancellationToken).ConfigureAwait(false);
        if (!info.Ok)
        {
            var detail = string.Join(" ", info.Process.StdErrLines.Concat(info.Process.StdOutLines));
            throw new LauncherToolException(
                "dlc_inspect_failed",
                string.IsNullOrWhiteSpace(detail) ? "The DLC archive could not be inspected." : detail,
                "Choose a decrypted DLC .cia; encrypted archives must be decrypted first (DLC is data-only).");
        }
        return info;
    }

    /// <summary>
    /// Import (or replace) one decrypted DLC CIA for this base game. The DLC's
    /// full title id names the workspace file; a file for the same DLC title is
    /// replaced, other DLC titles are kept (the runtime accepts several files).
    /// </summary>
    public async Task<DlcPackageInfo> ImportAsync(
        LibraryEntry entry,
        string dlcPath,
        CancellationToken cancellationToken = default)
    {
        var baseTitle = GameInfoWriter.NormalizeTitleId(entry.TitleID);
        var inspected = await InspectAsync(dlcPath, cancellationToken).ConfigureAwait(false);
        var dlcTitle = GameInfoWriter.NormalizeTitleId(inspected.DlcTitleID);
        if (!IsDlcTitle(dlcTitle))
        {
            throw new LauncherToolException(
                "dlc_title_invalid",
                inspected.DlcTitleID + " is not a downloadable-content title (0004008C high word).",
                "Choose a decrypted DLC CIA, not a base game or update archive.");
        }
        if (!string.Equals(inspected.BaseTitleID, baseTitle, StringComparison.OrdinalIgnoreCase))
        {
            throw new LauncherToolException(
                "dlc_base_mismatch",
                "The DLC belongs to base title " + inspected.BaseTitleID + ", not " + baseTitle + ".",
                "Import the DLC from its matching base game's card; DLC title ids share the base game's low 32 bits.");
        }
        var directory = _workspace.DlcDirectory(baseTitle);
        var target = _workspace.DlcCiaPath(baseTitle, dlcTitle);
        try
        {
            Directory.CreateDirectory(directory);
            var partial = target + ".part";
            File.Copy(dlcPath, partial, overwrite: true);
            if (File.Exists(target))
            {
                File.Delete(target);
            }
            File.Move(partial, target);
            var (sha, bytes) = await FileHashes.Sha256WithSizeAsync(target, cancellationToken).ConfigureAwait(false);
            var info = new DlcPackageInfo
            {
                DlcTitleID = dlcTitle,
                BaseTitleID = baseTitle,
                Version = (uint)inspected.Version,
                ContentCount = inspected.Contents.Count,
                CiaFileName = Path.GetFileName(target),
                CiaBytes = bytes,
                CiaSha256 = sha,
                ImportedAt = DateTimeOffset.UtcNow,
            };
            entry.Dlc.RemoveAll(existing => string.Equals(existing.DlcTitleID, dlcTitle, StringComparison.OrdinalIgnoreCase));
            entry.Dlc.Add(info);
            entry.Dlc.Sort((left, right) => string.CompareOrdinal(left.DlcTitleID, right.DlcTitleID));
            _workspace.SaveState();
            return info;
        }
        catch
        {
            try { if (File.Exists(target + ".part")) { File.Delete(target + ".part"); } } catch (IOException) { }
            throw;
        }
    }

    /// <summary>Remove every imported DLC of this base game (the ROM/update/GamePack are untouched).</summary>
    public void RemoveAll(LibraryEntry entry)
    {
        var baseTitle = GameInfoWriter.NormalizeTitleId(entry.TitleID);
        var directory = _workspace.DlcDirectory(baseTitle);
        if (Directory.Exists(directory))
        {
            Directory.Delete(directory, recursive: true);
        }
        entry.Dlc.Clear();
        _workspace.SaveState();
    }

    /// <summary>True for a 0004008C... DLC title id.</summary>
    public static bool IsDlcTitle(string? titleId)
    {
        if (string.IsNullOrWhiteSpace(titleId) || titleId.Length != 16 || !titleId.All(Uri.IsHexDigit))
        {
            return false;
        }
        return ((Convert.ToUInt64(titleId, 16) >> 32) & 0xFFFF_FFFF) == 0x0004_008C;
    }

    /// <summary>True when the DLC title id's low 32 bits match the base game.</summary>
    public static bool MatchesBaseTitle(string dlcTitleId, string baseTitleId)
    {
        if (string.IsNullOrWhiteSpace(dlcTitleId) || dlcTitleId.Length != 16 || !dlcTitleId.All(Uri.IsHexDigit))
        {
            return false;
        }
        if (string.IsNullOrWhiteSpace(baseTitleId) || baseTitleId.Length != 16 || !baseTitleId.All(Uri.IsHexDigit))
        {
            return false;
        }
        return (Convert.ToUInt64(dlcTitleId, 16) & 0xFFFF_FFFF) == (Convert.ToUInt64(baseTitleId, 16) & 0xFFFF_FFFF);
    }
}
