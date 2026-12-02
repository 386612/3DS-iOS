using System.Collections.ObjectModel;
using System.Diagnostics;
using Avalonia.Threading;
using ThreeDsTwoApple.Launcher.Core;
using ThreeDsTwoApple.Launcher.Core.Localization;
using ThreeDsTwoApple.Launcher.Core.Updates;

namespace ThreeDsTwoApple.Launcher.App.ViewModels;

/// <summary>
/// Launcher self-update (0.4.1 A) for Windows/Linux: check the public GitHub releases,
/// pick a stable/prerelease channel, show the current/latest version, download and verify
/// the platform package, then stage it and exit so the detached helper can swap the
/// install folder. The launcher never replaces its own running binary.
/// </summary>
public sealed partial class MainViewModel
{
    private readonly UpdateCoordinator _updates = UpdateCoordinator.CreateDefault();
    private UpdateChannelOption? _selectedUpdateChannel;
    private UpdateCheckResult? _updateCheck;
    private UpdateDownloadResult? _updateDownload;
    private bool _updateChecking;
    private bool _updateDownloading;
    private bool _updateReady;
    private double _updateProgress;
    private string _updateStatusText = string.Empty;
    private bool _hasUpdateStatus;
    private bool _updateHasError;
    private UpdateApplyResult? _lastApplyResult;

    /// <summary>Raised after an update/rollback helper was started; the view closes the app so the swap can run.</summary>
    public event Action? ShutdownRequested;

    public ObservableCollection<UpdateChannelOption> UpdateChannelOptions { get; } = new();

    public AsyncRelayCommand CheckForUpdatesCommand { get; private set; } = null!;

    public AsyncRelayCommand DownloadUpdateCommand { get; private set; } = null!;

    public RelayCommand InstallUpdateCommand { get; private set; } = null!;

    public RelayCommand SkipUpdateCommand { get; private set; } = null!;

    public RelayCommand UnskipUpdateCommand { get; private set; } = null!;

    public RelayCommand RollbackUpdateCommand { get; private set; } = null!;

    public RelayCommand OpenReleasesPageCommand { get; private set; } = null!;

    public string UpdateCurrentLine => Loc.T("update.current", LauncherInfo.Version);

    public string UpdateLastCheckedLine => _updateCheck is { } check
        ? Loc.T("update.lastChecked", check.CheckedAt.LocalDateTime.ToString("yyyy-MM-dd HH:mm", System.Globalization.CultureInfo.CurrentCulture))
        : Loc.T("update.neverChecked");

    public string UpdateStatusLine => _updateStatusText;

    public bool HasUpdateStatus => _hasUpdateStatus;

    public bool UpdateHasError => _updateHasError;

    public bool IsUpdateChecking => _updateChecking;

    public bool IsUpdateDownloading => _updateDownloading;

    public double UpdateProgress => _updateProgress;

    public UpdateChannelOption? SelectedUpdateChannel
    {
        get => _selectedUpdateChannel;
        set
        {
            if (value is null || !SetProperty(ref _selectedUpdateChannel, value))
            {
                return;
            }
            _updates.SetChannel(value.Channel);
            Log("update channel: " + UpdateChannels.Describe(value.Channel));
            RefreshUpdateLabels();
        }
    }

    public bool CanCheckUpdates => !_isBusy && !_updateChecking && !_updateDownloading;

    public bool CanDownloadUpdate => !_isBusy && !_updateDownloading && !_updateReady && _updateCheck is { HasAsset: true };

    public bool CanInstallUpdate => !_isBusy && _updateReady;

    public bool CanSkipUpdate => _updateCheck is { IsUpdateAvailable: true } && !_updateCheck.Skipped;

    public bool IsUpdateSkipped => _updateCheck?.Skipped == true;

    public bool CanUnskipUpdate => _updateCheck?.Skipped == true;

    public bool CanRollbackUpdate => !_isBusy && RollbackVersion is not null;

    public string RollbackUpdateLabel => Loc.T("update.rollback", RollbackVersion ?? "?");

    public string? RollbackVersion => _updates.Backups.FirstOrDefault()?.Version;

