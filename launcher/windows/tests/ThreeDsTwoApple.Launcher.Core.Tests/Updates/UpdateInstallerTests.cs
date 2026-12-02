using System.Diagnostics;
using System.Formats.Tar;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using ThreeDsTwoApple.Launcher.Core.Updates;
using Xunit;

namespace ThreeDsTwoApple.Launcher.Core.Tests.Updates;

public sealed class UpdateInstallerTests
{
    private const string InstallRoot = "/data/app";
    private const string UpdateRoot = "/data/launcher-updates";
    private const string LinuxExecutable = "3ds2apple-launcher";

    private static UpdatePackageMetadata Metadata(string packagePath, UpdatePackageMetadata? source = null) =>
        source ?? new UpdatePackageMetadata
        {
            Version = "0.4.1",
            AssetName = "package.bin",
            Bytes = 1,
            Sha256 = new string('0', 64),
        };

    private static UpdatePackageMetadata MetadataFor(byte[] package, string version = "0.4.1") => new()
    {
        Version = version,
        AssetName = "package.zip",
        Bytes = package.Length,
        Sha256 = Convert.ToHexStringLower(SHA256.HashData(package)),
        DigestVerified = true,
        DownloadedAt = DateTimeOffset.Parse("2026-12-02T10:00:00Z", System.Globalization.CultureInfo.InvariantCulture),
    };

    /// <summary>Builds a package archive whose root holds the launcher executable and licence texts.</summary>
    private static byte[] ZipPackage(string executable, string license = "LICENSE-TEXT")
    {
        using var stream = new MemoryStream();
        using (var zip = new ZipArchive(stream, ZipArchiveMode.Create, leaveOpen: true))
        {
            void Add(string name, string content)
            {
                var entry = zip.CreateEntry(name);
                using var writer = new StreamWriter(entry.Open());
                writer.Write(content);
            }
            Add(executable, "#!/bin/sh\necho new-version\n");
            Add("LICENSE", license);
            Add("NOTICE", "NOTICE-TEXT");
            Add("THIRD_PARTY.md", "THIRD-PARTY-TEXT");
        }
        return stream.ToArray();
    }

    private static FakeUpdateFileSystem PrepareInstall(string executable = LinuxExecutable, string version = "old")
    {
        var files = new FakeUpdateFileSystem();
        files.SeedFile(FakeUpdateFileSystem.P(InstallRoot, executable), "#!/bin/sh\necho " + version + "\n");
        files.SeedFile(FakeUpdateFileSystem.P(InstallRoot, "LICENSE"), "OLD-LICENSE");
        files.SeedFile(FakeUpdateFileSystem.P(InstallRoot, "NOTICE"), "OLD-NOTICE");
        files.SeedFile(FakeUpdateFileSystem.P(InstallRoot, "THIRD_PARTY.md"), "OLD-THIRD-PARTY");
        return files;
    }

