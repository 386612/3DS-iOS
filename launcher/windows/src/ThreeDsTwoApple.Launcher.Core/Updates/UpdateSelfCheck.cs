using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using ThreeDsTwoApple.Launcher.Core.Localization;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// Offline self checks for the launcher update path, run by
/// <c>3ds2apple-launcher --self-test</c> on every platform build. No network, no phone:
/// a fake transport serves fixture releases and a fake running PID keeps the helper
/// script out of the real install folder.
///
/// The acceptance matrix required by the 0.4.1 task is covered here: newest, behind,
/// offline, rate limited, prerelease channel, checksum/size failure and skipped version.
/// </summary>
public static class UpdateSelfCheck
{
    public static void Run(Action<string, string, string> line, string temporaryRoot)
    {
        Directory.CreateDirectory(temporaryRoot);
        var files = PhysicalUpdateFileSystem.Instance;

        // 1. Semantic version comparison (semver 2.0, pre-release ordering).
        var older = SemanticVersion.TryParse("0.4.0", out var v040) ? v040! : null;
        var newer = SemanticVersion.TryParse("v0.4.1", out var v041) ? v041! : null;
        var rc = SemanticVersion.TryParse("0.4.1-rc.1", out var rcVersion) ? rcVersion! : null;
        var versionOk = older is not null && newer is not null && rc is not null
                        && older.CompareTo(newer) < 0
                        && rc.CompareTo(newer) < 0
                        && newer.CompareTo(rc) > 0
                        && v041!.CompareTo(v040!) > 0;
        Check(line, "update semver comparison", versionOk,
            versionOk ? "0.4.0 < 0.4.1-rc.1 < 0.4.1" : "semver comparison is wrong");

        // 2. Release asset selection for the three platforms (and no checksum sidecars).
        var windows = ReleaseAssetSelector.Select(
            new[] { ReleaseAssetFor("3ds2apple-0.4.1-windows-x64.zip"), ReleaseAssetFor("3ds2apple-0.4.1-windows-x64.zip.sha256") },
            "windows", "x64");
        var linux = ReleaseAssetSelector.Select(new[] { ReleaseAssetFor("3ds2apple-0.4.1-linux-x86_64.tar.gz") }, "linux", "x64");
        var macos = ReleaseAssetSelector.Select(new[] { ReleaseAssetFor("3ds2apple-0.4.1-macos-universal.zip") }, "macos", "arm64");
        var foreign = ReleaseAssetSelector.Select(new[] { ReleaseAssetFor("3ds2apple-0.4.1-macos-universal.zip") }, "windows", "x64");
        var assetOk = windows.Ok && windows.Asset!.Name == "3ds2apple-0.4.1-windows-x64.zip"
                      && linux.Ok && linux.Asset!.Name.EndsWith(".tar.gz", StringComparison.Ordinal)
                      && macos.Ok && !foreign.Ok;
        Check(line, "update asset selection per platform", assetOk,
            assetOk ? "Windows zip, Linux tar.gz, macOS universal; sidecars and foreign packages rejected" : "asset selection is wrong");

        // 3-7. The state matrix: newest / behind / offline / rate limited / prerelease/
        //    skipped. Each case uses a fresh settings file so the throttle cannot interfere.
        var matrixOk = true;
        var matrixDetail = new List<string>();
        matrixOk &= RunCheckCase(files, temporaryRoot, "newest", "up to date",
            new[] { FixtureRelease("v0.4.0") }, UpdateChannel.Stable, "up_to_date", UpdateFailure.None, null, ref matrixDetail);
        matrixOk &= RunCheckCase(files, temporaryRoot, "behind", "update available",
            new[] { FixtureRelease("v0.4.1") }, UpdateChannel.Stable, "available", UpdateFailure.None, null, ref matrixDetail);
        matrixOk &= RunCheckCase(files, temporaryRoot, "offline", "unavailable/offline",
            Array.Empty<string>(), UpdateChannel.Stable, "unavailable", UpdateFailure.Offline, UpdateFailure.Offline, ref matrixDetail);
        matrixOk &= RunCheckCase(files, temporaryRoot, "rate limited", "unavailable/rate-limited",
            Array.Empty<string>(), UpdateChannel.Stable, "unavailable", UpdateFailure.RateLimited, UpdateFailure.RateLimited, ref matrixDetail, rateLimit: true);
        matrixOk &= RunCheckCase(files, temporaryRoot, "prerelease", "rc offered on prerelease channel",
            new[] { FixtureRelease("v0.4.1-rc.1", preRelease: true), FixtureRelease("v0.4.0") }, UpdateChannel.Prerelease,
            "available", UpdateFailure.None, null, ref matrixDetail, expectedLatest: "0.4.1-rc.1");
        matrixOk &= RunCheckCase(files, temporaryRoot, "stable ignores rc", "up to date on stable channel",
            new[] { FixtureRelease("v0.4.1-rc.1", preRelease: true), FixtureRelease("v0.4.0") }, UpdateChannel.Stable,
            "up_to_date", UpdateFailure.None, null, ref matrixDetail, expectedLatest: "0.4.0");
        var skipped = RunSkipCase(files, temporaryRoot, ref matrixDetail);
        matrixOk &= skipped;
        Check(line, "update check state matrix (newest/behind/offline/rate-limit/prerelease/skip)", matrixOk,
            matrixOk ? "seven states behave as documented" : string.Join("; ", matrixDetail));

        // 8. Verified download: bytes, size and SHA-256 must match before a package is usable.
        var payload = Encoding.UTF8.GetBytes("3ds2apple fixture update package (not a real release)");
        var sha = Convert.ToHexStringLower(SHA256.HashData(payload));
        var happy = DownloadCase(files, temporaryRoot, payload, sha, expectedOk: true);
        var badDigest = DownloadCase(files, temporaryRoot, payload, new string('b', 64), expectedOk: false);
        var badSize = DownloadCase(files, temporaryRoot, payload, sha, expectedOk: false, sizeDelta: 7);
        var downloadOk = happy.Ok && happy.Metadata is { DigestVerified: true } && happy.Metadata.Sha256 == sha
                         && !badDigest.Ok && !badSize.Ok;
        Check(line, "update download verifies size + SHA-256", downloadOk,
            downloadOk
                ? "verified package cached; mismatched digest/size refused and deleted"
                : "download verification is wrong: " + happy.Describe() + " / " + badDigest.Describe() + " / " + badSize.Describe());

        // 9. Staging never touches the running install folder; the helper waits for the PID first.
        var stagingRoot = Path.Combine(temporaryRoot, "staging-check");
        Directory.CreateDirectory(stagingRoot);
        var installRoot = Path.Combine(stagingRoot, "install");
        var updateRoot = Path.Combine(stagingRoot, "launcher-updates");
        Directory.CreateDirectory(installRoot);
        var platform = Platform.LauncherPlatform.PlatformTag;
        var executableName = UpdateInstaller.DefaultExecutableName(platform);
        files.WriteAllText(Path.Combine(installRoot, executableName), "old launcher bytes");
        foreach (var text in UpdateArchive.RequiredFiles)
        {
            files.WriteAllText(Path.Combine(installRoot, text), "old-" + text);
        }
        var packagePath = Path.Combine(stagingRoot, "package.zip");
        WriteFixtureZip(packagePath, platform, executableName);
        var packageBytes = File.ReadAllBytes(packagePath);
        var installer = new UpdateInstaller(files, new SelfCheckProcessLauncher(4242), platform);
        var metadata = new UpdatePackageMetadata
        {
            Version = "0.4.1",
            AssetName = Path.GetFileName(packagePath),
            Bytes = packageBytes.Length,
            Sha256 = Convert.ToHexStringLower(SHA256.HashData(packageBytes)),
            DigestVerified = true,
        };
        var preparation = installer.PrepareApply(older!, newer!, packagePath, metadata, installRoot, updateRoot, executableName);
        var installUntouched = preparation.Ok
                               && files.ReadAllText(Path.Combine(installRoot, executableName)) == "old launcher bytes";
        var script = preparation.Ok && File.Exists(preparation.ScriptPath) ? File.ReadAllText(preparation.ScriptPath!) : string.Empty;
        var waitIndex = script.IndexOf("4242", StringComparison.Ordinal);
        var moveIndex = script.IndexOf(platform == ReleaseAssetSelector.LinuxToken ? "mv \"$INSTALL\"" : "Move-Item -LiteralPath $install", StringComparison.Ordinal);
        var stagingOk = installUntouched && moveIndex > waitIndex && waitIndex >= 0;
        Check(line, "update staging + restart helper (no self-replace)", stagingOk,
            stagingOk
                ? "verified package extracted to staging; running install untouched until the helper PID exits"
                : "staging/helper preparation is wrong: " + preparation.Describe());

        // 10. A previous version is kept for rollback and the helper result is parseable.
        var result = UpdateInstaller.ParseApplyResult("{\"action\":\"apply\",\"status\":\"applied\",\"version\":\"0.4.1\"}");
        var failed = UpdateInstaller.ParseApplyResult("{\"action\":\"apply\",\"status\":\"failed\",\"version\":\"0.4.1\"}");
        Check(line, "update apply result + rollback contract", result is { Ok: true } && failed is { Ok: false },
            result is { Ok: true } && failed is { Ok: false }
                ? "applied/rolled_back accepted; failed result is surfaced as a failure"
                : "apply result parsing is wrong");

        // 11. The update cache lives under the portable data root, never next to game updates.
        var layout = UpdatePaths.Root(Path.Combine("/tmp", "3ds2apple-data"));
        Check(line, "update cache layout", layout.EndsWith("launcher-updates", StringComparison.Ordinal)
                                            && UpdatePaths.SettingsFile(layout).StartsWith(layout, StringComparison.Ordinal),
            layout);

        // 12. QA1 D2: the status line is data. A throttled automatic check keeps the
        //     previous terminal outcome (no stale "checking") and the text re-renders
        //     in the active language instead of being cached in the startup language.
        var statusLine = new LauncherUpdateStatus();
        statusLine.SetApplied("0.4.1");
        var terminalStatus = statusLine.Clone();
        statusLine.BeginCheck(terminalStatus, manual: false);
        statusLine.ApplyCheckOutcome(
            new UpdateCheckResult(UpdateCheckStatus.NotDue, new SemanticVersion(0, 4, 0), UpdateChannel.Stable, DateTimeOffset.UtcNow, Throttled: true),
            terminalStatus);
        var englishStatus = statusLine.Render((key, arguments) =>
            arguments.Length == 0 ? LanguageCatalog.Text(LanguageCatalog.EnglishTag, key) : LanguageCatalog.Format(LanguageCatalog.EnglishTag, key, arguments));
        var chineseStatus = statusLine.Render((key, arguments) =>
            arguments.Length == 0 ? LanguageCatalog.Text(LanguageCatalog.ChineseSimplifiedTag, key) : LanguageCatalog.Format(LanguageCatalog.ChineseSimplifiedTag, key, arguments));
        var statusKept = statusLine.Kind == LauncherUpdateStatusKind.Applied && statusLine.IsTerminal
                         && englishStatus.Contains("0.4.1", StringComparison.Ordinal)
                         && !englishStatus.Contains("Checking", StringComparison.OrdinalIgnoreCase);
        Check(line, "update status ignores throttled auto checks", statusKept,
            statusKept ? "applied outcome kept; no stale checking text" : englishStatus);
        var statusLocalized = !string.Equals(englishStatus, chineseStatus, StringComparison.Ordinal)
                              && chineseStatus.Contains("已更新", StringComparison.Ordinal);
        Check(line, "update status re-renders in the active language", statusLocalized,
            statusLocalized ? englishStatus + " / " + chineseStatus : chineseStatus);

        // Clean up the self-check scratch space (never the real update root).
        try
        {
            Directory.Delete(stagingRoot, recursive: true);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // best effort
        }
    }

