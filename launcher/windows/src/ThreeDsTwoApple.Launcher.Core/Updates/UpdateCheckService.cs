using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>The 3ds2apple GitHub repository the launcher checks for self-updates.</summary>
public static class LauncherReleaseSource
{
    public const string Owner = "HFYKratos";

    public const string Repository = "3ds2apple";

    public const string ReleasesPageUrl = "https://github.com/HFYKratos/3ds2apple/releases";

    /// <summary>Public Releases API (no token required; anonymous rate limit is 60 requests/hour per IP).</summary>
    public const string DefaultReleasesApiUrl = "https://api.github.com/repos/HFYKratos/3ds2apple/releases?per_page=30";

    /// <summary>QA/test override for the whole releases URL (seven-state acceptance without touching GitHub).</summary>
    public const string ApiUrlEnvironmentVariable = "THREEDS2APPLE_UPDATE_API";

    /// <summary>When set to "1", update checks are disabled (offline builds/tests keep running normally).</summary>
    public const string DisableEnvironmentVariable = "THREEDS2APPLE_UPDATE_DISABLE";

    /// <summary>The releases API URL in effect for this launch (environment override wins).</summary>
    public static string ResolveApiUrl(string? overrideUrl = null)
    {
        if (!string.IsNullOrWhiteSpace(overrideUrl))
        {
            return overrideUrl.Trim();
        }
        var environment = Environment.GetEnvironmentVariable(ApiUrlEnvironmentVariable);
        return string.IsNullOrWhiteSpace(environment) ? DefaultReleasesApiUrl : environment.Trim();
    }

    public static bool IsDisabled()
    {
        var value = Environment.GetEnvironmentVariable(DisableEnvironmentVariable);
        return value is not null && (value == "1" || value.Equals("true", StringComparison.OrdinalIgnoreCase));
    }
}

/// <summary>Current launcher version as a comparable semantic version.</summary>
public static class LauncherVersion
{
    /// <summary>LauncherInfo.Version parsed as semver; unparseable builds compare as 0.0.0.</summary>
    public static SemanticVersion Current =>
        SemanticVersion.TryParse(LauncherInfo.Version, out var version) && version is not null
            ? version
            : new SemanticVersion(0, 0, 0);
}

/// <summary>
/// Fetches the public GitHub Releases list, applies the stable/prerelease channel and
/// the persisted skip/throttle policy, and picks the package asset for this host.
/// Every failure mode is returned as data: the launcher must keep starting offline.
/// </summary>
public sealed class UpdateCheckService
{
    private readonly IUpdateTransport _transport;
    private readonly UpdateSettingsStore _settings;
    private readonly Func<DateTimeOffset> _clock;
    private readonly string _platform;
    private readonly string _architecture;

    public UpdateCheckService(
        IUpdateTransport transport,
        UpdateSettingsStore settings,
        string? releasesApiUrl = null,
        Func<DateTimeOffset>? clock = null,
        string? platform = null,
        string? architecture = null)
    {
        _transport = transport;
        _settings = settings;
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
        ReleasesApiUrl = LauncherReleaseSource.ResolveApiUrl(releasesApiUrl);
        _platform = platform ?? ReleaseAssetSelector.CurrentPlatform;
        _architecture = architecture ?? ReleaseAssetSelector.CurrentArchitecture;
    }

    public string ReleasesApiUrl { get; }

    public string Platform => _platform;

    public string Architecture => _architecture;

