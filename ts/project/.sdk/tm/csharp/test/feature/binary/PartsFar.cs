// The far ends of a file that goes in numbered parts: the API of the uploads of one entity,
// by the facts that a case states for it, and the storage that their links lead to. Each
// request is held against what the model gives it.

using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Test.CorpusCase;
using static ProjectNameSdk.Test.PartsUploads;

namespace ProjectNameSdk.Test;

internal sealed class PartsFar
{
    // The answer to a request that was taken is lost, late, or cut short.
    internal static readonly LinkFar.Ends Lost = (_, _, _, _) =>
    {
    };

    internal static readonly LinkFar.Ends Late = (req, _, _, _) => req.Hold();

    internal static readonly LinkFar.Ends Short = (req, status, headers, body) =>
    {
        req.Begin(status, Merged(headers, Map(("content-length", body.Length + 10))));
        req.Send(body);
    };

    private static readonly byte[] Whole = Enumerable.Range(0, 90)
        .SelectMany(n => SHA256.HashData(Encoding.UTF8.GetBytes("block " + n))).Take(PartsSessionTest.Size).ToArray();

    // The largest file that the API keeps, beside its length and its digest.
    private const int Kept = 100000;

    private static readonly Dictionary<string, HashAlgorithmName> Hashes = new()
    {
        ["md5"] = HashAlgorithmName.MD5, ["sha1"] = HashAlgorithmName.SHA1,
        ["sha256"] = HashAlgorithmName.SHA256, ["sha512"] = HashAlgorithmName.SHA512,
    };

    private const RegexOptions AnyCase = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;

    private static readonly Regex Name = new("; name=\"([^\"]*)\"", AnyCase);
    private static readonly Regex FileName = new("; filename=\"([^\"]*)\"", AnyCase);
    private static readonly Regex Media = new("^content-type: *([^ \\r\\n]+)", AnyCase | RegexOptions.Multiline);

    // A part as it came: where in its file it is, and what a completion is to list of it.
    internal sealed record Piece(long Offset, long Size, byte[] Data, object? Entry);

    // An upload that the API has opened, with each part as often as it came.
    internal sealed class Upload
    {
        internal readonly string Id;
        internal readonly Dictionary<string, object?> Record;
        private readonly List<Piece> _came = new();
        private readonly IncrementalHash _hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        private long _total;
        internal volatile bool Gone;

        internal Upload(string id, Dictionary<string, object?> record) => (Id, Record) = (id, record);

        // The last version of each part, in the order of the file.
        internal List<Piece> Pieces()
        {
            lock (_came)
            {
                return _came.GroupBy(piece => piece.Offset).OrderBy(one => one.Key).Select(one => one.Last()).ToList();
            }
        }

        internal List<long> Sizes() => Pieces().Select(piece => piece.Size).ToList();

        internal long Size() => Sizes().Sum();

        internal byte[] File() => Pieces().SelectMany(piece => piece.Data).ToArray();

        // What came in all, as it came.
        internal string Sum()
        {
            lock (_came)
            {
                return _total + " " + Convert.ToHexString(_hash.GetCurrentHash());
            }
        }

        internal void Takes(byte[] bytes)
        {
            lock (_came)
            {
                _hash.AppendData(bytes);
                _total += bytes.Length;
                LinkFar.Passed(_total - bytes.Length, _total);
            }
        }

        internal void Put(Piece piece)
        {
            lock (_came)
            {
                _came.Add(piece);
            }
        }

        internal void Lose(long offset)
        {
            lock (_came)
            {
                _came.RemoveAll(piece => offset == piece.Offset);
            }
        }
    }

    // The operation that a request is of, with what it is given by the model's names.
    private sealed record Meant(string Role, Dictionary<string, object?> Op, Dictionary<string, object?> Point,
        Dictionary<string, object?> Args);

    // What a link is for: an upload, what it was asked for with, and the record it came in.
    private sealed record Lead(Upload Upload, Dictionary<string, object?> Args, Dictionary<string, object?> Record);