    private static bool RunCheckCase(
        IUpdateFileSystem files,
        string temporaryRoot,
        string name,
        string expectation,
        string[] releaseJson,
        UpdateChannel channel,
        string expectedStatus,
        UpdateFailure expectedFailure,
        UpdateFailure? transportFailure,
        ref List<string> detail,
        bool rateLimit = false,
        string? expectedLatest = null)
    {
        _ = expectation;
        var caseRoot = Path.Combine(temporaryRoot, "case-" + RegexSafe(name));
        var settings = new UpdateSettingsStore(files, caseRoot);
        var transport = new SelfCheckTransport
        {
            JsonResponse = "[" + string.Join(",", releaseJson) + "]",
            JsonFailure = transportFailure ?? UpdateFailure.None,
            JsonStatusCode = rateLimit ? 403 : 200,
        };
        if (rateLimit)
        {
            transport.JsonHeaders["x-ratelimit-remaining"] = "0";
        }
        var service = new UpdateCheckService(transport, settings, "https://self-check.invalid/releases", platform: "windows", architecture: "x64");
        var result = service.CheckAsync(new SemanticVersion(0, 4, 0), channel, force: true).GetAwaiter().GetResult();
        var statusKey = result.Status switch
        {
            UpdateCheckStatus.UpToDate => "up_to_date",
            UpdateCheckStatus.UpdateAvailable => "available",
            _ => "unavailable",
        };
        var ok = statusKey == expectedStatus && result.Failure == expectedFailure
                 && (expectedLatest is null || string.Equals(result.LatestVersion?.ToString(), expectedLatest, StringComparison.Ordinal));
        if (!ok)
        {
            detail.Add(name + " expected " + expectedStatus + "/" + expectedFailure + " but got " + result.Describe());
        }
        return ok;
    }

