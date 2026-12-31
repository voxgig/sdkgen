// Direct unit tests for the operation-pipeline utilities. The generated
// entity tests exercise the happy path; these drive the error and edge
// branches (missing spec/response/result, 4xx handling, transport
// failures, feature add semantics incl. __before__/__after__/__replace__
// ordering, auth placement) that a normal success-path op never
// reaches. All utilities are reached through the client utility, so this
// suite is API-agnostic. C# twin of tm/go/test/pipeline_test.go. Reuses
// the Fh* helpers from FeatureTest.cs (same namespace).

using System.Reflection;

using Xunit;

using Voxgig.Struct;

using ProjectNameSdk;
using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test;

public class PipelineTest
{
    // PlClient builds a client + isolated utility for pipeline utility tests.
    private static (ProjectNameSDK, Utility) PlClient(Dictionary<string, object?>? sdkopts)
    {
        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(sdkopts));
        return (client, client.GetUtility());
    }

    private static Context PlCtx(ProjectNameSDK client, Utility utility,
        Dictionary<string, object?>? ctrl)
    {
        var ctxmap = new Dictionary<string, object?>
        {
            ["opname"] = "load",
            ["client"] = client,
            ["utility"] = utility,
        };
        if (ctrl != null)
        {
            ctxmap["ctrl"] = ctrl;
        }
        return utility.MakeContext(ctxmap, client.GetRootCtx());
    }

    // A typed collection is a list or a map to a cookie argument, as it is to
    // the rest of the SDK: a List<string> repeats the name, a
    // Dictionary<string, string> sends its keys.
    [Fact]
    public void PrepareHeadersCookieTypedCollections()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Point = new Dictionary<string, object?>
        {
            ["args"] = new Dictionary<string, object?>
            {
                ["cookie"] = new List<object?>
                {
                    new Dictionary<string, object?> { ["name"] = "theme", ["orig"] = "theme", ["kind"] = "cookie" },
                    new Dictionary<string, object?> { ["name"] = "prefs", ["orig"] = "prefs", ["kind"] = "cookie" },
                },
            },
        };
        ctx.Reqmatch = new Dictionary<string, object?>
        {
            ["theme"] = new List<string> { "dark", "x y" },
            ["prefs"] = new Dictionary<string, string> { ["size"] = "2", ["lang"] = "en gb" },
        };
        var headers = utility.PrepareHeaders(ctx);
        Assert.Equal("theme=dark; theme=x%20y; lang=en%20gb; size=2", headers["cookie"]);
    }

    private static string ErrCode(Action act)
    {
        try
        {
            act();
            return "";
        }
        catch (ProjectNameError err)
        {
            return err.Code;
        }
        catch (Exception)
        {
            return "";
        }
    }

    // --- makePoint allow list ----------------------------------------------

    [Fact]
    public void AllowListEntryMayNameAnAction()
    {
        var (client, utility) = PlClient(null);
        var plain = new Dictionary<string, object?>
        {
            ["method"] = "GET",
            ["parts"] = new List<object?> { "episode", "{id}" },
            ["select"] = new Dictionary<string, object?> { ["exist"] = new List<object?> { "id" } },
        };
        var audio = new Dictionary<string, object?>
        {
            ["method"] = "GET",
            ["parts"] = new List<object?> { "episode", "{id}", "audio" },
            ["select"] = new Dictionary<string, object?>
            {
                ["exist"] = new List<object?> { "id" },
                ["$action"] = "audio",
            },
        };

        object? Point(string allow, Dictionary<string, object?> reqmatch)
        {
            var ctx = PlCtx(client, utility, null);
            ctx.Op = new Operation(new Dictionary<string, object?>
            {
                ["name"] = "load",
                ["entity"] = "episode",
                ["input"] = "match",
                ["points"] = new List<object?> { plain, audio },
            });
            // Options of its own, read as given: a context with no table.
            ctx.Optable = null;
            ctx.Options = TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["allow"] = new Dictionary<string, object?> { ["op"] = new List<object?> { allow } },
            });
            ctx.Reqmatch = reqmatch;
            ctx.Match = new Dictionary<string, object?>();
            try
            {
                return utility.MakePoint(ctx);
            }
            catch (ProjectNameError err)
            {
                return err.Code;
            }
        }

        Dictionary<string, object?> Audio() => new() { ["$action"] = "audio", ["id"] = "e1" };
        Dictionary<string, object?> Record() => new() { ["id"] = "e1" };

        Assert.Same(audio, Point("episode.load:audio", Audio()));
        Assert.Equal("point_op_allow", Point("episode.load:audio", Record()));
        Assert.Same(audio, Point("Episode.Load:AUDIO", Audio()));
        Assert.Equal("point_op_allow", Point("episode.load:video", Audio()));
        Assert.Same(audio, Point("episode.load", Audio()));
        Assert.Same(audio, Point("load", Audio()));
        Assert.Same(plain, Point("load", Record()));
        Assert.Equal("point_op_allow", Point("list", Record()));
    }

    // --- feature order ------------------------------------------------------

    // ResolveOpts runs makeOptions over an options.feature value (map or list)
    // and returns the options it resolves, and the context whose table holds
    // the order it derives. The config declares each feature named here, and
    // the server the options name: makeOptions refuses any other.
    private static (Dictionary<string, object?> Opts, Context Ctx) ResolveOpts(object? feature)
    {
        var (client, utility) = PlClient(null);
        var options = TestRunner.AtPath(new Dictionary<string, object?> { ["feature"] = feature });
        var generated = new Dictionary<string, object?>();
        foreach (var name in new[] { "cache", "metrics", "retry", "test" })
        {
            generated[name] = new Dictionary<string, object?>();
        }
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["client"] = client,
            ["utility"] = utility,
            ["options"] = options,
            ["config"] = new Dictionary<string, object?>
            {
                ["options"] = new Dictionary<string, object?>(),
                ["servers"] = new List<object?>
                {
                    new Dictionary<string, object?>
                    {
                        ["name"] = SdkOption.Walk(options, TestRunner.PathOf("server.name")),
                        ["url"] = "https://order.example.test",
                    },
                },
                ["feature"] = generated,
            },
        }, client.GetRootCtx());
        return (utility.MakeOptions(ctx), ctx);
    }

    // Of the active ones, as the constructor reads it: an option filled in names
    // its feature too.
    private static string FeatureOrder((Dictionary<string, object?> Opts, Context Ctx) resolved)
    {
        var raw = SdkOption.Option(resolved.Ctx, SdkOption.DERIVED.FeatureOrder) as List<string>
            ?? new List<string>();
        return string.Join(",", raw.Where(name =>
            Equals(true, SdkOption.FeatureOption(resolved.Ctx, name, "active"))));
    }

    [Fact]
    public void FeatureOrderMapIsTestFirst()
    {
        var o = ResolveOpts(new Dictionary<string, object?>
        {
            ["metrics"] = new Dictionary<string, object?> { ["active"] = true },
            ["test"] = new Dictionary<string, object?> { ["active"] = true },
        });
        Assert.Equal("test,metrics", FeatureOrder(o));
    }

    [Fact]
    public void FeatureOrderArrayPreservesExplicitOrder()
    {
        var o = ResolveOpts(new List<object?>
        {
            new Dictionary<string, object?> { ["name"] = "metrics", ["active"] = true },
            new Dictionary<string, object?> { ["name"] = "test", ["active"] = true },
        });
        Assert.Equal("metrics,test", FeatureOrder(o));
        // The list is normalized to a map for merge/init; opts are preserved.
        Assert.True(Equals(StructUtils.GetPath(TestRunner.AtHome(o.Opts),
            StructUtils.Jt("feature", "metrics", "active")), true));
        Assert.True(Equals(StructUtils.GetPath(TestRunner.AtHome(o.Opts),
            StructUtils.Jt("feature", "test", "active")), true));
    }

    [Fact]
    public void FeatureOrderMapNoTestIsSorted()
    {
        var o = ResolveOpts(new Dictionary<string, object?>
        {
            ["retry"] = new Dictionary<string, object?> { ["active"] = true },
            ["cache"] = new Dictionary<string, object?> { ["active"] = true },
        });
        Assert.Equal("cache,retry", FeatureOrder(o));
    }

    // PlEntity is a minimal fake entity for the list-wrap test.
    private class PlEntity : IEntity
    {
        public string Name = "x";
        public List<object?> Made;

        public PlEntity(string name, List<object?> made)
        {
            Name = name;
            Made = made;
        }

        public string GetName() => Name;
        public IEntity Make() => new PlEntity(Name, Made);

        public object? Data(object? data = null)
        {
            if (data != null)
            {
                Made.Add(data);
            }
            return 0 == Made.Count ? null : Made[^1];
        }

        public object? Match(object? match = null) => null;

        // The deletion half of the entity contract, mirroring
        // ProjectNameEntityBase: `remove` marks the instance, which keeps the
        // data it held but is no longer a live record.
        private bool _deleted = false;

        public void MarkDeleted()
        {
            this._deleted = true;
        }

        public bool Deleted()
        {
            return this._deleted;
        }
    }

    // --- MakeResponse -------------------------------------------------------

    [Fact]
    public void MakeResponseGuardsMissingSpecResponseResult()
    {
        var (client, utility) = PlClient(null);

        var ctx = PlCtx(client, utility, null);
        ctx.Spec = null;
        ctx.Response = new Response(new Dictionary<string, object?>());
        ctx.Result = new Result(new Dictionary<string, object?>());
        Assert.Equal("response_no_spec", ErrCode(() => utility.MakeResponse(ctx)));

        ctx = PlCtx(client, utility, null);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Response = null;
        ctx.Result = new Result(new Dictionary<string, object?>());
        Assert.Equal("response_no_response", ErrCode(() => utility.MakeResponse(ctx)));

        ctx = PlCtx(client, utility, null);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Response = new Response(new Dictionary<string, object?>());
        ctx.Result = null;
        Assert.Equal("response_no_result", ErrCode(() => utility.MakeResponse(ctx)));
    }

    [Fact]
    public void MakeResponse4xxSetsResultErrAndCopiesHeaders()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Response = new Response(Fh.Response(404, null,
            new Dictionary<string, object?> { ["x-a"] = "1" }));
        ctx.Result = new Result(new Dictionary<string, object?>());
        utility.MakeResponse(ctx);
        Assert.NotNull(ctx.Result!.Err);
        Assert.Equal(404, ctx.Result.Status);
        Assert.Equal("1", ctx.Result.Headers["x-a"]);
    }

    [Fact]
    public void MakeResponse2xxParsesBodyAndMarksOk()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Response = new Response(Fh.Response(200,
            new Dictionary<string, object?> { ["v"] = 1 }, null));
        ctx.Result = new Result(new Dictionary<string, object?>());
        utility.MakeResponse(ctx);
        Assert.True(ctx.Result!.Ok, "expected ok result");
        var body = ctx.Result.Body as Dictionary<string, object?>;
        Assert.True(body != null && Equals(body["v"], 1),
            $"expected parsed body, got {ctx.Result.Body}");
    }

    // A failed call's answer that offers no json(): no step reads its body.
    [Fact]
    public void MakeResponseLetsGoAnUnreadAnswerToAFailedCallOnce()
    {
        var shapes = new Dictionary<string, int>();
        foreach (var shape in new[] { "its own error", "a failed status", "read by its json" })
        {
            var (client, utility) = PlClient(null);
            var ctx = PlCtx(client, utility, null);
            var body = new FhLetGo();
            var answer = Fh.Held("its own error" == shape ? 200 : 503, body);
            if ("read by its json" != shape)
            {
                answer.Remove("json");
            }
            if ("its own error" == shape)
            {
                answer["err"] = ctx.MakeError("own", "own");
            }
            utility.Fetcher = (_, _, _) => answer;
            ctx.Spec = ReqSpec();
            ctx.Point = new Dictionary<string, object?>
            {
                ["response"] = new Dictionary<string, object?>
                {
                    ["kind"] = "its own error" == shape ? "raw" : "json",
                },
            };
            utility.MakeRequest(ctx);
            utility.MakeResponse(ctx);
            Assert.True(ctx.Result?.Err != null, shape + ": the call did not fail");
            shapes[shape] = body.Count;
        }
        Assert.Equal(new Dictionary<string, int>
        {
            ["its own error"] = 1,
            ["a failed status"] = 1,
            ["read by its json"] = 0,
        }, shapes);
    }

    [Fact]
    public void MakeResponseRecordsToCtrlExplain()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, new Dictionary<string, object?>
        {
            ["explain"] = new Dictionary<string, object?>(),
        });
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Response = new Response(Fh.Response(200,
            new Dictionary<string, object?> { ["v"] = 2 }, null));
        ctx.Result = new Result(new Dictionary<string, object?>());
        utility.MakeResponse(ctx);
        Assert.True(ctx.Ctrl.Explain!.ContainsKey("result"),
            "expected explain.result recorded");
    }

    // --- MakeResult ----------------------------------------------------------

    [Fact]
    public void MakeResultGuardsMissingSpecResult()
    {
        var (client, utility) = PlClient(null);

        var ctx = PlCtx(client, utility, null);
        ctx.Spec = null;
        ctx.Result = new Result(new Dictionary<string, object?>());
        Assert.Equal("result_no_spec", ErrCode(() => utility.MakeResult(ctx)));

        ctx = PlCtx(client, utility, null);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Result = null;
        Assert.Equal("result_no_result", ErrCode(() => utility.MakeResult(ctx)));
    }

    [Fact]
    public void MakeResultListOpWrapsResdataIntoEntities()
    {
        var (client, utility) = PlClient(null);
        var made = new List<object?>();
        var ctx = PlCtx(client, utility, null);
        ctx.Op = new Operation(new Dictionary<string, object?>
        {
            ["entity"] = "x",
            ["name"] = "list",
        });
        ctx.Entity = new PlEntity("x", made);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Result = new Result(new Dictionary<string, object?>
        {
            ["resdata"] = new List<object?>
            {
                new Dictionary<string, object?> { ["a"] = 1 },
                new Dictionary<string, object?> { ["a"] = 2 },
            },
        });
        var result = utility.MakeResult(ctx);
        var resdata = result.Resdata as List<object?>;
        Assert.True(resdata != null && resdata.Count == 2,
            $"expected 2 wrapped entities, got {result.Resdata}");
        Assert.Equal(2, made.Count);
    }

    [Fact]
    public void MakeResultEmptyListYieldsEmptyResdata()
    {
        var (client, utility) = PlClient(null);
        var made = new List<object?>();
        var ctx = PlCtx(client, utility, null);
        ctx.Op = new Operation(new Dictionary<string, object?>
        {
            ["entity"] = "x",
            ["name"] = "list",
        });
        ctx.Entity = new PlEntity("x", made);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "s" });
        ctx.Result = new Result(new Dictionary<string, object?>
        {
            ["resdata"] = new List<object?>(),
        });
        var result = utility.MakeResult(ctx);
        var resdata = result.Resdata as List<object?>;
        Assert.True(resdata != null && resdata.Count == 0,
            $"expected empty resdata list, got {result.Resdata}");
    }

    private static IEntity? PlAnEntity(ProjectNameSDK client) => PlEntities(client).FirstOrDefault();

    // The entities the client makes, whatever this API names them.
    private static IEnumerable<IEntity> PlEntities(ProjectNameSDK client, Dictionary<string, object?>? arg = null)
    {
        foreach (var accessor in typeof(ProjectNameSDK).GetMethods(BindingFlags.Public | BindingFlags.Instance))
        {
            var args = accessor.GetParameters();
            if (1 != args.Length || typeof(Dictionary<string, object?>) != args[0].ParameterType
                || !typeof(IEntity).IsAssignableFrom(accessor.ReturnType))
            {
                continue;
            }
            if (accessor.Invoke(client, new object?[] { arg }) is IEntity ent)
            {
                yield return ent;
            }
        }
    }

    // A hook that records each name it fires, in front of the utility's own.
    private static List<string> PlRecording(Utility utility)
    {
        var fired = new List<string>();
        var hook = utility.FeatureHook;
        utility.FeatureHook = (ctx, name) =>
        {
            fired.Add(name);
            hook(ctx, name);
        };
        return fired;
    }

    // These records as a list operation's result, shaped by MakeResult.
    private static List<object?> PlListed(ProjectNameSDK client, IEntity ent, List<object?> records)
    {
        var utility = client.GetRootCtx().Utility!;
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "list",
            ["entity"] = ent,
        }, client.GetRootCtx());
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["step"] = "" });
        ctx.Result = new Result(new Dictionary<string, object?> { ["resdata"] = records });
        return utility.MakeResult(ctx).Resdata as List<object?> ?? new List<object?>();
    }

    // Whether an entity holds this utility, read off the entity.
    private static bool PlHolds(object ent, Utility utility)
    {
        var held = typeof(ProjectNameEntityBase).GetField("utility",
            BindingFlags.NonPublic | BindingFlags.Instance);
        Assert.True(held != null, ent.GetType().Name + " holds no utility");
        return ReferenceEquals(utility, held!.GetValue(ent));
    }

    private static List<object?> PlItems() => new()
    {
        new Dictionary<string, object?> { ["id"] = "item0" },
        new Dictionary<string, object?> { ["id"] = "item1" },
        new Dictionary<string, object?> { ["id"] = "item2" },
    };

    [Fact]
    public void ListedRecordIsOneEntityOnTheClientUtilityWithEachHookOnce()
    {
        var client = ProjectNameSDK.TestSDK(null, null);
        var ent = PlAnEntity(client);
        if (ent == null)
        {
            return;
        }
        var utility = client.GetRootCtx().Utility!;
        var fired = PlRecording(utility);
        var listed = PlListed(client, ent, PlItems());
        var counts = new[] { "PostConstructEntity", "SetData", "GetData" }
            .Select(name => fired.Count(f => f == name)).ToArray();
        Assert.True(counts.SequenceEqual(new[] { 3, 3, 3 }), "PostConstructEntity, SetData and GetData fired " +
            string.Join(" ", counts) + " times for 3 records");
        Assert.Equal(3, listed.Count);
        for (var i = 0; i < listed.Count; i++)
        {
            Assert.True(PlHolds(listed[i]!, utility), $"listed record {i} holds a utility of its own, not the client's");
            Assert.Equal(StructUtils.Jsonify(PlItems()[i]), StructUtils.Jsonify(((IEntity)listed[i]!).Data()));
        }
    }

    [Fact]
    public void EntitySeesAUtilityMemberTheClientSetsAfterTheEntityWasMade()
    {
        var client = ProjectNameSDK.TestSDK(null, null);
        var ent = PlAnEntity(client);
        if (ent == null)
        {
            return;
        }
        var fired = PlRecording(client.GetRootCtx().Utility!);
        ent.Data(new Dictionary<string, object?> { ["id"] = "item0" });
        Assert.True(fired.SequenceEqual(new[] { "SetData", "GetData" }),
            "expected SetData and GetData through the client's hook, got [" + string.Join(" ", fired) + "]");
    }

    // Counted against a base lacking one of the three, so that only what
    // differs between the runs is compared.
    [Fact]
    public void ContextMakesNoControlMetaOrOpmapItTakesFromItsBase()
    {
        var client = ProjectNameSDK.TestSDK(null, null);
        var ent = PlAnEntity(client);
        if (ent == null)
        {
            return;
        }
        var utility = client.GetRootCtx().Utility!;
        var ctxmap = new Dictionary<string, object?> { ["entity"] = ent };
        long Made(Context basectx)
        {
            utility.MakeContext(ctxmap, basectx);
            var before = GC.GetAllocatedBytesForCurrentThread();
            for (var i = 0; i < 100; i++)
            {
                utility.MakeContext(ctxmap, basectx);
            }
            return GC.GetAllocatedBytesForCurrentThread() - before;
        }
        Context BaseCtx() => utility.MakeContext(new Dictionary<string, object?>(), client.GetRootCtx());
        var noctrl = BaseCtx();
        noctrl.Ctrl = null!;
        var nometa = BaseCtx();
        nometa.Meta = null!;
        var noopmap = BaseCtx();
        noopmap.Opmap = null!;
        var taken = Made(BaseCtx());
        var ctrl = Made(noctrl);
        var meta = Made(nometa);
        var opmap = Made(noopmap);
        Assert.True(taken < ctrl && taken < meta && taken < opmap,
            $"a context taking its base's control, meta and op map allocated {taken} bytes, " +
            $"one making its control {ctrl}, its meta {meta}, its op map {opmap}");
    }

    // --- MakeRequest ----------------------------------------------------------

    private static Utility UtilWith(ProjectNameSDK client, FetcherFunc fetcher)
    {
        var u = client.GetUtility();
        u.Fetcher = fetcher;
        return u;
    }

    private static Spec ReqSpec()
    {
        return new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://h",
            ["path"] = "a",
            ["method"] = "GET",
            ["headers"] = new Dictionary<string, object?>(),
            ["step"] = "s",
        });
    }

    [Fact]
    public void ResultBodyReadsAFilePointsJsonErrorPastAByteOrderMark()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        var body = System.Text.Encoding.UTF8.GetBytes("\uFEFF{\"id\":\"e1\"}");
        ctx.Point = new Dictionary<string, object?>
        {
            ["response"] = new Dictionary<string, object?> { ["kind"] = "raw", ["binary"] = true },
        };
        ctx.Response = new Response(new Dictionary<string, object?>
        {
            ["status"] = 422, ["stream"] = new System.IO.MemoryStream(body),
        });
        ctx.Result = new Result(new Dictionary<string, object?> { ["status"] = 422 });
        utility.ResultBody(ctx);
        Assert.Equal("e1", StructUtils.GetProp(ctx.Result.Body, "id"));
    }

    // --- an answer and its body -------------------------------------------------
    // A transport may answer with its json alone, as the README's does.

    // An answer, its json, what an operation and a raw request make of it, and
    // the calls of json in two of each, without the cache and with it.
    private sealed record Shape(string Name, Dictionary<string, object?> More, Func<object?> Json,
        string Operation, string Direct, int Calls, int Cached);

    private static string Outcome(object? ok, object? body, string? error)
    {
        return ok + " " + StructUtils.Jsonify(body, 0) + " " + error;
    }

    private static List<Shape> Shapes()
    {
        Func<object?> item = () => new Dictionary<string, object?> { ["id"] = "mock01" };
        Func<object?> fails = () => System.Text.Json.JsonDocument.Parse("no json");
        Func<object?> cut = () => throw new System.IO.IOException("cut off");
        var read = Outcome(true, item(), null);
        var none = Outcome(true, null, null);
        var unreadable = Outcome(false, null, "response_json_invalid");
        var unread = Outcome(false, null, "response_body_read");
        var refused = Outcome(false, null, "request_status");
        return new List<Shape>
        {
            new("one that names no body", new Dictionary<string, object?>(), item, read, read, 4, 2),
            new("a null body", new Dictionary<string, object?> { ["body"] = null }, item, none, none, 0, 0),
            new("a 204", new Dictionary<string, object?> { ["status"] = 204 }, item, none, none, 0, 0),
            new("no length", new Dictionary<string, object?>
            {
                ["headers"] = new Dictionary<string, object?> { ["Content-Length"] = "0" },
            }, item, none, none, 0, 0),
            new("a json that fails", new Dictionary<string, object?>(), fails, unreadable, unreadable, 4, 4),
            new("a body that is cut off", new Dictionary<string, object?>(), cut, unread, unread, 4, 4),
            new("an HTTP failure", new Dictionary<string, object?> { ["status"] = 500 }, fails,
                refused, refused, 4, 4),
            new("an HTTP failure that is cut off", new Dictionary<string, object?> { ["status"] = 500 }, cut,
                refused, refused, 4, 4),
            new("an HTTP failure that names a body",
                new Dictionary<string, object?> { ["status"] = 500, ["body"] = "x" }, fails,
                refused, refused, 4, 4),
        };
    }

    private static string Operate(ProjectNameSDK client)
    {
        var utility = client.GetUtility();
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = ReqSpec();
        utility.MakeRequest(ctx);
        utility.MakeResponse(ctx);
        return Outcome(ctx.Result!.Ok, ctx.Result.Body, (ctx.Result.Err as ProjectNameError)?.Code);
    }

    private static string Ask(ProjectNameSDK client, object? status)
    {
        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "b" });
        Assert.Equal(status, res.GetValueOrDefault("status"));
        return Outcome(res.GetValueOrDefault("ok"), res.GetValueOrDefault("data"),
            (res.GetValueOrDefault("err") as ProjectNameError)?.Code);
    }

    private static void ReadAnswers(bool cached)
    {
        foreach (var answer in Shapes())
        {
            var calls = 0;
            Func<object?> json = () =>
            {
                calls++;
                return answer.Json();
            };
            Func<string, Dictionary<string, object?>, object?> fetch = (_, _) =>
            {
                var res = new Dictionary<string, object?>
                {
                    ["status"] = 200,
                    ["statusText"] = "OK",
                    ["headers"] = new Dictionary<string, object?>(),
                    ["json"] = json,
                };
                foreach (var kv in answer.More)
                {
                    res[kv.Key] = kv.Value;
                }
                return res;
            };
            // A project may start retry or the cache for every client.
            var feature = new Dictionary<string, object?>
            {
                ["retry"] = new Dictionary<string, object?> { ["active"] = false },
                ["cache"] = new Dictionary<string, object?> { ["active"] = cached, ["ttl"] = 10000 },
            };
            var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["base"] = "http://h",
                ["auth"] = new Dictionary<string, object?> { ["active"] = false },
                ["feature"] = feature,
                ["system"] = new Dictionary<string, object?> { ["fetch"] = fetch },
            }));
            for (var i = 0; i < 2; i++)
            {
                Assert.Equal(answer.Name + ": " + answer.Operation, answer.Name + ": " + Operate(client));
                Assert.Equal(answer.Name + ": " + answer.Direct,
                    answer.Name + ": " + Ask(client, answer.More.GetValueOrDefault("status", 200)));
            }
            Assert.Equal(answer.Name + ": " + (cached ? answer.Cached : answer.Calls), answer.Name + ": " + calls);
        }
    }

    [Fact]
    public void AnAnswerIsReadByItsJsonUnlessItSaysItHasNoBody()
    {
        ReadAnswers(false);
    }

    [Fact]
    public void AnAnswerReadsTheSameThroughTheCache()
    {
        if (Fh.SkipWithout("cache")) return;
        ReadAnswers(true);
    }

    [Fact]
    public void MakeRequestGuardsMissingSpec()
    {
        var (client, _) = PlClient(null);
        var utility = UtilWith(client, (_, _, _) => Fh.Response(200, null, null));
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = null;
        Assert.Equal("request_no_spec", ErrCode(() => utility.MakeRequest(ctx)));
    }

    [Fact]
    public void MakeRequestTransportErrorCarriedOnResponse()
    {
        var (client, _) = PlClient(null);
        var utility = UtilWith(client, (ctx2, _, _) => throw ctx2.MakeError("boom", "boom"));
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = ReqSpec();
        var resp = utility.MakeRequest(ctx);
        Assert.True(resp.Err is ProjectNameError pe && pe.Code == "boom",
            $"expected transport error carried, got {resp.Err}");
    }

    [Fact]
    public void MakeRequestNullTransportResultBecomesResponseError()
    {
        var (client, _) = PlClient(null);
        var utility = UtilWith(client, (_, _, _) => null);
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = ReqSpec();
        var resp = utility.MakeRequest(ctx);
        Assert.NotNull(resp.Err);
    }

    [Fact]
    public void MakeRequestNormalTransportResponseWrapped()
    {
        var (client, _) = PlClient(null);
        var utility = UtilWith(client, (_, _, _) => Fh.Response(200,
            new Dictionary<string, object?> { ["a"] = 1 }, null));
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = ReqSpec();
        var resp = utility.MakeRequest(ctx);
        Assert.Equal(200, resp.Status);
    }

    [Fact]
    public void MakeRequestRecordsFetchdefToCtrlExplain()
    {
        var (client, _) = PlClient(null);
        var utility = UtilWith(client, (_, _, _) => Fh.Response(200, null, null));
        var ctx = PlCtx(client, utility, new Dictionary<string, object?>
        {
            ["explain"] = new Dictionary<string, object?>(),
        });
        ctx.Spec = ReqSpec();
        utility.MakeRequest(ctx);
        Assert.True(ctx.Ctrl.Explain!.ContainsKey("fetchdef"),
            "expected explain.fetchdef recorded");
    }

    [Fact]
    public void DirectLetsGoAnAnswerItDoesNotReadOnce()
    {
        var shapes = new Dictionary<string, int>();
        foreach (var shape in new[] { "no content", "a stream", "held as both" })
        {
            var body = new FhLetGo();
            Func<string, Dictionary<string, object?>, object?> fetch = (_, _) =>
            {
                var res = Fh.Held("no content" == shape ? 204 : 200, body);
                if ("no content" != shape)
                {
                    res.Remove("json");
                    res["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/octet-stream" };
                }
                if ("held as both" == shape)
                {
                    res["stream"] = body;
                }
                return res;
            };
            var res = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["auth"] = new Dictionary<string, object?> { ["active"] = false },
                ["base"] = "http://direct.test/api",
                ["allow"] = new Dictionary<string, object?> { ["op"] = new List<object?> { "direct" } },
                // A cache would read the answer itself.
                ["feature"] = new Dictionary<string, object?>
                {
                    ["cache"] = new Dictionary<string, object?> { ["active"] = false },
                },
                ["system"] = new Dictionary<string, object?> { ["fetch"] = fetch },
            })).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
            Assert.True(Equals(true, res["ok"]), shape + ": " + res.GetValueOrDefault("err"));
            shapes[shape] = body.Count;
        }
        Assert.Equal(new Dictionary<string, int>
        {
            ["no content"] = 1,
            ["a stream"] = 1,
            ["held as both"] = 1,
        }, shapes);
    }

    [Fact]
    public void DoneCleanedExplainKeepsTheBodySizeNeverASensitiveField()
    {
        const string field = "CANARY-PW-j4k8m2n6p0";
        object? sent = null;
        var (client, _) = PlClient(null);
        var utility = UtilWith(client, (_, _, fd) =>
        {
            sent = fd.TryGetValue("body", out var b) ? b : null;
            return Fh.Response(200, null, null);
        });
        var ctx = PlCtx(client, utility, new Dictionary<string, object?>
        {
            ["explain"] = new Dictionary<string, object?>(),
        });
        var spec = ReqSpec();
        spec.Method = "POST";
        spec.Body = new Dictionary<string, object?> { ["password"] = field, ["title"] = "t" };
        ctx.Spec = spec;
        utility.MakeRequest(ctx);
        var explain = ctx.Ctrl.Explain!;
        explain["spec"] = spec;
        ctx.Result = new Result(new Dictionary<string, object?> { ["ok"] = true });
        utility.Done(ctx);
        var body = Assert.IsType<string>(sent);
        Assert.Contains(field, body);
        Assert.DoesNotContain(field, StructUtils.Jsonify(explain));
        var fetchdef = (Dictionary<string, object?>)explain["fetchdef"]!;
        Assert.Equal(body.Length, fetchdef["bodySize"]);
        Assert.False(fetchdef.ContainsKey("body"), "expected no body in the fetch definition");
        Assert.Equal("POST", fetchdef["method"]);
    }

    // --- PrepareBody -----------------------------------------------------------

    private static Dictionary<string, object?> Arg(string kind, string name, string orig) =>
        new() { ["name"] = name, ["orig"] = orig, ["kind"] = kind };

    // The point is what the generated config holds for an update whose definition
    // declares no body.
    private static Spec UndeclaredBodySpec(Dictionary<string, object?> data, Dictionary<string, object?>? call = null)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Op = new Operation(new Dictionary<string, object?> { ["name"] = "update", ["input"] = "data" });
        ctx.Point = new Dictionary<string, object?>
        {
            ["method"] = "PUT",
            ["parts"] = new List<object?> { "thing", "{id}", "seen" },
            ["params"] = new List<object?> { "id" },
            ["args"] = new Dictionary<string, object?>
            {
                ["params"] = new List<object?> { Arg("param", "id", "id") },
                ["header"] = new List<object?> { Arg("header", "trace", "X-Trace") },
                ["query"] = new List<object?> { Arg("query", "full", "full") },
                ["path"] = new List<object?> { new Dictionary<string, object?> { ["name"] = "id" } },
            },
            ["transform"] = new Dictionary<string, object?> { ["req"] = "`reqdata`", ["res"] = "`body`" },
            ["body"] = new Dictionary<string, object?> { ["kind"] = "none" },
        };
        ctx.Reqdata = data;
        ctx.Ctrl!.Headers = call;
        ctx.Spec = ReqSpec();
        ctx.Spec.Method = "PUT";
        ctx.Spec.Headers = OwnHeaders(call);
        ctx.Spec.Params = utility.PrepareParams(ctx);
        ctx.Spec.Body = utility.PrepareBody(ctx);
        utility.MakeFetchDef(ctx);
        return ctx.Spec;
    }

    // The call's own headers, or else the client's.
    private static Dictionary<string, object?> OwnHeaders(Dictionary<string, object?>? call = null) =>
        new(call ?? new Dictionary<string, object?> { ["content-type"] = "application/json" });

    [Fact]
    public void PrepareBodyUndeclaredSendsTheArgumentsWithoutOne()
    {
        var spec = UndeclaredBodySpec(new Dictionary<string, object?>
        {
            ["id"] = "t1", ["trace"] = "a1", ["full"] = true,
        });
        Assert.Null(spec.Body);
        Assert.Empty(spec.Headers);
        Assert.Equal(new Dictionary<string, object?> { ["id"] = "t1" }, spec.Params);
    }

    [Fact]
    public void PrepareBodyWithoutOneTheContentTypeACallPassesItselfStays()
    {
        var spec = UndeclaredBodySpec(new Dictionary<string, object?> { ["id"] = "t1" },
            new Dictionary<string, object?> { ["Content-Type"] = "text/plain" });
        Assert.Null(spec.Body);
        Assert.Equal(new Dictionary<string, object?> { ["Content-Type"] = "text/plain" }, spec.Headers);
    }

    [Fact]
    public void PrepareBodyUndeclaredIsSentForANameBeyondTheArguments()
    {
        var spec = UndeclaredBodySpec(new Dictionary<string, object?>
        {
            ["id"] = "t1", ["trace"] = "a1", ["note"] = "n",
        });
        Assert.Equal(new Dictionary<string, object?> { ["note"] = "n" }, Assert.IsType<Dictionary<string, object?>>(spec.Body));
        Assert.Equal(new Dictionary<string, object?> { ["content-type"] = "application/json" }, spec.Headers);
    }

    // --- MakeFetchDef ----------------------------------------------------------

    private static Dictionary<string, object?> SentHeaders(string method, object? body = null,
        Dictionary<string, object?>? call = null)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Ctrl!.Headers = call;
        ctx.Spec = ReqSpec();
        ctx.Spec.Method = method;
        ctx.Spec.Body = body;
        ctx.Spec.Headers = OwnHeaders(call);
        return Assert.IsType<Dictionary<string, object?>>(utility.MakeFetchDef(ctx)["headers"]);
    }

    [Theory]
    [InlineData("POST")]
    [InlineData("PUT")]
    [InlineData("PATCH")]
    [InlineData("DELETE")]
    public void MakeFetchDefWriteOrDeleteWithoutABodyStatesNoContentType(string method)
    {
        Assert.Empty(SentHeaders(method));
    }

    [Fact]
    public void MakeFetchDefDeleteWithoutABodyKeepsTheContentTypeItsCallPasses()
    {
        var own = new Dictionary<string, object?> { ["Content-Type"] = "text/plain" };
        Assert.Equal(own, SentHeaders("DELETE", null, own));
    }

    [Fact]
    public void MakeFetchDefDeleteWithABodyKeepsThatOfTheClientAsAGetOrAHeadDoesWithoutOne()
    {
        Assert.Equal(OwnHeaders(), SentHeaders("DELETE", new Dictionary<string, object?> { ["x"] = 1 }));
        Assert.Equal(OwnHeaders(), SentHeaders("GET"));
        Assert.Equal(OwnHeaders(), SentHeaders("HEAD"));
    }

    // --- MakeUrl ---------------------------------------------------------------

    // With no origin in the base, a path that starts with // names a host.
    [Theory]
    [InlineData("http://h", "/v1//a", "http://h/v1//a")]
    [InlineData("http://h", "//other.test/a", "http://h//other.test/a")]
    [InlineData("", "//other.test/a", "/other.test/a")]
    public void MakeUrlFollowedLinkIsSentAsWrittenAndNamesNoHost(string at, string path, string url)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = new Spec(new Dictionary<string, object?> { ["base"] = at, ["path"] = path });
        ctx.Spec.Followed = true;
        ctx.Result = new Result(new Dictionary<string, object?>());
        Assert.Equal(url, utility.MakeUrl(ctx));
    }

    [Theory]
    [InlineData("/x?page=2", null, null, "http://h/x?page=2")]
    [InlineData("/x?page=2", "size", 5, "http://h/x?page=2&size=5")]
    [InlineData("/x?page=2", "api_key", "KEY01", "http://h/x?page=2&api_key=KEY01")]
    [InlineData("/x?page=2#top", "size", 5, "http://h/x?page=2&size=5#top")]
    [InlineData("/x?", "size", 5, "http://h/x?size=5")]
    [InlineData("/x/?next=https://a/b", null, null, "http://h/x/?next=https://a/b")]
    [InlineData("/x/{id}?user={id}", null, null, "http://h/x/u1?user=u1")]
    [InlineData("/x?user={name}", null, null, "url_param_missing")]
    public void MakeUrlTheParametersFollowTheQueryAPathHolds(string path, string? name, object? value, string want)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        var query = new Dictionary<string, object?>();
        if (null != name) query[name] = value;
        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://h", ["path"] = path, ["query"] = query,
            ["params"] = new Dictionary<string, object?> { ["id"] = "u1" },
        });
        ctx.Spec.AuthQuery.Add("api_key");
        ctx.Result = new Result(new Dictionary<string, object?>());
        var url = "";
        var code = ErrCode(() => url = utility.MakeUrl(ctx));
        Assert.Equal(want, "" == code ? url : code);
        Assert.False(ctx.Result.Resmatch?.ContainsKey("api_key") ?? false);
    }

    // --- Done / MakeError -------------------------------------------------------

    [Fact]
    public void DoneReturnsResdataOnSuccess()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Result = new Result(new Dictionary<string, object?>
        {
            ["ok"] = true,
            ["resdata"] = new Dictionary<string, object?> { ["id"] = "i1" },
        });
        var result = utility.Done(ctx);
        var om = result as Dictionary<string, object?>;
        Assert.True(om != null && Equals(om["id"], "i1"),
            $"expected resdata, got {result}");
    }

    [Fact]
    public void DoneErrorsWhenNotOk()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Result = new Result(new Dictionary<string, object?> { ["ok"] = false });
        Assert.ThrowsAny<Exception>(() => utility.Done(ctx));
    }

    [Fact]
    public void MakeErrorReturnsResdataWhenThrowFalse()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Ctrl.Throw = false;
        ctx.Result = new Result(new Dictionary<string, object?>
        {
            ["ok"] = false,
            ["resdata"] = "fallback",
        });
        var result = utility.MakeError(ctx, ctx.MakeError("test_code", "test message"));
        Assert.Equal("fallback", result);
    }

    [Fact]
    public void MakeErrorRecordsToCtrlExplain()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, new Dictionary<string, object?>
        {
            ["explain"] = new Dictionary<string, object?>(),
        });
        ctx.Ctrl.Throw = false;
        ctx.Result = new Result(new Dictionary<string, object?> { ["ok"] = false });
        utility.MakeError(ctx, ctx.MakeError("x", "x"));
        Assert.True(ctx.Ctrl.Explain!.ContainsKey("err"),
            "expected explain.err recorded");
    }

    // --- FeatureAdd ----------------------------------------------------------

    [Fact]
    public void FeatureAddAppendsByDefault()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        var start = client.Features.Count;
        var f = new BaseFeature();
        utility.FeatureAdd(ctx, f);
        Assert.Equal(start + 1, client.Features.Count);
        Assert.Same(f, client.Features[^1]);
    }

    [Fact]
    public void FeatureAddOrderingBeforeAfterReplace()
    {
        static BaseFeature Named(string name)
        {
            return new BaseFeature { Name = name };
        }

        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        client.Features = new List<BaseFeature>();

        string Names() => string.Join(",", client.Features.Select(ef => ef.GetName()));

        utility.FeatureAdd(ctx, Named("a"));
        utility.FeatureAdd(ctx, Named("b"));
        Assert.Equal("a,b", Names());

        var before = Named("z1");
        before.AddOpts = new Dictionary<string, object?> { ["__before__"] = "b" };
        utility.FeatureAdd(ctx, before);
        Assert.Equal("a,z1,b", Names());

        var after = Named("z2");
        after.AddOpts = new Dictionary<string, object?> { ["__after__"] = "a" };
        utility.FeatureAdd(ctx, after);
        Assert.Equal("a,z2,z1,b", Names());

        var repl = Named("z3");
        repl.AddOpts = new Dictionary<string, object?> { ["__replace__"] = "z1" };
        utility.FeatureAdd(ctx, repl);
        Assert.Equal("a,z2,z3,b", Names());

        // An ordering option naming no existing feature falls back to append.
        var miss = Named("z4");
        miss.AddOpts = new Dictionary<string, object?> { ["__before__"] = "missing" };
        utility.FeatureAdd(ctx, miss);
        Assert.Equal("a,z2,z3,b,z4", Names());
    }

    // --- PrepareAuth ----------------------------------------------------------

    private static Spec AuthSpec(Dictionary<string, object?>? headers)
    {
        return new Spec(new Dictionary<string, object?>
        {
            ["headers"] = headers ?? new Dictionary<string, object?>(),
            ["step"] = "s",
        });
    }

    // A first set of several schemes places each where the API declares it,
    // and takes no auth.prefix. xunit 2 has no runtime skip, so the skip is a
    // printed reason.
    private const string SeveralReason =
        "the first set of this SDK sends several schemes, each placed where the API declares it";

    private static bool Several([System.Runtime.CompilerServices.CallerMemberName] string test = "")
    {
        if (SdkOption.SetSchemes(TestRunner.Sets().FirstOrDefault()).Count <= 1) return false;
        Console.WriteLine("SKIP " + test + ": " + SeveralReason);
        return true;
    }

    // A client that signs leaves the credential to the hmac feature, so these
    // cases run on the scheme TestRunner.Keyed pins. xunit 2 has no runtime
    // skip, so where the API declares none the skip is a printed reason.
    private static Dictionary<string, object?>? AuthKeyed(Dictionary<string, object?> sdkopts,
        [System.Runtime.CompilerServices.CallerMemberName] string test = "")
    {
        var pinned = TestRunner.Keyed(sdkopts);
        if (null == pinned) Console.WriteLine("SKIP " + test + ": " + TestRunner.Unkeyed);
        return pinned;
    }

    private static object? AuthScheme(Dictionary<string, object?> sdkopts) =>
        (sdkopts.GetValueOrDefault("auth") as Dictionary<string, object?>)?.GetValueOrDefault("scheme");

    // The scheme decides what goes out: a key or a token as it is, HTTP
    // Basic the user and password joined and base64-encoded (RFC 7617).
    private static bool Basic(Dictionary<string, object?>? sdkopts) =>
        "basic".Equals(StructUtils.GetProp(TestRunner.SchemeOf(TestRunner.AtPath(sdkopts)), "kind"));

    private static string Sent(Dictionary<string, object?>? sdkopts, string key, string? pass = null) =>
        Basic(sdkopts) ? Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(key + ":" + (pass ?? ""))) : key;

    // The credential the first scheme binds, with auth options of the test's own.
    private static Dictionary<string, object?> AuthOpts(object? key, Dictionary<string, object?> auth,
        object? pass = null)
    {
        var opts = TestRunner.Credential(key, pass);
        opts["auth"] = auth;
        return opts;
    }

    // The credential on the request after the auth step, over one already there.
    private static object? PlacedOver(Dictionary<string, object?> sdkopts, AuthCredential? cred)
    {
        var (client, utility) = PlClient(sdkopts);
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = AuthCredential.Seed(cred);
        utility.PrepareAuth(ctx);
        return AuthCredential.Actual(ctx.Spec!, cred);
    }

    // Where no credential is placed, what holds the scheme's name is the caller's and goes out.
    private static object? Left(AuthCredential? cred) => null == cred ? null : cred.Pair + "stale";

    [Fact]
    public void PrepareAuthGuardsMissingSpec()
    {
        if (Several()) return;
        var (client, utility) = PlClient(TestRunner.Credential("K"));
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = null;
        Assert.Equal("auth_no_spec", ErrCode(() => utility.PrepareAuth(ctx)));
    }

    [Fact]
    public void PrepareAuthCredentialWithPrefixSpaceJoined()
    {
        if (Several()) return;
        var sdkopts = AuthKeyed(AuthOpts("K", new Dictionary<string, object?> { ["prefix"] = "Bearer" }));
        if (null == sdkopts) return;
        var cred = AuthCredential.Discover(AuthScheme(sdkopts));
        var (client, utility) = PlClient(sdkopts);
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = AuthSpec(null);
        utility.PrepareAuth(ctx);
        Assert.Equal(AuthCredential.Expected(cred, "Bearer", Sent(sdkopts, "K")),
            AuthCredential.Actual(ctx.Spec!, cred));
    }

    [Fact]
    public void PrepareAuthRawCredentialEmptyPrefixAsIs()
    {
        if (Several()) return;
        var sdkopts = AuthKeyed(AuthOpts("K", new Dictionary<string, object?> { ["prefix"] = "" }));
        if (null == sdkopts) return;
        var cred = AuthCredential.Discover(AuthScheme(sdkopts));
        var (client, utility) = PlClient(sdkopts);
        var ctx = PlCtx(client, utility, null);
        ctx.Spec = AuthSpec(null);
        utility.PrepareAuth(ctx);
        Assert.Equal(AuthCredential.Expected(cred, "", Sent(sdkopts, "K")),
            AuthCredential.Actual(ctx.Spec!, cred));
    }

    [Fact]
    public void PrepareAuthEmptyCredentialPlacesNone()
    {
        if (Several()) return;
        var sdkopts = AuthKeyed(AuthOpts("", new Dictionary<string, object?> { ["prefix"] = "Bearer" }));
        if (null == sdkopts) return;
        var cred = AuthCredential.Discover(AuthScheme(sdkopts));
        Assert.Equal(Left(cred), PlacedOver(sdkopts, cred));
    }

    [Fact]
    public void PrepareAuthMissingCredentialPlacesNone()
    {
        if (Several()) return;
        var sdkopts = AuthKeyed(new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["prefix"] = "Bearer" },
        });
        if (null == sdkopts) return;
        var cred = AuthCredential.Discover(AuthScheme(sdkopts));
        var options = PlClient(sdkopts).Item1.Options();
        if (TestRunner.SlotIds(TestRunner.SchemeOf(TestRunner.AtPath(sdkopts)))
            .Any(id => SdkOption.Walk(options, SdkOption.Path(id)) is string v && "" != v))
        {
            // SDK options carry a configured credential; case not reproducible here.
            return;
        }
        Assert.Equal(Left(cred), PlacedOver(sdkopts, cred));
    }

    [Fact]
    public void PrepareAuthAuthOffPlacesNoCredential()
    {
        if (Several()) return;
        var sdkopts = AuthKeyed(AuthOpts("K", new Dictionary<string, object?> { ["active"] = false }));
        if (null == sdkopts) return;
        var cred = AuthCredential.Discover(AuthScheme(sdkopts));
        Assert.Equal(Left(cred), PlacedOver(sdkopts, cred));
    }

    // A header's name has no case, the header that holds the cookies included; a
    // cookie's and a query parameter's name has one. A query argument gives way.
    [Fact]
    public void PrepareAuthReplacesTheCallersCredentialAndWhatACallPassesStays()
    {
        if (Several()) return;
        var sdkopts = AuthKeyed(AuthOpts("K", new Dictionary<string, object?> { ["prefix"] = "" }));
        if (null == sdkopts) return;
        var cred = AuthCredential.Discover(AuthScheme(sdkopts));
        if (null == cred) return;
        var kind = "" != cred.Pair ? "cookie" : "query" == cred.Bag ? "query" : "header";
        var name = "" == cred.Pair ? cred.Name : cred.Pair[..^1];
        var upper = name.ToUpperInvariant();
        if (upper == name) upper = name.ToLowerInvariant();
        var seeded = kind switch
        {
            "header" => new Dictionary<string, object?> { ["x-other"] = "1", [upper] = "stale" },
            "cookie" => new Dictionary<string, object?> { ["Cookie"] = "other=1; " + upper + "=2; " + name + "=stale" },
            _ => new Dictionary<string, object?> { ["other"] = "1", [upper] = "2", [name] = "stale" },
        };
        var wanted = kind switch
        {
            "header" => new Dictionary<string, object?> { ["x-other"] = "1", [name] = Sent(sdkopts, "K") },
            "cookie" => new Dictionary<string, object?> { ["cookie"] = "other=1; " + upper + "=2; " + name + "=K" },
            _ => new Dictionary<string, object?> { ["other"] = "1", [upper] = "2", [name] = "K" },
        };
        foreach (var passed in new[] { false, true })
        {
            var (client, utility) = PlClient(sdkopts);
            var ctx = PlCtx(client, utility, null);
            ctx.Spec = AuthSpec(null);
            ctx.Point = new Dictionary<string, object?>
            {
                ["args"] = new Dictionary<string, object?>
                {
                    [kind] = new List<object?> { new Dictionary<string, object?> { ["name"] = "own", ["orig"] = name } },
                },
            };
            ctx.Reqmatch = new Dictionary<string, object?>();
            if (passed) ctx.Reqmatch["own"] = "stale";
            var bag = cred.Container(ctx.Spec);
            foreach (var kv in seeded) bag[kv.Key] = kv.Value;
            utility.PrepareAuth(ctx);
            Assert.Equal(passed && "query" != kind ? seeded : wanted, bag);
        }
    }

    // HTTP Basic joins the user with a password, which may be empty (RFC 7617):
    // Lob documents its key as the user with a blank password.
    [Fact]
    public void PrepareAuthBasicSendsTheUserWithABlankPassword()
    {
        if (Several()) return;
        if (!Basic(null)) return;
        var cred = AuthCredential.Discover(null);
        Assert.True(null != cred && "headers" == cred.Bag && "" == cred.Pair,
            "the probe found no HTTP Basic credential in a header, where this SDK's first scheme is HTTP Basic: " + cred);
        object? Placed(string key, string? pass) =>
            PlacedOver(AuthOpts(key, new Dictionary<string, object?> { ["prefix"] = "Basic" }, pass), cred);
        Assert.Equal("Basic " + Sent(null, "K", "S"), Placed("K", "S"));
        Assert.Equal("Basic " + Sent(null, "K"), Placed("K", null));
        Assert.Equal("Basic " + Sent(null, "K"), Placed("K", ""));
        Assert.Equal(Left(cred), Placed("", "S"));
    }

    // --- a transform that is one path -----------------------------------------

    private static readonly Dictionary<string, string> PlMethods = new()
    {
        ["load"] = "GET",
        ["create"] = "POST",
        ["update"] = "PUT",
        ["patch"] = "PATCH",
        ["remove"] = "DELETE",
    };

    private static Dictionary<string, object?> PlRecord() => new()
    {
        ["id"] = "item0",
        ["b"] = new List<object?> { 1L, new Dictionary<string, object?> { ["x"] = null } },
        ["a"] = 2.5,
    };

    private static void PlChange(object? record)
    {
        var held = (Dictionary<string, object?>)record!;
        held["id"] = "changed";
        ((Dictionary<string, object?>)((List<object?>)held["b"]!)[1]!)["x"] = "changed";
    }

    private static string Shown(object? val) => StructUtils.Jsonify(val, 0);

    // A client whose every operation takes the test's transform and answer. Its
    // hooks are the test's alone, so that no feature of the project takes a part.
    private sealed class Driven
    {
        public readonly List<string> Sent = new();
        public Dictionary<string, object?> Asked = new();
        public Context? Ctx;
        public Action<Context, string> Hook = (_, _) => { };
        public readonly ProjectNameSDK Client;

        public Driven(object res, bool clean, Dictionary<string, object?>? on = null)
        {
            static Dictionary<string, object?> Off() => new() { ["active"] = false };
            var feature = new Dictionary<string, object?> { ["retry"] = Off(), ["cache"] = Off() };
            foreach (var (name, options) in on ?? new())
            {
                feature[name] = options;
            }
            Func<string, Dictionary<string, object?>, object?> fetch = (_, fetchdef) =>
            {
                Asked = fetchdef;
                Sent.Add(fetchdef.GetValueOrDefault("body") as string ?? "");
                return new Dictionary<string, object?>
                {
                    ["status"] = 200,
                    ["statusText"] = "OK",
                    ["headers"] = new Dictionary<string, object?>(),
                    ["json"] = (Func<object?>)(() => new Dictionary<string, object?> { ["items"] = PlRecord() }),
                };
            };
            Client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["base"] = "http://h",
                ["auth"] = Off(),
                ["clean"] = new Dictionary<string, object?> { ["active"] = clean },
                ["feature"] = feature,
                ["system"] = new Dictionary<string, object?> { ["fetch"] = fetch },
            }));
            Client.GetRootCtx().Utility!.FeatureHook = (ctx, name) =>
            {
                if ("PrePoint" == name)
                {
                    Ctx = ctx;
                    ctx.Out["point"] = new Dictionary<string, object?>
                    {
                        ["method"] = PlMethods[ctx.Op!.Name],
                        ["parts"] = new List<object?> { "a" },
                        ["params"] = new List<object?>(),
                        ["args"] = new Dictionary<string, object?>(),
                        ["transform"] = new Dictionary<string, object?> { ["req"] = "`reqdata`", ["res"] = res },
                    };
                }
                Hook(ctx, name);
            };
        }

        public static object? Call(ProjectNameEntityBase ent, string op, Dictionary<string, object?>? arg,
            Dictionary<string, object?>? ctrl = null) => op switch
        {
            "load" => ent.Load(arg, ctrl),
            "create" => ent.Create(arg, ctrl),
            "update" => ent.Update(arg, ctrl),
            "patch" => ent.Patch(arg, ctrl),
            _ => ent.Remove(arg, ctrl),
        };

        // The first entity that has the operation, once it has run it, or null.
        public ProjectNameEntityBase? Run(string op, Dictionary<string, object?>? arg,
            Dictionary<string, object?>? ctrl = null)
        {
            foreach (var ent in PlEntities(Client).OfType<ProjectNameEntityBase>())
            {
                Ctx = null;
                try
                {
                    Call(ent, op, arg, ctrl);
                }
                catch (Exception) when (null == Ctx)
                {
                }
                if (null != Ctx)
                {
                    return ent;
                }
            }
            Console.WriteLine("skip: this SDK has no entity with a " + op);
            return null;
        }
    }

    [Fact]
    public void OnePathAnEntityHoldsTheRecordItselfAndHandsOutCopies()
    {
        foreach (var op in PlMethods.Keys)
        {
            var run = new Driven("`body.items`", true);
            if (run.Run(op, new Dictionary<string, object?>()) is not { } ent) continue;
            PlChange(ent.Data());
            Assert.True(Shown(PlRecord()) == Shown(ent.Data()), op + ": a change to what Data gave reached the entity");
            var items = StructUtils.GetProp(run.Ctx!.Result!.Body, "items");
            Assert.Same(items, run.Ctx.Result.Resdata);
            PlChange(items);
            Assert.True("changed".Equals(StructUtils.GetProp(ent.Data(), "id")), op + ": the record was copied");
        }
    }

    [Fact]
    public void OnePathThatLeadsNowhereGivesNothingAndAMapIsShaped()
    {
        var shape = new Dictionary<string, object?> { ["id"] = "`body.items.id`", ["none"] = "`body.nope`" };
        foreach (var (res, want) in new (object, object?)[]
        {
            ("`body.nope`", null), ("`body.items.b.1.x`", null), ("`body.items.id`", "item0"),
            (shape, new Dictionary<string, object?> { ["id"] = "item0" }),
        })
        {
            var run = new Driven(res, true);
            if (run.Run("load", null) == null) return;
            Assert.Equal(Shown(want), Shown(run.Ctx!.Result!.Resdata));
        }
    }

    [Fact]
    public void OnePathABodyIsACopyWhichAHookMayWriteInto()
    {
        static Dictionary<string, object?> Made() => new()
        {
            ["name"] = "n",
            ["list"] = new List<object?> { new Dictionary<string, object?> { ["n"] = 1.5 } },
            ["none"] = null,
        };
        foreach (var op in new[] { "create", "update", "patch" })
        {
            var run = new Driven("`body.items`", true);
            var data = Made();
            if (run.Run(op, data) == null) continue;
            run.Hook = (ctx, name) =>
            {
                if ("PreRequest" != name) return;
                var body = (Dictionary<string, object?>)ctx.Spec!.Body!;
                body["name"] = "hook";
                ((Dictionary<string, object?>)((List<object?>)body["list"]!)[0]!)["n"] = "hook";
            };
            run.Run(op, data);
            Assert.Equal(new[]
            {
                "{\"list\":[{\"n\":1.5}],\"name\":\"n\",\"none\":null}",
                "{\"list\":[{\"n\":\"hook\"}],\"name\":\"hook\",\"none\":null}",
            }, run.Sent);
            Assert.True(Shown(Made()) == Shown(data), op + ": a hook changed the data of the caller");
        }
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void OnePathAnExplainRecordHoldsDataOfItsOwnWithCleanOffToo(bool clean)
    {
        var explain = new Dictionary<string, object?>();
        var ent = new Driven("`body.items`", clean).Run("load", null,
            new Dictionary<string, object?> { ["explain"] = explain });
        if (ent == null) return;
        var held = explain["result"];
        var body = held is Result live ? live.Body : StructUtils.GetProp(held, "body");
        var resdata = held is Result same ? same.Resdata : StructUtils.GetProp(held, "resdata");
        foreach (var record in new[] { StructUtils.GetProp(body, "items"), resdata })
        {
            Assert.Equal(Shown(PlRecord()), Shown(record));
            PlChange(record);
        }
        Assert.True(Shown(PlRecord()) == Shown(ent.Data()), "a change to the record reached the entity");
    }

    // The cache then needs no reading of its own for a miss.
    [Theory]
    [InlineData("{\"id\":\"item0\"}")]
    [InlineData("")]
    public async Task AnAnswerOfTheSdksOwnTransportHoldsWhatItReadOfItsText(string text)
    {
        var (bse, left) = HeldOpen("Content-Type: application/json\r\nContent-Length: " + text.Length +
            "\r\nConnection: close\r\n", System.Text.Encoding.UTF8.GetBytes(text));
        var client = Plain(bse);
        var utility = client.GetUtility();
        var res = (Dictionary<string, object?>)utility.Fetcher(PlCtx(client, utility, null), bse,
            new Dictionary<string, object?> { ["method"] = "GET", ["headers"] = new Dictionary<string, object?>() })!;
        Assert.True(SdkUtility.TextJson.Unread(res), "the text is to be read again");
        Assert.Equal(Shown(SdkUtility.ReadJson(text)), Shown(((Func<object?>)res["json"]!)()));
        Assert.False(SdkUtility.TextJson.Unread(res), "a value that was taken may have changed");
        await left;
    }

    // --- a value that holds itself ----------------------------------------------

    private static Dictionary<string, object?> RingMap()
    {
        var one = new Dictionary<string, object?> { ["list"] = new List<object?> { 1 } };
        one["self"] = one;
        return one;
    }

    // A value a number of levels deep, and how deep one is.
    private static object? Nested(int levels)
    {
        object? held = "end";
        for (var i = 0; i < levels; i++)
        {
            held = new Dictionary<string, object?> { ["in"] = held };
        }
        return held;
    }

    private static int Levels(object? held)
    {
        var levels = 0;
        while (held is Dictionary<string, object?> map)
        {
            levels++;
            held = map.GetValueOrDefault("in");
        }
        return levels;
    }

    private static string NoText(string at) => NoText(at + ".self", "a circular reference");

    private static string NoForm(string at) =>
        "request_body_encode the value of \"" + at + "\" has no JSON form (a circular reference)";

    // What a client says of an option it refuses, less its own name.
    private static string RefusedOption(Action make)
    {
        try
        {
            make();
            return "";
        }
        catch (ProjectNameError err)
        {
            return err.Code + err.Message[err.Message.IndexOf(':')..];
        }
    }

    private static string Seeded(object? record) => RefusedOption(() =>
    {
        ProjectNameSDK.TestSDK(new()
        {
            ["entity"] = new Dictionary<string, object?>
            {
                ["thing"] = new Dictionary<string, object?> { ["a"] = record },
            },
        }, null);
    });

    private static string CircularOption(string at) =>
        "options_invalid: the " + at + ".self option is a circular reference";

    // For each operation this SDK has, the entity that has it, on a client whose
    // calls take an id in their path.
    private static IEnumerable<(Driven Driven, ProjectNameEntityBase Ent, string Op)> EachOperation()
    {
        foreach (var op in PlMethods.Keys)
        {
            var driven = new Driven("`body.items`", true) { Hook = ById };
            if (driven.Run(op, new() { ["id"] = "i1" }) is { } ent)
            {
                driven.Sent.Clear();
                yield return (driven, ent, op);
            }
        }
    }

    [Fact]
    public void AValueThatHoldsItselfAnEntityKeepsIt()
    {
        var client = ProjectNameSDK.TestSDK(null, null);
        if (PlAnEntity(client) is not { } ent)
        {
            Console.WriteLine("skip: this SDK has no entity");
            return;
        }
        var given = RingMap();
        foreach (var hold in new Func<object?, object?>[] { val => ent.Data(val), val => ent.Match(val) })
        {
            var handed = (Dictionary<string, object?>)hold(given)!;
            given["late"] = true;
            handed["mine"] = true;
            var again = (Dictionary<string, object?>)hold(null)!;
            given.Remove("late");
            Assert.Same(handed, handed["self"]);
            Assert.Same(again, again["self"]);
            Assert.Equal("list,self", string.Join(",", again.Keys.OrderBy(name => name, StringComparer.Ordinal)));
        }
        foreach (var made in PlEntities(client, given))
        {
            var held = (Dictionary<string, object?>)made.Match()!;
            Assert.Same(held, held["self"]);
        }
    }

    [Fact]
    public void AValueThatHoldsItselfACallThatWouldSendItIsRefusedByName()
    {
        static Dictionary<string, object?> With(string name) => new() { ["id"] = "i1", [name] = RingMap() };
        foreach (var (driven, ent, op) in EachOperation())
        {
            var data = (ProjectNameEntityBase)ent.Make();
            data.Data(With("id"));
            var match = (ProjectNameEntityBase)ent.Make();
            match.Match(With("id"));
            foreach (var (wanted, held, arg, headers) in
                new (string, ProjectNameEntityBase, Dictionary<string, object?>, Dictionary<string, object?>?)[]
                {
                    (op is "create" or "update" or "patch" ? NoForm("more.self") : NoText("more"), ent, With("more"), null),
                    (NoText("id"), ent, With("id"), null), (NoText("filter"), ent, With("filter"), null),
                    (NoText("trace"), ent, With("trace"), null), (NoText("sid"), ent, With("sid"), null),
                    (NoText("x-a"), ent, new() { ["id"] = "i1" }, new() { ["x-a"] = RingMap() }),
                    (NoText("id"), data, new(), null), (NoText("id"), match, new(), null),
                })
            {
                Assert.Equal(wanted, Refusal(Assert.ThrowsAny<ProjectNameError>(() =>
                {
                    Driven.Call(held, op, arg, new() { ["headers"] = headers });
                })));
            }
            Assert.Empty(driven.Sent);
        }
    }

    [Fact]
    public void AValueThatHoldsItselfACallThatDoesNotSendItSucceeds()
    {
        foreach (var (driven, ent, op) in EachOperation())
        {
            ent.Data(RingMap());
            ent.Match(RingMap());
            Driven.Call(ent, op, new() { ["id"] = "i1" });
            Assert.True(1 == driven.Sent.Count, op);
        }
    }

    [Fact]
    public void AValueThatHoldsItselfWhatIsWrittenOfItEnds()
    {
        foreach (var (driven, ent, op) in EachOperation())
        {
            var explain = new Dictionary<string, object?> { ["mine"] = RingMap(), ["all"] = Linked() };
            var failed = Assert.ThrowsAny<ProjectNameError>(() =>
            {
                Driven.Call(ent, op, new() { ["id"] = "i1", ["more"] = Linked() }, new() { ["explain"] = explain });
            });
            foreach (var written in new object?[] { failed.ToRecord(), explain, driven.Ctx!.ToRecord() })
            {
                Assert.True(StructUtils.Jsonify(written, 0).Contains("circular"), op);
            }
            Assert.True(failed.ToString().Contains("circular"), op);
        }
    }

    [Fact]
    public void AValueThatHoldsItselfARawRequestThatWouldSendItIsRefusedByName()
    {
        static Dictionary<string, object?> Held(string name) => new() { [name] = RingMap() };
        var driven = new Driven("`body.items`", true);
        foreach (var (wanted, args) in new (string, Dictionary<string, object?>)[]
        {
            (NoForm("self"), new() { ["path"] = "x", ["method"] = "POST", ["body"] = RingMap() }),
            (NoText("q"), new() { ["path"] = "x", ["query"] = Held("q") }),
            (NoText("v"), new() { ["path"] = "x/{v}", ["params"] = Held("v") }),
            (NoText("h"), new() { ["path"] = "x", ["headers"] = Held("h") }),
            (NoText("h"), new() { ["path"] = "x", ["ctrl"] = new Dictionary<string, object?> { ["headers"] = Held("h") } }),
        })
        {
            Assert.Equal(wanted, Refusal(driven.Client.Direct(args)["err"]));
            Assert.Equal(wanted, Refusal(Assert.ThrowsAny<ProjectNameError>(() => { driven.Client.Prepare(args); })));
        }
        Assert.Equal(NoForm("variables.v.self"),
            Refusal(driven.Client.Graphql("query($v: V) { a(v: $v) }", Held("v"))["err"]));
        Assert.Empty(driven.Sent);
    }

    [Fact]
    public void AValueThatHoldsItselfAnOptionIsRefusedByName()
    {
        static Dictionary<string, object?> Mine() => new() { ["name"] = "mine", ["held"] = RingMap() };
        var feature = SdkOption.Path("feature");
        var cases = new List<(string At, string Place, object? Given)>
        {
            (feature + ".mine.held", feature, new Dictionary<string, object?> { ["mine"] = Mine() }),
            (feature + ".0.held", feature, new List<object?> { Mine() }),
        };
        cases.AddRange(SdkOption.ENTRIES.Select(entry => (entry.Path, entry.Path, (object?)RingMap())));
        foreach (var (at, place, given) in cases)
        {
            var opts = new Dictionary<string, object?>();
            TestRunner.Place(opts, place, given);
            Assert.Equal(CircularOption(at), RefusedOption(() => { _ = new ProjectNameSDK(opts); }));
        }
    }

    [Fact]
    public void AValueThatHoldsItselfASeedIsRefusedByName()
    {
        Assert.Equal(CircularOption(SdkOption.FeaturePath("test", "entity") + ".thing.a"), Seeded(RingMap()));
    }

    // .NET's JSON writer, and so a body, goes no deeper than 64.
    [Fact]
    public void AValueThatHoldsItself200LevelsWorkEverywhere()
    {
        var given = new Dictionary<string, object?> { ["id"] = "i1", ["deep"] = Nested(200) };
        Assert.Equal("", Seeded(given));
        var driven = new Driven("`body.items`", true);
        foreach (var ent in PlEntities(driven.Client, given))
        {
            foreach (var held in new[] { ent.Match(), ent.Match(given), ent.Data(given) })
            {
                Assert.Equal(200, Levels(StructUtils.GetProp(held, "deep")));
            }
        }
        given["deep"] = Nested(60);
        if (driven.Run("create", given) != null)
        {
            Assert.Equal(61, driven.Sent[0].Split("{\"in\":").Length);
        }
    }

    // --- event stream ---------------------------------------------------------

    private const string EventType = "text/event-stream";
    private const string EventText = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n";

    // What the SDK's own transport makes of this answer.
    private static Dictionary<string, object?> Answer(int status, string type, string text, object? json = null) =>
        new()
        {
            ["status"] = status,
            ["statusText"] = 400 <= status ? "ERR" : "OK",
            ["headers"] = new Dictionary<string, object?> { ["content-type"] = type },
            ["json"] = (Func<object?>)(() => json),
            ["body"] = text,
            ["unreadable"] = json == null && "" != text,
        };

    private static Dictionary<string, object?> Thing() => new() { ["id"] = "e1" };

    private static ProjectNameSDK Answering(Dictionary<string, object?> answer,
        Dictionary<string, object?>? sdkopts = null)
    {
        FetcherFunc fetcher = (_, _, _) => answer;
        var opts = new Dictionary<string, object?>
        {
            ["base"] = "http://h",
            ["auth"] = new Dictionary<string, object?> { ["active"] = false },
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        };
        foreach (var kv in sdkopts ?? new())
        {
            opts[kv.Key] = kv.Value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(opts));
    }

    // One operation through the pipeline's own steps, whose request is answered so.
    private static Context Answered(string opname, Dictionary<string, object?> answer,
        Dictionary<string, object?>? sdkopts = null)
    {
        var client = Answering(answer, sdkopts);
        var utility = client.GetUtility();
        var ctx = PlCtx(client, utility, null);
        ctx.Op = new Operation(new Dictionary<string, object?> { ["name"] = opname });
        ctx.Point = new Dictionary<string, object?>
        {
            ["response"] = new Dictionary<string, object?> { ["kind"] = "json", ["media"] = "application/json" },
            ["transform"] = new Dictionary<string, object?> { ["res"] = "`body.item`" },
        };
        ctx.Spec = ReqSpec();
        utility.MakeRequest(ctx);
        utility.MakeResponse(ctx);
        utility.MakeResult(ctx);
        return ctx;
    }

    private static void HasTextRecord(string text, object? record) =>
        Assert.Equal(new Dictionary<string, object?> { ["$body"] = text },
            Assert.IsType<Dictionary<string, object?>>(record));

    [Theory]
    [InlineData("load", EventType)]
    [InlineData("create", EventType + "; charset=utf-8")]
    [InlineData("update", "TEXT/Event-Stream")]
    [InlineData("patch", EventType + ";x=y")]
    [InlineData("remove", EventType)]
    public void EventStreamItsTextIsTheRecordWhichNoResponseTransformReads(string opname, string type)
    {
        var result = Answered(opname, Answer(200, type, EventText)).Result!;
        Assert.True(result.Ok, result.Err?.ToString());
        Assert.Equal(EventText, result.Text);
        HasTextRecord(EventText, result.Resdata);
    }

    [Fact]
    public void EventStreamAnEmptyOneIsAnEmptyTextAndA204HasNone()
    {
        var result = Answered("load", Answer(200, EventType, "")).Result!;
        Assert.True(result.Ok, result.Err?.ToString());
        HasTextRecord("", result.Resdata);
        result = Answered("load", Answer(204, EventType, "")).Result!;
        Assert.True(result.Ok, result.Err?.ToString());
        Assert.Null(result.Resdata);
    }

    // A server may send plain JSON under this type, which has always given its record.
    [Fact]
    public void EventStreamABodyThatIsOneJsonValueIsItsRecordNotAText()
    {
        var answer = Answer(200, EventType, "{\"item\": {\"id\": \"e1\"}}",
            new Dictionary<string, object?> { ["item"] = Thing() });
        Assert.Equal(Thing(), Assert.IsType<Dictionary<string, object?>>(Answered("load", answer).Result!.Resdata));
    }

    [Fact]
    public void EventStreamAStreamATransportHandsOverIsReadOnce()
    {
        var answer = Answer(200, EventType, "");
        answer["json"] = (Func<object?>)(() => throw new FormatException("read twice"));
        answer["body"] = new MemoryStream(System.Text.Encoding.UTF8.GetBytes(EventText));
        var result = Answered("load", answer).Result!;
        Assert.True(result.Ok, result.Err?.ToString());
        Assert.Equal(EventText, result.Text);
        HasTextRecord(EventText, result.Resdata);

        answer["body"] = new MemoryStream(System.Text.Encoding.UTF8.GetBytes("{\"item\": {\"id\": \"e1\"}}"));
        Assert.Equal(Thing(), Assert.IsType<Dictionary<string, object?>>(Answered("load", answer).Result!.Resdata));
    }

    [Theory]
    [InlineData("list", 200, EventType, "response_content_type")]
    [InlineData("load", 200, "text/html", "response_content_type")]
    [InlineData("load", 200, "text/plain", "response_content_type")]
    [InlineData("load", 401, EventType, "request_status")]
    public void EventStreamAListAnotherTypeAndAFailedStatusKeepTheirErrors(string opname, int status, string type,
        string code)
    {
        var result = Answered(opname, Answer(status, type, EventText)).Result!;
        Assert.False(result.Ok);
        Assert.Equal(code, Fh.ErrCode(result.Err));
        Assert.Contains("body: event: ping", result.Err!.Message);
    }

    [Fact]
    public void EventStreamIsHeldToLimitBuffer()
    {
        var bound = new Dictionary<string, object?>
        {
            ["limit"] = new Dictionary<string, object?> { ["buffer"] = 64 },
        };
        var kept = new string('x', 64);
        HasTextRecord(kept, Answered("load", Answer(200, EventType, kept), bound).Result!.Resdata);
        var refused = Answered("load", Answer(200, EventType, kept + "x"), bound).Result!;
        Assert.Equal("response_too_large", Fh.ErrCode(refused.Err));
    }

    // A server that sends one answer and, unless it closes at once, waits for
    // its client to go: its base URL, and whether the client went.
    private static (string Base, Task<bool> Left) HeldOpen(string head, byte[] sent, bool closes = false)
    {
        var listener = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        listener.Start();
        var left = Task.Run(() =>
        {
            using var conn = listener.AcceptTcpClient();
            listener.Stop();
            using var stream = conn.GetStream();
            stream.ReadTimeout = 5000;
            var asked = "";
            while (!asked.EndsWith("\r\n\r\n", StringComparison.Ordinal) && stream.ReadByte() is var b && 0 <= b)
            {
                asked += (char)b;
            }
            stream.Write(System.Text.Encoding.UTF8.GetBytes(
                "HTTP/1.1 200 X\r\nX-Asked: " + asked.Split(' ')[0] + "\r\n" + head + "\r\n"));
            stream.Write(sent);
            if (closes)
            {
                return false;
            }
            try
            {
                return stream.ReadByte() < 0;
            }
            catch (System.IO.IOException err)
            {
                return err.InnerException is not System.Net.Sockets.SocketException
                {
                    SocketErrorCode: System.Net.Sockets.SocketError.TimedOut,
                };
            }
        });
        return ("http://127.0.0.1:" + ((System.Net.IPEndPoint)listener.LocalEndpoint).Port, left);
    }

    // A live client that asks once and keeps no answer.
    private static ProjectNameSDK Plain(string bse, params (string Key, object? Value)[] more)
    {
        static Dictionary<string, object?> Off() => new() { ["active"] = false };
        var opts = new Dictionary<string, object?>
        {
            ["base"] = bse,
            ["auth"] = Off(),
            ["feature"] = new Dictionary<string, object?> { ["cache"] = Off(), ["retry"] = Off() },
        };
        foreach (var (key, value) in more)
        {
            opts[key] = value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(opts));
    }

    // The media types a call answers as text, and what its point declares: a
    // text of its own only in an SDK that has such an operation's reader.
    private static (string Type, string Kind)[] Texts() =>
        Plain("http://h").GetUtility().Codec.GetValueOrDefault("raw") == null
            ? new[] { (EventType, "json") }
            : new[] { (EventType, "json"), ("text/vtt", "raw") };

    // What the SDK's own transport and body step make of one answer, text
    // held to 64 bytes.
    private static Result TextRead(string bse, string kind)
    {
        var client = Plain(bse, ("limit", new Dictionary<string, object?> { ["buffer"] = 64 }));
        var utility = client.GetUtility();
        var ctx = PlCtx(client, utility, null);
        ctx.Op = new Operation(new Dictionary<string, object?> { ["name"] = "load" });
        ctx.Point = new Dictionary<string, object?>
        {
            ["response"] = new Dictionary<string, object?> { ["kind"] = kind },
        };
        ctx.Response = new Response((Dictionary<string, object?>)utility.Fetcher(ctx, bse,
            new Dictionary<string, object?> { ["method"] = "GET", ["headers"] = new Dictionary<string, object?>() })!);
        ctx.Result = new Result(new Dictionary<string, object?> { ["status"] = 200 });
        try
        {
            utility.ResultBody(ctx);
        }
        catch (ProjectNameError err)
        {
            ctx.Result.Err = err;
        }
        return ctx.Result;
    }

    private static byte[] Encoded(string form, string text)
    {
        var bytes = System.Text.Encoding.UTF8.GetBytes(text);
        using var packed = new System.IO.MemoryStream();
        using (System.IO.Stream to = form switch
        {
            "gzip" => new System.IO.Compression.GZipStream(packed, System.IO.Compression.CompressionMode.Compress),
            "deflate" => new System.IO.Compression.ZLibStream(packed, System.IO.Compression.CompressionMode.Compress),
            _ => new System.IO.BufferedStream(packed),
        })
        {
            to.Write(bytes);
        }
        return packed.ToArray();
    }

    // The server sends one byte past the bound, or a longer length alone.
    [Fact]
    public async Task ATextPastLimitBufferIsLetGoBeforeItsServerEndsIt()
    {
        var text = new string('x', 65);
        var packed = Encoded("gzip", text);
        var answers = new (string Head, byte[] Sent)[]
        {
            ("", Encoded("", text)),
            ("Transfer-Encoding: chunked\r\n", Encoded("", "41\r\n" + text + "\r\n")),
            ("Content-Length: 65\r\n", Array.Empty<byte>()),
            ("Content-Encoding: gzip\r\nContent-Length: " + (packed.Length + 1) + "\r\n", packed),
        };
        await Task.WhenAll(from media in Texts()
            from answer in answers
            select Task.Run(async () =>
            {
                var (bse, left) = HeldOpen("Content-Type: " + media.Type + "\r\n" + answer.Head, answer.Sent);
                Assert.Equal("response_too_large", Fh.ErrCode(TextRead(bse, media.Kind).Err));
                Assert.True(await left, media.Type + " " + answer.Head);
            }));
    }

    [Theory]
    [InlineData("", "identity")]
    [InlineData("gzip", "gzip")]
    [InlineData("deflate", "deflate")]
    public async Task ATextThatFitsLimitBufferArrivesWholePlainOrEncoded(string form, string encoding)
    {
        var fits = new string('y', 64);
        var sent = Encoded(form, fits);
        foreach (var (type, kind) in Texts())
        {
            var (bse, left) = HeldOpen("Content-Type: " + type + "\r\nContent-Encoding: " + encoding +
                "\r\nContent-Length: " + sent.Length + "\r\nConnection: close\r\n", sent);
            var result = TextRead(bse, kind);
            Assert.Null(result.Err);
            HasTextRecord(fits, result.Body);
            await left;
        }
    }

    // How a connection ends: the header that says where the body ends, what is
    // sent of it, and whether that is all.
    private sealed record Ending(string Form, string Head, byte[] Sent, bool Whole = false);

    private static Ending[] Endings(string text)
    {
        static byte[] Half(byte[] all) => all[..(all.Length / 2)];
        byte[] data = Encoded("", text), gzip = Encoded("gzip", text), deflate = Encoded("deflate", text);
        var size = data.Length.ToString("x", System.Globalization.CultureInfo.InvariantCulture);
        var chunk = Encoded("", size + "\r\n" + text + "\r\n");
        string length = "Content-Length: " + data.Length, chunked = "Transfer-Encoding: chunked";
        return new Ending[]
        {
            new("at its length", length, data, true),
            new("at its last chunk", chunked, chunk.Concat(Encoded("", "0\r\n\r\n")).ToArray(), true),
            new("with its gzip data", "Content-Encoding: gzip", gzip, true),
            new("with its deflate data", "Content-Encoding: deflate", deflate, true),
            new("short of its length", length, Half(data)),
            new("between two chunks", chunked, chunk),
            new("inside a chunk", chunked, Half(chunk)),
            new("inside its gzip data", "Content-Encoding: gzip", Half(gzip)),
            new("inside its deflate data", "Content-Encoding: deflate", Half(deflate)),
        };
    }

    [Fact]
    public void AnAnswerThatBreaksOffIsAnError()
    {
        var title = string.Concat(Enumerable.Repeat("one ", 100));
        var json = "{\"id\": \"mock01\", \"title\": \"" + title + "\"}";
        var lines = string.Concat(Enumerable.Repeat("data: one\n\n", 40));
        var kinds = from media in Texts() select (media.Type, media.Kind, Text: lines);
        foreach (var (type, kind, text) in kinds.Prepend(("application/json", "json", json)))
        {
            foreach (var ending in Endings(text))
            {
                // A compressed body that states no length and breaks off: HttpClient gives what came, without an error.
                if ("application/json" != type && ending.Form.StartsWith("inside its", StringComparison.Ordinal))
                {
                    continue;
                }
                var at = type + " that ends " + ending.Form;
                string Server() =>
                    HeldOpen("Content-Type: " + type + "\r\n" + ending.Head + "\r\nConnection: close\r\n",
                        ending.Sent, true).Base;
                var bse = Server();
                var client = Plain(bse);
                var utility = client.GetUtility();
                var ctx = PlCtx(client, utility, null);
                ctx.Point = new Dictionary<string, object?>
                {
                    ["response"] = new Dictionary<string, object?> { ["kind"] = kind },
                };
                ctx.Spec = ReqSpec();
                ctx.Spec.Base = bse;
                utility.MakeRequest(ctx);
                try
                {
                    utility.MakeResponse(ctx);
                }
                catch (ProjectNameError err)
                {
                    ctx.Result!.Err = err;
                }
                var (result, whole) = (ctx.Result!, ending.Whole);
                Assert.True(whole == (result.Err == null), at + ": " + result.Err);
                if (whole)
                {
                    Assert.True(result.Ok, at);
                    var record = Assert.IsType<Dictionary<string, object?>>(result.Body);
                    Assert.Equal("application/json" == type ? title : lines,
                        record["application/json" == type ? "title" : "$body"]);
                    continue;
                }
                var res = Plain(Server()).Direct(new Dictionary<string, object?> { ["path"] = "a" });
                Assert.True(res["ok"] is false && res["err"] is Exception, at + ": direct");
            }
        }
    }

    // A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
    [Theory]
    [InlineData("HEAD", "")]
    [InlineData("OPTIONS", "{\"id\":\"e1\"}")]
    [InlineData("PURGE", "{\"id\":\"e1\"}")]
    public void ADirectRequestGoesOutUnderItsOwnMethod(string method, string body)
    {
        var (bse, _) = HeldOpen("Content-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n",
            Encoded("", body), true);
        var client = Plain(bse, ("allow", new Dictionary<string, object?>
        {
            ["method"] = new List<object?> { "HEAD", "OPTIONS", "PURGE" },
        }));
        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "a", ["method"] = method });
        Assert.True(res["ok"] is true, method + ": " + res.GetValueOrDefault("err"));
        Assert.Equal(method, StructUtils.GetProp(res["headers"], "x-asked"));
        Assert.Equal("" == body ? null : "e1", StructUtils.GetProp(res["data"], "id"));

        var refused = client.Direct(new Dictionary<string, object?> { ["path"] = "a", ["method"] = "TRACE" });
        var err = Assert.IsType<ProjectNameError>(refused["err"]);
        Assert.Equal("spec_method_allow", err.Code);
        Assert.Contains("\"HEAD,OPTIONS,PURGE\"", err.Message);
    }

    // As a supplied transport's body may.
    private sealed class Cut(Exception raised, Action read) : MemoryStream
    {
        public override int Read(byte[] buffer, int offset, int count)
        {
            read();
            throw raised;
        }
    }

    [Theory]
    [InlineData(false, "response_body_read")]
    [InlineData(true, "request_aborted")]
    public void ATextWhoseReadFailsIsAFailedReadOrACancelledCall(bool cancel, string code)
    {
        using var signal = new CancellationTokenSource();
        var cut = new IOException("the connection is gone");
        var client = Plain("http://h");
        var ctx = PlCtx(client, client.GetUtility(), new() { ["signal"] = signal.Token });
        var err = Assert.Throws<ProjectNameError>(() => SdkUtility.ReadText(ctx, new Response(new()
        {
            ["status"] = 200,
            ["headers"] = new Dictionary<string, object?>(),
            ["body"] = new Cut(cut, cancel ? signal.Cancel : () => { }),
        })));
        Assert.Equal(code, err.Code);
        Assert.Same(cancel ? null : cut, err.Cause);
    }

    [Fact]
    public void EventStreamACleanedCopyMasksASecretInItAndCallsItNoFile()
    {
        const string secret = "PIPELINE-STREAM-a1b2c3d4e5f6";
        var ctx = Answered("load", Answer(200, EventType, "data: " + secret + "\n\n"), new()
        {
            ["clean"] = new Dictionary<string, object?>
            {
                ["values"] = new List<object?> { secret },
                ["mask"] = "[redacted]",
            },
        });
        HasTextRecord("data: [redacted]\n\n", ctx.Utility!.Clean(ctx, ctx.Result!.Body));
    }

    [Fact]
    public void EventStreamDirectAnswersItsTextAsTheData()
    {
        static Dictionary<string, object?> Direct(Dictionary<string, object?> answer) =>
            Answering(answer).Direct(new Dictionary<string, object?>
            {
                ["method"] = "POST",
                ["path"] = "thing",
                ["body"] = new Dictionary<string, object?> { ["stream"] = true },
            });

        foreach (var text in new[] { EventText, "" })
        {
            var res = Direct(Answer(200, EventType + "; charset=utf-8", text));
            Assert.Equal(true, res["ok"]);
            Assert.Equal(text, res["data"]);
            Assert.Equal(text, res["text"]);
            Assert.False(res.ContainsKey("err"));
        }
        Assert.Equal(Thing(), Assert.IsType<Dictionary<string, object?>>(
            Direct(Answer(200, EventType, "{\"id\": \"e1\"}", Thing()))["data"]));
        foreach (var (status, type, code) in new[]
        {
            (200, "text/html", "response_content_type"), (401, EventType, "request_status"),
        })
        {
            var res = Direct(Answer(status, type, EventText));
            Assert.Equal(false, res["ok"]);
            var err = Assert.IsType<ProjectNameError>(res["err"]);
            Assert.Equal((code, status), (err.Code, err.Status));
        }
    }

    [Fact]
    public void AFailedGraphqlRequestGivesTheCodeOfTheKindItsServerNames()
    {
        foreach (var (first, code, missing) in new[]
        {
            (new Dictionary<string, object?> { ["type"] = "NOT_FOUND", ["message"] = "No such thing" },
                "request_notfound", true),
            (new Dictionary<string, object?>
            {
                ["extensions"] = new Dictionary<string, object?> { ["code"] = "THROTTLED" }, ["message"] = "Too fast",
            }, "request_ratelimit", false),
            (new Dictionary<string, object?> { ["message"] = "No kind" }, "request_graphql", false),
        })
        {
            var body = new Dictionary<string, object?> { ["data"] = null, ["errors"] = new List<object?> { first } };
            var res = Answering(Answer(200, "application/json", "{}", body)).Graphql("query { a }");
            Assert.Equal(false, res["ok"]);
            var err = Assert.IsType<ProjectNameError>(res["err"]);
            Assert.Equal((code, 200, missing), (err.Code, err.Status, err.NotFound));
            Assert.Equal("ProjectNameSDK: graphql: " + first["message"], err.Message);
        }
    }

    // Only a JSON failure of a transport falls back to the text.
    [Theory]
    [InlineData("json", "")]
    [InlineData("reset", "response_body_read")]
    [InlineData("coded", "caller_refused")]
    public void EventStreamATransportsFailureIsTheResults(string failure, string code)
    {
        Exception thrown = failure switch
        {
            "json" => new System.Text.Json.JsonException("unexpected d"),
            "reset" => new IOException("reset"),
            _ => new ProjectNameError("caller_refused", "refused", null),
        };
        var answer = Answer(200, EventType, EventText);
        answer["json"] = (Func<object?>)(() => throw thrown);
        var result = Answered("load", answer).Result!;
        Assert.Equal(code, Fh.ErrCode(result.Err));
        if ("" == code)
        {
            HasTextRecord(EventText, result.Resdata);
        }
        else
        {
            Assert.Null(result.Resdata);
        }
    }

    // --- what a call passes ---------------------------------------------------

    private enum Level { Low, High }

    [System.Text.Json.Serialization.JsonConverter(typeof(System.Text.Json.Serialization.JsonStringEnumConverter))]
    private enum Named { Low, High }

    private sealed record Home(string Street, DateOnly Since, (int, string) Pair, byte[] Key);

    // An id of a program's own type.
    private class OwnKey
    {
        public int Low { get; init; }

        public override string ToString() => "own " + Low;
    }

    private sealed class BelowKey : OwnKey
    {
        public int N { get; init; }
    }

    private readonly struct OwnPair
    {
        public OwnPair(int from, int to)
        {
            From = from;
            To = to;
        }

        public int From { get; }

        public int To { get; }

        public override string ToString() => From + "." + To;
    }

    private sealed record OwnNote(int Low)
    {
        public override string ToString() => "note " + Low;
    }

    private sealed class OwnShut
    {
        private readonly int _low = 7;

        public override string ToString() => "shut " + _low;
    }

    private sealed class OwnTags : List<string>
    {
        public override string ToString() => "tags";
    }

    [System.Text.Json.Serialization.JsonConverter(typeof(HexForm))]
    private sealed class OwnHex
    {
        public int N { get; init; }

        public override string ToString() => "hex " + N;
    }

    private sealed class HexForm : System.Text.Json.Serialization.JsonConverter<OwnHex>
    {
        public override OwnHex Read(ref System.Text.Json.Utf8JsonReader reader, Type typeToConvert,
            System.Text.Json.JsonSerializerOptions options) => throw new NotSupportedException();

        public override void Write(System.Text.Json.Utf8JsonWriter writer, OwnHex value,
            System.Text.Json.JsonSerializerOptions options) => writer.WriteStringValue(value.N.ToString("x"));
    }

    private sealed record Spread(int From, int To);

    private sealed record Holder(OwnKey Id, int N, List<OwnKey> All, object Of);

    // The text of one that holds itself has no end.
    private sealed record Ring
    {
        public Ring? Next { get; set; }
    }

    private static readonly DateTime Day = new(2026, 1, 2, 3, 4, 5, DateTimeKind.Utc);

    [Fact]
    public void PassedAValueIsReadAsTheOneJsonHasForIt()
    {
        var id = Guid.NewGuid();
        var named = new System.Collections.Specialized.NameValueCollection { { "a", "1" }, { "a", "2" }, { "b", "3" } };
        foreach (var (value, wanted) in new (object? Value, string Wanted)[]
        {
            (Day, "\"2026-01-02T03:04:05Z\""),
            (new DateTimeOffset(Day).ToOffset(TimeSpan.FromHours(9)), "\"2026-01-02T12:04:05+09:00\""),
            (new DateOnly(2026, 1, 2), "\"2026-01-02\""), (new TimeOnly(3, 0), "\"03:00:00\""),
            (TimeSpan.FromSeconds(90), "\"00:01:30\""), (id, "\"" + id + "\""), (new Uri("http://h/a"), "\"http://h/a\""),
            ('c', "\"c\""), (new System.Text.StringBuilder("text"), "\"text\""), (HttpMethod.Post, "\"POST\""),
            (Level.High, "1"), (Named.High, "\"High\""), (1.10m, "1.10"),
            (System.Numerics.BigInteger.Parse("123456789012345678901234567890"), "123456789012345678901234567890"),
            (new[] { 1, 2 }, "[1,2]"), (new HashSet<string> { "a" }, "[\"a\"]"), (Enumerable.Range(1, 2), "[1,2]"),
            (new List<string> { "a" }, "[\"a\"]"), ((1, "a"), "[1,\"a\"]"), (Tuple.Create(1, Day), "[1,\"2026-01-02T03:04:05Z\"]"),
            (new Dictionary<int, string> { [5] = "a" }, "{\"5\":\"a\"}"),
            (new Dictionary<Level, DateTime> { [Level.High] = Day }, "{\"High\":\"2026-01-02T03:04:05Z\"}"),
            (new System.Collections.Hashtable { ["a"] = new[] { true } }, "{\"a\":[true]}"),
            (named, "{\"a\":[\"1\",\"2\"],\"b\":\"3\"}"), (new { a = 1, at = Day }, "{\"a\":1,\"at\":\"2026-01-02T03:04:05Z\"}"),
            (new Home("s", new DateOnly(2026, 1, 2), (1, "a"), new byte[] { 1 }),
                "{\"Key\":\"AQ==\",\"Pair\":[1,\"a\"],\"Since\":\"2026-01-02\",\"Street\":\"s\"}"),
            (System.Text.Json.Nodes.JsonNode.Parse("{\"n\":[1,2.5]}"), "{\"n\":[1,2.5]}"),
            (System.Net.IPAddress.Parse("10.0.0.1"), "\"10.0.0.1\""), (TimeZoneInfo.Utc, "\"UTC\""),
            (new System.Net.IPEndPoint(System.Net.IPAddress.Loopback, 80), "\"127.0.0.1:80\""),
            (System.Net.IPNetwork.Parse("10.0.0.0/8"), "\"10.0.0.0/8\""),
            (new { n = System.Numerics.BigInteger.Parse("77"), to = System.Net.IPAddress.IPv6Loopback, zone = TimeZoneInfo.Utc },
                "{\"n\":77,\"to\":\"::1\",\"zone\":\"UTC\"}"),
            (new { big = System.Numerics.BigInteger.Pow(10, 30) }, "{\"big\":1000000000000000000000000000000}"),
            (new PlEntity("e", new List<object?> { new Dictionary<string, object?> { ["at"] = Day } }),
                "{\"at\":\"2026-01-02T03:04:05Z\"}"),
        })
        {
            var plain = SdkUtility.Plain(value);
            Assert.True(plain is string or int or long or decimal or System.Text.Json.JsonElement
                or List<object?> or Dictionary<string, object?>, value + ": " + plain?.GetType());
            Assert.Equal(wanted, Shown(plain));
            var deep = SdkUtility.Plain(new Dictionary<string, object?> { ["deep"] = new List<object?> { value, null } });
            Assert.Equal("{\"deep\":[" + wanted + ",null]}", Shown(deep));
        }
    }

    [Fact]
    public void PassedAValueThatNeedsNoChangeBytesAndAStreamStayTheSameObject()
    {
        var bytes = new byte[] { 1 };
        var given = new Dictionary<string, object?>
        {
            ["a"] = 1,
            ["b"] = new List<object?> { new Dictionary<string, object?> { ["c"] = 2.5 } },
            ["bytes"] = bytes,
            ["stream"] = new MemoryStream(bytes),
            ["none"] = null,
        };
        Assert.Same(given, SdkUtility.Plain(given));
        var changed = Assert.IsType<Dictionary<string, object?>>(
            SdkUtility.Plain(new Dictionary<string, object?> { ["bytes"] = bytes, ["at"] = Day }));
        Assert.Same(bytes, changed["bytes"]);
        Assert.Equal("2026-01-02T03:04:05Z", changed["at"]);
    }

    [Fact]
    public void PassedAnOperationReadsItsMatchAndItsDataSo()
    {
        var (client, utility) = PlClient(null);
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "update",
            ["reqdata"] = new Dictionary<string, object?> { ["due"] = Day, ["tags"] = new[] { "a" } },
            ["reqmatch"] = new Dictionary<string, object?> { ["id"] = Named.High },
        }, client.GetRootCtx());
        Assert.Equal("{\"due\":\"2026-01-02T03:04:05Z\",\"tags\":[\"a\"]}", Shown(ctx.Reqdata));
        Assert.Equal("High", ctx.Reqmatch["id"]);
    }

    [Fact]
    public void PassedARawBodyThatHoldsBytesIsNoListOfValues()
    {
        var (client, utility) = PlClient(null);
        var bytes = new byte[] { 1, 2 };
        foreach (var body in new object[] { new List<byte[]> { bytes }, new ArraySegment<byte>(bytes), new ReadOnlyMemory<byte>(bytes) })
        {
            var ctx = utility.MakeContext(new Dictionary<string, object?>
            {
                ["opname"] = "create",
                ["reqdata"] = new Dictionary<string, object?> { ["at"] = Day, ["$body"] = body },
            }, client.GetRootCtx());
            Assert.Equal("2026-01-02T03:04:05Z", ctx.Reqdata["at"]);
            Assert.Same(body, ctx.Reqdata["$body"]);
        }
    }

    // The body a request goes out with, or the error's code and message.
    private static object? SentBody(object? body, Dictionary<string, object?>? point = null)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Point = point ?? ctx.Point;
        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = "http://h",
            ["path"] = "a",
            ["method"] = "POST",
            ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
            ["body"] = body,
        });
        try
        {
            return utility.MakeFetchDef(ctx)["body"];
        }
        catch (ProjectNameError err)
        {
            return err.Code + " " + err.Message;
        }
    }

    [Fact]
    public void PassedABodyOfThemIsWrittenAsJsonAndATextGoesAsItIs()
    {
        foreach (var (body, wanted) in new (object? Body, string Wanted)[]
        {
            (new { at = Day, nums = new[] { 1, 0.5 } }, "{\"at\":\"2026-01-02T03:04:05Z\",\"nums\":[1,0.5]}"),
            (new HashSet<int> { 5 }, "[5]"), (5, "5"), (false, "false"), ("a=1", "a=1"),
            (new System.Text.StringBuilder("a=1"), "a=1"),
            (new Dictionary<string, object?> { ["key"] = new byte[] { 1 } }, "{\"key\":\"AQ==\"}"),
        })
        {
            Assert.Equal(wanted, SentBody(body));
        }
    }

    [Fact]
    public void PassedABodyWithAValueJsonHasNoFormForIsRefusedAndTheErrorNamesThePlace()
    {
        var loop = new Dictionary<string, object?> { ["n"] = 1 };
        loop["self"] = loop;
        foreach (var (body, wanted) in new (object? Body, string Wanted)[]
        {
            (new Dictionary<string, object?> { ["items"] = new List<object?> { new Dictionary<string, object?> { ["v"] = (Action)(() => { }) } } },
                "the value of \"items.0.v\" has no JSON form (System.Action)"),
            (new Dictionary<string, object?> { ["n"] = double.NaN }, "the value of \"n\" has no JSON form (System.Double)"),
            (new Dictionary<string, object?> { ["file"] = Stream.Null }, "the value of \"file\" has no JSON form"),
            (new Dictionary<string, object?> { ["form"] = new StringContent("") },
                "the value of \"form\" has no JSON form (System.Net.Http.StringContent)"),
            (loop, "the value of \"self\" has no JSON form (a circular reference)"),
        })
        {
            var said = Assert.IsType<string>(SentBody(body));
            Assert.StartsWith("request_body_encode ", said);
            Assert.Contains("request body: " + wanted, said);
        }
    }

    // Maps that each hold all of them.
    private static Dictionary<string, object?> Linked()
    {
        var all = Enumerable.Range(0, 40).Select(_ => new Dictionary<string, object?>()).ToList();
        all.ForEach(one => one["near"] = all.ToList<object?>());
        return all[0];
    }

    [Fact]
    public void PassedEachOfManyMapsThatHoldEachOtherIsReadOnce()
    {
        const string wanted = "the value of \"near.0\" has no JSON form (a circular reference)";
        var start = DateTime.UtcNow;
        Assert.Contains(wanted, Assert.IsType<string>(SentBody(Linked())));
        // The second body of each operation is one that a hook sets.
        foreach (var (op, set) in new[] { "create", "update", "patch" }.SelectMany(op => new[] { (op, false), (op, true) }))
        {
            var driven = new Driven("`body.items`", true);
            driven.Hook = (ctx, name) =>
            {
                if (set && "PreRequest" == name)
                {
                    ctx.Spec!.Body = Linked();
                }
            };
            try
            {
                Assert.True(driven.Run(op, set ? new() : Linked()) == null, op + " sent it");
            }
            catch (ProjectNameError err)
            {
                Assert.True("request_body_encode" == err.Code && err.Message.Contains(wanted), op + ": " + err.Message);
            }
        }
        Assert.True(DateTime.UtcNow - start < TimeSpan.FromSeconds(5));
    }

    [Fact]
    public void PassedWhatAHookSetsIsReadAsWhatACallPasses()
    {
        const string at = "2026-01-02T03:04:05Z";
        const string text = "2026-01-02T03%3A04%3A05Z";
        foreach (var (place, wanted) in new[] { ("reqdata", "{\"v\":\"" + at + "\",\"w\":[1,2]}"),
            ("reqmatch", "?v=" + text + "&w=1&w=2"), ("query", "?v=" + text + "&w=1&w=2"),
            ("params", "/" + text + "/1,2"), ("headers", " " + at + " 1,2"),
            // The SDK's own transport writes the text of these.
            ("spec headers", ""), ("args", " " + at + "  w=1; w=2") })
        {
            var op = "reqdata" == place ? "create" : "load";
            var stage = place is "query" or "params" or "spec headers" ? "PreRequest" : "PreSpec";
            var held = new Dictionary<string, object?> { ["v"] = Day, ["w"] = new[] { 1, 2 } };
            var driven = new Driven("`body.items`", true);
            driven.Hook = (ctx, name) =>
            {
                if (stage != name)
                {
                    return;
                }
                var set = new Dictionary<string, object?>(held);
                switch (place)
                {
                    case "reqdata":
                        ctx.Reqdata = set;
                        break;
                    case "reqmatch":
                        ctx.Reqmatch = set;
                        break;
                    case "headers":
                        ctx.Ctrl.Headers = set;
                        break;
                    case "args":
                        ctx.Point!["args"] = new Dictionary<string, object?>
                        {
                            ["header"] = new List<object?> { new Dictionary<string, object?> { ["name"] = "v" } },
                            ["cookie"] = new List<object?> { new Dictionary<string, object?> { ["name"] = "w" } },
                        };
                        ctx.Reqmatch = set;
                        break;
                    case "query":
                        ctx.Spec!.Query = set;
                        break;
                    case "spec headers":
                        ctx.Spec!.Headers = set;
                        break;
                    default:
                        ctx.Spec!.Params = set;
                        ctx.Spec.Path += "/{v}/{w}";
                        break;
                }
            };
            if (null == driven.Run(op, new()))
            {
                continue;
            }
            var headers = driven.Asked.GetValueOrDefault("headers");
            var sent = string.Join(" ", driven.Asked.GetValueOrDefault("url"), driven.Asked.GetValueOrDefault("body"),
                StructUtils.GetProp(headers, "v"), StructUtils.GetProp(headers, "w"), StructUtils.GetProp(headers, "cookie"));
            Assert.True(sent.Contains(wanted), place + ": " + sent);

            held["v"] = Linked();
            var start = DateTime.UtcNow;
            var err = Assert.ThrowsAny<ProjectNameError>(() =>
            {
                driven.Run(op, new(), new() { ["explain"] = new Dictionary<string, object?> { ["on"] = true } });
            });
            var lacks = "reqdata" == place ? "JSON form" : "text";
            Assert.True(err.Message.Contains("\"v.near.0\" has no " + lacks + " (a circular reference)"),
                place + ": " + err.Message);
            Assert.True(DateTime.UtcNow - start < TimeSpan.FromSeconds(5), place);
        }
    }

    [Fact]
    public void PassedAWholeBodyJsonHasNoFormForIsTheTransportsToSend()
    {
        foreach (var body in new object[] { typeof(string), new StringContent("a=1"), new MultipartFormDataContent(),
            new ArraySegment<byte>(new byte[] { 1 }), new ReadOnlyMemory<byte>(new byte[] { 1 }) })
        {
            Assert.Same(body, SentBody(body));
            var res = Plain("http://127.0.0.1:1").Direct(new Dictionary<string, object?>
            {
                ["path"] = "a",
                ["method"] = "POST",
                ["body"] = body,
            });
            Assert.Equal("request_body_encode", Fh.ErrCode((Exception)res["err"]!));
        }
        var json = new Dictionary<string, object?> { ["body"] = new Dictionary<string, object?> { ["kind"] = "json" } };
        Assert.StartsWith("request_body_encode ", Assert.IsType<string>(SentBody(new StringContent("a=1"), json)));
    }

    // What a direct call sends, its method, path and one header, or the error's code.
    private static string Asked(Dictionary<string, object?> args, params (string Key, object? Value)[] sdkopts)
    {
        var sent = new List<object?>();
        Func<string, Dictionary<string, object?>, object?> fetch = (url, fetchdef) =>
        {
            var path = url[url.LastIndexOf("/x", StringComparison.Ordinal)..];
            sent.AddRange(new[] { fetchdef["method"], path, StructUtils.GetProp(fetchdef["headers"], "x-a") });
            return Fh.Response(200, new Dictionary<string, object?>(), null);
        };
        var client = Plain("http://h", sdkopts.Append<(string Key, object? Value)>(
            ("system", new Dictionary<string, object?> { ["fetch"] = fetch })).ToArray());
        var res = client.Direct(args);
        return res.GetValueOrDefault("err") is Exception err ? Fh.ErrCode(err) : Shown(sent);
    }

    private static Dictionary<string, object?> Args(object? headers, object? query, object? ids) => new()
    {
        ["path"] = "x/{id}",
        ["method"] = "POST",
        ["headers"] = headers,
        ["query"] = query,
        ["params"] = ids,
    };

    [Fact]
    public void PassedADirectCallTakesItsArgumentsInAnyFormThatHoldsNames()
    {
        const string wanted = "[\"POST\",\"/x/7?q=1&q=2\",\"one\"]";
        Assert.Equal(wanted, Asked(Args(new Dictionary<string, object?> { ["x-a"] = "one" },
            new Dictionary<string, object?> { ["q"] = new List<object?> { 1, 2 } }, new Dictionary<string, object?> { ["id"] = 7 })));
        using var asked = new HttpRequestMessage();
        asked.Headers.Add("x-a", "one");
        foreach (var args in new[]
        {
            Args(asked.Headers, new[] { ("q", 1), ("q", 2) }, new { id = 7 }),
            Args(new Dictionary<string, string> { ["x-a"] = "one" }, "q=1&q=2", new[] { KeyValuePair.Create("id", 7L) }),
            Args(new System.Collections.Specialized.NameValueCollection { { "x-a", "one" } }, "?q=1&q=2",
                new Dictionary<string, int> { ["id"] = 7 }),
            Args(new[] { new[] { "x-a", "one" } }, new { q = new[] { 1, 2 } }, new System.Collections.Hashtable { ["id"] = "7" }),
        })
        {
            Assert.Equal(wanted, Asked(args));
            var inctrl = new Dictionary<string, object?>(args) { ["ctrl"] = new Dictionary<string, object?> { ["headers"] = args["headers"] } };
            inctrl.Remove("headers");
            inctrl["method"] = HttpMethod.Post;
            Assert.Equal(wanted, Asked(inctrl));
        }
        Assert.Equal("[\"GET\",\"/x?z=0&q=1#end\",null]",
            Asked(new Dictionary<string, object?> { ["path"] = "x?z=0#end", ["query"] = "q=1" }));
        Assert.Equal(Asked(new() { ["path"] = "x" }), Asked(new()
        {
            ["path"] = "x", ["method"] = null, ["headers"] = null, ["query"] = null, ["params"] = null, ["body"] = null,
        }));
    }

    [Fact]
    public void PassedANullInAListOrAMapOfTheQueryGoesOutEmptyAndANullAloneIsNotSent()
    {
        var query = new { m = new { a = 1, b = (object?)null }, q = new[] { "a", null, "b" }, z = (object?)null };
        var given = new Dictionary<string, object?> { ["path"] = "x", ["query"] = query };
        Assert.Equal(Asked(new() { ["path"] = "x?a=1&b=&q=a&q=&q=b" }), Asked(given));
    }

    [Fact]
    public void PassedAListOrAMapInAPathGoesOutInTheSimpleStyleAndAnEmptyOneFillsNothing()
    {
        foreach (var (id, wanted) in new (object? Id, string Wanted)[]
        {
            (new[] { "a", "b c" }, "a,b%20c"), (new[] { 1, 2 }, "1,2"), (new { r = 1, g = true, n = (object?)null }, "g,true,r,1"), ("a,b", "a%2Cb"),
        })
        {
            Assert.Contains("x/" + wanted + "\"", Asked(Args(null, null, new Dictionary<string, object?> { ["id"] = id })));
        }
        Assert.Equal("url_param_missing", Asked(Args(null, null, new Dictionary<string, object?> { ["id"] = Array.Empty<int>() })));
    }

    [Fact]
    public void PassedAHeaderGoesOutAsTextWhateverTheCallGives()
    {
        foreach (var (value, wanted) in new (object? Value, string Wanted)[]
        {
            (5, "5"), (2.5, "2.5"), (false, "false"), (new object[] { "a", 1 }, "a,1"), (new { a = 1 }, "a,1"),
            (Day, "2026-01-02T03:04:05Z"),
        })
        {
            Assert.EndsWith(",\"" + wanted + "\"]", Asked(Args(new Dictionary<string, object?> { ["x-a"] = value }, null, new { id = 7 })));
        }
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Ctrl.Headers = new Dictionary<string, object?> { ["Cookie"] = new[] { "a=1", "b=2" } };
        ctx.Reqmatch = new Dictionary<string, object?> { ["tags"] = new List<object?> { "a", "b" } };
        ctx.Point = new Dictionary<string, object?>
        {
            ["args"] = new Dictionary<string, object?>
            {
                ["header"] = new List<object?>
                {
                    new Dictionary<string, object?> { ["name"] = "tags", ["orig"] = "X-Tags", ["kind"] = "header" },
                },
            },
        };
        var headers = utility.PrepareHeaders(ctx);
        Assert.Equal("a=1; b=2", headers["Cookie"]);
        Assert.Equal("a,b", headers["x-tags"]);
    }

    // The cookie header of a call that gives one cookie argument.
    private static string Cookies(object val)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Reqmatch = new Dictionary<string, object?> { ["q"] = SdkUtility.Plain(val) };
        ctx.Point = new Dictionary<string, object?>
        {
            ["args"] = new Dictionary<string, object?> { ["cookie"] = new List<object?> { Arg("cookie", "q", "q") } },
        };
        return utility.PrepareHeaders(ctx).GetValueOrDefault("cookie") as string ?? "";
    }

    // What a value goes out as in a path, a query, a header and a cookie.
    private static string[] SentIn(object val)
    {
        static Dictionary<string, object?> One(string name, object held) => new() { [name] = held };
        var sent = System.Text.Json.JsonSerializer.Deserialize<string[]>(
            Asked(Args(One("x-a", val), One("q", val), One("id", val))))!;
        var url = sent[1].Split('?', 2);
        return new[] { url[0]["/x/".Length..], url.Length < 2 ? "" : url[1], sent[2], Cookies(val) };
    }

    [Fact]
    public void PassedAnObjectWithATextOfItsOwnIsThatTextInAUrlAndAHeaderAndItsMembersInABody()
    {
        foreach (var (val, text, query, body) in new (object Val, string Text, string Query, string Body)[]
        {
            (new OwnKey { Low = 7 }, "own 7", "Low=7", "{\"Low\":7}"),
            (new BelowKey { Low = 7, N = 2 }, "own 7", "Low=7&N=2", "{\"Low\":7,\"N\":2}"),
            (new OwnPair(1, 2), "1.2", "From=1&To=2", "{\"From\":1,\"To\":2}"),
            (new OwnNote(7), "note 7", "Low=7", "{\"Low\":7}"), (new OwnShut(), "shut 7", "q=shut%207", "{}"),
        })
        {
            var sent = StructUtils.EscUrl(text);
            Assert.Equal(new[] { sent, query, text, "q=" + sent }, SentIn(val));
            Assert.Equal(new[] { sent + ",2", "q=" + sent + "&q=2", text + ",2", "q=" + sent + "; q=2" },
                SentIn(new[] { val, 2 }));
            Assert.Equal(new[] { "a," + sent, "a=" + sent, "a," + text, "a=" + sent }, SentIn(new { a = val }));
            Assert.Equal("{\"v\":" + body + "}", SentBody(new Dictionary<string, object?> { ["v"] = val }));
            Assert.Equal("{\"v\":[" + body + "]}", SentBody(new { v = new[] { val } }));
        }
        var held = new Holder(new OwnKey { Low = 7 }, 2, new List<OwnKey> { new() { Low = 1 } }, new OwnPair(1, 2));
        const string all = "%5B%7B%22Low%22%3A1%7D%5D";
        Assert.Equal(new[]
        {
            "All," + all + ",Id,own%207,N,2,Of,1.2", "All=" + all + "&Id=own%207&N=2&Of=1.2",
            "All,[{\"Low\":1}],Id,own 7,N,2,Of,1.2", "All=" + all + "; Id=own%207; N=2; Of=1.2",
        }, SentIn(held));
        Assert.Equal("{\"v\":{\"All\":[{\"Low\":1}],\"Id\":{\"Low\":7},\"N\":2,\"Of\":{\"From\":1,\"To\":2}}}",
            SentBody(new Dictionary<string, object?> { ["v"] = held }));
        Assert.Equal("{\"own 7\":1}",
            Shown(SdkUtility.Plain(new Dictionary<OwnKey, int> { [new OwnKey { Low = 7 }] = 1 })));
    }

    [Fact]
    public void PassedATextThatIsNotAnObjectsOwnIsNotWhatAUrlSends()
    {
        foreach (var (val, sent, query) in new (object Val, string Sent, string Query)[]
        {
            (new Spread(1, 2), "From,1,To,2", "From=1&To=2"), (new { a = 1 }, "a,1", "a=1"),
            (new OwnTags { "a", "b" }, "a,b", "q=a&q=b"), (new OwnHex { N = 10 }, "a", "q=a"),
            (Level.High, "1", "q=1"), (System.Numerics.BigInteger.Parse("77"), "77", "q=77"),
            (System.Net.IPAddress.Loopback, "127.0.0.1", "q=127.0.0.1"), (TimeZoneInfo.Utc, "UTC", "q=UTC"),
        })
        {
            Assert.Equal(new[] { sent, query, sent, query.Replace("&", "; ") }, SentIn(val));
        }
    }

    [Fact]
    public void PassedAListOrAMapInsideAnotherGoesOutAsItsJsonText()
    {
        const string held = "{\"d\":\"2026-01-02T03:04:05Z\",\"n\":null,\"t\":\"a\\\"b, c\"}";
        const string mixed = "[{\"From\":1,\"To\":2},{\"Low\":5}]";
        foreach (var (val, items, pairs) in new (object Val, string[] Items, string[] Pairs)[]
        {
            (new { a = new { b = 1 } }, new[] { "a", "{\"b\":1}" }, new[] { "a", "{\"b\":1}" }),
            (new object[] { new { a = 1 }, 2 }, new[] { "{\"a\":1}", "2" }, new[] { "q", "{\"a\":1}", "q", "2" }),
            (new[] { new[] { 1, 2 }, new[] { 3 } }, new[] { "[1,2]", "[3]" }, new[] { "q", "[1,2]", "q", "[3]" }),
            (new { a = new[] { 1, 2.5 } }, new[] { "a", "[1,2.5]" }, new[] { "a", "[1,2.5]" }),
            (new object[] { Array.Empty<int>(), new Dictionary<string, object?>() }, new[] { "[]", "{}" },
                new[] { "q", "[]", "q", "{}" }),
            (new object[] { new { t = "a\"b, c", n = (object?)null, d = Day } }, new[] { held }, new[] { "q", held }),
            (new { a = new object[] { new Spread(1, 2), new OwnKey { Low = 5 } } }, new[] { "a", mixed }, new[] { "a", mixed }),
        })
        {
            var named = pairs.Chunk(2).Select(pair => pair[0] + "=" + StructUtils.EscUrl(pair[1])).ToArray();
            Assert.Equal(new[]
            {
                string.Join(",", items.Select(item => StructUtils.EscUrl(item))), string.Join("&", named),
                string.Join(",", items), string.Join("; ", named),
            }, SentIn(val));
        }
    }

    // The query of a request whose one argument is declared so, or the refusal.
    private static string QueryOf(object? val, string? style, bool? explode = null)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        var arg = Arg("query", "q", "q");
        arg["style"] = style;
        arg["explode"] = explode;
        ctx.Point = new Dictionary<string, object?>
        {
            ["args"] = new Dictionary<string, object?> { ["query"] = new List<object?> { arg } },
        };
        ctx.Spec = ReqSpec();
        ctx.Spec.Query = new Dictionary<string, object?> { ["q"] = val };
        try
        {
            var url = (string)utility.MakeFetchDef(ctx)["url"]!;
            return url.Contains('?') ? url.Split('?', 2)[1] : "";
        }
        catch (ProjectNameError err)
        {
            return Refusal(err);
        }
    }

    [Fact]
    public void PassedAListOrAMapInsideAnotherUnderEachStyleOfAQuery()
    {
        var one = StructUtils.EscUrl("{\"b\":1}");
        var two = StructUtils.EscUrl("[1,2]");
        var names = new { a = new { b = 1 }, c = new[] { 1, 2 } };
        var list = new object[] { new { b = 1 }, new[] { 1, 2 }, 3 };
        foreach (var (val, style, explode, wanted) in new (object Val, string? Style, bool? Explode, string Wanted)[]
        {
            (names, null, null, "a=" + one + "&c=" + two), (names, "form", false, "q=a," + one + ",c," + two),
            (list, "form", false, "q=" + one + "," + two + ",3"),
            (list, "spaceDelimited", false, "q=" + one + "%20" + two + "%203"),
            (list, "pipeDelimited", false, "q=" + one + "%7C" + two + "%7C3"),
            (list, "tabDelimited", false, "q=" + one + "%09" + two + "%093"),
        })
        {
            Assert.Equal(wanted, QueryOf(val, style, explode));
        }
    }

    [Fact]
    public void PassedUnderDeepObjectAListOfPlainValuesInAMapIsItsItems()
    {
        static Dictionary<string, object?> With(object? held) => new() { ["a"] = held, ["z"] = 1 };
        foreach (var (val, text) in new (object? Val, string Text)[]
        {
            (new[] { 500, 1000 }, "500,1000"), (new[] { "Brand", "a, b" }, "Brand,a, b"),
            (new object?[] { 1, null, true }, "1,true"), (null, ""),
            (new object[] { new OwnKey { Low = 2 }, Day }, "own 2,2026-01-02T03:04:05Z"),
        })
        {
            Assert.Equal("q%5Ba%5D=" + StructUtils.EscUrl(text) + "&q%5Bz%5D=1", QueryOf(With(val), "deepObject"));
        }
        foreach (var none in new[] { Array.Empty<object?>(), new object?[] { null } })
        {
            Assert.Equal("q%5Bz%5D=1", QueryOf(With(none), "deepObject"));
        }
        Assert.Equal(NoText("q.a.1", typeof(int)), QueryOf(With(new object[] { 1, typeof(int) }), "deepObject"));
    }

    // What has no text, with where in it that is and what the error calls it.
    private static (object Val, string At, object Kind)[] WithoutText()
    {
        const string circle = "a circular reference";
        Func<int> call = () => 1;
        var stream = new MemoryStream(new byte[] { 1 });
        var source = BinarySource.Bytes(new byte[] { 1 });
        var ring = new Ring();
        ring.Next = ring;
        var loop = new Dictionary<string, object?> { ["n"] = 1 };
        loop["self"] = loop;
        var list = new List<object?> { 1 };
        list.Add(list);
        var within = new { a = call };
        return new (object Val, string At, object Kind)[]
        {
            (call, "", call), (typeof(int), "", typeof(int)), (double.NaN, "", "System.Double"),
            (float.NegativeInfinity, "", "System.Single"), (stream, "", stream), (source, "", source), (ring, "", ring),
            (within, "", within), (loop, ".self", circle), (list, ".1", circle), (new object[] { loop }, ".0.self", circle),
            (new[] { 1, double.NaN }, ".1", "System.Double"),
            (new Dictionary<string, object?> { ["a"] = new object[] { new Dictionary<string, object?> { ["b"] = call } } },
                ".a.0.b", call),
            (new object[] { new Dictionary<string, object?> { ["k"] = source } }, ".0.k", source),
        };
    }

    private static string NoText(string at, object kind) => "request_param_encode the value of \"" + at +
        "\" has no text (" + (kind as string ?? kind.GetType().ToString()) + ")";

    private static string Refusal(object? raised)
    {
        var err = Assert.IsAssignableFrom<Exception>(raised);
        var at = Math.Max(0, err.Message.IndexOf("the value of ", StringComparison.Ordinal));
        return Fh.ErrCode(err) + " " + err.Message[at..];
    }

    [Fact]
    public void PassedARawRequestRefusesAValueWithoutAText()
    {
        var driven = new Driven("`body.items`", true);
        foreach (var (val, at, kind) in WithoutText())
        {
            var held = new Dictionary<string, object?> { ["v"] = val };
            foreach (var args in new Dictionary<string, object?>[]
            {
                new() { ["path"] = "x/{v}", ["params"] = held },
                new() { ["path"] = "x", ["query"] = new Dictionary<string, object?> { ["q"] = 1, ["v"] = val } },
                new() { ["path"] = "x", ["headers"] = held },
                new() { ["path"] = "x", ["ctrl"] = new Dictionary<string, object?> { ["headers"] = held } },
            })
            {
                var res = driven.Client.Direct(args);
                Assert.True(res["ok"] is false, "v" + at);
                Assert.Equal(NoText("v" + at, kind), Refusal(res["err"]));
                Assert.Equal(NoText("v" + at, kind),
                    Refusal(Assert.ThrowsAny<ProjectNameError>(() => { driven.Client.Prepare(args); })));
            }
        }
        Assert.Empty(driven.Sent);
    }

    // A hook that gives the point an argument of each kind, three of them under another name.
    private static void ById(Context ctx, string name)
    {
        if ("PrePoint" != name)
        {
            return;
        }
        var id = Arg("param", "id", "id");
        id["reqd"] = true;
        var point = (Dictionary<string, object?>)ctx.Out["point"]!;
        point["parts"] = new List<object?> { "a", "{id}" };
        point["args"] = new Dictionary<string, object?>
        {
            ["params"] = new List<object?> { id }, ["query"] = new List<object?> { Arg("query", "filter", "X-filter") },
            ["header"] = new List<object?> { Arg("header", "trace", "X-trace") },
            ["cookie"] = new List<object?> { Arg("cookie", "sid", "X-sid") },
        };
    }

    [Fact]
    public void PassedAnOperationRefusesAValueWithoutATextByTheNameItsCallGivesIt()
    {
        foreach (var op in PlMethods.Keys)
        {
            var driven = new Driven("`body.items`", true) { Hook = ById };
            if (driven.Run(op, new() { ["id"] = "i1" }) is not { } ent)
            {
                continue;
            }
            driven.Sent.Clear();
            string Raised(ProjectNameEntityBase held, Dictionary<string, object?> arg, Dictionary<string, object?>? headers) =>
                Refusal(Assert.ThrowsAny<ProjectNameError>(() =>
                {
                    Driven.Call(held, op, arg, new() { ["headers"] = headers });
                }));
            ProjectNameEntityBase Fresh() => (ProjectNameEntityBase)ent.Make();
            foreach (var (val, at, kind) in WithoutText())
            {
                // A source given as an argument is refused earlier, as one in any field that is not binary.
                void Refused(string name, string said) => Assert.True(NoText(name + at, kind) == said ||
                    said.StartsWith("binary_source_refused ", StringComparison.Ordinal), op + " " + said);
                foreach (var name in new[] { "id", "filter", "trace", "sid" })
                {
                    Refused(name, Raised(Fresh(), new() { ["id"] = "i1", [name] = val }, null));
                }
                Assert.Equal(NoText("x-a" + at, kind), Raised(Fresh(), new() { ["id"] = "i1" }, new() { ["x-a"] = val }));
                foreach (var place in new[] { "params", "query", "headers" })
                {
                    driven.Hook = (ctx, name) =>
                    {
                        ById(ctx, name);
                        if ("PreRequest" == name)
                        {
                            var spec = ctx.Spec!;
                            ("params" == place ? spec.Params : "query" == place ? spec.Query : spec.Headers)["v"] = val;
                        }
                    };
                    Assert.Equal(NoText("v" + at, kind), Raised(Fresh(), new() { ["id"] = "i1" }, null));
                }
                driven.Hook = ById;
                var held = Fresh();
                held.Match(new Dictionary<string, object?> { ["id"] = val });
                Assert.True(held.Match() is Dictionary<string, object?>, "the match reads back");
                Refused("id", Raised(held, new(), null));
            }
            Assert.Empty(driven.Sent);
        }
    }

    [Fact]
    public void PassedTestModeRefusesItTooAndRetryDoesNotRepeatIt()
    {
        var waits = new List<int>();
        var driven = new Driven("`body.items`", true, new()
        {
            ["test"] = new Dictionary<string, object?> { ["active"] = true },
            ["cache"] = new Dictionary<string, object?> { ["active"] = Fh.HasFeature("cache") },
            ["retry"] = new Dictionary<string, object?>
            {
                ["active"] = Fh.HasFeature("retry"), ["sleep"] = (Action<int>)waits.Add,
            },
        });
        foreach (var op in new[] { "load", "remove" })
        {
            try
            {
                Assert.True(driven.Run(op, new() { ["q"] = typeof(int) }) == null, op + " was answered");
            }
            catch (ProjectNameError err)
            {
                Assert.Equal(NoText("q", typeof(int)), Refusal(err));
            }
        }
        Assert.Empty(waits);
    }

    // The form or the multipart body that holds one field, or the error's code
    // and message. The definition declares the field named file binary.
    private static string BodyOf(string kind, string name, object val, string? style = null)
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Op = new Operation(new() { ["name"] = "create", ["input"] = "data" });
        ctx.Point = new Dictionary<string, object?>
        {
            ["transform"] = new Dictionary<string, object?> { ["req"] = "`reqdata`" },
            ["body"] = new Dictionary<string, object?>
            {
                ["kind"] = kind,
                ["fields"] = new List<object?>
                {
                    new Dictionary<string, object?> { ["name"] = "file", ["binary"] = true, ["style"] = style },
                    new Dictionary<string, object?> { ["name"] = "v", ["style"] = style },
                },
            },
        };
        ctx.Reqdata = (Dictionary<string, object?>)SdkUtility.PlainRecord(new Dictionary<string, object?> { [name] = val })!;
        ctx.Spec = ReqSpec();
        try
        {
            var body = utility.PrepareBody(ctx);
            return body is byte[] bytes ? System.Text.Encoding.UTF8.GetString(bytes) : body + "";
        }
        catch (ProjectNameError err)
        {
            return err.Code + " " + err.Message;
        }
    }

    private static void NoJsonForm(string said, string at, object kind)
    {
        Assert.StartsWith("request_body_encode ", said);
        Assert.EndsWith("request body: the value of \"" + at + "\" has no JSON form (" +
            (kind as string ?? kind.GetType().ToString()) + ")", said);
    }

    private static Dictionary<string, object?> MapOf(params object?[] held) =>
        held.Chunk(2).ToDictionary(pair => (string)pair[0]!, pair => pair[1]);

    [Fact]
    public void PassedUnderDeepObjectAListOrAMapGoesOutInBrackets()
    {
        static string Escaped(string pairs) => System.Text.RegularExpressions.Regex.Replace(pairs, "[^=&]+",
            part => StructUtils.EscUrl(part.Value));
        var codec = PlClient(null).Item2.Codec;
        var kinds = new[] { "form", "multipart" }.Where(kind => codec.GetValueOrDefault(kind) != null).ToList();
        // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
        foreach (var (val, sent, asked) in new (object Val, string Sent, string? Asked)[]
        {
            ("x y", "v=x y", null), (MapOf("b", 1, "c d", "x y"), "v[b]=1&v[c d]=x y", null),
            (MapOf("b", MapOf("d", MapOf("e", true), "c", 2)), "v[b][d][e]=true&v[b][c]=2", null),
            (new object[] { "x y", 2, false }, "v[]=x y&v[]=2&v[]=false", null), (new[] { 1, 2 }, "v[]=1&v[]=2", null),
            (new object[] { MapOf("b", "p", "c", 2), new { b = "r" } }, "v[0][b]=p&v[0][c]=2&v[1][b]=r", null),
            (new object[] { 1, MapOf("b", 2), "c" }, "v[0]=1&v[1][b]=2&v[2]=c", null),
            (new[] { new[] { 1, 2 }, new[] { 3 } }, "v[0][]=1&v[0][]=2&v[1][]=3", null),
            (MapOf("b", new object[] { 1, "x y" }), "v[b][]=1&v[b][]=x y", "v[b]=1,x y"),
            (MapOf("b", MapOf("c", new[] { 1, 2 })), "v[b][c][]=1&v[b][c][]=2", null),
            (MapOf("b", new object[] { MapOf("c", 1, "d", new[] { 2, 3 }), 4 }),
                "v[b][0][c]=1&v[b][0][d][]=2&v[b][0][d][]=3&v[b][1]=4", null),
            (MapOf("b", new object[] { new[] { 1 }, 2 }), "v[b][0][]=1&v[b][1]=2", null),
            (new object?[] { null, 1 }, "v[]=1", null),
            (new object?[] { null, MapOf("b", 1, "c", null) }, "v[1][b]=1", null),
            (MapOf("b", null, "c", MapOf("d", null), "e", new object?[] { null }), "", "v[b]="),
            (MapOf(), "", null), (Array.Empty<object>(), "", null),
            (MapOf("b", MapOf(), "c", Array.Empty<int>(), "d", new object[] { MapOf() }), "", null),
            (MapOf("b", "", "c", new[] { "" }), "v[b]=&v[c][]=", "v[b]=&v[c]="),
            (MapOf("b", Day, "c", new object[] { MapOf("d", 9007199254740993) }),
                "v[b]=2026-01-02T03:04:05Z&v[c][0][d]=9007199254740993", null),
            (MapOf("b", new OwnKey { Low = 5 }, "c", new object[] { new OwnKey { Low = 6 }, MapOf("d", new OwnKey { Low = 7 }) }),
                "v[b][Low]=5&v[c][0][Low]=6&v[c][1][d][Low]=7", "v[b]=own 5&v[c][0]=own 6&v[c][1][d]=own 7"),
        })
        {
            foreach (var explode in new bool?[] { null, false })
            {
                Assert.Equal(Escaped(asked ?? sent).Replace("v", "q"), QueryOf(val, "deepObject", explode));
            }
            foreach (var kind in kinds)
            {
                var said = BodyOf(kind, "v", val, "deepObject");
                if ("form" == kind)
                {
                    Assert.Equal(Escaped(sent).Replace("%20", "+"), said);
                    continue;
                }
                var edge = said.Split("\r\n")[0];
                edge = "" == sent ? edge[..^2] : edge;
                var parts = sent.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(pair => pair.Split('=', 2))
                    .Select(pair => edge + "\r\nContent-Disposition: form-data; name=\"" + pair[0] + "\"\r\n\r\n" +
                        pair[1] + "\r\n");
                Assert.Equal(string.Concat(parts) + edge + "--\r\n", said);
            }
        }

        Func<int> call = () => 1;
        var source = BinarySource.Bytes(new byte[] { 1 });
        var deep = new object[] { MapOf("b", call) };
        Assert.Equal(NoText("q.a.0.b", call), QueryOf(MapOf("a", deep), "deepObject"));
        foreach (var kind in kinds)
        {
            NoJsonForm(BodyOf(kind, "v", deep, "deepObject"), "v.0.b", call);
            NoJsonForm(BodyOf(kind, "file", MapOf("b", source), "deepObject"), "file.b", source);
        }
    }

    [Fact]
    public void PassedAFormFieldWithoutAJsonFormIsRefused()
    {
        if (PlClient(null).Item2.Codec.GetValueOrDefault("form") == null)
        {
            Console.WriteLine("skip: this SDK sends no form");
            return;
        }
        Assert.Equal("v=%7B%22a%22%3A%7B%22Low%22%3A2%7D%7D&v=%5B%22a%22%2C2%5D&v=b&v=5", BodyOf("form", "v",
            new object[] { new { a = new OwnKey { Low = 2 } }, new object[] { "a", 2 }, "b", 5 }));
        Func<int> call = () => 1;
        var loop = new Dictionary<string, object?> { ["n"] = 1 };
        loop["self"] = loop;
        foreach (var (val, at, kind) in new (object Val, string At, object Kind)[]
        {
            (call, "", call), (loop, ".self", "a circular reference"), (new[] { 1, double.NaN }, ".1", "System.Double"),
            (new Dictionary<string, object?> { ["at"] = new object[] { call } }, ".at.0", call),
            (new MemoryStream(new byte[] { 1 }), "", "System.IO.MemoryStream"),
        })
        {
            NoJsonForm(BodyOf("form", "v", val), "v" + at, kind);
        }
    }

    [Fact]
    public void PassedAFileOfAMultipartIsTakenOrRefusedAsAWholeBodyIs()
    {
        if (PlClient(null).Item2.Codec.GetValueOrDefault("multipart") == null)
        {
            Console.WriteLine("skip: this SDK sends no multipart");
            return;
        }
        var text = System.Text.Encoding.UTF8.GetBytes("hi");
        foreach (var (val, wanted) in new (object Val, string[] Wanted)[]
        {
            ("hi", new[] { "hi" }), (new System.Text.StringBuilder("hi"), new[] { "hi" }), (text, new[] { "hi" }),
            (new ReadOnlyMemory<byte>(text), new[] { "hi" }), (BinarySource.Bytes(text), new[] { "hi" }),
            (new List<byte[]> { text, text }, new[] { "hi", "hi" }), (7, new[] { "7" }), (2.5, new[] { "2.5" }),
            (true, new[] { "true" }), (new { a = new[] { 1 } }, new[] { "{\"a\":[1]}" }),
            (new OwnKey { Low = 2 }, new[] { "{\"Low\":2}" }), (Day, new[] { "2026-01-02T03:04:05Z" }),
            (new Uri("http://h/a"), new[] { "http://h/a" }), (new object?[] { "a", null, 2 }, new[] { "a", "2" }),
        })
        {
            Assert.Equal(wanted, BodyOf("multipart", "file", val).Split("\r\n--")
                .Select(part => part.Split("\r\n\r\n", 2)).Where(part => 2 == part.Length).Select(part => part[1]).ToArray());
        }
        foreach (var val in new object[]
        {
            new MemoryStream(text), new[] { text }.Select(chunk => chunk), new object[] { "a", new MemoryStream(text) },
        })
        {
            var said = BodyOf("multipart", "file", val);
            Assert.StartsWith("binary_feature_inactive ", said);
            Assert.EndsWith("The multipart field \"file\" holds a stream, which needs the binary feature: " +
                "pass bytes or a source.", said);
        }
        Func<int> call = () => 1;
        foreach (var (val, at, kind) in new (object Val, string At, object Kind)[]
        {
            (new FileInfo("a.txt"), "", "System.IO.FileInfo"), (call, "", call),
            (new StringContent("x"), "", "System.Net.Http.StringContent"), (new object[] { "a", double.NaN }, ".1", "System.Double"),
            (new Dictionary<string, object?> { ["of"] = new MemoryStream(text) }, ".of", "System.IO.MemoryStream"),
        })
        {
            NoJsonForm(BodyOf("multipart", "file", val), "file" + at, kind);
        }
    }

    [Fact]
    public void PassedAnOperationPutsThatTextInItsPathAndTheMembersInItsBody()
    {
        foreach (var op in PlMethods.Keys)
        {
            var driven = new Driven("`body.items`", true) { Hook = ById };
            var given = new Dictionary<string, object?> { ["id"] = new OwnKey { Low = 2 }, ["n"] = new OwnPair(1, 2) };
            if (driven.Run(op, given) is not { } ent)
            {
                continue;
            }
            var writes = op is "create" or "update" or "patch";
            Assert.Equal("http://h/a/own%202" + (writes ? "" : "?From=1&To=2"), driven.Asked["url"]);
            Assert.Equal(writes ? "{\"id\":{\"Low\":2},\"n\":{\"From\":1,\"To\":2}}" : null,
                driven.Asked.GetValueOrDefault("body"));
            ent.Match(new Dictionary<string, object?> { ["id"] = new OwnNote(2) });
            Driven.Call(ent, op, new());
            Assert.Equal("http://h/a/note%202", driven.Asked["url"]);
        }
    }

    [Fact]
    public void PassedTheClientsOptionsTakeSuchAnObject()
    {
        if (new[] { "headers", "params", "server.variable" }.Any(id => true != SdkOption.OPTION[id]?.Active))
        {
            Console.WriteLine("skip: this SDK settles one of the options itself");
            return;
        }
        Assert.Equal("[\"GET\",\"/x/own%207\",\"1.2\"]", Asked(new Dictionary<string, object?> { ["path"] = "x/{id}" },
            ("headers", new Dictionary<string, object?> { ["x-a"] = new OwnPair(1, 2) }),
            ("params", new Dictionary<string, object?> { ["id"] = new OwnKey { Low = 7 } })));
        var zone = new Dictionary<string, object?> { ["zone"] = new OwnPair(1, 2) };
        var client = Plain("http://{zone}.h", ("server", new Dictionary<string, object?> { ["variable"] = zone }));
        Assert.StartsWith("http://1.2.h/", client.Prepare(new() { ["path"] = "x" })["url"] as string);
    }

    [Fact]
    public void PassedTestModeFindsTheRecordSuchAnIdNames()
    {
        var (plain, _) = PlClient(null);
        foreach (var name in PlEntities(plain).Select(ent => ent.GetName()).ToList())
        {
            var points = StructUtils.GetPath(plain.GetRootCtx().Config,
                StructUtils.Jt("entity", name, "op", "load", "points")) as List<object?>;
            if (points is not { Count: 1 } || StructUtils.GetPath(points[0], "args.query") != null
                || StructUtils.GetProp(StructUtils.GetProp(points[0], "select"), "$action") != null
                || "raw".Equals(StructUtils.GetPath(points[0], "response.kind"))
                || StructUtils.GetPath(points[0], "args.params") is not List<object?> { Count: 1 } ids
                || !"id".Equals(StructUtils.GetProp(ids[0], "name")))
            {
                continue;
            }
            var had = SdkSchema.Entityspec.GetValueOrDefault(name);
            SdkSchema.Entityspec[name] = new Dictionary<string, object?>
            {
                ["op"] = new Dictionary<string, object?>
                {
                    ["load"] = new Dictionary<string, object?> { ["id"] = "`$STRING`" },
                },
            };
            try
            {
                var given = new (string Text, object Id)[]
                {
                    ("own 1", new OwnKey { Low = 1 }), ("note 2", new OwnNote(2)), ("1.2", new OwnPair(1, 2)),
                };
                var seeds = given.ToDictionary(one => one.Text,
                    one => (object?)new Dictionary<string, object?> { ["id"] = one.Text });
                var checking = new Dictionary<string, object?> { ["active"] = Fh.HasFeature("validate") };
                var client = ProjectNameSDK.TestSDK(new() { ["entity"] = new Dictionary<string, object?> { [name] = seeds } },
                    TestRunner.AtPath(new Dictionary<string, object?>
                    {
                        ["feature"] = new Dictionary<string, object?> { ["validate"] = checking },
                    }));
                foreach (var (text, id) in given)
                {
                    var ent = (ProjectNameEntityBase)PlEntities(client).First(one => name == one.GetName());
                    ent.Load(new() { ["id"] = id }, null);
                    Assert.Equal(text, StructUtils.GetProp(ent.Data(), "id"));
                }
            }
            finally
            {
                if (had == null)
                {
                    SdkSchema.Entityspec.Remove(name);
                }
                else
                {
                    SdkSchema.Entityspec[name] = had;
                }
            }
            return;
        }
        Console.WriteLine("skip: this SDK has no record loaded by its id alone");
    }

    [Fact]
    public void PassedARecordTestModeKeepsHoldsItsIdAsThatTextAndAFieldAsItsMembers()
    {
        var (client, utility) = PlClient(null);
        if (PlAnEntity(client) is not { } ent)
        {
            Console.WriteLine("skip: this SDK has no entity");
            return;
        }
        string Ran(string op, Dictionary<string, object?> given)
        {
            var matches = op is "load" or "remove";
            var ctx = utility.MakeContext(new() { ["opname"] = op, ["entity"] = ent }, client.GetRootCtx());
            ctx.Op = new Operation(new() { ["name"] = op, ["entity"] = ent.GetName(), ["input"] = "data" });
            ctx.Point = new Dictionary<string, object?>
            {
                ["parts"] = new List<object?> { "{id}" },
                ["args"] = new Dictionary<string, object?> { ["params"] = new List<object?> { Arg("param", "id", "id") } },
            };
            ctx.Reqdata = matches ? new() : given;
            ctx.Reqmatch = matches ? given : new();
            var res = client.GetRootCtx().Utility!.Fetcher(ctx, "", new());
            var held = ((Func<object?>)StructUtils.GetProp(res, "json")!)();
            return StructUtils.GetProp(res, "status") + " " + (held == null ? "" : Shown(
                new[] { "id", "n", "of" }.Where(name => StructUtils.GetProp(held, name) != null)
                    .ToDictionary(name => name, name => StructUtils.GetProp(held, name))));
        }
        var key = new OwnKey { Low = 9 };
        Assert.Equal("200 {\"id\":\"own 9\",\"of\":{\"Low\":1}}",
            Ran("create", new() { ["id"] = key, ["of"] = new OwnKey { Low = 1 } }));
        Assert.Equal("200 {\"id\":\"own 9\",\"n\":1,\"of\":{\"Low\":1}}", Ran("update", new() { ["id"] = key, ["n"] = 1 }));
        Assert.Equal("200 ", Ran("remove", new() { ["id"] = key }));
        Assert.Equal("404 ", Ran("load", new() { ["id"] = "own 9" }));
    }

    [Fact]
    public void PassedAGraphqlArgumentIsThatTextAndAnInputObjectHoldsTheMembers()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.Op = new Operation(new() { ["name"] = "update", ["input"] = "data" });
        ctx.Point = new Dictionary<string, object?>
        {
            ["args"] = new Dictionary<string, object?>
            {
                ["params"] = new List<object?> { Arg("param", "id", "id"), Arg("param", "line", "line") },
            },
            ["graphql"] = new Dictionary<string, object?>
            {
                ["doc"] = "doc",
                ["vars"] = new List<object?>
                {
                    new Dictionary<string, object?> { ["name"] = "noteId", ["from"] = "id" },
                    new Dictionary<string, object?> { ["name"] = "line", ["from"] = "line", ["json"] = true },
                    new Dictionary<string, object?> { ["name"] = "input", ["from"] = "" },
                },
            },
        };
        ctx.Reqdata = new Dictionary<string, object?>
        {
            ["id"] = new OwnNote(2), ["line"] = new OwnKey { Low = 1 }, ["n"] = new OwnKey { Low = 3 },
        };
        Assert.Equal("{\"query\":\"doc\",\"variables\":{\"input\":{\"n\":{\"Low\":3}},\"line\":{\"Low\":1}," +
            "\"noteId\":\"note 2\"}}", SentBody(utility.GraphqlBody(ctx), new Dictionary<string, object?>
        {
            ["body"] = new Dictionary<string, object?> { ["kind"] = "json" },
        }));
    }

    // A double holds 2^53 and the number after it as one.
    [Fact]
    public void PassedANumberGoesOutAsJavaScriptWritesIt()
    {
        var (client, utility) = PlClient(null);
        foreach (var (value, wanted) in new (object Value, string Wanted)[]
        {
            (12345678.9, "12345678.9"), (0.0005, "0.0005"), (0.00005, "0.00005"), (0.000001, "0.000001"), (0.0000005, "5e-7"),
            (-0.0000000015, "-1.5e-9"), (1767225600.123456, "1767225600.123456"), (0.1 + 0.2, "0.30000000000000004"),
            (2.0, "2"), (-0.0, "0"), (1e20, "100000000000000000000"), (123456789012345683968.0, "123456789012345680000"),
            (1e21, "1e+21"), (1.5e300, "1.5e+300"), (0.1f, "0.1"), (1e10f, "10000000000"),
            (9007199254740993, "9007199254740993"), (ulong.MaxValue, "18446744073709551615"),
            (System.Numerics.BigInteger.Pow(10, 30), "1000000000000000000000000000000"),
            (0.00005m, "0.00005"), (1e3m, "1000"), (2.50m, "2.50"), (12345678901234567890.5m, "12345678901234567890.5"),
            (System.Text.Json.JsonDocument.Parse("5e-5").RootElement, "0.00005"),
        })
        {
            var sent = StructUtils.EscUrl(wanted);
            Assert.Equal("[\"GET\",\"/x/" + sent + "?q=" + sent + "&q=1\",\"" + wanted + "\"]", Asked(new()
            {
                ["path"] = "x/{id}", ["params"] = new Dictionary<string, object?> { ["id"] = value },
                ["query"] = new Dictionary<string, object?> { ["q"] = new[] { value, 1 } },
                ["headers"] = new Dictionary<string, object?> { ["x-a"] = value },
            }).Replace("\\u002B", "+"));
            var ctx = PlCtx(client, utility, null);
            ctx.Reqmatch = new Dictionary<string, object?> { ["sid"] = SdkUtility.Plain(value) };
            var sid = new Dictionary<string, object?> { ["name"] = "sid", ["orig"] = "sid", ["kind"] = "cookie" };
            ctx.Point = new Dictionary<string, object?>
            {
                ["args"] = new Dictionary<string, object?> { ["cookie"] = new List<object?> { sid } },
            };
            Assert.Equal("sid=" + sent, utility.PrepareHeaders(ctx)["cookie"]);
            Assert.Equal(wanted, SdkUtility.ItemText(SdkUtility.Plain(value)));
        }
        Assert.Equal("[\"GET\",\"/x/0.00005?q=10000000000&q=5e-7\",null]", Asked(new()
        {
            ["path"] = "x/{id}", ["params"] = new { id = 0.00005 }, ["query"] = new { q = new[] { 1e10f, 0.0000005f } },
        }));
    }

    [Fact]
    public void PassedANumberThatIsACredentialIsASecretInEachOfItsTexts()
    {
        var (client, utility) = PlClient(null);
        var ctx = PlCtx(client, utility, null);
        ctx.CleanCfg = SdkUtility.MakeCleanConfig(new Dictionary<string, object?> { ["keys"] = new List<object?> { "apikey" } });
        SdkUtility.CleanAddSensitive(ctx, new Dictionary<string, object?> { ["apikey"] = 0.00005 });
        foreach (var text in new[] { "5E-05", StructUtils.Stringify(0.00005), "0.00005" })
        {
            Assert.Equal("q=[redacted]", utility.Clean(ctx, "q=" + text));
        }
    }

    [Theory]
    [InlineData("headers", "X-A: 1")]
    [InlineData("query", 5)]
    [InlineData("params", new[] { "id" })]
    public void PassedADirectCallRefusesAnArgumentThatHoldsNoNames(string name, object value)
    {
        Assert.Equal("request_args_invalid", Asked(new Dictionary<string, object?> { ["path"] = "x", [name] = value }));
    }

    [Fact]
    public void PassedTheHeadersAndParamsOptionsTakeTheSameForms()
    {
        if (new[] { "headers", "params" }.Any(id => true != SdkOption.OPTION[id]?.Active))
        {
            Console.WriteLine("skip: this SDK settles one of the options itself");
            return;
        }
        foreach (var (headers, ids) in new (object?, object?)[]
        {
            (new Dictionary<string, object?> { ["x-a"] = "one" }, new Dictionary<string, object?> { ["id"] = 7 }),
            (new Dictionary<string, string> { ["x-a"] = "one" }, new { id = 7 }), (new[] { ("x-a", "one") }, new[] { ("id", 7) }),
        })
        {
            Assert.Equal("[\"GET\",\"/x/7\",\"one\"]", Asked(new Dictionary<string, object?> { ["path"] = "x/{id}" },
                ("headers", headers), ("params", ids)));
        }
    }
}
