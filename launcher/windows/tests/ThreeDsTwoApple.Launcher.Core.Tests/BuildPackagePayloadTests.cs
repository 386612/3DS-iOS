using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Tools;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>
/// 0.6 P1-b: schema-v2 .32a export/import orchestration. The pack CLI fixture
/// prints the JSON the Rust CLI prints for update/DLC payloads; the tests assert
/// the launcher-side gating (AOT identity), argument passing, workspace landing,
/// state commit/rollback and the v1 compatibility path.
/// </summary>
public sealed class BuildPackagePayloadTests
{
    private const string TitleID = "0004000000055E00";
    private const string UpdateTitleID = "0004000E00055E00";
    private const string DlcTitleID = "0004008C00055E00";
    private static readonly string PackSha = new string('a', 64);
    private static readonly string UpdateSha = new string('b', 64);
    private static readonly string DlcSha = new string('c', 64);
    private static readonly byte[] UpdateBytes = Encoding.UTF8.GetBytes("decrypted-update-cia-bytes");
    private static readonly byte[] DlcBytes = Encoding.UTF8.GetBytes("decrypted-dlc-cia-bytes");

    private static string Sha256(byte[] bytes) => Convert.ToHexStringLower(SHA256.HashData(bytes));

    // --- manifest reader ----------------------------------------------------

    private static string BuildManifestJson(
        int schemaVersion = 2,
        bool includeUpdate = true,
        bool includeDlc = true,
        string? updateAotPackSha = null,
        string? dlcFile = null)
    {
        var manifest = new Dictionary<string, object?>
        {
            ["format"] = "3ds2apple-build",
            ["schemaVersion"] = schemaVersion,
            ["titleID"] = TitleID,
            ["displayName"] = "Example Game",
            ["productCode"] = "CTR-T-EXMP",
            ["aotVersion"] = 1,
            ["appVersion"] = "0.6.0",
            ["builtAt"] = "2026-01-31T12:34:56Z",
            ["platform"] = "linux",
            ["buildOptions"] = new Dictionary<string, object?>
            {
                ["optLevel"] = "O2",
                ["lto"] = false,
                ["fastMath"] = false,
            },
            ["pack"] = new Dictionary<string, object?>
            {
                ["file"] = "GamePack-" + TitleID + ".dylib",
                ["bytes"] = 4096,
                ["sha256"] = PackSha,
                ["format"] = "gamepack-macho",
                ["abiVersion"] = 1,
            },
            ["gameInfoSha256"] = new string('d', 64),
            ["rom"] = new Dictionary<string, object?>
            {
                ["included"] = true,
                ["file"] = "GameRom.cci",
                ["bytes"] = 9,
                ["sha256"] = new string('e', 64),
            },
            ["sourceLauncher"] = new Dictionary<string, object?> { ["os"] = "linux", ["version"] = "0.6.0" },
        };
        // The payload fields are written for every schema so the reader's
        // "v1 must not carry v2 fields" rule can be tested.
        if (includeUpdate)
        {
            manifest["update"] = new Dictionary<string, object?>
            {
                ["included"] = true,
                ["file"] = "update.cia",
                ["titleID"] = UpdateTitleID,
                ["version"] = 4224,
                ["contentCount"] = 1,
                ["contentZeroBytes"] = 512,
                ["bytes"] = UpdateBytes.Length,
                ["sha256"] = UpdateSha,
                ["aotPackSha256"] = updateAotPackSha ?? PackSha,
            };
        }
        if (includeDlc)
        {
            manifest["dlc"] = new object[]
            {
                new Dictionary<string, object?>
                {
                    ["file"] = dlcFile ?? "dlc/" + DlcTitleID + ".cia",
                    ["titleID"] = DlcTitleID,
                    ["version"] = 0,
                    ["contentCount"] = 1,
                    ["bytes"] = DlcBytes.Length,
                    ["sha256"] = DlcSha,
                },
            };
        }
        return JsonSerializer.Serialize(manifest);
    }

    private static string BuildPackageFile(TempDir temp, string manifestJson, bool includePayload = true)
    {
        var path = Path.Combine(temp.Path, TitleID + "-Example Game.32a");
        using var archive = ZipFile.Open(path, ZipArchiveMode.Create);
        WriteEntry(archive, "manifest.json", manifestJson);
        WriteEntry(archive, "GamePack-" + TitleID + ".dylib", "fake-dylib");
        WriteEntry(archive, "GameInfo.json", "{}");
        WriteEntry(archive, "GameRom.cci", "rom-bytes");
        if (includePayload)
        {
            WriteBytes(archive, "update.cia", UpdateBytes);
            WriteBytes(archive, "dlc/" + DlcTitleID + ".cia", DlcBytes);
        }
        return path;
    }

