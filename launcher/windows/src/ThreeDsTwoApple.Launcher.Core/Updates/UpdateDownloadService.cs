using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ThreeDsTwoApple.Launcher.Core.Util;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>Metadata saved next to a verified update package in the update cache.</summary>
public sealed class UpdatePackageMetadata
{
    public int SchemaVersion { get; set; } = 1;

    public string Version { get; set; } = string.Empty;

    public string AssetName { get; set; } = string.Empty;

    public long Bytes { get; set; }

    public string Sha256 { get; set; } = string.Empty;

    /// <summary>True when the API digest was available and matched (the strongest local proof).</summary>
    public bool DigestVerified { get; set; }

    public string? SourceUrl { get; set; }

    public string Channel { get; set; } = UpdateChannels.StableKey;

    public DateTimeOffset DownloadedAt { get; set; }
}

/// <summary>Outcome of downloading/verifying one update package.</summary>
public sealed record UpdateDownloadResult(
    bool Ok,
    bool Reused,
    string? PackagePath,
    UpdatePackageMetadata? Metadata,
    UpdateFailure Failure = UpdateFailure.None,
    string? Error = null)
{
    public string Describe() => Ok
        ? (Reused ? "verified cached package: " : "downloaded and verified: ") + PackagePath
        : "download failed: " + Failure + (string.IsNullOrWhiteSpace(Error) ? string.Empty : " - " + Error);
}

/// <summary>
/// Downloads a release asset into the update cache and proves it before it may be used:
/// byte size from the API, SHA-256 from the API digest when present (otherwise computed
/// and recorded), a streamed hash while writing, an atomic <c>.part</c> to final rename,
/// and a re-hash of a cached package before it is reused. A mismatch always deletes the
/// local file and is reported as a failure, so the UI can never offer an unverified install.
/// </summary>
public sealed class UpdateDownloadService
{
    private readonly IUpdateTransport _transport;
    private readonly IUpdateFileSystem _files;
    private readonly Func<DateTimeOffset> _clock;

    public UpdateDownloadService(IUpdateTransport transport, IUpdateFileSystem files, Func<DateTimeOffset>? clock = null)
    {
        _transport = transport;
        _files = files;
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
    }

    /// <summary>Download (or reuse) the package that matches <paramref name="check"/>.</summary>
    public async Task<UpdateDownloadResult> DownloadAsync(
        UpdateCheckResult check,
        string updateRoot,
        IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (!check.HasAsset || check.Release is null || check.Asset is null || check.LatestVersion is null)
        {
            return new UpdateDownloadResult(false, false, null, null, UpdateFailure.NoAsset,
                "there is no downloadable package for this platform");
        }
        var asset = check.Asset;
        var version = check.LatestVersion;
        var directory = UpdatePaths.PackageDirectory(updateRoot, version);
        var packagePath = Path.Combine(directory, SanitizeFileName(asset.Name));
        try
        {
            _files.CreateDirectory(directory);
            var cached = await TryReuseAsync(packagePath, directory, version, asset, check.Channel, cancellationToken).ConfigureAwait(false);
            if (cached is not null)
            {
                return cached;
            }
            var partialPath = packagePath + UpdatePaths.PartialSuffix;
            _files.DeleteFile(partialPath);
            long written;
            string sha256;
            UpdateTransportResponse response;
            var progressAdapter = progress is null || asset.Size <= 0
                ? null
                : new Progress<long>(copied => progress.Report(Math.Min(100, copied * 100.0 / asset.Size)));
            try
            {
                using (var output = _files.OpenWrite(partialPath))
                using (var hashing = new HashingWriteStream(output))
                {
                    response = await _transport.DownloadToStreamAsync(asset.DownloadUrl!, hashing, progressAdapter, cancellationToken).ConfigureAwait(false);
                    written = hashing.BytesWritten;
                    sha256 = hashing.GetHashHex();
                }
            }
            catch
            {
                _files.DeleteFile(partialPath);
                throw;
            }
            if (!response.Ok)
            {
                _files.DeleteFile(partialPath);
                return new UpdateDownloadResult(false, false, null, null, response.Failure == UpdateFailure.None ? UpdateFailure.HttpStatus : response.Failure,
                    response.Error ?? "the download failed with HTTP " + response.StatusCode);
            }
            if (asset.Size > 0 && written != asset.Size)
            {
                _files.DeleteFile(partialPath);
                return new UpdateDownloadResult(false, false, null, null, UpdateFailure.VerificationFailed,
                    "size mismatch: expected " + asset.Size + " bytes, got " + written);
            }
            if (asset.DigestSha256 is { } expected && !string.Equals(expected, sha256, StringComparison.OrdinalIgnoreCase))
            {
                _files.DeleteFile(partialPath);
                return new UpdateDownloadResult(false, false, null, null, UpdateFailure.VerificationFailed,
                    "SHA-256 mismatch: expected " + expected + ", got " + sha256);
            }
            var metadata = new UpdatePackageMetadata
            {
                Version = version.ToString(),
                AssetName = asset.Name,
                Bytes = written,
                Sha256 = sha256,
                DigestVerified = asset.DigestSha256 is not null,
                SourceUrl = asset.DownloadUrl?.ToString(),
                Channel = UpdateChannels.Key(check.Channel),
                DownloadedAt = _clock(),
            };
            _files.WriteAllText(UpdatePaths.PackageMetadataFile(updateRoot, version), JsonSerializer.Serialize(metadata, Json.WriteOptions));
            _files.MoveFile(partialPath, packagePath, overwrite: true);
            return new UpdateDownloadResult(true, false, packagePath, metadata);
        }
        catch (OperationCanceledException)
        {
            TryDelete(Path.Combine(directory, SanitizeFileName(asset.Name)) + UpdatePaths.PartialSuffix);
            throw;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            TryDelete(Path.Combine(directory, SanitizeFileName(asset.Name)) + UpdatePaths.PartialSuffix);
            return new UpdateDownloadResult(false, false, null, null, UpdateFailure.IoError, exception.Message);
        }
    }

