import {
  cleanSkips,
  cmp,
  each,
  entityCollection,
  File,
  Content,
  targetFeatures,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'
import { csharpAccessor } from './Language_csharp'


// The canary sweep, the csharp twin of TestClean_ts.ts. The entity accessors
// and their operations are typed methods, so the candidates the sweep drives
// to find a usable operation are emitted from the model rather than found by
// walking the client at run time.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  // CostRecord is declared by the cost feature's source, which ships only
  // when the model selects the feature.
  const cost = null != targetFeatures(model, target).cost

  // Same order the ts sweep tries: list, then load, then the rest.
  const rank: Record<string, number> = { list: 0, load: 1 }
  const candidates = each(entityCollection(model))
    .filter((e: any) => false !== e.active)
    .map((e: any) => ({
      name: e.name,
      Name: e.Name,
      ops: Object.keys(e.op || {})
        .sort((a, b) => (rank[a] ?? 2) - (rank[b] ?? 2)),
    }))
    .filter((c: any) => 0 < c.ops.length)

  File({ name: 'CleanTest.' + target.ext }, () =>
    Content(render(model.const.Name, auth, candidates, cost, cleanSkips(model))))
})


function render(
  Name: string,
  auth: { suppressed: boolean, where: string, name: string, basic: boolean },
  candidates: { name: string, Name: string, ops: string[] }[],
  cost: boolean,
  skips: { body: string, raw: string[], answer: string },
): string {
  const candidateLines = candidates.map((c) =>
    `        new Candidate("${c.name}", sdk => sdk.${csharpAccessor(c.Name)}(null), new[] { ${c.ops.map((o) => `"${o}"`).join(', ')} }),`)
    .join('\n')

  return `// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// the SDK is searched for the canaries and their encoded forms; a second
// sweep does the same for a body of bytes. With clean off the canary MUST show.

using System.Collections;
using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

using Voxgig.Struct;
using Xunit;
using Xunit.Abstractions;

using ${Name}Sdk;
using ${Name}Sdk.Feature;
using ${Name}Sdk.Util;

namespace ${Name}Sdk.Test;

public class CleanTest
{
    // Generated: the credential's wire placement is fixed when the SDK is built.
    private const bool AuthSuppressed = ${auth.suppressed ? 'true' : 'false'};
    private const string AuthWhere = ${JSON.stringify(auth.where)};
    private const string AuthName = ${JSON.stringify(auth.name)};

    private const string CanaryCredential = "CANARY-APIKEY-k9x2m7q4p1";
    private const string CanarySecret = "CANARY-SECRET-w3e8r5t2y6";
    private const string CanaryHeader = "CANARY-HEADER-z1x4c7v0b3";
    private const string CanaryValue = "CANARY-VALUE-n5m8b2v9c4";

    // The options the client's set binds, its credential's first.
    private static readonly List<string> Keys = TestRunner.SetIds(TestRunner.SetOf());

    // The values a sweep's client registers. Where the client takes no
    // credential, nothing else registers the credential canary the scenarios quote.
    private static List<object?> Values() =>
        0 < Keys.Count ? new List<object?> { CanaryValue } : new List<object?> { CanaryValue, CanaryCredential };

    private const string Mask = "[redacted]";

    private readonly ITestOutputHelper _out;

    public CleanTest(ITestOutputHelper output)
    {
        _out = output;
    }

    // Every other credential record holds a canary of its own, which the client
    // registers by the record's secret flag, wherever the model moves it.
    private static readonly List<string> FilledIds = SdkSchema.Option.Keys
        .Where(id => null != SdkOption.Walk(TestRunner.Credential(CanaryCredential, CanarySecret),
            TestRunner.SettingPath(id)))
        .ToList();

    private static readonly List<(string Id, string Value)> Records = SdkSchema.Option
        .Where(kv => kv.Value.Active && kv.Value.Secret && !FilledIds.Contains(kv.Key))
        .Select((kv, i) => (kv.Key,
            "CANARY-RECORD" + i + "-" + Regex.Replace(kv.Key, "[^A-Za-z0-9]", "") + "-q7w3e1"))
        .ToList();

    // Every form a canary can travel in.
    private static readonly List<string> Forms = BuildForms();

    private static List<string> BuildForms()
    {
        var forms = new List<string>();
        foreach (var v in new[] { CanaryCredential, CanarySecret, CanaryHeader, CanaryValue })
        {
            forms.Add(v);
            forms.Add(Convert.ToBase64String(Encoding.UTF8.GetBytes(v)));
            forms.Add(Uri.EscapeDataString(v));
        }
        forms.Add(Convert.ToBase64String(Encoding.UTF8.GetBytes(CanaryCredential + ":" + CanarySecret)));
        foreach (var (_, v) in Records)
        {
            forms.Add(v);
            forms.Add(Convert.ToBase64String(Encoding.UTF8.GetBytes(v)));
            forms.Add(Uri.EscapeDataString(v));
        }
        return forms;
    }

    // The marker a body of bytes carries.
    private const string Content = "CANARY-CONTENT-b7n3v9x1c5";
    private static readonly byte[] ContentBytes = Encoding.ASCII.GetBytes(Content);

    // The marker a response of bytes carries, as a transport that read the
    // body into text hands it on.
    private const string Answer = "CANARY-RESPONSE-k2m8q4w6z0";

    // A secret that the SDK is never told of, which only its field's name gives away.
    private const string Field = "CANARY-FIELD-h4g7j2k9l1";

    // Every value this SDK accepts as a raw body.
    private static readonly (string Name, Func<object> Make)[] Carriers =
    {
        ("bytes", () => ContentBytes.ToArray()),
        ("stream", () => new MemoryStream(ContentBytes.ToArray())),
        ("string", () => Content),
    };

    private sealed record Sink(string Name, string Text);

    private sealed record Candidate(string Name, Func<${Name}SDK, ${Name}EntityBase> Accessor, string[] Ops);

    private sealed record Target(Candidate Candidate, string Op, Dictionary<string, object?> Match);

    private sealed record PointTarget(Target Target, object? Point);

    // Header maps keep the caller's spelling; the assertion should not care.
    private static object? Header(object? map, string name)
    {
        if (map is IDictionary dict)
        {
            foreach (DictionaryEntry kv in dict)
            {
                if (string.Equals(Convert.ToString(kv.Key, System.Globalization.CultureInfo.InvariantCulture), name, StringComparison.OrdinalIgnoreCase))
                {
                    return kv.Value;
                }
            }
        }
        return null;
    }

    private static List<string> Leaks(string text)
    {
        return Forms.Where(f => text.Contains(f)).ToList();
    }

    // The forms bytes travel in once copied: text, a list of byte values
    // however it is separated, hex with or without dashes, base64.
    private static List<string> ContentLeaks(string text, string marker = Content)
    {
        var bytes = Encoding.ASCII.GetBytes(marker);
        var flat = Regex.Replace(text, @"\\s+", "");
        var numbers = "," + string.Join(",", Regex.Matches(text, @"\\d+").Select(m => m.Value)) + ",";
        var found = new List<string>();
        if (text.Contains(marker)) found.Add("text");
        if (numbers.Contains("," + string.Join(",", bytes) + ",")) found.Add("byte values");
        if (flat.Replace("-", "").Contains(Convert.ToHexString(bytes),
            StringComparison.OrdinalIgnoreCase)) found.Add("hex");
        if (flat.Contains(Convert.ToBase64String(bytes))) found.Add("base64");
        return found;
    }

    private static readonly JsonSerializerOptions FieldsJson = new()
    {
        IncludeFields = true,
        ReferenceHandler = ReferenceHandler.IgnoreCycles,
        MaxDepth = 16,
    };

    // The typed pipeline products read through their fields, so the raw spec
    // and response are visible when clean is off - the sensitivity checks
    // depend on it.
    private static string Render(object? val)
    {
        switch (val)
        {
            case null:
                return "null";
            case string s:
                return s;
            case Spec sp:
                return Render(new Dictionary<string, object?>
                {
                    ["method"] = sp.Method, ["url"] = sp.Url, ["path"] = sp.Path,
                    ["headers"] = sp.Headers, ["query"] = sp.Query,
                    ["params"] = sp.Params, ["body"] = sp.Body,
                });
            case Result r:
                return Render(new Dictionary<string, object?>
                {
                    ["ok"] = r.Ok, ["status"] = r.Status, ["headers"] = r.Headers,
                    ["body"] = r.Body, ["resdata"] = r.Resdata,
                    ["err"] = null == r.Err ? null : r.Err.ToString(),
                });
            case Response rs:
                return Render(new Dictionary<string, object?>
                {
                    ["status"] = rs.Status, ["headers"] = rs.Headers, ["body"] = rs.Body,
                });
            case IEntity ent:
                return Render(ent.Data());
            case Context ctx:
                return Render(ctx.ToRecord());
            case IDictionary dict:
            {
                var sb = new StringBuilder("{");
                foreach (DictionaryEntry kv in dict)
                {
                    sb.Append(JsonSerializer.Serialize(Convert.ToString(kv.Key, System.Globalization.CultureInfo.InvariantCulture)))
                      .Append(':').Append(Render(kv.Value)).Append(',');
                }
                return sb.Append('}').ToString();
            }
            case IList list:
                return "[" + string.Join(",", list.Cast<object?>().Select(Render)) + "]";
            case Exception e:
                return e.ToString();
            default:
                try
                {
                    return JsonSerializer.Serialize(val, FieldsJson);
                }
                catch (Exception)
                {
                    return StructUtils.Jsonify(val, 0);
                }
        }
    }

    // Every default print a value has, plus the SDK's own record of it.
    private static List<Sink> FormsOf(string name, object? val)
    {
        var out_ = new List<Sink>();
        void Push(string kind, Func<string> fn)
        {
            try { out_.Add(new Sink(name + ":" + kind, fn())); } catch (Exception) { }
        }
        Push("json", () => StructUtils.Jsonify(val, 0));
        Push("string", () => Convert.ToString(val, System.Globalization.CultureInfo.InvariantCulture) ?? "");
        Push("render", () => Render(val));
        if (val is ${Name}Error se)
        {
            Push("message", () => se.Message);
            Push("record", () => StructUtils.Jsonify(se.ToRecord(), 0));
        }
        if (val is Exception e)
        {
            Push("message", () => e.Message);
            Push("tostring", () => e.ToString());
            Push("stack", () => e.StackTrace ?? "");
        }
        if (val is Context ctx)
        {
            Push("record", () => StructUtils.Jsonify(ctx.ToRecord(), 0));
        }
        if (val is ${Name}SDK)
        {
            // What a structured logger walking own fields would see.
            Push("fields", () => JsonSerializer.Serialize(val, FieldsJson));
        }
        return out_;
    }

    // Captures the serialised context from inside the pipeline: what a hook
    // author would hand to a logger.
    private sealed class CaptureFeature : BaseFeature
    {
        private readonly List<Sink> _sinks;

        public CaptureFeature(List<Sink> sinks)
        {
            Name = "capture";
            Version = "0.0.1";
            Active = true;
            _sinks = sinks;
        }

        public override void PreRequest(Context ctx) => _sinks.AddRange(FormsOf("ctx@PreRequest", ctx));
        public override void PreResponse(Context ctx) => _sinks.AddRange(FormsOf("ctx@PreResponse", ctx));
        public override void PreUnexpected(Context ctx) => _sinks.AddRange(FormsOf("ctx@PreUnexpected", ctx));
    }

    // A feature that throws from inside the pipeline, quoting the request it
    // saw: an exception MakeError never handled.
    private sealed class ThrowFeature : BaseFeature
    {
        private readonly bool _unexpected;

        public ThrowFeature(bool unexpected)
        {
            Name = "throwhook";
            Version = "0.0.1";
            Active = true;
            _unexpected = unexpected;
        }

        public override void PreResponse(Context ctx) =>
            throw new Exception("hook saw " + Render(ctx.Spec));

        // MakeError fires PreUnexpected, so what this throws escapes it.
        public override void PreUnexpected(Context ctx)
        {
            if (_unexpected)
            {
                throw new Exception("hook saw " + Render(ctx.Spec));
            }
        }
    }

    // A stream that succeeds, yielding the result's items.
    private sealed class StreamOkFeature : BaseFeature
    {
        public StreamOkFeature()
        {
            Name = "streamok";
            Version = "0.0.1";
            Active = true;
        }

        public override void PreDone(Context ctx)
        {
            if (null == ctx.Result)
            {
                return;
            }
            var items = ctx.Result.Resdata switch
            {
                IList list => list.Cast<object?>().ToList(),
                null => new List<object?>(),
                var one => new List<object?> { one },
            };
            ctx.Result.Stream = () => items;
        }
    }

    // A stream that fails while the caller iterates it, quoting a credential.
    private sealed class StreamThrowFeature : BaseFeature
    {
        public StreamThrowFeature()
        {
            Name = "streamthrow";
            Version = "0.0.1";
            Active = true;
        }

        public override void PreDone(Context ctx)
        {
            if (null != ctx.Result)
            {
                ctx.Result.Stream = Failing;
            }
        }

        private static IEnumerable<object?> Failing()
        {
            yield return Fail();
        }

        private static object? Fail() => throw new Exception("stream saw " + CanaryCredential);
    }

    private sealed record Scenario(string Name, Func<string, Dictionary<string, object?>, object?> Respond);

    private static Dictionary<string, object?> Response(int status, object? data,
        Dictionary<string, object?>? headers = null)
    {
        var h = new Dictionary<string, object?> { ["content-type"] = "application/json" };
        foreach (var kv in headers ?? new Dictionary<string, object?>())
        {
            h[kv.Key.ToLowerInvariant()] = kv.Value;
        }
        return new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = status < 400 ? "OK" : "ERR",
            ["json"] = (Func<object?>)(() => data),
            ["body"] = StructUtils.Jsonify(data, 0),
            ["headers"] = h,
        };
    }

    // A response under the type it declares, as the default transport hands it
    // on: read into text, and marked where that is not JSON. Bytes unless the
    // caller says what it holds.
    private static Dictionary<string, object?> TextResponse(int status, string type, string text = Answer)
    {
        object? data = null;
        try { data = SdkUtility.ReadJson(text); } catch (JsonException) { }
        return new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = status < 400 ? "OK" : "ERR",
            ["json"] = (Func<object?>)(() => data),
            ["body"] = text,
            ["unreadable"] = null == data,
            ["headers"] = new Dictionary<string, object?> { ["content-type"] = type },
        };
    }

    private static readonly List<Scenario> Scenarios = new()
    {
        new Scenario("ok", (_url, _def) => Response(200,
            new Dictionary<string, object?> { ["id"] = "i1", ["name"] = "n1" },
            new Dictionary<string, object?> { ["x-session-token"] = "RESP-TOKEN-a1b2c3d4e5" })),
        new Scenario("notfound", (_url, _def) => Response(404,
            new Dictionary<string, object?> { ["error"] = "no such record" })),
        new Scenario("server", (_url, _def) => Response(500,
            new Dictionary<string, object?> { ["error"] = "boom" })),
        new Scenario("transport", (url, _def) =>
            throw new Exception("socket hang up (URL was: \\"" + url + "\\")")),
        new Scenario("notjson", (_url, _def) => new Dictionary<string, object?>
        {
            ["status"] = 200,
            ["statusText"] = "OK",
            ["json"] = (Func<object?>)(() => throw new Exception("Unexpected token < in JSON")),
            ["body"] = "<html>",
            ["headers"] = new Dictionary<string, object?>(),
        }),
    };

    // Offline, as every generated suite is: test mode resolves a required
    // server variable to test-<name>, and with the test feature off the
    // scenario's own transport answers.
    private static Dictionary<string, object?> Offline(Dictionary<string, object?> opts)
    {
        var copy = new Dictionary<string, object?>(opts);
        if (Fh.HasFeature("test"))
        {
            var feature = opts.GetValueOrDefault("feature") is Dictionary<string, object?> given
                ? new Dictionary<string, object?>(given) : new Dictionary<string, object?>();
            var test = new Dictionary<string, object?> { ["active"] = false };
            if (feature.GetValueOrDefault("test") is Dictionary<string, object?> was)
            {
                foreach (var kv in was)
                {
                    test[kv.Key] = kv.Value;
                }
            }
            feature["test"] = test;
            copy["feature"] = feature;
        }
        copy["test"] = new Dictionary<string, object?> { ["active"] = true };
        return copy;
    }

    // A client the sweep cannot build leaves nothing swept: a harness error,
    // not a leak.
    private static ${Name}SDK Construct(Dictionary<string, object?> opts)
    {
        try
        {
            return TestRunner.ExtendedClient(Offline(opts));
        }
        catch (Exception e)
        {
            throw new InvalidOperationException(
                "clean harness: the client could not be constructed, so nothing was swept: " +
                e.Message, e);
        }
    }

    // A signing scheme places no credential in the request: its signature is
    // written on the transport's own copy, which no diagnostic reads.
    private static readonly Lazy<bool> Signs = new(() =>
    {
        var sdk = Construct(TestRunner.Credential(CanaryCredential, CanarySecret));
        var name = StructUtils.GetPath(TestRunner.AtHome(sdk.Options()), StructUtils.Jt("auth", "scheme"));
        var sets = StructUtils.GetProp(sdk.GetRootCtx().Config, "sets") as System.Collections.IList;
        var set = sets?.Cast<object?>()
            .FirstOrDefault(s => null != name && name.Equals(StructUtils.GetProp(s, "name")));
        return null != set && SdkOption.SetSchemes(set).All(s => "hmac".Equals(s.GetValueOrDefault("kind")));
    });

    // Every diagnostic feature this SDK ships, on, each with a capturing sink.
    private static Dictionary<string, object?> Diagnostics(List<Sink> sinks)
    {
        Action<Dictionary<string, object?>> Capture(string name) =>
            rec => sinks.AddRange(FormsOf(name, rec));

        var feature = new Dictionary<string, object?>();
        if (Fh.HasFeature("log"))
        {
            feature["log"] = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["logger"] = (Action<string, string, Dictionary<string, object?>>)(
                    (level, _msg, attrs) => sinks.AddRange(FormsOf("log." + level, attrs))),
            };
        }
        if (Fh.HasFeature("debug"))
        {
            feature["debug"] = new Dictionary<string, object?>
            {
                ["active"] = true, ["trace"] = true, ["sink"] = Capture("debug"),
            };
        }
        if (Fh.HasFeature("audit"))
        {
            feature["audit"] = new Dictionary<string, object?>
            {
                ["active"] = true, ["sink"] = Capture("audit"),
            };
        }
        if (Fh.HasFeature("telemetry"))
        {
            feature["telemetry"] = new Dictionary<string, object?>
            {
                ["active"] = true, ["exporter"] = Capture("telemetry"),
            };
        }
${cost ? `        if (Fh.HasFeature("cost"))
        {
            feature["cost"] = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["sink"] = (Action<CostRecord>)(rec => sinks.AddRange(FormsOf("cost", rec))),
            };
        }
