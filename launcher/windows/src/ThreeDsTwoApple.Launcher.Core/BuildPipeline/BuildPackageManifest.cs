using System.IO.Compression;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Platform;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>Where an imported .32a's build cache entry ended up.</summary>
public enum BuildCacheImportStatus
{
    /// <summary>The package manifest matched the current recipe; the GamePack can be reused.</summary>
    Recorded,

    /// <summary>Manifest exists but was built with another toolchain/build recipe; Deploy must recompile.</summary>
    Mismatch,

    /// <summary>The package has no embedded game data, so no safe cache record can be written.</summary>
    NoGameData,

    /// <summary>No usable manifest (old CLI/malformed package); Deploy will recompile.</summary>
    Missing,
}

/// <summary>Schema-2 update block read from a .32a manifest.</summary>
/// <remarks>
/// The update data is the decrypted update CIA the AOT GamePack was compiled
/// from: <see cref="AotPackSha256"/> must equal the manifest pack SHA-256. The
/// update identity is authoritative in the manifest; the packaged GameInfo.json
/// is never used as the identity source.
/// </remarks>
public sealed record BuildPackageUpdateInfo(
    string File,
    string TitleID,
    int Version,
    int ContentCount,
    long ContentZeroBytes,
    long Bytes,
    string Sha256,
    string AotPackSha256);

/// <summary>Schema-2 decrypted DLC entry read from a .32a manifest (data-only).</summary>
public sealed record BuildPackageDlcInfo(
    string File,
    string TitleID,
    int Version,
    int ContentCount,
    long Bytes,
    string Sha256);

/// <summary>Manifest v1/v2 fields read from a .32a (builder/pack/src/builds.rs).</summary>
public sealed record BuildPackageManifestInfo(
    string Format,
    int SchemaVersion,
    string TitleID,
    string DisplayName,
    string ProductCode,
    int AotVersion,
    string AppVersion,
    DateTimeOffset BuiltAt,
    string Platform,
    string ClangVersion,
    string LlvmVersion,
    string OptLevel,
    bool Lto,
    bool FastMath,
    string PackFile,
    long PackBytes,
    string PackSha256,
    int PackAbiVersion,
    bool RomIncluded,
    string? RomSha256,
    long? RomBytes,
    string SourceLauncherVersion,
    BuildPackageUpdateInfo? Update = null,
    IReadOnlyList<BuildPackageDlcInfo>? Dlc = null)
{
    public string BuildOptionsMarker =>
        "opt=" + OptLevel + ";lto=" + (Lto ? 1 : 0) + ";fastmath=" + (FastMath ? 1 : 0);

    /// <summary>Whether the manifest carries schema-2 update/DLC payload data.</summary>
    public bool HasPayload => Update is not null || (Dlc is { Count: > 0 });

    /// <summary>Sum of the carried update/DLC bytes (0 for a schema-1 manifest).</summary>
    public long PayloadBytes => (Update?.Bytes ?? 0) + (Dlc?.Sum(dlc => dlc.Bytes) ?? 0);
}

/// <summary>
/// Reads and validates the manifest.json inside a .32a ZIP and, when the package
/// was built with the current launcher's recipe/toolchain, turns it into the
/// LibraryEntry.Build cache record (0.2.2-beta6). The pack CLI is still the only
/// writer/parser of the format; this reader never re-implements the package layout:
/// it reads one JSON entry and stores the recorded build identity.
/// </summary>
public static class BuildPackageManifestReader
{
    public const string ManifestEntryName = "manifest.json";
    public const string BuildFormat = "3ds2apple-build";

    /// <summary>Oldest manifest schema this reader accepts (no payload data).</summary>
    public const int MinSupportedSchemaVersion = 1;

    /// <summary>Newest manifest schema this reader accepts (schema-2 update/DLC payloads).</summary>
    public const int MaxSupportedSchemaVersion = 2;

    /// <summary>Current schema version written by the pack CLI.</summary>
    public const int SupportedSchemaVersion = MaxSupportedSchemaVersion;

    /// <summary>Fixed update entry name carried by a schema-2 package.</summary>
    public const string UpdateEntryFileName = "update.cia";

    /// <summary>DLC directory prefix inside a schema-2 package.</summary>
    public const string DlcDirectoryName = "dlc";

