// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.

using System.Collections.Concurrent;
using System.Reflection;
using System.Text;

using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test;

public class ConcurrencyTest
{
    private const int Rounds = 200;
    private const int Width = 8;
    private const int Ops = 32;

    private static Dictionary<string, object?> Answer(string url, Dictionary<string, object?> fetchdef)
    {
        return new Dictionary<string, object?>
        {
            ["status"] = 200,
            ["statusText"] = "OK",
            ["headers"] = new Dictionary<string, object?>(),
            ["json"] = (Func<object?>)(() => new Dictionary<string, object?> { ["ok"] = true }),
        };
    }

    // A project may start these for every client: a cache would answer some of
    // these requests, and a rate limit would hold them.
    private static Dictionary<string, object?> Bare() => new()
    {
        ["cache"] = new Dictionary<string, object?> { ["active"] = false },
        ["ratelimit"] = new Dictionary<string, object?> { ["active"] = false },
    };

    // A live client whose transport answers at once.
    private static ProjectNameSDK LiveClient()
    {
        return new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["base"] = "http://concurrency.test/api",
            ["allow"] = new Dictionary<string, object?> { ["op"] = new List<object?> { "direct" } },
            ["feature"] = Bare(),
            ["system"] = new Dictionary<string, object?>
            {
                ["fetch"] = (Func<string, Dictionary<string, object?>,
                    Dictionary<string, object?>>)Answer,
            },
        }));
    }

    // Runs body on width threads released together, and returns what they threw.
    private static List<Exception> AtOnce(Action<int> body, int width = Width)
    {
        var start = new Barrier(width);
        var thrown = new ConcurrentQueue<Exception>();
        var threads = new List<Thread>();
        for (var i = 0; i < width; i++)
        {
            var n = i;
            var thread = new Thread(() =>
            {
                try
                {
                    start.SignalAndWait();
                    body(n);
                }
                catch (Exception e)
                {
                    thrown.Enqueue(e);
                }
            });
            thread.Start();
            threads.Add(thread);
        }
        threads.ForEach(t => t.Join());
        return thrown.ToList();
    }

    [Fact]
    public void ConcurrentFirstRequestsSucceed()
    {
        for (var round = 0; round < Rounds; round++)
        {
            // A fresh client each round, so every request in it is a first request.
            var client = LiveClient();
            var results = new Dictionary<string, object?>?[Width];
            var thrown = AtOnce(n =>
                results[n] = client.Direct(new Dictionary<string, object?> { ["path"] = "p" + n }));

            Assert.True(0 == thrown.Count, "round " + round + " threw:\n" + string.Join("\n", thrown));
            for (var n = 0; n < Width; n++)
            {
                var res = results[n];
                Assert.True(Equals(true, res?["ok"]), "round " + round + ", request " + n +
                    " failed: " + (res?.GetValueOrDefault("err") ?? "no result"));
            }
        }
    }

    [Fact]
    public void ConcurrentResolutionsShareOneCachedOperation()
    {
        for (var round = 0; round < Rounds; round++)
        {
            var client = LiveClient();
            var utility = client.GetUtility();
            var root = client.GetRootCtx();
            var ops = new Operation?[Width, Ops];
            var thrown = AtOnce(n =>
            {
                for (var k = 0; k < Ops; k++)
                {
                    ops[n, k] = utility.MakeContext(
                        new Dictionary<string, object?> { ["opname"] = "op" + k }, root).Op;
                }
            });

            Assert.True(0 == thrown.Count, "round " + round + " threw:\n" + string.Join("\n", thrown));
            for (var k = 0; k < Ops; k++)
            {
                var cached = utility.MakeContext(
                    new Dictionary<string, object?> { ["opname"] = "op" + k }, root).Op;
                for (var n = 0; n < Width; n++)
                {
                    Assert.True(ReferenceEquals(cached, ops[n, k]),
                        "round " + round + ": op" + k + " resolved to more than one Operation");
                }
            }
        }
    }

    private static string AddedSecret(int round, int n, int k)
    {
        return "ADDED-SECRET-" + round + "-" + n + "-" + k;
    }

    // Registers thread n's secrets, then counts the thread out of registering.
    private static void RegisterSecrets(Utility utility, Context root, int round, int n,
        CountdownEvent registering)
    {
        try
        {
            for (var k = 0; k < Ops; k++)
            {
                utility.CleanAdd(root, AddedSecret(round, n, k));
            }
        }
        finally
        {
            registering.Signal();
        }
    }

    private static void AssertEverySecretMasked(Utility utility, Context root, int round)
    {
        for (var n = 0; n < Width / 2; n++)
        {
            for (var k = 0; k < Ops; k++)
            {
                var added = AddedSecret(round, n, k);
                Assert.True("[redacted]" == utility.Clean(root, added) as string,
                    "round " + round + ": " + added + " was registered but not masked");
            }
        }
    }

    // Secrets registered on some threads while others clean: every clean
    // masks what was registered before it, the longer secret whole, and no
    // registration is lost.
    [Fact]
    public void ConcurrentRegistrationKeepsEverySecretMasked()
    {
        for (var round = 0; round < Rounds / 4; round++)
        {
            var client = LiveClient();
            var utility = client.GetUtility();
            var root = client.GetRootCtx();
            var inner = "INNER-SECRET-" + round;
            utility.CleanAdd(root, inner);
            utility.CleanAdd(root, "OUTER-" + inner + "-TAIL");
            var text = "a " + inner + " b OUTER-" + inner + "-TAIL c";
            Assert.Equal("a [redacted] b [redacted] c", utility.Clean(root, text));

            var registering = new CountdownEvent(Width / 2);
            var wrong = new ConcurrentQueue<string>();
            var thrown = AtOnce(n =>
            {
                if (n < Width / 2)
                {
                    RegisterSecrets(utility, root, round, n, registering);
                    return;
                }
                while (!registering.IsSet)
                {
                    var got = utility.Clean(root, text) as string;
                    if ("a [redacted] b [redacted] c" != got)
                    {
                        wrong.Enqueue(got ?? "null");
                    }
                }
            });

            Assert.True(0 == thrown.Count, "round " + round + " threw:\n" + string.Join("\n", thrown));
            Assert.True(wrong.IsEmpty, "round " + round + " cleaned to: " + string.Join(" | ", wrong));
            AssertEverySecretMasked(utility, root, round);
        }
    }

    // Requests on one client while secrets register on it: each request
    // copies the client's options, the registry among them.
    [Fact]
    public void ConcurrentRequestsSurviveRegistration()
    {
        for (var round = 0; round < Rounds / 4; round++)
        {
            var client = LiveClient();
            var utility = client.GetUtility();
            var root = client.GetRootCtx();
            var registering = new CountdownEvent(Width / 2);
            var failed = new ConcurrentQueue<string>();
            var thrown = AtOnce(n =>
            {
                if (n < Width / 2)
                {
                    RegisterSecrets(utility, root, round, n, registering);
                    return;
                }
                while (!registering.IsSet)
                {
                    var res = client.Direct(new Dictionary<string, object?> { ["path"] = "p" + n });
                    if (!Equals(true, res.GetValueOrDefault("ok")))
                    {
                        failed.Enqueue(Convert.ToString(res.GetValueOrDefault("err"), System.Globalization.CultureInfo.InvariantCulture) ?? "no error");
                        return;
                    }
                }
            });

            Assert.True(0 == thrown.Count, "round " + round + " threw:\n" + string.Join("\n", thrown));
            Assert.True(failed.IsEmpty, "round " + round + ", a request failed: " + string.Join(" | ", failed));
            AssertEverySecretMasked(utility, root, round);
        }
    }

    // A feature's options, how the transport answers it, and the field of its
    // record that counts each request.
    private static (Dictionary<string, object?> Options, string Answer, string Count) FeatureRun(
        string name) => name switch
    {
        "audit" => (new(), "", "Records"),
        "clienttrack" => (new(), "", "Requests"),
        "cost" => (new(), "", "Total.Calls"),
        "idempotency" => (new() { ["methods"] = new List<object?> { "GET", "POST" } }, "", "Issued"),
        "metrics" => (new(), "", "Total.Count"),
        "netsim" => (new(), "", "Calls"),
        "proxy" => (new() { ["url"] = "http://proxy.concurrency.test:3128" }, "", "Routed"),
        "ratelimit" => (new() { ["rate"] = 1000000 }, "", ""),
        "rbac" => (new()
        {
            ["rules"] = new Dictionary<string, object?> { ["*"] = "read" },
            ["permissions"] = new List<object?> { "read" },
        }, "", "Allowed"),
        "retry" => (new()
        {
            ["count"] = 1,
            ["delay"] = new Dictionary<string, object?> { ["min"] = 0, ["max"] = 0 },
        }, "fail", "Attempts"),
        "streaming" => (new(), "", "Opened"),
        "telemetry" => (new(), "", "Spans"),
        "timeout" => (new() { ["ms"] = 1 }, "slow", "Count"),
        _ => (new(), "", ""),
    };

    // Answers each request with a list of one record, or as answer says.
    private static Func<string, Dictionary<string, object?>, Dictionary<string, object?>> ListAnswer(
        string answer)
    {
        return (url, fetchdef) =>
        {
            if ("slow" == answer)
            {
                Thread.Sleep(50);
            }
            var fail = "fail" == answer;
            return new Dictionary<string, object?>
            {
                ["status"] = fail ? 503 : 200,
                ["statusText"] = fail ? "Service Unavailable" : "OK",
                ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
                ["json"] = (Func<object?>)(() => new List<object?>
                {
                    new Dictionary<string, object?> { ["id"] = "c1" },
                }),
            };
        };
    }

    // A live client with the named feature active, or with none where name is "".
    private static ProjectNameSDK FeatureClient(string name,
        Dictionary<string, object?> options, string answer)
    {
        var features = Bare();
        var opts = new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["base"] = "http://concurrency.test/api",
            ["system"] = new Dictionary<string, object?> { ["fetch"] = ListAnswer(answer) },
            ["feature"] = features,
        };
        if ("" != name)
        {
            options["active"] = true;
            features[name] = options;
        }
        return new ProjectNameSDK(TestRunner.AtPath(opts));
    }

    // Lists the entity the client's accessor makes.
    private static void ListWith(ProjectNameSDK client, MethodInfo accessor)
    {
        var entity = (ProjectNameEntityBase)accessor.Invoke(client, new object?[] { null })!;
        entity.List(null);
    }

    // The first of the client's entity accessors whose list succeeds, or null
    // where none does.
    private static MethodInfo? Lister(ProjectNameSDK client)
    {
        var accessors = typeof(ProjectNameSDK).GetMethods(BindingFlags.Public | BindingFlags.Instance)
            .Where(m => typeof(ProjectNameEntityBase) == m.ReturnType && 1 == m.GetParameters().Length)
            .OrderBy(m => m.Name, StringComparer.Ordinal);
        foreach (var accessor in accessors)
        {
            try
            {
                ListWith(client, accessor);
                return accessor;
            }
            catch (Exception)
            {
            }
        }
        return null;
    }

    // The field of the client's feature that path names: an int, or the
    // length of a list.
    private static int Counted(ProjectNameSDK client, string name, string path)
    {
        object? v = client.Features.FirstOrDefault(f => name == f.GetName());
        foreach (var field in path.Split('.'))
        {
            v = v?.GetType().GetField(field)?.GetValue(v);
        }
        return v is System.Collections.ICollection list ? list.Count : null == v ? -1 : Convert.ToInt32(v);
    }

    // Requests at once on one client with each of the SDK's features active:
    // what a feature keeps for the client is shared by every request, and
    // counts each request once.
    [Fact]
    public void ConcurrentFeatures()
    {
        var lister = Lister(FeatureClient("", new(), ""));
        if (null == lister)
        {
            Console.WriteLine("features: skipped, no entity of this SDK lists");
            return;
        }

        var configured = SdkConfig.SharedConfig().GetValueOrDefault("feature")
            as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        // The test feature answers in place of the transport.
        var names = configured.Keys.Where(n => "test" != n)
            .OrderBy(n => n, StringComparer.Ordinal).ToList();

        var ran = 0;
        var failures = new List<string>();
        foreach (var name in names)
        {
            var (options, answer, count) = FeatureRun(name);
            ProjectNameSDK client;
            try
            {
                client = FeatureClient(name, options, answer);
            }
            catch (Exception e)
            {
                failures.Add(name + ": the client refuses it: " + e.Message);
                continue;
            }
            // A feature can refuse a request by its shape, as validate refuses a
            // list missing a required parameter: list an entity it accepts. The
            // limit of a slow run is left out, as a busy machine passes it.
            var probed = "slow" == answer ? new Dictionary<string, object?>()
                : new Dictionary<string, object?>(options);
            var accepted = Lister(FeatureClient(name, probed, ""));
            if (null == accepted)
            {
                Console.WriteLine("features: no entity lists with " + name + " active");
                continue;
            }
            var failed = new Exception?[Rounds / 10 * Width];
            for (var round = 0; round < Rounds / 10; round++)
            {
                var at = round * Width;
                AtOnce(n =>
                {
                    try
                    {
                        ListWith(client, accepted);
                    }
                    catch (Exception e)
                    {
                        failed[at + n] = e;
                    }
                });
            }
            var problem = failed.Select((e, i) => "" == answer
                ? (null == e ? null : "request " + i + " failed: " + e.Message)
                : (null != e ? null : "request " + i + " succeeded against a " + answer + " transport"))
                .FirstOrDefault(p => null != p);
            if (null == problem && "" != count && failed.Length != Counted(client, name, count))
            {
                problem = count + " is " + Counted(client, name, count) + " after " +
                    failed.Length + " requests";
            }
            if (null != problem)
            {
                failures.Add(name + ": " + problem);
                continue;
            }
            ran++;
        }
        Console.WriteLine("features: ran " + ran + " of " + names.Count);
        Assert.True(0 == failures.Count, string.Join("\n", failures));
    }

    private const int AbandonedRounds = 10;

    // Sits between timeout and cost, and holds an attempt until the test lets
    // it go: before it is sent where early, else, by the transport, once it is.
    // The attempt then writes on its call, as a wrapper does.
    private sealed class HeldFeature : BaseFeature
    {
        private const string Mark = "x-held";

        public readonly bool Early;
        public readonly ManualResetEventSlim Sent = new();
        public readonly ManualResetEventSlim Released = new();
        private readonly ManualResetEventSlim _ended = new();
        // What the call does first, and what the attempt does last.
        public Action<Context> Start = _ => { };
        public Action<Context> Late = _ => { };
        public Context? Call;

        public HeldFeature(bool early)
        {
            Name = "held";
            Early = early;
        }

        public override void Init(Context ctx, Dictionary<string, object?> options)
        {
            var inner = ctx.Utility!.Fetcher;
            ctx.Utility.Fetcher = (own, url, fetchdef) =>
            {
                if (Early)
                {
                    Released.Wait();
                }
                try
                {
                    return inner(own, url, fetchdef);
                }
                finally
                {
                    foreach (var written in Written(own, fetchdef["headers"]))
                    {
                        written![Mark] = "1";
                    }
                    Late(own);
                    _ended.Set();
                }
            };
        }

        public override void PrePoint(Context ctx) => Start(ctx);

        // The caller comes here with its own call once it has an answer or has
        // given up, and goes on once the attempt is sent, unless that is held.
        public override void PreResponse(Context ctx)
        {
            Call = ctx;
            if (!Early)
            {
                Sent.Wait();
            }
        }

        private static Dictionary<string, object?>?[] Written(Context ctx, object? headers) =>
            new[] { ctx.Out, ctx.Ctrl.Explain, headers as Dictionary<string, object?> };

        // How much of what the attempt wrote the caller's call holds.
        public int Marks() => Written(Call!, Call!.Spec!.Headers).Count(live => live!.ContainsKey(Mark));

        // Lets an attempt the deadline gave up on finish.
        public void Land()
        {
            Released.Set();
            _ended.Wait();
            Assert.Equal("timeout", (Call!.Ctrl.Err as ProjectNameError)?.Code);
        }
    }

    // The first of these options that this SDK does not take, or null.
    private static string? Lacking(IEnumerable<string> options) =>
        options.FirstOrDefault(id => SdkOption.OPTION[id] is null or { Retired: not null });

    // An entity accessor that lists, on an SDK that takes a feature of the
    // test's own and these options; null, saying why, where there is none.
    private static MethodInfo? HeldLister(string name, params string[] options)
    {
        var lacking = Lacking(options.Prepend("extend"));
        var lister = Lister(FeatureClient("", new(), ""));
        if (null != lacking || null == lister)
        {
            Console.WriteLine(name + ": skipped, " + (null == lacking
                ? "no entity of this SDK lists"
                : "this SDK takes no " + lacking + " option"));
            return null;
        }
        return lister;
    }

    // Lists once on a new client whose attempt held holds, and returns the client.
    // A project may start retry, which would send another.
    private static ProjectNameSDK HeldList(HeldFeature held, MethodInfo accessor, int ms,
        Dictionary<string, object?>? cost = null)
    {
        var features = new List<object?>
        {
            new Dictionary<string, object?> { ["name"] = "held", ["active"] = true },
            new Dictionary<string, object?> { ["name"] = "timeout", ["active"] = true, ["ms"] = ms },
            new Dictionary<string, object?> { ["name"] = "retry", ["active"] = false },
        };
        if (null != cost)
        {
            features.Insert(0, cost);
        }
        var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["base"] = "http://concurrency.test/api",
            ["system"] = new Dictionary<string, object?>
            {
                ["fetch"] = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)(
                    (url, fetchdef) =>
                    {
                        held.Sent.Set();
                        held.Released.Wait();
                        return ListAnswer("")(url, fetchdef);
                    }),
            },
            ["feature"] = features,
            ["extend"] = new List<object?> { held },
        }));
        ((ProjectNameEntityBase)accessor.Invoke(client, new object?[] { null })!).List(null,
            new Dictionary<string, object?>
            {
                ["explain"] = new Dictionary<string, object?>(),
                ["throw"] = false,
            });
        return client;
    }

    // An attempt the deadline gave up on runs on, on a task of its own, and
    // nothing it writes then reaches the caller. What an attempt taken in time
    // wrote does.
    [Fact]
    public void ConcurrentAbandonedAttemptLeavesItsCallAlone()
    {
        var accessor = HeldLister("timeout", "feature.timeout.ms");
        if (null == accessor)
        {
            return;
        }
        var seen = 0;
        for (var round = 0; round < AbandonedRounds; round++)
        {
            var held = new HeldFeature(1 == round % 2);
            HeldList(held, accessor, 5);
            held.Land();
            seen += held.Marks();
        }
        Console.WriteLine("timeout: " + AbandonedRounds + " abandoned attempt(s), " + seen +
            " write(s) seen by the caller");
        Assert.Equal(0, seen);

        var intime = new HeldFeature(false);
        intime.Released.Set();
        HeldList(intime, accessor, 60000);
        Assert.Equal(3, intime.Marks());
    }

    // Has a call's entity hand out a link to a file as its url, as a model says it.
    private static void Linked(Context ctx)
    {
        var name = ctx.Entity!.GetName();
        var entities = new Dictionary<string, object?>((Dictionary<string, object?>)ctx.Config!["entity"]!);
        entities[name] = new Dictionary<string, object?>((Dictionary<string, object?>)entities[name]!)
        {
            ["links"] = new List<object?> { "url" },
        };
        ctx.Config = new Dictionary<string, object?>(ctx.Config) { ["entity"] = entities };
    }

    // An attempt the deadline gave up on masks the links its call held when it
    // started, whatever the caller does with its entity since. What the attempt
    // is told for itself stays with it.
    [Fact]
    public void ConcurrentAbandonedAttemptKeepsItsSecretsToItself()
    {
        var accessor = HeldLister("secrets of an attempt", "feature.timeout.ms");
        if (null == accessor)
        {
            return;
        }
        for (var round = 0; round < AbandonedRounds; round++)
        {
            var link = "https://files.example.test/e1?sig=" + AddedSecret(round, 0, 0);
            var known = AddedSecret(round, 1, 0);
            var told = AddedSecret(round, 2, 0);
            object? shown = null;
            var held = new HeldFeature(1 == round % 2)
            {
                Start = ctx =>
                {
                    Linked(ctx);
                    ctx.Entity!.Data(new Dictionary<string, object?> { ["url"] = link });
                    ctx.Utility!.CleanAddCall(ctx, known);
                },
                Late = ctx =>
                {
                    ctx.Utility!.CleanAddCall(ctx, told);
                    shown = ctx.Utility.Clean(ctx, link + " " + known + " " + told);
                },
            };
            HeldList(held, accessor, 5);
            var call = held.Call!;
            call.Entity!.Data(new Dictionary<string, object?> { ["id"] = "e2" });
            held.Land();
            Assert.Equal("[redacted] [redacted] [redacted]", shown);
            Assert.False(call.Utility!.CleanSecret(call, "x-note", told), "the caller masks what the attempt was told");
        }
    }

    // A file transfer given up at its limit can still be sent on, to a link
    // that its call, ended by then, is not told.
    [Fact]
    public void ConcurrentAbandonedTransferKeepsItsSecretsToItself()
    {
        if (Lacking(new[] { "feature.binary.connect", "system.fetch" }) is { } lacking)
        {
            Console.WriteLine("transfer: skipped, this SDK takes no " + lacking + " option");
            return;
        }
        for (var round = 0; round < AbandonedRounds; round++)
        {
            var link = "https://files.example.test/e1?sig=" + AddedSecret(round, 0, 0);
            var released = new ManualResetEventSlim();
            var followed = new ManualResetEventSlim();
            Dictionary<string, object?> Fetch(string url, Dictionary<string, object?> fetchdef)
            {
                if (link == url)
                {
                    followed.Set();
                    return Answer(url, fetchdef);
                }
                released.Wait();
                return new()
                {
                    ["status"] = 302,
                    ["headers"] = new Dictionary<string, object?> { ["location"] = link },
                };
            }
            var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["auth"] = new Dictionary<string, object?> { ["active"] = false },
                ["base"] = "https://api.example.test",
                // A project may start retry, which would send another.
                ["feature"] = new Dictionary<string, object?>
                {
                    ["binary"] = new Dictionary<string, object?> { ["connect"] = 5 },
                    ["retry"] = new Dictionary<string, object?> { ["active"] = false },
                },
                ["system"] = new Dictionary<string, object?>
                {
                    ["fetch"] = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)Fetch,
                },
            }));
            var utility = client.GetUtility();
            var call = utility.MakeContext(new Dictionary<string, object?> { ["opname"] = "load" },
                client.GetRootCtx());
            var err = Assert.Throws<ProjectNameError>(() => utility.Fetcher(call, "https://api.example.test/e1",
                new Dictionary<string, object?>
                {
                    ["method"] = "GET",
                    ["headers"] = new Dictionary<string, object?>(),
                    ["transfer"] = new Dictionary<string, object?> { ["slot"] = "file", ["direction"] = "read" },
                }));
            Assert.Equal("timeout", err.Code);
            released.Set();
            Assert.True(followed.Wait(10000), "the transfer was not sent on");
            Assert.False(utility.CleanSecret(call, "x-note", link), "the caller masks the link it was sent on to");
        }
    }

    // More requests than the pool has threads.
    private const int Crowd = 64;

    // A client whose feature takes these options, over this transport.
    private static ProjectNameSDK CrowdClient(string feature, Dictionary<string, object?> options,
        Action transport)
    {
        var features = Bare();
        features["retry"] = new Dictionary<string, object?> { ["active"] = false };
        features[feature] = options;
        return new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["base"] = "http://concurrency.test/api",
            ["feature"] = features,
            ["system"] = new Dictionary<string, object?>
            {
                ["fetch"] = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)(
                    (url, fetchdef) =>
                    {
                        transport();
                        return ListAnswer("")(url, fetchdef);
                    }),
            },
        }));
    }

    // Requests whose transport answers none: each ends at its own deadline,
    // however many threads their attempts hold.
    [Fact]
    public void ConcurrentDeadlinesHold()
    {
        var accessor = HeldLister("limits", "feature.timeout.ms");
        if (null == accessor)
        {
            return;
        }
        var released = new ManualResetEventSlim();
        var client = CrowdClient("timeout", new() { ["active"] = true, ["ms"] = 50 }, () => released.Wait());
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var ended = 0;
        AtOnce(_ =>
        {
            var err = Assert.Throws<ProjectNameError>(() => ListWith(client, accessor));
            if ("timeout" == err.Code && clock.Elapsed < TimeSpan.FromSeconds(10))
            {
                Interlocked.Increment(ref ended);
            }
        }, Crowd);
        released.Set();
        Console.WriteLine("limits: " + ended + " of " + Crowd + " calls ended at their deadline");
        Assert.Equal(Crowd, ended);
    }

    // Requests answered once all of them are sent: none reaches its limit
    // while it waits for a thread.
    private static void SentAtOnce(string name, string feature, Dictionary<string, object?> options,
        Action<ProjectNameSDK> send)
    {
        var sent = new CountdownEvent(Crowd);
        var client = CrowdClient(feature, options, () =>
        {
            sent.Signal();
            sent.Wait(20000);
        });
        var thrown = AtOnce(_ => send(client), Crowd);
        Console.WriteLine(name + ": " + (Crowd - thrown.Count) + " of " + Crowd + " sent at once");
        Assert.True(0 == thrown.Count, thrown.Count + " failed: " + thrown.FirstOrDefault()?.Message);
    }

    [Fact]
    public void ConcurrentAttemptsAreSentAtOnce()
    {
        var accessor = HeldLister("attempts", "feature.timeout.ms");
        if (null == accessor)
        {
            return;
        }
        SentAtOnce("attempts", "timeout", new() { ["active"] = true, ["ms"] = 5000 },
            client => ListWith(client, accessor));
    }

    [Fact]
    public void ConcurrentTransfersAreSentAtOnce()
    {
        if (Lacking(new[] { "feature.binary.connect", "system.fetch" }) is { } lacking)
        {
            Console.WriteLine("transfers: skipped, this SDK takes no " + lacking + " option");
            return;
        }
        SentAtOnce("transfers", "binary", new() { ["connect"] = 5000 }, client =>
        {
            var utility = client.GetUtility();
            utility.Fetcher(utility.MakeContext(new Dictionary<string, object?> { ["opname"] = "load" },
                client.GetRootCtx()), "http://concurrency.test/api/e1", new Dictionary<string, object?>
            {
                ["method"] = "GET",
                ["headers"] = new Dictionary<string, object?>(),
                ["transfer"] = new Dictionary<string, object?> { ["slot"] = "file", ["direction"] = "read" },
            });
        });
    }

    // The attempts the client's cost feature charged, at a price of 1 each:
    // those filed under an operation, and those under _.direct.
    private static (int Own, int Direct) ChargedAttempts(ProjectNameSDK client)
    {
        var cost = client.Features.First(f => "cost" == f.GetName());
        var ops = (System.Collections.IDictionary)cost.GetType().GetField("Ops")!.GetValue(cost)!;
        var charged = (Own: 0, Direct: 0);
        foreach (System.Collections.DictionaryEntry op in ops)
        {
            var amount = Convert.ToInt32(op.Value!.GetType().GetField("Amount")!.GetValue(op.Value));
            charged = "_.direct" == (string)op.Key
                ? (charged.Own, charged.Direct + amount)
                : (charged.Own + amount, charged.Direct);
        }
        return charged;
    }

    // cost files an attempt the deadline gave up on once, under the operation
    // that sent it, whether it was sent before the deadline or after.
    [Fact]
    public void ConcurrentAbandonedAttemptIsChargedToItsOperation()
    {
        var accessor = HeldLister("cost", "feature.timeout.ms", "feature.cost.unit");
        if (null == accessor)
        {
            return;
        }
        var charged = 0;
        var direct = 0;
        for (var round = 0; round < AbandonedRounds; round++)
        {
            var held = new HeldFeature(1 == round % 2);
            var client = HeldList(held, accessor, 5, new Dictionary<string, object?>
            {
                ["name"] = "cost", ["active"] = true, ["unit"] = 1,
            });
            var early = ChargedAttempts(client).Own;
            held.Land();
            // One already sent is charged as the caller gives up on it.
            Assert.Equal(held.Early ? 0 : 1, early);
            Assert.Equal(1, Counted(client, "cost", "Total.Calls"));
            var filed = ChargedAttempts(client);
            charged += filed.Own;
            direct += filed.Direct;
        }
        Console.WriteLine("cost: " + AbandonedRounds + " timed out request(s) charged " + charged +
            " attempt(s) to their operation, " + direct + " to _.direct");
        Assert.Equal((AbandonedRounds, 0), (charged, direct));
    }

    private const string TokenUrl = "http://concurrency.test/auth/token";
    private const string Stale = "CONCURRENCY-STALE";

    // A token endpoint and an API behind one fetch. A refresh takes PauseMs and
    // answers the next token, or a 503 after 300 ms while Failing. The API
    // refuses Stale, the nth such request after n times GapMs.
    private sealed class TokenApi
    {
        // Under HTTP Basic: in whole groups with its colon, whatever secret comes after.
        private static readonly string Encoded = Convert.ToBase64String(Encoding.UTF8.GetBytes(Stale + ":"));

        public int Refreshes;
        public int Refused;
        public volatile bool Failing;
        public int PauseMs = 10;
        public int GapMs;
        public int Expires;
        // Refusals are answered once this many requests have met one.
        public int Together;

        private static Dictionary<string, object?> Reply(int status, Dictionary<string, object?> body) => new()
        {
            ["status"] = status,
            ["statusText"] = "X",
            ["headers"] = new Dictionary<string, object?>(),
            ["json"] = (Func<object?>)(() => body),
        };

        private static bool CarriesStale(string url, Dictionary<string, object?> fetchdef)
        {
            var headers = fetchdef.GetValueOrDefault("headers") as Dictionary<string, object?> ?? new();
            return headers.Values.OfType<string>().Append(url).Any(v => v.Contains(Stale) || v.Contains(Encoded));
        }

        public Dictionary<string, object?> Fetch(string url, Dictionary<string, object?> fetchdef)
        {
            if (TokenUrl == url)
            {
                var token = "CONCURRENCY-ACCESS-" + Interlocked.Increment(ref Refreshes);
                if (Failing)
                {
                    Thread.Sleep(300);
                    return Reply(503, new());
                }
                Thread.Sleep(PauseMs);
                var body = new Dictionary<string, object?> { ["access_token"] = token };
                if (0 < Expires)
                {
                    body["expires_in"] = Expires;
                }
                return Reply(200, body);
            }
            if (CarriesStale(url, fetchdef))
            {
                var before = Interlocked.Increment(ref Refused) - 1;
                SpinWait.SpinUntil(() => Together <= Volatile.Read(ref Refused), 5000);
                Thread.Sleep(before * GapMs);
                return Reply(401, new());
            }
            return Reply(200, new() { ["ok"] = true });
        }
    }

    // Whether these tests cannot run on this SDK, having said why after label.
    private static bool RefreshSkips(string label)
    {
        var config = SdkConfig.SharedConfig();
        var features = config.GetValueOrDefault("feature") as Dictionary<string, object?>;
        var options = TestRunner.AtHome(config.GetValueOrDefault("options") as Dictionary<string, object?>);
        var lacking = true != features?.ContainsKey("secrets") ? "this SDK lacks the secrets feature"
            : true != options?.ContainsKey("auth") ? "this SDK's config declares no auth"
            : null == TestRunner.Keyed(null) ? TestRunner.Unkeyed
            : null;
        if (null != lacking)
        {
            Console.WriteLine(label + ": skipped, " + lacking);
        }
        return null != lacking;
    }

    // A live client whose secrets feature refreshes its token from api, holding
    // token to start with where one is given.
    private static ProjectNameSDK RefreshClient(TokenApi api, string? token = null)
    {
        var features = Bare();
        features["secrets"] = new Dictionary<string, object?>
        {
            ["active"] = true,
            ["cache"] = true,
            ["exchange"] = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["grant"] = "refresh_token",
                ["url"] = TokenUrl,
                ["request"] = "refresh_token",
                ["response"] = "access_token",
                ["statuses"] = new List<object?> { 401 },
                ["retries"] = 1,
            },
        };
        var opts = TestRunner.Credential(token, null, TestRunner.SchemeOf(TestRunner.Keyed(null)));
        opts["base"] = "http://concurrency.test/api";
        opts["allow"] = new Dictionary<string, object?> { ["op"] = new List<object?> { "direct" } };
        opts["refresh"] = "CONCURRENCY-REFRESH";
        opts["feature"] = features;
        opts["system"] = new Dictionary<string, object?>
        {
            ["fetch"] = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)api.Fetch,
        };
        return new ProjectNameSDK(TestRunner.AtPath(TestRunner.Keyed(opts)));
    }

    private static Dictionary<string, object?> RequestTo(ProjectNameSDK client, string path) =>
        client.Direct(new Dictionary<string, object?> { ["path"] = path });

    // Width requests on threads released together, the nth begun after n times gapms.
    private static List<Dictionary<string, object?>> RequestsAtOnce(ProjectNameSDK client, int gapms = 0)
    {
        var results = new Dictionary<string, object?>[Width];
        var thrown = AtOnce(n =>
        {
            Thread.Sleep(n * gapms);
            results[n] = RequestTo(client, "p" + n);
        });
        Assert.True(0 == thrown.Count, "a request threw:\n" + string.Join("\n", thrown));
        return results.ToList();
    }

    private static int Succeeded(List<Dictionary<string, object?>> results) =>
        results.Count(res => Equals(true, res["ok"]));

    // First requests at once on a new client while its token endpoint fails:
    // they share one refresh and its error, and the request after them
    // refreshes again.
    [Fact]
    public void ConcurrentFirstRequestsShareOneFailedRefresh()
    {
        if (RefreshSkips("refresh")) return;

        var api = new TokenApi { Failing = true };
        var client = RefreshClient(api);
        var results = RequestsAtOnce(client);
        var first = api.Refreshes;
        var shared = results.Count(res => (res.GetValueOrDefault("err") as Exception)?.Message
            .Contains("token exchange failed: 503") ?? false);
        api.Failing = false;
        var next = RequestTo(client, "next");

        Console.WriteLine("refresh: " + shared + " of " + Width + " first requests shared " + first +
            " failed refresh(s)");
        Assert.Equal((1, Width), (first, shared));
        Assert.True(Equals(true, next["ok"]), "the next request failed: " + next.GetValueOrDefault("err"));
        Assert.Equal(2, api.Refreshes);
    }

    // Requests at once whose token the API refuses, each refusal answered later
    // than the one before: they share one refresh.
    [Fact]
    public void ConcurrentRefusedRequestsShareOneRefresh()
    {
        if (RefreshSkips("refusal")) return;

        var api = new TokenApi { GapMs = 5, Together = Width };
        var results = RequestsAtOnce(RefreshClient(api, Stale));

        Console.WriteLine("refusal: " + Succeeded(results) + " of " + api.Refused +
            " refused requests shared " + api.Refreshes + " refresh(s)");
        Assert.Equal((Width, Width, 1), (api.Refused, Succeeded(results), api.Refreshes));
    }

    // Requests begun one after another while a token is refreshed, each
    // carrying the token held as it began: refused for that one, it takes the
    // token refreshed since.
    [Fact]
    public void ConcurrentRefusalsAreJudgedByTheTokenCarried()
    {
        if (RefreshSkips("placement")) return;

        var api = new TokenApi { PauseMs = 20, GapMs = 5 };
        var results = RequestsAtOnce(RefreshClient(api, Stale), 5);

        Console.WriteLine("placement: " + Succeeded(results) + " of " + Width +
            " requests made while a token was refreshed shared " + api.Refreshes + " refresh(s)");
        Assert.Equal((Width, 1), (Succeeded(results), api.Refreshes));
    }

    // Requests begun one after another once the token is past its life: they
    // share one renewal.
    [Fact]
    public void ConcurrentRequestsPastATokensLifeShareOneRenewal()
    {
        if (RefreshSkips("renewal")) return;

        var api = new TokenApi { PauseMs = 20, Expires = 1 };
        var client = RefreshClient(api);
        var first = RequestTo(client, "first");
        api.Expires = 0;
        Thread.Sleep(1100);
        var results = RequestsAtOnce(client, 5);
        var renewed = api.Refreshes - 1;

        Console.WriteLine("renewal: " + Succeeded(results) + " of " + Width +
            " requests past their token's life shared " + renewed + " refresh(s)");
        Assert.True(Equals(true, first["ok"]), "the first request failed: " + first.GetValueOrDefault("err"));
        Assert.Equal((Width, 1), (Succeeded(results), renewed));
    }
}
