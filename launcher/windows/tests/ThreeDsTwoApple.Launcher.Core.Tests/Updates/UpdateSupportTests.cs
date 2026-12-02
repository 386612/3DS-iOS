using ThreeDsTwoApple.Launcher.Core.Updates;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests.Updates;

public sealed class SemanticVersionTests
{
    [Theory]
    [InlineData("0.4.0", 0, 4, 0, false)]
    [InlineData("v0.4.0", 0, 4, 0, false)]
    [InlineData("V0.4.1", 0, 4, 1, false)]
    [InlineData("0.4.1-rc.1", 0, 4, 1, true)]
    [InlineData("v0.4.1-beta2", 0, 4, 1, true)]
    [InlineData("1", 1, 0, 0, false)]
    [InlineData("1.2", 1, 2, 0, false)]
    [InlineData("0.4.1+build.7", 0, 4, 1, false)]
    public void ParsesValidVersions(string text, int major, int minor, int patch, bool preRelease)
    {
        Assert.True(SemanticVersion.TryParse(text, out var version), text);
        Assert.NotNull(version);
        Assert.Equal(major, version!.Major);
        Assert.Equal(minor, version.Minor);
        Assert.Equal(patch, version.Patch);
        Assert.Equal(preRelease, version.IsPreRelease);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("latest")]
    [InlineData("1.2.3.4")]
    [InlineData("v")]
    [InlineData("1.2.3-")]
    [InlineData("1.2.3-rc..1")]
    [InlineData("-1.2.3")]
    public void RejectsMalformedVersions(string? text)
    {
        Assert.False(SemanticVersion.TryParse(text, out var version));
        Assert.Null(version);
    }

    [Theory]
    [InlineData("0.4.0", "0.4.0", 0)]
    [InlineData("0.4.1", "0.4.0", 1)]
    [InlineData("0.4.0", "0.4.1", -1)]
    [InlineData("0.4.1", "0.4.1-rc.1", 1)]
    [InlineData("0.4.1-rc.1", "0.4.1-rc.2", -1)]
    [InlineData("0.4.1-rc.2", "0.4.1-rc.10", -1)]
    [InlineData("0.4.1-alpha", "0.4.1-alpha.1", -1)]
    [InlineData("0.4.1-alpha.1", "0.4.1-beta", -1)]
    [InlineData("1.0.0", "0.99.99", 1)]
    [InlineData("v0.4.1", "0.4.01", 0)]
    public void ComparesSemantically(string left, string right, int expected)
    {
        Assert.True(SemanticVersion.TryParse(left, out var leftVersion));
        Assert.True(SemanticVersion.TryParse(right, out var rightVersion));
        Assert.Equal(expected, leftVersion!.CompareTo(rightVersion));
        Assert.Equal(expected, Math.Sign(SemanticVersion.CompareTags(left, right)));
    }

    [Fact]
    public void FormatsBackToAReleaseVersion()
    {
        Assert.True(SemanticVersion.TryParse("v0.4.1-rc.1+build", out var version));
        Assert.Equal("0.4.1-rc.1+build", version!.ToString());
        Assert.Equal(version, new SemanticVersion(0, 4, 1, new[] { "rc", "1" }));
    }
}

public sealed class ReleaseAssetSelectorTests
{
    private static ReleaseAsset Asset(string name, string? digest = null) =>
        new(name, 1, new Uri("https://example.invalid/" + name), digest, "application/zip");

    [Fact]
    public void SelectsWindowsX64Zip()
    {
        var selection = ReleaseAssetSelector.Select(
            new[] { Asset("3ds2apple-0.4.1-windows-x64.zip"), Asset("3ds2apple-0.4.1-windows-x64.zip.sha256") },
            "windows", "x64");
        Assert.True(selection.Ok, selection.Error);
        Assert.Equal("3ds2apple-0.4.1-windows-x64.zip", selection.Asset!.Name);
    }

