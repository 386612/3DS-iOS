using System.IO.Compression;
using ThreeDsTwoApple.Launcher.Core.LauncherAssets;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>0.5.2 launcher skin/font imports: validation, inbox storage and push paths.</summary>
public sealed class LauncherAssetTests
{
    [Fact]
    public void ImportsAReadableSkinZipIntoThePendingInbox()
    {
        using var temp = new TempDir();
        var source = WriteSkin(temp.Path, "Example.deltaskin");

        var pending = LauncherAssetService.ImportSkin(temp.Path, source, overwrite: false);

        Assert.Equal("Example.deltaskin", pending.FileName);
        Assert.True(File.Exists(pending.FilePath));
        Assert.EndsWith(Path.Combine("skin-imports", "Example.deltaskin"), pending.FilePath);
        Assert.Equal(Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(source))), pending.Sha256);
        Assert.Single(LauncherAssetService.FindPendingSkins(temp.Path));
        Assert.Equal("Documents/Skin Imports/Example.deltaskin", LauncherAssetService.RemoteSkinPath(pending.FileName));

        Assert.Equal(1, LauncherAssetService.RemovePendingSkins(temp.Path));
        Assert.Empty(LauncherAssetService.FindPendingSkins(temp.Path));
    }

    [Theory]
    [InlineData("Example.skin", "skin_extension_invalid")]
    [InlineData("Example.manicskin", "skin_zip_invalid")]
    public void RejectsBadSkinFiles(string fileName, string expectedCode)
    {
        using var temp = new TempDir();
        var source = Path.Combine(temp.Path, fileName);
        File.WriteAllText(source, "not a zip");

        var error = Assert.Throws<LauncherAssetException>(() => LauncherAssetService.ValidateSkin(source));
        Assert.Equal(expectedCode, error.Code);
    }

    [Fact]
    public void RejectsASkinLargerThan100MiB()
    {
        using var temp = new TempDir();
        var source = Path.Combine(temp.Path, "Huge.deltaskin");
        using (var stream = new FileStream(source, FileMode.Create, FileAccess.Write))
        {
            stream.SetLength(LauncherAssetService.MaxSkinBytes + 1);
        }

        var error = Assert.Throws<LauncherAssetException>(() => LauncherAssetService.ValidateSkin(source));
        Assert.Equal("skin_too_large", error.Code);
    }

    [Fact]
    public void ImportsAValidSharedFontAndFindsIt()
    {
        using var temp = new TempDir();
        var source = WriteFont(temp.Path, valid: true);

        var pending = LauncherAssetService.ImportFont(temp.Path, source);

        Assert.Equal("shared_font.bin", pending.FileName);
        Assert.Equal(3_145_728L, pending.Bytes);
        Assert.EndsWith(Path.Combine("fonts", "shared_font.bin"), pending.FilePath);
        Assert.NotNull(LauncherAssetService.FindFont(temp.Path));
        Assert.Equal("Documents/Fonts/shared_font.bin", LauncherAssetService.RemoteFontPath);

        Assert.True(LauncherAssetService.RemoveFont(temp.Path));
        Assert.Null(LauncherAssetService.FindFont(temp.Path));
        Assert.False(LauncherAssetService.RemoveFont(temp.Path));
    }

    [Fact]
    public void RejectsAFontWithTheWrongSize()
    {
        using var temp = new TempDir();
        var source = WriteFont(temp.Path, valid: true);
        using (var stream = new FileStream(source, FileMode.Open, FileAccess.Write))
        {
            stream.SetLength(3_145_727);
        }

        var error = Assert.Throws<LauncherAssetException>(() => LauncherAssetService.ValidateFont(source));
        Assert.Equal("font_size_invalid", error.Code);
    }

    [Fact]
    public void RejectsAFontWithoutTheCfnuHeader()
    {
        using var temp = new TempDir();
        var source = WriteFont(temp.Path, valid: true);
        using (var stream = new FileStream(source, FileMode.Open, FileAccess.ReadWrite))
        {
            stream.Position = 0x80;
            stream.Write(new byte[] { 0x42, 0x41, 0x44, 0x21 });
        }

        var error = Assert.Throws<LauncherAssetException>(() => LauncherAssetService.ValidateFont(source));
        Assert.Equal("font_magic_invalid", error.Code);
    }

    [Fact]
    public void RejectsAFontWithBadStatusOrBlockSize()
    {
        using var temp = new TempDir();
        var statusDir = Path.Combine(temp.Path, "status");
        Directory.CreateDirectory(statusDir);
        var badStatus = WriteFont(statusDir, valid: true, status: 3);
        var error = Assert.Throws<LauncherAssetException>(() => LauncherAssetService.ValidateFont(badStatus));
        Assert.Equal("font_header_invalid", error.Code);

        var blockDir = Path.Combine(temp.Path, "block");
        Directory.CreateDirectory(blockDir);
        var badBlock = WriteFont(blockDir, valid: true, blockSize: 0x400000);
        var blockError = Assert.Throws<LauncherAssetException>(() => LauncherAssetService.ValidateFont(badBlock));
        Assert.Equal("font_block_invalid", blockError.Code);
    }

    [Fact]
    public void BuildPendingPushFilesReturnsTheAbsoluteRemotePaths()
    {
        using var temp = new TempDir();
        var skin = WriteSkin(temp.Path, "Example.manicskin");
        LauncherAssetService.ImportSkin(temp.Path, skin, overwrite: false);
        var font = WriteFont(temp.Path, valid: true);
        LauncherAssetService.ImportFont(temp.Path, font);

        var files = LauncherAssetService.BuildPendingPushFiles(temp.Path);

        Assert.Equal(2, files.Count);
        var skinFile = Assert.Single(files, file => file.RemotePath.StartsWith("Documents/Skin Imports/", StringComparison.Ordinal));
        Assert.True(skinFile.RemoveLocalAfterPush);
        Assert.Equal("Documents/Skin Imports/Example.manicskin", skinFile.RemotePath);
        var fontFile = Assert.Single(files, file => file.RemotePath == "Documents/Fonts/shared_font.bin");
        Assert.False(fontFile.RemoveLocalAfterPush);
        Assert.Equal(3_145_728L, fontFile.Bytes);
    }

    private static string WriteSkin(string directory, string fileName)
    {
        var path = Path.Combine(directory, fileName);
        using var archive = ZipFile.Open(path, ZipArchiveMode.Create);
        using (var writer = new StreamWriter(archive.CreateEntry("info.json").Open()))
        {
            writer.Write("""{"name":"Example","screens":[]}""");
        }
        using (var image = archive.CreateEntry("background.png").Open())
        {
            image.Write(new byte[] { 0x89, 0x50, 0x4E, 0x47 });
        }
        return path;
    }

    private static string WriteFont(string directory, bool valid, string fileName = "shared_font.bin", uint status = 2, uint blockSize = 0x2CD28C)
    {
        var path = Path.Combine(directory, fileName);
        var data = new byte[LauncherAssetService.FontBytes];
        BitConverter.GetBytes(status).CopyTo(data, 0);
        BitConverter.GetBytes((uint)1).CopyTo(data, 4);
        BitConverter.GetBytes(blockSize).CopyTo(data, 8);
        if (valid)
        {
            System.Text.Encoding.ASCII.GetBytes("CFNU").CopyTo(data, LauncherAssetService.FontHeaderSize);
        }
        File.WriteAllBytes(path, data);
        return path;
    }
}