    private static void WriteEntry(ZipArchive archive, string name, string text)
    {
        var entry = archive.CreateEntry(name);
        using var writer = new StreamWriter(entry.Open(), new UTF8Encoding(false));
        writer.Write(text);
    }

    private static void WriteBytes(ZipArchive archive, string name, byte[] bytes)
    {
        var entry = archive.CreateEntry(name);
        using var stream = entry.Open();
        stream.Write(bytes);
    }

    [Fact]
    public void ReadsASchemaV2ManifestWithUpdateAndDlc()
    {
        using var temp = new TempDir();
        var package = BuildPackageFile(temp, BuildManifestJson());

        Assert.True(BuildPackageManifestReader.TryRead(package, out var manifest, out var error), error);
        Assert.NotNull(manifest);
        Assert.Equal(2, manifest!.SchemaVersion);
        Assert.True(manifest.HasPayload);
        Assert.NotNull(manifest.Update);
        Assert.Equal(UpdateTitleID, manifest.Update!.TitleID);
        Assert.Equal(4224, manifest.Update.Version);
        Assert.Equal(PackSha, manifest.Update.AotPackSha256);
        Assert.Single(manifest.Dlc!);
        Assert.Equal("dlc/" + DlcTitleID + ".cia", manifest.Dlc![0].File);
        Assert.Equal(UpdateBytes.Length + DlcBytes.Length, manifest.PayloadBytes);
    }

    [Theory]
    [InlineData(2, false, false, null)]           // v2 without payload
    [InlineData(1, true, true, null)]             // v1 must not carry v2 payload fields
    [InlineData(2, true, false, "f")]             // update identity not the pack
    public void RejectsInconsistentSchemaV2Manifests(int schemaVersion, bool includeUpdate, bool includeDlc, string? aotMarker)
    {
        using var temp = new TempDir();
        var aot = aotMarker is null ? PackSha : new string('f', 64);
        var package = BuildPackageFile(
            temp,
            BuildManifestJson(schemaVersion, includeUpdate, includeDlc, aot),
            includePayload: includeUpdate || includeDlc);

        Assert.False(BuildPackageManifestReader.TryRead(package, out var manifest, out var error));
        Assert.Null(manifest);
        Assert.False(string.IsNullOrWhiteSpace(error));
    }

    [Fact]
    public void ReadsAndValidatesDlcFileNames()
    {
        using var temp = new TempDir();
        var good = BuildPackageFile(temp, BuildManifestJson(updateAotPackSha: PackSha));
        Assert.True(BuildPackageManifestReader.TryRead(good, out _, out var error), error);

        using var badTemp = new TempDir();
        var bad = BuildPackageFile(badTemp, BuildManifestJson(dlcFile: "dlc/0004008C0011C500.cia"));
        Assert.False(BuildPackageManifestReader.TryRead(bad, out _, out var badError));
        Assert.Contains("dlc", badError, StringComparison.OrdinalIgnoreCase);
    }

    // --- CLI JSON parsing ---------------------------------------------------

    private const string ExportJsonV2 = """
        {
          "outputDir": "/tmp/builds",
          "builds": [
            {
              "titleID": "0004000000055E00",
              "displayName": "Example Game",
              "path": "/tmp/builds/example.32a",
              "bytes": 123456,
              "sha256": "1111111111111111111111111111111111111111111111111111111111111111",
              "romIncluded": true,
              "updateIncluded": true,
              "updateVersion": 4224,
              "dlcCount": 1,
              "dlcBytes": 3210,
              "packBytes": 4096,
              "packSha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "warnings": []
            }
          ],
          "errors": []
        }
        """;

