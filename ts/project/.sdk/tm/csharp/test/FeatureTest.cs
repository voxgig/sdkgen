// Behavioural tests for the enterprise features shipped with this SDK
// (retry, cache, rbac, telemetry, ...). Each block runs only when its
// feature is present (see Fh.HasFeature in FeatureHarness.cs, which also
// holds the Fh* pipeline harness these tests drive).
//
// This file constructs every shipped feature type by name, so it only
// compiles with the COMPLETE feature set - it is listed in the csharp
// target's `feature.fullset` and dropped when a project trims its features.

using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;

using Voxgig.Struct;
using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test;

// What a feature that lists its records on the client keeps of them: the
// records made, those kept, and its max. The default keeps a thousand.
internal static class FhMax
{
    public static readonly (int Records, int Kept, int? Max)[] Cases =
        { (3, 2, 2), (3, 0, 0), (1001, 1000, null) };

    public static Dictionary<string, object?> With(int? max, Dictionary<string, object?> options)
    {
        if (max != null)
        {
            options["max"] = max.Value;
        }
        return options;
    }

    // What the oldest record the feature still has says under a key.
    public static object? Oldest(List<Dictionary<string, object?>> records, string key)
    {
        return 0 < records.Count ? records[0][key] : null;
    }
}

// --- netsim -----------------------------------------------------------------

public class FeatureNetsimTest
{
    [Fact]
    public void KeepsTheLastMaxRecords()
    {
        if (Fh.SkipWithout("netsim")) return;
        foreach (var (records, kept, max) in FhMax.Cases)
        {
            var f = new NetsimFeature();
            var h = Fh.Make(null, (f, FhMax.With(max, new Dictionary<string, object?>
            {
                ["errorTimes"] = 1,
                ["failTimes"] = 2,
            })));
            for (var n = 0; n < records; n++)
            {
                h.Op(new FhOpSpec { Op = "load" });
            }
            Assert.Equal((records, kept), (f.Calls, f.Applied.Count));
            Assert.Equal(0 < kept ? (object)503 : null, FhMax.Oldest(f.Applied, "failStatus"));
        }
    }

    [Fact]
    public void FixedLatencyThenDelegate()
    {
        if (Fh.SkipWithout("netsim")) return;
        var clock = new FhClock();
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["latency"] = 250,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        var res = h.Op(new FhOpSpec
        {
            Op = "load",
            Ctrl = new Dictionary<string, object?>
            {
                ["explain"] = new Dictionary<string, object?>(),
            },
        });
        Assert.True(res.Ok, $"expected ok, got err: {res.Err}");
        Assert.Equal(250, clock.T);
        Assert.Equal(1, f.Calls);
    }

    [Fact]
    public void RangedLatencyInMinMax()
    {
        if (Fh.SkipWithout("netsim")) return;
        var clock = new FhClock();
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["latency"] = new Dictionary<string, object?> { ["min"] = 100, ["max"] = 300 },
            ["seed"] = 7,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.True(clock.T >= 100 && clock.T < 300,
            $"expected latency in [100,300), got {clock.T}");
    }

    [Fact]
    public void EqualMinMaxLatencyExact()
    {
        if (Fh.SkipWithout("netsim")) return;
        var clock = new FhClock();
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["latency"] = new Dictionary<string, object?> { ["min"] = 50, ["max"] = 50 },
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(50, clock.T);
    }

    [Fact]
    public void FailTimesReturnsRetryableStatus()
    {
        if (Fh.SkipWithout("netsim")) return;
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["failTimes"] = 2,
            ["failStatus"] = 503,
        }));
        Assert.Equal(503, h.Op(new FhOpSpec { Op = "load" }).Result!.Status);
        Assert.Equal(503, h.Op(new FhOpSpec { Op = "load" }).Result!.Status);
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected third call to succeed, got err: {res.Err}");
    }

    [Fact]
    public void FailEveryFailsEveryNth()
    {
        if (Fh.SkipWithout("netsim")) return;
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["failEvery"] = 2 }));
        Assert.True(h.Op(new FhOpSpec { Op = "load" }).Ok, "call 1 should succeed");
        Assert.False(h.Op(new FhOpSpec { Op = "load" }).Ok, "call 2 should fail");
        Assert.True(h.Op(new FhOpSpec { Op = "load" }).Ok, "call 3 should succeed");
    }

    [Fact]
    public void FailRateWithSeedDeterministic()
    {
        if (Fh.SkipWithout("netsim")) return;
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["failRate"] = 1,
            ["seed"] = 5,
        }));
        Assert.False(h.Op(new FhOpSpec { Op = "load" }).Ok, "expected deterministic failure");
    }

    [Fact]
    public void ErrorTimesConnectionError()
    {
        if (Fh.SkipWithout("netsim")) return;
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["errorTimes"] = 1 }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("netsim_conn", Fh.ErrCode(res.Err));
    }

    [Fact]
    public void OfflineFailsEveryCall()
    {
        if (Fh.SkipWithout("netsim")) return;
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["offline"] = true }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("netsim_offline", Fh.ErrCode(res.Err));
    }

    [Fact]
    public void RateLimitTimes429RetryAfter()
    {
        if (Fh.SkipWithout("netsim")) return;
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["rateLimitTimes"] = 1,
            ["retryAfter"] = 3,
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(429, res.Result!.Status);
        Assert.Equal("3", res.Result.Headers["retry-after"]);
    }

    [Fact]
    public void InactiveDoesNotWrap()
    {
        if (Fh.SkipWithout("netsim")) return;
        var f = new NetsimFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["active"] = false,
            ["offline"] = true,
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"inactive netsim must not simulate: {res.Err}");
        Assert.Equal(0, f.Calls);
    }

    // Faults inside a body: abcdefghij served in chunks of 5.
    private sealed class Chunked : Stream
    {
        private readonly byte[] _all = Encoding.ASCII.GetBytes("abcdefghij");
        private int _at;

        public override int Read(byte[] buffer, int offset, int count)
        {
            var n = Math.Min(Math.Min(count, 5), _all.Length - _at);
            Array.Copy(_all, _at, buffer, offset, n);
            _at += n;
            return n;
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => _at; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private static (FhHarness H, List<int> Slept) Faulted(Dictionary<string, object?> body, int status = 200,
        bool bodied = true)
    {
        var slept = new List<int>();
        FetcherFunc server = (_, _, _) => new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = "OK",
            ["headers"] = new Dictionary<string, object?>(),
            ["body"] = bodied ? new Chunked() : null,
        };
        var h = Fh.Make(server, (new NetsimFeature(), new Dictionary<string, object?>
        {
            ["body"] = body,
            ["sleep"] = (Action<int>)slept.Add,
        }));
        return (h, slept);
    }

    private static Dictionary<string, object?> Fetched(FhHarness h, bool transfer = true)
    {
        var def = new Dictionary<string, object?>
        {
            ["method"] = "GET",
            ["headers"] = new Dictionary<string, object?>(),
        };
        if (transfer)
        {
            def["transfer"] = new Dictionary<string, object?> { ["direction"] = "read", ["slot"] = "f" };
        }
        return (Dictionary<string, object?>)h.Utility.Fetcher(h.Rootctx, "http://api.test/f", def)!;
    }

    // What a body reads, and the code it fails with, if any.
    private static (string Text, string? Code) Drained(Dictionary<string, object?> answer)
    {
        var got = new MemoryStream();
        if (answer.GetValueOrDefault("body") is not Stream body)
        {
            return ("", null);
        }
        var buf = new byte[64];
        try
        {
            for (var n = body.Read(buf, 0, buf.Length); 0 < n; n = body.Read(buf, 0, buf.Length))
            {
                got.Write(buf, 0, n);
            }
        }
        catch (Exception err)
        {
            return (Encoding.Latin1.GetString(got.ToArray()), Fh.ErrCode(err));
        }
        return (Encoding.Latin1.GetString(got.ToArray()), null);
    }

    private static Dictionary<string, object?> Fault(string kind, params (string, object?)[] fields)
    {
        var fault = new Dictionary<string, object?>();
        foreach (var (k, v) in fields)
        {
            fault[k] = v;
        }
        return new Dictionary<string, object?> { [kind] = fault };
    }

    [Fact]
    public void BodyCutFailsAfterItsBytesOnce()
    {
        if (Fh.SkipWithout("netsim")) return;
        var (h, _) = Faulted(Fault("cut", ("after", 4), ("times", 1)));
        var first = Fetched(h);
        Assert.Equal(200, first["status"]);
        Assert.Equal(("abcd", "netsim_cut"), Drained(first));
        Assert.Equal(("abcdefghij", (string?)null), Drained(Fetched(h)));
    }

    [Fact]
    public void BodyCorruptFlipsItsByteForItsTimes()
    {
        if (Fh.SkipWithout("netsim")) return;
        var (h, _) = Faulted(Fault("corrupt", ("at", 6), ("times", 2)));
        var flipped = "abcdef" + (char)('g' ^ 0xff) + "hij";
        Assert.Equal((flipped, (string?)null), Drained(Fetched(h)));
        Assert.Equal((flipped, (string?)null), Drained(Fetched(h)));
        Assert.Equal(("abcdefghij", (string?)null), Drained(Fetched(h)));
    }

    [Fact]
    public void BodyStallWaitsThroughTheInjectedSleep()
    {
        if (Fh.SkipWithout("netsim")) return;
        var (h, slept) = Faulted(Fault("stall", ("after", 3), ("ms", 250)));
        Assert.Equal(("abcdefghij", (string?)null), Drained(Fetched(h)));
        Assert.Equal(new List<int> { 250 }, slept);
    }

    [Fact]
    public void BodyFaultLeavesAnErrorAnswerABodilessOneAndARecordRequestAlone()
    {
        if (Fh.SkipWithout("netsim")) return;
        var cut = Fault("cut", ("after", 1), ("times", -1));
        Assert.Equal(("abcdefghij", (string?)null), Drained(Fetched(Faulted(cut, 404).H)));
        var bare = Fetched(Faulted(cut, 200, false).H);
        Assert.Null(bare["body"]);
        var (h, _) = Faulted(cut);
        Assert.Equal(("abcdefghij", (string?)null), Drained(Fetched(h, false)));
        Assert.Equal(("a", "netsim_cut"), Drained(Fetched(h)));
        Assert.Equal(("abcdefghij", (string?)null), Drained(Fetched(h)));
    }
}

// --- retry ------------------------------------------------------------------

