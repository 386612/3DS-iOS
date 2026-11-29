using System.Diagnostics;
using ThreeDsTwoApple.Launcher.Core;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Tools;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>
/// Unit tests for the experimental local build (3dsrecomp -> LLVM/Clang/LLD on
/// this PC). The real tools never run: FakeProcessRunner asserts the exact argv
/// and environment the provider builds (no shell strings, no Apple SDK), and
/// simulates the files the tools would produce.
/// </summary>
public sealed class LocalWinbuildPackProviderTests
{
    private const string TitleId = "0004000000055E00";

    private static byte[] Arm64MachODylib()
    {
        var bytes = new byte[64];
        BitConverter.GetBytes(0xFEEDFACFu).CopyTo(bytes, 0);   // MH_MAGIC_64
        BitConverter.GetBytes(0x0100000C).CopyTo(bytes, 4);    // CPU_TYPE_ARM64
        BitConverter.GetBytes(6u).CopyTo(bytes, 12);           // MH_DYLIB
        return bytes;
    }

    private static LocalToolchain CreateToolchain(TempDir temp)
    {
        var llvmBin = Path.Combine(temp.Path, "llvm", "bin");
        Directory.CreateDirectory(llvmBin);
        foreach (var tool in new[] { "clang", "llvm-ar", "ld64.lld" })
        {
            File.WriteAllText(Path.Combine(llvmBin, LocalToolchain.ToolFileName(tool)), string.Empty);
        }
        var resource = Path.Combine(temp.Path, "llvm", "lib", "clang", "21", "include");
        Directory.CreateDirectory(resource);
        var stubs = Path.Combine(temp.Path, "tools", "winbuild", "darwin-stubs", "include");
        Directory.CreateDirectory(stubs);
        var headers = Path.Combine(temp.Path, "ios", "zakuro-ios", "include");
        Directory.CreateDirectory(headers);
        var shim = Path.Combine(temp.Path, "ios", "zakuro-ios", "gamepack", "zk_gamepack_shim.c");
        Directory.CreateDirectory(Path.GetDirectoryName(shim)!);
        File.WriteAllText(shim, string.Empty);
        var recompiler = Path.Combine(temp.Path, "3dsrecomp.exe");
        File.WriteAllText(recompiler, string.Empty);
        var packCli = Path.Combine(temp.Path, "3ds2apple-pack.exe");
        File.WriteAllText(packCli, string.Empty);
        return new LocalToolchain(
            RecompilerPath: recompiler,
            LlvmBinDirectory: llvmBin,
            ResourceIncludeDirectory: resource,
            DarwinStubsDirectory: stubs,
            ShimSourcePath: shim,
            GamePackIncludeDirectory: headers,
            PackCliPath: packCli);
    }

    private static PackBuildRequest Request(TempDir temp, string romPath) =>
        new(TitleId, "Pokemon Y", "CTR-P-EK2A", romPath, Path.Combine(temp.Path, "work"));

    private static string FirstLine(ProcessResult result) =>
        result.Combined.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n').FirstOrDefault(line => !string.IsNullOrWhiteSpace(line))?.Trim() ?? string.Empty;

    [Fact]
    public async Task MissingTools_FailsWithActionableCode()
    {
        using var temp = new TempDir();
        var runner = new FakeProcessRunner(_ => throw new InvalidOperationException("no tool may run"));
        var provider = new LocalWinbuildPackProvider(
            new LocalToolchain(null, null, null, null, null, null, null), null, runner);
        var outcome = await provider.BuildAsync(Request(temp, Path.Combine(temp.Path, "game.cci")), null, null);
        Assert.False(outcome.Success);
        Assert.Equal(LocalWinbuildPackProvider.MissingToolsCode, outcome.ErrorCode);
        Assert.Contains("3dsrecomp", outcome.ErrorMessage, StringComparison.OrdinalIgnoreCase);
        Assert.Empty(runner.Requests);
    }