    internal const string ImportJsonV2 = """
        {
          "imported": {
            "titleID": "0004000000055E00",
            "displayName": "Example Game",
            "path": "/tmp/example.32a",
            "packageDir": "PACKAGE_DIR",
            "packBytes": 4096,
            "packSha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "romIncluded": true,
            "replaced": false,
            "update": {
              "included": true,
              "file": "update.cia",
              "titleID": "0004000E00055E00",
              "version": 4224,
              "contentCount": 1,
              "contentZeroBytes": 512,
              "bytes": 24,
              "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              "aotPackSha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            },
            "dlc": [
              {
                "file": "dlc/0004008C00055E00.cia",
                "titleID": "0004008C00055E00",
                "version": 0,
                "contentCount": 1,
                "bytes": 22,
                "sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
              }
            ],
            "dlcBytes": 22,
            "warnings": []
          }
        }
        """;

    [Fact]
    public async Task PackCliParsesTheSchemaV2ExportAndImportJson()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var runner = new FakeProcessRunner(request =>
            request.Arguments.Contains("import")
                ? new ProcessResult(0, ImportJsonV2.Replace("PACKAGE_DIR", Path.Combine(temp.Path, "packages", TitleID)), string.Empty, false, true)
                : new ProcessResult(0, ExportJsonV2.Replace("/tmp/builds", temp.Path), string.Empty, false, true));
        var cli = new PackCli(runner, "3ds2apple-pack", workspace.OutRoot);

        var export = await cli.ExportBuildsAsync(
            new[] { TitleID }, temp.Path, "0.6.0", "0.6.0", null, null, "O2", false, false,
            Array.Empty<string>(), null, null, Array.Empty<string>());
        Assert.True(export.Ok);
        var build = Assert.Single(export.Packages);
        Assert.True(build.UpdateIncluded);
        Assert.Equal(4224, build.UpdateVersion);
        Assert.Equal(1, build.DlcCount);
        Assert.Equal(3210, build.DlcBytes);