public class FeatureRetryTest
{
    [Fact]
    public void RetriesTransientThenSucceeds()
    {
        if (Fh.SkipWithout("retry", "netsim")) return;
        var clock = new FhClock();
        var rf = new RetryFeature();
        var h = Fh.Make(null,
            (new NetsimFeature(), new Dictionary<string, object?>
            {
                ["failTimes"] = 2,
                ["failStatus"] = 503,
            }),
            (rf, new Dictionary<string, object?>
            {
                ["retries"] = 3,
                ["minDelay"] = 10,
                ["jitter"] = false,
                ["sleep"] = (Action<int>)clock.Sleep,
            }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success after retries: {res.Err}");
        Assert.Equal(2, rf.Attempts);
    }

    [Fact]
    public void GivesUpAfterBudget()
    {
        if (Fh.SkipWithout("retry", "netsim")) return;
        var clock = new FhClock();
        var rf = new RetryFeature();
        var h = Fh.Make(null,
            (new NetsimFeature(), new Dictionary<string, object?>
            {
                ["failTimes"] = 9,
                ["failStatus"] = 500,
            }),
            (rf, new Dictionary<string, object?>
            {
                ["retries"] = 2,
                ["minDelay"] = 1,
                ["jitter"] = false,
                ["sleep"] = (Action<int>)clock.Sleep,
            }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(500, res.Result!.Status);
    }

    [Fact]
    public void KeepsTheLastMaxRecords()
    {
        if (Fh.SkipWithout("retry")) return;
        foreach (var (records, kept, max) in FhMax.Cases)
        {
            var clock = new FhClock();
            var rec = new FhRecorder
            {
                Reply = (n, _) => Fh.Response(n <= records ? 503 : 200, new Dictionary<string, object?>(), null),
            };
            var f = new RetryFeature();
            var h = Fh.Make(rec.Fetch, (f, FhMax.With(max, new Dictionary<string, object?>
            {
                ["retries"] = records,
                ["minDelay"] = 1,
                ["factor"] = 1,
                ["jitter"] = false,
                ["sleep"] = (Action<int>)clock.Sleep,
            })));
            var res = h.Op(new FhOpSpec { Op = "load" });
            Assert.True(res.Ok, $"expected success after {records} retries: {res.Err}");
            Assert.Equal((records, kept), (f.Attempts, f.Retries.Count));
            Assert.Equal(0 < kept ? (object)2 : null, FhMax.Oldest(f.Retries, "attempt"));
        }
    }

    [Fact]
    public void DoesNotRetryNonRetryableStatus()
    {
        if (Fh.SkipWithout("retry")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(404, null, null),
        };
        var h = Fh.Make(rec.Fetch, (new RetryFeature(), new Dictionary<string, object?>
        {
            ["retries"] = 3,
            ["minDelay"] = 0,
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Single(rec.Calls);
    }

    [Fact]
    public void RetriesTransportErrorThenReturnsIt()
    {
        if (Fh.SkipWithout("retry")) return;
        var clock = new FhClock();
        var n = 0;
        FetcherFunc server = (ctx, _, _) =>
        {
            n++;
            throw ctx.MakeError("boom", "boom");
        };
        var h = Fh.Make(server, (new RetryFeature(), new Dictionary<string, object?>
        {
            ["retries"] = 2,
            ["minDelay"] = 1,
            ["jitter"] = false,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.False(res.Ok, "expected failure");
        Assert.Equal(3, n);
    }

    [Fact]
    public void ARefusalOfTheSdksOwnIsNotRepeatedAFailureIs()
    {
        if (Fh.SkipWithout("retry")) return;
        foreach (var code in new[] { "fetch_getonly_block", "fetch_tls", "hmac_secret", "request_aborted" })
        {
            Assert.Equal($"{code}: 1 sent, 0 records, 0 ms", Retried(code));
        }
        foreach (var code in new string?[] { "timeout", "netsim_conn", null })
        {
            Assert.Equal($"{code}: 3 sent, 2 records, 3 ms", Retried(code));
        }
    }

    [Fact]
    public void AFingerprintThatIsNoneIsRefusedOnce()
    {
        if (Fh.SkipWithout("retry")) return;
        var clock = new FhClock();
        var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = "https://127.0.0.1:1",
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["tls"] = new Dictionary<string, object?> { ["fingerprint"] = "none" },
            ["feature"] = new Dictionary<string, object?>
            {
                ["retry"] = new Dictionary<string, object?> { ["active"] = true, ["sleep"] = (Action<int>)clock.Sleep },
            },
        }));
        var ctx = client.GetUtility().MakeContext(new Dictionary<string, object?> { ["opname"] = "load" },
            client.GetRootCtx());
        var err = Assert.ThrowsAny<ProjectNameError>(() => client.GetUtility().Fetcher(ctx, "https://127.0.0.1:1/w",
            new Dictionary<string, object?> { ["method"] = "GET", ["headers"] = new Dictionary<string, object?>() }));
        Assert.Equal("fetch_tls after 0 ms", $"{err.Code} after {clock.T} ms");
    }

    // What a call with retry on does where the transport fails with `code`.
    private static string Retried(string? code)
    {
        var clock = new FhClock();
        var rf = new RetryFeature();
        var n = 0;
        FetcherFunc server = (ctx, _, _) =>
        {
            n++;
            if (code == null)
            {
                throw new InvalidOperationException("no answer");
            }
            throw ctx.MakeError(code, "no answer");
        };
        var h = Fh.Make(server, (rf, new Dictionary<string, object?>
        {
            ["retries"] = 2,
            ["minDelay"] = 1,
            ["jitter"] = false,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        Assert.False(h.Op(new FhOpSpec { Op = "load" }).Ok, "expected failure");
        return $"{code}: {n} sent, {rf.Retries.Count} records, {clock.T} ms";
    }

    [Fact]
    public void TheRecordMasksASecretItsErrorQuotes()
    {
        if (Fh.SkipWithout("retry")) return;
        const string secret = "sk-retry-secret-0123456789";
        FetcherFunc server = (_, url, _) =>
            throw new InvalidOperationException("no answer from " + url + "?key=" + secret);
        var rf = new RetryFeature();
        var h = Fh.Make(server, (rf, new Dictionary<string, object?>
        {
            ["retries"] = 1,
            ["minDelay"] = 0,
        }));
        h.Utility.CleanAdd(h.Rootctx, secret);
        h.Op(new FhOpSpec { Op = "load" });
        Assert.EndsWith("?key=[redacted]", rf.Retries[0]["error"] as string);
    }

    [Fact]
    public void RetriesNullTransportResult()
    {
        if (Fh.SkipWithout("retry")) return;
        var n = 0;
        FetcherFunc server = (_, _, _) =>
        {
            n++;
            if (n < 2)
            {
                return null;
            }
            return Fh.Response(200, new Dictionary<string, object?> { ["ok"] = true }, null);
        };
        var h = Fh.Make(server, (new RetryFeature(), new Dictionary<string, object?>
        {
            ["retries"] = 3,
            ["minDelay"] = 0,
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success, got {res.Err}");
        Assert.Equal(2, n);
    }

    [Fact]
    public void HonoursServerRetryAfter()
    {
        if (Fh.SkipWithout("retry", "netsim")) return;
        var clock = new FhClock();
        var h = Fh.Make(null,
            (new NetsimFeature(), new Dictionary<string, object?>
            {
                ["rateLimitTimes"] = 1,
                ["retryAfter"] = 2,
            }),
            (new RetryFeature(), new Dictionary<string, object?>
            {
                ["retries"] = 2,
                ["minDelay"] = 10,
                ["maxDelay"] = 60000,
                ["jitter"] = false,
                ["sleep"] = (Action<int>)clock.Sleep,
            }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success: {res.Err}");
        Assert.Equal(2000, clock.T);
    }

    [Fact]
    public void InactiveDoesNotWrap()
    {
        if (Fh.SkipWithout("retry")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(503, null, null),
        };
        var h = Fh.Make(rec.Fetch,
            (new RetryFeature(), new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Single(rec.Calls);
    }

    [Fact]
    public void AnAnswerRetryTriesAgainAfterIsLetGoOnce()
    {
        if (Fh.SkipWithout("retry")) return;
        var clock = new FhClock();
        var bodies = new List<FhLetGo>();
        FetcherFunc server = (_, _, _) =>
        {
            bodies.Add(new FhLetGo());
            return Fh.Held(bodies.Count < 3 ? 503 : 200, bodies[^1]);
        };
        var h = Fh.Make(server, (new RetryFeature(), new Dictionary<string, object?>
        {
            ["retries"] = 3,
            ["minDelay"] = 1,
            ["jitter"] = false,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success after retries: {res.Err}");
        Assert.Equal(new[] { 1, 1, 0 }, bodies.Select(body => body.Count).ToArray());
    }

    [Fact]
    public void AnAnswerASpentStreamIsNotSentAgainForIsLetGoOnce()
    {
        if (Fh.SkipWithout("retry")) return;
        var body = new FhLetGo();
        var h = Fh.Make((_, _, _) => Fh.Held(503, body), (new RetryFeature(),
            new Dictionary<string, object?> { ["retries"] = 3, ["minDelay"] = 0 }));
        var err = Assert.Throws<ProjectNameError>(() => h.Utility.Fetcher(h.Rootctx, "http://api.test/x",
            new Dictionary<string, object?>
            {
                ["method"] = "PUT",
                ["headers"] = new Dictionary<string, object?>(),
                ["body"] = new MemoryStream(new byte[] { 1 }),
            }));
        Assert.Equal("binary_source_spent", err.Code);
        Assert.Equal(1, body.Count);
    }

    [Fact]
    public void AnAnswerInHandWhenTheWaitIsAbortedIsLetGoOnce()
    {
        if (Fh.SkipWithout("retry")) return;
        var body = new FhLetGo();
        var caller = new CancellationTokenSource();
        var h = Fh.Make((_, _, _) => Fh.Held(503, body), (new RetryFeature(), new Dictionary<string, object?>
        {
            ["retries"] = 3,
            ["minDelay"] = 1,
            ["jitter"] = false,
            ["sleep"] = (Action<int>)(_ => caller.Cancel()),
        }));
        var err = Assert.Throws<ProjectNameError>(() => h.Utility.Fetcher(h.Rootctx, "http://api.test/widget",
            new Dictionary<string, object?> { ["method"] = "GET", ["signal"] = caller.Token }));
        Assert.Equal("request_aborted", err.Code);
        Assert.Equal(1, body.Count);
    }
}

// --- timeout ----------------------------------------------------------------

public class FeatureTimeoutTest
{
    [Fact]
    public void SlowRequestTimesOut()
    {
        if (Fh.SkipWithout("timeout")) return;
        FetcherFunc server = (_, _, _) =>
        {
            Thread.Sleep(60);
            return Fh.Response(200, new Dictionary<string, object?> { ["ok"] = true }, null);
        };
        var f = new TimeoutFeature();
        var h = Fh.Make(server, (f, new Dictionary<string, object?> { ["ms"] = 10 }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("timeout", Fh.ErrCode(res.Err));
        Assert.Equal(1, f.Count);
    }

    // The deadline runs from the request's start, not from the wait: a response
    // that arrives after it is a timeout even when the caller only looks once it
    // is complete. The clock stands at the start for the caller and 300 ms
    // later for the worker.
    [Fact]
    public void LateResponseTimesOutHoweverLateTheCallerLooks()
    {
        if (Fh.SkipWithout("timeout")) return;
        var f = new TimeoutFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["ms"] = 20, ["now"] = WorkerClock(300L) }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("timeout", Fh.ErrCode(res.Err));
        Assert.Equal(1, f.Count);
    }

    // A transport failure after the deadline is a timeout too, not the failure.
    [Fact]
    public void LateFailureTimesOut()
    {
        if (Fh.SkipWithout("timeout")) return;
        var f = new TimeoutFeature();
        var h = Fh.Make((ctx, url, fetchdef) => throw new InvalidOperationException("socket closed"),
            (f, new Dictionary<string, object?> { ["ms"] = 20, ["now"] = WorkerClock(300L) }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("timeout", Fh.ErrCode(res.Err));
        Assert.Equal(1, f.Count);
    }

    // What runs beneath a deadline ends with it: its request, whose connection the
    // far end then loses, and a retry, which would ask again for a call that has
    // its answer.
    [Fact]
    public void ADeadlineEndsTheRequestAndTheRetryBeneathIt()
    {
        if (Fh.SkipWithout("timeout", "retry")) return;
        var asked = 0;
        using var gone = new ManualResetEventSlim();
        var mute = new TcpListener(IPAddress.Loopback, 0);
        mute.Start();
        new Thread(() =>
        {
            try
            {
                while (true)
                {
                    using var conn = mute.AcceptSocket();
                    Interlocked.Increment(ref asked);
                    while (0 < conn.Receive(new byte[4096]))
                    {
                    }
                    gone.Set();
                }
            }
            catch (SocketException)
            {
                gone.Set();
            }
        }) { IsBackground = true }.Start();
        var url = "http://" + mute.LocalEndpoint + "/mute";
        var h = Fh.Make((ctx, _, def) => SdkUtility.DefaultHttpFetch(url, def, ctx, null),
            (new RetryFeature(), new Dictionary<string, object?> { ["minDelay"] = 1, ["jitter"] = false }),
            (new TimeoutFeature(), new Dictionary<string, object?> { ["ms"] = 300 }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("timeout", Fh.ErrCode(res.Err));
        Assert.True(gone.Wait(20000), "the far end still holds the connection");
        Thread.Sleep(200);
        Assert.Equal(1, asked);
        mute.Stop();
    }

    // An answer no one waits for any more is let go, now or when it lands: one
    // late by the clock, one after the deadline, one after the caller's cancel,
    // each from a transport that does not heed the cancel.
    [Fact]
    public void AnAnswerThatComesTooLateIsLetGoOnce()
    {
        if (Fh.SkipWithout("timeout")) return;
        var shapes = new Dictionary<string, int>();
        foreach (var shape in new[] { "late by the clock", "after the deadline", "after the cancel" })
        {
            var body = new FhLetGo();
            var caller = new CancellationTokenSource();
            var returned = new ManualResetEventSlim();
            var opts = "late by the clock" == shape
                ? new Dictionary<string, object?> { ["ms"] = 20, ["now"] = WorkerClock(300L) }
                : new Dictionary<string, object?> { ["ms"] = "after the deadline" == shape ? 10 : 2000 };
            var h = Fh.Make((_, _, _) =>
            {
                if ("after the cancel" == shape)
                {
                    caller.Cancel();
                }
                if ("late by the clock" != shape)
                {
                    returned.Wait(TimeSpan.FromSeconds(5));
                }
                return Fh.Held(200, body);
            }, (new TimeoutFeature(), opts));
            Exception? err = null;
            try
            {
                h.Utility.Fetcher(h.Rootctx, "http://api.test/widget",
                    new Dictionary<string, object?> { ["method"] = "GET", ["signal"] = caller.Token });
            }
            catch (Exception e)
            {
                err = e;
            }
            returned.Set();
            Assert.Equal("after the cancel" == shape ? "request_aborted" : "timeout", Fh.ErrCode(err));
            for (var i = 0; i < 200 && 0 == body.Count; i++)
            {
                Thread.Sleep(5);
            }
            shapes[shape] = body.Count;
        }
        Assert.Equal(new Dictionary<string, int>
        {
            ["late by the clock"] = 1,
            ["after the deadline"] = 1,
            ["after the cancel"] = 1,
        }, shapes);
    }

    // A clock standing at 0 for the calling thread and at later for any other.
    private static Func<long> WorkerClock(long later)
    {
        var caller = Thread.CurrentThread.ManagedThreadId;
        return () => Thread.CurrentThread.ManagedThreadId == caller ? 0L : later;
    }

    [Fact]
    public void FastRequestPasses()
    {
        if (Fh.SkipWithout("timeout")) return;
        var h = Fh.Make(null,
            (new TimeoutFeature(), new Dictionary<string, object?> { ["ms"] = 1000 }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success: {res.Err}");
    }

    [Fact]
    public void MsZeroDisables()
    {
        if (Fh.SkipWithout("timeout")) return;
        var h = Fh.Make(null,
            (new TimeoutFeature(), new Dictionary<string, object?> { ["ms"] = 0 }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success: {res.Err}");
    }

    // Many cultures write 1.25 as 1,25, and read 1.25 as 125.
    [Fact]
    public void CostFractionsHaveAPoint()
    {
        if (Fh.SkipWithout("cost")) return;
        FetcherFunc server = (_, _, _) => Fh.Response(200, new Dictionary<string, object?> { ["ok"] = true },
            new Dictionary<string, object?> { ["x-cost"] = "1.25" });
        var h = Fh.Make(server, (new CostFeature(), new Dictionary<string, object?>
        {
            ["header"] = "x-cost", ["perUnit"] = 1, ["budget"] = 2.5, ["onBudget"] = "deny",
        }));
        var was = System.Globalization.CultureInfo.CurrentCulture;
        // Made by hand, since a machine without ICU knows no culture by name.
        var comma = (System.Globalization.CultureInfo)System.Globalization.CultureInfo.InvariantCulture.Clone();
        comma.NumberFormat.NumberDecimalSeparator = ",";
        comma.NumberFormat.NumberGroupSeparator = ".";
        try
        {
            System.Globalization.CultureInfo.CurrentCulture = comma;
            h.Op(new FhOpSpec { Op = "load" });
            h.Op(new FhOpSpec { Op = "load" });
            var res = h.Op(new FhOpSpec { Op = "load" });
            Assert.Equal("cost_budget", Fh.ErrCode(res.Err));
            Assert.Contains("Cost budget of 2.5 USD is spent (2.5 USD used)", res.Err!.Message);
        }
        finally
        {
            System.Globalization.CultureInfo.CurrentCulture = was;
        }
    }

    // The attempt the deadline gave up on is priced with no answer to read.
    [Fact]
    public void CostNamesTheSourceOfAnAnsweredAttempt()
    {
        if (Fh.SkipWithout("timeout", "cost", "retry")) return;
        var release = new ManualResetEventSlim();
        var sent = 0;
        FetcherFunc server = (_, _, _) =>
        {
            if (1 == Interlocked.Increment(ref sent))
            {
                release.Wait();
            }
            return Fh.Response(200, new Dictionary<string, object?> { ["ok"] = true },
                new Dictionary<string, object?> { ["x-cost"] = "2" });
        };
        var f = new CostFeature();
        var h = Fh.Make(server,
            (f, new Dictionary<string, object?> { ["header"] = "x-cost", ["perUnit"] = 1, ["unit"] = 5 }),
            (new TimeoutFeature(), new Dictionary<string, object?> { ["ms"] = 250 }),
            (new RetryFeature(), new Dictionary<string, object?> { ["retries"] = 1, ["minDelay"] = 0 }));
        try
        {
            var res = h.Op(new FhOpSpec { Op = "load" });
            Assert.True(res.Ok, $"expected the second attempt to answer: {res.Err}");
            Assert.Equal(("header", 7.0, 2), (f.Last!.Source, f.Last.Amount, f.Last.Attempts));
        }
        finally
        {
            release.Set();
        }
    }

    [Fact]
    public void InactiveDoesNotWrap()
    {
        if (Fh.SkipWithout("timeout")) return;
        var h = Fh.Make(null,
            (new TimeoutFeature(), new Dictionary<string, object?> { ["active"] = false }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success: {res.Err}");
    }
}

// The headers of an answer come at once and its body later: the deadline and
// the caller's cancel hold until the body has been read.
public class FeatureTimeoutBodyTest
{
    private static readonly string Fill = new('x', 20);

    // A worker whose attempt the deadline gave up keeps its thread until the
    // transport returns. The pool adds one at a time beyond its minimum, too
    // slowly for the deadlines here.
    static FeatureTimeoutBodyTest() => ThreadPool.SetMinThreads(64, 64);

    private static Dictionary<string, object?> Map(params (string Name, object? Value)[] entries) =>
        entries.ToDictionary(entry => entry.Name, entry => entry.Value);

    // An answer, what its point declares, and the body the pipeline gives.
    private sealed record Kind(string Name, int Status, string Type, string Text,
        Dictionary<string, object?> Response, Dictionary<string, object?> Body)
    {
        // A transport of the caller's that answers so.
        public (string, object?) Answers(params (string Name, object? Value)[] more)
        {
            var res = Map(("status", Status), ("statusText", "OK"), ("headers", Map(("content-type", Type))));
            foreach (var (name, value) in more)
            {
                res[name] = value;
            }
            Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch = (_, _) => res;
            return ("system", Map(("fetch", fetch)));
        }

        // One request through the pipeline's own steps, under a deadline of ms.
        public Result Read(int ms, string url, CancellationToken signal,
            params (string Name, object? Value)[] more)
        {
            var opts = Map(("base", url), ("auth", Map(("active", false))),
                ("feature", Map(("retry", Map(("active", false))),
                    ("timeout", Map(("active", true), ("ms", ms))))));
            foreach (var (name, value) in more)
            {
                opts[name] = value;
            }
            var client = new ProjectNameSDK(TestRunner.AtPath(opts));
            var utility = client.GetUtility();
            var ctx = utility.MakeContext(Map(("opname", "load"), ("ctrl", Map(("signal", signal)))),
                client.GetRootCtx());
            ctx.Op = new Operation(Map(("name", "load")));
            ctx.Point = Map(("response", Response), ("transform", Map(("res", "`body`"))));
            ctx.Spec = new Spec(Map(("base", url), ("path", "thing"), ("method", "GET"),
                ("headers", Map()), ("step", "s")));
            utility.MakeRequest(ctx);
            utility.MakeResponse(ctx);
            return ctx.Result!;
        }
    }

    private static readonly Kind Json = new("a JSON body", 200, "application/json",
        "{\"id\":\"" + Fill + "\"}", Map(("kind", "json")), Map(("id", Fill)));
    private static readonly Kind Text = new("a declared text", 200, "text/csv", Fill,
        Map(("kind", "raw"), ("media", "text/csv")), Map(("$body", Fill)));
    private static readonly Kind Events = new("an event stream", 200, "text/event-stream", Fill,
        Map(("kind", "json")), Map(("$body", Fill)));
    private static readonly Kind Failed = new("a file point's error", 500, "application/json",
        "{\"why\":\"" + Fill + "\"}", Map(("kind", "raw"), ("media", "image/png"), ("binary", true)),
        Map(("why", Fill)));

    // The kinds this SDK reads: a declared text only where an operation answers
    // one. The request made first loads the client, which outlasts a deadline.
    private static List<Kind> Kinds()
    {
        using var server = new SlowServer(_ => (Json, 1, 0));
        Json.Read(20000, server.Url, default);
        var codec = new ProjectNameSDK(TestRunner.AtPath(Map(("base", server.Url), ("auth", Map(("active", false))))))
            .GetUtility().Codec;
        return codec?.GetValueOrDefault("raw") == null ? new() { Json, Events, Failed }
            : new() { Json, Text, Events, Failed };
    }

    // The declared text, or the event stream where this SDK reads no other.
    private static Kind AText() => Kinds().Contains(Text) ? Text : Events;

    // Answers each request with the text of a kind in parts, one at once and
    // one every ms.
    private sealed class SlowServer : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly Func<int, (Kind Kind, int Parts, int Ms)> _answer;
        public readonly string Url;
        public int Sent;

        public SlowServer(Func<int, (Kind Kind, int Parts, int Ms)> answer)
        {
            _answer = answer;
            _listener.Start();
            Url = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            Task.Run(Serve);
        }

        public void Dispose() => _listener.Stop();

        private async Task Serve()
        {
            while (true)
            {
                TcpClient conn;
                try
                {
                    conn = await _listener.AcceptTcpClientAsync();
                }
                catch (Exception)
                {
                    return;
                }
                _ = Task.Run(() => Handle(conn));
            }
        }

        private async Task Handle(TcpClient conn)
        {
            using var held = conn;
            try
            {
                var stream = conn.GetStream();
                var head = new StreamReader(stream);
                var line = await head.ReadLineAsync();
                while (line is { Length: > 0 })
                {
                    line = await head.ReadLineAsync();
                }
                if (line == null)
                {
                    return;
                }
                var (kind, parts, ms) = _answer(Interlocked.Increment(ref Sent));
                await stream.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 " + kind.Status +
                    " OK\r\ncontent-type: " + kind.Type + "\r\nconnection: close\r\n\r\n"));
                foreach (var part in kind.Text.Chunk((kind.Text.Length + parts - 1) / parts))
                {
                    await stream.WriteAsync(Encoding.ASCII.GetBytes(part));
                    await Task.Delay(ms);
                }
            }
            catch (Exception)
            {
                // The client left.
            }
        }
    }

    // Gives its bytes, then ends, fails, or blocks until it is let go.
    private sealed class Source : MemoryStream
    {
        private readonly Exception? _after;
        private readonly ManualResetEventSlim? _shut;
        private int _released;
        public int Sent;

        public Source(string text, Exception? after = null, bool blocks = false)
            : base(Encoding.UTF8.GetBytes(text))
        {
            _after = after;
            _shut = blocks ? new ManualResetEventSlim() : null;
        }

        public int Released => Volatile.Read(ref _released);

        public override int Read(byte[] buffer, int offset, int count)
        {
            var n = Sent < Capacity ? base.Read(buffer, offset, count) : 0;
            Sent += n;
            if (0 == n)
            {
                _shut?.Wait(TimeSpan.FromSeconds(3));
            }
            return 0 == n && _after != null ? throw _after : n;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                Interlocked.Increment(ref _released);
                _shut?.Set();
            }
            base.Dispose(disposing);
        }
    }

    [Fact]
    public void ABodyThatComesBeforeTheDeadlineIsReadAsEver()
    {
        if (Fh.SkipWithout("timeout")) return;
        foreach (var kind in Kinds())
        {
            using var server = new SlowServer(_ => (kind, 5, 5));
            var result = kind.Read(20000, server.Url, default);
            Assert.True((400 <= kind.Status) == (result.Err != null), kind.Name + ": " + result.Err);
            Assert.Equal(kind.Body, Assert.IsType<Dictionary<string, object?>>(result.Body));
        }
    }

    [Fact]
    public void ABodyThatStallsOrTricklesFailsAtTheDeadline()
    {
        if (Fh.SkipWithout("timeout")) return;
        foreach (var kind in Kinds())
        {
            foreach (var (parts, ms) in new[] { (2, 3000), (20, 20) })
            {
                using var server = new SlowServer(_ => (kind, parts, ms));
                var watch = System.Diagnostics.Stopwatch.StartNew();
                var result = kind.Read(100, server.Url, default);
                Assert.True("timeout" == Fh.ErrCode(result.Err) && watch.ElapsedMilliseconds < 2000,
                    $"{kind.Name} in {parts} parts: got {result.Err} after {watch.ElapsedMilliseconds} ms");
            }
        }
    }

    [Fact]
    public void ABodyUnderWayEndsAtTheCallersCancel()
    {
        if (Fh.SkipWithout("timeout")) return;
        foreach (var kind in Kinds())
        {
            using var server = new SlowServer(_ => (kind, 2, 3000));
            using var caller = new CancellationTokenSource(150);
            var result = kind.Read(20000, server.Url, caller.Token);
            Assert.True("request_aborted" == Fh.ErrCode(result.Err), kind.Name + ": " + result.Err);
        }
    }

    [Fact]
    public void ATransportWhoseAnswerReadsItsBodyLateIsHeldToTheDeadline()
    {
        if (Fh.SkipWithout("timeout")) return;
        Func<object?> late = () =>
        {
            Thread.Sleep(1000);
            return null;
        };
        foreach (var kind in new[] { Json, Failed })
        {
            var result = kind.Read(20, "http://h", default, kind.Answers(("body", "late"), ("json", late)));
            Assert.True("timeout" == Fh.ErrCode(result.Err), kind.Name + ": " + result.Err);
        }
    }

    [Fact]
    public void AnAnswerIsLetGoOnceWhetherTheDeadlineGivesItUpOrItIsRead()
    {
        if (Fh.SkipWithout("timeout")) return;
        foreach (var kind in Kinds().Where(kind => Json != kind))
        {
            foreach (var late in new[] { true, false })
            {
                var body = new Source(late ? kind.Text.Substring(0, 5) : kind.Text, blocks: late);
                var result = kind.Read(late ? 20 : 20000, "http://h", default,
                    kind.Answers(("body", body), ("stream", body)));
                for (var i = 0; i < 200 && 0 == body.Released; i++)
                {
                    Thread.Sleep(5);
                }
                Thread.Sleep(10);
                var code = late ? "timeout" : 400 <= kind.Status ? "request_status" : "";
                Assert.True(code == Fh.ErrCode(result.Err) && 1 == body.Released,
                    $"{kind.Name}, late {late}: got {result.Err}, let go {body.Released} time(s)");
            }
        }
    }

    [Fact]
    public void ABodyThatBreaksOffKeepsItsError()
    {
        if (Fh.SkipWithout("timeout")) return;
        var text = AText();
        var cut = new InvalidOperationException("cut");
        var result = text.Read(20000, "http://h", default, text.Answers(("body", new Source("x", cut))));
        Assert.Equal("response_body_read", Fh.ErrCode(result.Err));
        Assert.Same(cut, Assert.IsType<ProjectNameError>(result.Err).Cause);
    }

    // A long text stops at the bound, and a file is not the pipeline's to read.
    [Fact]
    public void ABodyIsReadNoFurtherThanThePipelineReadsIt()
    {
        if (Fh.SkipWithout("timeout")) return;
        var text = AText();
        var file = Failed with { Name = "a file", Status = 200, Type = "image/png" };
        foreach (var (kind, length, most, code) in new[]
        {
            (text, "", 8192, "response_too_large"),
            (text, "100000", 0, "response_too_large"),
            (file, "", 0, ""),
        }.Where(row => file != row.Item1 || Text == text))
        {
            var body = new Source(new string('x', 100000));
            var result = kind.Read(20000, "http://h", default, ("limit", Map(("buffer", 64))),
                kind.Answers(("body", body),
                    ("headers", Map(("content-type", kind.Type), ("content-length", length)))));
            Assert.True(code == Fh.ErrCode(result.Err) && body.Sent <= most && 1 == body.Released,
                $"{kind.Name}: got {result.Err}, read {body.Sent} byte(s), let go {body.Released} time(s)");
        }
    }

    [Fact]
    public void RetryTriesAnAttemptAgainWhoseBodyStalls()
    {
        if (Fh.SkipWithout("timeout", "retry")) return;
        var text = AText();
        using var server = new SlowServer(sent => (text, 1 == sent ? 2 : 1, 1 == sent ? 3000 : 0));
        var result = text.Read(0, server.Url, default, ("feature", new List<object?>
        {
            Map(("name", "timeout"), ("active", true), ("ms", 500)),
            Map(("name", "retry"), ("active", true), ("count", 1), ("delay", Map(("min", 0)))),
        }));
        Assert.True(null == result.Err && 2 == server.Sent, $"after {server.Sent} request(s): {result.Err}");
        Assert.Equal(Fill, result.Text);
    }
}

// --- ratelimit ----------------------------------------------------------------

public class FeatureRatelimitTest
{
    [Fact]
    public void ThrottlesOnceBurstSpent()
    {
        if (Fh.SkipWithout("ratelimit")) return;
        var clock = new FhClock();
        var f = new RatelimitFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["rate"] = 1,
            ["burst"] = 2,
            ["now"] = (Func<long>)clock.Now,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(1, f.Throttled);
        Assert.True(clock.T > 0, "expected the clock to advance while throttled");
    }

    [Fact]
    public void BurstDefaultsToRateAndRefills()
    {
        if (Fh.SkipWithout("ratelimit")) return;
        var clock = new FhClock();
        var f = new RatelimitFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["rate"] = 2,
            ["now"] = (Func<long>)clock.Now,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "load" });
        clock.Advance(1000); // refill
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(0, f.Throttled);
    }

    [Fact]
    public void InactiveDoesNotWrap()
    {
        if (Fh.SkipWithout("ratelimit")) return;
        var f = new RatelimitFeature();
        var h = Fh.Make(null,
            (f, new Dictionary<string, object?> { ["active"] = false }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success: {res.Err}");
        Assert.Equal(0, f.Throttled);
    }
}

// --- cancel -------------------------------------------------------------------

// A cancelled token ends each wait at once, and the call fails as
// request_aborted.
public class FeatureCancelTest
{
    private static Dictionary<string, object?> Cancelling(int ms) =>
        new() { ["signal"] = new CancellationTokenSource(ms).Token };

    private static void Aborted(FhOpResult res, System.Diagnostics.Stopwatch took)
    {
        Assert.False(res.Ok, "a cancelled call succeeded");
        Assert.Equal("request_aborted", Fh.ErrCode(res.Err));
        Assert.True(took.ElapsedMilliseconds < 5000, $"settled after {took.ElapsedMilliseconds} ms");
    }

    [Fact]
    public void CancelEndsTheRetryBackoff()
    {
        if (Fh.SkipWithout("retry")) return;
        var rec = new FhRecorder { Reply = (_, _) => Fh.Response(503, null, null) };
        var h = Fh.Make(rec.Fetch, (new RetryFeature(), new Dictionary<string, object?>
        {
            ["retries"] = 3, ["minDelay"] = 20000, ["maxDelay"] = 20000, ["jitter"] = false,
        }));
        var took = System.Diagnostics.Stopwatch.StartNew();
        Aborted(h.Op(new FhOpSpec { Op = "load", Ctrl = Cancelling(50) }), took);
        Assert.Single(rec.Calls);
    }

    [Fact]
    public void CancelEndsTheNetsimLatency()
    {
        if (Fh.SkipWithout("netsim")) return;
        var h = Fh.Make(null, (new NetsimFeature(), new Dictionary<string, object?> { ["latency"] = 20000 }));
        var took = System.Diagnostics.Stopwatch.StartNew();
        Aborted(h.Op(new FhOpSpec { Op = "load", Ctrl = Cancelling(50) }), took);
    }

    [Fact]
    public void CancelEndsTheRatelimitWait()
    {
        if (Fh.SkipWithout("ratelimit")) return;
        var h = Fh.Make(null, (new RatelimitFeature(), new Dictionary<string, object?>
        {
            ["rate"] = 0.05, ["burst"] = 1,
        }));
        Assert.True(h.Op(new FhOpSpec { Op = "load" }).Ok);
        var took = System.Diagnostics.Stopwatch.StartNew();
        Aborted(h.Op(new FhOpSpec { Op = "load", Ctrl = Cancelling(50) }), took);
    }

    [Fact]
    public void CancelEndsTheTimeoutWait()
    {
        if (Fh.SkipWithout("timeout")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) => { Thread.Sleep(3000); return Fh.Response(200, null, null); },
        };
        var h = Fh.Make(rec.Fetch, (new TimeoutFeature(), new Dictionary<string, object?> { ["ms"] = 20000 }));
        var took = System.Diagnostics.Stopwatch.StartNew();
        var res = h.Op(new FhOpSpec { Op = "load", Ctrl = Cancelling(50) });
        Aborted(res, took);
        Assert.True(took.ElapsedMilliseconds < 2000, $"settled after {took.ElapsedMilliseconds} ms");
    }
}

// --- cache --------------------------------------------------------------------

public class FeatureCacheTest
{
    [Fact]
    public void ServesRepeatedReadFromCache()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder();
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?> { ["ttl"] = 10000 }));
        var a = h.Op(new FhOpSpec { Op = "load", Path = "/w/1" });
        var b = h.Op(new FhOpSpec { Op = "load", Path = "/w/1" });
        Assert.Single(rec.Calls);
        Assert.True(StructRunner.DeepEqual(a.Data, b.Data),
            $"expected identical cached data: {a.Data} != {b.Data}");
        Assert.Equal(1, f.Hit);
    }

    [Fact]
    public void DoesNotCacheNonGet()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new CacheFeature(), null));
        h.Op(new FhOpSpec { Op = "create", Path = "/w" });
        h.Op(new FhOpSpec { Op = "create", Path = "/w" });
        Assert.Equal(2, rec.Calls.Count);
    }

    [Fact]
    public void DoesNotCacheNon2xx()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(500, null, null),
        };
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, null));
        h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        Assert.Equal(2, rec.Calls.Count);
        Assert.Equal(2, f.Bypass);
    }

    [Fact]
    public void RefetchesAfterTtl()
    {
        if (Fh.SkipWithout("cache")) return;
        var clock = new FhClock();
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?>
        {
            ["ttl"] = 1000,
            ["now"] = (Func<long>)clock.Now,
        }));
        h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        clock.Advance(1500);
        h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        Assert.Equal(2, rec.Calls.Count);
    }

    [Fact]
    public void EvictsOldestPastMax()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?>
        {
            ["ttl"] = 10000,
            ["max"] = 1,
        }));
        h.Op(new FhOpSpec { Op = "load", Path = "/a" });
        h.Op(new FhOpSpec { Op = "load", Path = "/b" }); // evicts /a
        h.Op(new FhOpSpec { Op = "load", Path = "/a" }); // miss again
        Assert.Equal(3, rec.Calls.Count);
    }

    private static string Shown(object? data)
    {
        return StructUtils.Jsonify(data, 0);
    }

    // Changes an answer where a later one would show it: at its top and below it.
    private static void Change(object? data)
    {
        var seen = (Dictionary<string, object?>)data!;
        ((Dictionary<string, object?>)((List<object?>)seen["list"]!)[1]!)["deep"] = "changed";
        seen["id"] = "changed";
    }

    [Fact]
    public void EachAnswerHasABodyOfItsOwn()
    {
        if (Fh.SkipWithout("cache")) return;
        // Jsonify writes the keys in order.
        var text = "{\"bare\":{},\"empty\":[],\"id\":\"w1\",\"list\":[1,{\"deep\":true}]," +
            "\"none\":null,\"part\":1.5,\"whole\":3}";
        var rec = new FhRecorder { Reply = (_, _) => Fh.Texted(text) };
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?> { ["ttl"] = 10000 }));
        FhOpResult Load() => h.Op(new FhOpSpec { Op = "load", Path = "/w/1" });
        var miss = Load();
        var hit = Load();
        foreach (var answer in new[] { miss, hit })
        {
            Assert.Equal(text, Shown(answer.Data));
            Change(answer.Data);
            Assert.Equal(text, Shown(Load().Data));
        }
        Assert.Single(rec.Calls);
        Assert.Equal(text, hit.Ctx?.Response?.Body);
        // An entry counts the values it holds beside its text.
        Assert.Equal(text.Length, f.Size);
    }

    [Fact]
    public void AByteOrderMarkStaysInTheTextAlone()
    {
        if (Fh.SkipWithout("cache")) return;
        var text = "\uFEFF{\"id\":\"w1\"}";
        var rec = new FhRecorder
        {
            Reply = (_, _) =>
            {
                var res = Fh.Texted("{\"id\":\"w1\"}");
                res["body"] = text;
                return res;
            },
        };
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?> { ["ttl"] = 10000 }));
        for (var n = 0; n < 2; n++)
        {
            var answer = h.Op(new FhOpSpec { Op = "load", Path = "/w/1" });
            Assert.Equal("{\"id\":\"w1\"}", Shown(answer.Data));
            Assert.Equal(text, answer.Ctx?.Response?.Body);
        }
        Assert.Single(rec.Calls);
        Assert.Equal(text.Length, f.Size);
    }

    // Read from its text, each number would be a long.
    [Fact]
    public void ValuesComeBackAsTheTransportGaveThem()
    {
        if (Fh.SkipWithout("cache")) return;
        static Dictionary<string, object?> Made() => new()
        {
            ["id"] = "w1",
            ["moons"] = 3,
            ["list"] = new List<object?> { 1, new Dictionary<string, object?> { ["deep"] = true } },
        };
        foreach (var text in new[] { "not-used", "{\"id\":\"w1\",\"moons\":3,\"list\":[1,{\"deep\":true}]}" })
        {
            var seed = Made();
            var rec = new FhRecorder
            {
                Reply = (_, _) =>
                {
                    var res = Fh.Response(200, seed, null);
                    res["body"] = text;
                    return res;
                },
            };
            var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?> { ["ttl"] = 10000 }));
            for (var n = 0; n < 2; n++)
            {
                var seen = h.Op(new FhOpSpec { Op = "load", Path = "/w/1" }).Data as Dictionary<string, object?>;
                Assert.Equal(Shown(Made()), Shown(seen));
                Assert.IsType<int>(seen!["moons"]);
                Change(seen);
                Assert.True(Shown(Made()) == Shown(seed), "a change reached the transport's own value");
            }
            seed["id"] = "theirs";
            Assert.Equal(Shown(Made()), Shown(h.Op(new FhOpSpec { Op = "load", Path = "/w/1" }).Data));
            Assert.Single(rec.Calls);
        }
    }

    [Fact]
    public void KeepsWhatAWrapperBeneathItChanged()
    {
        if (Fh.SkipWithout("cache")) return;
        const string ours = "{\"id\":\"w1\",\"name\":\"ours\"}";
        var changes = new Dictionary<string, Action<Dictionary<string, object?>>>
        {
            ["in place"] = res =>
                ((Dictionary<string, object?>)((Func<object?>)res["json"]!)()!)["name"] = "ours",
            ["its own json"] = res => res["json"] = (Func<object?>)(() => SdkUtility.ReadJson(ours)),
            ["in place, once read"] = res =>
            {
                var read = (Func<object?>)res["json"]!;
                res["json"] = (Func<object?>)(() =>
                {
                    var data = (Dictionary<string, object?>)read()!;
                    data["name"] = "ours";
                    return data;
                });
            },
        };
        foreach (var (how, change) in changes)
        {
            var rec = new FhRecorder
            {
                Reply = (_, _) =>
                {
                    var res = Fh.Texted("{\"id\":\"w1\",\"name\":\"theirs\"}");
                    change(res);
                    return res;
                },
            };
            var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?> { ["ttl"] = 10000 }));
            for (var n = 0; n < 2; n++)
            {
                var seen = Shown(h.Op(new FhOpSpec { Op = "load", Path = "/w/1" }).Data);
                Assert.True(ours == seen, $"{how}: answer {n} is {seen}");
            }
            Assert.Single(rec.Calls);
        }
    }

    // The text is no JSON, so that a reading of it shows.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AMissTakesTheValueTheTransportReadAndReadsNoText(bool timed)
    {
        if (Fh.SkipWithout("cache") || timed && Fh.SkipWithout("timeout")) return;
        var value = new Dictionary<string, object?> { ["id"] = "w1" };
        FetcherFunc server = (_, _, _) =>
        {
            var res = Fh.Response(200, null, null);
            res["body"] = "unread";
            res["json"] = SdkUtility.TextJson.Of("unread", value);
            return res;
        };
        var f = new CacheFeature();
        var opts = new Dictionary<string, object?> { ["ttl"] = 10000 };
        var h = timed
            ? Fh.Make(server, (new TimeoutFeature(), new Dictionary<string, object?> { ["ms"] = 10000 }), (f, opts))
            : Fh.Make(server, (f, opts));
        Assert.Same(value, h.Op(new FhOpSpec { Op = "load", Path = "/w/1" }).Data);
        Assert.Equal(6L, f.Size);
    }

    [Fact]
    public void HandsOnUnreadWhatItWillNotStore()
    {
        if (Fh.SkipWithout("cache")) return;
        var over = new string('x', 99);
        var cases = new (string What, Dictionary<string, object?> Res, int Reads)[]
        {
            ("a text over the bound", Fh.Texted("\"" + over + "\""), 0),
            ("no lifetime", Fh.Texted("\"x\"", new() { ["cache-control"] = "no-store" }), 0),
            // How long values are shows only once they are read.
            ("values over the bound", Fh.Response(200, over, null), 1),
        };
        foreach (var (what, res, reads) in cases)
        {
            var want = ((Func<object?>)res["json"]!)();
            var seen = 0;
            res["json"] = (Func<object?>)(() =>
            {
                seen++;
                return want;
            });
            var f = new CacheFeature();
            var h = Fh.Make((_, _, _) => res, (f, new Dictionary<string, object?>
            {
                ["ttl"] = 10000,
                ["size"] = new Dictionary<string, object?> { ["max"] = 100 },
            }));
            var answer = (Dictionary<string, object?>)h.Utility.Fetcher(h.Rootctx, "http://api.test/w/1",
                new Dictionary<string, object?> { ["method"] = "GET" })!;
            Assert.True(reads == seen, $"{what}: the json was read {seen} times");
            Assert.Equal(want, ((Func<object?>)answer["json"]!)());
            Assert.Equal((1, 0L), (f.Bypass, f.Size));
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    public void AMaxOfZeroOrBelowStoresNothing(int max)
    {
        if (Fh.SkipWithout("cache")) return;
        var calls = 0;
        var f = new CacheFeature();
        var h = Fh.Make((_, _, _) => Fh.Texted("\"" + ++calls + "\""),
            (f, new Dictionary<string, object?> { ["max"] = max }));
        Assert.Equal("1", h.Op(new FhOpSpec { Op = "load" }).Data);
        Assert.Equal("2", h.Op(new FhOpSpec { Op = "load" }).Data);
        Assert.Equal((0, 0, 2, 0L), (f.Hit, f.Miss, f.Bypass, f.Size));
    }

    [Fact]
    public void BoundsTheTextOfTheStore()
    {
        if (Fh.SkipWithout("cache")) return;
        var sizes = new Dictionary<string, int>
        {
            ["/a"] = 40,
            ["/b"] = 40,
            ["/c"] = 40,
            ["/large"] = 90,
            ["/over"] = 101,
        };
        var calls = 0;
        var f = new CacheFeature();
        var h = Fh.Make((_, url, _) =>
        {
            calls++;
            return Fh.Texted("\"" + new string('x', sizes[url["http://api.test".Length..]] - 2) + "\"");
        }, (f, new Dictionary<string, object?>
        {
            ["ttl"] = 10000,
            ["size"] = new Dictionary<string, object?> { ["max"] = 100 },
        }));
        var steps = new (string Path, int Calls, long Size)[]
        {
            ("/a", 1, 40), ("/b", 2, 80),
            // The oldest goes, and the two newest stay.
            ("/c", 3, 80), ("/b", 3, 80), ("/c", 3, 80),
            // Longer than the bound by itself: handed on whole, and nothing goes.
            ("/over", 4, 80), ("/b", 4, 80),
            ("/large", 5, 90), ("/large", 5, 90), ("/b", 6, 40),
        };
        foreach (var (path, wanted, size) in steps)
        {
            var data = h.Op(new FhOpSpec { Op = "load", Path = path }).Data as string;
            Assert.Equal(sizes[path] - 2, data?.Length);
            Assert.Equal((path, wanted, size), (path, calls, f.Size));
        }
        Assert.Equal(1, f.Bypass);
    }

    [Fact]
    public void AnEntryGivesItsTextBack()
    {
        if (Fh.SkipWithout("cache")) return;
        var clock = new FhClock();
        var rec = new FhRecorder
        {
            Reply = (n, _) => 9 == n ? Fh.Response(500, null, null) : Fh.Texted("\"" + n + "\""),
        };
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?>
        {
            ["ttl"] = 10000,
            ["max"] = 2,
            ["now"] = (Func<long>)clock.Now,
        }));
        var steps = new (string Op, string Path, int Wait, long Size)[]
        {
            ("load", "/a", 0, 3),
            ("load", "/a", 20000, 3), // replaces the expired one
            ("load", "/b", 0, 6),
            ("load", "/c", 0, 6), // evicts /a
            ("update", "/b", 0, 3),
            ("update", "/c", 0, 0),
            ("load", "/d", 0, 3),
            ("load", "/e", 20000, 6),
            ("load", "/d", 0, 3), // expired, and the read then failed
        };
        foreach (var (op, path, wait, size) in steps)
        {
            clock.Advance(wait);
            h.Op(new FhOpSpec { Op = op, Path = path });
            Assert.Equal((op, path, size), (op, path, f.Size));
        }
    }

    [Fact]
    public void BodyOfAnotherTypeThanJsonPassesByUnread()
    {
        if (Fh.SkipWithout("cache")) return;
        var sent = new List<Dictionary<string, object?>>();
        var rec = new FhRecorder
        {
            Reply = (_, _) =>
            {
                var res = Fh.Response(200, null, new Dictionary<string, object?>
                {
                    ["content-type"] = "audio/wav",
                });
                res["body"] = new byte[] { 0x52, 0x49, 0x46, 0x46 };
                sent.Add(res);
                return res;
            },
        };
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, null));
        var a = h.Op(new FhOpSpec { Op = "load", Path = "/w/1/audio" });
        var b = h.Op(new FhOpSpec { Op = "load", Path = "/w/1/audio" });
        Assert.True(2 == rec.Calls.Count, "the body was stored");
        Assert.True(ReferenceEquals(sent[0]["body"], a.Ctx?.Response?.Body),
            "the cache handed on a copy it had read");
        Assert.True(ReferenceEquals(sent[1]["body"], b.Ctx?.Response?.Body));
        Assert.Equal(2, f.Bypass);
    }

    [Fact]
    public void TheAnswerOfAPointThatHandsOutALinkToAFileIsAskedForEachTime()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder
        {
            Reply = (n, _) => Fh.Texted("{\"url\":\"https://files.example.test/e1?sig=" + n + "\"}"),
        };
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, null));
        FhOpResult Read(params object?[] links) => h.Op(new FhOpSpec
        {
            Op = "load",
            Path = "/episode/e1/audio-link",
            Point = 0 == links.Length ? new() : new() { ["links"] = links.ToList() },
        });
        var link = new Dictionary<string, object?> { ["url"] = "url", ["slot"] = "audio", ["dir"] = "read" };
        foreach (var n in new[] { 1, 2 })
        {
            Assert.Equal(new Dictionary<string, object?> { ["url"] = "https://files.example.test/e1?sig=" + n },
                Read(link).Data);
        }
        Assert.Equal((2, 0L), (f.Bypass, f.Size));

        // Another point's answer is stored as before.
        Read();
        Read();
        Assert.Equal(3, rec.Calls.Count);
    }

    // The answer a replay stands in for, its body unread, is let go once; one
    // read by its json, or passed by unread for another type, is not.
    [Fact]
    public void AnAnswerTheReplayStandsInForItsBodyUnreadIsLetGoOnce()
    {
        if (Fh.SkipWithout("cache")) return;
        var shapes = new Dictionary<string, int>();
        foreach (var shape in new[] { "no reader", "a null body", "read by its json", "another type than JSON" })
        {
            var body = new FhLetGo();
            var rec = new FhRecorder
            {
                Reply = (_, _) =>
                {
                    var res = Fh.Held(200, body);
                    if ("a null body" == shape)
                    {
                        res["stream"] = body;
                        res["body"] = null;
                    }
                    else if ("read by its json" != shape)
                    {
                        res.Remove("json");
                    }
                    if ("another type than JSON" == shape)
                    {
                        res["headers"] = new Dictionary<string, object?> { ["content-type"] = "audio/wav" };
                    }
                    return res;
                },
            };
            var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?> { ["ttl"] = 10000 }));
            h.Op(new FhOpSpec { Op = "load", Path = "/w/1" });
            shapes[shape] = body.Count;
        }
        Assert.Equal(new Dictionary<string, int>
        {
            ["no reader"] = 1,
            ["a null body"] = 1,
            ["read by its json"] = 0,
            ["another type than JSON"] = 0,
        }, shapes);
    }

    [Fact]
    public void KeysOnRequestHeaders()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?> { ["ttl"] = 10000 }));
        h.Op(new FhOpSpec { Op = "load", Path = "/w/1", Headers = new() { ["x-tenant"] = "tenant-a" } });
        h.Op(new FhOpSpec { Op = "load", Path = "/w/1", Headers = new() { ["X-Tenant"] = "tenant-b" } });
        Assert.Equal(2, rec.Calls.Count);
        h.Op(new FhOpSpec { Op = "load", Path = "/w/1", Headers = new() { ["x-tenant"] = "tenant-b" } });
        Assert.Equal(2, rec.Calls.Count);
        foreach (var last in new[] { "b", "c", "c" })
        {
            h.Op(new FhOpSpec { Op = "load", Path = "/w/1", Headers = new() { ["x-tenant"] = new List<object?> { "a", last } } });
        }
        Assert.Equal(4, rec.Calls.Count);
    }

    [Fact]
    public void AHeaderWrittenAnewForEachCallStaysOutOfTheKey()
    {
        if (Fh.SkipWithout("cache", "clienttrack", "telemetry")) return;
        // Each writer, under names of its own as well, and a header of the caller's.
        var cases = new (BaseFeature Writer, Dictionary<string, object?> Names, string Own)[]
        {
            (new ClienttrackFeature(), new Dictionary<string, object?>(), "X-Client-Id"),
            (new ClienttrackFeature(), new Dictionary<string, object?> { ["request"] = "X-Call" }, "X-Request-Id"),
            (new TelemetryFeature(), new Dictionary<string, object?>(), "X-Mine"),
            (new TelemetryFeature(),
                new Dictionary<string, object?> { ["trace"] = "X-A", ["span"] = "X-B", ["parent"] = "X-C" },
                "traceparent"),
        };
        foreach (var (writer, names, own) in cases)
        {
            var rec = new FhRecorder();
            var h = Fh.Make(rec.Fetch,
                (new CacheFeature(), new Dictionary<string, object?> { ["ttl"] = 10000 }),
                (writer, new Dictionary<string, object?> { ["headers"] = names }));
            var sent = new List<int>();
            foreach (var mine in new[] { "", "", "a", "b", "b" })
            {
                var headers = new Dictionary<string, object?>();
                if ("" != mine) headers[own] = mine;
                h.Op(new FhOpSpec { Op = "load", Path = "/w/1", Headers = headers });
                sent.Add(rec.Calls.Count);
            }
            Assert.Equal(new List<int> { 1, 1, 2, 3, 3 }, sent);
        }
    }

    [Fact]
    public void IdempotencyKeysKeepTwoEqualWritesApart()
    {
        if (Fh.SkipWithout("cache", "idempotency")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch,
            (new CacheFeature(), new Dictionary<string, object?> { ["methods"] = new List<object?> { "GET", "POST" } }),
            (new IdempotencyFeature(), null));
        h.Op(new FhOpSpec { Op = "create", Path = "/w" });
        h.Op(new FhOpSpec { Op = "create", Path = "/w" });
        Assert.Equal(2, rec.Calls.Count);
    }

    [Fact]
    public void AWriteDropsItsCollection()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder();
        var f = new CacheFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?> { ["ttl"] = 10000 }));
        var paths = new[] { "/w/1", "/w", "/w/1/part", "/other/1", "/w/2" };
        foreach (var p in paths)
        {
            h.Op(new FhOpSpec { Op = "load", Path = p });
        }
        h.Op(new FhOpSpec { Op = "update", Method = "PUT", Path = "/w/1" });
        foreach (var p in paths)
        {
            h.Op(new FhOpSpec { Op = "load", Path = p });
        }
        Assert.Equal(9, rec.Calls.Count);
        Assert.Equal(2, f.Hit);
    }

    [Fact]
    public void CacheControlPreventsStoring()
    {
        if (Fh.SkipWithout("cache")) return;
        foreach (var control in new[] { "no-store", "private", "No-Cache", "max-age=60, private" })
        {
            var rec = new FhRecorder
            {
                Reply = (_, _) => Fh.Response(200, new Dictionary<string, object?> { ["ok"] = true },
                    new Dictionary<string, object?> { ["Cache-Control"] = control }),
            };
            var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?> { ["ttl"] = 10000 }));
            h.Op(new FhOpSpec { Op = "load", Path = "/w" });
            h.Op(new FhOpSpec { Op = "load", Path = "/w" });
            Assert.True(2 == rec.Calls.Count, control + " was stored");
        }
    }

    [Fact]
    public void MaxAgeCapsTheTtl()
    {
        if (Fh.SkipWithout("cache")) return;
        var clock = new FhClock();
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(200, new Dictionary<string, object?> { ["ok"] = true },
                new Dictionary<string, object?> { ["cache-control"] = "max-age=1" }),
        };
        var h = Fh.Make(rec.Fetch, (new CacheFeature(), new Dictionary<string, object?>
        {
            ["ttl"] = 10000,
            ["now"] = (Func<long>)clock.Now,
        }));
        h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        clock.Advance(500);
        h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        Assert.Single(rec.Calls);
        clock.Advance(600);
        h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        Assert.Equal(2, rec.Calls.Count);
    }

    [Fact]
    public void InactiveDoesNotWrap()
    {
        if (Fh.SkipWithout("cache")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch,
            (new CacheFeature(), new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "load", Path = "/x" });
        h.Op(new FhOpSpec { Op = "load", Path = "/x" });
        Assert.Equal(2, rec.Calls.Count);
    }
}

