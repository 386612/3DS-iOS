using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Tools;

/// <summary>Result of <c>3ds2apple-pack rom inspect --json</c>.</summary>
public sealed record RomInspectResult(
    IReadOnlyList<RomInfo> Roms,
    IReadOnlyList<string> Errors,
    string RawOutput)
{
    public bool Ok => Errors.Count == 0;
}

/// <summary>One package entry returned by <c>packages add --json</c>.</summary>
public sealed record ImportedPackage(
    string TitleID,
    string DisplayName,
    string ProductCode,
    string PackageDir,
    string RomPath,
    string Status,
    IReadOnlyDictionary<string, string>? DisplayNames = null,
    string? Publisher = null,
    string? CoverPath = null,
    string? Region = null);

/// <summary>Result of <c>packages add --json</c>.</summary>
public sealed record PackageAddResult(
    IReadOnlyList<ImportedPackage> Packages,
    IReadOnlyList<string> Errors,
    ProcessResult Process)
{
    public bool Ok => Errors.Count == 0 && Process.Ok;
}

/// <summary>Result of <c>packages list --json</c>.</summary>
public sealed record PackageListResult(
    IReadOnlyList<PackageInfo> Packages,
    IReadOnlyList<string> Errors,
    ProcessResult Process);

/// <summary>One .32a reported by <c>builds export --json</c>.</summary>
/// <remarks>
/// The schema-v2 payload summary fields are optional so a JSON produced by an
/// older CLI (schema v1 only) still parses; a v2 export sets them.
/// </remarks>
public sealed record ExportedBuildPackageInfo(
    string TitleID,
    string DisplayName,
    string Path,
    long Bytes,
    string Sha256,
    bool RomIncluded,
    long PackBytes,
    string PackSha256,
    IReadOnlyList<string> Warnings,
    bool UpdateIncluded = false,
    int? UpdateVersion = null,
    int DlcCount = 0,
    long DlcBytes = 0);

/// <summary>Result of <c>builds export --json</c>.</summary>
public sealed record BuildPackageExportResult(
    IReadOnlyList<ExportedBuildPackageInfo> Packages,
    IReadOnlyList<string> Errors,
    string? OutputDirectory,
    ProcessResult Process)
{
    public bool Ok => Errors.Count == 0 && Packages.Count > 0 && Process.Ok;
}

/// <summary>Schema-v2 decrypted update CIA recovered by <c>builds import</c>.</summary>
/// <remarks>`File` is relative to <see cref="ImportedBuildPackageInfo.PackageDir"/>
/// (`update.cia`); the launcher moves it into the workspace after import.</remarks>
public sealed record ImportedBuildUpdateInfo(
    string File,
    string TitleID,
    int Version,
    int ContentCount,
    long ContentZeroBytes,
    long Bytes,
    string Sha256,
    string? AotPackSha256);

/// <summary>Schema-v2 decrypted DLC CIA recovered by <c>builds import</c>.</summary>
/// <remarks>`File` is relative to the package directory (`dlc/<DLC_TITLEID>.cia`).
/// DLC is data-only; 0.6 launcher state keeps one DLC CIA per base game.</remarks>
public sealed record ImportedBuildDlcInfo(
    string File,
    string TitleID,
    int Version,
    int ContentCount,
    long Bytes,
    string Sha256);

/// <summary>One imported .32a reported by <c>builds import --json</c>.</summary>
public sealed record ImportedBuildPackageInfo(
    string TitleID,
    string DisplayName,
    string Path,
    string PackageDir,
    long PackBytes,
    string PackSha256,
    bool RomIncluded,
    bool Replaced,
    IReadOnlyList<string> Warnings,
    ImportedBuildUpdateInfo? Update = null,
    IReadOnlyList<ImportedBuildDlcInfo>? Dlc = null,
    long DlcBytes = 0)
{
    /// <summary>DLC entries (empty when the package carries none or is schema v1).</summary>
    public IReadOnlyList<ImportedBuildDlcInfo> DlcEntries => Dlc ?? Array.Empty<ImportedBuildDlcInfo>();

    /// <summary>Whether this package carries any schema-v2 update/DLC data.</summary>
    public bool HasPayload => Update is not null || DlcEntries.Count > 0;
}