    private readonly PartsSite _site;
    private readonly object _lock = new();
    private readonly List<Upload> _uploads = new();
    private readonly Dictionary<string, Lead> _leads = new();
    private int _parts;
    // What came since the plan, and what it has the ends do with the nth request of a kind.
    private readonly List<LinkFar.Req> _all = new();
    private readonly Dictionary<(string Role, int Nth), Func<LinkFar.Answer, LinkFar.Answer>> _rules = new();
    // The name and the type of each file in a form.
    private readonly List<(string Name, string? Type)> _names = new();

    internal PartsFar(PartsSite site) => _site = site;

    // No run of these bytes comes twice, so a part says itself where it stands.
    internal static byte[] Tape(long size = PartsSessionTest.Size) => Whole[..(int)size];

    internal void Plan()
    {
        lock (_lock)
        {
            _all.Clear();
            _rules.Clear();
            _names.Clear();
        }
    }

    // What is done with the nth request of a kind in place of the usual.
    internal void Rule(string role, int nth, Func<LinkFar.Answer, LinkFar.Answer> own)
    {
        lock (_lock)
        {
            _rules[(role, nth)] = own;
        }
    }

    internal static Func<LinkFar.Answer, LinkFar.Answer> Ending(LinkFar.Ends how) => usual => req =>
    {
        req.Ends = how;
        usual(req);
    };

    // The API loses a part of its last upload before it answers.
    internal Func<LinkFar.Answer, LinkFar.Answer> Dropping(int index) => usual => req =>
    {
        Last().Lose(index * _site.Part);
        usual(req);
    };

    internal List<Upload> Uploads()
    {
        lock (_lock)
        {
            return _uploads.ToList();
        }
    }

    internal Upload Last() => Uploads()[^1];

    // The requests so far, but for those that ask for a link.
    internal List<LinkFar.Req> Requests()
    {
        lock (_lock)
        {
            return _all.Where(req => "ask" != req.Role).ToList();
        }
    }

    internal List<(string Name, string? Type)> Names()
    {
        lock (_lock)
        {
            return _names.ToList();
        }
    }

    // Counts a request of a kind, which the case may answer or end.
    private void Ruled(LinkFar.Req req, string role, LinkFar.Answer usual)
    {
        Func<LinkFar.Answer, LinkFar.Answer>? own;
        lock (_lock)
        {
            req.Role = role;
            _all.Add(req);
            own = _rules.GetValueOrDefault((role, _all.Count(one => role == one.Role)));
        }
        (own?.Invoke(usual) ?? usual)(req);
    }

    // The API: a part, or the link that its bytes are to go to, and what is beside the parts.
    internal void Hand(LinkFar.Req req)
    {
        var meant = MeantBy(req, Members(req));
        if (meant == null)
        {
            _site.Net.Wrong(req.Method + " " + req.Url + " is no request of this upload's");
            req.Reply(404, Map(), "");
            return;
        }
        var asks = "part" == meant.Role && "link".Equals(_site.Kind()["bytes"]);
        Ruled(req, asks ? "ask" : meant.Role, at => Taken(at, meant));
    }

    // The storage, which takes the bytes of a part at the link that it was asked for.
    internal void Store(LinkFar.Req req)
    {
        Lead? lead;
        lock (_lock)
        {
            lead = _leads.GetValueOrDefault(req.Url);
        }
        if (lead == null)
        {
            _site.Net.Wrong("no link leads to " + req.Url);
            req.Reply(404, Map(), "");
            return;
        }
        Ruled(req, "part", at => at.Reply(200, Keep(lead.Upload, lead.Args, Arrived(at, lead.Upload, null), lead.Record), ""));
    }

