using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>Persisted update-check preferences and last-result bookkeeping.</summary>
public sealed class LauncherUpdateSettingsDocument
{
    public int SchemaVersion { get; set; } = 1;

    /// <summary>"stable" or "prerelease" (see <see cref="UpdateChannels"/>).</summary>
    public string Channel { get; set; } = UpdateChannels.StableKey;

    /// <summary>Version the user asked not to be prompted about again (null = none).</summary>
    public string? SkippedVersion { get; set; }

    public DateTimeOffset? LastCheckAt { get; set; }

    /// <summary>Last newer version that was offered; informational for the UI.</summary>
    public string? LastAvailableVersion { get; set; }

    /// <summary>Version currently extracted and ready to apply on restart.</summary>
    public string? StagedVersion { get; set; }

    /// <summary>Verified package path currently staged (null when nothing is staged).</summary>
    public string? StagedPackagePath { get; set; }

    /// <summary>Identifier of the last apply result already shown to the user.</summary>
    public string? LastApplyResultId { get; set; }

    /// <summary>Automatic check cadence in hours (0 disables automatic checks).</summary>
    public int CheckIntervalHours { get; set; } = 24;

    public UpdateChannel ParsedChannel => UpdateChannels.Parse(Channel);

    /// <summary>The skipped version as a semver (null when absent/malformed).</summary>
    public SemanticVersion? ParsedSkippedVersion =>
        SemanticVersion.TryParse(SkippedVersion, out var version) ? version : null;
}

/// <summary>Loads/saves <see cref="LauncherUpdateSettingsDocument"/> under the update root.</summary>
public sealed class UpdateSettingsStore
{
    public const string IntervalEnvironmentVariable = "THREEDS2APPLE_UPDATE_INTERVAL_HOURS";

    private static readonly JsonSerializerOptions WriteOptions = Json.WriteOptions;

    private readonly IUpdateFileSystem _files;
    private readonly Func<DateTimeOffset> _clock;
    private readonly object _gate = new();

    public UpdateSettingsStore(IUpdateFileSystem files, string updateRoot, Func<DateTimeOffset>? clock = null)
    {
        _files = files;
        UpdateRoot = updateRoot;
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
    }

    public string UpdateRoot { get; }

    public string SettingsPath => UpdatePaths.SettingsFile(UpdateRoot);

    /// <summary>In-memory copy of the last loaded document (reloaded on each call to <see cref="Load"/>).</summary>
    public LauncherUpdateSettingsDocument Current { get; private set; } = new();

    /// <summary>Read the settings file; a missing/corrupt file falls back to defaults (never throws).</summary>
    public LauncherUpdateSettingsDocument Load()
    {
        lock (_gate)
        {
            var document = Read();
            Current = document;
            return document;
        }
    }

    /// <summary>Persist the document; failures are returned, never thrown.</summary>
    public bool TrySave(LauncherUpdateSettingsDocument document)
    {
        lock (_gate)
        {
            try
            {
                _files.CreateDirectory(UpdateRoot);
                var temporary = SettingsPath + ".tmp";
                _files.WriteAllText(temporary, JsonSerializer.Serialize(document, WriteOptions));
                _files.MoveFile(temporary, SettingsPath, overwrite: true);
                Current = document;
                return true;
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                return false;
            }
        }
    }

    /// <summary>Mutate-and-save helper; a failed write is ignored so the UI keeps working.</summary>
    public LauncherUpdateSettingsDocument Update(Action<LauncherUpdateSettingsDocument> mutation)
    {
        lock (_gate)
        {
            var document = Read();
            mutation(document);
            TrySave(document);
            Current = document;
            return document;
        }
    }

    /// <summary>True when an automatic check may run at <paramref name="now"/> (manual checks ignore this).</summary>
    public bool ShouldAutoCheck(DateTimeOffset now, int? intervalHours = null)
    {
        var document = Load();
        var hours = intervalHours ?? document.CheckIntervalHours;
        if (hours <= 0)
        {
            return false;
        }
        return document.LastCheckAt is not { } lastCheck || now - lastCheck >= TimeSpan.FromHours(hours);
    }

    /// <summary>Record that the user skipped a version; automatic prompts stay quiet until unskipped.</summary>
    public void SkipVersion(SemanticVersion version)
    {
        Update(document => document.SkippedVersion = version.ToString());
    }

    public void ClearSkip()
    {
        Update(document => document.SkippedVersion = null);
    }

    public void SetChannel(UpdateChannel channel)
    {
        Update(document => document.Channel = UpdateChannels.Key(channel));
    }

    /// <summary>Record the staging state after a verified download/apply preparation.</summary>
    public void MarkStaged(SemanticVersion version, string? packagePath)
    {
        Update(document =>
        {
            document.StagedVersion = version.ToString();
            document.StagedPackagePath = packagePath;
        });
    }

    public void ClearStaged()
    {
        Update(document =>
        {
            document.StagedVersion = null;
            document.StagedPackagePath = null;
        });
    }

    /// <summary>Automatic check interval from the environment (0 disables it); defaults to 24 hours.</summary>
    public static int DefaultIntervalHours()
    {
        var value = Environment.GetEnvironmentVariable(IntervalEnvironmentVariable);
        return int.TryParse(value, out var hours) && hours >= 0 ? hours : 24;
    }

    private LauncherUpdateSettingsDocument Read()
    {
        try
        {
            if (!_files.FileExists(SettingsPath))
            {
                return new LauncherUpdateSettingsDocument { CheckIntervalHours = DefaultIntervalHours() };
            }
            var parsed = JsonSerializer.Deserialize<LauncherUpdateSettingsDocument>(_files.ReadAllText(SettingsPath), Json.ReadOptions);
            if (parsed is null)
            {
                return new LauncherUpdateSettingsDocument { CheckIntervalHours = DefaultIntervalHours() };
            }
            if (parsed.CheckIntervalHours < 0)
            {
                parsed.CheckIntervalHours = DefaultIntervalHours();
            }
            return parsed;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException)
        {
            return new LauncherUpdateSettingsDocument { CheckIntervalHours = DefaultIntervalHours() };
        }
    }
}
