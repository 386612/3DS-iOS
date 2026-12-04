using System.Security.Cryptography;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.Device;
using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Tools;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

public sealed class UpdatePackageTests
{
    private const string BaseTitle = "0004000000197100";
    private const string UpdateTitle = "0004000E00197100";

    private static UpdatePackageInfo UpdateInfo(byte[] cia) => new()
    {
        BaseTitleID = BaseTitle,
        UpdateTitleID = UpdateTitle,
        Version = 4224,
        ContentCount = 2,
        CiaFileName = "update.cia",
        CiaBytes = cia.Length,
        CiaSha256 = Convert.ToHexStringLower(SHA256.HashData(cia)),
        ContentZeroFileName = "content0.cxi",
        ContentZeroBytes = cia.Length,
    };

    [Fact]
    public void GameInfoWriterRecordsOptionalUpdateMetadata()
    {
        using var temp = new TempDir();
        var update = UpdateInfo(new byte[] { 1, 2, 3, 4 });
        var document = GameInfoWriter.Build(
            BaseTitle, "Example Game", "CTR-P-EXAM", 1, null, null,
            new string('a', 64), 100, DateTimeOffset.UnixEpoch,
            update: update);
        var json = JsonSerializer.Serialize(document, ThreeDsTwoApple.Launcher.Core.Util.Json.WriteOptions);
        using var parsed = JsonDocument.Parse(json);
        var block = parsed.RootElement.GetProperty("update");
        Assert.Equal("update.cia", block.GetProperty("file").GetString());
        Assert.Equal(UpdateTitle, block.GetProperty("titleID").GetString());
        Assert.Equal(4224, block.GetProperty("version").GetInt64());
        Assert.Equal(4, block.GetProperty("bytes").GetInt64());
        Assert.Equal(update.CiaSha256, block.GetProperty("sha256").GetString());

        var without = GameInfoWriter.Build(BaseTitle, "Example Game", null, 1, null, null, new string('a', 64), 100, DateTimeOffset.UnixEpoch);
        Assert.DoesNotContain("\"update\"", JsonSerializer.Serialize(without, ThreeDsTwoApple.Launcher.Core.Util.Json.WriteOptions), StringComparison.Ordinal);
    }

    [Fact]
    public async Task RecordUpdateMetadataPreservesProviderGameInfoFields()
    {
        using var temp = new TempDir();
        var update = UpdateInfo(new byte[] { 1, 2, 3, 4 });
        var path = Path.Combine(temp.Path, "GameInfo.json");
        var providerJson = string.Join("\n", new[]
        {
            "{",
            "  \"schemaVersion\": 1,",
            "  \"titleID\": \"0004000000197100\",",
            "  \"displayName\": \"Example Game\",",
            "  \"aotVersion\": 1,",
            "  \"pack\": { \"sha256\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", \"bytes\": 123, \"format\": \"macho\" },",
            "  \"rom\": { \"path\": \"/tmp/base.cci\", \"fileName\": \"base.cci\", \"bytes\": 456 },",
            "  \"aot\": true,",
            "  \"packABIVersion\": 1",
            "}",
        });
        await File.WriteAllTextAsync(path, providerJson);
        await GameInfoWriter.RecordUpdateMetadataAsync(path, update, BaseTitle);
        using var parsed = JsonDocument.Parse(await File.ReadAllTextAsync(path));
        var root = parsed.RootElement;
        Assert.True(root.GetProperty("aot").GetBoolean());
        Assert.Equal(1, root.GetProperty("packABIVersion").GetInt32());
        Assert.Equal("macho", root.GetProperty("pack").GetProperty("format").GetString());
        Assert.Equal(123, root.GetProperty("pack").GetProperty("bytes").GetInt64());
        Assert.Equal("/tmp/base.cci", root.GetProperty("rom").GetProperty("path").GetString());
        var block = root.GetProperty("update");
        Assert.Equal(UpdateTitle, block.GetProperty("titleID").GetString());
        Assert.Equal(4224, block.GetProperty("version").GetInt64());
        Assert.Equal(update.CiaSha256, block.GetProperty("sha256").GetString());
    }
    [Fact]
    public async Task UpdateMetadataCanBeRecordedOnAnExistingBuiltGameInfo()
    {
        using var temp = new TempDir();
        var update = UpdateInfo(new byte[] { 1, 2, 3, 4 });
        var metadata = GameInfoWriter.UpdateMetadata(update, BaseTitle);
        Assert.NotNull(metadata);
        Assert.Equal(UpdateTitle, metadata!.TitleID);
        Assert.Equal(4224u, metadata.Version);
        Assert.Equal(4, metadata.Bytes);
        Assert.Equal(update.CiaSha256, metadata.Sha256);

        // The update AOT path rewrites the provider-written package GameInfo; verify the
        // document round-trips with exactly the same update block the deploy push writes.
        var built = GameInfoWriter.Build(BaseTitle, "Example Game", "CTR-P-EXAM", 1, null, null,
            new string('a', 64), 100, DateTimeOffset.UnixEpoch);
        var rewritten = built with { Update = metadata };
        var path = Path.Combine(temp.Path, "GameInfo.json");
        await GameInfoWriter.WriteAsync(path, rewritten);
        var read = await GameInfoWriter.ReadAsync(path);
        Assert.NotNull(read);
        Assert.Equal(UpdateTitle, read!.Update!.TitleID);
        Assert.Equal(update.CiaSha256, read.Update.Sha256);
        Assert.Equal(4224u, read.Update.Version);
        Assert.Equal(4, read.Update.Bytes);
    }

