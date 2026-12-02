namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>Which GitHub Releases channel the update check follows.</summary>
public enum UpdateChannel
{
    /// <summary>Final releases only (GitHub <c>prerelease=false</c>).</summary>
    Stable = 0,

    /// <summary>Final and pre-release versions; the highest semantic version wins.</summary>
    Prerelease = 1,
}

/// <summary>String keys and tolerant parsing for the persisted update channel.</summary>
public static class UpdateChannels
{
    public const string StableKey = "stable";

    public const string PrereleaseKey = "prerelease";

    /// <summary>Read the persisted/config key (defaults to Stable for unknown or blank values).</summary>
    public static UpdateChannel Parse(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return UpdateChannel.Stable;
        }
        return value.Trim().ToLowerInvariant().Replace("_", "-") switch
        {
            "prerelease" or "pre-release" or "beta" or "preview" or "rc" => UpdateChannel.Prerelease,
            _ => UpdateChannel.Stable,
        };
    }

    public static string Key(UpdateChannel channel) => channel == UpdateChannel.Prerelease ? PrereleaseKey : StableKey;

    public static string Describe(UpdateChannel channel) => channel == UpdateChannel.Prerelease ? "prerelease" : "stable";
}
