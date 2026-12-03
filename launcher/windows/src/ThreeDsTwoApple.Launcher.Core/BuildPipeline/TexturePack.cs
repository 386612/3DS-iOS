using System.Globalization;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.Models;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>Limits applied while importing an untrusted folder/zip texture pack.</summary>
public sealed record TexturePackLimits(
    int MaxFiles = 10000,
    long MaxBytes = 8L * 1024 * 1024 * 1024,
    long MaxFileBytes = 2L * 1024 * 1024 * 1024,
    int MaxPngDimension = 8192,
    int MaxManifestBytes = 1024 * 1024);

/// <summary>A rejected texture pack with a stable machine-readable code.</summary>
public sealed class TexturePackException : Exception
{
    public TexturePackException(string code, string message) : base(message) => Code = code;

    public string Code { get; }
}

/// <summary>One file stored in a validated texture pack (relative path uses '/').</summary>
public sealed record TexturePackFileInfo(string RelativePath, long Bytes, string Sha256, bool IsManifest = false);

/// <summary>Result of validating one pack directory.</summary>
public sealed record TexturePackManifest(
    string Name,
    int PngFiles,
    long Bytes,
    string Sha256,
    IReadOnlyList<TexturePackFileInfo> Files,
    bool HasPackJson,
    IReadOnlyList<string> Warnings);

/// <summary>Result of copying/validating one user texture pack into the workspace.</summary>
public sealed record TexturePackImportResult(
    TexturePackInfo Info,
    TexturePackManifest Manifest,
    string DirectoryPath);

/// <summary>
/// Validates Citra/Azahar PNG texture packs and stores them in the launcher
/// workspace. The runtime contract is the same one the pinned Zakuro loader
/// reads: a folder of PNGs named <c>tex1_&lt;w&gt;x&lt;h&gt;_&lt;hash&gt;_&lt;format&gt;</c>
/// (multi-level folders allowed), optionally a pack.json with
/// <c>options.use_new_hash</c>, <c>options.flip_png_files</c> and a
/// <c>textures</c> hash-to-file map. Only local user data: nothing here is
/// committed or bundled into the IPA.
/// </summary>
public static class TexturePackService
{
    public const string ManifestFileName = "pack.json";
    public const string StorageDirectoryName = "textures";

    /// <summary>Workspace root that holds one subdirectory per title ID.</summary>
    public static string PacksRoot(string workspaceRoot) => Path.Combine(workspaceRoot, StorageDirectoryName);

    public static string DirectoryFor(string workspaceRoot, string titleId)
    {
        var normalized = GameInfoWriter.NormalizeTitleId(titleId);
        return Path.Combine(PacksRoot(workspaceRoot), normalized);
    }

    /// <summary>
    /// Fast structural pre-flight of a user-selected texture pack before importing it: the
    /// source must exist, be a folder or a .zip, contain at least one usable colour PNG
    /// (valid PNG signature), optionally a readable pack.json, and stay inside the import
    /// limits. The full byte-level validation still runs inside ImportAsync; this lets the
    /// UI reject an obviously wrong selection with a clear error while keeping the
    /// previously imported pack (and its Remove entry) untouched.
    /// </summary>
    public static void ValidateSource(string sourcePath, TexturePackLimits? limits = null)
    {
        limits ??= new TexturePackLimits();
        var source = Path.GetFullPath(sourcePath);
        if (!File.Exists(source) && !Directory.Exists(source))
        {
            throw new TexturePackException("texture_pack_source_missing", "The texture pack source does not exist: " + source);
        }
        if (File.Exists(source))
        {
            if (!string.Equals(Path.GetExtension(source), ".zip", StringComparison.OrdinalIgnoreCase))
            {
                throw new TexturePackException("texture_pack_source_unsupported",
                    "Choose a texture pack folder or a .zip file, got: " + source);
            }
            ValidateZipSource(source, limits);
            return;
        }
        ValidateFolderSource(source, limits);
    }

