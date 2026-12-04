using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace ThreeDsTwoApple.Launcher.Core.Cheats;

/// <summary>Stable failure codes for the launcher-side cheat import/storage.</summary>
public sealed class CheatException : Exception
{
    public CheatException(string code, string message) : base(message) => Code = code;

    public string Code { get; }
}

/// <summary>One parsed cheat section (name + code line count).</summary>
public sealed record CheatEntryInfo(string Name, bool Enabled, int CodeLines, int NoteLines);

/// <summary>A validated Citra/Azahar cheat document ready to save.</summary>
public sealed record CheatDocument(IReadOnlyList<CheatEntryInfo> Entries, string Text, int RawBytes)
{
    public int CheatCount => Entries.Count;
    public int CodeLines => Entries.Sum(entry => entry.CodeLines);
    public int EnabledCheats => Entries.Count(entry => entry.Enabled);
}

/// <summary>One cheat file stored in the launcher-side archive.</summary>
public sealed record StoredCheat(
    string TitleId,
    string FolderPath,
    string FilePath,
    long Bytes,
    string Sha256,
    int CheatCount,
    int CodeLines)
{
    public string FileName => Path.GetFileName(FilePath);
}

/// <summary>
/// Launcher-side cheat storage and Citra/Azahar validation. The archive layout is
/// <c>&lt;workspace&gt;/cheats/&lt;TITLEID&gt; - &lt;SMDH English name&gt;/&lt;TITLEID&gt;.txt</c>;
/// the file is pushed to the app as <c>Documents/Cheats/&lt;TITLEID&gt;.txt</c>.
/// Nothing is enabled automatically and no codes are bundled: a file exists only
/// after the user imports their own .txt.
/// </summary>
public static class CheatService
{
    /// <summary>The runtime ABI's file limit (256 KiB).</summary>
    public const int MaxFileBytes = 256 * 1024;
    /// <summary>The runtime ABI's cheat count limit (128).</summary>
    public const int MaxCheats = 128;
    /// <summary>The runtime ABI's per-cheat line limit (1024).</summary>
    public const int MaxLinesPerCheat = 1024;

    private static readonly Regex TitleIdPattern = new("^[0-9A-F]{16}$", RegexOptions.CultureInvariant);
    private static readonly Regex CodeLinePattern = new("^[0-9A-Fa-f]{8}[ \\t]+[0-9A-Fa-f]{8}$", RegexOptions.CultureInvariant);
    private static readonly char[] InvalidFolderChars = Path.GetInvalidFileNameChars()
        .Concat(new[] { '<', '>', ':', '"', '/', '\\', '|', '?', '*' })
        .Distinct()
        .ToArray();

    public static string RootFor(string workspaceRoot) => Path.Combine(workspaceRoot, "cheats");

    public static string NormalizeTitleId(string titleId)
    {
        var normalized = (titleId ?? string.Empty).Trim().ToUpperInvariant();
        if (!TitleIdPattern.IsMatch(normalized))
        {
            throw new CheatException("cheat_title_invalid", "A cheat file name must be a 16-digit hexadecimal title ID (got: " + titleId + ").");
        }
        return normalized;
    }

    /// <summary>Safe archive folder name: title ID + " - " + SMDH English name.</summary>
    public static string FolderName(string titleId, string? englishName)
    {
        var normalized = NormalizeTitleId(titleId);
        var name = SanitizeName(englishName);
        return normalized + " - " + (string.IsNullOrWhiteSpace(name) ? "Game" : name);
    }