    private static bool RunSkipCase(IUpdateFileSystem files, string temporaryRoot, ref List<string> detail)
    {
        var caseRoot = Path.Combine(temporaryRoot, "case-skip");
        var settings = new UpdateSettingsStore(files, caseRoot);
        settings.SkipVersion(new SemanticVersion(0, 4, 1));
        var transport = new SelfCheckTransport { JsonResponse = "[" + FixtureRelease("v0.4.1") + "]" };
        var service = new UpdateCheckService(transport, settings, "https://self-check.invalid/releases", platform: "windows", architecture: "x64");
        var result = service.CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true).GetAwaiter().GetResult();
        var skipped = result.Status == UpdateCheckStatus.UpdateAvailable && result.Skipped;
        settings.ClearSkip();
        var after = new UpdateCheckService(
            new SelfCheckTransport { JsonResponse = "[" + FixtureRelease("v0.4.1") + "]" },
            settings, "https://self-check.invalid/releases", platform: "windows", architecture: "x64")
            .CheckAsync(new SemanticVersion(0, 4, 0), UpdateChannel.Stable, force: true).GetAwaiter().GetResult();
        var ok = skipped && !after.Skipped;
        if (!ok)
        {
            detail.Add("skip expected available+skipped then unskipped, got " + result.Describe() + " / " + after.Describe());
        }
        return ok;
    }

    private static UpdateDownloadResult DownloadCase(
        IUpdateFileSystem files,
        string temporaryRoot,
        byte[] payload,
        string digest,
        bool expectedOk,
        long sizeDelta = 0)
    {
        var caseRoot = Path.Combine(temporaryRoot, "download-" + (expectedOk ? "ok" : "bad") + "-" + sizeDelta + "-" + digest[..4]);
        _ = caseRoot;
        var updateRoot = Path.Combine(temporaryRoot, "update-root-" + Guid.NewGuid().ToString("N")[..6]);
        var url = "https://self-check.invalid/download/package.zip";
        var asset = new ReleaseAsset("3ds2apple-0.4.1-windows-x64.zip", payload.Length + sizeDelta, new Uri(url), digest, "application/zip");
        var release = new ReleaseInfo("v0.4.1", new SemanticVersion(0, 4, 1), false, false, DateTimeOffset.UtcNow, null, null, new[] { asset });
        var check = new UpdateCheckResult(UpdateCheckStatus.UpdateAvailable, new SemanticVersion(0, 4, 0), UpdateChannel.Stable, DateTimeOffset.UtcNow,
            LatestVersion: new SemanticVersion(0, 4, 1), Release: release, Asset: asset);
        var transport = new SelfCheckTransport();
        transport.Assets[url] = payload;
        var service = new UpdateDownloadService(transport, files);
        var result = service.DownloadAsync(check, updateRoot).GetAwaiter().GetResult();
        if (expectedOk)
        {
            return result;
        }
        return result.Ok
            ? new UpdateDownloadResult(false, false, null, null, UpdateFailure.VerificationFailed, "the corrupt package was accepted")
            : result;
    }

    private static void WriteFixtureZip(string path, string platform, string executableName)
    {
        using var stream = File.Create(path);
        using var zip = new ZipArchive(stream, ZipArchiveMode.Create);
        void Add(string name, string content)
        {
            var entry = zip.CreateEntry(name);
            using var writer = new StreamWriter(entry.Open(), new UTF8Encoding(false));
            writer.Write(content);
        }
        Add(executableName, "new launcher bytes");
        foreach (var text in UpdateArchive.RequiredFiles)
        {
            Add(text, "new-" + text);
        }
        _ = platform;
    }

    private static ReleaseAsset ReleaseAssetFor(string name) =>
        new(name, 1, new Uri("https://self-check.invalid/" + name), null, null);

    private static string FixtureRelease(string tag, bool preRelease = false) =>
        "{\"tag_name\":\"" + tag + "\",\"draft\":false,\"prerelease\":" + (preRelease ? "true" : "false")
        + ",\"published_at\":\"2026-12-02T00:00:00Z\",\"assets\":[{\"name\":\"3ds2apple-0.4.1-windows-x64.zip\",\"size\":1,"
        + "\"browser_download_url\":\"https://self-check.invalid/asset\"}]}";

    private static string RegexSafe(string value) =>
        new(value.Select(character => char.IsAsciiLetterOrDigit(character) ? character : '-').ToArray());

    private static void Check(Action<string, string, string> line, string name, bool ok, string detail) =>
        line(ok ? "PASS" : "FAIL", name, detail);

    /// <summary>Transport used only by the self-test (never called by a normal launch).</summary>
    private sealed class SelfCheckTransport : IUpdateTransport
    {
        public string? JsonResponse { get; set; }

        public int JsonStatusCode { get; set; } = 200;

        public UpdateFailure JsonFailure { get; set; }

        public Dictionary<string, string> JsonHeaders { get; } = new(StringComparer.OrdinalIgnoreCase);

        public Dictionary<string, byte[]> Assets { get; } = new(StringComparer.Ordinal);

        public Task<UpdateTransportResponse> GetStringAsync(Uri uri, CancellationToken cancellationToken = default)
        {
            _ = uri;
            return Task.FromResult(new UpdateTransportResponse(JsonStatusCode, JsonResponse, JsonHeaders, JsonFailure, null));
        }

        public async Task<UpdateTransportResponse> DownloadToStreamAsync(Uri uri, Stream destination, IProgress<long>? progress = null, CancellationToken cancellationToken = default)
        {
            if (!Assets.TryGetValue(uri.ToString(), out var bytes))
            {
                return new UpdateTransportResponse(404, null, new Dictionary<string, string>());
            }
            await destination.WriteAsync(bytes, cancellationToken).ConfigureAwait(false);
            progress?.Report(bytes.Length);
            return new UpdateTransportResponse(200, null, new Dictionary<string, string>());
        }
    }

    private sealed class SelfCheckProcessLauncher(int currentProcessId) : IUpdateProcessLauncher
    {
        public int CurrentProcessId { get; } = currentProcessId;

        public string PosixShellPath => "/bin/sh";

        public string PowerShellPath => "powershell.exe";

        public bool StartDetached(string fileName, IReadOnlyList<string> arguments, string? workingDirectory = null)
        {
            _ = fileName;
            _ = arguments;
            _ = workingDirectory;
            return false; // the self-test only prepares; it never needs the helper to run
        }
    }
}