/// <summary>Result of <c>builds import --json</c>.</summary>
public sealed record BuildPackageImportResult(
    ImportedBuildPackageInfo? Package,
    IReadOnlyList<string> Warnings,
    string? Error,
    ProcessResult Process)
{
    public bool Ok => Package is not null && Error is null && Process.Ok;
}

/// <summary>One content chunk reported by <c>pack update inspect --json</c>.</summary>
public sealed record UpdateContentInfo(int Index, long Bytes, bool Encrypted);

/// <summary>Result of <c>pack dlc inspect --json</c> (data-only DLC; low 32 title bits match the base game).</summary>
public sealed record DlcInspectResult(
    string Path,
    string Container,
    string DlcTitleID,
    string BaseTitleID,
    int Version,
    bool Encrypted,
    IReadOnlyList<UpdateContentInfo> Contents,
    ProcessResult Process)
{
    public bool Ok => Process.Ok && !Encrypted && !string.IsNullOrWhiteSpace(BaseTitleID)
                      && !string.IsNullOrWhiteSpace(DlcTitleID) && Contents.Count > 0;
}

/// <summary>Result of <c>pack update inspect --json</c>.</summary>
public sealed record UpdateInspectResult(
    string Path,
    string Container,
    string UpdateTitleID,
    string BaseTitleID,
    int Version,
    bool Encrypted,
    IReadOnlyList<UpdateContentInfo> Contents,
    long ContentZeroBytes,
    ProcessResult Process)
{
    public bool Ok => Process.Ok && !Encrypted && !string.IsNullOrWhiteSpace(BaseTitleID);
}

/// <summary>Probe result for the desktop pack CLI.</summary>
public sealed record PackCliProbe(bool Ready, string? Path, string? Version, string? Error);

/// <summary>
/// Thin, typed wrapper around the existing <c>3ds2apple-pack</c> CLI
/// (builder/pack). The launcher never re-implements ROM detection, package
/// manifests or catalogue allocation: it calls this CLI and only reads JSON.
/// All invocations are argument arrays, never shell strings.
/// </summary>
public sealed class PackCli
{
    private readonly IProcessRunner _runner;

    public PackCli(IProcessRunner runner, string executablePath, string outRoot)
    {
        _runner = runner;
        ExecutablePath = executablePath;
        OutRoot = outRoot;
    }

    public string ExecutablePath { get; }

    /// <summary>Output root; packages live in <c>&lt;out&gt;/packages/&lt;TITLE_ID&gt;</c>.</summary>
    public string OutRoot { get; }

    public static PackCli? Create(IProcessRunner runner, ToolLocator locator, string outRoot)
    {
        var path = locator.FindPackCli();
        return path is null ? null : new PackCli(runner, path, outRoot);
    }

    public async Task<PackCliProbe> ProbeAsync(CancellationToken cancellationToken = default)
    {
        var result = await _runner.RunAsync(
            new ProcessRequest(ExecutablePath, new[] { "--version" }, Timeout: TimeSpan.FromSeconds(20)),
            cancellationToken: cancellationToken).ConfigureAwait(false);
        if (!result.Started)
        {
            return new PackCliProbe(false, ExecutablePath, null, result.Combined.Trim());
        }
        if (!result.Ok)
        {
            return new PackCliProbe(false, ExecutablePath, null, result.Combined.Trim());
        }
        return new PackCliProbe(true, ExecutablePath, ToolLocator.FirstVersionLikeToken(result.Combined), null);
    }