` : ''}        if (Fh.HasFeature("metrics"))
        {
            feature["metrics"] = new Dictionary<string, object?> { ["active"] = true };
        }
        if (Fh.HasFeature("clienttrack"))
        {
            feature["clienttrack"] = new Dictionary<string, object?> { ["active"] = true };
        }
        return feature;
    }

    private static ${Name}SDK MakeSdk(Scenario scenario, List<Sink> sinks,
        Dictionary<string, object?>? cleanopts = null, BaseFeature? extra = null,
        Dictionary<string, object?>? auth = null)
    {
        var feature = Diagnostics(sinks);

        var clean = new Dictionary<string, object?> { ["values"] = Values() };
        foreach (var kv in cleanopts ?? new Dictionary<string, object?>())
        {
            clean[kv.Key] = kv.Value;
        }

        var fetcher = (Context _ctx, string url, Dictionary<string, object?> fetchdef) =>
            scenario.Respond(url, fetchdef);

        var extend = new List<object?> { new CaptureFeature(sinks) };
        if (null != extra)
        {
            extend.Add(extra);
        }

        var opts = TestRunner.Credential(CanaryCredential, CanarySecret);
        foreach (var (id, value) in Records)
        {
            TestRunner.Place(opts, TestRunner.SettingPath(id), value);
        }
        opts["headers"] = new Dictionary<string, object?> { ["X-Custom-Token"] = CanaryHeader };
        opts["clean"] = clean;
        opts["feature"] = feature;
        opts["extend"] = extend;
        opts["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher };
        if (null != auth)
        {
            opts["auth"] = auth;
        }
        return Construct(opts);
    }

    // Emitted from the model: every active entity with the operations it
    // declares, list and load first.
    private static readonly List<Candidate> Candidates = new()
    {
${candidateLines}
    };

    private static object? Invoke(${Name}EntityBase ent, string op,
        Dictionary<string, object?> match, Dictionary<string, object?>? ctrl)
    {
        var args = new Dictionary<string, object?>(match);
        return op switch
        {
            "list" => ent.List(args, ctrl),
            "load" => ent.Load(args, ctrl),
            "create" => ent.Create(args, ctrl),
            "update" => ent.Update(args, ctrl),
            "patch" => ent.Patch(args, ctrl),
            "remove" => ent.Remove(args, ctrl),
            _ => throw new InvalidOperationException("unknown operation: " + op),
        };
    }

    // Every path parameter an op's points declare, filled in.
    private static Dictionary<string, object?> Filled(${Name}SDK sdk, string entity, string op)
    {
        var filled = new Dictionary<string, object?>();
        var points = StructUtils.GetPath(sdk.GetRootCtx().Config,
            StructUtils.Jt("entity", entity, "op", op, "points")) as List<object?>;
        foreach (var point in points ?? new List<object?>())
        {
            var ps = StructUtils.GetPath(point, StructUtils.Jt("args", "params")) as List<object?>;
            foreach (var p in ps ?? new List<object?>())
            {
                if (StructUtils.GetProp(p, "name") is string pname)
                {
                    filled[pname] = "p1";
                }
            }
        }
        return filled;
    }

    // The first operation that completes against a plain 200: with no
    // arguments, else with every path parameter its points declare filled in.
    // With data asked for, the first whose answer the SDK reads.
    private static Target? UsableOp(bool data = false)
    {
        var fetcher = (Context _ctx, string _url, Dictionary<string, object?> _def) =>
            (object?)Response(200, new Dictionary<string, object?> { ["id"] = "i1" });
        var opts = TestRunner.Credential(CanaryCredential);
        opts["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher };
        var plain = Construct(opts);
        foreach (var candidate in Candidates)
        {
            foreach (var op in candidate.Ops)
            {
                if (data && RawAnswers.Contains(candidate.Name + "." + op))
                {
                    continue;
                }
                foreach (var match in new[] { new Dictionary<string, object?>(), Filled(plain, candidate.Name, op) })
                {
                    try
                    {
                        Invoke(candidate.Accessor(plain), op, match, null);
                        return new Target(candidate, op, match);
                    }
                    catch (Exception)
                    {
                        continue;
                    }
                }
            }
        }
        return null;
    }

    private const string NoOp = "no operation of this SDK completes against a plain 200; nothing to sweep";

    // The first operation with a point that is wanted, with all that a call on
    // that point needs filled in.
    private static PointTarget? PointOp(Func<object?, string, bool> wanted)
    {
        var plain = Construct(TestRunner.Credential(CanaryCredential));
        foreach (var candidate in Candidates)
        {
            foreach (var op in candidate.Ops.OrderBy(o => o, StringComparer.Ordinal))
            {
                var points = StructUtils.GetPath(plain.GetRootCtx().Config,
                    StructUtils.Jt("entity", candidate.Name, "op", op, "points")) as List<object?>;
                foreach (var point in points ?? new List<object?>())
                {
                    if (!wanted(point, op))
                    {
                        continue;
                    }
                    var match = Needs(point);
                    var action = StructUtils.GetProp(StructUtils.GetProp(point, "select"), "$action");
                    if (null != action)
                    {
                        match["$action"] = action;
                    }
                    return new PointTarget(new Target(candidate, op, match), point);
                }
            }
        }
        return null;
    }

    // A write that sends a raw body the model marks binary.
    private static PointTarget? BinaryOp() => PointOp((point, op) =>
        op is "create" or "patch" or "update" &&
        "raw".Equals(StructUtils.GetPath(point, StructUtils.Jt("body", "kind"))) &&
        StructUtils.GetPath(point, StructUtils.Jt("body", "binary")) is true);

    // One whose answer hands out a link to a file.
    private static PointTarget? LinkOp() => PointOp((point, _) => StructUtils.GetProp(point, "links") is IList);

    // Generated: why no body of bytes is swept, "" where a write sends one, and
    // why no answer is.
    private static readonly string NoBody = ${JSON.stringify(skips.body)};
    private static readonly string NoAnswer = ${JSON.stringify(skips.answer)};

    // Generated: the operations that answer a plain call with text or bytes.
    private static readonly HashSet<string> RawAnswers =
        new HashSet<string> { ${skips.raw.map((name) => JSON.stringify(name)).join(', ')} };

    // Reports that no body of bytes is swept, where no write sends one.
    private void SkipBody()
    {
        Assert.False("" == NoBody, "a write of this SDK sends a binary body, and no accessor reaches it");
        _out.WriteLine("skipped: " + NoBody);
    }

    private const string NoLink = "no answer of this SDK hands out a link to a file; nothing to sweep";

    private static Target WithBody(Target target, object body)
    {
        return target with
        {
            Match = new Dictionary<string, object?>(target.Match) { ["$body"] = body },
        };
    }

    private static string TextOf(object? body)
    {
        return body switch
        {
            string s => s,
            byte[] b => Encoding.ASCII.GetString(b),
            MemoryStream ms => Encoding.ASCII.GetString(ms.ToArray()),
            _ => "",
        };
    }

    // What stands where a body was: the kind, and the size and type when known.
    private static Dictionary<string, object?> Described(string kind, long? size, string? media)
    {
        var desc = new Dictionary<string, object?> { ["binary$"] = kind };
        if (null != size) desc["size"] = size;
        if (null != media) desc["type"] = media;
        return desc;
    }

    private static void AssertSame(Dictionary<string, object?> want, object? got, string what)
    {
        Assert.True(got is Dictionary<string, object?> d && d.Count == want.Count &&
            want.All(kv => d.TryGetValue(kv.Key, out var v) && Equals(kv.Value, v)),
            what + ": expected " + Render(want) + ", got " + Render(got));
    }

    private static readonly (string Name, Func<Dictionary<string, object?>> Ctrl)[] Variants =
    {
        ("throw", () => new Dictionary<string, object?>()),
        ("explain", () => new Dictionary<string, object?>
        {
            ["explain"] = new Dictionary<string, object?>(),
        }),
        ("nothrow", () => new Dictionary<string, object?>
        {
            ["throw"] = false,
            ["explain"] = new Dictionary<string, object?>(),
        }),
    };

    private static Exception? Drive(${Name}SDK sdk, Target target,
        Dictionary<string, object?> ctrl, List<Sink> sinks)
    {
        // A caller may keep the record it passed rather than read ctrl's entry.
        var held = ctrl.GetValueOrDefault("explain");
        var entity = target.Candidate.Accessor(sdk);
        object? out_ = null;
        Exception? err = null;
        try
        {
            out_ = Invoke(entity, target.Op, target.Match, ctrl);
        }
        catch (Exception e)
        {
            err = e;
        }
        if (null != err) sinks.AddRange(FormsOf("error", err));
        if (null != out_) sinks.AddRange(FormsOf("result", out_));
        // Raw, as a caller copying the match into another query reads it.
        sinks.AddRange(FormsOf("match", entity.Match()));
        if (ctrl.TryGetValue("explain", out var explain) && null != explain)
        {
            sinks.AddRange(FormsOf("explain", explain));
        }
        if (null != held && !ReferenceEquals(held, ctrl.GetValueOrDefault("explain")))
        {
            sinks.AddRange(FormsOf("explain:held", held));
        }
        return err;
    }

    private void Report(string line)
    {
        // Both: xunit shows the helper's output, the lane reads the console.
        Console.WriteLine(line);
        _out.WriteLine(line);
    }

    [Fact]
    public async Task NoCredentialLeavesTheSdkInAnyForm()
    {
        var target = UsableOp();
        if (null == target)
        {
            // xunit 2 has no runtime skip, so the reason is the test's own output.
            _out.WriteLine("skipped: " + NoOp);
            return;
        }

        var sinks = new List<Sink>();
        var errors = new Dictionary<string, Exception>();
        var explains = new Dictionary<string, Dictionary<string, object?>>();

        foreach (var scenario in Scenarios)
        {
            foreach (var variant in Variants)
            {
                var sdk = MakeSdk(scenario, sinks);
                var ctrl = variant.Ctrl();
                var err = Drive(sdk, target, ctrl, sinks);
                var key = scenario.Name + "/" + variant.Name;
                if (null != err) errors[key] = err;
                if (ctrl.TryGetValue("explain", out var ex) && ex is Dictionary<string, object?> exm)
                {
                    explains[key] = exm;
                }
                sinks.AddRange(FormsOf("sdk", sdk));
            }
        }

        // A name given at run time replaces the declared one: the match leaves
        // out whichever name PrepareAuth placed. A set of several schemes
        // takes no name.
        if (SdkOption.SetSchemes(TestRunner.SetOf()).Count < 2)
        {
            Drive(MakeSdk(Scenarios[0], sinks, auth: new Dictionary<string, object?> { ["name"] = "zzcred" }),
                target, new Dictionary<string, object?>(), sinks);
        }

        // A credential mistyped as a map is rejected by validation, whose
        // message quotes the value it rejected.
        if (0 < Keys.Count)
        {
            Exception? rejected = null;
            try
            {
                var mistyped = TestRunner.Credential(new Dictionary<string, object?> { ["value"] = CanaryCredential });
                mistyped["clean"] = new Dictionary<string, object?> { ["values"] = new List<object?> { CanaryValue } };
                new ${Name}SDK(TestRunner.AtPath(Offline(mistyped)));
            }
            catch (Exception e)
            {
                rejected = e;
            }
            Assert.True(null != rejected, "a credential mistyped as a map should be rejected");
            sinks.AddRange(FormsOf("rejected", rejected));
        }

        // An exception a feature hook throws, quoting the request, skips MakeError.
        foreach (var unexpected in new[] { false, true })
        {
            var hooked = MakeSdk(Scenarios[0], sinks, null, new ThrowFeature(unexpected));
            var hookerr = Drive(hooked, target, new Dictionary<string, object?>
            {
                ["explain"] = new Dictionary<string, object?>(),
            }, sinks);
            Assert.True(null != hookerr, "the throwing hook should fail the operation");
        }

        // Iterating a stream runs inside the same catch path as the operation,
        // and the explain record the caller passed is cleaned however it ends.
        foreach (var (name, extra) in new (string, BaseFeature?)[]
        {
            ("stream", new StreamThrowFeature()),
            ("stream-ok", new StreamOkFeature()),
            ("stream-plain", null),
        })
        {
            var streaming = target.Candidate.Accessor(MakeSdk(Scenarios[0], sinks, null, extra));
            var explain = new Dictionary<string, object?>();
            Exception? streamerr = null;
            try
            {
                await foreach (var _ in streaming.Stream(target.Op, new Dictionary<string, object?>
                {
                    ["reqmatch"] = new Dictionary<string, object?>(target.Match),
                }, new Dictionary<string, object?>
                {
                    ["ctrl"] = new Dictionary<string, object?> { ["explain"] = explain },
                }))
                {
                }
            }
            catch (Exception e)
            {
                streamerr = e;
            }
            Assert.True(("stream" == name) == (null != streamerr), name + ": only the failing stream throws");
            if (null != streamerr)
            {
                sinks.AddRange(FormsOf(name, streamerr));
            }
            Assert.True(0 < explain.Count, name + ": the explain record was not filled");
            sinks.AddRange(FormsOf(name + ":explain", explain));
        }

        // The raw path returns its failure rather than throwing it.
        var raw = MakeSdk(Scenarios[3], sinks).Direct(new Dictionary<string, object?> { ["path"] = "raw" });
        Assert.True(Equals(false, raw.GetValueOrDefault("ok")) && null != raw.GetValueOrDefault("err"),
            "a transport failure should fail Direct()");
        sinks.AddRange(FormsOf("direct", raw["err"]));

        // A registered value used as a map key is masked; keys that mask alike
        // are kept apart.
        var probe = MakeSdk(Scenarios[0], sinks);
        var named = probe.GetUtility().Clean(probe.GetRootCtx(), new Dictionary<string, object?>
        {
            [CanaryValue] = 1, [CanaryHeader] = 2, ["plain"] = 3,
        }) as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        sinks.AddRange(FormsOf("named", named));

        // An error's code is cleaned like its message.
        var coded = probe.GetUtility().Clean(probe.GetRootCtx(),
            new ${Name}Error("code_" + CanaryValue, "coded", null));
        sinks.AddRange(FormsOf("coded", coded));

        // The clean registry holds every credential in plain form, and is no option.
        var held = TestRunner.AtHome(Construct(TestRunner.Credential(CanaryCredential)).Options());
        var heldtext = Render(held);
        Assert.Equal(0 < Keys.Count ? CanaryCredential : null, 0 < Keys.Count ? SdkOption.Walk(held, Keys[0]) : null);
        var heldat = heldtext.IndexOf(CanaryCredential, StringComparison.Ordinal);
        var heldrest = heldat < 0 ? heldtext : heldtext.Remove(heldat, CanaryCredential.Length);
        Assert.True(0 == Leaks(heldrest).Count,
            "Options() carries a credential beyond the option the caller set: " + heldtext);

        var leaked = sinks
            .Select(s => (s.Name, Found: Leaks(s.Text)))
            .Where(s => 0 < s.Found.Count)
            .ToList();

        Report("clean: swept " + sinks.Count + " surface(s), " + leaked.Count + " leak(s)");
        Report("clean: " + Records.Count + " other credential record(s) carried a canary" +
            (0 == Records.Count ? "" : ": " + string.Join(", ", Records.Select(r => TestRunner.PathOf(r.Id)))));

        Assert.True(0 == leaked.Count, "credential leaked through: " +
            string.Join("; ", leaked.Select(l => l.Name + " [" + string.Join(", ", l.Found) + "]")));

        // The positive half: the slot the credential travelled in is masked,
        // and an unregistered token in a response header is masked by name.
        Assert.True(errors.TryGetValue("notfound/throw", out var notfoundErr), "the 404 scenario must throw");
        var notfound = Assert.IsType<${Name}Error>(notfoundErr);
        Assert.Equal(404, notfound.Status);
        var spec = notfound.SpecVal as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        if (!AuthSuppressed && !Signs.Value)
        {
            if ("query" == AuthWhere)
            {
                Assert.Equal(Mask, Header(spec.GetValueOrDefault("query"), AuthName));
            }
            else if ("cookie" == AuthWhere)
            {
                var cookie = Convert.ToString(Header(spec.GetValueOrDefault("headers"), "cookie"), System.Globalization.CultureInfo.InvariantCulture) ?? "";
                Assert.True(cookie.Contains(Mask), "cookie: " + cookie);
            }
            else
            {
                var cred = Convert.ToString(Header(spec.GetValueOrDefault("headers"), AuthName), System.Globalization.CultureInfo.InvariantCulture) ?? "";
                Assert.True(cred.EndsWith(Mask, StringComparison.Ordinal), AuthName + ": " + cred);
            }
        }
        Assert.Equal(Mask, Header(spec.GetValueOrDefault("headers"), "x-custom-token"));

        Assert.True(explains.TryGetValue("ok/explain", out var explained), "the ok scenario should explain");
        var result = explained!.GetValueOrDefault("result") as Dictionary<string, object?>;
        Assert.True(null != result, "the explain record should carry the result");
        Assert.Equal(Mask, Header(result!.GetValueOrDefault("headers"), "x-session-token"));

        Assert.True(3 == named.Count && Equals(1, named.GetValueOrDefault(Mask)) &&
            Equals(2, named.GetValueOrDefault(Mask + "#1")) && Equals(3, named.GetValueOrDefault("plain")),
            "map keys: " + Render(named));
        Assert.Equal("code_" + Mask, (coded as ${Name}Error)?.Code);
    }

    [Fact]
    public void TheSweepCanSeeALeakCleanSwitchedOffShowsTheCredential()
    {
        var target = UsableOp();
        if (null == target)
        {
            _out.WriteLine("skipped: " + NoOp);
            return;
        }

        var sinks = new List<Sink>();
        var sdk = MakeSdk(Scenarios[1], sinks, new Dictionary<string, object?> { ["active"] = false });
        var err = Drive(sdk, target, new Dictionary<string, object?>(), sinks);
        Assert.True(null != err, "the 404 scenario must throw");

        // Explaining a failure must not cost it its error.
        var explained = Drive(MakeSdk(Scenarios[1], new List<Sink>(),
                new Dictionary<string, object?> { ["active"] = false }), target,
            new Dictionary<string, object?> { ["explain"] = new Dictionary<string, object?>() }, new List<Sink>());
        Assert.True(err?.Message == explained?.Message,
            "with clean off, explain lost the error: expected " + err?.Message + ", got " + explained?.Message);

        var leaked = sinks.Where(s => 0 < Leaks(s.Text).Count).ToList();
        Assert.True(0 < leaked.Count, "with clean off, nothing showed the canary: the sweep is blind");

        if (!AuthSuppressed && !Signs.Value)
        {
            var text = Render((err as ${Name}Error)?.SpecVal);
            // Of two schemes that share a name, only the later one's value goes out.
            Assert.True(text.Contains(CanaryCredential) || text.Contains(CanarySecret) ||
                Records.Any(r => text.Contains(r.Value)) ||
                text.Contains(Convert.ToBase64String(Encoding.UTF8.GetBytes(CanaryCredential + ":" + CanarySecret))),
                "the raw spec should carry the credential when clean is off");
        }
    }

    // A feature's name is not a field name: only the sensitive names inside
    // its settings register. Seeded records keyed by entity name and id are
    // not read at all, and nor are rbac's rules, keyed by entity and
    // operation names.
    [Fact]
    public void AFeatureNameDoesNotMakeItsSettingsSecret()
    {
        var opts = TestRunner.Credential(CanaryCredential);
        opts["feature"] = new Dictionary<string, object?>
        {
            ["zzsecrets"] = new Dictionary<string, object?>
            {
                ["active"] = false, ["kind"] = "PLAINSETTING-q8w2e4r6",
            },
            ["zzfeat"] = new Dictionary<string, object?>
            {
                ["active"] = false, ["apitoken"] = "FEATTOKEN-z9y8x7w6",
            },
            ["rbac"] = new Dictionary<string, object?>
            {
                ["active"] = false,
                ["rules"] = new Dictionary<string, object?> { ["zztoken.load"] = "PLAINRULE-k7j5h3g1" },
            },
            ["test"] = new Dictionary<string, object?>
            {
                ["active"] = false,
                ["entity"] = new Dictionary<string, object?>
                {
                    ["zztoken"] = new Dictionary<string, object?>
                    {
                        ["ZZTOKEN01"] = new Dictionary<string, object?> { ["note"] = "PLAINRECORD-t5r3e1w9" },
                    },
                },
            },
        };
        var sdk = Construct(opts);
        object? Cleaned(string s) => sdk.GetUtility().Clean(sdk.GetRootCtx(), s);

        Assert.Equal("kind PLAINSETTING-q8w2e4r6", Cleaned("kind PLAINSETTING-q8w2e4r6"));
        Assert.Equal("token " + Mask, Cleaned("token FEATTOKEN-z9y8x7w6"));
        Assert.Equal("record PLAINRECORD-t5r3e1w9", Cleaned("record PLAINRECORD-t5r3e1w9"));
        Assert.Equal("rule PLAINRULE-k7j5h3g1", Cleaned("rule PLAINRULE-k7j5h3g1"));
    }

    // In test mode, where a required option is not asked for.
    [Fact]
    public void TheGeneratedConfigsOwnCleanBlockIsHonoured()
    {
        var utility = Construct(new Dictionary<string, object?>()).GetUtility();
        var config = new Dictionary<string, object?>
        {
            ["options"] = TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["clean"] = new Dictionary<string, object?>
                {
                    ["keys"] = new List<object?> { "zzsens" },
                    ["values"] = new List<object?> { "CONFIG-SEEDED-1" },
                },
            }),
        };
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["utility"] = utility,
            ["config"] = config,
            ["options"] = TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["clean"] = new Dictionary<string, object?> { ["values"] = new List<object?> { "CALLER-SEEDED-2" } },
                ["test"] = new Dictionary<string, object?> { ["active"] = true },
            }),
        }, null);
        ctx.Options = utility.MakeOptions(ctx);

        Assert.Equal("a " + Mask + " b " + Mask, utility.Clean(ctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"));
        var masked = utility.Clean(ctx, new Dictionary<string, object?>
        {
            ["my_zzsens"] = "x",
            ["other"] = "y",
        }) as Dictionary<string, object?>;
        Assert.Equal(Mask, masked?.GetValueOrDefault("my_zzsens"));
        Assert.Equal("y", masked?.GetValueOrDefault("other"));
        Assert.Equal(new List<object?> { "CONFIG-SEEDED-1" },
            StructUtils.GetPath(TestRunner.AtHome(config["options"] as Dictionary<string, object?>),
                StructUtils.Jt("clean", "values")) as List<object?>);
    }

    [Fact]
    public void ACleanSettingRegistersNothingWhereTheModelPlacesIt()
    {
        var utility = Construct(new Dictionary<string, object?>()).GetUtility();
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["utility"] = utility,
            ["config"] = new Dictionary<string, object?> { ["options"] = new Dictionary<string, object?>() },
            ["options"] = TestRunner.AtPath(new Dictionary<string, object?>
            {
                ["clean"] = new Dictionary<string, object?> { ["keys"] = new List<object?> { "key", "pass" } },
            }),
        }, null);
        ctx.Options = utility.MakeOptions(ctx);

        Assert.Equal("a key pass b", utility.Clean(ctx, "a key pass b"));
        var masked = utility.Clean(ctx, new Dictionary<string, object?> { ["pass"] = "v" })
            as Dictionary<string, object?>;
        Assert.Equal(Mask, masked?.GetValueOrDefault("pass"));
    }

    [Fact]
    public void WithNoCleanBlockTheSchemaDefaultsApply()
    {
        var utility = Construct(new Dictionary<string, object?>()).GetUtility();
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["utility"] = utility,
            ["options"] = TestRunner.AtPath(TestRunner.Credential("NOBLOCK-APIKEY-k3j5h7")),
        }, null);
        ctx.Options = utility.MakeOptions(ctx);

        Assert.Equal("failed with " + (0 < Keys.Count ? Mask : "NOBLOCK-APIKEY-k3j5h7"),
            utility.Clean(ctx, "failed with NOBLOCK-APIKEY-k3j5h7"));
        var masked = utility.Clean(ctx, new Dictionary<string, object?>
        {
            ["x-session-token"] = "RESP-TOKEN-a1b2c3d4e5",
        }) as Dictionary<string, object?>;
        Assert.Equal(Mask, masked?.GetValueOrDefault("x-session-token"));
    }

    [Fact]
    public void NoBodyOfBytesLeavesTheSdkInAnyForm()
    {
        var upload = BinaryOp();
        if (null == upload)
        {
            SkipBody();
            return;
        }

        var sinks = new List<Sink>();
        var sent = new Dictionary<string, object?>();
        var errors = new Dictionary<string, Exception>();
        var explains = new Dictionary<string, Dictionary<string, object?>>();

        foreach (var carrier in Carriers)
        {
            foreach (var scenario in Scenarios.Take(4))
            {
                foreach (var variant in Variants)
                {
                    var key = carrier.Name + "/" + scenario.Name + "/" + variant.Name;
                    // The transport is where the bytes are meant to arrive, whole.
                    var seen = new Scenario(scenario.Name, (url, fetchdef) =>
                    {
                        sent[key] = fetchdef.GetValueOrDefault("body");
                        return scenario.Respond(url, fetchdef);
                    });
                    var sdk = MakeSdk(seen, sinks);
                    var ctrl = variant.Ctrl();
                    var err = Drive(sdk, WithBody(upload.Target, carrier.Make()), ctrl, sinks);
                    if (null != err) errors[key] = err;
                    if (ctrl.TryGetValue("explain", out var ex) && ex is Dictionary<string, object?> exm)
                    {
                        explains[key] = exm;
                    }
                    sinks.AddRange(FormsOf("sdk", sdk));
                }
            }
        }

        var leaked = sinks
            .Select(s => (s.Name, Found: ContentLeaks(s.Text)))
            .Where(s => 0 < s.Found.Count)
            .ToList();

        Report("clean: content swept " + sinks.Count + " surface(s), " + leaked.Count + " leak(s)");

        Assert.True(0 == leaked.Count, "a body of bytes leaked through: " + string.Join("; ",
            leaked.Select(l => l.Name + " [" + string.Join(", ", l.Found) + "]").Distinct()));

        // The request itself is untouched: what the transport was handed is the body.
        foreach (var carrier in Carriers)
        {
            var handed = sent.GetValueOrDefault(carrier.Name + "/notfound/throw");
            Assert.True(null != handed, carrier.Name + ": the transport was not handed a body");
            Assert.True(Content == TextOf(handed), carrier.Name + ": the transport was handed something else");
        }

        // The positive half: where the body was, what describes it now is. A
        // stream is read before the first attempt, so its spec holds bytes.
        var desc = Described("bytes", ContentBytes.Length,
            StructUtils.GetPath(upload.Point, StructUtils.Jt("body", "media")) as string);
        foreach (var carrier in Carriers)
        {
            Assert.True(errors.TryGetValue(carrier.Name + "/notfound/throw", out var failed),
                carrier.Name + ": the 404 scenario must throw");
            AssertSame(desc, StructUtils.GetProp(Assert.IsType<${Name}Error>(failed).SpecVal, "body"),
                carrier.Name + ": the thrown spec");
            Assert.True(explains.TryGetValue(carrier.Name + "/ok/explain", out var explained),
                carrier.Name + ": the ok scenario should explain");
            AssertSame(desc, StructUtils.GetPath(explained, StructUtils.Jt("spec", "body")),
                carrier.Name + ": the explain record");
            // The explained fetch keeps the size of what was sent, never the body.
            var fetched = explained.GetValueOrDefault("fetchdef") as Dictionary<string, object?>;
            Assert.True(null != fetched && !fetched.ContainsKey("body"),
                carrier.Name + ": the explained fetch definition keeps the body: " + Render(fetched));
            Assert.True(Equals(ContentBytes.Length, fetched!.GetValueOrDefault("bodySize")),
                carrier.Name + ": the explained fetch definition: " + Render(fetched));
        }
    }

    [Fact]
    public void TheSweepCanSeeABodyCleanSwitchedOffShowsTheBytes()
    {
        var upload = BinaryOp();
        if (null == upload)
        {
            SkipBody();
            return;
        }

        foreach (var carrier in Carriers)
        {
            var sinks = new List<Sink>();
            var sdk = MakeSdk(Scenarios[1], sinks, new Dictionary<string, object?> { ["active"] = false });
            var err = Drive(sdk, WithBody(upload.Target, carrier.Make()),
                new Dictionary<string, object?>(), sinks);
            Assert.True(null != err, carrier.Name + ": the 404 scenario must throw");
            var leaked = sinks.Where(s => 0 < ContentLeaks(s.Text).Count).ToList();
            Assert.True(0 < leaked.Count,
                carrier.Name + ": with clean off, nothing showed the bytes: the sweep is blind");
        }
    }

    [Fact]
    public void NoResponseOfBytesLeavesTheSdkInAnyForm()
    {
        var target = UsableOp(true);
        if (null == target)
        {
            _out.WriteLine("skipped: " + NoAnswer);
            return;
        }

        var sinks = new List<Sink>();
        var errors = new Dictionary<string, Exception>();

        foreach (var status in new[] { 200, 404, 500 })
        {
            foreach (var variant in Variants)
            {
                var scenario = new Scenario("bytes", (_url, _def) => TextResponse(status, "audio/wav"));
                var sdk = MakeSdk(scenario, sinks);
                var err = Drive(sdk, target, variant.Ctrl(), sinks);
                if (null != err) errors[status + "/" + variant.Name] = err;
                sinks.AddRange(FormsOf("sdk", sdk));
            }
        }

        var leaked = sinks
            .Select(s => (s.Name, Found: ContentLeaks(s.Text, Answer)))
            .Where(s => 0 < s.Found.Count)
            .ToList();

        Report("clean: response swept " + sinks.Count + " surface(s), " + leaked.Count + " leak(s)");

        Assert.True(0 == leaked.Count, "a response of bytes leaked through: " + string.Join("; ",
            leaked.Select(l => l.Name + " [" + string.Join(", ", l.Found) + "]").Distinct()));

        // The failure still names what it could not read.
        Assert.True(errors.TryGetValue("200/throw", out var failed),
            "a response of bytes must fail the operation");
        Assert.Equal("response_content_type", Assert.IsType<${Name}Error>(failed).Code);
        Assert.True(failed!.Message.Contains("audio/wav"),
            "the error does not name the type: " + failed.Message);
    }

    [Fact]
    public void TheSweepCanSeeAResponseCleanSwitchedOffShowsTheBytes()
    {
        var target = UsableOp(true);
        if (null == target)
        {
            _out.WriteLine("skipped: " + NoAnswer);
            return;
        }

        var sinks = new List<Sink>();
        var scenario = new Scenario("bytes", (_url, _def) => TextResponse(200, "audio/wav"));
        var sdk = MakeSdk(scenario, sinks, new Dictionary<string, object?> { ["active"] = false });
        var err = Drive(sdk, target, new Dictionary<string, object?>(), sinks);
        Assert.True(null != err, "a response of bytes must fail the operation");
        var leaked = sinks.Where(s => 0 < ContentLeaks(s.Text, Answer).Count).ToList();
        Assert.True(0 < leaked.Count, "with clean off, nothing showed the response: the sweep is blind");
    }

    // Each text states the canary in a field that a cleaned structure masks by name.
    private static readonly (string Name, string Type, string Text)[] Answers =
    {
        ("json", "application/json",
            "{ \\"id\\":\\"i1\\", \\"access_token\\" : \\"" + Field + "\\", \\"size\\": 12345678901234567890 }"),
        ("nested", "application/json", Nested()),
        ("events", "text/event-stream",
            "data: {\\"token\\":\\"" + Field + "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n"),
        ("lines", "application/json", "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" + Field + "\\"}\\n"),
        ("cut", "application/json", "{\\"id\\":\\"i1\\",\\"access_token\\":\\"" + Field),
    };

    private static string Nested()
    {
        var note = StructUtils.Jsonify(new Dictionary<string, object?> { ["password"] = Field }, 0);
        return StructUtils.Jsonify(new Dictionary<string, object?> { ["id"] = "i1", ["note"] = note }, 0);
    }

    // The entity that a call resolves to is the caller's data, not a diagnostic.
    private static List<Sink> WithoutResult(List<Sink> sinks) =>
        sinks.Where(s => !s.Name.StartsWith("result:", StringComparison.Ordinal)).ToList();

    [Fact]
    public void NoFieldOfAnAnswerLeavesTheSdkInItsText()
    {
        var target = UsableOp(true);
        if (null == target)
        {
            _out.WriteLine("skipped: " + NoAnswer);
            return;
        }

        var sinks = new List<Sink>();
        var texts = new Dictionary<string, object?>();

        foreach (var (name, type, text) in Answers)
        {
            foreach (var status in new[] { 200, 404 })
            {
                foreach (var variant in Variants)
                {
                    var ctrl = variant.Ctrl();
                    var scenario = new Scenario(name, (_url, _def) => TextResponse(status, type, text));
                    Drive(MakeSdk(scenario, sinks), target, ctrl, sinks);
                    if (StructUtils.GetPath(ctrl, StructUtils.Jt("explain", "result")) is { } result)
                    {
                        texts[name + "/" + status] = StructUtils.GetProp(result, "text");
                    }
                }
            }
        }

        var left = WithoutResult(sinks);
        var leaked = left
            .Select(s => (s.Name, Found: ContentLeaks(s.Text, Field)))
            .Where(s => 0 < s.Found.Count)
            .ToList();

        Report("clean: answer swept " + left.Count + " surface(s), " + leaked.Count + " leak(s)");

        Assert.True(0 == leaked.Count, "a field of an answer leaked through: " + string.Join("; ",
            leaked.Select(l => l.Name + " [" + string.Join(", ", l.Found) + "]").Distinct()));

        // The rest of the text is kept as the server wrote it.
        foreach (var status in new[] { 200, 404 })
        {
            Assert.Equal(Answers[0].Text.Replace(Field, Mask), texts.GetValueOrDefault("json/" + status));
        }
    }

    [Fact]
    public void TheSweepCanSeeAFieldCleanSwitchedOffShowsIt()
    {
        var target = UsableOp(true);
        if (null == target)
        {
            _out.WriteLine("skipped: " + NoAnswer);
            return;
        }

        foreach (var (name, type, text) in Answers)
        {
            var sinks = new List<Sink>();
            var scenario = new Scenario(name, (_url, _def) => TextResponse(404, type, text));
            Drive(MakeSdk(scenario, sinks, new Dictionary<string, object?> { ["active"] = false }), target,
                new Dictionary<string, object?> { ["explain"] = new Dictionary<string, object?>() }, sinks);
            Assert.True(sinks.Any(s => 0 < ContentLeaks(s.Text, Field).Count),
                name + ": with clean off, nothing showed the field: the sweep is blind");
        }
    }

    // A response transform that takes a part of the body.
    private static readonly Regex BodyPart = new(@"^\`body\\.(.+)\`$");

    // An answer that holds the link wherever the point says one stands, in the
    // record its response transform takes.
    private static Dictionary<string, object?> Handed(PointTarget target, int status)
    {
        var record = new Dictionary<string, object?> { ["id"] = "i1" };
        var headers = new Dictionary<string, object?>();
        foreach (var link in (IList)StructUtils.GetProp(target.Point, "links")!)
        {
            var at = (string)StructUtils.GetProp(link, "url")!;
            if (at.StartsWith("header:", StringComparison.Ordinal))
            {
                // Another URL than the record's, which its mask would hide.
                headers[at.Substring(7)] = Capability.Replace(CapHost, "other.example.net");
            }
            else
            {
                TestRunner.Place(record, at, Capability);
            }
        }
        object answer = "list" == target.Target.Op ? new List<object?> { record } : record;
        var part = BodyPart.Match(
            StructUtils.GetPath(target.Point, StructUtils.Jt("transform", "res")) as string ?? "");
        if (!part.Success)
        {
            return Response(status, answer, headers);
        }
        var body = new Dictionary<string, object?>();
        TestRunner.Place(body, part.Groups[1].Value, answer);
        return Response(status, body, headers);
    }

    [Fact]
    public void NoLinkToAFileLeavesTheSdkInAnyForm()
    {
        var target = LinkOp();
        if (null == target)
        {
            Report("clean: link skipped, no answer of this SDK hands out a link to a file");
            Report("clean: link swept 0 surface(s), 0 leak(s)");
            return;
        }

        var sinks = new List<Sink>();
        var kept = new List<string>();

        foreach (var status in new[] { 200, 404 })
        {
            foreach (var variant in Variants)
            {
                var sdk = MakeSdk(new Scenario("link", (_url, _def) => Handed(target, status)), sinks);
                Drive(sdk, target.Target, variant.Ctrl(), sinks);
                sinks.AddRange(FormsOf("sdk", sdk));
                kept.AddRange(Kept(sdk));
            }
        }

        var left = WithoutResult(sinks);
        var leaked = left
            .Select(s => (s.Name, Found: CapabilityLeaks(s.Text)))
            .Where(s => 0 < s.Found.Count)
            .ToList();

        Report("clean: link swept " + left.Count + " surface(s), " + leaked.Count + " leak(s)");

        Assert.True(0 == leaked.Count, "a link to a file leaked through: " + string.Join("; ",
            leaked.Select(l => l.Name + " [" + string.Join(", ", l.Found) + "]").Distinct()));
        Assert.True(0 == kept.Count, "a client kept what a link holds after its call: " + string.Join(", ", kept));
    }

    [Fact]
    public void TheSweepCanSeeALinkCleanSwitchedOffShowsIt()
    {
        var target = LinkOp();
        if (null == target)
        {
            _out.WriteLine("skipped: " + NoLink);
            return;
        }

        var sinks = new List<Sink>();
        var scenario = new Scenario("link", (_url, _def) => Handed(target, 200));
        Drive(MakeSdk(scenario, sinks, new Dictionary<string, object?> { ["active"] = false }), target.Target,
            new Dictionary<string, object?> { ["explain"] = new Dictionary<string, object?>() }, sinks);
        Assert.True(WithoutResult(sinks).Any(s => 0 < CapabilityLeaks(s.Text).Count),
            "with clean off, nothing showed the link: the sweep is blind");
    }

    // A capability URL: another origin's presigned address, with a marker in
    // its path and in a query value.
    private const string CapHost = "files.example.net";
    private const string CapPath = "CANARY-CAPPATH-r6t1y8u3i5";
    private const string CapSig = "CANARY-CAPSIG-o2p7a4s9d3";
    // What a signed URL states beside its signature, which no mask may hide.
    private static readonly string[] Plain =
        { "host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin" };
    private static readonly string Capability =
        "https://" + CapHost + "/" + CapPath + "/object.bin?sig=" + CapSig +
        string.Concat(Plain.Select((word, i) => "&x" + i + "=" + Uri.EscapeDataString(word)));

    private const string NoSlot = "no slot of this SDK moves bytes; nothing to sweep";

    private static readonly List<string> CapForms = new[] { CapPath, CapSig }
        .SelectMany(v => new[] { v, Convert.ToBase64String(Encoding.UTF8.GetBytes(v)), Uri.EscapeDataString(v) })
        .ToList();

    private static List<string> CapabilityLeaks(string text)
    {
        return CapForms.Where(f => text.Contains(f)).ToList();
    }

    // The texts a client masks that are ones the capability URL holds.
    private static List<string> Kept(${Name}SDK sdk) => sdk.GetRootCtx().CleanCfg!.Values
        .Where(text => Plain.Append(Capability).Any(held => held.Contains(text)))
        .ToList();

    // One transfer this SDK can make: a slot's read or a slot's write.
    private sealed record Slot(Candidate Candidate, string Name, string Way,
        Dictionary<string, object?> Match, string? Media);

    private static List<Slot> BinarySlots()
    {
        var plain = Construct(TestRunner.Credential(CanaryCredential));
        var slots = new List<Slot>();
        foreach (var candidate in Candidates)
        {
            if (null == candidate.Accessor(plain).GetType().GetMethod("Binary"))
            {
                continue;
            }
            // An unnamed write is a slot only beside an unnamed read.
            var unnamedRead = false;
            var written = new HashSet<string>();
            foreach (var op in new[] { "load", "update", "patch", "create" })
            {
                var points = StructUtils.GetPath(plain.GetRootCtx().Config,
                    StructUtils.Jt("entity", candidate.Name, "op", op, "points")) as List<object?>;
                foreach (var point in points ?? new List<object?>())
                {
                    var res = StructUtils.GetProp(point, "response");
                    var body = StructUtils.GetProp(point, "body");
                    var read = "load" == op && "raw".Equals(StructUtils.GetProp(res, "kind")) &&
                        StructUtils.GetProp(res, "binary") is true;
                    var write = "load" != op && "raw".Equals(StructUtils.GetProp(body, "kind")) &&
                        StructUtils.GetProp(body, "binary") is true;
                    var action = StructUtils.GetProp(StructUtils.GetProp(point, "select"), "$action") as string ?? "";
                    unnamedRead = unnamedRead || (read && "" == action);
                    if ((!read && !write) || (write && (("" == action && !unnamedRead) || !written.Add(action))))
                    {
                        continue;
                    }
                    slots.Add(new Slot(candidate, action, read ? "read" : "write", Needs(point),
                        StructUtils.GetProp(read ? res : body, "media") as string));
                }
            }
        }
        return slots;
    }

    // What a call on the point must carry: its path parameters, and the
    // fields its selector requires to exist.
    private static Dictionary<string, object?> Needs(object? point)
    {
        var match = new Dictionary<string, object?>();
        var ps = StructUtils.GetPath(point, StructUtils.Jt("args", "params")) as List<object?>;
        foreach (var p in ps ?? new List<object?>())
        {
            if (StructUtils.GetProp(p, "name") is string pname)
            {
                match[pname] = "p1";
            }
        }
        var exist = StructUtils.GetPath(point, StructUtils.Jt("select", "exist")) as List<object?>;
        foreach (var name in (exist ?? new List<object?>()).OfType<string>())
        {
            match.TryAdd(name, "p1");
        }
        return match;
    }

    // What the other origin answers once the redirect is followed; 0 is a
    // transport failure.
    private sealed record Far(string Name, int Status);

    private static readonly Far[] Fars = { new("ok", 200), new("denied", 403), new("transport", 0) };

    // Beneath the transport's own HttpClient, scripted: the API redirects
    // every transfer to the capability URL, and that origin answers as far
    // does. The SDK's own send and redirect loop run above it as they do live.
    private sealed class FarHandler : HttpMessageHandler
    {
        private readonly Far _far;
        private readonly Slot _slot;
        private readonly List<string> _hops;

        public FarHandler(Far far, Slot slot, List<string> hops)
        {
            _far = far;
            _slot = slot;
            _hops = hops;
        }

        protected override HttpResponseMessage Send(HttpRequestMessage req, CancellationToken token)
        {
            var href = req.RequestUri!.AbsoluteUri;
            _hops.Add(href);
            if (!href.StartsWith("https://" + CapHost + "/", StringComparison.Ordinal))
            {
                var hop = new HttpResponseMessage(HttpMethod.Get == req.Method
                    ? System.Net.HttpStatusCode.Found : System.Net.HttpStatusCode.TemporaryRedirect)
                {
                    RequestMessage = req,
                    Content = new ByteArrayContent(Array.Empty<byte>()),
                };
                hop.Headers.TryAddWithoutValidation("Location", Capability);
                return hop;
            }
            if (0 == _far.Status)
            {
                throw new HttpRequestException("fetch failed (URL was: \\"" + href + "\\")");
            }
            var bytes = 200 == _far.Status && "read" == _slot.Way;
            // The denied body is written unescaped: the URL appears in it as it is.
            var text = bytes ? Content : 200 == _far.Status ? "{\\"id\\":\\"p1\\"}"
                : "{\\"error\\":\\"signature expired\\",\\"url\\":\\"" + href + "\\"}";
            var content = new ByteArrayContent(Encoding.UTF8.GetBytes(text));
            content.Headers.TryAddWithoutValidation("Content-Type",
                bytes && null != _slot.Media ? _slot.Media : "application/json");
            content.Headers.TryAddWithoutValidation("Content-Location", href);
            return new HttpResponseMessage((System.Net.HttpStatusCode)_far.Status)
            {
                RequestMessage = req,
                Content = content,
            };
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage req, CancellationToken token)
        {
            return Task.FromResult(Send(req, token));
        }
    }

    // The transport's process-wide clients, given the scripted handler for
    // one transfer.
    private static Exception? WithHandler(HttpMessageHandler handler, Func<Exception?> fn)
    {
        var field = typeof(HttpMessageInvoker).GetField("_handler", BindingFlags.NonPublic | BindingFlags.Instance)
            ?? throw new InvalidOperationException("clean harness: HttpClient keeps no handler field; nothing was swept");
        var clients = new[] { "DefaultHttpClient", "TransferHttpClient" }
            .Select(name => typeof(global::${Name}Sdk.Util.SdkUtility)
                .GetField(name, BindingFlags.NonPublic | BindingFlags.Static)?.GetValue(null) as HttpClient
                ?? throw new InvalidOperationException("clean harness: the transport has no " + name))
            .ToList();
        var was = clients.Select(c => field.GetValue(c)).ToList();
        try
        {
            clients.ForEach(c => field.SetValue(c, handler));
            return fn();
        }
        finally
        {
            for (var i = 0; i < clients.Count; i++)
            {
                field.SetValue(clients[i], was[i]);
            }
        }
    }

    // Asks each call, once it has its answer, whether it hides the plain words.
    private sealed class PlainFeature : BaseFeature
    {
        private readonly List<string> _seen;

        public PlainFeature(List<string> seen)
        {
            Name = "plain";
            Version = "0.0.1";
            Active = true;
            _seen = seen;
        }

        public override void PreResponse(Context ctx) =>
            _seen.Add(ctx.Utility!.Clean(ctx, string.Join(" ", Plain)) as string ?? "");
    }

    // A live client, as a transfer's redirect is followed only live; the other
    // origin is one a write may follow to when listed.
    private static ${Name}SDK CapabilitySdk(List<Sink> sinks, bool listed,
        Dictionary<string, object?>? cleanopts = null, List<string>? seen = null)
    {
        var feature = Diagnostics(sinks);
        feature["binary"] = new Dictionary<string, object?>
        {
            ["active"] = false,
            ["hosts"] = listed ? new List<object?> { CapHost } : new List<object?>(),
        };
        // Live, a signing scheme is refused without its feature.
        if (Signs.Value)
        {
            feature["hmac"] = new Dictionary<string, object?> { ["active"] = true };
        }
        var clean = new Dictionary<string, object?> { ["values"] = Values() };
        foreach (var kv in cleanopts ?? new Dictionary<string, object?>())
        {
            clean[kv.Key] = kv.Value;
        }
        var opts = TestRunner.Credential(CanaryCredential, CanarySecret);
        opts["base"] = "https://api.example.test";
        opts["feature"] = feature;
        opts["extend"] = new List<object?> { new CaptureFeature(sinks), new PlainFeature(seen ?? new List<string>()) };
        opts["clean"] = clean;
        return TestRunner.ExtendedClient(opts);
    }

    private static Exception? Transfer(${Name}SDK sdk, Slot slot, Dictionary<string, object?> ctrl,
        List<Sink> sinks)
    {
        var held = ctrl.GetValueOrDefault("explain");
        var entity = slot.Candidate.Accessor(sdk);
        object? out_ = null;
        Exception? err = null;
        try
        {
            entity.Data(new Dictionary<string, object?>(slot.Match));
            entity.Match(new Dictionary<string, object?>(slot.Match));
            // Reached by reflection: an SDK with no slot has no handle type.
            var binary = entity.GetType().GetMethod("Binary")!;
            var handle = binary.Invoke(entity, 0 == binary.GetParameters().Length ? null
                : new object?[] { "" == slot.Name ? null : slot.Name })!;
            out_ = "read" == slot.Way
                ? handle.GetType().GetMethod("Bytes")!.Invoke(handle, new object?[] { null, ctrl })
                : handle.GetType().GetMethod("Put")!.Invoke(handle, new object?[] { ContentBytes.ToArray(), null, ctrl });
        }
        catch (TargetInvocationException tie)
        {
            err = tie.InnerException ?? tie;
        }
        catch (Exception e)
        {
            err = e;
        }
        if (null != err) sinks.AddRange(FormsOf("error", err));
        if (null != out_) sinks.AddRange(FormsOf("result", out_));
        sinks.AddRange(FormsOf("match", entity.Match()));
        if (ctrl.TryGetValue("explain", out var explain) && null != explain)
        {
            sinks.AddRange(FormsOf("explain", explain));
        }
        if (null != held && !ReferenceEquals(held, ctrl.GetValueOrDefault("explain")))
        {
            sinks.AddRange(FormsOf("explain:held", held));
        }
        sinks.AddRange(FormsOf("sdk", sdk));
        return err;
    }

    [Fact]
    public void NoCapabilityUrlLeavesTheSdkInAnyForm()
    {
        var slots = BinarySlots();
        if (0 == slots.Count)
        {
            Report("clean: capability skipped, this SDK declares no binary slot");
            Report("clean: capability swept 0 surface(s), 0 leak(s)");
            return;
        }

        var sinks = new List<Sink>();
        var hops = new List<string>();
        var errors = new Dictionary<string, Exception>();
        var seen = new List<string>();
        var kept = new List<string>();

        foreach (var slot in slots)
        {
            // A write follows to another origin only where its host is listed.
            foreach (var listed in "write" == slot.Way ? new[] { true, false } : new[] { false })
            {
                foreach (var far in Fars)
                {
                    foreach (var variant in Variants)
                    {
                        var key = slot.Way + "/" + slot.Name + "/" + (listed ? "listed" : "unlisted") + "/" +
                            far.Name + "/" + variant.Name;
                        var sdk = CapabilitySdk(sinks, listed, null, seen);
                        var err = WithHandler(new FarHandler(far, slot, hops),
                            () => Transfer(sdk, slot, variant.Ctrl(), sinks));
                        kept.AddRange(Kept(sdk));
                        if (null != err) errors[key] = err;
                    }
                }
            }
        }

        var leaked = sinks
            .Select(s => (s.Name, Found: CapabilityLeaks(s.Text)))
            .Where(s => 0 < s.Found.Count)
            .ToList();

        Report("clean: capability swept " + sinks.Count + " surface(s), " + leaked.Count + " leak(s)");

        Assert.True(0 == leaked.Count, "a capability URL leaked through: " + string.Join("; ",
            leaked.Select(l => l.Name + " [" + string.Join(", ", l.Found) + "]").Distinct()));

        // The URL is a secret of its call: the client keeps none of it, and the
        // plain words beside its signature stay readable.
        var hid = seen.Where(text => string.Join(" ", Plain) != text).ToList();
        Report("clean: capability left " + kept.Count + " value(s) with the client, hid plain words in " +
            hid.Count + " call(s)");
        Assert.True(0 == kept.Count,
            "a client kept what a capability URL holds after its call: " + string.Join(", ", kept));
        Assert.True(0 < seen.Count, "no call was asked what it hides");
        Assert.True(0 == hid.Count, "a call hides plain words: " + hid.FirstOrDefault());

        // The positive half: the redirect was followed, and what was refused says so.
        Assert.True(hops.Contains(Capability), "no transfer reached the other origin: the sweep followed nothing");
        foreach (var slot in slots.Where(s => "write" == s.Way))
        {
            errors.TryGetValue("write/" + slot.Name + "/unlisted/ok/throw", out var refused);
            Assert.Equal("binary_redirect_refused", (refused as ${Name}Error)?.Code);
        }
    }

    [Fact]
    public void TheSweepCanSeeACapabilityUrlCleanSwitchedOffShowsIt()
    {
        var slots = BinarySlots();
        if (0 == slots.Count)
        {
            _out.WriteLine("skipped: " + NoSlot);
            return;
        }

        var sinks = new List<Sink>();
        var slot = slots[0];
        var far = Fars.First(f => "transport" == f.Name);
        var err = WithHandler(new FarHandler(far, slot, new List<string>()),
            () => Transfer(CapabilitySdk(sinks, true, new Dictionary<string, object?> { ["active"] = false }),
                slot, new Dictionary<string, object?> { ["explain"] = new Dictionary<string, object?>() }, sinks));
        Assert.True(null != err, "a transport failure at the other origin must fail the transfer");
        var leaked = sinks.Where(s => 0 < CapabilityLeaks(s.Text).Count).ToList();
        Assert.True(0 < leaked.Count, "with clean off, nothing showed the capability URL: the sweep is blind");
    }

    // A stream that fails whatever is asked of it.
    private sealed class UnreadableStream : Stream
    {
        private static Exception Touched() => new InvalidOperationException("the stream was touched");

        public override bool CanRead => throw Touched();
        public override bool CanSeek => throw Touched();
        public override bool CanWrite => throw Touched();
        public override long Length => throw Touched();
        public override long Position { get => throw Touched(); set => throw Touched(); }
        public override void Flush() => throw Touched();
        public override int Read(byte[] buffer, int offset, int count) => throw Touched();
        public override long Seek(long offset, SeekOrigin origin) => throw Touched();
        public override void SetLength(long value) => throw Touched();
        public override void Write(byte[] buffer, int offset, int count) => throw Touched();
        public override string ToString() => throw Touched();
    }

    [Fact]
    public void BytesAreDescribedWhereverTheySitAndAStreamIsNeverRead()
    {
        var sdk = Construct(TestRunner.Credential(CanaryCredential));
        var utility = sdk.GetUtility();
        var rootctx = sdk.GetRootCtx();
        var bytes = Described("bytes", ContentBytes.Length, null);

        var live = ContentBytes.ToArray();
        var cleaned = utility.Clean(rootctx, new Dictionary<string, object?>
        {
            ["held"] = new List<object?> { new Dictionary<string, object?> { ["deep"] = live } },
            ["memory"] = new ReadOnlyMemory<byte>(live),
            ["upload"] = new UnreadableStream(),
            ["x-upload-token"] = ContentBytes.ToArray(),
            ["note"] = Content,
        });
        AssertSame(bytes, StructUtils.GetPath(cleaned, StructUtils.Jt("held", "0", "deep")), "bytes in a list");
        AssertSame(bytes, StructUtils.GetProp(cleaned, "memory"), "a memory of bytes");
        AssertSame(Described("stream", null, null), StructUtils.GetProp(cleaned, "upload"), "a stream");
        Assert.Equal(Mask, StructUtils.GetProp(cleaned, "x-upload-token"));
        Assert.Equal(Content, StructUtils.GetProp(cleaned, "note"));
        Assert.True(live.SequenceEqual(ContentBytes), "the live bytes were changed");
        AssertSame(bytes, utility.Clean(rootctx, ContentBytes.ToArray()), "bytes at the top");
        Assert.Equal(Content, utility.Clean(rootctx, Content));

        var off = Construct(new Dictionary<string, object?>
        {
            ["clean"] = new Dictionary<string, object?> { ["active"] = false },
        });
        Assert.True(ReferenceEquals(live, off.GetUtility().Clean(off.GetRootCtx(), live)),
            "with clean off the bytes are returned as they are");

        // By the model: only at a point marked binary is a string body bytes.
        object? CleanedAt(Dictionary<string, object?> declared, object body, object? given = null)
        {
            var ctx = utility.MakeContext(new Dictionary<string, object?>
            {
                ["point"] = new Dictionary<string, object?> { ["body"] = declared },
                ["spec"] = new Spec(new Dictionary<string, object?> { ["body"] = body }),
                ["reqdata"] = new Dictionary<string, object?> { ["$body"] = given ?? body },
            }, rootctx);
            return utility.Clean(ctx, new Dictionary<string, object?>
            {
                ["spec"] = ctx.Spec, ["reqdata"] = ctx.Reqdata,
                ["copy"] = Content, ["x-copy-token"] = Content, ["other"] = "unrelated",
            });
        }

        var binary = new Dictionary<string, object?>
        {
            ["kind"] = "raw", ["media"] = "audio/wav", ["binary"] = true,
        };
        var typed = Described("bytes", ContentBytes.Length, "audio/wav");

        var text = CleanedAt(binary, Content);
        AssertSame(typed, StructUtils.GetPath(text, StructUtils.Jt("spec", "body")), "a string at a binary point");
        AssertSame(typed, StructUtils.GetPath(text, StructUtils.Jt("reqdata", "$body")), "the request data");
        AssertSame(typed, StructUtils.GetProp(text, "copy"), "a string equal to the live body");
        Assert.Equal(Mask, StructUtils.GetProp(text, "x-copy-token"));
        Assert.Equal("unrelated", StructUtils.GetProp(text, "other"));

        var streamed = CleanedAt(binary, ContentBytes.ToArray(), new UnreadableStream());
        AssertSame(typed, StructUtils.GetPath(streamed, StructUtils.Jt("spec", "body")), "the bytes read from a stream");
        AssertSame(Described("stream", null, "audio/wav"),
            StructUtils.GetPath(streamed, StructUtils.Jt("reqdata", "$body")), "the live stream");
        Assert.Equal(Content, StructUtils.GetProp(streamed, "copy"));

        var plain = CleanedAt(new Dictionary<string, object?> { ["kind"] = "raw", ["media"] = "text/vtt" }, Content);
        Assert.Equal(Content, StructUtils.GetPath(plain, StructUtils.Jt("spec", "body")));
        Assert.Equal(Content, StructUtils.GetPath(plain, StructUtils.Jt("reqdata", "$body")));

        var json = CleanedAt(new Dictionary<string, object?> { ["kind"] = "json", ["media"] = "application/json" },
            new Dictionary<string, object?> { ["name"] = "n1" });
        Assert.Equal("n1", StructUtils.GetPath(json, StructUtils.Jt("spec", "body", "name")));
    }
}
`
}


export {
  TestClean
}
