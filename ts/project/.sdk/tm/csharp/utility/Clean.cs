// ProjectName SDK utility: clean - the one choke point every egress passes
// through. Everything that leaves the pipeline is cleaned; inside it data
// stays raw, so a hook can still read the header it must add to. See
// docs/explanation/secret-redaction.md.

using System.Collections;
using System.Globalization;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;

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
    // The links of the call this is for, which no client's registry holds.
    internal CleanLinks Links = CleanLinks.None;
    internal readonly object Registering = new();
}

// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, and the ones
// that name no host, which are told by standing alone.
internal sealed class CleanLinks
{
    public static readonly CleanLinks None = new(new(), new());

    public readonly List<string> Urls;
    public readonly int[] Inner;
    public readonly HashSet<string> Alone;

    public CleanLinks(List<string> urls, HashSet<string> alone)
    {
        Urls = urls;
        Urls.Sort(string.CompareOrdinal);
        Inner = new int[Urls.Count];
        Alone = alone;
        for (var i = 0; i < Inner.Length; i++)
        {
            var at = i - 1;
            while (-1 < at && !Urls[i].StartsWith(Urls[at], StringComparison.Ordinal))
            {
                at = Inner[at];
            }
            Inner[i] = at;
        }
    }
}

public static partial class SdkUtility
{
    private const int CleanMaxDepth = 32;

    // How deep JSON inside JSON strings is read: each level that is written back
    // doubles the backslashes inside it.
    private const int CleanMaxNest = 8;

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

    // An escape that can hide what a JSON string says from a search of the text.
    private static readonly Regex CleanEscaped = new(@"\\[""/u\\]", RegexOptions.CultureInvariant);

    // An escape that the end of a text cuts short.
    private static readonly Regex CleanCut = new(@"\\(u[0-9a-fA-F]{0,3})?\z", RegexOptions.CultureInvariant);

