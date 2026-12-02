namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// File-system surface of the update check/download/install path. Everything that
/// touches disk goes through this interface so the update logic can be unit tested
/// with an in-memory file system (and a corrupt local cache can be simulated).
/// </summary>
public interface IUpdateFileSystem
{
    bool FileExists(string path);

    bool DirectoryExists(string path);

    long GetFileLength(string path);

    void CreateDirectory(string path);

    string ReadAllText(string path);

    void WriteAllText(string path, string text);

    Stream OpenRead(string path);

    /// <summary>Create/truncate a file for writing.</summary>
    Stream OpenWrite(string path);

    void DeleteFile(string path);

    void DeleteDirectory(string path, bool recursive);

    void MoveFile(string source, string destination, bool overwrite);

    void MoveDirectory(string source, string destination);

    void CopyFile(string source, string destination, bool overwrite);

    IReadOnlyList<string> EnumerateFiles(string directory);

    IReadOnlyList<string> EnumerateDirectories(string directory);

    /// <summary>Grant the execute bit (Unix); no-op on Windows. Required after extracting a Linux package.</summary>
    void SetExecutable(string path);
}

/// <summary>Real file system used by the shipped launcher.</summary>
public sealed class PhysicalUpdateFileSystem : IUpdateFileSystem
{
    public static PhysicalUpdateFileSystem Instance { get; } = new();

    public bool FileExists(string path) => File.Exists(path);

    public bool DirectoryExists(string path) => Directory.Exists(path);

    public long GetFileLength(string path) => new FileInfo(path).Length;

    public void CreateDirectory(string path) => Directory.CreateDirectory(path);

    public string ReadAllText(string path) => File.ReadAllText(path);

    public void WriteAllText(string path, string text)
    {
        var directory = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }
        File.WriteAllText(path, text);
    }

    public Stream OpenRead(string path) => File.OpenRead(path);

    public Stream OpenWrite(string path)
    {
        var directory = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }
        return File.Create(path);
    }

    public void DeleteFile(string path)
    {
        if (File.Exists(path))
        {
            File.Delete(path);
        }
    }

    public void DeleteDirectory(string path, bool recursive)
    {
        if (Directory.Exists(path))
        {
            Directory.Delete(path, recursive);
        }
    }

    public void MoveFile(string source, string destination, bool overwrite)
    {
        EnsureParent(destination);
        File.Move(source, destination, overwrite);
    }

    public void MoveDirectory(string source, string destination)
    {
        EnsureParent(destination);
        if (Directory.Exists(destination))
        {
            Directory.Delete(destination, recursive: true);
        }
        Directory.Move(source, destination);
    }

    public void CopyFile(string source, string destination, bool overwrite)
    {
        EnsureParent(destination);
        File.Copy(source, destination, overwrite);
    }

    public IReadOnlyList<string> EnumerateFiles(string directory) =>
        Directory.Exists(directory) ? Directory.GetFiles(directory) : Array.Empty<string>();

    public IReadOnlyList<string> EnumerateDirectories(string directory) =>
        Directory.Exists(directory) ? Directory.GetDirectories(directory) : Array.Empty<string>();

    public void SetExecutable(string path)
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }
        var mode = File.GetUnixFileMode(path);
        File.SetUnixFileMode(path, mode | UnixFileMode.UserExecute | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute);
    }

    private static void EnsureParent(string path)
    {
        var directory = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }
    }
}
