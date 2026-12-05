using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Signing;
using ThreeDsTwoApple.Launcher.Core.Tools;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>
/// 0.6 P1-c: single-game IPA bundle data (decrypted update + data-only DLC under
/// GameData/&lt;TITLEID&gt;), the 0.6+ shell-template gate, the size thresholds,
/// the .part atomic write and the extended structure gate.
/// </summary>
public sealed class SingleGameIpaPayloadTests
{
    private const string TitleId = "0004000000055E00";
    private const string UpdateTitleID = "0004000E00055E00";
    private const string DlcTitleID = "0004008C00055E00";
    private static readonly byte[] MachOMagic = { 0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0 };
    private static readonly byte[] FakeRom = { 0x4E, 0x43, 0x53, 0x44, 0x01, 0x02, 0x03, 0x04 };
    private static readonly byte[] UpdateBytes = Encoding.UTF8.GetBytes("decrypted-update-cia");
    private static readonly byte[] DlcBytes = Encoding.UTF8.GetBytes("decrypted-dlc-cia");

    private static string Sha256(byte[] bytes) => Convert.ToHexStringLower(SHA256.HashData(bytes));

    private static void AddBytes(ZipArchive archive, string name, byte[] content, int mode)
    {
        var entry = archive.CreateEntry(name, CompressionLevel.Optimal);
        entry.ExternalAttributes = mode << 16;
        using var stream = entry.Open();
        stream.Write(content);
    }

    private static void AddText(ZipArchive archive, string name, string content)
    {
        var entry = archive.CreateEntry(name, CompressionLevel.Optimal);
        entry.ExternalAttributes = 0x81A4 << 16;
        using var writer = new StreamWriter(entry.Open(), new UTF8Encoding(false));
        writer.Write(content);
    }

    /// <summary>Minimal synthetic shell template; <paramref name="version"/> drives the 0.6 gate.</summary>
    private static string BuildTemplate(TempDir temp, string version = "0.6.0", bool withGameData = false)
    {
        var ipaPath = Path.Combine(temp.Path, "template-" + version + ".ipa");
        using var archive = ZipFile.Open(ipaPath, ZipArchiveMode.Create);
        AddText(archive, "Payload/demo.app/Info.plist",
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>"
            + "<key>CFBundleShortVersionString</key><string>" + version + "</string>"
            + "<key>CFBundleVersion</key><string>1</string></dict></plist>");
        AddText(archive, "Payload/demo.app/GameCatalog.json", "{\"schemaVersion\":2,\"games\":[]}");
        AddBytes(archive, "Payload/demo.app/demo", MachOMagic, 0x81ED);
        if (withGameData)
        {
            AddBytes(archive, "Payload/demo.app/GameData/" + TitleId + "/stale.cia", new byte[] { 1, 2, 3 }, 0x81A4);
        }
        return ipaPath;
    }

    private static FakeProcessRunner CatalogRunner()
    {
        return new FakeProcessRunner(request =>
        {
            var catalogOut = request.Arguments.SkipWhile(argument => argument != "--catalog-out").Skip(1).FirstOrDefault();
            if (catalogOut is not null)
            {
                File.WriteAllText(catalogOut, CatalogJson());
            }
            return new ProcessResult(0, string.Empty, string.Empty, false, true);
        });
    }

    private static string CatalogJson()
    {
        var game = new
        {
            titleID = TitleId,
            displayName = "Demo",
            productCode = "CTR-P-DEMO",
            aot = true,
            aotVersion = 1,
            packFile = "Frameworks/GamePack-" + TitleId + ".dylib",
            packABIVersion = 1,
        };
        return JsonSerializer.Serialize(new { schemaVersion = 2, games = new[] { game } });
    }

    private static SingleGameIpaBundlePayload Payload(TempDir temp, byte[]? updateBytes = null, byte[]? dlcBytes = null, string updateTitle = UpdateTitleID, string dlcTitle = DlcTitleID)
    {
        var update = updateBytes ?? UpdateBytes;
        var dlc = dlcBytes ?? DlcBytes;
        var updatePath = temp.Bytes("update.cia", update);
        var dlcPath = temp.Bytes("dlc.cia", dlc);
        return new SingleGameIpaBundlePayload(
            new SingleGameIpaUpdateFile(updatePath, updateTitle, 4224, update.Length, Sha256(update)),
            new[]
            {
                new SingleGameIpaDlcFile(dlcPath, dlcTitle, 0, dlc.Length, Sha256(dlc)),
            });
    }

    private static (SingleGameIpaExporter Exporter, string PackPath) Exporter(TempDir temp)
    {
        var packPath = temp.Bytes("GamePack.dylib", MachOMagic);
        return (new SingleGameIpaExporter(new PackCli(CatalogRunner(), "pack", Path.Combine(temp.Path, "out"))), packPath);
    }

