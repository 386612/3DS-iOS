using System.Collections.ObjectModel;
using System.Globalization;
using ThreeDsTwoApple.Launcher.Core;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Cheats;
using ThreeDsTwoApple.Launcher.Core.LauncherAssets;
using ThreeDsTwoApple.Launcher.Core.Platform;
using ThreeDsTwoApple.Launcher.Core.Deploy;
using ThreeDsTwoApple.Launcher.Core.Distribution;
using ThreeDsTwoApple.Launcher.Core.Hardware;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Portable;
using ThreeDsTwoApple.Launcher.Core.Signing;
using ThreeDsTwoApple.Launcher.Core.Tools;
using ThreeDsTwoApple.Launcher.Core.Util;
using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Localization;

namespace ThreeDsTwoApple.Launcher.App.ViewModels;

/// <summary>One card in the Library: ROM icon / name / state / publisher, build-cache state,
/// "Build now" (pre-build ahead of Deploy) and remove. Install/push stay on the Deploy page.</summary>
public sealed class GameRow : ObservableObject
{
    private readonly MainViewModel _owner;
    private string _state = "imported";
    private string _buildStatusText = string.Empty;
    private bool _isBuildCurrent;
    private Avalonia.Media.Imaging.Bitmap? _cover;
    private string? _coverSourcePath;

    public GameRow(MainViewModel owner, LibraryEntry entry)
    {
        _owner = owner;
        Entry = entry;
        RemoveCommand = new AsyncRelayCommand(() => _owner.RemoveGameAsync(this), () => !_owner.IsBusy);
        BuildCommand = new AsyncRelayCommand(() => _owner.BuildGameAsync(this), () => !_owner.IsBusy);
        ExportCommand = new RelayCommand(() => _owner.OpenExportDialog(this), () => !_owner.IsBusy && HasRealPack);
        ImportTextureCommand = new RelayCommand(() => _owner.RequestTexturePackImport(this), () => !_owner.IsBusy);
        // Update and DLC imports share one rule (LibrarySideDataPolicy) and both commands are
        // refreshed together in RaiseCommandStates, so they can never show one greyed and one
        // clickable for the same card state.
        ImportUpdateCommand = new RelayCommand(() => _owner.RequestUpdateImport(this), () => LibrarySideDataPolicy.CanImport(_owner.IsBusy));
        RemoveUpdateCommand = new AsyncRelayCommand(() => _owner.RemoveUpdateAsync(this), () => !_owner.IsBusy && HasUpdate);
        BuildUpdateCommand = new AsyncRelayCommand(() => _owner.BuildUpdateAsync(this), () => !_owner.IsBusy && HasUpdate);
        ImportDlcCommand = new RelayCommand(() => _owner.RequestDlcImport(this), () => LibrarySideDataPolicy.CanImport(_owner.IsBusy));
        RemoveDlcCommand = new AsyncRelayCommand(() => _owner.RemoveDlcAsync(this), () => !_owner.IsBusy && HasDlc);
        ImportCheatsCommand = new RelayCommand(() => _owner.RequestCheatImport(this), () => !_owner.IsBusy);
        RemoveCheatsCommand = new AsyncRelayCommand(() => _owner.RemoveCheatsAsync(this), () => !_owner.IsBusy && HasCheats);
        ImportSkinCommand = new RelayCommand(() => _owner.RequestSkinImport(), () => !_owner.IsBusy);
        RemovePendingSkinCommand = new AsyncRelayCommand(() => _owner.RemovePendingSkinsAsync(), () => !_owner.IsBusy && HasPendingSkin);
        ImportFontCommand = new RelayCommand(() => _owner.RequestFontImport(), () => !_owner.IsBusy);
        RemoveFontCommand = new AsyncRelayCommand(() => _owner.RemoveFontAsync(), () => !_owner.IsBusy && HasLocalFont);
        RemoveTexturePackCommand = new AsyncRelayCommand(() => _owner.RemoveTexturePackAsync(this), () => !_owner.IsBusy && HasTexturePack);
        RepushTexturePackCommand = new AsyncRelayCommand(() => _owner.RepushTexturePackAsync(this), () => !_owner.IsBusy && CanRepushTextures);
        ToggleTextureCoverageCommand = new RelayCommand(ToggleTextureCoverage);
        Refresh();
    }

    public LibraryEntry Entry { get; }

    public string TitleID => Entry.TitleID;

    /// <summary>Name for the current UI language from the ROM's SMDH titles (no user input).</summary>
    public string DisplayName => GameNames.Resolve(Entry.DisplayNames, Entry.DisplayName, Loc.CurrentTag);

    public string DisplayNameText => DisplayName;

    /// <summary>ROM icon extracted by 3ds2apple-pack (cover.png); null falls back to the placeholder.</summary>
    public Avalonia.Media.Imaging.Bitmap? CoverImage => _cover;

    public bool HasCover => _cover is not null;

    public bool HasPublisher => !string.IsNullOrWhiteSpace(Publisher);

    public string Publisher => GameNames.ResolvePublisher(Entry.Publisher);

    public string PublisherLine => Loc.T("library.card.publisher", Publisher);

    public string RomPath => Entry.RomPath;

    public string? ProductCode => Entry.ProductCode;

    public string State
    {
        get => _state;
        private set => SetProperty(ref _state, value);
    }

    public string StateLabel => State switch
    {
        "imported" => Loc.T("library.card.state.imported"),
        "queued" => Loc.T("library.card.state.queued"),
        "built" => Loc.T("library.card.state.built"),
        "preview" => Loc.T("library.card.state.preview"),
        "build_failed" => Loc.T("library.card.state.build_failed"),
        "pushed" => Loc.T("library.card.state.pushed"),
        _ => State,
    };

    public string TitleIdLine => Loc.T("library.card.titleid", TitleID);

    public string RomLine => Loc.T("library.card.rom", RomPath);

    public bool HasRealPack => Entry.Pack is { IsPlaceholder: false }
                               && !string.IsNullOrWhiteSpace(Entry.PackPath)
                               && File.Exists(Entry.PackPath);

    public bool IsPushed => Entry.PushedAt is not null;

    public bool HasPack => Entry.Pack is not null;

    public string PackLine => Entry.Pack is null
        ? string.Empty
        : Entry.Pack.IsPlaceholder
            ? Loc.T("library.card.pack.placeholder", FormatBytes(Entry.Pack.Bytes))
            : Loc.T("library.card.pack.built", FormatBytes(Entry.Pack.Bytes));

    public string RemoveLabel => Loc.T("library.card.remove");

    /// <summary>One-line hint for the right-click menu.</summary>
    public string ContextHint => Loc.T("library.card.contextHint");

    /// <summary>Optional Citra/Azahar texture pack; local user data pushed next to the ROM.</summary>
    public bool HasTexturePack => Entry.TexturePack is not null;

    /// <summary>Re-push is also the way to clear phone data after a local remove (IsPushed).</summary>
    public bool CanRepushTextures => HasTexturePack || IsPushed;

    /// <summary>Positive-only texture line (hidden by the card when no pack is imported).</summary>
    public string TexturePackLine => Entry.TexturePack is null
        ? string.Empty
        : Loc.T("library.texture.loaded", Entry.TexturePack.Name, Entry.TexturePack.PngFiles.ToString(CultureInfo.InvariantCulture), FormatBytes(Entry.TexturePack.Bytes));

    /// <summary>Coverage diagnostics summary (pack-side facts + optional runtime report).</summary>
    public bool HasTextureCoverage => Entry.TexturePack?.Coverage is not null;

    public bool ShowTextureCoverage { get; private set; }

    public string TextureCoverageToggleLabel => ShowTextureCoverage
        ? Loc.T("library.texture.coverage.hide")
        : Loc.T("library.texture.coverage.show");

    public string TextureCoverageLine => Entry.TexturePack?.Coverage is not { } coverage
        ? Loc.T("library.texture.coverage.none")
        : coverage.Runtime
            ? Loc.T("library.texture.coverage.lineRuntime",
                HealthLabel(coverage.Health),
                coverage.CoveragePercent.ToString("0.0", CultureInfo.InvariantCulture),
                coverage.Matched.ToString(CultureInfo.InvariantCulture),
                coverage.Lookups.ToString(CultureInfo.InvariantCulture),
                coverage.Pictures.ToString(CultureInfo.InvariantCulture))
            : Loc.T("library.texture.coverage.linePack",
                HealthLabel(coverage.Health),
                coverage.Pictures.ToString(CultureInfo.InvariantCulture));

    public IReadOnlyList<string> TextureCoverageDetailLines
    {
        get
        {
            if (Entry.TexturePack?.Coverage is not { } coverage)
            {
                return Array.Empty<string>();
            }
            var lines = new List<string>
            {
                Loc.T("library.texture.coverage.detailHealth", HealthLabel(coverage.Health)),
                Loc.T("library.texture.coverage.detailPictures",
                    coverage.Pictures.ToString(CultureInfo.InvariantCulture),
                    coverage.DuplicateFiles.ToString(CultureInfo.InvariantCulture),
                    coverage.FlippedPictures.ToString(CultureInfo.InvariantCulture)),
            };
            if (coverage.Runtime)
            {
                lines.Add(Loc.T("library.texture.coverage.detailRuntime",
                    coverage.Matched.ToString(CultureInfo.InvariantCulture),
                    coverage.Lookups.ToString(CultureInfo.InvariantCulture),
                    coverage.CoveragePercent.ToString("0.0", CultureInfo.InvariantCulture)));
                lines.Add(Loc.T("library.texture.coverage.detailMisses",
                    coverage.MissedShape.ToString(CultureInfo.InvariantCulture),
                    coverage.MissedFormat.ToString(CultureInfo.InvariantCulture),
                    coverage.MissedHdA4FontAtlas.ToString(CultureInfo.InvariantCulture),
                    coverage.MissedTooBig.ToString(CultureInfo.InvariantCulture),
                    coverage.MissedNoPicture.ToString(CultureInfo.InvariantCulture)));
                lines.Add(Loc.T("library.texture.coverage.detailUsage",
                    coverage.UsedPictures.ToString(CultureInfo.InvariantCulture),
                    coverage.RequestedPictures.ToString(CultureInfo.InvariantCulture),
                    coverage.SkippedHdA4FontAtlas.ToString(CultureInfo.InvariantCulture)));
            }
            if (coverage.OtherFormatFiles > 0 || coverage.OversizePictures > 0 || coverage.MissingMappedFiles > 0)
            {
                lines.Add(Loc.T("library.texture.coverage.detailPackIssues",
                    coverage.OtherFormatFiles.ToString(CultureInfo.InvariantCulture),
                    coverage.OversizePictures.ToString(CultureInfo.InvariantCulture),
                    coverage.MissingMappedFiles.ToString(CultureInfo.InvariantCulture)));
            }
            foreach (var issue in coverage.Issues)
            {
                lines.Add(Loc.T("library.texture.coverage.issue", issue));
            }
            return lines;
        }
    }

    /// <summary>True when a cheat file is stored for this card (menu Remove entry visibility).</summary>
    public bool HasCheats => _owner.GameHasCheats(this);

    public string CheatImportLabel => Loc.T("library.cheats.import");
    public string CheatRemoveLabel => Loc.T("library.cheats.remove");

    /// <summary>App-global pending skin / font imports (the menu is on every card).</summary>
    public bool HasPendingSkin => _owner.HasPendingSkin;
    public bool HasLocalFont => _owner.HasLocalFont;
    public string SkinImportLabel => Loc.T("library.assets.skin.import");
    public string SkinRemoveLabel => Loc.T("library.assets.skin.remove");
    public string FontImportLabel => Loc.T("library.assets.font.import");
    public string FontRemoveLabel => Loc.T("library.assets.font.remove");

    public RelayCommand ToggleTextureCoverageCommand { get; }

    private static string HealthLabel(string health) => health switch
    {
        ThreeDsTwoApple.Launcher.Core.Models.TexturePackCoverageHealth.Healthy => Loc.T("library.texture.coverage.healthy"),
        ThreeDsTwoApple.Launcher.Core.Models.TexturePackCoverageHealth.Warning => Loc.T("library.texture.coverage.warning"),
        _ => Loc.T("library.texture.coverage.error"),
    };

    public void ToggleTextureCoverage()
    {
        ShowTextureCoverage = !ShowTextureCoverage;
        OnPropertyChanged(nameof(ShowTextureCoverage));
        OnPropertyChanged(nameof(TextureCoverageToggleLabel));
    }

    /// <summary>One texture entry point: the handler lets the user pick a folder or a .zip.</summary>
    public string TextureImportLabel => Loc.T("library.texture.import");
    public string TextureRemoveLabel => Loc.T("library.texture.remove");
    public string TextureRepushLabel => Loc.T("library.texture.repush");

    public bool HasUpdate => Entry.Update is not null;

    /// <summary>
    /// Base title version, replaced by the updated version once an update is imported.
    /// Source: NCCH/TMD raw title version (rom inspect titleVersion / update inspect version),
    /// formatted by TitleVersionFormatter as vX.Y.Z. Hidden when neither value is known.
    /// </summary>
    public bool HasVersionInfo => Entry.Update is not null || Entry.TitleVersion is not null;

    public string VersionLine => Entry.Update is not null
        ? Loc.T("library.card.versionUpdate", TitleVersionFormatter.Format(Entry.Update.Version))
        : Entry.TitleVersion is { } baseVersion
            ? Loc.T("library.card.versionBase", TitleVersionFormatter.Format(baseVersion))
            : string.Empty;

    public string UpdateLine => Entry.Update is null
        ? Loc.T("library.update.none")
        : Loc.T("library.update.status", Entry.Update.UpdateTitleID, TitleVersionFormatter.Format(Entry.Update.Version), FormatBytes(Entry.Update.CiaBytes))
          + "\n" + (Entry.Update.AotBuiltAt is null
              ? Loc.T("library.update.aotPending")
              : Loc.T("library.update.aotBuilt", Entry.Update.AotPackSha256 is { Length: >= 12 } sha ? sha[..12] : "?"));

    public string UpdateImportLabel => Loc.T(LibrarySideDataPolicy.ImportLabelKey("update", HasUpdate));
    public string UpdateRemoveLabel => Loc.T("library.update.remove");
    public string UpdateBuildLabel => Loc.T("library.update.build");

    /// <summary>Optional decrypted DLC CIAs (data-only; pushed to Documents/Games/&lt;TID&gt;/dlc/).</summary>
    public bool HasDlc => Entry.Dlc.Count > 0;

    public bool HasMultipleDlc => Entry.Dlc.Count > 1;

    /// <summary>Positive-only DLC line: the number of imported DLC packages (hidden when 0).</summary>
    public string DlcLine => Entry.Dlc.Count == 0
        ? string.Empty
        : Loc.T("library.dlc.count", Entry.Dlc.Count.ToString(CultureInfo.InvariantCulture));

    public string DlcImportLabel => Loc.T(LibrarySideDataPolicy.ImportLabelKey("dlc", HasDlc));
    public string DlcRemoveLabel => Loc.T("library.dlc.remove");

    public AsyncRelayCommand RemoveCommand { get; }

    public RelayCommand ImportTextureCommand { get; }
    public RelayCommand ImportUpdateCommand { get; }
    public AsyncRelayCommand RemoveUpdateCommand { get; }
    public AsyncRelayCommand BuildUpdateCommand { get; }
    public RelayCommand ImportDlcCommand { get; }
    public RelayCommand ImportCheatsCommand { get; }
    public AsyncRelayCommand RemoveCheatsCommand { get; }
    public RelayCommand ImportSkinCommand { get; }
    public AsyncRelayCommand RemovePendingSkinCommand { get; }
    public RelayCommand ImportFontCommand { get; }
    public AsyncRelayCommand RemoveFontCommand { get; }
    public AsyncRelayCommand RemoveDlcCommand { get; }
    public AsyncRelayCommand RemoveTexturePackCommand { get; }
    public AsyncRelayCommand RepushTexturePackCommand { get; }

    /// <summary>Show/hide the coverage breakdown on the card (QA/support diagnostics).</summary>
    // ToggleTextureCoverageCommand is declared above with the coverage properties.

    /// <summary>"Build now": compile this game's GamePack ahead of a deploy (or reuse the cache).</summary>
    public AsyncRelayCommand BuildCommand { get; }

    /// <summary>"Export": open the export dialog (.32a build package or unsigned single-game IPA).</summary>
    public RelayCommand ExportCommand { get; }

    public string BuildNowLabel => Loc.T("library.buildNow");

    public string ExportLabel => Loc.T("library.export");

    /// <summary>Built/cache label or the exact rebuild reason (recorded buildCompatVersion + ROM fingerprint).</summary>
    public string BuildStatusText
    {
        get => _buildStatusText;
        private set => SetProperty(ref _buildStatusText, value);
    }

    /// <summary>true when the GamePack matches the current build recipe and the recorded ROM fingerprint.</summary>
    public bool IsBuildCurrent
    {
        get => _isBuildCurrent;
        private set => SetProperty(ref _isBuildCurrent, value);
    }

    public void Refresh()
    {
        State = Entry.Pack is null
            ? Entry.State
            : Entry.Pack.IsPlaceholder ? "preview" : "built";
        RefreshCover();
        RefreshBuildStatus();
        OnPropertyChanged(nameof(StateLabel));
        OnPropertyChanged(nameof(HasPack));
        OnPropertyChanged(nameof(PackLine));
        OnPropertyChanged(nameof(DisplayName));
        OnPropertyChanged(nameof(DisplayNameText));
        OnPropertyChanged(nameof(CoverImage));
        OnPropertyChanged(nameof(HasCover));
        OnPropertyChanged(nameof(Publisher));
        OnPropertyChanged(nameof(PublisherLine));
        OnPropertyChanged(nameof(HasPublisher));
        OnPropertyChanged(nameof(HasRealPack));
        OnPropertyChanged(nameof(IsPushed));
        OnPropertyChanged(nameof(TitleIdLine));
        OnPropertyChanged(nameof(RomLine));
        OnPropertyChanged(nameof(RemoveLabel));
        OnPropertyChanged(nameof(BuildNowLabel));
        OnPropertyChanged(nameof(ExportLabel));
        OnPropertyChanged(nameof(HasTexturePack));
        OnPropertyChanged(nameof(TextureImportLabel));
        OnPropertyChanged(nameof(ContextHint));
        OnPropertyChanged(nameof(HasUpdate));
        OnPropertyChanged(nameof(HasVersionInfo));
        OnPropertyChanged(nameof(VersionLine));
        OnPropertyChanged(nameof(UpdateLine));
        OnPropertyChanged(nameof(UpdateImportLabel));
        OnPropertyChanged(nameof(UpdateRemoveLabel));
        OnPropertyChanged(nameof(UpdateBuildLabel));
        OnPropertyChanged(nameof(HasCheats));
        OnPropertyChanged(nameof(CheatImportLabel));
        OnPropertyChanged(nameof(CheatRemoveLabel));
        OnPropertyChanged(nameof(HasPendingSkin));
        OnPropertyChanged(nameof(HasLocalFont));
        OnPropertyChanged(nameof(SkinImportLabel));
        OnPropertyChanged(nameof(SkinRemoveLabel));
        OnPropertyChanged(nameof(FontImportLabel));
        OnPropertyChanged(nameof(FontRemoveLabel));
        OnPropertyChanged(nameof(HasDlc));
        OnPropertyChanged(nameof(HasMultipleDlc));
        OnPropertyChanged(nameof(DlcLine));
        OnPropertyChanged(nameof(DlcImportLabel));
        OnPropertyChanged(nameof(DlcRemoveLabel));
        OnPropertyChanged(nameof(CanRepushTextures));
        OnPropertyChanged(nameof(TexturePackLine));
        OnPropertyChanged(nameof(HasTextureCoverage));
        OnPropertyChanged(nameof(TextureCoverageLine));
        OnPropertyChanged(nameof(TextureCoverageDetailLines));
        OnPropertyChanged(nameof(TextureCoverageToggleLabel));
        OnPropertyChanged(nameof(ShowTextureCoverage));
        OnPropertyChanged(nameof(TextureRemoveLabel));
        OnPropertyChanged(nameof(TextureRepushLabel));
    }

