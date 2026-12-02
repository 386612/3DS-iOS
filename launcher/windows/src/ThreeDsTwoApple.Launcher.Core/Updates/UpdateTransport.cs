using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;

namespace ThreeDsTwoApple.Launcher.Core.Updates;

/// <summary>One HTTP response returned by <see cref="IUpdateTransport"/>.</summary>
public sealed record UpdateTransportResponse(
    int StatusCode,
    string? Body,
    IReadOnlyDictionary<string, string> Headers,
    UpdateFailure Failure = UpdateFailure.None,
    string? Error = null)
{
    public bool Ok => Failure == UpdateFailure.None && StatusCode is >= 200 and < 300;

    public string? Header(string name) =>
        Headers.TryGetValue(name, out var value) ? value : null;
}

/// <summary>
/// Minimal HTTP surface used by the update check/download. Production code uses
/// <see cref="HttpUpdateTransport"/>; tests inject a fake so offline, rate-limit,
/// non-200 and corrupt-download cases are deterministic and never touch GitHub.
/// </summary>
public interface IUpdateTransport
{
    /// <summary>GET a JSON/text document (body read as UTF-8).</summary>
    Task<UpdateTransportResponse> GetStringAsync(Uri uri, CancellationToken cancellationToken = default);

    /// <summary>Stream a release asset into <paramref name="destination"/>; returns the status and failure detail.</summary>
    Task<UpdateTransportResponse> DownloadToStreamAsync(Uri uri, Stream destination, IProgress<long>? progress = null, CancellationToken cancellationToken = default);
}

/// <summary>
/// Default <see cref="IUpdateTransport"/> over <see cref="HttpClient"/>. Base address is
/// never configured: update checks pass absolute URLs and tests can inject their own
/// transport, so nothing in the launcher can accidentally call a different host.
/// </summary>
public sealed class HttpUpdateTransport : IUpdateTransport, IDisposable
{
    public const string DefaultUserAgent = "3ds2apple-launcher";

    private readonly HttpClient _client;
    private readonly bool _ownsClient;

    public HttpUpdateTransport(string userAgent = DefaultUserAgent, TimeSpan? timeout = null, HttpMessageHandler? handler = null)
    {
        var effectiveUserAgent = string.IsNullOrWhiteSpace(userAgent) ? DefaultUserAgent : userAgent.Trim();
        if (handler is null)
        {
            _client = new HttpClient
            {
                Timeout = timeout ?? TimeSpan.FromSeconds(20),
            };
            _ownsClient = true;
        }
        else
        {
            _client = new HttpClient(handler, disposeHandler: false)
            {
                Timeout = timeout ?? TimeSpan.FromSeconds(20),
            };
            _ownsClient = true;
        }
        _client.DefaultRequestHeaders.UserAgent.ParseAdd(effectiveUserAgent);
        _client.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
        _client.DefaultRequestHeaders.Add("X-GitHub-Api-Version", "2022-11-28");
    }

    public async Task<UpdateTransportResponse> GetStringAsync(Uri uri, CancellationToken cancellationToken = default)
    {
        try
        {
            using var response = await _client.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
            var body = await response.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
            return new UpdateTransportResponse((int)response.StatusCode, body, SnapshotHeaders(response));
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return new UpdateTransportResponse(0, null, EmptyHeaders, UpdateFailure.Timeout, "the request timed out");
        }
        catch (HttpRequestException exception)
        {
            return new UpdateTransportResponse(0, null, EmptyHeaders, OfflineFailure(exception), exception.Message);
        }
    }

    public async Task<UpdateTransportResponse> DownloadToStreamAsync(Uri uri, Stream destination, IProgress<long>? progress = null, CancellationToken cancellationToken = default)
    {
        try
        {
            using var response = await _client.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
            if (response.StatusCode != HttpStatusCode.OK)
            {
                return new UpdateTransportResponse((int)response.StatusCode, null, SnapshotHeaders(response));
            }
            var headers = SnapshotHeaders(response);
            var total = response.Content.Headers.ContentLength;
            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
            var buffer = new byte[81920];
            long copied = 0;
            int read;
            while ((read = await stream.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
            {
                await destination.WriteAsync(buffer.AsMemory(0, read), cancellationToken).ConfigureAwait(false);
                copied += read;
                progress?.Report(copied);
            }
            if (total is { } expected && copied != expected)
            {
                return new UpdateTransportResponse(200, null, headers, UpdateFailure.IoError,
                    "the download ended early: " + copied + " of " + expected + " bytes");
            }
            return new UpdateTransportResponse(200, null, headers);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return new UpdateTransportResponse(0, null, EmptyHeaders, UpdateFailure.Timeout, "the download timed out");
        }
        catch (HttpRequestException exception)
        {
            return new UpdateTransportResponse(0, null, EmptyHeaders, OfflineFailure(exception), exception.Message);
        }
        catch (IOException exception)
        {
            return new UpdateTransportResponse(0, null, EmptyHeaders, UpdateFailure.IoError, exception.Message);
        }
    }

    public void Dispose()
    {
        if (_ownsClient)
        {
            _client.Dispose();
        }
    }

    private static readonly IReadOnlyDictionary<string, string> EmptyHeaders = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

    private static IReadOnlyDictionary<string, string> SnapshotHeaders(HttpResponseMessage response)
    {
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var header in response.Headers)
        {
            headers[header.Key] = string.Join(",", header.Value);
        }
        foreach (var header in response.Content.Headers)
        {
            headers[header.Key] = string.Join(",", header.Value);
        }
        return headers;
    }

    private static UpdateFailure OfflineFailure(HttpRequestException exception) =>
        exception.HttpRequestError == HttpRequestError.NameResolutionError
        || exception.HttpRequestError == HttpRequestError.ConnectionError
            ? UpdateFailure.Offline
            : UpdateFailure.HttpStatus;
}
