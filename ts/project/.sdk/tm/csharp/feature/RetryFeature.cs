// Automatic retry of transient failures with exponential backoff and
// jitter. Wraps the active transport so a single operation call may make
// several HTTP attempts. A failure is retryable when the transport throws,
// returns null, or responds with a status in `statuses`
// (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503 with a
// `Retry-After` header overrides the computed backoff.

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class RetryFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private readonly object _lock = new();

    // Activity tracking (mirrors the ts client._retry record).
    public int Attempts;
    public List<Dictionary<string, object?>> Retries = new();

    public RetryFeature()
    {
        Version = "0.0.1";
        Name = "retry";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);

        if (!Active)
        {
            return;
        }

        var inner = ctx.Utility!.Fetcher;

        ctx.Utility.Fetcher = (ctx2, url, fetchdef) => WithRetry(ctx2, url, fetchdef, inner);
    }

    private object? WithRetry(Context ctx, string url, Dictionary<string, object?> fetchdef,
        FetcherFunc inner)
    {
        var max = FoptInt(_options, "retries", 2);
        var minDelay = FoptInt(_options, "minDelay", 50);
        var maxDelay = FoptInt(_options, "maxDelay", 2000);
        var factor = FoptNum(_options, "factor", 2);

        var attempt = 0;

        while (true)
        {
            object? res = null;
            Exception? err = null;
            try
            {
                res = inner(ctx, url, fetchdef);
            }
            catch (Exception ex)
            {
                err = ex;
            }

            if (FSignal(fetchdef).IsCancellationRequested || !Retryable(res, err) || attempt >= max)
            {
                // Out of attempts (or not retryable): return the last
                // response as-is (or rethrow) to preserve pipeline semantics.
                if (err != null)
                {
                    throw err;
                }
                return res;
            }

            // A stream body is sent again only from its reopen, and only where
            // the method may be repeated; nothing buffers it to make it so.
            var streamed = fetchdef.GetValueOrDefault("body") is Stream;
            if (streamed && !SdkUtility.IsIdempotent(ctx, fetchdef))
            {
                if (err != null)
                {
                    throw err;
                }
                return res;
            }
            if (streamed && fetchdef.GetValueOrDefault("reopen") is not Func<Stream>)
            {
                SdkUtility.Release(res);
                throw Spent(ctx, res, err);
            }

            var wait = Backoff(res, attempt, minDelay, maxDelay, factor);
            Track(ctx, attempt + 1, res, err, wait);
            SdkUtility.Release(res);
            SleepMs(ctx, fetchdef, wait);
            attempt++;

            if (streamed)
            {
                fetchdef = new Dictionary<string, object?>(fetchdef)
                {
                    ["body"] = SdkUtility.ResendBody(fetchdef).Body,
                };
            }
        }
    }

    private static ProjectNameError Spent(Context ctx, object? res, Exception? err)
    {
        var (status, _) = FresStatus(res);
        var failed = err != null ? err.Message : "status " + status;
        var spent = ctx.MakeError("binary_source_spent", "The request failed (" + failed +
            ") and is not retried: its body is a stream, which cannot be sent again.");
        spent.Cause = (object?)err ?? res;
        return spent;
    }

    // The SDK's own refusals: another attempt would be refused the same way.
    private static readonly HashSet<string> Refused = new()
    {
        "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
        "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_test_block", "fetch_tls",
        "hmac_body", "hmac_credential", "hmac_secret", "request_aborted", "request_body_encode",
    };

    private bool Retryable(object? res, Exception? err)
    {
        if (err != null)
        {
            return !(err is ProjectNameError own && Refused.Contains(own.Code));
        }
        if (res == null)
        {
            return true;
        }
        var (status, has) = FresStatus(res);
        if (!has)
        {
            return false;
        }
        // Only an absent or null option is unset: an empty list retries no status.
        var given = _options != null && _options.TryGetValue("statuses", out var raw) ? raw : null;
        var statuses = given is System.Collections.IEnumerable list && given is not string
            ? list
            : new List<object?> { 408, 425, 429, 500, 502, 503, 504 };
        foreach (var s in statuses)
        {
            if (Helpers.ToInt(s) == status)
            {
                return true;
            }
        }
        return false;
    }

    private int Backoff(object? res, int attempt, int minDelay, int maxDelay, double factor)
    {
        // A server-provided Retry-After wins over the computed backoff.
        var (ra, has) = RetryAfter(res);
        if (has)
        {
            return ra > maxDelay ? maxDelay : ra;
        }
        var baseWait = minDelay * Math.Pow(factor, attempt);
        var jitter = 0;
        if (FoptBool(_options, "jitter", true) && minDelay > 0)
        {
            jitter = Random.Shared.Next(minDelay);
        }
        var wait = (int)baseWait + jitter;
        return wait > maxDelay ? maxDelay : wait;
    }

    private (int, bool) RetryAfter(object? res)
    {
        var (v, has) = FresHeader(res, "retry-after");
        if (!has)
        {
            return (0, false);
        }
        var ms = RetryAfterMs(v, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        return ms < 0 ? (0, false) : (ms, true);
    }

    private static readonly System.Text.RegularExpressions.Regex ImfFixdate = new(
        "^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) "
        + "([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT\\z");

    private const string Months = "JanFebMarAprMayJunJulAugSepOctNovDec";

    // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else -1.
    internal static int RetryAfterMs(string value, long now)
    {
        var s = value.Trim(' ', '\t');
        if (s.Length > 0 && s.All(c => c >= '0' && c <= '9'))
        {
            return s.Length > 6 ? int.MaxValue : int.Parse(s) * 1000;
        }
        var m = ImfFixdate.Match(s);
        var month = m.Success ? Months.IndexOf(m.Groups[2].Value, StringComparison.Ordinal) : -1;
        if (month < 0 || month % 3 != 0)
        {
            return -1;
        }
        var sec = int.Parse(m.Groups[6].Value);
        try
        {
            var at = new DateTimeOffset(int.Parse(m.Groups[3].Value), month / 3 + 1,
                int.Parse(m.Groups[1].Value), int.Parse(m.Groups[4].Value),
                int.Parse(m.Groups[5].Value), Math.Min(sec, 59), TimeSpan.Zero)
                .ToUnixTimeMilliseconds() + (sec > 59 ? 1000 : 0);
            return (int)Math.Min(int.MaxValue, Math.Max(0, at - now));
        }
        catch (ArgumentOutOfRangeException)
        {
            return -1;
        }
    }

    private void SleepMs(Context ctx, Dictionary<string, object?> fetchdef, int ms)
    {
        if (FWait(_options, fetchdef, ms))
        {
            throw ctx.MakeError("request_aborted", "request aborted");
        }
    }

    private void Track(Context ctx, int attempt, object? res, Exception? err, int wait)
    {
        var entry = new Dictionary<string, object?>
        {
            ["attempt"] = attempt,
            ["wait"] = wait,
        };
        var (status, has) = FresStatus(res);
        if (has)
        {
            entry["status"] = status;
        }
        if (err != null)
        {
            entry["error"] = FcleanStr(ctx, err.Message);
        }

        var max = FoptInt(_options, "max", 1000);
        lock (_lock)
        {
            Attempts++;
            Retries.Add(entry);
            while (Math.Max(0, max) < Retries.Count)
            {
                Retries.RemoveAt(0);
            }
        }
    }
}