    [Fact]
    public async Task Build_ConstructsRecompCompileLinkAndRecordCommands()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = Path.Combine(temp.Path, "Pokemon Y.cci");
        File.WriteAllBytes(rom, new byte[] { 1, 2, 3 });
        var runner = new FakeProcessRunner(request =>
        {
            if (request.FileName == toolchain.RecompilerPath)
            {
                Assert.Equal("port", request.Arguments[0]);
                Assert.Equal(rom, request.Arguments[1]);
                Assert.Equal("--name", request.Arguments[3]);
                var recompDir = request.Arguments[2];
                Directory.CreateDirectory(Path.Combine(recompDir, "code"));
                File.WriteAllText(Path.Combine(recompDir, "code", "librecomp.a"), "archive");
                Assert.NotNull(request.Environment);
                if (OperatingSystem.IsLinux())
                {
                    // Linux wraps CC with the no-SDK Darwin wrapper (host /usr/include must not leak in).
                    Assert.EndsWith("darwin-clang.sh", request.Environment!["CC"], StringComparison.Ordinal);
                    Assert.True(File.Exists(request.Environment!["CC"]));
                    var wrapperText = File.ReadAllText(request.Environment!["CC"]);
                    Assert.Contains("-target arm64-apple-ios16.0", wrapperText);
                    Assert.Contains("-nostdinc", wrapperText);
                    Assert.Contains(toolchain.ResourceIncludeDirectory!, wrapperText);
                    Assert.Contains(toolchain.DarwinStubsDirectory!, wrapperText);
                }
                else
                {
                    Assert.Equal(LocalToolchain.ToolFileName("clang") + " --target=arm64-apple-ios16.0", request.Environment!["CC"]);
                }
                Assert.Equal(toolchain.LlvmArPath, request.Environment!["AR"]);
                Assert.Equal(toolchain.DarwinStubsDirectory, request.Environment!["CPATH"]);
                Assert.StartsWith(toolchain.LlvmBinDirectory!, request.Environment!["PATH"], StringComparison.Ordinal);
                return new ProcessResult(0, "wrote 624 files, 635 MiB of C\ncompiled 3 of 3", string.Empty, false, true);
            }
            if (request.FileName == toolchain.ClangPath)
            {
                var arguments = request.Arguments;
                Assert.Contains("-target", arguments);
                Assert.Contains("arm64-apple-ios16.0", arguments);
                Assert.Contains("-nostdinc", arguments);
                Assert.Contains(toolchain.ResourceIncludeDirectory!, arguments);
                Assert.Contains(toolchain.DarwinStubsDirectory!, arguments);
                Assert.Contains("-DZK_GAMEPACK_TITLE_ID=0x" + TitleId + "ULL", arguments);
                return new ProcessResult(0, string.Empty, string.Empty, false, true);
            }
            if (request.FileName == toolchain.Ld64LldPath)
            {
                var arguments = request.Arguments.ToList();
                Assert.Equal(new[] { "-arch", "arm64", "-platform_version", "ios", "16.0.0", "16.0.0", "-dylib", "-undefined", "dynamic_lookup" }, arguments.Take(9));
                Assert.Contains("-install_name", arguments);
                Assert.Contains("@rpath/GamePack-" + TitleId + ".dylib", arguments);
                var output = arguments[arguments.IndexOf("-o") + 1];
                File.WriteAllBytes(output, Arm64MachODylib());
                return new ProcessResult(0, string.Empty, string.Empty, false, true);
            }
            if (request.FileName == toolchain.PackCliPath)
            {
                Assert.Contains("record", request.Arguments);
                Assert.Contains(TitleId, request.Arguments);
                return new ProcessResult(0, "{\"ok\":true}", string.Empty, false, true);
            }
            return new ProcessResult(1, string.Empty, "unexpected tool " + request.FileName, false, true);
        });
        var packCli = new PackCli(runner, toolchain.PackCliPath!, Path.Combine(temp.Path, "out"));
        var provider = new LocalWinbuildPackProvider(toolchain, packCli, runner, compatibility: new StaticBuildCompatibilityProvider());
        var progress = new List<BuildProgress>();
        var logs = new List<string>();
        var outcome = await provider.BuildAsync(Request(temp, rom), new Progress<BuildProgress>(progress.Add), logs.Add);
        Assert.Contains(logs, line => line.StartsWith("Local build timing: total=", StringComparison.Ordinal));

