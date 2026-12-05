using System.Diagnostics;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Cheats;
using ThreeDsTwoApple.Launcher.Core.LauncherAssets;
using ThreeDsTwoApple.Launcher.Core.LauncherState;
using ThreeDsTwoApple.Launcher.Core.Localization;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Signing;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Deploy;

/// <summary>The five user-visible stages of one Deploy run, in order.</summary>
public enum DeployStepKind
{
    /// <summary>Compile every selected game's GamePack locally (reuses real packs already built).</summary>
    Build = 0,

    /// <summary>Compose one ROM-free app IPA with all selected packs + GameCatalog, then verify it.</summary>
    Compose = 1,

    /// <summary>Sign and install the composed app with the bundled Impactor/plumesign.</summary>
    Install = 2,

    /// <summary>Push each selected ROM + GameInfo.json into the installed app's Documents.</summary>
    Push = 3,

    /// <summary>Read back sizes/sha and mark the games ready on the phone.</summary>
    Verify = 4,
}

/// <summary>Status of one Deploy step.</summary>
public enum DeployStepStatus
{
    Pending,
    Running,
    Succeeded,
    Failed,
    Skipped,

    /// <summary>The user stopped the deploy while this step was running.</summary>
    Cancelled,
}

/// <summary>One progress event from the Deploy pipeline (all steps, all games).</summary>
public sealed record DeployProgress(
    DeployStepKind Step,
    DeployStepStatus Status,
    string Message,
    double? Percent = null,
    string? TitleID = null);

/// <summary>Per-game result of a Deploy run.</summary>
public sealed record DeployGameResult(
    string TitleID,
    string DisplayName,
    bool Built,
    bool Pushed,
    bool Verified,
    string? ErrorCode = null,
    string? ErrorMessage = null);

/// <summary>What the user selected on the Deploy page.</summary>
/// <param name="AcceptOrphanedGames">
/// Explicit confirmation for an overwrite install while the phone holds game data whose
/// TITLEID is not in this library: the update removes those games' app entries (the
/// GameRom and saves stay in Documents). The deploy blocks at Install without this flag.
/// </param>
public sealed record DeployRequest(
    IReadOnlyList<string> TitleIDs,
    string TemplateIpaPath,
    string? BundleIdOverride,
    string? DeviceUdid,
    bool RebuildExistingPacks = false,
    bool AcceptOrphanedGames = false);

/// <summary>Final result of a Deploy run; the failed step is always the exact one to retry.</summary>
public sealed record DeployOutcome(
    bool Success,
    DeployStepKind? FailedStep,
    string? ErrorCode,
    string? ErrorMessage,
    string? ErrorFix,
    string? ComposedIpaPath,
    string? InstalledBundleId,
    IReadOnlyList<DeployGameResult> Games,
    bool Retryable,
    bool Cancelled = false,
    DeployDeviceSummary? DeviceSummary = null,
    IReadOnlyList<DeviceOrphanedGame>? OrphanedGames = null);

/// <summary>Composes the installable IPA (implemented by <see cref="IpaComposer"/>).</summary>
public interface IComposedIpaComposer
{
    Task<ComposedAppIpa> ComposeAsync(
        string shellTemplateIpaPath,
        IReadOnlyList<ComposedPack> packs,
        string outputDirectory,
        Action<string>? log,
        CancellationToken cancellationToken);
}

/// <summary>Signs and installs the composed IPA (implemented by <see cref="ShellInstallService"/>).</summary>
public interface IAppIpaInstaller
{
    Task<ShellInstallOutcome> InstallAsync(
        ShellManifest shell,
        string shellDirectory,
        string ipaPath,
        string? bundleIdOverride,
        string? deviceUdid,
        Action<string>? log,
        CancellationToken cancellationToken);
}

/// <summary>Pushes/verifies ROM data through the devpush device bridge.</summary>
public interface IGameDataPusher
{
    Task<GamePushPlan> CreatePlanAsync(LibraryEntry entry, string stagingDirectory, Action<string>? log, CancellationToken cancellationToken);

    Task<PushOutcome> PushAsync(
        GamePushPlan plan,
        string bundleId,
        string? deviceUdid,
        bool resume,
        IProgress<PushProgress>? progress,
        Action<string>? log,
        CancellationToken cancellationToken);

    Task<IReadOnlyList<string>> VerifyAsync(GamePushPlan plan, string bundleId, string? deviceUdid, CancellationToken cancellationToken);

    /// <summary>Push the launcher-side skin/font inbox (app-global, once per deploy).</summary>
    Task<LauncherAssetPushOutcome> PushLauncherAssetsAsync(
        string bundleId,
        string? deviceUdid,
        Action<string>? log,
        CancellationToken cancellationToken) => Task.FromResult(LauncherAssetPushOutcome.Empty);
}

/// <summary>Concrete <see cref="IGameDataPusher"/> over the existing bridge push service.</summary>
public sealed class LauncherGameDataPusher : IGameDataPusher
{
    private readonly PushService _pushService;
    private readonly LauncherState.LauncherWorkspace _workspace;

    public LauncherGameDataPusher(PushService pushService, LauncherState.LauncherWorkspace workspace)
    {
        _pushService = pushService;
        _workspace = workspace;
    }

    public Task<GamePushPlan> CreatePlanAsync(LibraryEntry entry, string stagingDirectory, Action<string>? log, CancellationToken cancellationToken)
    {
        // AOT-only update gate: an imported update is executable code that must be
        // recompiled (never interpreted). Deploy refuses until its update GamePack exists.
        if (entry.Update is { } importedUpdate && importedUpdate.AotBuiltAt is null)
        {
            throw new LauncherToolException(
                "update_not_built",
                "The imported update " + importedUpdate.UpdateTitleID + " of " + DisplayName(entry) + " has not been AOT-built yet.",
                "Open Library, press Build update on the game, then deploy again. An update is never run through the CPU interpreter.");
        }
        // Coverage diagnostics are recomputed on every push (import -> push -> re-push):
        // report-only, it never blocks the push, and it keeps the UI summary current.
        if (entry.TexturePack is not null)
        {
            var coverage = ThreeDsTwoApple.Launcher.Core.BuildPipeline.TexturePackService.RefreshCoverage(_workspace.Root, entry.TitleID);
            if (coverage is not null)
            {
                entry.TexturePack.Coverage = coverage;
                foreach (var issue in coverage.Issues)
                {
                    log?.Invoke("texture coverage: " + entry.TitleID + " " + issue);
                }
                _workspace.SaveState();
            }
        }
        // A game imported from a .32a stores the package in RomPath; push the embedded
        // GameRom copy instead of the archive itself.
        var rom = GameRomResolver.Resolve(entry, Path.Combine(Path.GetTempPath(), "3ds2apple-rom-cache"), out _);
        return GamePushPlan.CreateAsync(
            stagingDirectory,
            entry.TitleID,
            DisplayName(entry),
            entry.ProductCode,
            LauncherInfo.GamePackAbiVersion,
            entry.PackPath,
            rom?.Path ?? entry.RomPath,
            entry.DisplayNames,
            entry.Publisher,
            entry.Region,
            entry.CoverPath,
            log,
            cancellationToken,
            texturePack: entry.TexturePack,
            texturePackDirectory: entry.TexturePack is null
                ? null
                : ThreeDsTwoApple.Launcher.Core.BuildPipeline.TexturePackService.DirectoryFor(_workspace.Root, entry.TitleID),
            replaceRemoteTextures: entry.TexturePack is not null
                || entry.PushedFiles.Any(file => file.StartsWith("mods/", StringComparison.Ordinal)),
            update: entry.Update,
            updateCiaPath: entry.Update is null
                ? null
                : _workspace.UpdateCiaPath(entry.TitleID),
            replaceRemoteUpdate: entry.Update is not null
                || entry.PushedFiles.Contains("update.cia", StringComparer.Ordinal),
            dlc: entry.Dlc,
            dlcDirectory: entry.Dlc.Count == 0
                ? null
                : _workspace.DlcDirectory(entry.TitleID),
            replaceRemoteDlc: entry.Dlc.Count > 0 || entry.PushedDlcFiles.Count > 0,
            cheatPath: CheatService.Find(_workspace.Root, entry.TitleID)?.FilePath);
    }

