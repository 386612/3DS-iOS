using System.Globalization;

namespace ThreeDsTwoApple.Launcher.Core.Models;

/// <summary>
/// Formats the raw 16-bit 3DS title version (NCCH/TMD) for the library card:
/// bits 10-15 major, 4-9 minor, 0-3 micro (e.g. 5168 -> "v5.3.0").
/// </summary>
public static class TitleVersionFormatter
{
    /// <summary>Format a raw title version; null when the value is unknown.</summary>
    public static string? Format(int? version)
    {
        if (version is not { } value)
        {
            return null;
        }
        return Format((uint)Math.Max(0, value));
    }

    /// <summary>Format a raw title version (update versions come as uint).</summary>
    public static string Format(uint version)
    {
        if (version > 0xFFFF)
        {
            return "v" + version.ToString(CultureInfo.InvariantCulture);
        }
        var major = (version >> 10) & 0x3F;
        var minor = (version >> 4) & 0x3F;
        var micro = version & 0xF;
        return "v" + major.ToString(CultureInfo.InvariantCulture)
               + "." + minor.ToString(CultureInfo.InvariantCulture)
               + "." + micro.ToString(CultureInfo.InvariantCulture);
    }
}
