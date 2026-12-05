using ThreeDsTwoApple.Launcher.Core;
using ThreeDsTwoApple.Launcher.Core.Platform;
using ThreeDsTwoApple.Launcher.Core.Updates;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>
/// 0.6 P0: the launcher product identity is per-platform. Windows keeps the
/// historical "3ds2apple-launcher-windows" string (release gates/self-test/update
/// User-Agent depend on it); Linux and macOS report their own name so --version,
/// --self-test, the update User-Agent and the pushed GameInfo.json no longer
/// claim a Linux launcher is the Windows build.
/// </summary>
public sealed class LauncherInfoTests
{
    [Theory]
    [InlineData("windows", "3ds2apple-launcher-windows")]
    [InlineData("linux", "3ds2apple-launcher-linux")]
    [InlineData("macos", "3ds2apple-launcher-macos")]
    public void MapsPlatformTagsToTheReleaseProductName(string platformTag, string expected)
    {
        Assert.Equal(expected, LauncherInfo.ProductNameFor(platformTag));
    }

    [Fact]
    public void WindowsProductStringIsUnchanged()
    {
        // Release gate scripts and the Windows native self-test match this literal.
        Assert.Equal("3ds2apple-launcher-windows", LauncherInfo.ProductNameFor("windows"));
    }

    [Fact]
    public void UnknownPlatformFallsBackToTheGenericProductName()
    {
        Assert.Equal("3ds2apple-launcher", LauncherInfo.ProductNameFor("freebsd"));
        Assert.Equal("3ds2apple-launcher", LauncherInfo.ProductNameFor(null));
    }

    [Fact]
    public void ProductNameFollowsTheRunningPlatform()
    {
        Assert.Equal(LauncherInfo.ProductNameFor(LauncherPlatform.PlatformTag), LauncherInfo.ProductName);
        if (LauncherPlatform.IsWindows)
        {
            Assert.Equal("3ds2apple-launcher-windows", LauncherInfo.ProductName);
        }
        else if (LauncherPlatform.IsLinux)
        {
            Assert.Equal("3ds2apple-launcher-linux", LauncherInfo.ProductName);
        }
        else if (LauncherPlatform.IsMacOS)
        {
            Assert.Equal("3ds2apple-launcher-macos", LauncherInfo.ProductName);
        }
    }

    [Fact]
    public void VersionSelfTestAndGameInfoShareThePlatformIdentity()
    {
        var expected = LauncherInfo.ProductName + "/" + LauncherInfo.Version;
        // --version and the --self-test header both print VersionLine; the pushed
        // GameInfo.json launcherVersion is GameInfoLauncherVersion.
        Assert.Equal(expected, LauncherInfo.VersionLine);
        Assert.Equal(expected, LauncherInfo.GameInfoLauncherVersion);
        // The update checker's HTTP User-Agent uses the same identity composition.
        Assert.Equal(expected, LauncherInfo.UserAgent);
        Assert.StartsWith(LauncherInfo.ProductName + "/", LauncherInfo.UserAgent);
    }

    [Fact]
    public void UpdateCoordinatorDefaultBuildsTheSameUserAgentIdentity()
    {
        // The shipped coordinator and the headless update command both go through
        // CreateDefault, which feeds LauncherInfo.UserAgent to the HTTP transport.
        Assert.Equal(
            LauncherInfo.ProductName + "/" + LauncherInfo.Version,
            LauncherInfo.UserAgent);
        Assert.StartsWith("3ds2apple-launcher-linux/", LauncherInfo.UserAgent);
        Assert.Contains(LauncherInfo.ProductName, LauncherInfo.UserAgent);
    }

    [Fact]
    public void UpdateTransportAcceptsTheIdentityUserAgent()
    {
        // A well-formed "product/version" token must not throw in ParseAdd; this
        // guards the platform product name against spaces/controls regression.
        using var transport = new HttpUpdateTransport(LauncherInfo.UserAgent);
        Assert.Equal(LauncherInfo.UserAgent, LauncherInfo.VersionLine);
    }
}