    [Fact]
    public void PreparesApplyWithoutTouchingTheRunningInstall()
    {
        var files = PrepareInstall();
        var package = ZipPackage(LinuxExecutable);
        files.SeedBytes(FakeUpdateFileSystem.P(UpdateRoot, "cache", "0.4.1", "package.zip"), package);
        var launcher = new FakeUpdateProcessLauncher { CurrentProcessId = 4242 };
        var installer = new UpdateInstaller(files, launcher, "linux", () => DateTimeOffset.Parse("2026-12-02T10:00:00Z", System.Globalization.CultureInfo.InvariantCulture));
        var preparation = installer.PrepareApply(
            new SemanticVersion(0, 4, 0),
            new SemanticVersion(0, 4, 1),
            FakeUpdateFileSystem.P(UpdateRoot, "cache", "0.4.1", "package.zip"),
            MetadataFor(package, "0.4.1"),
            InstallRoot,
            UpdateRoot);

        Assert.True(preparation.Ok, preparation.Describe());
        Assert.NotNull(preparation.Plan);
        Assert.Equal("apply", preparation.Plan!.Action);
        Assert.Equal(4242, preparation.Plan.LauncherProcessId);
        Assert.Equal(FakeUpdateFileSystem.P(UpdateRoot, "staging", "0.4.1", LinuxExecutable),
            FakeUpdateFileSystem.P(preparation.Plan.StagedRoot, LinuxExecutable));
        Assert.True(files.FileExists(FakeUpdateFileSystem.P(UpdateRoot, "staging", "0.4.1", LinuxExecutable)));
        Assert.True(files.FileExists(FakeUpdateFileSystem.P(UpdateRoot, "staging", "0.4.1", "LICENSE")));
        Assert.True(files.FileExists(FakeUpdateFileSystem.P(UpdateRoot, "apply-plan.json")));
        Assert.EndsWith("update-apply-0.4.1.sh", preparation.ScriptPath!, StringComparison.Ordinal);
        Assert.Contains(FakeUpdateFileSystem.P(UpdateRoot, "staging", "0.4.1", LinuxExecutable), files.Executables);

        // The running install folder is untouched: the helper swaps it only after the launcher exits.
        Assert.Contains("echo old", files.ReadAllText(FakeUpdateFileSystem.P(InstallRoot, LinuxExecutable)), StringComparison.Ordinal);
        Assert.Equal("OLD-LICENSE", files.ReadAllText(FakeUpdateFileSystem.P(InstallRoot, "LICENSE")));

        var script = files.ReadAllText(preparation.ScriptPath!);
        var waitIndex = script.IndexOf("while kill -0 4242", StringComparison.Ordinal);
        var moveIndex = script.IndexOf("mv \"$INSTALL\" \"$BACKUP\"", StringComparison.Ordinal);
        Assert.True(waitIndex >= 0, "the helper must wait for the launcher PID");
        Assert.True(moveIndex > waitIndex, "the helper must not touch the install folder before the launcher exits");
        Assert.Contains(@"status"":""applied", script, StringComparison.Ordinal);
    }

    [Fact]
    public void RejectsACachedPackageWhoseShaChanged()
    {
        var files = PrepareInstall();
        var package = ZipPackage(LinuxExecutable);
        var cachePath = FakeUpdateFileSystem.P(UpdateRoot, "cache", "0.4.1", "package.zip");
        files.SeedBytes(cachePath, package);
        var installer = new UpdateInstaller(files, new FakeUpdateProcessLauncher(), "linux");
        var metadata = MetadataFor(package);
        metadata.Sha256 = new string('f', 64);
        var preparation = installer.PrepareApply(
            new SemanticVersion(0, 4, 0), new SemanticVersion(0, 4, 1),
            cachePath, metadata, InstallRoot, UpdateRoot);
        Assert.False(preparation.Ok);
        Assert.Equal("verification-failed", preparation.ErrorCode);
        Assert.False(files.DirectoryExists(FakeUpdateFileSystem.P(UpdateRoot, "staging", "0.4.1")));
    }

    [Fact]
    public void RejectsPackageWithoutTheLauncherExecutable()
    {
        var files = PrepareInstall();
        var package = ZipPackage("something-else");
        var cachePath = FakeUpdateFileSystem.P(UpdateRoot, "cache", "0.4.1", "package.zip");
        files.SeedBytes(cachePath, package);
        var installer = new UpdateInstaller(files, new FakeUpdateProcessLauncher(), "linux");
        var preparation = installer.PrepareApply(
            new SemanticVersion(0, 4, 0), new SemanticVersion(0, 4, 1),
            cachePath, MetadataFor(package), InstallRoot, UpdateRoot);
        Assert.False(preparation.Ok);
        Assert.Equal("extract-failed", preparation.ErrorCode);
    }

    [Fact]
    public void RejectsMissingInstallFolder()
    {
        var files = new FakeUpdateFileSystem();
        files.SeedBytes(FakeUpdateFileSystem.P(UpdateRoot, "cache", "0.4.1", "pkg.zip"), ZipPackage(LinuxExecutable));
        var installer = new UpdateInstaller(files, new FakeUpdateProcessLauncher(), "linux");
        var preparation = installer.PrepareApply(
            new SemanticVersion(0, 4, 0), new SemanticVersion(0, 4, 1),
            FakeUpdateFileSystem.P(UpdateRoot, "cache", "0.4.1", "pkg.zip"),
            MetadataFor(ZipPackage(LinuxExecutable)), InstallRoot, UpdateRoot);
        Assert.False(preparation.Ok);
        Assert.Equal("install-missing", preparation.ErrorCode);
    }