    [Fact]
    public async Task PushPlanPushesUpdateCiaNextToTheBaseGame()
    {
        using var temp = new TempDir();
        var rom = temp.Bytes("base.cci", new byte[] { 1, 2, 3 });
        var cia = temp.Bytes("update.cia", new byte[] { 4, 5, 6, 7 });
        var update = UpdateInfo(File.ReadAllBytes(cia));
        var plan = await GamePushPlan.CreateAsync(
            temp.Path, BaseTitle, "Example Game", "CTR-P-EXAM", 1, null, rom,
            update: update,
            updateCiaPath: cia,
            replaceRemoteUpdate: true);
        Assert.True(plan.HasUpdate);
        Assert.True(plan.ReplaceRemoteUpdate);
        Assert.Equal("Documents/Games/" + BaseTitle + "/update.cia", plan.RemoteUpdatePath);
        Assert.Equal("update.cia", plan.Files[^2].RemoteName);
        Assert.Equal("GameInfo.json", plan.Files[^1].RemoteName);
        Assert.Equal(plan.RemoteUpdatePath, plan.Files[^2].RemotePath(plan.RemoteDirectory));
        var manifest = await GameInfoWriter.ReadAsync(plan.GameInfoPath);
        Assert.NotNull(manifest);
        Assert.Equal(UpdateTitle, manifest!.Update!.TitleID);
        Assert.Equal(update.CiaSha256, manifest.Update.Sha256);
    }

    [Fact]
    public void DeployMarkerTracksUpdateSha()
    {
        var entry = new LibraryEntry
        {
            TitleID = BaseTitle,
            Update = UpdateInfo(new byte[] { 1, 2, 3 }),
            Build = new BuildArtifact
            {
                BuildCompatVersion = "compat",
                RomSha256 = new string('b', 64),
                RomBytes = 10,
            },
        };
        var record = DeviceDeployMarker.BuildRecord(entry);
        Assert.NotNull(record);
        Assert.Equal(entry.Update.CiaSha256, record!.UpdateSha256);
        var marker = DeviceDeployMarker.Create("launcher", "package", "short", 1, new[] { entry }, null);
        using var parsed = JsonDocument.Parse(marker.ToJson());
        Assert.Equal(entry.Update.CiaSha256, parsed.RootElement.GetProperty("games")[0].GetProperty("updateSha256").GetString());
    }

