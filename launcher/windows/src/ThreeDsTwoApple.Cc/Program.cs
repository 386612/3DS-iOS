using System.Diagnostics;

namespace ThreeDsTwoApple.Cc;

/// <summary>Entry point: compiler-cache driver, never a product CLI.</summary>
public static class Program
{
    public static int Main(string[] args)
    {
        if (args.Contains("--version", StringComparer.Ordinal))
        {
            // 3dsrecomp probes CC with --version; returning success with our own
            // banner keeps the probe cheap and gives the packaging gate something
            // verifiable (clang itself is still used for every real compile).
            Console.WriteLine("3ds2apple-cc " + (typeof(Program).Assembly.GetName().Version?.ToString(3) ?? "0.0.0"));
            return 0;
        }
        if (args.Contains("--self-test", StringComparer.Ordinal))
        {
            return CompilerSelfTest.Run();
        }
        try
        {
            return CompilerCacheRunner.Run(args);
        }
        catch (Exception error)
        {
            // A helper failure must not turn a build into a cache failure; the
            // runner already falls back for cache problems. Only a compiler that
            // cannot start reaches here.
            Console.Error.WriteLine("3ds2apple-cc: " + error.Message);
            return 1;
        }
    }
}

/// <summary>
/// Compiler-cache driver invoked by 3dsrecomp as CC. It runs the real clang on a
/// cache miss and copies the cached arm64 object on a hit. Any cache error simply
/// falls back to the real compiler; cache state never changes compiler output.
/// </summary>
public static class CompilerCacheRunner
{
    public static int Run(string[] args)
    {
        var configuredExtraFlags = Environment.GetEnvironmentVariable(CompilerCache.ExtraFlagsEnvironmentVariable);
        var extraTokens = string.IsNullOrWhiteSpace(configuredExtraFlags)
            ? Array.Empty<string>()
            : configuredExtraFlags.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var compilerArguments = extraTokens.Length == 0 ? args : args.Concat(extraTokens).ToArray();
        // Argument order must not change object identity; the compiler still gets
        // the original order below.
        var canonicalExtraFlags = string.Join(' ', extraTokens.OrderBy(flag => flag, StringComparer.Ordinal));

        var clang = Environment.GetEnvironmentVariable(CompilerCache.ClangEnvironmentVariable);
        if (string.IsNullOrWhiteSpace(clang))
        {
            clang = "clang";
        }

        var cacheDisabled = string.Equals(
            Environment.GetEnvironmentVariable(CompilerCache.CacheEnabledEnvironmentVariable),
            "0",
            StringComparison.Ordinal);
        var cacheDirectory = Environment.GetEnvironmentVariable(CompilerCache.CacheDirectoryEnvironmentVariable);
        if (cacheDisabled || string.IsNullOrWhiteSpace(cacheDirectory))
        {
            return RunCompiler(clang, compilerArguments);
        }

        var parsed = CompilerCache.ParseArguments(compilerArguments);
        if (string.IsNullOrWhiteSpace(parsed.Source) || string.IsNullOrWhiteSpace(parsed.Output))
        {
            // 3dsrecomp probes the compiler with --version; never cache that.
            return RunCompiler(clang, compilerArguments);
        }

        string? key = null;
        string? cacheFile = null;
        try
        {
            var clangSha = Environment.GetEnvironmentVariable(CompilerCache.ClangShaEnvironmentVariable);
            if (string.IsNullOrWhiteSpace(clangSha))
            {
                clangSha = CompilerCache.HashFile(clang);
            }
            var dependencySha = Environment.GetEnvironmentVariable(CompilerCache.DependencyShaEnvironmentVariable) ?? string.Empty;
            var flagsBlock = Environment.GetEnvironmentVariable(CompilerCache.FlagsBlockEnvironmentVariable) ?? string.Empty;
            var headersSha = CompilerCache.HashHeaders(parsed.Include);
            var sourceSha = CompilerCache.HashFile(parsed.Source);
            key = CompilerCache.ComputeKey(new CacheKeyInputs(
                clangSha,
                dependencySha,
                flagsBlock,
                canonicalExtraFlags,
                headersSha,
                parsed.Flags,
                sourceSha));
            cacheFile = Path.Combine(cacheDirectory, key + CompilerCache.SourceObjectFileExtension);

            if (File.Exists(cacheFile) && new FileInfo(cacheFile).Length > 0)
            {
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(parsed.Output))!);
                    File.Copy(cacheFile, parsed.Output, overwrite: true);
                    try
                    {
                        // Touch so the provider's LRU prune sees this object as recently used.
                        File.SetLastWriteTimeUtc(cacheFile, DateTime.UtcNow);
                    }
                    catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                    {
                        // LRU timestamp only; the hit is still valid.
                    }
                    TryAppendStats(cacheDirectory, "hit");
                    return 0;
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                {
                    // Corrupt/unreadable cache entry: fall through to a real compile.
                }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            // Cache preparation failed; compile normally.
        }