    public Task<PushOutcome> PushAsync(
        GamePushPlan plan,
        string bundleId,
        string? deviceUdid,
        bool resume,
        IProgress<PushProgress>? progress,
        Action<string>? log,
        CancellationToken cancellationToken) =>
        _pushService.PushAsync(plan, bundleId, deviceUdid, resume, progress, log, cancellationToken);

    public Task<IReadOnlyList<string>> VerifyAsync(GamePushPlan plan, string bundleId, string? deviceUdid, CancellationToken cancellationToken) =>
        _pushService.VerifyAsync(plan, bundleId, deviceUdid, cancellationToken);

    public async Task<LauncherAssetPushOutcome> PushLauncherAssetsAsync(
        string bundleId,
        string? deviceUdid,
        Action<string>? log,
        CancellationToken cancellationToken)
    {
        var files = LauncherAssetService.BuildPendingPushFiles(_workspace.Root);
        if (files.Count == 0)
        {
            return LauncherAssetPushOutcome.Empty;
        }
        var outcome = await _pushService.PushLauncherAssetsAsync(bundleId, deviceUdid, files, log, cancellationToken).ConfigureAwait(false);
        if (outcome.Success)
        {
            // The app auto-imports and deletes the Skin Imports source files; clear the
            // launcher-side pending inbox so a later deploy does not push them again.
            LauncherAssetService.RemovePendingSkins(_workspace.Root);
        }
        return outcome;
    }

    internal static string DisplayName(LibraryEntry entry)
    {
        var fallback = string.IsNullOrWhiteSpace(entry.DisplayNameOverride) ? entry.DisplayName : entry.DisplayNameOverride;
        // The pushed displayName is the title for the launcher's current UI
        // language; displayNames carries every original SMDH language so the
        // phone can pick for its own language.
        return GameNames.Resolve(entry.DisplayNames, fallback, Loc.CurrentTag);
    }
}

/// <summary>
/// One-click batch Deploy: build all selected games -> compose one ROM-free IPA with
/// all selected real packs -> verify the composed IPA (packs + non-empty schema-2
/// catalogue) -> sign/install -> push each selected ROM+GameInfo using the ACTUAL
/// installed bundle id -> read-back verify -> done.
/// </summary>
/// <remarks>
/// Every dependency is injected so the whole order-of-operations contract is unit
/// tested with fakes (no phone, no Mac, no pack CLI). The pipeline never installs a
/// bare shell: it fails at Compose when no real pack exists or when the verifier
/// rejects the composed IPA, so the "app installed but no game appeared" bug cannot
/// silently happen again. On failure the outcome names the exact step and message
/// and <see cref="DeployOutcome.Retryable"/> lets the UI show one Retry button.
/// </remarks>
public sealed class DeployOrchestrator
{
    public const int StepCount = 5;
    private const double BuildEnd = 30;
    private const double ComposeEnd = 45;
    private const double InstallEnd = 60;
    private const double PushEnd = 90;

    private readonly LauncherWorkspace _workspace;
    private readonly ShellManifest? _shell;
    private readonly string _shellDirectory;
    private readonly IPackBuildProvider? _buildProvider;
    private readonly IComposedIpaComposer? _composer;
    private readonly IAppIpaInstaller? _installer;
    private readonly IGameDataPusher? _pusher;
    private readonly IBuildCompatibilityProvider? _buildCompatibility;
    private readonly IDeviceDeployInspector? _deviceInspector;
    private readonly string? _expectedAppPackageVersion;

    /// <param name="buildCompatibility">
    /// Optional so the pipeline stays constructible with pure fakes; the launcher always
    /// supplies it (see <c>LauncherServices.CreateDeployOrchestrator</c>). With it, a pack
    /// is reused only when the recorded buildCompatVersion AND ROM SHA-256 still match.
    /// </param>
    /// <param name="deviceInspector">
    /// Optional device-aware preflight. The shipped launcher always supplies it; without it
    /// the pipeline keeps the legacy full deploy behaviour (compose + install + push always).
    /// </param>
    /// <param name="expectedAppPackageVersion">
    /// The <c>ThreeDS2ApplePackageVersion</c> of the bundled shell template (the version the
    /// launcher would install). A device that reports a different value gets one overwrite
    /// install; a device that does not report it at all is "unknown" and gets one update too.
    /// </param>
    public DeployOrchestrator(
        LauncherWorkspace workspace,
        ShellManifest? shell,
        string shellDirectory,
        IPackBuildProvider? buildProvider,
        IComposedIpaComposer? composer,
        IAppIpaInstaller? installer,
        IGameDataPusher? pusher,
        IBuildCompatibilityProvider? buildCompatibility = null,
        IDeviceDeployInspector? deviceInspector = null,
        string? expectedAppPackageVersion = null)
    {
        _workspace = workspace;
        _shell = shell;
        _shellDirectory = shellDirectory;
        _buildProvider = buildProvider;
        _composer = composer;
        _installer = installer;
        _pusher = pusher;
        _buildCompatibility = buildCompatibility;
        _deviceInspector = deviceInspector;
        _expectedAppPackageVersion = expectedAppPackageVersion;
    }

    /// <summary>True when every component needed to even attempt a deploy is present.</summary>
    public bool HasAllComponents => _buildProvider is not null && _composer is not null && _installer is not null && _pusher is not null;

    /// <summary>Names of missing components (for the Deploy page's pre-check message).</summary>
    public IReadOnlyList<string> MissingComponents()
    {
        var missing = new List<string>();
        if (_buildProvider is null) missing.Add("local build provider");
        if (_composer is null) missing.Add("3ds2apple-pack.exe (IPA composer)");
        if (_installer is null) missing.Add("Impactor/plumesign (installer)");
        if (_pusher is null) missing.Add("devpush.exe (device bridge)");
        return missing;
    }

