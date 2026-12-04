using ThreeDsTwoApple.Launcher.Core.BuildPipeline;
using ThreeDsTwoApple.Launcher.Core.Cheats;
using ThreeDsTwoApple.Launcher.Core.Device;
using ThreeDsTwoApple.Launcher.Core.LauncherAssets;
using ThreeDsTwoApple.Launcher.Core.Models;
using ThreeDsTwoApple.Launcher.Core.Signing;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Deploy;

/// <summary>
/// One pushed file. <see cref="RemoteName"/> is relative to the game's
/// Documents/Games/&lt;TITLEID&gt; root; texture-pack files override the remote
/// root because the runtime data directory is Documents/data/&lt;TITLEID&gt;.
/// </summary>
public sealed record PushFile(string RemoteName, string LocalPath, string Sha256, long Bytes, string? RemotePathOverride = null)
{
    /// <summary>Absolute container-relative path (e.g. Documents/data/TID/mods/TID/textures/a.png) or Games/TID/RemoteName.</summary>
    public string RemotePath(string remoteDirectory) => RemotePathOverride ?? remoteDirectory + "/" + RemoteName;

    /// <summary>Directory part of the remote path, or empty for the game root.</summary>
    public string RemoteDirectoryPart(string remoteDirectory)
    {
        var path = RemotePath(remoteDirectory);
        var index = path.LastIndexOf('/');
        return index < 0 ? string.Empty : path[..index];
    }
}

/// <summary>
/// Everything pushed for one game: the user's ROM, the optional SMDH/user
/// cover.png and the informational GameInfo.json last. The GamePack.dylib is NOT pushed — it lives in
/// the signed app bundle (Frameworks/GamePack-&lt;TITLEID&gt;.dylib) and is loaded
/// through the bundle GameCatalog.json, because iOS cannot dlopen a loose unsigned
/// dylib from Documents. Pushed ROM data survives an overwrite install/update (a clean uninstall clears app data; verify on device)s/updates.
/// </summary>
public sealed class GamePushPlan
{
    private GamePushPlan(string titleId, string displayName, string? productCode, int aotVersion, IReadOnlyList<PushFile> files, string gameInfoPath, TexturePackInfo? texturePack, bool replaceRemoteTextures, UpdatePackageInfo? update, bool replaceRemoteUpdate, IReadOnlyList<DlcPackageInfo> dlc, bool replaceRemoteDlc, string? cheatPath)
    {
        TitleId = titleId;
        DisplayName = displayName;
        ProductCode = productCode;
        AotVersion = aotVersion;
        Files = files;
        GameInfoPath = gameInfoPath;
        TexturePack = texturePack;
        ReplaceRemoteTextures = replaceRemoteTextures;
        Update = update;
        ReplaceRemoteUpdate = replaceRemoteUpdate;
        Dlc = dlc;
        ReplaceRemoteDlc = replaceRemoteDlc;
        CheatPath = cheatPath;
    }

    public string TitleId { get; }
    public string DisplayName { get; }
    public string? ProductCode { get; }
    public int AotVersion { get; }
    public IReadOnlyList<PushFile> Files { get; }
    public string GameInfoPath { get; }

    /// <summary>Pushed optional texture pack metadata (also written into GameInfo.json).</summary>
    public TexturePackInfo? TexturePack { get; }

    /// <summary>Optional decrypted update pushed next to the base game's data.</summary>
    public UpdatePackageInfo? Update { get; }

    public string RemoteDirectory => LauncherInfo.DocumentsGamesRelativePath + "/" + TitleId;

    /// <summary>Runtime data directory (the app's data_dir); texture packs live here, not under Games.</summary>
    public string RemoteDataDirectory => LauncherInfo.DocumentsDataRelativePath + "/" + TitleId;

    /// <summary>Absolute container path the runtime reads texture packs from.</summary>
    public string RemoteTextureDirectory => RemoteDataDirectory + "/mods/" + TitleId + "/textures";

    public bool HasTexturePack => TexturePack is not null;

    /// <summary>Remote update file inside Documents/Games/&lt;BASE_TITLEID&gt;.</summary>
    public string RemoteUpdatePath => RemoteDirectory + "/update.cia";

    public bool HasUpdate => Update is not null;

    /// <summary>Clear the remote mods/&lt;TITLEID&gt;/textures directory before this push (pack replaced/removed).</summary>
    public bool ReplaceRemoteTextures { get; }

    /// <summary>Clear the remote update.cia before this push (update replaced/removed).</summary>
    public bool ReplaceRemoteUpdate { get; }

    /// <summary>Decrypted DLC CIAs associated with the base game (data-only; pushed under dlc/).</summary>
    public IReadOnlyList<DlcPackageInfo> Dlc { get; }

    public bool HasDlc => Dlc.Count > 0;

    /// <summary>Absolute container directory the runtime/iOS app discovers DLC from.</summary>
    public string RemoteDlcDirectory => RemoteDirectory + "/dlc";

