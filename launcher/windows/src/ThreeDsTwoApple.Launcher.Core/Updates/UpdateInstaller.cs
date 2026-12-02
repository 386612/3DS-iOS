using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Platform;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// Pending apply/rollback plan written by the launcher and executed by the detached
/// helper script <em>after the launcher process exits</em>. The launcher never replaces
/// its own running binary: it only stages a verified package and spawns the helper.
/// </summary>
public sealed class UpdateApplyPlan
{
    public int SchemaVersion { get; set; } = 1;

    /// <summary>"apply" (install the staged version) or "rollback" (restore the backup).</summary>
    public string Action { get; set; } = "apply";

    /// <summary>Version being installed (apply) or restored (rollback).</summary>
    public string Version { get; set; } = string.Empty;

    /// <summary>Version currently installed before this action.</summary>
    public string CurrentVersion { get; set; } = string.Empty;

    /// <summary>Folder that holds the running launcher executable and payload.</summary>
    public string InstallRoot { get; set; } = string.Empty;

    /// <summary>Extracted, validated next version (apply only).</summary>
    public string StagedRoot { get; set; } = string.Empty;

    /// <summary>Folder where the previous install is kept for rollback.</summary>
    public string BackupRoot { get; set; } = string.Empty;

    /// <summary>Where the current install is moved aside during a rollback.</summary>
    public string DiscardRoot { get; set; } = string.Empty;

    public string ExecutableName { get; set; } = string.Empty;

    public string? RelaunchArguments { get; set; }

    public string UpdateRoot { get; set; } = string.Empty;

    public string ResultFile { get; set; } = string.Empty;

    public string LogFile { get; set; } = string.Empty;

    /// <summary>PID the helper waits for before touching the install folder.</summary>
    public int LauncherProcessId { get; set; }

    /// <summary>"windows" or "linux" (selects the helper script flavour).</summary>
    public string Platform { get; set; } = string.Empty;

    public DateTimeOffset CreatedAt { get; set; }
}

/// <summary>Result written by the helper script and read by the next launcher start.</summary>
public sealed record UpdateApplyResult(
    string Action,
    string Status,
    string? Version,
    string? Error)
{
    public bool Ok => Status is "applied" or "rolled_back";

    public string Describe() => Status switch
    {
        "applied" => "launcher updated to " + Version + (Action == "apply" ? string.Empty : " (rollback)"),
        "rolled_back" => "previous launcher version " + Version + " restored",
        _ => "the update helper failed" + (string.IsNullOrWhiteSpace(Error) ? string.Empty : ": " + Error),
    };
}

/// <summary>One previous install kept for rollback.</summary>
public sealed record UpdateBackupInfo(string Version, string Directory, bool HasExecutable);

/// <summary>Outcome of preparing an apply/rollback (staging + helper script + plan).</summary>
public sealed record UpdateApplyPreparation(
    bool Ok,
    UpdateApplyPlan? Plan,
    string? ScriptPath,
    string? ErrorCode = null,
    string? Error = null)
{
    public string Describe() => Ok
        ? Plan!.Action + " prepared for " + Plan.Version + " (helper: " + ScriptPath + ")"
        : "cannot prepare the update: " + ErrorCode + (string.IsNullOrWhiteSpace(Error) ? string.Empty : " - " + Error);
}

/// <summary>
/// Stages a verified update package and prepares the detached helper that swaps the
/// install folder after the launcher exits, keeping the previous version for rollback.
/// The actual swap is executed by the platform helper script (POSIX sh on Linux,
/// PowerShell on Windows); everything that can be tested is decided here.
/// </summary>
public sealed class UpdateInstaller
{
    public const string ActionApply = "apply";
    public const string ActionRollback = "rollback";

    private readonly IUpdateFileSystem _files;
    private readonly IUpdateProcessLauncher _processes;
    private readonly Func<DateTimeOffset> _clock;
    private readonly string _platform;

    public UpdateInstaller(
        IUpdateFileSystem files,
        IUpdateProcessLauncher processes,
        string? platform = null,
        Func<DateTimeOffset>? clock = null)
    {
        _files = files;
        _processes = processes;
        _platform = platform ?? LauncherPlatform.PlatformTag;
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
    }

    public string Platform => _platform;

    /// <summary>Default executable name for a supported platform.</summary>
    public static string DefaultExecutableName(string platform) =>
        platform == ReleaseAssetSelector.LinuxToken ? "3ds2apple-launcher" : "3ds2apple-launcher.exe";