    // Where a URL begins in a text, its scheme in any case: as it stands,
    // percent-encoded or in base64.
    private static readonly Regex CleanUrlStart = new(
        @"\G(?:https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl))",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // The search of a text for held links stays linear while no link holds more
    // URLs than this.
    private const int CleanMostUrls = 8;

    // The letters that escape a character in a JSON string, and what each says.
    private const string CleanEscapes = "\"\\/bfnrt";
    private const string CleanControls = "\"\\/\b\f\n\r\t";

    // What stands in a text from one place to another, and what to write there.
    private readonly record struct CleanSpan(int From, int To, string Clear);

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

    // The client's registry, and what this call alone masks beside it.
    private static CleanConfig CleanCallConfig(Context? ctx)
    {
        var cfg = CleanConfigOf(ctx);
        var own = CleanOwn(ctx);
        var links = CleanCallLinks(ctx, cfg.Min);
        if (0 == own.Count && links == CleanLinks.None)
        {
            return cfg;
        }
        return new CleanConfig
        {
            Active = cfg.Active,
            Keys = cfg.Keys,
            Values = CleanLongestFirst(Volatile.Read(ref cfg.Values).Concat(own)),
            Mask = cfg.Mask,
            Hint = cfg.Hint,
            Min = cfg.Min,
            Links = links,
        };
    }

    private static List<string> CleanOwn(Context? ctx)
    {
        return ctx?.Out?.GetValueOrDefault("clean") as List<string> ?? new List<string>();
    }

    // The links a call holds, for a copy of it: an attempt that outlives its
    // deadline must not walk records its caller may change.
    internal static CleanLinks CleanCallLinks(Context? ctx)
    {
        return CleanCallLinks(ctx, CleanConfigOf(ctx).Min);
    }

    // The model says where a link may stand: its name need not tell a capability.
    // None is registered, for a list holds many, and an entity keeps its own.
    private static CleanLinks CleanCallLinks(Context? ctx, int min)
    {
        if (ctx?.Links != null)
        {
            return ctx.Links;
        }
        if (ctx?.Entity == null || StructUtils.GetProp(StructUtils.GetProp(
            StructUtils.GetProp(ctx.Config, "entity"), ctx.Entity.GetName()), "links") is not IList paths)
        {
            return CleanLinks.None;
        }

        var met = new HashSet<string>();
        var held = new HashSet<string>();
        var alone = new HashSet<string>();
        void Add(object? val)
        {
            if (val is string link && min <= link.Length &&
                (link.Contains('/') || link.Contains('?')) && met.Add(link))
            {
                foreach (var form in CleanForms(link))
                {
                    var starts = CleanUrlStarts(form);
                    (starts.Contains(0) && starts.Count <= CleanMostUrls ? held : alone).Add(form);
                }
            }
        }

        var fields = new List<string[]>();
        foreach (var path in paths.OfType<string>())
        {
            if (path.StartsWith("header:", StringComparison.Ordinal))
            {
                Add(Response.HeaderValue(ctx.Response?.Headers, path.Substring(7)));
            }
            else
            {
                fields.Add(path.Split('.'));
            }
        }

        // The list grows as it is walked, and takes each map and list once.
        var nodes = new List<object>();
        var walked = new HashSet<object>(ReferenceEqualityComparer.Instance);
        void Walk(object? val)
        {
            if (val is IDictionary or IList and not byte[] && walked.Add(val))
            {
                nodes.Add(val);
            }
        }
        var result = ctx.Result;
        Walk(ctx.Entity.HeldData());
        Walk(ctx.Reqdata);
        Walk(result?.Body);
        foreach (var record in result?.Resdata as IList ?? new[] { result?.Resdata })
        {
            Walk(record is IEntity entity ? entity.HeldData() : record);
        }
        for (var i = 0; i < nodes.Count; i++)
        {
            if (nodes[i] is IDictionary map)
            {
                foreach (var path in fields)
                {
                    Add(path.Aggregate((object?)map, (at, name) => StructUtils.GetProp(at, name)));
                }
                foreach (var val in map.Values)
                {
                    Walk(val);
                }
            }
            else
            {
                foreach (var val in (IList)nodes[i])
                {
                    Walk(val);
                }
            }
        }

        // An answer already read has its text on the response before a result is made.
        var type = Response.HeaderValue(ctx.Response?.Headers, "content-type");
        var read = Response.IsBinary(ctx.Point, type) ? null : ctx.Response?.Body;
        // An event stream, or an answer that did not parse, has its fields there alone.
        if ((result?.Text ?? read) is string text &&
            (result?.Body == null || StructUtils.GetProp(result.Body, RawBody) != null))
        {
            CleanFieldTexts(text, fields.Select(path => path[^1]).ToHashSet()).ForEach(Add);
        }

        return 0 == held.Count && 0 == alone.Count ? CleanLinks.None : new CleanLinks(held.ToList(), alone);
    }

    // The longest URL held that a text goes on with from a place, or null. Each
    // one that it does begins the last of them sorted before the text as well.
    private static string? CleanLinkAt(CleanLinks links, string text, int from)
    {
        var rest = text.AsSpan(from);
        var at = -1;
        for (var end = links.Urls.Count; at + 1 < end;)
        {
            var mid = (at + 1 + end) >>> 1;
            if (links.Urls[mid].AsSpan().SequenceCompareTo(rest) <= 0)
            {
                at = mid;
            }
            else
            {
                end = mid;
            }
        }
        var same = at < 0 ? 0 : rest.CommonPrefixLength(links.Urls[at]);
        while (-1 < at && same < links.Urls[at].Length)
        {
            at = links.Inner[at];
        }
        return at < 0 ? null : links.Urls[at];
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
        try { Add(StructUtils.EscUrl(value)); } catch (Exception) { }
        Add(CleanBetween(CleanQuote(value)));
        return out_;
    }

    // Longest first, so a prefix of one value cannot break another; a sort in
    // place would not keep the order of values of one length.
    private static List<string> CleanLongestFirst(IEnumerable<string> values)
    {
        return values.OrderByDescending(value => value.Length).ToList();
    }

    internal static void CleanAddUtil(Context ctx, object? value)
    {
        CleanRegister(CleanConfigOf(ctx), value);
    }

    // For a value that is a secret of this call alone, which ends with it: a
    // client that kept each would hold and search more with every download. The
    // list is made anew, since an attempt under a timeout has a copy of `Out`.
    internal static void CleanAddCallUtil(Context ctx, object? value)
    {
        var cfg = CleanConfigOf(ctx);
        if (ctx?.Out == null)
        {
            CleanRegister(cfg, value);
            return;
        }
        ctx.Out["clean"] = CleanRegister(CleanOwn(ctx), cfg.Min, value);
    }

    private static void CleanRegister(CleanConfig cfg, object? value)
    {
        lock (cfg.Registering)
        {
            Volatile.Write(ref cfg.Values, CleanRegister(cfg.Values, cfg.Min, value));
        }
    }

    // The values with a secret's forms among them, or the same list where it
    // holds them all.
    private static List<string> CleanRegister(List<string> held, int min, object? value)
    {
        if (value is not string s || s.Length < min)
        {
            return held;
        }
        var added = CleanForms(s).Where(f => f.Length >= min && !held.Contains(f)).ToList();
        return 0 == added.Count ? held : CleanLongestFirst(held.Concat(added));
    }

    private static string CleanMaskValue(CleanConfig cfg, string value)
    {
        if (0 < cfg.Hint && value.Length > 2 * cfg.Hint)
        {
            return cfg.Mask + value.Substring(value.Length - cfg.Hint);
        }
        return cfg.Mask;
    }

    private static string CleanString(CleanConfig cfg, string text, int nest = 0)
    {
        if (cfg.Links.Alone.Contains(text))
        {
            return CleanMaskValue(cfg, text);
        }
        var spans = CleanFieldSpans(cfg, text, nest);
        if (0 < cfg.Links.Urls.Count)
        {
            spans.AddRange(CleanLinkSpans(cfg, text));
        }
        var out_ = CleanMaskSpans(cfg, text, spans);
        foreach (var value in Volatile.Read(ref cfg.Values))
        {
            if (out_.Contains(value))
            {
                out_ = out_.Replace(value, CleanMaskValue(cfg, value));
            }
        }
        return out_;
    }

    // The secrets of a text are masked at once: a mask could hide a name or a
    // link from the next search. A registered value that holds a field, as a key
    // file does, is masked whole.
    private static string CleanMaskSpans(CleanConfig cfg, string text, List<CleanSpan> spans)
    {
        if (0 == spans.Count)
        {
            return text;
        }

        foreach (var value in Volatile.Read(ref cfg.Values))
        {
            for (var from = text.IndexOf(value, StringComparison.Ordinal); -1 < from;
                from = text.IndexOf(value, from + value.Length, StringComparison.Ordinal))
            {
                spans.Add(new CleanSpan(from, from + value.Length, CleanMaskValue(cfg, value)));
            }
        }

        var out_ = new StringBuilder();
        var last = new CleanSpan(0, 0, "");
        foreach (var span in spans.OrderBy(span => span.From).ThenByDescending(span => span.To))
        {
            if (last.To <= span.From)
            {
                out_.Append(last.Clear).Append(text, last.To, span.From - last.To);
                last = span;
            }
            else if (last.To < span.To)
            {
                last = new CleanSpan(last.From, span.To, cfg.Mask);
            }
        }
        return out_.Append(last.Clear).Append(text, last.To, text.Length - last.To).ToString();
    }

    private static List<int> CleanUrlStarts(string text)
    {
        var starts = new List<int>();
        for (var at = 0; at < text.Length; at++)
        {
            var start = CleanMayStart(text, at) ? CleanUrlStart.Match(text, at) : Match.Empty;
            if (start.Success)
            {
                starts.Add(at);
                at += start.Length - 1;
            }
        }
        return starts;
    }

    private static List<CleanSpan> CleanLinkSpans(CleanConfig cfg, string text)
    {
        var spans = new List<CleanSpan>();
        foreach (var at in CleanUrlStarts(text))
        {
            var link = CleanLinkAt(cfg.Links, text, at);
            if (link != null)
            {
                spans.Add(new CleanSpan(at, at + link.Length, CleanMaskValue(cfg, link)));
            }
        }
        return spans;
    }

    // Whether the letters at a place can begin a URL: to try the pattern at every
    // place would take most of the time of a clean.
    private static bool CleanMayStart(string text, int at)
    {
        var next = at + 1 < text.Length ? text[at + 1] : ' ';
        return text[at] switch
        {
            'h' or 'H' => next is 't' or 'T',
            'a' or 'A' or 's' or 'S' => next is 'h' or 'H' or 'f' or 'F',
            _ => false,
        };
    }

    // JSON inside a text: what stands under a sensitive name, and each string
    // that holds JSON or a link in turn. A text need not begin where a string
    // does, so each quote may open one: every second quote belongs to the same
    // reading, which masks a value within another once.
    private static List<CleanSpan> CleanFieldSpans(CleanConfig cfg, string text, int nest)
    {
        var spans = new List<CleanSpan>();
        var named = new Dictionary<string, bool>();
        var masked = new[] { 0, 0 };
        var alone = cfg.Links.Alone;
        int next;
        var reading = 0;
        for (var at = text.IndexOf('"'); -1 < at; at = text.IndexOf('"', Math.Max(at + 1, next - 1)))
        {
            next = CleanStringEnd(text, at);
            var token = text.Substring(at, next - at);
            var from = CleanFieldValue(text, next);
            if (masked[reading] <= from)
            {
                if (!named.TryGetValue(token, out var secret))
                {
                    named[token] = secret = CleanSensitiveKey(cfg, CleanUnquote(token));
                }
                if (secret)
                {
                    var to = masked[reading] = CleanValueEnd(text, from);
                    var value = text.Substring(from, to - from);
                    if (value is not ("" or "null"))
                    {
                        spans.Add(new CleanSpan(from, to, CleanQuote(
                            CleanUnquote(value) is { } said ? CleanMaskValue(cfg, said) : cfg.Mask)));
                    }
                }
            }
            if (CleanEscaped.IsMatch(token) && CleanUnquoteCut(token) is { } held)
            {
                var clear = nest < CleanMaxNest ? CleanString(cfg, held, nest + 1) : cfg.Mask;
                if (held != clear)
                {
                    spans.Add(new CleanSpan(at, next, CleanQuote(clear)));
                }
            }
            if (0 < alone.Count && CleanBetween(token) is var link && alone.Contains(link))
            {
                spans.Add(new CleanSpan(at + 1, at + 1 + link.Length, CleanMaskValue(cfg, link)));
            }
            reading = 1 - reading;
        }
        return spans;
    }

    // Where the value of a JSON field begins, for a name that ends at `end`; -1
    // where no value follows it.
    private static int CleanFieldValue(string text, int end)
    {
        var colon = CleanPastSpace(text, end);
        return colon < text.Length && ':' == text[colon] ? CleanPastSpace(text, colon + 1) : -1;
    }

    // What a text states, as JSON does, for each field of these names, however
    // it spells them.
    private static List<string?> CleanFieldTexts(string text, HashSet<string> names)
    {
        var out_ = new List<string?>();
        int next;
        for (var at = text.IndexOf('"'); -1 < at; at = text.IndexOf('"', Math.Max(at + 1, next - 1)))
        {
            next = CleanStringEnd(text, at);
            var from = CleanFieldValue(text, next);
            if (-1 < from && from < text.Length && '"' == text[from] &&
                CleanUnquote(text.Substring(at, next - at)) is { } name && names.Contains(name))
            {
                out_.Add(CleanUnquoteCut(text.Substring(from, CleanStringEnd(text, from) - from)));
            }
        }
        return out_;
    }

    private static int CleanPastSpace(string text, int at)
    {
        while (at < text.Length && text[at] <= ' ')
        {
            at++;
        }
        return at;
    }

    // Past the JSON string that begins at `at`.
    private static int CleanStringEnd(string text, int at)
    {
        for (var i = at + 1; i < text.Length; i++)
        {
            if ('\\' == text[i])
            {
                i++;
            }
            else if ('"' == text[i])
            {
                return i + 1;
            }
        }
        return text.Length;
    }

    // Past the JSON value that begins at `at`, a list or a map whole.
    private static int CleanValueEnd(string text, int at)
    {
        var depth = 0;
        for (var i = at; i < text.Length; i++)
        {
            var c = text[i];
            if ('"' == c)
            {
                i = CleanStringEnd(text, i) - 1;
                if (0 == depth)
                {
                    return i + 1;
                }
            }
            else if (c is '{' or '[')
            {
                depth++;
            }
            else if (c is '}' or ']')
            {
                if (0 == depth)
                {
                    return i;
                }
                if (0 == --depth)
                {
                    return i + 1;
                }
            }
            else if (0 == depth && c is ',' or <= ' ')
            {
                return i;
            }
        }
        return text.Length;
    }

    // What a JSON string says; null where the text is no whole one.
    private static string? CleanUnquote(string token)
    {
        var end = token.Length - 1;
        if (end < 1 || '"' != token[0] || '"' != token[end])
        {
            return null;
        }
        if (!token.Contains('\\'))
        {
            return token.Substring(1, end - 1);
        }
        var out_ = new StringBuilder(end);
        for (var i = 1; i < end; i++)
        {
            var c = token[i];
            if (c is < ' ' or '"')
            {
                return null;
            }
            if ('\\' != c)
            {
                out_.Append(c);
                continue;
            }
            c = token[++i];
            var at = i < end ? CleanEscapes.IndexOf(c) : -1;
            if (-1 < at)
            {
                out_.Append(CleanControls[at]);
                continue;
            }
            var code = 'u' == c ? CleanEscapedCode(token, i + 1) : -1;
            if (code < 0)
            {
                return null;
            }
            out_.Append((char)code);
            i += 4;
        }
        return out_.ToString();
    }

    // The code that the hex digits at `at` stand for; -1 where the string ends,
    // or another character stands, before the fourth.
    private static int CleanEscapedCode(string token, int at)
    {
        var code = 0;
        for (var i = at; i < at + 4; i++)
        {
            if (!char.IsAsciiHexDigit(token[i]))
            {
                return -1;
            }
            code = 16 * code + Convert.ToInt32(token[i].ToString(), 16);
        }
        return code;
    }

    // As JSON.stringify writes a string: a JsonSerializer escapes more, and in
    // upper case.
    private static string CleanQuote(string text)
    {
        var out_ = new StringBuilder(text.Length + 2).Append('"');
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            var at = '/' == c ? -1 : CleanControls.IndexOf(c);
            if (-1 < at)
            {
                out_.Append('\\').Append(CleanEscapes[at]);
            }
            else if (char.IsSurrogatePair(text, i))
            {
                out_.Append(c).Append(text[++i]);
            }
            else if (c < ' ' || char.IsSurrogate(c))
            {
                out_.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
            }
            else
            {
                out_.Append(c);
            }
        }
        return out_.Append('"').ToString();
    }

