using System.IO.Compression;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.Models;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

public sealed class TexturePackTests
{
    private const string Title = "0004000000055E00";

    [Fact]
    public async Task ImportsFolderAndBuildsManifest()
    {
        using var temp = new TempDir();
        var source = Path.Combine(temp.Path, "My Pack");
        Directory.CreateDirectory(Path.Combine(source, "UI"));
        File.WriteAllBytes(Path.Combine(source, "UI", "tex1_64x64_0123456789ABCDEF_13.png"), Png(64, 64));
        File.WriteAllBytes(Path.Combine(source, "tex1_32x32_ABCDEF0123456789_0_mip0.png"), Png(32, 32));
        File.WriteAllBytes(Path.Combine(source, "tex1_8x8_1111111111111111_0.norm.png"), Png(8, 8));
        File.WriteAllText(Path.Combine(source, "README.txt"), "ignored");
        File.WriteAllText(Path.Combine(source, "pack.json"), """
            {
              // comments are allowed by Citra/Zakhar
              "name": "My Texture Pack",
              "options": { "use_new_hash": true, "flip_png_files": true },
              "textures": { "0x00000000000000AA": "mapped.png" }
            }
            """);

        var result = await TexturePackService.ImportAsync(temp.Path, Title, source);
        Assert.Equal("My Texture Pack", result.Info.Name);
        Assert.Equal(2, result.Info.PngFiles);
        Assert.Equal(2, result.Manifest.Files.Count(file => file.RelativePath.EndsWith(".png", StringComparison.Ordinal) && !file.IsManifest));
        Assert.Contains(result.Manifest.Files, file => file.RelativePath == "pack.json");
        Assert.True(Directory.Exists(result.DirectoryPath));
        Assert.Equal(Path.Combine(temp.Path, "textures", Title), result.DirectoryPath);
        Assert.Contains(result.Manifest.Warnings, warning => warning.Contains("README.txt", StringComparison.Ordinal));
        Assert.True(result.Info.Bytes > 0);
        Assert.Equal(64, result.Info.Sha256.Length);
        Assert.True(File.Exists(Path.Combine(result.DirectoryPath, "UI", "tex1_64x64_0123456789ABCDEF_13.png")));
        Assert.False(File.Exists(Path.Combine(result.DirectoryPath, "tex1_8x8_1111111111111111_0.norm.png")));

        var reread = await TexturePackService.ValidateDirectoryAsync(result.DirectoryPath);
        Assert.Equal(result.Info.Sha256, reread.Sha256);
        Assert.Equal(result.Info.PngFiles, reread.PngFiles);
    }

    [Fact]
    public async Task ImportsZipAndReplacesPreviousPack()
    {
        using var temp = new TempDir();
        var pack = Path.Combine(temp.Path, "pack-src");
        Directory.CreateDirectory(Path.Combine(pack, "nested"));
        File.WriteAllBytes(Path.Combine(pack, "nested", "tex1_16x16_AAAAAAAAAAAAAAAA_1.png"), Png(16, 16));
        var zip = Path.Combine(temp.Path, "pack.zip");
        ZipFile.CreateFromDirectory(pack, zip);

        var first = await TexturePackService.ImportAsync(temp.Path, Title, zip);
        Assert.Equal("pack", first.Info.Name);
        Assert.True(Directory.Exists(first.DirectoryPath));

        var secondSource = Path.Combine(temp.Path, "second");
        Directory.CreateDirectory(secondSource);
        File.WriteAllBytes(Path.Combine(secondSource, "tex1_8x8_BBBBBBBBBBBBBBBB_2.png"), Png(8, 8));
        var second = await TexturePackService.ImportAsync(temp.Path, Title, secondSource);
        Assert.Equal(second.DirectoryPath, first.DirectoryPath);
        Assert.False(File.Exists(Path.Combine(second.DirectoryPath, "nested", "tex1_16x16_AAAAAAAAAAAAAAAA_1.png")));
        Assert.True(File.Exists(Path.Combine(second.DirectoryPath, "tex1_8x8_BBBBBBBBBBBBBBBB_2.png")));
        Assert.NotEqual(first.Info.Sha256, second.Info.Sha256);

        TexturePackService.Remove(temp.Path, Title);
        Assert.False(Directory.Exists(second.DirectoryPath));
    }

