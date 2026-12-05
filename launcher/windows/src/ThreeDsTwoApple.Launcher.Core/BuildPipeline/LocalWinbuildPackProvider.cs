using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Platform;
using ThreeDsTwoApple.Launcher.Core.Tools;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.BuildPipeline;

/// <summary>
/// Resolved paths for the experimental local build: 3dsrecomp (ROM -> C -> arm64
/// objects) plus the official open-source LLVM/Clang + ld64.lld toolchain and the
/// hand-written Darwin headers from tools/winbuild. No Apple SDK is involved and
/// no Apple file is required on the PC.
/// </summary>
public sealed record LocalToolchain(
    string? RecompilerPath,
    string? LlvmBinDirectory,
    string? ResourceIncludeDirectory,
    string? DarwinStubsDirectory,
    string? ShimSourcePath,
    string? GamePackIncludeDirectory,
    string? PackCliPath,
    string? CompilerCacheHelperPath = null)
{
    /// <summary>File name of an LLVM tool on this OS (the launcher ships Windows binaries).</summary>
    public static string ToolFileName(string name) =>
        OperatingSystem.IsWindows() ? name + ".exe" : name;

    public string? ClangPath => Combine(LlvmBinDirectory, ToolFileName("clang"));
    public string? LlvmArPath => Combine(LlvmBinDirectory, ToolFileName("llvm-ar"));
    public string? Ld64LldPath => Combine(LlvmBinDirectory, ToolFileName("ld64.lld"));

    private static string? Combine(string? directory, string file) =>
        string.IsNullOrWhiteSpace(directory) ? null : Path.Combine(directory, file);

    /// <summary>Human names of everything missing; empty means the local build can run.</summary>
    public IReadOnlyList<string> MissingTools(
        Func<string, bool>? fileExists = null,
        Func<string, bool>? directoryExists = null)
    {
        var file = fileExists ?? File.Exists;
        var directory = directoryExists ?? Directory.Exists;
        var missing = new List<string>();
        // The bundled payload is always the Windows build: accept name.exe as well, so a
        // --self-test run of the packaged payload on a Linux/WSL CI host reports the truth
        // (the tools are present) instead of a false warning.
        if (!IsToolFile(file, RecompilerPath)) missing.Add("3dsrecomp.exe (missing from the launcher payload; expected at Bin/3dsrecomp.exe)");
        if (!IsToolFile(file, ClangPath)) missing.Add("clang.exe (install the official LLVM 23.1.7 release; the launcher also looks in Bin/llvm)");
        if (!IsToolFile(file, LlvmArPath)) missing.Add("llvm-ar.exe (part of the LLVM release)");
        if (!IsToolFile(file, Ld64LldPath)) missing.Add("ld64.lld.exe (part of the LLVM release)");
        if (!IsDirectory(directory, ResourceIncludeDirectory)) missing.Add("LLVM clang resource headers (lib/clang/23/include)");
        if (!IsDirectory(directory, DarwinStubsDirectory)) missing.Add("tools/winbuild/darwin-stubs/include (hand-written ISO C headers, no Apple SDK)");
        if (!IsFile(file, ShimSourcePath)) missing.Add("ios/zakuro-ios/gamepack/zk_gamepack_shim.c");
        if (!IsDirectory(directory, GamePackIncludeDirectory)) missing.Add("ios/zakuro-ios/include (zakuro_gamepack.h)");
        return missing;
    }

    private static bool IsFile(Func<string, bool> exists, string? path) =>
        !string.IsNullOrWhiteSpace(path) && exists(path);

    /// <summary>Tool binary check that also accepts the Windows ".exe" suffix.</summary>
    private static bool IsToolFile(Func<string, bool> exists, string? path) =>
        !string.IsNullOrWhiteSpace(path) && (exists(path) || exists(path + ".exe"));

    private static bool IsDirectory(Func<string, bool> exists, string? path) =>
        !string.IsNullOrWhiteSpace(path) && exists(path);
}

/// <summary>
/// Finds the local-build toolchain: explicit launcher settings override, then
/// environment variables, the bundled distribution layout, the dev checkout and
/// finally the official LLVM install location. Every path is reported; nothing
/// is guessed as ready.
/// </summary>
public static class LocalToolchainResolver
{
    public const string RepositoryEnvironmentVariable = "THREEDS2APPLE_REPO";
    public const string DarwinStubsEnvironmentVariable = "THREEDS2APPLE_DARWIN_STUBS";
    public const string LlvmEnvironmentVariable = "WINBUILD_LLVM_DIR";

    public static LocalToolchain Resolve(ToolLocator locator)
    {
        var repository = FindRepositoryRoot(locator.DistributionRoot);
        var llvm = locator.FindLlvmBinDirectory();
        return new LocalToolchain(
            RecompilerPath: locator.FindRecompiler(),
            LlvmBinDirectory: llvm,
            ResourceIncludeDirectory: FindResourceIncludeDirectory(llvm),
            DarwinStubsDirectory: FindDarwinStubs(locator, repository),
            ShimSourcePath: FindFirstFile(
                Path.Combine(locator.DistributionRoot, "tools", "winbuild", "zk_gamepack_shim.c"),
                repository is null ? null : Path.Combine(repository, "ios", "zakuro-ios", "gamepack", "zk_gamepack_shim.c")),
            GamePackIncludeDirectory: FindFirstDirectory(
                Path.Combine(locator.DistributionRoot, "tools", "winbuild", "include"),
                repository is null ? null : Path.Combine(repository, "ios", "zakuro-ios", "include")),
            PackCliPath: locator.FindPackCli(),
            CompilerCacheHelperPath: locator.FindCompilerCacheHelper());
    }

