namespace ThreeDsTwoApple.Launcher.Core.Models;

/// <summary>
/// Optional decrypted game-update CIA imported for an existing base game. The
/// update is user data: the CIA is stored in the portable workspace, its
/// executable content 0 is extracted for the local AOT build, and the original
/// CIA is pushed next to the base game's ROM (GameRom/GameInfo stay unchanged).
/// </summary>
public sealed class UpdatePackageInfo
{
    public string BaseTitleID { get; set; } = string.Empty;
    public string UpdateTitleID { get; set; } = string.Empty;

    /// <summary>Raw TMD title version (e.g. 4224); the version text is UI-only.</summary>
    public uint Version { get; set; }

    public int ContentCount { get; set; }

    public string CiaFileName { get; set; } = "update.cia";
    public long CiaBytes { get; set; }
    public string CiaSha256 { get; set; } = string.Empty;

    /// <summary>Extracted content 0 (CXI/NCCH) used by the local AOT build.</summary>
    public string ContentZeroFileName { get; set; } = "content0.cxi";
    public long ContentZeroBytes { get; set; }

    /// <summary>Set after a successful local update GamePack build.</summary>
    public DateTimeOffset? AotBuiltAt { get; set; }
    public string? AotPackSha256 { get; set; }

    public DateTimeOffset ImportedAt { get; set; } = DateTimeOffset.UtcNow;
}
