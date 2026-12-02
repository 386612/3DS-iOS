namespace ThreeDsTwoApple.Launcher.Core.Models;

/// <summary>
/// Metadata for the optional Citra/Azahar texture pack imported for one game.
/// The pack files live in the launcher workspace under <see cref="DirectoryName"/>
/// (relative to the workspace root) and are pushed by the launcher; the pack is
/// never part of the signed IPA and never committed to git.
/// </summary>
public sealed class TexturePackInfo
{
    /// <summary>Pack name from pack.json, or the imported folder/zip name.</summary>
    public string Name { get; set; } = string.Empty;

    /// <summary>Workspace-relative directory, e.g. <c>textures/0004000000055E00</c>.</summary>
    public string DirectoryName { get; set; } = string.Empty;

    /// <summary>Number of usable colour PNG textures (normal maps/other files are not counted).</summary>
    public int PngFiles { get; set; }

    /// <summary>Total bytes of the pack files (PNG + pack.json).</summary>
    public long Bytes { get; set; }

    /// <summary>Deterministic SHA-256 over the file list, per-file hashes and sizes.</summary>
    public string Sha256 { get; set; } = string.Empty;

    public DateTimeOffset ImportedAt { get; set; } = DateTimeOffset.UtcNow;

    /// <summary>
    /// Coverage diagnostics computed at import/push/re-push (pack-side facts plus the
    /// optional runtime schema-1 report). Additive and UI/diagnostics-only: the GameInfo
    /// texturePack block schema is unchanged.
    /// </summary>
    public TexturePackCoverageReport? Coverage { get; set; }
}