    /// <summary>Walk up from the distribution folder until the repo's winbuild stubs are found.</summary>
    public static string? FindRepositoryRoot(string distributionRoot)
    {
        var configured = Environment.GetEnvironmentVariable(RepositoryEnvironmentVariable);
        if (!string.IsNullOrWhiteSpace(configured) && Directory.Exists(configured))
        {
            return Path.GetFullPath(configured);
        }
        var current = new DirectoryInfo(Path.GetFullPath(distributionRoot));
        for (var level = 0; level < 8 && current is not null; level++)
        {
            if (Directory.Exists(Path.Combine(current.FullName, "tools", "winbuild", "darwin-stubs", "include")))
            {
                return current.FullName;
            }
            current = current.Parent;
        }
        return null;
    }

    /// <summary>lib/clang/&lt;highest version&gt;/include next to the LLVM bin folder.</summary>
    public static string? FindResourceIncludeDirectory(string? llvmBinDirectory)
    {
        if (string.IsNullOrWhiteSpace(llvmBinDirectory))
        {
            return null;
        }
        var root = Directory.GetParent(Path.GetFullPath(llvmBinDirectory).TrimEnd(Path.DirectorySeparatorChar));
        if (root is null)
        {
            return null;
        }
        var clangRoot = Path.Combine(root.FullName, "lib", "clang");
        if (!Directory.Exists(clangRoot))
        {
            return null;
        }
        var candidate = Directory.GetDirectories(clangRoot)
            .OrderByDescending(path => Version.TryParse(Path.GetFileName(path), out var version) ? version : new Version(0, 0))
            .Select(path => Path.Combine(path, "include"))
            .FirstOrDefault(Directory.Exists);
        return candidate;
    }

    private static string? FindDarwinStubs(ToolLocator locator, string? repository)
    {
        var configured = Environment.GetEnvironmentVariable(DarwinStubsEnvironmentVariable);
        return FindFirstDirectory(
            configured,
            Path.Combine(locator.DistributionRoot, "tools", "winbuild", "darwin-stubs", "include"),
            repository is null ? null : Path.Combine(repository, "tools", "winbuild", "darwin-stubs", "include"));
    }

    private static string? FindFirstDirectory(params string?[] candidates) =>
        candidates.FirstOrDefault(path => !string.IsNullOrWhiteSpace(path) && Directory.Exists(path));

    private static string? FindFirstFile(params string?[] candidates) =>
        candidates.FirstOrDefault(path => !string.IsNullOrWhiteSpace(path) && File.Exists(path));
}

/// <summary>
/// Experimental local GamePack build: runs 3dsrecomp on this PC (ROM -> generated
/// C -> arm64 objects, with a clang wrapper that has no Apple SDK), then links
/// the GamePack dylib with LLVM's ld64.lld and records it through the pack CLI.
/// Feature-flagged in the launcher until a runtime end-to-end check ships.
/// </summary>
public sealed class LocalWinbuildPackProvider : IPackBuildProvider
{
    public const string MissingToolsCode = "local_tools_missing";
    public const string RecompFailedCode = "local_recomp_failed";

    /// <summary>Generated-C object cache switches shared by the Linux wrapper and the Windows helper.</summary>
    public const string CompilerCacheEnabledEnvironmentVariable = "THREEDS2APPLE_CC_CACHE";
    public const string CompilerCacheDirectoryEnvironmentVariable = "THREEDS2APPLE_CC_CACHE_DIR";
    public const string CompilerCacheMaxMegabytesEnvironmentVariable = "THREEDS2APPLE_CC_CACHE_MAX_MB";
    public const string CompilerCacheClangEnvironmentVariable = "THREEDS2APPLE_CC_CLANG";
    public const string CompilerCacheClangShaEnvironmentVariable = "THREEDS2APPLE_CC_CLANG_SHA";
    public const string CompilerCacheDependencyShaEnvironmentVariable = "THREEDS2APPLE_CC_DEPS_SHA";
    public const string CompilerCacheFlagsBlockEnvironmentVariable = "THREEDS2APPLE_CC_FLAGS_BLOCK";
    public const string CompilerCacheExtraFlagsEnvironmentVariable = "THREEDS2APPLE_CC_EXTRA_FLAGS";
    public const int DefaultCompilerCacheMaxMegabytes = 2048;
    public const string LinkFailedCode = "local_link_failed";
    public const string InvalidPackCode = "local_invalid_pack";
    public const string RecordFailedCode = "record_failed";

    private static readonly Regex CompiledLine = new(@"^compiled (\d+) of (\d+)$", RegexOptions.Compiled);
    private static readonly Regex WroteLine = new(@"^wrote (\d+) files", RegexOptions.Compiled);

    private readonly LocalToolchain? _tools;
    private readonly PackCli? _packCli;
    private readonly IProcessRunner _runner;
    private readonly IBuildCompatibilityProvider? _compatibility;
    private readonly Func<string, bool> _fileExists;
    private readonly Func<string, bool> _directoryExists;

    public LocalWinbuildPackProvider(
        LocalToolchain? tools,
        PackCli? packCli,
        IProcessRunner runner,
        Func<string, bool>? fileExists = null,
        Func<string, bool>? directoryExists = null,
        IBuildCompatibilityProvider? compatibility = null)
    {
        _tools = tools;
        _packCli = packCli;
        _runner = runner;
        _fileExists = fileExists ?? File.Exists;
        _directoryExists = directoryExists ?? Directory.Exists;
        _compatibility = compatibility;
    }

    public string Name => "Local build (3dsrecomp + open-source LLVM/LLD on this PC)";

    public bool Installable => true;

