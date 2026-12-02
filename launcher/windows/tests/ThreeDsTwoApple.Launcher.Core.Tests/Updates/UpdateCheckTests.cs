using ThreeDsTwoApple.Launcher.Core.Updates;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests.Updates;

/// <summary>Builders for GitHub Releases API fixtures (no network, no real release data).</summary>
internal static class ReleaseFixture
{
    public const string WindowsAssetName = "3ds2apple-0.4.1-windows-x64.zip";
    public const string LinuxAssetName = "3ds2apple-0.4.1-linux-x86_64.tar.gz";
    public const string MacAssetName = "3ds2apple-0.4.1-macos-universal.zip";

    public static string Release(
        string tag,
        bool preRelease = false,
        bool draft = false,
        string[]? assets = null,
        string? digest = null,
        long size = 1000,
        string? publishedAt = "2026-12-02T00:00:00Z")
    {
        var assetJson = string.Join(",", (assets ?? new[] { WindowsAssetName }).Select(name =>
            "{\"name\":\"" + name + "\",\"size\":" + size
            + ",\"digest\":" + (digest is null ? "null" : "\"" + digest + "\"")
            + ",\"browser_download_url\":\"https://github.com/HFYKratos/3ds2apple/releases/download/" + tag + "/" + name + "\""
            + ",\"content_type\":\"application/octet-stream\"}"));
        return "{\"tag_name\":\"" + tag + "\",\"draft\":" + (draft ? "true" : "false")
               + ",\"prerelease\":" + (preRelease ? "true" : "false")
               + ",\"published_at\":\"" + (publishedAt ?? "") + "\""
               + ",\"html_url\":\"https://github.com/HFYKratos/3ds2apple/releases/tag/" + tag + "\""
               + ",\"body\":\"release notes\",\"assets\":[" + assetJson + "]}";
    }

    public static string Releases(params string[] releases) => "[" + string.Join(",", releases) + "]";

    public static string WithDigest(string tag, string sha256, params string[] assets) =>
        Release(tag, assets: assets, digest: "sha256:" + sha256);

    public static string Sha256Of(string text) =>
        Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(text)));
}

