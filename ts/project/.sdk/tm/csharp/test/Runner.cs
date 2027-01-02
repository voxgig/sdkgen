// ProjectName SDK test-runner SUPPORT (vendor-tag rollout): env overrides,
// the sdk-test-control.json skip machinery, live pacing, the
// ../SDKREL/.sdk/test/test.json spec loader, and ctx/entity conversion
// helpers. The corpus ENGINE that used to live beside them
// (RunSet/MatchDeep/MatchString) is retired: both corpora now run on the
// vendored omni runner through OmniResolver.cs. The class names are
// unchanged so the emitted TestEntity/TestDirect call sites
// (TestRunner.IsControlSkipped, StructRunner.ConvertElement, ...) need no
// churn - the go split's zero-churn rule, class-scoped.

using System.Diagnostics.CodeAnalysis;
using System.Globalization;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.RegularExpressions;

using Voxgig.Struct;
using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

// Env-var driven tests (proxy fromEnv, live overrides) require serial
// execution; determinism beats speed here.
[assembly: CollectionBehavior(DisableTestParallelization = true)]

namespace ProjectNameSdk.Test;

public class EntityTestSetup
{
    public ProjectNameSDK Client = null!;
    public Dictionary<string, object?> Data = new();
    public Dictionary<string, object?> Idmap = new();
    public Dictionary<string, object?> Env = new();
    public bool Explain;
    public bool Live;
    public bool SyntheticOnly;
    public long Now;
}

// Support-only remnant of the retired struct corpus runner: the shared
// spec path, the JSON loader and the loose deep-equality the feature and
// entity tests compare with. The engine half (RunSet/RunSetFull/FixJson)
// is superseded by OmniResolver over the vendored omni port.
public static class StructRunner
{
    private static string SourceDir([CallerFilePath] string path = "")
        => Path.GetDirectoryName(path)!;

    // The shared SDK test spec lives at <sdk-project>/.sdk/test/test.json,
    // i.e. ../SDKREL/.sdk/test/test.json relative to this test folder.
    public static string TestJsonPath()
    {
        return Path.GetFullPath(
            Path.Combine(SourceDir(), "..", "SDKREL", ".sdk", "test", "test.json"));
    }

    // Convert a JsonElement tree into native C# types.
    public static object? ConvertElement(JsonElement el)
    {
        return el.ValueKind switch
        {
            JsonValueKind.Object => el.EnumerateObject()
                .ToDictionary(p => p.Name, p => ConvertElement(p.Value)),
            JsonValueKind.Array  => el.EnumerateArray()
                .Select(ConvertElement)
                .ToList<object?>(),
            JsonValueKind.String => el.GetString(),
            JsonValueKind.Number => el.TryGetInt64(out long l) ? (object?)l : el.GetDouble(),
            JsonValueKind.True   => (object?)true,
            JsonValueKind.False  => (object?)false,
            JsonValueKind.Null   => null,
            _                    => null,
        };
    }

    // Deep structural equality (numbers are compared by value, ignoring
    // int/long/double; NONE compares equal to null).
    public static bool DeepEqual(object? a, object? b)
    {
        // NONE (TS undefined) compares equal to null for test comparison.
        bool aNone = ReferenceEquals(a, StructUtils.NONE);
        bool bNone = ReferenceEquals(b, StructUtils.NONE);
        if (aNone) a = null;
        if (bNone) b = null;
        if (a == null && b == null) return true;
        if (a == null || b == null) return false;

        // Numeric equivalence across int/long/double.
        if (IsNumeric(a) && IsNumeric(b))
            return ToDouble(a) == ToDouble(b);

        if (a is bool ab && b is bool bb) return ab == bb;
        if (a is string sa && b is string sb) return sa == sb;

        if (a is Dictionary<string, object?> am && b is Dictionary<string, object?> bm)
        {
            if (am.Count != bm.Count) return false;
            foreach (var kv in am)
            {
                if (!bm.TryGetValue(kv.Key, out object? bv)) return false;
                if (!DeepEqual(kv.Value, bv)) return false;
            }
            return true;
        }

        // Handle any IList (List<object?>, List<string>, List<List<object?>>, etc.)
        if (a is System.Collections.IList al && b is System.Collections.IList bl)
        {
            if (al.Count != bl.Count) return false;
            for (int i = 0; i < al.Count; i++)
                if (!DeepEqual(al[i], bl[i])) return false;
            return true;
        }

        return a.Equals(b);
    }

    private static bool IsNumeric(object? v) =>
        v is int or long or double or float or short or byte;

    public static bool IsNumericValue(object? v) => IsNumeric(v);

    private static double ToDouble(object? v) => v switch
    {
        int    i => i,
        long   l => l,
        double d => d,
        float  f => f,
        _        => 0,
    };

    public static double ToDoubleVal(object? v) => ToDouble(v);
}

public static class TestRunner
{
    private static bool _envLocalLoaded;
    private static readonly object EnvLock = new();

    private static string SourceDir([CallerFilePath] string path = "")
        => Path.GetDirectoryName(path)!;

    public static string TestDir() => SourceDir();

    // The content a file flow's step moves, by apidef's rule: byte or
    // character k = (seed + 7 * floor(i / 2)) mod n, where text maps k to the
    // character 32 + k, or a line feed for k = 95.
    public static object FileContent(string content, int size, int seed)
    {
        var n = "text" == content ? 96 : 256;
        var ks = Enumerable.Range(0, size).Select(i => (seed + 7 * (i / 2)) % n).ToArray();
        return "text" == content
            ? new string(ks.Select(k => 95 == k ? '\n' : (char)(32 + k)).ToArray())
            : ks.Select(k => (byte)k).ToArray();
    }

    public static void LoadEnvLocal()
    {
        lock (EnvLock)
        {
            if (_envLocalLoaded)
            {
                return;
            }
            _envLocalLoaded = true;

            var envFile = Path.Combine(SourceDir(), "..", "SDKREL", ".env.local");
            if (!File.Exists(envFile))
            {
                return;
            }
            foreach (var rawline in File.ReadAllLines(envFile))
            {
                var line = rawline.Trim();
                if (line == "" || line.StartsWith('#'))
                {
                    continue;
                }
                var parts = line.Split('=', 2);
                if (parts.Length == 2)
                {
                    Environment.SetEnvironmentVariable(parts[0].Trim(), parts[1].Trim());
                }
            }
        }
    }

