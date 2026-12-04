using System.Text.Json.Serialization;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Deploy;

/// <summary>Pack record in the pushed GameInfo.json (informational: the pack itself lives in the app bundle).</summary>
public sealed record GameInfoPack(
    [property: JsonPropertyName("file")] string File,
    [property: JsonPropertyName("size")] long Size,
    [property: JsonPropertyName("sha256")] string Sha256);

/// <summary>ROM record exactly as the iOS shell expects it in GameInfo.json.</summary>
public sealed record GameInfoRom(
    [property: JsonPropertyName("file")] string File,
    [property: JsonPropertyName("size")] long Size,
    [property: JsonPropertyName("sha256")]
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    string? Sha256);

/// <summary>
/// One decrypted DLC CIA pushed to <c>Documents/Games/&lt;BASE_TITLEID&gt;/dlc/</c>.
/// The iOS app scans that folder itself (the runtime receives the paths through
/// <c>zk_set_dlc_paths</c>); this block is launcher/debug metadata only.
/// </summary>
public sealed record GameInfoDlc(
    [property: JsonPropertyName("file")] string File,
    [property: JsonPropertyName("titleID")] string TitleID,
    [property: JsonPropertyName("version")] uint Version,
    [property: JsonPropertyName("size")] long Size,
    [property: JsonPropertyName("sha256")] string Sha256,
    [property: JsonPropertyName("contentCount")] int ContentCount);

/// <summary>Optional decrypted update CIA associated with the base game.</summary>
public sealed record GameInfoUpdate(
    [property: JsonPropertyName("file")] string File,
    [property: JsonPropertyName("titleID")] string TitleID,
    [property: JsonPropertyName("version")] uint Version,
    [property: JsonPropertyName("bytes")] long Bytes,
    [property: JsonPropertyName("sha256")] string Sha256);

/// <summary>
/// Optional metadata for the user's texture pack pushed under
/// <c>Documents/data/&lt;TITLEID&gt;/mods/&lt;TITLEID&gt;/textures</c> (the runtime data directory).
/// The shell ignores this block; it lets the launcher/UI show what was pushed.
/// </summary>
public sealed record GameInfoTexturePack(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("files")] int Files,
    [property: JsonPropertyName("bytes")] long Bytes,
    [property: JsonPropertyName("sha256")] string Sha256,
    [property: JsonPropertyName("path")] string Path);

/// <summary>
/// <c>Documents/Games/&lt;TITLEID&gt;/GameInfo.json</c>, schemaVersion 1.
/// </summary>
/// <remarks>
/// Split agreed with the shell task after the architecture correction:
///  - the shell loads GamePack.dylib from the app bundle through the bundle
///    GameCatalog.json (signed as part of the app IPA);
///  - Documents only carries the user's GameRom.cci/GameRom.cia, an optional cover.png and
///    this manifest;
///  - the optional pack{} block is informational metadata (bundle-relative path,
///    size, hash) and must not be resolved as a Documents file;
///  - the shell verifies the ROM size/sha256 when present and otherwise shows
///    "Data missing" until the push completes.
///
/// The launcher already reads the ROM's SMDH while importing (icon, localized
/// titles, publisher, region lockout). So the pushed manifest carries that base
/// metadata too, and the phone's library card needs no ROM parsing at all:
///  - <see cref="DisplayName"/> is the title for the launcher's current UI
///    language (GameNames.Resolve: zh-Hans/en, then the pack CLI's default);
///  - <see cref="DisplayNames"/> keeps every localized SMDH title as written
///    (original languages preserved) so the shell can re-pick for its own UI;
///  - <see cref="Publisher"/>, <see cref="Region"/> and <see cref="Cover"/> are
///    optional additive fields (old shells ignore them, old launchers omit them);
///  - <see cref="Cover"/> is the file name pushed next to the manifest
///    (<c>cover.png</c>), never an absolute path and never committed to git;
///  - <see cref="GameInfoRom.Size"/> is the real size of the pushed data file
///    (the shell cross-checks it while scanning), <see cref="PushedAt"/> and
///    <see cref="LauncherVersion"/> record the push provenance.
/// Unknown fields are ignored by the shell, so launcher additions stay safe.
/// </remarks>
public sealed record GameInfoDocument(
    [property: JsonPropertyName("schemaVersion")] int SchemaVersion,
    [property: JsonPropertyName("titleID")] string TitleID,
    [property: JsonPropertyName("displayName")] string DisplayName,
    [property: JsonPropertyName("productCode")] string? ProductCode,
    [property: JsonPropertyName("aot")] bool Aot,
    [property: JsonPropertyName("aotVersion")] int AotVersion,
    [property: JsonPropertyName("packABIVersion")] int PackAbiVersion,
    [property: JsonPropertyName("registrationSymbol")] string RegistrationSymbol,
    [property: JsonPropertyName("saveNamespace")] string SaveNamespace,
    [property: JsonPropertyName("pack")] GameInfoPack? Pack,
    [property: JsonPropertyName("packBundled")] bool? PackBundled,
    [property: JsonPropertyName("rom")] GameInfoRom Rom,
    [property: JsonPropertyName("launcherVersion")] string LauncherVersion,
    [property: JsonPropertyName("pushedAt")] string PushedAt,
    [property: JsonPropertyName("notes")] string? Notes = null,
    [property: JsonPropertyName("displayNames")] IReadOnlyDictionary<string, string>? DisplayNames = null,
    [property: JsonPropertyName("publisher")] string? Publisher = null,
    [property: JsonPropertyName("region")] string? Region = null,
    [property: JsonPropertyName("cover")] string? Cover = null,
    [property: JsonPropertyName("texturePack")] GameInfoTexturePack? TexturePack = null,
    [property: JsonPropertyName("update")] GameInfoUpdate? Update = null,
    [property: JsonPropertyName("dlc")] IReadOnlyList<GameInfoDlc>? Dlc = null);

