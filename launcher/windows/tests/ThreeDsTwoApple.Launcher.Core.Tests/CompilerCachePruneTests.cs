using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests;

/// <summary>
/// 0.3.5 Linux generated-C object cache GC: bounded LRU pruning must be safe,
/// deterministic and never fail a build; 0 means no cap (legacy unbounded mode).
/// </summary>
public sealed class CompilerCachePruneTests
{
    private static string CacheObject(string directory, char fill, DateTime lastWriteUtc, int bytes = 1000)
    {
        Directory.CreateDirectory(directory);
        var path = Path.Combine(directory, new string(fill, 64) + ".o");
        File.WriteAllBytes(path, new byte[bytes]);
        File.SetLastWriteTimeUtc(path, lastWriteUtc);
        return path;
    }

    [Fact]
    public void ResolveMaxBytesHandlesDefaultsAndDisabledCap()
    {
        Assert.Equal(2048L * 1024 * 1024, LocalWinbuildPackProvider.ResolveCompilerCacheMaxBytes(null));
        Assert.Equal(2048L * 1024 * 1024, LocalWinbuildPackProvider.ResolveCompilerCacheMaxBytes(""));
        Assert.Equal(2048L * 1024 * 1024, LocalWinbuildPackProvider.ResolveCompilerCacheMaxBytes("not-a-number"));
        Assert.Equal(2048L * 1024 * 1024, LocalWinbuildPackProvider.ResolveCompilerCacheMaxBytes("-5"));
        Assert.Equal(0, LocalWinbuildPackProvider.ResolveCompilerCacheMaxBytes("0"));
        Assert.Equal(1024L * 1024 * 1024, LocalWinbuildPackProvider.ResolveCompilerCacheMaxBytes("1024"));
    }

    [Fact]
    public void PruneEvictsOldestFinishedObjectsOnly()
    {
        using var temp = new TempDir();
        var cache = Path.Combine(temp.Path, "cc-cache");
        var oldest = CacheObject(cache, 'a', DateTime.UtcNow.AddHours(-3));
        var middle = CacheObject(cache, 'b', DateTime.UtcNow.AddHours(-2));
        var newest = CacheObject(cache, 'c', DateTime.UtcNow.AddHours(-1));
        var hiddenTemporary = Path.Combine(cache, "." + new string('d', 64) + ".123.tmp");
        File.WriteAllText(hiddenTemporary, "in progress");
        var nonCacheObject = Path.Combine(cache, "not-a-cache-object.o");
        File.WriteAllText(nonCacheObject, "unrelated");
        File.WriteAllText(Path.Combine(cache, "stats.log"), "hit\n");

        var result = LocalWinbuildPackProvider.PruneCompilerCache(cache, 2000);

        Assert.False(result.Skipped);
        Assert.Equal(1, result.EntriesRemoved);
        Assert.Equal(1000, result.BytesReclaimed);
        Assert.Equal(2000, result.BytesRemaining);
        Assert.False(File.Exists(oldest));
        Assert.True(File.Exists(middle));
        Assert.True(File.Exists(newest));
        Assert.True(File.Exists(hiddenTemporary));
        Assert.True(File.Exists(nonCacheObject));
        Assert.True(File.Exists(Path.Combine(cache, "stats.log")));
    }

    [Fact]
    public void ZeroMaxBytesSkipsPruningAndMissingDirectoryIsNoOp()
    {
        using var temp = new TempDir();
        var cache = Path.Combine(temp.Path, "cc-cache");
        var kept = CacheObject(cache, 'a', DateTime.UtcNow.AddDays(-10));
        var skipped = LocalWinbuildPackProvider.PruneCompilerCache(cache, 0);
        Assert.True(skipped.Skipped);
        Assert.Equal(0, skipped.EntriesRemoved);
        Assert.True(File.Exists(kept));

        var missing = LocalWinbuildPackProvider.PruneCompilerCache(Path.Combine(temp.Path, "missing"), 1000);
        Assert.False(missing.Skipped);
        Assert.Equal(0, missing.EntriesRemoved);
        Assert.Null(missing.Error);
    }

    [Fact]
    public void BrokenSymlinkEntryDoesNotFailPrune()
    {
        if (!OperatingSystem.IsLinux())
        {
            return;
        }
        using var temp = new TempDir();
        var cache = Path.Combine(temp.Path, "cc-cache");
        Directory.CreateDirectory(cache);
        var older = CacheObject(cache, 'a', DateTime.UtcNow.AddHours(-3));
        var newer = CacheObject(cache, 'b', DateTime.UtcNow.AddHours(-1));
        var broken = Path.Combine(cache, new string('c', 64) + ".o");
        File.CreateSymbolicLink(broken, Path.Combine(temp.Path, "missing-target"));
        var result = LocalWinbuildPackProvider.PruneCompilerCache(cache, 1000);
        Assert.Equal(1, result.EntriesRemoved);
        Assert.False(File.Exists(older));
        Assert.True(File.Exists(newer));
    }

    [Fact]
    public void PostBuildPruneLogsReclaimedBytesAndHonoursDisableSwitch()
    {
        using var temp = new TempDir();
        var cache = Path.Combine(temp.Path, "cc-cache");
        var oldest = CacheObject(cache, 'a', DateTime.UtcNow.AddHours(-2), 800_000);
        var newer = CacheObject(cache, 'b', DateTime.UtcNow.AddHours(-1), 800_000);
        var savedMax = Environment.GetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheMaxMegabytesEnvironmentVariable);
        var savedEnabled = Environment.GetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheEnabledEnvironmentVariable);
        var savedDirectory = Environment.GetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheDirectoryEnvironmentVariable);
        try
        {
            Environment.SetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheDirectoryEnvironmentVariable, cache);
            Environment.SetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheMaxMegabytesEnvironmentVariable, "1");
            Environment.SetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheEnabledEnvironmentVariable, null);
            var logs = new List<string>();
            LocalWinbuildPackProvider.PruneCompilerCacheAfterBuild(temp.Path, logs.Add);
            Assert.Single(logs);
            Assert.Contains("pruned 1 object", logs[0], StringComparison.Ordinal);
            Assert.False(File.Exists(oldest));
            Assert.True(File.Exists(newer));

            // A disabled cache must not be pruned or logged.
            var disabledObject = CacheObject(cache, 'c', DateTime.UtcNow.AddHours(-3), 800_000);
            Environment.SetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheEnabledEnvironmentVariable, "0");
            var disabledLogs = new List<string>();
            LocalWinbuildPackProvider.PruneCompilerCacheAfterBuild(temp.Path, disabledLogs.Add);
            Assert.Empty(disabledLogs);
            Assert.True(File.Exists(disabledObject));
        }
        finally
        {
            Environment.SetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheMaxMegabytesEnvironmentVariable, savedMax);
            Environment.SetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheEnabledEnvironmentVariable, savedEnabled);
            Environment.SetEnvironmentVariable(LocalWinbuildPackProvider.CompilerCacheDirectoryEnvironmentVariable, savedDirectory);
        }
    }
}
