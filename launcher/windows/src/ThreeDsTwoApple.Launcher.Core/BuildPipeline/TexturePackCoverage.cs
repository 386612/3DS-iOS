using System.Globalization;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>
/// Texture pack coverage diagnostics (T-D2). The launcher side is the pack folder:
/// it classifies the pack's pictures, duplicate files, unsupported formats, oversized
/// names, flip mode and pack.json mapping consistency. The optional runtime half reads
/// the schema-1 report from ios/zakuro-ios/docs/texture-coverage.md (the pinned Zakuro
/// runtime writes it with ZAKURO_TEXTURE_COVERAGE) and folds the lookup/match/miss
/// numbers into the same report, so the UI can point at the exact miss reason.
///
/// Report-only: nothing here changes which picture replaces which texture; the
/// 0023–0026 runtime fallbacks are untouched.
/// </summary>
public static class TexturePackCoverage
{
    public const int SchemaVersion = 1;
    public const int MaxPngDimension = 8192;

    private static readonly string[] UnsupportedExtensions = { ".dds", ".ktx", ".ktx2" };

    /// <summary>
    /// Analyze a stored/imported pack folder (no runtime dump needed). Never throws for a
    /// valid directory; missing/unreadable directories produce an error report with an
    /// actionable issue code.
    /// </summary>
    public static TexturePackCoverageReport AnalyzePack(string directory)
    {
        var report = new TexturePackCoverageReport
        {
            PackPath = directory,
            AnalyzedAt = DateTimeOffset.UtcNow,
        };
        if (!Directory.Exists(directory))
        {
            report.Health = TexturePackCoverageHealth.Error;
            report.Issues.Add("pack-missing");
            return report;
        }
        var files = new List<string>();
        try
        {
            foreach (var path in Directory.EnumerateFiles(directory, "*", new EnumerationOptions
                     {
                         RecurseSubdirectories = true,
                         IgnoreInaccessible = false,
                         AttributesToSkip = FileAttributes.ReparsePoint,
                         ReturnSpecialDirectories = false,
                     }))
            {
                files.Add(Path.GetRelativePath(directory, path).Replace('\\', '/'));
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            report.Health = TexturePackCoverageHealth.Error;
            report.Issues.Add("pack-unreadable");
            return report;
        }
        files.Sort(StringComparer.Ordinal);

        var hashes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var pictures = 0;
        var pngFiles = 0;
        var mappedFiles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        string? packJsonPath = null;
        foreach (var relative in files)
        {
            var name = Path.GetFileName(relative);
            var lower = name.ToLowerInvariant();
            if (lower.EndsWith(UnsupportedExtensions[0], StringComparison.Ordinal)
                || lower.EndsWith(UnsupportedExtensions[1], StringComparison.Ordinal)
                || lower.EndsWith(UnsupportedExtensions[2], StringComparison.Ordinal))
            {
                report.OtherFormatFiles++;
                continue;
            }
            if (name.Equals("pack.json", StringComparison.OrdinalIgnoreCase))
            {
                packJsonPath ??= relative;
                continue;
            }
            if (!lower.EndsWith(".png", StringComparison.Ordinal) || lower.Contains(".norm.", StringComparison.Ordinal))
            {
                continue;
            }
            pngFiles++;
            if (TryParseTex1Name(name, out var width, out var height, out var hash))
            {
                pictures++;
                if (width > MaxPngDimension || height > MaxPngDimension)
                {
                    report.OversizePictures++;
                }
                hashes.Add(hash);
            }
            else
            {
                mappedFiles.Add(name);
            }
        }
        report.Pictures = hashes.Count + Math.Max(0, mappedFiles.Count - hashes.Count);
        report.DuplicateFiles = Math.Max(0, pngFiles - report.Pictures);
        if (report.DuplicateFiles > 0)
        {
            report.Issues.Add("duplicate-hash");
        }
        if (report.OtherFormatFiles > 0)
        {
            report.Issues.Add("other-format");
        }
        if (report.OversizePictures > 0)
        {
            report.Issues.Add("oversize");
        }

        // pack.json: flip mode + the textures hash->file map consistency.
        var flip = false;
        if (packJsonPath is not null)
        {
            report.HasPackJson = true;
            try
            {
                var text = File.ReadAllText(Path.Combine(directory, packJsonPath.Replace('/', Path.DirectorySeparatorChar)));
                using var document = Json.TryParse(text);
                if (document?.RootElement is { ValueKind: JsonValueKind.Object } root)
                {
                    if (root.TryGetProperty("options", out var options) && options.ValueKind == JsonValueKind.Object
                        && options.TryGetProperty("flip_png_files", out var flipValue) && flipValue.ValueKind is JsonValueKind.True or JsonValueKind.False)
                    {
                        flip = flipValue.GetBoolean();
                    }
                    if (root.TryGetProperty("textures", out var textures) && textures.ValueKind == JsonValueKind.Object)
                    {
                        foreach (var mapping in textures.EnumerateObject())
                        {
                            foreach (var mappedName in ReadMappedNames(mapping.Value))
                            {
                                var baseName = Path.GetFileName(mappedName.Replace('\\', '/'));
                                if (string.IsNullOrWhiteSpace(baseName) || baseName is "." or "..")
                                {
                                    report.MissingMappedFiles++;
                                    continue;
                                }
                                var exists = files.Any(file => string.Equals(Path.GetFileName(file), baseName, StringComparison.OrdinalIgnoreCase));
                                if (!exists)
                                {
                                    report.MissingMappedFiles++;
                                }
                            }
                        }
                    }
                }
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException)
            {
                report.Issues.Add("pack-json-unreadable");
            }
        }
        else
        {
            report.Issues.Add("no-pack-json");
        }
        if (report.MissingMappedFiles > 0)
        {
            report.Issues.Add("mapping-missing");
        }
        report.FlippedPictures = flip ? report.Pictures : 0;
        RecomputePackHealth(report);
        return report;
    }

    /// <summary>Parse the runtime schema-1 coverage report (field=value lines, '#' comments).</summary>
    public static bool TryParseRuntimeReport(string? text, out TexturePackCoverageReport report, out string? error)
    {
        report = new TexturePackCoverageReport();
        error = null;
        if (string.IsNullOrWhiteSpace(text))
        {
            error = "The coverage report is empty.";
            return false;
        }
        var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var rawLine in text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n'))
        {
            var line = rawLine.Trim();
            if (line.Length == 0 || line.StartsWith('#'))
            {
                continue;
            }
            var equals = line.IndexOf('=');
            if (equals <= 0)
            {
                continue;
            }
            values[line[..equals].Trim()] = line[(equals + 1)..].Trim();
        }
        if (!values.TryGetValue("schema", out var schemaText) || !int.TryParse(schemaText, NumberStyles.None, CultureInfo.InvariantCulture, out var schema))
        {
            error = "The coverage report has no schema field.";
            return false;
        }
        if (schema != SchemaVersion)
        {
            error = "Unsupported coverage report schema " + schema.ToString(CultureInfo.InvariantCulture) + " (expected 1).";
            return false;
        }
        report.Schema = schema;
        report.Runtime = true;
        report.PackPath = values.TryGetValue("pack", out var pack) ? pack : string.Empty;
        foreach (var (field, setter) in NumericFields())
        {
            if (!values.TryGetValue(field, out var value))
            {
                continue;
            }
            if (!int.TryParse(value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var number) || number < 0)
            {
                error = "The coverage report field '" + field + "' is not a non-negative number: " + value;
                return false;
            }
            setter(report, number);
        }
        if (report.Lookups == 0 && values.ContainsKey("lookups") == false)
        {
            error = "The coverage report has no lookups field.";
            return false;
        }
        if (report.Missed == 0 && !values.ContainsKey("missed") && report.Lookups > 0)
        {
            report.Missed = Math.Max(0, report.Lookups - report.Matched);
        }
        report.AnalyzedAt = DateTimeOffset.UtcNow;
        foreach (var (field, issue) in ReasonFields())
        {
            if (report.GetType().GetProperty(field)?.GetValue(report) is int count && count > 0)
            {
                report.Issues.Add(issue);
            }
        }
        RecomputeRuntimeHealth(report);
        return true;
    }

    /// <summary>Fold a runtime report into the pack-side report (runtime numbers win).</summary>
    public static TexturePackCoverageReport MergeRuntime(TexturePackCoverageReport packReport, TexturePackCoverageReport runtimeReport)
    {
        ArgumentNullException.ThrowIfNull(packReport);
        ArgumentNullException.ThrowIfNull(runtimeReport);
        // Keep the pack-side facts (pictures/duplicates/...); the numeric fields are shared
        // with the runtime report, so only its runtime fields are copied.
        foreach (var property in typeof(TexturePackCoverageReport).GetProperties())
        {
            if (!property.CanWrite || property.Name is nameof(TexturePackCoverageReport.PackPath)
                or nameof(TexturePackCoverageReport.AnalyzedAt) or nameof(TexturePackCoverageReport.Issues)
                or nameof(TexturePackCoverageReport.Health) or nameof(TexturePackCoverageReport.Runtime))
            {
                continue;
            }
            var runtimeValue = property.GetValue(runtimeReport);
            if (runtimeValue is int number && number == 0 && property.Name is not nameof(TexturePackCoverageReport.Lookups)
                && property.Name is not nameof(TexturePackCoverageReport.Matched) && property.Name is not nameof(TexturePackCoverageReport.Missed))
            {
                continue; // keep pack-side facts absent from the runtime report
            }
            if (runtimeValue is not null)
            {
                property.SetValue(packReport, runtimeValue);
            }
        }
        packReport.Runtime = true;
        packReport.AnalyzedAt = DateTimeOffset.UtcNow;
        RecomputeRuntimeHealth(packReport);
        return packReport;
    }

    private static void RecomputePackHealth(TexturePackCoverageReport report)
    {
        report.Health = TexturePackCoverageHealth.Healthy;
        if (report.Pictures <= 0 || report.Issues.Contains("pack-missing") || report.Issues.Contains("pack-unreadable"))
        {
            report.Health = TexturePackCoverageHealth.Error;
            return;
        }
        if (report.DuplicateFiles > 0 || report.OtherFormatFiles > 0 || report.OversizePictures > 0
            || report.MissingMappedFiles > 0 || report.Issues.Contains("pack-json-unreadable"))
        {
            report.Health = TexturePackCoverageHealth.Warning;
        }
    }

    private static void RecomputeRuntimeHealth(TexturePackCoverageReport report)
    {
        if (report.Lookups <= 0)
        {
            report.Health = report.Health == TexturePackCoverageHealth.Error
                ? TexturePackCoverageHealth.Error
                : TexturePackCoverageHealth.Warning;
            if (!report.Issues.Contains("runtime-empty"))
            {
                report.Issues.Add("runtime-empty");
            }
            return;
        }
        if (report.Matched == 0)
        {
            report.Health = TexturePackCoverageHealth.Error;
            report.Issues.Add("runtime-error");
            return;
        }
        report.Health = TexturePackCoverageHealth.Healthy;
        if (report.CoveragePercent < 75
            || report.MissedShape > 0 || report.MissedFormat > 0 || report.MissedTooBig > 0
            || report.DuplicateFiles > 0 || report.OtherFormatFiles > 0 || report.OversizePictures > 0
            || report.MissingMappedFiles > 0)
        {
            report.Health = TexturePackCoverageHealth.Warning;
        }
        if (report.MissedShape > 0) report.Issues.Add("miss-shape");
        if (report.MissedFormat > 0) report.Issues.Add("miss-format");
        if (report.MissedHdA4FontAtlas > 0) report.Issues.Add("miss-hd-a4-font-atlas");
        if (report.MissedTooBig > 0) report.Issues.Add("miss-too-big");
        if (report.MissedNoPicture > 0) report.Issues.Add("miss-no-picture");
    }

    /// <summary>Parse a tex1 file name into width/height/hash (same rule as the runtime).</summary>
    public static bool TryParseTex1Name(string fileName, out int width, out int height, out string hash)
    {
        width = 0;
        height = 0;
        hash = string.Empty;
        var name = Path.GetFileName(fileName);
        if (!name.StartsWith("tex1_", StringComparison.Ordinal))
        {
            return false;
        }
        var parts = name.Split('_');
        if (parts.Length < 4)
        {
            return false;
        }
        var size = parts[1].Split('x');
        if (size.Length != 2
            || !int.TryParse(size[0], NumberStyles.None, CultureInfo.InvariantCulture, out width)
            || !int.TryParse(size[1], NumberStyles.None, CultureInfo.InvariantCulture, out height))
        {
            return false;
        }
        hash = parts[2];
        return hash.Length is > 0 and <= 16 && hash.All(Uri.IsHexDigit);
    }

    private static IEnumerable<string> ReadMappedNames(JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.String)
        {
            var single = value.GetString();
            if (!string.IsNullOrWhiteSpace(single))
            {
                yield return single;
            }
            yield break;
        }
        if (value.ValueKind != JsonValueKind.Array)
        {
            yield break;
        }
        foreach (var element in value.EnumerateArray())
        {
            if (element.ValueKind == JsonValueKind.String && element.GetString() is { Length: > 0 } name)
            {
                yield return name;
            }
        }
    }