    /// <summary>Applies pending state at construction: consumed helper result, staged package, channel.</summary>
    private void InitializeUpdates()
    {
        _lastApplyResult = _updates.ConsumeApplyResult();
        RebuildUpdateChannelOptions();
        _selectedUpdateChannel = UpdateChannelOptions.FirstOrDefault(option => option.Channel == _updates.Channel)
                                 ?? UpdateChannelOptions.FirstOrDefault();
        _updateReady = _updates.PendingPlan is not null;
        if (_lastApplyResult is { } result)
        {
            SetUpdateStatus(result.Ok ? Loc.T("update.applied", result.Version ?? LauncherInfo.Version) : Loc.T("update.applyFailed", _updates.UpdateRoot), !result.Ok);
        }
        else if (_updateReady)
        {
            SetUpdateStatus(Loc.T("update.pending"), false);
        }
        CheckForUpdatesCommand = new AsyncRelayCommand(() => CheckForUpdatesAsync(manual: true), () => CanCheckUpdates, exception => Log("update check failed: " + exception.Message));
        DownloadUpdateCommand = new AsyncRelayCommand(DownloadUpdateAsync, () => CanDownloadUpdate, exception => Log("update download failed: " + exception.Message));
        InstallUpdateCommand = new RelayCommand(InstallUpdate, () => CanInstallUpdate);
        SkipUpdateCommand = new RelayCommand(SkipUpdate, () => CanSkipUpdate);
        UnskipUpdateCommand = new RelayCommand(UnskipUpdate, () => CanUnskipUpdate);
        RollbackUpdateCommand = new RelayCommand(RollbackUpdate, () => CanRollbackUpdate);
        OpenReleasesPageCommand = new RelayCommand(OpenReleasesPage);
        RefreshUpdateLabels();
    }

    /// <summary>Log the helper result of the previous session (empty when there is none).</summary>
    private string ApplyPendingUpdateResult()
    {
        if (_lastApplyResult is not { } result)
        {
            return string.Empty;
        }
        return result.Ok
            ? "launcher update: " + result.Describe()
            : "launcher update failed, previous version kept: " + result.Describe() + " (log: " + _updates.UpdateRoot + ")";
    }

    private void RebuildUpdateChannelOptions()
    {
        UpdateChannelOptions.Clear();
        UpdateChannelOptions.Add(new UpdateChannelOption(UpdateChannel.Stable, L.UpdateChannelStable));
        UpdateChannelOptions.Add(new UpdateChannelOption(UpdateChannel.Prerelease, L.UpdateChannelPrerelease));
        OnPropertyChanged(nameof(UpdateChannelOptions));
    }

    /// <summary>Re-evaluate the localized update labels after a language change or channel switch.</summary>
    private void RefreshUpdateLabels()
    {
        if (UpdateChannelOptions.Count == 2)
        {
            var selectedChannel = _selectedUpdateChannel?.Channel ?? _updates.Channel;
            UpdateChannelOptions[0] = new UpdateChannelOption(UpdateChannel.Stable, L.UpdateChannelStable);
            UpdateChannelOptions[1] = new UpdateChannelOption(UpdateChannel.Prerelease, L.UpdateChannelPrerelease);
            // Keep the selection pointing at the rebuilt option object: otherwise the ComboBox
            // keeps rendering the old (English) label after a language switch.
            _selectedUpdateChannel = UpdateChannelOptions.FirstOrDefault(option => option.Channel == selectedChannel)
                                     ?? UpdateChannelOptions[0];
            OnPropertyChanged(nameof(UpdateChannelOptions));
            OnPropertyChanged(nameof(SelectedUpdateChannel));
        }
        OnPropertyChanged(nameof(UpdateCurrentLine));
        OnPropertyChanged(nameof(UpdateLastCheckedLine));
        OnPropertyChanged(nameof(RollbackUpdateLabel));
        OnPropertyChanged(nameof(RollbackVersion));
        // Re-describe the last check so a language switch also translates the status line
        // (a downloaded/ready message keeps its own text until the next action).
        if (_updateCheck is not null && !_updateReady && !_updateDownloading && !_updateChecking)
        {
            SetUpdateStatus(DescribeCheck(_updateCheck), _updateCheck.Status == UpdateCheckStatus.Unavailable);
        }
    }