    /// <summary>Validate that the picked file is named &lt;TITLEID&gt;.txt and matches the card's title ID.</summary>
    public static void ValidateFileName(string sourcePath, string expectedTitleId)
    {
        var expected = NormalizeTitleId(expectedTitleId);
        var fileName = Path.GetFileName(sourcePath);
        if (!string.Equals(Path.GetExtension(fileName), ".txt", StringComparison.OrdinalIgnoreCase))
        {
            throw new CheatException("cheat_filename_invalid",
                "Choose a .txt cheat file named after the game's title ID (" + expected + ".txt). Got: " + fileName);
        }
        var stem = Path.GetFileNameWithoutExtension(fileName);
        if (!TitleIdPattern.IsMatch(stem.ToUpperInvariant()))
        {
            throw new CheatException("cheat_filename_invalid",
                "The cheat file name must be exactly the 16-digit title ID plus .txt (" + expected + ".txt). Got: " + fileName);
        }
        if (!string.Equals(stem, expected, StringComparison.OrdinalIgnoreCase))
        {
            throw new CheatException("cheat_title_mismatch",
                "This cheat file belongs to " + stem.ToUpperInvariant() + ", but the selected game is " + expected
                + ". Rename the file to " + expected + ".txt or open the matching game's card.");
        }
    }

    /// <summary>Read and validate one Citra/Azahar text file (no storage side effects).</summary>
    public static CheatDocument ValidateSource(string sourcePath, string expectedTitleId)
    {
        ValidateFileName(sourcePath, expectedTitleId);
        if (!File.Exists(sourcePath))
        {
            throw new CheatException("cheat_source_missing", "The cheat file does not exist: " + sourcePath);
        }
        byte[] bytes;
        try
        {
            bytes = File.ReadAllBytes(sourcePath);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            throw new CheatException("cheat_source_unreadable", "Could not read the cheat file: " + exception.Message);
        }
        return ParseBytes(bytes, sourcePath);
    }

