using System.Text;
using ThreeDsTwoApple.Launcher.Core.Updates;

namespace ThreeDsTwoApple.Launcher.Core.Tests.Updates;

/// <summary>In-memory <see cref="IUpdateFileSystem"/> used by the update-check/download tests.</summary>
public sealed class FakeUpdateFileSystem : IUpdateFileSystem
{
    private readonly Dictionary<string, byte[]> _files = new(StringComparer.Ordinal);
    private readonly HashSet<string> _directories = new(StringComparer.Ordinal);

    public FakeUpdateFileSystem()
    {
        _directories.Add("/");
    }

    public IReadOnlyDictionary<string, byte[]> Files => _files;

    public static string P(string first, params string[] parts)
    {
        var builder = new StringBuilder(first.TrimEnd('/'));
        foreach (var part in parts)
        {
            builder.Append('/').Append(part.Trim('/'));
        }
        return builder.ToString();
    }

    public void SeedFile(string path, string content) => SeedBytes(path, Encoding.UTF8.GetBytes(content));

    public void SeedBytes(string path, byte[] content)
    {
        EnsureParent(path);
        _files[Normalize(path)] = content;
    }

    public bool FileExists(string path) => _files.ContainsKey(Normalize(path));

    public bool DirectoryExists(string path) => _directories.Contains(Normalize(path));

    public long GetFileLength(string path) => _files.TryGetValue(Normalize(path), out var content) ? content.Length : throw new FileNotFoundException(path);

    public void CreateDirectory(string path)
    {
        var normalized = Normalize(path);
        var current = normalized;
        while (current.Length > 1)
        {
            _directories.Add(current);
            current = current[..current.LastIndexOf('/')];
        }
        _directories.Add("/");
    }

    public string ReadAllText(string path) => Encoding.UTF8.GetString(_files[Normalize(path)]);

    public void WriteAllText(string path, string text) => SeedFile(path, text);

    public Stream OpenRead(string path) => new MemoryStream(_files[Normalize(path)], writable: false);

    public Stream OpenWrite(string path) => new CommitStream(this, Normalize(path));

    public void DeleteFile(string path) => _files.Remove(Normalize(path));

    public void DeleteDirectory(string path, bool recursive)
    {
        var normalized = Normalize(path);
        if (!recursive)
        {
            if (_files.Keys.Any(file => Parent(file) == normalized) || _directories.Any(directory => Parent(directory) == normalized))
            {
                throw new IOException("directory is not empty: " + normalized);
            }
            _directories.Remove(normalized);
            return;
        }
        foreach (var file in _files.Keys.Where(file => IsUnder(file, normalized)).ToList())
        {
            _files.Remove(file);
        }
        foreach (var directory in _directories.Where(directory => IsUnder(directory, normalized)).ToList())
        {
            _directories.Remove(directory);
        }
        _directories.Remove(normalized);
    }

    public void MoveFile(string source, string destination, bool overwrite)
    {
        var from = Normalize(source);
        var to = Normalize(destination);
        if (!_files.TryGetValue(from, out var content))
        {
            throw new FileNotFoundException(from);
        }
        if (!overwrite && _files.ContainsKey(to))
        {
            throw new IOException("destination exists: " + to);
        }
        EnsureParent(to);
        _files[to] = content;
        _files.Remove(from);
    }

    public void MoveDirectory(string source, string destination)
    {
        var from = Normalize(source);
        var to = Normalize(destination);
        if (!_directories.Contains(from))
        {
            throw new DirectoryNotFoundException(from);
        }
        if (_directories.Contains(to) || _files.Keys.Any(file => IsUnder(file, to)))
        {
            throw new IOException("destination exists: " + to);
        }
        EnsureParent(to);
        _directories.Add(to);
        foreach (var file in _files.Keys.Where(file => IsUnder(file, from)).ToList())
        {
            var moved = to + file[from.Length..];
            EnsureParent(moved);
            _files[moved] = _files[file];
            _files.Remove(file);
        }
        foreach (var directory in _directories.Where(directory => IsUnder(directory, from) && directory != from).ToList())
        {
            _directories.Add(to + directory[from.Length..]);
            _directories.Remove(directory);
        }
        _directories.Remove(from);
    }

    public void CopyFile(string source, string destination, bool overwrite)
    {
        var from = Normalize(source);
        var to = Normalize(destination);
        if (!_files.TryGetValue(from, out var content))
        {
            throw new FileNotFoundException(from);
        }
        if (!overwrite && _files.ContainsKey(to))
        {
            throw new IOException("destination exists: " + to);
        }
        EnsureParent(to);
        _files[to] = content.ToArray();
    }