    // What a request has in a form or as JSON, by name.
    private Dictionary<string, object?> Members(LinkFar.Req req)
    {
        var media = req.Headers.GetValueOrDefault("content-type", "");
        var json = media.StartsWith("application/json", StringComparison.Ordinal);
        if (!json && !media.StartsWith("multipart/", StringComparison.Ordinal))
        {
            return new();
        }
        req.Read();
        if (json)
        {
            return Merged(SdkUtility.JsonOrNull(Encoding.UTF8.GetString(req.Body)));
        }
        var made = new Dictionary<string, object?>();
        var mark = "--" + media.Split("boundary=")[1].Split(';')[0].Replace("\"", "");
        foreach (var part in req.Text.Split(mark)[1..^1])
        {
            var at = part.IndexOf("\r\n\r\n", StringComparison.Ordinal);
            var head = part[..at];
            if (Name.Match(head) is { Success: true } name)
            {
                made[name.Groups[1].Value] = part[(at + 4)..^2];
            }
            if (FileName.Match(head) is { Success: true } file)
            {
                lock (_lock)
                {
                    _names.Add((file.Groups[1].Value, Media.Match(head) is { Success: true } type ? type.Groups[1].Value : null));
                }
            }
        }
        return made;
    }

    // The operation that a request is of: the one whose endpoint asks for the most of what it
    // is given, and that of a part before the plain load that it can share one with.
    private Meant? MeantBy(LinkFar.Req req, Dictionary<string, object?> sent)
    {
        Meant? found = null;
        var most = -1;
        foreach (var role in new[] { "part", "complete", "abort", "held", "open", "load" })
        {
            var op = MapOf(_site.Facts(), role);
            if (0 == op.Count && role is not ("open" or "load"))
            {
                continue;
            }
            op = 0 < op.Count ? op : Map(("op", "open" == role ? "create" : role));
            foreach (var point in PointsOf(_site.Entity, op))
            {
                var asks = PartsApi.Asks(point);
                if (Given(point, req, sent) is { } args && most < asks.Count &&
                    asks.All(name => args.GetValueOrDefault((string)name!) != null))
                {
                    found = new Meant(role, op, point, args);
                    most = asks.Count;
                }
            }
        }
        return found;
    }

    // What a request gives an endpoint, or null where it is another's.
    private static Dictionary<string, object?>? Given(Dictionary<string, object?> point, LinkFar.Req req,
        Dictionary<string, object?> sent)
    {
        var at = req.Url.Split('?', 2);
        var path = at[0][1..].Split('/');
        var parts = ListOf(point.GetValueOrDefault("parts"));
        if (!req.Method.Equals(point.GetValueOrDefault("method")) || path.Length != parts.Count)
        {
            return null;
        }
        var made = Merged(sent);
        for (var i = 0; i < path.Length; i++)
        {
            var part = (string)parts[i]!;
            var has = Uri.UnescapeDataString(path[i]);
            if (part.StartsWith('{'))
            {
                made[part[1..^1]] = has;
            }
            else if (part != has)
            {
                return null;
            }
        }
        var query = PartsApi.Searched(at.Length < 2 ? "" : at[1]);
        foreach (var kind in new[] { "query", "header" })
        {
            foreach (var arg in ListOf(MapOf(point, "args").GetValueOrDefault(kind)))
            {
                var name = (string)Member(arg, "name")!;
                var wire = PartsApi.WireOf(arg!, name);
                var value = "query" == kind ? query.GetValueOrDefault(wire) : req.Headers.GetValueOrDefault(wire.ToLowerInvariant());
                if (value != null)
                {
                    made[name] = value;
                }
            }
        }
        return made;
    }

    private void Agrees(string name, string role, Dictionary<string, object?> args, object? want)
    {
        if (Written(want) != Written(args.GetValueOrDefault(name)))
        {
            _site.Net.Wrong("the " + name + " of a " + role + " is " + Text(args.GetValueOrDefault(name)) + ", not " + Text(want));
        }
    }

    // Holds what the model's braces stand for in an operation against what it was given.
    private void Stands(string role, Dictionary<string, object?> op, Dictionary<string, object?> args,
        Dictionary<string, object?> values)
    {
        foreach (var (name, text) in MapOf(op, "fields").Where(one => ((string)one.Value!).Contains('{')))
        {
            Agrees(name, role, args, ValueOf((string)text!, values, null));
        }
    }

    private static void Says(LinkFar.Req req, Meant meant, object? record, Dictionary<string, object?>? headers = null) =>
        LinkSite.Said(req, meant.Point, record, headers ?? Map());