    [Fact]
    public async Task RejectsInvalidPngNamesAndZipTraversal()
    {
        using var temp = new TempDir();
        var bad = Path.Combine(temp.Path, "bad");
        Directory.CreateDirectory(bad);
        File.WriteAllBytes(Path.Combine(bad, "not-a-texture.png"), Png(8, 8));
        var error = await Assert.ThrowsAsync<TexturePackException>(() => TexturePackService.ImportAsync(temp.Path, Title, bad));
        Assert.Equal("texture_pack_invalid_png_name", error.Code);

        var badJson = Path.Combine(temp.Path, "badjson");
        Directory.CreateDirectory(badJson);
        File.WriteAllBytes(Path.Combine(badJson, "tex1_8x8_CCCCCCCCCCCCCCCC_0.png"), Png(8, 8));
        File.WriteAllText(Path.Combine(badJson, "pack.json"), "{ not json");
        var jsonError = await Assert.ThrowsAsync<TexturePackException>(() => TexturePackService.ImportAsync(temp.Path, Title, badJson));
        Assert.Equal("texture_pack_manifest_invalid", jsonError.Code);

        var zip = Path.Combine(temp.Path, "traversal.zip");
        using (var archive = ZipFile.Open(zip, ZipArchiveMode.Create))
        {
            var entry = archive.CreateEntry("../escape.png");
            using var stream = entry.Open();
            stream.Write(Png(8, 8));
        }
        var zipError = await Assert.ThrowsAsync<TexturePackException>(() => TexturePackService.ImportAsync(temp.Path, Title, zip));
        Assert.Equal("texture_pack_unsafe_path", zipError.Code);
    }

    [Fact]
    public async Task PackJsonMappingAndLimits()
    {
        using var temp = new TempDir();
        var mapped = Path.Combine(temp.Path, "mapped");
        Directory.CreateDirectory(mapped);
        File.WriteAllBytes(Path.Combine(mapped, "custom-picture.png"), Png(8, 8));
        File.WriteAllText(Path.Combine(mapped, "pack.json"), @"{""textures"":{""AB"":""custom-picture.png""}}");
        var result = await TexturePackService.ImportAsync(temp.Path, Title, mapped);
        Assert.Equal(1, result.Info.PngFiles);

        var tooLarge = Path.Combine(temp.Path, "large");
        Directory.CreateDirectory(tooLarge);
        File.WriteAllBytes(Path.Combine(tooLarge, "tex1_9x9_AAAAAAAAAAAAAAAA_0.png"), Png(9, 9));
        var limits = new TexturePackLimits(MaxPngDimension: 8);
        var error = await Assert.ThrowsAsync<TexturePackException>(() => TexturePackService.ImportAsync(temp.Path, Title, tooLarge, limits));
        Assert.Equal("texture_pack_png_too_large", error.Code);
    }

    [Fact]
    public void ParsesPngNamingLikeTheRuntime()
    {
        Assert.True(TexturePackService.TryParseTex1Name("tex1_256x128_00AB12CD34EF5678_13"));
        Assert.True(TexturePackService.TryParseTex1Name("tex1_256x128_00ab12cd34ef5678_13_mip0"));
        Assert.True(TexturePackService.TryParseTex1Name("tex1_8x8_1F_0anything"));
        Assert.False(TexturePackService.TryParseTex1Name("tex1_8x8_1F"));
        Assert.False(TexturePackService.TryParseTex1Name("tex1_8x8__0"));
        Assert.False(TexturePackService.TryParseTex1Name("tex1_8x8_10000000000000000_0"));
        Assert.False(TexturePackService.IsSupportedPngName("tex1_8x8_1_0.norm.png"));
    }

    [Fact]
    public void GameInfoWriterRecordsOptionalTexturePack()
    {
        const string sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        var info = new TexturePackInfo
        {
            Name = "My Pack",
            PngFiles = 2,
            Bytes = 4096,
            Sha256 = sha,
            DirectoryName = "textures/" + Title,
        };
        var document = GameInfoWriter.Build(Title, "Example Game", null, 1, null, null, sha, 100, DateTimeOffset.UnixEpoch, texturePack: info);
        var json = JsonSerializer.Serialize(document, ThreeDsTwoApple.Launcher.Core.Util.Json.WriteOptions);
        using var parsed = JsonDocument.Parse(json);
        var texture = parsed.RootElement.GetProperty("texturePack");
        Assert.Equal("My Pack", texture.GetProperty("name").GetString());
        Assert.Equal(2, texture.GetProperty("files").GetInt32());
        Assert.Equal(4096, texture.GetProperty("bytes").GetInt64());
        Assert.Equal("Documents/data/" + Title + "/mods/" + Title + "/textures", texture.GetProperty("path").GetString());

        var noPack = GameInfoWriter.Build(Title, "Example Game", null, 1, null, null, sha, 100, DateTimeOffset.UnixEpoch);
        Assert.DoesNotContain("texturePack", JsonSerializer.Serialize(noPack, ThreeDsTwoApple.Launcher.Core.Util.Json.WriteOptions), StringComparison.Ordinal);
    }

