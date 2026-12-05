using System.Diagnostics;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Signing;
using ThreeDsTwoApple.Launcher.Core.Tools;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>Result of one single-game IPA export (Library row "Export IPA").</summary>
public sealed record SingleGameIpaExportResult(
    bool Ok,
    string? Error,
    string? IpaPath,
    string Sha256,
    long Bytes,
    int GameCount,
    int ReplacedIconCount,
    IReadOnlyList<string> Warnings,
    long RomBytes = 0,
    string RomRelativePath = "",
    long EstimatedBytes = 0,
    bool RequiresConfirmation = false,
    bool UpdateIncluded = false,
    int DlcCount = 0,
    long BundleDataBytes = 0)
{
    public static SingleGameIpaExportResult Failure(string error) =>
        new(false, error, null, string.Empty, 0, 0, 0, Array.Empty<string>());

    /// <summary>Refused because the estimated IPA is over the confirm threshold.</summary>
    public static SingleGameIpaExportResult ConfirmationRequired(string error, long estimatedBytes) =>
        new(false, error, null, string.Empty, 0, 0, 0, Array.Empty<string>(),
            EstimatedBytes: estimatedBytes, RequiresConfirmation: true);
}

/// <summary>
/// The decrypted update CIA to embed in a single-game IPA (0.6, schema-v2 bundle
/// data). It must be the update the AOT GamePack was compiled from: the exporter
/// only writes it when the caller resolved that identity, and it always records
/// `updateAOT: true` in the catalogue.
/// </summary>
public sealed record SingleGameIpaUpdateFile(
    string Path,
    string TitleID,
    int Version,
    long Bytes,
    string Sha256);

/// <summary>One decrypted DLC CIA to embed in a single-game IPA (data-only).</summary>
public sealed record SingleGameIpaDlcFile(
    string Path,
    string TitleID,
    int Version,
    long Bytes,
    string Sha256);

/// <summary>Optional update/DLC bundle data carried by a single-game IPA (0.6).</summary>
public sealed record SingleGameIpaBundlePayload(
    SingleGameIpaUpdateFile? Update,
    IReadOnlyList<SingleGameIpaDlcFile> DlcFiles)
{
    /// <summary>No bundle data: the exported IPA stays byte-compatible with 0.5.x.</summary>
    public static SingleGameIpaBundlePayload None { get; } = new(null, Array.Empty<SingleGameIpaDlcFile>());

    public bool HasPayload => Update is not null || DlcFiles.Count > 0;

    public long PayloadBytes => (Update?.Bytes ?? 0) + DlcFiles.Sum(file => Math.Max(0, file.Bytes));
}

/// <summary>
/// Composes one unsigned, single-game IPA from the shell template: the game's
/// GamePack, a schema-2 GameCatalog.json with the root autoLaunch marker, the
/// game's own ROM embedded as Roms/&lt;TITLEID&gt;.&lt;ext&gt;, and the SMDH cover
/// replacing the template AppIcon*.png set.
///
/// Reuses <see cref="IpaComposer"/> for the ROM-free template+packs+catalog
/// composition, then rewrites the result to add autoLaunch, romFile, the ROM and
/// the app icons so the tested deploy composition path stays untouched. Nothing
/// is signed, installed or uploaded; the caller tells the user to sign it
/// (Sideloadly / AltStore). The output contains the user's own game data: it is
/// user data under workspace/export/ipa and must never be uploaded or committed.
/// </summary>
public sealed class SingleGameIpaExporter
{
    public const string GameCatalogFileName = "GameCatalog.json";
    public const string RomsDirectoryName = "Roms";

    /// <summary>Bundle directory holding the single-game IPA's update/DLC data (0.6).</summary>
    public const string GameDataDirectoryName = "GameData";

    /// <summary>A single-game IPA above this estimated size warns the user (2 GiB).</summary>
    public const long WarningIpaBytes = 2L * 1024 * 1024 * 1024;

    /// <summary>A single-game IPA above this estimated size needs explicit confirmation (4 GiB).</summary>
    public const long ConfirmIpaBytes = 4L * 1024 * 1024 * 1024;

    /// <summary>Maximum DLC CIAs one single-game IPA may embed (the runtime's load limit).</summary>
    public const int MaxBundledDlcFiles = 64;

    // Internal resolved payload types after path/hash validation.
    private sealed record ResolvedUpdate(string SourcePath, string RelativePath, string TitleID, int Version, long Bytes, string Sha256);
    private sealed record ResolvedDlc(string SourcePath, string RelativePath, string TitleID, int Version, long Bytes, string Sha256);
    private sealed record ResolvedBundlePayload(ResolvedUpdate? Update, IReadOnlyList<ResolvedDlc> Dlc)
    {
        public bool HasPayload => Update is not null || Dlc.Count > 0;
        public static ResolvedBundlePayload None { get; } = new(null, Array.Empty<ResolvedDlc>());
    }

    /// <summary>ROM extensions the runtime boots and the builder catalogue accepts.</summary>
    public static readonly IReadOnlyList<string> RomExtensions = new[] { "cci", "3ds", "ncch", "cxi", "cia" };

    /// <summary>
    /// Compression used for the embedded ROM entry when no explicit level is passed.
    /// A user ROM (.cci/.3ds) is already compressed, so level-1 deflate (Fastest) trades
    /// a few percent of IPA size for a large CPU saving on export. Callers that need the
    /// smallest file (or want to measure) pass an explicit <see cref="CompressionLevel"/>.
    /// </summary>
    public static CompressionLevel DefaultRomCompression { get; } = CompressionLevel.Fastest;

    private readonly PackCli _packCli;
    private readonly IpaComposer _composer;

    public SingleGameIpaExporter(PackCli packCli)
    {
        _packCli = packCli;
        _composer = new IpaComposer(packCli);
    }

