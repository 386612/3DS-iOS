using System.IO.Compression;
using System.Text;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Models;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>0.5.1 launcher card rules: shared update/DLC gate + texture import pre-flight.</summary>
public sealed class LauncherCardRulesTests
{
    [Fact]
    public void UpdateAndDlcImportsShareTheSameAvailabilityRule()
    {
        foreach (var busy in new[] { false, true })
        {
            Assert.Equal(LibrarySideDataPolicy.CanImport(busy), LibrarySideDataPolicy.CanImport(busy));
            Assert.Equal(busy ? false : true, LibrarySideDataPolicy.CanImport(busy));
        }
    }

    [Theory]
    [InlineData("update", false, "library.update.import")]
    [InlineData("update", true, "library.update.replace")]
    [InlineData("dlc", false, "library.dlc.import")]
    [InlineData("dlc", true, "library.dlc.replace")]
    public void ImportLabelsUseImportOrReplaceConsistently(string kind, bool hasExisting, string expected)
    {
        Assert.Equal(expected, LibrarySideDataPolicy.ImportLabelKey(kind, hasExisting));
    }

    [Theory]
    [InlineData(5168, "v5.3.0")]
    [InlineData(4224, "v4.8.0")]
    [InlineData(1024, "v1.0.0")]
    [InlineData(0, "v0.0.0")]
    public void FormatsRawTitleVersionsAsMajorMinorMicro(int raw, string expected)
    {
        Assert.Equal(expected, TitleVersionFormatter.Format(raw));
        Assert.Equal(expected, TitleVersionFormatter.Format((uint)raw));
    }

    [Fact]
    public void UnknownTitleVersionFormatsAsNull()
    {
        Assert.Null(TitleVersionFormatter.Format((int?)null));
    }

    [Fact]
    public void TexturePreflightAcceptsAValidFolder()
    {
        using var temp = new TempDir();
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), Png());
        TexturePackService.ValidateSource(temp.Path);
    }

    [Fact]
    public void TexturePreflightAcceptsAValidZip()
    {
        using var temp = new TempDir();
        var zip = Path.Combine(temp.Path, "pack.zip");
        using (var archive = ZipFile.Open(zip, ZipArchiveMode.Create))
        {
            using var stream = archive.CreateEntry("tex1_8x8_AAAAAAAAAAAAAAAA_0.png").Open();
            stream.Write(Png());
        }
        TexturePackService.ValidateSource(zip);
    }

    [Fact]
    public void TexturePreflightRejectsAMissingSource()
    {
        using var temp = new TempDir();
        var error = Assert.Throws<TexturePackException>(() => TexturePackService.ValidateSource(Path.Combine(temp.Path, "nope")));
        Assert.Equal("texture_pack_source_missing", error.Code);
    }

    [Fact]
    public void TexturePreflightRejectsANonZipFile()
    {
        using var temp = new TempDir();
        var path = Path.Combine(temp.Path, "pack.rar");
        File.WriteAllText(path, "not a zip");
        var error = Assert.Throws<TexturePackException>(() => TexturePackService.ValidateSource(path));
        Assert.Equal("texture_pack_source_unsupported", error.Code);
    }

    [Fact]
    public void TexturePreflightRejectsAFolderWithoutUsablePng()
    {
        using var temp = new TempDir();
        File.WriteAllText(Path.Combine(temp.Path, "readme.txt"), "no textures here");
        var error = Assert.Throws<TexturePackException>(() => TexturePackService.ValidateSource(temp.Path));
        Assert.Equal("texture_pack_no_png", error.Code);
    }

    [Fact]
    public void TexturePreflightRejectsABadPngSignature()
    {
        using var temp = new TempDir();
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), new byte[] { 1, 2, 3, 4 });
        var error = Assert.Throws<TexturePackException>(() => TexturePackService.ValidateSource(temp.Path));
        Assert.Equal("texture_pack_invalid_png", error.Code);
    }

    [Fact]
    public void TexturePreflightRejectsZipTraversal()
    {
        using var temp = new TempDir();
        var zip = Path.Combine(temp.Path, "evil.zip");
        using (var archive = ZipFile.Open(zip, ZipArchiveMode.Create))
        {
            using var stream = archive.CreateEntry("../escape.png").Open();
            stream.Write(Png());
        }
        var error = Assert.Throws<TexturePackException>(() => TexturePackService.ValidateSource(zip));
        Assert.Equal("texture_pack_unsafe_path", error.Code);
    }

    private static byte[] Png()
    {
        var bytes = new byte[33];
        bytes[0] = 0x89;
        bytes[1] = 0x50;
        bytes[2] = 0x4E;
        bytes[3] = 0x47;
        bytes[4] = 0x0D;
        bytes[5] = 0x0A;
        bytes[6] = 0x1A;
        bytes[7] = 0x0A;
        bytes[8] = 0;
        bytes[9] = 0;
        bytes[10] = 0;
        bytes[11] = 13;
        bytes[12] = (byte)'I';
        bytes[13] = (byte)'H';
        bytes[14] = (byte)'D';
        bytes[15] = (byte)'R';
        bytes[16] = 0;
        bytes[17] = 0;
        bytes[18] = 0;
        bytes[19] = 8;
        bytes[20] = 0;
        bytes[21] = 0;
        bytes[22] = 0;
        bytes[23] = 8;
        return bytes;
    }
}