    /// <summary>
    /// Run one check. Manual checks (<paramref name="force"/>) ignore the check interval;
    /// automatic checks return <see cref="UpdateCheckStatus.NotDue"/> instead of hitting
    /// the network when the last check is still fresh.
    /// </summary>
    public async Task<UpdateCheckResult> CheckAsync(
        SemanticVersion current,
        UpdateChannel channel,
        bool force,
        CancellationToken cancellationToken = default)
    {
        var now = _clock();
        if (LauncherReleaseSource.IsDisabled())
        {
            return new UpdateCheckResult(UpdateCheckStatus.Unavailable, current, channel, now,
                Failure: UpdateFailure.Disabled, Error: "update checks are disabled by " + LauncherReleaseSource.DisableEnvironmentVariable);
        }
        if (!force && !_settings.ShouldAutoCheck(now))
        {
            return new UpdateCheckResult(UpdateCheckStatus.NotDue, current, channel, now, Throttled: true);
        }
        UpdateTransportResponse response;
        try
        {
            response = await _transport.GetStringAsync(new Uri(ReleasesApiUrl, UriKind.Absolute), cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception exception) when (exception is IOException or InvalidOperationException or UriFormatException)
        {
            return Fail(current, channel, now, UpdateFailure.Offline, exception.Message, null);
        }
        if (response.Failure != UpdateFailure.None)
        {
            return Fail(current, channel, now, response.Failure, response.Error, response.StatusCode);
        }
        if (response.StatusCode is 403 or 429)
        {
            var remaining = response.Header("x-ratelimit-remaining");
            var rateLimited = response.StatusCode == 429 || remaining == "0";
            return Fail(current, channel, now,
                rateLimited ? UpdateFailure.RateLimited : UpdateFailure.HttpStatus,
                rateLimited
                    ? "GitHub API rate limit reached (HTTP " + response.StatusCode + "); the launcher keeps working and will retry later"
                    : "GitHub API answered HTTP " + response.StatusCode,
                response.StatusCode);
        }
        if (!response.Ok)
        {
            return Fail(current, channel, now, UpdateFailure.HttpStatus,
                "GitHub API answered HTTP " + response.StatusCode, response.StatusCode);
        }
        if (Json.TryParse(response.Body) is null)
        {
            return Fail(current, channel, now, UpdateFailure.InvalidResponse, "the releases response is not valid JSON", response.StatusCode);
        }
        IReadOnlyList<ReleaseInfo> releases;
        try
        {
            releases = GitHubReleaseParser.ParseReleases(response.Body);
        }
        catch (Exception exception) when (exception is JsonException or InvalidOperationException)
        {
            return Fail(current, channel, now, UpdateFailure.InvalidResponse, exception.Message, response.StatusCode);
        }
        var latest = ChooseLatest(releases, channel);
        var checkTime = _clock();
        if (latest is null)
        {
            RecordCheck(checkTime, null);
            return new UpdateCheckResult(UpdateCheckStatus.UpToDate, current, channel, checkTime,
                LatestVersion: current, HttpStatusCode: response.StatusCode);
        }
        if (latest.Version.CompareTo(current) <= 0)
        {
            RecordCheck(checkTime, null);
            return new UpdateCheckResult(UpdateCheckStatus.UpToDate, current, channel, checkTime,
                LatestVersion: latest.Version, Release: latest, HttpStatusCode: response.StatusCode);
        }
        var selection = ReleaseAssetSelector.Select(latest.Assets, _platform, _architecture);
        var skipped = _settings.Load().ParsedSkippedVersion is { } skippedVersion && skippedVersion.CompareTo(latest.Version) == 0;
        RecordCheck(checkTime, latest.Version);
        return new UpdateCheckResult(
            UpdateCheckStatus.UpdateAvailable,
            current,
            channel,
            checkTime,
            LatestVersion: latest.Version,
            Release: latest,
            Asset: selection.Asset,
            Failure: selection.Failure,
            Error: selection.Error,
            Throttled: false,
            Skipped: skipped,
            HttpStatusCode: response.StatusCode);
    }

    /// <summary>Highest matching release: draft releases are always ignored, stable skips pre-releases.</summary>
    public static ReleaseInfo? ChooseLatest(IReadOnlyList<ReleaseInfo> releases, UpdateChannel channel)
    {
        ReleaseInfo? latest = null;
        foreach (var release in releases)
        {
            if (release.IsDraft)
            {
                continue;
            }
            if (channel == UpdateChannel.Stable && release.IsPrerelease)
            {
                continue;
            }
            if (latest is null || release.Version.CompareTo(latest.Version) > 0)
            {
                latest = release;
            }
        }
        return latest;
    }

    /// <summary>True when the user asked to skip <paramref name="version"/> (manual check still offers it).</summary>
    public bool IsSkipped(SemanticVersion version) =>
        _settings.Load().ParsedSkippedVersion is { } skipped && skipped.CompareTo(version) == 0;

    private void RecordCheck(DateTimeOffset checkedAt, SemanticVersion? available)
    {
        _settings.Update(document =>
        {
            document.LastCheckAt = checkedAt;
            document.LastAvailableVersion = available?.ToString();
        });
    }

    private static UpdateCheckResult Fail(
        SemanticVersion current,
        UpdateChannel channel,
        DateTimeOffset checkedAt,
        UpdateFailure failure,
        string? error,
        int? httpStatus) =>
        new(UpdateCheckStatus.Unavailable, current, channel, checkedAt,
            Failure: failure, Error: error, HttpStatusCode: httpStatus);
}
