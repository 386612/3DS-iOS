using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>One downloadable file of a GitHub release.</summary>
public sealed record ReleaseAsset(
    string Name,
    long Size,
    Uri? DownloadUrl,
    string? DigestSha256,
    string? ContentType)
{
    public bool HasDownloadUrl => DownloadUrl is not null;
}

/// <summary>One GitHub release (only the fields the launcher needs).</summary>
public sealed record ReleaseInfo(
    string TagName,
    SemanticVersion Version,
    bool IsPrerelease,
    bool IsDraft,
    DateTimeOffset? PublishedAt,
    Uri? HtmlUrl,
    string? Body,
    IReadOnlyList<ReleaseAsset> Assets);

/// <summary>How a completed update check ended.</summary>
public enum UpdateCheckStatus
{
    /// <summary>The current launcher is the newest release on the selected channel.</summary>
    UpToDate = 0,

    /// <summary>A newer release exists (the matching asset may still be missing for this platform).</summary>
    UpdateAvailable = 1,

    /// <summary>The check could not complete; the launcher keeps running normally.</summary>
    Unavailable = 2,

    /// <summary>An automatic check was throttled; nothing was requested.</summary>
    NotDue = 3,
}

/// <summary>Machine-readable reason a check or download did not succeed.</summary>
public enum UpdateFailure
{
    None = 0,
    Offline = 1,
    Timeout = 2,
    RateLimited = 3,
    HttpStatus = 4,
    InvalidResponse = 5,
    NoAsset = 6,
    VerificationFailed = 7,
    IoError = 8,
    Disabled = 9,
}

/// <summary>Result of one version check; the UI/logs translate it, nothing here is localized.</summary>
public sealed record UpdateCheckResult(
    UpdateCheckStatus Status,
    SemanticVersion CurrentVersion,
    UpdateChannel Channel,
    DateTimeOffset CheckedAt,
    SemanticVersion? LatestVersion = null,
    ReleaseInfo? Release = null,
    ReleaseAsset? Asset = null,
    UpdateFailure Failure = UpdateFailure.None,
    string? Error = null,
    bool Throttled = false,
    bool Skipped = false,
    int? HttpStatusCode = null)
{
    public bool IsUpdateAvailable => Status == UpdateCheckStatus.UpdateAvailable && LatestVersion is not null;

    public bool HasAsset => IsUpdateAvailable && Asset is { HasDownloadUrl: true };

    /// <summary>Version being offered, or the current version when there is nothing newer.</summary>
    public SemanticVersion EffectiveLatest => LatestVersion ?? CurrentVersion;

    /// <summary>English one-line summary for logs, --check-updates and the self-test.</summary>
    public string Describe()
    {
        var latest = LatestVersion is null ? "unknown" : LatestVersion.ToString();
        return Status switch
        {
            UpdateCheckStatus.UpToDate => "up to date (" + CurrentVersion + "; latest " + latest + " on " + UpdateChannels.Describe(Channel) + " channel)",
            UpdateCheckStatus.UpdateAvailable => "update available: " + CurrentVersion + " -> " + latest + (Skipped ? " (skipped version)" : string.Empty)
                + (Asset is null ? " (no matching package for this platform)" : " (" + Asset.Name + ")"),
            UpdateCheckStatus.Unavailable => "check unavailable: " + Failure + (string.IsNullOrWhiteSpace(Error) ? string.Empty : " - " + Error),
            _ => "check not due yet",
        };
    }
}

/// <summary>Parses the GitHub Releases REST payload the launcher consumes.</summary>
public static class GitHubReleaseParser
{
    /// <summary>Parse a releases array; a malformed document returns an empty list (never throws).</summary>
    public static IReadOnlyList<ReleaseInfo> ParseReleases(string? json)
    {
        using var document = Json.TryParse(json);
        if (document is null || document.RootElement.ValueKind != JsonValueKind.Array)
        {
            return Array.Empty<ReleaseInfo>();
        }
        var releases = new List<ReleaseInfo>();
        foreach (var element in document.RootElement.EnumerateArray())
        {
            if (element.ValueKind != JsonValueKind.Object)
            {
                continue;
            }
            var tag = Json.String(element, "tag_name", "tagName");
            if (!SemanticVersion.TryParse(tag, out var version))
            {
                continue;
            }
            var assets = new List<ReleaseAsset>();
            foreach (var assetElement in Json.Array(element, "assets"))
            {
                var name = Json.String(assetElement, "name");
                if (string.IsNullOrWhiteSpace(name))
                {
                    continue;
                }
                var downloadUrl = Json.String(assetElement, "browser_download_url", "browserDownloadUrl");
                var digest = ParseDigest(Json.String(assetElement, "digest"));
                assets.Add(new ReleaseAsset(
                    name,
                    Json.Long(assetElement, "size") ?? 0,
                    Uri.TryCreate(downloadUrl, UriKind.Absolute, out var uri) ? uri : null,
                    digest,
                    Json.String(assetElement, "content_type", "contentType")));
            }
            releases.Add(new ReleaseInfo(
                tag!,
                version!,
                Json.Bool(element, "prerelease") ?? false,
                Json.Bool(element, "draft") ?? false,
                ParseDate(Json.String(element, "published_at", "publishedAt")),
                ParseUri(Json.String(element, "html_url", "htmlUrl")),
                Json.String(element, "body"),
                assets));
        }
        return releases;
    }

    /// <summary>Parse an asset digest ("sha256:abc..." / "abc...") into a lower-case hex SHA-256.</summary>
    public static string? ParseDigest(string? digest)
    {
        if (string.IsNullOrWhiteSpace(digest))
        {
            return null;
        }
        var value = digest.Trim();
        var colon = value.IndexOf(':');
        if (colon >= 0)
        {
            var algorithm = value[..colon].Trim();
            if (!algorithm.Equals("sha256", StringComparison.OrdinalIgnoreCase))
            {
                return null;
            }
            value = value[(colon + 1)..];
        }
        value = value.Trim().ToLowerInvariant();
        return value.Length == 64 && value.All(character => Uri.IsHexDigit(character)) ? value : null;
    }

    private static DateTimeOffset? ParseDate(string? text) =>
        DateTimeOffset.TryParse(text, System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.AssumeUniversal, out var value)
            ? value
            : null;

    private static Uri? ParseUri(string? text) =>
        Uri.TryCreate(text, UriKind.Absolute, out var value) ? value : null;
}