        var exitCode = RunCompiler(clang, compilerArguments);
        if (exitCode == 0 && key is not null && cacheFile is not null)
        {
            try
            {
                StoreObject(cacheDirectory, cacheFile, parsed.Output);
                TryAppendStats(cacheDirectory, "miss");
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                // Best-effort cache store only.
            }
        }
        return exitCode;
    }

    private static void StoreObject(string cacheDirectory, string cacheFile, string compiledOutput)
    {
        if (!File.Exists(compiledOutput))
        {
            return;
        }
        Directory.CreateDirectory(cacheDirectory);
        var temporary = Path.Combine(cacheDirectory, "." + Path.GetFileName(cacheFile) + "." + Environment.ProcessId + ".tmp");
        File.Copy(compiledOutput, temporary, overwrite: true);
        File.Move(temporary, cacheFile, overwrite: true);
    }

    private static void TryAppendStats(string cacheDirectory, string line)
    {
        try
        {
            CompilerCache.AppendStats(cacheDirectory, line);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // Stats are cosmetic.
        }
    }

    private static int RunCompiler(string clang, IReadOnlyList<string> arguments)
    {
        var start = new ProcessStartInfo(clang)
        {
            UseShellExecute = false,
        };
        foreach (var argument in arguments)
        {
            start.ArgumentList.Add(argument);
        }
        using var process = Process.Start(start)
            ?? throw new InvalidOperationException("could not start compiler: " + clang);
        process.WaitForExit();
        return process.ExitCode;
    }
}

/// <summary>Small headless self-check used by packaging gates / Windows smoke tests.</summary>
public static class CompilerSelfTest
{
    public static int Run()
    {
        var first = CompilerCache.ComputeKey(new CacheKeyInputs("a", "b", "c", "d", "e", "-O2 -fPIC", "f"));
        var second = CompilerCache.ComputeKey(new CacheKeyInputs("a", "b", "c", "d", "e", "-O2 -fPIC", "f"));
        var changed = CompilerCache.ComputeKey(new CacheKeyInputs("a", "b", "c", "d", "e", "-O3 -fPIC", "f"));
        var parsed = CompilerCache.ParseArguments(new[] { "-O2", "-I", "code", "-c", "a.c", "-o", "a.o" });
        var ok = first == second && first != changed
                 && parsed.Source == "a.c" && parsed.Output == "a.o" && parsed.Include == "code"
                 && parsed.Flags.Contains("-O2", StringComparison.Ordinal)
                 && !parsed.Flags.Contains("a.c", StringComparison.Ordinal)
                 && CompilerCache.IsCacheObjectFileName(new string('a', 64) + ".o")
                 && !CompilerCache.IsCacheObjectFileName("." + new string('a', 64) + ".123.tmp");
        Console.WriteLine("3ds2apple-cc self-test " + (ok ? "OK" : "FAILED"));
        return ok ? 0 : 1;
    }
}