    /// <summary>Detect title ID / product code / display name from ROM headers only.</summary>
    public async Task<RomInspectResult> InspectAsync(string romPath, CancellationToken cancellationToken = default)
    {
        var process = await RunPackAsync(new[] { "rom", "inspect", romPath }, cancellationToken).ConfigureAwait(false);
        using var document = Json.TryParse(process.StdOut);
        var roms = new List<RomInfo>();
        var errors = new List<string>();
        if (document is not null)
        {
            foreach (var element in Json.Array(document.RootElement, "roms"))
            {
                var titleId = Json.String(element, "titleID", "titleId", "title_id");
                if (string.IsNullOrWhiteSpace(titleId))
                {
                    continue;
                }
                roms.Add(new RomInfo(
                    Json.String(element, "path") ?? romPath,
                    Json.String(element, "container") ?? "?",
                    titleId.ToUpperInvariant(),
                    Json.String(element, "productCode"),
                    Json.String(element, "displayName") ?? Path.GetFileNameWithoutExtension(romPath),
                    Json.Long(element, "bytes") ?? 0,
                    Json.Long(element, "contentBytes"),
                    (int?)Json.Long(element, "titleVersion"),
                    Json.String(element, "region")));
            }
            foreach (var element in Json.Array(document.RootElement, "errors"))
            {
                errors.Add(Json.String(element, "error") ?? Json.String(element, "message") ?? element.GetRawText());
            }
        }
        else if (!process.Ok)
        {
            errors.Add(FirstMeaningfulLine(process));
        }
        return new RomInspectResult(roms, errors, process.StdOut);
    }

    /// <summary>
    /// Import one or more ROMs: creates package dirs and queue entries (headers only).
    /// <paramref name="force"/> is set for a re-import of a game that is already in the
    /// library: the CLI then refreshes the SMDH metadata and re-extracts an automatically
    /// generated (coverSource=smdh) cover, while an existing built GamePack is kept.
    /// </summary>
    public async Task<PackageAddResult> AddAsync(IReadOnlyList<string> romPaths, string? displayName, bool force = false, CancellationToken cancellationToken = default)
    {
        var arguments = new List<string> { "packages", "add", "--roms" };
        arguments.AddRange(romPaths);
        if (!string.IsNullOrWhiteSpace(displayName))
        {
            arguments.Add("--display-name");
            arguments.Add(displayName);
        }
        if (force)
        {
            arguments.Add("--force");
        }
        var process = await RunPackAsync(arguments, cancellationToken).ConfigureAwait(false);
        return ParseAdd(process);
    }

    /// <summary>List queued/built packages.</summary>
    /// <summary>Inspect a decrypted update CIA/CXI. An encrypted update exits nonzero.</summary>
    /// <summary>Inspect a decrypted DLC CIA via <c>3ds2apple-pack dlc inspect --json</c>.</summary>
    public async Task<DlcInspectResult> InspectDlcAsync(string dlcPath, CancellationToken cancellationToken = default)
    {
        var process = await RunPackAsync(new[] { "dlc", "inspect", dlcPath }, cancellationToken).ConfigureAwait(false);
        using var document = Json.TryParse(process.StdOut);
        var root = document?.RootElement;
        var contents = new List<UpdateContentInfo>();
        if (root is { ValueKind: JsonValueKind.Object })
        {
            foreach (var element in Json.Array(root.Value, "contents"))
            {
                contents.Add(new UpdateContentInfo(
                    (int)(Json.Long(element, "index") ?? 0),
                    Json.Long(element, "bytes") ?? 0,
                    Json.Bool(element, "encrypted") ?? false));
            }
        }
        return new DlcInspectResult(
            Json.String(root ?? default, "path") ?? dlcPath,
            Json.String(root ?? default, "container") ?? string.Empty,
            Json.String(root ?? default, "dlcTitleID") ?? string.Empty,
            Json.String(root ?? default, "baseTitleID") ?? string.Empty,
            (int)(Json.Long(root ?? default, "version") ?? 0),
            Json.Bool(root ?? default, "encrypted") ?? false,
            contents,
            process);
    }

    public async Task<UpdateInspectResult> InspectUpdateAsync(string updatePath, CancellationToken cancellationToken = default)
    {
        var process = await RunPackAsync(new[] { "update", "inspect", updatePath }, cancellationToken).ConfigureAwait(false);
        using var document = Json.TryParse(process.StdOut);
        var root = document?.RootElement;
        var contents = new List<UpdateContentInfo>();
        if (root is { ValueKind: JsonValueKind.Object })
        {
            foreach (var element in Json.Array(root.Value, "contents"))
            {
                contents.Add(new UpdateContentInfo(
                    (int)(Json.Long(element, "index") ?? 0),
                    Json.Long(element, "bytes") ?? 0,
                    Json.Bool(element, "encrypted") ?? false));
            }
        }
        return new UpdateInspectResult(
            Json.String(root ?? default, "path") ?? updatePath,
            Json.String(root ?? default, "container") ?? string.Empty,
            Json.String(root ?? default, "updateTitleID") ?? string.Empty,
            Json.String(root ?? default, "baseTitleID") ?? string.Empty,
            (int)(Json.Long(root ?? default, "version") ?? 0),
            Json.Bool(root ?? default, "encrypted") ?? false,
            contents,
            Json.Long(root ?? default, "contentZeroBytes") ?? 0,
            process);
    }

