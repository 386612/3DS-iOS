using System.Security.Cryptography;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Deploy;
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
        var provider = new CapturingBuildProvider();
        var service = new UpdatePackageService(workspace, new PackCli(new ProcessRunner(), "true", Path.Combine(temp.Path, "out")));
        var outcome = await service.BuildAotAsync(provider, entry);
        Assert.True(outcome.Success);
        Assert.NotNull(provider.Request);
        Assert.Equal(BaseTitle, provider.Request!.TitleID);
        Assert.Equal(contentPath, provider.Request.RomPath);
        Assert.Equal("Example Game", provider.Request.DisplayName);
        Assert.NotNull(entry.Update.AotBuiltAt);
    }

    private sealed class CapturingBuildProvider : IPackBuildProvider
    {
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
            return Task.FromResult(new PackBuildOutcome(true, true, "/tmp/pack.dylib", null, null, null, "capturing"));
        }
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
