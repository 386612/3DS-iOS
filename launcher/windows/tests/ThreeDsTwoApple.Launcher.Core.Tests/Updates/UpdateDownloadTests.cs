using System.Security.Cryptography;
using System.Text;
using ThreeDsTwoApple.Launcher.Core.Updates;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests.Updates;

public sealed class UpdateDownloadServiceTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.Parse("2026-12-02T10:00:00Z", System.Globalization.CultureInfo.InvariantCulture);
    private const string AssetUrl = "https://github.com/HFYKratos/3ds2apple/releases/download/v0.4.1/3ds2apple-0.4.1-windows-x64.zip";

    private static string Sha256(byte[] bytes) => Convert.ToHexStringLower(SHA256.HashData(bytes));

    private static UpdateCheckResult Check(
        byte[] payload,
        string? digest = null,
        long? size = null,
        string assetName = "3ds2apple-0.4.1-windows-x64.zip")
    {
        var asset = new ReleaseAsset(assetName, size ?? payload.Length, new Uri(AssetUrl), digest, "application/zip");
        var release = new ReleaseInfo("v0.4.1", new SemanticVersion(0, 4, 1), false, false, Now, new Uri("https://github.com/HFYKratos/3ds2apple/releases/tag/v0.4.1"), null, new[] { asset });
        return new UpdateCheckResult(UpdateCheckStatus.UpdateAvailable, new SemanticVersion(0, 4, 0), UpdateChannel.Stable, Now,
            LatestVersion: new SemanticVersion(0, 4, 1), Release: release, Asset: asset);
    }

    private static (FakeUpdateTransport Transport, byte[] Payload) Transport(byte[] payload)
    {
        var transport = new FakeUpdateTransport();
        transport.Assets[AssetUrl] = payload;
        return (transport, payload);
    }

    [Fact]
    public async Task DownloadsAndVerifiesAgainstApiDigest()
    {
        var payload = Encoding.UTF8.GetBytes("verified update package bytes");
        var (transport, _) = Transport(payload);
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var result = await service.DownloadAsync(Check(payload, Sha256(payload)), "/data/launcher-updates");
        Assert.True(result.Ok, result.Describe());
        Assert.False(result.Reused);
        Assert.NotNull(result.Metadata);
        Assert.True(result.Metadata!.DigestVerified);
        Assert.Equal(Sha256(payload), result.Metadata.Sha256);
        Assert.True(files.FileExists(result.PackagePath!));
        Assert.True(files.FileExists("/data/launcher-updates/cache/0.4.1/package.json"));
        Assert.DoesNotContain(files.Files.Keys, path => path.EndsWith(".part", StringComparison.Ordinal));
    }

    [Fact]
    public async Task RejectsSizeMismatchAndLeavesNothingUsable()
    {
        var payload = Encoding.UTF8.GetBytes("short");
        var (transport, _) = Transport(payload);
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var result = await service.DownloadAsync(Check(payload, size: payload.Length + 100), "/data/launcher-updates");
        Assert.False(result.Ok);
        Assert.Equal(UpdateFailure.VerificationFailed, result.Failure);
        Assert.Null(result.PackagePath);
        Assert.Empty(files.Files);
    }

    [Fact]
    public async Task RejectsDigestMismatch()
    {
        var payload = Encoding.UTF8.GetBytes("tampered payload");
        var (transport, _) = Transport(payload);
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var result = await service.DownloadAsync(Check(payload, new string('b', 64)), "/data/launcher-updates");
        Assert.False(result.Ok);
        Assert.Equal(UpdateFailure.VerificationFailed, result.Failure);
        Assert.Contains("SHA-256 mismatch", result.Error!, StringComparison.Ordinal);
        Assert.Empty(files.Files);
    }

    [Fact]
    public async Task ReportsTransportFailure()
    {
        var payload = Encoding.UTF8.GetBytes("x");
        var (transport, _) = Transport(payload);
        transport.DownloadFailure = UpdateFailure.Offline;
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var result = await service.DownloadAsync(Check(payload, Sha256(payload)), "/data/launcher-updates");
        Assert.False(result.Ok);
        Assert.Equal(UpdateFailure.Offline, result.Failure);
        Assert.Empty(files.Files);
    }

    [Fact]
    public async Task ReusesCachedPackageAfterRehashing()
    {
        var payload = Encoding.UTF8.GetBytes("cached package");
        var (transport, _) = Transport(payload);
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var first = await service.DownloadAsync(Check(payload, Sha256(payload)), "/data/launcher-updates");
        Assert.True(first.Ok);

        var offline = new FakeUpdateTransport { DownloadFailure = UpdateFailure.Offline };
        var second = await new UpdateDownloadService(offline, files, () => Now)
            .DownloadAsync(Check(payload, Sha256(payload)), "/data/launcher-updates");
        Assert.True(second.Ok);
        Assert.True(second.Reused);
        Assert.Empty(offline.RequestedUrls);
        Assert.Equal(first.PackagePath, second.PackagePath);
    }

    [Fact]
    public async Task RedownloadsWhenTheCachedFileWasCorrupted()
    {
        var payload = Encoding.UTF8.GetBytes("original package");
        var (transport, _) = Transport(payload);
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var first = await service.DownloadAsync(Check(payload, Sha256(payload)), "/data/launcher-updates");
        Assert.True(first.Ok);
        files.SeedFile(first.PackagePath!, "corrupted after download");

        var (secondTransport, _) = Transport(payload);
        var second = await new UpdateDownloadService(secondTransport, files, () => Now)
            .DownloadAsync(Check(payload, Sha256(payload)), "/data/launcher-updates");
        Assert.True(second.Ok);
        Assert.False(second.Reused);
        Assert.Single(secondTransport.RequestedUrls);
    }

    [Fact]
    public async Task RecordsComputedShaWhenTheApiHasNoDigest()
    {
        var payload = Encoding.UTF8.GetBytes("no digest in api fixture");
        var (transport, _) = Transport(payload);
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var result = await service.DownloadAsync(Check(payload), "/data/launcher-updates");
        Assert.True(result.Ok);
        Assert.False(result.Metadata!.DigestVerified);
        Assert.Equal(Sha256(payload), result.Metadata.Sha256);
    }

    [Fact]
    public async Task FailsWhenTheDownloadIsTruncated()
    {
        var payload = Encoding.UTF8.GetBytes("full payload expected");
        var (transport, _) = Transport(payload);
        transport.Assets[AssetUrl] = payload.Take(4).ToArray();
        var files = new FakeUpdateFileSystem();
        var service = new UpdateDownloadService(transport, files, () => Now);
        var result = await service.DownloadAsync(Check(payload, Sha256(payload)), "/data/launcher-updates");
        Assert.False(result.Ok);
        Assert.Equal(UpdateFailure.VerificationFailed, result.Failure);
        Assert.Empty(files.Files);
    }

    [Theory]
    [InlineData("3ds2apple-0.4.1-windows-x64.zip", "3ds2apple-0.4.1-windows-x64.zip")]
    [InlineData("../../evil.zip", "evil.zip")]
    [InlineData("C:\\temp\\evil.zip", "evil.zip")]
    [InlineData("", "update-package")]
    public void SanitizesAssetFileNames(string input, string expected)
    {
        Assert.Equal(expected, UpdateDownloadService.SanitizeFileName(input));
    }
}
