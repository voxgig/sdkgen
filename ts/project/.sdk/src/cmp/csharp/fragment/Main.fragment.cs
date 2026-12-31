// ProjectName SDK client.

using Voxgig.Struct;

using ProjectNameSdk.Feature;

namespace ProjectNameSdk;

public class ProjectNameSDK
{
    // NOTE: type references in EXPRESSION position are `global::`-qualified
    // throughout this class. Entity accessors are PascalCase methods declared
    // on it (see MainEntity_csharp), so an entity named `utility` declares
    // `Utility(...)` here and C# then resolves the simple name `Utility` in an
    // expression to the METHOD, not the type: "'X.Utility(...)' is a method,
    // which is not valid in the given context". Qualifying makes the class
    // immune to that whatever the API names its entities. Type POSITIONS
    // (field and return types) are unaffected and stay unqualified.

    public string Mode = "live";
    private readonly Dictionary<string, object?> _options;
    private readonly Utility _utility;
    public List<BaseFeature> Features = new();
    // Signs a redirect hop the transport follows; set by a signing feature.
    public Func<Context, string, Dictionary<string, object?>, Dictionary<string, object?>>? Signer;
    private readonly Context _rootctx;

    // The active binary feature, set by its Init; named so no entity accessor can be.
    internal IBinaryTransfers? _binary;

    // What the secrets feature resolved for a record, where it is active.
    internal Func<string, string?>? _secrets;

    public ProjectNameSDK(Dictionary<string, object?>? options = null)
    {
        _utility = new Utility();

        // The process-wide config (sdkgen rung L2): read-only on the request
        // path, so every client shares one rather than rebuilding it.
        var config = global::ProjectNameSdk.SdkConfig.SharedConfig();

        _rootctx = _utility.MakeContext(new Dictionary<string, object?>
        {
            ["client"] = this,
            ["utility"] = _utility,
            ["config"] = config,
            ["options"] = options,
            ["shared"] = new Dictionary<string, object?>(),
        }, null);

        _options = _utility.MakeOptions(_rootctx);

        var rootctx = _rootctx;

        if (global::ProjectNameSdk.Util.SdkOption.FeatureOption(rootctx, "test", "active") is true)
        {
            Mode = "test";
        }

        // The client reads the table MakeOptions built; the root context holds
        // a copy of the options made here, so a write into it reaches no request.
        _rootctx.Options = global::Voxgig.Struct.StructUtils.Clone(_options) as Dictionary<string, object?>;

        // Add features in the resolved order (MakeOptions puts an explicit
        // list order first, else defaults to test-first). Ordering matters:
        // the `test` feature installs the base mock transport and the features
        // whose model declares `transport: 'wrap'` wrap whatever is
        // current, so `test` must be added before them to sit at the base of
        // the chain.
        var featureOrder = global::ProjectNameSdk.Util.SdkOption.Option(rootctx,
            global::ProjectNameSdk.Util.SdkOption.DERIVED.FeatureOrder) as List<string>
            ?? new List<string>();
        bool Active(string fname) =>
            global::ProjectNameSdk.Util.SdkOption.FeatureOption(rootctx, fname, "active") is true;
        var extend = (global::ProjectNameSdk.Util.SdkOption.Option(rootctx,
            global::ProjectNameSdk.Util.SdkOption.OPTION["extend"]) as List<object?>)
            ?.OfType<BaseFeature>().ToList() ?? new List<BaseFeature>();
        var placed = new List<BaseFeature>();
        foreach (var fname in featureOrder)
        {
            if (!Active(fname))
            {
                continue;
            }
            var gen = global::ProjectNameSdk.SdkConfig.MakeFeature(fname);
            // An active name with no generated class is legal when an
            // extend-supplied instance carries that name (station's adopt
            // path): the instance takes the slot the order gives its name.
            var carried = gen.GetName() == fname ? null : extend.FirstOrDefault(f => f.GetName() == fname);
            if (carried != null)
            {
                placed.Add(carried);
                _utility.FeatureAdd(_rootctx, carried);
                continue;
            }
            _utility.FeatureAdd(_rootctx, gen);
        }

        // An extend feature is active by its option, else by its own flag.
        bool ExtActive(BaseFeature feat) =>
            global::ProjectNameSdk.Util.SdkOption.FeatureOption(rootctx, feat.GetName(), "active") is bool fab
                ? fab : feat.GetActive();
        foreach (var feat in extend)
        {
            if (!placed.Any(p => ReferenceEquals(p, feat)) && ExtActive(feat))
            {
                _utility.FeatureAdd(_rootctx, feat);
            }
        }

        // Base features init first, then the check of a bare request wraps their
        // transport, then signers, wherever they sit in the order, then the rest.
        var cfgfeature = global::ProjectNameSdk.Helpers.ToMapAny(global::Voxgig.Struct.StructUtils.GetProp(config, "feature"));
        object? Role(BaseFeature feat) => global::Voxgig.Struct.StructUtils.GetProp(
            global::Voxgig.Struct.StructUtils.GetProp(cfgfeature, feat.GetName()), "transport");
        var rest = Features.Where(f => !"sign".Equals(Role(f))).ToList();
        var at = rest.FindLastIndex(f => "base".Equals(Role(f))) + 1;
        var signers = Features.Where(f => "sign".Equals(Role(f))).ToList();
        foreach (var f in rest.Take(at).ToList())
        {
            _utility.FeatureInit(_rootctx, f);
        }
        _utility.Fetcher = global::ProjectNameSdk.Util.SdkUtility.BareGuard(_utility.Fetcher);
        foreach (var f in signers.Concat(rest.Skip(at)).ToList())
        {
            _utility.FeatureInit(_rootctx, f);
        }

        _utility.FeatureHook(_rootctx, "PostConstruct");
    }