    /// <summary>
    /// Re-verify an already-cached package without the network. A package is only accepted
    /// when its recorded metadata matches the release asset AND its SHA-256 still matches;
    /// anything else is treated as a cache miss (the file may be re-downloaded).
    /// </summary>
    public async Task<UpdateDownloadResult?> TryReuseAsync(
        string packagePath,
        string directory,
        SemanticVersion version,
        ReleaseAsset asset,
        UpdateChannel channel,
        CancellationToken cancellationToken = default)
    {
        if (!_files.FileExists(packagePath))
        {
            return null;
        }
        var metadataPath = Path.Combine(directory, UpdatePaths.PackageMetadataFileName);
        if (!_files.FileExists(metadataPath))
        {
            return null;
        }
        UpdatePackageMetadata? metadata;
        try
        {
            metadata = JsonSerializer.Deserialize<UpdatePackageMetadata>(_files.ReadAllText(metadataPath), Json.ReadOptions);
        }
        catch (JsonException)
        {
            return null;
        }
        if (metadata is null
            || !string.Equals(metadata.Version, version.ToString(), StringComparison.Ordinal)
            || !string.Equals(metadata.AssetName, asset.Name, StringComparison.Ordinal))
        {
            return null;
        }
        var actualBytes = _files.GetFileLength(packagePath);
        if (metadata.Bytes > 0 && actualBytes != metadata.Bytes)
        {
            return null;
        }
        var actualSha = await HashFileAsync(packagePath, cancellationToken).ConfigureAwait(false);
        if (!string.Equals(actualSha, metadata.Sha256, StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }
        if (asset.DigestSha256 is { } expected && !string.Equals(expected, actualSha, StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }
        return new UpdateDownloadResult(true, true, packagePath, metadata);
    }

    /// <summary>Hash a cached package through the injected file system.</summary>
    public async Task<string> HashFileAsync(string path, CancellationToken cancellationToken = default)
    {
        await using var stream = _files.OpenRead(path);
        using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var buffer = new byte[81920];
        int read;
        while ((read = await stream.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
        {
            sha.AppendData(buffer, 0, read);
        }
        return Convert.ToHexStringLower(sha.GetHashAndReset());
    }

    /// <summary>Safe cache file name: no directory separators or traversal from a release asset name.</summary>
    public static string SanitizeFileName(string name)
    {
        var candidate = Path.GetFileName(name.Replace('\\', '/'));
        var builder = new StringBuilder(candidate.Length);
        foreach (var character in candidate)
        {
            builder.Append(char.IsAsciiLetterOrDigit(character) || character is '.' or '-' or '_' ? character : '_');
        }
        var result = builder.ToString().Trim('.', '_');
        if (result.Length == 0)
        {
            return "update-package";
        }
        return result.Length <= 120 ? result : result[..120];
    }

    private void TryDelete(string path)
    {
        try
        {
            _files.DeleteFile(path);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // best effort cleanup; the .part file is harmless and overwritten next time
        }
    }

    /// <summary>Write-through stream that hashes every byte and counts them.</summary>
    private sealed class HashingWriteStream : Stream
    {
        private readonly Stream _inner;
        private readonly IncrementalHash _hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);

        public HashingWriteStream(Stream inner) => _inner = inner;

        public long BytesWritten { get; private set; }

        public string GetHashHex() => Convert.ToHexStringLower(_hash.GetHashAndReset());

        public override bool CanRead => false;

        public override bool CanSeek => false;

        public override bool CanWrite => true;

        public override long Length => BytesWritten;

        public override long Position
        {
            get => BytesWritten;
            set => throw new NotSupportedException();
        }

        public override void Flush() => _inner.Flush();

        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

        public override void SetLength(long value) => throw new NotSupportedException();

        public override void Write(byte[] buffer, int offset, int count)
        {
            _inner.Write(buffer, offset, count);
            _hash.AppendData(buffer, offset, count);
            BytesWritten += count;
        }

        public override void Write(ReadOnlySpan<byte> buffer)
        {
            _inner.Write(buffer);
            _hash.AppendData(buffer);
            BytesWritten += buffer.Length;
        }

        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
            WriteAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
        {
            await _inner.WriteAsync(buffer, cancellationToken).ConfigureAwait(false);
            _hash.AppendData(buffer.Span);
            BytesWritten += buffer.Length;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _inner.Dispose();
                _hash.Dispose();
            }
            base.Dispose(disposing);
        }

        public override async ValueTask DisposeAsync()
        {
            await _inner.DisposeAsync().ConfigureAwait(false);
            _hash.Dispose();
            await base.DisposeAsync().ConfigureAwait(false);
        }
    }
}