    public async Task<PackBuildOutcome> BuildAsync(
        PackBuildRequest request,
        IProgress<BuildProgress>? progress,
        Action<string>? log,
        CancellationToken cancellationToken = default)
    {
        if (_tools is null)
        {
            return PackBuildOutcome.Failure(MissingToolsCode,
                "No local build toolchain was resolved. The launcher expects Bin/3dsrecomp and the open-source LLVM clang/llvm-ar/ld64.lld tools under Bin/llvm (or THREEDS2APPLE_REPO/WINBUILD_LLVM_DIR for a source checkout).");
        }
        var missing = _tools.MissingTools(_fileExists, _directoryExists);
        if (missing.Count > 0)
        {
            return PackBuildOutcome.Failure(MissingToolsCode,
                "The local build needs: " + string.Join("; ", missing) + ". See tools/winbuild/README.md (Windows local build) and launcher/windows/README.md.");
        }
        if (string.IsNullOrWhiteSpace(request.RomPath) || !_fileExists(request.RomPath))
        {
            return PackBuildOutcome.Failure("local_rom_missing", "The ROM file for this game is missing: " + request.RomPath);
        }
        if (_packCli is null)
        {
            return PackBuildOutcome.Failure(RecordFailedCode, "3ds2apple-pack is missing; it writes the single GameInfo.json schema.");
        }

        var buildName = BuildSlug.From(request.DisplayName, request.TitleID);
        var root = Path.Combine(request.WorkDirectory, "local-build", buildName);
        var recompDir = Path.Combine(root, "recomp");
        var objDir = Path.Combine(root, "obj");
        var dylibPath = Path.Combine(root, "GamePack-" + request.TitleID + ".dylib");
        Directory.CreateDirectory(root);
        Directory.CreateDirectory(objDir);

        var clang = _tools.ClangPath!;
        var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["CC"] = LocalToolchain.ToolFileName("clang") + " --target=arm64-apple-ios16.0",
            ["AR"] = _tools.LlvmArPath!,
            ["CPATH"] = _tools.DarwinStubsDirectory!,
            ["PATH"] = _tools.LlvmBinDirectory + Path.PathSeparator + (Environment.GetEnvironmentVariable("PATH") ?? string.Empty),
        };
        if (LauncherPlatform.IsLinux && Path.GetDirectoryName(_tools.LlvmBinDirectory) is { } llvmRoot)
        {
            // The staged Linux LLVM subset keeps its shared libraries in <llvm>/lib.
            var llvmLib = Path.Combine(llvmRoot, "lib");
            if (_directoryExists(llvmLib))
            {
                env["LD_LIBRARY_PATH"] = llvmLib + Path.PathSeparator + (Environment.GetEnvironmentVariable("LD_LIBRARY_PATH") ?? string.Empty);
            }
        }
        var advanced = (request.AdvancedOptions ?? AdvancedBuildOptions.Default).Normalized();
        if (LauncherPlatform.IsLinux)
        {
            // Linux hosts have their own /usr/include; Apple-target clang would otherwise
            // pick up the host libc headers. Use the same no-SDK wrapper as
            // tools/winbuild/recomp-port.sh: target + -nostdinc + resource headers + stubs.
            try
            {
                env["CC"] = WriteLinuxCompilerWrapper(_tools, advanced, root);
            }
            catch (IOException error)
            {
                return PackBuildOutcome.Failure(RecompFailedCode,
                    "Could not prepare the Darwin compiler wrapper: " + error.Message);
            }
            if (!advanced.IsDefault)
            {
                log?.Invoke("Advanced build settings: " + advanced.Describe());
                if (advanced.FastMath)
                {
                    log?.Invoke("warning: fast-math changes guest float results; measurement builds only");
                }
            }
        }
        else if (LauncherPlatform.IsWindows && !string.IsNullOrWhiteSpace(_tools.CompilerCacheHelperPath))
        {
            // Windows has no POSIX shell wrapper: use the bundled 3ds2apple-cc
            // compiler driver for BOTH default and advanced builds. It keeps the
            // same generated-C object cache; a missing/broken helper never gets
            // here (the path is null), so the direct-clang path remains the fallback.
            try
            {
                ConfigureWindowsCompilerCache(env, _tools, advanced, root);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException)
            {
                return PackBuildOutcome.Failure(RecompFailedCode,
                    "Could not prepare the Windows local-build compiler cache helper: " + error.Message);
            }
            LogAdvancedOptions(advanced, log);
        }
        else if (!advanced.IsDefault)
        {
            try
            {
                env["CC"] = WriteCompilerWrapper(_tools, advanced, root, request.WorkDirectory);
            }
            catch (IOException error)
            {
                return PackBuildOutcome.Failure(RecompFailedCode,
                    "Could not prepare the advanced build compiler wrapper: " + error.Message);
            }
            LogAdvancedOptions(advanced, log);
        }

        // Build-cache / retry support: the generated-C archive is the expensive
        // product of 3dsrecomp. If the previous attempt reached the archive and then
        // failed at shim/link/record (or the recorded GamePack disappeared), reuse that
        // archive instead of recompiling the ROM again. Every identity component in
        // RecompArchiveKey must match and the archive itself is re-hashed before use.
        var totalWatch = Stopwatch.StartNew();
        var phaseWatch = Stopwatch.StartNew();
        long romIdentityMs = 0, cacheProbeMs = 0, recompMs = 0, archiveCacheSaveMs = 0, shimMs = 0, linkMs = 0, recordMs = 0;
        var (romSha256, romBytes) = await ResolveRomIdentityAsync(request.RomPath, request.RomFingerprint, cancellationToken).ConfigureAwait(false);
        romIdentityMs = phaseWatch.ElapsedMilliseconds;
        phaseWatch.Restart();
        var compatibility = _compatibility is null
            ? null
            : await _compatibility.ResolveAsync(cancellationToken).ConfigureAwait(false);
        RecompArchiveKey? archiveCacheKey = null;
        string? cachedArchive = null;
        if (compatibility is not null)
        {
            var recompilerPath = _tools.RecompilerPath!;
            var (recompilerSha256, recompilerBytes) = await FileHashes.Sha256WithSizeAsync(recompilerPath, cancellationToken).ConfigureAwait(false);
            archiveCacheKey = new RecompArchiveKey(
                request.TitleID,
                romSha256,
                romBytes,
                compatibility.BuildCompatVersion,
                compatibility.RecompilerVersion,
                recompilerSha256,
                recompilerBytes,
                compatibility.BuildOptions,
                Path.Combine("recomp", "code", "librecomp.a"));
            var probe = await RecompArchiveCache.TryReuseAsync(root, archiveCacheKey, cancellationToken).ConfigureAwait(false);
            if (probe.Reused)
            {
                cachedArchive = probe.ArchivePath;
                log?.Invoke("Local build: reusing the cached generated-C archive ("
                            + probe.Detail + "). Skipping 3dsrecomp.");
                progress?.Report(new BuildProgress("recomp", 80, "Reusing cached generated C (no recompile)…"));
            }
            else
            {
                log?.Invoke("Local build: recomp cache miss: " + probe.Detail + ". Running 3dsrecomp.");
            }
        }