        var import = await cli.ImportBuildAsync(Path.Combine(temp.Path, "example.32a"), false);
        Assert.True(import.Ok);
        var imported = import.Package!;
        Assert.True(imported.HasPayload);
        Assert.Equal(UpdateTitleID, imported.Update!.TitleID);
        Assert.Equal(4224, imported.Update.Version);
        Assert.Equal(PackSha, imported.Update.AotPackSha256);
        Assert.Single(imported.DlcEntries);
        Assert.Equal(DlcTitleID, imported.DlcEntries[0].TitleID);
        Assert.Equal(22, imported.DlcBytes);
    }

    [Fact]
    public async Task ExportBuildsPassesThePayloadFlagsToTheCli()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        var runner = new FakeProcessRunner(_ => new ProcessResult(0, "{}", string.Empty, false, true));
        var cli = new PackCli(runner, "3ds2apple-pack", workspace.OutRoot);

        await cli.ExportBuildsAsync(
            new[] { TitleID }, temp.Path, "0.6.0", "0.6.0", null, null, "O2", false, false,
            Array.Empty<string>(),
            "/tmp/update.cia", UpdateTitleID + ":4224:" + UpdateSha, new[] { "/tmp/dlc.cia" });

        var arguments = Assert.Single(runner.Requests).Arguments.ToList();
        Assert.Equal("/tmp/update.cia", arguments[arguments.IndexOf("--update") + 1]);
        Assert.Equal(UpdateTitleID + ":4224:" + UpdateSha, arguments[arguments.IndexOf("--aot-update") + 1]);
        Assert.Equal("/tmp/dlc.cia", arguments[arguments.IndexOf("--dlc") + 1]);
    }

    // --- service export gating ---------------------------------------------

    private static (LauncherWorkspace Workspace, PackCli Cli, FakeProcessRunner Runner) CreateService(
        TempDir temp, Func<ProcessRequest, ProcessResult> handler)
    {
        var workspace = LauncherWorkspace.Open(temp.Path);
        var runner = new FakeProcessRunner(handler);
        var cli = new PackCli(runner, "3ds2apple-pack", workspace.OutRoot);
        return (workspace, cli, runner);
    }

    private static void SeedEntry(
        LauncherWorkspace workspace,
        bool updateImported,
        bool updateBuilt,
        bool withDlc)
    {
        var entry = new LibraryEntry
        {
            TitleID = TitleID,
            DisplayName = "Example Game",
            State = "built",
            Pack = new PackRecord(PackSha, 4096, "macho"),
            PackPath = Path.Combine(workspace.OutRoot, "packages", TitleID, "GamePack.dylib"),
            BuiltAt = DateTimeOffset.UtcNow,
            Build = new BuildArtifact { RomSha256 = new string('e', 64), RomBytes = 2048 },
        };
        if (updateImported)
        {
            var updatePath = workspace.UpdateCiaPath(TitleID);
            Directory.CreateDirectory(Path.GetDirectoryName(updatePath)!);
            File.WriteAllBytes(updatePath, UpdateBytes);
            entry.Update = new UpdatePackageInfo
            {
                BaseTitleID = TitleID,
                UpdateTitleID = UpdateTitleID,
                Version = 4224,
                ContentCount = 1,
                CiaFileName = "update.cia",
                CiaBytes = UpdateBytes.Length,
                CiaSha256 = Sha256(UpdateBytes),
                ContentZeroBytes = 512,
                AotPackSha256 = updateBuilt ? PackSha : null,
            };
        }
        if (withDlc)
        {
            var dlcPath = workspace.DlcCiaPath(TitleID, DlcTitleID);
            Directory.CreateDirectory(Path.GetDirectoryName(dlcPath)!);
            File.WriteAllBytes(dlcPath, DlcBytes);
            entry.Dlc.Add(new DlcPackageInfo
            {
                DlcTitleID = DlcTitleID,
                BaseTitleID = TitleID,
                Version = 0,
                ContentCount = 1,
                CiaFileName = DlcTitleID + ".cia",
                CiaBytes = DlcBytes.Length,
                CiaSha256 = Sha256(DlcBytes),
            });
        }
        workspace.Upsert(entry);
        workspace.SaveState();
    }

    private static string ExportJsonWithPayload(string outputDir) =>
        ExportJsonV2.Replace("/tmp/builds", outputDir);

    [Fact]
    public async Task ExportCarriesTheUpdateBuiltPayloadAndTheDlc()
    {
        using var temp = new TempDir();
        var (workspace, cli, runner) = CreateService(temp, _ => new ProcessResult(0, ExportJsonWithPayload(temp.Path), string.Empty, false, true));
        SeedEntry(workspace, updateImported: true, updateBuilt: true, withDlc: true);
        var service = new BuildPackageService(workspace, cli);

        var outcome = await service.ExportAsync(new[] { TitleID }, compatibility: null, includePayload: true);

        Assert.True(outcome.Ok, outcome.Error);
        var build = Assert.Single(outcome.Packages);
        Assert.True(build.UpdateIncluded);
        var arguments = Assert.Single(runner.Requests).Arguments.ToList();
        Assert.Equal(workspace.UpdateCiaPath(TitleID), arguments[arguments.IndexOf("--update") + 1]);
        Assert.Equal(UpdateTitleID + ":4224:" + Sha256(UpdateBytes), arguments[arguments.IndexOf("--aot-update") + 1]);
        Assert.Equal(workspace.DlcCiaPath(TitleID, DlcTitleID), arguments[arguments.IndexOf("--dlc") + 1]);
        Assert.Empty(outcome.WarningList);
    }

    [Fact]
    public async Task ExportOmitsAnUpdateThatIsNotThePackSourceButKeepsTheDlc()
    {
        using var temp = new TempDir();
        var (workspace, cli, runner) = CreateService(temp, _ => new ProcessResult(0, ExportJsonV2.Replace("/tmp/builds", temp.Path), string.Empty, false, true));
        SeedEntry(workspace, updateImported: true, updateBuilt: false, withDlc: true);
        var service = new BuildPackageService(workspace, cli);

        var outcome = await service.ExportAsync(new[] { TitleID }, compatibility: null, includePayload: true);

        Assert.True(outcome.Ok, outcome.Error);
        var arguments = Assert.Single(runner.Requests).Arguments.ToList();
        Assert.DoesNotContain("--update", arguments);
        Assert.DoesNotContain("--aot-update", arguments);
        Assert.Contains("--dlc", arguments);
        Assert.Contains(outcome.WarningList, warning => warning.Contains("not the source of the current GamePack"));
    }

    [Fact]
    public async Task ExportWithoutPayloadKeepsTheLegacyV1Arguments()
    {
        using var temp = new TempDir();
        var (workspace, cli, runner) = CreateService(temp, _ => new ProcessResult(0, ExportJsonV2.Replace("/tmp/builds", temp.Path), string.Empty, false, true));
        SeedEntry(workspace, updateImported: true, updateBuilt: true, withDlc: true);
        var service = new BuildPackageService(workspace, cli);

        var outcome = await service.ExportAsync(new[] { TitleID }, compatibility: null);

        Assert.True(outcome.Ok, outcome.Error);
        var arguments = Assert.Single(runner.Requests).Arguments;
        Assert.DoesNotContain("--update", arguments);
        Assert.DoesNotContain("--aot-update", arguments);
        Assert.DoesNotContain("--dlc", arguments);
    }

    [Fact]
    public async Task ExportPayloadNeedsExactlyOneExplicitTitle()
    {
        using var temp = new TempDir();
        var (workspace, cli, _) = CreateService(temp, _ => new ProcessResult(0, ExportJsonV2.Replace("/tmp/builds", temp.Path), string.Empty, false, true));
        SeedEntry(workspace, updateImported: true, updateBuilt: true, withDlc: false);
        var service = new BuildPackageService(workspace, cli);

        var outcome = await service.ExportAsync(
            new[] { TitleID, "0004000000055E01" }, compatibility: null, includePayload: true);

        Assert.False(outcome.Ok);
        Assert.Contains("exactly one game", outcome.Error);
    }

    [Fact]
    public async Task ExportFailsWhenTheWorkspaceUpdateFileIsMissing()
    {
        using var temp = new TempDir();
        var (workspace, cli, _) = CreateService(temp, _ => new ProcessResult(0, ExportJsonV2.Replace("/tmp/builds", temp.Path), string.Empty, false, true));
        SeedEntry(workspace, updateImported: true, updateBuilt: true, withDlc: false);
        File.Delete(workspace.UpdateCiaPath(TitleID));
        var service = new BuildPackageService(workspace, cli);

        var outcome = await service.ExportAsync(new[] { TitleID }, compatibility: null, includePayload: true);

        Assert.False(outcome.Ok);
        Assert.Contains("missing from the workspace", outcome.Error);
    }

    [Fact]
    public void EstimatePayloadFollowsTheAotIdentity()
    {
        using var temp = new TempDir();
        var workspace = LauncherWorkspace.Open(temp.Path);
        SeedEntry(workspace, updateImported: true, updateBuilt: true, withDlc: true);
        var built = BuildPackageService.EstimatePayload(workspace.Find(TitleID));
        Assert.True(built.HasPayload);
        Assert.True(built.UpdateEligible);
        Assert.Equal(UpdateBytes.Length, built.UpdateBytes);
        Assert.Equal(1, built.DlcCount);
        Assert.Equal(UpdateBytes.Length + DlcBytes.Length, built.PayloadBytes);

        SeedEntry(workspace, updateImported: true, updateBuilt: false, withDlc: false);
        var notBuilt = BuildPackageService.EstimatePayload(workspace.Find(TitleID));
        Assert.False(notBuilt.HasPayload);
        Assert.False(notBuilt.UpdateEligible);
        Assert.True(notBuilt.UpdateImported);
        Assert.Equal(0, notBuilt.UpdateBytes);
    }

    // --- service import landing --------------------------------------------

    private static (LauncherWorkspace Workspace, PackCli Cli, FakeProcessRunner Runner, string PackageDir) CreateImportService(
        TempDir temp,
        Func<ImportedJsonContext, string> importJson)
    {
        var packageDir = Path.Combine(temp.Path, "packages", TitleID);
        var workspace = LauncherWorkspace.Open(temp.Path);
        var runner = new FakeProcessRunner(request =>
        {
            if (request.Arguments.Contains("import"))
            {
                return new ProcessResult(0, importJson(new ImportedJsonContext(packageDir)), string.Empty, false, true);
            }
            if (request.Arguments.Contains("list"))
            {
                return new ProcessResult(0, PackageListJson(packageDir), string.Empty, false, true);
            }
            return new ProcessResult(1, string.Empty, "unexpected command", false, true);
        });
        var cli = new PackCli(runner, "3ds2apple-pack", workspace.OutRoot);
        return (workspace, cli, runner, packageDir);
    }

    private sealed record ImportedJsonContext(string PackageDir);

    private static string PackageListJson(string packageDir) => $$"""
        {
          "packages": [
            {
              "titleID": "{{TitleID}}",
              "displayName": "Example Game",
              "productCode": "CTR-T-EXMP",
              "aotVersion": 1,
              "state": "built",
              "pack": { "sha256": "{{PackSha}}", "bytes": 4096, "format": "macho" },
              "issues": [],
              "coverPath": "{{packageDir}}/cover.png"
            }
          ],
          "errors": []
        }
        """;

    /// <summary>Write the package-directory payload copies the pack CLI leaves after import.</summary>
    private static void WritePackagePayloadCopies(string packageDir, byte[] update, byte[] dlc)
    {
        Directory.CreateDirectory(packageDir);
        Directory.CreateDirectory(Path.Combine(packageDir, "dlc"));
        File.WriteAllBytes(Path.Combine(packageDir, "update.cia"), update);
        File.WriteAllBytes(Path.Combine(packageDir, "dlc", DlcTitleID + ".cia"), dlc);
        File.WriteAllText(Path.Combine(packageDir, "GamePack.dylib"), "fake-dylib");
        File.WriteAllText(Path.Combine(packageDir, "GameInfo.json"), "{}");
    }

    private static string ImportJsonWith(
        string packageDir,
        bool includeUpdate = true,
        bool includeDlc = true,
        string? updateSha = null,
        string? dlcSha = null)
    {
        var update = includeUpdate
            ? $$"""
              "update": {
                "included": true,
                "file": "update.cia",
                "titleID": "{{UpdateTitleID}}",
                "version": 4224,
                "contentCount": 1,
                "contentZeroBytes": 512,
                "bytes": {{UpdateBytes.Length}},
                "sha256": "{{updateSha ?? Sha256(UpdateBytes)}}",
                "aotPackSha256": "{{PackSha}}"
              },
              """
            : string.Empty;
        var dlc = includeDlc
            ? $$"""
              "dlc": [
                {
                  "file": "dlc/{{DlcTitleID}}.cia",
                  "titleID": "{{DlcTitleID}}",
                  "version": 0,
                  "contentCount": 1,
                  "bytes": {{DlcBytes.Length}},
                  "sha256": "{{dlcSha ?? Sha256(DlcBytes)}}"
                }
              ],
              "dlcBytes": {{DlcBytes.Length}},
              """
            : string.Empty;
        var packageDirJson = JsonSerializer.Serialize(packageDir);
        return $$"""
            {
              "imported": {
                "titleID": "{{TitleID}}",
                "displayName": "Example Game",
                "path": "/tmp/example.32a",
                "packageDir": {{packageDirJson}},
                "packBytes": 4096,
                "packSha256": "{{PackSha}}",
                "romIncluded": true,
                "replaced": false,
                {{update}}
                {{dlc}}
                "warnings": []
              }
            }
            """;
    }

    [Fact]
    public async Task ImportV2MovesThePayloadIntoTheWorkspaceAndDropsThePackageCopies()
    {
        using var temp = new TempDir();
        var (workspace, cli, _, packageDir) = CreateImportService(temp, context => ImportJsonWith(context.PackageDir));
        WritePackagePayloadCopies(packageDir, UpdateBytes, DlcBytes);
        var service = new BuildPackageService(workspace, cli);
        var packageFile = temp.Bytes(TitleID + "-Example Game.32a", new byte[] { 1, 2, 3 });

        var outcome = await service.ImportAsync(packageFile, replace: false, currentCompatibility: null);

        Assert.True(outcome.Ok, outcome.Error);
        Assert.NotNull(outcome.Payload);
        Assert.True(outcome.Payload!.UpdateLanded);
        Assert.Equal(1, outcome.Payload.DlcFiles);
        Assert.Equal(UpdateBytes.Length + DlcBytes.Length, outcome.Payload.PayloadBytes);

        var entry = workspace.Find(TitleID);
        Assert.NotNull(entry);
        Assert.NotNull(entry!.Update);
        Assert.Equal(UpdateTitleID, entry.Update!.UpdateTitleID);
        Assert.Equal(4224u, entry.Update.Version);
        Assert.Equal(Sha256(UpdateBytes), entry.Update.CiaSha256);
        Assert.Equal(PackSha, entry.Update.AotPackSha256);
        Assert.Single(entry.Dlc);
        Assert.Equal(DlcTitleID, entry.Dlc[0].DlcTitleID);

        Assert.True(File.Exists(workspace.UpdateCiaPath(TitleID)));
        Assert.Equal(UpdateBytes, File.ReadAllBytes(workspace.UpdateCiaPath(TitleID)));
        Assert.Equal(DlcBytes, File.ReadAllBytes(workspace.DlcCiaPath(TitleID, DlcTitleID)));
        // The workspace is the single copy: the package-directory copies are gone.
        Assert.False(File.Exists(Path.Combine(packageDir, "update.cia")));
        Assert.False(File.Exists(Path.Combine(packageDir, "dlc", DlcTitleID + ".cia")));

        // The state (including the payload association) survives a restart.
        var reopened = LauncherWorkspace.Open(temp.Path);
        var reloaded = reopened.Find(TitleID);
        Assert.NotNull(reloaded);
        Assert.NotNull(reloaded!.Update);
        Assert.Single(reloaded.Dlc);
    }

    [Fact]
    public async Task ImportV2PayloadHashMismatchRollsBackTheWorkspaceAndState()
    {
        using var temp = new TempDir();
        // The CLI fixture claims a wrong update hash; the real package copy differs.
        var (workspace, cli, _, packageDir) = CreateImportService(temp,
            context => ImportJsonWith(context.PackageDir, updateSha: new string('f', 64)));
        WritePackagePayloadCopies(packageDir, UpdateBytes, DlcBytes);
        var service = new BuildPackageService(workspace, cli);
        var packageFile = temp.Bytes(TitleID + "-Example Game.32a", new byte[] { 1, 2, 3 });

        var outcome = await service.ImportAsync(packageFile, replace: false, currentCompatibility: null);

        Assert.False(outcome.Ok);
        Assert.Contains("could not be moved", outcome.Error);
        Assert.Null(workspace.Find(TitleID));
        Assert.False(File.Exists(workspace.UpdateCiaPath(TitleID)));
        Assert.False(File.Exists(workspace.DlcCiaPath(TitleID, DlcTitleID)));
        // The package-directory copies are kept, so the import can be retried.
        Assert.True(File.Exists(Path.Combine(packageDir, "update.cia")));
        Assert.True(File.Exists(Path.Combine(packageDir, "dlc", DlcTitleID + ".cia")));
    }

    [Fact]
    public async Task FailedV2ImportKeepsThePreviousLibraryEntry()
    {
        using var temp = new TempDir();
        var (workspace, cli, _, packageDir) = CreateImportService(temp,
            context => ImportJsonWith(context.PackageDir, updateSha: new string('f', 64)));
        WritePackagePayloadCopies(packageDir, UpdateBytes, DlcBytes);
        var previous = new LibraryEntry
        {
            TitleID = TitleID,
            DisplayName = "Previous Name",
            State = "built",
        };
        workspace.Upsert(previous);
        workspace.SaveState();
        var service = new BuildPackageService(workspace, cli);
        var packageFile = temp.Bytes(TitleID + "-Example Game.32a", new byte[] { 1, 2, 3 });

        var outcome = await service.ImportAsync(packageFile, replace: true, currentCompatibility: null);

        Assert.False(outcome.Ok);
        var kept = workspace.Find(TitleID);
        Assert.NotNull(kept);
        Assert.Equal("Previous Name", kept!.DisplayName);
        Assert.Null(kept.Update);
        Assert.Empty(kept.Dlc);
    }

    [Fact]
    public async Task ImportV1KeepsTheExistingUpdateAndDlcAssociation()
    {
        using var temp = new TempDir();
        var (workspace, cli, _, packageDir) = CreateImportService(temp,
            context => ImportJsonWith(context.PackageDir, includeUpdate: false, includeDlc: false));
        Directory.CreateDirectory(packageDir);
        File.WriteAllText(Path.Combine(packageDir, "GamePack.dylib"), "fake-dylib");
        File.WriteAllText(Path.Combine(packageDir, "GameInfo.json"), "{}");
        SeedEntry(workspace, updateImported: true, updateBuilt: true, withDlc: true);
        var updateBefore = workspace.Find(TitleID)!.Update!.CiaSha256;
        var service = new BuildPackageService(workspace, cli);
        var packageFile = temp.Bytes(TitleID + "-Example Game.32a", new byte[] { 1, 2, 3 });

        var outcome = await service.ImportAsync(packageFile, replace: true, currentCompatibility: null);

        Assert.True(outcome.Ok, outcome.Error);
        Assert.Null(outcome.Payload);
        var entry = workspace.Find(TitleID);
        Assert.NotNull(entry);
        Assert.Equal(updateBefore, entry!.Update!.CiaSha256);
        Assert.Single(entry.Dlc);
        Assert.True(File.Exists(workspace.UpdateCiaPath(TitleID)));
    }
}
