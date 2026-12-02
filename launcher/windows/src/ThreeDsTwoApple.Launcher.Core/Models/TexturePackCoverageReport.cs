namespace ThreeDsTwoApple.Launcher.Core.Models;

/// <summary>
/// Texture pack coverage diagnostics for one game. Two sources are combined:
/// the pack-side analysis the launcher computes when a pack is imported/pushed
/// (pictures, duplicates, other formats, oversized names, flip mode, pack.json
/// mapping consistency) and the runtime schema-1 report the pinned Zakuro GPU
/// runtime writes with <c>ZAKURO_TEXTURE_COVERAGE</c> (lookup/match/miss counts
/// and the miss reasons). The field vocabulary follows
/// ios/zakuro-ios/docs/texture-coverage.md.
/// </summary>
public sealed class TexturePackCoverageReport
{
    public int Schema { get; set; } = 1;

    /// <summary>Pack folder the report is about (workspace path or runtime report path).</summary>
    public string PackPath { get; set; } = string.Empty;

    /// <summary>Distinct usable pictures in the pack.</summary>
    public int Pictures { get; set; }

    public int DuplicateFiles { get; set; }

    public int OtherFormatFiles { get; set; }

    public int OversizePictures { get; set; }

    public int FlippedPictures { get; set; }

    /// <summary>pack.json texture mappings that point at a file missing from the pack.</summary>
    public int MissingMappedFiles { get; set; }

    /// <summary>True when the pack has a pack.json manifest.</summary>
    public bool HasPackJson { get; set; }

    /// <summary>True when the runtime numbers below came from a schema-1 runtime report.</summary>
    public bool Runtime { get; set; }

    public int Lookups { get; set; }

    public int Matched { get; set; }

    public int Missed { get; set; }

    public int MissedShape { get; set; }

    public int MissedFormat { get; set; }

    public int MissedHdA4FontAtlas { get; set; }

    public int MissedTooBig { get; set; }

    public int MissedNoPicture { get; set; }

    public int RequestedPictures { get; set; }

    public int UsedPictures { get; set; }

    public int SkippedHdA4FontAtlas { get; set; }

    /// <summary>healthy / warning / error (see <see cref="TexturePackCoverageHealth"/>).</summary>
    public string Health { get; set; } = TexturePackCoverageHealth.Healthy;

    /// <summary>Stable machine-readable findings: duplicate-hash, other-format, oversize, mapping-missing, no-pack-json, runtime-error, miss-*.</summary>
    public List<string> Issues { get; set; } = new();

    public DateTimeOffset AnalyzedAt { get; set; } = DateTimeOffset.UtcNow;

    /// <summary>Percentage of runtime lookups a pack picture replaced (0 when no runtime data).</summary>
    public double CoveragePercent => Lookups <= 0 ? 0 : Math.Round(Matched * 100.0 / Lookups, 1);

    /// <summary>Percentage of pack pictures the runtime requested (pack-side mapping coverage).</summary>
    public double MappingCoveragePercent => RequestedPictures <= 0 ? 0 : Math.Round(UsedPictures * 100.0 / RequestedPictures, 1);

    public int MissedReasonCount => MissedShape + MissedFormat + MissedHdA4FontAtlas + MissedTooBig + MissedNoPicture;
}

/// <summary>Stable coverage health values shared by the UI, tests and evidence scripts.</summary>
public static class TexturePackCoverageHealth
{
    public const string Healthy = "healthy";
    public const string Warning = "warning";
    public const string Error = "error";
}