    // An open upload is named by a value that begins with its key.
    private Upload? Named(Dictionary<string, object?> args) => Uploads().Find(one => !one.Gone &&
        args.Values.Select(Written).Any(value => one.Id == value || value.StartsWith(one.Id + "-", StringComparison.Ordinal)));

    private void Taken(LinkFar.Req req, Meant meant)
    {
        if ("open" == meant.Role)
        {
            Says(req, meant, Merged(Opened().Record, _site.Tells.GetValueOrDefault(meant.Role)));
            return;
        }
        if (Named(meant.Args) is not { } upload)
        {
            req.Reply(404, Map(("content-type", "application/json")), "{\"reason\":\"no such upload\"}");
            return;
        }
        var opening = _site.Opening;
        foreach (var name in (meant.Op.GetValueOrDefault("args") is List<object?> args ? args : ArgumentsFor(_site.Entity, meant.Role))
            .Cast<string>().Where(name => opening.GetValueOrDefault(name) != null))
        {
            Agrees(name, meant.Role, meant.Args, opening[name]);
        }
        switch (meant.Role)
        {
            case "part":
                Part(req, meant, upload);
                break;
            case "complete":
                Complete(req, meant, upload);
                break;
            case "held":
                Says(req, meant, Listed(upload));
                break;
            case "load":
                // The record has what opened the upload, but not what the path says already.
                var told = opening.Where(one => !ListOf(meant.Point.GetValueOrDefault("parts")).Contains("{" + one.Key + "}"))
                    .ToDictionary(one => one.Key, one => one.Value);
                Says(req, meant, Merged(told, upload.Record, _site.Tells.GetValueOrDefault(meant.Role)));
                break;
            default:
                upload.Gone = true;
                Says(req, meant, upload.Record);
                break;
        }
    }

    private Upload Opened()
    {
        lock (_lock)
        {
            var id = "up-" + (1 + _uploads.Count);
            _uploads.Add(new Upload(id, RecordOf(_site.Entity, Map(("file", Map(("part", _site.Part)))), id, null)));
            return _uploads[^1];
        }
    }

    private void Part(LinkFar.Req req, Meant meant, Upload upload)
    {
        var n = Interlocked.Increment(ref _parts);
        var kind = _site.Kind();
        var own = kind["complete"] is false && kind["apart"] is false;
        var record = Merged(own ? upload.Record : Map(("id", "part-" + n)), _site.More);
        foreach (var path in TextsOf(MapOf(_site.Facts(), "complete").GetValueOrDefault("item"))
            .Where(path => "id" != path && !path.Contains('{') && !path.Contains(':')))
        {
            TestRunner.Place(record, path, "value-" + n, true);
        }
        if ("link".Equals(kind["bytes"]))
        {
            var to = "/parts/" + n + "?sig=" + Signature(n);
            lock (_lock)
            {
                _leads[to] = new Lead(upload, meant.Args, Merged(record));
            }
            PartsApi.Linked(_site.Entity, record, meant.Point["links"], _site.Net.Far + to);
            Says(req, meant, record);
            return;
        }
        var form = "raw".Equals(kind["bytes"]) ? null
            : (string)meant.Args[(string)MapOf(meant.Op, "bytes")["field"]!]!;
        Says(req, meant, record, Keep(upload, meant.Args, Arrived(req, upload, form), record));
    }

    // The bytes of a part: how many, those of a small file, and what each hash makes of them.
    private sealed record Came(long Size, byte[] Data, Dictionary<string, object?> Hashes);

    // Those that a form has come as its text.
    private Came Arrived(LinkFar.Req req, Upload upload, string? form)
    {
        var hashes = Hashes.ToDictionary(one => one.Key, one => IncrementalHash.CreateHash(one.Value));
        var kept = new MemoryStream();
        var size = 0L;
        void Take(byte[] piece)
        {
            size += piece.Length;
            foreach (var hash in hashes.Values)
            {
                hash.AppendData(piece);
            }
            upload.Takes(piece);
            if (_site.Size <= Kept)
            {
                kept.Write(piece);
            }
        }
        if (form == null)
        {
            req.Read(Take);
        }
        else
        {
            Take(Encoding.Latin1.GetBytes(form));
        }
        return new Came(size, kept.ToArray(), Hashed(hashes));
    }