// --- idempotency ----------------------------------------------------------------

public class FeatureIdempotencyTest
{
    [Fact]
    public void AddsKeyToMutatingOps()
    {
        if (Fh.SkipWithout("idempotency")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new IdempotencyFeature(), null));
        h.Op(new FhOpSpec { Op = "create", Path = "/w" });
        Assert.True(rec.Headers(0).ContainsKey("Idempotency-Key"),
            "expected Idempotency-Key header on create");
    }

    [Fact]
    public void AddsKeyByHttpMethod()
    {
        if (Fh.SkipWithout("idempotency")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new IdempotencyFeature(), null));
        h.Op(new FhOpSpec { Op = "act", Method = "PUT", Path = "/w" });
        Assert.True(rec.Headers(0).ContainsKey("Idempotency-Key"),
            "expected Idempotency-Key header on PUT");
    }

    [Fact]
    public void LeavesReadsUntouched()
    {
        if (Fh.SkipWithout("idempotency")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new IdempotencyFeature(), null));
        h.Op(new FhOpSpec { Op = "load", Path = "/w/1" });
        Assert.False(rec.Headers(0).ContainsKey("Idempotency-Key"),
            "expected no Idempotency-Key header on load");
    }

    [Fact]
    public void PreservesCallerKeyCustomHeader()
    {
        if (Fh.SkipWithout("idempotency")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new IdempotencyFeature(),
            new Dictionary<string, object?> { ["header"] = "X-Idem" }));
        h.Op(new FhOpSpec
        {
            Op = "create",
            Path = "/w",
            Headers = new Dictionary<string, object?> { ["X-Idem"] = "caller-1" },
        });
        Assert.Equal("caller-1", rec.Headers(0)["X-Idem"]);
    }

    [Fact]
    public void InjectedKeygen()
    {
        if (Fh.SkipWithout("idempotency")) return;
        var rec = new FhRecorder();
        var f = new IdempotencyFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?>
        {
            ["keygen"] = (Func<string>)(() => "K1"),
        }));
        h.Op(new FhOpSpec { Op = "create", Path = "/w" });
        Assert.Equal("K1", rec.Headers(0)["Idempotency-Key"]);
        Assert.Equal("K1", f.Last);
        Assert.Equal(1, f.Issued);
    }

    [Fact]
    public void InactiveIsNoop()
    {
        if (Fh.SkipWithout("idempotency")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch,
            (new IdempotencyFeature(), new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "create", Path = "/w" });
        Assert.False(rec.Headers(0).ContainsKey("Idempotency-Key"),
            "inactive idempotency must not add a key");
    }
}