    [Fact]
    public void SelectsLinuxX86_64TarGz()
    {
        var selection = ReleaseAssetSelector.Select(
            new[] { Asset("3ds2apple-0.4.1-linux-x86_64.tar.gz") }, "linux", "x64");
        Assert.True(selection.Ok, selection.Error);
        Assert.Equal("3ds2apple-0.4.1-linux-x86_64.tar.gz", selection.Asset!.Name);
    }

    [Fact]
    public void SelectsMacUniversalZip()
    {
        var selection = ReleaseAssetSelector.Select(
            new[] { Asset("3ds2apple-0.4.1-macos-universal.zip") }, "macos", "arm64");
        Assert.True(selection.Ok, selection.Error);
        Assert.Equal("3ds2apple-0.4.1-macos-universal.zip", selection.Asset!.Name);
    }

    [Fact]
    public void NeverSelectsChecksumSidecars()
    {
        var selection = ReleaseAssetSelector.Select(
            new[] { Asset("3ds2apple-0.4.1-windows-x64.zip.sha256"), Asset("3ds2apple-0.4.1-windows-x64.zip") },
            "windows", "x64");
        Assert.True(selection.Ok);
        Assert.Equal("3ds2apple-0.4.1-windows-x64.zip", selection.Asset!.Name);
    }

    [Fact]
    public void ReportsMissingPlatformPackage()
    {
        var selection = ReleaseAssetSelector.Select(new[] { Asset("3ds2apple-0.4.1-macos-universal.zip") }, "windows", "x64");
        Assert.False(selection.Ok);
        Assert.Equal(UpdateFailure.NoAsset, selection.Failure);
        Assert.Null(selection.Asset);
    }

    [Fact]
    public void DoesNotMatchArm64PackageOnX64Host()
    {
        var selection = ReleaseAssetSelector.Select(
            new[] { Asset("3ds2apple-0.4.1-windows-arm64.zip") }, "windows", "x64");
        Assert.False(selection.Ok);
    }

    [Fact]
    public void X86TokenDoesNotMatchX86_64Package()
    {
        var selection = ReleaseAssetSelector.Select(
            new[] { Asset("3ds2apple-0.4.1-linux-x86_64.tar.gz") }, "linux", "x86");
        Assert.False(selection.Ok, "an x86 host must not install the x86_64 package");
    }

    [Fact]
    public void MapsProcessArchitecture()
    {
        Assert.Equal("x64", ReleaseAssetSelector.NormalizeArchitecture(System.Runtime.InteropServices.Architecture.X64));
        Assert.Equal("arm64", ReleaseAssetSelector.NormalizeArchitecture(System.Runtime.InteropServices.Architecture.Arm64));
    }
}

public sealed class UpdatePathsAndSettingsTests
{
    [Fact]
    public void LayoutIsUnderOneUpdateRoot()
    {
        var root = UpdatePaths.Root("/data/3ds2apple-data");
        Assert.Equal("/data/3ds2apple-data/launcher-updates", root);
        Assert.Equal("/data/3ds2apple-data/launcher-updates/settings.json", UpdatePaths.SettingsFile(root));
        var version = new SemanticVersion(0, 4, 1);
        Assert.Equal("/data/3ds2apple-data/launcher-updates/cache/0.4.1", UpdatePaths.PackageDirectory(root, version));
        Assert.Equal("/data/3ds2apple-data/launcher-updates/staging/0.4.1", UpdatePaths.StagingDirectory(root, version));
        Assert.Equal("/data/3ds2apple-data/launcher-updates/backup/0.4.0", UpdatePaths.BackupDirectory(root, new SemanticVersion(0, 4, 0)));
        Assert.EndsWith("/apply-plan.json", UpdatePaths.ApplyPlanFile(root), StringComparison.Ordinal);
        Assert.EndsWith("/apply-result.json", UpdatePaths.ApplyResultFile(root), StringComparison.Ordinal);
    }