    public static Dictionary<string, object?> EnvOverride(Dictionary<string, object?> m)
    {
        if (Environment.GetEnvironmentVariable("PROJECTENV_TEST_LIVE") == "TRUE" ||
            Environment.GetEnvironmentVariable("PROJECTENV_TEST_OVERRIDE") == "TRUE")
        {
            foreach (var key in m.Keys.ToList())
            {
                var envval = Environment.GetEnvironmentVariable(key);
                if (!string.IsNullOrEmpty(envval))
                {
                    envval = envval.Trim();
                    if (envval.StartsWith('{'))
                    {
                        try
                        {
                            var el = JsonSerializer.Deserialize<JsonElement>(envval);
                            m[key] = StructRunner.ConvertElement(el);
                            continue;
                        }
                        catch (JsonException)
                        {
                            // fall through to raw string
                        }
                    }
                    m[key] = envval;
                }
            }
        }

        var explain = Environment.GetEnvironmentVariable("PROJECTENV_TEST_EXPLAIN");
        if (!string.IsNullOrEmpty(explain))
        {
            m["PROJECTENV_TEST_EXPLAIN"] = explain;
        }

        return m;
    }

    // --- sdk-test-control.json ---------------------------------------------

    private static Dictionary<string, object?>? _testControl;

    // LoadTestControl reads sdk-test-control.json from this test dir; caches
    // after first read. Returns an empty-skip default if the file is missing
    // or invalid so tests never crash on a bad config.
    public static Dictionary<string, object?> LoadTestControl()
    {
        if (_testControl != null)
        {
            return _testControl;
        }
        var ctrlPath = Path.Combine(SourceDir(), "sdk-test-control.json");
        var def = new Dictionary<string, object?>
        {
            ["version"] = 1,
            ["test"] = new Dictionary<string, object?>
            {
                ["skip"] = new Dictionary<string, object?>
                {
                    ["live"] = new Dictionary<string, object?>
                    {
                        ["direct"] = new List<object?>(),
                        ["entityOp"] = new List<object?>(),
                    },
                    ["unit"] = new Dictionary<string, object?>
                    {
                        ["direct"] = new List<object?>(),
                        ["entityOp"] = new List<object?>(),
                    },
                },
            },
        };
        try
        {
            var el = JsonSerializer.Deserialize<JsonElement>(File.ReadAllText(ctrlPath));
            _testControl = StructRunner.ConvertElement(el) as Dictionary<string, object?> ?? def;
        }
        catch (Exception)
        {
            _testControl = def;
        }
        return _testControl;
    }

    // LiveClientOptions returns the extra SDK options every LIVE client is
    // constructed with, read from sdk-test-control.json `test.client.options`.
    //
    // The generated live client knows two things: the base URL (from the
    // spec) and the credential (from the environment). Everything else about
    // how a particular API wants to be talked to - which features to switch
    // on, and with what settings - is a property of THAT API, known to the
    // project and to nothing in the toolchain.
    //
    // Merged UNDER the generated fields, so the suite's own
    // base/apikey/server values win: this ADDS to the live client, it does
    // not redirect it.
    //
    // Reserved fields are stripped HERE rather than at each merge site: the
    // generated dictionary only names a field when the model calls for one,
    // so a "base" in this block would face no competing value and would
    // silently redirect the whole suite - credential included - to another
    // host. An earlier name among them stays out as it did before the
    // option moved.
    private static readonly string[] LiveReserved =
    {
        "base", "path", "server", "apikey", "token", "username", "password", "key",
        "prefix", "suffix", "secret",
    };

    public static Dictionary<string, object?> LiveClientOptions()
    {
        var ctrl = LoadTestControl();
        if (!ctrl.TryGetValue("test", out var testRaw) ||
            testRaw is not Dictionary<string, object?> test ||
            !test.TryGetValue("client", out var clientRaw) ||
            clientRaw is not Dictionary<string, object?> client ||
            !client.TryGetValue("options", out var optsRaw) ||
            optsRaw is not Dictionary<string, object?> opts)
        {
            return new Dictionary<string, object?>();
        }

        var out_ = new Dictionary<string, object?>();
        foreach (var kv in opts)
        {
            if (Array.IndexOf(LiveReserved, kv.Key) < 0)
            {
                out_[kv.Key] = kv.Value;
            }
        }
        return out_;
    }

    // IsControlSkipped checks sdk-test-control.json for a skip entry.
    // Returns (skip, reason).
    public static (bool, string) IsControlSkipped(string kind, string name, string mode)
    {
        var ctrl = LoadTestControl();
        if (ctrl["test"] is not Dictionary<string, object?> test ||
            !test.TryGetValue("skip", out var skipRaw) ||
            skipRaw is not Dictionary<string, object?> skip ||
            !skip.TryGetValue(mode, out var modeRaw) ||
            modeRaw is not Dictionary<string, object?> modeMap ||
            !modeMap.TryGetValue(kind, out var itemsRaw) ||
            itemsRaw is not List<object?> items)
        {
            return (false, "");
        }
        foreach (var raw in items)
        {
            if (raw is not Dictionary<string, object?> item)
            {
                continue;
            }
            var reason = item.TryGetValue("reason", out var r) ? r as string ?? "" : "";
            if (kind == "direct" &&
                item.TryGetValue("test", out var t) && t as string == name)
            {
                return (true, reason);
            }
            if (kind == "entityOp")
            {
                var ent = item.TryGetValue("entity", out var e) ? e as string ?? "" : "";
                var op = item.TryGetValue("op", out var o) ? o as string ?? "" : "";
                if (ent + "." + op == name)
                {
                    return (true, reason);
                }
            }
        }
        return (false, "");
    }

    // LiveDelayMs returns the configured per-test live delay in ms; default 500.
    public static int LiveDelayMs()
    {
        var ctrl = LoadTestControl();
        if (ctrl["test"] is Dictionary<string, object?> test &&
            test.TryGetValue("live", out var liveRaw) &&
            liveRaw is Dictionary<string, object?> live &&
            live.TryGetValue("delayMs", out var v))
        {
            var n = ProjectNameSdk.Helpers.ToInt(v);
            if (n >= 0)
            {
                return n;
            }
        }
        return 500;
    }

    // --- test.json spec ------------------------------------------------------

    private static Dictionary<string, object?>? _testSpec;

    public static Dictionary<string, object?> LoadTestSpec()
    {
        if (_testSpec != null)
        {
            return _testSpec;
        }
        var el = JsonSerializer.Deserialize<JsonElement>(
            File.ReadAllText(StructRunner.TestJsonPath()));
        _testSpec = StructRunner.ConvertElement(el) as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
        return _testSpec;
    }