// --- rbac -----------------------------------------------------------------------

public class FeatureRbacTest
{
    [Fact]
    public void DeniesBeforeAnyCall()
    {
        if (Fh.SkipWithout("rbac")) return;
        var rec = new FhRecorder();
        var f = new RbacFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?>
        {
            ["rules"] = new Dictionary<string, object?> { ["widget.remove"] = "admin" },
            ["permissions"] = new List<object?>(),
        }));
        var res = h.Op(new FhOpSpec { Op = "remove", Path = "/w/1" });
        Assert.Equal("rbac_denied", Fh.ErrCode(res.Err));
        Assert.Empty(rec.Calls);
        Assert.Equal(1, f.Denied);
    }

    [Fact]
    public void AllowsHeldPermission()
    {
        if (Fh.SkipWithout("rbac")) return;
        var h = Fh.Make(null, (new RbacFeature(), new Dictionary<string, object?>
        {
            ["rules"] = new Dictionary<string, object?> { ["widget.remove"] = "admin" },
            ["permissions"] = new List<object?> { "admin" },
        }));
        var res = h.Op(new FhOpSpec { Op = "remove", Path = "/w/1" });
        Assert.True(res.Ok, $"expected allow: {res.Err}");
    }

    [Fact]
    public void OpRuleAndWildcardGrant()
    {
        if (Fh.SkipWithout("rbac")) return;
        var h = Fh.Make(null, (new RbacFeature(), new Dictionary<string, object?>
        {
            ["rules"] = new Dictionary<string, object?> { ["load"] = "read" },
            ["permissions"] = new List<object?> { "*" },
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected wildcard grant: {res.Err}");
    }

    [Fact]
    public void DefaultAllowAndDenyTrue()
    {
        if (Fh.SkipWithout("rbac")) return;
        var allow = Fh.Make(null, (new RbacFeature(), new Dictionary<string, object?>
        {
            ["permissions"] = new List<object?>(),
        }));
        var resAllow = allow.Op(new FhOpSpec { Op = "load" });
        Assert.True(resAllow.Ok, $"expected default allow: {resAllow.Err}");

        var deny = Fh.Make(null, (new RbacFeature(), new Dictionary<string, object?>
        {
            ["deny"] = true,
            ["permissions"] = new List<object?>(),
        }));
        var resDeny = deny.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("rbac_denied", Fh.ErrCode(resDeny.Err));
    }

    [Fact]
    public void InactiveIsNoop()
    {
        if (Fh.SkipWithout("rbac")) return;
        var h = Fh.Make(null, (new RbacFeature(), new Dictionary<string, object?>
        {
            ["active"] = false,
            ["deny"] = true,
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"inactive rbac must not deny: {res.Err}");
    }
}

// --- metrics --------------------------------------------------------------------

public class FeatureMetricsTest
{
    [Fact]
    public void CountsOkAndErrPerOp()
    {
        if (Fh.SkipWithout("metrics", "netsim")) return;
        var f = new MetricsFeature();
        var h = Fh.Make(null,
            (new NetsimFeature(), new Dictionary<string, object?>
            {
                ["failTimes"] = 1,
                ["failStatus"] = 500,
            }),
            (f, null));
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "list" });
        Assert.True(f.Total.Count == 3 && f.Total.Ok == 2 && f.Total.Err == 1,
            $"expected total 3/2/1, got {f.Total.Count}/{f.Total.Ok}/{f.Total.Err}");
        Assert.True(f.Ops.ContainsKey("widget.load") && f.Ops["widget.load"].Count == 2,
            "expected widget.load count 2");
    }

    [Fact]
    public void InjectedClock()
    {
        if (Fh.SkipWithout("metrics")) return;
        var clock = new FhClock();
        var f = new MetricsFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["now"] = (Func<long>)clock.Now,
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(1, f.Total.Count);
        Assert.Equal(0, f.Total.TotalMs);
    }

    [Fact]
    public void InactiveRecordsNothing()
    {
        if (Fh.SkipWithout("metrics")) return;
        var f = new MetricsFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(0, f.Total.Count);
    }
}

// --- sensitive names ------------------------------------------------------------
// clean masks a value by the name of its field, and an operation or an actor is
// no field: a name holding a sensitive word reaches the sink in full.

public class FeatureSensitiveNamesTest
{
    private static long Count(object? bucket) =>
        Convert.ToInt64(((Dictionary<string, object?>)bucket!)["count"]);

    [Fact]
    public void MetricsSinkGetsTheCountersOfEachSuchOperation()
    {
        if (Fh.SkipWithout("metrics")) return;
        var seen = new List<Dictionary<string, object?>>();
        var f = new MetricsFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["sink"] = (Action<Dictionary<string, object?>>)(m => seen.Add(m)),
        }));
        h.Op(new FhOpSpec { Entity = "api_key_scope", Op = "list" });
        h.Op(new FhOpSpec { Entity = "token", Op = "load" });
        Assert.Equal(2, seen.Count);
        var ops = (Dictionary<string, object?>)seen[1]["ops"]!;
        Assert.Equal(1, Count(ops["api_key_scope.list"]));
        Assert.Equal(1, Count(ops["token.load"]));
        Assert.Equal(2, Count(seen[1]["total"]));
    }

    [Fact]
    public void CostSinkGetsEachSuchActorAndOperation()
    {
        if (Fh.SkipWithout("cost")) return;
        var sunk = new List<CostRecord>();
        var f = new CostFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["unit"] = 1,
            ["sink"] = (Action<CostRecord>)(r => sunk.Add(r)),
        }));
        h.Op(new FhOpSpec
        {
            Entity = "api_key_scope",
            Op = "list",
            Ctrl = new Dictionary<string, object?> { ["actor"] = "token-bot" },
        });
        Assert.Equal("api_key_scope", sunk[0].Entity);
        Assert.Equal("token-bot", sunk[0].Actor);
        Assert.Equal(1, f.Ops["api_key_scope.list"].Calls);
        Assert.Equal(1.0, f.Ops["api_key_scope.list"].Amount);
        Assert.Equal(1, f.Actors["token-bot"].Calls);
        Assert.Equal(1.0, f.Actors["token-bot"].Amount);
    }
}


// --- telemetry ------------------------------------------------------------------