    /// <summary>
    /// Output file name for one game: TITLE_ID-English game name.ipa (0.2.2-beta4;
    /// no build slug, launcher version or "unsigned" suffix). Illegal file-name
    /// characters become '_'; callers that allow a custom name keep the user's input.
    /// </summary>
    public static string OutputFileName(string displayName, string titleId) =>
        ExportNaming.IpaFileName(displayName, titleId);

    /// <summary>
    /// Canonical bundle-relative ROM path for one title: Roms/&lt;TITLEID&gt;.&lt;ext&gt;
    /// (lower-case extension), matching builder/pack catalog rom_relative_path.
    /// </summary>
    public static string RomRelativePath(string titleId, string extension) =>
        RomsDirectoryName + "/" + GameInfoWriter.NormalizeTitleId(titleId) + "." + extension.TrimStart('.').ToLowerInvariant();

    /// <summary>Bundle directory of a single-game IPA's update/DLC data: GameData/&lt;TITLEID&gt;.</summary>
    public static string GameDataRelativePath(string titleId) =>
        GameDataDirectoryName + "/" + GameInfoWriter.NormalizeTitleId(titleId);

    /// <summary>Bundle-relative path of the embedded decrypted update CIA.</summary>
    public static string UpdateRelativePath(string titleId) =>
        GameDataRelativePath(titleId) + "/update.cia";

    /// <summary>Bundle-relative directory of the embedded decrypted DLC CIAs.</summary>
    public static string DlcDirectoryRelativePath(string titleId) =>
        GameDataRelativePath(titleId) + "/dlc";

    /// <summary>Bundle-relative path of one embedded decrypted DLC CIA.</summary>
    public static string DlcRelativePath(string titleId, string dlcTitleId) =>
        DlcDirectoryRelativePath(titleId) + "/" + GameInfoWriter.NormalizeTitleId(dlcTitleId) + ".cia";

    /// <summary>Validate the ROM source and return its path plus canonical relative path.</summary>
    public static (string Path, string Extension, string RelativePath, long Bytes)? ResolveRom(string? romPath, string titleId, out string? error)
    {
        error = null;
        if (string.IsNullOrWhiteSpace(romPath) || !File.Exists(romPath))
        {
            error = "The game's ROM is missing: " + (romPath ?? "(no ROM path recorded)")
                + ". The single-game IPA embeds the game data, so import/re-add the ROM (or copy it back to its original path) and export again.";
            return null;
        }
        var extension = Path.GetExtension(romPath).TrimStart('.').ToLowerInvariant();
        if (!RomExtensions.Contains(extension))
        {
            error = "Cannot embed " + Path.GetFileName(romPath) + ": only ." + string.Join("/.", RomExtensions)
                + " ROMs are supported (or export the .32a build package instead).";
            return null;
        }
        return (Path.GetFullPath(romPath), extension, RomRelativePath(titleId, extension), new FileInfo(romPath).Length);
    }

    public async Task<SingleGameIpaExportResult> ExportAsync(
        string shellTemplateIpaPath,
        ComposedPack pack,
        string? coverPath,
        string? romPath,
        string version,
        string outputDirectory,
        string? outputFileName = null,
        IReadOnlyDictionary<string, string>? displayNames = null,
        CompressionLevel? romCompression = null,
        SingleGameIpaBundlePayload? bundlePayload = null,
        bool allowLargeIpa = false,
        Action<string>? log = null,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(shellTemplateIpaPath) || !File.Exists(shellTemplateIpaPath))
        {
            return SingleGameIpaExportResult.Failure(
                "The shell template IPA is missing: " + shellTemplateIpaPath
                + ". Reinstall the launcher package so Shell/ contains the ROM-free template.");
        }
        if (string.IsNullOrWhiteSpace(pack.PackPath) || !File.Exists(pack.PackPath))
        {
            return SingleGameIpaExportResult.Failure(
                "The GamePack for " + pack.TitleID + " is missing: " + pack.PackPath
                + ". Build the game before exporting an IPA.");
        }
        try
        {
            GamePackInspector.VerifyMachO(pack.PackPath);
        }
        catch (LauncherToolException exception)
        {
            return SingleGameIpaExportResult.Failure(exception.Message);
        }
        var templateInspection = IpaTemplateInspector.Inspect(shellTemplateIpaPath, requireEmptyCatalog: true);
        if (!templateInspection.Ok)
        {
            return SingleGameIpaExportResult.Failure(
                templateInspection.Error ?? "The shell template is not a launcher-compatible ROM-free IPA.");
        }
        var capabilityError = File.Exists(_packCli.ExecutablePath)
            ? PackCli.CapabilityError(_packCli.ExecutablePath)
            : null;
        if (capabilityError is not null)
        {
            return SingleGameIpaExportResult.Failure(capabilityError);
        }
        var rom = ResolveRom(romPath, pack.TitleID, out var romError);
        if (rom is null)
        {
            return SingleGameIpaExportResult.Failure(romError ?? "The game's ROM could not be resolved.");
        }
        var resolvedRom = rom.Value;
        // 0.6 bundle data: the caller resolved the game's update/DLC from the
        // launcher state; validate paths/hashes here and refuse an update that is
        // not the AOT GamePack's source (the catalogue's updateAOT switch has no
        // "embedded but unused" state by design).
        var (resolvedPayload, payloadError) = await ResolveBundlePayloadAsync(pack.TitleID, bundlePayload, cancellationToken).ConfigureAwait(false);
        if (payloadError is not null)
        {
            return SingleGameIpaExportResult.Failure(payloadError);
        }
        if (resolvedPayload.HasPayload)
        {
            if (!ShellTemplateRules.AllowsBundledGameData(templateInspection.Identity?.Version))
            {
                return SingleGameIpaExportResult.Failure(
                    "Bundled update/DLC data needs a 0.6+ shell template; this shell is "
                    + (templateInspection.Identity?.Version ?? "<unknown>")
                    + ". Rebuild the 0.6 shell, or export without update/DLC data.");
            }
        }
        var estimate = EstimateIpaBytes(
            new FileInfo(shellTemplateIpaPath).Length,
            new FileInfo(pack.PackPath).Length,
            resolvedRom.Bytes,
            bundlePayload);
        if (estimate > ConfirmIpaBytes && !allowLargeIpa)
        {
            return SingleGameIpaExportResult.ConfirmationRequired(
                "The single-game IPA would be about " + FormatBytes(estimate)
                + " (over 4 GiB). Signing and installing a package this large takes much longer; confirm the export to continue.",
                estimate);
        }
        var romCompressionLevel = romCompression ?? DefaultRomCompression;
        var totalWatch = Stopwatch.StartNew();
        var phaseWatch = Stopwatch.StartNew();
        long catalogMs = 0, composeMs = 0, iconMs = 0, rewriteMs = 0, verifyMs = 0;