    /// <summary>Extract executable content 0 from a decrypted update into <paramref name="output"/>.</summary>
    public async Task<ProcessResult> ExtractUpdateContentAsync(string updatePath, string output, CancellationToken cancellationToken = default)
    {
        return await RunPackAsync(new[] { "update", "extract", updatePath, "--out", output }, cancellationToken).ConfigureAwait(false);
    }

    public async Task<PackageListResult> ListAsync(CancellationToken cancellationToken = default)
    {
        var process = await RunPackAsync(new[] { "packages", "list" }, cancellationToken).ConfigureAwait(false);
        using var document = Json.TryParse(process.StdOut);
        var packages = new List<PackageInfo>();
        var errors = new List<string>();
        if (document is not null)
        {
            foreach (var element in Json.Array(document.RootElement, "packages"))
            {
                var titleId = Json.String(element, "titleID", "titleId", "title_id");
                if (string.IsNullOrWhiteSpace(titleId))
                {
                    continue;
                }
                PackRecord? pack = null;
                if (Json.Obj(element, "pack") is { } packElement)
                {
                    pack = new PackRecord(
                        Json.String(packElement, "sha256") ?? string.Empty,
                        Json.Long(packElement, "bytes") ?? 0,
                        Json.String(packElement, "format") ?? string.Empty);
                }
                packages.Add(new PackageInfo(
                    titleId.ToUpperInvariant(),
                    Json.String(element, "displayName") ?? titleId,
                    Json.String(element, "productCode") ?? string.Empty,
                    (int)(Json.Long(element, "aotVersion") ?? 1),
                    Json.String(element, "state") ?? "?",
                    pack,
                    Json.Array(element, "issues").Select(i => i.GetString() ?? i.GetRawText()).ToList(),
                    ParseDisplayNames(element),
                    Json.String(element, "publisher"),
                    Json.String(element, "coverPath"),
                    Json.String(element, "region")));
            }
            foreach (var element in Json.Array(document.RootElement, "errors"))
            {
                errors.Add(Json.String(element, "error") ?? element.GetRawText());
            }
        }
        else if (!process.Ok)
        {
            errors.Add(FirstMeaningfulLine(process));
        }
        return new PackageListResult(packages, errors, process);
    }