    public Dictionary<string, object?> Options()
    {
        return global::Voxgig.Struct.StructUtils.Clone(_options) as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
    }

    public Utility GetUtility()
    {
        return global::ProjectNameSdk.Utility.Copy(_utility);
    }

    public Context GetRootCtx()
    {
        return _rootctx;
    }

    public Dictionary<string, object?> Prepare(Dictionary<string, object?>? fetchargs)
    {
        var utility = _utility;

        fetchargs = ReadArgs(fetchargs);

        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "prepare",
            ["ctrl"] = global::ProjectNameSdk.Util.SdkUtility.DirectCtrl(fetchargs),
        }, _rootctx);
        ctx.Out["direct"] = fetchargs;

        var path = global::Voxgig.Struct.StructUtils.GetProp(fetchargs, "path") as string ?? "";
        var method = global::Voxgig.Struct.StructUtils.GetProp(fetchargs, "method") as string ?? "";
        if (method == "")
        {
            method = "GET";
        }
        method = method.ToUpperInvariant();

        if (!global::ProjectNameSdk.Util.SdkOption.Allows(global::ProjectNameSdk.Util.SdkOption.Option(ctx,
            global::ProjectNameSdk.Util.SdkOption.DERIVED.AllowMethod), method))
        {
            var allowMethod = global::ProjectNameSdk.Util.SdkOption.ListText(global::ProjectNameSdk.Util.SdkOption.Option(ctx,
                global::ProjectNameSdk.Util.SdkOption.OPTION["allow.method"]));
            throw ctx.MakeError("spec_method_allow",
                "Method \"" + method + "\" not allowed by SDK option " +
                global::ProjectNameSdk.Util.SdkOption.Path("allow.method") + " value: \"" +
                allowMethod + "\"");
        }

        var pathParams = global::ProjectNameSdk.Util.SdkUtility.DirectParams(ctx, path,
            global::ProjectNameSdk.Helpers.ToMapAny(global::Voxgig.Struct.StructUtils.GetProp(fetchargs, "params")));
        var query = global::ProjectNameSdk.Util.SdkUtility.Copied(
            global::Voxgig.Struct.StructUtils.GetProp(fetchargs, "query"));

        var headers = utility.PrepareHeaders(ctx);

        var basev = global::ProjectNameSdk.Util.SdkOption.Option(ctx,
            global::ProjectNameSdk.Util.SdkOption.OPTION["base"]) as string ?? "";
        var prefix = global::ProjectNameSdk.Util.SdkOption.Option(ctx,
            global::ProjectNameSdk.Util.SdkOption.OPTION["path.prefix"]) as string ?? "";
        var suffix = global::ProjectNameSdk.Util.SdkOption.Option(ctx,
            global::ProjectNameSdk.Util.SdkOption.OPTION["path.suffix"]) as string ?? "";

        ctx.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = basev,
            ["prefix"] = prefix,
            ["suffix"] = suffix,
            ["path"] = path,
            ["method"] = method,
            ["params"] = pathParams,
            ["query"] = query,
            ["headers"] = headers,
            ["body"] = global::Voxgig.Struct.StructUtils.GetProp(fetchargs, "body"),
            ["step"] = "start",
        });

        // A raw request has no point to declare its response type, so it asks
        // for the JSON it reads: an API that negotiates on Accept otherwise
        // answers in its own default format. A caller's own accept wins.
        var hasAccept = false;
        foreach (var key in ctx.Spec.Headers.Keys)
        {
            if (string.Equals(key, "accept", StringComparison.OrdinalIgnoreCase))
            {
                hasAccept = true;
                break;
            }
        }
        if (!hasAccept)
        {
            ctx.Spec.Headers["accept"] = "application/json";
        }

        utility.PrepareAuth(ctx);

        return utility.MakeFetchDef(ctx);
    }

    // Raw endpoint access is operator-controllable, like every entity op.
    // Blocking it means denying BOTH the 'direct' and 'graphql' tokens,
    // since either one reaches the same endpoint.
    public Dictionary<string, object?> Direct(Dictionary<string, object?>? fetchargs)
    {
        if (!OpAllowed("direct"))
        {
            return OpDenied("direct");
        }

        return RawRequest(fetchargs);
    }

    // Is this raw-access op permitted by the SDK's allow.op option?
    private bool OpAllowed(string op)
    {
        return global::ProjectNameSdk.Util.SdkOption.Allows(global::ProjectNameSdk.Util.SdkOption.Option(_rootctx,
            global::ProjectNameSdk.Util.SdkOption.DERIVED.AllowOp), op);
    }

    private Dictionary<string, object?> OpDenied(string op)
    {
        var allow = global::ProjectNameSdk.Util.SdkOption.ListText(global::ProjectNameSdk.Util.SdkOption.Option(_rootctx,
            global::ProjectNameSdk.Util.SdkOption.OPTION["allow.op"]));
        return new Dictionary<string, object?>
        {
            ["ok"] = false,
            ["err"] = new Exception("ProjectNameSDK: " + op +
                ": operation not allowed by SDK option " +
                global::ProjectNameSdk.Util.SdkOption.Path("allow.op") + " value: \"" +
                allow + "\""),
        };
    }

    // A raw request's arguments, or the error that names one it cannot read.
    private Dictionary<string, object?> ReadArgs(Dictionary<string, object?>? given)
    {
        try
        {
            return global::ProjectNameSdk.Util.SdkUtility.DirectArgs(given);
        }
        catch (ArgumentException err)
        {
            throw _utility.MakeContext(new Dictionary<string, object?> { ["opname"] = "prepare" }, _rootctx)
                .MakeError("request_args_invalid", err.Message);
        }
    }

    // Ungated request path shared by Direct and Graphql, each of which
    // checks its own allow.op token first. Private, rather than a flag on
    // fetchargs: a caller-supplied marker would let anyone opt straight back
    // out of the gate by passing it.
    private Dictionary<string, object?> RawRequest(Dictionary<string, object?>? fetchargs)
    {
        var utility = _utility;

        Dictionary<string, object?> fetchdef;
        try
        {
            fetchargs = ReadArgs(fetchargs);
            fetchdef = Prepare(fetchargs);
        }
        catch (Exception err)
        {
            return new Dictionary<string, object?>
            {
                ["ok"] = false,
                ["err"] = CleanErr(_rootctx, err),
            };
        }

        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "direct",
            ["ctrl"] = global::ProjectNameSdk.Util.SdkUtility.DirectCtrl(fetchargs),
        }, _rootctx);
        ctx.Out["direct"] = fetchargs;

        var url = fetchdef.TryGetValue("url", out var u) ? u as string ?? "" : "";

        object? fetched;
        try
        {
            fetched = utility.Fetcher(ctx, url, fetchdef);
        }
        catch (Exception fetchErr)
        {
            return new Dictionary<string, object?>
            {
                ["ok"] = false,
                ["err"] = CleanErr(ctx, fetchErr),
            };
        }

        if (fetched == null)
        {
            return new Dictionary<string, object?>
            {
                ["ok"] = false,
                ["err"] = ctx.MakeError("direct_no_response", "response: undefined"),
            };
        }

        if (fetched is Dictionary<string, object?> fm)
        {
            var status = global::ProjectNameSdk.Helpers.ToInt(global::Voxgig.Struct.StructUtils.GetProp(fm, "status"));
            var headers = global::Voxgig.Struct.StructUtils.GetProp(fm, "headers");

            // No-body responses (204, 304) and explicit zero content-length
            // must skip JSON parsing - calling json() on an empty body errors.
            var contentLength = "";
            if (headers is Dictionary<string, object?> hm &&
                hm.TryGetValue("content-length", out var cl) && cl != null)
            {
                contentLength = global::Voxgig.Struct.StructUtils.Stringify(cl);
            }
            var noBody = status == 204 || status == 304 || contentLength == "0";
            var events = global::ProjectNameSdk.Util.SdkUtility.IsEventStream(status, headers);

            object? jsonData = null;
            Exception? thrown = null;
            if (!noBody && global::ProjectNameSdk.Response.HasBody(fm) &&
                global::Voxgig.Struct.StructUtils.GetProp(fm, "json") is Func<object?> jf)
            {
                try
                {
                    jsonData = jf();
                }
                catch (Exception err)
                {
                    thrown = err;
                }
            }

            Exception? bodyErr = null;
            var body = global::Voxgig.Struct.StructUtils.GetProp(fm, "body");
            if (!noBody && !(events && body is string) &&
                (thrown != null || global::Voxgig.Struct.StructUtils.GetProp(fm, "unreadable") is true))
            {
                var failed = status >= 200 && status < 300 ? null : ctx.MakeError("request_status",
                    "request: " + status + ": " + global::Voxgig.Struct.StructUtils.GetProp(fm, "statusText"));
                var sent = fetchdef.TryGetValue("headers", out var given) ? given : null;
                bodyErr = thrown == null
                    ? global::ProjectNameSdk.Response.UnreadableBody(ctx, status, headers, body, sent, failed)
                    : global::ProjectNameSdk.Response.BodyError(ctx, status, headers, sent, failed, thrown);
            }

            var direct = new Dictionary<string, object?>
            {
                ["ok"] = bodyErr == null && status >= 200 && status < 300,
                ["status"] = status,
                ["headers"] = headers,
                ["data"] = jsonData,
            };
            // Bytes are not text: decoding them would invent characters.
            var text = noBody ? "" : body;
            if (text is string && !global::ProjectNameSdk.Response.IsBinary(null,
                global::ProjectNameSdk.Response.HeaderValue(headers, "content-type")))
            {
                direct["text"] = text;
                if (events)
                {
                    direct["data"] ??= text;
                }
            }
            if (bodyErr is ProjectNameError coded)
            {
                coded.Status = status;
            }
            if (bodyErr != null)
            {
                direct["err"] = CleanErr(ctx, bodyErr);
            }
            // No reader is handed on: a body Direct did not read is let go.
            global::ProjectNameSdk.Util.SdkUtility.Release(fm);
            return direct;
        }

        return new Dictionary<string, object?>
        {
            ["ok"] = false,
            ["err"] = ctx.MakeError("direct_invalid", "invalid response type"),
        };
    }

    // A raw request returns its error rather than passing it through MakeError.
    private Exception CleanErr(Context ctx, Exception err)
    {
        return _utility.Clean(ctx, err) as Exception ?? err;
    }

    // Raw GraphQL access: the pressure valve that makes the generated
    // surface's deliberate omissions (per-call selection sets, typed filter
    // builders, batching, subscriptions) livable — the whole schema stays
    // reachable.
    //
    // Thin wrapper over the same prepare/fetch path Direct uses, with the
    // one thing raw Direct cannot do for GraphQL: a GraphQL failure rides
    // HTTP 200 as a top-level `errors` array, so status alone would report a
    // failed query as ok.
    //
    // NOTE: like Direct, this bypasses the feature pipeline: no feature
    // hook runs on this path.
    public Dictionary<string, object?> Graphql(string query,
        Dictionary<string, object?>? variables = null,
        Dictionary<string, object?>? ctrl = null)
    {
        if (!OpAllowed("graphql"))
        {
            return OpDenied("graphql");
        }

        var res = RawRequest(new Dictionary<string, object?>
        {
            ["method"] = "POST",
            ["headers"] = new Dictionary<string, object?>
            {
                ["content-type"] = "application/json",
            },
            ["body"] = new Dictionary<string, object?>
            {
                ["query"] = query,
                ["variables"] = variables ?? new Dictionary<string, object?>(),
            },
            ["ctrl"] = ctrl ?? new Dictionary<string, object?>(),
        });

        // Errors are read BEFORE any status check: a GraphQL parse or
        // validation failure comes back as HTTP 400 carrying the standard
        // { errors: [...] } body, and the raw path represents a non-2xx as
        // ok:false with no err — so returning early on status would discard
        // the server's own diagnostics, which are the only useful part of
        // that response.
        var errors = global::Voxgig.Struct.StructUtils.GetPath(res, global::Voxgig.Struct.StructUtils.Jt("data", "errors"))
            as List<object?>;

        if (null != errors && 0 < errors.Count)
        {
            var msg = global::Voxgig.Struct.StructUtils.GetProp(errors[0], "message") as string;
            if (string.IsNullOrEmpty(msg))
            {
                msg = "graphql error";
            }
            var failed = _rootctx.MakeError(global::ProjectNameSdk.Util.SdkUtility.GraphqlErrorCode(errors[0]),
                "ProjectNameSDK: graphql: " + msg);
            failed.Status = res["status"] is int status ? status : -1;
            res["ok"] = false;
            res["err"] = CleanErr(_rootctx, failed);
            res["graphql"] = errors;
        }

        return res;
    }

    // <[SLOT]>

    public static ProjectNameSDK TestSDK(Dictionary<string, object?>? testopts,
        Dictionary<string, object?>? sdkopts)
    {
        sdkopts = global::ProjectNameSdk.Util.SdkUtility.OwnCopy(sdkopts ?? new Dictionary<string, object?>())
            as Dictionary<string, object?> ?? new Dictionary<string, object?>();

        testopts = global::ProjectNameSdk.Util.SdkUtility.OwnCopy(testopts ?? new Dictionary<string, object?>())
            as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        testopts["active"] = true;

        global::Voxgig.Struct.StructUtils.SetPath(sdkopts,
            global::ProjectNameSdk.Util.SdkOption.Path("feature") + ".test", new Dictionary<string, object?>());
        foreach (var kv in testopts)
        {
            global::Voxgig.Struct.StructUtils.SetPath(sdkopts,
                global::ProjectNameSdk.Util.SdkOption.FeaturePath("test", kv.Key), kv.Value);
        }

        var sdk = new ProjectNameSDK(sdkopts)
        {
            Mode = "test",
        };

        return sdk;
    }
}