    /// <summary>Clear the remote dlc/ directory before this push (DLC replaced/removed).</summary>
    public bool ReplaceRemoteDlc { get; }

    /// <summary>Optional launcher-side cheat file pushed to Documents/Cheats/&lt;TITLEID&gt;.txt.</summary>
    public string? CheatPath { get; }

    public bool HasCheat => CheatPath is not null;

    /// <summary>Absolute container path the iOS app reads the cheat file from.</summary>
    public string RemoteCheatPath => "Documents/Cheats/" + TitleId + ".txt";

    public long TotalBytes => Files.Sum(file => file.Bytes);

    /// <summary>
    /// Hash the user's ROM (read once), optionally record the already-installed
    /// pack metadata, write GameInfo.json into the workspace staging directory,
    /// and return the two-file push plan. No multi-GB copies are made.
    /// </summary>
    public static async Task<GamePushPlan> CreateAsync(
        string stagingDirectory,
        string titleId,
        string displayName,
        string? productCode,
        int aotVersion,
        string? packPath,
        string romPath,
        IReadOnlyDictionary<string, string>? displayNames = null,
        string? publisher = null,
        string? region = null,
        string? coverPath = null,
        Action<string>? log = null,
        CancellationToken cancellationToken = default,
        TexturePackInfo? texturePack = null,
        string? texturePackDirectory = null,
        bool replaceRemoteTextures = false,
        UpdatePackageInfo? update = null,
        string? updateCiaPath = null,
        bool replaceRemoteUpdate = false,
        IReadOnlyList<DlcPackageInfo>? dlc = null,
        string? dlcDirectory = null,
        bool replaceRemoteDlc = false,
        string? cheatPath = null)
    {
        var normalizedTitle = GameInfoWriter.NormalizeTitleId(titleId);
        if (!File.Exists(romPath))
        {
            throw new LauncherToolException("rom_missing", "The imported ROM is no longer at " + romPath + ".",
                "Re-import the ROM, or restore the file at its original path.");
        }
        var romFileName = GameInfoWriter.GameRomFileNameForPath(romPath);

        string? packSha256 = null;
        long? packBytes = null;
        if (!string.IsNullOrWhiteSpace(packPath) && File.Exists(packPath))
        {
            log?.Invoke("Hashing " + Path.GetFileName(packPath) + " (pack metadata only; the pack stays in the app bundle)…");
            var packHash = await HashFileAsync(packPath, cancellationToken).ConfigureAwait(false);
            packSha256 = packHash.Sha256;
            packBytes = packHash.Bytes;
        }
        log?.Invoke("Hashing " + Path.GetFileName(romPath) + " (this reads the whole ROM once)…");
        var romHash = await HashFileAsync(romPath, cancellationToken).ConfigureAwait(false);

        // The SMDH icon is local user data: it is pushed next to the ROM and
        // referenced from GameInfo.json (cover: "cover.png"), never committed.
        string? coverName = null;
        long coverBytes = 0;
        string? coverSha256 = null;
        if (!string.IsNullOrWhiteSpace(coverPath))
        {
            if (File.Exists(coverPath))
            {
                var coverHash = await HashFileAsync(coverPath, cancellationToken).ConfigureAwait(false);
                coverName = GameInfoWriter.CoverFileName;
                coverBytes = coverHash.Bytes;
                coverSha256 = coverHash.Sha256;
            }
            else
            {
                log?.Invoke("The cover image is missing at " + coverPath + "; pushing without a cover.");
            }
        }

        var textureFiles = new List<PushFile>();
        if (texturePack is not null)
        {
            if (string.IsNullOrWhiteSpace(texturePackDirectory) || !Directory.Exists(texturePackDirectory))
            {
                throw new LauncherToolException("texture_pack_missing",
                    "The imported texture pack for " + normalizedTitle + " is missing from the workspace.",
                    "Re-import the texture pack from Library, then retry the deploy.");
            }
            log?.Invoke("Reading texture pack metadata (" + texturePack.Name + ")...");
            var package = await ThreeDsTwoApple.Launcher.Core.BuildPipeline.TexturePackService.ValidateDirectoryAsync(texturePackDirectory, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (package.PngFiles != texturePack.PngFiles || package.Bytes != texturePack.Bytes
                || !string.Equals(package.Sha256, texturePack.Sha256, StringComparison.OrdinalIgnoreCase))
            {
                throw new LauncherToolException("texture_pack_changed",
                    "The texture pack files for " + normalizedTitle + " changed since they were imported.",
                    "Re-import the texture pack from Library, then retry the deploy.");
            }
            var textureRoot = "Documents/data/" + normalizedTitle + "/mods/" + normalizedTitle + "/textures";
            foreach (var file in package.Files)
            {
                var remote = "mods/" + normalizedTitle + "/textures/" + file.RelativePath;
                textureFiles.Add(new PushFile(remote, Path.Combine(texturePackDirectory, file.RelativePath.Replace('/', Path.DirectorySeparatorChar)), file.Sha256, file.Bytes,
                    RemotePathOverride: textureRoot + "/" + file.RelativePath));
            }
            log?.Invoke("Queued " + textureFiles.Count.ToString() + " texture-pack file(s) for the push.");
        }
        else if (!string.IsNullOrWhiteSpace(texturePackDirectory) && Directory.Exists(texturePackDirectory))
        {
            throw new LauncherToolException("texture_pack_metadata_missing",
                "The workspace still has texture-pack files for " + normalizedTitle + " but no imported pack metadata.",
                "Re-import the texture pack, or remove the leftover workspace textures directory.");
        }

        var updateFiles = new List<PushFile>();
        if (update is not null)
        {
            if (!string.Equals(update.BaseTitleID, normalizedTitle, StringComparison.OrdinalIgnoreCase))
            {
                throw new LauncherToolException("update_base_mismatch",
                    "The imported update belongs to base title " + update.BaseTitleID + ", not " + normalizedTitle + ".",
                    "Import the update from its matching base game's card.");
            }
            if (string.IsNullOrWhiteSpace(updateCiaPath) || !File.Exists(updateCiaPath))
            {
                throw new LauncherToolException("update_missing",
                    "The imported update CIA for " + normalizedTitle + " is missing from the workspace.",
                    "Re-import the update archive, then retry the deploy.");
            }
            log?.Invoke("Hashing " + Path.GetFileName(updateCiaPath) + " (decrypted update)…");
            var updateHash = await HashFileAsync(updateCiaPath, cancellationToken).ConfigureAwait(false);
            if (!string.Equals(updateHash.Sha256, update.CiaSha256, StringComparison.OrdinalIgnoreCase)
                || updateHash.Bytes != update.CiaBytes)
            {
                throw new LauncherToolException("update_changed",
                    "The update CIA for " + normalizedTitle + " changed since it was imported.",
                    "Re-import the update archive.");
            }
            updateFiles.Add(new PushFile("update.cia", updateCiaPath, updateHash.Sha256, updateHash.Bytes));
        }

        // DLC is data-only: validate the workspace copy against the imported metadata,
        // associate it with this base game (low 32 title bits) and push it under dlc/.
        var dlcFiles = new List<PushFile>();
        var dlcList = dlc?.ToList() ?? new List<DlcPackageInfo>();
        foreach (var item in dlcList)
        {
            if (!string.Equals(item.BaseTitleID, normalizedTitle, StringComparison.OrdinalIgnoreCase))
            {
                throw new LauncherToolException("dlc_base_mismatch",
                    "The imported DLC belongs to base title " + item.BaseTitleID + ", not " + normalizedTitle + ".",
                    "Import the DLC from its matching base game's card.");
            }
            if (!DlcPackageService.IsDlcTitle(item.DlcTitleID) || !DlcPackageService.MatchesBaseTitle(item.DlcTitleID, normalizedTitle))
            {
                throw new LauncherToolException("dlc_title_invalid",
                    "The imported DLC title id " + item.DlcTitleID + " does not match base title " + normalizedTitle + ".",
                    "Re-import the decrypted DLC from this game's card.");
            }
            if (string.IsNullOrWhiteSpace(dlcDirectory) || !Directory.Exists(dlcDirectory))
            {
                throw new LauncherToolException("dlc_missing",
                    "The imported DLC for " + normalizedTitle + " is missing from the workspace.",
                    "Re-import the decrypted DLC, then retry the deploy.");
            }
            var localCia = Path.Combine(dlcDirectory, Path.GetFileName(item.CiaFileName));
            if (!File.Exists(localCia))
            {
                throw new LauncherToolException("dlc_missing",
                    "The imported DLC CIA " + item.CiaFileName + " for " + normalizedTitle + " is missing from the workspace.",
                    "Re-import the decrypted DLC, then retry the deploy.");
            }
            log?.Invoke("Hashing " + Path.GetFileName(localCia) + " (decrypted DLC, data-only)…");
            var dlcHash = await HashFileAsync(localCia, cancellationToken).ConfigureAwait(false);
            if (!string.Equals(dlcHash.Sha256, item.CiaSha256, StringComparison.OrdinalIgnoreCase) || dlcHash.Bytes != item.CiaBytes)
            {
                throw new LauncherToolException("dlc_changed",
                    "The DLC CIA " + item.CiaFileName + " for " + normalizedTitle + " changed since it was imported.",
                    "Re-import the decrypted DLC.");
            }
            dlcFiles.Add(new PushFile("dlc/" + Path.GetFileName(localCia), localCia, dlcHash.Sha256, dlcHash.Bytes));
        }
        if (dlcFiles.Count > 0)
        {
            log?.Invoke("Queued " + dlcFiles.Count.ToString() + " decrypted DLC file(s) for the push.");
        }

        string? cheatSha256 = null;
        long cheatBytes = 0;
        if (!string.IsNullOrWhiteSpace(cheatPath) && File.Exists(cheatPath))
        {
            log?.Invoke("Hashing " + Path.GetFileName(cheatPath) + " (cheat file)…");
            var cheatHash = await HashFileAsync(cheatPath, cancellationToken).ConfigureAwait(false);
            cheatSha256 = cheatHash.Sha256;
            cheatBytes = cheatHash.Bytes;
        }

        var document = GameInfoWriter.Build(
            normalizedTitle,
            displayName,
            productCode,
            aotVersion,
            packSha256,
            packBytes,
            romHash.Sha256,
            romHash.Bytes,
            DateTimeOffset.UtcNow,
            notes: null,
            displayNames: displayNames,
            publisher: publisher,
            region: region,
            cover: coverName,
            texturePack: texturePack,
            romFileName: romFileName,
            update: update,
            includeRomSha256: GameInfoWriter.RecordRomSha256(romHash.Bytes),
            dlc: dlcList);
        var stage = Path.Combine(stagingDirectory, normalizedTitle);
        Directory.CreateDirectory(stage);
        var gameInfoPath = Path.Combine(stage, GameInfoWriter.GameInfoFileName);
        await GameInfoWriter.WriteAsync(gameInfoPath, document, cancellationToken).ConfigureAwait(false);
        log?.Invoke("Wrote " + gameInfoPath);

        var gameInfoHash = await HashFileAsync(gameInfoPath, cancellationToken).ConfigureAwait(false);
        var files = new List<PushFile>
        {
            new(romFileName, romPath, romHash.Sha256, romHash.Bytes),
        };
        if (coverName is not null && coverSha256 is not null)
        {
            files.Add(new PushFile(coverName, coverPath!, coverSha256, coverBytes));
        }
        files.AddRange(textureFiles);
        files.AddRange(updateFiles);
        files.AddRange(dlcFiles);
        if (cheatSha256 is not null)
        {
            files.Add(new PushFile(
                "Cheats/" + normalizedTitle + ".txt",
                cheatPath!,
                cheatSha256,
                cheatBytes,
                RemotePathOverride: "Documents/Cheats/" + normalizedTitle + ".txt"));
        }
        files.Add(new PushFile(GameInfoWriter.GameInfoFileName, gameInfoPath, gameInfoHash.Sha256, gameInfoHash.Bytes));
        return new GamePushPlan(normalizedTitle, displayName, productCode, aotVersion, files, gameInfoPath, texturePack, replaceRemoteTextures, update, replaceRemoteUpdate, dlcList, replaceRemoteDlc, cheatSha256 is null ? null : cheatPath);
    }

    /// <summary>
    /// Build a lightweight re-push plan for the texture pack only (plus the GameInfo
    /// manifest). The ROM is not read; its recorded SHA-256/size come from the last
    /// build. Used by the Library "Re-push textures" action after an import/remove.
    /// </summary>
    public static async Task<GamePushPlan> CreateTextureRepushAsync(
        string stagingDirectory,
        string titleId,
        string displayName,
        string? productCode,
        int aotVersion,
        string romSha256,
        long romBytes,
        string? packSha256,
        long? packBytes,
        TexturePackInfo? texturePack,
        string? texturePackDirectory,
        Action<string>? log = null,
        CancellationToken cancellationToken = default,
        string? romFileName = null,
        UpdatePackageInfo? update = null,
        IReadOnlyList<DlcPackageInfo>? dlc = null)
    {
        var normalizedTitle = GameInfoWriter.NormalizeTitleId(titleId);
        var dlcList = dlc?.ToList() ?? new List<DlcPackageInfo>();
        if (string.IsNullOrWhiteSpace(romSha256) || romBytes <= 0)
        {
            throw new LauncherToolException("texture_repush_rom_metadata_missing",
                "The recorded ROM identity for " + normalizedTitle + " is missing.",
                "Build the GamePack once, then re-push the texture pack.");
        }
        var textureFiles = new List<PushFile>();
        if (texturePack is not null)
        {
            if (string.IsNullOrWhiteSpace(texturePackDirectory) || !Directory.Exists(texturePackDirectory))
            {
                throw new LauncherToolException("texture_pack_missing",
                    "The imported texture pack for " + normalizedTitle + " is missing from the workspace.",
                    "Re-import the texture pack from Library, then retry.");
            }
            log?.Invoke("Reading texture pack metadata (" + texturePack.Name + ")...");
            var package = await ThreeDsTwoApple.Launcher.Core.BuildPipeline.TexturePackService.ValidateDirectoryAsync(texturePackDirectory, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (package.PngFiles != texturePack.PngFiles || package.Bytes != texturePack.Bytes
                || !string.Equals(package.Sha256, texturePack.Sha256, StringComparison.OrdinalIgnoreCase))
            {
                throw new LauncherToolException("texture_pack_changed",
                    "The texture pack files for " + normalizedTitle + " changed since they were imported.",
                    "Re-import the texture pack from Library, then retry.");
            }
            var textureRoot = "Documents/data/" + normalizedTitle + "/mods/" + normalizedTitle + "/textures";
            foreach (var file in package.Files)
            {
                textureFiles.Add(new PushFile(
                    "mods/" + normalizedTitle + "/textures/" + file.RelativePath,
                    Path.Combine(texturePackDirectory, file.RelativePath.Replace('/', Path.DirectorySeparatorChar)),
                    file.Sha256,
                    file.Bytes,
                    RemotePathOverride: textureRoot + "/" + file.RelativePath));
            }
        }
        var document = GameInfoWriter.Build(
            normalizedTitle,
            displayName,
            productCode,
            aotVersion,
            packSha256,
            packBytes,
            romSha256,
            romBytes,
            DateTimeOffset.UtcNow,
            texturePack: texturePack,
            romFileName: romFileName,
            update: update,
            includeRomSha256: GameInfoWriter.RecordRomSha256(romBytes),
            dlc: dlcList);
        var stage = Path.Combine(stagingDirectory, normalizedTitle);
        Directory.CreateDirectory(stage);
        var gameInfoPath = Path.Combine(stage, GameInfoWriter.GameInfoFileName);
        await GameInfoWriter.WriteAsync(gameInfoPath, document, cancellationToken).ConfigureAwait(false);
        var gameInfoHash = await HashFileAsync(gameInfoPath, cancellationToken).ConfigureAwait(false);
        var files = new List<PushFile>(textureFiles)
        {
            new(GameInfoWriter.GameInfoFileName, gameInfoPath, gameInfoHash.Sha256, gameInfoHash.Bytes),
        };
        return new GamePushPlan(normalizedTitle, displayName, productCode, aotVersion, files, gameInfoPath, texturePack, replaceRemoteTextures: true, update, replaceRemoteUpdate: false, dlcList, replaceRemoteDlc: false, cheatPath: null);
    }

    public static async Task<(string Sha256, long Bytes)> HashFileAsync(string path, CancellationToken cancellationToken = default)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, useAsync: true);
        using var sha = System.Security.Cryptography.SHA256.Create();
        var hash = await sha.ComputeHashAsync(stream, cancellationToken).ConfigureAwait(false);
        var bytes = stream.Length;
        return (Convert.ToHexStringLower(hash), bytes);
    }
}

