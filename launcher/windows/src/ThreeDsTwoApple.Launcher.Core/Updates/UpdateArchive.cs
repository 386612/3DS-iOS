using System.Formats.Tar;
using System.IO.Compression;
using System.Text;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>Result of checking a downloaded package before it may be staged.</summary>
public sealed record UpdateArchiveValidation(bool Ok, IReadOnlyList<string> MissingEntries, string? Error)
{
    public string Describe() => Ok
        ? "package layout is valid"
        : "package layout is invalid: " + (string.IsNullOrWhiteSpace(Error) ? string.Join(", ", MissingEntries) : Error);
}

/// <summary>
/// Archive handling for the launcher packages: Windows/macOS ship a .zip, Linux ships a
/// .tar.gz. Extraction is defensive: absolute paths, drive letters, ".." segments and
/// symlinks/hardlinks are refused, extraction always happens into a fresh staging folder,
/// and the staged tree must contain the launcher executable plus the repository licence
/// texts before an update may be offered.
/// </summary>
public static class UpdateArchive
{
    public static readonly IReadOnlyList<string> RequiredFiles = new[] { "LICENSE", "NOTICE", "THIRD_PARTY.md" };

    /// <summary>Remove an old staging folder, extract <paramref name="packagePath"/> into it and validate it.</summary>
    public static UpdateArchiveValidation Extract(
        IUpdateFileSystem files,
        string packagePath,
        string destinationRoot,
        string platform,
        string executableName)
    {
        if (!files.FileExists(packagePath))
        {
            return new UpdateArchiveValidation(false, Array.Empty<string>(), "the update package is missing: " + packagePath);
        }
        try
        {
            files.DeleteDirectory(destinationRoot, recursive: true);
            files.CreateDirectory(destinationRoot);
            var lower = packagePath.ToLowerInvariant();
            if (lower.EndsWith(".tar.gz", StringComparison.Ordinal) || lower.EndsWith(".tgz", StringComparison.Ordinal))
            {
                ExtractTarGz(files, packagePath, destinationRoot);
            }
            else if (lower.EndsWith(".zip", StringComparison.Ordinal))
            {
                ExtractZip(files, packagePath, destinationRoot);
            }
            else
            {
                return new UpdateArchiveValidation(false, Array.Empty<string>(),
                    "unsupported package type: " + Path.GetExtension(packagePath));
            }
            NormalizeSingleTopLevelRoot(files, destinationRoot);
            if (platform == ReleaseAssetSelector.LinuxToken)
            {
                RestoreUnixExecutableBits(files, destinationRoot, executableName);
            }
            return Validate(files, destinationRoot, platform, executableName);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidDataException or FormatException)
        {
            TryClean(files, destinationRoot);
            return new UpdateArchiveValidation(false, Array.Empty<string>(), exception.Message);
        }
    }

    /// <summary>Check the staged tree contains the launcher and the repository licence texts.</summary>
    public static UpdateArchiveValidation Validate(IUpdateFileSystem files, string root, string platform, string executableName)
    {
        _ = platform;
        // Both release packages carry LICENSE, NOTICE and THIRD_PARTY.md at their root
        // (release policy; the build scripts copy the repository texts there).
        var required = new List<string>(RequiredFiles);
        var missing = required.Where(relative => !files.FileExists(Path.Combine(root, relative))).ToList();
        if (!files.FileExists(Path.Combine(root, executableName)))
        {
            missing.Insert(0, executableName);
        }
        if (missing.Count > 0)
        {
            return new UpdateArchiveValidation(false, missing,
                "the staged package is missing: " + string.Join(", ", missing));
        }
        // Reject a staged tree that only contains a wrapper folder (wrong normalization).
        if (files.EnumerateFiles(root).Count == 0)
        {
            return new UpdateArchiveValidation(false, Array.Empty<string>(),
                "the staged package has no files at its root");
        }
        return new UpdateArchiveValidation(true, Array.Empty<string>(), null);
    }

    /// <summary>True when the archive contains more than the expected launcher files (informational).</summary>
    public static IReadOnlyList<string> TopLevelEntries(IUpdateFileSystem files, string root)
    {
        var entries = new List<string>();
        entries.AddRange(files.EnumerateFiles(root).Select(Path.GetFileName).OfType<string>());
        entries.AddRange(files.EnumerateDirectories(root).Select(Path.GetFileName).OfType<string>());
        return entries.OrderBy(entry => entry, StringComparer.Ordinal).ToList();
    }

    private static void ExtractZip(IUpdateFileSystem files, string packagePath, string destinationRoot)
    {
        using var stream = files.OpenRead(packagePath);
        using var archive = new ZipArchive(stream, ZipArchiveMode.Read);
        foreach (var entry in archive.Entries)
        {
            var relative = NormalizeEntryName(entry.FullName);
            if (relative is null)
            {
                throw new InvalidDataException("unsafe archive entry: " + entry.FullName);
            }
            var destination = Path.Combine(destinationRoot, relative.Replace('/', Path.DirectorySeparatorChar));
            if (string.IsNullOrEmpty(Path.GetFileName(relative)))
            {
                files.CreateDirectory(destination);
                continue;
            }
            CreateParent(files, destination);
            using var input = entry.Open();
            using var output = files.OpenWrite(destination);
            input.CopyTo(output);
        }
    }

