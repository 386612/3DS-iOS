using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using ThreeDsTwoApple.Cc;
using ThreeDsTwoApple.Launcher.Core;
using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>
/// 0.3.5 generated-C object cache: pure cache-key tests plus a real helper run
/// against a fake clang on Linux (the helper itself is platform-neutral code; the
/// Windows-only CC wiring is covered by the Core provider tests).
/// </summary>
public sealed class CompilerCacheHelperTests
{
    private const string CacheDirVariable = "THREEDS2APPLE_CC_CACHE_DIR";
    private const string CacheEnabledVariable = "THREEDS2APPLE_CC_CACHE";
    private const string ClangVariable = "THREEDS2APPLE_CC_CLANG";
    private const string ClangShaVariable = "THREEDS2APPLE_CC_CLANG_SHA";
    private const string DependencyShaVariable = "THREEDS2APPLE_CC_DEPS_SHA";
    private const string FlagsBlockVariable = "THREEDS2APPLE_CC_FLAGS_BLOCK";
    private const string ExtraFlagsVariable = "THREEDS2APPLE_CC_EXTRA_FLAGS";

    private static readonly string[] CacheEnvironmentVariables =
    {
        CacheDirVariable,
        CacheEnabledVariable,
        ClangVariable,
        ClangShaVariable,
        DependencyShaVariable,
        FlagsBlockVariable,
        ExtraFlagsVariable,
    };

    [Fact]
    public void KeyIsStableAcrossOutputPathAndArgumentOrder()
    {
        var sourceSha = "source-sha";
        var inputs = new CacheKeyInputs("clang-sha", "deps-sha", "flags-block", "", "headers-sha", string.Empty, sourceSha);
        var firstArgs = CompilerCache.ParseArguments(new[] { "-O2", "-fPIC", "-I", "code", "-c", "a.c", "-o", "first/a.o" });
        var secondArgs = CompilerCache.ParseArguments(new[] { "-fPIC", "-O2", "-I", "code", "-c", "a.c", "-o", "second/b.o" });
        Assert.NotEqual(firstArgs.Output, secondArgs.Output);
        Assert.Equal(firstArgs.Flags, secondArgs.Flags);
        Assert.Equal(firstArgs.Source, secondArgs.Source);
        Assert.Equal(firstArgs.Include, secondArgs.Include);

        var first = CompilerCache.ComputeKey(inputs with { Flags = firstArgs.Flags });
        var second = CompilerCache.ComputeKey(inputs with { Flags = secondArgs.Flags });
        Assert.Equal(first, second);

        Assert.NotEqual(first, CompilerCache.ComputeKey(inputs with { Flags = firstArgs.Flags, SourceSha256 = "other" }));
        Assert.NotEqual(first, CompilerCache.ComputeKey(inputs with { Flags = firstArgs.Flags, ClangSha256 = "other-clang" }));
        Assert.NotEqual(first, CompilerCache.ComputeKey(inputs with { Flags = firstArgs.Flags, ExtraFlags = "-O1" }));
    }

    [Fact]
    public void HeaderHashIgnoresCAndObjectArtifactsButTracksHeaders()
    {
        using var temp = new TempDir();
        var code = Path.Combine(temp.Path, "code");
        Directory.CreateDirectory(code);
        File.WriteAllText(Path.Combine(code, "recomp.h"), "int a;\n");
        File.WriteAllText(Path.Combine(code, "code000.c"), "int f(void) { return 1; }\n");
        File.WriteAllText(Path.Combine(code, "stale.o"), "object");
        var first = CompilerCache.HashHeaders(code);
        Assert.NotEmpty(first);

        File.WriteAllText(Path.Combine(code, "code000.c"), "int f(void) { return 2; }\n");
        File.WriteAllText(Path.Combine(code, "stale.o"), "other object");
        Assert.Equal(first, CompilerCache.HashHeaders(code));

        File.WriteAllText(Path.Combine(code, "recomp.h"), "int b;\n");
        Assert.NotEqual(first, CompilerCache.HashHeaders(code));
        Assert.Equal(string.Empty, CompilerCache.HashHeaders(null));
        Assert.Equal(string.Empty, CompilerCache.HashHeaders(Path.Combine(temp.Path, "missing")));
    }

    [Fact]
    public void CacheObjectNamesAreStrictlyFinishedKeys()
    {
        var valid = new string('a', 64) + ".o";
        Assert.True(CompilerCache.IsCacheObjectFileName(valid));
        Assert.False(CompilerCache.IsCacheObjectFileName("." + new string('a', 64) + ".123.tmp"));
        Assert.False(CompilerCache.IsCacheObjectFileName(new string('A', 64) + ".o"));
        Assert.False(CompilerCache.IsCacheObjectFileName(new string('a', 63) + ".o"));
        Assert.False(CompilerCache.IsCacheObjectFileName(new string('a', 64) + ".obj"));
    }