    public async Task<DeployOutcome> RunAsync(
        DeployRequest request,
        IProgress<DeployProgress>? progress = null,
        Action<string>? log = null,
        CancellationToken cancellationToken = default)
    {
        // Remember the exact step that is running so a user stop reports the phase it stopped in.
        var tracker = new StepTrackingProgress(progress);
        progress = tracker;
        var games = new List<DeployGameResult>();
        var deployWatch = Stopwatch.StartNew();
        var stepWatch = Stopwatch.StartNew();
        long buildMs = 0, composeMs = 0, installMs = 0, pushMs = 0, verifyMs = 0;
        try
        {
        var selected = new List<LibraryEntry>();
        foreach (var titleId in request.TitleIDs.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            var entry = _workspace.Find(titleId);
            if (entry is null)
            {
                return Fail(progress, DeployStepKind.Build, "game_missing",
                    "The selected game is no longer in the library: " + titleId + ".",
                    "Refresh the library and select the game again.", games, retryable: false);
            }
            selected.Add(entry);
        }
        if (selected.Count == 0)
        {
            return Fail(progress, DeployStepKind.Build, "no_games_selected",
                "No game is selected, so there is nothing to deploy.",
                "Tick one or more games on the Deploy page, then press Deploy.", games, retryable: false);
        }

        // --- Device-aware preflight ------------------------------------------
        // Read the phone BEFORE building/installing: the installed app identity, the installed
        // games and the launcher's deploy marker decide whether this run can skip the whole
        // compose/install/push chain (rules in DeviceDeployPlanner). A missing/unreachable
        // phone keeps the existing build-first behaviour; install/push then report the error.
        var expectedPackageVersion = string.IsNullOrWhiteSpace(_expectedAppPackageVersion)
            ? LauncherInfo.Version
            : _expectedAppPackageVersion!;
        var pushBundleId = ResolvePushBundleId(request);
        DeviceDeploySnapshot? device = null;
        DeviceDeployDecision? preflight = null;
        var orphanedGames = new List<DeviceOrphanedGame>();
        if (_deviceInspector is not null && !string.IsNullOrWhiteSpace(pushBundleId))
        {
            try
            {
                Report(progress, DeployStepKind.Build, DeployStepStatus.Running,
                    "Checking the connected phone (app version, installed games, deploy state)…", 0);
                device = await _deviceInspector.InspectAsync(
                    new DeviceDeployInspectRequest(pushBundleId!, request.DeviceUdid, selected.Select(entry => entry.TitleID).ToList()),
                    log,
                    cancellationToken).ConfigureAwait(false);
                log?.Invoke("device: app " + device.App.Describe() + "; expected launcher shell package " + expectedPackageVersion);
                preflight = DeviceDeployPlanner.Decide(
                    device, expectedPackageVersion, selected, _workspace.State.Games, LocalRomBytes);
                orphanedGames = preflight.OrphanedGames.ToList();
                foreach (var note in preflight.Notes)
                {
                    log?.Invoke("device plan: " + note);
                }
                if (orphanedGames.Count > 0)
                {
                    log?.Invoke("device: " + orphanedGames.Count + " phone-only game(s) are not in this library (their Documents data stays untouched): "
                                + string.Join(", ", orphanedGames.Select(game => game.Describe())));
                }
            }
            catch (LauncherToolException error)
            {
                log?.Invoke("device check skipped (" + error.Code + "): " + error.Message + "; running the full deploy.");
                device = null;
                preflight = null;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                log?.Invoke("device check skipped: " + error.Message + "; running the full deploy.");
                device = null;
                preflight = null;
            }
        }

        // The IPA must keep every installed game when the app is (re)composed, so the union
        // from the preflight is built here as well (its GamePack must be current in the new app).
        var selectedIds = new HashSet<string>(
            selected.Select(entry => GameInfoWriter.NormalizeTitleId(entry.TitleID)),
            StringComparer.OrdinalIgnoreCase);
        var buildTargets = selected.Select(entry => (Entry: entry, Selected: true)).ToList();
        if (preflight is not null)
        {
            foreach (var entry in preflight.IpaGames)
            {
                if (!selectedIds.Contains(GameInfoWriter.NormalizeTitleId(entry.TitleID)))
                {
                    buildTargets.Add((entry, false));
                }
            }
        }

        // --- Step 1: build (or reuse) every GamePack needed for this deploy ----------
        Report(progress, DeployStepKind.Build, DeployStepStatus.Running,
            "Compiling " + selected.Count + " selected game(s) locally…", 0);
        log?.Invoke("deploy: " + selected.Count + " selected game(s); local build is the only build path.");
        var packs = new List<ComposedPack>();
        for (var index = 0; index < buildTargets.Count; index++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var (entry, isSelected) = buildTargets[index];
            var displayName = LauncherGameDataPusher.DisplayName(entry);
            var cached = await ResolveCachedBuildAsync(entry, request.RebuildExistingPacks, cancellationToken).ConfigureAwait(false);
            var packPath = cached.PackPath;
            if (packPath is not null)
            {
                log?.Invoke("build: " + entry.TitleID + " (" + displayName + ") reusing the cached GamePack ("
                            + (cached.CompatibilityShort ?? entry.Build?.BuildCompatShort ?? "?")
                            + ", ROM sha256 " + BuildCachePolicy.ShortHash(entry.Build?.RomSha256 ?? cached.RomSha256)
                            + "): " + cached.Detail);
                Report(progress, DeployStepKind.Build, DeployStepStatus.Running,
                    displayName + ": already built, reusing the cached GamePack", BuildPercent(index, selected.Count, 100), entry.TitleID);
            }
            else
            {
                if (cached.Detail is not null)
                {
                    log?.Invoke("build: " + entry.TitleID + " (" + displayName + ") needs a rebuild: " + cached.Detail);
                }
                if (_buildProvider is null)
                {
                    return Fail(progress, DeployStepKind.Build, "local_build_unavailable",
                        "The Windows local build toolchain is not available, so no game can be compiled.",
                        LocalBuildFix, games);
                }
                var rom = GameRomResolver.Resolve(entry, RomCacheDirectory, out var romError);
                if (rom is null)
                {
                    return Fail(progress, DeployStepKind.Build, "rom_missing",
                        romError ?? ("The ROM for " + displayName + " is missing."),
                        "Re-import the ROM, then press Retry.", games);
                }
                var buildProgress = new BuildProgressAdapter(progress, entry.TitleID, displayName, index, buildTargets.Count);
                // Retry-only shortcut: reuse the recorded digest when size+mtime still match.
                var romHint = BuildFingerprint.Hint(entry.Build, rom.Path);
                var outcome = await _buildProvider.BuildAsync(
                    new PackBuildRequest(entry.TitleID, displayName, entry.ProductCode, rom.Path, _workspace.WorkDirectory, _workspace.BuildOptions, romHint),
                    buildProgress,
                    line => log?.Invoke("[build] " + line),
                    cancellationToken).ConfigureAwait(false);
                if (!outcome.Success)
                {
                    entry.LastError = outcome.ErrorMessage;
                    entry.State = "build_failed";
                    _workspace.SaveState();
                    return Fail(progress, DeployStepKind.Build, outcome.ErrorCode ?? "build_failed",
                        "Compiling " + displayName + " failed: " + (outcome.ErrorMessage ?? "unknown error"),
                        "Fix the toolchain/ROM problem shown above, then press Retry. Packs that already built are reused.", games);
                }
                if (!outcome.Installable)
                {
                    return Fail(progress, DeployStepKind.Build, "pack_placeholder",
                        "The build produced a placeholder pack for " + displayName + ", which cannot run on a phone.",
                        "Only a real local AOT build can be installed; fix the local toolchain and press Retry.", games);
                }
                entry.Pack = outcome.Pack;
                entry.PackPath = outcome.PackPath ?? DefaultPackPath(entry.TitleID);
                entry.State = "built";
                entry.BuiltAt = DateTimeOffset.UtcNow;
                entry.LastBuildName = outcome.BuildName;
                entry.LastError = null;
                entry.Build = await CaptureBuildArtifactAsync(entry, outcome, cancellationToken).ConfigureAwait(false);
                _workspace.SaveState();
                log?.Invoke("build: " + entry.TitleID + " ok -> " + entry.PackPath);
                packPath = entry.PackPath;
            }

            if (string.IsNullOrWhiteSpace(packPath) || !File.Exists(packPath))
            {
                return Fail(progress, DeployStepKind.Build, "pack_missing",
                    "No real GamePack file exists for " + displayName + " after the build step.",
                    "Build this game again (the pack file is missing), then press Retry.", games);
            }
            packs.Add(new ComposedPack(entry.TitleID, displayName, entry.ProductCode, LauncherInfo.GamePackAbiVersion, packPath));
            if (isSelected)
            {
                games.Add(new DeployGameResult(entry.TitleID, displayName, Built: true, Pushed: false, Verified: false));
            }
        }
        Report(progress, DeployStepKind.Build, DeployStepStatus.Succeeded,
            packs.Count + " game pack(s) ready", BuildEnd);
        buildMs = stepWatch.ElapsedMilliseconds;
        stepWatch.Restart();
        log?.Invoke("deploy timing: build=" + buildMs + "ms (" + packs.Count + " pack(s))");

        // --- Authoritative device decision (after the build) -----------------
        // Builds refreshed every GamePack identity, so decide again: a rebuild that changed a
        // GamePack recipe must trigger one overwrite install (to update the code in the app),
        // while a data-only difference stays a push. Without a device inspector this is null
        // and the legacy full deploy runs unchanged.
        var decision = device is null
            ? null
            : DeviceDeployPlanner.Decide(device, expectedPackageVersion, selected, _workspace.State.Games, LocalRomBytes);
        if (decision is not null)
        {
            foreach (var note in decision.Notes)
            {
                log?.Invoke("deploy plan: " + note);
            }
            log?.Invoke("deploy plan: " + decision.Mode + " — app " + device!.App.Describe() + "; launcher shell package " + expectedPackageVersion
                        + (decision.IpaGames.Count > 0 ? "; app keeps " + decision.IpaGames.Count + " game(s)" : string.Empty)
                        + (decision.PushGames.Count > 0 ? "; pushing " + decision.PushGames.Count + " game(s)" : "; no data push needed"));
        }
        var needsInstall = decision is null || decision.Mode is DeviceDeployMode.FullInstall or DeviceDeployMode.Reinstall;
        if (orphanedGames.Count > 0)
        {
            var phoneOnly = string.Join(", ", orphanedGames.Select(game => game.Describe()));
            if (needsInstall && device?.App.Installed == true && !request.AcceptOrphanedGames)
            {
                // Default: never silently drop a game's app entry. The Documents data would stay,
                // but the user must decide explicitly (import+build the ROM first, or confirm).
                var message = "The phone has " + orphanedGames.Count + " game(s) whose data is not in this launcher library: " + phoneOnly + ". "
                              + "Updating the app would remove their app entries (their GameRom and saves stay in Documents). "
                              + "Import the ROMs and build their GamePacks first, or confirm the update to keep the data without app entries.";
                log?.Invoke("deploy blocked (orphaned_games_need_confirmation): " + message);
                return Fail(progress, DeployStepKind.Install, "orphaned_games_need_confirmation",
                    message,
                    "Import those ROMs into the library and build their GamePacks first, then Deploy again — or confirm the update anyway (the data is never deleted).",
                    games,
                    retryable: true,
                    orphanedGames: orphanedGames);
            }
            if (needsInstall)
            {
                log?.Invoke("deploy: confirmed update without " + orphanedGames.Count + " phone-only game(s); their GameRom/saves stay in Documents (recorded as data-only): " + phoneOnly);
            }
            else
            {
                log?.Invoke("device: keeping " + orphanedGames.Count + " phone-only game(s) untouched (data-only, no app entry change): " + phoneOnly);
            }
        }
        if (needsInstall && decision is not null)
        {
            var notBuilt = decision.IpaGames
                .Where(entry => !packs.Any(pack => string.Equals(pack.TitleID, entry.TitleID, StringComparison.OrdinalIgnoreCase)))
                .ToList();
            if (notBuilt.Count > 0)
            {
                Report(progress, DeployStepKind.Compose, DeployStepStatus.Running,
                    "Preparing " + notBuilt.Count + " installed GamePack(s) the app update must keep…", BuildEnd);
                foreach (var entry in notBuilt)
                {
                    var kept = await PrepareKeptPackAsync(entry, log, cancellationToken).ConfigureAwait(false);
                    if (kept is null)
                    {
                        log?.Invoke("deploy plan: cannot keep " + entry.TitleID + " inside this app update; its data on the phone is untouched.");
                        continue;
                    }
                    packs.Add(kept);
                }
            }
        }
        if (decision?.Mode == DeviceDeployMode.UpToDate)
        {
            for (var index = 0; index < games.Count; index++)
            {
                games[index] = games[index] with { Pushed = true, Verified = true };
            }
            Report(progress, DeployStepKind.Compose, DeployStepStatus.Skipped,
                "Skipped: the installed app is current (package " + (device!.App.PackageVersion ?? "unknown") + ").", ComposeEnd);
            Report(progress, DeployStepKind.Install, DeployStepStatus.Skipped,
                "Skipped: no reinstall is needed; Documents and saves are untouched.", InstallEnd);
            Report(progress, DeployStepKind.Push, DeployStepStatus.Skipped,
                "Skipped: every selected game's data is already current on the phone.", PushEnd);
            Report(progress, DeployStepKind.Verify, DeployStepStatus.Skipped,
                "Already up to date — nothing was installed or pushed.", 100);
            log?.Invoke("deploy: already up to date (app " + device!.App.Describe() + ", " + selected.Count + " selected game(s) current)");
            return new DeployOutcome(true, null, null, null, null, null, pushBundleId, games, Retryable: true,
                DeviceSummary: new DeployDeviceSummary(decision.Mode, 0, 0, device!.App.PackageVersion ?? "unknown", expectedPackageVersion),
                OrphanedGames: orphanedGames.Count > 0 ? orphanedGames : null);
        }
        var pushTargets = decision is null ? selected.ToList() : decision.PushGames.ToList();

        // --- Step 2/3: compose + sign/install only when the app must change ----
        ComposedAppIpa? composed = null;
        if (needsInstall)
        {
            // --- Step 2: compose one ROM-free IPA with all selected packs -------
            Report(progress, DeployStepKind.Compose, DeployStepStatus.Running,
                "Composing one ROM-free app IPA with " + packs.Count + " game(s)…", BuildEnd);
            if (!File.Exists(request.TemplateIpaPath))
            {
                return Fail(progress, DeployStepKind.Compose, "shell_missing",
                    "The ROM-free base shell template IPA is missing: " + request.TemplateIpaPath + ".",
                    "Reinstall the launcher ZIP (it contains Shell/3ds2apple-shell.ipa), then press Retry.", games);
            }
            if (_composer is null)
            {
                return Fail(progress, DeployStepKind.Compose, "composer_unavailable",
                    "The IPA composer is unavailable because 3ds2apple-pack.exe was not found.",
                    "Reinstall the launcher ZIP so Bin/3ds2apple-pack.exe exists, then press Retry.", games);
            }
            try
            {
                composed = await _composer.ComposeAsync(
                    request.TemplateIpaPath,
                    packs,
                    Path.Combine(_workspace.WorkDirectory, "deploy-ipa"),
                    log,
                    cancellationToken).ConfigureAwait(false);
            }
            catch (LauncherToolException error)
            {
                return Fail(progress, DeployStepKind.Compose, error.Code, error.Message, error.Hint, games);
            }
            var verification = ComposedIpaVerifier.Verify(composed.IpaPath, packs);
            if (!verification.Ok)
            {
                return Fail(progress, DeployStepKind.Compose, verification.ErrorCode ?? "composed_ipa_invalid",
                    verification.Error ?? "The composed IPA is not installable.", verification.Fix, games);
            }
            log?.Invoke("deploy: composed IPA verified (" + verification.Describe() + ", sha256 " + composed.Sha256[..16] + "…)");
            Report(progress, DeployStepKind.Compose, DeployStepStatus.Succeeded,
                "Verified " + composed.GameCount + " pack(s) + schema-2 catalogue in the app IPA (sha256 " + composed.Sha256[..12] + "…)", ComposeEnd);
            composeMs = stepWatch.ElapsedMilliseconds;
            stepWatch.Restart();
            log?.Invoke("deploy timing: compose=" + composeMs + "ms (" + composed.Bytes + " bytes)");

            // --- Step 3: sign + install the composed app ------------------------
            Report(progress, DeployStepKind.Install, DeployStepStatus.Running,
                "Signing and installing the app with the bundled Impactor/plumesign…", ComposeEnd);
            if (_shell is null)
            {
                return Fail(progress, DeployStepKind.Install, "shell_missing",
                    "The base shell manifest (Shell/manifest.json) is missing.",
                    "Reinstall the launcher ZIP, then press Retry.", games);
            }
            if (_installer is null)
            {
                return Fail(progress, DeployStepKind.Install, "impactor_missing",
                    "The bundled official Impactor/plumesign was not found.",
                    "Reinstall the launcher ZIP (ThirdParty/Impactor) or run tools/fetch-impactor.ps1, then press Retry.", games);
            }
            ShellInstallOutcome install;
            try
            {
                install = await _installer.InstallAsync(
                    _shell,
                    _shellDirectory,
                    composed.IpaPath,
                    request.BundleIdOverride,
                    request.DeviceUdid,
                    log,
                    cancellationToken).ConfigureAwait(false);
            }
            catch (LauncherToolException error)
            {
                return Fail(progress, DeployStepKind.Install, error.Code, error.Message, error.Hint, games);
            }
            if (!install.Installed)
            {
                var error = install.Error;
                return Fail(progress, DeployStepKind.Install, error?.Code ?? "device_install_failed",
                    error is null ? "Signing/installing the app failed." : error.Title + (string.IsNullOrWhiteSpace(error.Detail) ? string.Empty : " — " + error.Detail),
                    error?.Fix ?? "Keep the phone unlocked and connected (Apple Devices running), then press Retry.", games);
            }
            _workspace.State.InstalledBundleId = install.BundleId;
            _workspace.State.InstalledAt = DateTimeOffset.UtcNow;
            _workspace.State.InstalledGameCount = packs.Count;
            _workspace.SaveState();
            log?.Invoke("deploy: installed " + install.BundleId + " with " + packs.Count + " pack(s)");
            Report(progress, DeployStepKind.Install, DeployStepStatus.Succeeded,
                "Installed " + install.BundleId + " with " + packs.Count + " game(s)", InstallEnd);
            installMs = stepWatch.ElapsedMilliseconds;
            stepWatch.Restart();
            log?.Invoke("deploy timing: install=" + installMs + "ms");
        }
        else
        {
            Report(progress, DeployStepKind.Compose, DeployStepStatus.Skipped,
                "Skipped: the installed app is current; no new app IPA is needed for a data-only update.", ComposeEnd);
            Report(progress, DeployStepKind.Install, DeployStepStatus.Skipped,
                "Skipped: no overwrite install is needed; Documents and saves are untouched.", InstallEnd);
        }

        // The app may have just been installed (actual bundle id) or kept as-is; always push
        // into the app that is really on the phone.
        var installedBundleId = _workspace.State.InstalledBundleId;
        pushBundleId = string.IsNullOrWhiteSpace(installedBundleId)
            ? (_shell?.BundleId ?? request.BundleIdOverride?.Trim())
            : installedBundleId;

        // --- Step 4: push only missing/outdated ROM data ---------------------
        var plans = new List<(LibraryEntry Entry, GamePushPlan Plan)>();
        if (pushTargets.Count == 0)
        {
            Report(progress, DeployStepKind.Push, DeployStepStatus.Skipped,
                "Skipped: every selected game's data is already current on the phone.", InstallEnd);
            foreach (var entry in selected)
            {
                MarkGame(games, entry.TitleID, game => game with { Pushed = true, Verified = true });
                log?.Invoke("push: " + LauncherGameDataPusher.DisplayName(entry) + " data is already current; nothing to push");
            }
        }
        else
        {
            if (string.IsNullOrWhiteSpace(pushBundleId))
            {
                return Fail(progress, DeployStepKind.Push, "push_no_bundle_id",
                    "No installed bundle id is known, so the ROM data cannot be pushed.",
                    "Install the app again (Deploy), then press Retry.", games);
            }
            if (_pusher is null)
            {
                return Fail(progress, DeployStepKind.Push, "devpush_missing",
                    "The device bridge (devpush.exe) was not found, so ROM data cannot be pushed.",
                    "Reinstall the launcher ZIP so Bin/devpush.exe exists, then press Retry.", games);
            }
            Report(progress, DeployStepKind.Push, DeployStepStatus.Running,
                "Pushing " + pushTargets.Count + " game(s) of missing/outdated data to " + pushBundleId + "…", InstallEnd);
            for (var index = 0; index < pushTargets.Count; index++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var entry = pushTargets[index];
                var displayName = LauncherGameDataPusher.DisplayName(entry);
                GamePushPlan plan;
                try
                {
                    plan = await _pusher.CreatePlanAsync(entry, _workspace.StagingDirectory, log, cancellationToken).ConfigureAwait(false);
                }
                catch (LauncherToolException error)
                {
                    return Fail(progress, DeployStepKind.Push, error.Code,
                        "Could not prepare the push for " + displayName + ": " + error.Message,
                        error.Hint ?? "Fix the ROM file and press Retry.", games);
                }
                var pushProgress = new PushProgressAdapter(progress, entry.TitleID, displayName, index, pushTargets.Count);
                PushOutcome outcome;
                try
                {
                    outcome = await _pusher.PushAsync(plan, pushBundleId, request.DeviceUdid, resume: true, pushProgress,
                        line => log?.Invoke("[push] " + line), cancellationToken).ConfigureAwait(false);
                }
                catch (LauncherToolException error)
                {
                    return Fail(progress, DeployStepKind.Push, error.Code,
                        "Pushing " + displayName + " failed: " + error.Message,
                        error.Hint ?? "Check USB/unlock/Trust and Apple Devices running, then press Retry.", games);
                }
                if (!outcome.Success)
                {
                    MarkGame(games, entry.TitleID, game => game with { Pushed = false, ErrorCode = outcome.ErrorCode, ErrorMessage = outcome.ErrorMessage });
                    return Fail(progress, DeployStepKind.Push, outcome.ErrorCode ?? "push_failed",
                        "Pushing " + displayName + " failed: " + (outcome.ErrorMessage ?? "unknown error"),
                        "Check USB/unlock/Trust and Apple Devices running, then press Retry; already-pushed files are resumed by size.", games);
                }
                plans.Add((entry, plan));
                MarkGame(games, entry.TitleID, game => game with { Pushed = true });
                log?.Invoke("push: " + displayName + " -> " + plan.RemoteDirectory);
                Report(progress, DeployStepKind.Push, DeployStepStatus.Running,
                    displayName + ": ROM + GameInfo.json pushed", PushPercent(index + 1, pushTargets.Count, 100), entry.TitleID);
            }
            Report(progress, DeployStepKind.Push, DeployStepStatus.Succeeded,
                "Pushed " + plans.Count + " game(s) to " + pushBundleId, PushEnd);
            pushMs = stepWatch.ElapsedMilliseconds;
            stepWatch.Restart();
            log?.Invoke("deploy timing: push=" + pushMs + "ms (" + plans.Count + " game(s))");
            foreach (var entry in selected.Where(entry => !pushTargets.Any(pushed => string.Equals(pushed.TitleID, entry.TitleID, StringComparison.OrdinalIgnoreCase))))
            {
                MarkGame(games, entry.TitleID, game => game with { Pushed = true, Verified = true });
                log?.Invoke("push: " + LauncherGameDataPusher.DisplayName(entry) + " data is already current; nothing to push");
            }
        }

        // --- Step 4b: launcher-side skin/font inbox (app-global, once) -------
        if (_pusher is not null && !string.IsNullOrWhiteSpace(pushBundleId))
        {
            LauncherAssetPushOutcome assetOutcome;
            try
            {
                assetOutcome = await _pusher.PushLauncherAssetsAsync(
                    pushBundleId, request.DeviceUdid,
                    line => log?.Invoke("[assets] " + line), cancellationToken).ConfigureAwait(false);
            }
            catch (LauncherToolException error)
            {
                return Fail(progress, DeployStepKind.Push, error.Code,
                    "Pushing launcher skin/font imports failed: " + error.Message,
                    error.Hint ?? "Check USB/unlock/Trust and device bridge, then press Retry. The imports stay in the launcher.", games);
            }
            if (!assetOutcome.Success)
            {
                return Fail(progress, DeployStepKind.Push, assetOutcome.ErrorCode ?? "asset_push_failed",
                    "Pushing launcher skin/font imports failed: " + (assetOutcome.ErrorMessage ?? "unknown error"),
                    "Check USB/unlock/Trust and device bridge, then press Retry. The imports stay in the launcher.", games);
            }
            if (assetOutcome.Pushed.Count > 0)
            {
                log?.Invoke("push: launcher skin/font imports -> " + string.Join(", ", assetOutcome.Pushed));
                Report(progress, DeployStepKind.Push, DeployStepStatus.Running,
                    "Pushed " + assetOutcome.Pushed.Count + " launcher skin/font import(s).", PushEnd);
            }
        }

        // --- Step 5: read-back verification (only for data pushed now) -------
        var verifyFailures = new List<string>();
        if (plans.Count == 0)
        {
            Report(progress, DeployStepKind.Verify, DeployStepStatus.Skipped,
                decision is null
                    ? "Nothing was pushed, so there is nothing to verify."
                    : "Skipped: the app and the selected game data were already current.",
                PushEnd);
        }
        else
        {
            Report(progress, DeployStepKind.Verify, DeployStepStatus.Running,
                "Verifying the pushed files on the phone…", PushEnd);
            for (var index = 0; index < plans.Count; index++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var (entry, plan) = plans[index];
                var displayName = LauncherGameDataPusher.DisplayName(entry);
                var problems = await _pusher!.VerifyAsync(plan, pushBundleId!, request.DeviceUdid, cancellationToken).ConfigureAwait(false);
                if (problems.Count > 0)
                {
                    verifyFailures.Add(displayName + ": " + string.Join("; ", problems));
                    MarkGame(games, entry.TitleID, game => game with { Verified = false, ErrorCode = "push_verify_failed", ErrorMessage = string.Join("; ", problems) });
                    continue;
                }
                entry.PushedAt = DateTimeOffset.UtcNow;
                entry.PushedFiles = plan.Files.Select(file => file.RemoteName).ToList();
                entry.PushedDlcFiles = plan.Files
                    .Where(file => file.RemoteName.StartsWith("dlc/", StringComparison.Ordinal))
                    .Select(file => file.RemoteName)
                    .ToList();
                entry.LastError = null;
                _workspace.SaveState();
                MarkGame(games, entry.TitleID, game => game with { Verified = true });
                log?.Invoke("deploy: verified " + displayName + " (" + plan.RemoteDirectory + ")");
                Report(progress, DeployStepKind.Verify, DeployStepStatus.Running,
                    displayName + ": size/sha verified", PushEnd + 10.0 * (index + 1) / plans.Count, entry.TitleID);
            }
            if (verifyFailures.Count > 0)
            {
                return Fail(progress, DeployStepKind.Verify, "push_verify_failed",
                    "Data verification failed: " + string.Join(" | ", verifyFailures),
                    "Reconnect the phone and press Retry; the push resumes and verifies again.", games);
            }
            Report(progress, DeployStepKind.Verify, DeployStepStatus.Succeeded,
                "The game data pushed by this deploy is verified on the phone.", 100);
            verifyMs = stepWatch.ElapsedMilliseconds;
            log?.Invoke("deploy timing: verify=" + verifyMs + "ms");
        }

        // Record what is really on the phone so the next deploy can be incremental. The marker
        // is only meaningful when the device state was read (legacy pipeline: no marker).
        if (_deviceInspector is not null && decision is not null && device is not null && !string.IsNullOrWhiteSpace(pushBundleId))
        {
            var markerEntries = MarkerEntries(decision, device, selected);
            // After a (re)install the app on the phone is the launcher's shell template, so the
            // marker records the template's short version; a data-only update keeps the installed one.
            var installedShortVersion = decision.Mode is DeviceDeployMode.FullInstall or DeviceDeployMode.Reinstall
                ? (_shell?.Version ?? device.App.ShortVersion ?? "unknown")
                : (device.App.ShortVersion ?? _shell?.Version ?? "unknown");
            var marker = DeviceDeployMarker.Create(
                LauncherInfo.Version,
                expectedPackageVersion,
                installedShortVersion,
                _shell?.Build ?? 0,
                markerEntries,
                device.Marker,
                orphanedGames);
            try
            {
                await _deviceInspector.WriteMarkerAsync(
                    new DeviceDeployMarkerWriteRequest(pushBundleId, request.DeviceUdid, marker),
                    log,
                    cancellationToken).ConfigureAwait(false);
            }
            catch (LauncherToolException error)
            {
                log?.Invoke("deploy warning: the deploy marker could not be written (" + error.Code + "): " + error.Message
                            + "; the next deploy treats the phone state as unknown and updates once.");
            }
        }
        deployWatch.Stop();
        log?.Invoke("deploy timing: total=" + deployWatch.ElapsedMilliseconds + "ms build=" + buildMs
            + "ms compose=" + composeMs + "ms install=" + installMs + "ms push=" + pushMs + "ms verify=" + verifyMs + "ms");
        log?.Invoke("deploy: done — " + plans.Count + " game(s) pushed/verified in " + pushBundleId + " (" + (decision?.Mode.ToString() ?? "full deploy") + ")");
        return new DeployOutcome(true, null, null, null, null, composed?.IpaPath, pushBundleId, games, Retryable: true,
            DeviceSummary: decision is null || device is null
                ? null
                : new DeployDeviceSummary(decision.Mode, decision.IpaGames.Count, plans.Count, device.App.PackageVersion ?? "unknown", expectedPackageVersion),
            OrphanedGames: orphanedGames.Count > 0 ? orphanedGames : null);
        }
        catch (OperationCanceledException)
        {
            // A user stop is not a failure: name the running step and let the UI go back to
            // a deployable state. Every process started by that step was already killed by
            // ProcessRunner (process tree) before the exception reached here.
            var step = tracker.Step;
            Report(progress, step, DeployStepStatus.Cancelled, string.Empty);
            log?.Invoke("deploy: cancelled by the user; running tool process trees were terminated.");
            return new DeployOutcome(false, step, "deploy_cancelled",
                "The deploy was cancelled by the user.", null, null, null, games, Retryable: true, Cancelled: true);
        }
    }

