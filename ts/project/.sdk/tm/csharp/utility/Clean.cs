// ProjectName SDK utility: clean - the one choke point every egress passes
// through. Everything that leaves the pipeline is cleaned; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.

using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Text;
using System.Text.Json;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

// The clean registry, MUTABLE after MakeOptions since features register
// values later. Fields rather than properties: System.Text.Json serialises
// properties, so a JSON of a context never shows the registry it holds.
public sealed class CleanConfig
{
    public bool Active = true;
    public List<string> Keys = new();
    // Requests on other threads clean while one registers, so a registration
    // publishes a new list and never changes a published one.
    public List<string> Values = new();
    public string Mask = "[redacted]";
    public int Hint;
    public int Min = 4;
    internal readonly object Registering = new();
}

public static partial class SdkUtility
{
    private const int CleanMaxDepth = 32;
    private const string CleanCircular = "[circular]";

    // The key of what stands in for a body of bytes; its value is the kind.
    private const string CleanBinary = "binary$";

    // A dropped slot (a delegate): omitted from a map, null in a list.
    private static readonly object CleanDrop = new();

    // A live body of this call that is bytes, and its type. A response read
    // as text does not say how many bytes it was, so it is not sized.
    private sealed class CleanBinaryBody
    {
        public List<object> Live = new();
        public string? Type;
        public bool Sized;
    }