    [Fact]
    public void WindowsScriptUsesPowerShellAndPreservesTheOldVersion()
    {
        var plan = new UpdateApplyPlan
        {
            Action = UpdateInstaller.ActionApply,
            Version = "0.4.1",
            CurrentVersion = "0.4.0",
            InstallRoot = "C:\\3ds2apple",
            StagedRoot = "C:\\data\\launcher-updates\\staging\\0.4.1",
            BackupRoot = "C:\\data\\launcher-updates\\backup\\0.4.0",
            ExecutableName = "3ds2apple-launcher.exe",
            UpdateRoot = "C:\\data\\launcher-updates",
            ResultFile = "C:\\data\\launcher-updates\\apply-result.json",
            LogFile = "C:\\data\\launcher-updates\\apply.log",
            LauncherProcessId = 1234,
            Platform = "windows",
        };
        var script = UpdateInstaller.BuildWindowsScript(plan);
        Assert.Contains("Wait-Process -Id 1234", script, StringComparison.Ordinal);
        Assert.Contains("Move-Item -LiteralPath $install -Destination $backup", script, StringComparison.Ordinal);
        Assert.Contains("Start-Process -FilePath (Join-Path $install '3ds2apple-launcher.exe')", script, StringComparison.Ordinal);
        Assert.Contains(@"status"":""applied", script, StringComparison.Ordinal);
        Assert.Contains(@"status"":""failed", script, StringComparison.Ordinal);
        Assert.DoesNotContain("Stop-Process", script, StringComparison.Ordinal);
    }

    [Fact]
    public void PosixRollbackScriptRestoresTheBackup()
    {
        var plan = new UpdateApplyPlan
        {
            Action = UpdateInstaller.ActionRollback,
            Version = "0.4.0",
            CurrentVersion = "0.4.1",
            InstallRoot = "/data/app",
            BackupRoot = "/data/launcher-updates/backup/0.4.0",
            DiscardRoot = "/data/launcher-updates/backup/failed-0.4.1-1",
            ExecutableName = LinuxExecutable,
            UpdateRoot = "/data/launcher-updates",
            ResultFile = "/data/launcher-updates/apply-result.json",
            LogFile = "/data/launcher-updates/apply.log",
            LauncherProcessId = 777,
            Platform = "linux",
        };
        var script = UpdateInstaller.BuildPosixScript(plan);
        Assert.Contains("while kill -0 777", script, StringComparison.Ordinal);
        Assert.Contains("mv \"$INSTALL\" \"$DISCARD\"", script, StringComparison.Ordinal);
        Assert.Contains("mv \"$BACKUP\" \"$INSTALL\"", script, StringComparison.Ordinal);
        Assert.Contains("rolled_back", script, StringComparison.Ordinal);
        Assert.Contains("nohup ./'3ds2apple-launcher'", script, StringComparison.Ordinal);
    }

    [Fact]
    public void QuotesPathsWithSpacesAndQuotes()
    {
        var plan = new UpdateApplyPlan
        {
            Action = UpdateInstaller.ActionApply,
            Version = "0.4.1",
            InstallRoot = "/data/my app's folder",
            StagedRoot = "/data/staged 0.4.1",
            BackupRoot = "/data/backup/0.4.0",
            ExecutableName = LinuxExecutable,
            UpdateRoot = "/data/updates",
            ResultFile = "/data/updates/apply-result.json",
            LogFile = "/data/updates/apply.log",
            LauncherProcessId = 5,
            Platform = "linux",
        };
        var script = UpdateInstaller.BuildPosixScript(plan);
        Assert.Contains("'\\''", script, StringComparison.Ordinal);
        Assert.Contains("INSTALL='/data/my app'\\''s folder'", script, StringComparison.Ordinal);
    }

