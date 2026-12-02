using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>
/// Headless update commands shared by the launcher executable and QA:
///
///   3ds2apple-launcher --check-updates [--channel stable|prerelease] [--json]
///   3ds2apple-launcher --download-update [--json]
///   3ds2apple-launcher --apply-update [--restart] [--install-root DIR]
///   3ds2apple-launcher --rollback-update [--restart] [--install-root DIR]
///   3ds2apple-launcher --update-status [--json]
///
/// Optional: --api-url URL (QA fixture server), --data-root DIR (sandbox).
/// Exit codes: 0 = success/up to date/update available, 1 = check or install failure,
/// 2 = invalid command line. Nothing here blocks the GUI: these commands only run when
/// the matching flag is present.
/// </summary>
public static class UpdateCli
{
    public const int Ok = 0;
    public const int Failed = 1;
    public const int Usage = 2;

    private static readonly string[] Commands =
    {
        "--check-updates", "--download-update", "--apply-update", "--rollback-update", "--update-status",
        "--skip-version", "--clear-skip",
    };

    public static bool IsUpdateCommand(IReadOnlyList<string> args) => args.Any(argument => Commands.Contains(argument));

    public static int Run(string[] args, TextWriter output, TextWriter error)
    {
        try
        {
            var parsed = Parse(args);
            if (parsed is null)
            {
                error.WriteLine("usage: --check-updates | --download-update | --apply-update [--restart] | --rollback-update [--restart] | --update-status");
                error.WriteLine("       [--channel stable|prerelease] [--json] [--api-url URL] [--data-root DIR] [--install-root DIR]");
                return Usage;
            }
            var coordinator = UpdateCoordinator.CreateDefault(
                platform: null,
                dataRoot: parsed.DataRoot,
                installRoot: parsed.InstallRoot,
                releasesApiUrl: parsed.ApiUrl);
            if (parsed.Channel is { } channel)
            {
                coordinator.SetChannel(channel);
            }
            return parsed.Command switch
            {
                "--check-updates" => Check(coordinator, parsed, output, error),
                "--download-update" => Download(coordinator, parsed, output, error),
                "--apply-update" => Apply(coordinator, parsed, output, error),
                "--rollback-update" => Rollback(coordinator, parsed, output, error),
                "--skip-version" => Skip(coordinator, parsed, output, error),
                "--clear-skip" => ClearSkip(coordinator, parsed, output, error),
                _ => Status(coordinator, parsed, output, error),
            };
        }
        catch (Exception exception)
        {
            error.WriteLine("update command failed: " + exception.Message);
            return Failed;
        }
    }

    private static int Check(UpdateCoordinator coordinator, ParsedCommand parsed, TextWriter output, TextWriter error)
    {
        var result = coordinator.CheckAsync(manual: true).GetAwaiter().GetResult();
        if (parsed.Json)
        {
            WriteJson(output, new
            {
                schema = "launcher-update/1",
                command = "check",
                current = coordinator.CurrentVersion.ToString(),
                channel = UpdateChannels.Describe(result.Channel),
                status = StatusKey(result.Status),
                latest = result.LatestVersion?.ToString(),
                asset = result.Asset is null ? null : new
                {
                    name = result.Asset.Name,
                    size = result.Asset.Size,
                    sha256 = result.Asset.DigestSha256,
                    url = result.Asset.DownloadUrl?.ToString(),
                },
                skipped = result.Skipped,
                failure = result.Failure.ToString(),
                error = result.Error,
                checkedAt = result.CheckedAt,
            });
        }
        else
        {
            output.WriteLine("3ds2apple launcher " + coordinator.CurrentVersion + " · channel " + UpdateChannels.Describe(result.Channel));
            output.WriteLine("status: " + result.Describe());
            if (result.Asset is { } asset)
            {
                output.WriteLine("asset: " + asset.Name + " (" + asset.Size + " bytes, digest " + (asset.DigestSha256 is null ? "not published by the API" : "sha256:" + asset.DigestSha256) + ")");
            }
        }
        if (result.Status == UpdateCheckStatus.Unavailable)
        {
            error.WriteLine("check unavailable: " + (result.Error ?? result.Failure.ToString()));
            return Failed;
        }
        return Ok;
    }

