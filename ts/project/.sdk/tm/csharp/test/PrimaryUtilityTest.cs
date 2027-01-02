// Primary utility test suite - drives every utility on the client utility
// object against the shared corpus in ../SDKREL/.sdk/test/test.json ("primary"
// section) through the VENDORED omni runner (OmniResolver over
// test/vendor/omni), plus direct checks. C# twin of
// tm/go/test/primary_utility_test.go.
//
// Subjects receive omni's native argument list: a ctx entry arrives as
// args[0], a MAP - OmniResolver.OmniCtx builds the typed Context a
// generated utility takes, and OmniResolver.OmniSyncCtx writes the
// observable ctx state back for `match: {ctx: ...}` assertions.

using Xunit;

using Voxgig.Struct;

using ProjectNameSdk;
using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test;

// Helper: test hook feature for the featureHook test.
internal class TestHookFeature : BaseFeature
{
    public Action? HookFn;

    public void TestHook(Context ctx)
    {
        HookFn?.Invoke();
    }
}

// Helper: test init feature for the featureInit test.
internal class TestInitFeature : BaseFeature
{
    public Action? InitFn;

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        InitFn?.Invoke();
    }
}

public class PrimaryUtilityTest
{
    // PENDING sections are the ones deliberately left empty in the shared
    // corpus (.sdk/test/primary/<name>.aontu). Everything else MUST
    // contribute cases.
    private static readonly HashSet<string> Pending = new()
    {
        "fetcher", "makeFetchDef", "makeResult",
        "featureAdd", "featureHook", "featureInit",
    };

    // One client + one corpus runner for the whole suite (the go shape).
    private static ProjectNameSDK? CLIENT;
    private static Utility? UTILITY;
    private static OmniResolver.Run? RUN;
    private static readonly object RunLock = new();

    private static OmniResolver.Run Run()
    {
        lock (RunLock)
        {
            if (RUN == null)
            {
                CLIENT = ProjectNameSDK.TestSDK(null, null);
                UTILITY = CLIENT.GetUtility();
                RUN = OmniResolver.MakeRunner(StructRunner.TestJsonPath(), CLIENT)("primary");
                Assert.True(0 < RUN.Spec.Count,
                    "primary section not found in test.json");
                TranslatedCorpus(RUN.Spec);
            }
            return RUN;
        }
    }

    // What a case that gives no option expects: this SDK's own defaults, which
    // its project may set.
    private static Dictionary<string, object?> OwnDefaults(Dictionary<string, object?> outm, object? spec)
    {
        var own = new Dictionary<string, object?>();
        foreach (var (key, value) in outm)
        {
            var given = (spec as Dictionary<string, object?>)?.GetValueOrDefault(key);
            own[key] = value is Dictionary<string, object?> node ? OwnDefaults(node, given) : given;
        }
        return own;
    }

    // The options a case gives, by id or by an earlier path, where this SDK sets
    // them, with what makeOptions returns; an error naming an option by an
    // earlier name names it by today's.
    private static void TranslatedCorpus(Dictionary<string, object?> spec)
    {
        foreach (var (name, section) in spec.Select(kv => (kv.Key, kv.Value as Dictionary<string, object?>)))
        {
            if (null == section) continue;
            if ((section.GetValueOrDefault("DEF") as Dictionary<string, object?>)?.GetValueOrDefault("setup")
                is Dictionary<string, object?> setup)
            {
                foreach (var key in setup.Keys.ToList())
                {
                    setup[key] = TestRunner.Translated(setup[key] as Dictionary<string, object?>);
                }
            }
            foreach (var group in section.Values.OfType<Dictionary<string, object?>>())
            {
                if (group.GetValueOrDefault("set") is not List<object?> set) continue;
                foreach (var kase in set.OfType<Dictionary<string, object?>>())
                {
                    foreach (var keys in new[] { new[] { "ctx" }, new[] { "in" }, new[] { "in", "config" } })
                    {
                        var holder = keys.Aggregate((object?)kase, (node, key) =>
                            (node as Dictionary<string, object?>)?.GetValueOrDefault(key)) as Dictionary<string, object?>;
                        if (holder?.GetValueOrDefault("options") is Dictionary<string, object?> options)
                        {
                            holder["options"] = TestRunner.Translated(options);
                        }
                    }
                    if ("makeOptions" == name && kase.GetValueOrDefault("match") is Dictionary<string, object?> match
                        && match.GetValueOrDefault("out") is Dictionary<string, object?> outm)
                    {
                        var vin = kase.GetValueOrDefault("in") as Dictionary<string, object?>;
                        var given = new[] { vin, vin?.GetValueOrDefault("config") as Dictionary<string, object?> }
                            .Any(holder => holder?.GetValueOrDefault("options") is Dictionary<string, object?> { Count: > 0 });
                        var expected = TestRunner.Translated(outm)!;
                        match["out"] = given ? expected : OwnDefaults(expected, SdkSchema.Optspec);
                    }
                    if (kase.GetValueOrDefault("err") is string err)
                    {
                        kase["err"] = TestRunner.RenamedText(err);
                    }
                }
            }
        }
    }

    private static ProjectNameSDK GetClient()
    {
        Run();
        return CLIENT!;
    }

    private static Utility GetUtil()
    {
        Run();
        return UTILITY!;
    }

    // Run one corpus section, failing loudly when it would run ZERO cases.
    // A renamed section, a fixture that failed to compile, or an empty set
    // used to report PASS while running zero assertions - the whole point
    // of a shared oracle lost without a single red test. (The guard lives
    // here rather than in the runner, which is vendored verbatim; the
    // shared corpus is a v0 spec, and v0 tolerates an empty set.)
    private static void runsection(string name, OmniResolver.Subject subject, object? scheme = null)
    {
        var run = Run();
        var section = run.Spec.TryGetValue(name, out var s)
            ? s as Dictionary<string, object?> : null;
        Assert.True(null != section, "test corpus section \"" + name +
            "\" missing - check the name against .sdk/test/primary/");
        var basic = section!.TryGetValue("basic", out var b)
            ? b as Dictionary<string, object?> : null;
        var set = basic != null && basic.TryGetValue("set", out var sv)
            ? sv as List<object?> : null;
        Assert.True(null != set, "test corpus section \"" + name +
            "\" has no basic.set list - zero cases would run");
        if (0 == set!.Count && !Pending.Contains(name))
        {
            Assert.Fail("test corpus section \"" + name + "\" is EMPTY - " +
                "zero cases would run; add cases, or mark the fixture " +
                "PENDING in .sdk/test/primary/");
        }
        if (name == "prepareAuth")
        {
            var cred = AuthCredential.Discover(scheme);
            Assert.True(null != cred, "prepareAuth placed no credential in headers or query");
            basic = (Dictionary<string, object?>)AuthCredential.Retarget(basic, cred!)!;
        }
        run.RunSet(basic, subject);
    }

