namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>Kind of message the single "Launcher updates" status line shows.</summary>
public enum LauncherUpdateStatusKind
{
    None = 0,
    Checking = 1,
    UpToDate = 2,
    Available = 3,
    Unavailable = 4,
    RateLimited = 5,
    Offline = 6,
    Disabled = 7,
    Downloading = 8,
    VerifyFailed = 9,
    Downloaded = 10,
    Ready = 11,
    Pending = 12,
    Applied = 13,
    ApplyFailed = 14,
    Skipped = 15,
}

/// <summary>
/// The update card's status line as data, not as pre-formatted text. The UI renders it
/// with the active language every time it is displayed, so a language switch re-translates
/// it immediately. The state also remembers terminal outcomes (downloaded/ready/pending/
/// applied) so a throttled automatic check can never replace them with "checking for
/// updates..." (QA1 D2).
/// </summary>
public sealed class LauncherUpdateStatus
{
    public LauncherUpdateStatusKind Kind { get; private set; } = LauncherUpdateStatusKind.None;

    /// <summary>Latest / staged / applied / skipped version for the rendered format string.</summary>
    public string? Version { get; private set; }

    /// <summary>Error detail, or "platform|architecture" when the release has no package.</summary>
    public string? Detail { get; private set; }

    public UpdateFailure Failure { get; private set; } = UpdateFailure.None;

    /// <summary>True when the downloaded package's SHA-256 matched the release API digest.</summary>
    public bool DigestVerified { get; private set; }

    /// <summary>True when the offered version was previously skipped by the user.</summary>
    public bool SkippedVersion { get; private set; }

    /// <summary>
    /// Terminal outcomes that must survive an automatic check: a verified package waiting for
    /// a restart, a prepared helper, or a consumed helper result.
    /// </summary>
    public bool IsTerminal => Kind is LauncherUpdateStatusKind.Downloaded
        or LauncherUpdateStatusKind.Ready
        or LauncherUpdateStatusKind.Pending
        or LauncherUpdateStatusKind.Applied;

    public bool IsError => Kind is LauncherUpdateStatusKind.Unavailable
        or LauncherUpdateStatusKind.RateLimited
        or LauncherUpdateStatusKind.Offline
        or LauncherUpdateStatusKind.VerifyFailed
        or LauncherUpdateStatusKind.ApplyFailed;

    public bool IsChecking => Kind == LauncherUpdateStatusKind.Checking;

    public bool HasStatus => Kind != LauncherUpdateStatusKind.None && Kind != LauncherUpdateStatusKind.Disabled;

    /// <summary>Start a check: a manual one always shows progress; an automatic one never hides a terminal outcome.</summary>
    public void BeginCheck(LauncherUpdateStatus previous, bool manual)
    {
        ArgumentNullException.ThrowIfNull(previous);
        if (manual || !previous.IsTerminal)
        {
            Set(LauncherUpdateStatusKind.Checking);
        }
        else
        {
            CopyFrom(previous);
        }
    }

    /// <summary>
    /// Fold a completed check into the status line: a throttled check keeps the previous text,
    /// and an automatic check never replaces a pending/downloaded/applied message with
    /// "update available" (the download/install buttons still update from the check result).
    /// </summary>
    public void ApplyCheckOutcome(UpdateCheckResult result, LauncherUpdateStatus previous, string? platform = null, string? architecture = null)
    {
        ArgumentNullException.ThrowIfNull(result);
        ArgumentNullException.ThrowIfNull(previous);
        if (result.Status == UpdateCheckStatus.NotDue)
        {
            CopyFrom(previous);
            return;
        }
        if (previous.IsTerminal)
        {
            CopyFrom(previous);
            return;
        }
        SetFromCheckResult(result, platform, architecture);
    }

    public void SetFromCheckResult(UpdateCheckResult result, string? platform = null, string? architecture = null)
    {
        ArgumentNullException.ThrowIfNull(result);
        switch (result.Status)
        {
            case UpdateCheckStatus.NotDue:
                return;
            case UpdateCheckStatus.UpToDate:
                Set(LauncherUpdateStatusKind.UpToDate);
                return;
            case UpdateCheckStatus.Unavailable:
                SetUnavailable(result.Failure, result.Error);
                return;
            default:
                var latest = result.LatestVersion?.ToString();
                var detail = result.HasAsset ? null : (platform ?? "?") + "|" + (architecture ?? "?");
                Kind = LauncherUpdateStatusKind.Available;
                Version = latest;
                Detail = detail;
                Failure = UpdateFailure.None;
                SkippedVersion = result.Skipped;
                DigestVerified = false;
                return;
        }
    }

    public void SetUnavailable(UpdateFailure failure, string? detail)
    {
        Kind = failure switch
        {
            UpdateFailure.RateLimited => LauncherUpdateStatusKind.RateLimited,
            UpdateFailure.Offline => LauncherUpdateStatusKind.Offline,
            UpdateFailure.Disabled => LauncherUpdateStatusKind.Disabled,
            _ => LauncherUpdateStatusKind.Unavailable,
        };
        Version = null;
        Detail = detail;
        Failure = failure;
        SkippedVersion = false;
        DigestVerified = false;
    }

    public void SetDownloading() => Set(LauncherUpdateStatusKind.Downloading);