    // What stands between a string's quotes, the last of which a cut text lacks.
    private static string CleanBetween(string token)
    {
        return token[1..(1 < token.Length && token.EndsWith('"') ? ^1 : ^0)];
    }

    // As CleanUnquote, for a string that may run past the end of its text.
    private static string? CleanUnquoteCut(string token)
    {
        return CleanUnquote(token) ?? CleanUnquote(token + '"') ??
            CleanUnquote(CleanCut.Replace(token, "") + '"');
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
        if (response != null && (UntakenLink(ctx!) || Response.IsBinary(ctx!.Point, type)))
        {
            bodies.Add(new CleanBinaryBody
            {
                Live = Known(response.Body, ctx!.Result?.Text), Type = "" == type ? null : type,
            });
        }

        return bodies.Where(bin => 0 < bin.Live.Count).ToList();
    }

    // What a link states for itself is secret, so its answer's text is not shown
    // until it is taken.
    private static bool UntakenLink(Context ctx)
    {
        return ctx.Transfer?.GetValueOrDefault("answered") is Delegate && ctx.Result?.Body == null;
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

    // A masked plain-data copy: functions dropped, cycles cut, and nothing
    // shared with the live value, whose spec must stay raw. A typed pipeline
    // product (Spec, Result, a feature record) reads through its public
    // fields, the way a structured logger would; the context reads through
    // its own record so its client, options and config never enter.
    private static object? CleanSnapshot(CleanConfig cfg, List<CleanBinaryBody> bin, object? val,
        object? key, int depth, List<object> seen)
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

        if (CleanMaxDepth <= depth || seen.Any(o => ReferenceEquals(o, val)))
        {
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

        seen.Add(val);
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
            seen.RemoveAt(seen.Count - 1);
        }
    }

