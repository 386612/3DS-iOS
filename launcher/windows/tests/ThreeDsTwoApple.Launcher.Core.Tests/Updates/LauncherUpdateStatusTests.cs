using System.Globalization;
using ThreeDsTwoApple.Launcher.Core.Localization;
using ThreeDsTwoApple.Launcher.Core.Updates;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests.Updates;

/// <summary>QA1 D1/D2 regressions: one status line, data-rendered translation, throttled checks.</summary>
public sealed class LauncherUpdateStatusTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.Parse("2026-12-02T10:00:00Z", CultureInfo.InvariantCulture);

    private static Func<string, object?[], string> Translator(string tag) => (key, arguments) =>
        arguments.Length == 0 ? LanguageCatalog.Text(tag, key) : LanguageCatalog.Format(tag, key, arguments);

    private static UpdateCheckResult CheckResult(UpdateCheckStatus status, UpdateFailure failure = UpdateFailure.None, string? error = null,
        string? latest = null, bool skipped = false)
    {
        SemanticVersion? version = null;
        if (latest is not null)
        {
            SemanticVersion.TryParse(latest, out version);
        }
        return new UpdateCheckResult(status, new SemanticVersion(0, 4, 0), UpdateChannel.Stable, Now,
            LatestVersion: version, Failure: failure, Error: error, Throttled: status == UpdateCheckStatus.NotDue, Skipped: skipped);
    }

    private static UpdateCheckResult Available(string latest = "0.4.1", bool skipped = false)
    {
        var asset = new ReleaseAsset("3ds2apple-0.4.1-windows-x64.zip", 10, new Uri("https://example.invalid/pkg.zip"), null, null);
        var release = new ReleaseInfo("v" + latest, new SemanticVersion(0, 4, 1), false, false, Now, null, null, new[] { asset });
        return new UpdateCheckResult(UpdateCheckStatus.UpdateAvailable, new SemanticVersion(0, 4, 0), UpdateChannel.Stable, Now,
            LatestVersion: new SemanticVersion(0, 4, 1), Release: release, Asset: asset, Skipped: skipped);
    }

    [Fact]
    public void ThrottledAutoCheckKeepsThePreviousTerminalText()
    {
        var status = new LauncherUpdateStatus();
        status.SetApplied("0.4.1");
        var previous = status.Clone();

        status.BeginCheck(previous, manual: false);
        Assert.Equal(LauncherUpdateStatusKind.Applied, status.Kind); // auto check never shows "checking" over a terminal state
        status.ApplyCheckOutcome(CheckResult(UpdateCheckStatus.NotDue), previous);

        Assert.Equal(LauncherUpdateStatusKind.Applied, status.Kind);
        var english = status.Render(Translator("en"));
        Assert.Contains("0.4.1", english, StringComparison.Ordinal);
        Assert.DoesNotContain("Checking", english, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("0.4.1", english, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("pending")]
    [InlineData("downloaded")]
    [InlineData("ready")]
    [InlineData("applied")]
    public void AutomaticCheckNeverReplacesTerminalStatesWithAvailable(string terminal)
    {
        var status = new LauncherUpdateStatus();
        switch (terminal)
        {
            case "pending": status.SetPending("0.4.1"); break;
            case "downloaded": status.SetDownloaded("0.4.1", true); break;
            case "ready": status.SetReady("0.4.1"); break;
            default: status.SetApplied("0.4.1"); break;
        }
        var previous = status.Clone();
        status.BeginCheck(previous, manual: false);
        status.ApplyCheckOutcome(Available(), previous);

        Assert.Equal(previous.Kind, status.Kind);
        Assert.True(status.IsTerminal);
        Assert.DoesNotContain("is available", status.Render(Translator("en")), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void CheckingOnlyExistsWhileTheRequestRuns()
    {
        var status = new LauncherUpdateStatus();
        var previous = status.Clone();
        status.BeginCheck(previous, manual: false);
        Assert.Equal(LauncherUpdateStatusKind.Checking, status.Kind);
        Assert.Contains("Checking", status.Render(Translator("en")), StringComparison.OrdinalIgnoreCase);

        status.ApplyCheckOutcome(CheckResult(UpdateCheckStatus.NotDue), previous);
        Assert.Equal(LauncherUpdateStatusKind.None, status.Kind); // restored, never a stale "checking" message
        Assert.False(status.HasStatus);
        Assert.Equal(string.Empty, status.Render(Translator("en")));
    }

    [Fact]
    public void ManualCheckRestoresTheTerminalStateAfterTheRequest()
    {
        var status = new LauncherUpdateStatus();
        status.SetApplied("0.4.1");
        var previous = status.Clone();
        status.BeginCheck(previous, manual: true);
        Assert.Equal(LauncherUpdateStatusKind.Checking, status.Kind);
        status.ApplyCheckOutcome(Available(), previous);
        Assert.Equal(LauncherUpdateStatusKind.Applied, status.Kind);
    }

    [Fact]
    public void UpToDateCheckReplacesAnOldAvailableMessage()
    {
        var status = new LauncherUpdateStatus();
        status.SetFromCheckResult(Available());
        Assert.Equal(LauncherUpdateStatusKind.Available, status.Kind);
        var previous = status.Clone();
        status.BeginCheck(previous, manual: true);
        status.ApplyCheckOutcome(CheckResult(UpdateCheckStatus.UpToDate, latest: "0.4.0"), previous);
        Assert.Equal(LauncherUpdateStatusKind.UpToDate, status.Kind);
        Assert.Contains("up to date", status.Render(Translator("en")), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LanguageSwitchReRendersTheSameState()
    {
        var status = new LauncherUpdateStatus();
        status.SetDownloaded("0.4.1", true);
        var english = status.Render(Translator("en"));
        var chinese = status.Render(Translator("zh-Hans"));
        Assert.Contains("0.4.1", english, StringComparison.Ordinal);
        Assert.Contains("0.4.1", chinese, StringComparison.Ordinal);
        Assert.NotEqual(english, chinese);
        Assert.Contains("ready", english, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("已就绪", chinese, StringComparison.Ordinal);
        Assert.Contains("SHA-256", chinese, StringComparison.Ordinal);

        status.SetUnavailable(UpdateFailure.Offline, null);
        Assert.Contains("No network", status.Render(Translator("en")), StringComparison.OrdinalIgnoreCase);
        Assert.Contains("网络不可用", status.Render(Translator("zh-Hans")), StringComparison.Ordinal);
    }

    [Fact]
    public void ErrorStatesAreMarkedForTheRedStyle()
    {
        var cases = new (LauncherUpdateStatusKind Kind, bool Error)[]
        {
            (Kind: LauncherUpdateStatusKind.Unavailable, Error: true),
            (Kind: LauncherUpdateStatusKind.RateLimited, Error: true),
            (Kind: LauncherUpdateStatusKind.Offline, Error: true),
            (Kind: LauncherUpdateStatusKind.VerifyFailed, Error: true),
            (Kind: LauncherUpdateStatusKind.ApplyFailed, Error: true),
            (Kind: LauncherUpdateStatusKind.Available, Error: false),
            (Kind: LauncherUpdateStatusKind.UpToDate, Error: false),
            (Kind: LauncherUpdateStatusKind.Applied, Error: false),
        };
        foreach (var (kind, error) in cases)
        {
            var status = new LauncherUpdateStatus();
            switch (kind)
            {
                case LauncherUpdateStatusKind.Unavailable: status.SetUnavailable(UpdateFailure.HttpStatus, "500"); break;
                case LauncherUpdateStatusKind.RateLimited: status.SetUnavailable(UpdateFailure.RateLimited, null); break;
                case LauncherUpdateStatusKind.Offline: status.SetUnavailable(UpdateFailure.Offline, null); break;
                case LauncherUpdateStatusKind.VerifyFailed: status.SetVerifyFailed("sha"); break;
                case LauncherUpdateStatusKind.ApplyFailed: status.SetApplyFailed("io"); break;
                case LauncherUpdateStatusKind.Available: status.SetFromCheckResult(Available()); break;
                case LauncherUpdateStatusKind.UpToDate: status.SetFromCheckResult(CheckResult(UpdateCheckStatus.UpToDate)); break;
                default: status.SetApplied("0.4.1"); break;
            }
            Assert.Equal(kind, status.Kind);
            Assert.Equal(error, status.IsError);
        }
    }

    [Fact]
    public void SettingsXamlBindsTheStatusLineExactlyOnce()
    {
        // QA1 D1: the original bug was two TextBlocks bound to the same status line. The
        // single line keeps the error colour through the updateError class, not a duplicate.
        var root = FindRepoRoot();
        if (root is null)
        {
            return; // packaged test run outside a source checkout
        }
        var xamlPath = Path.Combine(root, "launcher", "windows", "src", "Launcher.Desktop", "Views", "MainWindow.axaml");
        var appPath = Path.Combine(root, "launcher", "windows", "src", "Launcher.Desktop", "App.axaml");
        Assert.True(File.Exists(xamlPath), xamlPath);
        Assert.True(File.Exists(appPath), appPath);
        var xaml = File.ReadAllText(xamlPath);
        var occurrences = CountOccurrences(xaml, "UpdateStatusLine");
        Assert.Equal(1, occurrences);
        Assert.Contains("Classes.updateError=\"{Binding UpdateHasError}\"", xaml, StringComparison.Ordinal);
        Assert.Contains("TextBlock.updateError", File.ReadAllText(appPath), StringComparison.Ordinal);
    }

    private static int CountOccurrences(string text, string needle)
    {
        var count = 0;
        var index = 0;
        while ((index = text.IndexOf(needle, index, StringComparison.Ordinal)) >= 0)
        {
            count++;
            index += needle.Length;
        }
        return count;
    }

    private static string? FindRepoRoot()
    {
        var directory = new DirectoryInfo(AppContext.BaseDirectory);
        for (var depth = 0; depth < 10 && directory is not null; depth++)
        {
            if (Directory.Exists(Path.Combine(directory.FullName, "launcher", "macos"))
                && Directory.Exists(Path.Combine(directory.FullName, "ios", "app")))
            {
                return directory.FullName;
            }
            directory = directory.Parent;
        }
        return null;
    }
}
