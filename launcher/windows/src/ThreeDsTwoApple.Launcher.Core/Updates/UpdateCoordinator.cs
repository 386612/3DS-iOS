using ThreeDsTwoApple.Launcher.Core.Platform;
using ThreeDsTwoApple.Launcher.Core.Portable;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// Orchestrates one launcher self-update session: check, verified download, staging,
/// apply/rollback launch, and consuming the helper result on the next start. The UI and
/// the headless <c>--check-updates/--download-update/--apply-update/--rollback-update</c>
/// commands share this object so both paths are identical.
/// </summary>
public sealed class UpdateCoordinator
{
    private readonly IUpdateFileSystem _files;
    private readonly UpdateSettingsStore _settings;
    private readonly UpdateCheckService _checkService;
    private readonly UpdateDownloadService _downloadService;
    private readonly UpdateInstaller _installer;

    public UpdateCoordinator(
        IUpdateFileSystem files,
        UpdateSettingsStore settings,
        UpdateCheckService checkService,
        UpdateDownloadService downloadService,
        UpdateInstaller installer,
        string updateRoot,
        string installRoot,
        string executableName,
        string platform,
        SemanticVersion? currentVersion = null)
    {
        _files = files;
        _settings = settings;
        _checkService = checkService;
        _downloadService = downloadService;
        _installer = installer;
        UpdateRoot = updateRoot;
        InstallRoot = installRoot;
        ExecutableName = executableName;
        Platform = platform;
        CurrentVersion = currentVersion ?? LauncherVersion.Current;
    }

    public SemanticVersion CurrentVersion { get; }

    public string UpdateRoot { get; }

    public string InstallRoot { get; }

    public string ExecutableName { get; }

    public string Platform { get; }

    public UpdateCheckResult? LastCheck { get; private set; }

    public UpdateDownloadResult? LastDownload { get; private set; }

    public UpdateChannel Channel => _settings.Load().ParsedChannel;

    public void SetChannel(UpdateChannel channel) => _settings.SetChannel(channel);

    /// <summary>Current channel-aware release check (manual checks ignore the throttle).</summary>
    public async Task<UpdateCheckResult> CheckAsync(bool manual, CancellationToken cancellationToken = default)
    {
        LastCheck = await _checkService.CheckAsync(CurrentVersion, Channel, manual, cancellationToken).ConfigureAwait(false);
        return LastCheck;
    }

    /// <summary>Do not prompt for the offered version again (the UI can unskip via <see cref="Unskip"/>).</summary>
    public void SkipOfferedVersion()
    {
        if (LastCheck?.LatestVersion is { } version)
        {
            _settings.SkipVersion(version);
        }
    }

    public void SkipVersion(SemanticVersion version) => _settings.SkipVersion(version);

    public void Unskip() => _settings.ClearSkip();

    /// <summary>Download and verify the package of the last check; a verified package stays cached/staged.</summary>
    public async Task<UpdateDownloadResult> DownloadAsync(IProgress<double>? progress = null, CancellationToken cancellationToken = default)
    {
        if (LastCheck is not { IsUpdateAvailable: true } check)
        {
            LastDownload = new UpdateDownloadResult(false, false, null, null, UpdateFailure.NoAsset, "check for an update first");
            return LastDownload;
        }
        LastDownload = await _downloadService.DownloadAsync(check, UpdateRoot, progress, cancellationToken).ConfigureAwait(false);
        if (LastDownload.Ok && check.LatestVersion is { } version)
        {
            _settings.MarkStaged(version, LastDownload.PackagePath);
        }
        return LastDownload;
    }

