using System.Globalization;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;

namespace ThreeDsTwoApple.Launcher.Core.LauncherAssets;

/// <summary>Stable failure codes for launcher-side skin/font imports.</summary>
public sealed class LauncherAssetException : Exception
{
    public LauncherAssetException(string code, string message) : base(message) => Code = code;

    public string Code { get; }
}

/// <summary>One .manicskin/.deltaskin waiting in the launcher-side inbox.</summary>
public sealed record PendingSkin(string FileName, string FilePath, long Bytes, string Sha256);

/// <summary>The validated shared_font.bin stored launcher-side.</summary>
public sealed record PendingFont(string FileName, string FilePath, long Bytes, string Sha256);

/// <summary>One launcher asset to copy into the app container (remote path is absolute).</summary>
public sealed record LauncherAssetFile(string RemotePath, string LocalPath, long Bytes, string Sha256, bool RemoveLocalAfterPush);

/// <summary>Result of pushing the launcher-side skin/font inbox.</summary>
public sealed record LauncherAssetPushOutcome(bool Success, IReadOnlyList<string> Pushed, string? ErrorCode, string? ErrorMessage)
{
    public static readonly LauncherAssetPushOutcome Empty = new(true, Array.Empty<string>(), null, null);
}

/// <summary>
/// Launcher-side imports for app-global assets:
///   skin:  &lt;workspace&gt;/skin-imports/&lt;file&gt;.manicskin|.deltaskin
///          -> Documents/Skin Imports/&lt;file&gt; (the app auto-imports and deletes it)
///   font:  &lt;workspace&gt;/fonts/shared_font.bin
///          -> Documents/Fonts/shared_font.bin (the app reads it on launch)
/// No skin or font content is bundled; the user supplies both files.
/// </summary>
public static class LauncherAssetService
{
    public const long MaxSkinBytes = 100L * 1024 * 1024;
    public const int FontBytes = 3_145_728;
    public const int FontHeaderSize = 0x80;
    public const int FontMaximumBlockSize = 0x332000;
    public const string FontFileName = "shared_font.bin";
    public const string FontMagic = "CFNU";

    private static readonly string[] SkinExtensions = { ".manicskin", ".deltaskin" };

    public static string SkinImportsRoot(string workspaceRoot) => Path.Combine(workspaceRoot, "skin-imports");

    public static string FontsRoot(string workspaceRoot) => Path.Combine(workspaceRoot, "fonts");

    public static string FontPath(string workspaceRoot) => Path.Combine(FontsRoot(workspaceRoot), FontFileName);

    public static string RemoteSkinPath(string fileName) => "Documents/Skin Imports/" + Path.GetFileName(fileName);

    public static string RemoteFontPath => "Documents/Fonts/" + FontFileName;

    public static bool IsSkinExtension(string path) =>
        SkinExtensions.Any(extension => string.Equals(Path.GetExtension(path), extension, StringComparison.OrdinalIgnoreCase));

    /// <summary>Validate a .manicskin/.deltaskin: extension, size (<=100 MiB) and readable ZIP.</summary>
    public static void ValidateSkin(string sourcePath)
    {
        if (!IsSkinExtension(sourcePath))
        {
            throw new LauncherAssetException("skin_extension_invalid",
                "Choose a .manicskin or .deltaskin control-skin package (got: " + Path.GetFileName(sourcePath) + ").");
        }
        if (!File.Exists(sourcePath))
        {
            throw new LauncherAssetException("skin_source_missing", "The skin file does not exist: " + sourcePath);
        }
        var info = new FileInfo(sourcePath);
        if (info.Length <= 0)
        {
            throw new LauncherAssetException("skin_empty", "The skin file is empty.");
        }
        if (info.Length > MaxSkinBytes)
        {
            throw new LauncherAssetException("skin_too_large",
                "The skin file is " + FormatBytes(info.Length) + "; the limit is " + FormatBytes(MaxSkinBytes) + ".");
        }
        try
        {
            using var archive = ZipFile.OpenRead(sourcePath);
            if (!archive.Entries.Any(entry => !string.IsNullOrWhiteSpace(entry.Name)))
            {
                throw new LauncherAssetException("skin_zip_invalid", "The skin package contains no files.");
            }
        }
        catch (LauncherAssetException)
        {
            throw;
        }
        catch (Exception exception) when (exception is InvalidDataException or IOException or UnauthorizedAccessException)
        {
            throw new LauncherAssetException("skin_zip_invalid",
                "The skin package is not a readable ZIP archive: " + exception.Message);
        }
    }