    public static string DefaultHelperExtension(string platform) =>
        platform == ReleaseAssetSelector.LinuxToken ? ".sh" : ".ps1";

    /// <summary>
    /// Verify the cached package again (size + SHA-256 from the download metadata), extract
    /// it into a fresh staging folder, validate the launcher layout, then write the apply
    /// plan and helper script. Nothing in the running install folder is touched.
    /// </summary>
    public UpdateApplyPreparation PrepareApply(
        SemanticVersion currentVersion,
        SemanticVersion newVersion,
        string packagePath,
        UpdatePackageMetadata packageMetadata,
        string installRoot,
        string updateRoot,
        string? executableName = null,
        string? relaunchArguments = null)
    {
        var executable = string.IsNullOrWhiteSpace(executableName) ? DefaultExecutableName(_platform) : executableName.Trim();
        if (!_files.DirectoryExists(installRoot) || !_files.FileExists(Path.Combine(installRoot, executable)))
        {
            return new UpdateApplyPreparation(false, null, null, "install-missing",
                "the launcher folder does not contain " + executable + ": " + installRoot);
        }
        if (!IsWritable(installRoot))
        {
            return new UpdateApplyPreparation(false, null, null, "install-not-writable",
                "the launcher folder is not writable; download the package and replace it manually: " + installRoot);
        }
        if (!_files.FileExists(packagePath))
        {
            return new UpdateApplyPreparation(false, null, null, "verification-failed",
                "the cached update package is missing: " + packagePath);
        }
        var actualBytes = _files.GetFileLength(packagePath);
        var actualSha = HashFile(packagePath);
        if (packageMetadata.Bytes > 0 && actualBytes != packageMetadata.Bytes)
        {
            return new UpdateApplyPreparation(false, null, null, "verification-failed",
                "the cached package size changed: expected " + packageMetadata.Bytes + ", got " + actualBytes);
        }
        if (!string.Equals(actualSha, packageMetadata.Sha256, StringComparison.OrdinalIgnoreCase))
        {
            return new UpdateApplyPreparation(false, null, null, "verification-failed",
                "the cached package SHA-256 changed; refusing to install it");
        }
        var stagedRoot = UpdatePaths.StagingDirectory(updateRoot, newVersion);
        var extraction = UpdateArchive.Extract(_files, packagePath, stagedRoot, _platform, executable);
        if (!extraction.Ok)
        {
            return new UpdateApplyPreparation(false, null, null, "extract-failed", extraction.Describe());
        }
        var backupRoot = UpdatePaths.BackupDirectory(updateRoot, currentVersion);
        try
        {
            var parent = Path.GetDirectoryName(backupRoot);
            if (!string.IsNullOrEmpty(parent))
            {
                _files.CreateDirectory(parent);
            }
            if (_files.DirectoryExists(backupRoot))
            {
                _files.DeleteDirectory(backupRoot, recursive: true);
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            return new UpdateApplyPreparation(false, null, null, "io-error", exception.Message);
        }
        var plan = new UpdateApplyPlan
        {
            Action = ActionApply,
            Version = newVersion.ToString(),
            CurrentVersion = currentVersion.ToString(),
            InstallRoot = installRoot,
            StagedRoot = stagedRoot,
            BackupRoot = backupRoot,
            ExecutableName = executable,
            RelaunchArguments = relaunchArguments,
            UpdateRoot = updateRoot,
            ResultFile = UpdatePaths.ApplyResultFile(updateRoot),
            LogFile = UpdatePaths.ApplyLogFile(updateRoot),
            LauncherProcessId = _processes.CurrentProcessId,
            Platform = _platform,
            CreatedAt = _clock(),
        };
        return WritePlanAndScript(plan);
    }

    /// <summary>
    /// Prepare restoring the most recent kept backup after a failed/buggy update. The
    /// running launcher exits first; the helper then swaps the backup back in.
    /// </summary>
    public UpdateApplyPreparation PrepareRollback(
        SemanticVersion currentVersion,
        string installRoot,
        string updateRoot,
        string? executableName = null)
    {
        var executable = string.IsNullOrWhiteSpace(executableName) ? DefaultExecutableName(_platform) : executableName.Trim();
        if (!_files.DirectoryExists(installRoot) || !_files.FileExists(Path.Combine(installRoot, executable)))
        {
            return new UpdateApplyPreparation(false, null, null, "install-missing",
                "the launcher folder does not contain " + executable + ": " + installRoot);
        }
        if (!IsWritable(installRoot))
        {
            return new UpdateApplyPreparation(false, null, null, "install-not-writable",
                "the launcher folder is not writable: " + installRoot);
        }
        var backups = ListBackups(updateRoot, executable);
        if (backups.Count == 0)
        {
            return new UpdateApplyPreparation(false, null, null, "no-backup",
                "there is no previous launcher version to restore under " + Path.Combine(updateRoot, UpdatePaths.BackupDirectoryName));
        }
        var backup = backups[0];
        if (!backup.HasExecutable)
        {
            return new UpdateApplyPreparation(false, null, null, "no-backup",
                "the kept backup does not contain " + executable + ": " + backup.Directory);
        }
        if (!SemanticVersion.TryParse(backup.Version, out var restoreVersion) || restoreVersion is null)
        {
            return new UpdateApplyPreparation(false, null, null, "no-backup", "the backup folder name is not a version: " + backup.Version);
        }
        var discardRoot = Path.Combine(updateRoot, UpdatePaths.BackupDirectoryName, "failed-" + currentVersion + "-" + _clock().ToUnixTimeSeconds());
        var plan = new UpdateApplyPlan
        {
            Action = ActionRollback,
            Version = restoreVersion.ToString(),
            CurrentVersion = currentVersion.ToString(),
            InstallRoot = installRoot,
            BackupRoot = backup.Directory,
            DiscardRoot = discardRoot,
            ExecutableName = executable,
            UpdateRoot = updateRoot,
            ResultFile = UpdatePaths.ApplyResultFile(updateRoot),
            LogFile = UpdatePaths.ApplyLogFile(updateRoot),
            LauncherProcessId = _processes.CurrentProcessId,
            Platform = _platform,
            CreatedAt = _clock(),
        };
        return WritePlanAndScript(plan);
    }

    /// <summary>Start the previously prepared helper detached from this process; the caller exits next.</summary>
    public bool Launch(UpdateApplyPreparation preparation)
    {
        if (!preparation.Ok || string.IsNullOrWhiteSpace(preparation.ScriptPath))
        {
            return false;
        }
        var script = preparation.ScriptPath;
        if (_platform == ReleaseAssetSelector.LinuxToken)
        {
            return _processes.StartDetached(_processes.PosixShellPath, new[] { script }, preparation.Plan?.UpdateRoot);
        }
        return _processes.StartDetached(
            _processes.PowerShellPath,
            new[] { "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script },
            preparation.Plan?.UpdateRoot);
    }

    /// <summary>Read and parse the helper result file (null when absent/unreadable).</summary>
    public UpdateApplyResult? ReadApplyResult(string updateRoot)
    {
        var path = UpdatePaths.ApplyResultFile(updateRoot);
        if (!_files.FileExists(path))
        {
            return null;
        }
        try
        {
            return ParseApplyResult(_files.ReadAllText(path));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    /// <summary>Parse the helper JSON result; null when malformed.</summary>
    public static UpdateApplyResult? ParseApplyResult(string? json)
    {
        using var document = Json.TryParse(json);
        if (document is null || document.RootElement.ValueKind != JsonValueKind.Object)
        {
            return null;
        }
        var element = document.RootElement;
        var status = Json.String(element, "status");
        if (string.IsNullOrWhiteSpace(status))
        {
            return null;
        }
        return new UpdateApplyResult(
            Json.String(element, "action") ?? ActionApply,
            status,
            Json.String(element, "version"),
            Json.String(element, "error"));
    }

    /// <summary>Previous installs kept under the update root, newest version first.</summary>
    public IReadOnlyList<UpdateBackupInfo> ListBackups(string updateRoot, string? executableName = null)
    {
        var executable = string.IsNullOrWhiteSpace(executableName) ? DefaultExecutableName(_platform) : executableName.Trim();
        var root = Path.Combine(updateRoot, UpdatePaths.BackupDirectoryName);
        var backups = new List<UpdateBackupInfo>();
        foreach (var directory in _files.EnumerateDirectories(root))
        {
            var name = Path.GetFileName(directory);
            if (!SemanticVersion.TryParse(name, out _))
            {
                continue;
            }
            backups.Add(new UpdateBackupInfo(name, directory, _files.FileExists(Path.Combine(directory, executable))));
        }
        return backups
            .OrderByDescending(backup => SemanticVersion.TryParse(backup.Version, out var version) ? version : new SemanticVersion(0))
            .ToList();
    }

    /// <summary>Remove the extracted staging tree (after a successful apply or user cancel).</summary>
    public void ClearStaging(string updateRoot)
    {
        try
        {
            _files.DeleteDirectory(Path.Combine(updateRoot, UpdatePaths.StagingDirectoryName), recursive: true);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // best effort
        }
    }

    public void ClearResult(string updateRoot)
    {
        try
        {
            _files.DeleteFile(UpdatePaths.ApplyResultFile(updateRoot));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // best effort
        }
    }

    /// <summary>Remove the pending plan file once the helper outcome was consumed.</summary>
    public void ClearPlan(string updateRoot)
    {
        try
        {
            _files.DeleteFile(UpdatePaths.ApplyPlanFile(updateRoot));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // best effort
        }
    }

    /// <summary>Read the pending apply plan (written by a previous launch that staged an update).</summary>
    public UpdateApplyPlan? ReadPlan(string updateRoot)
    {
        var path = UpdatePaths.ApplyPlanFile(updateRoot);
        if (!_files.FileExists(path))
        {
            return null;
        }
        try
        {
            return JsonSerializer.Deserialize<UpdateApplyPlan>(_files.ReadAllText(path), Json.ReadOptions);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException)
        {
            return null;
        }
    }

    private UpdateApplyPreparation WritePlanAndScript(UpdateApplyPlan plan)
    {
        try
        {
            _files.CreateDirectory(plan.UpdateRoot);
            var planPath = UpdatePaths.ApplyPlanFile(plan.UpdateRoot);
            var temporary = planPath + ".tmp";
            _files.WriteAllText(temporary, JsonSerializer.Serialize(plan, Json.WriteOptions));
            _files.MoveFile(temporary, planPath, overwrite: true);
            var scriptPath = Path.Combine(plan.UpdateRoot, "update-" + plan.Action + "-" + plan.Version + DefaultHelperExtension(_platform));
            var script = _platform == ReleaseAssetSelector.LinuxToken ? BuildPosixScript(plan) : BuildWindowsScript(plan);
            _files.WriteAllText(scriptPath, script);
            if (_platform == ReleaseAssetSelector.LinuxToken)
            {
                MakeExecutable(scriptPath);
            }
            return new UpdateApplyPreparation(true, plan, scriptPath);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            return new UpdateApplyPreparation(false, plan, null, "io-error", exception.Message);
        }
    }

    private bool IsWritable(string directory)
    {
        var probe = Path.Combine(directory, ".3ds2apple-write-probe-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            _files.WriteAllText(probe, "probe");
            _files.DeleteFile(probe);
            return true;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    private string HashFile(string path)
    {
        using var stream = _files.OpenRead(path);
        using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var buffer = new byte[81920];
        int read;
        while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
        {
            sha.AppendData(buffer, 0, read);
        }
        return Convert.ToHexStringLower(sha.GetHashAndReset());
    }

    private static void MakeExecutable(string path)
    {
        try
        {
            if (!OperatingSystem.IsWindows())
            {
                var mode = File.GetUnixFileMode(path);
                File.SetUnixFileMode(path, mode | UnixFileMode.UserExecute | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute);
            }
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or PlatformNotSupportedException)
        {
            // running via "sh <script>" does not require the executable bit
        }
    }

    /// <summary>Generate the POSIX sh helper (Linux). Exposed for tests.</summary>
    public static string BuildPosixScript(UpdateApplyPlan plan)
    {
        var builder = new StringBuilder();
        var install = ShellQuote(plan.InstallRoot);
        var backup = ShellQuote(plan.BackupRoot);
        var staged = ShellQuote(plan.StagedRoot);
        var discard = ShellQuote(plan.DiscardRoot);
        var result = ShellQuote(plan.ResultFile);
        var log = ShellQuote(plan.LogFile);
        var executable = ShellQuote(plan.ExecutableName);
        var relaunch = string.IsNullOrWhiteSpace(plan.RelaunchArguments) ? string.Empty : " " + ShellQuote(plan.RelaunchArguments);
        var appliedJson = "{\"action\":\"" + plan.Action + "\",\"status\":\"applied\",\"version\":\"" + plan.Version + "\"}";
        var rolledBackJson = "{\"action\":\"rollback\",\"status\":\"rolled_back\",\"version\":\"" + plan.Version + "\"}";
        var failedJson = "{\"action\":\"" + plan.Action + "\",\"status\":\"failed\",\"version\":\"" + plan.Version + "\"}";
        builder.AppendLine("#!/bin/sh");
        builder.AppendLine("# 3ds2apple launcher update helper (" + plan.Action + " " + plan.Version + "). Generated by the launcher; safe to delete after it runs.");
        builder.AppendLine("trap '' HUP");
        builder.AppendLine("set -u");
        builder.AppendLine("exec >>" + log + " 2>&1");
        builder.AppendLine("echo \"[update-helper] $(date -u +%Y-%m-%dT%H:%M:%SZ) " + plan.Action + " " + plan.Version + " waiting for launcher pid " + plan.LauncherProcessId + "\"");
        builder.AppendLine("while kill -0 " + plan.LauncherProcessId + " 2>/dev/null; do sleep 1; done;");
        builder.AppendLine("sleep 1");
        builder.AppendLine("INSTALL=" + install);
        builder.AppendLine("BACKUP=" + backup);
        builder.AppendLine("RESULT=" + result);
        builder.AppendLine("mkdir -p \"$(dirname " + backup + ")\" || true");
        builder.AppendLine("write_result() { printf '%s\\n' \"$1\" > \"$RESULT\"; }");
        if (plan.Action == ActionRollback)
        {
            builder.AppendLine("DISCARD=" + discard);
            builder.AppendLine("mkdir -p \"$(dirname " + discard + ")\" || true");
            builder.AppendLine("if [ -e \"$DISCARD\" ]; then rm -rf \"$DISCARD\"; fi");
            builder.AppendLine("if mv \"$INSTALL\" \"$DISCARD\"; then");
            builder.AppendLine("  if mv \"$BACKUP\" \"$INSTALL\"; then");
            builder.AppendLine("    write_result " + ShellQuote(rolledBackJson));
            builder.AppendLine("    echo \"[update-helper] restored " + plan.Version + "; relaunching\"");
            builder.AppendLine("    ( cd \"$INSTALL\" && nohup ./" + executable + relaunch + " >/dev/null 2>&1 & )");
            builder.AppendLine("    exit 0");
            builder.AppendLine("  fi");
            builder.AppendLine("  mv \"$DISCARD\" \"$INSTALL\" 2>/dev/null || true");
            builder.AppendLine("fi");
            builder.AppendLine("write_result " + ShellQuote(failedJson));
            builder.AppendLine("echo \"[update-helper] rollback failed; the current launcher was left in place\"");
            builder.AppendLine("exit 1");
        }
        else
        {
            builder.AppendLine("STAGED=" + staged);
            builder.AppendLine("if [ -e \"$BACKUP\" ]; then rm -rf \"$BACKUP\"; fi");
            builder.AppendLine("if [ -e \"$INSTALL\" ] && [ -e \"$STAGED\" ]; then");
            builder.AppendLine("  if mv \"$INSTALL\" \"$BACKUP\"; then");
            builder.AppendLine("    if mv \"$STAGED\" \"$INSTALL\"; then");
            builder.AppendLine("      write_result " + ShellQuote(appliedJson));
            builder.AppendLine("      echo \"[update-helper] applied " + plan.Version + "; relaunching\"");
            builder.AppendLine("      ( cd \"$INSTALL\" && nohup ./" + executable + relaunch + " >/dev/null 2>&1 & )");
            builder.AppendLine("      exit 0");
            builder.AppendLine("    fi");
            builder.AppendLine("    mv \"$BACKUP\" \"$INSTALL\" 2>/dev/null || true");
            builder.AppendLine("  fi");
            builder.AppendLine("fi");
            builder.AppendLine("write_result " + ShellQuote(failedJson));
            builder.AppendLine("echo \"[update-helper] apply failed; the previous launcher is still in place\"");
            builder.AppendLine("exit 1");
        }
        return builder.ToString();
    }

    /// <summary>Generate the PowerShell helper (Windows). Exposed for tests.</summary>
    public static string BuildWindowsScript(UpdateApplyPlan plan)
    {
        var builder = new StringBuilder();
        var install = PowerShellQuote(plan.InstallRoot);
        var backup = PowerShellQuote(plan.BackupRoot);
        var staged = PowerShellQuote(plan.StagedRoot);
        var discard = PowerShellQuote(plan.DiscardRoot);
        var result = PowerShellQuote(plan.ResultFile);
        var log = PowerShellQuote(plan.LogFile);
        var applied = PowerShellQuote("{\"action\":\"" + plan.Action + "\",\"status\":\"applied\",\"version\":\"" + plan.Version + "\"}");
        var rolledBack = PowerShellQuote("{\"action\":\"rollback\",\"status\":\"rolled_back\",\"version\":\"" + plan.Version + "\"}");
        var failed = PowerShellQuote("{\"action\":\"" + plan.Action + "\",\"status\":\"failed\",\"version\":\"" + plan.Version + "\"}");
        builder.AppendLine("# 3ds2apple launcher update helper (" + plan.Action + " " + plan.Version + "). Generated by the launcher; safe to delete after it runs.");
        builder.AppendLine("$ErrorActionPreference = 'Stop'");
        builder.AppendLine("try { Start-Transcript -Path " + log + " -Append | Out-Null } catch { }");
        builder.AppendLine("$install = " + install);
        builder.AppendLine("$backup = " + backup);
        builder.AppendLine("$result = " + result);
        builder.AppendLine("try { Wait-Process -Id " + plan.LauncherProcessId + " -Timeout 300 -ErrorAction SilentlyContinue } catch { }");
        builder.AppendLine("Start-Sleep -Milliseconds 800");
        builder.AppendLine("New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backup) | Out-Null");
        if (plan.Action == ActionRollback)
        {
            builder.AppendLine("$discard = " + discard);
            builder.AppendLine("try {");
            builder.AppendLine("  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $discard) | Out-Null");
            builder.AppendLine("  if (Test-Path -LiteralPath $discard) { Remove-Item -LiteralPath $discard -Recurse -Force }");
            builder.AppendLine("  Move-Item -LiteralPath $install -Destination $discard -ErrorAction Stop");
            builder.AppendLine("  try { Move-Item -LiteralPath $backup -Destination $install -ErrorAction Stop }");
            builder.AppendLine("  catch { Move-Item -LiteralPath $discard -Destination $install -ErrorAction SilentlyContinue; throw }");
            builder.AppendLine("  Set-Content -LiteralPath $result -Value " + rolledBack + " -Encoding UTF8");
            builder.AppendLine("  Start-Process -FilePath (Join-Path $install " + PowerShellQuote(plan.ExecutableName) + ") -WorkingDirectory $install");
            builder.AppendLine("  try { Stop-Transcript | Out-Null } catch { }");
            builder.AppendLine("  exit 0");
            builder.AppendLine("} catch {");
            builder.AppendLine("  Set-Content -LiteralPath $result -Value " + failed + " -Encoding UTF8");
            builder.AppendLine("  try { Stop-Transcript | Out-Null } catch { }");
            builder.AppendLine("  exit 1");
            builder.AppendLine("}");
        }
        else
        {
            builder.AppendLine("$staged = " + staged);
            builder.AppendLine("if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Recurse -Force }");
            builder.AppendLine("try {");
            builder.AppendLine("  Move-Item -LiteralPath $install -Destination $backup -ErrorAction Stop");
            builder.AppendLine("  try { Move-Item -LiteralPath $staged -Destination $install -ErrorAction Stop }");
            builder.AppendLine("  catch { Move-Item -LiteralPath $backup -Destination $install -ErrorAction SilentlyContinue; throw }");
            builder.AppendLine("  Set-Content -LiteralPath $result -Value " + applied + " -Encoding UTF8");
            builder.AppendLine("  Start-Process -FilePath (Join-Path $install " + PowerShellQuote(plan.ExecutableName) + ") -WorkingDirectory $install");
            builder.AppendLine("  try { Stop-Transcript | Out-Null } catch { }");
            builder.AppendLine("  exit 0");
            builder.AppendLine("} catch {");
            builder.AppendLine("  Set-Content -LiteralPath $result -Value " + failed + " -Encoding UTF8");
            builder.AppendLine("  try { Stop-Transcript | Out-Null } catch { }");
            builder.AppendLine("  exit 1");
            builder.AppendLine("}");
        }
        return builder.ToString();
    }

    private static string ShellQuote(string value) => "'" + value.Replace("'", "'\\''") + "'";

    private static string PowerShellQuote(string value) => "'" + value.Replace("'", "''") + "'";
}