        cacheProbeMs = phaseWatch.ElapsedMilliseconds;
        phaseWatch.Restart();

        string archive;
        if (cachedArchive is not null)
        {
            archive = cachedArchive;
        }
        else
        {
            log?.Invoke($"Local build: {request.RomPath} -> {buildName} (3dsrecomp, then LLVM/LLD)");
            progress?.Report(new BuildProgress("recomp", 0, "Running 3dsrecomp (ROM -> C -> arm64 objects)…"));
            var ccCacheStats = Path.Combine(CompilerCacheDirectory(root), "stats.log");
            try
            {
                if (File.Exists(ccCacheStats))
                {
                    File.Delete(ccCacheStats);
                }
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                // best effort: stale stats only affect the log line
            }
            var recompArguments = new[] { "port", request.RomPath, recompDir, "--name", buildName };
            var recomp = await _runner.RunAsync(
                new ProcessRequest(_tools.RecompilerPath!, recompArguments, request.WorkDirectory, env, TimeSpan.FromMinutes(120)),
                onStdOutLine: line => OnRecompLine(line, progress, log),
                onStdErrLine: line => log?.Invoke("[recomp] " + line),
                cancellationToken: cancellationToken).ConfigureAwait(false);
            recompMs = phaseWatch.ElapsedMilliseconds;
            phaseWatch.Restart();
            if (!recomp.Ok)
            {
                return PackBuildOutcome.Failure(RecompFailedCode,
                    "3dsrecomp failed (exit " + recomp.ExitCode + "): " + FirstMeaningfulLine(recomp) + ". Run it once from a terminal to see the full log; a missing C compiler is the usual Windows cause.");
            }

            archive = Path.Combine(recompDir, "code", "librecomp.a");
            if (!_fileExists(archive))
            {
                return PackBuildOutcome.Failure(RecompFailedCode,
                    "3dsrecomp finished but produced no code/librecomp.a. Check that the ROM is a decrypted .3ds/.cci and that the LLVM clang wrapper works.");
            }

            if (archiveCacheKey is not null)
            {
                var saved = await RecompArchiveCache.SaveAsync(root, archiveCacheKey, archive, cancellationToken).ConfigureAwait(false);
                if (!saved)
                {
                    log?.Invoke("warning: the generated-C archive was built but its retry cache marker could not be written; the next attempt will recompile.");
                }
            }
            archiveCacheSaveMs = phaseWatch.ElapsedMilliseconds;
            phaseWatch.Restart();
            LogCompilerCacheStats(ccCacheStats, log);
        }

        progress?.Report(new BuildProgress("link", 90, "Linking the GamePack Mach-O with ld64.lld…"));
        var shimObject = Path.Combine(objDir, "zk_gamepack_shim.o");
        var shim = await _runner.RunAsync(
            new ProcessRequest(clang, new[]
            {
                "-target", "arm64-apple-ios16.0", "-O2", "-fPIC", "-nostdinc",
                "-isystem", _tools.ResourceIncludeDirectory!,
                "-isystem", _tools.DarwinStubsDirectory!,
                "-I", _tools.GamePackIncludeDirectory!,
                "-DZK_GAMEPACK_TITLE_ID=0x" + request.TitleID + "ULL",
                "-c", _tools.ShimSourcePath!,
                "-o", shimObject,
            }, root, Timeout: TimeSpan.FromMinutes(5)),
            onStdErrLine: line => log?.Invoke("[clang] " + line),
            cancellationToken: cancellationToken).ConfigureAwait(false);
        shimMs = phaseWatch.ElapsedMilliseconds;
        phaseWatch.Restart();
        if (!shim.Ok)
        {
            return PackBuildOutcome.Failure(LinkFailedCode, "The GamePack shim did not compile: " + FirstMeaningfulLine(shim));
        }

        var linkArguments = new[]
        {
            "-arch", "arm64",
            "-platform_version", "ios", "16.0.0", "16.0.0",
            "-dylib",
            "-undefined", "dynamic_lookup",
            "-dead_strip",
            "-install_name", "@rpath/GamePack-" + request.TitleID + ".dylib",
            "-o", dylibPath,
            shimObject, archive,
        };
        var link = await _runner.RunAsync(
            new ProcessRequest(_tools.Ld64LldPath!, linkArguments, root, Timeout: TimeSpan.FromMinutes(10)),
            onStdErrLine: line => log?.Invoke("[ld64.lld] " + line),
            cancellationToken: cancellationToken).ConfigureAwait(false);
        linkMs = phaseWatch.ElapsedMilliseconds;
        phaseWatch.Restart();
        if (!link.Ok)
        {
            return PackBuildOutcome.Failure(LinkFailedCode, "ld64.lld could not link the GamePack dylib: " + FirstMeaningfulLine(link));
        }

        progress?.Report(new BuildProgress("validate", 96, "Checking the Mach-O GamePack…"));
        if (!IsArm64MachODylib(dylibPath))
        {
            return PackBuildOutcome.Failure(InvalidPackCode,
                "The linker output is not an arm64 Mach-O dylib: " + dylibPath + ". Check the LLVM installation and the ROM's title.");
        }