public class FeatureTelemetryTest
{
    [Fact]
    public void OpensSpansAndPropagatesHeaders()
    {
        if (Fh.SkipWithout("telemetry")) return;
        var rec = new FhRecorder();
        var exported = new List<Dictionary<string, object?>>();
        var f = new TelemetryFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?>
        {
            ["exporter"] = (Action<Dictionary<string, object?>>)(s => exported.Add(s)),
        }));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.True(res.Ok, $"expected success: {res.Err}");
        Assert.True(f.Spans.Count == 1 && exported.Count == 1,
            $"expected 1 span + 1 export, got {f.Spans.Count}/{exported.Count}");
        var sent = rec.Headers(0);
        Assert.Equal(f.Spans[0]["traceId"], sent["X-Trace-Id"]);
        var traceparent = sent["traceparent"] as string ?? "";
        Assert.Matches(new Regex(@"^00-.+-.+-01$"), traceparent);
    }

    [Fact]
    public void KeepsTheLastMaxSpans()
    {
        if (Fh.SkipWithout("telemetry")) return;
        foreach (var (records, kept, max) in FhMax.Cases)
        {
            var exported = 0;
            var f = new TelemetryFeature();
            var h = Fh.Make(null, (f, FhMax.With(max, new Dictionary<string, object?>
            {
                ["exporter"] = (Action<Dictionary<string, object?>>)(_ => exported++),
            })));
            for (var n = 1; n <= records; n++)
            {
                h.Op(new FhOpSpec { Op = "load", Entity = "w" + n });
            }
            Assert.Equal((records, kept, 0), (exported, f.Spans.Count, f.ActiveSpans));
            Assert.Equal(0 < kept ? "w2.load" : null, FhMax.Oldest(f.Spans, "name"));
        }
    }

    [Fact]
    public void RecordsFailedSpan()
    {
        if (Fh.SkipWithout("telemetry", "netsim")) return;
        var f = new TelemetryFeature();
        var h = Fh.Make(null,
            (new NetsimFeature(), new Dictionary<string, object?>
            {
                ["failTimes"] = 1,
                ["failStatus"] = 500,
            }),
            (f, null));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.True(f.Spans.Count == 1 && Equals(f.Spans[0]["ok"], false),
            "expected 1 failed span");
    }

    [Fact]
    public void InjectedIdgenAndClock()
    {
        if (Fh.SkipWithout("telemetry")) return;
        var clock = new FhClock();
        var f = new TelemetryFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["idgen"] = (Func<string, string>)(kind => kind + "-X"),
            ["now"] = (Func<long>)clock.Now,
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("trace-X", f.Spans[0]["traceId"]);
        Assert.Equal(0L, f.Spans[0]["durationMs"]);
    }

    [Fact]
    public void InactiveRecordsNothing()
    {
        if (Fh.SkipWithout("telemetry")) return;
        var f = new TelemetryFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Empty(f.Spans);
    }
}

// --- debug ----------------------------------------------------------------------

public class FeatureDebugTest
{
    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    public void AMaxOfZeroOrBelowKeepsNothing(int max)
    {
        if (Fh.SkipWithout("debug")) return;
        var seen = 0;
        var f = new DebugFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["max"] = max,
            ["onEntry"] = (Action<Dictionary<string, object?>>)(_ => seen++),
        }));
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "list" });
        Assert.Equal((0, 2), (f.Entries.Count, seen));
    }

    [Fact]
    public void RedactsAndHonoursOnentryMax()
    {
        if (Fh.SkipWithout("debug")) return;
        var seen = new List<Dictionary<string, object?>>();
        var f = new DebugFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["max"] = 1,
            ["onEntry"] = (Action<Dictionary<string, object?>>)(e => seen.Add(e)),
        }));
        h.Op(new FhOpSpec
        {
            Op = "load",
            Headers = new Dictionary<string, object?>
            {
                ["authorization"] = "Bearer secret",
            },
        });
        h.Op(new FhOpSpec { Op = "list" });
        Assert.Single(f.Entries);
        Assert.Equal(2, seen.Count);
        var headers = seen[0]["headers"] as Dictionary<string, object?>;
        Assert.Equal("[redacted]", headers?["authorization"]);
    }

    [Fact]
    public void CapturesFailures()
    {
        if (Fh.SkipWithout("debug", "netsim")) return;
        var f = new DebugFeature();
        var h = Fh.Make(null,
            (new NetsimFeature(), new Dictionary<string, object?>
            {
                ["failTimes"] = 1,
                ["failStatus"] = 500,
            }),
            (f, null));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.True(f.Entries.Count == 1 && Equals(f.Entries[0]["ok"], false),
            "expected 1 failed entry");
    }

    [Fact]
    public void InjectedClockAndCustomRedact()
    {
        if (Fh.SkipWithout("debug")) return;
        var clock = new FhClock();
        var f = new DebugFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["now"] = (Func<long>)clock.Now,
            ["redact"] = new List<object?> { "x-secret" },
        }));
        h.Op(new FhOpSpec
        {
            Op = "load",
            Headers = new Dictionary<string, object?>
            {
                ["x-secret"] = "hide",
                ["x-ok"] = "show",
            },
        });
        var headers = f.Entries[0]["headers"] as Dictionary<string, object?>;
        Assert.Equal("[redacted]", headers?["x-secret"]);
        Assert.Equal("show", headers?["x-ok"]);
    }

    [Fact]
    public void InactiveRecordsNothing()
    {
        if (Fh.SkipWithout("debug")) return;
        var f = new DebugFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Empty(f.Entries);
    }

    [Fact]
    public void TraceOffByDefaultAndOnRecordsContextSpecFetchdef()
    {
        if (Fh.SkipWithout("debug")) return;
        var off = new DebugFeature();
        Fh.Make(null, (off, null)).Op(new FhOpSpec { Op = "load" });
        Assert.False(off.Entries[0].ContainsKey("trace"), "expected no trace by default");

        var f = new DebugFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["trace"] = true }));
        h.Op(new FhOpSpec
        {
            Op = "create",
            Reqdata = new Dictionary<string, object?> { ["name"] = "w1" },
            Query = new Dictionary<string, object?> { ["q"] = "x" },
            Body = new Dictionary<string, object?> { ["name"] = "w1" },
            Headers = new Dictionary<string, object?>
            {
                ["authorization"] = "Bearer secret",
                ["x-plain"] = "kept",
            },
        });
        var trace = (Dictionary<string, object?>)f.Entries[0]["trace"]!;
        var context = (Dictionary<string, object?>)trace["context"]!;
        var spec = (Dictionary<string, object?>)trace["spec"]!;
        var fetchdef = (Dictionary<string, object?>)trace["fetchdef"]!;
        Assert.Equal("create", context["op"]);
        Assert.Equal(new List<object?> { "name" }, context["reqdata"] as List<object?>);
        Assert.Equal("POST", spec["method"]);
        Assert.Equal("x", ((Dictionary<string, object?>)spec["query"]!)["q"]);
        Assert.Equal("w1", ((Dictionary<string, object?>)spec["body"]!)["name"]);
        Assert.Equal("[redacted]", ((Dictionary<string, object?>)spec["headers"]!)["authorization"]);
        Assert.Equal("POST", fetchdef["method"]);
        Assert.Contains("q=x", (string)fetchdef["url"]!);
        Assert.Equal("kept", ((Dictionary<string, object?>)fetchdef["headers"]!)["x-plain"]);
    }

    [Fact]
    public void TraceKeepsTheBodySizeNeverASensitiveField()
    {
        if (Fh.SkipWithout("debug")) return;
        const string field = "CANARY-PW-j4k8m2n6p0";
        var seen = new List<Dictionary<string, object?>>();
        var rec = new FhRecorder();
        var f = new DebugFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?>
        {
            ["trace"] = true,
            ["onEntry"] = (Action<Dictionary<string, object?>>)(e => seen.Add(e)),
        }));
        var data = new Dictionary<string, object?> { ["name"] = "w1", ["password"] = field };
        h.Op(new FhOpSpec { Op = "create", Reqdata = data, Body = data });
        var sent = Assert.IsType<string>(((Dictionary<string, object?>)rec.Calls[0]["fetchdef"]!)["body"]);
        Assert.Contains(field, sent);
        foreach (var output in new object[] { f.Entries, seen })
        {
            var text = StructUtils.Jsonify(output);
            Assert.Contains("fetchdef", text);
            Assert.DoesNotContain(field, text);
        }
        var trace = (Dictionary<string, object?>)f.Entries[0]["trace"]!;
        var fetchdef = (Dictionary<string, object?>)trace["fetchdef"]!;
        Assert.Equal(sent.Length, fetchdef["bodySize"]);
        Assert.False(fetchdef.ContainsKey("body"), "expected no body in the fetch definition");
    }
}

// --- audit ----------------------------------------------------------------------

public class FeatureAuditTest
{
    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    public void AMaxOfZeroOrBelowKeepsNothing(int max)
    {
        if (Fh.SkipWithout("audit")) return;
        var sunk = 0;
        var f = new AuditFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["max"] = max,
            ["sink"] = (Action<Dictionary<string, object?>>)(_ => sunk++),
        }));
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "list" });
        Assert.Equal((0, 2), (f.Records.Count, sunk));
    }

    [Fact]
    public void OneRecordPerOpSinkActor()
    {
        if (Fh.SkipWithout("audit", "netsim")) return;
        var sunk = new List<Dictionary<string, object?>>();
        var f = new AuditFeature();
        var h = Fh.Make(null,
            (new NetsimFeature(), new Dictionary<string, object?>
            {
                ["failTimes"] = 1,
                ["failStatus"] = 500,
            }),
            (f, new Dictionary<string, object?>
            {
                ["actor"] = "svc",
                ["max"] = 5,
                ["sink"] = (Action<Dictionary<string, object?>>)(r => sunk.Add(r)),
            }));
        h.Op(new FhOpSpec { Op = "remove", Path = "/w/1" });
        h.Op(new FhOpSpec
        {
            Op = "load",
            Ctrl = new Dictionary<string, object?> { ["actor"] = "per-call" },
        });
        Assert.Equal(2, f.Records.Count);
        Assert.Equal("error", f.Records[0]["outcome"]);
        Assert.Equal("svc", f.Records[0]["actor"]);
        Assert.Equal("per-call", f.Records[1]["actor"]);
        Assert.Equal(2, sunk.Count);
    }

    [Fact]
    public void DefaultActorAnonymous()
    {
        if (Fh.SkipWithout("audit")) return;
        var f = new AuditFeature();
        var h = Fh.Make(null, (f, null));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("anonymous", f.Records[0]["actor"]);
    }

    [Fact]
    public void InjectedClock()
    {
        if (Fh.SkipWithout("audit")) return;
        var f = new AuditFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["now"] = (Func<long>)(() => 42L),
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal(42L, f.Records[0]["ts"]);
    }

    [Fact]
    public void InactiveRecordsNothing()
    {
        if (Fh.SkipWithout("audit")) return;
        var f = new AuditFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Empty(f.Records);
    }
}

// --- action keys ----------------------------------------------------------------
// A custom action is `$action` in the request argument, and its keys name it:
// `<entity>.<op>:<action>`, most specific first.

public class FeatureActionKeysTest
{
    private static Dictionary<string, object?> Audio() =>
        new() { ["$action"] = "audio", ["id"] = "e1" };

    private static Dictionary<string, object?> Record() =>
        new() { ["id"] = "e1" };

    private static FhOpResult Load(FhHarness h, Dictionary<string, object?> reqmatch) =>
        h.Op(new FhOpSpec { Entity = "episode", Op = "load", Reqmatch = reqmatch });

    private static Dictionary<string, object?> AudioRules() => new()
    {
        ["episode.load"] = "read",
        ["episode.load:audio"] = "audio",
    };

    [Fact]
    public void RbacRecordGrantedActionRefused()
    {
        if (Fh.SkipWithout("rbac")) return;
        var rec = new FhRecorder();
        var f = new RbacFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?>
        {
            ["rules"] = AudioRules(),
            ["permissions"] = new List<object?> { "read" },
        }));
        Assert.True(Load(h, Record()).Ok);
        var res = Load(h, Audio());
        Assert.Equal("rbac_denied", Fh.ErrCode(res.Err));
        Assert.Contains("operation \"load:audio\"", res.Err!.Message);
        Assert.Single(rec.Calls);
        Assert.Equal("audio", f.Last!["action"]);
    }

    [Fact]
    public void RbacActionGrantedRecordRefused()
    {
        if (Fh.SkipWithout("rbac")) return;
        var f = new RbacFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["rules"] = AudioRules(),
            ["permissions"] = new List<object?> { "audio" },
        }));
        Assert.Equal("rbac_denied", Fh.ErrCode(Load(h, Record()).Err));
        Assert.False(f.Last!.ContainsKey("action"));
        Assert.True(Load(h, Audio()).Ok);
    }

    [Fact]
    public void RbacActionFallsBackToItsOperation()
    {
        if (Fh.SkipWithout("rbac")) return;
        var h = Fh.Make(null, (new RbacFeature(), new Dictionary<string, object?>
        {
            ["rules"] = new Dictionary<string, object?> { ["episode.load"] = "read" },
            ["permissions"] = new List<object?>(),
        }));
        Assert.Equal("rbac_denied", Fh.ErrCode(Load(h, Audio()).Err));
    }

    [Fact]
    public void RbacDataOpReadsReqdataOnly()
    {
        if (Fh.SkipWithout("rbac")) return;
        var h = Fh.Make(null, (new RbacFeature(), new Dictionary<string, object?>
        {
            ["rules"] = new Dictionary<string, object?> { ["episode.create:upload"] = "write" },
            ["permissions"] = new List<object?>(),
        }));
        var upload = new Dictionary<string, object?> { ["$action"] = "upload" };
        Assert.Equal("rbac_denied", Fh.ErrCode(
            h.Op(new FhOpSpec { Entity = "episode", Op = "create", Reqdata = upload }).Err));
        Assert.True(h.Op(new FhOpSpec { Entity = "episode", Op = "create", Reqmatch = upload }).Ok);
    }

    [Fact]
    public void MetricsCountsActionApart()
    {
        if (Fh.SkipWithout("metrics")) return;
        var f = new MetricsFeature();
        var h = Fh.Make(null, (f, null));
        Load(h, Record());
        Load(h, Audio());
        Load(h, Audio());
        Assert.Equal(3, f.Total.Count);
        Assert.Equal(1, f.Ops["episode.load"].Count);
        Assert.Equal(2, f.Ops["episode.load:audio"].Count);
    }

    [Fact]
    public void AuditRecordNamesItsAction()
    {
        if (Fh.SkipWithout("audit")) return;
        var f = new AuditFeature();
        var h = Fh.Make(null, (f, null));
        Load(h, Record());
        Load(h, Audio());
        Assert.False(f.Records[0].ContainsKey("action"));
        Assert.Equal("load", f.Records[0]["op"]);
        Assert.Equal("audio", f.Records[1]["action"]);
        Assert.Equal("load", f.Records[1]["op"]);
    }

    [Fact]
    public void CostPricesActionApart()
    {
        if (Fh.SkipWithout("cost")) return;
        var sunk = new List<CostRecord>();
        var f = new CostFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["rates"] = new Dictionary<string, object?>
            {
                ["episode.load"] = 1,
                ["episode.load:audio"] = 5,
            },
            ["sink"] = (Action<CostRecord>)(r => sunk.Add(r)),
        }));
        Load(h, Record());
        Load(h, Audio());
        Assert.Equal(6.0, f.Total.Amount);
        Assert.Equal(1, f.Ops["episode.load"].Calls);
        Assert.Equal(1.0, f.Ops["episode.load"].Amount);
        Assert.Equal(1, f.Ops["episode.load:audio"].Calls);
        Assert.Equal(5.0, f.Ops["episode.load:audio"].Amount);
        Assert.Equal(2, sunk.Count);
        Assert.Null(sunk[0].Action);
        Assert.Equal("audio", sunk[1].Action);
        Assert.Equal("audio", f.Last!.Action);
    }

    // A caller's action may hold a registered secret: what a consumer reads
    // is cleaned, while the lookup still matches the raw action.
    private const string Secret = "ACTION-SECRET-q7w8e9r0";
    private const string Mask = "[redacted]";

    private static FhHarness WithSecret(FhHarness h)
    {
        h.Utility.CleanAdd(h.Rootctx, Secret);
        return h;
    }

    private static Dictionary<string, object?> SecretArg() =>
        new() { ["$action"] = Secret, ["id"] = "e1" };

    [Fact]
    public void RbacRecordCleansTheAction()
    {
        if (Fh.SkipWithout("rbac")) return;
        var f = new RbacFeature();
        var h = WithSecret(Fh.MakeWith(null, null, (f, new Dictionary<string, object?>
        {
            ["rules"] = new Dictionary<string, object?>
            {
                ["episode.load"] = "read",
                ["episode.load:" + Secret] = "secret",
            },
            ["permissions"] = new List<object?> { "read" },
        })));
        Assert.Equal("rbac_denied", Fh.ErrCode(Load(h, SecretArg()).Err));
        Assert.Equal(Mask, f.Last!["action"]);
        Assert.Equal("secret", f.Last!["required"]);
        Assert.Equal(1, f.Denied);
    }

    [Fact]
    public void MetricsBucketCleansTheAction()
    {
        if (Fh.SkipWithout("metrics")) return;
        var f = new MetricsFeature();
        var h = WithSecret(Fh.MakeWith(null, null, (f, null)));
        Load(h, SecretArg());
        Load(h, Audio());
        Assert.DoesNotContain(f.Ops.Keys, k => k.Contains(Secret));
        Assert.Equal(1, f.Ops["episode.load:" + Mask].Count);
        Assert.Equal(1, f.Ops["episode.load:audio"].Count);
    }

    [Fact]
    public void MetricsBucketKeepsTheActionWithCleanOff()
    {
        if (Fh.SkipWithout("metrics")) return;
        var f = new MetricsFeature();
        var h = WithSecret(Fh.MakeWith(new Dictionary<string, object?>
        {
            ["clean"] = new Dictionary<string, object?> { ["active"] = false },
        }, null, (f, null)));
        Load(h, SecretArg());
        Assert.Equal(1, f.Ops["episode.load:" + Secret].Count);
    }

    [Fact]
    public void CostBucketCleansTheAction()
    {
        if (Fh.SkipWithout("cost")) return;
        var f = new CostFeature();
        var h = WithSecret(Fh.MakeWith(null, null, (f, new Dictionary<string, object?>
        {
            ["rates"] = new Dictionary<string, object?>
            {
                ["episode.load"] = 1,
                ["episode.load:" + Secret] = 7,
            },
        })));
        Load(h, SecretArg());
        Load(h, Audio());
        Assert.DoesNotContain(f.Ops.Keys, k => k.Contains(Secret));
        Assert.Equal(7.0, f.Ops["episode.load:" + Mask].Amount);
        Assert.Equal(1.0, f.Ops["episode.load:audio"].Amount);
        Assert.Equal(8.0, f.Total.Amount);
    }

    [Fact]
    public void SensitiveActionKeyMasksTheAction()
    {
        if (Fh.SkipWithout("rbac", "metrics", "cost")) return;
        var rbac = new RbacFeature();
        var metrics = new MetricsFeature();
        var cost = new CostFeature();
        var h = Fh.MakeWith(new Dictionary<string, object?>
        {
            ["clean"] = new Dictionary<string, object?> { ["keys"] = new List<object?> { "action" } },
        }, null,
            (rbac, new Dictionary<string, object?>
            {
                ["rules"] = new Dictionary<string, object?> { ["episode.load:audio"] = "audio" },
                ["permissions"] = new List<object?> { "audio" },
            }),
            (metrics, null),
            (cost, new Dictionary<string, object?>
            {
                ["rates"] = new Dictionary<string, object?> { ["episode.load:audio"] = 5 },
            }));
        Assert.True(Load(h, Audio()).Ok);
        Assert.Equal(Mask, rbac.Last!["action"]);
        Assert.Equal(1, metrics.Ops["episode.load:" + Mask].Count);
        Assert.Equal(5.0, cost.Ops["episode.load:" + Mask].Amount);
        Assert.Single(metrics.Ops);
        Assert.Single(cost.Ops);
    }

    // The sequence number is cleaned with the record it numbers.
    [Fact]
    public void AuditSequenceNumberUnderASensitiveKeyIsMasked()
    {
        if (Fh.SkipWithout("audit")) return;
        var f = new AuditFeature();
        var h = Fh.MakeWith(new Dictionary<string, object?>
        {
            ["clean"] = new Dictionary<string, object?> { ["keys"] = new List<object?> { "seq" } },
        }, null, (f, null));
        Load(h, Audio());
        Assert.Single(f.Records);
        Assert.Equal(Mask, f.Records[0]["seq"]);
    }

    [Fact]
    public void CostActionRateFallsBackToItsOperation()
    {
        if (Fh.SkipWithout("cost")) return;
        var f = new CostFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["rates"] = new Dictionary<string, object?>
            {
                ["episode.load"] = 2,
                ["*"] = 9,
            },
        }));
        Load(h, Audio());
        Assert.Equal(1, f.Ops["episode.load:audio"].Calls);
        Assert.Equal(2.0, f.Ops["episode.load:audio"].Amount);
    }
}