    public void RaiseCommandStates()
    {
        RemoveCommand.RaiseCanExecuteChanged();
        BuildCommand.RaiseCanExecuteChanged();
        ExportCommand.RaiseCanExecuteChanged();
        ImportTextureCommand.RaiseCanExecuteChanged();
        ImportUpdateCommand.RaiseCanExecuteChanged();
        RemoveTexturePackCommand.RaiseCanExecuteChanged();
        RepushTexturePackCommand.RaiseCanExecuteChanged();
        ToggleTextureCoverageCommand.RaiseCanExecuteChanged();
        RemoveUpdateCommand.RaiseCanExecuteChanged();
        BuildUpdateCommand.RaiseCanExecuteChanged();
        ImportDlcCommand.RaiseCanExecuteChanged();
        RemoveDlcCommand.RaiseCanExecuteChanged();
        ImportCheatsCommand.RaiseCanExecuteChanged();
        RemoveCheatsCommand.RaiseCanExecuteChanged();
        ImportSkinCommand.RaiseCanExecuteChanged();
        RemovePendingSkinCommand.RaiseCanExecuteChanged();
        ImportFontCommand.RaiseCanExecuteChanged();
        RemoveFontCommand.RaiseCanExecuteChanged();
    }

    /// <summary>Recompute the cache label; cheap (size/mtime only, never reads the ROM).</summary>
    private void RefreshBuildStatus()
    {
        var status = _owner.DescribeBuild(Entry);
        BuildStatusText = status.Text;
        IsBuildCurrent = status.Current;
    }

    /// <summary>Load the ROM icon once per package path; a broken/missing PNG keeps the placeholder.</summary>
    private void RefreshCover()
    {
        var path = GameNames.ResolveCoverPath(Entry.PackageDir, Entry.CoverPath);
        if (string.Equals(path, _coverSourcePath, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }
        _coverSourcePath = path;
        _cover?.Dispose();
        _cover = null;
        if (path is null)
        {
            return;
        }
        try
        {
            _cover = new Avalonia.Media.Imaging.Bitmap(path);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            _cover = null;
        }
    }

    private static string FormatBytes(long bytes) => bytes switch
    {
        >= 1L << 30 => $"{bytes / (double)(1L << 30):0.00} GiB",
        >= 1L << 20 => $"{bytes / (double)(1L << 20):0.0} MiB",
        _ => $"{bytes} B",
    };
}

/// <summary>One checkbox row on the Deploy page (select one or many games).</summary>
public sealed class DeployRow : ObservableObject
{
    private readonly MainViewModel _owner;
    private bool _isSelected;

    public DeployRow(MainViewModel owner, LibraryEntry entry, bool selected)
    {
        _owner = owner;
        Entry = entry;
        _isSelected = selected;
    }

    public LibraryEntry Entry { get; }

    public string TitleID => Entry.TitleID;

    public string DisplayName => GameNames.Resolve(Entry.DisplayNames, Entry.DisplayName, Loc.CurrentTag);

    public bool HasRealPack => Entry.Pack is { IsPlaceholder: false }
                               && !string.IsNullOrWhiteSpace(Entry.PackPath)
                               && File.Exists(Entry.PackPath);

    public string StateLabel => Entry.PushedAt is not null
        ? Loc.T("library.card.state.pushed")
        : HasRealPack ? Loc.T("library.card.state.built") : Loc.T("library.card.state.imported");

    public string DetailLine => HasRealPack
        ? Loc.T("library.card.pack.built", FormatBytes(Entry.Pack?.Bytes ?? 0))
        : Loc.T("library.card.notBuilt");

    public bool IsSelected
    {
        get => _isSelected;
        set
        {
            if (SetProperty(ref _isSelected, value))
            {
                _owner.OnDeploySelectionChanged();
            }
        }
    }

    public void Refresh()
    {
        OnPropertyChanged(nameof(DisplayName));
        OnPropertyChanged(nameof(StateLabel));
        OnPropertyChanged(nameof(DetailLine));
        OnPropertyChanged(nameof(HasRealPack));
    }

    private static string FormatBytes(long bytes) => bytes switch
    {
        >= 1L << 30 => $"{bytes / (double)(1L << 30):0.00} GiB",
        >= 1L << 20 => $"{bytes / (double)(1L << 20):0.0} MiB",
        _ => $"{bytes} B",
    };
}

/// <summary>One visible Deploy step with its status and last detail line.</summary>
public sealed class DeployStepRow : ObservableObject
{
    private string _label;
    private string _detail = string.Empty;
    private DeployStepStatus _status = DeployStepStatus.Pending;

    public DeployStepRow(DeployStepKind kind, string label)
    {
        Kind = kind;
        _label = label;
    }

    public DeployStepKind Kind { get; }

    public string Label { get => _label; set => SetProperty(ref _label, value); }

    public DeployStepStatus Status => _status;

    public string Detail => _detail;

    public string StatusLabel => _status switch
    {
        DeployStepStatus.Running => Loc.T("deploy.step.running"),
        DeployStepStatus.Succeeded => Loc.T("deploy.step.succeeded"),
        DeployStepStatus.Failed => Loc.T("deploy.step.failed"),
        DeployStepStatus.Cancelled => Loc.T("deploy.step.cancelled"),
        DeployStepStatus.Skipped => Loc.T("deploy.step.skipped"),
        _ => Loc.T("deploy.step.pending"),
    };

    public bool IsFailed => _status == DeployStepStatus.Failed;

    public bool IsSucceeded => _status == DeployStepStatus.Succeeded;

    public bool IsRunning => _status == DeployStepStatus.Running;

    public void Update(DeployStepStatus status, string? detail)
    {
        _status = status;
        if (!string.IsNullOrWhiteSpace(detail))
        {
            _detail = detail!;
        }
        OnPropertyChanged(nameof(Status));
        OnPropertyChanged(nameof(StatusLabel));
        OnPropertyChanged(nameof(Detail));
        OnPropertyChanged(nameof(IsFailed));
        OnPropertyChanged(nameof(IsSucceeded));
        OnPropertyChanged(nameof(IsRunning));
    }

    public void RefreshLabels() => OnPropertyChanged(nameof(StatusLabel));
}

/// <summary>
/// One row of the Deploy prerequisites panel: a status light (green = ready, red = not
/// yet), a short label, the probe detail and — when red — one actionable hint.
/// </summary>
public sealed class DeployPrerequisiteRow : ObservableObject
{
    private DeployPrerequisite _prerequisite;
    private string _line = string.Empty;
    private string _hint = string.Empty;
    private string _note = string.Empty;

    public DeployPrerequisiteRow(DeployPrerequisite prerequisite, LocalizedText text)
    {
        _prerequisite = prerequisite;
        Kind = prerequisite.Kind;
        Apply(text);
    }

    public DeployPrerequisiteKind Kind { get; }

    public bool IsReady => _prerequisite.Ready;

    /// <summary>Label + probe detail on one line (detail is omitted while the row is red).</summary>
    public string Line => _line;

    /// <summary>One short action shown below a red row.</summary>
    public string Hint => _hint;

    public bool ShowRedHint => !IsReady;

    /// <summary>Apple-ID note under the green signing row (the login cannot be probed).</summary>
    public string Note => _note;

    public bool ShowNote => IsReady && Kind == DeployPrerequisiteKind.SigningTools;

    public void RefreshLabels(LocalizedText text) => Apply(text);

    private void Apply(LocalizedText text)
    {
        var label = text.DeployPrereqLabel(Kind);
        _line = IsReady && !string.IsNullOrWhiteSpace(_prerequisite.Detail)
            ? label + " · " + _prerequisite.Detail
            : label;
        _hint = text.DeployPrereqHint(Kind, IsReady ? string.Empty : _prerequisite.Detail);
        _note = Kind == DeployPrerequisiteKind.SigningTools ? text.DeployPrereqSigningNote : string.Empty;
        OnPropertyChanged(nameof(IsReady));
        OnPropertyChanged(nameof(Line));
        OnPropertyChanged(nameof(Hint));
        OnPropertyChanged(nameof(ShowRedHint));
        OnPropertyChanged(nameof(Note));
        OnPropertyChanged(nameof(ShowNote));
    }
}

/// <summary>One row of the readiness panel (auto self-check result).</summary>
public sealed class ToolRow : ObservableObject
{
    public ToolRow(string name, string state, string message)
    {
        Name = name;
        State = state;
        Message = message;
    }

    public string Name { get; }

    public string State { get; }

    public string Message { get; }

    public bool Ready => State == "ready";

    public string StateLabel => State switch
    {
        "ready" => Loc.T("tool.state.ready"),
        "missing" => Loc.T("tool.state.missing"),
        "failed" => Loc.T("tool.state.failed"),
        _ => State,
    };

    public void RefreshLabels() => OnPropertyChanged(nameof(StateLabel));
}

/// <summary>
/// v2 view model: exactly two top-level sections (Library, Deploy) plus a minimal
/// Settings overlay. Library imports/lists/removes games and can pre-build a GamePack
/// ("Build now"/"Build all") ahead of a deploy, reusing the cache when the recorded
/// buildCompatVersion + ROM SHA-256 still match; Deploy selects one or many and runs one
/// chained action (compile -> compose -> sign/install -> push -> verify).
/// Build mode / tool paths / bundle id / UDID controls are gone: tools are auto-detected.
/// </summary>
public sealed partial class MainViewModel : ObservableObject
{
    private readonly LauncherServices _services;
    private DeviceInfo? _device;
    private ShellManifest? _shell;
    private bool _isBusy;
    private bool _importRunning;
    private bool _showSettings;
    private bool _showDiagnostics;
    private bool _showDeployLog;
    private string _section = "library";
    private string _statusText = string.Empty;
    private string _deviceStatus = string.Empty;
    private string _shellStatus = string.Empty;
    private string _installedStatus = string.Empty;
    private Task? _prerequisiteRefresh;
    private string _plumesignAccountStatus = string.Empty;
    private bool _plumesignAccountSignedIn;

    private string _readinessState = "checking";
    private string _readinessDetail = string.Empty;
    private string _deployState = "idle";
    private string _deployMessage = string.Empty;
    private string _deployStepName = string.Empty;
    private string _deployErrorTitle = string.Empty;
    private string _deployErrorDetail = string.Empty;
    private string _deployErrorFix = string.Empty;
    private CancellationTokenSource? _deployCancellation;
    private TaskCompletionSource? _deployCompletion;
    private double _progressValue;
    private LocalizedText _localized = new();
    private LanguageChoice? _selectedLanguage;
    private UiLanguagePreference _languagePreference = UiLanguagePreference.System;
    private readonly HardwareProfile _hardware = HardwareProbe.Current;
    private BuildCompatibility? _buildCompatibility;
    private bool _libraryBuildRunning;
    private string _deviceAppStatus = string.Empty;
    private string _deviceGamesStatus = string.Empty;
    private string _deployPlanStatus = string.Empty;
    private string _deviceOrphanStatus = string.Empty;
    private bool _hasOrphanedGamesBlock;
    private string _buildPackageStatus = string.Empty;
    private bool _hasBuildPackageStatus;
    private bool _isBuildPackageWarning;
    private string? _pendingImportReplacePath;
    private string _orphanedGamesWarning = string.Empty;
    private GameRow? _exportRow;
    private bool _exportDialogVisible;
    private bool _exportFormatIpa;
    private string _exportDestination = string.Empty;
    private bool _carryBuildPackagePayload;
    private BuildPackagePayloadEstimate? _buildPackagePayloadEstimate;
    private bool _carryIpaPayload;
    private string? _pendingLargeIpaTitleId;
    private string? _pendingLargeIpaSavePath;
    private string _refreshSigningStatus = string.Empty;
    private readonly List<AotOptLevelOption> _aotOptLevelOptions = new();

    public MainViewModel() : this(LauncherServices.Create())
    {
    }

    public MainViewModel(LauncherServices services)
    {
        _services = services;
        InitializeUpdates();
        _languagePreference = LanguageCatalog.ParsePreference(_services.Workspace.State.Language);
        Loc.ApplyPreference(_languagePreference, CultureInfo.CurrentUICulture.Name);
        RefreshAotOptLevelOptions();
        StatusText = Loc.T("status.ready");
        DeviceStatus = Loc.T("deploy.deviceNone");
        ShowLibraryCommand = new RelayCommand(ShowLibrary);
        ShowDeployCommand = new RelayCommand(ShowDeploy);
        OpenSettingsCommand = new RelayCommand(OpenSettings);
        CloseSettingsCommand = new RelayCommand(CloseSettings);
        DeployCommand = new AsyncRelayCommand(() => RunDeployAsync(), () => CanDeploy);
        ConfirmOrphanedDeployCommand = new AsyncRelayCommand(() => RunDeployAsync(acceptOrphaned: true), () => CanConfirmOrphanedDeploy);
        StopDeployCommand = new RelayCommand(StopDeploy, () => CanStopDeploy);
        BuildAllCommand = new AsyncRelayCommand(() => BuildAllGamesAsync(), () => !IsBusy && Games.Count > 0);
        SelectAllCommand = new RelayCommand(() => SetAllSelected(true));
        SelectNoneCommand = new RelayCommand(() => SetAllSelected(false));
        RefreshDevicesCommand = new AsyncRelayCommand(() => RefreshDevicesAsync(), () => !IsBusy);
        RefreshPrerequisitesCommand = new AsyncRelayCommand(() => RefreshDeployPrerequisitesAsync(), () => !IsBusy);
        RefreshStatusCommand = new AsyncRelayCommand(() => RefreshStatusAsync(), () => !IsBusy);
        RefreshReadinessCommand = new AsyncRelayCommand(() => RefreshStatusAsync(), () => !IsBusy);
        PlumesignLoginCommand = new RelayCommand(OpenPlumesignLogin, () => !IsBusy && IsLinuxPlatform);
        RefreshPlumesignAccountCommand = new AsyncRelayCommand(RefreshPlumesignAccountAsync, () => !IsBusy && IsLinuxPlatform);
        OpenImpactorCommand = new RelayCommand(OpenImpactor, () => !IsBusy);
        OpenWorkspaceCommand = new RelayCommand(OpenWorkspace);
        ExportLogCommand = new RelayCommand(() => ExportLogRequested?.Invoke());
        ToggleDiagnosticsCommand = new RelayCommand(ToggleDiagnostics);
        ToggleDeployLogCommand = new RelayCommand(ToggleDeployLog);
        ConfirmImportReplaceCommand = new AsyncRelayCommand(ConfirmImportReplaceAsync, () => CanConfirmImportReplace);
        ConfirmLargeIpaExportCommand = new AsyncRelayCommand(ConfirmLargeIpaExportAsync, () => CanConfirmLargeIpaExport);
        ResetAdvancedBuildCommand = new RelayCommand(() => UpdateBuildOptions(AdvancedBuildOptions.Default), () => !IsBusy);
        BrowseExportDestinationCommand = new RelayCommand(
            () => BrowseExportDestinationRequested?.Invoke(_exportFormatIpa),
            () => IsExportDialogVisible && !IsBusy);
        ConfirmExportCommand = new AsyncRelayCommand(ConfirmExportAsync, () => CanConfirmExport);
        CancelExportCommand = new RelayCommand(CancelExportDialog, () => IsExportDialogVisible && !IsBusy);
        RefreshSigningCommand = new AsyncRelayCommand(RefreshSigningAsync, () => CanRefreshSigning);
        RebuildLanguageOptions();
        RebuildDeploySteps();
        Log($"workspace: {_services.Workspace.Root} ({_services.Workspace.RootReason})");
        if (_services.Workspace.Migration is { Attempted: true } migration)
        {
            Log(migration.Migrated
                ? $"workspace migrated from {PortableLayout.LegacyWorkspaceRoot()} ({migration.FilesCopied} file(s) copied; the old folder is kept)"
                : "workspace migration warning: " + (migration.Warning ?? "state.json could not be copied"));
        }
        Log($"distribution: {DistributionRoot} ({DistributionLayout.Prepare().Reason ?? "resolved"})");
        Log("hardware: " + _hardware.Describe());
        Log("3ds2apple launcher v2 started. Add your own decrypted .3ds/.cci/.cia in Library, then deploy it in one click.");
    }

    public ObservableCollection<GameRow> Games { get; } = new();

    public ObservableCollection<DeployRow> DeployGames { get; } = new();

    public ObservableCollection<DeployStepRow> DeploySteps { get; } = new();

    /// <summary>Five green/red prerequisites shown at the top of the Deploy page.</summary>
    public ObservableCollection<DeployPrerequisiteRow> DeployPrerequisites { get; } = new();

    public ObservableCollection<LanguageChoice> LanguageOptions { get; } = new();

    public ObservableCollection<ToolRow> Tools { get; } = new();

    public ObservableCollection<string> LogLines { get; } = new();

    /// <summary>Raised by the settings "Export log" button; the view shows a save picker.</summary>
    public event Action? ExportLogRequested;

    /// <summary>Raised by the export dialog "Choose" button; true = IPA save file, false = .32a folder.</summary>
    public event Action<bool>? BrowseExportDestinationRequested;

    /// <summary>Raised by a Library texture-pack import button; the view opens the matching picker.</summary>
    public event Action<GameRow>? TexturePackImportRequested;

    /// <summary>Raised by a Library update-CIA import button; the view opens the file picker.</summary>
    public event Action<GameRow>? UpdateImportRequested;

    /// <summary>Raised by a Library DLC-CIA import button; the view opens the file picker.</summary>
    public event Action<GameRow>? DlcImportRequested;

    /// <summary>Library "Import cheats…": ask the view for a .txt file for one game.</summary>
    public event Action<GameRow>? CheatImportRequested;

    /// <summary>Confirm before a deploy replaces Documents/Cheats/&lt;TITLEID&gt;.txt on the device.</summary>
    public event Func<int, Task<bool>>? CheatPushConfirmationRequested;

    /// <summary>Library "Import skin…": ask the view for a .manicskin/.deltaskin file.</summary>
    public event Action? SkinImportRequested;

    /// <summary>Library "Import font…": ask the view for the console's shared_font.bin.</summary>
    public event Action? FontImportRequested;

    /// <summary>Confirm before a deploy pushes the pending skin inbox / overwrites the device font.</summary>
    public event Func<int, bool, Task<bool>>? LauncherAssetsPushConfirmationRequested;

    public RelayCommand ShowLibraryCommand { get; }
    public RelayCommand ShowDeployCommand { get; }
    public RelayCommand OpenSettingsCommand { get; }
    public RelayCommand CloseSettingsCommand { get; }
    public AsyncRelayCommand DeployCommand { get; }
    public AsyncRelayCommand ConfirmOrphanedDeployCommand { get; }
    public RelayCommand StopDeployCommand { get; }
    public AsyncRelayCommand BuildAllCommand { get; }
    public RelayCommand SelectAllCommand { get; }
    public RelayCommand SelectNoneCommand { get; }
    public AsyncRelayCommand RefreshDevicesCommand { get; }
    public AsyncRelayCommand RefreshPrerequisitesCommand { get; }
    public AsyncRelayCommand RefreshStatusCommand { get; }
    public AsyncRelayCommand RefreshReadinessCommand { get; }
    public RelayCommand OpenImpactorCommand { get; }
    public RelayCommand PlumesignLoginCommand { get; }
    public AsyncRelayCommand RefreshPlumesignAccountCommand { get; }
    public RelayCommand OpenWorkspaceCommand { get; }
    public RelayCommand ExportLogCommand { get; }
    public RelayCommand ToggleDiagnosticsCommand { get; }
    public RelayCommand ToggleDeployLogCommand { get; }
    public AsyncRelayCommand ConfirmImportReplaceCommand { get; }
    public RelayCommand ResetAdvancedBuildCommand { get; }
    public RelayCommand BrowseExportDestinationCommand { get; }
    public AsyncRelayCommand ConfirmExportCommand { get; }
    public AsyncRelayCommand ConfirmLargeIpaExportCommand { get; }
    public RelayCommand CancelExportCommand { get; }
    public AsyncRelayCommand RefreshSigningCommand { get; }

    /// <summary>Localized UI strings; replaced whenever the language changes.</summary>
    public LocalizedText L { get => _localized; private set => SetProperty(ref _localized, value); }

    public string WindowTitle => L.AppTitle + " · " + LauncherInfo.Version;

    // --- view state --------------------------------------------------------

    public bool IsLibrarySection => !_showSettings && _section == "library";

    public bool IsDeploySection => !_showSettings && _section == "deploy";

    public bool ShowSettings => _showSettings;

    public bool ShowDiagnostics => _showDiagnostics;

    public string DiagnosticsToggleLabel => _showDiagnostics ? L.SettingsLogsHide : L.SettingsLogsShow;

    public bool ShowDeployLog => _showDeployLog;

    public string DeployLogToggleLabel => _showDeployLog ? L.DeployLogHide : L.DeployLogShow;

    public bool IsBusy
    {
        get => _isBusy;
        private set
        {
            if (SetProperty(ref _isBusy, value))
            {
                OnPropertyChanged(nameof(IsNotBusy));
                OnPropertyChanged(nameof(CanDeploy));
                OnPropertyChanged(nameof(CanConfirmExport));
                RaiseCommandStates();
            }
        }
    }