    [Fact]
    public void ListsOnlyVersionedBackups()
    {
        var files = PrepareInstall();
        files.SeedFile(FakeUpdateFileSystem.P(UpdateRoot, "backup", "0.4.0", LinuxExecutable), "old");
        files.SeedFile(FakeUpdateFileSystem.P(UpdateRoot, "backup", "not-a-version", LinuxExecutable), "junk");
        var installer = new UpdateInstaller(files, new FakeUpdateProcessLauncher(), "linux");
        var backups = installer.ListBackups(UpdateRoot, LinuxExecutable);
        Assert.Single(backups);
        Assert.Equal("0.4.0", backups[0].Version);
    }

    /// <summary>
    /// End-to-end proof on a real Linux host: the generated POSIX helper waits for the
    /// launcher PID, swaps the verified staged package in, keeps the old version for
    /// rollback, relaunches, and can restore the previous version afterwards.
    /// </summary>
    [Fact]
    public async Task PosixHelperAppliesAndRollsBackOnTheRealFileSystem()
    {
        if (!OperatingSystem.IsLinux())
        {
            return; // the helper script is POSIX; Windows execution is covered by the native self-test on the Windows VM
        }
        var root = Path.Combine(Path.GetTempPath(), "3ds2apple-update-e2e-" + Guid.NewGuid().ToString("N")[..8]);
        var install = Path.Combine(root, "app");
        var updates = Path.Combine(root, "launcher-updates");
        var relaunchMarker = Path.Combine(root, "relaunched.txt");
        try
        {
            Directory.CreateDirectory(install);
            foreach (var text in new[] { "LICENSE", "NOTICE", "THIRD_PARTY.md" })
            {
                File.WriteAllText(Path.Combine(install, text), "old-" + text);
            }
            File.WriteAllText(Path.Combine(install, LinuxExecutable), "#!/bin/sh\necho old-version\n");
            SetExecutable(Path.Combine(install, LinuxExecutable));

            var packagePath = Path.Combine(root, "package.tar.gz");
            WriteTarGz(packagePath, "3ds2apple-launcher-linux-x64", new Dictionary<string, (string Content, bool Executable)>
            {
                [LinuxExecutable] = ("#!/bin/sh\necho new-version > \"" + relaunchMarker + "\"\n", true),
                ["LICENSE"] = ("new-LICENSE", false),
                ["NOTICE"] = ("new-NOTICE", false),
                ["THIRD_PARTY.md"] = ("new-THIRD-PARTY", false),
            });
            var packageBytes = File.ReadAllBytes(packagePath);
            var metadata = new UpdatePackageMetadata
            {
                Version = "0.4.1",
                AssetName = "3ds2apple-0.4.1-linux-x86_64.tar.gz",
                Bytes = packageBytes.Length,
                Sha256 = Convert.ToHexStringLower(SHA256.HashData(packageBytes)),
                DigestVerified = true,
                DownloadedAt = DateTimeOffset.UtcNow,
            };

            // A fake "running launcher" process: the helper must wait for this PID.
            using var runningLauncher = Process.Start(new ProcessStartInfo("/bin/sh", new[] { "-c", "sleep 30" }) { UseShellExecute = false })!;
            var processes = new ProxyProcessLauncher { CurrentProcessId = runningLauncher.Id };
            var installer = new UpdateInstaller(PhysicalUpdateFileSystem.Instance, processes, "linux");
            var preparation = installer.PrepareApply(
                new SemanticVersion(0, 4, 0), new SemanticVersion(0, 4, 1),
                packagePath, metadata, install, updates, LinuxExecutable);
            Assert.True(preparation.Ok, preparation.Describe());
            Assert.True(installer.Launch(preparation));

            // While the fake launcher is still alive the install folder must be untouched.
            await Task.Delay(1500);
            Assert.Contains("echo old-version", File.ReadAllText(Path.Combine(install, LinuxExecutable)), StringComparison.Ordinal);
            Assert.False(File.Exists(relaunchMarker));

            runningLauncher.Kill(entireProcessTree: true);
            runningLauncher.WaitForExit();

            var applied = await WaitForResultAsync(installer, updates, TimeSpan.FromSeconds(30));
            Assert.NotNull(applied);
            Assert.Equal("applied", applied!.Status);
            Assert.True(applied.Ok);
            Assert.Contains("new-version", File.ReadAllText(Path.Combine(install, LinuxExecutable)), StringComparison.Ordinal);
            Assert.Equal("new-LICENSE", File.ReadAllText(Path.Combine(install, "LICENSE")));
            Assert.True(Directory.Exists(Path.Combine(updates, "backup", "0.4.0")));
            Assert.True(File.Exists(Path.Combine(updates, "backup", "0.4.0", LinuxExecutable)));
            for (var attempt = 0; attempt < 40 && !File.Exists(relaunchMarker); attempt++)
            {
                await Task.Delay(250);
            }
            Assert.True(File.Exists(relaunchMarker), "the helper must relaunch the new launcher");

            // Rollback: prepare from the kept backup, wait for the (fake) running process, restore.
            File.Delete(Path.Combine(updates, "apply-result.json"));
            using var runningNewLauncher = Process.Start(new ProcessStartInfo("/bin/sh", new[] { "-c", "sleep 30" }) { UseShellExecute = false })!;
            processes.CurrentProcessId = runningNewLauncher.Id;
            var rollback = installer.PrepareRollback(new SemanticVersion(0, 4, 1), install, updates, LinuxExecutable);
            Assert.True(rollback.Ok, rollback.Describe());
            Assert.True(installer.Launch(rollback));
            await Task.Delay(500);
            runningNewLauncher.Kill(entireProcessTree: true);
            runningNewLauncher.WaitForExit();
            var rolledBack = await WaitForResultAsync(installer, updates, TimeSpan.FromSeconds(30));
            Assert.NotNull(rolledBack);
            Assert.Equal("rolled_back", rolledBack!.Status);
            Assert.Contains("echo old-version", File.ReadAllText(Path.Combine(install, LinuxExecutable)), StringComparison.Ordinal);
            Assert.Equal("old-LICENSE", File.ReadAllText(Path.Combine(install, "LICENSE")));
            Assert.False(Directory.Exists(Path.Combine(updates, "backup", "0.4.0")));
        }
        finally
        {
            try
            {
                if (Directory.Exists(root))
                {
                    Directory.Delete(root, recursive: true);
                }
            }
            catch (IOException)
            {
                // best effort temp cleanup
            }
        }
    }