    private static IEnumerable<(string Field, Action<TexturePackCoverageReport, int> Setter)> NumericFields()
    {
        yield return ("pictures", (report, value) => report.Pictures = value);
        yield return ("lookups", (report, value) => report.Lookups = value);
        yield return ("matched", (report, value) => report.Matched = value);
        yield return ("missed", (report, value) => report.Missed = value);
        yield return ("missed_shape", (report, value) => report.MissedShape = value);
        yield return ("missed_format", (report, value) => report.MissedFormat = value);
        yield return ("missed_hd_a4_font_atlas", (report, value) => report.MissedHdA4FontAtlas = value);
        yield return ("missed_too_big", (report, value) => report.MissedTooBig = value);
        yield return ("missed_no_picture", (report, value) => report.MissedNoPicture = value);
        yield return ("requested_pictures", (report, value) => report.RequestedPictures = value);
        yield return ("used_pictures", (report, value) => report.UsedPictures = value);
        yield return ("skipped_hd_a4_font_atlas", (report, value) => report.SkippedHdA4FontAtlas = value);
        yield return ("duplicate_files", (report, value) => report.DuplicateFiles = value);
        yield return ("other_format_files", (report, value) => report.OtherFormatFiles = value);
        yield return ("oversize_pictures", (report, value) => report.OversizePictures = value);
        yield return ("flipped_pictures", (report, value) => report.FlippedPictures = value);
    }

    private static IEnumerable<(string Field, string Issue)> ReasonFields()
    {
        yield return ("MissedShape", "miss-shape");
        yield return ("MissedFormat", "miss-format");
        yield return ("MissedHdA4FontAtlas", "miss-hd-a4-font-atlas");
        yield return ("MissedTooBig", "miss-too-big");
        yield return ("MissedNoPicture", "miss-no-picture");
    }
}