    public bool IsNotBusy => !IsBusy;

    public string StatusText { get => _statusText; private set => SetProperty(ref _statusText, value); }

    public double ProgressValue { get => _progressValue; private set => SetProperty(ref _progressValue, value); }

    public bool IsImportRunning { get => _importRunning; private set => SetProperty(ref _importRunning, value); }

    public string WorkspaceRoot => _services.Workspace.Root;

    public string DistributionRoot => _services.Locator.DistributionRoot;

    public string DistributionLine => Loc.T("settings.distribution", DistributionRoot);

    /// <summary>Settings/Diagnostics: where games and state live, and why that root was chosen.</summary>
    public string WorkspaceInfoLine => Loc.T("settings.workspaceInfo", WorkspaceRoot, WorkspaceReasonText);

    /// <summary>Settings/Diagnostics: where the bundled tools were extracted, and why.</summary>
    public string DistributionInfoLine => Loc.T("settings.distributionInfo", DistributionRoot, DistributionReasonText);

    public string WorkspaceReasonText => _services.Workspace.RootKind switch
    {
        DataRootKind.Portable => Loc.T("layout.portable"),
        DataRootKind.LocalAppData => Loc.T("layout.localAppData"),
        DataRootKind.Explicit => Loc.T("layout.explicit"),
        _ => Loc.T("layout.temp"),
    };

    public string DistributionReasonText
    {
        get
        {
            try
            {
                var prepared = DistributionLayout.Prepare();
                if (string.Equals(prepared.Root, DistributionRoot, StringComparison.OrdinalIgnoreCase))
                {
                    return prepared.Portable ? Loc.T("layout.portable") : Loc.T("layout.localAppData");
                }
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                // never break the settings page because a probe failed
            }
            return Loc.T("layout.explicit");
        }
    }

    /// <summary>Compact Deploy line: cores, RAM and the compiler's automatic parallelism (no jobs setting).</summary>
    public string HardwareLine => Loc.T("deploy.hardware", _hardware.LogicalCores, _hardware.PhysicalCores, _hardware.TotalMemoryGb, _hardware.AvailableMemoryGb);

    public string HardwareDiagnostics => _hardware.Describe();

    public string CurrentLogPath => _services.Workspace.CurrentLogPath;

    // --- library -----------------------------------------------------------

    public bool HasGames => Games.Count > 0;

    public bool IsLibraryEmpty => Games.Count == 0;

    // --- Library -> single "Export" dialog (.32a build package or unsigned IPA) ---

    /// <summary>True while the export dialog overlay is open.</summary>
    public bool IsExportDialogVisible => _exportDialogVisible;

    /// <summary>Radio: .32a build package (default).</summary>
    public bool IsExportFormatBuildPackage
    {
        get => !_exportFormatIpa;
        set
        {
            if (value)
            {
                SetExportFormat(ipa: false);
            }
        }
    }

    /// <summary>Radio: unsigned single-game IPA with the user's game data embedded.</summary>
    public bool IsExportFormatIpa
    {
        get => _exportFormatIpa;
        set
        {
            if (value)
            {
                SetExportFormat(ipa: true);
            }
        }
    }

    /// <summary>Selected destination: a folder for .32a exports, a save-file path for the IPA.</summary>
    public string ExportDestination
    {
        get => _exportDestination;
        set
        {
            if (SetProperty(ref _exportDestination, value))
            {
                OnPropertyChanged(nameof(CanConfirmExport));
            }
        }
    }

    public string ExportDialogTitle => _exportRow is { } row
        ? Loc.T("library.export.title", row.DisplayName)
        : Loc.T("library.export");

    public bool IsExportDestinationFolder => !_exportFormatIpa;

    public string ExportDestinationLabel => Loc.T(_exportFormatIpa
        ? "library.export.destinationIpa"
        : "library.export.destinationBuildPackage");

    public string ExportWarnings => Loc.T(_exportFormatIpa
        ? "library.export.warningsIpa"
        : "library.export.warningsBuildPackage");

    /// <summary>Checkbox label: carry the game's update/DLC data inside the .32a.</summary>
    public string ExportCarryPayloadLabel => Loc.T("library.export.carryPayload");

    /// <summary>
    /// Whether the .32a export should carry the decrypted update/DLC data. Defaults
    /// to checked when the game has payload data the .32a can carry; the check only
    /// has an effect for the "Finished build package" format.
    /// </summary>
    public bool CarryBuildPackagePayload
    {
        get => _carryBuildPackagePayload;
        set
        {
            if (SetProperty(ref _carryBuildPackagePayload, value))
            {
                OnPropertyChanged(nameof(ExportPayloadSummary));
            }
        }
    }

    /// <summary>True when this game has update/DLC data a schema-v2 .32a could carry.</summary>
    public bool CanCarryBuildPackagePayload => _buildPackagePayloadEstimate?.HasPayload == true;

    /// <summary>
    /// One-line payload/size preview under the export dialog's checkbox. The size is
    /// an estimate (GamePack + game data + update + DLC, entries are already
    /// compressed); the .32a container is ZIP32 and cannot exceed 4 GiB.
    /// </summary>
    public string ExportPayloadSummary
    {
        get
        {
            if (_exportFormatIpa)
            {
                return string.Empty;
            }
            var estimate = _buildPackagePayloadEstimate;
            if (estimate is null || !estimate.HasPayload)
            {
                return Loc.T(estimate is { UpdateImported: true }
                    ? "library.export.payloadUpdateNotBuilt"
                    : "library.export.payloadNone");
            }
            if (!_carryBuildPackagePayload)
            {
                return Loc.T("library.export.payloadNotCarried");
            }
            var packBytes = _exportRow?.Entry.Pack?.Bytes ?? 0;
            var romBytes = _exportRow?.Entry.Build?.RomBytes ?? 0;
            var totalBytes = packBytes + romBytes + estimate.PayloadBytes;
            if (estimate.UpdateImported && !estimate.UpdateEligible)
            {
                // The update is imported but the current GamePack was built from the
                // base game; only the (independent, data-only) DLC can be carried.
                return Loc.T("library.export.payloadDlcOnly",
                    estimate.DlcCount,
                    FormatBytes(estimate.DlcBytes),
                    FormatBytes(totalBytes));
            }
            return Loc.T("library.export.payloadEstimate",
                FormatBytes(totalBytes),
                FormatBytes(packBytes),
                FormatBytes(romBytes),
                FormatBytes(estimate.UpdateBytes),
                FormatBytes(estimate.DlcBytes));
        }
    }

    /// <summary>Checkbox label: carry the game's update/DLC data inside the single-game IPA.</summary>
    public string IpaCarryPayloadLabel => Loc.T("library.export.carryIpaPayload");

    /// <summary>
    /// Whether the single-game IPA should embed the game's decrypted update/DLC
    /// data. Only an update the current GamePack was built from is eligible; DLC
    /// is data-only and independent. Defaults to checked when payload exists.
    /// </summary>
    public bool CarryIpaPayload
    {
        get => _carryIpaPayload;
        set
        {
            if (SetProperty(ref _carryIpaPayload, value))
            {
                OnPropertyChanged(nameof(IpaPayloadSummary));
            }
        }
    }

    /// <summary>True when the game has update/DLC data the IPA could embed.</summary>
    public bool CanCarryIpaPayload =>
        IsExportFormatIpa && BuildPackageService.EstimatePayload(_exportRow?.Entry).HasPayload;

    /// <summary>One-line payload/size preview for the single-game IPA format.</summary>
    public string IpaPayloadSummary
    {
        get
        {
            if (!IsExportFormatIpa || _exportRow is not { } row)
            {
                return string.Empty;
            }
            var estimate = BuildPackageService.EstimatePayload(row.Entry);
            if (!estimate.HasPayload)
            {
                return Loc.T(estimate.UpdateImported
                    ? "library.export.ipaPayloadNotBuilt"
                    : "library.export.ipaPayloadNone");
            }
            if (!_carryIpaPayload)
            {
                return Loc.T("library.export.ipaPayloadNotCarried");
            }
            var packBytes = row.Entry.Pack?.Bytes ?? 0;
            var romBytes = row.Entry.Build?.RomBytes ?? 0;
            var totalBytes = SingleGameIpaExporter.EstimateIpaBytes(0, packBytes, romBytes, estimate.PayloadBytes);
            return Loc.T("library.export.ipaPayloadEstimate",
                FormatBytes(totalBytes),
                FormatBytes(packBytes),
                FormatBytes(romBytes),
                FormatBytes(estimate.PayloadBytes));
        }
    }

    /// <summary>True while a large-IPA export waits for the user's explicit confirmation.</summary>
    public bool CanConfirmLargeIpaExport => _pendingLargeIpaTitleId is not null && !IsBusy;

    /// <summary>Label of the library header confirm button for a >4 GiB IPA.</summary>
    public string ConfirmLargeIpaLabel => Loc.T("library.export.confirmLargeIpa");

    public bool CanConfirmExport => _exportDialogVisible && !IsBusy && !string.IsNullOrWhiteSpace(_exportDestination);

    /// <summary>Library card "Export": open the format/location dialog for one built game.</summary>
    public void OpenExportDialog(GameRow row)
    {
        if (IsBusy || !row.HasRealPack)
        {
            return;
        }
        _exportRow = row;
        _exportFormatIpa = false;
        _exportDestination = DefaultBuildPackageDestination();
        _buildPackagePayloadEstimate = BuildPackageService.EstimatePayload(row.Entry);
        _carryBuildPackagePayload = _buildPackagePayloadEstimate.HasPayload;
        _carryIpaPayload = _buildPackagePayloadEstimate.HasPayload;
        _pendingLargeIpaTitleId = null;
        _pendingLargeIpaSavePath = null;
        _exportDialogVisible = true;
        RaiseExportDialogProperties();
    }

    /// <summary>Close the export dialog without exporting.</summary>
    public void CancelExportDialog()
    {
        if (IsBusy)
        {
            return;
        }
        _exportRow = null;
        _exportDialogVisible = false;
        RaiseExportDialogProperties();
    }

    private void SetExportFormat(bool ipa)
    {
        if (_exportFormatIpa == ipa)
        {
            return;
        }
        _exportFormatIpa = ipa;
        if (_exportRow is { } row)
        {
            _exportDestination = ipa ? DefaultIpaDestination(row) : DefaultBuildPackageDestination();
        }
        OnPropertyChanged(nameof(CanCarryIpaPayload));
        OnPropertyChanged(nameof(IpaPayloadSummary));
        RaiseExportDialogProperties();
    }

    private string DefaultBuildPackageDestination() =>
        ExportPaths.DefaultBuildPackageFolder(_services.Workspace.Root);

    private string DefaultIpaDestination(GameRow row) =>
        ExportPaths.DefaultIpaPath(_services.Workspace.Root, row.Entry.DisplayName, row.TitleID);

    private void RaiseExportDialogProperties()
    {
        OnPropertyChanged(nameof(IsExportDialogVisible));
        OnPropertyChanged(nameof(IsExportFormatIpa));
        OnPropertyChanged(nameof(IsExportFormatBuildPackage));
        OnPropertyChanged(nameof(ExportDestination));
        OnPropertyChanged(nameof(ExportDestinationLabel));
        OnPropertyChanged(nameof(IsExportDestinationFolder));
        OnPropertyChanged(nameof(ExportDialogTitle));
        OnPropertyChanged(nameof(ExportWarnings));
        OnPropertyChanged(nameof(ExportCarryPayloadLabel));
        OnPropertyChanged(nameof(CanCarryBuildPackagePayload));
        OnPropertyChanged(nameof(CarryBuildPackagePayload));
        OnPropertyChanged(nameof(ExportPayloadSummary));
        OnPropertyChanged(nameof(IpaCarryPayloadLabel));
        OnPropertyChanged(nameof(CanCarryIpaPayload));
        OnPropertyChanged(nameof(CarryIpaPayload));
        OnPropertyChanged(nameof(IpaPayloadSummary));
        OnPropertyChanged(nameof(CanConfirmLargeIpaExport));
        OnPropertyChanged(nameof(ConfirmLargeIpaLabel));
        OnPropertyChanged(nameof(CanConfirmExport));
        RaiseCommandStates();
    }

    private async Task ConfirmExportAsync()
    {
        if (IsBusy || _exportRow is not { } row)
        {
            return;
        }
        var destination = _exportDestination.Trim();
        if (destination.Length == 0)
        {
            return;
        }
        var ipa = _exportFormatIpa;
        _exportRow = null;
        _exportDialogVisible = false;
        RaiseExportDialogProperties();
        if (ipa)
        {
            var path = destination.EndsWith(".ipa", StringComparison.OrdinalIgnoreCase)
                ? destination
                : destination + ".ipa";
            await ExportIpaAsync(row, path).ConfigureAwait(true);
        }
        else
        {
            await ExportBuildPackageAsync(row, destination).ConfigureAwait(true);
        }
    }

    // --- Settings -> Advanced build settings (AOT codegen options, applied to the next build) ---

    public IReadOnlyList<AotOptLevelOption> AotOptLevelOptions => _aotOptLevelOptions;

    /// <summary>Labels only (same order as <see cref="AdvancedBuildOptions.OptLevels"/>); used by UI smoke checks.</summary>
    public IReadOnlyList<string> AotOptLevelOptionLabels => _aotOptLevelOptions.Select(option => option.Label).ToList();

    /// <summary>The ComboBox selection is an option object; its <see cref="AotOptLevelOption.Value"/> is the build value.</summary>
    public AotOptLevelOption? SelectedAotOptLevelOption
    {
        get => _aotOptLevelOptions.FirstOrDefault(option => string.Equals(option.Value, SelectedAotOptLevel, StringComparison.Ordinal))
               ?? _aotOptLevelOptions.FirstOrDefault(option => option.Value == "O2");
        set
        {
            if (value is not null)
            {
                SelectedAotOptLevel = value.Value;
            }
        }
    }

    /// <summary>
    /// Rebuild/refill the option labels after a language switch. The option objects stay stable
    /// so the ComboBox does not lose its selection (same rule as the language picker).
    /// </summary>
    private void RefreshAotOptLevelOptions()
    {
        if (_aotOptLevelOptions.Count == 0)
        {
            foreach (var level in AdvancedBuildOptions.OptLevels)
            {
                _aotOptLevelOptions.Add(new AotOptLevelOption(level, Loc.T("settings.advanced.optLevel." + level)));
            }
            return;
        }
        foreach (var option in _aotOptLevelOptions)
        {
            option.Label = Loc.T("settings.advanced.optLevel." + option.Value);
        }
    }

    public string SelectedAotOptLevel
    {
        get => _services.Workspace.BuildOptions.OptLevel;
        set
        {
            if (!AdvancedBuildOptions.OptLevels.Contains(value) || string.Equals(value, SelectedAotOptLevel, StringComparison.Ordinal))
            {
                return;
            }
            UpdateBuildOptions(new AdvancedBuildOptions(value, AotLto, AotFastMath));
        }
    }

    public bool AotLto
    {
        get => _services.Workspace.BuildOptions.Lto;
        set
        {
            if (value == AotLto)
            {
                return;
            }
            UpdateBuildOptions(new AdvancedBuildOptions(SelectedAotOptLevel, value, AotFastMath));
        }
    }

    public bool AotFastMath
    {
        get => _services.Workspace.BuildOptions.FastMath;
        set
        {
            if (value == AotFastMath)
            {
                return;
            }
            UpdateBuildOptions(new AdvancedBuildOptions(SelectedAotOptLevel, AotLto, value));
        }
    }

    public bool IsAdvancedBuildCustomized => !_services.Workspace.BuildOptions.IsDefault;

    public string AdvancedBuildSummary => Loc.T("settings.advanced.summary", _services.Workspace.BuildOptions.Describe());

    /// <summary>Persist one advanced-option change; the cache key includes it, so affected packs rebuild.</summary>
    private void UpdateBuildOptions(AdvancedBuildOptions options)
    {
        var normalized = options.Normalized();
        _services.Workspace.SetBuildOptions(normalized);
        OnPropertyChanged(nameof(SelectedAotOptLevel));
        OnPropertyChanged(nameof(SelectedAotOptLevelOption));
        OnPropertyChanged(nameof(AotLto));
        OnPropertyChanged(nameof(AotFastMath));
        OnPropertyChanged(nameof(IsAdvancedBuildCustomized));
        OnPropertyChanged(nameof(AdvancedBuildSummary));
        Log("advanced build settings: " + normalized.CacheMarker
            + " (applied to the next build; the build cache key includes these options)");
        _ = RefreshAfterAdvancedOptionsChangeAsync();
    }

    private async Task RefreshAfterAdvancedOptionsChangeAsync()
    {
        await ResolveBuildCompatibilityAsync().ConfigureAwait(true);
        foreach (var row in Games)
        {
            row.Refresh();
        }
    }

    public string GameCountText => Loc.T("library.count", Games.Count);

    public string BuildAllLabel => L.LibraryBuildAll;

    /// <summary>true while a Library "Build now"/"Build all" batch is compiling.</summary>
    public bool IsLibraryBuildRunning
    {
        get => _libraryBuildRunning;
        private set
        {
            if (SetProperty(ref _libraryBuildRunning, value))
            {
                OnPropertyChanged(nameof(IsLibraryBuildProgressVisible));
            }
        }
    }

    public bool IsLibraryBuildProgressVisible => _libraryBuildRunning;

    /// <summary>Result of the last .32a export/import: output path or the exact error/conflict.</summary>
    public string BuildPackageStatus
    {
        get => _buildPackageStatus;
        private set => SetProperty(ref _buildPackageStatus, value);
    }

    public bool HasBuildPackageStatus
    {
        get => _hasBuildPackageStatus;
        private set => SetProperty(ref _hasBuildPackageStatus, value);
    }

    /// <summary>true: the status is a warning/conflict (red); false: a success path (accent).</summary>
    public bool IsBuildPackageWarning
    {
        get => _isBuildPackageWarning;
        private set => SetProperty(ref _isBuildPackageWarning, value);
    }

    public bool CanConfirmImportReplace => _pendingImportReplacePath is not null && !IsBusy;

    /// <summary>Current local-build recipe identity; null until the toolchain probe finished.</summary>
    public BuildCompatibility? CurrentBuildCompatibility => _buildCompatibility;

    /// <summary>Automatic startup self-check result (green/red status light in the status bar).</summary>
    public bool IsReadinessReady => _readinessState == "ready";

    public bool IsReadinessFailed => _readinessState == "failed";

    public bool IsReadinessChecking => _readinessState == "checking";

    public string ReadinessLabel => _readinessState switch
    {
        "ready" => Loc.T("readiness.status.ready"),
        "failed" => Loc.T("readiness.status.failed"),
        _ => Loc.T("readiness.status.checking"),
    };

    public string ReadinessDetail => _readinessDetail;

    public async Task ImportAsync(IReadOnlyList<string> paths)
    {
        var pack = _services.Pack;
        if (pack is null)
        {
            Log("3ds2apple-pack.exe was not found. Reinstall the launcher package so Bin/3ds2apple-pack.exe exists.");
            return;
        }
        if (paths.Count == 0)
        {
            return;
        }
        IsImportRunning = true;
        SetBusy(true, Loc.T("status.importing"));
        try
        {
            foreach (var path in paths)
            {
                var inspect = await pack.InspectAsync(path).ConfigureAwait(true);
                if (inspect.Roms.Count == 0)
                {
                    var error = inspect.Errors.Count > 0 ? string.Join("; ", inspect.Errors) : "not a decrypted 3DS ROM";
                    Log($"import failed: {path}: {error}");
                    continue;
                }
                // Re-importing an existing library game passes --force so the pack CLI
                // refreshes SMDH metadata and re-extracts a stale (pre-0.2.5) cover.png;
                // an existing built GamePack and the queue state are kept.
                var alreadyImported = _services.Workspace.Find(inspect.Roms[0].TitleID) is not null;
                var added = await pack.AddAsync(new[] { path }, null, force: alreadyImported).ConfigureAwait(true);
                if (!added.Ok || added.Packages.Count == 0)
                {
                    Log($"import failed: {path}: " + (added.Errors.Count > 0 ? string.Join("; ", added.Errors) : PackCli.FirstMeaningfulLine(added.Process)));
                    continue;
                }
                var imported = added.Packages[0];
                var entry = _services.Workspace.Find(imported.TitleID) ?? new LibraryEntry
                {
                    TitleID = imported.TitleID,
                    RomPath = path,
                    ImportedAt = DateTimeOffset.UtcNow,
                };
                entry.DisplayName = imported.DisplayName;
                entry.DisplayNames = imported.DisplayNames is null
                    ? entry.DisplayNames
                    : new Dictionary<string, string>(imported.DisplayNames, StringComparer.OrdinalIgnoreCase);
                entry.Publisher = GameNames.ResolvePublisher(imported.Publisher);
                entry.ProductCode = imported.ProductCode;
                entry.TitleVersion = inspect.Roms[0].TitleVersion ?? entry.TitleVersion;
                entry.Region = string.IsNullOrWhiteSpace(imported.Region) ? entry.Region : imported.Region.Trim();
                entry.RomPath = path;
                entry.PackageDir = imported.PackageDir;
                entry.CoverPath = GameNames.ResolveCoverPath(imported.PackageDir, imported.CoverPath);
                entry.State = "queued";
                entry.LastError = null;
                _services.Workspace.Upsert(entry);
                _services.Workspace.SaveState();
                Log($"imported {imported.TitleID}  {imported.DisplayName}  {imported.ProductCode}"
                    + (string.IsNullOrWhiteSpace(entry.Publisher) ? string.Empty : "  " + entry.Publisher)
                    + (entry.CoverPath is null ? "  (no SMDH icon)" : "  (SMDH icon + " + entry.DisplayNames.Count + " language name(s))")
                    + (alreadyImported ? "  (re-import: SMDH metadata refreshed)" : string.Empty)
                    + "  (headers only; Deploy sends it later)");
            }
            await RefreshLibraryAsync().ConfigureAwait(true);
            await RefreshStatusAsync().ConfigureAwait(true);
            StatusText = Loc.T("status.importFinished");
            ShowLibrary();
        }
        catch (Exception exception)
        {
            Log("import failed: " + exception.Message);
            StatusText = Loc.T("status.importFailed");
        }
        finally
        {
            IsImportRunning = false;
            SetBusy(false, Loc.T("status.ready"));
        }
    }