    /// <summary>Version check; automatic checks are throttled by the update settings.</summary>
    private async Task CheckForUpdatesAsync(bool manual)
    {
        if (_updateChecking || _isBusy)
        {
            return;
        }
        _updateChecking = true;
        SetUpdateStatus(Loc.T("update.checking"), false);
        RaiseUpdateCommandStates();
        try
        {
            _updateCheck = await _updates.CheckAsync(manual);
            Log("launcher update check: " + _updateCheck.Describe());
            SetUpdateStatus(DescribeCheck(_updateCheck), _updateCheck.Status == UpdateCheckStatus.Unavailable);
            OnPropertyChanged(nameof(UpdateLastCheckedLine));
        }
        catch (Exception exception)
        {
            Log("launcher update check failed: " + exception.Message);
            SetUpdateStatus(Loc.T("update.unavailable", exception.Message), true);
        }
        finally
        {
            _updateChecking = false;
            RaiseUpdateCommandStates();
        }
    }

    private string DescribeCheck(UpdateCheckResult result)
    {
        switch (result.Status)
        {
            case UpdateCheckStatus.NotDue:
                return _hasUpdateStatus ? _updateStatusText : string.Empty;
            case UpdateCheckStatus.Unavailable:
                return result.Failure switch
                {
                    UpdateFailure.RateLimited => Loc.T("update.rateLimited"),
                    UpdateFailure.Offline => Loc.T("update.offline"),
                    UpdateFailure.Disabled => string.Empty,
                    _ => Loc.T("update.unavailable", result.Error ?? result.Failure.ToString()),
                };
            case UpdateCheckStatus.UpToDate:
                return Loc.T("update.upToDate");
            default:
                var latest = result.LatestVersion?.ToString() ?? "?";
                var message = result.Skipped
                    ? Loc.T("update.availableSkipped", latest)
                    : Loc.T("update.available", latest);
                if (!result.HasAsset)
                {
                    message += " " + Loc.T("update.noAsset", _updates.Platform, ReleaseAssetSelector.CurrentArchitecture);
                }
                return message;
        }
    }

    /// <summary>Download + verify the offered package (never installs anything by itself).</summary>
    private async Task DownloadUpdateAsync()
    {
        if (_updateCheck is not { HasAsset: true } check || _updateDownloading)
        {
            return;
        }
        _updateDownloading = true;
        _updateProgress = 0;
        SetUpdateStatus(Loc.T("update.downloading"), false);
        RaiseUpdateCommandStates();
        try
        {
            var progress = new Progress<double>(percent => Dispatcher.UIThread.Post(() =>
            {
                _updateProgress = percent;
                OnPropertyChanged(nameof(UpdateProgress));
            }));
            _updateDownload = await _updates.DownloadAsync(progress);
            if (_updateDownload.Ok)
            {
                _updateReady = true;
                var verification = _updateDownload.Metadata?.DigestVerified == true
                    ? Loc.T("update.verification")
                    : Loc.T("update.verificationComputed");
                SetUpdateStatus(Loc.T("update.ready", check.LatestVersion?.ToString() ?? "?") + " " + verification, false);
                Log("launcher update downloaded and verified: " + _updateDownload.PackagePath
                     + " (sha256 " + _updateDownload.Metadata?.Sha256 + ")");
            }
            else
            {
                SetUpdateStatus(Loc.T("update.verifyFailed") + " " + (_updateDownload.Error ?? string.Empty), true);
                Log("launcher update download failed: " + _updateDownload.Describe());
            }
        }
        catch (Exception exception)
        {
            Log("launcher update download failed: " + exception.Message);
            SetUpdateStatus(Loc.T("update.unavailable", exception.Message), true);
        }
        finally
        {
            _updateDownloading = false;
            OnPropertyChanged(nameof(UpdateProgress));
            RaiseUpdateCommandStates();
        }
    }