    private static int Download(UpdateCoordinator coordinator, ParsedCommand parsed, TextWriter output, TextWriter error)
    {
        var check = coordinator.CheckAsync(manual: true).GetAwaiter().GetResult();
        if (!check.IsUpdateAvailable)
        {
            if (parsed.Json)
            {
                WriteJson(output, new { schema = "launcher-update/1", command = "download", status = StatusKey(check.Status), check = check.Describe() });
            }
            else
            {
                output.WriteLine("nothing to download: " + check.Describe());
            }
            return check.Status == UpdateCheckStatus.Unavailable ? Failed : Ok;
        }
        var progress = parsed.Json ? null : new Progress<double>(percent => output.WriteLine("downloading: " + (int)percent + "%"));
        var download = coordinator.DownloadAsync(progress).GetAwaiter().GetResult();
        if (parsed.Json)
        {
            WriteJson(output, new
            {
                schema = "launcher-update/1",
                command = "download",
                status = download.Ok ? "verified" : "failed",
                version = check.LatestVersion?.ToString(),
                packagePath = download.PackagePath,
                bytes = download.Metadata?.Bytes,
                sha256 = download.Metadata?.Sha256,
                digestVerified = download.Metadata?.DigestVerified,
                failure = download.Failure.ToString(),
                error = download.Error,
            });
        }
        else if (download.Ok)
        {
            output.WriteLine("verified package: " + download.PackagePath);
            output.WriteLine("sha256: " + download.Metadata!.Sha256 + " (" + download.Metadata.Bytes + " bytes"
                             + (download.Metadata.DigestVerified ? ", matches the release API digest" : ", computed locally (no API digest)") + ")");
            output.WriteLine("next: restart the launcher and press Install, or run --apply-update --restart");
        }
        else
        {
            error.WriteLine("download failed: " + (download.Error ?? download.Failure.ToString()));
        }
        return download.Ok ? Ok : Failed;
    }

    private static int Apply(UpdateCoordinator coordinator, ParsedCommand parsed, TextWriter output, TextWriter error)
    {
        var preparation = coordinator.PrepareApply();
        if (!preparation.Ok)
        {
            if (parsed.Json)
            {
                WriteJson(output, new { schema = "launcher-update/1", command = "apply", status = "failed", errorCode = preparation.ErrorCode, error = preparation.Error });
            }
            else
            {
                error.WriteLine("cannot prepare the update: " + (preparation.Error ?? preparation.ErrorCode));
            }
            return Failed;
        }
        var launched = parsed.Restart && coordinator.Launch(preparation);
        if (parsed.Json)
        {
            WriteJson(output, new
            {
                schema = "launcher-update/1",
                command = "apply",
                status = launched ? "restarting" : "prepared",
                version = preparation.Plan!.Version,
                installRoot = preparation.Plan.InstallRoot,
                backup = preparation.Plan.BackupRoot,
                script = preparation.ScriptPath,
                restart = parsed.Restart,
            });
        }
        else
        {
            output.WriteLine("update " + preparation.Plan!.Version + " verified and staged (" + preparation.Plan.InstallRoot + ")");
            output.WriteLine("previous version will be kept at " + preparation.Plan.BackupRoot);
            output.WriteLine(launched
                ? "the helper is waiting for this process to exit; the launcher will restart automatically"
                : "restart the launcher and press Install to finish, or re-run with --apply-update --restart");
        }
        return Ok;
    }

    private static int Rollback(UpdateCoordinator coordinator, ParsedCommand parsed, TextWriter output, TextWriter error)
    {
        var preparation = coordinator.PrepareRollback();
        if (!preparation.Ok)
        {
            if (parsed.Json)
            {
                WriteJson(output, new { schema = "launcher-update/1", command = "rollback", status = "failed", errorCode = preparation.ErrorCode, error = preparation.Error });
            }
            else
            {
                error.WriteLine("cannot prepare the rollback: " + (preparation.Error ?? preparation.ErrorCode));
            }
            return Failed;
        }
        var launched = parsed.Restart && coordinator.Launch(preparation);
        if (parsed.Json)
        {
            WriteJson(output, new
            {
                schema = "launcher-update/1",
                command = "rollback",
                status = launched ? "restarting" : "prepared",
                restoreVersion = preparation.Plan!.Version,
                installRoot = preparation.Plan.InstallRoot,
                backup = preparation.Plan.BackupRoot,
                script = preparation.ScriptPath,
                restart = parsed.Restart,
            });
        }
        else
        {
            output.WriteLine("rollback to " + preparation.Plan!.Version + " prepared (" + preparation.Plan.BackupRoot + ")");
            output.WriteLine(launched
                ? "the helper is waiting for this process to exit; the previous version will be restored"
                : "restart the launcher and press Roll back to finish");
        }
        return Ok;
    }