    public static Dictionary<string, object?>? GetSpec(
        Dictionary<string, object?>? spec, params string[] keys)
    {
        object? cur = spec;
        foreach (var key in keys)
        {
            if (cur is Dictionary<string, object?> m)
            {
                cur = m.TryGetValue(key, out var v) ? v : null;
            }
            else
            {
                return null;
            }
        }
        return cur as Dictionary<string, object?>;
    }

    // --- context factories ------------------------------------------------

    // MakeCtxFromMap creates a Context from a JSON test entry's ctx or args map.
    public static Context MakeCtxFromMap(Dictionary<string, object?>? ctxmap,
        ProjectNameSDK? client, Utility? utility)
    {
        ctxmap ??= new Dictionary<string, object?>();

        var ctx = new Context(ctxmap, null);

        if (client != null)
        {
            ctx.Client = client;
            ctx.Utility = utility;
        }
        if (ctx.Options == null && client != null)
        {
            ctx.Options = client.Options();
        }

        // Handle spec from JSON map (Context expects a Spec, JSON gives map).
        if (ctxmap.TryGetValue("spec", out var specRaw) &&
            specRaw is Dictionary<string, object?> specMap)
        {
            ctx.Spec = new Spec(specMap);
        }

        // Handle result from JSON map.
        if (ctxmap.TryGetValue("result", out var resRaw) &&
            resRaw is Dictionary<string, object?> resMap)
        {
            ctx.Result = new Result(resMap);
            if (resMap.TryGetValue("err", out var errRaw) &&
                errRaw is Dictionary<string, object?> errMap &&
                errMap.TryGetValue("message", out var msgRaw) &&
                msgRaw is string msg)
            {
                ctx.Result.Err = new ProjectNameError("", msg, null);
            }
        }

        // Handle response from JSON map.
        if (ctxmap.TryGetValue("response", out var respRaw) &&
            respRaw is Dictionary<string, object?> respMap)
        {
            ctx.Response = new Response(respMap);
            if (respMap.TryGetValue("body", out var body) && body != null)
            {
                var bodyCopy = body;
                ctx.Response.JsonFunc = () => bodyCopy;
            }
            if (respMap.TryGetValue("headers", out var headersRaw) &&
                headersRaw is Dictionary<string, object?> headers)
            {
                var lowerHeaders = new Dictionary<string, object?>();
                foreach (var kv in headers)
                {
                    lowerHeaders[kv.Key.ToLowerInvariant()] = kv.Value;
                }
                ctx.Response.Headers = lowerHeaders;
            }
        }

        return ctx;
    }

    public static void FixCtx(Context ctx, ProjectNameSDK client)
    {
        if (ctx.Client != null && ctx.Options == null)
        {
            ctx.Options = ctx.Client.Options();
        }
    }

    // ErrFromMap creates an error from a JSON map like
    // {"message": "...", "code": "..."}.
    public static Exception? ErrFromMap(Dictionary<string, object?>? m)
    {
        if (m == null)
        {
            return null;
        }
        var msg = m.TryGetValue("message", out var msgRaw) ? msgRaw as string : null;
        if (string.IsNullOrEmpty(msg))
        {
            return null;
        }
        var code = m.TryGetValue("code", out var codeRaw) ? codeRaw as string ?? "" : "";
        return new ProjectNameError(code, msg, null);
    }

    // A live check that did not pass, as main.kit.test.live.strict decides:
    // strict fails the test; lenient prints the reason and the caller
    // returns, as xunit 2 has no runtime skip.
    public static void LiveMiss(bool strict, string reason)
    {
        Assert.False(strict, reason);
        Console.WriteLine("skip: " + reason);
    }

    // An account holding no record for the test to read skips either way.
    public static void LiveEmpty(string reason)
    {
        Console.WriteLine("skip: " + reason);
    }

    // A live response that succeeded: no error, ok, and a 2xx status.
    public static bool LiveOk(Dictionary<string, object?> result)
    {
        var status = ProjectNameSdk.Helpers.ToInt(result.TryGetValue("status", out var s) ? s : null);
        return (!result.TryGetValue("err", out var err) || err == null)
            && Equals(result.TryGetValue("ok", out var ok) ? ok : null, true)
            && status >= 200 && status < 300;
    }

    // A live list response's records: the body, or the first list an
    // envelope holds.
    public static List<object?>? LiveList(object? data)
    {
        if (data is List<object?> list)
        {
            return list;
        }
        if (data is Dictionary<string, object?> map)
        {
            var keys = new List<string>(map.Keys);
            keys.Sort(StringComparer.Ordinal);
            foreach (var key in keys)
            {
                if (map[key] is List<object?> found)
                {
                    return found;
                }
            }
        }
        return null;
    }

    // A live response for a message: the SDK's error, or else its status and
    // content type, never its body.
    public static string LiveDescribe(Dictionary<string, object?> result)
    {
        if (result.TryGetValue("err", out var err) && err != null)
        {
            return err is Exception e ? e.Message : (err.ToString() ?? "");
        }
        var output = "HTTP " + (result.TryGetValue("status", out var status) ? status : null);
        if (result.TryGetValue("headers", out var headers) &&
            headers is Dictionary<string, object?> hmap)
        {
            foreach (var entry in hmap)
            {
                if (string.Equals(entry.Key, "content-type", StringComparison.OrdinalIgnoreCase)
                    && entry.Value != null)
                {
                    output += " " + (entry.Value.ToString() ?? "").Split(';')[0].Trim();
                }
            }
        }
        return output;
    }

    // The record a create-less flow reads live: the first its list returns,
    // put where the flow reads the fixture's existing records, a record with
    // no identity taking the fallback. False once the test is settled.
    public static bool LiveExisting(Dictionary<string, object?> data, bool strict, string name,
        string field, object? fallback, Func<object?> list)
    {
        object? found;
        try
        {
            found = list();
        }
        catch (Exception e)
        {
            LiveMiss(strict, "Live list discovery failed: " + e.Message);
            return false;
        }
        if (found is not List<object?> items)
        {
            LiveMiss(strict, "Live list discovery returned no list");
            return false;
        }
        if (items.Count == 0)
        {
            LiveEmpty("The account has no " + name + " record to load");
            return false;
        }
        var record = items[0] is IEntity ent ? ent.Data() : items[0];
        var fields = record as Dictionary<string, object?>;
        if (fields == null || !fields.TryGetValue(field, out var held) || held == null)
        {
            if (fallback == null)
            {
                LiveMiss(strict, "Live entity test blocked: the listed " + name + " record has no " + field
                    + ", and neither *_ENTID nor the load route's example gives one");
                return false;
            }
            var filled = fields == null
                ? new Dictionary<string, object?>() : new Dictionary<string, object?>(fields);
            filled[field] = fallback;
            record = filled;
        }
        if (!(data.TryGetValue("existing", out var existing) &&
            existing is Dictionary<string, object?> emap))
        {
            emap = new Dictionary<string, object?>();
            data["existing"] = emap;
        }
        emap[name] = new Dictionary<string, object?> { ["live01"] = record };
        return true;
    }