    public void SetVerifyFailed(string? detail)
    {
        Kind = LauncherUpdateStatusKind.VerifyFailed;
        Version = null;
        Detail = detail;
        Failure = UpdateFailure.VerificationFailed;
        SkippedVersion = false;
        DigestVerified = false;
    }

    public void SetDownloaded(string version, bool digestVerified)
    {
        Kind = LauncherUpdateStatusKind.Downloaded;
        Version = version;
        Detail = null;
        Failure = UpdateFailure.None;
        DigestVerified = digestVerified;
        SkippedVersion = false;
    }

    public void SetReady(string version)
    {
        Kind = LauncherUpdateStatusKind.Ready;
        Version = version;
        Detail = null;
        Failure = UpdateFailure.None;
        SkippedVersion = false;
    }

    public void SetPending(string? version)
    {
        Kind = LauncherUpdateStatusKind.Pending;
        Version = version;
        Detail = null;
        Failure = UpdateFailure.None;
        SkippedVersion = false;
    }

    public void SetApplied(string? version)
    {
        Kind = LauncherUpdateStatusKind.Applied;
        Version = version;
        Detail = null;
        Failure = UpdateFailure.None;
        SkippedVersion = false;
    }

    public void SetApplyFailed(string? detail)
    {
        Kind = LauncherUpdateStatusKind.ApplyFailed;
        Detail = detail;
        Version = null;
        Failure = UpdateFailure.IoError;
        SkippedVersion = false;
    }

    public void SetSkipped(string version)
    {
        Kind = LauncherUpdateStatusKind.Skipped;
        Version = version;
        Detail = null;
        Failure = UpdateFailure.None;
        SkippedVersion = false;
    }

    public void SetNone() => Set(LauncherUpdateStatusKind.None);

    public LauncherUpdateStatus Clone()
    {
        var clone = new LauncherUpdateStatus();
        clone.CopyFrom(this);
        return clone;
    }

    public void CopyFrom(LauncherUpdateStatus other)
    {
        ArgumentNullException.ThrowIfNull(other);
        Kind = other.Kind;
        Version = other.Version;
        Detail = other.Detail;
        Failure = other.Failure;
        DigestVerified = other.DigestVerified;
        SkippedVersion = other.SkippedVersion;
    }

    /// <summary>
    /// Render the line in the active language. <paramref name="translate"/> is
    /// <c>(key, args) =&gt; localized text</c> (<c>Loc.T</c> at runtime, a test table in tests).
    /// </summary>
    public string Render(Func<string, object?[], string> translate)
    {
        ArgumentNullException.ThrowIfNull(translate);
        switch (Kind)
        {
            case LauncherUpdateStatusKind.None:
            case LauncherUpdateStatusKind.Disabled:
                return string.Empty;
            case LauncherUpdateStatusKind.Checking:
                return translate("update.checking", Array.Empty<object?>());
            case LauncherUpdateStatusKind.UpToDate:
                return translate("update.upToDate", Array.Empty<object?>());
            case LauncherUpdateStatusKind.Available:
            {
                var version = Version ?? "?";
                var message = translate(SkippedVersion ? "update.availableSkipped" : "update.available", new object?[] { version });
                if (!string.IsNullOrEmpty(Detail))
                {
                    var parts = Detail.Split('|');
                    message += " " + translate("update.noAsset", new object?[] { parts[0], parts.Length > 1 ? parts[1] : "?" });
                }
                return message;
            }
            case LauncherUpdateStatusKind.Unavailable:
                return translate("update.unavailable", new object?[] { Detail ?? Failure.ToString() });
            case LauncherUpdateStatusKind.RateLimited:
                return translate("update.rateLimited", Array.Empty<object?>());
            case LauncherUpdateStatusKind.Offline:
                return translate("update.offline", Array.Empty<object?>());
            case LauncherUpdateStatusKind.Downloading:
                return translate("update.downloading", Array.Empty<object?>());
            case LauncherUpdateStatusKind.VerifyFailed:
                return translate("update.verifyFailed", Array.Empty<object?>())
                       + (string.IsNullOrWhiteSpace(Detail) ? string.Empty : " " + Detail);
            case LauncherUpdateStatusKind.Downloaded:
                return translate("update.ready", new object?[] { Version ?? "?" }) + " "
                       + translate(DigestVerified ? "update.verification" : "update.verificationComputed", Array.Empty<object?>());
            case LauncherUpdateStatusKind.Ready:
                return translate("update.ready", new object?[] { Version ?? "?" }) + " "
                       + translate("update.restartHint", Array.Empty<object?>());
            case LauncherUpdateStatusKind.Pending:
                return translate("update.pending", Array.Empty<object?>());
            case LauncherUpdateStatusKind.Applied:
                return translate("update.applied", new object?[] { Version ?? "?" });
            case LauncherUpdateStatusKind.ApplyFailed:
                return translate("update.applyFailed", new object?[] { Detail ?? "?" });
            case LauncherUpdateStatusKind.Skipped:
                return translate("update.skipped", new object?[] { Version ?? "?" });
            default:
                return string.Empty;
        }
    }

    private void Set(LauncherUpdateStatusKind kind)
    {
        Kind = kind;
        Version = null;
        Detail = null;
        Failure = UpdateFailure.None;
        DigestVerified = false;
        SkippedVersion = false;
    }
}
