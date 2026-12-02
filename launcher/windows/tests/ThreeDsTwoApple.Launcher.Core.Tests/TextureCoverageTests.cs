using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.Models;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>T-D2 texture pack coverage diagnostics (contract: ios/zakuro-ios/docs/texture-coverage.md).</summary>
public sealed class TextureCoverageTests
{
    private const string Title = "0004000000055E00";

    private const string RuntimeReport = """
        # zakuro texture pack coverage, schema 1
        schema=1
        pack=/data/textures/0004000000055E00
        pictures=430
        lookups=1024
        matched=876
        missed=148
        missed_shape=3
        missed_format=2
        missed_hd_a4_font_atlas=8
        missed_too_big=1
        missed_no_picture=134
        requested_pictures=400
        used_pictures=320
        skipped_hd_a4_font_atlas=8
        duplicate_files=5
        other_format_files=3
        oversize_pictures=0
        flipped_pictures=430
        """;

    [Fact]
    public void ParsesTheRuntimeSchemaOneReport()
    {
        Assert.True(TexturePackCoverage.TryParseRuntimeReport(RuntimeReport, out var report, out var error), error);
        Assert.Equal(1, report.Schema);
        Assert.True(report.Runtime);
        Assert.Equal(430, report.Pictures);
        Assert.Equal(1024, report.Lookups);
        Assert.Equal(876, report.Matched);
        Assert.Equal(148, report.Missed);
        Assert.Equal(3, report.MissedShape);
        Assert.Equal(2, report.MissedFormat);
        Assert.Equal(8, report.MissedHdA4FontAtlas);
        Assert.Equal(1, report.MissedTooBig);
        Assert.Equal(134, report.MissedNoPicture);
        Assert.Equal(400, report.RequestedPictures);
        Assert.Equal(320, report.UsedPictures);
        Assert.Equal(8, report.SkippedHdA4FontAtlas);
        Assert.Equal(5, report.DuplicateFiles);
        Assert.Equal(3, report.OtherFormatFiles);
        Assert.Equal(430, report.FlippedPictures);
        Assert.Equal(85.5, report.CoveragePercent, 1);
        Assert.Equal(TexturePackCoverageHealth.Warning, report.Health); // shape/format misses need attention
        Assert.Contains("miss-shape", report.Issues);
        Assert.Contains("miss-no-picture", report.Issues);
    }

    [Theory]
    [InlineData("", "empty")]
    [InlineData("pack=/x", "no schema")]
    [InlineData("schema=2\nlookups=10\nmatched=5", "schema 2")]
    [InlineData("schema=1\nlookups=many\nmatched=5", "not a number")]
    public void RejectsInvalidRuntimeReports(string text, string expected)
    {
        Assert.False(TexturePackCoverage.TryParseRuntimeReport(text, out _, out var error));
        Assert.NotNull(error);
        Assert.Contains(expected.Split(' ')[0], error!, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void HealthyRuntimeCoverageIsHealthy()
    {
        var text = "schema=1\npack=/p\npictures=10\nlookups=100\nmatched=95\nmissed=5\nmissed_no_picture=5\n";
        Assert.True(TexturePackCoverage.TryParseRuntimeReport(text, out var report, out _));
        Assert.Equal(95, report.CoveragePercent, 1);
        Assert.Equal(TexturePackCoverageHealth.Healthy, report.Health);
    }

    [Fact]
    public void NoRuntimeMatchIsAnError()
    {
        var text = "schema=1\nlookups=100\nmatched=0\nmissed=100\nmissed_no_picture=100\n";
        Assert.True(TexturePackCoverage.TryParseRuntimeReport(text, out var report, out _));
        Assert.Equal(TexturePackCoverageHealth.Error, report.Health);
        Assert.Contains("runtime-error", report.Issues);
    }

    [Fact]
    public void AnalyzesPackFactsAndHealth()
    {
        using var temp = new TempDir();
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), Png(8, 8));
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_8x8_AAAAAAAAAAAAAAAA_1.png"), Png(8, 8));
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_8x8_BBBBBBBBBBBBBBBB_1.png"), Png(8, 8));
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_9000x8_CCCCCCCCCCCCCCCC_0.png"), Png(8, 8));
        File.WriteAllBytes(Path.Combine(temp.Path, "legacy.dds"), new byte[] { 1, 2, 3 });
        File.WriteAllText(Path.Combine(temp.Path, "pack.json"), """
            {"options":{"flip_png_files":true},"textures":{"0x01":"tex1_8x8_AAAAAAAAAAAAAAAA_0.png","0x02":"missing.png"}}
            """);
        var report = TexturePackCoverage.AnalyzePack(temp.Path);
        Assert.Equal(3, report.Pictures); // AAAA, BBBB, CCCC distinct hashes
        Assert.Equal(1, report.DuplicateFiles);
        Assert.Equal(1, report.OtherFormatFiles);
        Assert.Equal(1, report.OversizePictures);
        Assert.Equal(3, report.FlippedPictures);
        Assert.Equal(1, report.MissingMappedFiles);
        Assert.True(report.HasPackJson);
        Assert.Equal(TexturePackCoverageHealth.Warning, report.Health);
        Assert.Contains("duplicate-hash", report.Issues);
        Assert.Contains("other-format", report.Issues);
        Assert.Contains("oversize", report.Issues);
        Assert.Contains("mapping-missing", report.Issues);
    }