/// <summary>Builds and writes the pushed GameInfo.json (single writer for the launcher).</summary>
public static class GameInfoWriter
{
    public const string GamePackFileName = "GamePack.dylib";
    public const string GameRomFileName = "GameRom.cci";
    public const string GameRomCiaFileName = "GameRom.cia";
    public const string GameInfoFileName = "GameInfo.json";

    /// <summary>
    /// Large ROMs are streamed/read on the phone; recording rom.sha256 makes the
    /// shell hash the whole file at startup, which caused iOS jetsam for multi-GB
    /// games (rpages 1.7-1.9 GB) before streaming could begin. Keep the size for
    /// the cheap scan check, but omit the optional SHA-256 at/above this threshold.
    /// The shell treats a missing hash as "do not background-verify" (schema 1
    /// already documents both rom.size and rom.sha256 as optional).
    /// </summary>
    public const long StreamingRomSha256ThresholdBytes = 1L << 30;

    public static bool RecordRomSha256(long romBytes) => romBytes < StreamingRomSha256ThresholdBytes;

    /// <summary>ROM containers the launcher can push as <c>GameRom.&lt;ext&gt;</c>.</summary>
    public static readonly IReadOnlyList<string> RomFileExtensions = new[] { "cci", "3ds", "ncch", "cxi", "cia" };

    /// <summary>
    /// Remote ROM name for a source ROM. Existing NCSD/NCCH games keep the
    /// historical <c>GameRom.cci</c> name (iOS shells expect it); a decrypted
    /// CIA is pushed as <c>GameRom.cia</c>, which the 0.3.6 shell accepts.
    /// </summary>
    public static string GameRomFileNameForPath(string romPath)
    {
        var extension = Path.GetExtension(romPath ?? string.Empty).TrimStart('.').ToLowerInvariant();
        return extension == "cia" ? GameRomCiaFileName : GameRomFileName;
    }

    /// <summary>Validate a caller-supplied canonical remote ROM name.</summary>
    public static string NormalizeGameRomFileName(string? romFileName)
    {
        if (string.IsNullOrWhiteSpace(romFileName))
        {
            return GameRomFileName;
        }
        var trimmed = romFileName.Trim();
        if (trimmed != GameRomFileName && trimmed != GameRomCiaFileName)
        {
            throw new ArgumentException("romFileName must be '" + GameRomFileName + "' or '" + GameRomCiaFileName + "'.", nameof(romFileName));
        }
        return trimmed;
    }
    public const string FrameworksDirectory = "Frameworks";

    /// <summary>Cover image pushed next to the ROM (the SMDH icon or a user cover).</summary>
    public const string CoverFileName = "cover.png";

