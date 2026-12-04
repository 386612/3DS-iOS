using ThreeDsTwoApple.Launcher.Core.Distribution;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>Cross-platform clean-folder payload classification (task-152).</summary>
public sealed class LauncherCleanGateTests
{
    [Theory]
    [InlineData("Bin/3ds2apple-pack.exe")]
    [InlineData("Bin/devpush.exe")]
    [InlineData("ThirdParty/Impactor/plumesign-windows-x86_64.exe")]
    [InlineData("ThirdParty/Impactor/Impactor-windows-x86_64-portable.exe")]
    public void DetectsAWindowsPayload(string marker)
    {
        using var temp = new TempDir();
        var path = Path.Combine(temp.Path, marker.Replace('/', Path.DirectorySeparatorChar));
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, Array.Empty<byte>());

        Assert.True(DistributionLayout.HasWindowsPayload(temp.Path));
    }

    [Fact]
    public void LinuxReleasePayloadIsNotAWindowsPayload()
    {
        using var temp = new TempDir();
        var bin = Path.Combine(temp.Path, "Bin");
        var impactor = Path.Combine(temp.Path, "ThirdParty", "Impactor");
        var shell = Path.Combine(temp.Path, "Shell");
        Directory.CreateDirectory(bin);
        Directory.CreateDirectory(impactor);
        Directory.CreateDirectory(shell);
        File.WriteAllBytes(Path.Combine(bin, "3ds2apple-pack"), Array.Empty<byte>());
        File.WriteAllBytes(Path.Combine(bin, "devpush"), Array.Empty<byte>());
        File.WriteAllBytes(Path.Combine(impactor, "plumesign-linux-x86_64"), Array.Empty<byte>());
        File.WriteAllText(Path.Combine(shell, "manifest.json"), "{}");

        Assert.False(DistributionLayout.HasWindowsPayload(temp.Path));
    }

    [Fact]
    public void EmptyOrMissingRootIsNotAWindowsPayload()
    {
        using var temp = new TempDir();
        Assert.False(DistributionLayout.HasWindowsPayload(temp.Path));
        Assert.False(DistributionLayout.HasWindowsPayload(Path.Combine(temp.Path, "missing")));
        Assert.False(DistributionLayout.HasWindowsPayload(null));
    }
}