    /// <summary>Validate raw bytes as UTF-8 Citra/Azahar text.</summary>
    public static CheatDocument ParseBytes(byte[] bytes, string label = "cheat file")
    {
        if (bytes.Length > MaxFileBytes)
        {
            throw new CheatException("cheat_file_too_large",
                "The cheat file is " + bytes.Length.ToString(CultureInfo.InvariantCulture) + " bytes; the limit is "
                + (MaxFileBytes / 1024).ToString(CultureInfo.InvariantCulture) + " KiB.");
        }
        string text;
        try
        {
            var offset = bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF ? 3 : 0;
            text = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true)
                .GetString(bytes, offset, bytes.Length - offset);
        }
        catch (DecoderFallbackException)
        {
            throw new CheatException("cheat_not_utf8", "The cheat file must be UTF-8 text (" + label + ").");
        }
        return ParseText(text.Replace("\0", string.Empty), bytes.Length);
    }

    /// <summary>Parse one text document. Throws a CheatException with a line-numbered message.</summary>
    public static CheatDocument ParseText(string text, int rawBytes = -1)
    {
        if (rawBytes < 0)
        {
            rawBytes = Encoding.UTF8.GetByteCount(text);
        }
        if (rawBytes > MaxFileBytes)
        {
            throw new CheatException("cheat_file_too_large",
                "The cheat file is " + rawBytes.ToString(CultureInfo.InvariantCulture) + " bytes; the limit is "
                + (MaxFileBytes / 1024).ToString(CultureInfo.InvariantCulture) + " KiB.");
        }

        var entries = new List<CheatEntryInfo>();
        SectionBuilder? current = null;
        var notes = new List<string>();
        var lineNumber = 0;
        var lineText = text.Replace("\r\n", "\n").Replace('\r', '\n');
        foreach (var rawLine in lineText.Split('\n'))
        {
            lineNumber++;
            var line = rawLine.Trim();
            if (line.Length == 0)
            {
                continue;
            }
            if (line.StartsWith("[", StringComparison.Ordinal))
            {
                FinishSection(entries, current, notes);
                current = null;
                notes.Clear();
                if (line.Length < 3 || !line.EndsWith("]", StringComparison.Ordinal))
                {
                    throw new CheatException("cheat_section_invalid",
                        "Line " + lineNumber.ToString(CultureInfo.InvariantCulture) + ": a cheat name must be written as [name] (found: " + line + ").");
                }
                var name = line[1..^1].Trim();
                if (name.Length == 0)
                {
                    throw new CheatException("cheat_section_invalid",
                        "Line " + lineNumber.ToString(CultureInfo.InvariantCulture) + ": the [name] section has an empty name.");
                }
                current = new SectionBuilder(name);
                continue;
            }
            if (line.StartsWith("*", StringComparison.Ordinal))
            {
                // Citra/Azahar notes and the exact *citra_enabled marker. Notes before the
                // first section are comments and are ignored like the runtime does.
                if (current is not null)
                {
                    if (line == "*citra_enabled")
                    {
                        current.Enabled = true;
                    }
                    else
                    {
                        current.NoteLines++;
                        notes.Add(line);
                    }
                }
                continue;
            }
            if (line.StartsWith("//", StringComparison.Ordinal) || line.StartsWith("#", StringComparison.Ordinal))
            {
                continue;
            }
            if (current is null)
            {
                throw new CheatException("cheat_code_outside_section",
                    "Line " + lineNumber.ToString(CultureInfo.InvariantCulture) + ": a code line must be inside a [name] section (" + line + ").");
            }
            if (!CodeLinePattern.IsMatch(line))
            {
                throw new CheatException("cheat_code_invalid",
                    "Line " + lineNumber.ToString(CultureInfo.InvariantCulture) + ": expected a Citra/Azahar code line as XXXXXXXX YYYYYYYY (two 8-digit hex values), found: " + line);
            }
            current.CodeLines++;
            if (current.CodeLines > MaxLinesPerCheat)
            {
                throw new CheatException("cheat_too_many_lines",
                    "The cheat [" + current.Name + "] has more than " + MaxLinesPerCheat.ToString(CultureInfo.InvariantCulture) + " code lines.");
            }
        }
        FinishSection(entries, current, notes);
        if (entries.Count == 0)
        {
            throw new CheatException("cheat_no_entries",
                "The file defines no cheat. Add at least one [name] section with XXXXXXXX YYYYYYYY code lines.");
        }
        if (entries.Count > MaxCheats)
        {
            throw new CheatException("cheat_too_many_cheats",
                "The file defines " + entries.Count.ToString(CultureInfo.InvariantCulture) + " cheats; the limit is "
                + MaxCheats.ToString(CultureInfo.InvariantCulture) + ".");
        }
        var cleaned = text.Replace("\0", string.Empty);
        return new CheatDocument(entries, cleaned, rawBytes);
    }

    /// <summary>Copy one validated cheat file into the archive, replacing an existing file only when allowed.</summary>
    public static StoredCheat Import(string workspaceRoot, string titleId, string? englishName, string sourcePath, bool overwrite)
    {
        var normalized = NormalizeTitleId(titleId);
        var document = ValidateSource(sourcePath, normalized);
        var existing = Find(workspaceRoot, normalized);
        if (existing is not null && !overwrite)
        {
            throw new CheatException("cheat_already_imported",
                "A cheat file for " + normalized + " is already imported (" + existing.FilePath + "). Replace it?");
        }
        var root = RootFor(workspaceRoot);
        var folder = Path.Combine(root, FolderName(normalized, englishName));
        Directory.CreateDirectory(folder);
        var destination = Path.Combine(folder, normalized + ".txt");
        var temp = Path.Combine(folder, ".import-" + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            File.WriteAllBytes(temp, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false).GetBytes(document.Text));
            File.Move(temp, destination, overwrite: true);
        }
        finally
        {
            if (File.Exists(temp))
            {
                try { File.Delete(temp); } catch (IOException) { }
            }
        }
        // Keep exactly one archive folder per title even when the SMDH English name changed.
        foreach (var oldFolder in FindFolders(workspaceRoot, normalized))
        {
            if (string.Equals(Path.GetFullPath(oldFolder), Path.GetFullPath(folder), StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            try { Directory.Delete(oldFolder, recursive: true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
        return Find(workspaceRoot, normalized) ?? throw new CheatException("cheat_save_failed", "The cheat file was written but could not be read back.");
    }

    /// <summary>Find the stored cheat for one title, if any (archive folder may have an old display name).</summary>
    public static StoredCheat? Find(string workspaceRoot, string titleId)
    {
        var normalized = NormalizeTitleId(titleId);
        var folders = FindFolders(workspaceRoot, normalized).ToList();
        foreach (var folder in folders)
        {
            var file = FindFile(folder, normalized);
            if (file is null)
            {
                continue;
            }
            var raw = File.ReadAllBytes(file);
            var bytes = raw.LongLength;
            var sha = Convert.ToHexStringLower(SHA256.HashData(raw));
            var cheatCount = 0;
            var codeLines = 0;
            try
            {
                var document = ParseBytes(raw, file);
                cheatCount = document.CheatCount;
                codeLines = document.CodeLines;
            }
            catch (CheatException)
            {
                // A manually edited/invalid archive file must not break the card UI.
                // Import validates before saving, so this is only a defensive fallback.
            }
            return new StoredCheat(normalized, folder, file, bytes, sha, cheatCount, codeLines);
        }
        return null;
    }

    /// <summary>Remove every stored cheat folder for one title.</summary>
    public static bool Remove(string workspaceRoot, string titleId)
    {
        var normalized = NormalizeTitleId(titleId);
        var removed = false;
        foreach (var folder in FindFolders(workspaceRoot, normalized).ToList())
        {
            Directory.Delete(folder, recursive: true);
            removed = true;
        }
        return removed;
    }

    private static void FinishSection(List<CheatEntryInfo> entries, SectionBuilder? section, List<string> notes)
    {
        if (section is not null && section.CodeLines > 0)
        {
            entries.Add(new CheatEntryInfo(section.Name, section.Enabled, section.CodeLines, section.NoteLines));
        }
    }

    private static IEnumerable<string> FindFolders(string workspaceRoot, string normalizedTitleId)
    {
        var root = RootFor(workspaceRoot);
        if (!Directory.Exists(root))
        {
            return Array.Empty<string>();
        }
        var prefix = normalizedTitleId + " - ";
        return Directory.EnumerateDirectories(root, "*", SearchOption.TopDirectoryOnly)
            .Where(folder =>
            {
                var name = Path.GetFileName(folder);
                return name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)
                       || string.Equals(name, normalizedTitleId, StringComparison.OrdinalIgnoreCase);
            })
            .OrderBy(folder => folder, StringComparer.OrdinalIgnoreCase);
    }

    private static string? FindFile(string folder, string normalizedTitleId)
    {
        if (!Directory.Exists(folder))
        {
            return null;
        }
        return Directory.EnumerateFiles(folder, "*.txt", SearchOption.TopDirectoryOnly)
            .FirstOrDefault(file => string.Equals(Path.GetFileNameWithoutExtension(file), normalizedTitleId, StringComparison.OrdinalIgnoreCase));
    }

    private static string SanitizeName(string? name)
    {
        var value = (name ?? string.Empty).Trim();
        var builder = new StringBuilder(value.Length);
        foreach (var character in value)
        {
            builder.Append(InvalidFolderChars.Contains(character) || char.IsControl(character) ? '_' : character);
        }
        var cleaned = builder.ToString().Trim(' ', '.');
        if (cleaned.Length > 120)
        {
            cleaned = cleaned[..120].TrimEnd(' ', '.');
        }
        return cleaned;
    }

    private sealed class SectionBuilder(string name)
    {
        public string Name { get; } = name;
        public bool Enabled { get; set; }
        public int CodeLines { get; set; }
        public int NoteLines { get; set; }
    }
}
