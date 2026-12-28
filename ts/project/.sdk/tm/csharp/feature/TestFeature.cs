// In-memory mock transport for testing without a live server. Serves the
// per-entity fixture data supplied via the test feature options (`entity`)
// and answers CRUD requests the way a REST server would. An optional `net`
// block layers deterministic network-behaviour simulation (latency,
// first-N failures, connection errors, offline) over the mock.

using ProjectNameSdk.Util;
using System.Text;

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class TestFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    // Requests at once share the records and the call count, under _lock.
    private readonly object _lock = new();
    private int _netcalls;

    // A slot's bytes, kept beside the records and never inside one.
    private sealed class StoredSlot
    {
        public byte[] Data = Array.Empty<byte>();
        public string Type = "application/octet-stream";
        public bool Untyped;
        public string? Etag;
        public string? Digest;
    }

    private readonly Dictionary<(string Entity, string Id, string Slot), StoredSlot> _bytes = new();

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
        var entity = Helpers.ToMapAny(StructUtils.Clone(StructUtils.GetProp(options, "entity")))
            ?? new Dictionary<string, object?>();

        _client!.Mode = "test";

        lock (_bytes)
        {
            _bytes.Clear();
        }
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
            // A record created for an entity nothing seeded is kept for the next call.
            var entmap = Helpers.ToMapAny(StructUtils.GetProp(entity, op.Entity));
            if (entmap == null)
            {
                entmap = new Dictionary<string, object?>();
                entity[op.Entity] = entmap;
            }

            var slotkind = SlotKind(ctx2.Config, op.Entity, ctx2.Point, op.Name);
            if ("read" == slotkind || "write" == slotkind)
            {
                return SlotAnswer(ctx2, op, entmap, _fetchdef, slotkind, Respond);
            }

            if (op.Name == "load")
            {
                var found = Matching(ctx2, op, entmap, ctx2.Reqmatch);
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
                var found = Matching(ctx2, op, entmap, ctx2.Reqmatch);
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
                var found = Matching(ctx2, op, entmap, Record(ctx2.Reqdata));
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
                return "parts" == slotkind
                    ? PartsAnswer(ctx2, op.Entity, StructUtils.GetProp(ent, "id"), _fetchdef,
                        () => Respond(200, outval, null))
                    : Respond(200, outval, null);
            }
            else if (op.Name == "remove")
            {
                var found = Matching(ctx2, op, entmap, ctx2.Reqmatch);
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
                    foreach (var idField in OwnIdFields(ctx2.Config, op.Entity))
                    {
                        if (StructUtils.GetProp(entm, idField) == null)
                        {
                            entm[idField] = id;
                        }
                    }
                    StructUtils.SetProp(entmap, id, entm);
                    StructUtils.DelProp(entm, "$KEY");
                    var outval = StructUtils.Clone(entm);
                    return "parts" == slotkind
                        ? PartsAnswer(ctx2, op.Entity, id, _fetchdef, () => Respond(200, outval, null))
                        : Respond(200, outval, null);
                }
                return Respond(200, ent, null);
            }

            return Respond(404, null, new Dictionary<string, object?>
            {
                ["statusText"] = "Unknown operation",
            });
        };
        FetcherFunc shared = (ctx2, fullurl, fetchdef) =>
        {
            lock (_lock)
            {
                return testFetcher(ctx2, fullurl, fetchdef);
            }
        };

        // Optional network behaviour simulation over the mock transport.
        // Enable per test via `TestSDK(new(){["net"]=...}, null)`. When `net`
        // is absent the mock behaves exactly as before (no wrapping), so
        // existing generated tests are unaffected.
        var net = Helpers.ToMapAny(StructUtils.GetProp(options, "net"));
        ctx.Utility!.Fetcher = net == null ? shared : MakeNetsim(net, shared);
    }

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
                    ["body"] = Encoding.UTF8.GetBytes("not-used"),
                    ["json"] = (Func<object?>)(() => null),
                    ["headers"] = new Dictionary<string, object?>(),
                };
            }
            SleepMs(ctx, fetchdef, PickLatency());
            return faults(ctx, inner(ctx, url, fetchdef), fetchdef);
        };
    }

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
            (StructUtils.GetPath(point, StructUtils.Jt("select", "$action")) is string ||
                UnnamedRead(config, entityName)))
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
            StructUtils.GetPath(p, StructUtils.Jt("select", "$action")) is not string &&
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
    public Dictionary<string, object?> Slots()
    {
        var outmap = new Dictionary<string, object?>();
        lock (_bytes)
        {
            foreach (var kv in _bytes)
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
                                Type = plain?.GetValueOrDefault("type") as string ?? "application/octet-stream",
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

    private Dictionary<string, object?> SlotAnswer(Context ctx, Operation op,
        Dictionary<string, object?> entmap, Dictionary<string, object?> fetchdef, string way,
        Func<int, object?, Dictionary<string, object?>?, Dictionary<string, object?>> respond)
    {
        var notFound = new Dictionary<string, object?> { ["statusText"] = "Not found" };
        var ent = SlotRecord(ctx, op, entmap);
        if (ent == null)
        {
            return respond(404, null, notFound);
        }

        var slot = StructUtils.GetPath(ctx.Point, StructUtils.Jt("select", "$action")) as string ?? "";
        var key = (op.Entity, Convert.ToString(StructUtils.GetProp(ent, "id"),
            System.Globalization.CultureInfo.InvariantCulture) ?? "", slot);
        var headers = fetchdef.GetValueOrDefault("headers");
        StoredSlot? stored;
        lock (_bytes)
        {
            stored = _bytes.GetValueOrDefault(key);
            if (stored != null)
            {
                Tagged(stored);
            }
        }

        if ("write" == way)
        {
            var data = BodyBytes(fetchdef.GetValueOrDefault("body"));
            if (Precondition(stored, headers, false) != null)
            {
                return respond(412, null, new Dictionary<string, object?> { ["statusText"] = "Precondition Failed" });
            }
            if (!DigestHolds(Header(headers, "repr-digest"), data))
            {
                return respond(400, null, new Dictionary<string, object?> { ["statusText"] = "Digest Mismatch" });
            }
            var type = Header(headers, "content-type").Trim();
            stored = Tagged(new StoredSlot { Data = data, Type = type == "" ? "application/octet-stream" : type });
            lock (_bytes)
            {
                _bytes[key] = stored;
            }
            ExplainSlot(ctx, stored);
            return respond(200, StructUtils.Clone(ent), new Dictionary<string, object?>
            {
                ["headers"] = new Dictionary<string, object?> { ["etag"] = stored.Etag },
            });
        }

        if (stored == null)
        {
            return respond(404, null, notFound);
        }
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
            // A seed with no type is served as the type the point declares.
            ["content-type"] = stored.Untyped &&
                StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "media") is string declared
                ? declared : stored.Type,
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
        Dictionary<string, object?> fetchdef, Func<Dictionary<string, object?>> answer)
    {
        var binary = (StructUtils.GetPath(ctx.Point, StructUtils.Jt("body", "fields")) as List<object?> ??
            new List<object?>())
            .Where(field => true.Equals(StructUtils.GetProp(field, "binary")))
            .Select(field => StructUtils.GetProp(field, "name") as string)
            .ToList();
        var parts = MultipartParts(BodyBytes(fetchdef.GetValueOrDefault("body")),
            Header(fetchdef.GetValueOrDefault("headers"), "content-type"));
        if (parts == null)
        {
            return new Dictionary<string, object?>
            {
                ["status"] = 400,
                ["statusText"] = "Bad Request",
                ["body"] = "not-used",
                ["json"] = (Func<object?>)(() => null),
            };
        }
        var idText = Convert.ToString(id, System.Globalization.CultureInfo.InvariantCulture) ?? "";
        foreach (var part in parts)
        {
            if (binary.Contains(part.Name))
            {
                lock (_bytes)
                {
                    _bytes[(entity, idText, part.Name)] = Tagged(new StoredSlot
                    {
                        Data = part.Data,
                        Type = string.IsNullOrEmpty(part.Type) ? "application/octet-stream" : part.Type,
                    });
                }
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

    // The parameter the entity's own route ends in, else the one query parameter
    // it requires. A route that ends in a literal gives its last parameter, where
    // no operation has a better answer.
    private static string RouteIdField(Dictionary<string, object?>? config, string? entityName)
    {
        static List<object?> Items(object? value) => value as List<object?> ?? new List<object?>();
        static bool Terminal(object? point) =>
            Items(StructUtils.GetProp(point, "parts")).LastOrDefault() is string last && last.StartsWith('{');

        string? fallback = null;
        foreach (var opname in new[] { "load", "remove", "update", "patch" })
        {
            var points = Items(StructUtils.GetPath(config,
                StructUtils.Jt("entity", entityName ?? "", "op", opname, "points")));
            var canonical = points
                .Where(pt => StructUtils.GetPath(pt, StructUtils.Jt("select", "$action")) == null).ToList();
            var best = (canonical.Count == 0 ? points : canonical)
                .OrderBy(pt => Terminal(pt) ? 0 : 1)
                .ThenBy(pt => Items(StructUtils.GetProp(pt, "parts")).Count)
                .FirstOrDefault();
            var names = PathParams(best as Dictionary<string, object?>);
            if (Terminal(best) && names.Count > 0)
            {
                return names[^1];
            }
            var reqd = Items(StructUtils.GetPath(best, StructUtils.Jt("args", "query")))
                .Where(arg => true.Equals(StructUtils.GetProp(arg, "reqd"))).ToList();
            if (reqd.Count == 1 && StructUtils.GetProp(reqd[0], "name") is string name)
            {
                return name;
            }
            fallback ??= names.LastOrDefault();
        }
        return fallback ?? "id";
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

    // The stored records a call means. The route it took may ask for more than
    // the one BuildArgs reads, or take it from the entity. Most seeds name no
    // parent, so that rules out only a record that holds another value.
    private static List<object?> Matching(Context ctx, Operation op, Dictionary<string, object?>? entmap,
        Dictionary<string, object?>? args)
    {
        var found = StructUtils.Select(entmap, BuildArgs(ctx, op, args));
        var action = StructUtils.GetPath(ctx.Point, StructUtils.Jt("select", "$action"));
        if (ctx.Point == null || action != null)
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
                    needs.Add((name, StructUtils.Stringify(val)));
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
                .Select(one => StructUtils.Stringify(one)).ToList();
            return texts.Count == 0 || texts.Contains(need.Val);
        }));
    }

    // An id is compared as text: the call or the record may hold it as a number.
    private static List<object?> IdForms(object? val)
    {
        var text = StructUtils.Stringify(val);
        if (text.Length != 0 && text.All(char.IsAsciiDigit))
        {
            return new List<object?> { new Dictionary<string, object?> { ["`$LIKE`"] = "^" + text + "$" } };
        }
        return 0 != (T.Number & StructUtils.Typify(val))
            ? new List<object?> { val, text } : new List<object?> { val };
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
                return parts[parts.Count - 1] is string last && last.StartsWith('{');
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
            // Select marks each child it reads, and the point is the shared config's.
            var argsPath = StructUtils.Clone(StructUtils.GetPath(point, StructUtils.Jt("args", kind)));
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
                var pname = Convert.ToString(part, System.Globalization.CultureInfo.InvariantCulture) ?? "";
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