    [Fact]
    public void SettingsRoundTripAndDefaults()
    {
        var files = new FakeUpdateFileSystem();
        var store = new UpdateSettingsStore(files, "/data/updates");
        var loaded = store.Load();
        Assert.Equal("stable", loaded.Channel);
        Assert.Null(loaded.SkippedVersion);
        Assert.False(files.FileExists("/data/updates/settings.json"));

        store.SetChannel(UpdateChannel.Prerelease);
        store.SkipVersion(new SemanticVersion(0, 4, 1));
        store.MarkStaged(new SemanticVersion(0, 4, 1), "/data/updates/cache/0.4.1/pkg.zip");
        var reloaded = new UpdateSettingsStore(files, "/data/updates").Load();
        Assert.Equal(UpdateChannel.Prerelease, reloaded.ParsedChannel);
        Assert.Equal("0.4.1", reloaded.SkippedVersion);
        Assert.Equal("0.4.1", reloaded.StagedVersion);
        Assert.Equal("/data/updates/cache/0.4.1/pkg.zip", reloaded.StagedPackagePath);

        store.ClearSkip();
        store.ClearStaged();
        var cleared = new UpdateSettingsStore(files, "/data/updates").Load();
        Assert.Null(cleared.SkippedVersion);
        Assert.Null(cleared.StagedVersion);
    }

    [Fact]
    public void CorruptSettingsFallBackToDefaults()
    {
        var files = new FakeUpdateFileSystem();
        files.SeedFile("/data/updates/settings.json", "{not json");
        var loaded = new UpdateSettingsStore(files, "/data/updates").Load();
        Assert.Equal("stable", loaded.Channel);
        Assert.Equal(24, loaded.CheckIntervalHours);
    }

    [Fact]
    public void AutomaticCheckHonoursTheInterval()
    {
        var files = new FakeUpdateFileSystem();
        var store = new UpdateSettingsStore(files, "/data/updates");
        var now = DateTimeOffset.Parse("2026-12-02T00:00:00Z", System.Globalization.CultureInfo.InvariantCulture);
        Assert.True(store.ShouldAutoCheck(now));
        store.Update(document => document.LastCheckAt = now);
        Assert.False(store.ShouldAutoCheck(now.AddHours(1)));
        Assert.True(store.ShouldAutoCheck(now.AddHours(25)));
        Assert.False(store.ShouldAutoCheck(now.AddHours(25), intervalHours: 0));
    }

    [Fact]
    public void ChannelParsingIsTolerant()
    {
        Assert.Equal(UpdateChannel.Prerelease, UpdateChannels.Parse("pre-release"));
        Assert.Equal(UpdateChannel.Prerelease, UpdateChannels.Parse("BETA"));
        Assert.Equal(UpdateChannel.Stable, UpdateChannels.Parse("stable"));
        Assert.Equal(UpdateChannel.Stable, UpdateChannels.Parse(null));
        Assert.Equal("prerelease", UpdateChannels.Key(UpdateChannel.Prerelease));
    }

    [Fact]
    public void ParsesSafeApplyResult()
    {
        var result = UpdateInstaller.ParseApplyResult("{\"action\":\"apply\",\"status\":\"applied\",\"version\":\"0.4.1\"}");
        Assert.NotNull(result);
        Assert.Equal("applied", result!.Status);
        Assert.True(result.Ok);
        Assert.Null(UpdateInstaller.ParseApplyResult("{\"status\":\"\"}"));
        Assert.Null(UpdateInstaller.ParseApplyResult("nope"));
    }

    [Fact]
    public void ArchiveEntryNormalizationRejectsTraversalAndAbsolutePaths()
    {
        Assert.Null(UpdateArchive.NormalizeEntryName("../escape"));
        Assert.Null(UpdateArchive.NormalizeEntryName("a/../../escape"));
        Assert.Null(UpdateArchive.NormalizeEntryName("/absolute/path"));
        Assert.Null(UpdateArchive.NormalizeEntryName("C:/windows/path"));
        Assert.Equal("dir/file.txt", UpdateArchive.NormalizeEntryName("./dir//file.txt"));
    }
}
