// The transport of a shared case: what it holds each request against, and how it
// answers it.

using System.Text;
using System.Text.RegularExpressions;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal abstract class CorpusWire
{
    private static readonly string[] TransportHeaders =
        { "accept", "accept-encoding", "connection", "content-length", "host", "user-agent" };

    // The client's own secrets, and what the signature of every link begins with.
    internal const string Canary = "canary-t7Yh3Kq9";
    internal const string Key = "cred-t5Rw8Zp1";
    internal const string Secret = "cred-u6Sx9Aq2";
    internal const string Cookie = "sid-w5Nc8Jd2";
    internal static readonly List<object?> Own =
        new() { Key, Secret, Convert.ToBase64String(Encoding.UTF8.GetBytes(Key + ":" + Secret)), Cookie };
    internal static readonly string Stem = Signature(0)[..^1];

    protected readonly Dictionary<string, object?> Case;

    // What of the client's own the API was sent first, as it is then to be each time.
    private List<object?>? _own;
    // What a step has yet to send, and the number of the step and of its request. An
    // attempt that its call has given up on may go on beside the next.
    protected List<object?> Wire = new();
    protected int Step;
    protected int Request;
    protected readonly StringBuilder Lines = new();
    protected readonly List<string> Found = new();

    protected CorpusWire(Dictionary<string, object?> held) => Case = held;

    // Holds a request against the one expected, and says whether it leaves the API's origin.
    protected abstract bool Check(Dictionary<string, object?> want, Got got);

    protected abstract Dictionary<string, object?> Reply(Dictionary<string, object?> req, Dictionary<string, object?> res,
        Got got);

    protected void Note(string kind, IEnumerable<string> whats)
    {
        lock (Found)
        {
            Found.AddRange(whats.Select(what => kind + ": step " + Step + " request " + Request + ": " + what));
        }
    }

    // Holds what a request carries against the case. A bare one has nothing of the client's,
    // and no header that neither the case names nor a transport adds.
    private void CheckCarried(Dictionary<string, object?> want, Got got, bool bare)
    {
        Note("wire", Differs(got.Headers, MapOf(want, "headers"), "its header"));
        var length = got.Body.Length.ToString();
        Note("wire", Differs(got.Headers.GetValueOrDefault("content-length", length), length, "its length"));
        var all = got.Url + "\n" + Text(got.Headers) + "\n" + Encoding.Latin1.GetString(got.Body);
        Note("wire", Misses(all, want.GetValueOrDefault("has"), want.GetValueOrDefault("lacks"), "it"));
        var secrets = Own.Append(Canary).ToList();
        if (!bare)
        {
            var own = secrets.Where(one => all.Contains((string)one!)).ToList();
            _own ??= own;
            Note("wire", Differs(got.Headers, Map(("x-canary", Canary)), "its header"));
            Note("wire", Text(own) == Text(_own) ? new List<string>()
                : new List<string> { "it has of the client " + Text(own) + ", not " + Text(_own) });
            return;
        }
        var named = TransportHeaders.Concat(MapOf(want, "headers").Keys).ToList();
        Note("bare", got.Headers.Keys.Where(name => !named.Contains(name))
            .Select(name => "it has a header that no one stated: " + name));
        Note("bare", Misses(all, null, secrets, "it"));
    }

    // The transport of a case: holds each request against the next one expected, and answers it.
    protected object? Answer(string url, Dictionary<string, object?> def)
    {
        Dictionary<string, object?>? next;
        lock (Found)
        {
            Request++;
            next = Wire.FirstOrDefault() as Dictionary<string, object?>;
            Wire = Wire.Skip(1).ToList();
        }
        var headers = MapOf(def, "headers").ToDictionary(one => one.Key.ToLowerInvariant(),
            one => (object?)SdkUtility.HeaderText(one.Key, one.Value));
        var got = new Got(url, (def.GetValueOrDefault("method") as string ?? "GET").ToUpperInvariant(), headers,
            Sent(def.GetValueOrDefault("body")));
        if ("bare".Equals(Case.GetValueOrDefault("control")))
        {
            headers["x-added"] = Canary;
        }
        if (next == null)
        {
            Note("wire", new[] { "it is one more than the case has: " + got.Method + " " + url });
            throw new InvalidOperationException("the case answers no such request");
        }
        var req = MapOf(next, "req");
        var res = MapOf(next, "res");
        var bare = Sure(() =>
        {
            var leaves = Check(req, got);
            CheckCarried(req, got, leaves);
            return leaves;
        });
        // A late answer comes to no call that has been given up on.
        if (res.GetValueOrDefault("delay") is { } delay)
        {
            var signal = def.GetValueOrDefault("signal") as CancellationToken? ?? CancellationToken.None;
            if (signal.WaitHandle.WaitOne((int)Count(delay)))
            {
                throw new OperationCanceledException("the call was given up on");
            }
        }
        if (res.GetValueOrDefault("lost") is true)
        {
            throw new InvalidOperationException("the connection was lost");
        }
        return Sure(() =>
        {
            var said = Reply(req, res, got);
            return Answered(said, BytesOf(Case, said.GetValueOrDefault("body")), bare);
        });
    }

    // A fault of the runner's own, which an SDK would take for a lost request.
    private T Sure<T>(Func<T> run)
    {
        try
        {
            return run();
        }
        catch (Exception err)
        {
            Note("wire", new[] { "the runner failed: " + Quoted(err) });
            throw;
        }
    }

    private static byte[] Sent(object? body)
    {
        if (body is not Stream stream)
        {
            return body as byte[] ?? Encoding.UTF8.GetBytes(body as string ?? "");
        }
        using var held = new MemoryStream();
        stream.CopyTo(held);
        return held.ToArray();
    }

    // The transport reads what the API answers as text, and hands on any other body unread.
    private static Dictionary<string, object?> Answered(Dictionary<string, object?> said, byte[] body, bool bare)
    {
        var status = said.GetValueOrDefault("status") is { } stated ? (int)Count(stated) : 200;
        var headers = MapOf(said, "headers").ToDictionary(one => one.Key.ToLowerInvariant(),
            one => (object?)SdkUtility.HeaderText(one.Key, one.Value));
        var made = Map(("status", status), ("statusText", 200 == status ? "OK" : "Status " + status), ("headers", headers),
            ("body", null));
        var json = (headers.GetValueOrDefault("content-type") as string ?? "").Contains("json");
        if (0 < body.Length && (bare || (!json && status < 300)))
        {
            made["body"] = new MemoryStream(body);
        }
        else if (0 < body.Length)
        {
            var text = Encoding.UTF8.GetString(body);
            var read = SdkUtility.JsonOrNull(text);
            made["body"] = text;
            made["json"] = (Func<object?>)(() => read);
            made["unreadable"] = read == null;
        }
        return made;
    }
}