    /// <summary>One actionable message for a missing Windows LLVM/3dsrecomp payload.</summary>
    public const string LocalBuildFix =
        "This launcher needs 3dsrecomp.exe and the official LLVM 23.1.7 tools (clang.exe, llvm-ar.exe, ld64.lld.exe, lib/clang/23/include). "
        + "Install LLVM 23.1.7 for Windows x86_64 and build 3dsrecomp once, or place both under the launcher's distribution Bin/ (Bin/3dsrecomp.exe and Bin/llvm/), then press Retry.";

    /// <summary>
    /// The bundle id a device read/push must use before the (possible) install: the last
    /// installed app, the user's override, or the shell template bundle id.
    /// </summary>
    private string? ResolvePushBundleId(DeployRequest request)
    {
        if (!string.IsNullOrWhiteSpace(_workspace.State.InstalledBundleId))
        {
            return _workspace.State.InstalledBundleId!.Trim();
        }
        if (!string.IsNullOrWhiteSpace(request.BundleIdOverride))
        {
            return request.BundleIdOverride.Trim();
        }
        return string.IsNullOrWhiteSpace(_shell?.BundleId) ? null : _shell!.BundleId.Trim();
    }

    /// <summary>Local ROM size for one library game (cheap; never reads the file).</summary>
    private long? LocalRomBytes(string titleId)
    {
        var entry = _workspace.Find(titleId);
        if (entry is null)
        {
            return null;
        }
        try
        {
            // For a .32a-imported game this is the embedded GameRom, not the archive.
            return GameRomResolver.Resolve(entry, RomCacheDirectory, out _)?.Bytes;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return null;
        }
    }

