namespace ThreeDsTwoApple.Launcher.Core.Models;

/// <summary>
/// One decrypted DLC CIA associated with an existing base game. DLC is data-only
/// (NCCH data archives, never executable code): the CIA is stored in the portable
/// workspace under dlc/&lt;BASE_TITLE_ID&gt;/ and pushed to
/// Documents/Games/&lt;BASE_TITLE_ID&gt;/dlc/*.cia. The iOS app discovers the
/// folder and hands the paths to the runtime (zk_set_dlc_paths).
/// </summary>
public sealed class DlcPackageInfo
{
    /// <summary>The DLC title id (0004008C...); the low 32 bits match the base game.</summary>
    public string DlcTitleID { get; set; } = string.Empty;

    /// <summary>The owning base game (00040000...); same low 32 bits as <see cref="DlcTitleID"/>.</summary>
    public string BaseTitleID { get; set; } = string.Empty;

    /// <summary>Raw TMD title version (DLC often ships version 0; the UI shows it verbatim).</summary>
    public uint Version { get; set; }

    /// <summary>Number of content chunks the CMA/TMD lists and the CIA holds.</summary>
    public int ContentCount { get; set; }

    /// <summary>File name inside the workspace dlc directory (pushed under dlc/).</summary>
    public string CiaFileName { get; set; } = string.Empty;

    public long CiaBytes { get; set; }

    public string CiaSha256 { get; set; } = string.Empty;

    public DateTimeOffset ImportedAt { get; set; } = DateTimeOffset.UtcNow;

    /// <summary>Remote path relative to Documents/Games/&lt;BASE_TITLE_ID&gt;.</summary>
    public string RemoteRelativePath => "dlc/" + (string.IsNullOrWhiteSpace(CiaFileName) ? DlcTitleID + ".cia" : CiaFileName);
}