        progress?.Report(new BuildProgress("record", 98, "Recording GameInfo.json through 3ds2apple-pack…"));
        var record = await _packCli.RecordAsync(request.TitleID, dylibPath, request.DisplayName, request.ProductCode, cancellationToken).ConfigureAwait(false);
        recordMs = phaseWatch.ElapsedMilliseconds;
        if (!record.Ok)
        {
            return PackBuildOutcome.Failure(RecordFailedCode, "The pack CLI could not record the pack: " + PackCli.FirstMeaningfulLine(record));
        }
        byte[] bytes;
        try
        {
            bytes = await File.ReadAllBytesAsync(dylibPath, cancellationToken).ConfigureAwait(false);
        }
        catch (IOException error)
        {
            return PackBuildOutcome.Failure(RecordFailedCode, "The recorded pack cannot be read back: " + error.Message);
        }
        var packRecord = new PackRecord(Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant(), bytes.LongLength, "gamepack-macho");
        progress?.Report(new BuildProgress("done", 100, "Real GamePack built locally"));
        totalWatch.Stop();
        log?.Invoke("Local build timing: total=" + totalWatch.ElapsedMilliseconds
            + "ms romIdentity=" + romIdentityMs
            + "ms cacheProbe=" + cacheProbeMs
            + "ms recomp=" + recompMs
            + "ms archiveCacheSave=" + archiveCacheSaveMs
            + "ms shim=" + shimMs
            + "ms link=" + linkMs
            + "ms record=" + recordMs
            + "ms cached=" + (cachedArchive is not null));
        log?.Invoke($"Local build done: {dylibPath} ({packRecord.Bytes} bytes, sha256 {packRecord.Sha256}, compat {(compatibility?.ShortVersion ?? "?")}, rom sha256 {BuildCachePolicy.ShortHash(romSha256)})");
        PruneCompilerCacheAfterBuild(root, log);
        return new PackBuildOutcome(true, true, dylibPath, packRecord, null, null, buildName, compatibility, romSha256, romBytes);
    }

    /// <summary>
    /// 3dsrecomp compiles the generated C with a fixed -O2 after CC's leading
    /// arguments, so a changed optimization level needs a wrapper that appends the
    /// codegen flags after the fixed ones. Returns the CC value for the recompiler:
    /// on Windows a space-free relative path run through cmd.exe (the recompiler's
    /// working directory is the launcher work directory); elsewhere a shell wrapper.
    /// The default options never reach this method, so the default build command is
    /// byte-for-byte unchanged.
    /// </summary>
    /// <summary>
    /// Linux no-SDK compiler wrapper for 3dsrecomp (mirrors tools/winbuild/darwin-cc.sh),
    /// extended with an optional generated-C object cache (0.3.4 M3-1 prototype).
    ///
    /// Every clang call is keyed by the generated C source, the clang binary hash, the
    /// stub/resource header trees, the codegen flags and the compiler flags (not the
    /// output/source paths). A matching key copies the cached arm64 object instead of
    /// recompiling; any mismatch or cache problem falls back to a real compile, so a
    /// cache hit cannot change the archive contents. THREEDS2APPLE_CC_CACHE=0 disables
    /// reuse and THREEDS2APPLE_CC_SERIAL=1 serialises compilers for the single-thread
    /// fallback. The wrapper stays a generated file; nothing new is shipped.
    /// </summary>
    internal static string WriteLinuxCompilerWrapper(LocalToolchain tools, AdvancedBuildOptions options, string root)
    {
        var codegenDirectory = Path.Combine(root, "codegen");
        Directory.CreateDirectory(codegenDirectory);
        var wrapper = Path.Combine(codegenDirectory, "darwin-clang.sh");
        var content = BuildLinuxCompilerWrapperContent(tools, options, root);
        File.WriteAllText(wrapper, content);
        File.SetUnixFileMode(wrapper,
            UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        return wrapper;
    }

    /// <summary>Exposed for unit tests: the generated Linux wrapper text.</summary>
    internal static string BuildLinuxCompilerWrapperContent(LocalToolchain tools, AdvancedBuildOptions options, string root)
    {
        var clang = tools.ClangPath ?? string.Empty;
        var resource = tools.ResourceIncludeDirectory ?? string.Empty;
        var stubs = tools.DarwinStubsDirectory ?? string.Empty;
        var suffix = options.IsDefault ? string.Empty : options.CompilerArgumentSuffix();
        var cacheDirectory = Path.Combine(root, "cc-cache");
        var flagsBlock = "target=arm64-apple-ios16.0;resource=" + resource + ";stubs=" + stubs + ";suffix=" + suffix;
        var template = """
#!/bin/sh
# generated by the 3ds2apple launcher: Darwin clang wrapper + optional generated-C object cache.
CLANG="__CLANG__"
RES="__RES__"
STUBS="__STUBS__"
CLANG_SHA="__CLANG_SHA__"
DEPS_SHA="__DEPS_SHA__"
FLAGS_BLOCK="__FLAGS_BLOCK__"
SUFFIX="__SUFFIX__"
DEFAULT_CACHE="__DEFAULT_CACHE__"
CACHE_DIR="${THREEDS2APPLE_CC_CACHE_DIR:-$DEFAULT_CACHE}"
run_clang() {
  if [ "${THREEDS2APPLE_CC_SERIAL:-0}" = "1" ] && command -v flock >/dev/null 2>&1; then
    lock="$CACHE_DIR/.serial.lock"
    mkdir -p "$(dirname "$lock")" 2>/dev/null || true
    flock "$lock" "$CLANG" -target arm64-apple-ios16.0 -nostdinc -isystem "$RES" -isystem "$STUBS" "$@" $SUFFIX
  else
    "$CLANG" -target arm64-apple-ios16.0 -nostdinc -isystem "$RES" -isystem "$STUBS" "$@" $SUFFIX
  fi
}
if [ "${THREEDS2APPLE_CC_CACHE:-1}" = "0" ]; then
  run_clang "$@"
  exit $?
fi
src=
obj=
inc=
prev=
for arg in "$@"; do
  case "$prev" in
    -c) src="$arg" ;;
    -o) obj="$arg" ;;
    -I) inc="$arg" ;;
  esac
  prev="$arg"
done
if [ -z "$src" ] || [ -z "$obj" ]; then
  run_clang "$@"
  exit $?
fi
if ! mkdir -p "$CACHE_DIR" 2>/dev/null; then
  run_clang "$@"
  exit $?
fi
flags=
prev=
for arg in "$@"; do
  case "$prev" in
    -c|-o|-I) ;;
    *) flags="$flags $arg" ;;
  esac
  prev="$arg"
done
headers=
if [ -n "$inc" ]; then
  headers=$(find "$inc" -maxdepth 1 -type f -name '*.h' -print0 2>/dev/null | sort -z | xargs -0 -r sha256sum 2>/dev/null | sha256sum | cut -d' ' -f1)
fi
key=$( { printf '%s\n' "cc-cache-v1" "$CLANG_SHA" "$DEPS_SHA" "$FLAGS_BLOCK" "$headers" "$flags"; sha256sum "$src"; } | sha256sum | cut -d' ' -f1 )
if [ -f "$CACHE_DIR/$key.o" ]; then
  if cp "$CACHE_DIR/$key.o" "$obj"; then
    touch "$CACHE_DIR/$key.o" 2>/dev/null || true
    printf 'hit\n' >> "$CACHE_DIR/stats.log" && exit 0
  fi
fi
run_clang "$@"
status=$?
if [ "$status" = "0" ] && [ -f "$obj" ]; then
  tmp="$CACHE_DIR/.$key.$$.o"
  cp "$obj" "$tmp" && mv -f "$tmp" "$CACHE_DIR/$key.o"
  printf 'miss\n' >> "$CACHE_DIR/stats.log"
fi
exit $status
""";
        return template
            .Replace("__CLANG__", clang, StringComparison.Ordinal)
            .Replace("__RES__", resource, StringComparison.Ordinal)
            .Replace("__STUBS__", stubs, StringComparison.Ordinal)
            .Replace("__CLANG_SHA__", Sha256FileHex(clang), StringComparison.Ordinal)
            .Replace("__DEPS_SHA__", HashTreeContent(stubs) + ":" + HashTreeContent(resource), StringComparison.Ordinal)
            .Replace("__FLAGS_BLOCK__", flagsBlock, StringComparison.Ordinal)
            .Replace("__SUFFIX__", suffix, StringComparison.Ordinal)
            .Replace("__DEFAULT_CACHE__", cacheDirectory, StringComparison.Ordinal);
    }

    /// <summary>Result of one bounded-LRU cache prune.</summary>
    internal sealed record CompilerCachePruneResult(
        int EntriesRemoved,
        long BytesReclaimed,
        int EntriesRemaining,
        long BytesRemaining,
        bool Skipped,
        string? Error);

    /// <summary>
    /// Resolve THREEDS2APPLE_CC_CACHE_MAX_MB. Absent/invalid/negative uses the
    /// 2048 MB default; 0 disables the cap (keeps the 0.3.4 unbounded behaviour);
    /// any positive value is a hard byte cap enforced after a successful build.
    /// </summary>
    internal static long ResolveCompilerCacheMaxBytes(string? configured = null)
    {
        configured ??= Environment.GetEnvironmentVariable(CompilerCacheMaxMegabytesEnvironmentVariable);
        if (string.IsNullOrWhiteSpace(configured))
        {
            return DefaultCompilerCacheMaxMegabytes * 1024L * 1024L;
        }
        if (!long.TryParse(configured.Trim(), System.Globalization.NumberStyles.Integer, System.Globalization.CultureInfo.InvariantCulture, out var megabytes)
            || megabytes < 0)
        {
            return DefaultCompilerCacheMaxMegabytes * 1024L * 1024L;
        }
        if (megabytes == 0)
        {
            return 0;
        }
        return megabytes > long.MaxValue / (1024L * 1024L) ? long.MaxValue : megabytes * 1024L * 1024L;
    }

    /// <summary>
    /// Bounded LRU prune: only finished cache objects (64 lowercase hex + .o) are
    /// candidates; hidden temp objects and every other file are never touched.
    /// Oldest LastWriteTimeUtc is evicted first (hits touch the object). IO errors
    /// are reported but never fail the build.
    /// </summary>
    internal static CompilerCachePruneResult PruneCompilerCache(string cacheDirectory, long maxBytes)
    {
        if (maxBytes <= 0)
        {
            return new CompilerCachePruneResult(0, 0, 0, 0, true, null);
        }
        if (string.IsNullOrWhiteSpace(cacheDirectory) || !Directory.Exists(cacheDirectory))
        {
            return new CompilerCachePruneResult(0, 0, 0, 0, false, null);
        }
        var entries = new List<(string Path, long Bytes, DateTime LastWriteUtc)>();
        foreach (var path in Directory.EnumerateFiles(cacheDirectory, "*", SearchOption.TopDirectoryOnly))
        {
            if (!IsGeneratedCObjectFileName(Path.GetFileName(path)) || !File.Exists(path))
            {
                // Not a finished object (temp/hidden/unrelated) or a dangling
                // symlink: never a prune candidate.
                continue;
            }
            try
            {
                var info = new FileInfo(path);
                if (info.LinkTarget is not null)
                {
                    // Never prune a symlink; only regular finished objects are ours.
                    continue;
                }
                entries.Add((path, info.Length, info.LastWriteTimeUtc));
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                // Broken symlink/unreadable entry: leave it alone.
            }
        }
        entries.Sort((left, right) => left.LastWriteUtc.CompareTo(right.LastWriteUtc));
        var totalBytes = entries.Sum(entry => entry.Bytes);
        var removed = 0;
        long reclaimed = 0;
        string? failure = null;
        foreach (var entry in entries)
        {
            if (totalBytes <= maxBytes)
            {
                break;
            }
            try
            {
                File.Delete(entry.Path);
                totalBytes -= entry.Bytes;
                reclaimed += entry.Bytes;
                removed++;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                failure ??= error.Message;
            }
        }
        return new CompilerCachePruneResult(removed, reclaimed, entries.Count - removed, totalBytes, false, failure);
    }

    private static bool IsGeneratedCObjectFileName(string fileName)
    {
        if (fileName.Length != 64 + CompilerCacheObjectExtensionLength
            || !fileName.EndsWith(CompilerCacheObjectExtension, StringComparison.Ordinal))
        {
            return false;
        }
        for (var index = 0; index < 64; index++)
        {
            var c = fileName[index];
            if (c is not (>= '0' and <= '9') and not (>= 'a' and <= 'f'))
            {
                return false;
            }
        }
        return true;
    }

    private const string CompilerCacheObjectExtension = ".o";
    private const int CompilerCacheObjectExtensionLength = 2;

    /// <summary>
    /// Post-build cache maintenance. Disabled cache or a 0 (unbounded) cap is a
    /// no-op; every failure is only a log line, never a build failure.
    /// </summary>
    internal static void PruneCompilerCacheAfterBuild(string root, Action<string>? log)
    {
        if (string.Equals(
                Environment.GetEnvironmentVariable(CompilerCacheEnabledEnvironmentVariable),
                "0",
                StringComparison.Ordinal))
        {
            return;
        }
        var maxBytes = ResolveCompilerCacheMaxBytes();
        if (maxBytes <= 0)
        {
            return;
        }
        try
        {
            var result = PruneCompilerCache(CompilerCacheDirectory(root), maxBytes);
            if (result.EntriesRemoved > 0)
            {
                log?.Invoke("Local build cc-cache: pruned " + result.EntriesRemoved + " object(s), "
                    + FormatMegabytes(result.BytesReclaimed) + " reclaimed (limit "
                    + FormatMegabytes(maxBytes) + "; now " + FormatMegabytes(result.BytesRemaining) + ").");
            }
            if (result.Error is not null)
            {
                log?.Invoke("warning: local build cc-cache prune was incomplete: " + result.Error);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            log?.Invoke("warning: local build cc-cache prune failed: " + error.Message);
        }
    }

    private static string FormatMegabytes(long bytes) =>
        (bytes / (1024.0 * 1024.0)).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture) + " MB";

    /// <summary>Log the generated-C object cache hit/miss counts written by the wrapper.</summary>
    private static void LogCompilerCacheStats(string statsPath, Action<string>? log)
    {
        try
        {
            if (!File.Exists(statsPath))
            {
                return;
            }
            var hits = 0;
            var misses = 0;
            foreach (var line in File.ReadLines(statsPath))
            {
                if (string.Equals(line, "hit", StringComparison.Ordinal)) hits++;
                else if (string.Equals(line, "miss", StringComparison.Ordinal)) misses++;
            }
            if (hits + misses > 0)
            {
                log?.Invoke("Local build cc-cache: hits=" + hits + " misses=" + misses);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // logging only
        }
    }

    /// <summary>SHA-256 of one file, lowercase hex (streaming; the compiler binary is large).</summary>
    internal static string Sha256FileHex(string path)
    {
        using var stream = File.OpenRead(path);
        using var sha = SHA256.Create();
        return Convert.ToHexStringLower(sha.ComputeHash(stream));
    }

    /// <summary>
    /// Stable identity of a directory tree: relative path + size + content SHA-256 for
    /// every file, sorted. Small trees here (Darwin stubs, clang resource headers) keep
    /// the object cache honest when a toolchain file changes without a version bump.
    /// </summary>
    internal static string HashTreeContent(string directory)
    {
        if (string.IsNullOrWhiteSpace(directory) || !Directory.Exists(directory))
        {
            return string.Empty;
        }
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        foreach (var file in Directory.EnumerateFiles(directory, "*", SearchOption.AllDirectories)
                     .OrderBy(path => path, StringComparer.Ordinal))
        {
            var relative = Path.GetRelativePath(directory, file).Replace('\\', '/');
            hash.AppendData(Encoding.UTF8.GetBytes(relative));
            hash.AppendData(new byte[] { 0 });
            hash.AppendData(BitConverter.GetBytes(new FileInfo(file).Length));
            using var stream = File.OpenRead(file);
            var buffer = new byte[81920];
            int read;
            while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
            {
                hash.AppendData(buffer, 0, read);
            }
        }
        return Convert.ToHexStringLower(hash.GetHashAndReset());
    }

    internal static string WriteCompilerWrapper(
        LocalToolchain tools,
        AdvancedBuildOptions options,
        string root,
        string workDirectory)
    {
        var codegenDirectory = Path.Combine(root, "codegen");
        Directory.CreateDirectory(codegenDirectory);
        var suffix = options.CompilerArgumentSuffix();
        if (OperatingSystem.IsWindows())
        {
            var wrapper = Path.Combine(codegenDirectory, "clang-wrapper.cmd");
            var content = "@echo off\r\n\"" + tools.ClangPath + "\" --target=arm64-apple-ios16.0 %* " + suffix + "\r\n";
            File.WriteAllText(wrapper, content);
            var relative = Path.GetRelativePath(workDirectory, wrapper).Replace(Path.DirectorySeparatorChar, '/');
            return "cmd.exe /c " + relative;
        }
        var shellWrapper = Path.Combine(codegenDirectory, "clang-wrapper.sh");
        File.WriteAllText(shellWrapper,
            "#!/bin/sh\nexec \"" + tools.ClangPath + "\" --target=arm64-apple-ios16.0 \"$@\" " + suffix + "\n");
        try
        {
            File.SetUnixFileMode(shellWrapper,
                UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        }
        catch (IOException)
        {
            // best effort: the product provider runs on Windows
        }
        return shellWrapper;
    }

    private static void LogAdvancedOptions(AdvancedBuildOptions advanced, Action<string>? log)
    {
        log?.Invoke("Advanced build settings: " + advanced.Describe());
        if (advanced.FastMath)
        {
            log?.Invoke("warning: fast-math changes guest float results; measurement builds only");
        }
    }

    /// <summary>Path of the generated-C object cache for this build (env override wins).</summary>
    internal static string CompilerCacheDirectory(string root)
    {
        var configured = Environment.GetEnvironmentVariable(CompilerCacheDirectoryEnvironmentVariable);
        return string.IsNullOrWhiteSpace(configured) ? Path.Combine(root, "cc-cache") : configured;
    }

    /// <summary>
    /// Wire the bundled 3ds2apple-cc helper as Windows' CC for default and advanced
    /// builds. The helper is invoked by file name (no spaces in "3ds2apple-cc.exe")
    /// with its directory first on PATH, so a distribution path containing spaces
    /// does not break 3dsrecomp's whitespace-based CC parsing. Toolchain identity is
    /// computed once here (the helper must not re-hash the 245 MB clang per file).
    /// </summary>
    internal static void ConfigureWindowsCompilerCache(
        IDictionary<string, string> environment,
        LocalToolchain tools,
        AdvancedBuildOptions options,
        string root)
    {
        var helper = tools.CompilerCacheHelperPath;
        if (string.IsNullOrWhiteSpace(helper) || !File.Exists(helper))
        {
            throw new InvalidOperationException("the bundled 3ds2apple-cc helper is missing");
        }
        var clang = tools.ClangPath;
        if (string.IsNullOrWhiteSpace(clang) || !File.Exists(clang))
        {
            throw new InvalidOperationException("the LLVM clang.exe used by the local build is missing");
        }
        var helperDirectory = Path.GetDirectoryName(Path.GetFullPath(helper)) ?? string.Empty;
        environment["CC"] = Path.GetFileName(helper) + " --target=arm64-apple-ios16.0";
        var existingPath = environment.TryGetValue("PATH", out var configuredPath)
            ? configuredPath
            : Environment.GetEnvironmentVariable("PATH") ?? string.Empty;
        environment["PATH"] = helperDirectory + Path.PathSeparator + existingPath;
        var suffix = options.IsDefault ? string.Empty : options.CompilerArgumentSuffix();
        environment[CompilerCacheClangEnvironmentVariable] = clang;
        environment[CompilerCacheClangShaEnvironmentVariable] = Sha256FileHex(clang);
        environment[CompilerCacheDependencyShaEnvironmentVariable] =
            HashTreeContent(tools.DarwinStubsDirectory ?? string.Empty) + ":"
            + HashTreeContent(tools.ResourceIncludeDirectory ?? string.Empty);
        environment[CompilerCacheDirectoryEnvironmentVariable] = CompilerCacheDirectory(root);
        environment[CompilerCacheFlagsBlockEnvironmentVariable] =
            "target=arm64-apple-ios16.0;stubs=" + tools.DarwinStubsDirectory
            + ";resource=" + tools.ResourceIncludeDirectory + ";suffix=" + suffix;
        environment[CompilerCacheExtraFlagsEnvironmentVariable] = suffix;
    }

    private void OnRecompLine(string line, IProgress<BuildProgress>? progress, Action<string>? log)
    {
        var compiled = CompiledLine.Match(line);
        if (compiled.Success && int.TryParse(compiled.Groups[1].Value, out var done) && int.TryParse(compiled.Groups[2].Value, out var total) && total > 0)
        {
            var percent = 90.0 * done / total;
            progress?.Report(new BuildProgress("recomp", percent, $"Compiling generated C ({done}/{total})"));
            return;
        }
        var wrote = WroteLine.Match(line);
        if (wrote.Success)
        {
            progress?.Report(new BuildProgress("recomp", 5, "Generated C for " + wrote.Groups[1].Value + " source files"));
            return;
        }
        if (!string.IsNullOrWhiteSpace(line))
        {
            log?.Invoke("[recomp] " + line);
        }
    }

    /// <summary>Thin 64-bit Mach-O dylib with CPU type arm64 (MH_DYLIB = 6).</summary>
    public static bool IsArm64MachODylib(string path)
    {
        try
        {
            using var stream = File.OpenRead(path);
            Span<byte> header = stackalloc byte[16];
            if (stream.Read(header) != header.Length)
            {
                return false;
            }
            var magic = BitConverter.ToUInt32(header[..4]);
            var cpuType = BitConverter.ToInt32(header.Slice(4, 4));
            var fileType = BitConverter.ToUInt32(header.Slice(12, 4));
            const uint MHMagic64 = 0xFEEDFACF;
            const int CpuTypeArm64 = 0x0100000C;
            const uint MhDylib = 6;
            return magic == MHMagic64 && cpuType == CpuTypeArm64 && fileType == MhDylib;
        }
        catch (IOException)
        {
            return false;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>
    /// Resolve the ROM SHA-256 for the retry-cache key. A fingerprint hint is trusted
    /// only when the file still matches its size and last-write time; any mismatch (or
    /// no hint) falls back to a full re-hash, so the cache never keys off stale data.
    /// </summary>
    internal static async Task<(string Sha256, long Bytes)> ResolveRomIdentityAsync(
        string romPath,
        RomFingerprintHint? fingerprint,
        CancellationToken cancellationToken)
    {
        if (fingerprint is not null && !string.IsNullOrWhiteSpace(fingerprint.Sha256))
        {
            try
            {
                var info = new FileInfo(romPath);
                if (info.Exists
                    && info.Length == fingerprint.Bytes
                    && info.LastWriteTimeUtc == fingerprint.LastWriteUtc)
                {
                    return (fingerprint.Sha256, fingerprint.Bytes);
                }
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                // A hint is an optimisation only; fall through to a real hash.
            }
        }
        return await FileHashes.Sha256WithSizeAsync(romPath, cancellationToken).ConfigureAwait(false);
    }

    private static string FirstMeaningfulLine(ProcessResult result)
    {
        foreach (var line in result.Combined.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n'))
        {
            if (!string.IsNullOrWhiteSpace(line))
            {
                return line.Trim();
            }
        }
        return "exit code " + result.ExitCode;
    }
}