    // Run one named set of a section. A set a project's corpus has not pulled
    // yet is skipped.
    private static void runset(string name, string kind, OmniResolver.Subject subject)
    {
        var run = Run();
        var held = (run.Spec.GetValueOrDefault(name) as Dictionary<string, object?>)?.GetValueOrDefault(kind)
            as Dictionary<string, object?>;
        if (null == held)
        {
            Console.WriteLine("SKIP " + name + "." + kind + ": this project's test.json has no such set");
            return;
        }
        Assert.True(held.GetValueOrDefault("set") is List<object?> { Count: > 0 },
            "test corpus section \"" + name + "." + kind + "\" is EMPTY");
        run.RunSet(held, subject);
    }

    // Helper: create basic test context.
    private static Context MakeTestCtx(ProjectNameSDK client, Utility utility,
        Dictionary<string, object?>? overrides)
    {
        var ctxmap = new Dictionary<string, object?>
        {
            ["opname"] = "load",
            ["client"] = client,
            ["utility"] = utility,
        };
        if (overrides != null)
        {
            foreach (var kv in overrides)
            {
                ctxmap[kv.Key] = kv.Value;
            }
        }
        return utility.MakeContext(ctxmap, client.GetRootCtx());
    }

    // Helper: create full test context with point and match.
    private static Context MakeTestFullCtx(ProjectNameSDK client, Utility utility)
    {
        var ctx = MakeTestCtx(client, utility, null);
        ctx.Point = new Dictionary<string, object?>
        {
            ["parts"] = new List<object?> { "items", "{id}" },
            ["args"] = new Dictionary<string, object?>
            {
                ["params"] = new List<object?>
                {
                    new Dictionary<string, object?>
                    {
                        ["name"] = "id",
                        ["reqd"] = true,
                    },
                },
            },
            ["params"] = new List<object?> { "id" },
            ["alias"] = new Dictionary<string, object?>(),
            ["select"] = new Dictionary<string, object?>(),
            ["active"] = true,
            ["transform"] = new Dictionary<string, object?>(),
        };
        ctx.Match = new Dictionary<string, object?> { ["id"] = "item01" };
        ctx.Reqmatch = new Dictionary<string, object?> { ["id"] = "item01" };
        return ctx;
    }

    [Fact]
    public void Exists()
    {
        var utility = GetUtil();
        Assert.NotNull(utility.Clean);
        Assert.NotNull(utility.CleanAddCall);
        Assert.NotNull(utility.Done);
        Assert.NotNull(utility.MakeError);
        Assert.NotNull(utility.FeatureAdd);
        Assert.NotNull(utility.FeatureHook);
        Assert.NotNull(utility.FeatureInit);
        Assert.NotNull(utility.Fetcher);
        Assert.NotNull(utility.MakeFetchDef);
        Assert.NotNull(utility.MakeContext);
        Assert.NotNull(utility.MakeOptions);
        Assert.NotNull(utility.MakeRequest);
        Assert.NotNull(utility.MakeResponse);
        Assert.NotNull(utility.MakeResult);
        Assert.NotNull(utility.MakePoint);
        Assert.NotNull(utility.MakeSpec);
        Assert.NotNull(utility.MakeUrl);
        Assert.NotNull(utility.Param);
        Assert.NotNull(utility.PrepareAuth);
        Assert.NotNull(utility.PrepareBody);
        Assert.NotNull(utility.PrepareHeaders);
        Assert.NotNull(utility.PrepareMethod);
        Assert.NotNull(utility.PrepareParams);
        Assert.NotNull(utility.PreparePath);
        Assert.NotNull(utility.PrepareQuery);
        Assert.NotNull(utility.ResultBasic);
        Assert.NotNull(utility.ResultBody);
        Assert.NotNull(utility.ResultHeaders);
        Assert.NotNull(utility.TransformRequest);
        Assert.NotNull(utility.TransformResponse);
    }

    [Fact]
    public void CleanBasic()
    {
        var ctx = MakeTestCtx(GetClient(), GetUtil(), null);
        var val = new Dictionary<string, object?>
        {
            ["key"] = "secret123",
            ["name"] = "test",
        };
        var cleaned = GetUtil().Clean(ctx, val);
        Assert.NotNull(cleaned);
    }

    [Fact]
    public void CleanCorpus()
    {
        runsection("clean", args =>
        {
            if (2 != args.Length)
            {
                throw new InvalidOperationException(
                    "clean: expected 2 args, got " + args.Length);
            }
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            return GetUtil().Clean(ctx, args[1]);
        });
    }

    // The clean settings a case is written for, whatever this project sets.
    private static readonly Dictionary<string, object?> Cleaning = new()
    {
        ["active"] = true,
        ["hint"] = 0,
        ["keys"] = new List<object?>
        {
            "key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie",
            "credential", "signature",
        },
        ["mask"] = "[redacted]",
        ["min"] = 4,
    };

    // A call that holds what a case says it does: its client's clean settings,
    // the places of its entity's links, the entity's data, and the answer.
    private static Context Holding(Dictionary<string, object?> held)
    {
        var clean = new Dictionary<string, object?>(Cleaning);
        foreach (var (name, value) in held.GetValueOrDefault("clean") as Dictionary<string, object?> ?? new())
        {
            clean[name] = value;
        }
        return OmniResolver.OmniCtx(new Dictionary<string, object?>(held)
        {
            ["cleancfg"] = ProjectNameSDK.TestSDK(null, TestRunner.Translated(new() { ["clean"] = clean }))
                .GetRootCtx().CleanCfg,
            ["config"] = new Dictionary<string, object?>
            {
                ["entity"] = new Dictionary<string, object?>
                {
                    ["file"] = new Dictionary<string, object?> { ["links"] = held.GetValueOrDefault("links") },
                },
            },
            ["entity"] = new PlEntity("file", held.GetValueOrDefault("data")),
        }, GetClient(), GetUtil());
    }

    [Theory]
    [InlineData("text")]
    [InlineData("link")]
    public void CleanSets(string kind)
    {
        runset("clean", kind, args =>
        {
            var held = (Dictionary<string, object?>)args[0]!;
            return GetUtil().Clean(Holding(held), held.GetValueOrDefault("value"));
        });
    }

    // As the SDK writes a link into a URL's query: what encodeURIComponent keeps
    // stands there as it is.
    [Fact]
    public void CleanMasksALinkThatAUrlCarries()
    {
        const string link = "https://files.example.test/talk(1).mp3?sig=q8Zt4LmW2xYb";
        var ctx = Holding(new()
        {
            ["links"] = new List<object?> { "url" },
            ["data"] = new Dictionary<string, object?> { ["url"] = link },
        });
        Assert.Equal("?next=[redacted]", GetUtil().Clean(ctx, "?next=" + StructUtils.EscUrl(link)));
    }

