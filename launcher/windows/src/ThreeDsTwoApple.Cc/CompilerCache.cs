using System.Security.Cryptography;
using System.Text;

namespace ThreeDsTwoApple.Cc;

/// <summary>Inputs of one generated-C object cache key (all culture-invariant).</summary>
public sealed record CacheKeyInputs(
    string ClangSha256,
    string DependencySha256,
    string FlagsBlock,
    string ExtraFlags,
    string HeadersSha256,
    string Flags,
    string SourceSha256);

/// <summary>
/// Pure cache-key helpers shared by the helper and its unit tests. The scheme
/// mirrors the Linux shell wrapper (0.3.4 M3-1): object identity is the source C
/// content + compiler/dependency identity + compile flags, never the input or
/// output path, so moving a workspace keeps the cache useful.
/// </summary>
public static class CompilerCache
{
    public const string SchemaVersion = "cc-cache-v1";

    public const string CacheEnabledEnvironmentVariable = "THREEDS2APPLE_CC_CACHE";
    public const string CacheDirectoryEnvironmentVariable = "THREEDS2APPLE_CC_CACHE_DIR";
    public const string ClangEnvironmentVariable = "THREEDS2APPLE_CC_CLANG";
    public const string ClangShaEnvironmentVariable = "THREEDS2APPLE_CC_CLANG_SHA";
    public const string DependencyShaEnvironmentVariable = "THREEDS2APPLE_CC_DEPS_SHA";
    public const string FlagsBlockEnvironmentVariable = "THREEDS2APPLE_CC_FLAGS_BLOCK";
    public const string ExtraFlagsEnvironmentVariable = "THREEDS2APPLE_CC_EXTRA_FLAGS";
    public const string SourceObjectFileExtension = ".o";
    public const string StatsFileName = "stats.log";

    public static string ComputeKey(CacheKeyInputs inputs)
    {
        var text = string.Join('\n',
            SchemaVersion,
            inputs.ClangSha256,
            inputs.DependencySha256,
            inputs.FlagsBlock,
            inputs.ExtraFlags,
            inputs.HeadersSha256,
            inputs.Flags,
            inputs.SourceSha256);
        return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(text)));
    }

    /// <summary>SHA-256 of one file, lowercase hex.</summary>
    public static string HashFile(string path)
    {
        using var stream = File.OpenRead(path);
        using var sha = SHA256.Create();
        return Convert.ToHexStringLower(sha.ComputeHash(stream));
    }

    /// <summary>
    /// Hash the generated headers in the -I directory (top-level *.h only; never
    /// .c/.o artifacts, which appear while 3dsrecomp/compilers are running).
    /// </summary>
    public static string HashHeaders(string? directory)
    {
        if (string.IsNullOrWhiteSpace(directory) || !Directory.Exists(directory))
        {
            return string.Empty;
        }
        var files = Directory.EnumerateFiles(directory, "*", SearchOption.TopDirectoryOnly)
            .Where(path => path.EndsWith(".h", StringComparison.OrdinalIgnoreCase))
            .OrderBy(path => Path.GetFileName(path), StringComparer.Ordinal)
            .ToList();
        if (files.Count == 0)
        {
            return string.Empty;
        }
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        foreach (var file in files)
        {
            var name = Path.GetFileName(file);
            hash.AppendData(Encoding.UTF8.GetBytes(name));
            hash.AppendData(new byte[] { 0 });
            using var stream = File.OpenRead(file);
            var length = (ulong)stream.Length;
            hash.AppendData(BitConverter.GetBytes(length));
            var buffer = new byte[81920];
            int read;
            while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
            {
                hash.AppendData(buffer, 0, read);
            }
        }
        return Convert.ToHexStringLower(hash.GetHashAndReset());
    }

    /// <summary>
    /// Split the compiler argv into the three path-bearing flags and the filtered
    /// flags that participate in the cache key. -c/-o/-I keep their flag token but
    /// not their path value; everything else is kept verbatim.
    /// </summary>
    public static ParsedArguments ParseArguments(IReadOnlyList<string> arguments)
    {
        string? source = null;
        string? output = null;
        string? include = null;
        var flags = new List<string>(arguments.Count);
        string? previous = null;
        foreach (var argument in arguments)
        {
            if (previous is "-c" or "-o" or "-I")
            {
                switch (previous)
                {
                    case "-c":
                        source = argument;
                        break;
                    case "-o":
                        output = argument;
                        break;
                    case "-I":
                        include = argument;
                        break;
                }
            }
            else
            {
                flags.Add(argument);
            }
            previous = argument;
        }
        // Argument order must not change object identity (Lead's 0.3.5 cache-key
        // contract): canonicalise the filtered flags. The compiler still receives
        // the original order.
        return new ParsedArguments(
            source,
            output,
            include,
            string.Join(' ', flags.OrderBy(flag => flag, StringComparer.Ordinal)));
    }

    /// <summary>True only for a finished cache object name: 64 lowercase hex + .o.</summary>
    public static bool IsCacheObjectFileName(string fileName)
    {
        if (fileName.Length != 64 + SourceObjectFileExtension.Length
            || !fileName.EndsWith(SourceObjectFileExtension, StringComparison.Ordinal))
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

    public static string StatsPath(string cacheDirectory) =>
        Path.Combine(cacheDirectory, StatsFileName);

    public static string AppendStats(string cacheDirectory, string line)
    {
        var path = StatsPath(cacheDirectory);
        Directory.CreateDirectory(cacheDirectory);
        using var stream = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.ReadWrite);
        using var writer = new StreamWriter(stream);
        writer.WriteLine(line);
        return path;
    }
}

public sealed record ParsedArguments(
    string? Source,
    string? Output,
    string? Include,
    string Flags);