    private static void ExtractTarGz(IUpdateFileSystem files, string packagePath, string destinationRoot)
    {
        using var compressed = files.OpenRead(packagePath);
        using var gzip = new GZipStream(compressed, CompressionMode.Decompress);
        using var reader = new TarReader(gzip);
        while (reader.GetNextEntry() is { } entry)
        {
            var relative = NormalizeEntryName(entry.Name);
            if (relative is null)
            {
                throw new InvalidDataException("unsafe archive entry: " + entry.Name);
            }
            var destination = Path.Combine(destinationRoot, relative.Replace('/', Path.DirectorySeparatorChar));
            switch (entry.EntryType)
            {
                case TarEntryType.Directory:
                    files.CreateDirectory(destination);
                    break;
                case TarEntryType.RegularFile:
                    CreateParent(files, destination);
                    using (var output = files.OpenWrite(destination))
                    {
                        entry.DataStream?.CopyTo(output);
                    }
                    break;
                default:
                    throw new InvalidDataException("unsupported archive entry type " + entry.EntryType + ": " + entry.Name);
            }
        }
    }

    /// <summary>
    /// A tar/zip built with "the folder" as its root must not leave the launcher one level
    /// deep: after extraction strip a single wrapper directory so the staged root is the
    /// launcher folder itself.
    /// </summary>
    private static void NormalizeSingleTopLevelRoot(IUpdateFileSystem files, string destinationRoot)
    {
        var topDirectories = files.EnumerateDirectories(destinationRoot);
        var topFiles = files.EnumerateFiles(destinationRoot);
        if (topFiles.Count != 0 || topDirectories.Count != 1)
        {
            return;
        }
        var wrapper = topDirectories[0];
        foreach (var directory in files.EnumerateDirectories(wrapper))
        {
            files.MoveDirectory(directory, Path.Combine(destinationRoot, Path.GetFileName(directory)));
        }
        foreach (var file in files.EnumerateFiles(wrapper))
        {
            files.MoveFile(file, Path.Combine(destinationRoot, Path.GetFileName(file)), overwrite: true);
        }
        files.DeleteDirectory(wrapper, recursive: true);
    }

    /// <summary>Normalize an archive entry to a safe relative path; null when unsafe.</summary>
    public static string? NormalizeEntryName(string? name)
    {
        if (string.IsNullOrWhiteSpace(name))
        {
            return null;
        }
        var value = name.Replace('\\', '/');
        if (value.Length == 0 || value.StartsWith("/", StringComparison.Ordinal) || value.Contains(':', StringComparison.Ordinal))
        {
            return null;
        }
        var segments = value.Split('/', StringSplitOptions.RemoveEmptyEntries)
            .Where(segment => segment != ".")
            .ToList();
        if (segments.Count == 0 || segments.Any(segment => segment == ".."))
        {
            return null;
        }
        return string.Join("/", segments);
    }

    /// <summary>
    /// tar preserves the executable bit but the extraction path only writes bytes; a Linux
    /// launcher that cannot exec ./3ds2apple-launcher (or the Bin/ tool CLIs) would be
    /// broken after an update. Re-apply the documented executable set.
    /// </summary>
    private static void RestoreUnixExecutableBits(IUpdateFileSystem files, string root, string executableName)
    {
        TrySet(files, Path.Combine(root, executableName));
        foreach (var directory in new[] { "Bin", "ThirdParty/Impactor" })
        {
            var baseDirectory = Path.Combine(root, directory.Replace('/', Path.DirectorySeparatorChar));
            foreach (var file in WalkFiles(files, baseDirectory))
            {
                var name = Path.GetFileName(file).ToLowerInvariant();
                if (name.EndsWith(".sh", StringComparison.Ordinal) || name.EndsWith(".py", StringComparison.Ordinal)
                    || name.EndsWith(".dll", StringComparison.Ordinal) || name.EndsWith(".txt", StringComparison.Ordinal)
                    || name.EndsWith(".md", StringComparison.Ordinal) || name.EndsWith(".json", StringComparison.Ordinal)
                    || name.Contains("license", StringComparison.Ordinal) || name.Contains("notice", StringComparison.Ordinal))
                {
                    continue;
                }
                TrySet(files, file);
            }
        }
    }

    private static IEnumerable<string> WalkFiles(IUpdateFileSystem files, string directory)
    {
        foreach (var file in files.EnumerateFiles(directory))
        {
            yield return file;
        }
        foreach (var child in files.EnumerateDirectories(directory))
        {
            foreach (var file in WalkFiles(files, child))
            {
                yield return file;
            }
        }
    }

    private static void TrySet(IUpdateFileSystem files, string path)
    {
        try
        {
            if (files.FileExists(path))
            {
                files.SetExecutable(path);
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or PlatformNotSupportedException)
        {
            // the launcher can still run a non-executable helper via "sh <script>"
        }
    }

    private static void CreateParent(IUpdateFileSystem files, string destination)
    {
        var directory = Path.GetDirectoryName(destination);
        if (!string.IsNullOrEmpty(directory))
        {
            files.CreateDirectory(directory);
        }
    }

    private static void TryClean(IUpdateFileSystem files, string root)
    {
        try
        {
            files.DeleteDirectory(root, recursive: true);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // best effort; a fresh PrepareApply deletes the staging folder first
        }
    }
}
