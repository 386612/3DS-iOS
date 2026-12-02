using System.Security.Cryptography;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Tools;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>DLC import/association/push contract (task-7 DLC2).</summary>
public sealed class DlcPackageTests
{
    private const string BaseTitle = "00040000001CC400";
    private const string DlcTitle = "0004008C001CC400";

    private static DlcPackageInfo DlcInfo(byte[] cia) => new()
    {
        DlcTitleID = DlcTitle,
        BaseTitleID = BaseTitle,
        Version = 0,
        ContentCount = 2,
        CiaFileName = DlcTitle + ".cia",
        CiaBytes = cia.Length,
        CiaSha256 = Convert.ToHexStringLower(SHA256.HashData(cia)),
    };

    private static string InspectJson(string dlcTitle = DlcTitle, string baseTitle = BaseTitle) =>
        "{\"path\":\"/tmp/dlc.cia\",\"container\":\"cia\",\"dlcTitleID\":\"" + dlcTitle
        + "\",\"baseTitleID\":\"" + baseTitle + "\",\"version\":0,\"encrypted\":false,"
        + "\"contents\":[{\"index\":0,\"bytes\":16,\"encrypted\":false},{\"index\":1,\"bytes\":8,\"encrypted\":false}]}";

    private static PackCli PackWith(IProcessRunner runner, string root) =>
        new(runner, "3ds2apple-pack", Path.Combine(root, "out"));

    [Fact]
    public void GameInfoWriterRecordsOptionalDlcMetadata()
    {
        var dlc = DlcInfo(new byte[] { 1, 2, 3, 4 });
        var document = DlcGameInfo(dlc);
        var json = JsonSerializer.Serialize(document, ThreeDsTwoApple.Launcher.Core.Util.Json.WriteOptions);
        using var parsed = JsonDocument.Parse(json);
        var block = parsed.RootElement.GetProperty("dlc");
        Assert.Equal(1, block.GetArrayLength());
        var item = block[0];
        Assert.Equal("dlc/" + DlcTitle + ".cia", item.GetProperty("file").GetString());
        Assert.Equal(DlcTitle, item.GetProperty("titleID").GetString());
        Assert.Equal(0, item.GetProperty("version").GetInt64());
        Assert.Equal(4, item.GetProperty("size").GetInt64());
        Assert.Equal(dlc.CiaSha256, item.GetProperty("sha256").GetString());
        Assert.Equal(2, item.GetProperty("contentCount").GetInt64());

        // A game without DLC keeps the exact old manifest (no dlc field at all).
        var without = GameInfoWriter.Build(BaseTitle, "Example Game", null, 1, null, null,
            new string('a', 64), 100, DateTimeOffset.UnixEpoch);
        Assert.DoesNotContain("\"dlc\"", JsonSerializer.Serialize(without, ThreeDsTwoApple.Launcher.Core.Util.Json.WriteOptions), StringComparison.Ordinal);
    }

    private static GameInfoDocument DlcGameInfo(DlcPackageInfo dlc) => GameInfoWriter.Build(
        BaseTitle, "Example Game", "CTR-P-EXAM", 1, null, null, new string('a', 64), 100,
        DateTimeOffset.UnixEpoch, dlc: new[] { dlc });

    [Fact]
    public void RejectsDlcMetadataForAnotherBaseOrANonDlcTitle()
    {
        var dlc = DlcInfo(new byte[] { 1 });
        dlc.BaseTitleID = "0004000000055E00";
        Assert.Throws<ArgumentException>(() => DlcGameInfo(dlc));
        var notDlc = DlcInfo(new byte[] { 1 });
        notDlc.DlcTitleID = "0004000E001CC400";
        Assert.Throws<ArgumentException>(() => DlcGameInfo(notDlc));
    }

    [Fact]
    public async Task PushPlanPushesDlcCiaUnderTheDlcFolder()
    {
        using var temp = new TempDir();
        var rom = temp.Bytes("base.cci", new byte[] { 1, 2, 3 });
        var dlcBytes = new byte[] { 4, 5, 6, 7 };
        var dlc = DlcInfo(dlcBytes);
        var dlcDirectory = Path.Combine(temp.Path, "dlc", BaseTitle);
        Directory.CreateDirectory(dlcDirectory);
        File.WriteAllBytes(Path.Combine(dlcDirectory, dlc.CiaFileName), dlcBytes);
        var plan = await GamePushPlan.CreateAsync(
            temp.Path, BaseTitle, "Example Game", "CTR-P-EXAM", 1, null, rom,
            dlc: new[] { dlc }, dlcDirectory: dlcDirectory, replaceRemoteDlc: true);
        Assert.True(plan.HasDlc);
        Assert.True(plan.ReplaceRemoteDlc);
        Assert.Equal("Documents/Games/" + BaseTitle + "/dlc", plan.RemoteDlcDirectory);
        var file = Assert.Single(plan.Files, entry => entry.RemoteName.StartsWith("dlc/", StringComparison.Ordinal));
        Assert.Equal("dlc/" + DlcTitle + ".cia", file.RemoteName);
        Assert.Equal("Documents/Games/" + BaseTitle + "/dlc/" + DlcTitle + ".cia", file.RemotePath(plan.RemoteDirectory));
        var manifest = await GameInfoWriter.ReadAsync(plan.GameInfoPath);
        Assert.NotNull(manifest);
        var recorded = Assert.Single(manifest!.Dlc!);
        Assert.Equal(DlcTitle, recorded.TitleID);
        Assert.Equal(dlc.CiaSha256, recorded.Sha256);
        Assert.Equal(2, recorded.ContentCount);
    }