    [Fact]
    public async Task EmbedsUpdateAndDlcIntoTheSchemaV2Bundle()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp);
        var (exporter, packPath) = Exporter(temp);
        var payload = Payload(temp);
        var rom = temp.Bytes("Example Game.cci", FakeRom);
        var outputDir = Path.Combine(temp.Path, "exports");

        var result = await exporter.ExportAsync(
            template,
            new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null,
            rom,
            "0.6.0",
            outputDir,
            bundlePayload: payload);

        Assert.True(result.Ok, result.Error);
        Assert.True(result.UpdateIncluded);
        Assert.Equal(1, result.DlcCount);
        Assert.Equal(payload.PayloadBytes, result.BundleDataBytes);
        Assert.True(result.EstimatedBytes > 0);
        Assert.True(File.Exists(result.IpaPath));
        Assert.Empty(Directory.GetFiles(outputDir, "*.part"));

        var verification = SingleGameIpaExporter.VerifyStructure(result.IpaPath!, TitleId);
        Assert.True(verification.Ok, verification.Error);

        using var archive = ZipFile.OpenRead(result.IpaPath!);
        var appRoot = "Payload/demo.app/";
        var updateEntry = archive.GetEntry(appRoot + SingleGameIpaExporter.UpdateRelativePath(TitleId));
        Assert.NotNull(updateEntry);
        using (var stream = updateEntry!.Open())
        using (var memory = new MemoryStream())
        {
            stream.CopyTo(memory);
            Assert.Equal(UpdateBytes, memory.ToArray());
        }
        var dlcEntry = archive.GetEntry(appRoot + SingleGameIpaExporter.DlcRelativePath(TitleId, DlcTitleID));
        Assert.NotNull(dlcEntry);
        using (var stream = dlcEntry!.Open())
        using (var memory = new MemoryStream())
        {
            stream.CopyTo(memory);
            Assert.Equal(DlcBytes, memory.ToArray());
        }

        using var reader = new StreamReader(archive.GetEntry(appRoot + "GameCatalog.json")!.Open());
        using var catalog = JsonDocument.Parse(reader.ReadToEnd());
        var game = catalog.RootElement.GetProperty("games")[0];
        Assert.Equal("GameData/" + TitleId + "/update.cia", game.GetProperty("updateFile").GetString());
        Assert.True(game.GetProperty("updateAOT").GetBoolean());
        Assert.Equal(4224, game.GetProperty("updateVersion").GetInt32());
        Assert.Equal(Sha256(UpdateBytes), game.GetProperty("updateSha256").GetString());
        Assert.Equal("GameData/" + TitleId + "/dlc", game.GetProperty("dlcDir").GetString());
        var dlcFiles = game.GetProperty("dlcFiles");
        Assert.Equal(1, dlcFiles.GetArrayLength());
        Assert.Equal("GameData/" + TitleId + "/dlc/" + DlcTitleID + ".cia", dlcFiles[0].GetProperty("file").GetString());
        Assert.Equal(DlcTitleID, dlcFiles[0].GetProperty("titleID").GetString());
        Assert.Equal(0, dlcFiles[0].GetProperty("version").GetInt32());
        Assert.Equal(DlcBytes.Length, dlcFiles[0].GetProperty("bytes").GetInt64());
        Assert.Equal(Sha256(DlcBytes), dlcFiles[0].GetProperty("sha256").GetString());
        Assert.Equal("Roms/" + TitleId + ".cci", game.GetProperty("romFile").GetString());
    }

    [Fact]
    public async Task OldShellTemplateRefusesBundleData()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp, version: "0.5.5");
        var (exporter, packPath) = Exporter(temp);
        var payload = Payload(temp);
        var rom = temp.Bytes("Example Game.cci", FakeRom);

        var result = await exporter.ExportAsync(
            template,
            new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null,
            rom,
            "0.6.0",
            Path.Combine(temp.Path, "exports"),
            bundlePayload: payload);

        Assert.False(result.Ok);
        Assert.Contains("0.6", result.Error);
        Assert.Contains("shell", result.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void TemplateWithGameDataIsRejected()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp, withGameData: true);
        var inspection = IpaTemplateInspector.Inspect(template, requireEmptyCatalog: true);
        Assert.False(inspection.Ok);
        Assert.Contains("GameData", inspection.Error);
    }

    [Fact]
    public async Task PayloadHashesAndTitlesAreVerifiedBeforeComposing()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp);
        var (exporter, packPath) = Exporter(temp);
        var rom = temp.Bytes("Example Game.cci", FakeRom);

        // A payload file that no longer matches the library state is refused.
        var payload = Payload(temp);
        var tampered = new SingleGameIpaBundlePayload(
            payload.Update! with { Sha256 = new string('f', 64) },
            payload.DlcFiles);
        var hashMismatch = await exporter.ExportAsync(template, new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null, rom, "0.6.0", Path.Combine(temp.Path, "exports"), bundlePayload: tampered);
        Assert.False(hashMismatch.Ok);
        Assert.Contains("SHA-256/size mismatch", hashMismatch.Error);

        // A base-title id posing as an update/DLC title is refused.
        var baseAsUpdate = Payload(temp, updateTitle: TitleId);
        var baseError = await exporter.ExportAsync(template, new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null, rom, "0.6.0", Path.Combine(temp.Path, "exports"), bundlePayload: baseAsUpdate);
        Assert.False(baseError.Ok);
        Assert.Contains("not an update", baseError.Error);

        var otherDlc = Payload(temp, dlcTitle: "0004008C0011C500");
        var dlcError = await exporter.ExportAsync(template, new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null, rom, "0.6.0", Path.Combine(temp.Path, "exports"), bundlePayload: otherDlc);
        Assert.False(dlcError.Ok);
        Assert.Contains("not downloadable content", dlcError.Error);

        var missing = new SingleGameIpaBundlePayload(
            new SingleGameIpaUpdateFile(Path.Combine(temp.Path, "missing.cia"), UpdateTitleID, 4224, 10, new string('a', 64)),
            Array.Empty<SingleGameIpaDlcFile>());
        var missingError = await exporter.ExportAsync(template, new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null, rom, "0.6.0", Path.Combine(temp.Path, "exports"), bundlePayload: missing);
        Assert.False(missingError.Ok);
        Assert.Contains("missing", missingError.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void EstimateIpaBytesUsesTheTwoAndFourGibThresholds()
    {
        var small = SingleGameIpaExporter.EstimateIpaBytes(8L << 20, 4L << 20, 1L << 30, 0);
        Assert.True(small > 1L << 30);
        var warningSize = SingleGameIpaExporter.EstimateIpaBytes(0, 0, 2L << 30, 0);
        Assert.True(warningSize > SingleGameIpaExporter.WarningIpaBytes);
        Assert.True(warningSize < SingleGameIpaExporter.ConfirmIpaBytes);
        var confirmSize = SingleGameIpaExporter.EstimateIpaBytes(0, 0, 4L << 30, 0);
        Assert.True(confirmSize > SingleGameIpaExporter.ConfirmIpaBytes);
    }

    [Fact]
    public async Task LargeIpaNeedsExplicitConfirmationAndIsNotWritten()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp);
        var (exporter, packPath) = Exporter(temp);
        var rom = Path.Combine(temp.Path, "huge.cci");
        using (var stream = File.Create(rom))
        {
            stream.SetLength(4L * 1024 * 1024 * 1024 + 1024);
        }

        var result = await exporter.ExportAsync(
            template,
            new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null,
            rom,
            "0.6.0",
            Path.Combine(temp.Path, "exports"));

        Assert.False(result.Ok);
        Assert.True(result.RequiresConfirmation);
        Assert.True(result.EstimatedBytes > SingleGameIpaExporter.ConfirmIpaBytes);
        Assert.False(Directory.Exists(Path.Combine(temp.Path, "exports")) && Directory.GetFiles(Path.Combine(temp.Path, "exports"), "*.ipa").Length > 0);
    }

    [Fact]
    public async Task StructureGateRejectsUndeclaredOrMissingBundleData()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp);
        var (exporter, packPath) = Exporter(temp);
        var payload = Payload(temp);
        var rom = temp.Bytes("Example Game.cci", FakeRom);
        var result = await exporter.ExportAsync(template, new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null, rom, "0.6.0", Path.Combine(temp.Path, "exports"), bundlePayload: payload);
        Assert.True(result.Ok, result.Error);

        var undeclared = RewriteIpa(result.IpaPath!, Path.Combine(temp.Path, "undeclared.ipa"), entries =>
        {
            entries.Add(("Payload/demo.app/GameData/" + TitleId + "/extra.bin", new byte[] { 1 }));
        });
        var undeclaredVerification = SingleGameIpaExporter.VerifyStructure(undeclared, TitleId);
        Assert.False(undeclaredVerification.Ok);
        Assert.Contains("undeclared", undeclaredVerification.Error);

        var missing = RewriteIpa(result.IpaPath!, Path.Combine(temp.Path, "missing.ipa"), entries =>
        {
            entries.RemoveAll(entry => entry.Name.EndsWith("/update.cia", StringComparison.OrdinalIgnoreCase));
        });
        var missingVerification = SingleGameIpaExporter.VerifyStructure(missing, TitleId);
        Assert.False(missingVerification.Ok);
        Assert.Contains("update CIA", missingVerification.Error);

        var aotOff = RewriteIpa(result.IpaPath!, Path.Combine(temp.Path, "aot-off.ipa"), entries =>
        {
            RewriteCatalog(entries, game => game["updateAOT"] = false);
        });
        var aotVerification = SingleGameIpaExporter.VerifyStructure(aotOff, TitleId);
        Assert.False(aotVerification.Ok);
        Assert.Contains("updateAOT", aotVerification.Error);
    }

    [Fact]
    public async Task NoPayloadKeepsTheLegacyCatalogContract()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp, version: "0.5.5");
        var (exporter, packPath) = Exporter(temp);
        var rom = temp.Bytes("Example Game.cci", FakeRom);

        var result = await exporter.ExportAsync(template, new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null, rom, "0.6.0", Path.Combine(temp.Path, "exports"));

        Assert.True(result.Ok, result.Error);
        Assert.False(result.UpdateIncluded);
        Assert.Equal(0, result.DlcCount);
        using var archive = ZipFile.OpenRead(result.IpaPath!);
        using var reader = new StreamReader(archive.GetEntry("Payload/demo.app/GameCatalog.json")!.Open());
        using var catalog = JsonDocument.Parse(reader.ReadToEnd());
        var game = catalog.RootElement.GetProperty("games")[0];
        Assert.False(game.TryGetProperty("updateFile", out _));
        Assert.False(game.TryGetProperty("dlcFiles", out _));
        Assert.False(game.TryGetProperty("dlcDir", out _));
        Assert.DoesNotContain(archive.Entries, entry => entry.FullName.Contains("/GameData/", StringComparison.OrdinalIgnoreCase));
        Assert.True(SingleGameIpaExporter.VerifyStructure(result.IpaPath!, TitleId).Ok);
    }

    [Fact]
    public async Task FailedExportLeavesNoPartFileAndDoesNotReplaceAnExistingIpa()
    {
        using var temp = new TempDir();
        var template = BuildTemplate(temp);
        var (exporter, packPath) = Exporter(temp);
        var rom = temp.Bytes("Example Game.cci", FakeRom);
        var outputDir = Path.Combine(temp.Path, "exports");
        Directory.CreateDirectory(outputDir);
        var finalPath = Path.Combine(outputDir, TitleId + "-Demo.ipa");
        File.WriteAllBytes(finalPath, new byte[] { 9, 9, 9 });

        var payload = Payload(temp);
        var tampered = new SingleGameIpaBundlePayload(
            payload.Update! with { Sha256 = new string('e', 64) },
            payload.DlcFiles);
        var result = await exporter.ExportAsync(template, new ComposedPack(TitleId, "Demo", null, 1, packPath),
            null, rom, "0.6.0", outputDir, bundlePayload: tampered);

        Assert.False(result.Ok);
        Assert.Equal(new byte[] { 9, 9, 9 }, File.ReadAllBytes(finalPath));
        Assert.Empty(Directory.GetFiles(outputDir, "*.part"));
    }

    private static void RewriteCatalog(List<(string Name, byte[] Bytes)> entries, Action<Dictionary<string, object?>> mutate)
    {
        for (var index = 0; index < entries.Count; index++)
        {
            if (!entries[index].Name.EndsWith("GameCatalog.json", StringComparison.Ordinal))
            {
                continue;
            }
            using var document = JsonDocument.Parse(entries[index].Bytes);
            var game = new Dictionary<string, object?>();
            foreach (var property in document.RootElement.GetProperty("games")[0].EnumerateObject())
            {
                game[property.Name] = property.Value.Clone();
            }
            mutate(game);
            var catalog = new Dictionary<string, object?>
            {
                ["schemaVersion"] = 2,
                ["autoLaunch"] = true,
                ["games"] = new[] { game },
            };
            entries[index] = (entries[index].Name, JsonSerializer.SerializeToUtf8Bytes(catalog));
        }
    }

    private static string RewriteIpa(string source, string destination, Action<List<(string Name, byte[] Bytes)>> mutate)
    {
        var entries = new List<(string Name, byte[] Bytes)>();
        using (var archive = ZipFile.OpenRead(source))
        {
            foreach (var entry in archive.Entries)
            {
                using var stream = entry.Open();
                using var memory = new MemoryStream();
                stream.CopyTo(memory);
                entries.Add((entry.FullName, memory.ToArray()));
            }
        }
        mutate(entries);
        using var output = ZipFile.Open(destination, ZipArchiveMode.Create);
        foreach (var (name, bytes) in entries)
        {
            var entry = output.CreateEntry(name, CompressionLevel.Optimal);
            using var stream = entry.Open();
            stream.Write(bytes);
        }
        return destination;
    }
}