    private static readonly JsonSerializerOptions CleanJsonOpts = new()
    {
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    private static string CleanNormKey(string key)
    {
        return key.ToLowerInvariant().Replace("-", "").Replace("_", "");
    }

    // The names a list of keys gives, each as a key is compared.
    private static List<string> CleanKeys(object? keys)
    {
        return CleanValues(keys).Select(CleanNormKey).Where(k => k != "").ToList();
    }

    internal static List<string> CleanValues(object? values)
    {
        return values is IList list ? list.OfType<string>().ToList() : new List<string>();
    }

    private static int CleanCount(object? val, int dflt)
    {
        if (val is not (int or long or double or float or short or byte or decimal))
        {
            return dflt;
        }
        var n = Convert.ToDouble(val);
        return n == Math.Floor(n) && 0 <= n && n <= int.MaxValue ? (int)n : dflt;
    }

    // Each clean setting's default: the table's where the spec holds a type, else the spec's.
    internal static Dictionary<string, object?> CleanDefaults()
    {
        var out_ = new Dictionary<string, object?>();
        foreach (var key in new[] { "active", "keys", "values", "mask", "hint", "min" })
        {
            var entry = SdkOption.OPTION["clean." + key];
            out_[key] = entry?.Default ?? SdkOption.Walk(SdkSchema.Optspec, entry?.Path ?? "clean." + key);
        }
        return out_;
    }

    internal static CleanConfig MakeCleanConfig(object? cleanopts)
    {
        var opts = cleanopts as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        return new CleanConfig
        {
            Active = !(opts.TryGetValue("active", out var a) && a is bool ab && !ab),
            Keys = CleanKeys(opts.TryGetValue("keys", out var k) ? k : null),
            Values = new List<string>(),
            Mask = opts.TryGetValue("mask", out var m) && m is string ms ? ms : "[redacted]",
            Hint = CleanCount(opts.TryGetValue("hint", out var h) ? h : null, 0),
            Min = Math.Max(1, CleanCount(opts.TryGetValue("min", out var mn) ? mn : null, 4)),
        };
    }

    // A context without a registry (MakeError accepts a bare one) still masks
    // by the defaults.
    internal static CleanConfig CleanConfigOf(Context? ctx)
    {
        if (ctx?.CleanCfg is CleanConfig cfg)
        {
            return cfg;
        }
        return MakeCleanConfig(CleanDefaults());
    }

    // The encoded forms a value travels in.
    private static List<string> CleanForms(string value)
    {
        var out_ = new List<string> { value };
        void Add(string s)
        {
            if (s != "" && !out_.Contains(s))
            {
                out_.Add(s);
            }
        }
        try { Add(Convert.ToBase64String(Encoding.UTF8.GetBytes(value))); } catch (Exception) { }
        try { Add(Uri.EscapeDataString(value)); } catch (Exception) { }
        try
        {
            var quoted = JsonSerializer.Serialize(value, CleanJsonOpts);
            Add(quoted.Substring(1, quoted.Length - 2));
        }
        catch (Exception) { }
        return out_;
    }

    internal static void CleanAddUtil(Context ctx, object? value)
    {
        CleanRegister(CleanConfigOf(ctx), value);
    }

    private static void CleanRegister(CleanConfig cfg, object? value)
    {
        if (value is not string s || s.Length < cfg.Min)
        {
            return;
        }
        lock (cfg.Registering)
        {
            var added = CleanForms(s).Where(f => f.Length >= cfg.Min && !cfg.Values.Contains(f)).ToList();
            if (0 == added.Count)
            {
                return;
            }
            var values = new List<string>(cfg.Values);
            values.AddRange(added);
            values.Sort((a, b) => b.Length.CompareTo(a.Length));
            Volatile.Write(ref cfg.Values, values);
        }
    }

    private static string CleanMaskValue(CleanConfig cfg, string value)
    {
        if (0 < cfg.Hint && value.Length > 2 * cfg.Hint)
        {
            return cfg.Mask + value.Substring(value.Length - cfg.Hint);
        }
        return cfg.Mask;
    }

    private static string CleanString(CleanConfig cfg, string text)
    {
        var out_ = text;
        foreach (var value in Volatile.Read(ref cfg.Values))
        {
            if (out_.Contains(value))
            {
                out_ = out_.Replace(value, CleanMaskValue(cfg, value));
            }
        }
        return out_;
    }

    private static bool CleanSensitiveKey(CleanConfig cfg, object? key)
    {
        if (key is not string ks)
        {
            return false;
        }
        var nk = CleanNormKey(ks);
        foreach (var k in cfg.Keys)
        {
            if (nk.Contains(k))
            {
                return true;
            }
        }
        return false;
    }

    private static string CleanCamel(string name)
    {
        return name == "" ? name : char.ToLowerInvariant(name[0]) + name.Substring(1);
    }

    private static bool CleanIsNumber(object val)
    {
        return val is int or long or double or float or short or byte or decimal or
            sbyte or ushort or uint or ulong;
    }

    // A registered value used as a map key is masked like any other string;
    // keys that mask alike take a counter, so none is lost.
    private static string CleanName(CleanConfig cfg, Dictionary<string, object?> out_, string key)
    {
        var name = CleanString(cfg, key);
        if (name == key || !out_.ContainsKey(name))
        {
            return name;
        }
        var i = 1;
        while (out_.ContainsKey(name + "#" + i))
        {
            i++;
        }
        return name + "#" + i;
    }

    // The request body of a point the model marks binary, and a response body
    // that is bytes. A string shorter than the registry accepts is not told
    // from ordinary text.
    private static List<CleanBinaryBody> CleanBinaryBodiesOf(Context? ctx, CleanConfig cfg)
    {
        List<object> Known(params object?[] held) => held.OfType<object>()
            .Where(v => v is not string text || cfg.Min <= text.Length).ToList();
        var bodies = new List<CleanBinaryBody>();

        var body = StructUtils.GetProp(ctx?.Point, "body");
        if ("raw".Equals(StructUtils.GetProp(body, "kind")) &&
            StructUtils.GetProp(body, "binary") is true)
        {
            var raw = ctx!.Sources?.GetValueOrDefault(RawBody) ?? ctx.Reqdata?.GetValueOrDefault(RawBody);
            bodies.Add(new CleanBinaryBody
            {
                // The same value twice, unless it was a Stream: the spec holds what was read.
                Live = Known(ctx.Spec?.Body, raw, (raw as BinarySource)?.Data),
                Type = StructUtils.GetProp(body, "media") as string,
                Sized = true,
            });
        }

        // An encoded multipart body, and a form body that carries a file.
        var kind = StructUtils.GetProp(body, "kind");
        var files = StructUtils.GetProp(body, "fields") is List<object?> fields &&
            fields.Exists(f => StructUtils.GetProp(f, "binary") is true);
        if ("multipart".Equals(kind) || ("form".Equals(kind) && files))
        {
            var sent = Response.HeaderValue(ctx!.Spec?.Headers, "content-type");
            bodies.Add(new CleanBinaryBody
            {
                Live = Known(ctx.Spec?.Body),
                Type = "" == sent ? null : sent,
                Sized = true,
            });
        }

        var response = ctx?.Response;
        var type = Response.HeaderValue(response?.Headers, "content-type");
        if (response != null && Response.IsBinary(ctx!.Point, type))
        {
            bodies.Add(new CleanBinaryBody
            {
                Live = Known(response.Body, ctx!.Result?.Text), Type = "" == type ? null : type,
            });
        }

        return bodies.Where(bin => 0 < bin.Live.Count).ToList();
    }

    // The live body a value is: the same object, or an equal string or value type.
    private static CleanBinaryBody? CleanLiveBody(List<CleanBinaryBody> bins, object val)
    {
        return bins.Find(bin => bin.Live.Exists(live =>
            ReferenceEquals(live, val) || (val is string or ValueType) && val.Equals(live)));
    }

    // Bytes are described, never copied (ADR-006): the kind, and the size and
    // media type where they are known. A string is bytes only as a live body,
    // and is sized as UTF-8. A Stream is not asked for its length, which it
    // may refuse to give.
    private static Dictionary<string, object?>? CleanDescribeBinary(
        object val, List<CleanBinaryBody> bins)
    {
        var text = val as string;
        long size = -1;

        if (val is byte[] bytes)
        {
            size = bytes.LongLength;
        }
        else if (val is ReadOnlyMemory<byte> shared)
        {
            size = shared.Length;
        }
        else if (val is Memory<byte> owned)
        {
            size = owned.Length;
        }
        else if (text == null && val is not Stream)
        {
            return null;
        }

        var bin = CleanLiveBody(bins, val);
        if (text != null)
        {
            if (bin == null)
            {
                return null;
            }
            if (bin.Sized)
            {
                size = Encoding.UTF8.GetByteCount(text);
            }
        }

        var desc = new Dictionary<string, object?> { [CleanBinary] = val is Stream ? "stream" : "bytes" };
        if (0 <= size)
        {
            desc["size"] = size;
        }
        if (bin?.Type != null)
        {
            desc["type"] = bin.Type;
        }
        return desc;
    }

    // What a copy does not enter: the values it is within, and each it cut
    // short, as the ways through many that all hold one another are countless.
    private sealed class CleanSeen
    {
        internal readonly HashSet<object> Held = new(ReferenceEqualityComparer.Instance);
        internal int Cuts;
    }

    // A masked plain-data copy: functions dropped, cycles cut, and nothing
    // shared with the live value, whose spec must stay raw. A typed pipeline
    // product (Spec, Result, a feature record) reads through its public
    // fields, the way a structured logger would; the context reads through
    // its own record so its client, options and config never enter.
    private static object? CleanSnapshot(CleanConfig cfg, List<CleanBinaryBody> bin, object? val,
        object? key, int depth, CleanSeen seen)
    {
        if (val == null || ReferenceEquals(val, StructUtils.NONE))
        {
            return val;
        }

        if (val is string s)
        {
            if (CleanSensitiveKey(cfg, key))
            {
                return CleanMaskValue(cfg, s);
            }
            return (object?)CleanDescribeBinary(s, bin) ?? CleanString(cfg, s);
        }

        if (val is Delegate)
        {
            return CleanDrop;
        }

        if (val is bool || val is int || val is long || val is double || val is float ||
            val is short || val is byte || val is decimal || val is char || val.GetType().IsEnum)
        {
            return CleanSensitiveKey(cfg, key) ? cfg.Mask : val;
        }

        if (CleanMaxDepth <= depth || val is Circle)
        {
            return CleanCircular;
        }

        if (seen.Held.Contains(val))
        {
            seen.Cuts++;
            return CleanCircular;
        }

        if (CleanSensitiveKey(cfg, key))
        {
            return cfg.Mask;
        }

        if (val is BinarySourceBase source)
        {
            return source.Describe();
        }

        if (val is BodyPlan plan)
        {
            return plan.Describe();
        }

        var desc = CleanDescribeBinary(val, bin);
        if (desc != null)
        {
            return desc;
        }

        var cuts = seen.Cuts;
        seen.Held.Add(val);
        try
        {
            if (val is IDictionary dict)
            {
                var out_ = new Dictionary<string, object?>();
                foreach (DictionaryEntry kv in dict)
                {
                    var k = Convert.ToString(kv.Key, CultureInfo.InvariantCulture) ?? "";
                    var v = CleanSnapshot(cfg, bin, kv.Value, k, depth + 1, seen);
                    if (!ReferenceEquals(v, CleanDrop))
                    {
                        out_[CleanName(cfg, out_, k)] = v;
                    }
                }
                return out_;
            }

            if (val is IList list)
            {
                var out_ = new List<object?>();
                foreach (var item in list)
                {
                    var v = CleanSnapshot(cfg, bin, item, null, depth + 1, seen);
                    out_.Add(ReferenceEquals(v, CleanDrop) ? null : v);
                }
                return out_;
            }

            if (val is Exception err)
            {
                var out_ = new Dictionary<string, object?>
                {
                    ["message"] = CleanString(cfg, err.Message),
                    ["stack"] = CleanString(cfg, err.StackTrace ?? ""),
                };
                if (err is ProjectNameError se)
                {
                    out_["sdk"] = se.Sdk;
                    out_["code"] = CleanString(cfg, se.Code);
                    out_["status"] = se.Status;
                    out_["result"] = CleanSnapshot(cfg, bin, se.ResultVal, "result", depth + 1, seen);
                    out_["spec"] = CleanSnapshot(cfg, bin, se.SpecVal, "spec", depth + 1, seen);
                }
                return out_;
            }

            if (val is Context ctx)
            {
                return CleanSnapshot(cfg, bin, ctx.RawRecord(), key, depth, seen);
            }

            if (val is IEntity ent)
            {
                return ent.GetName();
            }

            var fields = val.GetType().GetFields(BindingFlags.Public | BindingFlags.Instance);
            if (0 == fields.Length)
            {
                return CleanString(cfg, HasCompilerText(val.GetType()) ? val.GetType().ToString()
                    : Convert.ToString(val, CultureInfo.InvariantCulture) ?? "");
            }
            var rec = new Dictionary<string, object?>();
            foreach (var f in fields)
            {
                var k = CleanCamel(f.Name);
                var v = CleanSnapshot(cfg, bin, f.GetValue(val), k, depth + 1, seen);
                if (!ReferenceEquals(v, CleanDrop))
                {
                    rec[k] = v;
                }
            }
            return rec;
        }
        finally
        {
            if (cuts == seen.Cuts)
            {
                seen.Held.Remove(val);
            }
        }
    }

    // The SDK's own error is cleaned in place, since it is about to be thrown.
    internal static object? CleanUtil(Context ctx, object? val)
    {
        var cfg = CleanConfigOf(ctx);

        if (!cfg.Active)
        {
            return val;
        }

        if (val is string s)
        {
            return CleanString(cfg, s);
        }

        var bin = CleanBinaryBodiesOf(ctx, cfg);

        if (val is ProjectNameError err)
        {
            err.SetMessage(CleanString(cfg, err.Message));
            err.Code = CleanString(cfg, err.Code);
            if (err.ResultVal != null && err.ResultVal is not string)
            {
                err.ResultVal = CleanSnapshot(cfg, bin, err.ResultVal, "result", 1, new CleanSeen());
            }
            if (err.SpecVal != null && err.SpecVal is not string)
            {
                err.SpecVal = CleanSnapshot(cfg, bin, err.SpecVal, "spec", 1, new CleanSeen());
            }
            return err;
        }

        // Exception's message is read-only, so a foreign exception leaves as a
        // cleaned copy of the SDK's own error, without the raw one as its cause.
        if (val is Exception ex)
        {
            return new ProjectNameError("", CleanString(cfg, ex.Message), null);
        }

        var out_ = CleanSnapshot(cfg, bin, val, null, 0, new CleanSeen());
        return ReferenceEquals(out_, CleanDrop) ? null : out_;
    }

    internal static bool CleanKeyUtil(Context ctx, object? key)
    {
        return CleanSensitiveKey(CleanConfigOf(ctx), key);
    }

    // Every scalar under a sensitive name, at any depth and of any shape: a
    // credential mistyped as a map or a number is still a credential, and the
    // validation error that rejects it quotes it.
    // Under a credential's own record, every scalar it holds is one, whatever its key.
    internal static void CleanAddSensitive(Context ctx, object? val, bool under = false)
    {
        CleanAddSensitiveIn(CleanConfigOf(ctx), val, under, 0, new List<object>());
    }

    private static void CleanAddSensitiveIn(CleanConfig cfg, object? val, bool under,
        int depth, List<object> seen)
    {
        if (val == null || CleanMaxDepth <= depth)
        {
            return;
        }
        if (val is string s)
        {
            if (under) CleanRegister(cfg, s);
            return;
        }
        if (CleanIsNumber(val))
        {
            if (under)
            {
                CleanRegister(cfg, Convert.ToString(val, CultureInfo.InvariantCulture));
                CleanRegister(cfg, StructUtils.Stringify(val));
                CleanRegister(cfg, WireText(val));
            }
            return;
        }
        if (seen.Any(o => ReferenceEquals(o, val)))
        {
            return;
        }
        if (val is IDictionary dict)
        {
            seen.Add(val);
            foreach (DictionaryEntry kv in dict)
            {
                CleanAddSensitiveIn(cfg, kv.Value,
                    under || CleanSensitiveKey(cfg, Convert.ToString(kv.Key, CultureInfo.InvariantCulture)), depth + 1, seen);
            }
        }
        else if (val is IList list)
        {
            seen.Add(val);
            foreach (var item in list)
            {
                CleanAddSensitiveIn(cfg, item, under, depth + 1, seen);
            }
        }
    }

    // Whether a named value is a secret: by its name, or by a registered value
    // it holds. Answered with clean off too: a redirect asks, not a diagnostic.
    internal static bool CleanSecretUtil(Context? ctx, object? key, object? value)
    {
        var cfg = CleanConfigOf(ctx);
        return CleanSensitiveKey(cfg, key) ||
            (value is string text && Volatile.Read(ref cfg.Values).Any(held => text.Contains(held)));
    }
}