    // Identities compared by their string forms: a route parameter's
    // value is a string where the record may hold a number.
    public static bool LiveSameId(object? a, object? b)
    {
        if (a == null || b == null)
        {
            return a == null && b == null;
        }
        return LiveIdString(a) == LiveIdString(b);
    }

    private static string LiveIdString(object v)
    {
        var invariant = System.Globalization.CultureInfo.InvariantCulture;
        switch (v)
        {
            case bool flag:
                return flag ? "true" : "false";
            case double d when !double.IsInfinity(d) && d == Math.Round(d) && Math.Abs(d) < 9.0e15:
                return ((long)d).ToString(invariant);
            case IFormattable formattable:
                return formattable.ToString(null, invariant);
        }
        return v.ToString() ?? "";
    }

    // Sleeps test.live.delayMs before a live request.
    public static void LivePace()
    {
        System.Threading.Thread.Sleep(LiveDelayMs());
    }

    // In a lenient live run a failing check is reported and the test
    // returns, observing the live API rather than failing on it.
    public static void LiveObserve(Exception err, bool live, bool strict)
    {
        if (strict || !live)
        {
            System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(err).Throw();
        }
        Console.WriteLine("skip: live run, main.kit.test.live.strict is false: " + err.Message);
    }

    // EntityListToData extracts data maps from a list of entity objects.
    public static List<object?> EntityListToData(List<object?> list)
    {
        var outlist = new List<object?>();
        foreach (var item in list)
        {
            if (item is IEntity ent)
            {
                if (ent.Data() is Dictionary<string, object?> dm)
                {
                    outlist.Add(dm);
                }
            }
            else if (item is Dictionary<string, object?> m)
            {
                outlist.Add(m);
            }
        }
        return outlist;
    }

    // Each option the model sets elsewhere than the generator: from where, to where.
    private static readonly List<(string From, string To)> ToPath = Moves(false);
    private static readonly List<(string From, string To)> ToHome = Moves(true);

    private static List<(string From, string To)> Moves(bool back)
    {
        return SdkSchema.Option.Values.OrderBy(entry => entry.Slot)
            .Where(entry => null != entry.Home)
            .Select(entry => back ? (entry.Path, entry.Home!) : (entry.Home!, entry.Path))
            .OrderByDescending(move => move.Item1.Split('.').Length)
            .ToList();
    }

    // Options a test writes at the generator's paths, at this SDK's model paths,
    // with each one this SDK requires that the test leaves out.
    [return: NotNullIfNotNull(nameof(opts))]
    public static Dictionary<string, object?>? AtPath(Dictionary<string, object?>? opts)
    {
        return Filled(Cleared(AsGiven(opts)));
    }

    // The same with nothing added: for a test whose subject is an option left out.
    [return: NotNullIfNotNull(nameof(opts))]
    public static Dictionary<string, object?>? AsGiven(Dictionary<string, object?>? opts)
    {
        return Moved(opts, ToPath);
    }

    // Options this SDK hands back, where the generator sets them.
    [return: NotNullIfNotNull(nameof(opts))]
    public static Dictionary<string, object?>? AtHome(Dictionary<string, object?>? opts)
    {
        return Moved(opts, ToHome);
    }

    // The option ids the first set binds, a key or user slot before a secret.
    private static readonly string[] Slots = { "key", "token", "user", "id", "pass", "secret" };
    private static readonly List<string> Bound = null != Sets().FirstOrDefault()
        ? SetIds(Sets().First()) : SlotIds(Schemes().FirstOrDefault());

    // A scheme's options by slot, the credential's slot first.
    public static List<string> SlotIds(object? scheme)
    {
        return (StructUtils.GetProp(scheme, "slot") as Dictionary<string, object?>
                ?? new Dictionary<string, object?>())
            .OrderBy(kv => Array.IndexOf(Slots, kv.Key))
            .Select(kv => Convert.ToString(kv.Value, CultureInfo.InvariantCulture) ?? "").ToList();
    }

    // A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
    public static List<string> SetIds(object? set)
    {
        var ids = new List<string>();
        foreach (var scheme in SdkOption.SetSchemes(set))
        {
            var kind = scheme.GetValueOrDefault("kind") as string;
            var each = "client" == kind || "refresh" == kind
                ? new List<string> { StructUtils.GetPath(scheme, StructUtils.Jt("slot", "token")) as string ?? "" }
                : SlotIds(scheme);
            foreach (var id in each)
            {
                if ("" != id && !ids.Contains(id)) ids.Add(id);
            }
        }
        return ids;
    }

    // Each option by its id and by each path it was set at. An earlier path
    // several options list names the one the first scheme binds, else the first.
    private static readonly Dictionary<string, OptionEntry> ByName = Named();

    private static Dictionary<string, OptionEntry> Named()
    {
        var out_ = new Dictionary<string, OptionEntry>(SdkSchema.Option);
        foreach (var (id, entry) in SdkSchema.Option.OrderBy(kv => Bound.Contains(kv.Key) ? 0 : 1)
            .ThenBy(kv => kv.Value.Slot).Select(kv => (kv.Key, kv.Value)))
        {
            foreach (var was in entry.Was)
            {
                if (!(out_.TryGetValue(was, out var held) && held.Active))
                {
                    out_[was] = entry;
                }
            }
        }
        return out_;
    }

    private static readonly Dictionary<OptionEntry, string> Ids =
        SdkSchema.Option.ToDictionary(kv => kv.Value, kv => kv.Key);

    // The earlier names a message can quote: camel-cased or dotted, never a word.
    private static readonly List<string> Quoted = ByName.Keys
        .Where(name => name != Ids[ByName[name]] && Regex.IsMatch(name, "[A-Z.]"))
        .OrderByDescending(name => name.Length).ToList();

    // A feature's option by the key its source reads, where no id or earlier
    // path names it.
    private static readonly Dictionary<string, string> ByKey = ByFeatureKey();

    private static Dictionary<string, string> ByFeatureKey()
    {
        var out_ = new Dictionary<string, string>();
        foreach (var (id, entry) in SdkSchema.Option.Select(kv => (kv.Key, kv.Value)))
        {
            if (!entry.Active || null == entry.Feature) continue;
            var key = "feature." + entry.Feature + "." + entry.Key;
            if (!ByName.ContainsKey(key)) out_[key] = id;
        }
        return out_;
    }