    /// <summary>Stage the verified package and exit so the detached helper can swap it in.</summary>
    private void InstallUpdate()
    {
        if (!_updateReady)
        {
            return;
        }
        SetUpdateStatus(Loc.T("update.preparing"), false);
        var preparation = _updates.PrepareApply();
        if (!preparation.Ok)
        {
            SetUpdateStatus(Loc.T("update.applyFailed", preparation.Error ?? preparation.ErrorCode ?? "?"), true);
            Log("launcher update apply failed: " + preparation.Describe());
            return;
        }
        if (!_updates.Launch(preparation))
        {
            SetUpdateStatus(Loc.T("update.launchFailed"), true);
            Log("launcher update helper could not be started");
            return;
        }
        SetUpdateStatus(Loc.T("update.ready", preparation.Plan!.Version) + " " + Loc.T("update.restartHint"), false);
        Log("launcher update " + preparation.Plan.Version + " helper started; closing the launcher to finish the update (previous version kept at " + preparation.Plan.BackupRoot + ")");
        ShutdownRequested?.Invoke();
    }

    /// <summary>Restore the previous version kept by the last update.</summary>
    private void RollbackUpdate()
    {
        var preparation = _updates.PrepareRollback();
        if (!preparation.Ok)
        {
            SetUpdateStatus(Loc.T("update.applyFailed", preparation.Error ?? preparation.ErrorCode ?? "?"), true);
            Log("launcher rollback failed: " + preparation.Describe());
            return;
        }
        if (!_updates.Launch(preparation))
        {
            SetUpdateStatus(Loc.T("update.launchFailed"), true);
            return;
        }
        Log("launcher rollback to " + preparation.Plan!.Version + " started; closing the launcher to finish");
        ShutdownRequested?.Invoke();
    }

    private void SkipUpdate()
    {
        _updates.SkipOfferedVersion();
        if (_updateCheck is { LatestVersion: { } version })
        {
            _updateCheck = _updateCheck with { Skipped = true };
            SetUpdateStatus(Loc.T("update.skipped", version.ToString()), false);
            Log("launcher update skipped: " + version);
        }
        RaiseUpdateCommandStates();
    }

    private void UnskipUpdate()
    {
        _updates.Unskip();
        if (_updateCheck is not null)
        {
            _updateCheck = _updateCheck with { Skipped = false };
            SetUpdateStatus(DescribeCheck(_updateCheck), false);
        }
        Log("launcher update skip cleared");
        RaiseUpdateCommandStates();
    }

    private void OpenReleasesPage()
    {
        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = LauncherReleaseSource.ReleasesPageUrl,
                UseShellExecute = true,
            });
        }
        catch (Exception exception) when (exception is InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            Log("could not open the releases page: " + exception.Message);
        }
    }

    private void SetUpdateStatus(string text, bool isError)
    {
        _updateStatusText = text;
        _hasUpdateStatus = !string.IsNullOrWhiteSpace(text);
        _updateHasError = isError;
        OnPropertyChanged(nameof(UpdateStatusLine));
        OnPropertyChanged(nameof(HasUpdateStatus));
        OnPropertyChanged(nameof(UpdateHasError));
    }

    private void RaiseUpdateCommandStates()
    {
        OnPropertyChanged(nameof(CanCheckUpdates));
        OnPropertyChanged(nameof(CanDownloadUpdate));
        OnPropertyChanged(nameof(CanInstallUpdate));
        OnPropertyChanged(nameof(CanSkipUpdate));
        OnPropertyChanged(nameof(CanUnskipUpdate));
        OnPropertyChanged(nameof(IsUpdateSkipped));
        OnPropertyChanged(nameof(CanRollbackUpdate));
        OnPropertyChanged(nameof(IsUpdateChecking));
        OnPropertyChanged(nameof(IsUpdateDownloading));
        OnPropertyChanged(nameof(RollbackVersion));
        OnPropertyChanged(nameof(RollbackUpdateLabel));
        CheckForUpdatesCommand.RaiseCanExecuteChanged();
        DownloadUpdateCommand.RaiseCanExecuteChanged();
        InstallUpdateCommand.RaiseCanExecuteChanged();
        SkipUpdateCommand.RaiseCanExecuteChanged();
        UnskipUpdateCommand.RaiseCanExecuteChanged();
        RollbackUpdateCommand.RaiseCanExecuteChanged();
    }
}

/// <summary>One row of the update-channel picker.</summary>
public sealed record UpdateChannelOption(UpdateChannel Channel, string Label);