    [Fact]
    public async Task UpdateAotBuildUsesTheBaseTitleAndExtractedContentZero()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var update = UpdateInfo(new byte[] { 1, 2, 3 });
        update.ContentZeroFileName = "content0.cxi";
        update.ContentZeroBytes = 7;
        var contentPath = workspace.UpdateContentZeroPath(BaseTitle);
        Directory.CreateDirectory(Path.GetDirectoryName(contentPath)!);
        File.WriteAllBytes(contentPath, new byte[] { 9, 9, 9, 9, 9, 9, 9 });
        var entry = new LibraryEntry
        {
            TitleID = BaseTitle,
            DisplayName = "Example Game",
            ProductCode = "CTR-P-EXAM",
            Update = update,
        };
        var packageDir = Path.Combine(workspace.OutRoot, "packages", BaseTitle);
        var provider = new CapturingBuildProvider(packageDir);
        var service = new UpdatePackageService(workspace, new PackCli(new ProcessRunner(), "true", Path.Combine(temp.Path, "out")));
        var outcome = await service.BuildAotAsync(provider, entry);
        Assert.True(outcome.Success);
        Assert.NotNull(provider.Request);
        Assert.Equal(BaseTitle, provider.Request!.TitleID);
        Assert.Equal(contentPath, provider.Request.RomPath);
        Assert.Equal("Example Game", provider.Request.DisplayName);
        Assert.NotNull(entry.Update.AotBuiltAt);
    }

    /// <summary>
    /// Writes a minimal recorded package (Mach-O magic + aot GameInfo) into the real
    /// package directory, like LocalWinbuildPackProvider does, and reports its hash.
    /// </summary>
    private sealed class CapturingBuildProvider : IPackBuildProvider
    {
        private readonly string _packageDir;

        public CapturingBuildProvider(string packageDir) => _packageDir = packageDir;

        public string Name => "capturing";
        public bool Installable => true;
        public PackBuildRequest? Request { get; private set; }

        public Task<PackBuildOutcome> BuildAsync(
            PackBuildRequest request,
            IProgress<BuildProgress>? progress,
            Action<string>? log,
            CancellationToken cancellationToken = default)
        {
            Request = request;
            Directory.CreateDirectory(_packageDir);
            var packPath = Path.Combine(_packageDir, "GamePack.dylib");
            var bytes = new byte[] { 0xCF, 0xFA, 0xED, 0xFE, 1, 2, 3, 4, 5, 6, 7, 8 };
            File.WriteAllBytes(packPath, bytes);
            File.WriteAllText(Path.Combine(_packageDir, "GameInfo.json"), "{\"aot\":true,\"packFormat\":\"macho\"}");
            var sha = Convert.ToHexStringLower(SHA256.HashData(bytes));
            return Task.FromResult(new PackBuildOutcome(true, true, packPath, new PackRecord(sha, bytes.Length, "gamepack-macho"),
                null, null, "capturing", RomSha256: null, RomBytes: null));
        }
    }

    [Fact]
    public async Task UpdateAotGateRejectsAPlaceholderBuildAndRestoresTheBasePack()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var baseTitle = BaseTitle;
        var packageDir = Path.Combine(workspace.OutRoot, "packages", baseTitle);
        Directory.CreateDirectory(packageDir);
        var basePackPath = Path.Combine(packageDir, "GamePack.dylib");
        var basePackBytes = new byte[] { 0xCF, 0xFA, 0xED, 0xFE, 42, 42 };
        File.WriteAllBytes(basePackPath, basePackBytes);
        File.WriteAllText(Path.Combine(packageDir, "GameInfo.json"), "{\"aot\":true}");
        var update = UpdateInfo(new byte[] { 1, 2, 3 });
        var contentPath = workspace.UpdateContentZeroPath(baseTitle);
        Directory.CreateDirectory(Path.GetDirectoryName(contentPath)!);
        File.WriteAllBytes(contentPath, new byte[] { 9, 9 });
        var entry = new LibraryEntry
        {
            TitleID = baseTitle,
            DisplayName = "Example Game",
            RomPath = temp.Bytes("base.cci", new byte[] { 1, 2, 3, 4 }),
            Update = update,
            Pack = new PackRecord(Convert.ToHexStringLower(SHA256.HashData(basePackBytes)), basePackBytes.Length, "gamepack-macho"),
            PackPath = basePackPath,
            Build = new BuildArtifact
            {
                BuildCompatVersion = "compat",
                RomSha256 = new string('b', 64),
                RomBytes = 4,
                PackSha256 = Convert.ToHexStringLower(SHA256.HashData(basePackBytes)),
            },
        };
        var provider = new OracleBuildProvider(_ => new PackBuildOutcome(true, false, null, new PackRecord(new string('0', 64), 6, "placeholder"),
            null, null, "fake"));
        var service = new UpdatePackageService(workspace, new PackCli(new ProcessRunner(), "true", Path.Combine(temp.Path, "out")));
        var outcome = await service.BuildAotAsync(provider, entry);
        Assert.False(outcome.Success);
        Assert.Equal("update_aot_gate", outcome.ErrorCode);
        Assert.Contains("interpreter", outcome.ErrorMessage!, StringComparison.OrdinalIgnoreCase);
        // The base GamePack was restored and no AOT state was recorded.
        Assert.Equal(basePackBytes, File.ReadAllBytes(basePackPath));
        Assert.Null(entry.Update!.AotBuiltAt);
        Assert.Equal(basePackPath, entry.PackPath);
        Assert.Equal("compat", entry.Build!.BuildCompatVersion);
    }

    [Fact]
    public async Task UpdateAotGateRejectsANonMachOPack()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var update = UpdateInfo(new byte[] { 1 });
        var contentPath = workspace.UpdateContentZeroPath(BaseTitle);
        Directory.CreateDirectory(Path.GetDirectoryName(contentPath)!);
        File.WriteAllBytes(contentPath, new byte[] { 9 });
        var entry = new LibraryEntry { TitleID = BaseTitle, DisplayName = "Example Game", RomPath = temp.Bytes("base.cci", new byte[] { 1 }), Update = update };
        var packageDir = Path.Combine(workspace.OutRoot, "packages", BaseTitle);
        var provider = new OracleBuildProvider(_ =>
        {
            Directory.CreateDirectory(packageDir);
            File.WriteAllBytes(Path.Combine(packageDir, "GamePack.dylib"), new byte[] { 1, 2, 3, 4, 5 });
            File.WriteAllText(Path.Combine(packageDir, "GameInfo.json"), "{\"aot\":true}");
            return new PackBuildOutcome(true, true, Path.Combine(packageDir, "GamePack.dylib"),
                new PackRecord(new string('a', 64), 5, "gamepack-macho"), null, null, "bad-macho");
        });
        var service = new UpdatePackageService(workspace, new PackCli(new ProcessRunner(), "true", Path.Combine(temp.Path, "out")));
        var outcome = await service.BuildAotAsync(provider, entry);
        Assert.False(outcome.Success);
        Assert.Equal("update_aot_gate", outcome.ErrorCode);
        Assert.Contains("Mach-O", outcome.ErrorMessage!, StringComparison.Ordinal);
        Assert.Null(entry.Update!.AotBuiltAt);
    }

    [Fact]
    public async Task DeployRefusesAnImportedUpdateThatWasNeverAotBuilt()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var rom = temp.Bytes("base.cci", new byte[] { 1, 2, 3 });
        var entry = new LibraryEntry
        {
            TitleID = BaseTitle,
            DisplayName = "Example Game",
            RomPath = rom,
            Update = UpdateInfo(new byte[] { 1, 2, 3 }),
        };
        var pusher = new LauncherGameDataPusher(
            new PushService(new DevPushClient(new FakeProcessRunner(_ => new ProcessResult(0, "{}", string.Empty, false, true)), "devpush")),
            workspace);
        var error = await Assert.ThrowsAsync<LauncherToolException>(() =>
            pusher.CreatePlanAsync(entry, temp.Path, null, CancellationToken.None));
        Assert.Equal("update_not_built", error.Code);
        Assert.Contains("interpreter", error.Hint, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void RemovingAnUpdateForcesTheBasePackToBeRebuilt()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var entry = new LibraryEntry
        {
            TitleID = BaseTitle,
            Update = UpdateInfo(new byte[] { 1 }),
            Build = new BuildArtifact { BuildCompatVersion = "compat", RomSha256 = new string('b', 64), PackSha256 = new string('c', 64) },
        };
        var service = new UpdatePackageService(workspace, new PackCli(new ProcessRunner(), "true", Path.Combine(temp.Path, "out")));
        service.Remove(entry);
        Assert.Null(entry.Update);
        Assert.Null(entry.Build);
    }

    private sealed class OracleBuildProvider : IPackBuildProvider
    {
        private readonly Func<PackBuildRequest, PackBuildOutcome> _build;

        public OracleBuildProvider(Func<PackBuildRequest, PackBuildOutcome> build) => _build = build;

        public string Name => "oracle";
        public bool Installable => true;

        public Task<PackBuildOutcome> BuildAsync(
            PackBuildRequest request,
            IProgress<BuildProgress>? progress,
            Action<string>? log,
            CancellationToken cancellationToken = default) =>
            Task.FromResult(_build(request));
    }

    [Fact]
    public async Task CiaUpdateChangeInvalidatesCurrentData()
    {
        var entry = new LibraryEntry
        {
            TitleID = BaseTitle,
            Update = UpdateInfo(new byte[] { 1, 2, 3 }),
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
            [BaseTitle] = new DeviceGameData(BaseTitle, 10, 20),
        };
        var snapshot = new DeviceDeploySnapshot(new DeviceAppIdentity(true, "short", "1", "pkg"), Array.Empty<string>(), data, marker);
        Assert.True(DeviceDeployPlanner.IsDataCurrent(snapshot, entry, 10));
        entry.Update = null;
        Assert.False(DeviceDeployPlanner.IsDataCurrent(snapshot, entry, 10));
    }
}