    /// <summary>Launcher-owned cache for ROMs pulled out of imported .32a files.</summary>
    private string RomCacheDirectory => Path.Combine(_workspace.WorkDirectory, "rom-cache");

    /// <summary>
    /// Resolve the GamePack of an installed game that must stay inside a recomposed app.
    /// Reuses the cached build when current, otherwise the existing pack file (keeping the
    /// game runnable beats dropping it), and only rebuilds when there is no pack at all.
    /// Null means the game cannot be kept; the caller logs it and continues (its data on the
    /// phone is untouched).
    /// </summary>
    private async Task<ComposedPack?> PrepareKeptPackAsync(LibraryEntry entry, Action<string>? log, CancellationToken cancellationToken)
    {
        var displayName = LauncherGameDataPusher.DisplayName(entry);
        var cached = await ResolveCachedBuildAsync(entry, forceRebuild: false, cancellationToken).ConfigureAwait(false);
        if (cached.PackPath is not null && File.Exists(cached.PackPath))
        {
            log?.Invoke("compose: keeping installed game " + entry.TitleID + " (" + displayName + ") in the updated app: " + cached.Detail);
            return new ComposedPack(entry.TitleID, displayName, entry.ProductCode, LauncherInfo.GamePackAbiVersion, cached.PackPath);
        }
        if (entry.Pack is { IsPlaceholder: false } && !string.IsNullOrWhiteSpace(entry.PackPath) && File.Exists(entry.PackPath))
        {
            log?.Invoke("compose: keeping installed game " + entry.TitleID + " with its existing GamePack (not rebuilt: " + cached.Detail + ")");
            return new ComposedPack(entry.TitleID, displayName, entry.ProductCode, LauncherInfo.GamePackAbiVersion, entry.PackPath);
        }
        var rom = _buildProvider is null ? null : GameRomResolver.Resolve(entry, RomCacheDirectory, out _);
        if (_buildProvider is null || rom is null)
        {
            log?.Invoke("compose: installed game " + entry.TitleID + " has no usable GamePack and no ROM to rebuild it");
            return null;
        }
        try
        {
            var romHint = BuildFingerprint.Hint(entry.Build, rom.Path);
            var outcome = await _buildProvider.BuildAsync(
                new PackBuildRequest(entry.TitleID, displayName, entry.ProductCode, rom.Path, _workspace.WorkDirectory, _workspace.BuildOptions, romHint),
                progress: null,
                line => log?.Invoke("[build] " + line),
                cancellationToken).ConfigureAwait(false);
            if (!outcome.Success || !outcome.Installable || string.IsNullOrWhiteSpace(outcome.PackPath))
            {
                log?.Invoke("compose: rebuild of installed game " + entry.TitleID + " failed (" + (outcome.ErrorCode ?? "build_failed") + "); it stays out of the app update");
                return null;
            }
            entry.Pack = outcome.Pack;
            entry.PackPath = outcome.PackPath;
            entry.State = "built";
            entry.BuiltAt = DateTimeOffset.UtcNow;
            entry.Build = await CaptureBuildArtifactAsync(entry, outcome, cancellationToken).ConfigureAwait(false);
            _workspace.SaveState();
            return new ComposedPack(entry.TitleID, displayName, entry.ProductCode, LauncherInfo.GamePackAbiVersion, outcome.PackPath);
        }
        catch (LauncherToolException error)
        {
            log?.Invoke("compose: rebuild of installed game " + entry.TitleID + " failed (" + error.Code + "); it stays out of the app update");
            return null;
        }
    }