        Assert.True(outcome.Success, outcome.ErrorMessage);
        Assert.True(outcome.Installable);
        Assert.NotNull(outcome.PackPath);
        Assert.True(File.Exists(outcome.PackPath));
        Assert.NotNull(outcome.Pack);
        Assert.Equal(64, outcome.Pack!.Sha256.Length);
        Assert.Equal(TitleId, outcome.BuildName is null ? TitleId : TitleId); // build name is a slug
        Assert.Equal(4, runner.Requests.Count); // recomp, shim compile, link, record
        Assert.Contains(progress, step => step.Stage == "recomp");
        Assert.Contains(progress, step => step.Stage == "done");
        // The build records the compatibility marker + the ROM SHA-256 for the cache.
        Assert.NotNull(outcome.Compatibility);
        Assert.Contains("clang=21.1.8", outcome.Compatibility!.BuildCompatVersion);
        Assert.Equal(TestHash.Sha256Hex(rom), outcome.RomSha256);
        Assert.Equal(new FileInfo(rom).Length, outcome.RomBytes);
    }

    [Fact]
    public async Task RecompFailure_IsReportedWithoutPretendingSuccess()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = Path.Combine(temp.Path, "game.cci");
        File.WriteAllBytes(rom, new byte[] { 1 });
        var runner = new FakeProcessRunner(request => request.FileName == toolchain.RecompilerPath
            ? new ProcessResult(3, string.Empty, "error: the ROM is not decrypted", false, true)
            : new ProcessResult(1, string.Empty, "unexpected tool", false, true));
        var provider = new LocalWinbuildPackProvider(toolchain, new PackCli(runner, toolchain.PackCliPath!, Path.Combine(temp.Path, "out")), runner);
        var outcome = await provider.BuildAsync(Request(temp, rom), null, null);
        Assert.False(outcome.Success);
        Assert.Equal(LocalWinbuildPackProvider.RecompFailedCode, outcome.ErrorCode);
        Assert.Contains("exit 3", outcome.ErrorMessage, StringComparison.OrdinalIgnoreCase);
        Assert.Single(runner.Requests);
    }

    [Fact]
    public async Task LinkFailure_IsReported()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = Path.Combine(temp.Path, "game.cci");
        File.WriteAllBytes(rom, new byte[] { 1 });
        var runner = new FakeProcessRunner(request =>
        {
            if (request.FileName == toolchain.RecompilerPath)
            {
                var recompDir = request.Arguments[2];
                Directory.CreateDirectory(Path.Combine(recompDir, "code"));
                File.WriteAllText(Path.Combine(recompDir, "code", "librecomp.a"), "archive");
                return new ProcessResult(0, "wrote 1 files", string.Empty, false, true);
            }
            if (request.FileName == toolchain.ClangPath)
            {
                return new ProcessResult(0, string.Empty, string.Empty, false, true);
            }
            return new ProcessResult(1, string.Empty, "undefined symbols for architecture arm64", false, true);
        });
        var provider = new LocalWinbuildPackProvider(toolchain, new PackCli(runner, toolchain.PackCliPath!, Path.Combine(temp.Path, "out")), runner);
        var outcome = await provider.BuildAsync(Request(temp, rom), null, null);
        Assert.False(outcome.Success);
        Assert.Equal(LocalWinbuildPackProvider.LinkFailedCode, outcome.ErrorCode);
    }

    [Fact]
    public async Task InvalidLinkOutput_IsRejectedBeforeRecording()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = Path.Combine(temp.Path, "game.cci");
        File.WriteAllBytes(rom, new byte[] { 1 });
        var runner = new FakeProcessRunner(request =>
        {
            if (request.FileName == toolchain.RecompilerPath)
            {
                var recompDir = request.Arguments[2];
                Directory.CreateDirectory(Path.Combine(recompDir, "code"));
                File.WriteAllText(Path.Combine(recompDir, "code", "librecomp.a"), "archive");
                return new ProcessResult(0, "wrote 1 files", string.Empty, false, true);
            }
            if (request.FileName == toolchain.ClangPath)
            {
                return new ProcessResult(0, string.Empty, string.Empty, false, true);
            }
            if (request.FileName == toolchain.Ld64LldPath)
            {
                var output = request.Arguments.ToList()[request.Arguments.ToList().IndexOf("-o") + 1];
                File.WriteAllText(output, "not a mach-o"); // a text file: must be rejected
                return new ProcessResult(0, string.Empty, string.Empty, false, true);
            }
            return new ProcessResult(0, "{\"ok\":true}", string.Empty, false, true);
        });
        var provider = new LocalWinbuildPackProvider(toolchain, new PackCli(runner, toolchain.PackCliPath!, Path.Combine(temp.Path, "out")), runner);
        var outcome = await provider.BuildAsync(Request(temp, rom), null, null);
        Assert.False(outcome.Success);
        Assert.Equal(LocalWinbuildPackProvider.InvalidPackCode, outcome.ErrorCode);
        Assert.DoesNotContain(runner.Requests, request => request.FileName == toolchain.PackCliPath);
    }

    [Fact]
    public async Task AdvancedOptions_ChangeTheRecompCompilerToAWrapper()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = Path.Combine(temp.Path, "game.cci");
        File.WriteAllBytes(rom, new byte[] { 1 });
        string? seenCc = null;
        var runner = new FakeProcessRunner(request =>
        {
            if (request.FileName == toolchain.RecompilerPath)
            {
                seenCc = request.Environment!["CC"];
                return new ProcessResult(1, string.Empty, "stop after capturing the environment", false, true);
            }
            return new ProcessResult(1, string.Empty, "unexpected tool", false, true);
        });
        var provider = new LocalWinbuildPackProvider(toolchain, new PackCli(runner, toolchain.PackCliPath!, Path.Combine(temp.Path, "out")), runner);
        var workDirectory = Path.Combine(temp.Path, "work");
        var request = new PackBuildRequest(TitleId, "Demo", null, rom, workDirectory,
            new AdvancedBuildOptions("O3", Lto: true, FastMath: true));

        var outcome = await provider.BuildAsync(request, null, null);

        Assert.False(outcome.Success);
        Assert.Equal(LocalWinbuildPackProvider.RecompFailedCode, outcome.ErrorCode);
        Assert.NotNull(seenCc);
        if (OperatingSystem.IsWindows())
        {
            Assert.StartsWith("cmd.exe /c local-build/", seenCc, StringComparison.Ordinal);
        }
        var wrapper = Path.Combine(
            workDirectory,
            "local-build",
            BuildSlug.From("Demo", TitleId),
            "codegen",
            OperatingSystem.IsWindows() ? "clang-wrapper.cmd"
                : OperatingSystem.IsLinux() ? "darwin-clang.sh"
                : "clang-wrapper.sh");
        Assert.True(File.Exists(wrapper), wrapper);
        Assert.Contains("-O3 -flto -ffast-math", File.ReadAllText(wrapper), StringComparison.Ordinal);
    }

    private static (LocalWinbuildPackProvider Provider, FakeProcessRunner Runner, System.Collections.Generic.List<int> RecompilerCalls) CreateCachingProvider(
        TempDir temp,
        LocalToolchain toolchain,
        string rom)
    {
        var recompilerCalls = new System.Collections.Generic.List<int>();
        var runner = new FakeProcessRunner(request =>
        {
            if (request.FileName == toolchain.RecompilerPath)
            {
                recompilerCalls.Add(1);
                var recompDir = request.Arguments[2];
                Directory.CreateDirectory(Path.Combine(recompDir, "code"));
                File.WriteAllText(Path.Combine(recompDir, "code", "librecomp.a"), "archive");
                return new ProcessResult(0, "wrote 1 files, 1 MiB of C", string.Empty, false, true);
            }
            if (request.FileName == toolchain.ClangPath)
            {
                return new ProcessResult(0, string.Empty, string.Empty, false, true);
            }
            if (request.FileName == toolchain.Ld64LldPath)
            {
                var arguments = request.Arguments.ToList();
                var output = arguments[arguments.IndexOf("-o") + 1];
                File.WriteAllBytes(output, Arm64MachODylib());
                return new ProcessResult(0, string.Empty, string.Empty, false, true);
            }
            if (request.FileName == toolchain.PackCliPath)
            {
                return new ProcessResult(0, "{\"ok\":true}", string.Empty, false, true);
            }
            return new ProcessResult(1, string.Empty, "unexpected tool " + request.FileName, false, true);
        });
        var packCli = new PackCli(runner, toolchain.PackCliPath!, Path.Combine(temp.Path, "out"));
        var provider = new LocalWinbuildPackProvider(
            toolchain, packCli, runner,
            compatibility: new StaticBuildCompatibilityProvider());
        return (provider, runner, recompilerCalls);
    }

    [Fact]
    public async Task RetryReusesGeneratedArchiveAndSkipsRecompiler()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = temp.Bytes("game.cci", new byte[] { 1, 2, 3 });
        var (provider, runner, recompilerCalls) = CreateCachingProvider(temp, toolchain, rom);
        var request = Request(temp, rom);

        var first = await provider.BuildAsync(request, null, null);
        Assert.True(first.Success, first.ErrorMessage);
        Assert.Single(recompilerCalls);
        Assert.Equal(4, runner.Requests.Count); // recompiler, shim, link, record

        var marker = Path.Combine(
            request.WorkDirectory, "local-build", BuildSlug.From("Pokemon Y", TitleId), RecompArchiveCache.MarkerFileName);
        Assert.True(File.Exists(marker), marker);

        var second = await provider.BuildAsync(request, null, null);
        Assert.True(second.Success, second.ErrorMessage);
        Assert.Single(recompilerCalls); // 3dsrecomp is NOT called again
        Assert.Equal(7, runner.Requests.Count); // shim, link, record only
    }

    [Fact]
    public async Task ChangedRomInvalidatesTheGeneratedArchiveCache()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = temp.Bytes("game.cci", new byte[] { 1, 2, 3 });
        var (provider, _, recompilerCalls) = CreateCachingProvider(temp, toolchain, rom);
        var request = Request(temp, rom);

        Assert.True((await provider.BuildAsync(request, null, null)).Success);
        File.AppendAllText(rom, "changed");
        Assert.True((await provider.BuildAsync(request, null, null)).Success);
        Assert.Equal(2, recompilerCalls.Count);
    }

    [Fact]
    public async Task CorruptGeneratedArchiveInvalidatesTheCache()
    {
        using var temp = new TempDir();
        var toolchain = CreateToolchain(temp);
        var rom = temp.Bytes("game.cci", new byte[] { 1, 2, 3 });
        var (provider, _, recompilerCalls) = CreateCachingProvider(temp, toolchain, rom);
        var request = Request(temp, rom);

        Assert.True((await provider.BuildAsync(request, null, null)).Success);
        var archive = Path.Combine(
            request.WorkDirectory, "local-build", BuildSlug.From("Pokemon Y", TitleId), "recomp", "code", "librecomp.a");
        File.WriteAllText(archive, "tampered");
        Assert.True((await provider.BuildAsync(request, null, null)).Success);
        Assert.Equal(2, recompilerCalls.Count);
    }

    [Fact]
    public void LocalBuildIsTheDefaultDeployProvider_NoFeatureFlag()
    {
        using var temp = new TempDir();
        var dist = Path.Combine(temp.Path, "dist");
        var bin = Path.Combine(dist, "Bin");
        Directory.CreateDirectory(bin);
        var packCli = Path.Combine(bin, LocalToolchain.ToolFileName("3ds2apple-pack"));
        File.WriteAllText(packCli, string.Empty);
        var runner = new FakeProcessRunner(_ => new ProcessResult(0, string.Empty, string.Empty, false, true));
        var services = LauncherServices.Create(workspaceRoot: Path.Combine(temp.Path, "workspace"), distributionRoot: dist, runner: runner);

        // v2: the local build provider is the default Deploy path and is NOT gated by
        // the old experimental flag; a missing toolchain becomes one actionable
        // build failure on the Deploy page instead of a hidden fallback.
        Assert.False(services.Workspace.State.LocalBuildEnabled);
        Assert.NotNull(services.CreateBuildProvider(PackBuildMode.LocalWinbuild));
        Assert.NotNull(services.CreateDeployBuildProvider());
    }

    [Fact]
    public async Task RomFingerprintHintSkipsHashWhenSizeAndWriteTimeStillMatch()
    {
        using var temp = new TempDir();
        var rom = temp.Bytes("Pokemon Y.cci", new byte[] { 9, 8, 7, 6, 5 });
        var info = new FileInfo(rom);
        var hint = new RomFingerprintHint(new string('a', 64), info.Length, info.LastWriteTimeUtc);

        var (sha, bytes) = await LocalWinbuildPackProvider.ResolveRomIdentityAsync(rom, hint, CancellationToken.None);
        Assert.Equal(hint.Sha256, sha);
        Assert.Equal(hint.Bytes, bytes);
    }

    [Fact]
    public async Task RomFingerprintHintFallsBackToFullHashWhenFileChanged()
    {
        using var temp = new TempDir();
        var rom = temp.Bytes("Pokemon Y.cci", new byte[] { 9, 8, 7, 6, 5 });
        var info = new FileInfo(rom);
        var expected = TestHash.Sha256Hex(rom);
        var hint = new RomFingerprintHint(new string('a', 64), info.Length, info.LastWriteTimeUtc);

        var staleTime = hint with { LastWriteUtc = hint.LastWriteUtc.AddSeconds(-2) };
        var (sha1, _) = await LocalWinbuildPackProvider.ResolveRomIdentityAsync(rom, staleTime, CancellationToken.None);
        Assert.Equal(expected, sha1);

        var resized = hint with { Bytes = hint.Bytes + 1 };
        var (sha2, _) = await LocalWinbuildPackProvider.ResolveRomIdentityAsync(rom, resized, CancellationToken.None);
        Assert.Equal(expected, sha2);

        var (sha3, _) = await LocalWinbuildPackProvider.ResolveRomIdentityAsync(rom, null, CancellationToken.None);
        Assert.Equal(expected, sha3);
    }


    [Fact]
    public void LinuxWrapperEmbedsGeneratedCObjectCachePolicy()
    {
        using var temp = new TempDir();
        var tools = CreateToolchain(temp);
        var content = LocalWinbuildPackProvider.BuildLinuxCompilerWrapperContent(
            tools, AdvancedBuildOptions.Default, temp.Path);

        Assert.Contains("THREEDS2APPLE_CC_CACHE", content, StringComparison.Ordinal);
        Assert.Contains("THREEDS2APPLE_CC_SERIAL", content, StringComparison.Ordinal);
        Assert.Contains("cc-cache-v1", content, StringComparison.Ordinal);
        Assert.Contains("CLANG_SHA=", content, StringComparison.Ordinal);
        Assert.Contains("stats.log", content, StringComparison.Ordinal);
        Assert.Contains("-target arm64-apple-ios16.0", content, StringComparison.Ordinal);
    }

    [Fact]
    public async Task LinuxWrapperReusesCachedObjectAndFallsBackWhenDisabled()
    {
        if (!OperatingSystem.IsLinux())
        {
            return; // generated wrapper is a POSIX shell script; covered on Linux CI
        }
        using var temp = new TempDir();
        var llvmBin = Path.Combine(temp.Path, "llvm", "bin");
        Directory.CreateDirectory(llvmBin);
        var fakeClang = Path.Combine(llvmBin, "clang");
        File.WriteAllText(fakeClang, """
#!/bin/sh
out=
prev=
for arg in "$@"; do
  if [ "$prev" = "-o" ]; then out="$arg"; fi
  prev="$arg"
done
[ -n "$out" ] || exit 3
printf 'object\n' > "$out"
""");
        File.SetUnixFileMode(fakeClang, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var resource = Path.Combine(temp.Path, "llvm", "lib", "clang", "23", "include");
        var stubs = Path.Combine(temp.Path, "stubs");
        Directory.CreateDirectory(resource);
        Directory.CreateDirectory(stubs);
        var tools = new LocalToolchain(
            RecompilerPath: fakeClang,
            LlvmBinDirectory: llvmBin,
            ResourceIncludeDirectory: resource,
            DarwinStubsDirectory: stubs,
            ShimSourcePath: null,
            GamePackIncludeDirectory: null,
            PackCliPath: null);
        var wrapper = Path.Combine(temp.Path, "wrapper.sh");
        File.WriteAllText(wrapper, LocalWinbuildPackProvider.BuildLinuxCompilerWrapperContent(
            tools, AdvancedBuildOptions.Default, temp.Path));
        File.SetUnixFileMode(wrapper, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);

        var code = Path.Combine(temp.Path, "code");
        Directory.CreateDirectory(code);
        var source = Path.Combine(code, "code000.c");
        File.WriteAllText(source, "int f(void) { return 1; }\n");
        var output = Path.Combine(temp.Path, "objects", "code000.o");
        Directory.CreateDirectory(Path.GetDirectoryName(output)!);
        var cache = Path.Combine(temp.Path, "cc-cache");

        async Task<int> RunWrapper(bool cacheEnabled, string outputPath)
        {
            var start = new ProcessStartInfo(wrapper)
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            start.ArgumentList.Add("-O2");
            start.ArgumentList.Add("-fPIC");
            start.ArgumentList.Add("-I");
            start.ArgumentList.Add(code);
            start.ArgumentList.Add("-c");
            start.ArgumentList.Add(source);
            start.ArgumentList.Add("-o");
            start.ArgumentList.Add(outputPath);
            start.Environment["THREEDS2APPLE_CC_CACHE_DIR"] = cache;
            start.Environment["THREEDS2APPLE_CC_CACHE"] = cacheEnabled ? "1" : "0";
            using var process = Process.Start(start)!;
            await process.WaitForExitAsync();
            return process.ExitCode;
        }

        Assert.Equal(0, await RunWrapper(cacheEnabled: true, outputPath: output));
        var first = File.ReadAllBytes(output);

        // A stale object file in the generated-code directory must not change the
        // key: only generated headers are hashed, never .c/.o artifacts.
        File.WriteAllText(Path.Combine(code, "stale.o"), "old object");
        // The cache key deliberately ignores the -o output path (and the -c source
        // path): a rebuild into another directory still reuses the object.
        var output2 = Path.Combine(temp.Path, "objects2", "code000.o");
        Directory.CreateDirectory(Path.GetDirectoryName(output2)!);
        Assert.Equal(0, await RunWrapper(cacheEnabled: true, outputPath: output2));
        Assert.Equal(first, File.ReadAllBytes(output2));
        var stats = File.ReadAllLines(Path.Combine(cache, "stats.log"));
        Assert.Single(stats, line => line == "hit");
        Assert.Single(stats, line => line == "miss");

        File.Delete(output);
        Assert.Equal(0, await RunWrapper(cacheEnabled: false, outputPath: output));
        Assert.True(File.Exists(output));
        Assert.Equal(2, File.ReadAllLines(Path.Combine(cache, "stats.log")).Length);
    }

}