    [Fact]
    public async Task PushPlanAddsNestedTextureFilesBeforeManifest()
    {
        using var temp = new TempDir();
        var rom = temp.Bytes("game.cci", new byte[] { 1, 2, 3, 4 });
        var source = Path.Combine(temp.Path, "pack");
        Directory.CreateDirectory(Path.Combine(source, "UI"));
        File.WriteAllBytes(Path.Combine(source, "UI", "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), Png(8, 8));
        File.WriteAllText(Path.Combine(source, "pack.json"), @"{""name"":""Pack""}");
        var imported = await TexturePackService.ImportAsync(temp.Path, Title, source);

        var plan = await GamePushPlan.CreateAsync(
            temp.Path, Title, "Example Game", "CTR-TEST", 1, null, rom,
            texturePack: imported.Info,
            texturePackDirectory: imported.DirectoryPath,
            replaceRemoteTextures: true);

        Assert.True(plan.HasTexturePack);
        Assert.True(plan.ReplaceRemoteTextures);
        Assert.Equal("Documents/data/" + Title + "/mods/" + Title + "/textures", plan.RemoteTextureDirectory);
        Assert.Equal("GameInfo.json", plan.Files[^1].RemoteName);
        Assert.Contains(plan.Files, file => file.RemoteName == "mods/" + Title + "/textures/pack.json");
        Assert.Contains(plan.Files, file => file.RemoteName == "mods/" + Title + "/textures/UI/tex1_8x8_AAAAAAAAAAAAAAAA_0.png");
        Assert.All(plan.Files.Where(file => file.RemoteName.StartsWith("mods/", StringComparison.Ordinal)), file =>
        {
            Assert.True(file.Bytes > 0);
            Assert.StartsWith("Documents/data/" + Title + "/mods/" + Title + "/textures/", file.RemotePath(plan.RemoteDirectory), StringComparison.Ordinal);
        });
        Assert.StartsWith("Documents/Games/" + Title + "/", plan.Files[0].RemotePath(plan.RemoteDirectory), StringComparison.Ordinal);
        Assert.Equal("Documents/Games/" + Title + "/GameInfo.json", plan.Files[^1].RemotePath(plan.RemoteDirectory));

        var manifest = await GameInfoWriter.ReadAsync(plan.GameInfoPath);
        Assert.NotNull(manifest);
        Assert.Equal("Pack", manifest!.TexturePack!.Name);
        Assert.Equal(plan.RemoteTextureDirectory, manifest.TexturePack.Path);
    }

    [Fact]
    public async Task PushPlanRejectsChangedTextureFiles()
    {
        using var temp = new TempDir();
        var rom = temp.Bytes("game.cci", new byte[] { 1, 2, 3 });
        var source = Path.Combine(temp.Path, "pack");
        Directory.CreateDirectory(source);
        File.WriteAllBytes(Path.Combine(source, "tex1_8x8_DDDDDDDDDDDDDDDD_0.png"), Png(8, 8));
        var imported = await TexturePackService.ImportAsync(temp.Path, Title, source);
        File.WriteAllBytes(Path.Combine(imported.DirectoryPath, "tex1_8x8_DDDDDDDDDDDDDDDD_0.png"), Png(8, 9));
        var error = await Assert.ThrowsAsync<LauncherToolException>(() => GamePushPlan.CreateAsync(
            temp.Path, Title, "Example Game", null, 1, null, rom,
            texturePack: imported.Info,
            texturePackDirectory: imported.DirectoryPath));
        Assert.Equal("texture_pack_changed", error.Code);
    }

    [Fact]
    public void DeployMarkerIncludesTextureHash()
    {
        var entry = new LibraryEntry
        {
            TitleID = Title,
            TexturePack = new TexturePackInfo { Sha256 = new string('a', 64), PngFiles = 1, Bytes = 1 },
            Build = new BuildArtifact
            {
                BuildCompatVersion = "compat",
                RomSha256 = new string('b', 64),
                RomBytes = 10,
            },
        };
        var record = DeviceDeployMarker.BuildRecord(entry);
        Assert.NotNull(record);
        Assert.Equal(new string('a', 64), record!.TexturePackSha256);
        var marker = DeviceDeployMarker.Create("launcher", "package", "short", 1, new[] { entry }, null);
        using var parsed = JsonDocument.Parse(marker.ToJson());
        Assert.Equal(new string('a', 64), parsed.RootElement.GetProperty("games")[0].GetProperty("texturePackSha256").GetString());
    }

    [Fact]
    public void DeployPlannerTreatsTextureChangeAsOutdatedData()
    {
        var entry = new LibraryEntry
        {
            TitleID = Title,
            TexturePack = new TexturePackInfo { Name = "Pack", Sha256 = new string('a', 64), PngFiles = 1, Bytes = 10 },
            Build = new BuildArtifact
            {
                BuildCompatVersion = "compat",
                RomSha256 = new string('b', 64),
                RomBytes = 10,
            },
        };
        var marker = DeviceDeployMarker.Create("launcher", "package", "short", 1, new[] { entry }, null);
        var data = new Dictionary<string, DeviceGameData>(StringComparer.OrdinalIgnoreCase)
        {
            [Title] = new DeviceGameData(Title, 10, 20),
        };
        var snapshot = new DeviceDeploySnapshot(new DeviceAppIdentity(true, "short", "1", "pkg"), Array.Empty<string>(), data, marker);
        Assert.True(DeviceDeployPlanner.IsDataCurrent(snapshot, entry, 10));
        entry.TexturePack = new TexturePackInfo { Name = "Pack", Sha256 = new string('c', 64), PngFiles = 1, Bytes = 10 };
        Assert.False(DeviceDeployPlanner.IsDataCurrent(snapshot, entry, 10));
        entry.TexturePack = null;
        Assert.False(DeviceDeployPlanner.IsDataCurrent(snapshot, entry, 10));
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