public sealed class UpdateCheckServiceTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.Parse("2026-12-02T10:00:00Z", System.Globalization.CultureInfo.InvariantCulture);

    private static (UpdateCheckService Service, FakeUpdateTransport Transport, UpdateSettingsStore Settings, FakeUpdateFileSystem Files) Create(
        string json,
        UpdateChannel channel = UpdateChannel.Stable,
        string platform = "windows",
        string architecture = "x64",
        int statusCode = 200,
        UpdateFailure failure = UpdateFailure.None,
        Dictionary<string, string>? headers = null)
    {
        var files = new FakeUpdateFileSystem();
        var settings = new UpdateSettingsStore(files, "/data/launcher-updates", () => Now);
        var transport = new FakeUpdateTransport
        {
            JsonResponse = json,
            JsonStatusCode = statusCode,
            JsonFailure = failure,
        };
        if (headers is not null)
        {
            foreach (var header in headers)
            {
                transport.JsonHeaders[header.Key] = header.Value;
            }
        }
        var service = new UpdateCheckService(transport, settings, "https://api.example.invalid/repos/x/releases", () => Now, platform, architecture);
        _ = channel;
        return (service, transport, settings, files);
    }

    [Fact]
    public async Task ReportsUpToDateWhenCurrentIsLatest()
    {
        var (service, transport, _, _) = Create(ReleaseFixture.Releases(ReleaseFixture.Release("v0.4.0")));
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.UpToDate, result.Status);
        Assert.Equal("0.4.0", result.LatestVersion!.ToString());
        Assert.Contains("up to date", result.Describe(), StringComparison.Ordinal);
        Assert.Single(transport.RequestedUrls);
        Assert.Contains("api.example.invalid", transport.RequestedUrls[0], StringComparison.Ordinal);
    }

    [Fact]
    public async Task ReportsUpdateAvailableWithSelectedAsset()
    {
        var (service, _, settings, _) = Create(ReleaseFixture.Releases(ReleaseFixture.Release("v0.4.1")));
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.UpdateAvailable, result.Status);
        Assert.True(result.IsUpdateAvailable);
        Assert.True(result.HasAsset);
        Assert.Equal("0.4.1", result.LatestVersion!.ToString());
        Assert.Equal(ReleaseFixture.WindowsAssetName, result.Asset!.Name);
        Assert.False(result.Skipped);
        var saved = settings.Load();
        Assert.Equal(Now, saved.LastCheckAt);
        Assert.Equal("0.4.1", saved.LastAvailableVersion);
    }

    [Fact]
    public async Task ReportsOfflineWithoutThrowing()
    {
        var (service, _, _, _) = Create("", failure: UpdateFailure.Offline);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.Unavailable, result.Status);
        Assert.Equal(UpdateFailure.Offline, result.Failure);
        Assert.False(result.IsUpdateAvailable);
    }

    [Fact]
    public async Task ReportsRateLimitFromGithubHeaders()
    {
        var (service, _, _, _) = Create(
            "{\"message\":\"API rate limit exceeded\"}",
            statusCode: 403,
            headers: new Dictionary<string, string> { ["x-ratelimit-remaining"] = "0" });
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.Unavailable, result.Status);
        Assert.Equal(UpdateFailure.RateLimited, result.Failure);
        Assert.Equal(403, result.HttpStatusCode);
        Assert.Contains("rate limit", result.Describe(), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task ReportsHttpFailureWithoutThrowing()
    {
        var (service, _, _, _) = Create("server exploded", statusCode: 500);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.Unavailable, result.Status);
        Assert.Equal(UpdateFailure.HttpStatus, result.Failure);
        Assert.Equal(500, result.HttpStatusCode);
    }

    [Fact]
    public async Task ReportsInvalidJsonWithoutThrowing()
    {
        var (service, _, _, _) = Create("<html>not json</html>");
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.Unavailable, result.Status);
        Assert.Equal(UpdateFailure.InvalidResponse, result.Failure);
    }

    [Fact]
    public async Task StableChannelIgnoresPreReleases()
    {
        var json = ReleaseFixture.Releases(
            ReleaseFixture.Release("v0.4.1-rc.1", preRelease: true),
            ReleaseFixture.Release("v0.4.0"));
        var (service, _, _, _) = Create(json);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.UpToDate, result.Status);
        Assert.Equal("0.4.0", result.LatestVersion!.ToString());
    }

    [Fact]
    public async Task PrereleaseChannelOffersPreReleaseForStableCurrent()
    {
        var json = ReleaseFixture.Releases(
            ReleaseFixture.Release("v0.4.1-rc.1", preRelease: true),
            ReleaseFixture.Release("v0.4.0"));
        var (service, _, _, _) = Create(json);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Prerelease, force: true);
        Assert.Equal(UpdateCheckStatus.UpdateAvailable, result.Status);
        Assert.Equal("0.4.1-rc.1", result.LatestVersion!.ToString());
        Assert.True(result.Release!.IsPrerelease);
    }

    [Fact]
    public async Task PrereleaseChannelPrefersTheHigherFinalRelease()
    {
        var json = ReleaseFixture.Releases(
            ReleaseFixture.Release("v0.4.1-rc.2", preRelease: true),
            ReleaseFixture.Release("v0.4.1"));
        var (service, _, _, _) = Create(json);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Prerelease, force: true);
        Assert.Equal("0.4.1", result.LatestVersion!.ToString());
        Assert.False(result.Release!.IsPrerelease);
    }

    [Fact]
    public async Task SkipsDraftReleases()
    {
        var json = ReleaseFixture.Releases(
            ReleaseFixture.Release("v0.5.0", draft: true),
            ReleaseFixture.Release("v0.4.0"));
        var (service, _, _, _) = Create(json);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Prerelease, force: true);
        Assert.Equal(UpdateCheckStatus.UpToDate, result.Status);
    }

    [Fact]
    public async Task MarksSkippedVersionAndClearsIt()
    {
        var (service, _, settings, _) = Create(ReleaseFixture.Releases(ReleaseFixture.Release("v0.4.1")));
        settings.SkipVersion(new SemanticVersion(0, 4, 1));
        var first = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.True(first.Skipped);
        Assert.True(service.IsSkipped(new SemanticVersion(0, 4, 1)));
        settings.ClearSkip();
        var second = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.False(second.Skipped);
    }

    [Fact]
    public async Task ThrottlesAutomaticChecksButNotManualOnes()
    {
        var (service, transport, settings, _) = Create(ReleaseFixture.Releases(ReleaseFixture.Release("v0.4.1")));
        settings.Update(document => document.LastCheckAt = Now.AddMinutes(-5));
        var throttled = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: false);
        Assert.Equal(UpdateCheckStatus.NotDue, throttled.Status);
        Assert.True(throttled.Throttled);
        Assert.Empty(transport.RequestedUrls);
        var manual = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.UpdateAvailable, manual.Status);
        Assert.Single(transport.RequestedUrls);
    }

    [Fact]
    public async Task ReportsAvailableButNoAssetForOtherPlatform()
    {
        var json = ReleaseFixture.Releases(ReleaseFixture.Release("v0.4.1", assets: new[] { ReleaseFixture.MacAssetName }));
        var (service, _, _, _) = Create(json);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(UpdateCheckStatus.UpdateAvailable, result.Status);
        Assert.False(result.HasAsset);
        Assert.Equal(UpdateFailure.NoAsset, result.Failure);
        Assert.Contains("macos-universal", string.Join(",", result.Release!.Assets.Select(asset => asset.Name)), StringComparison.Ordinal);
    }

    [Fact]
    public async Task ParsesAssetDigestAndSize()
    {
        var sha = new string('a', 64);
        var json = ReleaseFixture.Releases(ReleaseFixture.WithDigest("v0.4.1", sha, ReleaseFixture.WindowsAssetName));
        var (service, _, _, _) = Create(json);
        var result = await service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true);
        Assert.Equal(sha, result.Asset!.DigestSha256);
        Assert.Equal(1000, result.Asset.Size);
        Assert.NotNull(result.Asset.DownloadUrl);
    }

    [Fact]
    public void EnvironmentOverrideChangesTheApiUrl()
    {
        var previous = Environment.GetEnvironmentVariable(LauncherReleaseSource.ApiUrlEnvironmentVariable);
        try
        {
            Environment.SetEnvironmentVariable(LauncherReleaseSource.ApiUrlEnvironmentVariable, "http://127.0.0.1:9/releases");
            var service = new UpdateCheckService(
                new FakeUpdateTransport(),
                new UpdateSettingsStore(new FakeUpdateFileSystem(), "/data"),
                clock: () => Now,
                platform: "windows",
                architecture: "x64");
            Assert.Equal("http://127.0.0.1:9/releases", service.ReleasesApiUrl);
        }
        finally
        {
            Environment.SetEnvironmentVariable(LauncherReleaseSource.ApiUrlEnvironmentVariable, previous);
        }
    }
}