    private static int Skip(UpdateCoordinator coordinator, ParsedCommand parsed, TextWriter output, TextWriter error)
    {
        if (!SemanticVersion.TryParse(parsed.SkipVersion, out var version) || version is null)
        {
            error.WriteLine("--skip-version needs a version such as 0.4.1");
            return Usage;
        }
        coordinator.SkipVersion(version);
        if (parsed.Json)
        {
            WriteJson(output, new { schema = "launcher-update/1", command = "skip", status = "skipped", version = version.ToString() });
        }
        else
        {
            output.WriteLine("skipped version " + version + "; automatic update prompts stay quiet until it is unskipped");
        }
        return Ok;
    }

    private static int ClearSkip(UpdateCoordinator coordinator, ParsedCommand parsed, TextWriter output, TextWriter error)
    {
        _ = error;
        coordinator.Unskip();
        if (parsed.Json)
        {
            WriteJson(output, new { schema = "launcher-update/1", command = "skip", status = "cleared" });
        }
        else
        {
            output.WriteLine("skipped version cleared");
        }
        return Ok;
    }

    private static int Status(UpdateCoordinator coordinator, ParsedCommand parsed, TextWriter output, TextWriter error)
    {
        _ = error;
        // Consume the helper result before reading the pending plan: a consumed result also
        // clears the finished plan, so the status never reports an already-applied action.
        var consumedResult = coordinator.ConsumeApplyResult() is { } helperResult
            ? new { action = helperResult.Action, status = helperResult.Status, version = helperResult.Version }
            : null;
        var pendingPlan = coordinator.PendingPlan is { } plan
            ? new { action = plan.Action, version = plan.Version, installRoot = plan.InstallRoot }
            : null;
        var document = new
        {
            schema = "launcher-update/1",
            command = "status",
            current = coordinator.CurrentVersion.ToString(),
            channel = UpdateChannels.Describe(coordinator.Channel),
            updateRoot = coordinator.UpdateRoot,
            installRoot = coordinator.InstallRoot,
            backups = coordinator.Backups.Select(backup => new { version = backup.Version, directory = backup.Directory, executable = backup.HasExecutable }).ToList(),
            pendingPlan = pendingPlan,
            applyResult = consumedResult,
        };
        if (parsed.Json)
        {
            WriteJson(output, document);
        }
        else
        {
            output.WriteLine("launcher " + document.current + " · channel " + document.channel);
            output.WriteLine("update root: " + coordinator.UpdateRoot);
            output.WriteLine("install root: " + coordinator.InstallRoot);
            output.WriteLine("backups: " + (document.backups.Count == 0 ? "none" : string.Join(", ", document.backups.Select(backup => backup.version))));
            output.WriteLine("pending plan: " + (document.pendingPlan is null ? "none" : document.pendingPlan.action + " " + document.pendingPlan.version));
            if (document.applyResult is { } applyResult)
            {
                output.WriteLine("last apply result: " + applyResult.status + " " + applyResult.version);
            }
        }
        return Ok;
    }

    private static void WriteJson(TextWriter output, object document) =>
        output.WriteLine(JsonSerializer.Serialize(document, Json.WriteOptions));

    private static string StatusKey(UpdateCheckStatus status) => status switch
    {
        UpdateCheckStatus.UpToDate => "up_to_date",
        UpdateCheckStatus.UpdateAvailable => "available",
        UpdateCheckStatus.NotDue => "not_due",
        _ => "unavailable",
    };

    private static ParsedCommand? Parse(string[] args)
    {
        string? command = args.FirstOrDefault(argument => Commands.Contains(argument));
        if (command is null)
        {
            return null;
        }
        var parsed = new ParsedCommand(command);
        for (var index = 0; index < args.Length; index++)
        {
            switch (args[index])
            {
                case "--json":
                    parsed.Json = true;
                    break;
                case "--restart":
                    parsed.Restart = true;
                    break;
                case "--channel" when index + 1 < args.Length:
                    parsed.Channel = UpdateChannels.Parse(args[++index]);
                    break;
                case "--api-url" when index + 1 < args.Length:
                    parsed.ApiUrl = args[++index];
                    break;
                case "--data-root" when index + 1 < args.Length:
                    parsed.DataRoot = args[++index];
                    break;
                case "--install-root" when index + 1 < args.Length:
                    parsed.InstallRoot = args[++index];
                    break;
                case "--skip-version" when index + 1 < args.Length:
                    parsed.SkipVersion = args[++index];
                    break;
            }
        }
        return parsed;
    }

    private sealed class ParsedCommand(string command)
    {
        public string Command { get; } = command;

        public bool Json { get; set; }

        public bool Restart { get; set; }

        public UpdateChannel? Channel { get; set; }

        public string? ApiUrl { get; set; }

        public string? DataRoot { get; set; }

        public string? InstallRoot { get; set; }

        public string? SkipVersion { get; set; }
    }
}