        Directory.CreateDirectory(outputDirectory);
        var staging = Path.Combine(outputDirectory, ".single-game-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(staging);
        var warnings = new List<string>();
        try
        {
            var title = GameInfoWriter.NormalizeTitleId(pack.TitleID);
            log?.Invoke("single-game IPA: template " + shellTemplateIpaPath + "; game " + title
                + "; ROM " + resolvedRom.RelativePath + " (" + resolvedRom.Bytes + " bytes)");
            var catalogPath = Path.Combine(staging, "GameCatalog.generated.json");
            var catalogProcess = await _packCli.CatalogAsync(new[] { title }, catalogPath, autoLaunch: true, cancellationToken).ConfigureAwait(false);
            if (!catalogProcess.Ok || !File.Exists(catalogPath))
            {
                return SingleGameIpaExportResult.Failure(
                    "The pack CLI could not generate GameCatalog.json: " + PackCli.ActionableFailure(catalogProcess));
            }
            var catalogJson = await File.ReadAllTextAsync(catalogPath, cancellationToken).ConfigureAwait(false);
            catalogJson = IpaComposer.NormalizeCatalog(catalogJson, new[] { title });
            catalogJson = AddSingleGameFields(catalogJson, title, resolvedRom.RelativePath, resolvedPayload);
            catalogMs = phaseWatch.ElapsedMilliseconds;
            phaseWatch.Restart();

            var composed = await _composer.ComposeAsync(
                shellTemplateIpaPath,
                new[] { pack },
                staging,
                log,
                cancellationToken).ConfigureAwait(false);

            composeMs = phaseWatch.ElapsedMilliseconds;
            phaseWatch.Restart();
            var templateIcons = ReadTemplateIcons(composed.IpaPath, composed.AppRoot);
            var replacements = AppIconGenerator.Render(coverPath, templateIcons);
            iconMs = phaseWatch.ElapsedMilliseconds;
            phaseWatch.Restart();
            if (replacements is null)
            {
                warnings.Add(coverPath is null
                    ? "The game has no SMDH cover (cover.png); the template app icon was kept."
                    : "The game's cover.png could not be read; the template app icon was kept.");
            }
            if (resolvedPayload.HasPayload)
            {
                warnings.Add("This IPA carries the game's decrypted update/DLC data under "
                    + GameDataDirectoryName + "/" + title + "/ (data only; the update is the AOT pack's source, DLC is never executed).");
            }
            if (estimate > WarningIpaBytes)
            {
                warnings.Add("The estimated single-game IPA size is " + FormatBytes(estimate)
                    + " (over 2 GiB); signing and installing will take longer than a ROM-only package.");
            }

            var fileName = string.IsNullOrWhiteSpace(outputFileName)
                ? OutputFileName(pack.DisplayName, title)
                : Path.GetFileName(outputFileName);
            if (!fileName.EndsWith(".ipa", StringComparison.OrdinalIgnoreCase))
            {
                return SingleGameIpaExportResult.Failure("The IPA file name must end with .ipa (got " + fileName + ").");
            }
            var finalPath = Path.Combine(outputDirectory, fileName);
            // Write a .part first: a failed/interrupted compose must never replace
            // an existing good IPA, and verification runs on exactly the bytes that
            // are about to become the final file.
            var partialPath = finalPath + ".part";
            TryDelete(partialPath);
            try
            {
                var replacedIcons = RewriteIpa(
                    composed.IpaPath,
                    partialPath,
                    composed.AppRoot,
                    catalogJson,
                    replacements,
                    composed.AppRoot + resolvedRom.RelativePath,
                    resolvedRom.Path,
                    pack.DisplayName,
                    displayNames,
                    romCompressionLevel,
                    title,
                    resolvedPayload);
                rewriteMs = phaseWatch.ElapsedMilliseconds;
                phaseWatch.Restart();
                File.Delete(composed.IpaPath);

                var verification = VerifyStructure(partialPath, title);
                verifyMs = phaseWatch.ElapsedMilliseconds;
                if (!verification.Ok)
                {
                    TryDelete(partialPath);
                    return SingleGameIpaExportResult.Failure(
                        "The composed single-game IPA failed verification: " + verification.Error);
                }
                var (sha256, bytes) = HashFile(partialPath);
                File.Move(partialPath, finalPath, overwrite: true);
                var replacedCount = replacements is null ? 0 : replacedIcons;
                var bundleBytes = bundlePayload?.PayloadBytes ?? 0;
                totalWatch.Stop();
                log?.Invoke("single-game IPA timing: total=" + totalWatch.ElapsedMilliseconds
                    + "ms catalog=" + catalogMs + "ms compose=" + composeMs + "ms icons=" + iconMs
                    + "ms rewrite=" + rewriteMs + "ms verify=" + verifyMs
                    + "ms romCompression=" + romCompressionLevel);
                log?.Invoke("single-game IPA: wrote " + finalPath + " (" + bytes + " bytes, sha256 " + sha256
                    + ", " + replacedCount + " icon(s) replaced, ROM " + resolvedRom.RelativePath
                    + " " + resolvedRom.Bytes + " bytes, update "
                    + (resolvedPayload.Update is null ? "none" : "v" + resolvedPayload.Update.Version)
                    + ", dlc " + resolvedPayload.Dlc.Count + ", autoLaunch=true)");
                warnings.Add(
                    "This IPA contains your own game data (" + resolvedRom.RelativePath + ", "
                    + resolvedRom.Bytes + " bytes). Keep it local, never upload or share it, and sign it yourself (Sideloadly/AltStore).");
                return new SingleGameIpaExportResult(true, null, finalPath, sha256, bytes, 1, replacedCount, warnings,
                    resolvedRom.Bytes, resolvedRom.RelativePath,
                    EstimatedBytes: estimate,
                    UpdateIncluded: resolvedPayload.Update is not null,
                    DlcCount: resolvedPayload.Dlc.Count,
                    BundleDataBytes: bundleBytes);
            }
            finally
            {
                TryDelete(partialPath);
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidDataException or LauncherToolException)
        {
            return SingleGameIpaExportResult.Failure(exception.Message);
        }
        finally
        {
            TryDeleteDirectory(staging);
        }
    }

    /// <summary>
    /// Add the root autoLaunch marker, the game's canonical romFile and (for a 0.6
    /// package) the bundle update/DLC fields to a normalised single-game catalogue.
    /// The field names are the iOS shell's schema-2 contract: updateFile,
    /// updateAOT, updateVersion, updateSha256, dlcFiles[file,titleID,version,bytes,
    /// sha256] and dlcDir. Without bundle data the catalogue is exactly the 0.5.x
    /// one (no new keys), so old shells keep decoding it.
    /// </summary>
    private static string AddSingleGameFields(
        string catalogJson,
        string titleId,
        string romRelativePath,
        ResolvedBundlePayload? payload = null)
    {
        using var document = Json.TryParse(catalogJson);
        if (document is null)
        {
            throw new LauncherToolException("catalog_failed", "The generated GameCatalog.json is not valid JSON.", "Update 3ds2apple-pack; this is a tool mismatch.");
        }
        var games = new List<Dictionary<string, object?>>();
        foreach (var game in Json.Array(document.RootElement, "games"))
        {
            var copy = new Dictionary<string, object?>();
            foreach (var property in game.EnumerateObject())
            {
                copy[property.Name] = property.Value.Clone();
            }
            games.Add(copy);
        }
        if (games.Count != 1)
        {
            throw new LauncherToolException("catalog_failed",
                "GameCatalog.json must list exactly one game for a single-game IPA (found " + games.Count + ").",
                "Update 3ds2apple-pack; this is a tool mismatch.");
        }
        games[0]["romFile"] = romRelativePath;
        if (payload?.Update is { } update)
        {
            // The exporter only accepts an update that is the AOT GamePack's source:
            // updateAOT is a semantic switch (the app must load it or refuses to start).
            games[0]["updateFile"] = update.RelativePath;
            games[0]["updateAOT"] = true;
            games[0]["updateVersion"] = update.Version;
            games[0]["updateSha256"] = update.Sha256;
        }
        if (payload is { Dlc.Count: > 0 } bundle)
        {
            games[0]["dlcFiles"] = bundle.Dlc
                .Select(dlc => new Dictionary<string, object?>
                {
                    ["file"] = dlc.RelativePath,
                    ["titleID"] = dlc.TitleID,
                    ["version"] = dlc.Version,
                    ["bytes"] = dlc.Bytes,
                    ["sha256"] = dlc.Sha256,
                })
                .ToArray();
            games[0]["dlcDir"] = DlcDirectoryRelativePath(titleId);
        }
        var output = new Dictionary<string, object?>
        {
            ["schemaVersion"] = Json.Long(document.RootElement, "schemaVersion") ?? 2,
            ["autoLaunch"] = true,
            ["games"] = games,
        };
        return JsonSerializer.Serialize(output, Json.WriteOptions) + "\n";
    }

    private static List<AppIconGenerator.TemplateIcon> ReadTemplateIcons(string ipaPath, string appRoot)
    {
        using var archive = ZipFile.OpenRead(ipaPath);
        var entries = new List<(string, byte[])>();
        foreach (var entry in archive.Entries)
        {
            var relative = entry.FullName.StartsWith(appRoot, StringComparison.OrdinalIgnoreCase)
                ? entry.FullName[appRoot.Length..]
                : entry.FullName;
            if (!relative.StartsWith("AppIcon", StringComparison.OrdinalIgnoreCase)
                || !relative.EndsWith(".png", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            using var stream = entry.Open();
            using var memory = new MemoryStream();
            stream.CopyTo(memory);
            entries.Add((entry.FullName, memory.ToArray()));
        }
        return AppIconGenerator.ReadTemplateIcons(entries).ToList();
    }

    private static int RewriteIpa(
        string sourceIpaPath,
        string destinationIpaPath,
        string appRoot,
        string catalogJson,
        IReadOnlyDictionary<string, byte[]>? iconReplacements,
        string romEntryName,
        string romPath,
        string displayName,
        IReadOnlyDictionary<string, string>? displayNames,
        CompressionLevel romCompression,
        string titleId,
        ResolvedBundlePayload? payload)
    {
        var catalogEntryName = appRoot + GameCatalogFileName;
        var infoPlistEntryName = appRoot + AppDisplayNameRewriter.InfoPlistName;
        var localizedNames = AppDisplayNameRewriter.LocalizedNames(displayName, displayNames);
        var localizedEntryNames = localizedNames.Keys
            .Select(language => appRoot + language + ".lproj/" + AppDisplayNameRewriter.InfoPlistStringsName)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var replacedIcons = 0;
        TryDelete(destinationIpaPath);
        using var source = ZipFile.OpenRead(sourceIpaPath);
        using (var destination = ZipFile.Open(destinationIpaPath, ZipArchiveMode.Create))
        {
            foreach (var entry in source.Entries)
            {
                var relative = entry.FullName.StartsWith(appRoot, StringComparison.OrdinalIgnoreCase)
                    ? entry.FullName[appRoot.Length..]
                    : entry.FullName;
                if (string.Equals(entry.FullName, catalogEntryName, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                if (relative.StartsWith(RomsDirectoryName + "/", StringComparison.OrdinalIgnoreCase))
                {
                    // The template must be ROM-free; drop anything stale so exactly one ROM remains.
                    continue;
                }
                if (relative.StartsWith(GameDataDirectoryName + "/", StringComparison.OrdinalIgnoreCase))
                {
                    // The template must be bundle-data-free; the payload entries are
                    // written below from the validated files.
                    continue;
                }
                if (string.Equals(entry.FullName, infoPlistEntryName, StringComparison.OrdinalIgnoreCase))
                {
                    // Rename the home-screen app: CFBundleDisplayName/CFBundleName = game name.
                    using var plistSource = entry.Open();
                    using var plistMemory = new MemoryStream();
                    plistSource.CopyTo(plistMemory);
                    var rewritten = AppDisplayNameRewriter.RewriteInfoPlist(plistMemory.ToArray(), displayName);
                    var plistEntry = destination.CreateEntry(entry.FullName, CompressionLevel.Optimal);
                    plistEntry.LastWriteTime = entry.LastWriteTime;
                    plistEntry.ExternalAttributes = entry.ExternalAttributes;
                    using var plistTarget = plistEntry.Open();
                    plistTarget.Write(rewritten);
                    continue;
                }
                if (localizedEntryNames.Contains(entry.FullName))
                {
                    // Replaced below with the current game's localized display name.
                    continue;
                }
                if (iconReplacements is not null
                    && iconReplacements.TryGetValue(entry.FullName, out var replacement))
                {
                    var iconEntry = destination.CreateEntry(entry.FullName, CompressionLevel.Optimal);
                    iconEntry.LastWriteTime = entry.LastWriteTime;
                    iconEntry.ExternalAttributes = entry.ExternalAttributes;
                    using var iconStream = iconEntry.Open();
                    iconStream.Write(replacement);
                    replacedIcons++;
                    continue;
                }
                var copied = destination.CreateEntry(entry.FullName, CompressionLevel.Optimal);
                copied.LastWriteTime = entry.LastWriteTime;
                copied.ExternalAttributes = entry.ExternalAttributes;
                using var sourceStream = entry.Open();
                using var targetStream = copied.Open();
                sourceStream.CopyTo(targetStream);
            }
            var romEntry = destination.CreateEntry(romEntryName, romCompression);
            romEntry.ExternalAttributes = 0x81A4 << 16;
            using (var romSource = File.OpenRead(romPath))
            using (var romTarget = romEntry.Open())
            {
                romSource.CopyTo(romTarget);
            }
            if (payload?.Update is { } update)
            {
                var updateEntry = destination.CreateEntry(appRoot + update.RelativePath, CompressionLevel.Fastest);
                updateEntry.ExternalAttributes = 0x81A4 << 16;
                using var updateSource = File.OpenRead(update.SourcePath);
                using var updateTarget = updateEntry.Open();
                updateSource.CopyTo(updateTarget);
            }
            foreach (var dlc in payload?.Dlc ?? Array.Empty<ResolvedDlc>())
            {
                var dlcEntry = destination.CreateEntry(appRoot + dlc.RelativePath, CompressionLevel.Fastest);
                dlcEntry.ExternalAttributes = 0x81A4 << 16;
                using var dlcSource = File.OpenRead(dlc.SourcePath);
                using var dlcTarget = dlcEntry.Open();
                dlcSource.CopyTo(dlcTarget);
            }
            var catalog = destination.CreateEntry(catalogEntryName, CompressionLevel.Optimal);
            catalog.ExternalAttributes = 0x81A4 << 16;
            using (var writer = new StreamWriter(catalog.Open(), new UTF8Encoding(false)))
            {
                writer.Write(catalogJson);
            }
            foreach (var pair in localizedNames)
            {
                var stringsEntry = destination.CreateEntry(
                    appRoot + pair.Key + ".lproj/" + AppDisplayNameRewriter.InfoPlistStringsName,
                    CompressionLevel.Optimal);
                stringsEntry.ExternalAttributes = 0x81A4 << 16;
                using var stringsStream = stringsEntry.Open();
                stringsStream.Write(AppDisplayNameRewriter.InfoPlistStrings(pair.Value));
            }
        }
        return replacedIcons;
    }

    /// <summary>Structure gate for the exported IPA (also used by the tests).</summary>
    public static (bool Ok, string? Error) VerifyStructure(string ipaPath, string titleId)
    {
        if (!File.Exists(ipaPath))
        {
            return (false, "the IPA was not written");
        }
        try
        {
            using var archive = ZipFile.OpenRead(ipaPath);
            var appRoot = ComposedIpaVerifier.FindAppRoot(archive);
            if (appRoot is null)
            {
                return (false, "the IPA has no Payload/*.app directory");
            }
            if (!archive.Entries.Any(entry => string.Equals(entry.FullName, appRoot + "Info.plist", StringComparison.OrdinalIgnoreCase)))
            {
                return (false, "the app bundle has no Info.plist");
            }
            var catalogEntry = archive.Entries.FirstOrDefault(entry =>
                string.Equals(entry.FullName, appRoot + GameCatalogFileName, StringComparison.OrdinalIgnoreCase));
            if (catalogEntry is null)
            {
                return (false, "the app bundle has no GameCatalog.json");
            }
            string catalogJson;
            using (var reader = new StreamReader(catalogEntry.Open()))
            {
                catalogJson = reader.ReadToEnd();
            }
            using var catalog = Json.TryParse(catalogJson);
            if (catalog is null)
            {
                return (false, "GameCatalog.json is not valid JSON");
            }
            if (Json.Long(catalog.RootElement, "schemaVersion") != 2)
            {
                return (false, "GameCatalog.json is not schema 2");
            }
            if (Json.Bool(catalog.RootElement, "autoLaunch") != true)
            {
                return (false, "GameCatalog.json has no autoLaunch marker");
            }
            var games = Json.Array(catalog.RootElement, "games");
            if (games.Count != 1)
            {
                return (false, "GameCatalog.json must list exactly one game (found " + games.Count + ")");
            }
            var game = games[0];
            var normalizedTitle = GameInfoWriter.NormalizeTitleId(titleId);
            var catalogTitle = Json.String(game, "titleID", "titleId") ?? string.Empty;
            if (!string.Equals(catalogTitle, normalizedTitle, StringComparison.OrdinalIgnoreCase))
            {
                return (false, "GameCatalog.json lists " + catalogTitle + ", expected " + titleId);
            }
            var expectedPackRelative = IpaComposer.FrameworksDirectory + "/GamePack-" + normalizedTitle + ".dylib";
            var expectedPack = appRoot + expectedPackRelative;
            var packEntry = archive.Entries.FirstOrDefault(entry =>
                string.Equals(entry.FullName, expectedPack, StringComparison.OrdinalIgnoreCase));
            if (packEntry is null || packEntry.Length <= 0)
            {
                return (false, "the GamePack is missing from " + expectedPack);
            }
            var packFile = Json.String(game, "packFile") ?? string.Empty;
            if (!string.Equals(packFile, expectedPackRelative, StringComparison.OrdinalIgnoreCase))
            {
                return (false, "GameCatalog.json names packFile " + packFile + ", expected " + expectedPackRelative);
            }

            // Exactly one game-data entry: Roms/<TITLEID>.<cci|3ds|ncch|cxi|cia>, non-empty,
            // named by the catalogue; any other Roms/ entry is refused.
            var romFile = Json.String(game, "romFile") ?? string.Empty;
            var romRelative = romFile.StartsWith(RomsDirectoryName + "/", StringComparison.OrdinalIgnoreCase)
                ? romFile[(RomsDirectoryName.Length + 1)..]
                : string.Empty;
            var stem = romRelative.Contains('.') ? romRelative[..romRelative.LastIndexOf('.')] : romRelative;
            var extension = romRelative.Contains('.') ? romRelative[(romRelative.LastIndexOf('.') + 1)..].ToLowerInvariant() : string.Empty;
            if (string.IsNullOrWhiteSpace(romRelative)
                || !string.Equals(stem, normalizedTitle, StringComparison.OrdinalIgnoreCase)
                || !RomExtensions.Contains(extension))
            {
                return (false, "GameCatalog.json romFile must be " + RomsDirectoryName + "/" + normalizedTitle
                    + ".<" + string.Join("|", RomExtensions) + "> (got " + (romFile.Length == 0 ? "<missing>" : romFile) + ")");
            }
            var expectedRom = appRoot + RomsDirectoryName + "/" + stem + "." + extension;
            var romEntries = archive.Entries
                .Where(entry => entry.FullName.StartsWith(appRoot + RomsDirectoryName + "/", StringComparison.OrdinalIgnoreCase)
                                && !entry.FullName.EndsWith("/", StringComparison.Ordinal))
                .ToList();
            if (romEntries.Count != 1)
            {
                return (false, "the IPA must contain exactly one game-data entry in " + RomsDirectoryName
                    + " (found " + romEntries.Count + ")");
            }
            var singleRom = romEntries[0];
            if (!string.Equals(singleRom.FullName, expectedRom, StringComparison.OrdinalIgnoreCase))
            {
                return (false, "the IPA game-data entry is " + singleRom.FullName + ", expected " + expectedRom);
            }
            if (singleRom.Length <= 0)
            {
                return (false, "the embedded game data is empty (" + singleRom.FullName + ")");
            }
            // 0.6 bundle data: every declared update/DLC entry must be present and
            // non-empty, and no undeclared GameData/ entry is allowed.
            return VerifyBundleData(archive, appRoot, game, normalizedTitle);
        }
        catch (InvalidDataException)
        {
            return (false, "the IPA is not a readable zip archive");
        }
        catch (IOException exception)
        {
            return (false, "the IPA could not be read: " + exception.Message);
        }
    }

    /// <summary>
    /// Verify the 0.6 GameData/&lt;TITLEID&gt;/ payload against the catalogue: the
    /// declared update/DLC files exist and are non-empty, their field contract is
    /// valid (updateAOT true, DLC title belongs to the base game) and no undeclared
    /// GameData entry is smuggled in. A catalogue without payload fields must not
    /// carry GameData entries at all (template cleanliness).
    /// </summary>
    private static (bool Ok, string? Error) VerifyBundleData(
        ZipArchive archive,
        string appRoot,
        JsonElement game,
        string normalizedTitle)
    {
        var gameDataEntries = archive.Entries
            .Where(entry => entry.FullName.StartsWith(appRoot + GameDataDirectoryName + "/", StringComparison.OrdinalIgnoreCase)
                            && !entry.FullName.EndsWith("/", StringComparison.Ordinal))
            .ToList();
        var updateFile = Json.String(game, "updateFile");
        var dlcFiles = Json.Array(game, "dlcFiles");
        var dlcDir = Json.String(game, "dlcDir");
        if (updateFile is null && dlcFiles.Count == 0)
        {
            if (gameDataEntries.Count > 0)
            {
                return (false, "the IPA contains GameData/ entries but GameCatalog.json declares no bundled update/DLC");
            }
            return (true, null);
        }
        var declared = new List<string>();
        if (updateFile is not null)
        {
            var expected = UpdateRelativePath(normalizedTitle);
            if (!string.Equals(updateFile, expected, StringComparison.OrdinalIgnoreCase))
            {
                return (false, "GameCatalog.json updateFile is " + updateFile + ", expected " + expected);
            }
            if (Json.Bool(game, "updateAOT") != true)
            {
                return (false, "GameCatalog.json updateAOT must be true when an update is embedded");
            }
            if (Json.Long(game, "updateVersion") is not > 0)
            {
                return (false, "GameCatalog.json updateVersion must be >= 1");
            }
            if (!IsSha256(Json.String(game, "updateSha256")))
            {
                return (false, "GameCatalog.json updateSha256 is missing or not a lower-case SHA-256");
            }
            var updateEntry = FindEntry(archive, appRoot + updateFile);
            if (updateEntry is null || updateEntry.Length <= 0)
            {
                return (false, "the embedded update CIA is missing or empty (" + updateFile + ")");
            }
            declared.Add(appRoot + updateFile);
        }
        if (dlcFiles.Count > 0)
        {
            if (dlcFiles.Count > MaxBundledDlcFiles)
            {
                return (false, "GameCatalog.json lists " + dlcFiles.Count + " DLC files; at most " + MaxBundledDlcFiles + " are supported");
            }
            var expectedDir = DlcDirectoryRelativePath(normalizedTitle);
            if (!string.Equals(dlcDir, expectedDir, StringComparison.OrdinalIgnoreCase))
            {
                return (false, "GameCatalog.json dlcDir is " + (dlcDir ?? "<missing>") + ", expected " + expectedDir);
            }
            foreach (var dlc in dlcFiles)
            {
                var dlcTitle = Json.String(dlc, "titleID") ?? string.Empty;
                if (!IsDlcTitleOf(dlcTitle, normalizedTitle))
                {
                    return (false, "GameCatalog.json dlc titleID " + dlcTitle + " does not belong to " + normalizedTitle);
                }
                var expected = DlcRelativePath(normalizedTitle, dlcTitle);
                var file = Json.String(dlc, "file") ?? string.Empty;
                if (!string.Equals(file, expected, StringComparison.OrdinalIgnoreCase))
                {
                    return (false, "GameCatalog.json dlc file is " + file + ", expected " + expected);
                }
                if (Json.Long(dlc, "version") is not >= 0)
                {
                    return (false, "GameCatalog.json dlc version is missing");
                }
                var bytes = Json.Long(dlc, "bytes") ?? 0;
                if (bytes <= 0)
                {
                    return (false, "GameCatalog.json dlc bytes must be > 0");
                }
                if (!IsSha256(Json.String(dlc, "sha256")))
                {
                    return (false, "GameCatalog.json dlc sha256 is missing or not a lower-case SHA-256");
                }
                var dlcEntry = FindEntry(archive, appRoot + file);
                if (dlcEntry is null || dlcEntry.Length <= 0)
                {
                    return (false, "the embedded DLC CIA is missing or empty (" + file + ")");
                }
                declared.Add(appRoot + file);
            }
        }
        foreach (var entry in gameDataEntries)
        {
            if (!declared.Any(name => string.Equals(name, entry.FullName, StringComparison.OrdinalIgnoreCase)))
            {
                return (false, "the IPA contains the undeclared GameData entry " + entry.FullName);
            }
        }
        if (gameDataEntries.Count != declared.Count)
        {
            return (false, "the GameData/ entries do not match GameCatalog.json ("
                + gameDataEntries.Count + " file(s), " + declared.Count + " declared)");
        }
        return (true, null);
    }

    private static ZipArchiveEntry? FindEntry(ZipArchive archive, string name) =>
        archive.Entries.FirstOrDefault(entry =>
            !entry.FullName.EndsWith("/", StringComparison.Ordinal)
            && string.Equals(entry.FullName, name, StringComparison.OrdinalIgnoreCase));

    /// <summary>True for a 64 lower-case hex SHA-256 (the launcher's canonical form).</summary>
    private static bool IsSha256(string? value) =>
        value is { Length: 64 }
        && value.All(character => character is >= '0' and <= '9' or >= 'a' and <= 'f');

    /// <summary>
    /// Resolve and validate the bundle payload before composing. The update is
    /// always the AOT GamePack's source (the caller only offers it when
    /// Update.AotPackSha256 matches the pack); the files are hashed against the
    /// library state so a changed CIA can never be embedded silently.
    /// </summary>
    private static async Task<(ResolvedBundlePayload Payload, string? Error)> ResolveBundlePayloadAsync(
        string titleId,
        SingleGameIpaBundlePayload? payload,
        CancellationToken cancellationToken)
    {
        var normalizedTitle = GameInfoWriter.NormalizeTitleId(titleId);
        if (payload is null || !payload.HasPayload)
        {
            return (ResolvedBundlePayload.None, null);
        }
        ResolvedUpdate? update = null;
        if (payload.Update is { } updateFile)
        {
            if (!IsUpdateTitleOf(updateFile.TitleID, normalizedTitle))
            {
                return (ResolvedBundlePayload.None,
                    "The update titleID " + updateFile.TitleID + " is not an update of base title " + normalizedTitle + ".");
            }
            if (updateFile.Version is <= 0 or > 0xFFFF)
            {
                return (ResolvedBundlePayload.None, "The update version must be 1..65535.");
            }
            var verified = await VerifyPayloadFileAsync(updateFile.Path, updateFile.Bytes, updateFile.Sha256, "update CIA", cancellationToken).ConfigureAwait(false);
            if (verified.Error is not null)
            {
                return (ResolvedBundlePayload.None, verified.Error);
            }
            update = new ResolvedUpdate(
                Path.GetFullPath(updateFile.Path),
                UpdateRelativePath(normalizedTitle),
                GameInfoWriter.NormalizeTitleId(updateFile.TitleID),
                updateFile.Version,
                updateFile.Bytes,
                updateFile.Sha256.ToLowerInvariant());
        }
        var dlc = new List<ResolvedDlc>();
        if (payload.DlcFiles.Count > MaxBundledDlcFiles)
        {
            return (ResolvedBundlePayload.None,
                "A single-game IPA may embed at most " + MaxBundledDlcFiles + " DLC files (got " + payload.DlcFiles.Count + ").");
        }
        var seenDlcTitles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var dlcFile in payload.DlcFiles)
        {
            var dlcTitle = GameInfoWriter.NormalizeTitleId(dlcFile.TitleID);
            if (!IsDlcTitleOf(dlcTitle, normalizedTitle))
            {
                return (ResolvedBundlePayload.None,
                    "The DLC titleID " + dlcTitle + " is not downloadable content of base title " + normalizedTitle + ".");
            }
            if (!seenDlcTitles.Add(dlcTitle))
            {
                return (ResolvedBundlePayload.None, "The DLC title " + dlcTitle + " was passed more than once.");
            }
            if (dlcFile.Version is < 0 or > 0xFFFF)
            {
                return (ResolvedBundlePayload.None, "The DLC version must be 0..65535 (" + dlcTitle + ").");
            }
            var verified = await VerifyPayloadFileAsync(dlcFile.Path, dlcFile.Bytes, dlcFile.Sha256, "DLC CIA", cancellationToken).ConfigureAwait(false);
            if (verified.Error is not null)
            {
                return (ResolvedBundlePayload.None, verified.Error);
            }
            dlc.Add(new ResolvedDlc(
                Path.GetFullPath(dlcFile.Path),
                DlcRelativePath(normalizedTitle, dlcTitle),
                dlcTitle,
                dlcFile.Version,
                dlcFile.Bytes,
                dlcFile.Sha256.ToLowerInvariant()));
        }
        return (new ResolvedBundlePayload(update, dlc), null);
    }

    private static async Task<(bool Ok, string? Error)> VerifyPayloadFileAsync(
        string path,
        long expectedBytes,
        string expectedSha256,
        string what,
        CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
        {
            return (false, "The " + what + " to embed is missing: " + (string.IsNullOrWhiteSpace(path) ? "(no path)" : path) + ".");
        }
        var (sha256, bytes) = await FileHashes.Sha256WithSizeAsync(path, cancellationToken).ConfigureAwait(false);
        if (bytes != expectedBytes || !string.Equals(sha256, expectedSha256, StringComparison.OrdinalIgnoreCase))
        {
            return (false, "The " + what + " changed since the launcher state was recorded (SHA-256/size mismatch): " + path + "; re-import it.");
        }
        return (true, null);
    }

    /// <summary>
    /// Estimated final IPA size: template + GamePack + ROM + embedded update/DLC,
    /// plus a small (2% + 1 MiB) overhead. Used for the 2 GiB warning and the 4 GiB
    /// explicit-confirmation gate before anything is composed.
    /// </summary>
    public static long EstimateIpaBytes(long templateBytes, long packBytes, long romBytes, SingleGameIpaBundlePayload? payload) =>
        EstimateIpaBytes(templateBytes, packBytes, romBytes, payload?.PayloadBytes ?? 0);

    /// <summary>Payload-byte overload for previews that only know the sizes.</summary>
    public static long EstimateIpaBytes(long templateBytes, long packBytes, long romBytes, long payloadBytes)
    {
        var total = Math.Max(0, templateBytes) + Math.Max(0, packBytes) + Math.Max(0, romBytes)
                    + Math.Max(0, payloadBytes);
        return total + total / 50 + (1L << 20);
    }

    private static string FormatBytes(long bytes) => bytes switch
    {
        >= 1L << 30 => (bytes / (double)(1L << 30)).ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) + " GiB",
        >= 1L << 20 => (bytes / (double)(1L << 20)).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture) + " MiB",
        _ => bytes.ToString(System.Globalization.CultureInfo.InvariantCulture) + " B",
    };

    private static bool TryParseTitleId(string? value, out ulong titleId)
    {
        titleId = 0;
        return value is { Length: 16 }
               && ulong.TryParse(value, System.Globalization.NumberStyles.HexNumber,
                   System.Globalization.CultureInfo.InvariantCulture, out titleId);
    }

    private static bool IsUpdateTitleOf(string? title, string baseTitle)
    {
        if (!TryParseTitleId(title, out var update) || !TryParseTitleId(baseTitle, out var baseGame))
        {
            return false;
        }
        return (update >> 32) == 0x0004_000E && (update & 0xFFFF_FFFF) == (baseGame & 0xFFFF_FFFF);
    }

    private static bool IsDlcTitleOf(string? title, string baseTitle)
    {
        if (!TryParseTitleId(title, out var dlc) || !TryParseTitleId(baseTitle, out var baseGame))
        {
            return false;
        }
        return (dlc >> 32) == 0x0004_008C && (dlc & 0xFFFF_FFFF) == (baseGame & 0xFFFF_FFFF);
    }

    private static (string Sha256, long Bytes) HashFile(string path)
    {
        using var stream = File.OpenRead(path);
        using var sha = SHA256.Create();
        var bytes = stream.Length;
        return (Convert.ToHexStringLower(sha.ComputeHash(stream)), bytes);
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch (IOException)
        {
            // best effort
        }
    }

    private static void TryDeleteDirectory(string path)
    {
        try
        {
            if (Directory.Exists(path))
            {
                Directory.Delete(path, recursive: true);
            }
        }
        catch (IOException)
        {
            // best effort
        }
    }
}
