// In-memory mock transport for testing without a live server. Serves the
// per-entity fixture data supplied via the test feature options (`entity`)
// and answers CRUD requests the way a REST server would. An optional `net`
// block layers deterministic network-behaviour simulation (latency,
// first-N failures, connection errors, offline) over the mock.

using ProjectNameSdk.Util;
using System.Text;

using Voxgig.Struct;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class TestFeature : BaseFeature, IBinaryMock
{
    // Where the links that the mock hands out point, and how long one lasts.
    private const string LinkOrigin = "https://files.test.invalid";
    private const long LinkLasts = 3600000;

    private const string Octets = "application/octet-stream";

    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    // Requests at once share the records and the call count, under _lock.
    private readonly object _lock = new();
    private int _netcalls;

    // A slot's bytes, kept beside the records and never inside one.
    private sealed class StoredSlot
    {
        public byte[] Data = Array.Empty<byte>();
        public string Type = Octets;
        public bool Untyped;
        public string? Etag;
        public string? Digest;
    }

    // A file at a URL that a caller gave is none of an entity's.
    private readonly Dictionary<(string Entity, string Id, string Slot), StoredSlot> _bytes = new();

    // An upload session's bytes as they come in, until the slot has the file.
    private sealed class HeldUpload
    {
        public MemoryStream Data = new();
        public long Size;
        public bool Complete;
    }

    // By URL. Null where the session was ended.
    private readonly Dictionary<string, HeldUpload?> _uploads = new();
    private readonly Dictionary<string, List<Dictionary<string, object?>?>?> _parts = new();
    private readonly string _secret = MintId();
    private Dictionary<string, object?> _records = new();

    private IBinaryMock Mock => this;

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

        // The mock writes its own copy of the records: every request reads the
        // client's options, so they stay as the client was built.
        var entity = _records = Helpers.ToMapAny(StructUtils.Clone(StructUtils.GetProp(options, "entity")))
            ?? new Dictionary<string, object?>();

        _client!.Mode = "test";

        lock (_bytes)
        {
            _bytes.Clear();
        }
        _uploads.Clear();
        _parts.Clear();
        SeedSlots(StructUtils.GetProp(options, "binary"));

        // Ensure entity ids are correct.
        StructUtils.Walk(entity, (key, val, parent, path) =>
        {
            if (path.Count == 2 && val is Dictionary<string, object?> m && key != null)
            {
                m["id"] = StructUtils.StrKey(key);
                var declared = DeclaredIdField(ctx.Config, StructUtils.StrKey(path[0]));
                foreach (var idField in OwnIdFields(ctx.Config, StructUtils.StrKey(path[0])))
                {
                    // A seed that says what its route's parameter holds keeps it.
                    if (idField == declared || StructUtils.GetProp(m, idField) == null)
                    {
                        m[idField] = StructUtils.StrKey(key);
                    }
                }
            }
            return val;
        });

        FetcherFunc shared = (ctx2, fullurl, fetchdef) =>
        {
            Dictionary<string, object?>? answered;
            lock (_lock)
            {
                answered = Serve(ctx2, fullurl, fetchdef, null);
            }
            if (answered != null)
            {
                return answered;
            }
            // A body is read only for a record that is there, and outside the
            // lock, as its source can make a request of its own; the answer
            // then looks the record up again.
            var body = BodyBytes(fetchdef.GetValueOrDefault("body"));
            lock (_lock)
            {
                return Serve(ctx2, fullurl, fetchdef, body);
            }
        };

        // Optional network behaviour simulation over the mock transport.
        // Enable per test via `TestSDK(new(){["net"]=...}, null)`. When `net`
        // is absent the mock behaves exactly as before (no wrapping), so
        // existing generated tests are unaffected.
        var net = Helpers.ToMapAny(StructUtils.GetProp(options, "net"));
        ctx.Utility!.Fetcher = net == null ? shared : MakeNetsim(net, shared);
    }

    // Answers null where it needs the request's body and was not given it.
    private Dictionary<string, object?>? Serve(Context ctx, string url, Dictionary<string, object?> fetchdef, byte[]? body)
    {
        if (url.StartsWith(LinkOrigin, StringComparison.Ordinal) ||
            SdkUtility.TransferOf(ctx, fetchdef)?.GetValueOrDefault("leg") is true)
        {
            return LinkAnswer(ctx, url, fetchdef, body);
        }

        var op = ctx.Op!;
        var entmap = Mock.Records(op.Entity);
        if (Far(ctx)?.Answer(this, ctx, fetchdef, body) is { } told)
        {
            return told.Answer;
        }

        var slotkind = SlotKind(ctx.Config, op.Entity, ctx.Point, op.Name);
        if ("read" == slotkind || "write" == slotkind)
        {
            return SlotAnswer(ctx, op, entmap, fetchdef, slotkind, body);
        }

        if (op.Name == "load")
        {
            var found = Matching(ctx, op, entmap, ctx.Reqmatch);
            var ent = StructUtils.GetElem(found, 0);
            if (ent == null)
            {
                return Failed(ctx, 404, "Not found");
            }
            StructUtils.DelProp(ent, "$KEY");
            var outval = StructUtils.Clone(ent);
            return Answer(ctx, outval);
        }
        else if (op.Name == "list")
        {
            var found = Matching(ctx, op, entmap, ctx.Reqmatch);
            if (found == null)
            {
                return Failed(ctx, 404, "Not found");
            }
            foreach (var item in found)
            {
                StructUtils.DelProp(item, "$KEY");
            }
            var outval = StructUtils.Clone(found);
            return Answer(ctx, outval);
        }
        else if (op.Name == "update" || op.Name == "patch")
        {
            var found = Matching(ctx, op, entmap, Record(ctx));
            var ent = StructUtils.GetElem(found, 0);
            if (ent == null)
            {
                // update miss: 404, never another record
                return Failed(ctx, 404, "Not found");
            }
            if ("parts" == slotkind && body == null)
            {
                return null;
            }
            if (ent is Dictionary<string, object?> && ctx.Reqdata != null)
            {
                TakeOver(ent, Record(ctx));
            }
            StructUtils.DelProp(ent, "$KEY");
            var outval = StructUtils.Clone(ent);
            return "parts" == slotkind
                ? PartsAnswer(ctx, op.Entity, StructUtils.GetProp(ent, "id"), fetchdef,
                    () => Answer(ctx, outval), body!)
                : Answer(ctx, outval);
        }
        else if (op.Name == "remove")
        {
            var found = Matching(ctx, op, entmap, ctx.Reqmatch);
            var ent = StructUtils.GetElem(found, 0);
            // Remove only the first matched entity. If nothing matches,
            // succeed as a no-op rather than erroring. An action has an
            // endpoint of its own, which leaves the record.
            if (ent is Dictionary<string, object?> entm2 && ActionOf(ctx.Point) == null)
            {
                var id = StructUtils.GetProp(entm2, "id");
                StructUtils.DelProp(entmap, id);
            }
            return Mock.Respond(ctx, 200, null, null);
        }
        else if (op.Name == "create")
        {
            if ("parts" == slotkind && body == null)
            {
                return null;
            }
            _ = BuildArgs(ctx, op, ctx.Reqdata);
            var id = SdkUtility.SentForm(SdkUtility.ParamValue(ctx, ctx.Point, "id"));
            id ??= MintId();

            var ent = StructUtils.Clone(Record(ctx));
            if (ActionOf(ctx.Point) != null &&
                StructUtils.GetProp(entmap, id) is Dictionary<string, object?> stored)
            {
                ent = TakeOver(stored, ent);
            }
            if (ent is Dictionary<string, object?> entm)
            {
                entm["id"] = id;
                foreach (var idField in OwnIdFields(ctx.Config, op.Entity))
                {
                    if (StructUtils.GetProp(entm, idField) == null)
                    {
                        entm[idField] = id;
                    }
                }
                Far(ctx)?.Opened(this, ctx, entm);
                StructUtils.SetProp(entmap, id, entm);
                StructUtils.DelProp(entm, "$KEY");
                var outval = StructUtils.Clone(entm);
                return "parts" == slotkind
                    ? PartsAnswer(ctx, op.Entity, id, fetchdef, () => Answer(ctx, outval), body!)
                    : Answer(ctx, outval);
            }
            return Mock.Respond(ctx, 200, ent, null);
        }

        return Failed(ctx, 404, "Unknown operation");
    }

    // THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
    // `transform.res: `body.item`` describes an API that answers
    // {"item": {...}}, and the response transform unwraps that key on
    // the way back. Returning the bare payload means the transform
    // unwraps a property that is not there and the caller gets
    // nothing. Mirrors the go/ts/lua/php mocks.
    private static object? Envelope(Context ctx, object? data)
    {
        if (data == null || ctx.Point == null) { return data; }
        var tm = StructUtils.GetProp(ctx.Point, "transform");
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
        if (!spec.StartsWith("`body.", StringComparison.Ordinal) || !spec.EndsWith('`') || spec.Length < 8)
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

    Dictionary<string, object?> IBinaryMock.Respond(Context ctx, int status, object? data,
        Dictionary<string, object?>? extra)
    {
        var payload = Envelope(ctx, data);
        var res = new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = "OK",
            ["json"] = (Func<object?>)(() => payload),
            ["body"] = SdkUtility.StandIn,
        };
        foreach (var kv in extra ?? new Dictionary<string, object?>())
        {
            res[kv.Key] = kv.Value;
        }
        return res;
    }

    private Dictionary<string, object?> Failed(Context ctx, int status, string statusText) =>
        Mock.Respond(ctx, status, null, new Dictionary<string, object?> { ["statusText"] = statusText });

    // What an operation answers, with the links that its point hands out.
    private Dictionary<string, object?> Answer(Context ctx, object? data) =>
        Mock.Respond(ctx, 200, data, 0 == Items(StructUtils.GetProp(ctx.Point, "links")).Count ? null
            : new Dictionary<string, object?> { ["headers"] = Mock.Linked(ctx, data) });

    // MakeNetsim wraps a transport with simulated network conditions: latency
    // (fixed or {min,max}), a budget of first-N failures (`failTimes` ->
    // `failStatus`), first-N connection errors (`errorTimes`), or a hard
    // `offline` outage. Counter-driven, so simulations are deterministic
    // across a test.
    private FetcherFunc MakeNetsim(Dictionary<string, object?> net, FetcherFunc inner)
    {
        _netcalls = 0;
        var faults = SdkUtility.BodyFaults(net.GetValueOrDefault("body"), ms => FWait(net, null, ms));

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
            int call;
            lock (_lock)
            {
                _netcalls++;
                call = _netcalls;
            }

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
                    ["body"] = SdkUtility.StandIn,
                    ["json"] = (Func<object?>)(() => null),
                    ["headers"] = new Dictionary<string, object?>(),
                };
            }
            SleepMs(ctx, fetchdef, PickLatency());
            return faults(ctx, inner(ctx, url, fetchdef), fetchdef);
        };
    }

    private static string MintId() => string.Format("{0:x4}{1:x4}{2:x4}{3:x4}",
        Random.Shared.Next(0x10000), Random.Shared.Next(0x10000),
        Random.Shared.Next(0x10000), Random.Shared.Next(0x10000));

    // What a point moves: bytes out of a slot, bytes into one, or a multipart
    // body whose binary fields each fill a slot. An unnamed raw write is a
    // slot only where the entity reads an unnamed one; elsewhere its bytes
    // are a plain body, not kept.
    private static string? SlotKind(Dictionary<string, object?>? config, string? entityName,
        Dictionary<string, object?>? point, string opname)
    {
        var writes = "create" == opname || "update" == opname || "patch" == opname;
        var response = StructUtils.GetProp(point, "response");
        var body = StructUtils.GetProp(point, "body");
        if ("load" == opname && "raw".Equals(StructUtils.GetProp(response, "kind")) &&
            true.Equals(StructUtils.GetProp(response, "binary")))
        {
            return "read";
        }
        if (writes && "raw".Equals(StructUtils.GetProp(body, "kind")) &&
            true.Equals(StructUtils.GetProp(body, "binary")) &&
            (ActionOf(point) != null || UnnamedRead(config, entityName)))
        {
            return "write";
        }
        if (writes && "multipart".Equals(StructUtils.GetProp(body, "kind")) &&
            StructUtils.GetProp(body, "fields") is List<object?> fields &&
            fields.Any(field => true.Equals(StructUtils.GetProp(field, "binary"))))
        {
            return "parts";
        }
        return null;
    }

    private static bool UnnamedRead(Dictionary<string, object?>? config, string? entityName)
    {
        var points = StructUtils.GetPath(config, StructUtils.Jt("entity", entityName ?? "", "op", "load", "points"));
        return points is List<object?> list && list.Any(p =>
            ActionOf(p) == null &&
            "raw".Equals(StructUtils.GetPath(p, StructUtils.Jt("response", "kind"))) &&
            true.Equals(StructUtils.GetPath(p, StructUtils.Jt("response", "binary"))));
    }

    private static List<string> PathParams(Dictionary<string, object?>? point)
    {
        var names = new List<string>();
        if (StructUtils.GetProp(point, "parts") is List<object?> parts)
        {
            foreach (var part in parts)
            {
                var m = System.Text.RegularExpressions.Regex.Match(part as string ?? "", "^\\{([^{}/]+)\\}$");
                if (m.Success)
                {
                    names.Add(m.Groups[1].Value);
                }
            }
        }
        return names;
    }

    private static byte[] SeedBytes(object? value)
    {
        return value switch
        {
            string text => System.Text.Encoding.UTF8.GetBytes(text),
            byte[] bytes => (byte[])bytes.Clone(),
            ReadOnlyMemory<byte> memory => memory.ToArray(),
            System.Collections.IList list => list.Cast<object?>()
                .Select(b => Convert.ToByte(b, System.Globalization.CultureInfo.InvariantCulture)).ToArray(),
            _ => Array.Empty<byte>(),
        };
    }

    // The whole request body as bytes, copied: the caller keeps its own buffer.
    private static byte[] BodyBytes(object? body)
    {
        if (body is Stream stream)
        {
            using var buffer = new MemoryStream();
            stream.CopyTo(buffer);
            return buffer.ToArray();
        }
        return body == null ? Array.Empty<byte>() : SeedBytes(body is string or byte[] or
            ReadOnlyMemory<byte> ? body : Convert.ToString(body, System.Globalization.CultureInfo.InvariantCulture));
    }

    private static string Header(object? headers, string name)
    {
        if (headers is Dictionary<string, object?> map)
        {
            foreach (var kv in map)
            {
                if (string.Equals(kv.Key, name, StringComparison.OrdinalIgnoreCase))
                {
                    return Convert.ToString(kv.Value, System.Globalization.CultureInfo.InvariantCulture) ?? "";
                }
            }
        }
        return "";
    }

    private static List<string> EtagList(string header)
    {
        return header.Split(',').Select(tag => tag.Trim()).Where(tag => tag != "").ToList();
    }

    private static string Strong(string tag)
    {
        return tag.StartsWith("W/", StringComparison.Ordinal) ? tag.Substring(2) : tag;
    }

    // The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
    private static int? Precondition(StoredSlot? stored, object? headers, bool read)
    {
        var ifMatch = Header(headers, "if-match").Trim();
        if (ifMatch != "" &&
            (stored == null || ("*" != ifMatch && !EtagList(ifMatch).Contains(stored.Etag!))))
        {
            return 412;
        }
        var ifNone = Header(headers, "if-none-match").Trim();
        if (ifNone != "" && stored != null &&
            ("*" == ifNone || EtagList(ifNone).Any(tag => Strong(tag) == Strong(stored.Etag!))))
        {
            return read ? 304 : 412;
        }
        return null;
    }

    // One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`; (-1, -1) when it
    // cannot be satisfied. Anything else is ignored, as a server may: the
    // whole answers.
    private static (long Start, long End)? RangeOf(string header, long size)
    {
        var m = System.Text.RegularExpressions.Regex.Match(header,
            "^\\s*bytes\\s*=\\s*(\\d*)\\s*-\\s*(\\d*)\\s*$", System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant);
        if (!m.Success || (m.Groups[1].Value == "" && m.Groups[2].Value == ""))
        {
            return null;
        }
        if (m.Groups[1].Value == "")
        {
            var last = long.Parse(m.Groups[2].Value);
            return 0 == last || 0 == size ? (-1, -1) : (Math.Max(0, size - last), size - 1);
        }
        var start = long.Parse(m.Groups[1].Value);
        var end = m.Groups[2].Value == "" ? size - 1 : long.Parse(m.Groups[2].Value);
        if (size <= start)
        {
            return (-1, -1);
        }
        return end < start ? null : (start, Math.Min(end, size - 1));
    }

    // An answer of bytes, as a body the raw codec reads as it arrives.
    private static Dictionary<string, object?> BytesAnswer(int status, string statusText,
        Dictionary<string, object?> headers, byte[]? data)
    {
        return new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = statusText,
            ["headers"] = headers,
            ["body"] = data == null ? null : new MemoryStream(data, false),
            ["json"] = (Func<object?>)(() => null),
        };
    }

    private static Dictionary<string, object?> DescribeSlot(StoredSlot stored)
    {
        return new Dictionary<string, object?>
        {
            ["size"] = stored.Data.LongLength,
            ["type"] = stored.Type,
            ["etag"] = stored.Etag,
        };
    }

    // An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
    // match what arrived.
    private static bool DigestHolds(string header, byte[] data)
    {
        foreach (var (label, sum) in new (string, Func<byte[], byte[]>)[]
        {
            ("sha-256", System.Security.Cryptography.SHA256.HashData),
            ("sha-512", System.Security.Cryptography.SHA512.HashData),
        })
        {
            var m = System.Text.RegularExpressions.Regex.Match(header,
                "(?:^|,)\\s*" + label + "\\s*=\\s*:([^:]*):", System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant);
            if (m.Success)
            {
                return m.Groups[1].Value == Convert.ToBase64String(sum(data));
            }
        }
        return true;
    }

    private static StoredSlot Tagged(StoredSlot stored)
    {
        if (stored.Etag == null)
        {
            var sum = System.Security.Cryptography.SHA256.HashData(stored.Data);
            stored.Digest ??= "sha-256=:" + Convert.ToBase64String(sum) + ":";
            stored.Etag = "\"" + Convert.ToHexString(sum, 0, 16).ToLowerInvariant() + "\"";
        }
        return stored;
    }

    // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
    // A file at a URL that a caller gave is in none.
    public Dictionary<string, object?> Slots()
    {
        var outmap = new Dictionary<string, object?>();
        lock (_bytes)
        {
            foreach (var kv in _bytes.Where(kv => "" != kv.Key.Entity))
            {
                if (outmap.GetValueOrDefault(kv.Key.Entity) is not Dictionary<string, object?> ids)
                {
                    outmap[kv.Key.Entity] = ids = new Dictionary<string, object?>();
                }
                if (ids.GetValueOrDefault(kv.Key.Id) is not Dictionary<string, object?> slots)
                {
                    ids[kv.Key.Id] = slots = new Dictionary<string, object?>();
                }
                slots[kv.Key.Slot] = DescribeSlot(Tagged(kv.Value));
            }
        }
        return outmap;
    }

    // `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`,
    // where content is a string (its UTF-8), bytes, or a list of byte values.
    // The entity's unnamed slot is seeded as `$body`. A seeded digest is
    // answered as given, so a test can serve one that does not match.
    public void SeedSlots(object? seeds)
    {
        if (seeds is not Dictionary<string, object?> entities)
        {
            return;
        }
        lock (_bytes)
        {
            foreach (var entity in entities)
            {
                if (entity.Value is not Dictionary<string, object?> ids)
                {
                    continue;
                }
                foreach (var id in ids)
                {
                    if (id.Value is not Dictionary<string, object?> slots)
                    {
                        continue;
                    }
                    foreach (var slot in slots)
                    {
                        var plain = slot.Value as Dictionary<string, object?>;
                        _bytes[(entity.Key, id.Key, SdkUtility.RawBody == slot.Key ? "" : slot.Key)] =
                            new StoredSlot
                            {
                                Data = SeedBytes(plain != null ? plain.GetValueOrDefault("data") : slot.Value),
                                Type = plain?.GetValueOrDefault("type") as string ?? Octets,
                                Untyped = plain?.GetValueOrDefault("type") is not string,
                                Digest = plain?.GetValueOrDefault("digest") as string,
                            };
                    }
                }
            }
        }
    }

    // The record a slot point names by its path parameters. A point with none
    // names the entity's one record: the first by key, where more are held.
    private static object? SlotRecord(Context ctx, Operation op, Dictionary<string, object?> entmap)
    {
        var names = PathParams(ctx.Point);
        object? ent;
        if (names.Count == 0)
        {
            var keys = StructUtils.KeysOf(entmap);
            ent = keys.Count == 0 ? null : entmap[keys[0]];
        }
        else
        {
            var args = new Dictionary<string, object?>();
            foreach (var name in names)
            {
                args[name] = SdkUtility.ParamValue(ctx, ctx.Point, name);
            }
            ent = StructUtils.GetElem(Matching(ctx, op, entmap, args), 0);
        }
        if (ent != null)
        {
            StructUtils.DelProp(ent, "$KEY");
        }
        return ent;
    }

    private Dictionary<string, object?>? SlotAnswer(Context ctx, Operation op,
        Dictionary<string, object?> entmap, Dictionary<string, object?> fetchdef, string way, byte[]? data)
    {
        var ent = SlotRecord(ctx, op, entmap);
        if (ent == null)
        {
            return Failed(ctx, 404, "Not found");
        }

        var key = SlotKey(op.Entity, StructUtils.GetProp(ent, "id"), ActionOf(ctx.Point));
        var headers = fetchdef.GetValueOrDefault("headers");
        var stored = Held(key);

        if ("write" == way)
        {
            if (data == null)
            {
                return null;
            }
            if (Precondition(stored, headers, false) != null)
            {
                return Failed(ctx, 412, "Precondition Failed");
            }
            if (!DigestHolds(Header(headers, "repr-digest"), data))
            {
                return Failed(ctx, 400, "Digest Mismatch");
            }
            var type = Header(headers, "content-type").Trim();
            stored = Keep(key, new StoredSlot { Data = data, Type = type == "" ? Octets : type });
            ExplainSlot(ctx, stored);
            return Mock.Respond(ctx, 200, StructUtils.Clone(ent), new Dictionary<string, object?>
            {
                ["headers"] = new Dictionary<string, object?> { ["etag"] = stored.Etag },
            });
        }

        return stored == null ? Failed(ctx, 404, "Not found") : ReadAnswer(ctx, stored, headers,
            StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "media"));
    }

    private static (string Entity, string Id, string Slot) SlotKey(string entity, object? id, string? slot) =>
        (entity, Convert.ToString(id, System.Globalization.CultureInfo.InvariantCulture) ?? "", slot ?? "");

    private StoredSlot? Held((string, string, string) key)
    {
        lock (_bytes)
        {
            return _bytes.TryGetValue(key, out var stored) ? Tagged(stored) : null;
        }
    }

    private StoredSlot Keep((string, string, string) key, StoredSlot stored)
    {
        lock (_bytes)
        {
            return _bytes[key] = Tagged(stored);
        }
    }

    // A stored slot, whole or a range of it, as the request's conditions ask.
    private static Dictionary<string, object?> ReadAnswer(Context ctx, StoredSlot stored, object? headers, object? media)
    {
        ExplainSlot(ctx, stored);

        var size = stored.Data.LongLength;
        var failed = Precondition(stored, headers, true);
        if (412 == failed)
        {
            return BytesAnswer(412, "Precondition Failed", new Dictionary<string, object?>(), null);
        }
        if (304 == failed)
        {
            return BytesAnswer(304, "Not Modified", new Dictionary<string, object?> { ["etag"] = stored.Etag }, null);
        }

        var tags = new Dictionary<string, object?>
        {
            ["etag"] = stored.Etag,
            ["accept-ranges"] = "bytes",
            ["repr-digest"] = stored.Digest,
            // What has no type is served as the one the model declares.
            ["content-type"] = stored.Untyped && media is string declared ? declared : stored.Type,
        };
        var ifRange = Header(headers, "if-range").Trim();
        var range = ifRange == "" || ifRange == stored.Etag ? RangeOf(Header(headers, "range"), size) : null;
        if (range is { Start: < 0 })
        {
            return BytesAnswer(416, "Range Not Satisfiable",
                new Dictionary<string, object?> { ["content-range"] = "bytes */" + size }, null);
        }
        if (range is { } span)
        {
            tags["content-length"] = (span.End - span.Start + 1).ToString(System.Globalization.CultureInfo.InvariantCulture);
            tags["content-range"] = "bytes " + span.Start + "-" + span.End + "/" + size;
            return BytesAnswer(206, "Partial Content", tags,
                stored.Data.AsSpan((int)span.Start, (int)(span.End - span.Start + 1)).ToArray());
        }
        tags["content-length"] = size.ToString(System.Globalization.CultureInfo.InvariantCulture);
        return BytesAnswer(200, "OK", tags, (byte[])stored.Data.Clone());
    }

    Dictionary<string, object?> IBinaryMock.Records(string entity)
    {
        // A record created for an entity nothing seeded is kept for the next call.
        if (Helpers.ToMapAny(StructUtils.GetProp(_records, entity)) is not { } records)
        {
            _records[entity] = records = new Dictionary<string, object?>();
        }
        return records;
    }

    Dictionary<string, List<Dictionary<string, object?>?>?> IBinaryMock.Parts => _parts;

    void IBinaryMock.Store(string entity, object? id, string slot, byte[] data) =>
        Keep(SlotKey(entity, id, slot), new StoredSlot { Data = data, Untyped = true });

    // The far end of uploads in parts, where this SDK has their plugin.
    private static IPartsFar? Far(Context ctx) => ctx.Client?._binary?.PartsFar;

    private static long Now() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    // Puts a link into the record, or its headers, for each slot the point names,
    // and with one to write by what its form and its completion take. An action's
    // is always new. Any other record keeps the one it states, and has none for
    // a slot that holds nothing to read.
    Dictionary<string, object?> IBinaryMock.Linked(Context ctx, object? answer)
    {
        var headers = new Dictionary<string, object?>();
        foreach (var record in answer as List<object?> ?? new List<object?> { answer })
        {
            void Put(string path, object? value)
            {
                if (path.StartsWith("header:", StringComparison.Ordinal))
                {
                    headers[path.Substring(7).ToLowerInvariant()] = SdkUtility.WireText(value);
                }
                else
                {
                    StructUtils.SetPath(record, path, value);
                }
            }
            bool Lacks(string path) => StructUtils.GetPath(record, path) == null;

            foreach (var fact in Items(StructUtils.GetProp(ctx.Point, "links")))
            {
                string? Said(string name) => StructUtils.GetProp(fact, name) as string;
                var (url, dir, session) = (Said("url")!, Said("dir")!, Said("session"));
                var key = SlotKey(ctx.Op!.Entity, StructUtils.GetProp(record, "id"), Said("slot"));
                if ((session != null && ("write" != dir || ctx.Client!._binary?.Spoken(session) == null)) ||
                    (ActionOf(ctx.Point) == null && (!Lacks(url) || ("read" == dir && Held(key) == null))))
                {
                    continue;
                }
                var at = Now() + LinkLasts;
                Put(url, Minted(key, session ?? dir, at, session == null ? "" : MintId()));
                if (Said("expires") is { } expires)
                {
                    Put(expires, EndStated(expires, TypeOf(ctx, expires), at));
                }
                if (Said("fields") is { } fields)
                {
                    Put(fields, new Dictionary<string, object?> { ["key"] = MintId() });
                }
                var takes = StructUtils.GetPath(fact, "complete.fields") as Dictionary<string, object?>;
                foreach (var path in (takes?.Values.OfType<string>() ?? Array.Empty<string>()).Where(Lacks))
                {
                    Put(path, MintId());
                }
            }
        }
        return headers;
    }

    private static object? TypeOf(Context ctx, string name) =>
        Items(StructUtils.GetPath(ctx.Config, StructUtils.Jt("entity", ctx.Op!.Entity, "fields")))
            .Where(field => name.Equals(StructUtils.GetProp(field, "name")))
            .Select(field => StructUtils.GetProp(field, "type")).FirstOrDefault();

    // When a link ends, as an answer states it there: how many seconds are left
    // where the name says so, else a time, as a number where the field holds one.
    private static object EndStated(string path, object? type, long at)
    {
        if (new[] { "in", "seconds", "ttl" }.Any(end => path.EndsWith(end, StringComparison.OrdinalIgnoreCase)))
        {
            return (at - Now() + 999) / 1000;
        }
        return type is string named && (named.Contains("NUMBER") || named.Contains("INTEGER"))
            ? at / 1000 : SdkUtility.TimeText(at);
    }

    // The link to a slot, for a direction or a kind of upload session, until a
    // time: signed, as storage signs one. Each session has a name of its own.
    private string Minted((string Entity, string Id, string Slot) key, string use, long at, string upload)
    {
        var path = "/" + string.Join("/", new[] { key.Entity, key.Id, key.Slot }.Select(Uri.EscapeDataString));
        var sum = System.Security.Cryptography.SHA256.HashData(
            Encoding.UTF8.GetBytes(string.Join(" ", _secret, use, path, SdkUtility.WireText(at), upload)));
        return LinkOrigin + path + "?" + ("" == upload ? "" : "upload=" + upload + "&") + "expires=" +
            SdkUtility.WireText(at) + "&signature=" + Convert.ToHexString(sum, 0, 16).ToLowerInvariant();
    }

    // The slot that a link of the mock's names, when it ends, and its session.
    private static ((string, string, string) Key, long Ends, string Upload) Minting(string url)
    {
        var (at, query) = (url.Split('?')[0].Split('/'), url.Split('?').ElementAtOrDefault(1) ?? "");
        string Asked(string name) => query.Split('&').Select(pair => pair.Split('=', 2))
            .FirstOrDefault(pair => 2 == pair.Length && name == pair[0])?[1] ?? "";
        var key = at.Skip(3).Select(Uri.UnescapeDataString).ToList();
        _ = long.TryParse(Asked("expires"), System.Globalization.NumberStyles.None,
            System.Globalization.CultureInfo.InvariantCulture, out var ends);
        return (3 == key.Count ? (key[0], key[1], key[2]) : ("", "", ""), ends, Asked("upload"));
    }

    // What storage beside the API answers at a link: a minted one for the slot
    // it was signed for, one that an answer held for the slot of its call, and
    // one that the caller gave for what was put there.
    private Dictionary<string, object?>? LinkAnswer(Context ctx, string url, Dictionary<string, object?> fetchdef,
        byte[]? body)
    {
        var transfer = SdkUtility.TransferOf(ctx, fetchdef);
        var fact = transfer?.GetValueOrDefault("link");
        if (StructUtils.GetProp(fact, "session") is string session)
        {
            return SessionAnswer(ctx, url, fetchdef, session, transfer!.GetValueOrDefault("size") as long?, body);
        }
        var writes = !"GET".Equals(fetchdef.GetValueOrDefault("method") ?? "GET");
        var key = ctx.Entity == null ? ("", url, "") : SlotKey(ctx.Op!.Entity,
            StructUtils.GetProp(ctx.Result?.Resdata ?? ctx.Entity.HeldData(), "id"), StructUtils.GetProp(fact, "slot") as string);
        if (url.StartsWith(LinkOrigin, StringComparison.Ordinal))
        {
            (key, var ends, _) = Minting(url);
            if (url != Minted(key, writes ? "write" : "read", ends, ""))
            {
                return TextAnswer(403, "Forbidden", "The signature does not match.");
            }
            if (ends <= Now())
            {
                return TextAnswer(403, "Forbidden", "The link has expired.");
            }
        }
        if (writes)
        {
            return body == null ? null : LinkTakes(ctx, key, StructUtils.GetPath(fact, "send.file") as string, fetchdef, body);
        }
        return Held(key) is not { } stored ? TextAnswer(404, "Not found", "The link names no file.")
            : ReadAnswer(ctx, stored, fetchdef.GetValueOrDefault("headers"), StructUtils.GetProp(fact, "media"));
    }

    // What the far end of an upload session answers, at a URL that the mock handed
    // out for one: the plugin of its dialect reads the request and words the answer.
    // The slot gets its file once the whole size is here.
    private Dictionary<string, object?>? SessionAnswer(Context ctx, string url, Dictionary<string, object?> fetchdef,
        string dialect, long? size, byte[]? body)
    {
        var far = ctx.Client!._binary!.Spoken(dialect)!;
        var (key, ends, named) = Minting(url);
        var upload = _uploads.TryGetValue(url, out var opened) ? opened : new HeldUpload();
        if (upload == null || "" == named || ends <= Now() || url != Minted(key, dialect, ends, named))
        {
            return TextAnswer(404, "Not found", "The URL names no upload session.");
        }

        var sent = Helpers.ToMapAny(fetchdef.GetValueOrDefault("headers")) ?? new Dictionary<string, object?>();
        var asked = far.Asked(fetchdef.GetValueOrDefault("method") as string ?? "GET",
            sent.ToDictionary(kv => kv.Key.ToLowerInvariant(), kv => SdkUtility.WireText(kv.Value)))!;
        var append = "append" == asked.Phase;
        if (append && !upload.Complete && body == null)
        {
            return null;
        }
        _uploads[url] = "abandon" == asked.Phase ? null : upload;
        if (append && !upload.Complete)
        {
            if (asked.Offset != upload.Size)
            {
                return TextAnswer(409, "Conflict", "The session holds " + upload.Size + " bytes.");
            }
            upload.Data.Write(body!);
            upload.Size += body!.Length;
        }
        if (!upload.Complete && size == upload.Size && (append || !far.Signals))
        {
            upload.Complete = true;
            Keep(key, new StoredSlot { Data = upload.Data.ToArray(), Untyped = true });
            upload.Data = new MemoryStream();
        }

        var (entity, id, _) = key;
        var answer = far.Answer(new FarHeld(asked.Phase, upload.Size, size, upload.Complete, SdkUtility.TimeText(ends),
            StructUtils.Clone(Mock.Records(entity).GetValueOrDefault(id))));
        var headers = new Dictionary<string, object?>();
        if (answer.Json != null)
        {
            headers["content-type"] = "application/json";
        }
        foreach (var kv in answer.Headers ?? new Dictionary<string, object?>())
        {
            headers[kv.Key] = kv.Value;
        }
        var told = BytesAnswer(answer.Status, "", headers,
            answer.Json == null ? null : Encoding.UTF8.GetBytes(StructUtils.Jsonify(answer.Json)));
        told["json"] = (Func<object?>)(() => answer.Json);
        return told;
    }

    private static Dictionary<string, object?> TextAnswer(int status, string statusText, string text) =>
        BytesAnswer(status, statusText, new Dictionary<string, object?> { ["content-type"] = "text/plain" },
            Encoding.UTF8.GetBytes(text));

    SentFile? IBinaryMock.Sent(Dictionary<string, object?> fetchdef, byte[] body, string? field)
    {
        var sent = Header(fetchdef.GetValueOrDefault("headers"), "content-type").Trim();
        var (data, type) = ((byte[]?)body, (string?)sent);
        if (sent.StartsWith("multipart/form-data", StringComparison.OrdinalIgnoreCase))
        {
            var named = string.IsNullOrEmpty(field) ? "file" : field;
            (_, type, data) = MultipartParts(body, sent)?.Find(part => named == part.Name) ?? default;
        }
        type = string.IsNullOrEmpty(type) ? Octets : type;
        return data == null ? null : new SentFile(data, type, Tagged(new StoredSlot { Data = data }).Etag!);
    }

    // Keeps the file that a write at a link carries, or the part of one.
    private Dictionary<string, object?> LinkTakes(Context ctx, (string, string, string) key, string? field,
        Dictionary<string, object?> fetchdef, byte[] body)
    {
        if (Mock.Sent(fetchdef, body, field) is not { } file)
        {
            return TextAnswer(400, "Bad Request", "The form holds no file.");
        }
        var headers = new Dictionary<string, object?> { ["etag"] = file.Etag };
        if (Far(ctx)?.Takes(this, ctx, file) is not { } taken)
        {
            Keep(key, new StoredSlot { Data = file.Data, Type = file.Type });
            return BytesAnswer(200, "OK", headers, null);
        }
        foreach (var kv in taken)
        {
            headers[kv.Key] = kv.Value;
        }
        return BytesAnswer(200, "OK", headers, null);
    }

    // The parts of a multipart body: name, the declared content type, the bytes.
    private static List<(string Name, string? Type, byte[] Data)>? MultipartParts(byte[] bytes, string type)
    {
        var boundary = System.Text.RegularExpressions.Regex.Match(type, "boundary=(?:\"([^\"]+)\"|([^;\\s]+))",
            System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant);
        if (!boundary.Success)
        {
            return null;
        }
        var delim = "--" + (boundary.Groups[1].Success ? boundary.Groups[1].Value : boundary.Groups[2].Value);
        var text = System.Text.Encoding.Latin1.GetString(bytes);
        var parts = new List<(string, string?, byte[])>();
        var at = text.IndexOf(delim, StringComparison.Ordinal);
        while (0 <= at)
        {
            var start = at + delim.Length;
            if (string.CompareOrdinal(text, start, "--", 0, 2) == 0)
            {
                return parts;
            }
            var next = text.IndexOf("\r\n" + delim, start, StringComparison.Ordinal);
            if (next < 0)
            {
                return null;
            }
            var part = text.Substring(start + 2, next - start - 2);
            var split = part.IndexOf("\r\n\r\n", StringComparison.Ordinal);
            if (split < 0)
            {
                return null;
            }
            var head = part.Substring(0, split);
            var name = System.Text.RegularExpressions.Regex.Match(head,
                "^content-disposition:[^\\r\\n]*;\\s*name=\"([^\"]*)\"",
                System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant | System.Text.RegularExpressions.RegexOptions.Multiline);
            if (name.Success)
            {
                var ctype = System.Text.RegularExpressions.Regex.Match(head, "^content-type:\\s*([^\\r\\n]*)$",
                    System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant | System.Text.RegularExpressions.RegexOptions.Multiline);
                var from = start + 2 + split + 4;
                parts.Add((name.Groups[1].Value, ctype.Success ? ctype.Groups[1].Value : null, bytes[from..next]));
            }
            at = next + 2;
        }
        return null;
    }

    // A multipart write fills a slot per binary field, named for the field.
    private Dictionary<string, object?> PartsAnswer(Context ctx, string entity, object? id,
        Dictionary<string, object?> fetchdef, Func<Dictionary<string, object?>> answer, byte[] body)
    {
        var binary = (StructUtils.GetPath(ctx.Point, StructUtils.Jt("body", "fields")) as List<object?> ??
            new List<object?>())
            .Where(field => true.Equals(StructUtils.GetProp(field, "binary")))
            .Select(field => StructUtils.GetProp(field, "name") as string)
            .ToList();
        var parts = MultipartParts(body, Header(fetchdef.GetValueOrDefault("headers"), "content-type"));
        if (parts == null)
        {
            return Failed(ctx, 400, "Bad Request");
        }
        foreach (var part in parts)
        {
            if (binary.Contains(part.Name))
            {
                Keep(SlotKey(entity, id, part.Name), new StoredSlot
                {
                    Data = part.Data,
                    Type = string.IsNullOrEmpty(part.Type) ? Octets : part.Type,
                });
            }
        }
        return answer();
    }

    private static void ExplainSlot(Context ctx, StoredSlot stored)
    {
        if (ctx.Ctrl?.Explain is { } explain)
        {
            var test = explain.GetValueOrDefault("test") is Dictionary<string, object?> held
                ? new Dictionary<string, object?>(held)
                : new Dictionary<string, object?>();
            test["slot"] = DescribeSlot(stored);
            explain["test"] = test;
        }
    }

    // The entity's declared identity field (`entity.id.field`), where it names
    // one other than the `id` every record already carries.
    private static string? DeclaredIdField(Dictionary<string, object?>? config, string? entityName)
    {
        var field = StructUtils.GetPath(config, StructUtils.Jt("entity", entityName ?? "", "id", "field"));
        return field is string f && f != "" && f != "id" ? f : null;
    }

    // The keys besides `id` a record is found by: declared field, then route
    // parameter.
    private static List<string> OwnIdFields(Dictionary<string, object?>? config, string? entityName)
    {
        return new[] { DeclaredIdField(config, entityName), RouteIdField(config, entityName) }
            .OfType<string>().Where(field => field != "id").Distinct().ToList();
    }

    private static List<object?> Items(object? value) => value as List<object?> ?? new List<object?>();

    private static bool Terminal(object? point) =>
        Items(StructUtils.GetProp(point, "parts")).LastOrDefault() is string last && last.StartsWith('{');

    private static string? ActionOf(object? point) =>
        StructUtils.GetPath(point, StructUtils.Jt("select", "$action")) as string;

    // The entity's own endpoint, not a cross-reference from another resource
    // that also returns it, by the rule MakePoint falls back to: one that no
    // action names, then a terminal `{id}`, which marks a record route, then
    // the shallower path.
    private static object? OwnPoint(object? points) =>
        Items(points)
            .OrderBy(pt => ActionOf(pt) == null ? 0 : 1)
            .ThenBy(pt => Terminal(pt) ? 0 : 1)
            .ThenBy(pt => Items(StructUtils.GetProp(pt, "parts")).Count)
            .FirstOrDefault();

    private static List<string> ReqdNames(object? point, string kind) =>
        Items(StructUtils.GetPath(point, StructUtils.Jt("args", kind)))
            .Where(arg => true.Equals(StructUtils.GetProp(arg, "reqd")))
            .Select(arg => StructUtils.GetProp(arg, "name")).OfType<string>().ToList();

    // The parameter the entity's own route ends in, else the one query parameter
    // it requires. A route that ends in a literal gives its last parameter, where
    // no operation has a better answer.
    private static string RouteIdField(Dictionary<string, object?>? config, string? entityName)
    {
        string? fallback = null;
        foreach (var opname in new[] { "load", "remove", "update", "patch" })
        {
            var best = OwnPoint(StructUtils.GetPath(config,
                StructUtils.Jt("entity", entityName ?? "", "op", opname, "points")));
            var names = PathParams(best as Dictionary<string, object?>);
            if (Terminal(best) && names.Count > 0)
            {
                return names[^1];
            }
            var reqd = ReqdNames(best, "query");
            if (reqd.Count == 1)
            {
                return reqd[0];
            }
            fallback ??= names.LastOrDefault();
        }
        return fallback ?? "id";
    }

    // The record the mock keeps: the request data without `$body`, which only the
    // wire carries, and `$action`. What the path names is the text it has there.
    private static Dictionary<string, object?>? Record(Context ctx)
    {
        if (ctx.Reqdata == null)
        {
            return null;
        }
        var named = SdkUtility.DeclaredArgs(ctx.Point, "params")
            .Select(arg => StructUtils.GetProp(arg, "name") as string).ToHashSet();
        return ctx.Reqdata.Where(kv => "$body" != kv.Key && "$action" != kv.Key).ToDictionary(kv => kv.Key,
            kv => named.Contains(kv.Key) ? SdkUtility.SentForm(kv.Value) : SdkUtility.BodyForm(kv.Value));
    }

    // Merges what a call gives into a stored record. A list takes the stored one's
    // place, where struct's merge joins the two item by item.
    private static object? TakeOver(object? held, object? given)
    {
        ClearLists(held, given);
        return StructUtils.Merge(new List<object?> { held, given });
    }

    private static void ClearLists(object? held, object? given)
    {
        if (given is not Dictionary<string, object?> sent)
        {
            return;
        }
        foreach (var (key, val) in sent)
        {
            var old = StructUtils.GetProp(held, key);
            if (StructUtils.IsList(val) && StructUtils.IsList(old))
            {
                StructUtils.SetProp(held, key, new List<object?>());
            }
            else if (StructUtils.IsMap(old))
            {
                ClearLists(old, val);
            }
        }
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

    // The stored records a call means. The route it took may ask for more than
    // the one BuildArgs reads, or take it from the entity. Most seeds name no
    // parent, so that rules out only a record that holds another value.
    private static List<object?> Matching(Context ctx, Operation op, Dictionary<string, object?>? entmap,
        Dictionary<string, object?>? args)
    {
        var found = StructUtils.Select(entmap, BuildArgs(ctx, op, args));
        if (ctx.Point == null || ActionOf(ctx.Point) != null)
        {
            return found;
        }

        var needs = new List<(string Name, string Val)>();
        foreach (var kind in new[] { "params", "query" })
        {
            if (StructUtils.GetPath(ctx.Point, StructUtils.Jt("args", kind)) is not List<object?> list)
            {
                continue;
            }
            foreach (var arg in list)
            {
                if (StructUtils.GetProp(arg, "name") is not string name || name == "id" ||
                    !true.Equals(StructUtils.GetProp(arg, "reqd")))
                {
                    continue;
                }
                var val = kind == "query"
                    ? StructUtils.GetProp(args, name) : SdkUtility.ParamValue(ctx, ctx.Point, name);
                if (val != null)
                {
                    needs.Add((name, SdkUtility.WireText(val)));
                }
            }
        }

        var idfrom = StructUtils.GetPath(ctx.Config, StructUtils.Jt("entity", op.Entity, "id", "from"));
        return found.FindAll(ent => needs.TrueForAll(need =>
        {
            var nested = StructUtils.GetProp(idfrom, need.Name) is string path
                ? StructUtils.GetPath(ent, path) : null;
            var texts = new[] { StructUtils.GetProp(ent, need.Name), nested }
                .Where(one => one != null && !StructUtils.IsNode(one))
                .Select(SdkUtility.WireText).ToList();
            return texts.Count == 0 || texts.Contains(need.Val);
        }));
    }

    // An id is compared as text: the call or the record may hold it as a number.
    private static List<object?> IdForms(object? val)
    {
        var text = SdkUtility.WireText(val);
        if (text.Length != 0 && text.All(char.IsAsciiDigit))
        {
            return new List<object?> { new Dictionary<string, object?> { ["`$LIKE`"] = "^" + text + "$" } };
        }
        return 0 != (T.Number & StructUtils.Typify(val))
            ? new List<object?> { val, text } : new List<object?> { SdkUtility.SentForm(val) };
    }

    private static object BuildArgs(Context ctx, Operation op, Dictionary<string, object?>? args)
    {
        var opname = op.Name;

        var point = OwnPoint(StructUtils.GetPath(ctx.Config,
            StructUtils.Jt("entity", ctx.Entity!.GetName(), "op", opname, "points")));

        // Path AND query: a path-only read misses a query-addressed record
        // (e.g. GET /result?trace_id=), which has no path param at all.
        var compared = ReqdNames(point, "params").Concat(ReqdNames(point, "query")).Append("id").ToHashSet();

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
                var pname = Convert.ToString(part, System.Globalization.CultureInfo.InvariantCulture) ?? "";
                if (!names.Contains(pname) && (Held(ctx.Match, pname) || Held(ctx.Data, pname)))
                {
                    names.Add(pname);
                }
            }
        }

        foreach (var key in names)
        {
            if (compared.Contains(key))
            {
                var v = SdkUtility.ParamValue(ctx, ctx.Point, key);
                var ka = StructUtils.GetProp(op.Alias, key);

                var qor = new List<object?>();
                foreach (var form in IdForms(v))
                {
                    qor.Add(new Dictionary<string, object?> { [key] = form });
                    if (ka is string kas)
                    {
                        qor.Add(new Dictionary<string, object?> { [kas] = form });
                    }

                    // An alternative, never a replacement: a seed keeping the
                    // parameter flat is still found.
                    if (StructUtils.GetProp(idfrom, key) is string kf && kf != key)
                    {
                        object? nest = form;
                        var segs = kf.Split('.');
                        for (var i = segs.Length - 1; 0 <= i; i--)
                        {
                            nest = new Dictionary<string, object?> { [segs[i]] = nest };
                        }
                        qor.Add(nest);
                    }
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
