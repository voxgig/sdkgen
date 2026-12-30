// Client-side rate limiting via a token bucket. Each request consumes a
// token; when the bucket is empty the request waits until the bucket
// refills at `rate` tokens per second (with capacity `burst`, default:
// rate). This keeps the client under a server's published quota rather
// than discovering it via 429s. The clock (`now`) and the wait (`sleep`)
// are injectable so the accounting can be tested deterministically.

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class RatelimitFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private readonly object _lock = new();
    private double _tokens;
    private long _last;

    // Activity tracking (mirrors the ts client._ratelimit record).
    public int Throttled;
    public int WaitMs;

    public RatelimitFeature()
    {
        Version = "0.0.1";
        Name = "ratelimit";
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

        var rate = FoptNum(_options, "rate", 5);
        var burst = FoptNum(_options, "burst", rate);
        _tokens = burst;
        _last = FoptNow(_options)();

        var inner = ctx.Utility!.Fetcher;

        // A request to another origin is not the API's to pace.
        ctx.Utility.Fetcher = (ctx2, url, fetchdef) =>
        {
            if (null == SdkUtility.BareOf(ctx2, url, fetchdef) && FWait(_options, fetchdef, Reserve()))
            {
                throw ctx2.MakeError("request_aborted", "request aborted");
            }
            return inner(ctx2, url, fetchdef);
        };
    }

    // Refill, then reserve this call's token before any wait, under the lock:
    // a negative count is the calls already queued, so overlapping calls pace
    // in turn.
    private int Reserve()
    {
        var rate = FoptNum(_options, "rate", 5);
        var burst = FoptNum(_options, "burst", rate);

        lock (_lock)
        {
            var now = FoptNow(_options)();
            var elapsed = now - _last;
            _last = now;
            _tokens = Math.Min(burst, _tokens + (elapsed / 1000.0) * rate) - 1;

            if (_tokens >= 0)
            {
                return 0;
            }

            var waitMs = (int)Math.Ceiling((-_tokens / rate) * 1000);
            Track(waitMs);
            return waitMs;
        }
    }

    private void Track(int waitMs)
    {
        Throttled++;
        WaitMs += waitMs;
    }
}
