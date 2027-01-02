// The storage of a file that goes by a link, as the far end of an upload session at each
// URL, in the dialect that its links open.

using System.Globalization;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal sealed class SessionFar
{
    private static readonly Regex Range = new("\\Abytes ([0-9]+)-[0-9]+/([0-9]+)\\z");

    // An upload session: where it is, what each append gave it, and whether it is over.
    internal sealed class Held
    {
        internal readonly List<long> Took = new();
        internal volatile bool Done;
        internal volatile bool Gone;
        private readonly IncrementalHash _hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        private long _at;

        internal long At => Volatile.Read(ref _at);

        internal string Sum => At + " " + Convert.ToHexString(_hash.GetCurrentHash());

        internal void Add(byte[] piece, int kept)
        {
            _hash.AppendData(piece, 0, kept);
            Volatile.Write(ref _at, _at + kept);
        }
    }

    internal readonly string Dialect;
    internal readonly LinkSite Site;
    // How long a session says that its file is, where it does.
    internal int? Length;

    private readonly object _lock = new();
    private readonly Dictionary<string, Held> _sessions = new();
    // Of the nth append since the plan, the bytes that are kept, and what answers it instead.
    private readonly Dictionary<int, long> _keeps = new();
    private readonly Dictionary<int, LinkFar.Answer> _breaks = new();
    private int _appends;

    internal SessionFar(LinkSite site, string dialect)
    {
        Site = site;
        Dialect = dialect;
        site.Stores = To;
    }

    // The usual answers from here on. What the sessions have stays.
    internal SessionFar Plan()
    {
        lock (_lock)
        {
            Site.Plan();
            _appends = 0;
            _keeps.Clear();
            _breaks.Clear();
            return this;
        }
    }

    internal SessionFar Afresh()
    {
        lock (_lock)
        {
            _sessions.Clear();
        }
        return Plan();
    }

    internal SessionFar Keeps(int nth, long bytes)
    {
        lock (_lock)
        {
            _keeps[nth] = bytes;
            return this;
        }
    }

    internal SessionFar Breaks(int nth, LinkFar.Answer answer)
    {
        lock (_lock)
        {
            _breaks[nth] = answer;
            return this;
        }
    }

    // The session that the nth link opens.
    internal Held Session(int n)
    {
        lock (_lock)
        {
            return _sessions["/files/take?sig=" + Signature(n)];
        }
    }

    private void To(LinkFar.Req req)
    {
        Held? one;
        lock (_lock)
        {
            if (!_sessions.TryGetValue(req.Url, out one))
            {
                _sessions[req.Url] = one = new Held();
            }
        }
        if (one.Gone || "DELETE" == req.Method)
        {
            var status = one.Gone ? 404 : 204;
            one.Gone = true;
            req.Reply(status, Map(), "");
            return;
        }
        var part = Range.Match(req.Headers.GetValueOrDefault("content-range", ""));
        if (!part.Success && "PATCH" != req.Method)
        {
            Holds(req, one, 200);
            return;
        }
        var first = long.Parse(part.Success ? part.Groups[1].Value : req.Headers["upload-offset"], CultureInfo.InvariantCulture);
        long left;
        LinkFar.Answer? own;
        lock (_lock)
        {
            var nth = ++_appends;
            left = _keeps.GetValueOrDefault(nth, long.MaxValue);
            own = _breaks.GetValueOrDefault(nth);
        }
        if (first != one.At)
        {
            req.Reply(409, Map(), "");
            return;
        }
        Append(req, one, left);
        one.Took.Add(one.At - first);
        one.Done = part.Success ? part.Groups[2].Value == one.At.ToString(CultureInfo.InvariantCulture)
            : "?1" == req.Headers.GetValueOrDefault("upload-complete") &&
                req.Headers.GetValueOrDefault("content-length") == (one.At - first).ToString(CultureInfo.InvariantCulture);
        (own ?? (_ => Holds(req, one, 202)))(req);
    }

    private static void Append(LinkFar.Req req, Held one, long left)
    {
        try
        {
            for (var piece = req.Next(); piece != null; piece = req.Next())
            {
                var kept = (int)Math.Min(left, piece.Length);
                left -= kept;
                one.Add(piece, kept);
                LinkFar.Passed(one.At - kept, one.At);
            }
        }
        catch (IOException)
        {
            // What came of it is kept.
        }
    }

    private void Holds(LinkFar.Req req, Held one, int status)
    {
        var json = Map(("content-type", "application/json"));
        var answers = Dialect is "google" or "graph";
        if (one.Done && answers)
        {
            req.Reply(201, json, "{\"id\":\"far-1\",\"name\":\"take.bin\"}");
        }
        else if ("graph" == Dialect)
        {
            req.Reply(status, json, "{\"nextExpectedRanges\":[\"" + one.At + "-\"]}");
        }
        else if (answers)
        {
            req.Reply(308, 0 == one.At ? Map() : Map(("range", "bytes=0-" + (one.At - 1))), "");
        }
        else
        {
            req.Reply(204, Merged(Map(("upload-offset", one.At), ("tus-resumable", "1.0.0")),
                "ietf" == Dialect ? Map(("upload-complete", one.Done ? "?1" : "?0")) : null,
                Length == null ? null : Map(("upload-length", Length))), "");
        }
    }
}