    // Where this SDK sets an option a test names by its id or by a path it was
    // set at, and back. A name no option has, beneath one that has, follows it.
    public static string PathOf(string name)
    {
        var head = ByName.Keys.Where(n => name == n || name.StartsWith(n + ".", StringComparison.Ordinal))
            .OrderByDescending(n => n.Length).FirstOrDefault();
        return null == head ? Renamed(name, ToPath) : ByName[head].Path + name.Substring(head.Length);
    }

    // The options that give a scheme, the first by default, a credential, where
    // a test sets them: its first slot takes value, its second second.
    public static Dictionary<string, object?> Credential(object? value, object? second = null, object? scheme = null)
    {
        var opts = new Dictionary<string, object?>();
        var ids = null == scheme ? Bound : SlotIds(scheme);
        for (var i = 0; i < ids.Count; i++)
        {
            var val = 0 == i ? value : 1 == i ? second : null;
            if (null != val)
            {
                Place(opts, SettingPath(ids[i]), val);
            }
        }
        return opts;
    }

    public static string SettingPath(string id) =>
        SdkOption.OPTION[id] is { } entry ? entry.Home ?? entry.Path : id;

    // A value at a dotted path, merged with a map already there unless it replaces it.
    public static void Place(Dictionary<string, object?> node, string path, object? value, bool replace = false)
    {
        var keys = path.Split('.');
        var at = node;
        foreach (var key in keys[..^1])
        {
            if (at.GetValueOrDefault(key) is not Dictionary<string, object?> next)
            {
                next = new Dictionary<string, object?>();
                at[key] = next;
            }
            at = next;
        }
        if (!replace && at.GetValueOrDefault(keys[^1]) is Dictionary<string, object?> here
            && value is Dictionary<string, object?> given)
        {
            var merged = new Dictionary<string, object?>(here);
            foreach (var kv in given)
            {
                merged[kv.Key] = kv.Value;
            }
            at[keys[^1]] = merged;
        }
        else
        {
            at[keys[^1]] = value;
        }
    }

    public static string HomeOf(string path)
    {
        return Renamed(path, ToHome);
    }

    private static string KindOf(object? value) => value switch
    {
        null => "null",
        System.Collections.IList => "list",
        Dictionary<string, object?> => "map",
        string => "string",
        bool => "boolean",
        sbyte or byte or short or ushort or int or uint or long or ulong or float or double or decimal => "number",
        _ => "object",
    };