    /// <summary>Copy a validated skin into the pending inbox, replacing the same file when allowed.</summary>
    public static PendingSkin ImportSkin(string workspaceRoot, string sourcePath, bool overwrite)
    {
        ValidateSkin(sourcePath);
        var fileName = Path.GetFileName(sourcePath);
        var root = SkinImportsRoot(workspaceRoot);
        Directory.CreateDirectory(root);
        var destination = Path.Combine(root, fileName);
        if (File.Exists(destination) && !overwrite)
        {
            throw new LauncherAssetException("skin_already_imported",
                "A skin with this file name is already waiting to be imported (" + fileName + "). Replace it?");
        }
        var temp = destination + ".import-" + Guid.NewGuid().ToString("N");
        try
        {
            File.Copy(sourcePath, temp, overwrite: true);
            File.Move(temp, destination, overwrite: true);
        }
        finally
        {
            if (File.Exists(temp)) { try { File.Delete(temp); } catch (IOException) { } }
        }
        var hash = Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(destination)));
        return new PendingSkin(fileName, destination, new FileInfo(destination).Length, hash);
    }

    /// <summary>All skins waiting in the launcher-side inbox.</summary>
    public static IReadOnlyList<PendingSkin> FindPendingSkins(string workspaceRoot)
    {
        var root = SkinImportsRoot(workspaceRoot);
        if (!Directory.Exists(root))
        {
            return Array.Empty<PendingSkin>();
        }
        return Directory.EnumerateFiles(root, "*", SearchOption.TopDirectoryOnly)
            .Where(IsSkinExtension)
            .OrderBy(path => path, StringComparer.OrdinalIgnoreCase)
            .Select(path => new PendingSkin(Path.GetFileName(path), path, new FileInfo(path).Length,
                Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(path)))))
            .ToList();
    }

    /// <summary>Remove every pending skin (clears the launcher-side inbox).</summary>
    public static int RemovePendingSkins(string workspaceRoot)
    {
        var removed = 0;
        foreach (var skin in FindPendingSkins(workspaceRoot))
        {
            try { File.Delete(skin.FilePath); removed++; } catch (IOException) { }
        }
        return removed;
    }

    /// <summary>
    /// Validate the user's 3DS shared font: exactly 3,145,728 bytes and the App's
    /// ConsoleFontFile header (status/version/block size + CFNU at 0x80).
    /// </summary>
    public static void ValidateFont(string sourcePath)
    {
        if (!string.Equals(Path.GetFileName(sourcePath), FontFileName, StringComparison.OrdinalIgnoreCase))
        {
            throw new LauncherAssetException("font_filename_invalid",
                "Choose the console's " + FontFileName + " file (got: " + Path.GetFileName(sourcePath) + ").");
        }
        if (!File.Exists(sourcePath))
        {
            throw new LauncherAssetException("font_source_missing", "The font file does not exist: " + sourcePath);
        }
        var info = new FileInfo(sourcePath);
        if (info.Length != FontBytes)
        {
            throw new LauncherAssetException("font_size_invalid",
                "The font file is " + info.Length.ToString(CultureInfo.InvariantCulture) + " bytes; the 3DS shared font must be exactly "
                + FontBytes.ToString(CultureInfo.InvariantCulture) + " bytes (3 MiB).");
        }
        byte[] header;
        using (var stream = File.OpenRead(sourcePath))
        {
            header = new byte[FontHeaderSize + 4];
            var read = stream.Read(header, 0, header.Length);
            if (read < header.Length)
            {
                throw new LauncherAssetException("font_header_invalid", "The font file is too short.");
            }
        }
        var status = BitConverter.ToUInt32(header, 0);
        var version = BitConverter.ToUInt32(header, 4);
        var blockSize = BitConverter.ToUInt32(header, 8);
        if (status != 2 || version != 1)
        {
            throw new LauncherAssetException("font_header_invalid",
                "The font file is not a 3DS shared font block (status/version mismatch).");
        }
        if (blockSize == 0 || blockSize > FontMaximumBlockSize
            || FontHeaderSize + (long)blockSize > FontBytes)
        {
            throw new LauncherAssetException("font_block_invalid",
                "The font file's block size is invalid.");
        }
        var magic = Encoding.ASCII.GetString(header, FontHeaderSize, 4);
        if (!string.Equals(magic, FontMagic, StringComparison.Ordinal))
        {
            throw new LauncherAssetException("font_magic_invalid",
                "The font file does not contain the CFNU header at 0x80.");
        }
    }

    /// <summary>Copy a validated shared_font.bin into the launcher-side font slot.</summary>
    public static PendingFont ImportFont(string workspaceRoot, string sourcePath)
    {
        ValidateFont(sourcePath);
        var root = FontsRoot(workspaceRoot);
        Directory.CreateDirectory(root);
        var destination = FontPath(workspaceRoot);
        var temp = destination + ".import-" + Guid.NewGuid().ToString("N");
        try
        {
            File.Copy(sourcePath, temp, overwrite: true);
            File.Move(temp, destination, overwrite: true);
        }
        finally
        {
            if (File.Exists(temp)) { try { File.Delete(temp); } catch (IOException) { } }
        }
        return new PendingFont(FontFileName, destination, new FileInfo(destination).Length,
            Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(destination))));
    }

    public static PendingFont? FindFont(string workspaceRoot)
    {
        var path = FontPath(workspaceRoot);
        if (!File.Exists(path))
        {
            return null;
        }
        return new PendingFont(FontFileName, path, new FileInfo(path).Length,
            Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(path))));
    }

    public static bool RemoveFont(string workspaceRoot)
    {
        var path = FontPath(workspaceRoot);
        if (!File.Exists(path))
        {
            return false;
        }
        File.Delete(path);
        return true;
    }

    /// <summary>Build the absolute remote push list for the pending inbox (validates on the way).</summary>
    public static IReadOnlyList<LauncherAssetFile> BuildPendingPushFiles(string workspaceRoot)
    {
        var files = new List<LauncherAssetFile>();
        foreach (var skin in FindPendingSkins(workspaceRoot))
        {
            ValidateSkin(skin.FilePath);
            files.Add(new LauncherAssetFile(RemoteSkinPath(skin.FileName), skin.FilePath, skin.Bytes, skin.Sha256, RemoveLocalAfterPush: true));
        }
        if (FindFont(workspaceRoot) is { } font)
        {
            ValidateFont(font.FilePath);
            files.Add(new LauncherAssetFile(RemoteFontPath, font.FilePath, font.Bytes, font.Sha256, RemoveLocalAfterPush: false));
        }
        return files;
    }

    private static string FormatBytes(long bytes) => bytes >= 1024 * 1024
        ? (bytes / (1024d * 1024d)).ToString("0.0", CultureInfo.InvariantCulture) + " MiB"
        : (bytes / 1024d).ToString("0.0", CultureInfo.InvariantCulture) + " KiB";
}