// --- one call, one id -----------------------------------------------------------

public class FeatureCorrelationTest
{
    [Fact]
    public void TelemetryDebugAndAuditCarryOneCallsContextId()
    {
        if (Fh.SkipWithout("telemetry", "debug", "audit")) return;
        var telemetry = new TelemetryFeature();
        var debug = new DebugFeature();
        var audit = new AuditFeature();
        var h = Fh.Make(null, (telemetry, null), (debug, null), (audit, null));
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "list" });
        static List<object?> Ids(List<Dictionary<string, object?>> recs) =>
            recs.Select(rec => rec.GetValueOrDefault("correlationId")).ToList();
        var calls = Ids(audit.Records);
        Assert.Equal(2, calls.Count);
        Assert.All(calls, id => Assert.True(id is string s && s != "", $"context id: {id}"));
        Assert.NotEqual(calls[0], calls[1]);
        Assert.Equal(calls, Ids(telemetry.Spans));
        Assert.Equal(calls, Ids(debug.Entries));
    }
}

// --- clienttrack ----------------------------------------------------------------

public class FeatureClienttrackTest
{
    [Fact]
    public void StableClientIdUniqueRequestIdsUa()
    {
        if (Fh.SkipWithout("clienttrack")) return;
        var rec = new FhRecorder();
        var f = new ClienttrackFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?>
        {
            ["clientName"] = "Acme",
            ["clientVersion"] = "2.0.0",
        }));
        h.Op(new FhOpSpec { Op = "load" });
        h.Op(new FhOpSpec { Op = "load" });
        var h0 = rec.Headers(0);
        var h1 = rec.Headers(1);
        Assert.Equal("Acme/2.0.0", h0["User-Agent"]);
        Assert.Equal(h0["X-Client-Id"], h1["X-Client-Id"]);
        Assert.NotEqual(h0["X-Request-Id"], h1["X-Request-Id"]);
        Assert.Equal(2, f.Requests);
    }

    [Fact]
    public void DoesNotClobberCallerUa()
    {
        if (Fh.SkipWithout("clienttrack")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new ClienttrackFeature(), null));
        h.Op(new FhOpSpec
        {
            Op = "load",
            Headers = new Dictionary<string, object?> { ["User-Agent"] = "mine" },
        });
        Assert.Equal("mine", rec.Headers(0)["User-Agent"]);
    }

    [Fact]
    public void InjectedIdgenFixedSession()
    {
        if (Fh.SkipWithout("clienttrack")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new ClienttrackFeature(), new Dictionary<string, object?>
        {
            ["sessionId"] = "S1",
            ["idgen"] = (Func<string, string>)(kind => kind + "-1"),
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("S1", rec.Headers(0)["X-Client-Id"]);
        Assert.Equal("request-1", rec.Headers(0)["X-Request-Id"]);
    }

    [Fact]
    public void InactiveStampsNothing()
    {
        if (Fh.SkipWithout("clienttrack")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch,
            (new ClienttrackFeature(), new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.False(rec.Headers(0).ContainsKey("X-Client-Id"),
            "inactive clienttrack must not stamp headers");
    }
}

// --- paging ---------------------------------------------------------------------

public class FeaturePagingTest
{
    // What the config says of a list's paging, the answer the list gets, the
    // requests it sends and the record it leaves. One with `answers` gets them in
    // turn, and its record is that of the last one.
    private const string PagingCases = """
        [
          {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
            "res": {"cursor": "c1", "meta": {"after": "c2"}},
            "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
          {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
            "res": {"cursor": "c1", "meta": {"after": ""}},
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
            "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
            "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
            "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
          {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
            "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
            "bodies": [{"page": 1}, {"page": 2}]},
          {"name": "a more flag that wins over a cursor",
            "page": {"cursor": "body.page.end", "more": "body.page.more"},
            "res": {"has_more": true, "page": {"end": "c9", "more": false}},
            "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
          {"name": "a total", "page": {"total": "body.meta.count"},
            "res": {"meta": {"count": 240}},
            "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
          {"name": "a total the header states", "page": {"total": "body.meta.count"},
            "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
            "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
          {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
            "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
            "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
          {"name": "a route that takes a cursor", "query": ["cursor"],
            "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
          {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
            "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
          {"name": "a blank cursor",
            "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
            "urls": ["/w", "/w?cursor=c2"],
            "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
          {"name": "a blank header",
            "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
              {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
            "urls": ["/w", "/w?page=2"],
            "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
          {"name": "a cursor of 0", "query": ["cursor"],
            "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
            "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a next page of 0",
            "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
              {"res": {}, "headers": {"x-next-page": "0"}}],
            "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "a next page of false",
            "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
            "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "more pages by their number", "query": ["page"],
            "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
              {"res": {"has_more": false}}],
            "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "more pages by their number in the body", "fields": ["page"],
            "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
            "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
            "bodies": [{"page": 1}, {"page": 2}]},
          {"name": "more pages and nothing to ask with",
            "answers": [{"res": {"has_more": true}}],
            "urls": ["/w"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
          {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
            "answers": [{"res": {"next": "/w?page=1"}}],
            "urls": ["/w?limit=5&page=1"],
            "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
          {"name": "the page number just asked for", "query": ["page"],
            "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
            "urls": ["/w?page=1", "/w?page=2"],
            "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
          {"name": "a cursor that comes back",
            "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
            "urls": ["/w", "/w?cursor=c2"],
            "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
          {"name": "a scroll until a page is empty", "query": ["cursor"],
            "page": {"cursor": "headers.x-cursor"},
            "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
              {"res": [2], "headers": {"x-cursor": "s1"}},
              {"res": [], "headers": {"x-cursor": "s1"}}],
            "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
            "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
          {"name": "an empty page with a new cursor", "query": ["cursor"],
            "page": {"cursor": "headers.x-cursor"},
            "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
            "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a link beside the cursor just asked for", "query": ["cursor"],
            "answers": [{"res": {"next_cursor": "c2"}},
              {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
            "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
            "paging": {"cursor": null, "hasMore": false}},
          {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
            "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
          {"name": "a cursor beside an empty next cursor",
            "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a link to another origin",
            "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
            "urls": ["/w"],
            "paging": {"next": null, "foreign": "https://other.test/w?page=2",
              "hasMore": false, "unreachable": true}},
          {"name": "a URL for the next page",
            "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
            "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
          {"name": "a path for the next page",
            "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
            "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
          {"name": "a page number where a next is a link", "options": {"next": "url"},
            "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
            "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
          {"name": "a next that is a page number", "query": ["page"],
            "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
            "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
            "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
          {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
            "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
            "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
            "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
            "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
            "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a link inside a next",
            "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
              {"res": {"next": {"page": 4}}}],
            "urls": ["/w", "/w?after=2", "/w?after=3"],
            "paging": {"next": null, "cursor": null, "hasMore": false}},
          {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
            "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
            "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
          {"name": "a next that is a flag", "query": ["page"],
            "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
          {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
            "answers": [{"res": {"meta": {"after": true}}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "an object where a cursor goes in the query", "query": ["cursor"],
            "answers": [{"res": {"next_cursor": {"id": 5}}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
            "body": {"about": "x"},
            "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
              {"res": {"next_cursor": {}}}],
            "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
            "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
          {"name": "a page count", "query": ["page"],
            "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
            "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
            "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
            "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
            "bodies": [{"page": 1}, {"page": 2}]},
          {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
            "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
              {"res": {"pages": [3], "limit": 2, "total": 4}}],
            "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
          {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
            "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
              {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
          {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
            "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
            "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
          {"name": "a page size of 0", "query": ["page"],
            "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
            "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
          {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
            "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
            "urls": ["/w?page=1", "/w?page=2"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a next link whose URL holds a comma", "query": ["page"],
            "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
            "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a next page given as an object", "query": ["page"],
            "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
              {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
            "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
            "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
            "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside a link that is not next", "query": ["page"],
            "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside an empty header", "query": ["page"],
            "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside a next of null", "query": ["page"],
            "answers": [{"res": {"totalPages": 3, "next": null}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
            "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count on a route that takes no page",
            "answers": [{"res": {"totalPages": 3}}],
            "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
            "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
              {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
            "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
            "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
              {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
            "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "a cursor under the name the model records", "query": ["marker"],
            "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
            "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
            "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
            "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
            "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
            "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
            "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
            "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
            "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a first page an option sets over the one the model records", "query": ["page"],
            "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
            "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
            "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
          {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
            "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
            "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
            "answers": [{"res": {"next_page": 2}}, {"res": {}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
            "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
            "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
              {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
            "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
            "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
          {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
            "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
          {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
            "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
            "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
        ]
        """;

    private static object? FromJson(object? text) =>
        StructRunner.ConvertElement(System.Text.Json.JsonDocument.Parse((string)text!).RootElement);

    // A point as the generated config writes it.
    private static Dictionary<string, object?> PagingPoint(Dictionary<string, object?> c)
    {
        if (c.GetValueOrDefault("vars") is List<object?> vars)
        {
            return new Dictionary<string, object?>
            {
                ["kind"] = "graphql",
                ["method"] = "POST",
                ["graphql"] = new Dictionary<string, object?>
                {
                    ["vars"] = vars.Select(name => (object?)new Dictionary<string, object?>
                    {
                        ["name"] = name,
                    }).ToList(),
                    ["page"] = new Dictionary<string, object?>
                    {
                        ["connpath"] = "data.w",
                        ["cursor"] = "pageInfo.endCursor",
                        ["more"] = "pageInfo.hasNextPage",
                    },
                },
            };
        }
        var transform = new Dictionary<string, object?> { ["res"] = "`body.items`" };
        if (c.GetValueOrDefault("page") is Dictionary<string, object?> page)
        {
            transform["page"] = page.ToDictionary(part => part.Key,
                part => part.Value is string path ? $"`{path}`" : part.Value);
        }
        var names = c.GetValueOrDefault("query") as List<object?> ?? new List<object?>();
        var point = new Dictionary<string, object?>
        {
            ["kind"] = "http",
            ["method"] = "GET",
            ["args"] = new Dictionary<string, object?>
            {
                ["query"] = names.Select(name => (object?)new Dictionary<string, object?>
                {
                    ["name"] = name, ["orig"] = name, ["kind"] = "query",
                }).ToList(),
            },
            ["transform"] = transform,
        };
        if (c.TryGetValue("fields", out var fields))
        {
            point["method"] = "POST";
            point["fields"] = fields;
        }
        return point;
    }

    private static Dictionary<string, object?> Numbered() =>
        PagingPoint(new Dictionary<string, object?> { ["query"] = new List<object?> { "page" } });

    [Fact]
    public void FollowsWhatTheConfigSays()
    {
        if (Fh.SkipWithout("paging")) return;
        foreach (var each in (List<object?>)FromJson(PagingCases)!)
        {
            var c = (Dictionary<string, object?>)each!;
            var name = c["name"];
            var answers = c.GetValueOrDefault("answers") as List<object?> ?? new List<object?> { c };
            var rec = new FhRecorder
            {
                Reply = (n, _) =>
                {
                    var answer = (Dictionary<string, object?>)answers[Math.Min(n, answers.Count) - 1]!;
                    return Fh.Response(200, answer.GetValueOrDefault("res"),
                        answer.GetValueOrDefault("headers") as Dictionary<string, object?>);
                },
            };
            var h = Fh.Make(rec.Fetch, (new PagingFeature(),
                c.GetValueOrDefault("options") as Dictionary<string, object?>));
            var pg = new Dictionary<string, object?>();
            var urls = (List<object?>)c["urls"]!;
            for (var n = 0; n < urls.Count; n++)
            {
                var point = PagingPoint(c);
                h.Op(new FhOpSpec
                {
                    Op = "list",
                    Method = (string)point["method"]!,
                    Path = "/w",
                    Point = point,
                    Body = c.TryGetValue("body", out var body)
                        ? new Dictionary<string, object?>((Dictionary<string, object?>)body!) : null,
                    Ctrl = new Dictionary<string, object?> { ["paging"] = pg },
                });
                Assert.Equal($"{name}: http://api.test{urls[n]}", $"{name}: {rec.Url(n)}");
                if (c.TryGetValue("bodies", out var bodies))
                {
                    var sent = rec.Fetchdef(n)["body"];
                    Assert.True(StructRunner.DeepEqual(((List<object?>)bodies!)[n], FromJson(sent)),
                        $"{name}: {sent}");
                }
                if (n + 1 < answers.Count)
                {
                    Assert.True(true.Equals(pg["hasMore"]), $"{name}: page {n + 1} is the last");
                }
                else if (n + 1 == answers.Count)
                {
                    foreach (var (part, want) in (Dictionary<string, object?>)c["paging"]!)
                    {
                        var got = pg.GetValueOrDefault(part);
                        Assert.True(StructRunner.DeepEqual(want, got), $"{name}: {part} is {got}");
                    }
                }
            }
        }
    }

    [Fact]
    public void StampsPageLimitAndReadsHeaders()
    {
        if (Fh.SkipWithout("paging")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(200, new Dictionary<string, object?>
            {
                ["items"] = new List<object?> { 1, 2 },
            }, new Dictionary<string, object?>
            {
                ["x-next-page"] = "2",
                ["x-total-count"] = "5",
                ["link"] = "</w?page=2>; rel=\"next\"",
            }),
        };
        var f = new PagingFeature();
        var h = Fh.Make(rec.Fetch, (f, new Dictionary<string, object?> { ["limit"] = 2 }));
        var res = h.Op(new FhOpSpec { Op = "list", Path = "/w", Point = Numbered() });
        Assert.Contains("page=1", rec.Url(0));
        Assert.Contains("limit=2", rec.Url(0));
        var paging = res.Result!.Paging!;
        Assert.Equal(2, ProjectNameSdk.Helpers.ToInt(paging["nextPage"]));
        Assert.Equal(5, ProjectNameSdk.Helpers.ToInt(paging["totalCount"]));
        Assert.Equal("/w?page=2", paging["next"]);
    }

    [Fact]
    public void BodyCursorAndExplicitCursor()
    {
        if (Fh.SkipWithout("paging")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(200, new Dictionary<string, object?>
            {
                ["nextCursor"] = "abc",
                ["hasMore"] = true,
            }, null),
        };
        var h = Fh.Make(rec.Fetch, (new PagingFeature(), null));
        var res = h.Op(new FhOpSpec
        {
            Op = "list",
            Path = "/w",
            Ctrl = new Dictionary<string, object?>
            {
                ["paging"] = new Dictionary<string, object?> { ["cursor"] = "xyz" },
            },
        });
        Assert.Contains("cursor=xyz", rec.Url(0));
        Assert.Equal("abc", res.Result!.Paging!["cursor"]);
        Assert.Equal(true, res.Result.Paging["hasMore"]);
    }

    // The documented hasMore loop, one request per page.
    private static List<string> Walk(Func<int, Dictionary<string, object?>> reply,
        out Dictionary<string, object?> paging, Dictionary<string, object?>? options = null)
    {
        var rec = new FhRecorder { Reply = (n, _) => reply(n) };
        var h = Fh.Make(rec.Fetch, (new PagingFeature(), options));
        paging = new Dictionary<string, object?>();
        var ctrl = new Dictionary<string, object?> { ["paging"] = paging };
        h.Op(new FhOpSpec { Op = "list", Path = "/w", Point = Numbered(), Ctrl = ctrl });
        while (true.Equals(paging["hasMore"]) && rec.Calls.Count < 4)
        {
            h.Op(new FhOpSpec { Op = "list", Path = "/w", Point = Numbered(), Ctrl = ctrl });
        }
        return Enumerable.Range(0, rec.Calls.Count).Select(rec.Url).ToList();
    }

    [Fact]
    public void BodyNextIsSentAsTheCursor()
    {
        if (Fh.SkipWithout("paging")) return;
        var pages = new object?[] { "c3", "c6", null };
        var urls = Walk(n => Fh.Response(200, new Dictionary<string, object?>
        {
            ["next"] = pages[n - 1],
        }, null), out var paging);
        Assert.Equal(new List<string>
        {
            "http://api.test/w?page=1",
            "http://api.test/w?cursor=c3",
            "http://api.test/w?cursor=c6",
        }, urls);
        Assert.Equal(false, paging["hasMore"]);
    }

    [Fact]
    public void BodyNextUrlIsTheNextRequest()
    {
        if (Fh.SkipWithout("paging")) return;
        var pages = new object?[]
        {
            "http://api.test/v2/w?cursor=c%2F3&limit=3", "/v2/w?cursor=c6", null,
        };
        var urls = Walk(n => Fh.Response(200, new Dictionary<string, object?>
        {
            ["next"] = pages[n - 1],
        }, null), out var paging);
        Assert.Equal(new List<string>
        {
            "http://api.test/w?page=1",
            "http://api.test/v2/w?cursor=c%2F3&limit=3",
            "http://api.test/v2/w?cursor=c6",
        }, urls);
        Assert.Equal(false, paging["hasMore"]);
    }

    [Fact]
    public void LinkNextUrlIsTheNextRequest()
    {
        if (Fh.SkipWithout("paging")) return;
        var links = new[] { "<http://api.test/w?after=b3>; rel=\"next\"", "</w?after=b6>; rel=\"next\"" };
        var urls = Walk(n => Fh.Response(200, new List<object?>(),
            n <= links.Length ? new Dictionary<string, object?> { ["link"] = links[n - 1] } : null),
            out var paging);
        Assert.Equal(new List<string>
        {
            "http://api.test/w?page=1",
            "http://api.test/w?after=b3",
            "http://api.test/w?after=b6",
        }, urls);
        Assert.Equal(false, paging["hasMore"]);
    }

    [Fact]
    public void QueryOnlyLinkKeepsThePath()
    {
        if (Fh.SkipWithout("paging")) return;
        var links = new[] { "</v1/items?page=2>; rel=\"next\"", "<?page=3>; rel=\"next\"" };
        var urls = Walk(n => Fh.Response(200, new List<object?>(),
            n <= links.Length ? new Dictionary<string, object?> { ["link"] = links[n - 1] } : null),
            out _);
        Assert.Equal(new List<string>
        {
            "http://api.test/w?page=1",
            "http://api.test/v1/items?page=2",
            "http://api.test/v1/items?page=3",
        }, urls);
    }

    [Fact]
    public void PathRelativeLinkResolvesAgainstTheRequest()
    {
        if (Fh.SkipWithout("paging")) return;
        var links = new[] { "</v1/items?page=2>; rel=\"next\"", "<more?page=3>; rel=\"next\"" };
        var urls = Walk(n => Fh.Response(200, new List<object?>(),
            n <= links.Length ? new Dictionary<string, object?> { ["link"] = links[n - 1] } : null),
            out _);
        Assert.Equal(new List<string>
        {
            "http://api.test/w?page=1",
            "http://api.test/v1/items?page=2",
            "http://api.test/v1/more?page=3",
        }, urls);
    }

    [Fact]
    public void ForeignLinkEndsTheWalk()
    {
        if (Fh.SkipWithout("paging")) return;
        var urls = Walk(n => Fh.Response(200, new List<object?>(), new Dictionary<string, object?>
        {
            ["link"] = "<https://elsewhere.test/w?after=b3>; rel=\"next\"",
        }), out var paging);
        Assert.Equal(new List<string> { "http://api.test/w?page=1" }, urls);
        Assert.Equal(false, paging["hasMore"]);
        Assert.Equal("https://elsewhere.test/w?after=b3", paging["foreign"]);
    }

    [Fact]
    public void CursorModeSendsASlashCursor()
    {
        if (Fh.SkipWithout("paging")) return;
        var pages = new object?[] { "/c3", null };
        var urls = Walk(n => Fh.Response(200, new Dictionary<string, object?>
        {
            ["next"] = pages[n - 1],
        }, null), out var paging, new Dictionary<string, object?> { ["next"] = "cursor" });
        Assert.Equal(new List<string> { "http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3" }, urls);
        Assert.Equal(false, paging["hasMore"]);
    }

    [Fact]
    public void NonListNotPaged()
    {
        if (Fh.SkipWithout("paging")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new PagingFeature(), null));
        h.Op(new FhOpSpec { Op = "load", Path = "/w/1", Point = Numbered() });
        Assert.DoesNotContain("page=", rec.Url(0));
    }

    [Fact]
    public void InactiveStampsNothing()
    {
        if (Fh.SkipWithout("paging")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch,
            (new PagingFeature(), new Dictionary<string, object?> { ["active"] = false }));
        h.Op(new FhOpSpec { Op = "list", Path = "/w", Point = Numbered() });
        Assert.DoesNotContain("page=", rec.Url(0));
    }

    private static Dictionary<string, object?> Declaring(string url) => new()
    {
        ["servers"] = new List<object?> { new Dictionary<string, object?> { ["url"] = url } },
    };

    private static Dictionary<string, object?> Linked(string link) => new() { ["link"] = link };

    [Fact]
    public void ALinkToAServerTheOperationDeclaresIsFollowedThere()
    {
        if (Fh.SkipWithout("paging")) return;
        var point = Declaring("https://files.api.test/v1");
        var rec = new FhRecorder
        {
            Reply = (n, _) => 1 == n
                ? Fh.Response(200, new List<object?> { 1 },
                    Linked("<https://files.api.test/v1/widget?after=b3>; rel=\"next\""))
                : Fh.Response(200, new List<object?> { 2 }, null),
        };
        var h = Fh.Make(rec.Fetch, (new PagingFeature(), null));
        var pg = new Dictionary<string, object?>();
        var ctrl = new Dictionary<string, object?> { ["paging"] = pg };
        h.Op(new FhOpSpec { Op = "list", Path = "/widget", Ctrl = ctrl, Point = point });
        Assert.Null(pg.GetValueOrDefault("foreign"));
        Assert.Equal(true, pg["hasMore"]);
        h.Op(new FhOpSpec { Op = "list", Path = "/widget", Ctrl = ctrl, Point = point });
        Assert.Equal(new List<string> { "http://api.test/widget", "https://files.api.test/v1/widget?after=b3" },
            new List<string> { rec.Url(0), rec.Url(1) });
        Assert.Equal(false, pg["hasMore"]);

        var other = new FhRecorder
        {
            Reply = (n, _) => Fh.Response(200, new List<object?> { 1 },
                Linked("<https://files.api.test/v1/widget?after=b3>; rel=\"next\"")),
        };
        var without = Fh.Make(other.Fetch, (new PagingFeature(), null));
        var alone = new Dictionary<string, object?>();
        without.Op(new FhOpSpec { Op = "list", Path = "/widget", Ctrl = new Dictionary<string, object?> { ["paging"] = alone } });
        Assert.Equal("https://files.api.test/v1/widget?after=b3", alone["foreign"]);
        Assert.Equal(false, alone["hasMore"]);
    }

    [Fact]
    public void APathInALinkFromADeclaredServerItFollowedStaysOnThatServer()
    {
        if (Fh.SkipWithout("paging")) return;
        var point = Declaring("https://files.api.test/v1");
        var links = new[] { "<https://files.api.test/v1/widget?after=b3>; rel=\"next\"", "</v1/widget?after=c4>; rel=\"next\"" };
        var rec = new FhRecorder
        {
            Reply = (n, _) => Fh.Response(200, new List<object?> { n }, n <= links.Length ? Linked(links[n - 1]) : null),
        };
        var h = Fh.Make(rec.Fetch, (new PagingFeature(), null));
        var pg = new Dictionary<string, object?>();
        var ctrl = new Dictionary<string, object?> { ["paging"] = pg };
        h.Op(new FhOpSpec { Op = "list", Path = "/widget", Ctrl = ctrl, Point = point });
        h.Op(new FhOpSpec { Op = "list", Path = "/widget", Ctrl = ctrl, Point = point });
        Assert.Equal("https://files.api.test/v1/widget?after=c4", pg["next"]);
        h.Op(new FhOpSpec { Op = "list", Path = "/widget", Ctrl = ctrl, Point = point });
        Assert.Equal(new List<string>
        {
            "http://api.test/widget", "https://files.api.test/v1/widget?after=b3",
            "https://files.api.test/v1/widget?after=c4",
        }, new List<string> { rec.Url(0), rec.Url(1), rec.Url(2) });
        Assert.Equal(false, pg["hasMore"]);
    }
}

// --- requests to other origins --------------------------------------------------

public class FeatureOriginTest
{
    private static Context Call(FhHarness h, Dictionary<string, object?>? point)
    {
        var ctx = h.Utility.MakeContext(new Dictionary<string, object?> { ["opname"] = "load" }, h.Rootctx);
        ctx.Point = point;
        return ctx;
    }

    // As a transport that followed a redirect reports the answer: with the URL
    // it came from.
    private static Dictionary<string, object?> Landed(string? url, int cost)
    {
        var res = Fh.Response(200, new Dictionary<string, object?> { ["ok"] = true },
            new Dictionary<string, object?> { ["x-cost"] = cost.ToString(System.Globalization.CultureInfo.InvariantCulture) });
        if (null != url)
        {
            res["url"] = url;
        }
        return res;
    }

    private static Dictionary<string, object?> Get() => new()
    {
        ["method"] = "GET", ["headers"] = new Dictionary<string, object?>(),
    };

    private static Dictionary<string, object?> Elsewhere() => new() { ["method"] = "GET" };

    private static Dictionary<string, object?> Paced(FhClock clock) => new()
    {
        ["rate"] = 1, ["burst"] = 3, ["now"] = (Func<long>)clock.Now, ["sleep"] = (Action<int>)clock.Sleep,
    };

    private static Dictionary<string, object?> Priced() => new() { ["header"] = "x-cost", ["unit"] = 1 };

    private static string Text(object? headers) =>
        headers is IDictionary<string, object?> held
            ? string.Join(",", held.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv => kv.Key + "=" + kv.Value))
            : "";

    [Fact]
    public void CostRatelimitAndCacheLeaveABareRequestOutOfWhatTheyCount()
    {
        if (Fh.SkipWithout("cost", "ratelimit", "cache")) return;
        var sent = new List<string>();
        var clock = new FhClock();
        var cost = new CostFeature();
        var ratelimit = new RatelimitFeature();
        var cache = new CacheFeature();
        var h = Fh.Make((ctx, url, fetchdef) =>
        {
            lock (sent)
            {
                sent.Add((Util.SdkUtility.IsBare(fetchdef) ? "bare " : "api ") + url);
            }
            return Landed(null, 5);
        },
            (cost, new Dictionary<string, object?> { ["header"] = "x-cost" }),
            (ratelimit, Paced(clock)),
            (cache, new Dictionary<string, object?> { ["ttl"] = 10000 }));

        for (var i = 0; i < 4; i++)
        {
            var res = Util.SdkUtility.BareRequest(Call(h, null), "http://files.elsewhere.test/file", Elsewhere());
            Assert.Equal(200, StructUtils.GetProp(res, "status"));
        }
        Assert.Equal(Enumerable.Repeat("bare http://files.elsewhere.test/file", 4).ToList(), sent);
        Assert.Equal(0, cost.Total.Attempts);
        Assert.Null(cost.Last);
        Assert.Equal(0, ratelimit.Throttled);
        Assert.Equal(0, cache.Hit + cache.Miss);

        for (var i = 0; i < 4; i++)
        {
            h.Utility.Fetcher(Call(h, null), "http://api.test/ok", Get());
        }
        Assert.Equal(new List<string> { "api http://api.test/ok" }, sent.Skip(4).ToList());
        Assert.Equal(1, cost.Total.Attempts);
        Assert.Equal("header", cost.Last!.Source);
        Assert.Equal(3, cache.Hit);
        Assert.Equal(1, cache.Miss);
    }

    [Fact]
    public void RatelimitPacesTheApisRequestsAlone()
    {
        if (Fh.SkipWithout("ratelimit")) return;
        var clock = new FhClock();
        var ratelimit = new RatelimitFeature();
        var h = Fh.Make((ctx, url, fetchdef) => Landed(null, 0), (ratelimit, Paced(clock)));
        for (var i = 0; i < 4; i++)
        {
            Util.SdkUtility.BareRequest(Call(h, null), "http://files.elsewhere.test/file", Elsewhere());
        }
        Assert.Equal(0, ratelimit.Throttled);
        for (var i = 0; i < 4; i++)
        {
            h.Utility.Fetcher(Call(h, null), "http://api.test/ok", Get());
        }
        Assert.Equal(1, ratelimit.Throttled);
    }

    [Fact]
    public void EveryFeatureThatWrapsTheTransportPassesABareRequestOnUntouched()
    {
        var features = new List<(string, Func<(BaseFeature, Dictionary<string, object?>?)>)>
        {
            ("cache", () => (new CacheFeature(), null)),
            ("cost", () => (new CostFeature(), new Dictionary<string, object?> { ["header"] = "x-cost" })),
            ("netsim", () => (new NetsimFeature(), null)),
            ("proxy", () => (new ProxyFeature(), new Dictionary<string, object?> { ["url"] = "http://proxy.example.test:3128" })),
            ("ratelimit", () => (new RatelimitFeature(), new Dictionary<string, object?> { ["rate"] = 100 })),
            ("retry", () => (new RetryFeature(), null)),
            ("timeout", () => (new TimeoutFeature(), new Dictionary<string, object?> { ["ms"] = 5000 })),
        };
        foreach (var (name, make) in features)
        {
            if (Fh.SkipWithout(name)) return;
            var sent = new List<Dictionary<string, object?>>();
            var h = Fh.Make((ctx, url, fetchdef) =>
            {
                lock (sent)
                {
                    sent.Add(fetchdef);
                }
                return Fh.Response(403, new Dictionary<string, object?>(), null);
            }, make());
            var stated = new Dictionary<string, object?>
            {
                ["content-type"] = "application/octet-stream", ["range"] = "bytes=0-9",
            };
            var res = Util.SdkUtility.BareRequest(Call(h, null), "http://files.elsewhere.test/denied",
                new Dictionary<string, object?> { ["method"] = "GET", ["headers"] = new Dictionary<string, object?>(stated) });
            Assert.True(Equals(403, StructUtils.GetProp(res, "status")), name);
            Assert.True(1 == sent.Count, name + ": sent " + sent.Count + " times");
            Assert.True(Text(stated) == Text(sent[0].GetValueOrDefault("headers")), name);
            Assert.True(Util.SdkUtility.IsBare(sent[0]), name);
        }
    }

    [Fact]
    public void CostReadsAPriceOnlyFromAnAnswerOnTheApisOrigins()
    {
        if (Fh.SkipWithout("cost")) return;
        var point = new Dictionary<string, object?>
        {
            ["servers"] = new List<object?> { new Dictionary<string, object?> { ["url"] = "https://files.api.test/v1" } },
        };
        var cases = new (string, Dictionary<string, object?>, string)[]
        {
            ("http://api.test/landed", point, "header"),
            ("https://files.api.test/landed", point, "header"),
            ("https://elsewhere.test/landed", point, "unit"),
            ("https://files.api.test/landed", new Dictionary<string, object?>(), "unit"),
        };
        foreach (var (landed, at, source) in cases)
        {
            var cost = new CostFeature();
            var h = Fh.Make((ctx, url, fetchdef) => Landed(landed, 5), (cost, Priced()));
            h.Utility.Fetcher(Call(h, at), "http://api.test/up", Get());
            Assert.True(source == cost.Last!.Source, landed + " " + at.Count + ": " + cost.Last.Source);
        }
    }

    [Fact]
    public void CostReadsAPriceFromAnAnswerThatNamesNoOrigin()
    {
        if (Fh.SkipWithout("cost")) return;
        foreach (var baseUrl in new[] { "", "http://api.test" })
        {
            var cost = new CostFeature();
            var h = Fh.MakeWith(new Dictionary<string, object?> { ["base"] = baseUrl },
                (ctx, url, fetchdef) => Landed(null, 5), (cost, Priced()));
            h.Utility.Fetcher(Call(h, null), "/widget/w1", Get());
            Assert.True("header" == cost.Last!.Source, baseUrl + ": " + cost.Last.Source);
        }
    }

    [Fact]
    public void BehindTheCacheCostStillReadsNoPriceFromAnAnswerAnotherOriginGave()
    {
        if (Fh.SkipWithout("cost", "cache")) return;
        var cost = new CostFeature();
        var cache = new CacheFeature();
        var h = Fh.Make((ctx, url, fetchdef) => Landed("https://elsewhere.test/landed", 5),
            (cache, new Dictionary<string, object?> { ["ttl"] = 10000 }),
            (cost, Priced()));
        foreach (var round in new[] { "stored", "replayed" })
        {
            var res = h.Utility.Fetcher(Call(h, null), "http://api.test/up-other", Get());
            Assert.True(Equals(200, StructUtils.GetProp(res, "status")), round);
            Assert.True(Equals("https://elsewhere.test/landed", StructUtils.GetProp(res, "url")), round);
            Assert.True("unit" == cost.Last!.Source, round + ": " + cost.Last.Source);
        }
        Assert.Equal(1, cache.Hit);
    }
}

// --- streaming ------------------------------------------------------------------

public class FeatureStreamingTest
{
    [Fact]
    public void StreamsListItems()
    {
        if (Fh.SkipWithout("streaming")) return;
        var clock = new FhClock();
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(200,
                new List<object?> { "a", "b", "c" }, null),
        };
        var h = Fh.Make(rec.Fetch, (new StreamingFeature(), new Dictionary<string, object?>
        {
            ["chunkDelay"] = 5,
            ["sleep"] = (Action<int>)clock.Sleep,
        }));
        var res = h.Op(new FhOpSpec { Op = "list", Path = "/w" });
        Assert.True(res.Result!.Streaming, "expected streaming result");
        var seen = res.Result.Stream!().ToList();
        Assert.True(StructRunner.DeepEqual(seen, new List<object?> { "a", "b", "c" }),
            "expected streamed items");
        Assert.Equal(15, clock.T);
    }

    [Fact]
    public void BatchesWithChunksize()
    {
        if (Fh.SkipWithout("streaming")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) => Fh.Response(200,
                new List<object?> { 1, 2, 3, 4, 5 }, null),
        };
        var h = Fh.Make(rec.Fetch,
            (new StreamingFeature(), new Dictionary<string, object?> { ["chunkSize"] = 2 }));
        var res = h.Op(new FhOpSpec { Op = "list", Path = "/w" });
        var batches = res.Result!.Stream!().ToList();
        var want = new List<object?>
        {
            new List<object?> { 1, 2 },
            new List<object?> { 3, 4 },
            new List<object?> { 5 },
        };
        Assert.True(StructRunner.DeepEqual(batches, want),
            "expected chunked batches");
    }

    [Fact]
    public void FailedResultIsNotStreamed()
    {
        if (Fh.SkipWithout("streaming")) return;
        var rec = new FhRecorder
        {
            Reply = (_, _) =>
            {
                var res = Fh.Response(200, new List<object?>(), null);
                res["err"] = new Exception("terminated");
                return res;
            },
        };
        var f = new StreamingFeature();
        var h = Fh.Make(rec.Fetch, (f, null));
        var res = h.Op(new FhOpSpec { Op = "list", Path = "/w" });
        Assert.False(res.Ok);
        Assert.False(res.Result!.Streaming || res.Result.Stream != null,
            "a failed result must keep no stream");
        Assert.Equal(0, f.Opened);
    }

    [Fact]
    public void EmptyListStreamsNothing()
    {
        if (Fh.SkipWithout("streaming")) return;
        var rec = new FhRecorder { Reply = (_, _) => Fh.Response(200, new List<object?>(), null) };
        var h = Fh.Make(rec.Fetch, (new StreamingFeature(), null));
        var res = h.Op(new FhOpSpec { Op = "list", Path = "/w" });
        Assert.Empty(res.Result!.Stream!().ToList());
    }

    [Fact]
    public void NonListNotStreamed()
    {
        if (Fh.SkipWithout("streaming")) return;
        var h = Fh.Make(null, (new StreamingFeature(), null));
        var res = h.Op(new FhOpSpec { Op = "load" });
        Assert.False(res.Result!.Streaming || res.Result.Stream != null,
            "expected no stream on a non-list op");
    }

    [Fact]
    public void InactiveIsNoop()
    {
        if (Fh.SkipWithout("streaming")) return;
        var f = new StreamingFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?> { ["active"] = false }));
        var res = h.Op(new FhOpSpec { Op = "list", Path = "/w" });
        Assert.False(res.Result!.Streaming, "inactive streaming must not attach");
        Assert.Equal(0, f.Opened);
    }
}