    /// <summary>
    /// Library entries the deploy marker must describe after a successful run:
    /// all games inside the app after a (re)install, or the current installed set for a
    /// data-only update (selected + everything the phone already reports).
    /// </summary>
    private List<LibraryEntry> MarkerEntries(DeviceDeployDecision decision, DeviceDeploySnapshot device, IReadOnlyList<LibraryEntry> selected)
    {
        if (decision.Mode is DeviceDeployMode.FullInstall or DeviceDeployMode.Reinstall)
        {
            return decision.IpaGames.ToList();
        }
        var entries = new List<LibraryEntry>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in selected)
        {
            if (seen.Add(GameInfoWriter.NormalizeTitleId(entry.TitleID)))
            {
                entries.Add(entry);
            }
        }
        foreach (var titleId in DeviceDeployPlanner.CollectInstalledIds(device))
        {
            if (!seen.Add(titleId))
            {
                continue;
            }
            var entry = _workspace.Find(titleId);
            if (entry is not null)
            {
                entries.Add(entry);
            }
        }
        return entries;
    }

    /// <summary>Update one selected game's row in the deploy result (rows are keyed by title id).</summary>
    private static void MarkGame(List<DeployGameResult> games, string titleId, Func<DeployGameResult, DeployGameResult> update)
    {
        for (var index = 0; index < games.Count; index++)
        {
            if (string.Equals(games[index].TitleID, titleId, StringComparison.OrdinalIgnoreCase))
            {
                games[index] = update(games[index]);
            }
        }
    }

    /// <summary>
    /// Reuse decision for one selected game: only a recorded buildCompatVersion + ROM
    /// SHA-256 match (and a pack file that still exists) allows skipping the rebuild.
    /// </summary>
    private async Task<CachedBuild> ResolveCachedBuildAsync(LibraryEntry entry, bool forceRebuild, CancellationToken cancellationToken)
    {
        if (forceRebuild)
        {
            return new CachedBuild(null, null, null, "a rebuild was requested");
        }
        var packPath = ResolveExistingPackPath(entry);
        if (_buildCompatibility is null)
        {
            // Compatibility injection is optional so the pipeline stays testable with pure
            // fakes; the shipped launcher always supplies a real provider.
            return packPath is null
                ? new CachedBuild(null, null, null, "no built GamePack exists")
                : new CachedBuild(packPath, entry.Build?.BuildCompatShort, entry.Build?.RomSha256, "the existing GamePack is reused");
        }
        var rom = GameRomResolver.Resolve(entry, RomCacheDirectory, out _);
        if (rom is null)
        {
            return new CachedBuild(null, null, null, "the ROM file is missing");
        }
        var compatibility = await _buildCompatibility.ResolveAsync(cancellationToken).ConfigureAwait(false);
        var romSha256 = BuildFingerprint.MatchesUnchangedRom(entry.Build, rom.Path)
            ? entry.Build!.RomSha256
            : await FileHashes.Sha256Async(rom.Path, cancellationToken).ConfigureAwait(false);
        var decision = BuildCachePolicy.Evaluate(entry.Build, compatibility.BuildCompatVersion, romSha256, packPath);
        return decision.Reuse
            ? new CachedBuild(packPath, compatibility.ShortVersion, romSha256, decision.Detail)
            : new CachedBuild(null, compatibility.ShortVersion, romSha256, decision.Detail);
    }

    /// <summary>Record the buildCompatVersion marker + ROM SHA-256 in the workspace state.</summary>
    private async Task<BuildArtifact> CaptureBuildArtifactAsync(LibraryEntry entry, PackBuildOutcome outcome, CancellationToken cancellationToken)
    {
        var compatibility = _buildCompatibility is null
            ? null
            : await _buildCompatibility.ResolveAsync(cancellationToken).ConfigureAwait(false);
        var rom = GameRomResolver.Resolve(entry, RomCacheDirectory, out _);
        return await BuildArtifacts.CaptureAsync(outcome, compatibility, rom?.Path ?? entry.RomPath, DateTimeOffset.UtcNow, cancellationToken).ConfigureAwait(false);
    }

    private sealed record CachedBuild(string? PackPath, string? CompatibilityShort, string? RomSha256, string Detail);

    private string? ResolveExistingPackPath(LibraryEntry entry)
    {
        if (entry.Pack is null || entry.Pack.IsPlaceholder)
        {
            return null;
        }
        if (!string.IsNullOrWhiteSpace(entry.PackPath) && File.Exists(entry.PackPath))
        {
            return entry.PackPath;
        }
        var fallback = DefaultPackPath(entry.TitleID);
        return File.Exists(fallback) ? fallback : null;
    }

    private string DefaultPackPath(string titleId) =>
        Path.Combine(_workspace.OutRoot, "packages", GameInfoWriter.NormalizeTitleId(titleId), GameInfoWriter.GamePackFileName);

    private static void Report(IProgress<DeployProgress>? progress, DeployStepKind step, DeployStepStatus status, string message, double? percent = null, string? titleId = null) =>
        progress?.Report(new DeployProgress(step, status, message, percent, titleId));

    private static DeployOutcome Fail(
        IProgress<DeployProgress>? progress,
        DeployStepKind step,
        string code,
        string message,
        string? fix,
        IReadOnlyList<DeployGameResult> games,
        bool retryable = true,
        IReadOnlyList<DeviceOrphanedGame>? orphanedGames = null)
    {
        progress?.Report(new DeployProgress(step, DeployStepStatus.Failed, message));
        return new DeployOutcome(false, step, code, message, fix, null, null, games, retryable, OrphanedGames: orphanedGames);
    }

    private static double BuildPercent(int index, int total, double? innerPercent) =>
        total <= 0 ? 0 : BuildEnd * (index + Math.Clamp((innerPercent ?? 0) / 100.0, 0, 1)) / total;

    private static double PushPercent(int index, int total, double? innerPercent) =>
        total <= 0 ? InstallEnd : InstallEnd + (PushEnd - InstallEnd) * (index + Math.Clamp((innerPercent ?? 0) / 100.0, 0, 1)) / total;

    private sealed class BuildProgressAdapter : IProgress<BuildProgress>
    {
        private readonly IProgress<DeployProgress>? _outer;
        private readonly string _titleId;
        private readonly string _displayName;
        private readonly int _index;
        private readonly int _total;

        public BuildProgressAdapter(IProgress<DeployProgress>? outer, string titleId, string displayName, int index, int total)
        {
            _outer = outer;
            _titleId = titleId;
            _displayName = displayName;
            _index = index;
            _total = total;
        }

        public void Report(BuildProgress value) =>
            _outer?.Report(new DeployProgress(
                DeployStepKind.Build,
                DeployStepStatus.Running,
                _displayName + ": " + value.Message,
                BuildPercent(_index, _total, value.Percent),
                _titleId));
    }

    /// <summary>Forwards progress to the UI and remembers the last step for cancellation reporting.</summary>
    private sealed class StepTrackingProgress : IProgress<DeployProgress>
    {
        private readonly IProgress<DeployProgress>? _inner;

        public StepTrackingProgress(IProgress<DeployProgress>? inner) => _inner = inner;

        public DeployStepKind Step { get; private set; } = DeployStepKind.Build;

        public void Report(DeployProgress value)
        {
            Step = value.Step;
            _inner?.Report(value);
        }
    }

    private sealed class PushProgressAdapter : IProgress<PushProgress>
    {
        private readonly IProgress<DeployProgress>? _outer;
        private readonly string _titleId;
        private readonly string _displayName;
        private readonly int _index;
        private readonly int _total;

        public PushProgressAdapter(IProgress<DeployProgress>? outer, string titleId, string displayName, int index, int total)
        {
            _outer = outer;
            _titleId = titleId;
            _displayName = displayName;
            _index = index;
            _total = total;
        }

        public void Report(PushProgress value) =>
            _outer?.Report(new DeployProgress(
                DeployStepKind.Push,
                DeployStepStatus.Running,
                _displayName + ": " + value.FileName + " " + value.Message,
                PushPercent(_index, _total, value.OverallPercent),
                _titleId));
    }
}