    private static async Task<UpdateApplyResult?> WaitForResultAsync(UpdateInstaller installer, string updates, TimeSpan timeout)
    {
        var deadline = DateTime.UtcNow + timeout;
        while (DateTime.UtcNow < deadline)
        {
            var result = installer.ReadApplyResult(updates);
            if (result is not null)
            {
                return result;
            }
            await Task.Delay(250);
        }
        return null;
    }

    private static void SetExecutable(string path)
    {
        var mode = File.GetUnixFileMode(path);
        File.SetUnixFileMode(path, mode | UnixFileMode.UserExecute | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute);
    }

    private static void WriteTarGz(string path, string topFolder, Dictionary<string, (string Content, bool Executable)> entries)
    {
        using var file = File.Create(path);
        using var gzip = new GZipStream(file, CompressionLevel.Fastest);
        using var writer = new TarWriter(gzip, TarEntryFormat.Pax);
        foreach (var (name, entry) in entries)
        {
            var bytes = Encoding.UTF8.GetBytes(entry.Content);
            var item = new PaxTarEntry(TarEntryType.RegularFile, topFolder + "/" + name)
            {
                DataStream = new MemoryStream(bytes),
                Mode = entry.Executable ? (UnixFileMode)0b111_101_101 : (UnixFileMode)0b110_100_100,
            };
            writer.WriteEntry(item);
        }
    }

    /// <summary>Uses the real /bin/sh for the helper but fakes the launcher PID that it waits for.</summary>
    private sealed class ProxyProcessLauncher : IUpdateProcessLauncher
    {
        public int CurrentProcessId { get; set; }

        public string PosixShellPath => "/bin/sh";

        public string PowerShellPath => "powershell.exe";

        public bool StartDetached(string fileName, IReadOnlyList<string> arguments, string? workingDirectory = null)
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = fileName,
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = workingDirectory ?? Path.GetTempPath(),
            };
            foreach (var argument in arguments)
            {
                startInfo.ArgumentList.Add(argument);
            }
            using var process = Process.Start(startInfo);
            return process is not null;
        }
    }
}