// --- proxy ----------------------------------------------------------------------

public class FeatureProxyTest
{
    [Fact]
    public void RoutesThroughProxy()
    {
        if (Fh.SkipWithout("proxy")) return;
        var rec = new FhRecorder();
        var f = new ProxyFeature();
        var h = Fh.Make(rec.Fetch,
            (f, new Dictionary<string, object?> { ["url"] = "http://proxy:8080" }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.Equal("http://proxy:8080", rec.Fetchdef(0)["proxy"]);
        Assert.Equal(1, f.Routed);
    }

    [Fact]
    public void BypassesNoproxyHosts()
    {
        if (Fh.SkipWithout("proxy")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new ProxyFeature(), new Dictionary<string, object?>
        {
            ["url"] = "http://proxy:8080",
            ["noProxy"] = new List<object?> { "api.test" },
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.False(rec.Fetchdef(0).ContainsKey("proxy"),
            "expected noProxy bypass");
    }

    [Fact]
    public void FromenvReadsHttpsProxy()
    {
        if (Fh.SkipWithout("proxy")) return;
        var prev = Environment.GetEnvironmentVariable("HTTPS_PROXY");
        Environment.SetEnvironmentVariable("HTTPS_PROXY", "http://env-proxy:8080");
        try
        {
            var rec = new FhRecorder();
            var h = Fh.Make(rec.Fetch,
                (new ProxyFeature(), new Dictionary<string, object?> { ["fromEnv"] = true }));
            h.Op(new FhOpSpec { Op = "load" });
            Assert.Equal("http://env-proxy:8080", rec.Fetchdef(0)["proxy"]);
        }
        finally
        {
            Environment.SetEnvironmentVariable("HTTPS_PROXY", prev);
        }
    }

    [Fact]
    public void FromenvFillsAnEmptyOption()
    {
        if (Fh.SkipWithout("proxy")) return;
        var vars = new[] { ("HTTPS_PROXY", "http://env-proxy:8080"), ("NO_PROXY", "api.test") };
        var prev = vars.Select(v => (v.Item1, Environment.GetEnvironmentVariable(v.Item1))).ToList();
        foreach (var (key, value) in vars) Environment.SetEnvironmentVariable(key, value);
        try
        {
            foreach (var (noProxy, expected) in new (List<object?>, string?)[]
                { (new(), null), (new() { "other.test" }, "http://env-proxy:8080") })
            {
                var rec = new FhRecorder();
                var h = Fh.Make(rec.Fetch, (new ProxyFeature(), new Dictionary<string, object?>
                {
                    ["fromEnv"] = true,
                    ["url"] = "",
                    ["noProxy"] = noProxy,
                }));
                h.Op(new FhOpSpec { Op = "load" });
                rec.Fetchdef(0).TryGetValue("proxy", out var proxy);
                Assert.Equal(expected, proxy);
            }
        }
        finally
        {
            foreach (var (key, value) in prev) Environment.SetEnvironmentVariable(key, value);
        }
    }

    [Fact]
    public void AnEmptyUrlIsNoUrl()
    {
        if (Fh.SkipWithout("proxy")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new ProxyFeature(), new Dictionary<string, object?>
        {
            ["url"] = "",
            ["noProxy"] = new List<object?>(),
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.False(rec.Fetchdef(0).ContainsKey("proxy"), "an empty url must not route");
    }

    [Fact]
    public void NoUrlIsNoop()
    {
        if (Fh.SkipWithout("proxy")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new ProxyFeature(), null));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.False(rec.Fetchdef(0).ContainsKey("proxy"),
            "expected no proxy annotation");
    }

    [Fact]
    public void InactiveDoesNotWrap()
    {
        if (Fh.SkipWithout("proxy")) return;
        var rec = new FhRecorder();
        var h = Fh.Make(rec.Fetch, (new ProxyFeature(), new Dictionary<string, object?>
        {
            ["active"] = false,
            ["url"] = "http://proxy:8080",
        }));
        h.Op(new FhOpSpec { Op = "load" });
        Assert.False(rec.Fetchdef(0).ContainsKey("proxy"),
            "inactive proxy must not route");
    }
}

// --- composition ----------------------------------------------------------------

public class FeatureCompositionTest
{
    [Fact]
    public void CacheHitSkipsSimulatedFailure()
    {
        if (Fh.SkipWithout("cache", "netsim")) return;
        var nf = new NetsimFeature();
        var h = Fh.Make(null,
            (nf, new Dictionary<string, object?> { ["failEvery"] = 2 }),
            (new CacheFeature(), new Dictionary<string, object?> { ["ttl"] = 10000 }));
        var first = h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        Assert.True(first.Ok, $"first load should succeed: {first.Err}");
        var second = h.Op(new FhOpSpec { Op = "load", Path = "/w" });
        Assert.True(second.Ok, $"second load should hit the cache: {second.Err}");
        Assert.Equal(1, nf.Calls);
    }
}

// --- file transfers ----------------------------------------------------------------
// What retry, metrics, audit and validate do around a file transfer.

public class FeatureFileTransferTest
{
    private static readonly byte[] Abc = Encoding.UTF8.GetBytes("abc");

    // A transport answering each call in turn, keeping the body each one sent.
    private sealed class Answers
    {
        public readonly List<byte[]?> Bodies = new();
        private readonly int[] _statuses;

        public Answers(params int[] statuses)
        {
            _statuses = statuses;
        }

        public object? Fetch(Context ctx, string url, Dictionary<string, object?> def)
        {
            var body = def.GetValueOrDefault("body");
            if (body is Stream stream)
            {
                using var all = new MemoryStream();
                stream.CopyTo(all);
                Bodies.Add(all.ToArray());
            }
            else
            {
                Bodies.Add(body as byte[]);
            }
            var status = _statuses[Math.Min(Bodies.Count - 1, _statuses.Length - 1)];
            return Fh.Response(status, null, null);
        }
    }

    private static (FetcherFunc Fetch, FhHarness H) Retrying(Answers answers)
    {
        var h = Fh.Make(answers.Fetch, (new RetryFeature(), new Dictionary<string, object?>
        {
            ["retries"] = 3,
            ["minDelay"] = 0,
            ["jitter"] = false,
            ["sleep"] = (Action<int>)(_ => { }),
        }));
        return (h.Utility.Fetcher, h);
    }

    private static Dictionary<string, object?> Def(string method, object? body, Func<Stream>? reopen = null,
        Dictionary<string, object?>? headers = null)
    {
        var def = new Dictionary<string, object?>
        {
            ["method"] = method,
            ["headers"] = headers ?? new Dictionary<string, object?>(),
            ["body"] = body,
        };
        if (reopen != null)
        {
            def["reopen"] = reopen;
        }
        return def;
    }

    [Fact]
    public void AStreamIsSentAgainOnlyFromItsReopen()
    {
        if (Fh.SkipWithout("retry")) return;
        var answers = new Answers(503, 503, 200);
        var (fetch, h) = Retrying(answers);
        var reopened = 0;
        var res = fetch(h.Rootctx, "http://api.test/x", Def("PUT", new MemoryStream(Abc),
            () => { reopened++; return new MemoryStream(Abc); }));
        Assert.Equal(200, (res as Dictionary<string, object?>)?["status"]);
        Assert.Equal(2, reopened);
        Assert.Equal(3, answers.Bodies.Count);
        Assert.All(answers.Bodies, body => Assert.Equal(Abc, body));
    }

    [Fact]
    public void AStreamWithNoReopenIsSpent()
    {
        if (Fh.SkipWithout("retry")) return;
        var answers = new Answers(503);
        var (fetch, h) = Retrying(answers);
        var err = Assert.Throws<ProjectNameError>(() =>
            fetch(h.Rootctx, "http://api.test/x", Def("PUT", new MemoryStream(Abc))));
        Assert.Single(answers.Bodies);
        Assert.Equal("binary_source_spent", err.Code);
        Assert.Contains("status 503", err.Message);
        Assert.Contains("cannot be sent again", err.Message);
        Assert.Equal(503, (err.Cause as Dictionary<string, object?>)?["status"]);
    }

    [Fact]
    public void AStreamIsRetriedOnlyWhereTheMethodMayBeRepeated()
    {
        if (Fh.SkipWithout("retry")) return;
        var answers = new Answers(503, 200);
        var (fetch, h) = Retrying(answers);
        var res = fetch(h.Rootctx, "http://api.test/x", Def("POST", new MemoryStream(Abc),
            () => new MemoryStream(Abc)));
        Assert.Equal(503, (res as Dictionary<string, object?>)?["status"]);
        Assert.Single(answers.Bodies);

        var keyed = new Answers(503, 200);
        (fetch, h) = Retrying(keyed);
        res = fetch(h.Rootctx, "http://api.test/x", Def("POST", new MemoryStream(Abc),
            () => new MemoryStream(Abc), new Dictionary<string, object?> { ["Idempotency-Key"] = "k1" }));
        Assert.Equal(200, (res as Dictionary<string, object?>)?["status"]);
        Assert.Equal(2, keyed.Bodies.Count);
    }

    [Fact]
    public void BytesAreRetriedAsEver()
    {
        if (Fh.SkipWithout("retry")) return;
        var answers = new Answers(503, 503, 200);
        var (fetch, h) = Retrying(answers);
        var res = fetch(h.Rootctx, "http://api.test/x", Def("POST", Abc));
        Assert.Equal(200, (res as Dictionary<string, object?>)?["status"]);
        Assert.Equal(3, answers.Bodies.Count);
    }

    private sealed class Breaks : Stream
    {
        private bool _sent;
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
            if (_sent)
            {
                throw new IOException("the body broke");
            }
            _sent = true;
            Encoding.UTF8.GetBytes("half").CopyTo(buffer, offset);
            return 4;
        }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    [Fact]
    public void ADownloadThatFailsInsideItsBodyIsNotRequestedAgain()
    {
        if (Fh.SkipWithout("retry")) return;
        var calls = 0;
        var h = Fh.Make((ctx, url, def) =>
        {
            calls++;
            var res = Fh.Response(200, null, null);
            res["body"] = new Breaks();
            return res;
        }, (new RetryFeature(), new Dictionary<string, object?> { ["retries"] = 3, ["minDelay"] = 0 }));
        var got = h.Utility.Fetcher(h.Rootctx, "http://api.test/x", Def("GET", null));
        Assert.Equal(1, calls);
        var body = (Stream)((Dictionary<string, object?>)got!)["body"]!;
        Assert.Throws<IOException>(() => body.CopyTo(Stream.Null));
    }

    private static void Transfers(FhHarness h)
    {
        Dictionary<string, object?> Ctrl(params (string, object?)[] pairs) => new()
        {
            ["transfer"] = pairs.ToDictionary(p => p.Item1, p => p.Item2),
        };
        var audio = new Dictionary<string, object?> { ["$action"] = "audio" };
        h.Op(new FhOpSpec { Entity = "episode", Op = "load", Reqmatch = audio,
            Ctrl = Ctrl(("slot", "audio"), ("direction", "read"), ("count", 5L)) });
        h.Op(new FhOpSpec { Entity = "episode", Op = "load", Reqmatch = audio,
            Ctrl = Ctrl(("slot", "audio"), ("direction", "read"), ("bytes", new byte[3])) });
        h.Op(new FhOpSpec { Entity = "episode", Op = "update", Reqdata = audio, Body = "abcd",
            Ctrl = Ctrl(("slot", "audio"), ("direction", "write")) });
        h.Op(new FhOpSpec { Entity = "episode", Op = "list" });
    }

    [Fact]
    public void MetricsCountTheBytesATransferMoved()
    {
        if (Fh.SkipWithout("metrics")) return;
        var f = new MetricsFeature();
        Transfers(Fh.Make(null, (f, null)));
        Assert.Equal(8, f.Total.Bytes?.Read);
        Assert.Equal(4, f.Total.Bytes?.Written);
        Assert.Equal(8, f.Ops["episode.load:audio"].Bytes?.Read);
        Assert.Equal(0, f.Ops["episode.load:audio"].Bytes?.Written);
        Assert.Null(f.Ops["episode.list"].Bytes);
    }

    // A stream() hands its body over: recorded with no byte count.
    [Fact]
    public void AStreamedTransferIsRecordedAsHandedOver()
    {
        if (Fh.SkipWithout("metrics") || Fh.SkipWithout("audit")) return;
        var metrics = new MetricsFeature();
        var audit = new AuditFeature();
        var h = Fh.Make(null, (metrics, null), (audit, null));
        var audio = new Dictionary<string, object?> { ["$action"] = "audio" };
        h.Op(new FhOpSpec { Entity = "episode", Op = "load", Reqmatch = audio,
            Ctrl = new Dictionary<string, object?> { ["transfer"] = new Dictionary<string, object?>
            {
                ["slot"] = "audio", ["direction"] = "read", ["count"] = 0L, ["streamed"] = true,
            } } });
        Assert.Null(metrics.Total.Bytes);
        Assert.Equal(true, audit.Records[0].GetValueOrDefault("streamed"));
        Assert.False(audit.Records[0].ContainsKey("bytes"));
        h.Op(new FhOpSpec { Entity = "episode", Op = "load", Reqmatch = audio,
            Ctrl = new Dictionary<string, object?> { ["transfer"] = new Dictionary<string, object?>
            {
                ["slot"] = "audio", ["direction"] = "read", ["count"] = 6L,
            } } });
        Assert.Equal(6, metrics.Total.Bytes?.Read);
        Assert.Equal(0, metrics.Total.Bytes?.Written);
        Assert.Equal(6L, audit.Records[1]["bytes"]);
        Assert.False(audit.Records[1].ContainsKey("streamed"));
    }

    [Fact]
    public void AuditRecordsTheSlotAndBytesOfATransfer()
    {
        if (Fh.SkipWithout("audit")) return;
        var f = new AuditFeature();
        Transfers(Fh.Make(null, (f, null)));
        Assert.Equal(new object?[] { "load", "audio", 5L },
            new[] { f.Records[0]["op"], f.Records[0]["slot"], f.Records[0]["bytes"] });
        Assert.Equal(new object?[] { "load", "audio", 3L },
            new[] { f.Records[1]["op"], f.Records[1]["slot"], f.Records[1]["bytes"] });
        Assert.Equal(new object?[] { "update", "audio", 4L },
            new[] { f.Records[2]["op"], f.Records[2]["slot"], f.Records[2]["bytes"] });
        Assert.Equal("list", f.Records[3]["op"]);
        Assert.False(f.Records[3].ContainsKey("slot") || f.Records[3].ContainsKey("bytes"));
    }

    private static readonly string Open = ((char)96) + "$OPEN" + ((char)96);
    private static readonly string Str = ((char)96) + "$STRING" + ((char)96);

    // validate's verdict on a create whose `audio` field was lifted.
    private static (ProjectNameError? Err, List<Dictionary<string, object?>> Invalid) Validate(
        object? audio, bool lifted = true, bool strict = false, string mode = "throw", object? title = null)
    {
        var invalid = new List<Dictionary<string, object?>>();
        var f = new ValidateFeature();
        var h = Fh.Make(null, (f, new Dictionary<string, object?>
        {
            ["strict"] = strict,
            ["mode"] = mode,
            ["onInvalid"] = (Action<Dictionary<string, object?>>)(r => invalid.Add(r)),
        }));
        var spec = new Dictionary<string, object?>
        {
            ["doc"] = new Dictionary<string, object?>
            {
                ["op"] = new Dictionary<string, object?>
                {
                    ["create"] = strict
                        ? new Dictionary<string, object?> { ["title"] = Str, ["audio"] = Str }
                        : new Dictionary<string, object?> { [Open] = true, ["title"] = Str, ["audio"] = Str },
                },
            },
        };
        typeof(ValidateFeature).GetField("_spec", BindingFlags.NonPublic | BindingFlags.Instance)!.SetValue(f, spec);
        var ctx = h.Utility.MakeContext(new Dictionary<string, object?> { ["opname"] = "create" }, h.Rootctx);
        ctx.Op = new Operation(new Dictionary<string, object?> { ["entity"] = "doc", ["name"] = "create" });
        ctx.Reqdata = new Dictionary<string, object?> { ["title"] = title ?? "t" };
        if (!strict)
        {
            ctx.Reqdata["password"] = "hunter22";
        }
        ctx.Sources = lifted ? new Dictionary<string, object?> { ["audio"] = audio } : new Dictionary<string, object?>();
        f.PreSpec(ctx);
        return (ctx.Out.GetValueOrDefault("spec") as ProjectNameError, invalid);
    }

    [Fact]
    public void ValidateHoldsAnActionToWhatItsOwnRouteTakes()
    {
        if (Fh.SkipWithout("validate")) return;
        static Dictionary<string, object?> Map(params (string Key, object? Value)[] of) =>
            of.ToDictionary(e => e.Key, e => e.Value);
        var f = new ValidateFeature();
        var h = Fh.Make(null, (f, null));
        typeof(ValidateFeature).GetField("_spec", BindingFlags.NonPublic | BindingFlags.Instance)!.SetValue(f,
            Map(("doc", Map(
                ("op", Map(("create", Map((Open, true), ("title", Str))))),
                ("action", Map(("create", Map(("publish", Map(("title", "`$ANY`"), ("shelf", Str)))))))))));
        foreach (var (action, given, lacks) in new[] { ("publish", "shelf", ""), ("publish", "title", "field shelf"),
            ("", "shelf", "field title"), ("copy", "title", "") })
        {
            var ctx = h.Utility.MakeContext(new Dictionary<string, object?> { ["opname"] = "create" }, h.Rootctx);
            ctx.Op = new Operation(Map(("entity", "doc"), ("name", "create")));
            ctx.Point = "" == action ? Map() : Map(("select", Map(("$action", action))));
            ctx.Reqdata = Map((given, "a"));
            f.PreSpec(ctx);
            var said = (ctx.Out.GetValueOrDefault("spec") as ProjectNameError)?.Message ?? "";
            Assert.Equal("" == lacks, "" == said);
            Assert.Contains(lacks, said);
        }
    }

    [Fact]
    public void ValidateChecksABinaryFieldAsFileContent()
    {
        if (Fh.SkipWithout("validate")) return;
        Assert.Null(Validate(BinarySource.Bytes("x")).Err);
        Assert.Null(Validate(BinarySource.Bytes("x"), strict: true).Err);
        Assert.Null(Validate(new List<object?> { BinarySource.Bytes("x"), new byte[] { 1 }, "text" }).Err);
        var (wrong, _) = Validate(7L);
        Assert.Equal("validate_failed", wrong?.Code);
        Assert.Contains("audio to be file content", wrong!.Message);
        var (missing, _) = Validate(null, lifted: false);
        Assert.Contains("audio", missing?.Message ?? "");
        var (_, invalid) = Validate(BinarySource.Bytes("SECRET-CONTENT-x1y2"), strict: true);
        Assert.DoesNotContain(invalid, r => StructUtils.Jsonify(r, 0).Contains("SECRET-CONTENT"));

        foreach (var mode in new[] { "throw", "report" })
        {
            foreach (var title in new object[] { "t", 5L })
            {
                var (err, reports) = Validate(7L, mode: mode, title: title);
                Assert.Equal("report" == mode, err == null);
                var report = Assert.Single(reports);
                var errs = Assert.IsType<List<string>>(report["errs"]);
                Assert.Equal(title is string ? 1 : 2, errs.Count);
                Assert.Contains("audio to be file content", errs[0]);
                Assert.Equal("[redacted]", ((Dictionary<string, object?>)report["data"]!)["password"]);
            }
        }
    }
}