    // A value a corpus case gives in an earlier form, given to into in today's:
    // true where it was one. A map replaced a scalar where it holds keys no option
    // has; a number sets each leaf of the map that replaced it; a string sets a
    // list of its comma-separated parts, or a number; null switches it off.
    private static bool Former(string name, object? value, Action<string, object?> into)
    {
        var kind = KindOf(value);
        var map = "map" != kind || ((Dictionary<string, object?>)value!).Keys.Any(key =>
            !ByName.Keys.Any(n => n == name + "." + key || n.StartsWith(name + "." + key + ".", StringComparison.Ordinal)));
        var found = SdkSchema.Option.FirstOrDefault(kv =>
            (name == kv.Value.Earlier?.At || PathOf(name) == kv.Value.Earlier?.At) &&
            kind == kv.Value.Earlier?.From && map);
        if (null == found.Value)
        {
            return false;
        }
        var (id, entry) = (found.Key, found.Value);
        if ("option_moved" == entry.Earlier!.Code)
        {
            into(id, value);
        }
        else if ("null" == kind)
        {
            into(name + ".active", false);
        }
        else if (id != name)
        {
            foreach (var leaf in SdkSchema.Option.Where(kv => kv.Value.Active
                && kv.Key.StartsWith(name + ".", StringComparison.Ordinal)))
            {
                into(leaf.Key, value);
            }
        }
        else if (entry.Default is System.Collections.IList)
        {
            into(id, Convert.ToString(value, CultureInfo.InvariantCulture)!.Split(',')
                .Select(part => part.Trim()).Where(part => "" != part).Cast<object?>().ToList());
        }
        else
        {
            var text = Convert.ToString(value, CultureInfo.InvariantCulture)!.Trim();
            into(id, long.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out var whole) ? whole
                : double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var real) ? real
                : double.NaN);
        }
        return true;
    }

    // The options a corpus case writes, where this SDK sets them: each named by
    // its id or a path it was set at, in today's form; one this SDK does not
    // take, a retired one among them, is left out. A feature's options in the
    // array form of feature stay in its entry.
    public static Dictionary<string, object?> Translated(Dictionary<string, object?>? opts)
    {
        var out_ = new Dictionary<string, object?>();
        void Visit(Dictionary<string, object?> node, string prefix, Action<string, object?> into)
        {
            foreach (var (key, value) in node.Select(kv => (kv.Key, kv.Value)))
            {
                var name = "" == prefix ? key : prefix + "." + key;
                if (Former(name, value, into))
                {
                    continue;
                }
                if (value is Dictionary<string, object?> inner && 0 < inner.Count
                    && ByName.Keys.Any(n => n.StartsWith(name + ".", StringComparison.Ordinal)))
                {
                    Visit(inner, name, into);
                }
                else if (!(ByName.TryGetValue(name, out var held) && !held.Active))
                {
                    into(name, value);
                }
            }
        }
        string At(string name) => PathOf(ByKey.GetValueOrDefault(name) ?? name);
        var feature = opts?.GetValueOrDefault("feature") as List<object?>;
        var top = new Dictionary<string, object?>(opts ?? new Dictionary<string, object?>());
        if (null != feature)
        {
            top.Remove("feature");
        }
        Visit(top, "", (name, value) => Place(out_, At(name), value));
        if (null != feature)
        {
            var block = PathOf("feature") + ".";
            Place(out_, PathOf("feature"), feature.Select(item =>
            {
                if (item is not Dictionary<string, object?> named || named.GetValueOrDefault("name") is not string itemName)
                {
                    return item;
                }
                var entry = new Dictionary<string, object?> { ["name"] = itemName };
                var own = block + itemName + ".";
                var rest = new Dictionary<string, object?>(named);
                rest.Remove("name");
                Visit(rest, "feature." + itemName, (key, value) =>
                {
                    var path = At(key);
                    if (path.StartsWith(own, StringComparison.Ordinal)) Place(entry, path.Substring(own.Length), value);
                    else Place(out_, path, value);
                });
                return (object?)entry;
            }).ToList(), true);
        }
        return out_;
    }

    // A message naming an option by an earlier name, naming it as this SDK sets it.
    public static string RenamedText(string text)
    {
        return Quoted.Aggregate(text, (out_, name) => Regex.Replace(out_,
            "(?<![\\w.$])" + Regex.Escape(name) + "(?![\\w$])", ByName[name].Path.Replace("$", "$$")));
    }

    private static string Renamed(string path, List<(string From, string To)> moves)
    {
        (string From, string To)? move = null;
        foreach (var m in moves)
        {
            if ((path == m.From || path.StartsWith(m.From + ".", StringComparison.Ordinal))
                && (null == move || move.Value.From.Length < m.From.Length))
            {
                move = m;
            }
        }
        return null == move ? path : move.Value.To + path.Substring(move.Value.From.Length);
    }

    // Deepest first, each value leaves the maps it emptied and merges into a map
    // already at its new path.
    private static Dictionary<string, object?>? Moved(Dictionary<string, object?>? opts,
        List<(string From, string To)> moves)
    {
        return 0 == moves.Count || null == opts ? opts : Changed(opts, out_ =>
        {
            foreach (var (from, to) in moves)
            {
                if (Take(out_, from.Split('.'), out var val))
                {
                    Put(out_, to.Split('.'), val);
                }
            }
        });
    }

    private static readonly List<string> Retired = SdkSchema.Option.Values
        .Where(entry => null != entry.Retired).Select(entry => entry.Path).ToList();

    // Options less each retired one they only clear, which this SDK refuses in any form.
    [return: NotNullIfNotNull(nameof(opts))]
    private static Dictionary<string, object?>? Cleared(Dictionary<string, object?>? opts)
    {
        return 0 == Retired.Count || null == opts ? opts : Changed(opts, out_ =>
        {
            foreach (var path in Retired)
            {
                if (SdkOption.Walk(out_, path) is false or "")
                {
                    Take(out_, path.Split('.'), out _);
                }
            }
        });
    }

    // The options the model requires, each with the value a test that leaves it out gives.
    private static readonly List<KeyValuePair<string, OptionEntry>> Asked = SdkSchema.Option
        .Where(kv => null != kv.Value.Example).OrderBy(kv => kv.Value.Slot).ToList();

    // Options at their paths, with the example of each required one a live client
    // lacks: a feature's only where they, or the model, turn the feature on, and
    // for the scheme the set their own credential chooses.
    [return: NotNullIfNotNull(nameof(opts))]
    public static Dictionary<string, object?>? Filled(Dictionary<string, object?>? opts)
    {
        if (0 == Asked.Count)
        {
            return opts;
        }
        return Changed(opts ?? new Dictionary<string, object?>(), out_ =>
        {
            if (new[] { "test.active", "feature.test.active" }.Any(id => SdkOption.Walk(out_, PathOf(id)) is true))
            {
                return;
            }
            foreach (var (id, entry) in Asked.Select(kv => (kv.Key, kv.Value)))
            {
                if (Vacant(out_, entry.Path) && (null == entry.Feature || TurnedOn(out_, entry.Feature)))
                {
                    var name = "auth.scheme" == id ? StructUtils.GetProp(SetOf(out_), "name") as string : null;
                    Put(out_, entry.Path.Split('.'), Copy(string.IsNullOrEmpty(name) ? entry.Example : name));
                }
            }
        });
    }

    // Whether a value put at a path would replace none.
    private static bool Vacant(Dictionary<string, object?> opts, string path)
    {
        object? node = opts;
        foreach (var key in path.Split('.'))
        {
            if (node is not Dictionary<string, object?> map)
            {
                return false;
            }
            if (!map.TryGetValue(key, out node))
            {
                return true;
            }
        }
        return false;
    }

    // The options of a client that sets none, read once.
    private static readonly Lazy<Dictionary<string, object?>> Started =
        new(() => ProjectNameSDK.TestSDK(null, null).Options());

    internal static bool TurnedOn(Dictionary<string, object?> opts, string name)
    {
        var path = PathOf("feature." + name + ".active");
        return (SdkOption.Walk(opts, path) ?? SdkOption.Walk(Started.Value, path)) is true;
    }

    // A copy of options, changed while a feature list is the map it names.
    private static Dictionary<string, object?> Changed(Dictionary<string, object?> opts,
        Action<Dictionary<string, object?>> change)
    {
        var out_ = (Dictionary<string, object?>)Copy(opts)!;
        var list = out_.GetValueOrDefault("feature") as List<object?>;
        if (null != list)
        {
            var named = new Dictionary<string, object?>();
            foreach (var item in list)
            {
                if (FeatureName(item) is string name)
                {
                    var rest = (Dictionary<string, object?>)Copy(item)!;
                    rest.Remove("name");
                    named[name] = rest;
                }
            }
            out_["feature"] = named;
        }
        change(out_);
        if (null != list)
        {
            var fmap = out_.GetValueOrDefault("feature") as Dictionary<string, object?>
                ?? new Dictionary<string, object?>();
            var rebuilt = new List<object?>();
            var listed = new List<string>();
            foreach (var item in list)
            {
                if (FeatureName(item) is string name)
                {
                    listed.Add(name);
                    rebuilt.Add(FeatureEntry(name, fmap.GetValueOrDefault(name)));
                }
                else
                {
                    rebuilt.Add(item);
                }
            }
            foreach (var kv in fmap)
            {
                if (!listed.Contains(kv.Key))
                {
                    rebuilt.Add(FeatureEntry(kv.Key, kv.Value));
                }
            }
            out_["feature"] = rebuilt;
        }
        return out_;
    }

    private static string? FeatureName(object? item)
    {
        return (item as Dictionary<string, object?>)?.GetValueOrDefault("name") as string;
    }

    private static Dictionary<string, object?> FeatureEntry(string name, object? rest)
    {
        var out_ = new Dictionary<string, object?> { ["name"] = name };
        if (rest is Dictionary<string, object?> restMap)
        {
            foreach (var kv in restMap)
            {
                out_[kv.Key] = kv.Value;
            }
        }
        return out_;
    }

    private static object? Copy(object? val)
    {
        if (val is not Dictionary<string, object?> map)
        {
            return val;
        }
        var out_ = new Dictionary<string, object?>();
        foreach (var kv in map)
        {
            out_[kv.Key] = Copy(kv.Value);
        }
        return out_;
    }

    private static bool Take(Dictionary<string, object?> node, string[] keys, out object? val)
    {
        val = null;
        var chain = new List<Dictionary<string, object?>> { node };
        var at = node;
        for (var i = 0; i < keys.Length - 1; i++)
        {
            if (at.GetValueOrDefault(keys[i]) is not Dictionary<string, object?> next)
            {
                return false;
            }
            at = next;
            chain.Add(at);
        }
        if (!at.Remove(keys[^1], out val))
        {
            return false;
        }
        for (var i = chain.Count - 1; 0 < i && 0 == chain[i].Count; i--)
        {
            chain[i - 1].Remove(keys[i - 1]);
        }
        return true;
    }

    private static void Put(Dictionary<string, object?> node, string[] keys, object? val)
    {
        var at = node;
        for (var i = 0; i < keys.Length - 1; i++)
        {
            if (at.GetValueOrDefault(keys[i]) is not Dictionary<string, object?> next)
            {
                next = new Dictionary<string, object?>();
                at[keys[i]] = next;
            }
            at = next;
        }
        var last = keys[^1];
        if (at.GetValueOrDefault(last) is Dictionary<string, object?> held
            && val is Dictionary<string, object?> given)
        {
            var merged = new Dictionary<string, object?>(given);
            foreach (var kv in held)
            {
                merged[kv.Key] = kv.Value;
            }
            at[last] = merged;
        }
        else
        {
            at[last] = val;
        }
    }

    // A client with features of a test's own, given as extend. Where this SDK
    // retires that option, each active one joins the client after construction,
    // at the end of its features, as the constructor would have added it.
    public static ProjectNameSDK ExtendedClient(Dictionary<string, object?>? opts,
        Func<Dictionary<string, object?>?, ProjectNameSDK>? build = null)
    {
        build ??= (given) => new ProjectNameSDK(given);
        var placed = AtPath(opts);
        if (null == SdkOption.OPTION["extend"]?.Retired
            || placed?.GetValueOrDefault("extend") is not List<object?> extend)
        {
            return build(placed);
        }
        var rest = new Dictionary<string, object?>(placed);
        rest.Remove("extend");
        var client = build(rest);
        var root = client.GetRootCtx();
        var utility = client.GetUtility();
        foreach (var f in extend.OfType<BaseFeature>())
        {
            if (SdkOption.FeatureOption(root, f.GetName(), "active") is bool on ? on : f.GetActive())
            {
                utility.FeatureAdd(root, f);
                // A csharp feature does nothing until initialised, as the constructor does.
                utility.FeatureInit(root, f);
            }
        }
        return client;
    }

    private static List<object?> Schemes() =>
        (StructUtils.GetProp(SdkConfig.SharedConfig(), "schemes") as System.Collections.IList)?
            .Cast<object?>().ToList() ?? new List<object?>();

    // The sets of schemes a client chooses between.
    public static List<object?> Sets() =>
        (StructUtils.GetProp(SdkConfig.SharedConfig(), "sets") as System.Collections.IList)?
            .Cast<object?>().ToList() ?? new List<object?>();

    public static object? SchemeNamed(object? name) =>
        null == name ? null : Schemes().FirstOrDefault(s => name.Equals(StructUtils.GetProp(s, "name")));

    // The set a client of these options (at their paths) uses, and the scheme of
    // a set of one. A set is chosen by the values its schemes' slots hold too.
    public static object? SetOf(Dictionary<string, object?>? opts = null)
    {
        var scope = new Dictionary<string, object?>();
        var slots = Sets().SelectMany(set => SdkOption.SetSchemes(set))
            .SelectMany(s => (s.GetValueOrDefault("slot") as Dictionary<string, object?>
                ?? new Dictionary<string, object?>()).Values.OfType<string>());
        foreach (var id in new[] { "auth.active", "auth.scheme", "server.name", "base" }.Concat(slots).Distinct())
        {
            var val = SdkOption.Walk(opts, PathOf(id));
            if (null != val) Place(scope, PathOf(id), val);
        }
        var name = SdkOption.Walk(ProjectNameSDK.TestSDK(null, scope).Options(), PathOf("auth.scheme"));
        return null == name ? null : Sets().FirstOrDefault(s => name.Equals(StructUtils.GetProp(s, "name")));
    }

    public static object? SchemeOf(Dictionary<string, object?>? opts = null)
    {
        var schemes = SdkOption.SetSchemes(SetOf(opts));
        return 1 == schemes.Count ? SchemeNamed(schemes[0].GetValueOrDefault("name")) : null;
    }

    // Whether a client of these options would sign.
    public static bool Signs(Dictionary<string, object?>? opts)
    {
        return SdkOption.SetSchemes(SetOf(opts)).Any(s => "hmac".Equals(s.GetValueOrDefault("kind")));
    }

    // The kinds of scheme that place a credential, and those that send it as given.
    public static readonly string[] Placing = { "apikey", "bearer", "basic" };
    public static readonly string[] Raw = { "apikey", "bearer" };

    // Why a test of where the credential goes skips: no scheme places one alone where
    // the client signs or sends several, or each encodes the key a raw case sends as given.
    public const string Unkeyed = "a client of these options signs or sends several credentials, and this SDK declares" +
        " no scheme placing one alone where its primary does";
    public const string Unraw = "this SDK declares no scheme sending a key as given where its primary" +
        " places one";

    // A test of where the credential goes needs a scheme of one of kinds,
    // sent alone. Options whose client would use another set, or that hold a
    // credential only for a scheme of those kinds the client does not choose,
    // are pinned to the first declared scheme of those kinds placing it where
    // the primary does, each credential moved to the option of the same slot
    // there; null where there is none.
    public static Dictionary<string, object?>? Keyed(Dictionary<string, object?>? opts, string[]? kinds = null)
    {
        kinds ??= Placing;
        var given = (Dictionary<string, object?>)Copy(opts ?? new Dictionary<string, object?>())!;
        var set = SetOf(given);
        if (null == set)
        {
            return given;
        }
        var chosen = SchemeOf(given);
        bool Holds(string id) => null != SdkOption.Walk(given, SdkOption.Path(id));
        var own = null == chosen ? SetIds(set) : SlotIds(chosen);
        var held = own.Any(Holds) ? null : Sets().SelectMany(s => SdkOption.SetSchemes(s))
            .FirstOrDefault(s => kinds.Contains(s.GetValueOrDefault("kind") as string) && SlotIds(s).Any(Holds));
        if (kinds.Contains(StructUtils.GetProp(chosen, "kind") as string) && null == held)
        {
            return given;
        }
        var alone = Sets().Select(s => SdkOption.SetSchemes(s)).Where(s => 1 == s.Count)
            .Select(s => s[0].GetValueOrDefault("name")).ToList();
        var schemes = Schemes();
        static object Where(object? s) => StructUtils.GetPath(s, StructUtils.Jt("auth", "in")) ?? "header";
        var primary = Where(schemes.FirstOrDefault());
        var scheme = schemes.FirstOrDefault(s => alone.Contains(StructUtils.GetProp(s, "name"))
            && kinds.Contains(StructUtils.GetProp(s, "kind") as string) && primary.Equals(Where(s)));
        if (null == scheme)
        {
            return null;
        }
        var to = SlotIds(scheme);
        var values = (null == held ? own : SlotIds(held)).Select(id =>
            Take(given, SdkOption.Path(id).Split('.'), out var val) ? val : null).ToList();
        Place(given, PathOf("auth.scheme"), StructUtils.GetProp(scheme, "name"));
        for (var i = 0; i < values.Count; i++)
        {
            if (null != values[i] && i < to.Count)
            {
                Place(given, SdkOption.Path(to[i]), values[i]);
            }
        }
        return given;
    }

    // A client that would sign is refused while the signer is off, so where
    // this SDK carries the signer these options switch it on, as a caller
    // would.
    public static Dictionary<string, object?> Signed(Dictionary<string, object?>? opts)
    {
        var given = opts == null ? new Dictionary<string, object?>() : new Dictionary<string, object?>(opts);
        if (null == StructUtils.GetPath(SdkConfig.SharedConfig(), StructUtils.Jt("feature", "hmac")) || !Signs(given))
        {
            return given;
        }
        var feature = given.TryGetValue("feature", out var f) && f is Dictionary<string, object?> fm
            ? new Dictionary<string, object?>(fm) : new Dictionary<string, object?>();
        var hmac = feature.TryGetValue("hmac", out var h) && h is Dictionary<string, object?> hm
            ? new Dictionary<string, object?>(hm) : new Dictionary<string, object?>();
        hmac["active"] = true;
        feature["hmac"] = hmac;
        given["feature"] = feature;
        return given;
    }

    private sealed record Endpoint(string Entity, string Op, Dictionary<string, object?> Point);

    private static List<Dictionary<string, object?>> Maps(object? list) =>
        (list as List<object?> ?? new List<object?>()).OfType<Dictionary<string, object?>>().ToList();

    // Every endpoint of these operations, entity by entity.
    private static List<Endpoint> Endpoints(params string[] opnames)
    {
        var entities = SdkConfig.SharedConfig().GetValueOrDefault("entity") as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
        return entities.OrderBy(entity => entity.Key, StringComparer.Ordinal)
            .SelectMany(entity => opnames.SelectMany(op => Maps(SdkOption.Walk(entity.Value, "op." + op + ".points"))
                .Select(point => new Endpoint(entity.Key, op, point))))
            .ToList();
    }

    // What this SDK can be asked: its lists and loads, or its writes where it
    // declares neither.
    private static List<Endpoint> Askable()
    {
        var reads = Endpoints("list", "load");
        return 0 < reads.Count ? reads : Endpoints("remove", "update", "patch", "create");
    }

    public static bool HasCalls() => 0 < Askable().Count;

    // Why a test that calls an operation skips.
    public const string Uncalled = "this SDK declares no operation to call";

    // What a call has to give an endpoint: each argument it requires, by its
    // type, any other name that chooses the endpoint but one the client sends,
    // and its action.
    public static Dictionary<string, object?> NeededArgs(Dictionary<string, object?> point)
    {
        var routed = new[] { "query", "header", "cookie" }
            .SelectMany(kind => Maps(SdkOption.Walk(point, "args." + kind))).ToList();
        var needed = new Dictionary<string, object?>();
        var exist = SdkOption.Walk(point, "select.exist") as List<object?> ?? new List<object?>();
        foreach (var name in exist.OfType<string>())
        {
            if (!routed.Any(arg => name.Equals(arg.GetValueOrDefault("name"))))
            {
                needed[name] = "x01";
            }
        }
        foreach (var arg in Maps(SdkOption.Walk(point, "args.params")).Concat(routed))
        {
            if (arg.GetValueOrDefault("reqd") is true && arg.GetValueOrDefault("name") is string name)
            {
                needed[name] = Sample(arg.GetValueOrDefault("type"));
            }
        }
        var action = SdkOption.Walk(point, "select.$action");
        if (null != action)
        {
            needed["$action"] = action;
        }
        return needed;
    }

    private static object Sample(object? type)
    {
        switch (Regex.Replace(type as string ?? "", "[^A-Z]", ""))
        {
            case "INTEGER":
            case "NUMBER":
                return 1L;
            case "BOOLEAN":
                return true;
            default:
                return "x01";
        }
    }

    // The calls of a client that can reach the API, each to be run with what
    // its endpoint needs. An operation the config declares and no accessor
    // answers is an error.
    public static List<Action> Calls(ProjectNameSDK client)
    {
        var found = new Dictionary<string, MethodInfo>();
        foreach (var accessor in typeof(ProjectNameSDK).GetMethods(BindingFlags.Public | BindingFlags.Instance))
        {
            if (typeof(ProjectNameEntityBase).IsAssignableFrom(accessor.ReturnType)
                && 1 == accessor.GetParameters().Length)
            {
                found[Open(client, accessor).GetName()] = accessor;
            }
        }
        var calls = new List<Action>();
        foreach (var one in Askable())
        {
            if (!found.TryGetValue(one.Entity, out var accessor))
            {
                throw new InvalidOperationException(
                    "no accessor of this client answers " + one.Entity + "." + one.Op);
            }
            calls.Add(() => Run(Open(client, accessor), one.Op, NeededArgs(one.Point)));
        }
        return calls;
    }

    private static ProjectNameEntityBase Open(ProjectNameSDK client, MethodInfo accessor) =>
        (ProjectNameEntityBase)accessor.Invoke(client, new object?[] { null })!;

    private static object? Run(ProjectNameEntityBase ent, string op, Dictionary<string, object?> args) => op switch
    {
        "list" => ent.List(args),
        "load" => ent.Load(args),
        "remove" => ent.Remove(args),
        "update" => ent.Update(args),
        "patch" => ent.Patch(args),
        _ => ent.Create(args),
    };
}

// A test that calls an operation. xunit 2 skips a test only by the attribute
// it reads when it finds the test, so whether there is one is decided there.
public sealed class CallingFactAttribute : FactAttribute
{
    public CallingFactAttribute()
    {
        if (!TestRunner.HasCalls())
        {
            Skip = TestRunner.Uncalled;
        }
    }
}