    [Fact]
    public void AnalyzesAHealthyPackAndAMissingDirectory()
    {
        using var temp = new TempDir();
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), Png(8, 8));
        File.WriteAllText(Path.Combine(temp.Path, "pack.json"), "{\"textures\":{\"0x01\":\"tex1_8x8_AAAAAAAAAAAAAAAA_0.png\"}}");
        var healthy = TexturePackCoverage.AnalyzePack(temp.Path);
        Assert.Equal(1, healthy.Pictures);
        Assert.Equal(0, healthy.DuplicateFiles);
        Assert.Equal(TexturePackCoverageHealth.Healthy, healthy.Health);

        var missing = TexturePackCoverage.AnalyzePack(Path.Combine(temp.Path, "does-not-exist"));
        Assert.Equal(TexturePackCoverageHealth.Error, missing.Health);
        Assert.Contains("pack-missing", missing.Issues);
    }

    [Fact]
    public void MergesRuntimeNumbersIntoThePackReport()
    {
        using var temp = new TempDir();
        File.WriteAllBytes(Path.Combine(temp.Path, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), Png(8, 8));
        var pack = TexturePackCoverage.AnalyzePack(temp.Path);
        Assert.True(TexturePackCoverage.TryParseRuntimeReport(RuntimeReport, out var runtime, out _));
        var merged = TexturePackCoverage.MergeRuntime(pack, runtime);
        Assert.True(merged.Runtime);
        Assert.Equal(1024, merged.Lookups);
        Assert.Equal(876, merged.Matched);
        Assert.Equal(134, merged.MissedNoPicture);
        Assert.Equal(430, merged.Pictures);
        Assert.Equal(85.5, merged.CoveragePercent, 1);
        Assert.Equal(TexturePackCoverageHealth.Warning, merged.Health);
    }

    [Fact]
    public async Task ImportStoresTheCoverageReportAndWarnsAboutFindings()
    {
        using var temp = new TempDir();
        var source = Path.Combine(temp.Path, "pack");
        Directory.CreateDirectory(source);
        File.WriteAllBytes(Path.Combine(source, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), Png(8, 8));
        File.WriteAllBytes(Path.Combine(source, "tex1_8x8_AAAAAAAAAAAAAAAA_0_dup.png"), Png(8, 8));
        File.WriteAllText(Path.Combine(source, "pack.json"), "{\"name\":\"Coverage Pack\"}");
        var result = await TexturePackService.ImportAsync(temp.Path, Title, source);
        Assert.NotNull(result.Info.Coverage);
        Assert.Equal(TexturePackCoverageHealth.Warning, result.Info.Coverage!.Health);
        Assert.True(result.Info.Coverage.DuplicateFiles >= 1);
        Assert.Contains(result.Manifest.Warnings, warning => warning.Contains("texture coverage", StringComparison.Ordinal));
        Assert.Equal(2, result.Info.PngFiles); // stored picture count is unchanged for the existing texture-pack UI/tests

        var refreshed = TexturePackService.RefreshCoverage(temp.Path, Title);
        Assert.NotNull(refreshed);
        Assert.Equal(result.Info.Coverage.Pictures, refreshed!.Pictures);
        Assert.Null(TexturePackService.RefreshCoverage(temp.Path, "0004000000000000"));
    }

    [Fact]
    public void CoverageDoesNotChangeTheGameInfoTextureBlock()
    {
        var info = new TexturePackInfo
        {
            Name = "Tex Pack",
            PngFiles = 2,
            Bytes = 100,
            Sha256 = new string('a', 64),
            Coverage = new TexturePackCoverageReport { Pictures = 2, Runtime = false, Health = TexturePackCoverageHealth.Healthy },
        };
        var document = GameInfoWriter.Build(Title, "Example Game", null, 1, null, null,
            new string('b', 64), 1024, DateTimeOffset.UtcNow, texturePack: info);
        var json = JsonSerializer.Serialize(document, ThreeDsTwoApple.Launcher.Core.Util.Json.WriteOptions);
        Assert.Contains("\"texturePack\"", json, StringComparison.Ordinal);
        Assert.DoesNotContain("\"coverage\"", json, StringComparison.OrdinalIgnoreCase);
    }

    private static byte[] Png(int width, int height)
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
        bytes[16] = (byte)(width >> 24);
        bytes[17] = (byte)(width >> 16);
        bytes[18] = (byte)(width >> 8);
        bytes[19] = (byte)width;
        bytes[20] = (byte)(height >> 24);
        bytes[21] = (byte)(height >> 16);
        bytes[22] = (byte)(height >> 8);
        bytes[23] = (byte)height;
        return bytes;
    }
}