    /// <summary>Adopt a real GamePack.dylib into a package (single manifest writer is the CLI).</summary>
    public async Task<ProcessResult> RecordAsync(
        string titleId,
        string packPath,
        string? displayName = null,
        string? productCode = null,
        CancellationToken cancellationToken = default)
    {
        var arguments = new List<string> { "packages", "record", "--title-id", titleId, "--pack", packPath };
        if (!string.IsNullOrWhiteSpace(displayName))
        {
            arguments.Add("--display-name");
            arguments.Add(displayName);
        }
        if (!string.IsNullOrWhiteSpace(productCode))
        {
            arguments.Add("--product-code");
            arguments.Add(productCode);
        }
        return await RunPackAsync(arguments, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Write deterministic placeholder packs (preview only; never installable).</summary>
    public async Task<ProcessResult> BuildFakeAsync(bool force, CancellationToken cancellationToken = default)
    {
        var arguments = new List<string> { "build", "--queued", "--fake" };
        if (force)
        {
            arguments.Add("--force");
        }
        return await RunPackAsync(arguments, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Verify every package manifest and pack hash.</summary>
    public Task<ProcessResult> VerifyAsync(CancellationToken cancellationToken = default) =>
        RunPackAsync(new[] { "packages", "verify" }, cancellationToken);

    /// <summary>
    /// Generate the GameCatalog.json injected into the app bundle. The Rust CLI
    /// remains the single catalogue schema writer; the launcher only copies the
    /// file it produced (and fills the optional registrationSymbol contract field).
    /// </summary>
    public async Task<ProcessResult> CatalogAsync(IReadOnlyList<string> titleIds, string catalogOutPath, bool autoLaunch = false, CancellationToken cancellationToken = default)
    {
        var arguments = new List<string> { "catalog" };
        foreach (var titleId in titleIds)
        {
            arguments.Add("--title-id");
            arguments.Add(titleId);
        }
        arguments.Add("--catalog-out");
        arguments.Add(catalogOutPath);
        if (autoLaunch)
        {
            arguments.Add("--auto-launch");
        }
        return await RunPackAsync(arguments, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Host platform tag recorded in build package manifests.</summary>
    public static string PlatformTag() =>
        OperatingSystem.IsWindows() ? "windows" : OperatingSystem.IsMacOS() ? "macos" : "linux";

    /// <summary>
    /// Export portable .32a build packages for the given titles (empty list = every
    /// built package). The Rust CLI owns the manifest format; this wrapper only
    /// passes paths/versions and parses the JSON it prints.
    /// </summary>
    public async Task<BuildPackageExportResult> ExportBuildsAsync(
        IReadOnlyList<string> titleIds,
        string outputDirectory,
        string appVersion,
        string launcherVersion,
        string? clangVersion,
        string? llvmVersion,
        string optLevel,
        bool lto,
        bool fastMath,
        IReadOnlyList<string> romDirectories,
        string? updatePath = null,
        string? aotUpdateIdentity = null,
        IReadOnlyList<string>? dlcPaths = null,
        CancellationToken cancellationToken = default)
    {
        var arguments = new List<string> { "builds", "export" };
        if (titleIds.Count == 0)
        {
            arguments.Add("--all");
        }
        else
        {
            foreach (var titleId in titleIds)
            {
                arguments.Add("--title-id");
                arguments.Add(titleId);
            }
        }
        arguments.Add("--output-dir");
        arguments.Add(outputDirectory);
        arguments.Add("--platform");
        arguments.Add(PlatformTag());
        arguments.Add("--app-version");
        arguments.Add(appVersion);
        arguments.Add("--launcher-version");
        arguments.Add(launcherVersion);
        if (!string.IsNullOrWhiteSpace(clangVersion))
        {
            arguments.Add("--toolchain-clang");
            arguments.Add(clangVersion!);
        }
        if (!string.IsNullOrWhiteSpace(llvmVersion))
        {
            arguments.Add("--toolchain-llvm");
            arguments.Add(llvmVersion!);
        }
        arguments.Add("--opt-level");
        arguments.Add(optLevel);
        if (lto)
        {
            arguments.Add("--lto");
        }
        if (fastMath)
        {
            arguments.Add("--fast-math");
        }
        foreach (var romDirectory in romDirectories)
        {
            if (!string.IsNullOrWhiteSpace(romDirectory))
            {
                arguments.Add("--rom-dir");
                arguments.Add(romDirectory);
            }
        }
        // Schema v2 payload: the update CIA is bound to the AOT pack through the
        // update identity the launcher recorded (TITLEID:VERSION:SHA256); the CLI
        // cross-checks it and refuses a mismatch. Without --update the export stays
        // a schema-v1 package that older launchers can read.
        if (!string.IsNullOrWhiteSpace(updatePath))
        {
            arguments.Add("--update");
            arguments.Add(updatePath!);
            if (!string.IsNullOrWhiteSpace(aotUpdateIdentity))
            {
                arguments.Add("--aot-update");
                arguments.Add(aotUpdateIdentity!);
            }
        }
        if (dlcPaths is not null)
        {
            foreach (var dlcPath in dlcPaths)
            {
                if (!string.IsNullOrWhiteSpace(dlcPath))
                {
                    arguments.Add("--dlc");
                    arguments.Add(dlcPath);
                }
            }
        }

        var process = await RunPackAsync(arguments, cancellationToken).ConfigureAwait(false);
        var packages = new List<ExportedBuildPackageInfo>();
        var errors = new List<string>();
        string? outputDir = outputDirectory;
        using var document = Json.TryParse(process.StdOut);
        if (document is not null)
        {
            outputDir = Json.String(document.RootElement, "outputDir") ?? outputDirectory;
            foreach (var element in Json.Array(document.RootElement, "builds"))
            {
                var titleId = Json.String(element, "titleID", "titleId", "title_id");
                var path = Json.String(element, "path");
                if (string.IsNullOrWhiteSpace(titleId) || string.IsNullOrWhiteSpace(path))
                {
                    continue;
                }
                packages.Add(new ExportedBuildPackageInfo(
                    titleId.ToUpperInvariant(),
                    Json.String(element, "displayName") ?? titleId,
                    path!,
                    Json.Long(element, "bytes") ?? 0,
                    Json.String(element, "sha256") ?? string.Empty,
                    Json.Bool(element, "romIncluded") ?? false,
                    Json.Long(element, "packBytes") ?? 0,
                    Json.String(element, "packSha256") ?? string.Empty,
                    Json.Array(element, "warnings").Select(item => item.GetString() ?? item.GetRawText()).ToList(),
                    Json.Bool(element, "updateIncluded") ?? false,
                    (int?)Json.Long(element, "updateVersion"),
                    (int)(Json.Long(element, "dlcCount") ?? 0),
                    Json.Long(element, "dlcBytes") ?? 0));
            }
            foreach (var element in Json.Array(document.RootElement, "errors"))
            {
                errors.Add(Json.String(element, "error") ?? element.GetRawText());
            }
        }
        else if (!process.Ok)
        {
            errors.Add(FirstMeaningfulLine(process));
        }
        return new BuildPackageExportResult(packages, errors, outputDir, process);
    }

    /// <summary>Validate and install one .32a build package into the packages directory.</summary>
    public async Task<BuildPackageImportResult> ImportBuildAsync(
        string packagePath,
        bool replace,
        CancellationToken cancellationToken = default)
    {
        var arguments = new List<string> { "builds", "import", packagePath };
        if (replace)
        {
            arguments.Add("--replace");
        }
        var process = await RunPackAsync(arguments, cancellationToken).ConfigureAwait(false);
        using var document = Json.TryParse(process.StdOut);
        if (document is null || !process.Ok)
        {
            var error = process.Ok
                ? "the pack CLI reported success but printed no JSON"
                : FirstMeaningfulLine(process);
            return new BuildPackageImportResult(null, Array.Empty<string>(), error, process);
        }
        var importedElement = Json.Obj(document.RootElement, "imported");
        if (importedElement is null)
        {
            return new BuildPackageImportResult(null, Array.Empty<string>(), "the pack CLI JSON has no imported build package", process);
        }
        var titleId = Json.String(importedElement.Value, "titleID", "titleId", "title_id");
        if (string.IsNullOrWhiteSpace(titleId))
        {
            return new BuildPackageImportResult(null, Array.Empty<string>(), "the imported build package JSON has no titleID", process);
        }
        var warnings = Json.Array(importedElement.Value, "warnings")
            .Select(item => item.GetString() ?? item.GetRawText())
            .ToList();
        // Schema v2: the pack CLI reports the update/DLC files it recovered into the
        // package directory; the launcher validates and moves them into the workspace.
        ImportedBuildUpdateInfo? update = null;
        if (Json.Obj(importedElement.Value, "update") is { } updateElement
            && Json.String(updateElement, "titleID") is { } updateTitle
            && !string.IsNullOrWhiteSpace(updateTitle))
        {
            update = new ImportedBuildUpdateInfo(
                Json.String(updateElement, "file") ?? "update.cia",
                updateTitle.ToUpperInvariant(),
                (int)(Json.Long(updateElement, "version") ?? 0),
                (int)(Json.Long(updateElement, "contentCount") ?? 0),
                Json.Long(updateElement, "contentZeroBytes") ?? 0,
                Json.Long(updateElement, "bytes") ?? 0,
                (Json.String(updateElement, "sha256") ?? string.Empty).ToLowerInvariant(),
                Json.String(updateElement, "aotPackSha256"));
        }
        var dlc = new List<ImportedBuildDlcInfo>();
        foreach (var dlcElement in Json.Array(importedElement.Value, "dlc"))
        {
            var dlcTitle = Json.String(dlcElement, "titleID");
            if (string.IsNullOrWhiteSpace(dlcTitle))
            {
                continue;
            }
            dlc.Add(new ImportedBuildDlcInfo(
                Json.String(dlcElement, "file") ?? string.Empty,
                dlcTitle.ToUpperInvariant(),
                (int)(Json.Long(dlcElement, "version") ?? 0),
                (int)(Json.Long(dlcElement, "contentCount") ?? 0),
                Json.Long(dlcElement, "bytes") ?? 0,
                (Json.String(dlcElement, "sha256") ?? string.Empty).ToLowerInvariant()));
        }
        var dlcBytes = Json.Long(importedElement.Value, "dlcBytes") ?? dlc.Sum(item => item.Bytes);
        var package = new ImportedBuildPackageInfo(
            titleId.ToUpperInvariant(),
            Json.String(importedElement.Value, "displayName") ?? titleId,
            Json.String(importedElement.Value, "path") ?? packagePath,
            Json.String(importedElement.Value, "packageDir") ?? string.Empty,
            Json.Long(importedElement.Value, "packBytes") ?? 0,
            Json.String(importedElement.Value, "packSha256") ?? string.Empty,
            Json.Bool(importedElement.Value, "romIncluded") ?? false,
            Json.Bool(importedElement.Value, "replaced") ?? false,
            warnings,
            update,
            dlc,
            dlcBytes);
        return new BuildPackageImportResult(package, warnings, null, process);
    }

    private Task<ProcessResult> RunPackAsync(IReadOnlyList<string> command, CancellationToken cancellationToken)
    {
        var arguments = new List<string> { "--out", OutRoot, "--json" };
        arguments.AddRange(command);
        return _runner.RunAsync(
            new ProcessRequest(ExecutablePath, arguments, Timeout: TimeSpan.FromMinutes(5)),
            cancellationToken: cancellationToken);
    }

    private static PackageAddResult ParseAdd(ProcessResult process)
    {
        var packages = new List<ImportedPackage>();
        var errors = new List<string>();
        using var document = Json.TryParse(process.StdOut);
        if (document is not null)
        {
            foreach (var element in Json.Array(document.RootElement, "packages"))
            {
                var titleId = Json.String(element, "titleID", "titleId", "title_id");
                if (string.IsNullOrWhiteSpace(titleId))
                {
                    continue;
                }
                packages.Add(new ImportedPackage(
                    titleId.ToUpperInvariant(),
                    Json.String(element, "displayName") ?? titleId,
                    Json.String(element, "productCode") ?? string.Empty,
                    Json.String(element, "packageDir") ?? string.Empty,
                    Json.String(element, "romPath") ?? string.Empty,
                    Json.String(element, "status") ?? "imported",
                    ParseDisplayNames(element),
                    Json.String(element, "publisher"),
                    Json.String(element, "coverPath"),
                    Json.String(element, "region")));
            }
            foreach (var element in Json.Array(document.RootElement, "errors"))
            {
                errors.Add(Json.String(element, "error") ?? element.GetRawText());
            }
        }
        else if (!process.Ok)
        {
            errors.Add(FirstMeaningfulLine(process));
        }
        return new PackageAddResult(packages, errors, process);
    }

    /// <summary>Parse the optional "displayNames" object (BCP-47 key -> localized short title).</summary>
    private static IReadOnlyDictionary<string, string>? ParseDisplayNames(JsonElement element)
    {
        if (Json.Obj(element, "displayNames") is not { } map)
        {
            return null;
        }
        var names = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var property in map.EnumerateObject())
        {
            if (property.Value.ValueKind == JsonValueKind.String)
            {
                var value = property.Value.GetString();
                if (!string.IsNullOrWhiteSpace(value))
                {
                    names[property.Name] = value;
                }
            }
        }
        return names.Count == 0 ? null : names;
    }

    /// <summary>
    /// Capability descriptor for one pack CLI binary. A stale 0.2.0 CLI (the
    /// 0.2.2-beta2 packaging bug) lacks the `builds` subcommand and
    /// `catalog --auto-launch`, so both Library exports are rejected by clap.
    /// </summary>
    public sealed record PackCliBinaryCapabilities(
        string Path,
        bool HasBuildsCommand,
        bool HasCatalogAutoLaunch,
        string? Error)
    {
        public bool Ok => Error is null && HasBuildsCommand && HasCatalogAutoLaunch;

        public string Describe() =>
            Error ?? (HasBuildsCommand ? "builds ok" : "missing builds")
            + "; " + (HasCatalogAutoLaunch ? "catalog --auto-launch ok" : "missing catalog --auto-launch");
    }

    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, PackCliBinaryCapabilities> BinaryCapabilities =
        new(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Static capability scan of the CLI executable. It works for the Windows PE
    /// payload on non-Windows hosts (the Linux clean-folder self-test cannot run
    /// the PE) as well as for ELF/Mach-O dev builds; the Rust literals survive
    /// stripping, so the clap subcommand/flag names are present in the binary.
    /// </summary>
    public static PackCliBinaryCapabilities InspectBinaryCapabilities(string executablePath)
    {
        if (string.IsNullOrWhiteSpace(executablePath))
        {
            return new PackCliBinaryCapabilities(string.Empty, false, false, "the pack CLI path is empty");
        }
        return BinaryCapabilities.GetOrAdd(executablePath, path =>
        {
            try
            {
                if (!File.Exists(path))
                {
                    return new PackCliBinaryCapabilities(path, false, false, "the pack CLI does not exist: " + path);
                }
                var bytes = File.ReadAllBytes(path);
                var text = System.Text.Encoding.Latin1.GetString(bytes);
                var hasBuilds = text.Contains("builds", StringComparison.Ordinal);
                // clap stores a long flag without the leading dashes, so the binary
                // literal is "auto-launch" (help output renders "--auto-launch").
                var hasAutoLaunch = text.Contains("auto-launch", StringComparison.Ordinal);
                return new PackCliBinaryCapabilities(
                    path,
                    hasBuilds,
                    hasAutoLaunch,
                    hasBuilds && hasAutoLaunch
                        ? null
                        : "the bundled 3ds2apple-pack CLI is out of date (no " + (hasBuilds ? "catalog --auto-launch" : "builds")
                          + "); rebuild the launcher package from the current builder sources (cargo build --release -p builder-pack --target x86_64-pc-windows-gnu)");
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or System.Security.SecurityException)
            {
                return new PackCliBinaryCapabilities(path, false, false, "could not read the pack CLI: " + exception.Message);
            }
        });
    }

    /// <summary>null when the binary has the required capabilities; otherwise an actionable error.</summary>
    public static string? CapabilityError(string executablePath)
    {
        var report = InspectBinaryCapabilities(executablePath);
        return report.Ok ? null : report.Error;
    }

    /// <summary>
    /// Error text for a failed CLI invocation: when clap rejected an unknown
    /// subcommand/flag (an old bundled CLI) return an actionable rebuild hint
    /// instead of the bare "For more information, try '--help'." line.
    /// </summary>
    public static string ActionableFailure(ProcessResult process)
    {
        var combined = process.Combined;
        if (combined.Contains("For more information, try", StringComparison.OrdinalIgnoreCase)
            || combined.Contains("unexpected argument", StringComparison.OrdinalIgnoreCase)
            || combined.Contains("unrecognized subcommand", StringComparison.OrdinalIgnoreCase))
        {
            return "The bundled 3ds2apple-pack CLI is out of date (it does not support the builds / catalog --auto-launch commands). "
                + "Rebuild the launcher package from the current builder sources, or set THREEDS2APPLE_PACK to a current CLI. Detail: "
                + FirstMeaningfulLine(process);
        }
        return FirstMeaningfulLine(process);
    }

    /// <summary>First non-empty diagnostic line: used when a CLI fails without emitting JSON.</summary>
    public static string FirstMeaningfulLine(ProcessResult process)
    {
        foreach (var line in process.StdOutLines.Concat(process.StdErrLines).Reverse())
        {
            var trimmed = line.Trim();
            if (trimmed.Length > 0)
            {
                return trimmed;
            }
        }
        return $"tool exited with code {process.ExitCode}" + (process.TimedOut ? " (timed out)" : string.Empty);
    }
}