    // What the braces of each hash stand for, in both of its forms.
    private static Dictionary<string, object?> Hashed(Dictionary<string, IncrementalHash> hashes)
    {
        var made = new Dictionary<string, object?>();
        foreach (var (name, hash) in hashes)
        {
            using (hash)
            {
                var is_ = hash.GetHashAndReset();
                made[name] = Convert.ToBase64String(is_);
                made[name + ":hex"] = Convert.ToHexString(is_).ToLowerInvariant();
            }
        }
        return made;
    }

    // Holds what a request states of its bytes against them. Gives the headers that the
    // completion is to list.
    private Dictionary<string, object?> Keep(Upload upload, Dictionary<string, object?> args, Came came,
        Dictionary<string, object?> record)
    {
        var item = MapOf(_site.Facts(), "complete").GetValueOrDefault("item");
        var offset = _site.Size <= Kept && 0 < came.Size ? Whole.AsSpan().IndexOf(came.Data) : upload.Size();
        if (offset < 0)
        {
            _site.Net.Wrong(came.Size + " bytes of a part are none of the file's");
            return new();
        }
        var number = First(_site.Entity) + offset / _site.Part;
        var values = Merged(Map(("number", number), ("offset", offset), ("size", came.Size),
            ("range", "bytes " + offset + "-" + (offset + came.Size - 1) + "/" + _site.Size)), came.Hashes);
        Stands("part", MapOf(_site.Facts(), "part"), args, values);
        var tags = TextsOf(item).Where(path => path.StartsWith("header:", StringComparison.Ordinal))
            .ToDictionary(path => path[7..], _ => (object?)("\"tag-" + number + "\""));
        object? Told(object? path) => ((string)path!).StartsWith("header:", StringComparison.Ordinal)
            ? tags[((string)path)[7..]] : ValueOf((string)path, values, record);
        upload.Put(new Piece(offset, came.Size, came.Data, item == null ? record : item is string ? Told(item)
            : Merged(item).ToDictionary(one => one.Key, one => Told(one.Value))));
        return tags;
    }

    // The API lists its parts in records of its own, with their tags bare of quotes, and
    // without what is null. It gives the number of each only where no completion lists them.
    private List<object?> Listed(Upload upload) => upload.Pieces().Select(piece =>
    {
        var entry = _site.Kind()["list"] is false ? Map(("no", First(_site.Entity) + piece.Offset / _site.Part))
            : piece.Entry as Dictionary<string, object?> ?? Map(("tag", piece.Entry));
        return PartsApi.Unquoted(entry.Where(one => one.Value != null).ToDictionary(one => one.Key, one => one.Value));
    }).ToList();

    private void Complete(LinkFar.Req req, Meant meant, Upload upload)
    {
        var entries = upload.Pieces().Select(piece => piece.Entry).ToList();
        if (upload.Size() != _site.Size || (meant.Op.GetValueOrDefault("list") is string list &&
            !Same(entries, meant.Args.GetValueOrDefault(list))))
        {
            req.Reply(400, Map(("content-type", "application/json")), "{\"reason\":\"not every part is here\"}");
            return;
        }
        if (_site.Size <= Kept)
        {
            var hashes = Hashes.ToDictionary(one => one.Key, one => IncrementalHash.CreateHash(one.Value));
            foreach (var hash in hashes.Values)
            {
                hash.AppendData(upload.File());
            }
            Stands("complete", meant.Op, meant.Args, Merged(Map(("size", _site.Size)), Hashed(hashes)));
        }
        Says(req, meant, Merged(meant.Op.GetValueOrDefault("entity") is string entity
            ? Map((KeyOf(entity).Field, "made-" + upload.Id)) : upload.Record, Map(("title", "finished"))));
    }
}