    [Fact]
    public void DoneBasic()
    {
        runsection("done", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            return GetUtil().Done(ctx);
        });
    }

    [Fact]
    public void MakeErrorBasic()
    {
        runsection("makeError", args =>
        {
            var ctxarg = 0 < args.Length ? args[0] : null;
            var ctx = OmniResolver.OmniCtx(ctxarg, GetClient(), GetUtil());

            Exception? err = null;
            if (1 < args.Length && args[1] is Dictionary<string, object?> errMap)
            {
                err = TestRunner.ErrFromMap(errMap);
            }

            return GetUtil().MakeError(ctx, err);
        });
    }

    [Fact]
    public void MakeErrorNoThrow()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Ctrl.Throw = false;
        ctx.Result = new Result(new Dictionary<string, object?>
        {
            ["ok"] = false,
            ["resdata"] = new Dictionary<string, object?> { ["id"] = "safe01" },
        });

        var result = GetUtil().MakeError(ctx, ctx.MakeError("test_code", "test message"));
        var om = result as Dictionary<string, object?>;
        Assert.True(om != null && Equals(om["id"], "safe01"),
            $"expected id=safe01, got {result}");
    }

    [Fact]
    public void FeatureAddBasic()
    {
        var client = GetClient();
        var ctx = MakeTestCtx(client, GetUtil(), null);
        var startLen = client.Features.Count;

        var feature = new BaseFeature();
        GetUtil().FeatureAdd(ctx, feature);

        Assert.Equal(startLen + 1, client.Features.Count);
    }

    [Fact]
    public void FeatureHookBasic()
    {
        var hookClient = ProjectNameSDK.TestSDK(null, null);
        var hookUtility = hookClient.GetUtility();
        var ctx = MakeTestCtx(hookClient, hookUtility, null);

        var called = false;
        var hookFeature = new TestHookFeature { HookFn = () => called = true };
        hookClient.Features = new List<BaseFeature> { hookFeature };

        hookUtility.FeatureHook(ctx, "TestHook");
        Assert.True(called, "expected TestHook to be called");
    }

    [Fact]
    public void FeatureInitBasic()
    {
        var initClient = ProjectNameSDK.TestSDK(null, null);
        var initUtility = initClient.GetUtility();
        var ctx = MakeTestCtx(initClient, initUtility, null);
        // Options of its own, read as given: a context with no table.
        ctx.Optable = null;
        ctx.Options = TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["initfeat"] = new Dictionary<string, object?> { ["active"] = true },
            },
        });

        var initCalled = false;
        var feature = new TestInitFeature
        {
            Name = "initfeat",
            Active = true,
            InitFn = () => initCalled = true,
        };

        initUtility.FeatureInit(ctx, feature);
        Assert.True(initCalled, "expected init to be called");
    }

    [Fact]
    public void FeatureInitInactive()
    {
        var initClient = ProjectNameSDK.TestSDK(null, null);
        var initUtility = initClient.GetUtility();
        var ctx = MakeTestCtx(initClient, initUtility, null);
        // Options of its own, read as given: a context with no table.
        ctx.Optable = null;
        ctx.Options = TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["nofeat"] = new Dictionary<string, object?> { ["active"] = false },
            },
        });

        var initCalled = false;
        var feature = new TestInitFeature
        {
            Name = "nofeat",
            Active = false,
            InitFn = () => initCalled = true,
        };

        initUtility.FeatureInit(ctx, feature);
        Assert.False(initCalled, "expected init NOT to be called for inactive feature");
    }

    [Fact]
    public void FetcherLive()
    {
        var calls = new List<Dictionary<string, object?>>();
        // Concrete base: a live construction must satisfy any server
        // variables a templated base URL declares; a literal base
        // sidesteps the requirement.
        var liveClient = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["base"] = "http://localhost:8080",
            ["system"] = new Dictionary<string, object?>
            {
                ["fetch"] = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)
                    ((url, fetchdef) =>
                    {
                        calls.Add(new Dictionary<string, object?>
                        {
                            ["url"] = url,
                            ["init"] = fetchdef,
                        });
                        return new Dictionary<string, object?>
                        {
                            ["status"] = 200,
                            ["statusText"] = "OK",
                        };
                    }),
            },
        }));
        var liveUtility = liveClient.GetUtility();
        var ctx = liveUtility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "load",
            ["client"] = liveClient,
            ["utility"] = liveUtility,
        }, null);

        var fetchdef = new Dictionary<string, object?>
        {
            ["method"] = "GET",
            ["headers"] = new Dictionary<string, object?>(),
        };
        liveUtility.Fetcher(ctx, "http://example.com/test", fetchdef);
        Assert.Single(calls);
        Assert.Equal("http://example.com/test", calls[0]["url"]);
    }

    [Fact]
    public void FetcherBlockedTestMode()
    {
        // Create a live SDK then set mode to test (not using TestSDK, which
        // installs the test feature). Concrete base: see FetcherLive.
        var blockedClient = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["base"] = "http://localhost:8080",
            ["system"] = new Dictionary<string, object?>
            {
                ["fetch"] = (Func<string, Dictionary<string, object?>, Dictionary<string, object?>>)
                    ((url, fetchdef) => new Dictionary<string, object?>()),
            },
        }));
        blockedClient.Mode = "test";

        var blockedUtility = blockedClient.GetUtility();
        var ctx = blockedUtility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "load",
            ["client"] = blockedClient,
            ["utility"] = blockedUtility,
        }, null);

        var fetchdef = new Dictionary<string, object?>
        {
            ["method"] = "GET",
            ["headers"] = new Dictionary<string, object?>(),
        };
        var err = Assert.ThrowsAny<Exception>(() =>
            blockedUtility.Fetcher(ctx, "http://example.com/test", fetchdef));
        Assert.Contains("blocked", err.Message);
    }

    // A Django route answers its slashless form with a relative Location. The
    // transport follows each hop, and answers a "manual" fetch with the 3xx.
    [Fact]
    public void FetcherRedirect()
    {
        var seen = new System.Collections.Concurrent.ConcurrentQueue<string>();
        var moved = new Dictionary<string, (int Code, string To)>
        {
            ["/redirect/r1"] = (301, "/redirect/r1/"),
            ["/redirect/r1/"] = (308, "done"),
        };
        var listener = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        listener.Start();
        System.Threading.Tasks.Task.Run(() =>
        {
            for (var i = 0; i < 4; i++)
            {
                using var conn = listener.AcceptTcpClient();
                using var stream = conn.GetStream();
                var reader = new System.IO.StreamReader(stream);
                var parts = (reader.ReadLine() ?? "").Split(' ');
                var path = 1 < parts.Length ? parts[1] : "";
                while (!string.IsNullOrEmpty(reader.ReadLine())) { }
                seen.Enqueue(path);
                var body = path == "/redirect/r1/done" ? "{\"id\":\"r1\"}" : "";
                var moves = moved.TryGetValue(path, out var hop);
                var head = "HTTP/1.1 " + (moves ? hop.Code : body == "" ? 404 : 200) + " X\r\n" +
                    (moves ? "Location: " + hop.To + "\r\n" : "") + "Content-Type: application/json\r\n" +
                    "Content-Length: " + body.Length + "\r\nConnection: close\r\n\r\n";
                var bytes = System.Text.Encoding.UTF8.GetBytes(head + body);
                stream.Write(bytes, 0, bytes.Length);
            }
        });
        var bse = "http://127.0.0.1:" + ((System.Net.IPEndPoint)listener.LocalEndpoint).Port;
        try
        {
            // A project may start cache for every client, which would answer the second.
            var off = new Dictionary<string, object?> { ["active"] = false };
            var liveClient = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["base"] = bse, ["auth"] = off, ["feature"] = new Dictionary<string, object?> { ["cache"] = off },
            }));
            var liveUtility = liveClient.GetUtility();
            var ctx = liveUtility.MakeContext(new Dictionary<string, object?>
            {
                ["opname"] = "load",
                ["client"] = liveClient,
                ["utility"] = liveUtility,
            }, null);
            Dictionary<string, object?> Def(string? redirect)
            {
                var def = new Dictionary<string, object?>
                {
                    ["method"] = "GET",
                    ["headers"] = new Dictionary<string, object?>(),
                };
                if (redirect != null) def["redirect"] = redirect;
                return def;
            }

            var res = (Dictionary<string, object?>)liveUtility.Fetcher(ctx, bse + "/redirect/r1", Def(null))!;
            Assert.Equal(200, res["status"]);
            Assert.Equal("{\"id\":\"r1\"}", res["body"]);
            Assert.Equal(new[] { "/redirect/r1", "/redirect/r1/", "/redirect/r1/done" }, seen.ToArray());

            var manual = (Dictionary<string, object?>)liveUtility.Fetcher(ctx, bse + "/redirect/r1", Def("manual"))!;
            Assert.Equal(301, manual["status"]);
        }
        finally
        {
            listener.Stop();
        }
    }

    private const string RedirectSecret = "REDIRECT-SECRET-q7w3e9r1";

    private static readonly string[] RedirectCredentials =
    {
        "authorization", "cookie", "x-api-key", "private-token", "x-acme-auth",
    };

    private sealed record Arrival(string At, string Method, Dictionary<string, string> Headers, string Body);

    // An origin on a loopback port of its own, which keeps what reaches it
    // and answers a moved path with its redirect. That of /open never ends.
    private sealed class RedirectOrigin : IDisposable
    {
        private readonly System.Net.Sockets.TcpListener _listener =
            new(System.Net.IPAddress.Loopback, 0);
        private readonly System.Threading.ManualResetEventSlim _ended = new();
        private readonly string _name;
        private readonly List<Arrival> _arrived;
        private readonly Func<string, string?> _moved;

        public readonly string Base;

        public RedirectOrigin(string name, List<Arrival> arrived, Func<string, string?> moved)
        {
            _name = name;
            _arrived = arrived;
            _moved = moved;
            _listener.Start();
            Base = "http://127.0.0.1:" + ((System.Net.IPEndPoint)_listener.LocalEndpoint).Port;
            System.Threading.Tasks.Task.Run(Serve);
        }

        public void Dispose()
        {
            _listener.Stop();
            _ended.Set();
        }

        private void Serve()
        {
            while (true)
            {
                System.Net.Sockets.TcpClient conn;
                try
                {
                    conn = _listener.AcceptTcpClient();
                }
                catch (Exception)
                {
                    return;
                }
                System.Threading.Tasks.Task.Run(() =>
                {
                    using (conn)
                    {
                        try
                        {
                            Answer(conn.GetStream());
                        }
                        catch (System.IO.IOException)
                        {
                        }
                    }
                });
            }
        }

        private void Answer(System.Net.Sockets.NetworkStream stream)
        {
            var reader = new System.IO.StreamReader(stream);
            var first = (reader.ReadLine() ?? "").Split(' ');
            var path = 1 < first.Length ? first[1] : "";
            var headers = new Dictionary<string, string>();
            for (var line = reader.ReadLine(); "" != line; line = reader.ReadLine())
            {
                if (line == null)
                {
                    return;
                }
                var colon = line.IndexOf(':');
                if (0 < colon)
                {
                    headers[line.Substring(0, colon).ToLowerInvariant()] = line.Substring(colon + 1).Trim();
                }
            }
            var sent = new char[int.TryParse(headers.GetValueOrDefault("content-length"), out var n) ? n : 0];
            for (var got = 0; got < sent.Length;)
            {
                var read = reader.Read(sent, got, sent.Length - got);
                if (read <= 0)
                {
                    break;
                }
                got += read;
            }
            lock (_arrived)
            {
                _arrived.Add(new Arrival(_name + " " + path, first[0], headers, new string(sent)));
            }
            var moved = _moved(path);
            var answer = moved == null ? "{\"id\":\"r1\"}" : "";
            var reply = System.Text.Encoding.UTF8.GetBytes(
                "HTTP/1.1 " + (moved ?? "200 X") + "\r\nContent-Type: application/json\r\n" +
                "Content-Length: " + ("/open" == path ? 1000 : answer.Length) + "\r\nConnection: close\r\n\r\n" + answer);
            stream.Write(reply, 0, reply.Length);
            if ("/open" == path)
            {
                _ended.Wait(20000);
            }
        }
    }

    // The API's origin redirects; the other origin, another port, keeps what
    // reaches it. The secret is registered as a caller's is: as the credential,
    // and as a value to clean where this SDK binds none.
    private static (Dictionary<string, object?> Res, List<Arrival> Arrived) RedirectFetch(
        string method, string path, string? body = null, string? type = null,
        Dictionary<string, object?>? options = null, Dictionary<string, object?>? more = null)
    {
        var arrived = new List<Arrival>();
        using var other = new RedirectOrigin("other", arrived, _ => null);
        using var api = new RedirectOrigin("api", arrived, at => at switch
        {
            "/out" => "302 X\r\nLocation: " + other.Base + "/landed",
            "/out307" => "307 X\r\nLocation: " + other.Base + "/landed",
            "/in" => "302 X\r\nLocation: /landed",
            "/in307" => "307 X\r\nLocation: /landed",
            "/in303" => "303 X\r\nLocation: /landed",
            "/round" => "302 X\r\nLocation: /round",
            "/open" => "302 X\r\nLocation: /landed",
            "/kept" => "302 X\r\nLocation: /%7Elanded%2F1?sig=%7e%41",
            _ => null,
        });

        var liveopts = TestRunner.Credential(RedirectSecret, RedirectSecret);
        foreach (var kv in options ?? new Dictionary<string, object?>())
        {
            liveopts[kv.Key] = kv.Value;
        }
        var clean = liveopts.GetValueOrDefault("clean") as Dictionary<string, object?> ?? new();
        clean["values"] = new List<object?> { RedirectSecret };
        liveopts["clean"] = clean;
        liveopts["base"] = api.Base;
        liveopts["auth"] = new Dictionary<string, object?> { ["active"] = false };
        var liveClient = new ProjectNameSDK(TestRunner.AtPath(liveopts));
        var liveUtility = liveClient.GetUtility();
        var ctx = liveUtility.MakeContext(
            new Dictionary<string, object?> { ["opname"] = "load" }, liveClient.GetRootCtx());

        // x-acme-auth is not a sensitive name: a credential by the value it holds.
        var headers = new Dictionary<string, object?>
        {
            ["authorization"] = "Bearer " + RedirectSecret,
            ["cookie"] = "sid=" + RedirectSecret,
            ["x-api-key"] = RedirectSecret,
            ["private-token"] = "pt-12345",
            ["x-acme-auth"] = "v1 " + RedirectSecret,
            ["x-tenant"] = "acme",
        };
        foreach (var kv in more ?? new Dictionary<string, object?>())
        {
            headers[kv.Key] = kv.Value;
        }
        var fetchdef = new Dictionary<string, object?> { ["method"] = method, ["headers"] = headers };
        if (body != null)
        {
            headers["content-type"] = type;
            fetchdef["body"] = body;
        }

        var res = (Dictionary<string, object?>)liveUtility.Fetcher(ctx, api.Base + path, fetchdef)!;
        lock (arrived)
        {
            return (res, new List<Arrival>(arrived));
        }
    }

    private static void AssertNoCredentialReachesAnotherOrigin(Dictionary<string, object?>? options)
    {
        var (res, arrived) = RedirectFetch("GET", "/out", options: options);
        Assert.Equal(200, res["status"]);
        Assert.Equal(new[] { "api /out", "other /landed" }, arrived.Select(a => a.At).ToArray());
        var unsent = RedirectCredentials.Where(name => !arrived[0].Headers.ContainsKey(name));
        Assert.True(!unsent.Any(), "the API itself was not sent " + string.Join(", ", unsent));
        var sent = RedirectCredentials.Where(name => arrived[1].Headers.ContainsKey(name));
        Assert.True(!sent.Any(), "another origin was sent " + string.Join(", ", sent));
        Assert.Equal("acme", arrived[1].Headers.GetValueOrDefault("x-tenant"));
        Assert.DoesNotContain(arrived[1].Headers.Values, value => value.Contains(RedirectSecret));
    }

    // .NET holds these with the content of a request, and one without a body has none.
    [Fact]
    public void FetcherSendsEachHeaderOfTheContent()
    {
        var more = new Dictionary<string, object?>
        {
            ["allow"] = "GET", ["content-disposition"] = "attachment; filename=\"take.wav\"", ["content-encoding"] = "br",
            ["content-language"] = "en", ["content-location"] = "/take", ["content-md5"] = "1B2M2Y8AsgTpgAmY7PhCfg==",
            ["content-range"] = "bytes 0-5/9", ["expires"] = "0", ["last-modified"] = "Fri, 01 Jan 2027 00:00:00 GMT",
        };
        foreach (var (method, body) in new[] { ("PUT", "BODY-1"), ("POST", null), ("GET", null) })
        {
            var (_, arrived) = RedirectFetch(method, "/landed", body, "audio/wav", more: more);
            var lost = more.Where(kv => !kv.Value!.Equals(arrived[0].Headers.GetValueOrDefault(kv.Key)));
            Assert.True(!lost.Any(), method + " lost " + string.Join(", ", lost.Select(kv => kv.Key)));
        }
    }

    [Fact]
    public void FetcherRedirectToAnotherOriginCarriesNoCredential()
    {
        AssertNoCredentialReachesAnotherOrigin(null);
    }

    [Fact]
    public void FetcherRedirectToAnotherOriginWithCleanOff()
    {
        AssertNoCredentialReachesAnotherOrigin(new Dictionary<string, object?>
        {
            ["clean"] = new Dictionary<string, object?> { ["active"] = false },
        });
    }

    [Fact]
    public void FetcherRedirectOnTheSameOriginKeepsHeaders()
    {
        var (res, arrived) = RedirectFetch("GET", "/in");
        Assert.Equal(200, res["status"]);
        Assert.Equal(new[] { "api /in", "api /landed" }, arrived.Select(a => a.At).ToArray());
        var lost = RedirectCredentials.Append("x-tenant")
            .Where(name => !arrived[1].Headers.ContainsKey(name));
        Assert.True(!lost.Any(), "the same origin lost " + string.Join(", ", lost));
    }

    [Fact]
    public void FetcherRedirectSendsNoBodyToAnotherOrigin()
    {
        var body = "BODY-" + RedirectSecret;
        var (res, arrived) = RedirectFetch("PUT", "/out307", body, "audio/wav");
        Assert.Equal(307, res["status"]);
        Assert.Equal(new[] { "api /out307 " + body },
            arrived.Select(a => a.At + " " + a.Body).ToArray());
    }

    [Fact]
    public void FetcherRedirectOnItsOwnOriginKeepsTheMethodAndTheBody()
    {
        var (res, arrived) = RedirectFetch("PUT", "/in307", "BODY-1", "audio/wav");
        Assert.Equal(200, res["status"]);
        Assert.Equal(new[] { "PUT api /in307 BODY-1", "PUT api /landed BODY-1" },
            arrived.Select(a => a.Method + " " + a.At + " " + a.Body).ToArray());
        Assert.Equal("audio/wav", arrived[1].Headers.GetValueOrDefault("content-type"));
    }

    // A 303, and a 302 answering a POST.
    [Fact]
    public void FetcherRedirectBecomesAGetWithoutTheBody()
    {
        foreach (var (method, path) in new[] { ("PUT", "/in303"), ("POST", "/in") })
        {
            var (res, arrived) = RedirectFetch(method, path, "{\"a\":1}", "application/json");
            Assert.Equal(200, res["status"]);
            Assert.Equal(new[] { method + " api " + path + " {\"a\":1}", "GET api /landed " },
                arrived.Select(a => a.Method + " " + a.At + " " + a.Body).ToArray());
            Assert.False(arrived[1].Headers.ContainsKey("content-type"), method + ": the GET kept content-type");
            Assert.True(arrived[1].Headers.ContainsKey("x-api-key"), method + ": the same origin lost x-api-key");
        }
    }

    [Fact]
    public void FetcherRedirectIsFollowedAtItsHeaders()
    {
        var began = System.Diagnostics.Stopwatch.StartNew();
        var (res, arrived) = RedirectFetch("GET", "/open");
        Assert.Equal(200, res["status"]);
        Assert.Equal(new[] { "api /open", "api /landed" }, arrived.Select(a => a.At).ToArray());
        Assert.True(began.ElapsedMilliseconds < 10000, "followed after " + began.ElapsedMilliseconds + " ms");
    }

    [Fact]
    public void FetcherRedirectGoesToItsUrlAsItIsWritten()
    {
        var (_, arrived) = RedirectFetch("GET", "/kept");
        Assert.Equal(new[] { "api /kept", "api /%7Elanded%2F1?sig=%7e%41" }, arrived.Select(a => a.At).ToArray());
    }

    // System.Uri unescapes some of it, and refuses the rest.
    [Fact]
    public void AUrlIsReadAsABrowserReadsIt()
    {
        var from = new Uri("https://api.example.test/v1/assets/a1?x=1");
        const string Far = "https://files.example.test";
        foreach (var (text, want) in new[]
        {
            ("HTTPS://Files.Example.Test:443/a b/\u00e9\\take?by='\"\u00e9&sig=Ab%2Bc#f g",
                Far + "/a%20b/%C3%A9/take?by=%27%22%C3%A9&sig=Ab%2Bc"),
            (Far, Far + "/"), (Far + "?a=1", Far + "/?a=1"), (Far + ":8443/x?", Far + ":8443/x?"),
            ("http://files.example.test:80/x", "http://files.example.test/x"),
            ("http://files.example.test:443/x", "http://files.example.test:443/x"),
            (" \u0001" + Far + "/a\nb\t/c \n", Far + "/ab/c"),
            (Far + "/a//b/./c/../d/%2E%2e/e/.", Far + "/a//b/e/"),
            (Far + "/a|b[1]{2}^`?q={\"a\":[1|2]}^`\\", Far + "/a|b[1]%7B2%7D%5E%60?q={%22a%22:[1|2]}^`\\"),
            (Far + "/%7Ea%2fb%41/100%?d=5%&e=%zz%7e", Far + "/%7Ea%2fb%41/100%?d=5%&e=%zz%7e"),
            ("//files.example.test/x", Far + "/x"), ("\\\\files.example.test\\x", Far + "/x"),
            ("/files//1?sig=2", "https://api.example.test/files//1?sig=2"),
            ("files//1", "https://api.example.test/v1/assets/files//1"),
            ("../../../files/1", "https://api.example.test/files/1"),
            ("?sig=2", "https://api.example.test/v1/assets/a1?sig=2"),
            ("", "https://api.example.test/v1/assets/a1?x=1"), ("mailto:a@b", "mailto:a@b"),
        })
        {
            Assert.Equal(want, SdkUtility.ReadUrl(from, text)?.AbsoluteUri);
        }
        foreach (var none in new[] { "https://", "https:/x", "https://h h/x", "https://h:99999/x" })
        {
            Assert.True(null == SdkUtility.ReadUrl(from, none), none);
        }
        Assert.Null(SdkUtility.ReadUrl(null, "/x"));
    }

    [Fact]
    public void FetcherRedirectPastTheHopLimitIsAnsweredByTheLastOne()
    {
        var (res, arrived) = RedirectFetch("GET", "/round");
        Assert.Equal(302, res["status"]);
        Assert.IsType<string>(res["body"]);
        Assert.Equal(6, arrived.Count);
    }

    // Nothing listens on port 9: a request the guard let through fails there.
    [Fact]
    public void FetcherGetOnlyGuard()
    {
        var liveClient = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = "http://127.0.0.1:9",
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
        }));
        var liveUtility = liveClient.GetUtility();
        var ctx = liveUtility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "create",
            ["client"] = liveClient,
            ["utility"] = liveUtility,
        }, null);
        var url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01";
        Dictionary<string, object?> Def(string method) => new()
        {
            ["method"] = method,
            ["headers"] = new Dictionary<string, object?>(),
        };

        var prior = Environment.GetEnvironmentVariable("VOXGIG_GETONLY_GUARD");
        Environment.SetEnvironmentVariable("VOXGIG_GETONLY_GUARD", "TRUE");
        try
        {
            var refused = Assert.Throws<ProjectNameError>(() => liveUtility.Fetcher(ctx, url, Def("POST")));
            Assert.Equal("fetch_getonly_block", refused.Code);
            Assert.Contains("[GET-ONLY GUARD] blocked POST /planet/p1", refused.Message);
            Assert.DoesNotContain("GUARDKEY01", refused.Message);

            var sent = Assert.ThrowsAny<Exception>(() => liveUtility.Fetcher(ctx, url, Def("GET")));
            Assert.False(sent is ProjectNameError, sent.Message);
        }
        finally
        {
            Environment.SetEnvironmentVariable("VOXGIG_GETONLY_GUARD", prior);
        }
    }

    [Fact]
    public void MakeContextBasic()
    {
        runsection("makeContext", args =>
        {
            if (args[0] is Dictionary<string, object?> inMap)
            {
                var ctx = GetUtil().MakeContext(inMap, null);
                var result = new Dictionary<string, object?>
                {
                    ["id"] = ctx.Id,
                };
                if (ctx.Op != null)
                {
                    result["op"] = new Dictionary<string, object?>
                    {
                        ["name"] = ctx.Op.Name,
                        ["input"] = ctx.Op.Input,
                    };
                }
                return result;
            }
            return null;
        });
    }

    [Fact]
    public void MakeFetchDefBasic()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://localhost:8080",
            ["prefix"] = "/api",
            ["path"] = "items/{id}",
            ["suffix"] = "",
            ["params"] = new Dictionary<string, object?> { ["id"] = "item01" },
            ["query"] = new Dictionary<string, object?>(),
            ["headers"] = new Dictionary<string, object?>
            {
                ["content-type"] = "application/json",
            },
            ["method"] = "GET",
            ["step"] = "start",
        });
        ctx.Result = new Result(new Dictionary<string, object?>());

        var fetchdef = GetUtil().MakeFetchDef(ctx);
        Assert.Equal("GET", fetchdef["method"]);
        var url = fetchdef["url"] as string ?? "";
        Assert.Contains("/api/items/item01", url);
        Assert.Equal("application/json",
            (fetchdef["headers"] as Dictionary<string, object?>)?["content-type"]);
        Assert.False(fetchdef.ContainsKey("body") && fetchdef["body"] != null,
            "expected no body");
    }

    [Fact]
    public void MakeFetchDefWithBody()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://localhost:8080",
            ["prefix"] = "",
            ["path"] = "items",
            ["suffix"] = "",
            ["params"] = new Dictionary<string, object?>(),
            ["query"] = new Dictionary<string, object?>(),
            ["headers"] = new Dictionary<string, object?>(),
            ["method"] = "POST",
            ["step"] = "start",
            ["body"] = new Dictionary<string, object?> { ["name"] = "test" },
        });
        ctx.Result = new Result(new Dictionary<string, object?>());

        var fetchdef = GetUtil().MakeFetchDef(ctx);
        Assert.Equal("POST", fetchdef["method"]);
        var bodyStr = Assert.IsType<string>(fetchdef["body"]);
        Assert.Contains("\"name\"", bodyStr);
    }

    [Fact]
    public void MakeFetchDefCompactBody()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://localhost:8080", ["prefix"] = "", ["path"] = "items", ["suffix"] = "",
            ["params"] = new Dictionary<string, object?>(), ["query"] = new Dictionary<string, object?>(),
            ["headers"] = new Dictionary<string, object?>(), ["method"] = "POST", ["step"] = "start",
            ["body"] = new Dictionary<string, object?>
            {
                ["thing"] = new Dictionary<string, object?>
                {
                    ["items"] = new List<object?> { 1, true, new Dictionary<string, object?> { ["box"] = "a  b" } },
                },
            },
        });
        ctx.Result = new Result(new Dictionary<string, object?>());

        var fetchdef = GetUtil().MakeFetchDef(ctx);
        Assert.Equal("{\"thing\":{\"items\":[1,true,{\"box\":\"a  b\"}]}}", fetchdef["body"]);

        // A string or bytes on a point that declares no JSON body go as given.
        foreach (object given in new object[] { "{\n  \"box\": 1\n}", new byte[] { 123, 10, 32, 32, 125 } })
        {
            ctx.Spec!.Body = given;
            Assert.Same(given, GetUtil().MakeFetchDef(ctx)["body"]);
        }
    }

    [Fact]
    public void MakeFetchDefNumberDigits()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://localhost:8080", ["prefix"] = "", ["path"] = "items", ["suffix"] = "",
            ["params"] = new Dictionary<string, object?>(), ["query"] = new Dictionary<string, object?>(),
            ["headers"] = new Dictionary<string, object?>(), ["method"] = "POST", ["step"] = "start",
            ["body"] = new Dictionary<string, object?>
            {
                ["n"] = new List<object?> { 1234567.89, 0.1234567890123456, 9007199254740993L },
            },
        });
        ctx.Result = new Result(new Dictionary<string, object?>());

        var fetchdef = GetUtil().MakeFetchDef(ctx);
        Assert.Equal("{\"n\":[1234567.89,0.1234567890123456,9007199254740993]}", fetchdef["body"]);
    }

    [Fact]
    public void MakeOptionsBasic()
    {
        runsection("makeOptions", args =>
        {
            var inMap = args[0] as Dictionary<string, object?>;
            // Test mode, so a case may leave out an option this SDK requires.
            var options = new Dictionary<string, object?>(
                inMap?.GetValueOrDefault("options") as Dictionary<string, object?> ?? new());
            TestRunner.Place(options, TestRunner.PathOf("test.active"), true);
            var ctxmap = new Dictionary<string, object?> { ["options"] = options };
            if (inMap != null)
            {
                ctxmap["config"] = inMap.GetValueOrDefault("config");
            }
            var ctx = GetUtil().MakeContext(ctxmap, null);
            ctx.Client = GetClient();
            ctx.Utility = GetUtil();
            return GetUtil().MakeOptions(ctx);
        });
    }

    [Fact]
    public void MakeRequestBasic()
    {
        runsection("makeRequest", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            ctx.Options = GetClient().Options();

            GetUtil().MakeRequest(ctx);

            // Expose response/result existence for the match assertions.
            OmniResolver.OmniSyncCtx(args[0], ctx);

            return null;
        });
    }

    [Fact]
    public void MakeResponseBasic()
    {
        runsection("makeResponse", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());

            GetUtil().MakeResponse(ctx);

            OmniResolver.OmniSyncCtx(args[0], ctx);

            return null;
        });
    }

    [Fact]
    public void MakeResultBasic()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://localhost:8080",
            ["prefix"] = "/api",
            ["path"] = "items/{id}",
            ["suffix"] = "",
            ["params"] = new Dictionary<string, object?> { ["id"] = "item01" },
            ["query"] = new Dictionary<string, object?>(),
            ["headers"] = new Dictionary<string, object?>(),
            ["method"] = "GET",
            ["step"] = "start",
        });
        ctx.Result = new Result(new Dictionary<string, object?>
        {
            ["ok"] = true,
            ["status"] = 200,
            ["statusText"] = "OK",
            ["headers"] = new Dictionary<string, object?>(),
            ["resdata"] = new Dictionary<string, object?>
            {
                ["id"] = "item01",
                ["name"] = "Test",
            },
        });

        var result = GetUtil().MakeResult(ctx);
        Assert.Equal(200, result.Status);
    }

    [Fact]
    public void MakeResultNoSpec()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Spec = null;
        ctx.Result = new Result(new Dictionary<string, object?>
        {
            ["ok"] = true,
            ["status"] = 200,
            ["statusText"] = "OK",
            ["headers"] = new Dictionary<string, object?>(),
        });

        Assert.ThrowsAny<Exception>(() => GetUtil().MakeResult(ctx));
    }

    [Fact]
    public void MakeResultNoResult()
    {
        var ctx = MakeTestFullCtx(GetClient(), GetUtil());
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "start" });
        ctx.Result = null;

        Assert.ThrowsAny<Exception>(() => GetUtil().MakeResult(ctx));
    }

    [Fact]
    public void MakeSpecBasic()
    {
        var setupOpts = TestRunner.GetSpec(Run().Spec, "makeSpec", "DEF", "setup", "a");
        var specClient = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(setupOpts));
        var specUtility = specClient.GetUtility();

        runsection("makeSpec", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], specClient, specUtility);
            ctx.Options = specClient.Options();

            specUtility.MakeSpec(ctx);

            OmniResolver.OmniSyncCtx(args[0], ctx);

            return null;
        });
    }

    // A minimal IEntity: Context resolves the op through the entity
    // interface, and a literal {name: ...} map from the fixture is not one
    // - entname would be "" and every lookup would miss, reporting
    // point_no_points for all cases. TS reads the same field with getprop
    // and accepts the plain map. (The go peer is plEntity.)
    private sealed class PlEntity : IEntity
    {
        private readonly string name;
        private readonly object? held;

        public PlEntity(string name, object? held = null)
        {
            this.name = name;
            this.held = held;
        }

        object? IEntity.HeldData() => held;

        public string GetName() => name;

        public IEntity Make() => new PlEntity(name);

        public object? Data(object? data = null) => null;

        public object? Match(object? match = null) => null;

        public void MarkDeleted() { }

        public bool Deleted() => false;
    }

    // Corpus-driven, like go: TS returns the error AS the value; C# throws
    // ProjectNameError. The corpus says `match: out: code` for both, so
    // the error is normalised to a map carrying its code here rather than
    // forking the fixture per language.
    [Fact]
    public void MakePointBasic()
    {
        runsection("makePoint", args =>
        {
            var ctxmap = args[0] as Dictionary<string, object?>
                ?? new Dictionary<string, object?>();

            if (ctxmap.TryGetValue("entity", out var em) &&
                em is Dictionary<string, object?> entityMap)
            {
                var name = entityMap.TryGetValue("name", out var n)
                    ? n as string ?? "" : "";
                ctxmap = new Dictionary<string, object?>(ctxmap)
                {
                    ["entity"] = new PlEntity(name),
                };
            }

            var ctx = OmniResolver.OmniCtx(ctxmap, GetClient(), GetUtil());
            ctx.Options = TestRunner.AtPath(ctx.Options);
            try
            {
                return GetUtil().MakePoint(ctx);
            }
            catch (ProjectNameError e)
            {
                return new Dictionary<string, object?> { ["code"] = e.Code };
            }
        });
    }

    [Fact]
    public void MakeUrlBasic()
    {
        runsection("makeUrl", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            ctx.Result ??= new Result(new Dictionary<string, object?>());
            return GetUtil().MakeUrl(ctx);
        });
    }

    [Fact]
    public void OperatorBasic()
    {
        runsection("operator", args =>
        {
            var inMap = args[0] as Dictionary<string, object?>;
            var op = new Operation(inMap ?? new Dictionary<string, object?>());
            return new Dictionary<string, object?>
            {
                ["entity"] = op.Entity,
                ["name"] = op.Name,
                ["input"] = op.Input,
                ["points"] = op.Points.Cast<object?>().ToList(),
            };
        });
    }

    [Fact]
    public void ParamBasic()
    {
        runsection("param", args =>
        {
            if (args.Length < 2)
            {
                return null;
            }

            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            // The corpus names the parameter; param takes its record.
            var paramdef = args[1] is string name ? new ParamDef(name) : ParamDef.Of(args[1]) ?? new ParamDef(null);

            var result = GetUtil().Param(ctx, paramdef);

            // The spec alias mutation is what the match assertions read.
            OmniResolver.OmniSyncCtx(args[0], ctx);

            return result;
        });
    }

    // Read from the config, never from a probe: a probe that finds no
    // credential is the regression this section exists to catch. xunit 2 has
    // no runtime skip, so the skip is a printed reason.
    [Fact]
    public void PrepareAuthBasic()
    {
        if (SdkConfig.SharedConfig()["options"] is not Dictionary<string, object?> options ||
            !TestRunner.AtHome(options).ContainsKey("auth"))
        {
            Console.WriteLine("SKIP PrepareAuthBasic: this SDK's config declares no auth, so it places no credential");
            return;
        }

        // The case sends its key as given: a scheme that encodes or signs it cannot.
        var setup = TestRunner.GetSpec(Run().Spec, "prepareAuth", "DEF", "setup", "a");
        var setupOpts = TestRunner.Keyed(setup, TestRunner.Raw);
        if (setupOpts == null)
        {
            Console.WriteLine("SKIP PrepareAuthBasic: " +
                (null == TestRunner.Keyed(setup) ? TestRunner.Unkeyed : TestRunner.Unraw));
            return;
        }
        var authClient = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(setupOpts));
        var authUtility = authClient.GetUtility();

        // The probe asks prepareAuth under the scheme this client chose.
        var scheme = SdkOption.Walk(authClient.Options(), TestRunner.PathOf("auth.scheme"));
        runsection("prepareAuth", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], authClient, authUtility);
            // The client's own option table, scheme and all.
            ctx.Optable = authClient.GetRootCtx().Optable;

            authUtility.PrepareAuth(ctx);

            OmniResolver.OmniSyncCtx(args[0], ctx);

            return null;
        }, scheme);
    }

    [Fact]
    public void PrepareBodyBasic()
    {
        runsection("prepareBody", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            return GetUtil().PrepareBody(ctx);
        });
    }

    [Fact]
    public void PrepareHeadersBasic()
    {
        runsection("prepareHeaders", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            return GetUtil().PrepareHeaders(ctx);
        });
    }

    [Fact]
    public void PrepareMethodBasic()
    {
        runsection("prepareMethod", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            // An op the API does not define resolves NO method; ts answers
            // undefined there and C# answers null - both are "no value" to
            // the corpus.
            var method = GetUtil().PrepareMethod(ctx);
            return string.IsNullOrEmpty(method) ? null : method;
        });
    }

    [Fact]
    public void PrepareParamsBasic()
    {
        runsection("prepareParams", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            return GetUtil().PrepareParams(ctx);
        });
    }

    // Was two hand-written cases that had drifted out of the shared corpus
    // (the preparePath fixture shipped as an empty `set: []`). Now driven
    // by the corpus like every other section, so all ports assert the same
    // separator / blank-segment behaviour.
    [Fact]
    public void PreparePathBasic()
    {
        runsection("preparePath", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            return GetUtil().PreparePath(ctx);
        });
    }

    [Fact]
    public void PrepareQueryBasic()
    {
        runsection("prepareQuery", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());
            return GetUtil().PrepareQuery(ctx);
        });
    }

    [Fact]
    public void ResultBasicBasic()
    {
        runsection("resultBasic", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());

            var result = GetUtil().ResultBasic(ctx);

            var res = new Dictionary<string, object?>
            {
                ["status"] = result.Status,
                ["statusText"] = result.StatusText,
            };
            if (result.Err != null)
            {
                res["err"] = new Dictionary<string, object?>
                {
                    ["message"] = result.Err.Message,
                };
            }

            return res;
        });
    }

    [Fact]
    public void ResultBodyBasic()
    {
        runsection("resultBody", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());

            GetUtil().ResultBody(ctx);

            OmniResolver.OmniSyncCtx(args[0], ctx);

            return null;
        });
    }

    [Fact]
    public void ResultHeadersBasic()
    {
        runsection("resultHeaders", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());

            GetUtil().ResultHeaders(ctx);

            OmniResolver.OmniSyncCtx(args[0], ctx);

            return null;
        });
    }

    [Fact]
    public void TransformRequestBasic()
    {
        runsection("transformRequest", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());

            var result = GetUtil().TransformRequest(ctx);

            // The step advance is what the match assertion reads.
            OmniResolver.OmniSyncCtx(args[0], ctx);

            return result;
        });
    }

    [Fact]
    public void TransformResponseBasic()
    {
        runsection("transformResponse", args =>
        {
            var ctx = OmniResolver.OmniCtx(args[0], GetClient(), GetUtil());

            var result = GetUtil().TransformResponse(ctx);

            OmniResolver.OmniSyncCtx(args[0], ctx);

            return result;
        });
    }
}
