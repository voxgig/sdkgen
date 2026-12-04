// In-memory mock transport for testing without a live server. Serves the
// per-entity fixture data supplied via the test feature options (`entity`)
// and answers CRUD requests the way a REST server would. An optional `net`
// block layers deterministic network-behaviour simulation (latency,
// first-N failures, connection errors, offline) over the mock.

using System.Text;

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class TestFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private int _netcalls;

    public TestFeature()
    {
        Version = "0.0.1";
        Name = "test";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;

        var entity = Helpers.ToMapAny(StructUtils.GetProp(options, "entity"))
            ?? new Dictionary<string, object?>();

        _client!.Mode = "test";

        // Ensure entity ids are correct.
        StructUtils.Walk(entity, (key, val, parent, path) =>
        {
            if (path.Count == 2 && val is Dictionary<string, object?> m && key != null)
            {
                m["id"] = StructUtils.StrKey(key);
                var idField = DeclaredIdField(ctx.Config, StructUtils.StrKey(path[0]));
                if (idField != null)
                {
                    m[idField] = StructUtils.StrKey(key);
                }
            }
            return val;
        });

        FetcherFunc testFetcher = (ctx2, _fullurl, _fetchdef) =>
        {
            // THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
            // `transform.res: `body.item`` describes an API that answers
            // {"item": {...}}, and the response transform unwraps that key on
            // the way back. Returning the bare payload means the transform
            // unwraps a property that is not there and the caller gets
            // nothing. Mirrors the go/ts/lua/php mocks.
            //
            // NOT `static`: it closes over ctx2 to read the point, which is
            // how go's mock does it too.
            object? Envelope(object? data)
            {
                if (data == null || ctx2.Point == null) { return data; }
                var tm = StructUtils.GetProp(ctx2.Point, "transform");
                var key = ItemEnvelopeKey(StructUtils.GetProp(tm, "res"));
                if (key != null && data is System.Collections.IList items)
                {
                    var wrapped = new List<object?>();
                    foreach (var item in items)
                    {
                        wrapped.Add(new Dictionary<string, object?> { [key] = item });
                    }
                    return wrapped;
                }
                if (StructUtils.GetProp(tm, "res") is not string spec) { return data; }
                // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
                // GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
                if (!spec.StartsWith("`body.") || !spec.EndsWith("`") || spec.Length < 8)
                {
                    return data;
                }
                var inner = spec.Substring(6, spec.Length - 7);
                if (inner.Length == 0) { return data; }
                var segs = inner.Split('.');
                object? built = data;
                for (var i = segs.Length - 1; 0 <= i; i--)
                {
                    built = new Dictionary<string, object?> { [segs[i]] = built };
                }
                return built;
            }

            Dictionary<string, object?> Respond(int status, object? data,
                Dictionary<string, object?>? extra)
            {
                var payload = Envelope(data);
                var res = new Dictionary<string, object?>
                {
                    ["status"] = status,
                    ["statusText"] = "OK",
                    ["json"] = (Func<object?>)(() => payload),
                    // Bytes, not text: the mock offers no text.
                    ["body"] = Encoding.UTF8.GetBytes("not-used"),
                };
                if (extra != null)
                {
                    foreach (var kv in extra)
                    {
                        res[kv.Key] = kv.Value;
                    }
                }
                return res;
            }

            var op = ctx2.Op!;
            var entmap = Helpers.ToMapAny(StructUtils.GetProp(entity, op.Entity))
                ?? new Dictionary<string, object?>();

            if (op.Name == "load")
            {
                var args = BuildArgs(ctx2, op, ctx2.Reqmatch);
                var found = StructUtils.Select(entmap, args);
                var ent = StructUtils.GetElem(found, 0);
                if (ent == null)
                {
                    return Respond(404, null, new Dictionary<string, object?>
                    {
                        ["statusText"] = "Not found",
                    });
                }
                StructUtils.DelProp(ent, "$KEY");
                var outval = StructUtils.Clone(ent);
                return Respond(200, outval, null);
            }
            else if (op.Name == "list")
            {
                var args = BuildArgs(ctx2, op, ctx2.Reqmatch);
                var found = StructUtils.Select(entmap, args);
                if (found == null)
                {
                    return Respond(404, null, new Dictionary<string, object?>
                    {
                        ["statusText"] = "Not found",
                    });
                }
                foreach (var item in found)
                {
                    StructUtils.DelProp(item, "$KEY");
                }
                var outval = StructUtils.Clone(found);
                return Respond(200, outval, null);
            }
            else if (op.Name == "update" || op.Name == "patch")
            {
                var args = BuildArgs(ctx2, op, Record(ctx2.Reqdata));
                var found = StructUtils.Select(entmap, args);
                var ent = StructUtils.GetElem(found, 0);
                if (ent == null)
                {
                    // update miss: 404, never another record
                    return Respond(404, null, new Dictionary<string, object?>
                    {
                        ["statusText"] = "Not found",
                    });
                }
                if (ent is Dictionary<string, object?> && ctx2.Reqdata != null)
                {
                    StructUtils.Merge(new List<object?> { ent, Record(ctx2.Reqdata) });
                }
                StructUtils.DelProp(ent, "$KEY");
                var outval = StructUtils.Clone(ent);
                return Respond(200, outval, null);
            }
            else if (op.Name == "remove")
            {
                var args = BuildArgs(ctx2, op, ctx2.Reqmatch);
                var found = StructUtils.Select(entmap, args);
                var ent = StructUtils.GetElem(found, 0);
                // Remove only the first matched entity. If nothing matches,
                // succeed as a no-op rather than erroring.
                if (ent is Dictionary<string, object?> entm2)
                {
                    var id = StructUtils.GetProp(entm2, "id");
                    StructUtils.DelProp(entmap, id);
                }
                return Respond(200, null, null);
            }
            else if (op.Name == "create")
            {
                _ = BuildArgs(ctx2, op, ctx2.Reqdata);
                var id = SdkUtility.ParamValue(ctx2, ctx2.Point, "id");
                id ??= string.Format("{0:x4}{1:x4}{2:x4}{3:x4}",
                    Random.Shared.Next(0x10000), Random.Shared.Next(0x10000),
                    Random.Shared.Next(0x10000), Random.Shared.Next(0x10000));

                var ent = StructUtils.Clone(Record(ctx2.Reqdata));
                if (ent is Dictionary<string, object?> entm)
                {
                    entm["id"] = id;
                    var idField = DeclaredIdField(ctx2.Config, op.Entity);
                    if (idField != null && StructUtils.GetProp(entm, idField) == null)
                    {
                        entm[idField] = id;
                    }
                    if (id is string idStr)
                    {
                        entmap![idStr] = entm;
                    }
                    StructUtils.DelProp(entm, "$KEY");
                    var outval = StructUtils.Clone(entm);
                    return Respond(200, outval, null);
                }
                return Respond(200, ent, null);
            }

            return Respond(404, null, new Dictionary<string, object?>
            {
                ["statusText"] = "Unknown operation",
            });
        };

        // Optional network behaviour simulation over the mock transport.
        // Enable per test via `TestSDK(new(){["net"]=...}, null)`. When `net`
        // is absent the mock behaves exactly as before (no wrapping), so
        // existing generated tests are unaffected.
        var net = Helpers.ToMapAny(StructUtils.GetProp(options, "net"));
        ctx.Utility!.Fetcher = net == null ? testFetcher : MakeNetsim(net, testFetcher);
    }

    // MakeNetsim wraps a transport with simulated network conditions: latency
    // (fixed or {min,max}), a budget of first-N failures (`failTimes` ->
    // `failStatus`), first-N connection errors (`errorTimes`), or a hard
    // `offline` outage. Counter-driven, so simulations are deterministic
    // across a test.
    private FetcherFunc MakeNetsim(Dictionary<string, object?> net, FetcherFunc inner)
    {
        _netcalls = 0;

        int PickLatency()
        {
            if (!net.TryGetValue("latency", out var l) || l == null)
            {
                return 0;
            }
            if (l is Dictionary<string, object?> lm)
            {
                var min = FoptInt(lm, "min", 0);
                var max = FoptInt(lm, "max", min);
                if (max <= min)
                {
                    return min;
                }
                return min + ((max - min) >> 1);
            }
            var fixedMs = FoptInt(net, "latency", 0);
            return fixedMs < 0 ? 0 : fixedMs;
        }

        void SleepMs(Context ctx, Dictionary<string, object?> fetchdef, int ms)
        {
            if (FWait(net, fetchdef, ms))
            {
                throw ctx.MakeError("request_aborted", "request aborted");
            }
        }

        return (ctx, url, fetchdef) =>
        {
            _netcalls++;
            var call = _netcalls;

            if (net.TryGetValue("offline", out var off) && off is bool netOffline && netOffline)
            {
                SleepMs(ctx, fetchdef, PickLatency());
                throw ctx.MakeError("netsim_offline",
                    "Simulated network offline (URL was: \"" + url + "\")");
            }
            if (call <= FoptInt(net, "errorTimes", 0))
            {
                SleepMs(ctx, fetchdef, PickLatency());
                throw ctx.MakeError("netsim_conn",
                    $"Simulated connection error (call {call})");
            }
            if (call <= FoptInt(net, "failTimes", 0))
            {
                SleepMs(ctx, fetchdef, PickLatency());
                var status = FoptInt(net, "failStatus", 503);
                return new Dictionary<string, object?>
                {
                    ["status"] = status,
                    ["statusText"] = "Simulated Failure",
                    ["body"] = Encoding.UTF8.GetBytes("not-used"),
                    ["json"] = (Func<object?>)(() => null),
                    ["headers"] = new Dictionary<string, object?>(),
                };
            }
            SleepMs(ctx, fetchdef, PickLatency());
            return inner(ctx, url, fetchdef);
        };
    }

    // The entity's declared identity field (`entity.id.field`), where it names
    // one other than the `id` every record already carries.
    private static string? DeclaredIdField(Dictionary<string, object?>? config, string? entityName)
    {
        var field = StructUtils.GetPath(config, StructUtils.Jt("entity", entityName ?? "", "id", "field"));
        return field is string f && f != "" && f != "id" ? f : null;
    }

    // The record the mock keeps: the request data without `$body`, which only the
    // wire carries.
    private static Dictionary<string, object?>? Record(Dictionary<string, object?>? reqdata)
    {
        if (reqdata == null)
        {
            return null;
        }
        var rec = new Dictionary<string, object?>(reqdata);
        rec.Remove("$body");
        return rec;
    }

    // The key a list's response transform
    // ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
    private static string? ItemEnvelopeKey(object? restf)
    {
        if (restf is not System.Collections.IList spec || spec.Count != 3 ||
            !"`$EACH`".Equals(spec[0]) || !"body".Equals(spec[1]) ||
            spec[2] is not System.Collections.IDictionary child ||
            child["`$MERGE`"] is not string merge)
        {
            return null;
        }
        var m = System.Text.RegularExpressions.Regex.Match(merge, "^`\\.([^.`$]+)`$");
        return m.Success ? m.Groups[1].Value : null;
    }

    private static bool Held(object? src, string key)
    {
        var v = src == null ? null : StructUtils.GetProp(src, key);
        return v != null && !Equals(v, "__UNDEFINED__");
    }

    private static object BuildArgs(Context ctx, Operation op, Dictionary<string, object?>? args)
    {
        var opname = op.Name;

        // Pick the entity's own endpoint from config, not a cross-reference
        // from another resource that also returns it — the same rule
        // MakePoint falls back to, so the seed-data query is built from the
        // endpoint the request will actually be sent to: a terminal `{id}`
        // marks a record route, and failing that the shallower path wins.
        var points = StructUtils.GetPath(ctx.Config,
            StructUtils.Jt("entity", ctx.Entity!.GetName(), "op", opname, "points"));
        var point = StructUtils.GetElem(points, 0);
        if (points is List<object?> pointList)
        {
            static int PointPartsLen(object? p) =>
                StructUtils.GetProp(p, "parts") is List<object?> parts ? parts.Count : 0;
            static bool PointTerminalParam(object? p)
            {
                if (StructUtils.GetProp(p, "parts") is not List<object?> parts || parts.Count == 0)
                {
                    return false;
                }
                return parts[parts.Count - 1] is string last && last.StartsWith("{");
            }

            foreach (var candidate in pointList)
            {
                var candTerm = PointTerminalParam(candidate);
                var bestTerm = PointTerminalParam(point);
                if (candTerm != bestTerm)
                {
                    if (candTerm)
                    {
                        point = candidate;
                    }
                }
                else if (PointPartsLen(candidate) < PointPartsLen(point))
                {
                    point = candidate;
                }
            }
        }

        // Path AND query: a path-only read misses a query-addressed record
        // (e.g. GET /result?trace_id=), which has no path param at all.
        var reqdArgs = new List<object?>();
        foreach (var kind in new[] { "params", "query" })
        {
            var argsPath = StructUtils.GetPath(point, StructUtils.Jt("args", kind));
            reqdArgs.AddRange(StructUtils.Select(argsPath,
                new Dictionary<string, object?> { ["reqd"] = true }));
        }
        var reqd = StructUtils.Transform(reqdArgs,
            StructUtils.Jt("`$EACH`", "", "`$KEY.name`"));

        var qand = new List<object?>();
        var q = new Dictionary<string, object?> { ["`$AND`"] = qand };

        var entityName = ctx.Entity!.GetName();
        var idfrom = StructUtils.GetPath(ctx.Config, StructUtils.Jt("entity", entityName, "id", "from"));

        var names = args == null ? new List<string>() : new List<string>(StructUtils.KeysOf(args));

        // With no id in the call, the entity's held id (or composite parts) stands in.
        if (args == null || StructUtils.GetProp(args, "id") == null)
        {
            var parts = StructUtils.GetPath(ctx.Config, StructUtils.Jt("entity", entityName, "id", "parts"))
                as List<object?> ?? (opname == "list" ? new List<object?>() : new List<object?> { "id" });
            foreach (var part in parts)
            {
                var pname = Convert.ToString(part) ?? "";
                if (!names.Contains(pname) && (Held(ctx.Match, pname) || Held(ctx.Data, pname)))
                {
                    names.Add(pname);
                }
            }
        }

        foreach (var key in names)
        {
            var isId = key == "id";
            var selected = StructUtils.Select(reqd, key);
            var isReqd = !StructUtils.IsEmpty(selected);

            if (isId || isReqd)
            {
                var v = SdkUtility.ParamValue(ctx, ctx.Point, key);
                var ka = StructUtils.GetProp(op.Alias, key);

                var qor = new List<object?>
                {
                    new Dictionary<string, object?> { [key] = v },
                };
                if (ka is string kas)
                {
                    qor.Add(new Dictionary<string, object?> { [kas] = v });
                }

                // An alternative, never a replacement: a seed keeping the
                // parameter flat is still found.
                if (StructUtils.GetProp(idfrom, key) is string kf && kf != key)
                {
                    object? nest = v;
                    var segs = kf.Split('.');
                    for (var i = segs.Length - 1; 0 <= i; i--)
                    {
                        nest = new Dictionary<string, object?> { [segs[i]] = nest };
                    }
                    qor.Add(nest);
                }

                qand.Add(new Dictionary<string, object?> { ["`$OR`"] = qor });
            }
        }

        if (ctx.Ctrl?.Explain != null)
        {
            ctx.Ctrl.Explain["test"] = new Dictionary<string, object?>
            {
                ["query"] = q,
            };
        }

        return q;
    }
}
