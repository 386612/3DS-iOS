using System.Reflection;
using ThreeDsTwoApple.Launcher.Core.Platform;

namespace ThreeDsTwoApple.Launcher.Core;

/// <summary>Identity of the launcher, used in logs, GameInfo.json and --version.</summary>
public static class LauncherInfo
{
    /// <summary>
    /// Product string for the running platform ("3ds2apple-launcher-&lt;platform&gt;").
    /// Windows keeps the historical `3ds2apple-launcher-windows` value (release
    /// gates, self-test and update User-Agent depend on it); Linux reports
    /// `3ds2apple-launcher-linux` and macOS `3ds2apple-launcher-macos`.
    /// </summary>
    public static string ProductName => ProductNameFor(LauncherPlatform.PlatformTag);

    /// <summary>Map a platform tag (windows/linux/macos) to the launcher product string.</summary>
    internal static string ProductNameFor(string? platformTag) => platformTag switch
    {
        "windows" => "3ds2apple-launcher-windows",
        "linux" => "3ds2apple-launcher-linux",
        "macos" => "3ds2apple-launcher-macos",
        _ => "3ds2apple-launcher",
    };

    /// <summary>Version recorded in pushed GameInfo.json (<c>launcherVersion</c>).</summary>
    public static string Version
    {
        get
        {
            var informational = typeof(LauncherInfo).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
            if (!string.IsNullOrWhiteSpace(informational))
            {
                var plus = informational.IndexOf('+');
                return plus >= 0 ? informational[..plus] : informational;
            }
            return typeof(LauncherInfo).Assembly.GetName().Version?.ToString(3) ?? "0.1.0";
        }
    }

    public static string VersionLine => $"{ProductName}/{Version}";

    /// <summary>HTTP User-Agent the update checker sends ("product/version").</summary>
    public static string UserAgent => VersionLine;

    public static string GameInfoLauncherVersion => VersionLine;

    /// <summary>Schema version of the pushed <c>GameInfo.json</c> the shell decodes.</summary>
    public const int GameInfoSchemaVersion = 1;

    /// <summary>GamePack host ABI version the shell expects (see builder/README.md).</summary>
    public const int GamePackAbiVersion = 1;

    public const string RegistrationSymbol = "zk_gamepack_register";

    /// <summary>Directory name the shell scans inside the app's Documents container.</summary>
    public const string DocumentsGamesRelativePath = "Documents/Games";

    /// <summary>Runtime data directory inside the app container (the iOS app's data_dir root).</summary>
    public const string DocumentsDataRelativePath = "Documents/data";
}
