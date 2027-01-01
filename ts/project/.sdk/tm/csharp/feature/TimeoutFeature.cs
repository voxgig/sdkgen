// Per-request timeout. Wraps the active transport and races each attempt, its
// answer's body included, against a Task.Delay deadline; if the deadline
// wins, the request resolves to a `timeout` error instead of hanging. The
// inner transport works on its own task and its own copy of the call; past the
// deadline its signal is cancelled, and an answer that still comes is let go.

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class TimeoutFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private readonly object _lock = new();

    // Activity tracking (mirrors the ts client._timeout record).
    public int Count;
    public int Ms;

    public TimeoutFeature()
    {
        Version = "0.0.1";
        Name = "timeout";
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

        ctx.Utility.Fetcher = (ctx2, url, fetchdef) => WithTimeout(ctx2, url, fetchdef, inner);
    }

    private object? WithTimeout(Context ctx, string url, Dictionary<string, object?> fetchdef,
        FetcherFunc inner)
    {
        // A file transfer is bounded by its connect and idle limits instead.
        if (SdkUtility.TransferOf(ctx, fetchdef) != null)
        {
            return SdkUtility.TimedTransfer(ctx, fetchdef, (own, def) => inner(own, url, def));
        }

        var ms = FoptInt(_options, "ms", 30000);
        if (ms <= 0)
        {
            return inner(ctx, url, fetchdef);
        }

        // The deadline runs from here, not from the wait below: a caller paused
        // between the two would otherwise find a late response complete and
        // take it. The worker notes when it finished, so a response or a
        // failure after the deadline is a timeout however late the caller looks.
        var now = FoptNow(_options);
        var start = now();
        long arrived = long.MaxValue;
        var apart = new Apart(ctx, fetchdef);
        var signal = FSignal(fetchdef);
        var lapse = new CancellationTokenSource();
        using var follows = signal.Register(lapse.Cancel);
        apart.Fetchdef["signal"] = lapse.Token;
        var task = Task.Run(() =>
        {
            try
            {
                return SdkUtility.ReadAhead(apart.Ctx, inner(apart.Ctx, url, apart.Fetchdef), lapse.Token);
            }
            finally
            {
                Interlocked.Exchange(ref arrived, now());
            }
        });

        var remaining = Math.Max(0L, ms - (now() - start));
        // The delay ends with the wait, and leaves neither its timer nor a
        // registration on the caller's token.
        using var waiting = CancellationTokenSource.CreateLinkedTokenSource(signal);
        var landed = Task.WhenAny(task, Task.Delay(TimeSpan.FromMilliseconds(remaining), waiting.Token))
            .GetAwaiter().GetResult();
        waiting.Cancel();
        // The signal ends the body too, whose text may then look whole.
        if (signal.IsCancellationRequested)
        {
            Abandon(task, lapse);
            throw ctx.MakeError("request_aborted", "request aborted");
        }
        if (task == landed)
        {
            if (ms < Interlocked.Read(ref arrived) - start)
            {
                Abandon(task, lapse);
                throw TimedOut(ctx, ms);
            }
            apart.Keep();
            // Unwraps any inner exception.
            return task.GetAwaiter().GetResult();
        }

        Abandon(task, lapse);
        throw TimedOut(ctx, ms);
    }

    // An answer no one waits for any more is let go: now, while its body is
    // read, or when it lands.
    private static void Abandon(Task<object?> task, CancellationTokenSource lapse)
    {
        lapse.Cancel();
        task.ContinueWith(t => SdkUtility.Release(t.Result),
            TaskContinuationOptions.OnlyOnRanToCompletion);
    }

    // An attempt's own copy of what a transport writes on a call: past the
    // deadline it goes on writing while the caller reads the call. Keep hands
    // those writes back, once the caller has taken the attempt's answer.
    private sealed class Apart
    {
        public readonly Context Ctx;
        public readonly Dictionary<string, object?> Fetchdef;
        private readonly List<Action> _kept = new();

        public Apart(Context live, Dictionary<string, object?> fetchdef)
        {
            Ctx = live.Copy();
            Fetchdef = new Dictionary<string, object?>(fetchdef, fetchdef.Comparer);
            Ctx.Out = Mine(live.Out);
            Ctx.Links = SdkUtility.CleanCallLinks(live);
            if (live.Ctrl != null)
            {
                Ctx.Ctrl = live.Ctrl.Copy();
                Ctx.Ctrl.Explain = live.Ctrl.Explain == null ? null : Mine(live.Ctrl.Explain);
            }
            var headers = Helpers.ToMapAny(fetchdef.GetValueOrDefault("headers"));
            var own = headers == null ? null : Mine(headers);
            if (own != null)
            {
                Fetchdef["headers"] = own;
            }
            if (live.Spec != null)
            {
                Ctx.Spec = live.Spec.Copy();
                if (own != null && live.Spec.Headers == headers)
                {
                    Ctx.Spec.Headers = own;
                }
            }
        }

        private Dictionary<string, object?> Mine(Dictionary<string, object?> live)
        {
            var own = new Dictionary<string, object?>(live, live.Comparer);
            _kept.Add(() =>
            {
                live.Clear();
                foreach (var (name, value) in own)
                {
                    live[name] = value;
                }
            });
            return own;
        }

        public void Keep()
        {
            _kept.ForEach(hand => hand());
        }
    }

    private Exception TimedOut(Context ctx, int ms)
    {
        Track(ms);
        return ctx.MakeError("timeout", $"Request exceeded timeout of {ms}ms");
    }

    private void Track(int ms)
    {
        lock (_lock)
        {
            Count++;
            Ms = ms;
        }
    }
}