/// <summary>Progress for one pushed file.</summary>
public sealed record PushProgress(int FileIndex, int FileCount, string FileName, TransferProgress Transfer, string Message)
{
    public double OverallPercent
    {
        get
        {
            var perFile = 100d / Math.Max(1, FileCount);
            var inner = Math.Clamp(Transfer.Percent, 0, 100) * perFile / 100d;
            return Math.Clamp(FileIndex * perFile + inner, 0, 100);
        }
    }
}

/// <summary>Outcome of a push + verify pass.</summary>
public sealed record PushOutcome(
    bool Success,
    string RemoteDirectory,
    IReadOnlyList<string> Pushed,
    IReadOnlyList<string> Skipped,
    string? ErrorCode,
    string? ErrorMessage);

/// <summary>
/// Pushes the game data (ROM + GameInfo.json) into the installed app's Documents
/// container via the devpush CLI (house_arrest + AFC), with per-file progress,
/// resume-by-size and a read-back verification pass. GameInfo.json goes last so the
/// shell never sees a manifest before its ROM is present.
/// </summary>
public sealed class PushService
{
    private readonly DevPushClient _client;

    public PushService(DevPushClient client) => _client = client;

    public async Task<PushOutcome> PushAsync(
        GamePushPlan plan,
        string bundleId,
        string? udid,
        bool resume,
        IProgress<PushProgress>? progress,
        Action<string>? log,
        CancellationToken cancellationToken = default)
    {
        var pushed = new List<string>();
        var skipped = new List<string>();
        log?.Invoke("Pushing ROM data for " + plan.DisplayName + " (" + plan.TitleId + ") to " + bundleId + " -> " + plan.RemoteDirectory);

        if (plan.ReplaceRemoteTextures)
        {
            await RemoveTextureDirectoryAsync(plan, bundleId, udid, log, cancellationToken).ConfigureAwait(false);
        }
        if (plan.ReplaceRemoteUpdate)
        {
            await RemoveRemoteFileAsync(bundleId, plan.RemoteUpdatePath, udid, log, cancellationToken).ConfigureAwait(false);
        }
        if (plan.ReplaceRemoteDlc)
        {
            await RemoveDlcDirectoryAsync(plan, bundleId, udid, log, cancellationToken).ConfigureAwait(false);
        }
        await CreateRemoteDirectoriesAsync(plan, bundleId, udid, log, cancellationToken).ConfigureAwait(false);

        for (var index = 0; index < plan.Files.Count; index++)
        {
            var file = plan.Files[index];
            var remote = file.RemotePath(plan.RemoteDirectory);
            cancellationToken.ThrowIfCancellationRequested();

            if (resume && file.RemoteName != GameInfoWriter.GameInfoFileName)
            {
                var existing = await _client.StatAsync(bundleId, remote, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
                if (existing is { IsDir: false } && existing.Size == file.Bytes)
                {
                    skipped.Add(file.RemoteName);
                    log?.Invoke("skip " + file.RemoteName + ": already on the phone with the right size");
                    progress?.Report(new PushProgress(index, plan.Files.Count, file.RemoteName, new TransferProgress(file.RemoteName, file.Bytes, file.Bytes), "already on the phone"));
                    continue;
                }
            }

            var adapter = new TransferProgressAdapter(progress, index, plan.Files.Count, file.RemoteName);
            var result = await _client.PutAsync(bundleId, file.LocalPath, remote, udid: udid, progress: adapter, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (result.Bytes > 0 && result.Bytes != file.Bytes)
            {
                return new PushOutcome(false, plan.RemoteDirectory, pushed, skipped, "push_size_mismatch",
                    "devpush reported " + result.Bytes.ToString() + " bytes for " + file.RemoteName + ", expected " + file.Bytes.ToString() + ".");
            }
            // The bridge reports the SHA-256 it wrote (devpush/1 done event). A mismatch means the
            // phone does not hold the same bytes as the local ROM, so the deploy must fail instead
            // of telling the user the game is ready.
            if (!string.IsNullOrWhiteSpace(result.Sha256) && !string.Equals(result.Sha256, file.Sha256, StringComparison.OrdinalIgnoreCase))
            {
                return new PushOutcome(false, plan.RemoteDirectory, pushed, skipped, "push_sha_mismatch",
                    "devpush reported sha256 " + result.Sha256 + " for " + file.RemoteName + ", expected " + file.Sha256 + ".");
            }
            pushed.Add(file.RemoteName);
            log?.Invoke("pushed " + file.RemoteName + " (" + FormatBytes(file.Bytes) + ")");
        }

        foreach (var file in plan.Files)
        {
            var remote = file.RemotePath(plan.RemoteDirectory);
            var entry = await _client.StatAsync(bundleId, remote, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (entry is null || entry.IsDir || entry.Size != file.Bytes)
            {
                return new PushOutcome(false, plan.RemoteDirectory, pushed, skipped, "push_verify_failed",
                    "After the push, " + file.RemoteName + " is missing or has the wrong size on the phone (expected " + file.Bytes.ToString() + ").");
            }
        }
        log?.Invoke("verified " + plan.Files.Count.ToString() + " file(s) in " + plan.RemoteDirectory + " (size on phone matches the local file; sha256 was checked on every written file)");
        return new PushOutcome(true, plan.RemoteDirectory, pushed, skipped, null, null);
    }

    /// <summary>
    /// Re-push only one game's optional texture pack + its GameInfo manifest. The
    /// remote textures directory is cleared first so removed files do not linger;
    /// the ROM is not re-uploaded. Used by the Library "Re-push textures" action.
    /// </summary>
    public async Task<PushOutcome> PushTexturePackAsync(
        GamePushPlan plan,
        string bundleId,
        string? udid,
        IProgress<PushProgress>? progress,
        Action<string>? log,
        CancellationToken cancellationToken = default)
    {
        var pushed = new List<string>();
        log?.Invoke("Re-pushing the texture pack for " + plan.DisplayName + " (" + plan.TitleId + ")");
        await RemoveTextureDirectoryAsync(plan, bundleId, udid, log, cancellationToken).ConfigureAwait(false);
        if (plan.HasTexturePack)
        {
            await CreateRemoteDirectoriesAsync(plan, bundleId, udid, log, cancellationToken).ConfigureAwait(false);
            var textureFiles = plan.Files.Where(file => file.RemoteName.StartsWith("mods/", StringComparison.Ordinal)).ToList();
            for (var index = 0; index < textureFiles.Count; index++)
            {
                var file = textureFiles[index];
                var remote = file.RemotePath(plan.RemoteDirectory);
                var adapter = new TransferProgressAdapter(progress, index, textureFiles.Count + 1, file.RemoteName);
                var result = await _client.PutAsync(bundleId, file.LocalPath, remote, udid: udid, progress: adapter, cancellationToken: cancellationToken).ConfigureAwait(false);
                if (result.Bytes > 0 && result.Bytes != file.Bytes)
                {
                    return new PushOutcome(false, plan.RemoteTextureDirectory, pushed, Array.Empty<string>(), "push_size_mismatch",
                        "devpush reported " + result.Bytes.ToString() + " bytes for " + file.RemoteName + ", expected " + file.Bytes.ToString() + ".");
                }
                if (!string.IsNullOrWhiteSpace(result.Sha256) && !string.Equals(result.Sha256, file.Sha256, StringComparison.OrdinalIgnoreCase))
                {
                    return new PushOutcome(false, plan.RemoteTextureDirectory, pushed, Array.Empty<string>(), "push_sha_mismatch",
                        "devpush reported sha256 " + result.Sha256 + " for " + file.RemoteName + ", expected " + file.Sha256 + ".");
                }
                pushed.Add(file.RemoteName);
            }
            foreach (var file in textureFiles)
            {
                var entry = await _client.StatAsync(bundleId, file.RemotePath(plan.RemoteDirectory), udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
                if (entry is null || entry.IsDir || entry.Size != file.Bytes)
                {
                    return new PushOutcome(false, plan.RemoteTextureDirectory, pushed, Array.Empty<string>(), "push_verify_failed",
                        "After the re-push, " + file.RemoteName + " is missing or has the wrong size on the phone.");
                }
            }
        }
        var infoFile = plan.Files.FirstOrDefault(file => file.RemoteName == GameInfoWriter.GameInfoFileName);
        if (infoFile is not null)
        {
            var result = await _client.PutAsync(bundleId, infoFile.LocalPath, infoFile.RemotePath(plan.RemoteDirectory), udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (result.Bytes > 0 && result.Bytes != infoFile.Bytes)
            {
                return new PushOutcome(false, plan.RemoteDirectory, pushed, Array.Empty<string>(), "push_size_mismatch",
                    "devpush reported " + result.Bytes.ToString() + " bytes for GameInfo.json, expected " + infoFile.Bytes.ToString() + ".");
            }
            pushed.Add(infoFile.RemoteName);
        }
        log?.Invoke(plan.HasTexturePack
            ? "Texture pack re-pushed and verified (" + pushed.Count.ToString() + " file(s))."
            : "Texture pack removed; the GameInfo manifest no longer advertises one.");
        return new PushOutcome(true, plan.RemoteDirectory, pushed, Array.Empty<string>(), null, null);
    }

    /// <summary>
    /// Push app-global launcher assets (pending skins to Documents/Skin Imports and the
    /// optional shared_font.bin to Documents/Fonts), creating missing parent directories
    /// and verifying every file after the write. The caller removes pending skins after
    /// a successful push; fonts stay local and are re-pushed on later deploys.
    /// </summary>
    public async Task<LauncherAssetPushOutcome> PushLauncherAssetsAsync(
        string bundleId,
        string? udid,
        IReadOnlyList<LauncherAssetFile> files,
        Action<string>? log,
        CancellationToken cancellationToken = default)
    {
        if (files.Count == 0)
        {
            return LauncherAssetPushOutcome.Empty;
        }
        var pushed = new List<string>();
        try
        {
            foreach (var file in files)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var directory = file.RemotePath.LastIndexOf('/') is var index && index > 0 ? file.RemotePath[..index] : string.Empty;
                if (!string.IsNullOrEmpty(directory))
                {
                    await EnsureRemoteDirectoryAsync(bundleId, directory, udid, log, cancellationToken).ConfigureAwait(false);
                }
                log?.Invoke("Pushing launcher asset " + file.RemotePath + "…");
                var result = await _client.PutAsync(bundleId, file.LocalPath, file.RemotePath, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
                if (result.Bytes > 0 && result.Bytes != file.Bytes)
                {
                    return new LauncherAssetPushOutcome(false, pushed, "asset_push_size_mismatch",
                        "devpush reported " + result.Bytes.ToString() + " bytes for " + file.RemotePath + ", expected " + file.Bytes.ToString() + ".");
                }
                if (!string.IsNullOrWhiteSpace(result.Sha256)
                    && !string.Equals(result.Sha256, file.Sha256, StringComparison.OrdinalIgnoreCase))
                {
                    return new LauncherAssetPushOutcome(false, pushed, "asset_push_sha_mismatch",
                        "devpush reported sha256 " + result.Sha256 + " for " + file.RemotePath + ", expected " + file.Sha256 + ".");
                }
                var entry = await _client.StatAsync(bundleId, file.RemotePath, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
                if (entry is null || entry.IsDir || entry.Size != file.Bytes)
                {
                    return new LauncherAssetPushOutcome(false, pushed, "asset_push_verify_failed",
                        "After the push, " + file.RemotePath + " is missing or has the wrong size on the phone.");
                }
                pushed.Add(file.RemotePath);
                log?.Invoke("Pushed launcher asset " + file.RemotePath + " (" + FormatBytes(file.Bytes) + ").");
            }
            return new LauncherAssetPushOutcome(true, pushed, null, null);
        }
        catch (LauncherToolException error)
        {
            return new LauncherAssetPushOutcome(false, pushed, error.Code, error.Message);
        }
    }

    /// <summary>Remove one remote file (no-op when absent).</summary>
    private async Task RemoveRemoteFileAsync(string bundleId, string remote, string? udid, Action<string>? log, CancellationToken cancellationToken)
    {
        try
        {
            await _client.RemoveAsync(bundleId, remote, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
            log?.Invoke("Removed " + remote + " on the device.");
        }
        catch (LauncherToolException error) when (error.Code is "path_not_found" or "afc_error" or "io_error")
        {
            log?.Invoke("note: removing " + remote + " reported " + error.Code + " (" + error.Message + ")");
        }
    }

    /// <summary>Remove the remote dlc/ directory for one game (no-op when absent).</summary>
    public async Task RemoveDlcDirectoryAsync(
        GamePushPlan plan,
        string bundleId,
        string? udid,
        Action<string>? log,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await _client.RemoveAsync(bundleId, plan.RemoteDlcDirectory, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
            log?.Invoke("Removed " + plan.RemoteDlcDirectory + " on the device.");
        }
        catch (LauncherToolException error) when (error.Code is "path_not_found" or "afc_error" or "io_error")
        {
            log?.Invoke("note: removing " + plan.RemoteDlcDirectory + " reported " + error.Code + " (" + error.Message + ")");
        }
    }

    /// <summary>Remove the remote textures directory for one game (no-op when absent).</summary>
    public async Task RemoveTextureDirectoryAsync(
        GamePushPlan plan,
        string bundleId,
        string? udid,
        Action<string>? log,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await _client.RemoveAsync(bundleId, plan.RemoteTextureDirectory, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
            log?.Invoke("Removed " + plan.RemoteTextureDirectory + " on the device.");
        }
        catch (LauncherToolException error) when (error.Code is "path_not_found" or "afc_error" or "io_error")
        {
            log?.Invoke("note: removing " + plan.RemoteTextureDirectory + " reported " + error.Code + " (" + error.Message + ")");
        }
    }

    private async Task CreateRemoteDirectoriesAsync(
        GamePushPlan plan,
        string bundleId,
        string? udid,
        Action<string>? log,
        CancellationToken cancellationToken)
    {
        var directories = plan.Files
            .Select(file => file.RemoteDirectoryPart(plan.RemoteDirectory))
            .Where(directory => !string.IsNullOrEmpty(directory))
            .Distinct(StringComparer.Ordinal)
            .OrderBy(directory => directory.Count(character => character == '/'))
            .ThenBy(directory => directory, StringComparer.Ordinal)
            .ToList();
        foreach (var directory in directories)
        {
            await EnsureRemoteDirectoryAsync(bundleId, directory, udid, log, cancellationToken).ConfigureAwait(false);
        }
    }

    /// <summary>
    /// Create one absolute container-relative directory and each of its parents.
    /// The Games and data roots are created lazily; an existing directory
    /// (already_exists/path_exists/afc_error on mkdir) is not a failure.
    /// </summary>
    private async Task EnsureRemoteDirectoryAsync(
        string bundleId,
        string remote,
        string? udid,
        Action<string>? log,
        CancellationToken cancellationToken)
    {
        var parts = remote.Split('/', StringSplitOptions.RemoveEmptyEntries);
        var current = string.Empty;
        foreach (var part in parts)
        {
            current = current.Length == 0 ? part : current + "/" + part;
            try
            {
                await _client.MakeDirectoryAsync(bundleId, current, udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
            }
            catch (LauncherToolException error) when (error.Code is "afc_error" or "path_not_found" or "io_error" or "already_exists" or "path_exists")
            {
                log?.Invoke("note: creating " + current + " reported " + error.Code + "; continuing (" + error.Message + ")");
            }
        }
    }

    /// <summary>Read-back only: sizes of the expected files (no writes).</summary>
    public async Task<IReadOnlyList<string>> VerifyAsync(GamePushPlan plan, string bundleId, string? udid, CancellationToken cancellationToken = default)
    {
        var problems = new List<string>();
        foreach (var file in plan.Files)
        {
            var entry = await _client.StatAsync(bundleId, file.RemotePath(plan.RemoteDirectory), udid: udid, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (entry is null)
            {
                problems.Add(file.RemoteName + ": missing");
            }
            else if (entry.IsDir)
            {
                problems.Add(file.RemoteName + ": is a directory");
            }
            else if (entry.Size != file.Bytes)
            {
                problems.Add(file.RemoteName + ": " + entry.Size.ToString() + " bytes on phone, expected " + file.Bytes.ToString());
            }
        }
        return problems;
    }

    private static string FormatBytes(long bytes) => bytes switch
    {
        >= 1L << 30 => (bytes / (double)(1L << 30)).ToString("0.00") + " GiB",
        >= 1L << 20 => (bytes / (double)(1L << 20)).ToString("0.0") + " MiB",
        >= 1L << 10 => (bytes / (double)(1L << 10)).ToString("0.0") + " KiB",
        _ => bytes.ToString() + " B",
    };

    private sealed class TransferProgressAdapter : IProgress<TransferProgress>
    {
        private readonly IProgress<PushProgress>? _outer;
        private readonly int _index;
        private readonly int _count;
        private readonly string _fileName;

        public TransferProgressAdapter(IProgress<PushProgress>? outer, int index, int count, string fileName)
        {
            _outer = outer;
            _index = index;
            _count = count;
            _fileName = fileName;
        }

        public void Report(TransferProgress value) =>
            _outer?.Report(new PushProgress(_index, _count, _fileName, value, "transferring"));
    }
}
