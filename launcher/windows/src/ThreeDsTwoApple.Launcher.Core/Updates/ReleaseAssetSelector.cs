using System.Runtime.InteropServices;
using ThreeDsTwoApple.Launcher.Core.Platform;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>The release asset chosen for this platform/architecture, or why none matched.</summary>
public sealed record UpdateAssetSelection(ReleaseAsset? Asset, UpdateFailure Failure, string? Error)
{
    public bool Ok => Asset is not null && Failure == UpdateFailure.None;
}

/// <summary>
/// Picks the launcher package of a release for the current OS/CPU. Release assets are
/// published as <c>3ds2apple-&lt;ver&gt;-windows-x64.zip</c>,
/// <c>3ds2apple-&lt;ver&gt;-macos-universal.zip</c> and
/// <c>3ds2apple-&lt;ver&gt;-linux-x86_64.tar.gz</c> (CONTRIBUTING.md#release-policy);
/// old releases use the same platform/arch tokens, so the match is token based and
/// tolerant of the version prefix. Checksum/signature sidecars are never selected.
/// </summary>
public static class ReleaseAssetSelector
{
    public const string WindowsToken = "windows";
    public const string LinuxToken = "linux";
    public const string MacOsToken = "macos";
    public const string UniversalToken = "universal";

    private static readonly string[] SidecarSuffixes =
    {
        ".sha256", ".sha512", ".sha1", ".md5", ".sig", ".asc", ".minisig", ".txt", ".json", ".sbom", ".spdx",
    };

    /// <summary>Current platform tag from <see cref="LauncherPlatform.PlatformTag"/>.</summary>
    public static string CurrentPlatform => LauncherPlatform.PlatformTag;

    /// <summary>Normalized host architecture token: x64, arm64 or unknown.</summary>
    public static string CurrentArchitecture => NormalizeArchitecture(RuntimeInformation.ProcessArchitecture);

    public static string NormalizeArchitecture(Architecture architecture) => architecture switch
    {
        Architecture.X64 => "x64",
        Architecture.Arm64 => "arm64",
        Architecture.X86 => "x86",
        Architecture.Arm => "arm",
        _ => "unknown",
    };

    /// <summary>All architecture spellings an asset may use for <paramref name="architecture"/>.</summary>
    private static IReadOnlyList<string> ArchitectureTokens(string architecture) => architecture switch
    {
        "x64" => new[] { "x64", "x86_64", "x86-64", "amd64" },
        "arm64" => new[] { "arm64", "aarch64" },
        "x86" => new[] { "x86", "i386", "i686", "win32" },
        _ => Array.Empty<string>(),
    };

    /// <summary>Required archive suffix for the platform (macOS/Windows zip, Linux tar.gz).</summary>
    public static string ExpectedArchiveSuffix(string platform) => platform switch
    {
        LinuxToken => ".tar.gz",
        _ => ".zip",
    };

    /// <summary>True when the asset file name is a checksum/signature sidecar.</summary>
    public static bool IsSidecar(string name)
    {
        var normalized = name.Trim().ToLowerInvariant();
        return SidecarSuffixes.Any(suffix => normalized.EndsWith(suffix, StringComparison.Ordinal));
    }

    /// <summary>
    /// Select the best asset for the platform/architecture. A platform token is mandatory;
    /// the archive suffix is mandatory; an architecture token is required when the asset
    /// name carries one, and preferred when several candidates exist. When the platform has
    /// no architecture-specific package (macOS universal) that is accepted.
    /// </summary>
    public static UpdateAssetSelection Select(IReadOnlyList<ReleaseAsset> assets, string platform, string architecture)
    {
        var platformToken = platform.Trim().ToLowerInvariant();
        if (platformToken is not (WindowsToken or LinuxToken or MacOsToken))
        {
            return new UpdateAssetSelection(null, UpdateFailure.NoAsset, "unsupported platform: " + platform);
        }
        var suffix = ExpectedArchiveSuffix(platformToken);
        var archTokens = ArchitectureTokens(architecture.ToLowerInvariant());
        ReleaseAsset? best = null;
        var bestScore = int.MinValue;
        var sawPlatform = false;
        foreach (var asset in assets.OrderBy(asset => asset.Name, StringComparer.Ordinal))
        {
            if (asset.DownloadUrl is null || IsSidecar(asset.Name))
            {
                continue;
            }
            var name = asset.Name.ToLowerInvariant();
            if (!name.Contains(platformToken, StringComparison.Ordinal))
            {
                continue;
            }
            sawPlatform = true;
            if (!name.EndsWith(suffix, StringComparison.Ordinal))
            {
                continue;
            }
            var hasArchToken = archTokens.Any(token => ContainsToken(name, token))
                               || ArchitectureTokens("x64").Concat(ArchitectureTokens("arm64")).Any(token => ContainsToken(name, token));
            var archMatches = archTokens.Any(token => ContainsToken(name, token));
            if (hasArchToken && !archMatches && !name.Contains(UniversalToken, StringComparison.Ordinal))
            {
                continue;
            }
            var score = 3;
            if (archMatches)
            {
                score += 2;
            }
            if (name.Contains(UniversalToken, StringComparison.Ordinal))
            {
                score += 1;
            }
            if (score > bestScore)
            {
                best = asset;
                bestScore = score;
            }
        }
        if (best is not null)
        {
            return new UpdateAssetSelection(best, UpdateFailure.None, null);
        }
        return new UpdateAssetSelection(
            null,
            UpdateFailure.NoAsset,
            sawPlatform
                ? "no " + suffix + " package for " + platform + "/" + architecture + " in this release"
                : "no " + platform + " package in this release");
    }

    /// <summary>Token match that does not confuse x64 with x86 or x86_64 (checked longest-first).</summary>
    private static bool ContainsToken(string name, string token)
    {
        var index = 0;
        while ((index = name.IndexOf(token, index, StringComparison.Ordinal)) >= 0)
        {
            var before = index == 0 ? ' ' : name[index - 1];
            var afterIndex = index + token.Length;
            var after = afterIndex >= name.Length ? ' ' : name[afterIndex];
            var boundaryBefore = !char.IsAsciiLetterOrDigit(before);
            var boundaryAfter = !char.IsAsciiLetterOrDigit(after);
            // "x86" must not match inside "x86_64" / "x86-64" (the 64-bit package).
            var wideArchitecture = token == "x86"
                                   && after == '_'
                                   && afterIndex + 2 < name.Length
                                   && name.Substring(afterIndex + 1, 2) == "64";
            var wideArchitectureDash = token == "x86"
                                       && after == '-'
                                       && afterIndex + 2 < name.Length
                                       && name.Substring(afterIndex + 1, 2) == "64";
            if (boundaryBefore && boundaryAfter && !wideArchitecture && !wideArchitectureDash)
            {
                return true;
            }
            index += token.Length;
        }
        return false;
    }
}
