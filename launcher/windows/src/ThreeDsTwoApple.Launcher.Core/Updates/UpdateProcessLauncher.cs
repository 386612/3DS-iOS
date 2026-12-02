using System.Diagnostics;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// Process surface of the update applier. The helper script must keep running after the
/// launcher exits and wait for its PID, then swap the install folder and relaunch it.
/// Tests substitute a fake so the wait PID is deterministic.
/// </summary>
public interface IUpdateProcessLauncher
{
    int CurrentProcessId { get; }

    /// <summary>Start a detached helper process; true when it started.</summary>
    bool StartDetached(string fileName, IReadOnlyList<string> arguments, string? workingDirectory = null);

    /// <summary>Platform shell used to run the POSIX helper ("/bin/sh" on Linux/macOS).</summary>
    string PosixShellPath { get; }

    /// <summary>Windows PowerShell host used to run the .ps1 helper.</summary>
    string PowerShellPath { get; }
}

/// <summary>Production process launcher (no window, no waiting).</summary>
public sealed class PhysicalUpdateProcessLauncher : IUpdateProcessLauncher
{
    public static PhysicalUpdateProcessLauncher Instance { get; } = new();

    public int CurrentProcessId => Environment.ProcessId;

    public string PosixShellPath => File.Exists("/bin/sh") ? "/bin/sh" : "/bin/bash";

    public string PowerShellPath => "powershell.exe";

    public bool StartDetached(string fileName, IReadOnlyList<string> arguments, string? workingDirectory = null)
    {
        try
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = fileName,
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = workingDirectory ?? Environment.CurrentDirectory,
            };
            foreach (var argument in arguments)
            {
                startInfo.ArgumentList.Add(argument);
            }
            using var process = Process.Start(startInfo);
            return process is not null;
        }
        catch (Exception exception) when (exception is InvalidOperationException or System.ComponentModel.Win32Exception or IOException)
        {
            return false;
        }
    }
}