    /// <summary>
    /// Extract the verified package into the staging folder and write the apply plan plus the
    /// detached helper script. The running launcher is never modified by this step.
    /// </summary>
    public UpdateApplyPreparation PrepareApply()
    {
        var metadata = LastDownload?.Metadata ?? ReadStagedMetadata();
        if (metadata is null)
        {
            return new UpdateApplyPreparation(false, null, null, "no-package",
                "no verified update package is staged; download the update first");
        }
        if (!SemanticVersion.TryParse(metadata.Version, out var version) || version is null)
        {
            return new UpdateApplyPreparation(false, null, null, "no-package", "the staged package has no version");
        }
        if (version.CompareTo(CurrentVersion) <= 0)
        {
            return new UpdateApplyPreparation(false, null, null, "no-package",
                "the staged version " + version + " is not newer than the running " + CurrentVersion);
        }
        var packagePath = LastDownload?.PackagePath ?? _settings.Load().StagedPackagePath;
        if (string.IsNullOrWhiteSpace(packagePath))
        {
            return new UpdateApplyPreparation(false, null, null, "no-package", "the staged package path is missing");
        }
        return _installer.PrepareApply(CurrentVersion, version, packagePath, metadata, InstallRoot, UpdateRoot, ExecutableName);
    }

    /// <summary>Prepare restoring the previous version from the kept backup.</summary>
    public UpdateApplyPreparation PrepareRollback() =>
        _installer.PrepareRollback(CurrentVersion, InstallRoot, UpdateRoot, ExecutableName);

    /// <summary>Start the prepared helper; the caller must exit the launcher immediately afterwards.</summary>
    public bool Launch(UpdateApplyPreparation preparation) => _installer.Launch(preparation);

    /// <summary>Read the helper result once and clear it (plus the staged state) so it is shown only once.</summary>
    public UpdateApplyResult? ConsumeApplyResult()
    {
        var result = _installer.ReadApplyResult(UpdateRoot);
        if (result is null)
        {
            return null;
        }
        _installer.ClearResult(UpdateRoot);
        _installer.ClearStaging(UpdateRoot);
        _installer.ClearPlan(UpdateRoot);
        _settings.ClearStaged();
        return result;
    }

    public UpdateApplyPlan? PendingPlan => _installer.ReadPlan(UpdateRoot);

    public IReadOnlyList<UpdateBackupInfo> Backups => _installer.ListBackups(UpdateRoot, ExecutableName);

    public UpdatePackageMetadata? ReadStagedMetadata()
    {
        var document = _settings.Load();
        if (string.IsNullOrWhiteSpace(document.StagedVersion)
            || !SemanticVersion.TryParse(document.StagedVersion, out var version)
            || version is null)
        {
            return null;
        }
        var metadataPath = UpdatePaths.PackageMetadataFile(UpdateRoot, version);
        try
        {
            if (!_files.FileExists(metadataPath))
            {
                return null;
            }
            return System.Text.Json.JsonSerializer.Deserialize<UpdatePackageMetadata>(
                _files.ReadAllText(metadataPath), Util.Json.ReadOptions);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            return null;
        }
    }

    /// <summary>Build the coordinator used by the shipped launcher and the headless commands.</summary>
    public static UpdateCoordinator CreateDefault(string? platform = null, string? dataRoot = null, string? installRoot = null, string? releasesApiUrl = null)
    {
        platform ??= LauncherPlatform.PlatformTag;
        var files = PhysicalUpdateFileSystem.Instance;
        var root = UpdatePaths.Root(string.IsNullOrWhiteSpace(dataRoot) ? PortableLayout.Resolve().DataRoot : dataRoot);
        var settings = new UpdateSettingsStore(files, root);
        var transport = new HttpUpdateTransport(LauncherInfo.ProductName + "/" + LauncherInfo.Version);
        var checkService = new UpdateCheckService(transport, settings, releasesApiUrl);
        var downloadService = new UpdateDownloadService(transport, files);
        var installer = new UpdateInstaller(files, PhysicalUpdateProcessLauncher.Instance, platform);
        return new UpdateCoordinator(
            files,
            settings,
            checkService,
            downloadService,
            installer,
            root,
            installRoot ?? PortableLayout.ExeDirectory(),
            UpdateInstaller.DefaultExecutableName(platform),
            platform);
    }
}