    public IReadOnlyList<string> EnumerateFiles(string directory)
    {
        var normalized = Normalize(directory);
        return _files.Keys.Where(file => Parent(file) == normalized).OrderBy(file => file, StringComparer.Ordinal).ToList();
    }

    public IReadOnlyList<string> EnumerateDirectories(string directory)
    {
        var normalized = Normalize(directory);
        return _directories.Where(entry => entry != normalized && Parent(entry) == normalized)
            .OrderBy(entry => entry, StringComparer.Ordinal)
            .ToList();
    }

    /// <summary>Records the paths the extractor marked executable (mode bits do not exist in memory).</summary>
    public HashSet<string> Executables { get; } = new(StringComparer.Ordinal);

    public void SetExecutable(string path) => Executables.Add(Normalize(path));

    private static string Normalize(string path) =>
        path.Replace('\\', '/').TrimEnd('/') is { Length: > 0 } value ? value : "/";

    private static string Parent(string path)
    {
        var index = path.LastIndexOf('/');
        return index <= 0 ? "/" : path[..index];
    }

    private static bool IsUnder(string path, string directory) =>
        directory == "/" ? path != "/" : path.StartsWith(directory + "/", StringComparison.Ordinal);

    private void EnsureParent(string path) => CreateDirectory(Parent(path));

    private sealed class CommitStream : MemoryStream
    {
        private readonly FakeUpdateFileSystem _owner;
        private readonly string _path;

        public CommitStream(FakeUpdateFileSystem owner, string path)
        {
            _owner = owner;
            _path = path;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _owner.EnsureParent(_path);
                _owner._files[_path] = ToArray();
            }
            base.Dispose(disposing);
        }
    }
}

/// <summary>Configurable fake transport: canned JSON, headers, failures and asset bytes.</summary>
public sealed class FakeUpdateTransport : IUpdateTransport
{
    public List<string> RequestedUrls { get; } = new();

    public string? JsonResponse { get; set; }

    public int JsonStatusCode { get; set; } = 200;

    public UpdateFailure JsonFailure { get; set; } = UpdateFailure.None;

    public string? JsonFailureMessage { get; set; }

    public Dictionary<string, string> JsonHeaders { get; } = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Bytes served by download URLs (keyed by absolute URL string).</summary>
    public Dictionary<string, byte[]> Assets { get; } = new(StringComparer.Ordinal);

    public int DownloadStatusCode { get; set; } = 200;

    public UpdateFailure DownloadFailure { get; set; } = UpdateFailure.None;

    public bool TruncateDownload { get; set; }

    public Task<UpdateTransportResponse> GetStringAsync(Uri uri, CancellationToken cancellationToken = default)
    {
        RequestedUrls.Add(uri.ToString());
        return Task.FromResult(new UpdateTransportResponse(JsonStatusCode, JsonResponse, JsonHeaders, JsonFailure, JsonFailureMessage));
    }

    public async Task<UpdateTransportResponse> DownloadToStreamAsync(Uri uri, Stream destination, IProgress<long>? progress = null, CancellationToken cancellationToken = default)
    {
        RequestedUrls.Add(uri.ToString());
        if (DownloadFailure != UpdateFailure.None)
        {
            return new UpdateTransportResponse(0, null, new Dictionary<string, string>(), DownloadFailure, "fake download failure");
        }
        if (DownloadStatusCode != 200)
        {
            return new UpdateTransportResponse(DownloadStatusCode, null, new Dictionary<string, string>());
        }
        if (!Assets.TryGetValue(uri.ToString(), out var bytes))
        {
            return new UpdateTransportResponse(404, null, new Dictionary<string, string>());
        }
        var payload = TruncateDownload ? bytes.Take(Math.Max(0, bytes.Length / 2)).ToArray() : bytes;
        await destination.WriteAsync(payload, cancellationToken).ConfigureAwait(false);
        progress?.Report(payload.Length);
        return new UpdateTransportResponse(200, null, new Dictionary<string, string>());
    }
}

/// <summary>Fake process launcher with a caller-supplied PID and captured helper starts.</summary>
public sealed class FakeUpdateProcessLauncher : IUpdateProcessLauncher
{
    public int CurrentProcessId { get; set; } = 4242;

    public string PosixShellPath { get; set; } = "/bin/sh";

    public string PowerShellPath { get; set; } = "powershell.exe";

    public List<(string FileName, IReadOnlyList<string> Arguments)> Started { get; } = new();

    public bool StartResult { get; set; } = true;

    public bool StartDetached(string fileName, IReadOnlyList<string> arguments, string? workingDirectory = null)
    {
        Started.Add((fileName, arguments.ToList()));
        return StartResult;
    }
}