    /// <summary>
    /// Library "Import": one picker for decrypted ROMs (.3ds/.cci/.ncch/.cxi/.cia, multi-select)
    /// and portable .32a build packages. Dispatch by extension: ROMs go through the ROM
    /// import (headers only), .32a files through the existing build-package import with
    /// its replace-conflict flow.
    /// </summary>
    public async Task ImportSelectionAsync(IReadOnlyList<string> paths)
    {
        if (IsBusy || paths.Count == 0)
        {
            return;
        }
        var selection = LibraryImportPlanner.Classify(paths);
        foreach (var error in selection.Errors)
        {
            Log("import: " + error);
        }
        if (!selection.HasWork)
        {
            var detail = selection.Errors.Count > 0 ? selection.Errors[0] : "no files were selected";
            SetBuildPackageStatus(Loc.T("library.import.noUsableFiles", detail), warning: true);
            return;
        }
        Log("import: " + LibraryImportPlanner.Describe(selection));
        if (selection.HasRom)
        {
            await ImportAsync(selection.RomPaths).ConfigureAwait(true);
        }
        foreach (var package in selection.BuildPackagePaths)
        {
            await ImportBuildPackageAsync(package).ConfigureAwait(true);
        }
    }

    public async Task RefreshLibraryAsync()
    {
        if (_services.Pack is { } pack)
        {
            var list = await pack.ListAsync().ConfigureAwait(true);
            foreach (var info in list.Packages)
            {
                var entry = _services.Workspace.Find(info.TitleID);
                if (entry is null)
                {
                    continue;
                }
                entry.DisplayName = info.DisplayName;
                if (info.DisplayNames is { Count: > 0 })
                {
                    entry.DisplayNames = new Dictionary<string, string>(info.DisplayNames, StringComparer.OrdinalIgnoreCase);
                }
                if (!string.IsNullOrWhiteSpace(info.Publisher))
                {
                    entry.Publisher = GameNames.ResolvePublisher(info.Publisher);
                }
                if (!string.IsNullOrWhiteSpace(info.Region))
                {
                    entry.Region = info.Region.Trim();
                }
                entry.ProductCode = info.ProductCode;
                entry.State = info.State;
                entry.Pack = info.Pack;
                entry.PackageDir ??= Path.Combine(_services.Workspace.OutRoot, "packages", info.TitleID);
                entry.CoverPath = GameNames.ResolveCoverPath(entry.PackageDir, info.CoverPath ?? entry.CoverPath);
                if (info.Pack is not null)
                {
                    entry.PackPath = Path.Combine(_services.Workspace.OutRoot, "packages", info.TitleID, GameInfoWriter.GamePackFileName);
                }
                // Older library entries predate TitleVersion: read it once from the base ROM
                // header (rom inspect titleVersion) and keep it in state.json. .32a imports
                // keep the version inside their manifest, so they are left unknown here.
                if (entry.TitleVersion is null
                    && !string.IsNullOrWhiteSpace(entry.RomPath)
                    && File.Exists(entry.RomPath)
                    && !entry.RomPath.EndsWith(".32a", StringComparison.OrdinalIgnoreCase))
                {
                    try
                    {
                        var rom = await pack.InspectAsync(entry.RomPath).ConfigureAwait(true);
                        if (rom.Roms.Count > 0)
                        {
                            entry.TitleVersion = rom.Roms[0].TitleVersion;
                        }
                    }
                    catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
                    {
                        Log("title version probe failed for " + entry.TitleID + ": " + exception.Message);
                    }
                }
            }
        }
        Games.Clear();
        foreach (var entry in _services.Workspace.State.Games.OrderBy(game => game.TitleID, StringComparer.Ordinal))
        {
            Games.Add(new GameRow(this, entry));
        }
        var previousSelection = DeployGames.ToDictionary(row => row.TitleID, row => row.IsSelected, StringComparer.OrdinalIgnoreCase);
        DeployGames.Clear();
        foreach (var entry in _services.Workspace.State.Games.OrderBy(game => game.TitleID, StringComparer.Ordinal))
        {
            var selected = !previousSelection.TryGetValue(entry.TitleID, out var wasSelected) || wasSelected;
            DeployGames.Add(new DeployRow(this, entry, selected));
        }
        _services.Workspace.SaveState();
        OnPropertyChanged(nameof(HasGames));
        OnPropertyChanged(nameof(IsLibraryEmpty));
        OnPropertyChanged(nameof(GameCountText));
        OnPropertyChanged(nameof(DeploySelectedCountText));
        OnPropertyChanged(nameof(CanDeploy));
        OnPropertyChanged(nameof(IsDeployEmpty));
        RaiseCommandStates();
    }

    /// <summary>Ask the view to open the texture-pack folder/zip picker for one game.</summary>
    public void RequestTexturePackImport(GameRow row) => TexturePackImportRequested?.Invoke(row);