    // The SDK's own error is cleaned in place, since it is about to be thrown.
    internal static object? CleanUtil(Context ctx, object? val)
    {
        if (!CleanConfigOf(ctx).Active)
        {
            return val;
        }
        var cfg = CleanCallConfig(ctx);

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
                err.ResultVal = CleanSnapshot(cfg, bin, err.ResultVal, "result", 1, new List<object>());
            }
            if (err.SpecVal != null && err.SpecVal is not string)
            {
                err.SpecVal = CleanSnapshot(cfg, bin, err.SpecVal, "spec", 1, new List<object>());
            }
            return err;
        }

        // Exception's message is read-only, so a foreign exception leaves as a
        // cleaned copy of the SDK's own error, without the raw one as its cause.
        if (val is Exception ex)
        {
            return new ProjectNameError("", CleanString(cfg, ex.Message), null);
        }

        var out_ = CleanSnapshot(cfg, bin, val, null, 0, new List<object>());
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

    // Whether a named value is a secret: by its name, or by what it holds.
    // Answered with clean off too: a redirect asks, not a diagnostic.
    internal static bool CleanSecretUtil(Context? ctx, object? key, object? value)
    {
        var cfg = CleanCallConfig(ctx);
        return CleanSensitiveKey(cfg, key) || (value is string text && text != CleanString(cfg, text));
    }
}
