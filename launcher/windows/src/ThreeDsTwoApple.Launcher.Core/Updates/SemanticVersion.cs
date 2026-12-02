using System.Globalization;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// Minimal Semantic Versioning 2.0.0 value type used by the launcher update check.
/// Parses release tags such as <c>v0.4.1</c>, <c>0.4.1</c> or <c>0.4.1-rc.1</c>;
/// compares numerically with the documented pre-release ordering (a pre-release is
/// always lower than the matching final release, numeric identifiers sort below
/// alphanumeric ones, and a shorter identifier list sorts first when it is a prefix).
/// </summary>
public sealed class SemanticVersion : IComparable<SemanticVersion>, IEquatable<SemanticVersion>
{
    private static readonly string[] EmptyIdentifiers = Array.Empty<string>();

    public SemanticVersion(int major, int minor = 0, int patch = 0, IEnumerable<string>? preRelease = null, string? buildMetadata = null)
    {
        Major = major;
        Minor = minor;
        Patch = patch;
        PreRelease = preRelease is null ? EmptyIdentifiers : preRelease.ToArray();
        BuildMetadata = string.IsNullOrEmpty(buildMetadata) ? null : buildMetadata;
    }

    public int Major { get; }

    public int Minor { get; }

    public int Patch { get; }

    /// <summary>Dot-separated pre-release identifiers ("rc", "1"); empty for a final release.</summary>
    public IReadOnlyList<string> PreRelease { get; }

    public string? BuildMetadata { get; }

    public bool IsPreRelease => PreRelease.Count > 0;

    /// <summary>Parse a release tag or plain version; null/blank and malformed input return false.</summary>
    public static bool TryParse(string? text, out SemanticVersion? version)
    {
        version = null;
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }
        var value = text.Trim();
        if (value.StartsWith("v", StringComparison.OrdinalIgnoreCase) || value.StartsWith("release-", StringComparison.OrdinalIgnoreCase))
        {
            value = value.StartsWith("release-", StringComparison.OrdinalIgnoreCase)
                ? value["release-".Length..]
                : value[1..];
        }
        string? build = null;
        var plus = value.IndexOf('+');
        if (plus >= 0)
        {
            build = value[(plus + 1)..];
            value = value[..plus];
            if (build.Length == 0)
            {
                return false;
            }
        }
        var preRelease = EmptyIdentifiers;
        var dash = value.IndexOf('-');
        if (dash >= 0)
        {
            var suffix = value[(dash + 1)..];
            value = value[..dash];
            if (suffix.Length == 0)
            {
                return false;
            }
            preRelease = suffix.Split('.');
            if (preRelease.Any(identifier => identifier.Length == 0 || !IsValidIdentifier(identifier)))
            {
                return false;
            }
        }
        var parts = value.Split('.');
        if (parts.Length is < 1 or > 3)
        {
            return false;
        }
        var numbers = new int[3];
        for (var index = 0; index < parts.Length; index++)
        {
            if (!int.TryParse(parts[index], NumberStyles.None, CultureInfo.InvariantCulture, out var number) || number < 0)
            {
                return false;
            }
            numbers[index] = number;
        }
        version = new SemanticVersion(numbers[0], numbers[1], numbers[2], preRelease, build);
        return true;
    }

    /// <summary>Lenient tag comparison used by the update check (never throws).</summary>
    public static int CompareTags(string? left, string? right)
    {
        var leftOk = TryParse(left, out var leftVersion);
        var rightOk = TryParse(right, out var rightVersion);
        if (leftOk && rightOk)
        {
            return leftVersion!.CompareTo(rightVersion);
        }
        if (leftOk)
        {
            return 1;
        }
        return rightOk ? -1 : 0;
    }

    public int CompareTo(SemanticVersion? other)
    {
        if (other is null)
        {
            return 1;
        }
        var result = Major.CompareTo(other.Major);
        if (result != 0)
        {
            return result;
        }
        result = Minor.CompareTo(other.Minor);
        if (result != 0)
        {
            return result;
        }
        result = Patch.CompareTo(other.Patch);
        if (result != 0)
        {
            return result;
        }
        if (!IsPreRelease && !other.IsPreRelease)
        {
            return 0;
        }
        if (!IsPreRelease)
        {
            return 1;
        }
        if (!other.IsPreRelease)
        {
            return -1;
        }
        var length = Math.Min(PreRelease.Count, other.PreRelease.Count);
        for (var index = 0; index < length; index++)
        {
            result = CompareIdentifier(PreRelease[index], other.PreRelease[index]);
            if (result != 0)
            {
                return result;
            }
        }
        return PreRelease.Count.CompareTo(other.PreRelease.Count);
    }

    private static int CompareIdentifier(string left, string right)
    {
        var leftNumeric = int.TryParse(left, NumberStyles.None, CultureInfo.InvariantCulture, out var leftNumber);
        var rightNumeric = int.TryParse(right, NumberStyles.None, CultureInfo.InvariantCulture, out var rightNumber);
        if (leftNumeric && rightNumeric)
        {
            return leftNumber.CompareTo(rightNumber);
        }
        if (leftNumeric)
        {
            return -1;
        }
        if (rightNumeric)
        {
            return 1;
        }
        return string.CompareOrdinal(left, right);
    }

    public bool Equals(SemanticVersion? other) => other is not null && CompareTo(other) == 0;

    public override bool Equals(object? obj) => obj is SemanticVersion version && Equals(version);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Major);
        hash.Add(Minor);
        hash.Add(Patch);
        foreach (var identifier in PreRelease)
        {
            hash.Add(identifier, StringComparer.Ordinal);
        }
        return hash.ToHashCode();
    }

    public override string ToString()
    {
        var text = Major.ToString(CultureInfo.InvariantCulture) + "." + Minor.ToString(CultureInfo.InvariantCulture) + "." + Patch.ToString(CultureInfo.InvariantCulture);
        if (IsPreRelease)
        {
            text += "-" + string.Join(".", PreRelease);
        }
        return BuildMetadata is null ? text : text + "+" + BuildMetadata;
    }

    public static bool operator >(SemanticVersion left, SemanticVersion right) => left.CompareTo(right) > 0;

    public static bool operator <(SemanticVersion left, SemanticVersion right) => left.CompareTo(right) < 0;

    public static bool operator >=(SemanticVersion left, SemanticVersion right) => left.CompareTo(right) >= 0;

    public static bool operator <=(SemanticVersion left, SemanticVersion right) => left.CompareTo(right) <= 0;

    private static bool IsValidIdentifier(string identifier) =>
        identifier.All(character => character is (>= '0' and <= '9') or (>= 'A' and <= 'Z') or (>= 'a' and <= 'z') or '-');
}
