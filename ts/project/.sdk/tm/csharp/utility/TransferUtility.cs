// ProjectName SDK utility: transfer - what a file transfer is held to on the
// wire: the hop rule for a redirect, connect and idle limits instead of a
// deadline, a retry that never replays a spent stream, and the bytes it moved.

using System.Runtime.CompilerServices;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal const int TransferConnect = 10000;
    internal const int TransferIdle = 30000;

    private static readonly string[] Loopback = { "127.0.0.1", "[::1]", "::1", "localhost" };

    private static readonly string[] Idempotent = { "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE" };

    private static readonly int[] NullBodyStatus = { 101, 103, 204, 205, 304 };

    private static readonly ConditionalWeakTable<Dictionary<string, object?>, object> Timed = new();

    // The transfer record a request carries: the fetch definition's mark, else
    // the call's own.
    internal static Dictionary<string, object?>? TransferOf(Context? ctx,
        Dictionary<string, object?>? fetchdef = null)
    {
        return fetchdef?.GetValueOrDefault("transfer") as Dictionary<string, object?> ??
            ctx?.Transfer ?? ctx?.Ctrl?.Transfer;
    }

    private static object? BinaryOption(Context? ctx, string name)
    {
        var options = ctx?.Options ?? ctx?.Client?.OptionsMap();
        return StructUtils.GetPath(options, StructUtils.Jt("feature", "binary", name));
    }

    private static int Limit(object? value, int fallback)
    {
        return value switch
        {
            int n when 0 <= n => n,
            long n when 0 <= n && n <= int.MaxValue => (int)n,
            double n when 0 <= n && n <= int.MaxValue => (int)n,
            _ => fallback,
        };
    }

    // Zero switches a limit off.
    internal static (int Connect, int Idle) TransferLimits(Context? ctx)
    {
        return (Limit(BinaryOption(ctx, "connect"), TransferConnect),
            Limit(BinaryOption(ctx, "idle"), TransferIdle));
    }

    internal static List<string> TransferHosts(Context? ctx)
    {
        var hosts = new List<string>();
        if (BinaryOption(ctx, "hosts") is IEnumerable<object?> given)
        {
            foreach (var host in given)
            {
                if (host is string name && name.Trim() != "")
                {
                    hosts.Add(name.Trim().ToLowerInvariant());
                }
            }
        }
        return hosts;
    }

    internal static bool IsUpload(Dictionary<string, object?>? transfer, Dictionary<string, object?>? fetchdef)
    {
        return "write".Equals(transfer?.GetValueOrDefault("direction")) ||
            fetchdef?.GetValueOrDefault("body") != null;
    }

    // The bytes a transfer moved, for a record of it; never the bytes themselves.
    internal static (string Slot, string Direction, long Bytes)? TransferMoved(Context ctx)
    {
        var transfer = TransferOf(ctx);
        if (transfer == null)
        {
            return null;
        }
        var direction = transfer.GetValueOrDefault("direction") as string ?? "";
        long bytes;
        var count = transfer.GetValueOrDefault("count");
        if (count is long or int)
        {
            bytes = Convert.ToInt64(count);
        }
        else
        {
            var body = "read" == direction ? transfer.GetValueOrDefault("bytes") : ctx.Spec?.Body;
            bytes = body switch
            {
                string text => System.Text.Encoding.UTF8.GetByteCount(text),
                byte[] data => data.LongLength,
                ReadOnlyMemory<byte> data => data.Length,
                _ => 0,
            };
        }
        return (transfer.GetValueOrDefault("slot") as string ?? "", direction, bytes);
    }

    // A capability URL on another origin is a secret from the moment it is
    // seen: the whole of it, and what its query carries.
    internal static void RegisterCapability(Context? ctx, Uri url)
    {
        if (ctx?.Utility?.CleanAdd is not { } add)
        {
            return;
        }
        add(ctx, url.AbsoluteUri);
        add(ctx, url.Authority + url.AbsolutePath + url.Query);
        if (url.Query.Length > 1)
        {
            var query = url.Query.Substring(1);
            add(ctx, query);
            foreach (var pair in query.Split('&'))
            {
                var at = pair.IndexOf('=');
                if (0 <= at && at + 1 < pair.Length)
                {
                    add(ctx, Uri.UnescapeDataString(pair.Substring(at + 1).Replace('+', ' ')));
                }
            }
        }
    }

    private static bool IsLoopback(Uri url)
    {
        return Loopback.Contains(url.Host.ToLowerInvariant());
    }

    // Why a file transfer may not take a redirect hop, or null.
    internal static string? HopRefusal(Context? ctx, Dictionary<string, object?>? transfer,
        Dictionary<string, object?>? fetchdef, Uri from, Uri to)
    {
        if (to.Scheme != Uri.UriSchemeHttp && to.Scheme != Uri.UriSchemeHttps)
        {
            return "it leaves http and https";
        }
        if (from.Scheme == Uri.UriSchemeHttps && to.Scheme == Uri.UriSchemeHttp)
        {
            return "it leaves https for http";
        }
        if (SameOrigin(from, to))
        {
            return null;
        }
        var hosts = TransferHosts(ctx);
        var listed = hosts.Contains(to.Host.ToLowerInvariant()) ||
            hosts.Contains(to.Authority.ToLowerInvariant());
        if (IsUpload(transfer, fetchdef) && !listed)
        {
            return "an upload never follows a redirect to another origin";
        }
        if (0 < hosts.Count && !listed)
        {
            return "its host is not one the binary feature's hosts option names";
        }
        if (to.Scheme == Uri.UriSchemeHttp && !listed && !(IsLoopback(from) && IsLoopback(to)))
        {
            return "another origin is reached only over https";
        }
        return null;
    }

    internal static ProjectNameError RedirectRefused(Context? ctx, int status, string why)
    {
        var message = "The file transfer was answered by a redirect (" + status +
            ") that it does not follow: " + why + ".";
        return ctx?.MakeError("binary_redirect_refused", message) ??
            new ProjectNameError("binary_redirect_refused", message, null);
    }

    // A method whose request may be sent again with the same effect, or one the
    // idempotency feature keyed.
    internal static bool IsIdempotent(Context? ctx, Dictionary<string, object?>? fetchdef)
    {
        var method = (fetchdef?.GetValueOrDefault("method") as string ?? "GET").ToUpperInvariant();
        if (Idempotent.Contains(method == "" ? "GET" : method))
        {
            return true;
        }
        var options = ctx?.Options ?? ctx?.Client?.OptionsMap();
        var name = (StructUtils.GetPath(options, StructUtils.Jt("feature", "idempotency", "header")) as string
            is { Length: > 0 } header ? header : "idempotency-key").ToLowerInvariant();
        return fetchdef?.GetValueOrDefault("headers") is Dictionary<string, object?> headers &&
            headers.Keys.Any(key => name == key.ToLowerInvariant());
    }

    // The body for another attempt: a stream only from its reopen, never a
    // stream read twice and never one buffered to make it re-sendable.
    internal static (object? Body, bool Spent) ResendBody(Dictionary<string, object?>? fetchdef)
    {
        var body = fetchdef?.GetValueOrDefault("body");
        if (body is not Stream)
        {
            return (body, false);
        }
        if (fetchdef!.GetValueOrDefault("reopen") is Func<Stream> reopen)
        {
            return (reopen(), false);
        }
        return (null, true);
    }

    internal static ProjectNameError TransferTimeout(Context? ctx, string kind, int ms)
    {
        var message = "File transfer " + ("connect" == kind
            ? "did not start within its connect timeout"
            : "moved no byte within its idle timeout") + " of " + ms + "ms";
        var err = ctx?.MakeError("timeout", message) ?? new ProjectNameError("timeout", message, null);
        err.Timeout = new Dictionary<string, object?> { ["kind"] = kind, ["ms"] = ms };
        return err;
    }

    // Runs one exchange of a file transfer under its connect and idle limits:
    // connect until the first byte moves either way (a request body chunk
    // pulled or the response headers read: HttpClient does not show the
    // connection itself), then idle between bytes, the response body
    // included. An expiry cancels the exchange and fails it with `timeout`.
    // HttpClient's own deadline is not used for a transfer.
    internal static object? TimedTransfer(Context ctx, Dictionary<string, object?> fetchdef,
        Func<Dictionary<string, object?>, object?> send)
    {
        var (connect, idle) = TransferLimits(ctx);
        if (Timed.TryGetValue(fetchdef, out _) || (0 >= connect && 0 >= idle))
        {
            return send(fetchdef);
        }

        var watch = new TransferWatch(ctx, connect, idle,
            fetchdef.GetValueOrDefault("signal") is CancellationToken caller ? caller : CancellationToken.None);

        var def = new Dictionary<string, object?>(fetchdef)
        {
            ["signal"] = watch.Token,
        };
        if (def.GetValueOrDefault("body") is Stream body)
        {
            def["body"] = new TickingStream(body, watch, false);
        }
        if (fetchdef.GetValueOrDefault("reopen") is Func<Stream> reopen)
        {
            def["reopen"] = (Func<Stream>)(() => new TickingStream(reopen(), watch, false));
        }
        Timed.AddOrUpdate(def, true);

        watch.Arm("connect");
        object? res;
        try
        {
            var task = Task.Run(() => send(def));
            Task.WaitAny(task, watch.Lapse);
            if (watch.Expired != null)
            {
                watch.Settle();
                throw watch.Expired;
            }
            res = task.GetAwaiter().GetResult();
        }
        catch (Exception) when (watch.Expired != null)
        {
            watch.Settle();
            throw watch.Expired;
        }
        catch
        {
            watch.Settle();
            throw;
        }

        if (res is not Dictionary<string, object?> answer)
        {
            watch.Settle();
            return res;
        }
        watch.Moved();

        var key = answer.GetValueOrDefault("stream") is Stream ? "stream" : "body";
        if (answer.GetValueOrDefault(key) is not Stream raw ||
            (answer.GetValueOrDefault("status") is int status && NullBodyStatus.Contains(status)))
        {
            watch.Settle();
            return answer;
        }

        return new Dictionary<string, object?>(answer)
        {
            [key] = new TickingStream(raw, watch, true),
        };
    }

    // The timer behind one timed exchange.
    private sealed class TransferWatch
    {
        private readonly Context _ctx;
        private readonly int _connect;
        private readonly int _idle;
        private readonly CancellationTokenSource _cancel = new();
        private readonly CancellationTokenRegistration _follow;
        private readonly TaskCompletionSource<bool> _lapse =
            new(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly object _lock = new();
        private Timer? _timer;
        private bool _settled;

        public volatile ProjectNameError? Expired;

        public TransferWatch(Context ctx, int connect, int idle, CancellationToken caller)
        {
            _ctx = ctx;
            _connect = connect;
            _idle = idle;
            _follow = caller.Register(() => _cancel.Cancel());
        }

        public CancellationToken Token => _cancel.Token;

        public Task Lapse => _lapse.Task;

        public void Arm(string kind)
        {
            lock (_lock)
            {
                var ms = "connect" == kind ? _connect : _idle;
                _timer?.Dispose();
                _timer = null;
                if (Expired != null || _settled || 0 >= ms)
                {
                    return;
                }
                _timer = new Timer(_ => Expire(kind, ms), null, ms, Timeout.Infinite);
            }
        }

        public void Moved() => Arm("idle");

        private void Expire(string kind, int ms)
        {
            lock (_lock)
            {
                if (Expired != null || _settled)
                {
                    return;
                }
                Expired = TransferTimeout(_ctx, kind, ms);
            }
            _cancel.Cancel();
            _lapse.TrySetResult(true);
        }

        public void Settle()
        {
            lock (_lock)
            {
                _settled = true;
                _timer?.Dispose();
                _timer = null;
            }
            _follow.Dispose();
        }
    }

    // Each chunk that passes is a byte moved; a lapse fails the read waiting
    // on it, and once lapsed the stream reads nothing more.
    private sealed class TickingStream : Stream
    {
        private readonly Stream _inner;
        private readonly TransferWatch _watch;
        private readonly bool _settles;
        private bool _done;

        public TickingStream(Stream inner, TransferWatch watch, bool settles)
        {
            _inner = inner;
            _watch = watch;
            _settles = settles;
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (_watch.Expired != null)
            {
                throw _watch.Expired;
            }
            if (_done)
            {
                return 0;
            }
            int n;
            try
            {
                var pending = _inner.ReadAsync(buffer, offset, count, _watch.Token);
                Task.WaitAny(pending, _watch.Lapse);
                if (_watch.Expired != null)
                {
                    throw _watch.Expired;
                }
                n = pending.GetAwaiter().GetResult();
            }
            catch (Exception) when (_watch.Expired != null)
            {
                Finish();
                throw _watch.Expired;
            }
            catch
            {
                Finish();
                throw;
            }
            if (0 == n)
            {
                if (_settles)
                {
                    _watch.Settle();
                }
                _done = true;
                return 0;
            }
            _watch.Moved();
            return n;
        }

        private void Finish()
        {
            _done = true;
            if (_settles)
            {
                _watch.Settle();
            }
            try
            {
                _inner.Dispose();
            }
            catch (Exception)
            {
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_settles)
                {
                    _watch.Settle();
                }
                _inner.Dispose();
            }
            base.Dispose(disposing);
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