    /// <summary>Validate/copy one texture pack into the per-game workspace storage.</summary>
    public async Task ImportTexturePackAsync(GameRow row, string sourcePath)
    {
        if (IsBusy)
        {
            return;
        }
        SetBusy(true, Loc.T("status.textureImporting"));
        try
        {
            // Fail fast on an obviously wrong selection (structure/file types/required PNG)
            // before copying anything; a failed import keeps the previous pack and its Remove
            // entry, and the error is surfaced on the status line + log.
            TexturePackService.ValidateSource(sourcePath);
            var result = await TexturePackService.ImportAsync(_services.Workspace.Root, row.TitleID, sourcePath).ConfigureAwait(true);
            row.Entry.TexturePack = result.Info;
            _services.Workspace.SaveState();
            row.Refresh();
            foreach (var warning in result.Manifest.Warnings)
            {
                Log("texture pack warning: " + warning);
            }
            Log("texture pack imported for " + row.TitleID + ": " + result.Info.Name + " (" + result.Info.PngFiles.ToString(CultureInfo.InvariantCulture) + " PNG, " + result.Info.Bytes.ToString(CultureInfo.InvariantCulture) + " bytes, sha256 " + result.Info.Sha256[..12] + "…)");
            StatusText = Loc.T("status.textureImported", result.Info.Name, result.Info.PngFiles);
        }
        catch (TexturePackException exception)
        {
            StatusText = Loc.T("status.textureImportFailed", exception.Message);
            Log("texture pack import failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.textureImportFailed", exception.Message);
            Log("texture pack import failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Remove the imported texture pack from the local workspace (files on the phone are untouched).</summary>
    public async Task RemoveTexturePackAsync(GameRow row)
    {
        if (IsBusy || row.Entry.TexturePack is null)
        {
            return;
        }
        SetBusy(true, Loc.T("status.textureRemoving"));
        try
        {
            TexturePackService.Remove(_services.Workspace.Root, row.TitleID);
            var name = row.Entry.TexturePack.Name;
            row.Entry.TexturePack = null;
            _services.Workspace.SaveState();
            row.Refresh();
            Log("texture pack removed for " + row.TitleID + ": " + name + " (the ROM and the phone are untouched; re-push textures to remove them from the device)");
            StatusText = Loc.T("status.textureRemoved", name);
            await Task.CompletedTask;
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    public bool HasPendingSkin => LauncherAssetService.FindPendingSkins(_services.Workspace.Root).Count > 0;

    public string? PendingSkinFileName => LauncherAssetService.FindPendingSkins(_services.Workspace.Root).FirstOrDefault()?.FileName;

    public bool HasLocalFont => LauncherAssetService.FindFont(_services.Workspace.Root) is not null;

    public void RequestSkinImport() => SkinImportRequested?.Invoke();

    public void RequestFontImport() => FontImportRequested?.Invoke();

    private void RefreshLibraryAssets()
    {
        foreach (var row in Games)
        {
            row.Refresh();
        }
        RaiseCommandStates();
    }

    /// <summary>Validate a .manicskin/.deltaskin and keep it in the launcher inbox for the next deploy.</summary>
    public async Task ImportSkinAsync(string sourcePath)
    {
        if (IsBusy)
        {
            return;
        }
        SetBusy(true, Loc.T("status.skinImporting"));
        try
        {
            LauncherAssetService.ValidateSkin(sourcePath);
            // One pending skin at a time: a new import replaces the old inbox.
            LauncherAssetService.RemovePendingSkins(_services.Workspace.Root);
            var pending = LauncherAssetService.ImportSkin(_services.Workspace.Root, sourcePath, overwrite: true);
            RefreshLibraryAssets();
            Log("skin import queued for the next deploy: " + pending.FileName + " ("
                + pending.Bytes.ToString(CultureInfo.InvariantCulture) + " bytes, sha256 " + pending.Sha256[..12] + "…)");
            StatusText = Loc.T("status.skinImported", pending.FileName);
        }
        catch (LauncherAssetException exception)
        {
            StatusText = Loc.T("status.skinImportFailed", exception.Message);
            Log("skin import failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.skinImportFailed", exception.Message);
            Log("skin import failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    public async Task RemovePendingSkinsAsync()
    {
        if (IsBusy)
        {
            return;
        }
        SetBusy(true, Loc.T("status.skinRemoving"));
        try
        {
            var removed = LauncherAssetService.RemovePendingSkins(_services.Workspace.Root);
            RefreshLibraryAssets();
            Log("pending skin imports removed: " + removed.ToString(CultureInfo.InvariantCulture));
            StatusText = Loc.T("status.skinRemoved");
            await Task.CompletedTask;
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Validate the 3,145,728-byte CFNU font and keep it for the next deploy.</summary>
    public async Task ImportFontAsync(string sourcePath)
    {
        if (IsBusy)
        {
            return;
        }
        SetBusy(true, Loc.T("status.fontImporting"));
        try
        {
            var pending = LauncherAssetService.ImportFont(_services.Workspace.Root, sourcePath);
            RefreshLibraryAssets();
            Log("console font imported for the next deploy: " + pending.Bytes.ToString(CultureInfo.InvariantCulture) + " bytes, sha256 " + pending.Sha256[..12] + "…");
            StatusText = Loc.T("status.fontImported");
        }
        catch (LauncherAssetException exception)
        {
            StatusText = Loc.T("status.fontImportFailed", exception.Message);
            Log("font import failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.fontImportFailed", exception.Message);
            Log("font import failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    public async Task RemoveFontAsync()
    {
        if (IsBusy)
        {
            return;
        }
        SetBusy(true, Loc.T("status.fontRemoving"));
        try
        {
            var removed = LauncherAssetService.RemoveFont(_services.Workspace.Root);
            RefreshLibraryAssets();
            Log(removed ? "launcher console font removed" : "font removal skipped: no launcher font file");
            StatusText = removed ? Loc.T("status.fontRemoved") : Loc.T("status.fontRemovedNone");
            await Task.CompletedTask;
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Push only the texture pack + GameInfo manifest to the installed app.</summary>
    public async Task RepushTexturePackAsync(GameRow row)
    {
        if (IsBusy)
        {
            return;
        }
        var artifact = row.Entry.Build;
        if (artifact is null || string.IsNullOrWhiteSpace(artifact.RomSha256) || artifact.RomBytes <= 0)
        {
            StatusText = Loc.T("status.textureRepushFailed", Loc.T("library.texture.repushNoBuild"));
            Log("texture re-push skipped: no recorded ROM/build identity for " + row.TitleID);
            return;
        }
        var bundleId = _services.Workspace.State.InstalledBundleId;
        if (string.IsNullOrWhiteSpace(bundleId))
        {
            bundleId = _shell?.BundleId;
        }
        if (string.IsNullOrWhiteSpace(bundleId))
        {
            StatusText = Loc.T("status.textureRepushFailed", Loc.T("library.texture.repushNoBundle"));
            return;
        }
        if (_services.CreatePushService() is not { } push)
        {
            StatusText = Loc.T("status.textureRepushFailed", Loc.T("library.texture.repushNoBridge"));
            return;
        }
        SetBusy(true, Loc.T("status.textureRepushing"));
        try
        {
            // Re-push is also the diagnostics refresh point: recompute the pack coverage
            // from the stored files (report-only; a finding never blocks the re-push).
            var coverage = TexturePackService.RefreshCoverage(_services.Workspace.Root, row.TitleID);
            if (coverage is not null && row.Entry.TexturePack is not null)
            {
                row.Entry.TexturePack.Coverage = coverage;
                foreach (var issue in coverage.Issues)
                {
                    Log("texture coverage: " + row.TitleID + " " + issue);
                }
                _services.Workspace.SaveState();
            }
            var resolvedRom = GameRomResolver.Resolve(
                row.Entry,
                Path.Combine(_services.Workspace.WorkDirectory, "texture-repush-rom-cache"),
                out _);
            var resolvedRomName = resolvedRom is { Extension: "cia" }
                ? GameInfoWriter.GameRomCiaFileName
                : GameInfoWriter.GameRomFileName;
            var plan = await GamePushPlan.CreateTextureRepushAsync(
                _services.Workspace.StagingDirectory,
                row.TitleID,
                row.DisplayName,
                row.ProductCode,
                LauncherInfo.GamePackAbiVersion,
                artifact.RomSha256,
                artifact.RomBytes,
                artifact.PackSha256,
                row.Entry.Pack?.Bytes,
                row.Entry.TexturePack,
                TexturePackService.DirectoryFor(_services.Workspace.Root, row.TitleID),
                Log,
                romFileName: resolvedRomName,
                update: row.Entry.Update,
                dlc: row.Entry.Dlc).ConfigureAwait(true);
            var outcome = await push.PushTexturePackAsync(
                plan,
                bundleId,
                _device?.Udid,
                progress: null,
                line => Log("[texture-push] " + line)).ConfigureAwait(true);
            if (!outcome.Success)
            {
                StatusText = Loc.T("status.textureRepushFailed", outcome.ErrorMessage ?? "unknown error");
                Log("texture re-push failed: " + (outcome.ErrorCode ?? "unknown") + " " + (outcome.ErrorMessage ?? string.Empty));
                return;
            }
            row.Entry.PushedAt = DateTimeOffset.UtcNow;
            row.Entry.PushedFiles = plan.Files.Select(file => file.RemoteName).ToList();
            row.Entry.LastError = null;
            _services.Workspace.SaveState();
            row.Refresh();
            StatusText = Loc.T("status.textureRepushed", row.DisplayName);
            Log("texture pack re-pushed for " + row.TitleID + " to " + plan.RemoteTextureDirectory);
        }
        catch (LauncherToolException exception)
        {
            StatusText = Loc.T("status.textureRepushFailed", exception.Message);
            Log("texture re-push failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.textureRepushFailed", exception.Message);
            Log("texture re-push failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Ask the view to open the .cia picker for a game update.</summary>
    public void RequestUpdateImport(GameRow row) => UpdateImportRequested?.Invoke(row);

    /// <summary>Ask the view to open the .cia picker for a decrypted DLC archive.</summary>
    public void RequestDlcImport(GameRow row) => DlcImportRequested?.Invoke(row);

    public void RequestCheatImport(GameRow row) => CheatImportRequested?.Invoke(row);

    /// <summary>True when a validated cheat file is stored in the launcher archive for this card.</summary>
    public bool GameHasCheats(GameRow row) => CheatService.Find(_services.Workspace.Root, row.TitleID) is not null;

    /// <summary>The archive folder uses the SMDH English name (fall back to the current display name).</summary>
    private static string CheatArchiveName(LibraryEntry entry) =>
        entry.DisplayNames.TryGetValue("en", out var english) && !string.IsNullOrWhiteSpace(english)
            ? english
            : entry.DisplayName;

    /// <summary>Validate the picked .txt (file name/title ID + Citra/Azahar format) and store it.</summary>
    public async Task ImportCheatsAsync(GameRow row, string sourcePath)
    {
        if (IsBusy)
        {
            return;
        }
        SetBusy(true, Loc.T("status.cheatImporting"));
        try
        {
            var stored = CheatService.Import(_services.Workspace.Root, row.TitleID, CheatArchiveName(row.Entry), sourcePath, overwrite: true);
            row.Refresh();
            Log("cheats imported for " + row.TitleID + ": " + stored.FilePath + " ("
                + stored.CheatCount.ToString(CultureInfo.InvariantCulture) + " cheat(s), "
                + stored.CodeLines.ToString(CultureInfo.InvariantCulture) + " code line(s), "
                + stored.Bytes.ToString(CultureInfo.InvariantCulture) + " bytes)");
            StatusText = Loc.T("status.cheatImported",
                stored.CheatCount.ToString(CultureInfo.InvariantCulture),
                stored.CodeLines.ToString(CultureInfo.InvariantCulture));
        }
        catch (CheatException exception)
        {
            StatusText = Loc.T("status.cheatImportFailed", exception.Message);
            Log("cheat import failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.cheatImportFailed", exception.Message);
            Log("cheat import failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Remove the launcher-side cheat archive for one game (the phone copy is left alone).</summary>
    public async Task RemoveCheatsAsync(GameRow row)
    {
        if (IsBusy)
        {
            return;
        }
        SetBusy(true, Loc.T("status.cheatRemoving"));
        try
        {
            var removed = CheatService.Remove(_services.Workspace.Root, row.TitleID);
            row.Refresh();
            Log(removed
                ? "cheat file removed for " + row.TitleID + " (the copy already on the phone is only removed by a later deploy/cleanup)"
                : "cheat removal skipped: no archive file for " + row.TitleID);
            StatusText = removed ? Loc.T("status.cheatRemoved") : Loc.T("status.cheatRemovedNone");
            await Task.CompletedTask;
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Inspect/copy a decrypted DLC CIA and associate its low 32 title bits with this base game.</summary>
    public async Task ImportDlcAsync(GameRow row, string sourcePath)
    {
        if (IsBusy)
        {
            return;
        }
        var service = _services.CreateDlcPackageService();
        if (service is null)
        {
            StatusText = Loc.T("status.dlcFailed", Loc.T("library.dlc.noPackCli"));
            return;
        }
        SetBusy(true, Loc.T("status.dlcImporting"));
        try
        {
            var info = await service.ImportAsync(row.Entry, sourcePath).ConfigureAwait(true);
            row.Refresh();
            StatusText = Loc.T("status.dlcImported", info.DlcTitleID, info.Version, info.ContentCount);
            Log("DLC imported for base " + row.TitleID + ": " + info.DlcTitleID + " v" + info.Version
                + " (" + info.ContentCount.ToString(CultureInfo.InvariantCulture) + " content(s), "
                + info.CiaBytes.ToString(CultureInfo.InvariantCulture) + " bytes)");
        }
        catch (LauncherToolException exception)
        {
            StatusText = Loc.T("status.dlcFailed", exception.Message);
            Log("DLC import failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.dlcFailed", exception.Message);
            Log("DLC import failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Remove every imported DLC of this base game; re-deploy clears the phone's dlc/ folder.</summary>
    public async Task RemoveDlcAsync(GameRow row)
    {
        if (IsBusy || !row.HasDlc)
        {
            return;
        }
        var service = _services.CreateDlcPackageService();
        if (service is null)
        {
            return;
        }
        SetBusy(true, Loc.T("status.dlcRemoving"));
        try
        {
            var count = row.Entry.Dlc.Count;
            service.RemoveAll(row.Entry);
            row.Refresh();
            StatusText = Loc.T("status.dlcRemoved", count.ToString(CultureInfo.InvariantCulture));
            Log("DLC removed locally for base " + row.TitleID + " (" + count.ToString(CultureInfo.InvariantCulture)
                + " file(s)); re-deploy to remove Documents/Games/" + row.TitleID + "/dlc/ from the phone");
            await Task.CompletedTask;
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Inspect/copy a decrypted update CIA and associate its content 0 with this base game.</summary>
    public async Task ImportUpdateAsync(GameRow row, string sourcePath)
    {
        if (IsBusy)
        {
            return;
        }
        var service = _services.CreateUpdatePackageService();
        if (service is null)
        {
            StatusText = Loc.T("status.updateFailed", Loc.T("library.update.noPackCli"));
            return;
        }
        SetBusy(true, Loc.T("status.updateImporting"));
        try
        {
            var info = await service.ImportAsync(row.Entry, sourcePath).ConfigureAwait(true);
            row.Refresh();
            StatusText = Loc.T("status.updateImported", info.UpdateTitleID, info.Version);
            Log("update imported for base " + row.TitleID + ": update " + info.UpdateTitleID + " v" + info.Version + " (" + info.CiaBytes.ToString(CultureInfo.InvariantCulture) + " bytes)");
        }
        catch (LauncherToolException exception)
        {
            StatusText = Loc.T("status.updateFailed", exception.Message);
            Log("update import failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.updateFailed", exception.Message);
            Log("update import failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    public async Task RemoveUpdateAsync(GameRow row)
    {
        if (IsBusy || row.Entry.Update is null)
        {
            return;
        }
        var service = _services.CreateUpdatePackageService();
        if (service is null)
        {
            return;
        }
        SetBusy(true, Loc.T("status.updateRemoving"));
        try
        {
            var updateTitle = row.Entry.Update.UpdateTitleID;
            service.Remove(row.Entry);
            row.Refresh();
            StatusText = Loc.T("status.updateRemoved", updateTitle);
            Log("update removed locally for base " + row.TitleID + " (" + updateTitle + "); re-deploy to remove update.cia from the phone");
            await Task.CompletedTask;
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    /// <summary>Build the update content-0 executable into the base GamePack with the base title identity.</summary>
    public async Task BuildUpdateAsync(GameRow row)
    {
        if (IsBusy || row.Entry.Update is null)
        {
            return;
        }
        var service = _services.CreateUpdatePackageService();
        var provider = _services.CreateDeployBuildProvider();
        if (service is null || provider is null)
        {
            StatusText = Loc.T("status.updateFailed", Loc.T("library.update.noBuildTools"));
            return;
        }
        SetBusy(true, Loc.T("status.updateBuilding"));
        try
        {
            var outcome = await service.BuildAotAsync(provider, row.Entry, progress: null, line => Log("[update-aot] " + line)).ConfigureAwait(true);
            if (!outcome.Success)
            {
                StatusText = Loc.T("status.updateFailed", outcome.ErrorMessage ?? outcome.ErrorCode ?? "unknown error");
                Log("update AOT build failed: " + (outcome.ErrorCode ?? "?") + " " + (outcome.ErrorMessage ?? string.Empty));
                return;
            }
            await RefreshLibraryAsync().ConfigureAwait(true);
            StatusText = Loc.T("status.updateBuilt", row.Entry.Update.UpdateTitleID);
            Log("update AOT GamePack recorded under base title " + row.TitleID + "; the update CIA will be pushed by Deploy.");
        }
        catch (LauncherToolException exception)
        {
            StatusText = Loc.T("status.updateFailed", exception.Message);
            Log("update AOT build failed (" + exception.Code + "): " + exception.Message);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            StatusText = Loc.T("status.updateFailed", exception.Message);
            Log("update AOT build failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, StatusText);
            RaiseCommandStates();
        }
    }

    public async Task RemoveGameAsync(GameRow row)
    {
        var title = row.TitleID;
        if (_services.Pack is { } pack)
        {
            var process = await _services.Runner.RunAsync(new ProcessRequest(pack.ExecutablePath, new[] { "--out", _services.Workspace.OutRoot, "--json", "packages", "remove", title })).ConfigureAwait(true);
            if (!process.Ok)
            {
                Log("packages remove failed: " + PackCli.FirstMeaningfulLine(process));
            }
        }
        TexturePackService.Remove(_services.Workspace.Root, title);
        var dlcDirectory = _services.Workspace.DlcDirectory(title);
        if (Directory.Exists(dlcDirectory))
        {
            try { Directory.Delete(dlcDirectory, recursive: true); } catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        var updateDirectory = _services.Workspace.UpdateDirectory(title);
        if (Directory.Exists(updateDirectory))
        {
            try { Directory.Delete(updateDirectory, recursive: true); } catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        _services.Workspace.Remove(title);
        _services.Workspace.SaveState();
        await RefreshLibraryAsync().ConfigureAwait(true);
        Log($"removed {title} from the launcher library (the ROM file itself was not touched).");
    }

    // --- library "Build now" + build cache ---------------------------------

    /// <summary>
    /// Library card build state: "Built · cache bXXXX", or the exact reason a rebuild is
    /// needed (no marker yet / build recipe changed / ROM changed). Cheap: only the ROM
    /// file size + last-write time are checked here; Deploy/Build now re-hash when needed.
    /// </summary>
    public (string Text, bool Current) DescribeBuild(LibraryEntry entry)
    {
        if (entry.Pack is null || entry.Pack.IsPlaceholder)
        {
            return (Loc.T("library.card.notBuilt"), false);
        }
        var artifact = entry.Build;
        if (artifact is null || string.IsNullOrWhiteSpace(artifact.BuildCompatVersion))
        {
            return (Loc.T("library.buildStatus.noRecord"), false);
        }
        if (_buildCompatibility is not null
            && !string.Equals(artifact.BuildCompatVersion, _buildCompatibility.BuildCompatVersion, StringComparison.Ordinal))
        {
            return (Loc.T("library.buildStatus.rebuildCompat"), false);
        }
        if (RomFingerprintChanged(entry, artifact))
        {
            return (Loc.T("library.buildStatus.rebuildRom"), false);
        }
        var label = string.IsNullOrWhiteSpace(artifact.BuildCompatShort)
            ? BuildCompatibility.ShortLabel(artifact.BuildCompatVersion)
            : artifact.BuildCompatShort;
        return (Loc.T("library.buildStatus.built", label), true);
    }

    private bool RomFingerprintChanged(LibraryEntry entry, BuildArtifact artifact)
    {
        try
        {
            // .32a-imported entries record the package path; compare the embedded GameRom.
            var rom = GameRomResolver.Resolve(entry, RomCacheDirectory, out _);
            var info = new FileInfo(rom?.Path ?? entry.RomPath);
            if (!info.Exists)
            {
                return true;
            }
            if (artifact.RomBytes > 0 && info.Length != artifact.RomBytes)
            {
                return true;
            }
            return artifact.RomLastWriteUtc is { } recorded && info.LastWriteTimeUtc != recorded.UtcDateTime;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return true;
        }
    }

    /// <summary>Library card "Build now": compile (or reuse) this one game's GamePack.</summary>
    public async Task BuildGameAsync(GameRow row)
    {
        if (IsBusy)
        {
            return;
        }
        await BuildEntriesAsync(new[] { row.Entry }).ConfigureAwait(true);
    }

    /// <summary>Library "Build all": compile (or reuse) every imported game in order.</summary>
    public Task BuildAllGamesAsync() =>
        IsBusy ? Task.CompletedTask : BuildEntriesAsync(Games.Select(row => row.Entry).ToList());

    private async Task BuildEntriesAsync(IReadOnlyList<LibraryEntry> entries)
    {
        if (entries.Count == 0)
        {
            return;
        }
        var service = _services.CreateLibraryBuildService();
        IsLibraryBuildRunning = true;
        SetBusy(true, Loc.T("status.building"));
        ProgressValue = 0;
        try
        {
            var progress = new Progress<BuildProgress>(value =>
            {
                if (value.Percent is { } percent)
                {
                    ProgressValue = Math.Clamp(percent, 0, 100);
                }
                if (!string.IsNullOrWhiteSpace(value.Message))
                {
                    StatusText = value.Message!;
                }
            });
            var report = await service.BuildAsync(
                entries,
                entry => GameNames.Resolve(entry.DisplayNames, entry.DisplayName, Loc.CurrentTag),
                progress,
                line => Log("[build] " + line)).ConfigureAwait(true);
            ProgressValue = 100;
            StatusText = Loc.T("status.buildSummary", report.BuiltCount, report.ReusedCount, report.FailedCount);
            foreach (var failed in report.Items.Where(item => !item.Success))
            {
                Log("build failed (" + failed.TitleID + "): " + (failed.ErrorMessage ?? failed.ErrorCode));
            }
            foreach (var reused in report.Items.Where(item => item.Success && item.Reused))
            {
                Log("build: " + reused.TitleID + " reused the cached GamePack");
            }
        }
        catch (Exception exception)
        {
            Log("build failed: " + exception.Message);
            StatusText = Loc.T("status.buildFailed");
        }
        finally
        {
            IsLibraryBuildRunning = false;
            SetBusy(false, Loc.T("status.ready"));
            await ResolveBuildCompatibilityAsync().ConfigureAwait(true);
            await RefreshLibraryAsync().ConfigureAwait(true);
        }
    }

    // --- library build packages (.32a) -------------------------------------

    /// <summary>Export one game as a .32a build package into the chosen folder (default workspace/export/32a).</summary>
    /// <param name="includePayload">
    /// When true, ask the pack CLI to write a schema-v2 package carrying the game's
    /// decrypted update/DLC data (the update only when it is the AOT pack's source).
    /// Defaults to the export dialog's "carry payload" checkbox.
    /// </param>
    public async Task ExportBuildPackageAsync(GameRow row, string? outputDirectory = null, bool? includePayload = null)
    {
        if (IsBusy)
        {
            return;
        }
        var service = _services.CreateBuildPackageService();
        SetBusy(true, Loc.T("status.buildPackageExport"));
        try
        {
            var compatibility = _buildCompatibility ?? await _services.BuildCompatibility.ResolveAsync().ConfigureAwait(true);
            _buildCompatibility = compatibility;
            var carryPayload = includePayload ?? _carryBuildPackagePayload;
            var outcome = await service.ExportAsync(
                new[] { row.TitleID },
                compatibility,
                outputDirectory: outputDirectory,
                includePayload: carryPayload).ConfigureAwait(true);
            if (!outcome.Ok)
            {
                var detail = outcome.Errors.Count > 0 ? string.Join("; ", outcome.Errors) : outcome.Error ?? "no build package was written";
                SetBuildPackageStatus(Loc.T("library.buildPackage.exportFailed", detail), warning: true);
                Log("build package export failed (" + row.TitleID + "): " + detail);
                StatusText = Loc.T("status.buildPackageExportFailed");
                return;
            }
            var package = outcome.Packages[0];
            var carriedPayload = package.UpdateIncluded || package.DlcCount > 0;
            SetBuildPackageStatus(
                Loc.T(carriedPayload ? "library.buildPackage.exportedWithPayload" : "library.buildPackage.exported", package.Path),
                warning: false);
            Log("exported build package " + package.TitleID + " -> " + package.Path
                + " (" + package.Bytes + " bytes, sha256 " + package.Sha256
                + ", rom " + (package.RomIncluded ? "included" : "not included")
                + ", update " + (package.UpdateIncluded && package.UpdateVersion is { } updateVersion
                    ? TitleVersionFormatter.Format((uint)Math.Max(0, updateVersion)) ?? "yes"
                    : "none")
                + ", dlc " + package.DlcCount + " file(s) " + FormatBytes(package.DlcBytes) + ")");
            foreach (var warning in outcome.WarningList)
            {
                Log("build package: " + warning);
            }
            if (!package.RomIncluded)
            {
                Log("warning: the .32a does not contain game data; deploy it together with the original ROM.");
            }
            Log("warning: a .32a can contain game data; keep it local and never upload or commit it.");
            foreach (var warning in package.Warnings)
            {
                Log("build package: " + warning);
            }
            StatusText = Loc.T("status.buildPackageExported");
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            SetBuildPackageStatus(Loc.T("library.buildPackage.exportFailed", exception.Message), warning: true);
            Log("build package export failed: " + exception.Message);
            StatusText = Loc.T("status.buildPackageExportFailed");
        }
        finally
        {
            SetBusy(false, Loc.T("status.ready"));
        }
    }

    /// <summary>Library "Import .32a": called by the view after its file picker.</summary>
    public Task ImportBuildPackageAsync(string path) => ImportBuildPackageCoreAsync(path, replace: false);

    /// <summary>Import .32a replacing an existing package (headless device test / prior confirmation).</summary>
    public Task ImportBuildPackageReplaceAsync(string path) => ImportBuildPackageCoreAsync(path, replace: true);

    private async Task ConfirmImportReplaceAsync()
    {
        var path = _pendingImportReplacePath;
        if (path is null)
        {
            return;
        }
        await ImportBuildPackageCoreAsync(path, replace: true).ConfigureAwait(true);
    }

    private async Task ImportBuildPackageCoreAsync(string path, bool replace)
    {
        if (IsBusy)
        {
            return;
        }
        var service = _services.CreateBuildPackageService();
        var compatibility = _buildCompatibility ?? await _services.BuildCompatibility.ResolveAsync().ConfigureAwait(true);
        _buildCompatibility = compatibility;
        SetBusy(true, Loc.T("status.buildPackageImport"));
        try
        {
            var outcome = await service.ImportAsync(path, replace, compatibility).ConfigureAwait(true);
            if (!outcome.Ok)
            {
                var message = outcome.Error ?? "unknown error";
                if (!replace && message.Contains("--replace", StringComparison.OrdinalIgnoreCase))
                {
                    _pendingImportReplacePath = path;
                    SetBuildPackageStatus(Loc.T("library.buildPackage.conflict", message), warning: true);
                    Log("build package import needs confirmation: " + message);
                    StatusText = Loc.T("status.buildPackageConflict");
                    return;
                }
                _pendingImportReplacePath = null;
                SetBuildPackageStatus(Loc.T("library.buildPackage.importFailed", message), warning: true);
                Log("build package import failed: " + message);
                StatusText = Loc.T("status.buildPackageImportFailed");
                return;
            }
            _pendingImportReplacePath = null;
            var package = outcome.Package!;
            // The .32a replaces the standalone ROM for this entry: RomPath records the
            // imported package (persisted), and every ROM consumer resolves the
            // package's GameRom copy through GameRomResolver.
            if (_services.Workspace.Find(package.TitleID) is { } importedEntry)
            {
                importedEntry.RomPath = Path.GetFullPath(path);
                _services.Workspace.Upsert(importedEntry);
                _services.Workspace.SaveState();
            }
            var cacheNote = outcome.BuildCacheStatus switch
            {
                BuildCacheImportStatus.Recorded => Loc.T("library.buildPackage.cacheRecorded"),
                BuildCacheImportStatus.NoGameData => Loc.T("library.buildPackage.cacheNoRom"),
                BuildCacheImportStatus.Mismatch => Loc.T("library.buildPackage.cacheMismatch"),
                _ => Loc.T("library.buildPackage.cacheMissing"),
            };
            var payloadNote = outcome.Payload is { HasPayload: true } landed
                ? " " + Loc.T("library.buildPackage.importedPayload",
                    landed.UpdateLanded
                        ? TitleVersionFormatter.Format((uint)Math.Max(0, landed.UpdateVersion)) ?? "update"
                        : Loc.T("common.none"),
                    FormatBytes(landed.UpdateBytes),
                    landed.DlcFiles,
                    FormatBytes(landed.DlcBytes))
                : string.Empty;
            SetBuildPackageStatus(
                Loc.T("library.buildPackage.imported", package.DisplayName, package.PackageDir) + " " + cacheNote + payloadNote,
                warning: outcome.BuildCacheStatus != BuildCacheImportStatus.Recorded);
            Log("build cache after .32a import: " + cacheNote
                + (string.IsNullOrWhiteSpace(outcome.BuildCacheDetail) ? string.Empty : " (" + outcome.BuildCacheDetail + ")"));
            foreach (var warning in outcome.Warnings)
            {
                Log("build package: " + warning);
            }
            await RefreshLibraryAsync().ConfigureAwait(true);
            Log("imported build package " + package.TitleID + " from " + package.Path + " -> " + package.PackageDir
                + " (pack sha256 " + package.PackSha256 + ", rom " + (package.RomIncluded ? "included" : "not included") + ")");
            StatusText = Loc.T("status.buildPackageImported");
            ShowLibrary();
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            _pendingImportReplacePath = null;
            SetBuildPackageStatus(Loc.T("library.buildPackage.importFailed", exception.Message), warning: true);
            Log("build package import failed: " + exception.Message);
            StatusText = Loc.T("status.buildPackageImportFailed");
        }
        finally
        {
            SetBusy(false, Loc.T("status.ready"));
        }
    }

    /// <summary>Export one game as a single-game IPA (default workspace/export/ipa).</summary>
    public async Task ExportIpaAsync(GameRow row, string? savePath = null, bool allowLargeIpa = false)
    {
        if (IsBusy)
        {
            return;
        }
        if (_services.Pack is not { } packCli)
        {
            SetBuildPackageStatus(Loc.T("library.ipaExportFailed", "3ds2apple-pack was not found; reinstall the launcher package."), warning: true);
            return;
        }
        var packPath = row.Entry.PackPath;
        if (string.IsNullOrWhiteSpace(packPath) || !File.Exists(packPath))
        {
            SetBuildPackageStatus(Loc.T("library.ipaNeedsPack"), warning: true);
            return;
        }
        var shell = _shell ??= await _services.LoadShellAsync().ConfigureAwait(true);
        if (shell is null)
        {
            SetBuildPackageStatus(Loc.T("library.ipaExportFailed", Loc.T("library.ipaLibraryUnavailable")), warning: true);
            return;
        }
        var romPath = ResolveIpaRomPath(row, out var romError);
        if (string.IsNullOrWhiteSpace(romPath) || !File.Exists(romPath))
        {
            SetBuildPackageStatus(Loc.T("library.ipaExportFailed", romError ?? Loc.T("library.ipaNeedsRom")), warning: true);
            Log("single-game IPA: " + (romError ?? "the game's ROM could not be resolved"));
            return;
        }
        // 0.6 bundle data: embed the game's decrypted update/DLC (checked below);
        // a >4 GiB IPA is only written after an explicit confirmation.
        var bundlePayload = ResolveIpaBundlePayload(row);
        var templateForEstimate = Path.Combine(_services.ShellDirectory, shell.FileName);
        var estimatedBytes = SingleGameIpaExporter.EstimateIpaBytes(
            File.Exists(templateForEstimate) ? new FileInfo(templateForEstimate).Length : 0,
            new FileInfo(packPath).Length,
            new FileInfo(romPath).Length,
            bundlePayload.PayloadBytes);
        if (estimatedBytes > SingleGameIpaExporter.ConfirmIpaBytes && !allowLargeIpa)
        {
            SetPendingLargeIpa(row.TitleID, savePath);
            SetBuildPackageStatus(Loc.T("library.ipaNeedsConfirm", FormatBytes(estimatedBytes)), warning: true);
            Log("single-game IPA needs confirmation: estimated " + estimatedBytes
                + " bytes (over " + SingleGameIpaExporter.ConfirmIpaBytes + "); confirm the export to continue");
            return;
        }
        SetPendingLargeIpa(null, null);
        SetBusy(true, Loc.T("status.exportIpa"));
        try
        {
            var template = Path.Combine(_services.ShellDirectory, shell.FileName);
            var outputDirectory = string.IsNullOrWhiteSpace(savePath)
                ? ExportPaths.DefaultIpaFolder(_services.Workspace.Root)
                : Path.GetDirectoryName(Path.GetFullPath(savePath))
                    ?? ExportPaths.DefaultIpaFolder(_services.Workspace.Root);
            // TITLE_ID-English name.ipa; a user-typed save file name is kept verbatim.
            var outputFileName = string.IsNullOrWhiteSpace(savePath)
                ? SingleGameIpaExporter.OutputFileName(row.Entry.DisplayName, row.TitleID)
                : Path.GetFileName(savePath);
            var exporter = new SingleGameIpaExporter(packCli);
            var pack = new ComposedPack(row.TitleID, row.Entry.DisplayName, row.Entry.ProductCode, 1, packPath);
            var result = await exporter.ExportAsync(
                template,
                pack,
                row.Entry.CoverPath,
                romPath,
                LauncherInfo.Version,
                outputDirectory,
                outputFileName,
                displayNames: row.Entry.DisplayNames,
                bundlePayload: bundlePayload,
                allowLargeIpa: allowLargeIpa || estimatedBytes > SingleGameIpaExporter.ConfirmIpaBytes,
                log: line => Log("[ipa] " + line)).ConfigureAwait(true);
            if (!result.Ok)
            {
                if (result.RequiresConfirmation)
                {
                    SetPendingLargeIpa(row.TitleID, savePath);
                    SetBuildPackageStatus(Loc.T("library.ipaNeedsConfirm", FormatBytes(result.EstimatedBytes)), warning: true);
                    Log("single-game IPA needs confirmation: " + (result.Error ?? "over 4 GiB"));
                    return;
                }
                SetBuildPackageStatus(Loc.T("library.ipaExportFailed", result.Error ?? "unknown error"), warning: true);
                Log("single-game IPA export failed (" + row.TitleID + "): " + (result.Error ?? "unknown error"));
                StatusText = Loc.T("status.ipaExportFailed");
                return;
            }
            var payloadCarried = result.UpdateIncluded || result.DlcCount > 0;
            SetBuildPackageStatus(
                Loc.T(payloadCarried ? "library.ipaExportedWithPayload" : "library.ipaExported", result.IpaPath!),
                warning: false);
            SigningRefreshService.RecordInstallableIpa(_services.Workspace, result.IpaPath);
            OnPropertyChanged(nameof(CanRefreshSigning));
            RaiseCommandStates();
            Log("exported unsigned single-game IPA " + result.IpaPath + " (" + result.Bytes + " bytes, sha256 " + result.Sha256
                + ", icons replaced " + result.ReplacedIconCount + ", embedded game data " + result.RomRelativePath
                + " " + result.RomBytes + " bytes, update " + (result.UpdateIncluded ? "included" : "none")
                + ", dlc " + result.DlcCount + " file(s) " + result.BundleDataBytes + " bytes"
                + ", estimated " + result.EstimatedBytes + " bytes) - contains the user's own game data; sign it yourself (Sideloadly/AltStore), keep it local, never upload it");
            foreach (var warning in result.Warnings)
            {
                Log("IPA export: " + warning);
            }
            StatusText = Loc.T("status.ipaExported");
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            SetBuildPackageStatus(Loc.T("library.ipaExportFailed", exception.Message), warning: true);
            Log("single-game IPA export failed: " + exception.Message);
            StatusText = Loc.T("status.ipaExportFailed");
        }
        finally
        {
            SetBusy(false, Loc.T("status.ready"));
        }
    }

    /// <summary>Launcher-owned cache for ROMs pulled out of imported .32a files.</summary>
    private string RomCacheDirectory => Path.Combine(_services.Workspace.WorkDirectory, "rom-cache");

    /// <summary>
    /// ROM used for the single-game IPA: the original ROM path, else the package's
    /// GameRom copy. A game imported from a .32a has RomPath = the package, so the
    /// resolver reads GameRom.&lt;ext&gt; from the imported package (or the .32a ZIP).
    /// </summary>
    private string? ResolveIpaRomPath(GameRow row, out string? error)
    {
        var resolved = GameRomResolver.Resolve(row.Entry, RomCacheDirectory, out error);
        return resolved?.Path;
    }

    /// <summary>
    /// Build the bundle payload for a single-game IPA from the library entry: the
    /// update only when it is the current GamePack's source, DLC independently.
    /// The exporter re-hashes the files against these recorded SHA-256/size values.
    /// </summary>
    private SingleGameIpaBundlePayload ResolveIpaBundlePayload(GameRow row)
    {
        if (!_carryIpaPayload)
        {
            return SingleGameIpaBundlePayload.None;
        }
        var entry = row.Entry;
        var estimate = BuildPackageService.EstimatePayload(entry);
        SingleGameIpaUpdateFile? update = null;
        if (entry.Update is { } updateInfo && estimate.UpdateEligible)
        {
            update = new SingleGameIpaUpdateFile(
                _services.Workspace.UpdateCiaPath(entry.TitleID),
                updateInfo.UpdateTitleID,
                (int)Math.Min(int.MaxValue, updateInfo.Version),
                updateInfo.CiaBytes,
                updateInfo.CiaSha256);
        }
        var dlc = new List<SingleGameIpaDlcFile>();
        foreach (var item in entry.Dlc)
        {
            dlc.Add(new SingleGameIpaDlcFile(
                _services.Workspace.DlcCiaPath(entry.TitleID, item.DlcTitleID),
                item.DlcTitleID,
                (int)Math.Min(int.MaxValue, item.Version),
                item.CiaBytes,
                item.CiaSha256));
        }
        return new SingleGameIpaBundlePayload(update, dlc);
    }

    /// <summary>Remember/clear the pending "confirm the >4 GiB IPA export" state.</summary>
    private void SetPendingLargeIpa(string? titleId, string? savePath)
    {
        _pendingLargeIpaTitleId = titleId;
        _pendingLargeIpaSavePath = savePath;
        OnPropertyChanged(nameof(CanConfirmLargeIpaExport));
        RaiseCommandStates();
    }

    /// <summary>Library header confirm button: retry the pending large-IPA export.</summary>
    private async Task ConfirmLargeIpaExportAsync()
    {
        if (IsBusy || _pendingLargeIpaTitleId is not { } titleId)
        {
            return;
        }
        var row = Games.FirstOrDefault(game => string.Equals(game.TitleID, titleId, StringComparison.OrdinalIgnoreCase));
        var savePath = _pendingLargeIpaSavePath;
        SetPendingLargeIpa(null, null);
        if (row is null)
        {
            SetBuildPackageStatus(Loc.T("library.ipaExportFailed", "the game is no longer in the library"), warning: true);
            return;
        }
        await ExportIpaAsync(row, savePath, allowLargeIpa: true).ConfigureAwait(true);
    }

    /// <summary>Developer-only (`--ui-smoke`): deterministic Library rows for UI screenshots.</summary>
    public void SeedDeveloperSmokeFixtures(string fixtureDirectory)
    {
        Directory.CreateDirectory(fixtureDirectory);
        var packPath = Path.Combine(fixtureDirectory, "GamePack-smoke.dylib");
        var packBytes = new byte[] { 0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0 };
        File.WriteAllBytes(packPath, packBytes);
        var romPath = Path.Combine(fixtureDirectory, "Example Game.cci");
        File.WriteAllBytes(romPath, new byte[] { 0x4E, 0x43, 0x53, 0x44, 0, 0, 0, 0 });
        Games.Clear();
        var built = new LibraryEntry
        {
            TitleID = "0004000000055E00",
            DisplayName = "Example Game",
            DisplayNames = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                ["en"] = "Example Game",
                ["zh-Hans"] = "示例游戏",
            },
            Publisher = "Example Publisher",
            ProductCode = "CTR-P-EXMP",
            RomPath = romPath,
            PackageDir = fixtureDirectory,
            PackPath = packPath,
            Pack = new PackRecord(new string('a', 64), packBytes.Length, "macho"),
            State = "built",
        };
        // Dev-only: seed a real texture pack so the UI smoke screenshot exercises the
        // T-D2 coverage summary (duplicate hash + DDS + missing mapping => warning).
        try
        {
            var textureSource = Path.Combine(fixtureDirectory, "texture-pack-source");
            Directory.CreateDirectory(textureSource);
            var png = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAADElEQVR4nGNgGB4AAADIAAGtQHYiAAAAAElFTkSuQmCC");
            File.WriteAllBytes(Path.Combine(textureSource, "tex1_8x8_AAAAAAAAAAAAAAAA_0.png"), png);
            File.WriteAllBytes(Path.Combine(textureSource, "tex1_8x8_AAAAAAAAAAAAAAAA_1.png"), png);
            File.WriteAllBytes(Path.Combine(textureSource, "tex1_8x8_BBBBBBBBBBBBBBBB_2.png"), png);
            File.WriteAllBytes(Path.Combine(textureSource, "legacy.dds"), new byte[] { 1, 2, 3, 4 });
            File.WriteAllText(Path.Combine(textureSource, "pack.json"), """
                {"name":"Example Textures","options":{"flip_png_files":true},"textures":{"0x01":"tex1_8x8_AAAAAAAAAAAAAAAA_0.png","0x02":"missing.png"}}
                """);
            var imported = TexturePackService.ImportAsync(_services.Workspace.Root, built.TitleID, textureSource).GetAwaiter().GetResult();
            built.TexturePack = imported.Info;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or TexturePackException)
        {
            // Dev smoke fixtures must never fail the smoke run; the card just shows no pack.
        }
        // Dev-only: seed a valid cheat file so the context menu exposes Remove cheats and the
        // UI smoke screenshot/log exercises the new archive entry.
        try
        {
            var cheatSource = Path.Combine(fixtureDirectory, built.TitleID + ".txt");
            File.WriteAllText(cheatSource, "* Example smoke cheats\n[Smoke cheat]\n*by 3ds2apple smoke fixture\n00123456 00000001\n0012345A 00000002\n");
            CheatService.Import(_services.Workspace.Root, built.TitleID, "Example Game", cheatSource, overwrite: true);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or CheatException)
        {
            // Dev smoke fixtures must never fail the smoke run.
        }
        // Dev-only: one pending skin and a valid shared_font.bin so the context menu shows the
        // skin/font entries and the Remove variants.
        try
        {
            var skinSource = Path.Combine(fixtureDirectory, "Example.deltaskin");
            using (var archive = System.IO.Compression.ZipFile.Open(skinSource, System.IO.Compression.ZipArchiveMode.Create))
            {
                using (var entry = new StreamWriter(archive.CreateEntry("info.json").Open()))
                {
                    entry.Write("{\"name\":\"Example\",\"screens\":[]}");
                }
                using (var png = archive.CreateEntry("background.png").Open())
                {
                    png.Write(new byte[] { 0x89, 0x50, 0x4E, 0x47 });
                }
            }
            LauncherAssetService.ImportSkin(_services.Workspace.Root, skinSource, overwrite: true);
            var fontSource = Path.Combine(fixtureDirectory, "shared_font.bin");
            var font = new byte[LauncherAssetService.FontBytes];
            BitConverter.GetBytes((uint)2).CopyTo(font, 0);
            BitConverter.GetBytes((uint)1).CopyTo(font, 4);
            BitConverter.GetBytes((uint)0x2CD28C).CopyTo(font, 8);
            System.Text.Encoding.ASCII.GetBytes("CFNU").CopyTo(font, LauncherAssetService.FontHeaderSize);
            File.WriteAllBytes(fontSource, font);
            LauncherAssetService.ImportFont(_services.Workspace.Root, fontSource);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or LauncherAssetException)
        {
            // Dev smoke fixtures must never fail the smoke run.
        }
        // 0.5.1 card status demo: base title version 4.8.0 (raw 4224) is replaced by the
        // update's version 5.3.0 (raw 5168); the second card shows a base version + one DLC.
        built.TitleVersion = 4224;
        built.Update = new UpdatePackageInfo
        {
            BaseTitleID = built.TitleID,
            UpdateTitleID = "0004000E00055E00",
            Version = 5168,
            ContentCount = 2,
            CiaBytes = 1024,
        };
        var queued = new LibraryEntry
        {
            TitleID = "000400000011C500",
            DisplayName = "Second Example",
            DisplayNames = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                ["en"] = "Second Example",
                ["zh-Hans"] = "第二个示例",
            },
            Publisher = "Example Publisher",
            ProductCode = "CTR-P-EXM2",
            RomPath = Path.Combine(fixtureDirectory, "Second Example.cci"),
            PackageDir = fixtureDirectory,
            State = "queued",
            TitleVersion = 1024,
            Dlc =
            {
                new DlcPackageInfo
                {
                    BaseTitleID = "000400000011C500",
                    DlcTitleID = "0004008C0011C500",
                    Version = 0,
                    ContentCount = 1,
                    CiaFileName = "dlc.cia",
                    CiaBytes = 2048,
                },
            },
        };
        Games.Add(new GameRow(this, built));
        Games.Add(new GameRow(this, queued));
        OnPropertyChanged(nameof(IsLibraryEmpty));
        OnPropertyChanged(nameof(GameCountText));
        RaiseCommandStates();
    }

    /// <summary>Developer-only: open the export dialog for the first built smoke row.</summary>
    public void OpenExportDialogForSmoke()
    {
        var row = Games.FirstOrDefault(candidate => candidate.HasRealPack) ?? Games.FirstOrDefault();
        if (row is not null)
        {
            OpenExportDialog(row);
        }
    }

    /// <summary>Human-readable byte size for the export/import payload summaries.</summary>
    private static string FormatBytes(long bytes) => bytes switch
    {
        >= 1L << 30 => $"{bytes / (double)(1L << 30):0.00} GiB",
        >= 1L << 20 => $"{bytes / (double)(1L << 20):0.0} MiB",
        _ => $"{bytes} B",
    };

    private void SetBuildPackageStatus(string text, bool warning)
    {
        BuildPackageStatus = text;
        IsBuildPackageWarning = warning;
        HasBuildPackageStatus = !string.IsNullOrWhiteSpace(text);
        OnPropertyChanged(nameof(CanConfirmImportReplace));
        RaiseCommandStates();
    }

    /// <summary>Probe the local build recipe (toolchain ABI + versions) for the cache labels.</summary>
    private async Task ResolveBuildCompatibilityAsync()
    {
        try
        {
            _buildCompatibility = await _services.BuildCompatibility.ResolveAsync().ConfigureAwait(true);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            _buildCompatibility = null;
            Log("build compatibility probe failed: " + exception.Message);
        }
    }

    // --- deploy ------------------------------------------------------------

    public bool IsDeployEmpty => DeployGames.Count == 0;

    public int SelectedDeployCount => DeployGames.Count(row => row.IsSelected);

    public string DeploySelectedCountText => Loc.T("deploy.selectedCount", SelectedDeployCount, DeployGames.Count);

    public bool CanDeploy => !IsBusy && SelectedDeployCount > 0;

    /// <summary>True on the Linux launcher: platform-specific copy/controls are shown.</summary>
    public bool IsLinuxPlatform => LauncherPlatform.IsLinux;

    /// <summary>plumesign Apple ID account state (Linux); never contains the Apple ID.</summary>
    public string PlumesignAccountStatus
    {
        get => _plumesignAccountStatus;
        private set
        {
            if (SetProperty(ref _plumesignAccountStatus, value))
            {
                OnPropertyChanged(nameof(HasPlumesignAccountStatus));
            }
        }
    }

    public bool HasPlumesignAccountStatus => !string.IsNullOrWhiteSpace(_plumesignAccountStatus);

    public bool PlumesignAccountSignedIn
    {
        get => _plumesignAccountSignedIn;
        private set => SetProperty(ref _plumesignAccountSignedIn, value);
    }

    /// <summary>True when a previously composed/exported IPA still exists to re-sign.</summary>
    public bool CanRefreshSigning => !IsBusy && new SigningRefreshService(_services.Workspace).CanRefresh;

    public string RefreshSigningStatus
    {
        get => _refreshSigningStatus;
        private set
        {
            if (SetProperty(ref _refreshSigningStatus, value))
            {
                OnPropertyChanged(nameof(HasRefreshSigningStatus));
            }
        }
    }

    public bool HasRefreshSigningStatus => !string.IsNullOrWhiteSpace(_refreshSigningStatus);

    private void SetRefreshSigningStatus(string message)
    {
        RefreshSigningStatus = message;
        StatusText = message;
    }

    /// <summary>
    /// "Refresh signing": re-sign + overwrite-install the last composed/exported IPA
    /// with the existing plumber/Impactor path (free Apple ID 7-day renewal). It never
    /// rebuilds, recomposes or deletes the app; Documents and saves stay on the phone.
    /// </summary>
    public async Task RefreshSigningAsync()
    {
        if (IsBusy)
        {
            return;
        }
        var service = new SigningRefreshService(_services.Workspace);
        if (!service.CanRefresh)
        {
            SetRefreshSigningStatus(Loc.T("deploy.refreshSigningNoIpa"));
            Log("refresh signing skipped: " + Loc.T("deploy.refreshSigningNoIpa"));
            return;
        }
        _shell ??= await _services.LoadShellAsync().ConfigureAwait(true);
        if (_shell is null)
        {
            SetRefreshSigningStatus(Loc.T("deploy.refreshSigningFailed", L.DeployNeedShell));
            return;
        }
        var installer = _services.CreateShellInstallService();
        if (installer is null)
        {
            SetRefreshSigningStatus(Loc.T("deploy.refreshSigningNoInstaller"));
            return;
        }
        SetBusy(true, Loc.T("deploy.refreshSigningRunning"));
        SetRefreshSigningStatus(Loc.T("deploy.refreshSigningRunning"));
        try
        {
            var outcome = await service.RefreshAsync(
                installer,
                _shell,
                _services.ShellDirectory,
                _device?.Udid,
                line => Log("[refresh] " + line)).ConfigureAwait(true);
            if (outcome.Installed)
            {
                SetRefreshSigningStatus(Loc.T("deploy.refreshSigningDone"));
                Log("refresh signing: re-signed " + (outcome.IpaPath ?? "the last IPA") + " in place; app data kept");
            }
            else
            {
                SetRefreshSigningStatus(Loc.T("deploy.refreshSigningFailed", outcome.Error ?? "unknown error"));
                Log("refresh signing failed: " + (outcome.Error ?? "unknown error"));
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            SetRefreshSigningStatus(Loc.T("deploy.refreshSigningFailed", exception.Message));
            Log("refresh signing failed: " + exception.Message);
        }
        finally
        {
            SetBusy(false, Loc.T("status.ready"));
        }
    }

    public string DeployState => _deployState;

    public string DeployStateLabel => _deployState switch
    {
        "running" => Loc.T("deploy.state.running"),
        "done" => Loc.T("deploy.state.done"),
        "failed" => Loc.T("deploy.state.failed"),
        "cancelled" => Loc.T("deploy.state.cancelled"),
        _ => Loc.T("deploy.state.idle"),
    };

    public bool IsDeployIdle => _deployState == "idle";

    public bool IsDeployRunning => _deployState == "running";

    public bool IsDeployDone => _deployState == "done";

    public bool IsDeployFailed => _deployState == "failed";

    public bool IsDeployCancelled => _deployState == "cancelled";

    /// <summary>True while the running deploy can still be stopped (no stop requested yet).</summary>
    public bool CanStopDeploy => _deployState == "running" && _deployCancellation is { IsCancellationRequested: false };

    /// <summary>True while a deploy task is in flight; the window close handler waits on it.</summary>
    public bool HasRunningDeploy => _deployCompletion is not null;

    /// <summary>True while any tool-spawning operation runs (deploy, Library build or import).</summary>
    public bool HasActiveWork => HasRunningDeploy || IsLibraryBuildRunning || IsImportRunning;

    /// <summary>"n of 5 prerequisites ready" (or a checking label before the first probe).</summary>
    public string DeployPrereqSummary => DeployPrerequisites.Count == 0
        ? L.ReadinessStatusChecking
        : L.DeployPrereqSummary(DeployPrerequisites.Count(row => row.IsReady), DeployPrerequisites.Count);

    public string DeployMessage { get => _deployMessage; private set => SetProperty(ref _deployMessage, value); }

    public string DeployStepName { get => _deployStepName; private set => SetProperty(ref _deployStepName, value); }

    public string DeployErrorTitle { get => _deployErrorTitle; private set => SetProperty(ref _deployErrorTitle, value); }

    public string DeployErrorDetail { get => _deployErrorDetail; private set => SetProperty(ref _deployErrorDetail, value); }

    public string DeployErrorFix { get => _deployErrorFix; private set => SetProperty(ref _deployErrorFix, value); }

    public string DeviceStatus { get => _deviceStatus; private set => SetProperty(ref _deviceStatus, value); }

    public string ShellStatus { get => _shellStatus; private set => SetProperty(ref _shellStatus, value); }

    public string InstalledStatus { get => _installedStatus; private set => SetProperty(ref _installedStatus, value); }

    /// <summary>Device-aware Deploy lines: installed app version/package, installed game data, plan.</summary>
    public string DeviceAppStatus { get => _deviceAppStatus; private set => SetProperty(ref _deviceAppStatus, value); }

    public string DeviceGamesStatus { get => _deviceGamesStatus; private set => SetProperty(ref _deviceGamesStatus, value); }

    public string DeployPlanStatus
    {
        get => _deployPlanStatus;
        private set
        {
            if (SetProperty(ref _deployPlanStatus, value))
            {
                OnPropertyChanged(nameof(HasDeployPlanStatus));
            }
        }
    }

    public bool HasDeployPlanStatus => !string.IsNullOrWhiteSpace(_deployPlanStatus);

    /// <summary>Games that only exist on the phone (not in this library): data kept, app entry at risk.</summary>
    public string DeviceOrphanStatus
    {
        get => _deviceOrphanStatus;
        private set
        {
            if (SetProperty(ref _deviceOrphanStatus, value))
            {
                OnPropertyChanged(nameof(HasDeviceOrphans));
            }
        }
    }

    public bool HasDeviceOrphans => !string.IsNullOrWhiteSpace(_deviceOrphanStatus);

    public string OrphanedGamesWarning { get => _orphanedGamesWarning; private set => SetProperty(ref _orphanedGamesWarning, value); }

    public bool HasOrphanedGamesBlock
    {
        get => _hasOrphanedGamesBlock;
        private set
        {
            if (SetProperty(ref _hasOrphanedGamesBlock, value))
            {
                OnPropertyChanged(nameof(CanConfirmOrphanedDeploy));
                RaiseCommandStates();
            }
        }
    }

    /// <summary>True when the blocked-update confirmation button can run.</summary>
    public bool CanConfirmOrphanedDeploy => _hasOrphanedGamesBlock && !IsBusy && SelectedDeployCount > 0;

    public void OnDeploySelectionChanged()
    {
        OnPropertyChanged(nameof(SelectedDeployCount));
        OnPropertyChanged(nameof(DeploySelectedCountText));
        OnPropertyChanged(nameof(CanDeploy));
        RaiseCommandStates();
    }

    private void SetAllSelected(bool selected)
    {
        foreach (var row in DeployGames)
        {
            row.IsSelected = selected;
        }
        OnDeploySelectionChanged();
    }

    private void RebuildDeploySteps()
    {
        var kinds = new (DeployStepKind Kind, string Label)[]
        {
            (DeployStepKind.Build, L.DeployStepBuild),
            (DeployStepKind.Compose, L.DeployStepCompose),
            (DeployStepKind.Install, L.DeployStepInstall),
            (DeployStepKind.Push, L.DeployStepPush),
            (DeployStepKind.Verify, L.DeployStepVerify),
        };
        DeploySteps.Clear();
        foreach (var (kind, label) in kinds)
        {
            DeploySteps.Add(new DeployStepRow(kind, label));
        }
        OnPropertyChanged(nameof(DeploySteps));
    }

    private void ResetDeploySteps()
    {
        foreach (var row in DeploySteps)
        {
            row.Update(DeployStepStatus.Pending, string.Empty);
        }
    }

    private void SetDeployRunning()
    {
        _deployState = "running";
        DeployMessage = string.Empty;
        DeployStepName = string.Empty;
        DeployErrorTitle = string.Empty;
        DeployErrorDetail = string.Empty;
        DeployErrorFix = string.Empty;
        DeployPlanStatus = string.Empty;
        HasOrphanedGamesBlock = false;
        OrphanedGamesWarning = string.Empty;
        ProgressValue = 0;
        OnPropertyChanged(nameof(DeployState));
        OnPropertyChanged(nameof(DeployStateLabel));
        OnPropertyChanged(nameof(IsDeployIdle));
        OnPropertyChanged(nameof(IsDeployRunning));
        OnPropertyChanged(nameof(IsDeployDone));
        OnPropertyChanged(nameof(IsDeployFailed));
        OnPropertyChanged(nameof(IsDeployCancelled));
        RaiseCommandStates();
    }

    public async Task RunDeployAsync(bool acceptOrphaned = false)
    {
        if (IsBusy)
        {
            return;
        }
        var selected = DeployGames.Where(row => row.IsSelected).Select(row => row.Entry).ToList();
        if (selected.Count == 0)
        {
            DeployMessage = Loc.T("deploy.needSelection");
            OnPropertyChanged(nameof(DeployMessage));
            StatusText = Loc.T("deploy.needSelection");
            return;
        }
        // The launcher pushes its own cheat files into Documents/Cheats/<TITLEID>.txt during
        // deploy; ask before replacing a file that may already exist on the phone.
        var cheatGames = selected.Count(entry => CheatService.Find(_services.Workspace.Root, entry.TitleID) is not null);
        if (cheatGames > 0 && CheatPushConfirmationRequested is { } confirmCheats)
        {
            if (!await confirmCheats(cheatGames).ConfigureAwait(true))
            {
                DeployMessage = Loc.T("deploy.cheats.cancelled");
                OnPropertyChanged(nameof(DeployMessage));
                StatusText = Loc.T("deploy.cheats.cancelled");
                return;
            }
        }
        var pendingSkinCount = LauncherAssetService.FindPendingSkins(_services.Workspace.Root).Count;
        var hasFont = LauncherAssetService.FindFont(_services.Workspace.Root) is not null;
        if ((pendingSkinCount > 0 || hasFont) && LauncherAssetsPushConfirmationRequested is { } confirmAssets)
        {
            if (!await confirmAssets(pendingSkinCount, hasFont).ConfigureAwait(true))
            {
                DeployMessage = Loc.T("deploy.assets.cancelled");
                OnPropertyChanged(nameof(DeployMessage));
                StatusText = Loc.T("deploy.assets.cancelled");
                return;
            }
        }
        _shell ??= await _services.LoadShellAsync().ConfigureAwait(true);
        if (_shell is null)
        {
            SetDeployFailed(DeployStepKind.Compose, "shell_missing", L.DeployNeedShell, L.DeployToolchainFix);
            return;
        }
        var orchestrator = _services.CreateDeployOrchestrator(_shell);
        ResetDeploySteps();
        SetDeployRunning();
        Log("[deploy] hardware: " + _hardware.Describe());
        SetBusy(true, L.DeployRunning);
        var cancellation = new CancellationTokenSource();
        var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        _deployCancellation = cancellation;
        _deployCompletion = completion;
        RaiseCommandStates();
        try
        {
            var templateIpa = Path.Combine(_services.ShellDirectory, _shell.FileName);
            var request = new DeployRequest(
                selected.Select(entry => entry.TitleID).ToList(),
                templateIpa,
                BundleIdOverride: null,
                DeviceUdid: _device?.Udid,
                RebuildExistingPacks: false,
                AcceptOrphanedGames: acceptOrphaned);
            var progress = new Progress<DeployProgress>(ApplyDeployProgress);
            var outcome = await orchestrator.RunAsync(request, progress, line => Log("[deploy] " + line), cancellation.Token).ConfigureAwait(true);
            ApplyDeployOutcome(outcome);
        }
        catch (OperationCanceledException)
        {
            // The orchestrator normally turns a stop into a Cancelled outcome; this is the
            // belt-and-braces path if a stage throws directly.
            Log("deploy stopped: the running step observed the stop request.");
            ApplyDeployCancelled();
        }
        catch (Exception exception)
        {
            Log("deploy crashed: " + exception.Message);
            SetDeployFailed(DeployStepKind.Build, "deploy_exception", exception.Message, L.DeployFailedHelp);
        }
        finally
        {
            _deployCancellation = null;
            cancellation.Dispose();
            completion.TrySetResult();
            _deployCompletion = null;
            SetBusy(false, Loc.T("status.ready"));
            await RefreshLibraryAsync().ConfigureAwait(true);
            await RefreshStatusAsync().ConfigureAwait(true);
            await RefreshDeployPrerequisitesAsync().ConfigureAwait(true);
        }
    }

    private void ApplyDeployProgress(DeployProgress progress)
    {
        var row = DeploySteps.FirstOrDefault(step => step.Kind == progress.Step);
        row?.Update(progress.Status, progress.Message);
        if (progress.Percent is { } percent)
        {
            ProgressValue = Math.Clamp(percent, 0, 100);
        }
        if (row is not null)
        {
            DeployStepName = row.Label + " · " + progress.Message;
        }
        if (progress.Status == DeployStepStatus.Failed)
        {
            DeployErrorDetail = progress.Message;
            OnPropertyChanged(nameof(DeployErrorDetail));
        }
    }

    private void ApplyDeployOutcome(DeployOutcome outcome)
    {
        foreach (var game in outcome.Games)
        {
            var row = DeployGames.FirstOrDefault(item => string.Equals(item.TitleID, game.TitleID, StringComparison.OrdinalIgnoreCase));
            row?.Refresh();
        }
        if (outcome.Cancelled)
        {
            ApplyDeployCancelled();
            return;
        }
        if (outcome.Success)
        {
            _deployState = "done";
            ProgressValue = 100;
            DeployMessage = L.DeployDoneBody;
            DeployStepName = string.Empty;
            DeployErrorTitle = string.Empty;
            DeployErrorDetail = string.Empty;
            DeployErrorFix = string.Empty;
            StatusText = L.DeployDoneTitle;
            Log("deploy done: " + L.DeployDoneTitle + (outcome.ComposedIpaPath is null ? string.Empty : " (" + outcome.ComposedIpaPath + ")"));
            SigningRefreshService.RecordInstallableIpa(_services.Workspace, outcome.ComposedIpaPath);
            OnPropertyChanged(nameof(CanRefreshSigning));
            RaiseCommandStates();
            DeployPlanStatus = outcome.DeviceSummary is { } deviceSummary
                ? LocalizeDeployMode(deviceSummary.Mode, deviceSummary.IpaGameCount, deviceSummary.PushedGameCount)
                : string.Empty;
            HasOrphanedGamesBlock = false;
            OrphanedGamesWarning = string.Empty;
        }
        else if (outcome.ErrorCode == "orphaned_games_need_confirmation"
                 && outcome.OrphanedGames is { Count: > 0 } orphaned)
        {
            // Explicit confirmation required: the update would remove these games' app entries
            // (their GameRom/saves stay in Documents; nothing is deleted).
            HasOrphanedGamesBlock = true;
            OrphanedGamesWarning = Loc.T("deploy.orphans.blockedDetail", orphaned.Count,
                string.Join(", ", orphaned.Select(game => game.Describe())));
            SetDeployFailed(
                outcome.FailedStep ?? DeployStepKind.Install,
                outcome.ErrorCode!,
                L.DeployOrphansBlockedTitle,
                L.DeployOrphansConfirmHint);
            DeployErrorDetail = OrphanedGamesWarning;
            OnPropertyChanged(nameof(DeployErrorDetail));
            StatusText = L.DeployFailedTitle;
            Log("deploy paused for confirmation: " + orphaned.Count + " phone-only game(s) would lose their app entries: "
                + string.Join(", ", orphaned.Select(game => game.Describe())));
        }
        else
        {
            HasOrphanedGamesBlock = false;
            OrphanedGamesWarning = string.Empty;
            var failedStep = outcome.FailedStep is { } kind ? DeploySteps.FirstOrDefault(step => step.Kind == kind) : null;
            var stepLabel = failedStep?.Label ?? Loc.T("deploy.state.failed");
            SetDeployFailed(
                outcome.FailedStep ?? DeployStepKind.Build,
                outcome.ErrorCode ?? "deploy_failed",
                Loc.T("deploy.failedAt", stepLabel) + " — " + (outcome.ErrorMessage ?? "unknown error"),
                outcome.ErrorFix ?? L.DeployFailedHelp);
            StatusText = L.DeployFailedTitle;
        }
        OnPropertyChanged(nameof(DeployState));
        OnPropertyChanged(nameof(DeployStateLabel));
        OnPropertyChanged(nameof(IsDeployIdle));
        OnPropertyChanged(nameof(IsDeployRunning));
        OnPropertyChanged(nameof(IsDeployDone));
        OnPropertyChanged(nameof(IsDeployFailed));
        OnPropertyChanged(nameof(IsDeployCancelled));
        OnPropertyChanged(nameof(DeployMessage));
        OnPropertyChanged(nameof(DeployStepName));
        RaiseCommandStates();
    }

    private void SetDeployFailed(DeployStepKind step, string code, string message, string fix)
    {
        _deployState = "failed";
        var row = DeploySteps.FirstOrDefault(item => item.Kind == step);
        row?.Update(DeployStepStatus.Failed, message);
        DeployErrorTitle = L.DeployFailedTitle;
        DeployErrorDetail = message;
        DeployErrorFix = fix;
        DeployMessage = L.DeployFailedHelp;
        DeployStepName = row is null ? step.ToString() : row.Label;
        Log($"deploy failed ({code}) at {DeployStepName}: {message}");
        OnPropertyChanged(nameof(DeployState));
        OnPropertyChanged(nameof(DeployStateLabel));
        OnPropertyChanged(nameof(IsDeployIdle));
        OnPropertyChanged(nameof(IsDeployRunning));
        OnPropertyChanged(nameof(IsDeployDone));
        OnPropertyChanged(nameof(IsDeployFailed));
        OnPropertyChanged(nameof(IsDeployCancelled));
        OnPropertyChanged(nameof(DeployMessage));
        OnPropertyChanged(nameof(DeployStepName));
        OnPropertyChanged(nameof(DeployErrorTitle));
        OnPropertyChanged(nameof(DeployErrorDetail));
        OnPropertyChanged(nameof(DeployErrorFix));
        RaiseCommandStates();
    }

    /// <summary>Stop the running deploy: cancel the current stage and terminate its process tree.</summary>
    public void StopDeploy()
    {
        var cancellation = _deployCancellation;
        if (cancellation is null || cancellation.IsCancellationRequested)
        {
            return;
        }
        Log("deploy: stop requested; cancelling the running step and terminating its tool processes.");
        DeployMessage = L.DeployStopping;
        OnPropertyChanged(nameof(DeployMessage));
        StatusText = L.DeployStopping;
        cancellation.Cancel();
        RaiseCommandStates();
    }

    /// <summary>Show the stopped state and let the user deploy again; built packs stay cached.</summary>
    private void ApplyDeployCancelled()
    {
        _deployState = "cancelled";
        ProgressValue = 0;
        DeployMessage = L.DeployCancelledBody;
        DeployStepName = string.Empty;
        DeployErrorTitle = string.Empty;
        DeployErrorDetail = string.Empty;
        DeployErrorFix = string.Empty;
        foreach (var row in DeploySteps)
        {
            if (row.IsRunning)
            {
                row.Update(DeployStepStatus.Cancelled, string.Empty);
            }
        }
        StatusText = L.DeployCancelledTitle;
        Log("deploy cancelled: the running step was stopped and its tool process trees were terminated. Built GamePacks are kept; press Deploy selected to start again.");
        OnPropertyChanged(nameof(DeployState));
        OnPropertyChanged(nameof(DeployStateLabel));
        OnPropertyChanged(nameof(IsDeployIdle));
        OnPropertyChanged(nameof(IsDeployRunning));
        OnPropertyChanged(nameof(IsDeployDone));
        OnPropertyChanged(nameof(IsDeployFailed));
        OnPropertyChanged(nameof(IsDeployCancelled));
        OnPropertyChanged(nameof(DeployMessage));
        OnPropertyChanged(nameof(DeployStepName));
        OnPropertyChanged(nameof(DeployErrorTitle));
        OnPropertyChanged(nameof(DeployErrorDetail));
        OnPropertyChanged(nameof(DeployErrorFix));
        RaiseCommandStates();
    }

    /// <summary>
    /// Window-close cleanup: cancel a running deploy, wait for the orchestrator to unwind
    /// (ProcessRunner kills the running stage's process tree), then force-kill any tool
    /// process tree that is still tracked. The window only closes after this finishes.
    /// </summary>
    public async Task ShutdownAsync(TimeSpan timeout)
    {
        var completion = _deployCompletion;
        if (completion is null)
        {
            LauncherProcessRegistry.KillAll(new ProcessTreeKiller(), Log);
            return;
        }
        Log("shutdown: stopping the running deploy before exit.");
        StopDeploy();
        var finished = await Task.WhenAny(completion.Task, Task.Delay(timeout)).ConfigureAwait(true) == completion.Task;
        if (!finished)
        {
            Log("shutdown: the deploy did not stop within " + (int)timeout.TotalSeconds + "s; terminating the remaining tool process trees.");
        }
        var killed = LauncherProcessRegistry.KillAll(new ProcessTreeKiller(), Log);
        if (killed > 0)
        {
            Log("shutdown: terminated " + killed + " remaining tool process tree(s).");
        }
        if (!finished)
        {
            await Task.WhenAny(completion.Task, Task.Delay(TimeSpan.FromSeconds(5))).ConfigureAwait(true);
        }
    }

    // --- settings / status -------------------------------------------------

    /// <summary>
    /// Automatic readiness self-check. Called once at startup and again when the user clicks
    /// the status light. A failed probe turns the light red; it never breaks the UI.
    /// </summary>
    public async Task RefreshStatusAsync()
    {
        SetReadinessState("checking");
        try
        {
            var readiness = await _services.CheckAsync().ConfigureAwait(true);
            Tools.Clear();
            foreach (var tool in readiness.Tools)
            {
                Tools.Add(new ToolRow(tool.Name, tool.State, tool.Message));
            }
            var missing = Tools.Where(tool => !tool.Ready).ToList();
            _readinessDetail = BuildReadinessDetail(readiness.Summary);
            OnPropertyChanged(nameof(ReadinessDetail));
            SetReadinessState(missing.Count == 0 ? "ready" : "failed");
            Log("readiness: " + readiness.Summary);
            foreach (var tool in missing)
            {
                Log($"readiness detail: {tool.Name} = {tool.State} — {tool.Message}");
            }
        }
        catch (Exception exception)
        {
            _readinessDetail = Loc.T("readiness.status.failed") + ": " + exception.Message;
            OnPropertyChanged(nameof(ReadinessDetail));
            SetReadinessState("failed");
            Log("status check failed: " + exception.Message);
        }
        if (IsLinuxPlatform)
        {
            await RefreshPlumesignAccountAsync().ConfigureAwait(true);
        }
    }

    private string BuildReadinessDetail(string summary)
    {
        var lines = new List<string> { summary };
        foreach (var tool in Tools)
        {
            lines.Add($"{tool.Name}: {tool.StateLabel}" + (string.IsNullOrWhiteSpace(tool.Message) ? string.Empty : " — " + tool.Message));
        }
        lines.Add(Loc.T("readiness.status.retryHint"));
        return string.Join(Environment.NewLine, lines);
    }

    private void SetReadinessState(string state)
    {
        _readinessState = state;
        OnPropertyChanged(nameof(IsReadinessReady));
        OnPropertyChanged(nameof(IsReadinessFailed));
        OnPropertyChanged(nameof(IsReadinessChecking));
        OnPropertyChanged(nameof(ReadinessLabel));
    }

    /// <summary>
    /// Refresh the five Deploy prerequisites. Runs at startup, every time the Deploy page
    /// opens and from the panel's Refresh status button; concurrent calls share one run.
    /// </summary>
    public Task RefreshDeployPrerequisitesAsync()
    {
        if (_prerequisiteRefresh is { IsCompleted: false })
        {
            return _prerequisiteRefresh;
        }
        _prerequisiteRefresh = RefreshDeployPrerequisitesCoreAsync();
        return _prerequisiteRefresh;
    }

    private async Task RefreshDeployPrerequisitesCoreAsync()
    {
        try
        {
            var report = await _services.CheckDeployPrerequisitesAsync().ConfigureAwait(true);
            DeployPrerequisites.Clear();
            foreach (var prerequisite in report.Prerequisites)
            {
                DeployPrerequisites.Add(new DeployPrerequisiteRow(prerequisite, L));
            }
            OnPropertyChanged(nameof(DeployPrereqSummary));
            Log(report.AllReady
                ? "deploy prerequisites: all 5 ready"
                : "deploy prerequisites red: " + string.Join(", ", report.Blocked.Select(item => item.Kind + (string.IsNullOrWhiteSpace(item.Detail) ? string.Empty : " (" + item.Detail + ")"))));
            await RefreshDeviceDeployStateAsync().ConfigureAwait(true);
        }
        catch (Exception exception)
        {
            Log("deploy prerequisite check failed: " + exception.Message);
        }
    }

    /// <summary>
    /// Read the connected phone's app identity, installed game data and deploy marker and show
    /// what the next Deploy would do. Best-effort: without a phone, devpush or shell template the
    /// lines are cleared; the deploy steps still report any real failure.
    /// </summary>
    private async Task RefreshDeviceDeployStateAsync()
    {
        if (!IsDeploySection)
        {
            return;
        }
        try
        {
            _shell ??= await _services.LoadShellAsync().ConfigureAwait(true);
            var inspector = _services.CreateDeviceDeployInspector();
            if (_shell is null || inspector is null)
            {
                DeviceAppStatus = string.Empty;
                DeviceGamesStatus = string.Empty;
                DeployPlanStatus = string.Empty;
                DeviceOrphanStatus = string.Empty;
                return;
            }
            var selected = DeployGames.Where(row => row.IsSelected).Select(row => row.Entry).ToList();
            var bundleId = _services.Workspace.State.InstalledBundleId ?? _shell.BundleId;
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
            var device = await inspector.InspectAsync(
                new DeviceDeployInspectRequest(
                    bundleId,
                    _device?.Udid ?? _services.Workspace.State.LastDeviceUdid,
                    selected.Select(entry => entry.TitleID).ToList()),
                line => Log("[device] " + line),
                timeout.Token).ConfigureAwait(true);
            var expected = _services.ResolveExpectedAppPackageVersion(_shell);
            DeviceAppStatus = device.App.Installed
                ? Loc.T("deploy.deviceapp.version",
                    string.IsNullOrWhiteSpace(device.App.ShortVersion) ? Loc.T("deploy.deviceapp.unknown") : device.App.ShortVersion,
                    string.IsNullOrWhiteSpace(device.App.PackageVersion) ? Loc.T("deploy.deviceapp.unknown") : device.App.PackageVersion,
                    expected)
                : L.DeployDeviceAppNotInstalled;
            var installedCount = device.InstalledGameTitleIds.Count;
            DeviceGamesStatus = installedCount == 0
                ? L.DeployDeviceGamesNone
                : Loc.T("deploy.devicegames.some", installedCount,
                    selected.Count(entry => DeviceDeployPlanner.IsDataCurrent(device, entry, LocalRomBytes(entry))), selected.Count);
            var orphans = DeviceDeployPlanner.FindOrphanedInstalledGames(
                device,
                _services.Workspace.State.Games,
                titleId => _services.Workspace.Find(titleId) is { } orphanEntry && LocalRomBytes(orphanEntry) is not null);
            DeviceOrphanStatus = orphans.Count == 0
                ? string.Empty
                : Loc.T("deploy.orphans.summary", orphans.Count,
                    string.Join(", ", orphans.Select(game => game.Describe())));
            if (selected.Count == 0)
            {
                DeployPlanStatus = string.Empty;
            }
            else
            {
                var decision = DeviceDeployPlanner.Decide(device, expected, selected, _services.Workspace.State.Games,
                    titleId =>
                    {
                        var entry = _services.Workspace.Find(titleId);
                        return entry is null ? (long?)null : LocalRomBytes(entry);
                    });
                DeployPlanStatus = LocalizeDeployMode(decision.Mode, decision.IpaGames.Count, decision.PushGames.Count)
                    + (decision.Mode is DeviceDeployMode.Reinstall && orphans.Count > 0
                        ? " " + Loc.T("deploy.orphans.planSuffix", orphans.Count)
                        : string.Empty);
            }
        }
        catch (Exception error) when (error is LauncherToolException or IOException or UnauthorizedAccessException or OperationCanceledException)
        {
            DeviceAppStatus = Loc.T("deploy.deviceapp.unavailable");
            DeviceGamesStatus = string.Empty;
            DeployPlanStatus = string.Empty;
            DeviceOrphanStatus = string.Empty;
            Log("device deploy state unavailable: " + (error is LauncherToolException tool ? tool.Code + ": " + tool.Message : error.Message));
        }
    }

    private string LocalizeDeployMode(DeviceDeployMode mode, int ipaGames, int pushGames) => mode switch
    {
        DeviceDeployMode.FullInstall => Loc.T("deploy.mode.full", pushGames),
        DeviceDeployMode.Reinstall => Loc.T("deploy.mode.reinstall", ipaGames, pushGames),
        DeviceDeployMode.PushOnly => Loc.T("deploy.mode.push", pushGames),
        _ => Loc.T("deploy.mode.uptodate"),
    };

    /// <summary>Local ROM size for the "n of m current" line (cheap; never reads the file).</summary>
    private long? LocalRomBytes(LibraryEntry entry)
    {
        try
        {
            // For a .32a-imported game this is the embedded GameRom size, not the archive.
            return GameRomResolver.Resolve(entry, RomCacheDirectory, out _)?.Bytes;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return null;
        }
    }

    private void RefreshDeployPrerequisiteLabels()
    {
        foreach (var row in DeployPrerequisites)
        {
            row.RefreshLabels(L);
        }
        OnPropertyChanged(nameof(DeployPrereqSummary));
    }

    private async Task RefreshDevicesAsync()
    {
        SetBusy(true, Loc.T("status.devices"));
        try
        {
            List<DeviceInfo> devices = new();
            if (_services.DevPush is { } devPush)
            {
                devices = (await devPush.DevicesAsync().ConfigureAwait(true)).ToList();
            }
            else if (_services.Mux is { } mux)
            {
                var muxDevices = await mux.ListDevicesAsync().ConfigureAwait(true);
                devices = muxDevices.Select(device => new DeviceInfo(device.Udid, null, null, null, device.ConnectionType, Paired: true)).ToList();
            }
            _device = devices.FirstOrDefault();
            // Non-identifying device row: the UDID stays internal (deploy commands only).
            DeviceStatus = _device is null
                ? L.DeployDeviceNone
                : Loc.T("deploy.device", Privacy.DescribeDevice(_device.Model, _device.Connection, _device.IosVersion));
            _services.Workspace.State.LastDeviceUdid = _device?.Udid;
            _services.Workspace.SaveState();
            Log(DeviceStatus);
        }
        catch (LauncherToolException error)
        {
            DeviceStatus = Loc.T("status.deviceRefreshFailed", $"{error.Code}: {error.Message}" + (error.Hint is null ? string.Empty : " — " + error.Hint));
            Log(DeviceStatus);
        }
        catch (Exception exception)
        {
            DeviceStatus = Loc.T("status.deviceRefreshFailed", exception.Message);
            Log(DeviceStatus);
        }
        finally
        {
            SetBusy(false, Loc.T("status.ready"));
        }
    }

    private void UpdateShellStatus()
    {
        InstalledStatus = _services.Workspace.State.InstalledAt is null
            ? L.DeployNotInstalled
            : Loc.T("deploy.installed", _services.Workspace.State.InstalledBundleId ?? L.CommonNone) + " · " + Loc.T("settings.bundleId", _services.Workspace.State.InstalledBundleId ?? L.CommonNone);
        if (_shell is null)
        {
            ShellStatus = Loc.T("shell.missing");
            return;
        }
        var verification = _shell.Verify(_services.ShellDirectory);
        if (!verification.Ok)
        {
            ShellStatus = Loc.T("shell.invalid", verification.Error ?? string.Empty);
            return;
        }
        var compatibility = ShellTemplateRules.ValidateManifest(_shell);
        if (!compatibility.Ok)
        {
            ShellStatus = Loc.T("shell.rejected", compatibility.Error ?? string.Empty, compatibility.Fix ?? string.Empty);
            return;
        }
        ShellStatus = Loc.T("shell.pending", _shell.Version, _shell.BundleId);
    }

    public string InstalledBundleIdLine => _services.Workspace.State.InstalledAt is null
        ? L.DeployNotInstalled
        : Loc.T("settings.bundleId", _services.Workspace.State.InstalledBundleId ?? L.CommonNone);

    // --- navigation / language --------------------------------------------

    public void ShowLibrary()
    {
        _section = "library";
        _showSettings = false;
        RaiseViewState();
    }

    public void ShowDeploy()
    {
        _section = "deploy";
        _showSettings = false;
        RaiseViewState();
        // Re-probe every time the user opens Deploy: the phone may have been plugged in since.
        _ = RefreshDeployPrerequisitesAsync();
    }

    public void OpenSettings()
    {
        _showSettings = true;
        RaiseViewState();
    }

    public void CloseSettings()
    {
        _showSettings = false;
        RaiseViewState();
    }

    public void ToggleDiagnostics()
    {
        _showDiagnostics = !_showDiagnostics;
        OnPropertyChanged(nameof(ShowDiagnostics));
        OnPropertyChanged(nameof(DiagnosticsToggleLabel));
    }

    /// <summary>Developer-only `--ui-smoke` hook: render the Deploy page in its running state.</summary>
    internal void ShowDeployRunningForSmoke()
    {
        SetDeployRunning();
        // A live (never cancelled) source keeps the Stop button enabled in the capture;
        // this is a screenshot-only hook and no deploy task exists.
        _deployCancellation = new CancellationTokenSource();
        SetBusy(true, L.DeployRunning);
        RaiseCommandStates();
        ProgressValue = 46;
        foreach (var row in DeploySteps)
        {
            switch (row.Kind)
            {
                case DeployStepKind.Build:
                    row.Update(DeployStepStatus.Succeeded, "GamePack ready");
                    break;
                case DeployStepKind.Compose:
                    row.Update(DeployStepStatus.Succeeded, "Verified 1 pack + schema-2 catalogue");
                    break;
                case DeployStepKind.Install:
                    row.Update(DeployStepStatus.Running, "Signing and installing the app with the bundled Impactor/plumesign…");
                    break;
            }
        }
        DeployStepName = DeploySteps.FirstOrDefault(row => row.IsRunning)?.Label ?? string.Empty;
    }

    /// <summary>Developer-only `--ui-smoke` hook: render the stopped Deploy state and its banner.</summary>
    internal void ShowDeployCancelledForSmoke() => ApplyDeployCancelled();

    public void ToggleDeployLog()
    {
        _showDeployLog = !_showDeployLog;
        OnPropertyChanged(nameof(ShowDeployLog));
        OnPropertyChanged(nameof(DeployLogToggleLabel));
    }

    private void RaiseViewState()
    {
        OnPropertyChanged(nameof(IsLibrarySection));
        OnPropertyChanged(nameof(IsDeploySection));
        OnPropertyChanged(nameof(ShowSettings));
    }

    public LanguageChoice? SelectedLanguage
    {
        get => _selectedLanguage;
        set
        {
            if (value is null || value.Preference == _languagePreference)
            {
                return;
            }
            ApplyLanguagePreference(value.Preference, persist: true);
        }
    }

    /// <summary>Build the language items once; a later switch refreshes their labels in place.</summary>
    private void RebuildLanguageOptions()
    {
        LanguageOptions.Clear();
        foreach (var choice in LanguageChoices.Create(Loc.CurrentTag))
        {
            LanguageOptions.Add(choice);
        }
        _selectedLanguage = LanguageOptions.FirstOrDefault(option => option.Preference == _languagePreference) ?? LanguageOptions.FirstOrDefault();
        OnPropertyChanged(nameof(SelectedLanguage));
    }

    public void ApplyLanguagePreference(UiLanguagePreference preference, bool persist)
    {
        _languagePreference = preference;
        Loc.ApplyPreference(preference, CultureInfo.CurrentUICulture.Name);
        if (persist)
        {
            _services.Workspace.State.Language = LanguageCatalog.PreferenceKey(preference);
            _services.Workspace.SaveState();
        }
        L = new LocalizedText();
        RefreshAotOptLevelOptions();
        OnPropertyChanged(nameof(AotOptLevelOptionLabels));
        OnPropertyChanged(nameof(SelectedAotOptLevelOption));
        RefreshUpdateLabels();
        // Refresh the labels IN PLACE: replacing the ComboBox items would drop the selected
        // item object and leave the language box blank after a switch (task-20 L3).
        LanguageChoices.RefreshLabels(LanguageOptions, Loc.CurrentTag);
        if (_selectedLanguage is null || _selectedLanguage.Preference != preference)
        {
            _selectedLanguage = LanguageOptions.FirstOrDefault(option => option.Preference == preference) ?? LanguageOptions.FirstOrDefault();
            OnPropertyChanged(nameof(SelectedLanguage));
        }
        foreach (var row in Games)
        {
            row.Refresh();
        }
        foreach (var row in DeployGames)
        {
            row.Refresh();
        }
        var stepLabels = new[]
        {
            L.DeployStepBuild, L.DeployStepCompose, L.DeployStepInstall, L.DeployStepPush, L.DeployStepVerify,
        };
        for (var index = 0; index < DeploySteps.Count && index < stepLabels.Length; index++)
        {
            DeploySteps[index].Label = stepLabels[index];
            DeploySteps[index].RefreshLabels();
        }
        foreach (var tool in Tools)
        {
            tool.RefreshLabels();
        }
        OnPropertyChanged(nameof(WindowTitle));
        OnPropertyChanged(nameof(StatusText));
        OnPropertyChanged(nameof(ReadinessLabel));
        OnPropertyChanged(nameof(ReadinessDetail));
        OnPropertyChanged(nameof(GameCountText));
        OnPropertyChanged(nameof(BuildAllLabel));
        OnPropertyChanged(nameof(AdvancedBuildSummary));
        RaiseExportDialogProperties();
        OnPropertyChanged(nameof(DeploySelectedCountText));
        OnPropertyChanged(nameof(DeployStateLabel));
        OnPropertyChanged(nameof(DeployMessage));
        OnPropertyChanged(nameof(DeployStepName));
        OnPropertyChanged(nameof(DeployErrorTitle));
        OnPropertyChanged(nameof(DeployErrorDetail));
        OnPropertyChanged(nameof(DeployErrorFix));
        OnPropertyChanged(nameof(DeviceStatus));
        OnPropertyChanged(nameof(ShellStatus));
        OnPropertyChanged(nameof(InstalledStatus));
        OnPropertyChanged(nameof(InstalledBundleIdLine));
        OnPropertyChanged(nameof(DistributionLine));
        OnPropertyChanged(nameof(WorkspaceInfoLine));
        OnPropertyChanged(nameof(DistributionInfoLine));
        OnPropertyChanged(nameof(WorkspaceReasonText));
        OnPropertyChanged(nameof(DistributionReasonText));
        OnPropertyChanged(nameof(HardwareLine));
        OnPropertyChanged(nameof(HardwareDiagnostics));
        RefreshDeployPrerequisiteLabels();
        OnPropertyChanged(nameof(DiagnosticsToggleLabel));
        OnPropertyChanged(nameof(DeployLogToggleLabel));
        UpdateShellStatus();
        StatusText = Loc.T("status.languageChanged");
    }

    // --- misc --------------------------------------------------------------

    private void OpenImpactor()
    {
        if (IsLinuxPlatform)
        {
            OpenPlumesignLogin();
            return;
        }
        if (_services.PlumeSign is null)
        {
            Log("The bundled Impactor/plumesign was not found (ThirdParty/Impactor). Reinstall the launcher package.");
            return;
        }
        try
        {
            _services.Impactor.StartImpactor();
            Log("Impactor started. Sign in with your own Apple ID there; the launcher never sees the password. Then press Deploy.");
        }
        catch (Exception exception)
        {
            Log("could not start Impactor: " + exception.Message);
        }
    }

    // --- Linux plumesign account (Apple ID login happens in a terminal; never logged) ---

    private void OpenPlumesignLogin()
    {
        if (!IsLinuxPlatform || IsBusy)
        {
            return;
        }
        var account = _services.CreatePlumesignAccountService();
        if (account is null)
        {
            PlumesignAccountStatus = Loc.T("settings.appleAccountMissing");
            return;
        }
        var launch = account.OpenLoginTerminal();
        if (launch.Launched)
        {
            PlumesignAccountStatus = Loc.T("settings.appleAccountLoginOpened");
            Log("plumesign login: a terminal was opened for the Apple ID/2FA prompt (credentials stay in plumesign).");
        }
        else
        {
            PlumesignAccountStatus = Loc.T("settings.appleAccountLoginManual", launch.Command, launch.Error ?? string.Empty);
            Log("plumesign login command (no terminal emulator found): " + launch.Command);
        }
    }

    private async Task RefreshPlumesignAccountAsync()
    {
        if (!IsLinuxPlatform)
        {
            return;
        }
        PlumesignAccountStatus = Loc.T("settings.appleAccountChecking");
        var account = _services.CreatePlumesignAccountService();
        if (account is null)
        {
            PlumesignAccountSignedIn = false;
            PlumesignAccountStatus = Loc.T("settings.appleAccountMissing");
            RaiseCommandStates();
            return;
        }
        try
        {
            var status = await account.StatusAsync().ConfigureAwait(true);
            PlumesignAccountSignedIn = status.SignedIn;
            PlumesignAccountStatus = status.SignedIn
                ? Loc.T("settings.appleAccountSignedIn")
                : status.Error is null
                    ? Loc.T("settings.appleAccountSignedOut")
                    : Loc.T("settings.appleAccountFailed", status.Summary);
            Log("plumesign account: " + (status.SignedIn ? "signed in" : "not signed in"));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            PlumesignAccountSignedIn = false;
            PlumesignAccountStatus = Loc.T("settings.appleAccountFailed", exception.Message);
            Log("plumesign account check failed: " + exception.Message);
        }
        RaiseCommandStates();
    }

    private void OpenWorkspace()
    {
        try
        {
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
            {
                FileName = _services.Workspace.Root,
                UseShellExecute = true,
            });
        }
        catch (Exception exception)
        {
            Log("could not open the workspace folder: " + exception.Message);
        }
    }

    /// <summary>Called by the view after the save picker returned a target path.</summary>
    public void ExportLogTo(string targetPath)
    {
        try
        {
            var source = CurrentLogPath;
            if (!File.Exists(source))
            {
                File.WriteAllText(source, string.Empty);
            }
            File.Copy(source, targetPath, overwrite: true);
            Log(Loc.T("settings.logsExported", targetPath));
        }
        catch (Exception exception)
        {
            Log(Loc.T("settings.exportFailed", exception.Message));
        }
    }

    public void Log(string message)
    {
        // Logs and the diagnostics export must never contain a device UDID/usbmux id/serial:
        // call sites pass non-identifying descriptions and this is the UI-level safety net.
        var safe = Privacy.SanitizeLogLine(message);
        var line = $"{DateTimeOffset.Now:HH:mm:ss} {safe}";
        LogLines.Add(line);
        if (LogLines.Count > 4000)
        {
            LogLines.RemoveAt(0);
        }
        try
        {
            _services.Workspace.AppendLog(safe);
        }
        catch (IOException)
        {
            // logging must never break the launcher
        }
    }

    public async Task InitializeAsync()
    {
        try
        {
            await ResolveBuildCompatibilityAsync().ConfigureAwait(true);
            await RefreshLibraryAsync().ConfigureAwait(true);
            await RefreshStatusAsync().ConfigureAwait(true);
            _shell = await _services.LoadShellAsync().ConfigureAwait(true);
            UpdateShellStatus();
            OnPropertyChanged(nameof(InstalledBundleIdLine));
            await RefreshDevicesAsync().ConfigureAwait(true);
            await RefreshDeployPrerequisitesAsync().ConfigureAwait(true);
            Log(_shell is null
                ? "Shell template manifest not found in Shell/. Reinstall the launcher package; Deploy needs the ROM-free base shell IPA."
                : $"Shell template: v{_shell.Version} {_shell.BundleId} ({_shell.FileName}); the app IPA is composed at deploy time.");
            StatusText = Loc.T("status.ready");
            Log(ApplyPendingUpdateResult());
            // Automatic update check: throttled (24 h by default) and fire-and-forget so
            // the launcher starts instantly and an offline/rate-limited check never blocks.
            _ = CheckForUpdatesAsync(manual: false);
        }
        catch (Exception exception)
        {
            Log("initialize failed: " + exception.Message);
        }
    }

    private void SetBusy(bool busy, string? status)
    {
        IsBusy = busy;
        StatusText = busy && !string.IsNullOrWhiteSpace(status) ? status! : Loc.T("status.ready");
        if (!busy)
        {
            ProgressValue = 0;
        }
    }

    private void RaiseCommandStates()
    {
        foreach (var row in Games)
        {
            row.RaiseCommandStates();
        }
        foreach (var command in new System.Windows.Input.ICommand[]
                 {
                     DeployCommand, ConfirmOrphanedDeployCommand, StopDeployCommand, BuildAllCommand, RefreshDevicesCommand, RefreshPrerequisitesCommand,
                     RefreshStatusCommand, RefreshReadinessCommand, OpenImpactorCommand,
                     PlumesignLoginCommand, RefreshPlumesignAccountCommand,
                     ConfirmImportReplaceCommand, ConfirmLargeIpaExportCommand, ResetAdvancedBuildCommand,
                     BrowseExportDestinationCommand, ConfirmExportCommand, CancelExportCommand, RefreshSigningCommand,
                 })
        {
            switch (command)
            {
                case AsyncRelayCommand asyncCommand:
                    asyncCommand.RaiseCanExecuteChanged();
                    break;
                case RelayCommand relay:
                    relay.RaiseCanExecuteChanged();
                    break;
            }
        }
        OnPropertyChanged(nameof(CanRefreshSigning));
    }
}