    [Fact]
    public async Task PushPlanRejectsChangedOrForeignDlc()
    {
        using var temp = new TempDir();
        var rom = temp.Bytes("base.cci", new byte[] { 1 });
        var dlc = DlcInfo(new byte[] { 1, 2, 3 });
        var directory = Path.Combine(temp.Path, "dlc", BaseTitle);
        Directory.CreateDirectory(directory);
        File.WriteAllBytes(Path.Combine(directory, dlc.CiaFileName), new byte[] { 9, 9 });
        await Assert.ThrowsAsync<LauncherToolException>(() => GamePushPlan.CreateAsync(
            temp.Path, BaseTitle, "Example Game", null, 1, null, rom,
            dlc: new[] { dlc }, dlcDirectory: directory));

        var foreign = DlcInfo(new byte[] { 1 });
        foreign.DlcTitleID = "0004008C00055E00";
        foreign.BaseTitleID = BaseTitle;
        await Assert.ThrowsAsync<LauncherToolException>(() => GamePushPlan.CreateAsync(
            temp.Path, BaseTitle, "Example Game", null, 1, null, rom,
            dlc: new[] { foreign }, dlcDirectory: directory));
    }

    [Fact]
    public async Task DlcServiceImportsAndAssociatesByTheLowTitleBits()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var source = temp.Bytes("decrypted-dlc.cia", new byte[] { 1, 2, 3, 4, 5 });
        var runner = new ScriptedPackRunner { Result = new ProcessResult(0, InspectJson(), string.Empty, false, true) };
        var service = new DlcPackageService(workspace, PackWith(runner, temp.Path));
        var entry = new LibraryEntry { TitleID = BaseTitle, DisplayName = "Example Game" };
        var info = await service.ImportAsync(entry, source);

        Assert.Equal(DlcTitle, info.DlcTitleID);
        Assert.Equal(BaseTitle, info.BaseTitleID);
        Assert.Equal(2, info.ContentCount);
        Assert.True(File.Exists(workspace.DlcCiaPath(BaseTitle, DlcTitle)));
        Assert.Equal(Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(source))), info.CiaSha256);
        var recorded = Assert.Single(entry.Dlc);
        Assert.Equal(DlcTitle, recorded.DlcTitleID);
        Assert.Contains("dlc inspect", string.Join(" ", runner.Requests[0].Arguments), StringComparison.Ordinal);

        // Re-import replaces the same DLC title instead of duplicating it.
        await service.ImportAsync(entry, source);
        Assert.Single(entry.Dlc);
    }

    [Fact]
    public async Task DlcServiceRejectsABaseGameAsDlcAndAForeignBase()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var source = temp.Bytes("base.cia", new byte[] { 1 });
        var entry = new LibraryEntry { TitleID = BaseTitle };
        var notDlc = new ScriptedPackRunner
        {
            Result = new ProcessResult(1, string.Empty, "3ds2apple-pack: base.cia: this is a base game CIA (executable code), not DLC", false, true),
        };
        var service = new DlcPackageService(workspace, PackWith(notDlc, temp.Path));
        var error = await Assert.ThrowsAsync<LauncherToolException>(() => service.ImportAsync(entry, source));
        Assert.Equal("dlc_inspect_failed", error.Code);
        Assert.Contains("not DLC", error.Message, StringComparison.Ordinal);

        var foreign = new ScriptedPackRunner
        {
            Result = new ProcessResult(0, InspectJson(baseTitle: "0004000000055E00"), string.Empty, false, true),
        };
        var service2 = new DlcPackageService(workspace, PackWith(foreign, temp.Path));
        var mismatch = await Assert.ThrowsAsync<LauncherToolException>(() => service2.ImportAsync(entry, source));
        Assert.Equal("dlc_base_mismatch", mismatch.Code);
        Assert.Empty(entry.Dlc);
    }

    [Fact]
    public void DlcTitleRulesMatchTheRuntimeContract()
    {
        Assert.True(DlcPackageService.IsDlcTitle(DlcTitle));
        Assert.False(DlcPackageService.IsDlcTitle("00040000001CC400"));
        Assert.False(DlcPackageService.IsDlcTitle("0004000E001CC400"));
        Assert.True(DlcPackageService.MatchesBaseTitle(DlcTitle, BaseTitle));
        Assert.False(DlcPackageService.MatchesBaseTitle("0004008C00055E00", BaseTitle));
    }

    [Fact]
    public void DlcChangeInvalidatesCurrentData()
    {
        var entry = new LibraryEntry
        {
            TitleID = BaseTitle,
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
        var snapshot = new DeviceDeploySnapshot(new DeviceAppIdentity(true, "short", "1", "pkg"),
            Array.Empty<string>(), data, marker);
        Assert.True(DeviceDeployPlanner.IsDataCurrent(snapshot, entry, 10));

        entry.Dlc.Add(DlcInfo(new byte[] { 1, 2, 3 }));
        Assert.False(DeviceDeployPlanner.IsDataCurrent(snapshot, entry, 10));
        Assert.NotNull(DeviceDeployMarker.BuildRecord(entry)!.DlcSha256);
    }

    private sealed class ScriptedPackRunner : IProcessRunner
    {
        public ProcessResult Result { get; set; } = new(0, "{}", string.Empty, false, true);

        public List<ProcessRequest> Requests { get; } = new();

        public Task<ProcessResult> RunAsync(ProcessRequest request, Action<string>? onStdOutLine = null,
            Action<string>? onStdErrLine = null, CancellationToken cancellationToken = default)
        {
            Requests.Add(request);
            return Task.FromResult(Result);
        }
    }
}