    private static void ValidateFolderSource(string root, TexturePackLimits limits)
    {
        var files = 0;
        long totalBytes = 0;
        var pngFiles = 0;
        var enumeration = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            IgnoreInaccessible = false,
            AttributesToSkip = FileAttributes.ReparsePoint,
            ReturnSpecialDirectories = false,
        };
        foreach (var path in Directory.EnumerateFiles(root, "*", enumeration))
        {
            files++;
            if (files > limits.MaxFiles)
            {
                throw new TexturePackException("texture_pack_too_many_files", "The texture pack contains too many files.");
            }
            var info = new FileInfo(path);
            if (info.Length > limits.MaxFileBytes)
            {
                throw new TexturePackException("texture_pack_file_too_large", "Texture pack file is too large: " + Path.GetFileName(path));
            }
            totalBytes += info.Length;
            if (totalBytes > limits.MaxBytes)
            {
                throw new TexturePackException("texture_pack_too_large", "The texture pack exceeds the size limit.");
            }
            var name = Path.GetFileName(path);
            if (string.Equals(name, ManifestFileName, StringComparison.OrdinalIgnoreCase))
            {
                ValidateManifestSource(path, limits);
            }
            else if (IsColourPngName(name))
            {
                ValidatePngSignature(path, name);
                pngFiles++;
            }
        }
        if (pngFiles == 0)
        {
            throw new TexturePackException("texture_pack_no_png",
                "The texture pack contains no usable PNG textures. A pack needs at least one colour PNG (DDS/KTX and normal maps are not supported).");
        }
    }

    private static void ValidateZipSource(string path, TexturePackLimits limits)
    {
        using var archive = ZipFile.OpenRead(path);
        var files = 0;
        long totalBytes = 0;
        var pngFiles = 0;
        foreach (var entry in archive.Entries)
        {
            if (entry.FullName.EndsWith("/", StringComparison.Ordinal) || entry.Name.Length == 0)
            {
                continue;
            }
            files++;
            if (files > limits.MaxFiles)
            {
                throw new TexturePackException("texture_pack_too_many_files", "The texture pack contains too many files.");
            }
            var relative = entry.FullName.Replace('\\', '/');
            if (relative.StartsWith('/') || relative.Contains("../", StringComparison.Ordinal) || relative.StartsWith("../", StringComparison.Ordinal))
            {
                throw new TexturePackException("texture_pack_unsafe_path", "The texture pack .zip contains an unsafe path: " + entry.FullName);
            }
            if (entry.Length > limits.MaxFileBytes)
            {
                throw new TexturePackException("texture_pack_file_too_large", "Texture pack file is too large: " + entry.FullName);
            }
            totalBytes += entry.Length;
            if (totalBytes > limits.MaxBytes)
            {
                throw new TexturePackException("texture_pack_too_large", "The texture pack exceeds the size limit.");
            }
            var name = Path.GetFileName(relative);
            if (string.Equals(name, ManifestFileName, StringComparison.OrdinalIgnoreCase))
            {
                using var stream = entry.Open();
                ValidateManifestStream(stream, entry.Length, limits, entry.FullName);
            }
            else if (IsColourPngName(name))
            {
                using var stream = entry.Open();
                ValidatePngSignature(stream, entry.FullName);
                pngFiles++;
            }
        }
        if (pngFiles == 0)
        {
            throw new TexturePackException("texture_pack_no_png",
                "The texture pack .zip contains no usable PNG textures. A pack needs at least one colour PNG (DDS/KTX and normal maps are not supported).");
        }
    }

    private static void ValidateManifestSource(string path, TexturePackLimits limits)
    {
        using var stream = File.OpenRead(path);
        ValidateManifestStream(stream, stream.Length, limits, path);
    }

    private static void ValidateManifestStream(Stream stream, long length, TexturePackLimits limits, string label)
    {
        if (length > limits.MaxManifestBytes)
        {
            throw new TexturePackException("texture_pack_manifest_too_large", "pack.json is too large: " + label);
        }
        try
        {
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true, leaveOpen: true);
            var text = reader.ReadToEnd();
            if (Util.Json.TryParse(text) is null)
            {
                throw new TexturePackException("texture_pack_manifest_invalid", "pack.json is not valid JSON: " + label);
            }
        }
        catch (IOException exception)
        {
            throw new TexturePackException("texture_pack_manifest_unreadable", "Could not read pack.json (" + label + "): " + exception.Message);
        }
    }

    private static bool IsColourPngName(string name) =>
        name.EndsWith(".png", StringComparison.OrdinalIgnoreCase)
        && !name.Contains(".norm.", StringComparison.OrdinalIgnoreCase);

    private static void ValidatePngSignature(string path, string label)
    {
        using var stream = File.OpenRead(path);
        ValidatePngSignature(stream, label);
    }

    private static void ValidatePngSignature(Stream stream, string label)
    {
        Span<byte> header = stackalloc byte[8];
        if (stream.Read(header) != header.Length
            || header[0] != 0x89 || header[1] != 0x50 || header[2] != 0x4E || header[3] != 0x47
            || header[4] != 0x0D || header[5] != 0x0A || header[6] != 0x1A || header[7] != 0x0A)
        {
            throw new TexturePackException("texture_pack_invalid_png", "Not a valid PNG texture: " + label);
        }
    }

    /// <summary>Import a folder or a .zip file, replacing the previous pack for the game.</summary>
    public static async Task<TexturePackImportResult> ImportAsync(
        string workspaceRoot,
        string titleId,
        string sourcePath,
        TexturePackLimits? limits = null,
        CancellationToken cancellationToken = default)
    {
        limits ??= new TexturePackLimits();
        var normalizedTitle = GameInfoWriter.NormalizeTitleId(titleId);
        var source = Path.GetFullPath(sourcePath);
        if (!File.Exists(source) && !Directory.Exists(source))
        {
            throw new TexturePackException("texture_pack_source_missing", "The texture pack source does not exist: " + source);
        }
        if (File.Exists(source) && !string.Equals(Path.GetExtension(source), ".zip", StringComparison.OrdinalIgnoreCase))
        {
            throw new TexturePackException("texture_pack_source_unsupported", "Choose a texture pack folder or a .zip file, got: " + source);
        }

        var root = PacksRoot(workspaceRoot);
        Directory.CreateDirectory(root);
        var temp = Path.Combine(root, ".import-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(temp);
        var warnings = new List<string>();
        try
        {
            if (Directory.Exists(source))
            {
                await CopyFolderAsync(source, temp, limits, warnings, cancellationToken).ConfigureAwait(false);
            }
            else
            {
                await ExtractZipAsync(source, temp, limits, warnings, cancellationToken).ConfigureAwait(false);
            }

            var manifest = await ValidateDirectoryAsync(temp, limits, cancellationToken).ConfigureAwait(false);
            warnings.AddRange(manifest.Warnings);
            var sourceName = Directory.Exists(source)
                ? new DirectoryInfo(source).Name
                : Path.GetFileNameWithoutExtension(source);
            var name = string.IsNullOrWhiteSpace(manifest.Name) ? sourceName : manifest.Name;
            name = SanitizeName(name, sourceName);
            var final = DirectoryFor(workspaceRoot, normalizedTitle);
            ReplaceDirectory(temp, final);
            var relative = Path.GetRelativePath(workspaceRoot, final).Replace('\\', '/');
            var info = new TexturePackInfo
            {
                Name = name,
                DirectoryName = relative,
                PngFiles = manifest.PngFiles,
                Bytes = manifest.Bytes,
                Sha256 = manifest.Sha256,
                ImportedAt = DateTimeOffset.UtcNow,
                Coverage = TexturePackCoverage.AnalyzePack(final),
            };
            warnings.AddRange(CoverageWarnings(info.Coverage));
            return new TexturePackImportResult(info, manifest with { Name = name, Warnings = warnings }, final);
        }
        catch
        {
            TryDeleteDirectory(temp);
            throw;
        }
    }

    /// <summary>
    /// Recompute the coverage report of a stored pack (import/push/re-push diagnostics).
    /// Returns null when the game has no stored texture pack.
    /// </summary>
    public static TexturePackCoverageReport? RefreshCoverage(string workspaceRoot, string titleId)
    {
        var directory = DirectoryFor(workspaceRoot, titleId);
        return Directory.Exists(directory) ? TexturePackCoverage.AnalyzePack(directory) : null;
    }

    /// <summary>Human-readable coverage findings for import warnings/log lines.</summary>
    public static IEnumerable<string> CoverageWarnings(TexturePackCoverageReport? report)
    {
        if (report is null)
        {
            yield break;
        }
        foreach (var issue in report.Issues)
        {
            yield return "texture coverage: " + issue;
        }
    }

    /// <summary>Remove the stored pack for one game (no-op when absent).</summary>
    public static void Remove(string workspaceRoot, string titleId)
    {
        TryDeleteDirectory(DirectoryFor(workspaceRoot, titleId));
    }

    /// <summary>Validate a directory and return its file list/hash without copying it.</summary>
    public static async Task<TexturePackManifest> ValidateDirectoryAsync(
        string directory,
        TexturePackLimits? limits = null,
        CancellationToken cancellationToken = default)
    {
        limits ??= new TexturePackLimits();
        if (!Directory.Exists(directory))
        {
            throw new TexturePackException("texture_pack_directory_missing", "The texture pack directory does not exist: " + directory);
        }
        var warnings = new List<string>();
        var files = new List<(string Relative, string FullPath)>();
        foreach (var path in EnumerateRegularFiles(directory, limits, warnings))
        {
            var relative = NormalizeRelativePath(Path.GetRelativePath(directory, path));
            var name = Path.GetFileName(relative);
            if (name == ManifestFileName || name.EndsWith(".png", StringComparison.OrdinalIgnoreCase))
            {
                files.Add((relative, path));
            }
            else
            {
                warnings.Add("ignored unsupported file: " + relative);
            }
        }
        files.Sort((left, right) => string.CompareOrdinal(left.Relative, right.Relative));

        var manifestPaths = files.Where(file => Path.GetFileName(file.Relative) == ManifestFileName).ToList();
        var manifestPath = manifestPaths
            .OrderBy(file => file.Relative.Count(character => character == '/'))
            .ThenBy(file => file.Relative, StringComparer.Ordinal)
            .FirstOrDefault();
        var packJson = manifestPath.FullPath is null
            ? PackJsonConfig.Empty
            : ParsePackJson(manifestPath.FullPath, limits, warnings);

        var stored = new List<TexturePackFileInfo>();
        var pngFiles = 0;
        long totalBytes = 0;
        foreach (var file in files)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var name = Path.GetFileName(file.Relative);
            if (name == ManifestFileName)
            {
                // A nested pack.json is kept and pushed: the runtime picks the one
                // nearest the top, exactly like the desktop validator does.
            }
            else if (IsNormalMap(file.Relative))
            {
                warnings.Add("ignored normal-map texture (only colour PNGs are supported): " + file.Relative);
                continue;
            }
            else if (!IsSupportedPngName(name, packJson.MappedNames))
            {
                throw new TexturePackException("texture_pack_invalid_png_name",
                    "PNG name does not match tex1_<width>x<height>_<hash>_<format>.png and is not mapped by pack.json: " + file.Relative);
            }
            else
            {
                var (width, height) = ReadPngSize(file.FullPath);
                if (width <= 0 || height <= 0 || width > limits.MaxPngDimension || height > limits.MaxPngDimension)
                {
                    throw new TexturePackException("texture_pack_png_too_large",
                        "PNG is outside the supported 1.." + limits.MaxPngDimension.ToString(CultureInfo.InvariantCulture) + " px range: " + file.Relative);
                }
                pngFiles++;
            }

            var size = new FileInfo(file.FullPath).Length;
            if (size > limits.MaxFileBytes)
            {
                throw new TexturePackException("texture_pack_file_too_large", "Texture pack file is too large: " + file.Relative);
            }
            totalBytes += size;
            if (totalBytes > limits.MaxBytes)
            {
                throw new TexturePackException("texture_pack_too_large", "The texture pack exceeds the size limit.");
            }
            var sha = await HashFileAsync(file.FullPath, cancellationToken).ConfigureAwait(false);
            stored.Add(new TexturePackFileInfo(file.Relative, size, sha, name == ManifestFileName));
        }
        if (files.Count == 0 || pngFiles == 0)
        {
            throw new TexturePackException("texture_pack_no_png",
                "The texture pack contains no usable PNG textures. A pack needs at least one colour PNG (DDS/KTX and normal maps are not supported).");
        }
        var packageSha = ComputePackageSha(stored);
        return new TexturePackManifest(packJson.Name ?? string.Empty, pngFiles, totalBytes, packageSha, stored, manifestPaths.Count > 0, warnings);
    }

    /// <summary>The file list that must be pushed for a stored pack (validated files only).</summary>
    public static async Task<IReadOnlyList<TexturePackFileInfo>> ReadPackFilesAsync(
        string directory,
        CancellationToken cancellationToken = default)
    {
        var manifest = await ValidateDirectoryAsync(directory, cancellationToken: cancellationToken).ConfigureAwait(false);
        return manifest.Files;
    }

    /// <summary>File-name rule of the pinned Zakuro loader (tex1_&lt;w&gt;x&lt;h&gt;_&lt;hash&gt;_&lt;format&gt;).</summary>
    public static bool IsSupportedPngName(string fileName, IReadOnlySet<string>? mappedNames = null)
    {
        var name = Path.GetFileName(fileName);
        if (IsNormalMap(name) || !name.EndsWith(".png", StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }
        var parts = name.Split('.');
        if (parts.Length is < 2 or > 3)
        {
            return false;
        }
        return TryParseTex1Name(parts[0]) || (mappedNames?.Contains(name) ?? false);
    }

    /// <summary>Parse the tex1_ part of a texture file name; exposed for the tests.</summary>
    public static bool TryParseTex1Name(string baseName)
    {
        if (!baseName.StartsWith("tex1_", StringComparison.Ordinal))
        {
            return false;
        }
        var index = 5;
        if (!ReadDecimal(baseName, ref index) || index >= baseName.Length || baseName[index] != 'x')
        {
            return false;
        }
        index++;
        if (!ReadDecimal(baseName, ref index) || index >= baseName.Length || baseName[index] != '_')
        {
            return false;
        }
        index++;
        if (index + 2 <= baseName.Length && baseName[index] == '0' && (baseName[index + 1] == 'x' || baseName[index + 1] == 'X'))
        {
            index += 2;
        }
        var hexStart = index;
        while (index < baseName.Length && Uri.IsHexDigit(baseName[index]))
        {
            index++;
        }
        if (index == hexStart || index - hexStart > 16)
        {
            return false;
        }
        if (index >= baseName.Length || baseName[index] != '_')
        {
            return false;
        }
        index++;
        return ReadDecimal(baseName, ref index);
    }

    public static string NormalizeRelativePath(string path)
    {
        var normalized = (path ?? string.Empty).Replace('\\', '/');
        if (string.IsNullOrWhiteSpace(normalized) || normalized.StartsWith('/') || normalized.Contains(':'))
        {
            throw new TexturePackException("texture_pack_unsafe_path", "Unsafe texture pack path: " + path);
        }
        var parts = normalized.Split('/');
        var result = new StringBuilder();
        foreach (var part in parts)
        {
            if (part.Length == 0 || part == ".")
            {
                continue;
            }
            if (part == "..")
            {
                throw new TexturePackException("texture_pack_unsafe_path", "Unsafe texture pack path: " + path);
            }
            if (part.Any(character => char.IsControl(character) || character is '<' or '>' or ':' or '"' or '|' or '?' or '*'))
            {
                throw new TexturePackException("texture_pack_unsafe_path", "Unsafe texture pack path: " + path);
            }
            if (result.Length > 0)
            {
                result.Append('/');
            }
            result.Append(part);
        }
        if (result.Length == 0)
        {
            throw new TexturePackException("texture_pack_unsafe_path", "Unsafe texture pack path: " + path);
        }
        return result.ToString();
    }

    private static bool IsNormalMap(string path)
    {
        var parts = Path.GetFileName(path).Split('.');
        return parts.Length == 3 && parts[1].Equals("norm", StringComparison.OrdinalIgnoreCase);
    }

    private static bool ReadDecimal(string text, ref int index)
    {
        var start = index;
        while (index < text.Length && char.IsAsciiDigit(text[index]))
        {
            index++;
        }
        return index > start && int.TryParse(text.AsSpan(start, index - start), NumberStyles.None, CultureInfo.InvariantCulture, out var value) && value >= 0;
    }

    private static IEnumerable<string> EnumerateRegularFiles(string root, TexturePackLimits limits, List<string> warnings)
    {
        var count = 0;
        var options = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            IgnoreInaccessible = false,
            AttributesToSkip = FileAttributes.ReparsePoint,
            ReturnSpecialDirectories = false,
        };
        foreach (var path in Directory.EnumerateFiles(root, "*", options))
        {
            count++;
            if (count > limits.MaxFiles)
            {
                throw new TexturePackException("texture_pack_too_many_files", "The texture pack contains too many files.");
            }
            var relative = Path.GetRelativePath(root, path);
            var normalizedRelative = relative.Replace('\\', '/');
            var name = Path.GetFileName(relative);
            if (name is ".DS_Store" or "Thumbs.db" || normalizedRelative.Split('/').Any(part => part == "__MACOSX"))
            {
                warnings.Add("ignored OS metadata file: " + relative);
                continue;
            }
            var info = new FileInfo(path);
            if (info.Length > limits.MaxFileBytes)
            {
                throw new TexturePackException("texture_pack_file_too_large", "Texture pack file is too large: " + relative);
            }
            yield return path;
        }
    }

    private static async Task CopyFolderAsync(
        string source,
        string destination,
        TexturePackLimits limits,
        List<string> warnings,
        CancellationToken cancellationToken)
    {
        var sourceFull = Path.GetFullPath(source);
        foreach (var path in EnumerateRegularFiles(sourceFull, limits, warnings))
        {
            cancellationToken.ThrowIfCancellationRequested();
            var relative = NormalizeRelativePath(Path.GetRelativePath(sourceFull, path));
            var name = Path.GetFileName(relative);
            if (!ShouldStore(name, relative, warnings))
            {
                continue;
            }
            var target = Path.Combine(destination, relative.Replace('/', Path.DirectorySeparatorChar));
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            await using var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, useAsync: true);
            await using var output = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 20, useAsync: true);
            await input.CopyToAsync(output, cancellationToken).ConfigureAwait(false);
        }
    }

    private static async Task ExtractZipAsync(
        string zipPath,
        string destination,
        TexturePackLimits limits,
        List<string> warnings,
        CancellationToken cancellationToken)
    {
        using var archive = ZipFile.OpenRead(zipPath);
        if (archive.Entries.Count > limits.MaxFiles)
        {
            throw new TexturePackException("texture_pack_too_many_files", "The texture pack zip contains too many entries.");
        }
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        foreach (var entry in archive.Entries)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (string.IsNullOrEmpty(entry.Name))
            {
                continue;
            }
            var relative = NormalizeRelativePath(entry.FullName);
            var name = Path.GetFileName(relative);
            if (relative.Split('/').Any(part => part == "__MACOSX") || name == ".DS_Store")
            {
                continue;
            }
            if ((entry.ExternalAttributes >> 16 & 0xF000) == 0xA000)
            {
                throw new TexturePackException("texture_pack_unsafe_path", "The zip contains a symbolic link: " + relative);
            }
            if (!seen.Add(relative))
            {
                throw new TexturePackException("texture_pack_duplicate_path", "The zip contains the same path twice: " + relative);
            }
            if (!ShouldStore(name, relative, warnings))
            {
                continue;
            }
            if (entry.Length > limits.MaxFileBytes)
            {
                throw new TexturePackException("texture_pack_file_too_large", "Texture pack file is too large: " + relative);
            }
            total += entry.Length;
            if (total > limits.MaxBytes)
            {
                throw new TexturePackException("texture_pack_too_large", "The texture pack exceeds the size limit.");
            }
            var target = Path.Combine(destination, relative.Replace('/', Path.DirectorySeparatorChar));
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            await using var input = entry.Open();
            await using var output = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 20, useAsync: true);
            await input.CopyToAsync(output, cancellationToken).ConfigureAwait(false);
        }
    }

    private static bool ShouldStore(string name, string relative, List<string> warnings)
    {
        if (name == ManifestFileName)
        {
            return true;
        }
        if (!name.EndsWith(".png", StringComparison.OrdinalIgnoreCase))
        {
            warnings.Add("ignored unsupported file (only PNG + pack.json are stored): " + relative);
            return false;
        }
        if (IsNormalMap(relative))
        {
            warnings.Add("ignored normal-map texture (only colour PNGs are supported): " + relative);
            return false;
        }
        return true;
    }

    private static PackJsonConfig ParsePackJson(string path, TexturePackLimits limits, List<string> warnings)
    {
        var info = new FileInfo(path);
        if (info.Length > limits.MaxManifestBytes)
        {
            throw new TexturePackException("texture_pack_manifest_too_large", "pack.json is too large.");
        }
        string text;
        try
        {
            text = File.ReadAllText(path, Encoding.UTF8).TrimStart('\uFEFF');
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            throw new TexturePackException("texture_pack_manifest_unreadable", "Could not read pack.json: " + exception.Message);
        }
        if (string.IsNullOrWhiteSpace(text))
        {
            return PackJsonConfig.Empty;
        }
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(text, new JsonDocumentOptions
            {
                CommentHandling = JsonCommentHandling.Skip,
                AllowTrailingCommas = true,
            });
        }
        catch (JsonException exception)
        {
            throw new TexturePackException("texture_pack_manifest_invalid", "pack.json is not valid JSON: " + exception.Message);
        }
        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                throw new TexturePackException("texture_pack_manifest_invalid", "pack.json must be a JSON object.");
            }
            string? name = null;
            if (root.TryGetProperty("name", out var nameElement))
            {
                if (nameElement.ValueKind == JsonValueKind.String)
                {
                    name = nameElement.GetString()?.Trim();
                }
                else
                {
                    warnings.Add("pack.json name is not a string; using the source name");
                }
            }
            if (root.TryGetProperty("options", out var options))
            {
                if (options.ValueKind != JsonValueKind.Object)
                {
                    throw new TexturePackException("texture_pack_manifest_invalid", "pack.json options must be an object.");
                }
                foreach (var option in options.EnumerateObject())
                {
                    if (option.Name is "use_new_hash" or "flip_png_files" && option.Value.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
                    {
                        throw new TexturePackException("texture_pack_manifest_invalid", "pack.json option " + option.Name + " must be true or false.");
                    }
                }
            }
            var mapped = new Dictionary<string, List<ulong>>(StringComparer.Ordinal);
            var mappedNames = new HashSet<string>(StringComparer.Ordinal);
            if (root.TryGetProperty("textures", out var textures))
            {
                if (textures.ValueKind != JsonValueKind.Object)
                {
                    throw new TexturePackException("texture_pack_manifest_invalid", "pack.json textures must be an object.");
                }
                foreach (var property in textures.EnumerateObject())
                {
                    if (!TryParseHash(property.Name, out _))
                    {
                        warnings.Add("pack.json textures key is not a hash: " + property.Name);
                        continue;
                    }
                    var values = new List<string>();
                    if (property.Value.ValueKind == JsonValueKind.String)
                    {
                        values.Add(property.Value.GetString() ?? string.Empty);
                    }
                    else if (property.Value.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var item in property.Value.EnumerateArray())
                        {
                            if (item.ValueKind == JsonValueKind.String)
                            {
                                values.Add(item.GetString() ?? string.Empty);
                            }
                            else
                            {
                                warnings.Add("pack.json textures value is not a string for " + property.Name);
                            }
                        }
                    }
                    else
                    {
                        warnings.Add("pack.json textures value is not a file name for " + property.Name);
                        continue;
                    }
                    foreach (var file in values)
                    {
                        var baseName = file.Replace('\\', '/').Split('/').LastOrDefault() ?? string.Empty;
                        if (baseName.Length == 0 || baseName is "." or "..")
                        {
                            warnings.Add("pack.json maps an unsafe file name: " + file);
                            continue;
                        }
                        mappedNames.Add(baseName);
                    }
                }
            }
            return new PackJsonConfig(name, mapped, mappedNames);
        }
    }

    private static bool TryParseHash(string text, out ulong hash)
    {
        hash = 0;
        var value = text.Trim();
        if (value.StartsWith("0x", StringComparison.OrdinalIgnoreCase))
        {
            value = value.Substring(2);
        }
        return value.Length is > 0 and <= 16
               && value.All(Uri.IsHexDigit)
               && ulong.TryParse(value, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out hash);
    }

    private static (int Width, int Height) ReadPngSize(string path)
    {
        Span<byte> header = stackalloc byte[24];
        using var stream = File.OpenRead(path);
        if (stream.Length < header.Length)
        {
            throw new TexturePackException("texture_pack_invalid_png", "PNG is too short: " + path);
        }
        stream.ReadExactly(header);
        ReadOnlySpan<byte> signature = new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
        if (!header[..8].SequenceEqual(signature) || header[12] != (byte)'I' || header[13] != (byte)'H' || header[14] != (byte)'D' || header[15] != (byte)'R')
        {
            throw new TexturePackException("texture_pack_invalid_png", "Not a valid PNG (signature/IHDR): " + path);
        }
        var width = System.Buffers.Binary.BinaryPrimitives.ReadInt32BigEndian(header[16..20]);
        var height = System.Buffers.Binary.BinaryPrimitives.ReadInt32BigEndian(header[20..24]);
        return (width, height);
    }

    private static async Task<string> HashFileAsync(string path, CancellationToken cancellationToken)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, useAsync: true);
        using var sha = SHA256.Create();
        var hash = await sha.ComputeHashAsync(stream, cancellationToken).ConfigureAwait(false);
        return Convert.ToHexStringLower(hash);
    }

    private static string ComputePackageSha(IReadOnlyList<TexturePackFileInfo> files)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        foreach (var file in files)
        {
            var line = file.RelativePath + "\0" + file.Sha256 + "\0" + file.Bytes.ToString(CultureInfo.InvariantCulture) + "\n";
            hash.AppendData(Encoding.UTF8.GetBytes(line));
        }
        return Convert.ToHexStringLower(hash.GetHashAndReset());
    }

    private static string SanitizeName(string? value, string fallback)
    {
        var name = string.IsNullOrWhiteSpace(value) ? fallback : value.Trim();
        if (name.Length > 120)
        {
            name = name[..120];
        }
        if (name.Length == 0 || name.Any(char.IsControl))
        {
            return "Texture pack";
        }
        return name;
    }

    private static void ReplaceDirectory(string source, string destination)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        var backup = destination + ".old-" + Guid.NewGuid().ToString("N");
        var hadDestination = Directory.Exists(destination);
        if (hadDestination)
        {
            Directory.Move(destination, backup);
        }
        try
        {
            Directory.Move(source, destination);
        }
        catch
        {
            if (hadDestination && !Directory.Exists(destination) && Directory.Exists(backup))
            {
                Directory.Move(backup, destination);
            }
            throw;
        }
        TryDeleteDirectory(backup);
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
        }
        catch (UnauthorizedAccessException)
        {
        }
    }

    private sealed record PackJsonConfig(string? Name, Dictionary<string, List<ulong>> Mapped, HashSet<string> MappedNames)
    {
        public static PackJsonConfig Empty { get; } = new(null, new(StringComparer.Ordinal), new(StringComparer.Ordinal));
    }
}