    [Fact]
    public async Task HelperReusesObjectAndFallsBackWhenDisabledOrCorrupt()
    {
        if (!OperatingSystem.IsLinux())
        {
            return; // the fake compiler below is a POSIX shell script
        }
        using var temp = new TempDir();
        var code = Path.Combine(temp.Path, "code");
        Directory.CreateDirectory(code);
        File.WriteAllText(Path.Combine(code, "recomp.h"), "#pragma once\n");
        var source = Path.Combine(code, "code000.c");
        File.WriteAllText(source, "int f(void) { return 1; }\n");
        var compileCount = Path.Combine(temp.Path, "compile-count.txt");
        var fakeClang = Path.Combine(temp.Path, "fake clang");
        File.WriteAllText(fakeClang, """
#!/bin/sh
out=
previous=
for argument in "$@"; do
  if [ "$previous" = "-o" ]; then out="$argument"; fi
  previous="$argument"
done
[ -n "$out" ] || exit 3
printf 'compiled\n' >> "$COMPILE_COUNT"
printf 'object-bytes\n' > "$out"
""");
        File.SetUnixFileMode(fakeClang, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var cache = Path.Combine(temp.Path, "cc cache");
        var outputs = Path.Combine(temp.Path, "output dir");
        Directory.CreateDirectory(outputs);
        var saved = CacheEnvironmentVariables.ToDictionary(name => name, Environment.GetEnvironmentVariable);
        try
        {
            Environment.SetEnvironmentVariable(CacheDirVariable, cache);
            Environment.SetEnvironmentVariable(CacheEnabledVariable, "1");
            Environment.SetEnvironmentVariable(ClangVariable, fakeClang);
            Environment.SetEnvironmentVariable(ClangShaVariable, "clang-sha");
            Environment.SetEnvironmentVariable(DependencyShaVariable, "deps-sha");
            Environment.SetEnvironmentVariable(FlagsBlockVariable, "target=arm64-apple-ios16.0");
            Environment.SetEnvironmentVariable(ExtraFlagsVariable, null);
            Environment.SetEnvironmentVariable("COMPILE_COUNT", compileCount);

            int Run(string output, string[]? arguments = null)
            {
                arguments ??= new[] { "-O2", "-fPIC", "-I", code, "-c", source, "-o", output };
                return CompilerCacheRunner.Run(arguments);
            }

            var first = Path.Combine(outputs, "first.o");
            Assert.Equal(0, Run(first));
            var expected = File.ReadAllText(first);
            Assert.Single(File.ReadAllLines(compileCount));

            // Different -o path and a reordered flag list must still be a hit.
            var second = Path.Combine(outputs, "second object.o");
            Assert.Equal(0, Run(second, new[] { "-fPIC", "-O2", "-I", code, "-c", source, "-o", second }));
            Assert.Equal(expected, File.ReadAllText(second));
            Assert.Single(File.ReadAllLines(compileCount));
            var stats = File.ReadAllLines(Path.Combine(cache, "stats.log"));
            Assert.Single(stats, line => line == "miss");
            Assert.Single(stats, line => line == "hit");

            Environment.SetEnvironmentVariable(CacheEnabledVariable, "0");
            var third = Path.Combine(outputs, "third.o");
            Assert.Equal(0, Run(third));
            Assert.Equal(2, File.ReadAllLines(compileCount).Length);

            // Corrupt/unreadable cache entries fall back to a real compile.
            Environment.SetEnvironmentVariable(CacheEnabledVariable, "1");
            var cached = Directory.GetFiles(cache, "*.o").Single();
            File.SetUnixFileMode(cached, UnixFileMode.None);
            var fourth = Path.Combine(outputs, "fourth.o");
            Assert.Equal(0, Run(fourth));
            Assert.Equal(3, File.ReadAllLines(compileCount).Length);
            File.SetUnixFileMode(cached, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }
        finally
        {
            foreach (var (name, value) in saved)
            {
                Environment.SetEnvironmentVariable(name, value);
            }
            Environment.SetEnvironmentVariable("COMPILE_COUNT", null);
        }
    }

    [Fact]
    public async Task HelperConcurrentMissesStayConsistent()
    {
        if (!OperatingSystem.IsLinux())
        {
            return;
        }
        using var temp = new TempDir();
        var code = Path.Combine(temp.Path, "code");
        Directory.CreateDirectory(code);
        var source = Path.Combine(code, "code001.c");
        File.WriteAllText(source, "int g(void) { return 2; }\n");
        var compileCount = Path.Combine(temp.Path, "compile-count.txt");
        var fakeClang = Path.Combine(temp.Path, "fake-clang");
        File.WriteAllText(fakeClang, """
#!/bin/sh
out=
previous=
for argument in "$@"; do
  if [ "$previous" = "-o" ]; then out="$argument"; fi
  previous="$argument"
done
printf 'compiled\n' >> "$COMPILE_COUNT"
printf 'concurrent-object\n' > "$out"
""");
        File.SetUnixFileMode(fakeClang, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var saved = CacheEnvironmentVariables.ToDictionary(name => name, Environment.GetEnvironmentVariable);
        try
        {
            Environment.SetEnvironmentVariable(CacheDirVariable, Path.Combine(temp.Path, "cache"));
            Environment.SetEnvironmentVariable(CacheEnabledVariable, "1");
            Environment.SetEnvironmentVariable(ClangVariable, fakeClang);
            Environment.SetEnvironmentVariable(ClangShaVariable, "clang-sha");
            Environment.SetEnvironmentVariable(DependencyShaVariable, "deps");
            Environment.SetEnvironmentVariable(FlagsBlockVariable, "flags");
            Environment.SetEnvironmentVariable(ExtraFlagsVariable, null);
            Environment.SetEnvironmentVariable("COMPILE_COUNT", compileCount);
            var outputs = Enumerable.Range(0, 4).Select(index => Path.Combine(temp.Path, $"out{index}.o")).ToList();
            var results = await Task.WhenAll(outputs.Select(output => Task.Run(() =>
                CompilerCacheRunner.Run(new[] { "-O2", "-I", code, "-c", source, "-o", output }))));
            Assert.All(results, codeValue => Assert.Equal(0, codeValue));
            var bytes = outputs.Select(File.ReadAllBytes).ToList();
            Assert.All(bytes, content => Assert.Equal(bytes[0], content));
            Assert.True(File.ReadAllLines(compileCount).Length >= 1);
            Assert.True(Directory.GetFiles(Path.Combine(temp.Path, "cache"), "*.o").Length >= 1);
        }
        finally
        {
            foreach (var (name, value) in saved)
            {
                Environment.SetEnvironmentVariable(name, value);
            }
            Environment.SetEnvironmentVariable("COMPILE_COUNT", null);
        }
    }

    [Fact]
    public void WindowsHelperEnvironmentUsesToolchainIdentityAndAdvancedFlags()
    {
        using var temp = new TempDir();
        var helper = Path.Combine(temp.Path, "Bin", "3ds2apple-cc.exe");
        Directory.CreateDirectory(Path.GetDirectoryName(helper)!);
        File.WriteAllText(helper, "helper");
        var tools = CreateToolchain(temp) with { CompilerCacheHelperPath = helper };
        var environment = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["PATH"] = Path.Combine(temp.Path, "llvm", "bin"),
        };
        LocalWinbuildPackProvider.ConfigureWindowsCompilerCache(
            environment, tools, AdvancedBuildOptions.Default, temp.Path);
        Assert.Equal("3ds2apple-cc.exe --target=arm64-apple-ios16.0", environment["CC"]);
        Assert.StartsWith(Path.GetDirectoryName(helper)!, environment["PATH"], StringComparison.Ordinal);
        Assert.Equal(tools.ClangPath, environment["THREEDS2APPLE_CC_CLANG"]);
        Assert.Equal(64, environment["THREEDS2APPLE_CC_CLANG_SHA"].Length);
        Assert.Contains(":", environment["THREEDS2APPLE_CC_DEPS_SHA"], StringComparison.Ordinal);
        Assert.Equal(Path.Combine(temp.Path, "cc-cache"), environment["THREEDS2APPLE_CC_CACHE_DIR"]);
        Assert.Equal(string.Empty, environment["THREEDS2APPLE_CC_EXTRA_FLAGS"]);

        var advancedEnvironment = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        LocalWinbuildPackProvider.ConfigureWindowsCompilerCache(
            advancedEnvironment, tools, new AdvancedBuildOptions("O1", Lto: false, FastMath: true), temp.Path);
        Assert.False(string.IsNullOrWhiteSpace(advancedEnvironment["THREEDS2APPLE_CC_EXTRA_FLAGS"]));
        Assert.Contains(advancedEnvironment["THREEDS2APPLE_CC_EXTRA_FLAGS"], advancedEnvironment["THREEDS2APPLE_CC_FLAGS_BLOCK"], StringComparison.Ordinal);
    }

    private static LocalToolchain CreateToolchain(TempDir temp)
    {
        var llvmBin = Path.Combine(temp.Path, "llvm", "bin");
        Directory.CreateDirectory(llvmBin);
        foreach (var tool in new[] { "clang", "llvm-ar", "ld64.lld" })
        {
            File.WriteAllText(Path.Combine(llvmBin, LocalToolchain.ToolFileName(tool)), string.Empty);
        }
        var resource = Path.Combine(temp.Path, "llvm", "lib", "clang", "23", "include");
        var stubs = Path.Combine(temp.Path, "stubs");
        Directory.CreateDirectory(resource);
        Directory.CreateDirectory(stubs);
        return new LocalToolchain(
            RecompilerPath: Path.Combine(temp.Path, "3dsrecomp.exe"),
            LlvmBinDirectory: llvmBin,
            ResourceIncludeDirectory: resource,
            DarwinStubsDirectory: stubs,
            ShimSourcePath: null,
            GamePackIncludeDirectory: null,
            PackCliPath: null);
    }
}