    public static GameInfoDocument Build(
        string titleId,
        string displayName,
        string? productCode,
        int aotVersion,
        string? packSha256,
        long? packBytes,
        string? romSha256,
        long romBytes,
        DateTimeOffset pushedAt,
        string? notes = null,
        IReadOnlyDictionary<string, string>? displayNames = null,
        string? publisher = null,
        string? region = null,
        string? cover = null,
        TexturePackInfo? texturePack = null,
        string? romFileName = null,
        UpdatePackageInfo? update = null,
        bool includeRomSha256 = true,
        IReadOnlyList<DlcPackageInfo>? dlc = null)
    {
        var normalizedTitle = NormalizeTitleId(titleId);
        if (includeRomSha256)
        {
            ValidateSha256(romSha256 ?? string.Empty, nameof(romSha256));
        }
        if (romBytes <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(romBytes), "GameRom size must be positive.");
        }
        if (string.IsNullOrWhiteSpace(displayName))
        {
            displayName = normalizedTitle;
        }
        else
        {
            displayName = displayName.Trim();
        }
        GameInfoPack? pack = null;
        if (!string.IsNullOrWhiteSpace(packSha256))
        {
            ValidateSha256(packSha256, nameof(packSha256));
            if (packBytes is not > 0)
            {
                throw new ArgumentOutOfRangeException(nameof(packBytes), "GamePack size must be positive when a pack hash is recorded.");
            }
            pack = new GameInfoPack(FrameworksDirectory + "/GamePack-" + normalizedTitle + ".dylib", packBytes.Value, packSha256);
        }
        var textureMetadata = NormalizeTexturePack(texturePack, normalizedTitle);
        var updateMetadata = NormalizeUpdate(update, normalizedTitle);
        var dlcMetadata = NormalizeDlc(dlc, normalizedTitle);
        return new GameInfoDocument(
            LauncherInfo.GameInfoSchemaVersion,
            normalizedTitle,
            displayName,
            TrimOptional(productCode, nameof(productCode), 64),
            true,
            Math.Max(1, aotVersion),
            LauncherInfo.GamePackAbiVersion,
            LauncherInfo.RegistrationSymbol,
            normalizedTitle,
            pack,
            pack is null ? null : true,
            new GameInfoRom(NormalizeGameRomFileName(romFileName), romBytes, includeRomSha256 ? romSha256 : null),
            LauncherInfo.GameInfoLauncherVersion,
            pushedAt.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'"),
            TrimOptional(notes, nameof(notes), 500),
            NormalizeDisplayNames(displayNames),
            TrimOptional(publisher, nameof(publisher), 120),
            TrimOptional(region, nameof(region), 40),
            NormalizeCover(cover),
            textureMetadata,
            updateMetadata,
            dlcMetadata);
    }

    public static async Task WriteAsync(string path, GameInfoDocument document, CancellationToken cancellationToken = default)
    {
        var directory = Path.GetDirectoryName(Path.GetFullPath(path));
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }
        var json = System.Text.Json.JsonSerializer.Serialize(document, Json.WriteOptions) + "\n";
        await File.WriteAllTextAsync(path, json, cancellationToken).ConfigureAwait(false);
    }

    public static async Task<GameInfoDocument?> ReadAsync(string path, CancellationToken cancellationToken = default)
    {
        if (!File.Exists(path))
        {
            return null;
        }
        var text = await File.ReadAllTextAsync(path, cancellationToken).ConfigureAwait(false);
        try
        {
            return System.Text.Json.JsonSerializer.Deserialize<GameInfoDocument>(text, Json.ReadOptions);
        }
        catch (System.Text.Json.JsonException)
        {
            return null;
        }
    }

    public static string NormalizeTitleId(string titleId)
    {
        var normalized = (titleId ?? string.Empty).Trim().ToUpperInvariant();
        if (normalized.Length != 16 || normalized.Any(c => !Uri.IsHexDigit(c)))
        {
            throw new ArgumentException("titleID must be 16 hex digits, got '" + titleId + "'.", nameof(titleId));
        }
        return normalized;
    }

    public static void ValidateSha256(string sha256, string parameterName)
    {
        if (string.IsNullOrWhiteSpace(sha256) || sha256.Length != 64 || sha256.Any(c => !Uri.IsHexDigit(c)))
        {
            throw new ArgumentException(parameterName + " must be a 64-character hex SHA-256.", parameterName);
        }
    }

    /// <summary>Trim an optional single-line metadata string; null/blank becomes null.</summary>
    private static string? TrimOptional(string? value, string parameterName, int maxLength)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return null;
        }
        var trimmed = value.Trim();
        ValidateSingleLine(trimmed, parameterName, maxLength);
        return trimmed;
    }

    /// <summary>
    /// Normalize the SMDH localized-title map: trimmed keys/values, sorted by
    /// language key for deterministic output, empty entries dropped. The values
    /// are game names, so control characters and over-long text are rejected
    /// rather than written into a shell manifest.
    /// </summary>
    private static IReadOnlyDictionary<string, string>? NormalizeDisplayNames(IReadOnlyDictionary<string, string>? displayNames)
    {
        if (displayNames is null || displayNames.Count == 0)
        {
            return null;
        }
        var normalized = new SortedDictionary<string, string>(StringComparer.Ordinal);
        foreach (var pair in displayNames)
        {
            var key = (pair.Key ?? string.Empty).Trim();
            var value = (pair.Value ?? string.Empty).Trim();
            if (key.Length == 0 || value.Length == 0)
            {
                continue;
            }
            if (key.Length > 20 || key.Any(c => c is ' ' || char.IsControl(c)))
            {
                throw new ArgumentException("displayNames key must be a single BCP-47-like language tag, got '" + key + "'.", nameof(displayNames));
            }
            ValidateSingleLine(value, "displayNames[" + key + "]", 120);
            normalized[key] = value;
        }
        if (normalized.Count > 32)
        {
            throw new ArgumentException("displayNames must hold at most 32 languages.", nameof(displayNames));
        }
        return normalized.Count == 0 ? null : normalized;
    }

    /// <summary>
    /// Metadata that a built/pushed GameInfo must carry when the GamePack was compiled
    /// from a decrypted update content rather than the base ROM. Display-free and safe to
    /// expose: it is just the update identity needed to match the pack to the runtime.
    /// </summary>
    public static GameInfoUpdate? UpdateMetadata(UpdatePackageInfo? update, string titleId) =>
        NormalizeUpdate(update, NormalizeTitleId(titleId));

    /// <summary>
    /// Add the update block to a provider-written GameInfo.json without deserializing
    /// and re-serializing the whole document (the pack CLI writes a compatible but not
    /// byte-identical schema; a typed round-trip would drop Rust-only fields such as
    /// pack.format/rom.path). Existing properties are preserved verbatim.
    /// </summary>
    public static async Task RecordUpdateMetadataAsync(
        string gameInfoPath,
        UpdatePackageInfo? update,
        string titleId,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(gameInfoPath) || !File.Exists(gameInfoPath))
        {
            return;
        }
        var metadata = UpdateMetadata(update, titleId);
        if (metadata is null)
        {
            return;
        }
        var text = await File.ReadAllTextAsync(gameInfoPath, cancellationToken).ConfigureAwait(false);
        if (System.Text.Json.Nodes.JsonNode.Parse(text) is not System.Text.Json.Nodes.JsonObject root)
        {
            throw new System.Text.Json.JsonException("GameInfo.json is not a JSON object.");
        }
        root["update"] = System.Text.Json.JsonSerializer.SerializeToNode(metadata, Json.WriteOptions);
        await File.WriteAllTextAsync(gameInfoPath, root.ToJsonString(Json.WriteOptions) + "\n", cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Validate the optional decrypted update metadata associated with the base game.</summary>
    private static GameInfoUpdate? NormalizeUpdate(UpdatePackageInfo? update, string normalizedTitle)
    {
        if (update is null)
        {
            return null;
        }
        if (!string.Equals(GameInfoWriter.NormalizeTitleId(update.BaseTitleID), normalizedTitle, StringComparison.OrdinalIgnoreCase))
        {
            throw new ArgumentException("Update metadata belongs to a different base title.", nameof(update));
        }
        var rawUpdateTitle = (update.UpdateTitleID ?? string.Empty).Trim();
        if (rawUpdateTitle.StartsWith("0x", StringComparison.OrdinalIgnoreCase))
        {
            rawUpdateTitle = rawUpdateTitle[2..];
        }
        if (rawUpdateTitle.Length != 16 || !rawUpdateTitle.All(Uri.IsHexDigit))
        {
            throw new ArgumentException("Update metadata title ID is not 16 hex digits.", nameof(update));
        }
        var updateTitle = rawUpdateTitle.ToUpperInvariant();
        if (((Convert.ToUInt64(updateTitle, 16) >> 32) & 0xFFFF_FFFF) != 0x0004_000E)
        {
            throw new ArgumentException("Update metadata title ID is not an update title (0004000E...).", nameof(update));
        }
        if (update.Version == 0 || update.CiaBytes <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(update), "Update version and size must be positive.");
        }
        ValidateSha256(update.CiaSha256, nameof(update));
        return new GameInfoUpdate("update.cia", updateTitle, update.Version, update.CiaBytes, update.CiaSha256.ToLowerInvariant());
    }

    /// <summary>Validate the optional texture-pack metadata pushed under the fixed mods path.</summary>
    private static GameInfoTexturePack? NormalizeTexturePack(TexturePackInfo? texturePack, string normalizedTitle)
    {
        if (texturePack is null)
        {
            return null;
        }
        if (texturePack.PngFiles <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(texturePack), "Texture pack file count must be positive.");
        }
        if (texturePack.Bytes <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(texturePack), "Texture pack size must be positive.");
        }
        ValidateSha256(texturePack.Sha256, nameof(texturePack));
        var name = TrimOptional(texturePack.Name, nameof(texturePack), 120) ?? "Texture pack";
        return new GameInfoTexturePack(
            name,
            texturePack.PngFiles,
            texturePack.Bytes,
            texturePack.Sha256.ToLowerInvariant(),
            LauncherInfo.DocumentsDataRelativePath + "/" + normalizedTitle + "/mods/" + normalizedTitle + "/textures");
    }

    /// <summary>
    /// Validate the optional DLC list: every entry belongs to this base game, has a
    /// 0004008C title id and a pushed dlc/ file name. Sorted for deterministic JSON;
    /// an empty list is omitted so a game without DLC keeps the exact old manifest.
    /// </summary>
    private static IReadOnlyList<GameInfoDlc>? NormalizeDlc(IReadOnlyList<DlcPackageInfo>? dlc, string normalizedTitle)
    {
        if (dlc is null || dlc.Count == 0)
        {
            return null;
        }
        if (dlc.Count > 32)
        {
            throw new ArgumentException("At most 32 DLC files can be recorded for one game.", nameof(dlc));
        }
        var entries = new SortedDictionary<string, GameInfoDlc>(StringComparer.Ordinal);
        foreach (var item in dlc)
        {
            if (item is null)
            {
                throw new ArgumentException("DLC metadata must not be null.", nameof(dlc));
            }
            var dlcTitle = NormalizeTitleId(item.DlcTitleID);
            if (!DlcPackageService.IsDlcTitle(dlcTitle))
            {
                throw new ArgumentException("DLC title ID " + dlcTitle + " is not a DLC title (0004008C...).", nameof(dlc));
            }
            if (!string.Equals(NormalizeTitleId(item.BaseTitleID), normalizedTitle, StringComparison.OrdinalIgnoreCase))
            {
                throw new ArgumentException("DLC metadata belongs to a different base title.", nameof(dlc));
            }
            var fileName = Path.GetFileName(item.CiaFileName ?? string.Empty);
            if (string.IsNullOrWhiteSpace(fileName) || !fileName.EndsWith(".cia", StringComparison.OrdinalIgnoreCase))
            {
                throw new ArgumentException("DLC metadata needs a .cia file name.", nameof(dlc));
            }
            if (item.CiaBytes <= 0 || item.ContentCount <= 0)
            {
                throw new ArgumentOutOfRangeException(nameof(dlc), "DLC size and content count must be positive.");
            }
            ValidateSha256(item.CiaSha256, nameof(dlc));
            entries[dlcTitle] = new GameInfoDlc(
                "dlc/" + fileName,
                dlcTitle,
                item.Version,
                item.CiaBytes,
                item.CiaSha256.ToLowerInvariant(),
                item.ContentCount);
        }
        return entries.Values.ToList();
    }

    /// <summary>The cover is a fixed file name pushed next to the ROM, never a path.</summary>
    private static string? NormalizeCover(string? cover)
    {
        if (string.IsNullOrWhiteSpace(cover))
        {
            return null;
        }
        var trimmed = cover.Trim();
        if (!string.Equals(trimmed, CoverFileName, StringComparison.Ordinal))
        {
            throw new ArgumentException("cover must be '" + CoverFileName + "' (got '" + cover + "').", nameof(cover));
        }
        return CoverFileName;
    }

    private static void ValidateSingleLine(string value, string parameterName, int maxLength)
    {
        if (value.Any(c => char.IsControl(c)))
        {
            throw new ArgumentException(parameterName + " must not contain control characters.", parameterName);
        }
        if (value.Length > maxLength)
        {
            throw new ArgumentException(parameterName + " must be at most " + maxLength + " characters.", parameterName);
        }
    }
}
