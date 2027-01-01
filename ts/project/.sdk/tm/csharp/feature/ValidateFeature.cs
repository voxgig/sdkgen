// Payload validation against the model's own field types. The C# port of
// tm/ts/src/feature/validate/ValidateFeature.ts - same contract, C# idiom.
//
// The specs are NOT written here and not written in the model either: every
// entity field already carries a canonical type sentinel (`$STRING`,
// `$INTEGER`, a union for an OpenAPI multi-type). The generator maps them
// once (helpers/canonSpec) into the vocabulary StructUtils.Validate speaks
// and emits `SdkSchema.Entityspec`, so a field whose type changes in the API
// spec changes what this feature enforces with no edit anywhere.
//
// WHAT IS CHECKED
//   outbound (PreSpec)  the payload the caller asked to send, against
//                       spec.op[opname] - the operation's request shape.
//   inbound  (PreDone)  each record the operation returned, against
//                       spec.data - the entity's own field types.
//
// WHAT IS NOT. The model carries no array element types, no nested object
// schemas, no enums, formats or bounds, so this checks the shape the model
// knows and nothing more.

using ProjectNameSdk.Util;

using Voxgig.Struct;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class ValidateFeature : BaseFeature
{
    // Built rather than written, so the backticks cannot be lost in an edit.
    private static readonly string OPEN = ((char)96) + "$OPEN" + ((char)96);

    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private Dictionary<string, object?> _spec = new();

    private bool _request = true;
    private bool _response;
    private string _mode = "throw";

    public ValidateFeature()
    {
        Version = "0.0.1";
        Name = "validate";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);

        // DEFAULTS ARE APPLIED HERE, not by the option spec. The model's
        // `config.options` documents them and types them; it does not inject
        // them, because each feature entry in the spec is optional and struct
        // fills in nothing through an optional union. So every feature
        // resolves its own.
        _request = FoptBool(options, "request", true);
        _response = FoptBool(options, "response", false);

        // FAIL CLOSED. Only the exact string "report" selects report mode, so
        // a typo (`mode: "thow"`) still rejects rather than silently turning
        // enforcement off - the failure nobody would notice. The option spec
        // rejects the typo outright; this is what happens if it ever does not.
        _mode = "report" == FoptStr(options, "mode", "throw") ? "report" : "throw";

        // `strict` is applied ONCE, here, by rebuilding the spec tree without
        // the `$OPEN` markers - rather than per call, which would clone a spec
        // for every request an SDK ever makes.
        _spec = FoptBool(options, "strict", false)
            ? Close(SdkSchema.Entityspec) as Dictionary<string, object?> ?? new()
            : SdkSchema.Entityspec;
    }

    // Outbound. MakeSpec short-circuits on a ctx.Out["spec"] that is already
    // set, so assigning the error here rejects the operation before the
    // request is built - the same seam rbac uses one stage earlier.
    public override void PreSpec(Context ctx)
    {
        // What a link that is held already moves asks nothing of the operation.
        if (!Active || !_request || ctx.Transfer?.GetValueOrDefault("held") is true)
        {
            return;
        }

        var opname = ctx.Op?.Name ?? "";
        var opspec = OpSpec(ctx, opname);
        if (opspec == null)
        {
            return;
        }

        var payload = Payload(ctx, opname, opspec);
        var (checkedSpec, contentErrs) = LiftedContent(ctx, opspec, payload);
        var errs = Check(ctx, payload, checkedSpec, "request", contentErrs);
        if (errs.Count == 0 || "report" == _mode)
        {
            return;
        }

        ctx.Out["spec"] = ctx.MakeError("validate_failed",
            "Invalid " + opname + " request for entity \"" + Entname(ctx) + "\": " +
            string.Join("; ", errs));
    }

    // Inbound. PreDone rather than PreResult: the records are extracted from
    // the response body by MakeResult, which runs between the two, so at
    // PreResult there is nothing to check but the envelope.
    //
    // HOOK ORDER MATTERS HERE, and the default order is not the one you want.
    // PreDone hooks fire in feature ADD order, which defaults to `test` first
    // and then names sorted - and `validate` sorts last, after audit, cost,
    // debug, metrics and telemetry. Those observers therefore record the
    // operation as a success before this hook has looked at it. Activating
    // features as an ORDERED LIST fixes it.
    public override void PreDone(Context ctx)
    {
        if (!Active || !_response)
        {
            return;
        }

        var espec = EntitySpec(ctx);
        if (espec == null || !espec.TryGetValue("data", out var dataspec) || dataspec == null)
        {
            return;
        }

        var resdata = ctx.Result?.Resdata;
        if (resdata == null)
        {
            return;
        }

        // A list op returns many records and a load returns one; both are
        // checked against the same record spec, because they are the same
        // entity.
        var records = resdata is List<object?> rl ? rl : new List<object?> { resdata };

        var errs = new List<string>();
        foreach (var record in records)
        {
            if (record == null)
            {
                continue;
            }

            // A NON-OBJECT IS A FAILURE, not something to skip. A load that
            // answered 42 where the entity's spec wants a record must not pass
            // this feature silently - struct rejects it with the field it
            // could not find.
            errs.AddRange(Check(ctx, Unwrap(record), dataspec, "response"));
        }

        if (errs.Count == 0 || "report" == _mode)
        {
            return;
        }

        var err = ctx.MakeError("validate_failed",
            "Invalid response for entity \"" + Entname(ctx) + "\": " +
            string.Join("; ", errs));

        // BOTH, and `Ok` is the load-bearing half: Done returns Resdata
        // whenever Result.Ok is true and never looks at Err, so setting the
        // error alone would hand the caller the very records that failed the
        // spec.
        ctx.Result!.Ok = false;
        ctx.Result.Err = err;

        // AND THE DATA GOES. The load/update paths copy Result.Resdata into
        // the entity's own state on any non-null value, BEFORE Done raises -
        // so rejecting the operation while leaving the records in place would
        // leave the caller holding an entity populated from a payload this
        // feature had just declared invalid.
        ctx.Result.Resdata = null;
    }

    // The payload an operation is about to send.
    //
    // TWO SLOTS, AND THE OP PICKS. A body op (create/update/patch) carries the
    // caller's argument in Reqdata over the entity's Data; a match op
    // (load/list/remove) carries it in Reqmatch over Match. That is what the
    // entity operations pass to MakeContext and what MakePoint reads - so
    // reading Reqdata for every op would check a `Load({id})` against the
    // entity's STALE stored match and reject it for the id the caller had just
    // supplied.
    private static Dictionary<string, object?> Payload(Context ctx, string opname, object? opspec)
    {
        var body = "create" == opname || "update" == opname || "patch" == opname;

        var basemap = body ? ctx.Data : ctx.Match;
        var req = body ? ctx.Reqdata : ctx.Reqmatch;

        var outmap = new Dictionary<string, object?>();
        foreach (var kv in basemap)
        {
            outmap[kv.Key] = kv.Value;
        }
        foreach (var kv in req)
        {
            outmap[kv.Key] = kv.Value;
        }
        if (SdkUtility.ThroughHandle(ctx))
        {
            HandlePayload(ctx, opspec, outmap);
        }

        // `$action` SELECTS A CUSTOM ENDPOINT; it is not a field of the
        // record. MakePoint reads it off this same argument and the request
        // transformer drops it before the body is built, so a spec built from
        // the API's own fields will never name it - and under `strict` every
        // custom-action call would be rejected for the one key that made it
        // reachable.
        outmap.Remove("$action");
        // Nor is `$body`, the raw request body.
        outmap.Remove("$body");

        if (body)
        {
            return SdkUtility.CanonicalRequest(ctx.Point, Helpers.ToMapAny(SdkUtility.BodyForm(outmap)) ?? outmap);
        }

        // A value with a text of its own is that text, but in a query what it holds.
        var sent = SdkUtility.QueryForm(outmap, ctx.Point);
        foreach (var arg in new[] { "params", "header", "cookie" }.SelectMany(kind => SdkUtility.DeclaredArgs(ctx.Point, kind)))
        {
            if (StructUtils.GetProp(arg, "name") is string name && outmap.GetValueOrDefault(name) is { } val)
            {
                sent[name] = SdkUtility.SentForm(val);
            }
        }
        return sent;
    }

    // A call through a handle takes its arguments from the entity's match,
    // which may hold one under the name it is sent by. One the spec does not
    // name is the slot's own: it is left out, for strict to find no unknown key.
    private static void HandlePayload(Context ctx, object? opspec, Dictionary<string, object?> outmap)
    {
        foreach (var kind in new[] { "query", "header", "cookie" })
        {
            foreach (var arg in SdkUtility.DeclaredArgs(ctx.Point, kind))
            {
                var val = SdkUtility.HandleArg(ctx, ctx.Point, kind, arg);
                if (val == null || StructUtils.GetProp(arg, "name") is not string name)
                {
                    continue;
                }
                if (StructUtils.GetProp(arg, "orig") is string orig)
                {
                    outmap.Remove(orig);
                }
                outmap.Remove(name);
                if (opspec is Dictionary<string, object?> spec && spec.ContainsKey(name))
                {
                    outmap[name] = val;
                }
            }
        }
        foreach (var pd in ParamDef.List(ctx.Point))
        {
            if (pd.Name is string param && SdkUtility.ParamValue(ctx, ctx.Point, param) is { } given)
            {
                outmap[param] = given;
            }
        }
    }

    private static readonly string ANY = ((char)96) + "$ANY" + ((char)96);

    // A binary field's value was lifted out of the data before this hook: it
    // is checked as file content and described in the payload, never typed
    // as text.
    private static (object? Spec, List<string> Errs) LiftedContent(Context ctx, object? opspec,
        Dictionary<string, object?> payload)
    {
        var errs = new List<string>();
        var names = (ctx.Sources ?? new Dictionary<string, object?>()).Keys
            .Where(name => SdkUtility.RawBody != name).ToList();
        if (names.Count == 0 || opspec is not Dictionary<string, object?> given)
        {
            return (opspec, errs);
        }
        var spec = new Dictionary<string, object?>(given);
        foreach (var name in names)
        {
            var value = ctx.Sources![name];
            var desc = DescribeContent(value);
            if (desc == null)
            {
                errs.Add("Expected field " + name + " to be file content (a binary source, bytes or " +
                    "a string), but found " + (value is List<object?> ? "a list holding other values" :
                        value == null ? "null" : value.GetType().Name) + ".");
            }
            spec[name] = ANY;
            payload[name] = desc;
        }
        return (spec, errs);
    }

    private static object? DescribeContent(object? value)
    {
        switch (value)
        {
            case List<object?> list:
                var items = list.Where(item => item != null).Select(DescribeContent).ToList();
                return items.Contains(null) ? null : items.Cast<object?>().ToList();
            case BinarySourceBase source:
                return source.Describe();
            case byte[] bytes:
                return new Dictionary<string, object?> { ["binary$"] = "bytes", ["size"] = bytes.LongLength };
            case ReadOnlyMemory<byte> memory:
                return new Dictionary<string, object?> { ["binary$"] = "bytes", ["size"] = (long)memory.Length };
            case string text:
                return new Dictionary<string, object?>
                {
                    ["binary$"] = "bytes",
                    ["size"] = (long)System.Text.Encoding.UTF8.GetByteCount(text),
                };
            case var _ when SdkUtility.IsRead(value):
                return new Dictionary<string, object?> { ["binary$"] = "stream" };
            default:
                return null;
        }
    }

    private Dictionary<string, object?>? EntitySpec(Context ctx)
    {
        return _spec.TryGetValue(Entname(ctx), out var espec)
            ? espec as Dictionary<string, object?> : null;
    }

    // An operation's spec, and for a call that selects an action what that
    // action's own route takes laid over it.
    private object? OpSpec(Context ctx, string opname)
    {
        var espec = EntitySpec(ctx);
        var plain = StructUtils.GetProp(StructUtils.GetProp(espec, "op"), opname);
        var action = StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "select"), "$action");
        var own = StructUtils.GetProp(StructUtils.GetProp(StructUtils.GetProp(espec, "action"), opname), action);
        if (plain is not Dictionary<string, object?> given || own is not Dictionary<string, object?> stated)
        {
            return plain;
        }
        var laid = new Dictionary<string, object?>(given);
        foreach (var (name, spec) in stated)
        {
            laid[name] = spec;
        }
        return laid;
    }

    private static string Entname(Context ctx)
    {
        var name = ctx.Entity?.GetName();
        if (!string.IsNullOrEmpty(name))
        {
            return name!;
        }
        return ctx.Op?.Entity ?? "";
    }

    // One validate call. Errors are COLLECTED, never thrown: struct throws on
    // the first failure unless given an `Errs` list, and a caller fixing a
    // payload wants every problem with it, not the first one.
    private List<string> Check(Context ctx, object? data, object? spec, string direction,
        List<string>? prior = null)
    {
        var collected = new List<object?>();

        try
        {
            StructUtils.Validate(data, spec, new InjectState { Errs = collected });
        }
        catch (Exception e)
        {
            // A spec this port cannot run at all (rather than a payload that
            // fails it) must not take the operation down with it: report it
            // like any other failure and let `mode` decide.
            if (collected.Count == 0)
            {
                collected.Add(e.Message);
            }
        }

        var errs = new List<string>(prior ?? new List<string>());
        foreach (var e in collected)
        {
            errs.Add(e?.ToString() ?? "");
        }

        if (errs.Count > 0 &&
            _options != null &&
            _options.TryGetValue("onInvalid", out var cb) &&
            cb is Action<Dictionary<string, object?>> onInvalid)
        {
            try
            {
                var report = Fclean(ctx, new Dictionary<string, object?>
                {
                    ["entity"] = Entname(ctx),
                    ["op"] = ctx.Op?.Name ?? "",
                    ["direction"] = direction,
                    ["data"] = data,
                });
                // A sink reads `errs` as a List<string>, so it is masked apart.
                report["errs"] = errs.ConvertAll(e => FcleanStr(ctx, e));
                onInvalid(report);
            }
            catch (Exception)
            {
                // A reporting callback must not fail the operation.
            }
        }

        return errs;
    }

    // A RESULT RECORD AS DATA.
    //
    // MakeResult turns every record of a LIST into an entity instance, so what
    // reaches PreDone for a list is wrappers, not records - and a wrapper
    // checked against a field spec fails on every required field while its
    // actual data goes unchecked. A load returns the record itself, so this
    // handles both.
    private static object? Unwrap(object? record)
    {
        if (record is IEntity ent)
        {
            var data = ent.Data();
            if (data != null)
            {
                return data;
            }
        }
        return record;
    }

    // The spec tree with every `$OPEN` marker removed, so an undeclared key is
    // an error rather than a pass. Rebuilt rather than mutated:
    // SdkSchema.Entityspec is a static shared by every client in the process.
    private static object? Close(object? node)
    {
        if (node is List<object?> list)
        {
            var outlist = new List<object?>();
            foreach (var item in list)
            {
                outlist.Add(Close(item));
            }
            return outlist;
        }

        if (node is Dictionary<string, object?> map)
        {
            var outmap = new Dictionary<string, object?>();
            foreach (var kv in map)
            {
                if (OPEN != kv.Key)
                {
                    outmap[kv.Key] = Close(kv.Value);
                }
            }
            return outmap;
        }

        return node;
    }
}