    private const int MaxManifestBytes = 1_048_576;
    private const int MaxDlcFiles = 64;
    private const ulong BaseTitlePrefix = 0x0004_0000;
    private const ulong UpdateTitlePrefix = 0x0004_000E;
    private const ulong DlcTitlePrefix = 0x0004_008C;

    /// <summary>True for a canonical 16 upper-case hex title id.</summary>
    public static bool IsCanonicalTitleId(string? value) =>
        !string.IsNullOrWhiteSpace(value)
        && value.Length == 16
        && value == value.ToUpperInvariant()
        && value.All(Uri.IsHexDigit);

    /// <summary>True for a 64 lower-case hex SHA-256 (the builder's canonical form).</summary>
    public static bool IsSha256(string? value) =>
        !string.IsNullOrWhiteSpace(value)
        && value.Length == 64
        && value.All(character => character is >= '0' and <= '9' or >= 'a' and <= 'f');

    /// <summary>
    /// Read the manifest from the .32a ZIP. Returns false with a readable reason for
    /// old/malformed packages; callers fall back to "no build cache recorded".
    /// </summary>
    public static bool TryRead(string packagePath, out BuildPackageManifestInfo? manifest, out string? error)
    {
        manifest = null;
        error = null;
        try
        {
            using var archive = ZipFile.OpenRead(packagePath);
            var entry = archive.Entries.FirstOrDefault(candidate =>
                string.Equals(candidate.FullName, ManifestEntryName, StringComparison.OrdinalIgnoreCase));
            if (entry is null)
            {
                error = "the .32a has no " + ManifestEntryName + " (older CLI); the build cache cannot be recorded";
                return false;
            }
            if (entry.Length <= 0 || entry.Length > MaxManifestBytes)
            {
                error = "the .32a " + ManifestEntryName + " has an unsupported size (" + entry.Length + " bytes)";
                return false;
            }
            string text;
            using (var stream = entry.Open())
            using (var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true))
            {
                text = reader.ReadToEnd();
            }
            using var document = JsonDocument.Parse(text);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                error = "the .32a " + ManifestEntryName + " is not a JSON object";
                return false;
            }
            var format = Text(root, "format");
            var schemaVersion = Integer(root, "schemaVersion");
            if (!string.Equals(format, BuildFormat, StringComparison.Ordinal))
            {
                error = "unsupported build manifest format " + (format ?? "(missing)");
                return false;
            }
            if (schemaVersion is not { } manifestSchema
                || manifestSchema < MinSupportedSchemaVersion
                || manifestSchema > MaxSupportedSchemaVersion)
            {
                error = "unsupported build manifest schemaVersion " + (schemaVersion?.ToString() ?? "(missing)")
                    + " (this launcher understands " + MinSupportedSchemaVersion + " or " + MaxSupportedSchemaVersion + ")";
                return false;
            }
            var titleId = NormalizeTitleId(Text(root, "titleID"));
            if (!IsCanonicalTitleId(titleId))
            {
                error = "the build manifest has no valid titleID";
                return false;
            }
            var pack = Object(root, "pack");
            var packFile = Text(pack, "file") ?? string.Empty;
            var packBytes = Long(pack, "bytes") ?? 0;
            var packSha = Text(pack, "sha256");
            var packAbi = Integer(pack, "abiVersion") ?? 0;
            if (packBytes <= 0 || !IsSha256(packSha))
            {
                error = "the build manifest pack reference is incomplete";
                return false;
            }
            // Schema 2 is a payload increment over v1: it is valid only when it
            // actually carries update/DLC data, and a v1 manifest must not hide it.
            BuildPackageUpdateInfo? update = null;
            IReadOnlyList<BuildPackageDlcInfo>? dlc = null;
            if (manifestSchema == MinSupportedSchemaVersion)
            {
                if (root.TryGetProperty("update", out _) || root.TryGetProperty("dlc", out _))
                {
                    error = "build manifest schemaVersion 1 must not carry update/DLC payload fields";
                    return false;
                }
            }
            else if (!TryReadPayload(root, titleId, packSha!, out update, out dlc, out error))
            {
                return false;
            }
            var buildOptions = Object(root, "buildOptions");
            var optLevel = Text(buildOptions, "optLevel") ?? string.Empty;
            if (optLevel is not ("O1" or "O2" or "O3" or "Oz"))
            {
                error = "the build manifest buildOptions.optLevel is invalid";
                return false;
            }
            var builtAtText = Text(root, "builtAt");
            if (!DateTimeOffset.TryParse(
                    builtAtText,
                    System.Globalization.CultureInfo.InvariantCulture,
                    System.Globalization.DateTimeStyles.AssumeUniversal | System.Globalization.DateTimeStyles.AdjustToUniversal,
                    out var builtAt))
            {
                error = "the build manifest builtAt timestamp is invalid";
                return false;
            }
            var toolchain = Object(root, "toolchain");
            var rom = Object(root, "rom");
            var sourceLauncher = Object(root, "sourceLauncher");
            manifest = new BuildPackageManifestInfo(
                format!,
                schemaVersion!.Value,
                titleId,
                Text(root, "displayName") ?? titleId,
                Text(root, "productCode") ?? string.Empty,
                Integer(root, "aotVersion") ?? 0,
                Text(root, "appVersion") ?? string.Empty,
                builtAt,
                Text(root, "platform") ?? string.Empty,
                Text(toolchain, "clang") ?? string.Empty,
                Text(toolchain, "llvm") ?? string.Empty,
                optLevel,
                Boolean(buildOptions, "lto") ?? false,
                Boolean(buildOptions, "fastMath") ?? false,
                packFile,
                packBytes,
                packSha!,
                packAbi,
                Boolean(rom, "included") ?? false,
                Text(rom, "sha256"),
                Long(rom, "bytes"),
                Text(sourceLauncher, "version") ?? string.Empty,
                update,
                dlc);
            return true;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidDataException
                                           or JsonException or NotSupportedException or System.Security.SecurityException)
        {
            error = "the .32a manifest could not be read: " + exception.Message;
            return false;
        }
    }

    /// <summary>
    /// Build the LibraryEntry.Build record for an imported .32a. Mirrors
    /// <see cref="BuildArtifacts.CaptureAsync"/> so the same BuildCachePolicy decides
    /// reuse vs recompile. Only fields the pack CLI records in manifest v1 are
    /// compared; recompiler/shim/catalogue ABI are launcher constants, and a missing
    /// toolchain marker (old CLI) is treated as a mismatch rather than assumed.
    /// </summary>
    public static bool TryCreateArtifact(
        string packagePath,
        BuildCompatibility current,
        out BuildArtifact? artifact,
        out BuildCacheImportStatus status,
        out string? detail)
    {
        artifact = null;
        status = BuildCacheImportStatus.Missing;
        detail = null;
        if (!TryRead(packagePath, out var manifest, out var error) || manifest is null)
        {
            detail = error;
            return false;
        }
        if (!manifest.RomIncluded || !IsSha256(manifest.RomSha256) || manifest.RomBytes is not > 0)
        {
            status = BuildCacheImportStatus.NoGameData;
            detail = "the .32a does not embed the game data, so a ROM hash cannot be recorded";
            return false;
        }
        if (manifest.PackAbiVersion != current.GamePackAbi)
        {
            status = BuildCacheImportStatus.Mismatch;
            detail = "the package GamePack ABI " + manifest.PackAbiVersion + " differs from this launcher (" + current.GamePackAbi + ")";
            return false;
        }
        // Linux builds GamePacks locally with its bundled toolchain, but an imported
        // .32a may have been produced on Windows/macOS with different toolchain versions.
        // The package's recorded toolchain is therefore not comparable to this host's;
        // trust the package ABI + embedded ROM and record the artifact under the current
        // (stable) Linux recipe marker so BuildCachePolicy reuses it on Deploy.
        if (!LauncherPlatform.IsLinux)
        {
            var clang = manifest.ClangVersion.Trim();
            var llvm = manifest.LlvmVersion.Trim();
            if (clang.Length == 0 || llvm.Length == 0
                || string.Equals(clang, BuildCompatibility.UnknownVersion, StringComparison.OrdinalIgnoreCase)
                || string.Equals(llvm, BuildCompatibility.UnknownVersion, StringComparison.OrdinalIgnoreCase))
            {
                status = BuildCacheImportStatus.Mismatch;
                detail = "the package manifest does not record the toolchain versions (old CLI); recompiling is required";
                return false;
            }
            if (!string.Equals(clang, current.ClangVersion, StringComparison.Ordinal)
                || !string.Equals(llvm, current.Ld64Version, StringComparison.Ordinal))
            {
                status = BuildCacheImportStatus.Mismatch;
                detail = "the package was built with another toolchain (clang " + clang + ", llvm " + llvm
                    + "; this launcher has clang " + current.ClangVersion + ", llvm " + current.Ld64Version + ")";
                return false;
            }
            if (!string.Equals(manifest.BuildOptionsMarker, current.BuildOptions, StringComparison.OrdinalIgnoreCase))
            {
                status = BuildCacheImportStatus.Mismatch;
                detail = "the package was built with different AOT build options (" + manifest.BuildOptionsMarker
                    + "; this launcher uses " + current.BuildOptions + ")";
                return false;
            }
        }
        artifact = new BuildArtifact
        {
            BuildCompatVersion = current.BuildCompatVersion,
            BuildCompatShort = current.ShortVersion,
            RomSha256 = manifest.RomSha256!,
            RomBytes = manifest.RomBytes!.Value,
            PackSha256 = manifest.PackSha256,
            PackBytes = manifest.PackBytes,
            BuildName = BuildSlug.From(manifest.DisplayName, manifest.TitleID),
            LauncherVersion = manifest.SourceLauncherVersion,
            BuiltAt = manifest.BuiltAt,
        };
        status = BuildCacheImportStatus.Recorded;
        detail = LauncherPlatform.IsLinux
            ? "build cache recorded from the package manifest; Linux reuses the imported GamePack without recompiling"
            : "build cache recorded from the package manifest (" + current.ShortVersion + ")";
        return true;
    }

    private static string NormalizeTitleId(string? titleId) =>
        (titleId ?? string.Empty).Trim().ToUpperInvariant();

    /// <summary>
    /// Read and validate the schema-2 update/DLC payload block.
    /// The manifest is the authoritative update identity: the update's
    /// `aotPackSha256` must equal the pack SHA-256 and every DLC title id must
    /// belong to the base game. Validation mirrors builder/pack/src/builds.rs.
    /// </summary>
    private static bool TryReadPayload(
        JsonElement root,
        string titleId,
        string packSha256,
        out BuildPackageUpdateInfo? update,
        out IReadOnlyList<BuildPackageDlcInfo>? dlc,
        out string? error)
    {
        update = null;
        dlc = null;
        error = null;
        if (!TryParseTitleId(titleId, out var baseTitle))
        {
            error = "the build manifest titleID is not a title id";
            return false;
        }
        var hasUpdate = root.TryGetProperty("update", out var updateElement)
                        && updateElement.ValueKind == JsonValueKind.Object;
        var dlcElement = root.TryGetProperty("dlc", out var dlcArray) && dlcArray.ValueKind == JsonValueKind.Array
            ? dlcArray
            : (JsonElement?)null;
        var hasDlc = dlcElement is { } array && array.GetArrayLength() > 0;
        if (!hasUpdate && !hasDlc)
        {
            error = "build manifest schemaVersion 2 requires an update or DLC payload";
            return false;
        }
        if (hasUpdate)
        {
            var file = Text(updateElement, "file") ?? string.Empty;
            if (!string.Equals(file, UpdateEntryFileName, StringComparison.Ordinal))
            {
                error = "manifest update.file must be '" + UpdateEntryFileName + "'";
                return false;
            }
            var updateTitleText = Text(updateElement, "titleID");
            if (updateTitleText is null
                || !IsCanonicalTitleId(updateTitleText)
                || !TryParseTitleId(updateTitleText, out var updateTitle)
                || (updateTitle >> 32) != UpdateTitlePrefix
                || (updateTitle & 0xFFFF_FFFF) != (baseTitle & 0xFFFF_FFFF))
            {
                error = "manifest update.titleID is not an update title of this base game";
                return false;
            }
            var version = Integer(updateElement, "version") ?? 0;
            var contentCount = Integer(updateElement, "contentCount") ?? 0;
            var contentZeroBytes = Long(updateElement, "contentZeroBytes") ?? 0;
            var bytes = Long(updateElement, "bytes") ?? 0;
            var sha = Text(updateElement, "sha256");
            var aotPackSha = Text(updateElement, "aotPackSha256");
            if (version is < 1 or > 0xFFFF || contentCount < 1 || contentZeroBytes <= 0 || bytes <= 0
                || !IsSha256(sha) || !IsSha256(aotPackSha))
            {
                error = "manifest update payload is incomplete or invalid";
                return false;
            }
            if (!string.Equals(aotPackSha, packSha256, StringComparison.OrdinalIgnoreCase))
            {
                error = "manifest update.aotPackSha256 does not match the GamePack; the update data must be the update the pack was built from";
                return false;
            }
            update = new BuildPackageUpdateInfo(
                UpdateEntryFileName,
                updateTitleText,
                version,
                contentCount,
                contentZeroBytes,
                bytes,
                sha!,
                aotPackSha!);
        }
        if (dlcElement is { } array2)
        {
            var count = array2.GetArrayLength();
            if (count < 1 || count > MaxDlcFiles)
            {
                error = "manifest dlc entries are outside 1.." + MaxDlcFiles;
                return false;
            }
            var entries = new List<BuildPackageDlcInfo>(count);
            string? previousTitle = null;
            foreach (var entry in array2.EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.Object)
                {
                    error = "manifest dlc entry is not an object";
                    return false;
                }
                var file = Text(entry, "file") ?? string.Empty;
                var dlcTitleText = Text(entry, "titleID");
                if (dlcTitleText is null
                    || !IsCanonicalTitleId(dlcTitleText)
                    || !TryParseTitleId(dlcTitleText, out var dlcTitle)
                    || (dlcTitle >> 32) != DlcTitlePrefix
                    || (dlcTitle & 0xFFFF_FFFF) != (baseTitle & 0xFFFF_FFFF))
                {
                    error = "manifest dlc.titleID is not a DLC title of this base game";
                    return false;
                }
                if (!string.Equals(file, DlcDirectoryName + "/" + dlcTitleText + ".cia", StringComparison.Ordinal))
                {
                    error = "manifest dlc.file must be 'dlc/<DLC_TITLEID>.cia'";
                    return false;
                }
                var version = Integer(entry, "version") ?? 0;
                var contentCount = Integer(entry, "contentCount") ?? 0;
                var bytes = Long(entry, "bytes") ?? 0;
                var sha = Text(entry, "sha256");
                if (version is < 0 or > 0xFFFF || contentCount < 1 || bytes <= 0 || !IsSha256(sha))
                {
                    error = "manifest dlc payload is incomplete or invalid";
                    return false;
                }
                if (previousTitle is not null
                    && string.CompareOrdinal(previousTitle, dlcTitleText) >= 0)
                {
                    error = "manifest dlc entries must be unique and sorted by titleID";
                    return false;
                }
                previousTitle = dlcTitleText;
                entries.Add(new BuildPackageDlcInfo(file, dlcTitleText, version, contentCount, bytes, sha!));
            }
            dlc = entries;
        }
        return true;
    }

    private static bool TryParseTitleId(string? value, out ulong titleId)
    {
        titleId = 0;
        return value is { Length: 16 }
               && ulong.TryParse(value, System.Globalization.NumberStyles.HexNumber,
                   System.Globalization.CultureInfo.InvariantCulture, out titleId);
    }

    private static JsonElement? Object(JsonElement? parent, string name)
    {
        if (parent is not { ValueKind: JsonValueKind.Object } value || !value.TryGetProperty(name, out var child)
            || child.ValueKind != JsonValueKind.Object)
        {
            return null;
        }
        return child;
    }

    private static string? Text(JsonElement? parent, string name) =>
        parent is { ValueKind: JsonValueKind.Object } value && value.TryGetProperty(name, out var child)
            && child.ValueKind == JsonValueKind.String
            ? child.GetString()
            : null;

    private static int? Integer(JsonElement? parent, string name) =>
        parent is { ValueKind: JsonValueKind.Object } value && value.TryGetProperty(name, out var child)
            && child.ValueKind == JsonValueKind.Number && child.TryGetInt32(out var number)
            ? number
            : null;

    private static long? Long(JsonElement? parent, string name)
    {
        if (parent is not { ValueKind: JsonValueKind.Object } value || !value.TryGetProperty(name, out var child)
            || child.ValueKind != JsonValueKind.Number)
        {
            return null;
        }
        return child.TryGetInt64(out var number) ? number : null;
    }

    private static bool? Boolean(JsonElement? parent, string name) =>
        parent is { ValueKind: JsonValueKind.Object } value && value.TryGetProperty(name, out var child)
            ? child.ValueKind switch
            {
                JsonValueKind.True => true,
                JsonValueKind.False => false,
                _ => null,
            }
            : null;
}
