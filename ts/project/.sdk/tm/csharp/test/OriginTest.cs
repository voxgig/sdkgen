// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

using System.Collections.ObjectModel;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.ExceptionServices;
using System.Text;

using Voxgig.Struct;
using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test;

public record OriginArrival(string Where, string Host, string Method, string Path,
    Dictionary<string, string> Headers, string Body);

// Two loopback listeners: the API, and one reached by two names, a server a
// point declares and another host.
public sealed class OriginListeners : IDisposable
{
    public readonly string ApiBase;
    public readonly string Declared;
    public readonly string OtherHost;
    private readonly List<OriginArrival> _arrivals = new();
    private readonly TcpListener _api = new(IPAddress.Loopback, 0);
    private readonly TcpListener _other = new(IPAddress.Loopback, 0);

    public OriginListeners()
    {
        _api.Start();
        _other.Start();
        ApiBase = "http://127.0.0.1:" + ((IPEndPoint)_api.LocalEndpoint).Port;
        var port = ((IPEndPoint)_other.LocalEndpoint).Port;
        Declared = "http://127.0.0.1:" + port;
        OtherHost = "http://localhost:" + port;
        Task.Run(() => Serve(_api, "api"));
        Task.Run(() => Serve(_other, "other"));
    }

    public void Dispose()
    {
        _api.Stop();
        _other.Stop();
    }

    public void Clear()
    {
        lock (_arrivals)
        {
            _arrivals.Clear();
        }
    }

    public List<OriginArrival> At(string where)
    {
        lock (_arrivals)
        {
            return _arrivals.Where(a => where == a.Where).ToList();
        }
    }

    public List<OriginArrival> All()
    {
        lock (_arrivals)
        {
            return _arrivals.ToList();
        }
    }

    private void Serve(TcpListener listener, string where)
    {
        while (true)
        {
            TcpClient conn;
            try
            {
                conn = listener.AcceptTcpClient();
            }
            catch (Exception)
            {
                return;
            }
            Task.Run(() =>
            {
                using (conn)
                {
                    try
                    {
                        Handle(conn.GetStream(), where);
                    }
                    catch (IOException)
                    {
                    }
                    catch (ObjectDisposedException)
                    {
                    }
                }
            });
        }
    }

    private static string Line(Stream stream)
    {
        var bytes = new List<byte>();
        while (true)
        {
            var b = stream.ReadByte();
            if (b < 0)
            {
                throw new IOException("the client went before its request was whole");
            }
            if (b == '\n')
            {
                break;
            }
            if (b != '\r')
            {
                bytes.Add((byte)b);
            }
        }
        return Encoding.Latin1.GetString(bytes.ToArray());
    }

    private static byte[] Exactly(Stream stream, int n)
    {
        var buf = new byte[n];
        for (var got = 0; got < n;)
        {
            var read = stream.Read(buf, got, n - got);
            if (read <= 0)
            {
                break;
            }
            got += read;
        }
        return buf;
    }

    private void Handle(Stream stream, string where)
    {
        var first = Line(stream).Split(' ');
        var headers = new Dictionary<string, string>();
        for (var line = Line(stream); "" != line; line = Line(stream))
        {
            var colon = line.IndexOf(':');
            if (colon <= 0)
            {
                continue;
            }
            var name = line.Substring(0, colon).Trim().ToLowerInvariant();
            var value = line.Substring(colon + 1).Trim();
            headers[name] = headers.TryGetValue(name, out var held) ? held + ", " + value : value;
        }
        var body = new MemoryStream();
        if ("chunked" == headers.GetValueOrDefault("transfer-encoding"))
        {
            for (var size = Convert.ToInt32(Line(stream), 16); 0 < size; size = Convert.ToInt32(Line(stream), 16))
            {
                body.Write(Exactly(stream, size));
                Line(stream);
            }
            Line(stream);
        }
        else if (int.TryParse(headers.GetValueOrDefault("content-length"), out var length))
        {
            body.Write(Exactly(stream, length));
        }
        var method = first[0];
        var path = (1 < first.Length ? first[1] : "").Split('?')[0];
        lock (_arrivals)
        {
            _arrivals.Add(new OriginArrival(where, headers.GetValueOrDefault("host") ?? "", method, path,
                headers, Encoding.UTF8.GetString(body.ToArray())));
        }

        // An operation's path is the SDK's own, so a call names its redirect in a header.
        var route = headers.GetValueOrDefault("x-origin-route") ?? "";
        var location = "api" == where
            ? ("/up" == path || "declared" == route ? Declared + "/landed"
                : "/up-other" == path || "elsewhere" == route ? OtherHost + "/landed"
                : "/signed" == path ? OtherHost + OriginTest.Signed : null)
            : ("/hop" == path ? OtherHost + "/landed" : "/hop-same" == path ? "/landed" : null);
        if (null != location)
        {
            Answer(stream, "api" == where ? 307 : 302, "location: " + location + "\r\n", Array.Empty<byte>());
            return;
        }
        var named = "/created" == path ? "location: " + OtherHost + OriginTest.Signed + "\r\n" : "";
        Answer(stream, "/denied" == path ? 403 : "" != named ? 201 : 200, "content-type: application/json\r\n" + named,
            "HEAD" == method ? Array.Empty<byte>() : Encoding.UTF8.GetBytes("{}"));
    }

    private static void Answer(Stream stream, int status, string extra, byte[] body)
    {
        var head = Encoding.ASCII.GetBytes("HTTP/1.1 " + status + " X\r\n" + extra +
            "content-length: " + body.Length + "\r\nconnection: close\r\n\r\n");
        stream.Write(head, 0, head.Length);
        stream.Write(body, 0, body.Length);
        stream.Flush();
    }
}

public class OriginTest : IClassFixture<OriginListeners>
{
    private const string Key = "APIKEY-canary-k4f8w2";
    private const string Bearer = "BEARER-canary-b7d2x5";
    private const string Opt = "OPTION-canary-o5h3j7";
    private const string Cookie = "COOKIE-canary-c2m8l6";
    private const string Stated = "STATED-canary-l1k5m3";
    private const string Secret = "SECRET-canary-s9p4v1";
    private const string CapSig = "CAPSIG-p9o8i7u6y5";
    private const string CapKey = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request";
    private const string CapToken = "captok-7";
    // As a store signs a download, plain values beside the secret ones.
    internal static readonly string Signed = "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential=" +
        Uri.EscapeDataString(CapKey) + "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" +
        CapToken + "&X-Amz-Signature=" + CapSig + "&response-content-type=application%2Foctet-stream" +
        "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav";
    // Under a name no scheme places its credential in.
    private const string Crumb = "origin-probe=" + Cookie;

    private readonly OriginListeners _at;

    public OriginTest(OriginListeners at)
    {
        _at = at;
    }

    private static Dictionary<string, object?> Map(params object?[] kv)
    {
        var out_ = new Dictionary<string, object?>();
        for (var i = 0; i + 1 < kv.Length; i += 2)
        {
            out_[(string)kv[i]!] = kv[i + 1];
        }
        return out_;
    }

    private static Dictionary<string, object?> Off() => Map("active", false);

    private static ProjectNameSDK Sdk(Dictionary<string, object?> opts) =>
        new(TestRunner.AtPath(TestRunner.Keyed(opts) ?? TestRunner.Signed(opts)));

    // Whether this SDK's credential is itself a header named Cookie, which the
    // API is then sent in place of the options'.
    private static bool Replaced()
    {
        var keyed = TestRunner.Keyed(TestRunner.Credential(Key, Secret));
        var auth = null == keyed ? null : StructUtils.GetProp(TestRunner.SchemeOf(keyed), "auth");
        return StructUtils.GetProp(auth, "in") is not ("query" or "cookie")
            && string.Equals("cookie", StructUtils.GetProp(auth, "name") as string, StringComparison.OrdinalIgnoreCase);
    }

    // A live client of the API listener, its credential placed where this SDK
    // places one, beside a header and a cookie set as options.
    private ProjectNameSDK Client(Dictionary<string, object?>? extra)
    {
        var opts = TestRunner.Credential(Key, Secret);
        opts["base"] = _at.ApiBase;
        opts["headers"] = Map("x-opt", Opt, "cookie", Crumb);
        foreach (var kv in extra ?? new Dictionary<string, object?>())
        {
            opts[kv.Key] = kv.Value;
        }
        return Sdk(opts);
    }

    private static Context Ctx(ProjectNameSDK client, Dictionary<string, object?>? point)
    {
        var ctxmap = Map("opname", "load");
        if (null != point)
        {
            ctxmap["point"] = point;
        }
        return client.GetUtility().MakeContext(ctxmap, client.GetRootCtx());
    }

    // What the client masks in every call.
    private static List<string> Kept(ProjectNameSDK client) => client.GetRootCtx().CleanCfg!.Values;

    private static Dictionary<string, object?> Servers(params string[] urls) =>
        Map("servers", urls.Select(url => (object?)Map("url", url)).ToList());

    private static int Status(object? res) =>
        StructUtils.GetProp(res, "status") is IConvertible status ? Convert.ToInt32(status) : -1;

    private static Dictionary<string, object?> StatedHeaders() =>
        Map("Content-Type", "application/octet-stream", "Range", "bytes=0-9");

    // --- apiOrigin -------------------------------------------------------------

    [Fact]
    public void TheBaseAServerThePointDeclaresAndALinksOriginAreTheApis()
    {
        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Map("base", "https://api.example.test/v1")));
        var none = Ctx(client, null);
        foreach (var url in new[] { "https://api.example.test/v2/x", "https://API.example.test",
            "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d" })
        {
            Assert.True(SdkUtility.ApiOrigin(none, url), url);
        }

        var pointed = Ctx(client, Servers("https://upload.example.test/api/2.0", "https://{region}.example.test"));
        Assert.True(SdkUtility.ApiOrigin(pointed, "https://upload.example.test/v1/x"));

        var link = Map("origins", new List<object?> { "https://files.example.test" });
        Assert.True(SdkUtility.ApiOrigin(none, "https://files.example.test/a/b", link));
    }

    [Fact]
    public void AnInternationalHostIsOneOriginInEitherOfItsForms()
    {
        foreach (var (held, asked) in new[] { ("b\u00fccher", "xn--bcher-kva"), ("xn--bcher-kva", "B\u00dcCHER") })
        {
            var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Map("base", "https://" + held + ".example.test/v1")));
            Assert.True(SdkUtility.ApiOrigin(Ctx(client, null), "https://" + asked + ".example.test/f"), asked);
            Assert.True(SdkUtility.SameOrigin(new Uri("https://" + held + ".example.test"),
                new Uri("https://" + asked + ".example.test:443/f")), asked);
        }
    }

    [Fact]
    public void AnotherPointsServerAnotherHostAndAnUnreadableUrlAreNot()
    {
        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Map("base", "https://api.example.test/v1")));
        var none = Ctx(client, null);
        foreach (var url in new object?[] { "http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
            "https://upload.example.test/v1/x", "https://example.test/v1", "https://api.example.test.evil.test/v1",
            "https://user:pw@api.example.test.evil.test/", "//api.example.test/x", "/v1/x", "v1/x", "",
            "not a url", "file:///etc/passwd", 42, null })
        {
            Assert.False(SdkUtility.ApiOrigin(none, url), url?.ToString());
        }

        var pointed = Ctx(client, Servers("https://upload.example.test/api/2.0", "https://{region}.example.test"));
        Assert.False(SdkUtility.ApiOrigin(Ctx(client, Servers()), "https://upload.example.test/v1/x"),
            "another point's server");
        Assert.False(SdkUtility.ApiOrigin(pointed, "http://upload.example.test/v1/x"));
        Assert.False(SdkUtility.ApiOrigin(pointed, "https://eu.example.test/x"), "a server still naming a variable");

        Assert.False(SdkUtility.ApiOrigin(none, "https://files.example.test/a",
            Map("origins", new List<object?>())));
        Assert.False(SdkUtility.ApiOrigin(none, "https://files.example.test:444/a",
            Map("origins", new List<object?> { "https://files.example.test" })));

        var local = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Map("base", _at.Declared)));
        Assert.True(SdkUtility.ApiOrigin(Ctx(local, null), _at.Declared + "/x"));
        Assert.False(SdkUtility.ApiOrigin(Ctx(local, null), _at.OtherHost + "/x"),
            "127.0.0.1 and localhost are two origins");
    }

    // --- the bare request -------------------------------------------------------

    [Fact]
    public void ABareRequestToAnotherOriginIsSentNothingOfTheClients()
    {
        _at.Clear();
        var client = Client(null);
        var ctx = Ctx(client, null);

        // The control: the API is sent the options' header and cookie, and the
        // credential where this SDK places one.
        var prepared = client.Prepare(Map("path", "/ok"));
        var canaries = new List<string> { Key, Opt, Cookie };
        foreach (var value in ((Dictionary<string, object?>)prepared["headers"]!).Values)
        {
            if (value is string text && ctx.Utility!.CleanSecret(ctx, "x-probe", text))
            {
                canaries.Add(text);
            }
        }
        Assert.Equal(200, Status(ctx.Utility!.Fetcher(ctx, (string)prepared["url"]!, prepared)));
        var control = _at.At("api")[0];
        Assert.Equal(Opt, control.Headers.GetValueOrDefault("x-opt"));
        Assert.Contains(Replaced() ? "" : Crumb, control.Headers.GetValueOrDefault("cookie") ?? "");
        foreach (var canary in canaries.Skip(3))
        {
            Assert.True(control.Headers.ContainsValue(canary), "the API was not sent " + canary);
        }

        foreach (var method in new[] { "GET", "HEAD", "PUT" })
        {
            var spec = Map("method", method, "headers", StatedHeaders());
            if ("PUT" == method)
            {
                spec["body"] = "BYTES";
            }
            Assert.Equal(403, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/denied", spec)));
        }

        var away = _at.At("other");
        Assert.Equal(3, away.Count);
        foreach (var a in away)
        {
            Assert.Equal("application/octet-stream", a.Headers.GetValueOrDefault("content-type"));
            Assert.Equal("bytes=0-9", a.Headers.GetValueOrDefault("range"));
            Assert.NotEqual("PROJECTUSERAGENT", a.Headers.GetValueOrDefault("user-agent"));
            foreach (var name in new[] { "authorization", "cookie", "x-opt", "x-api-key" })
            {
                Assert.True(!a.Headers.ContainsKey(name), a.Method + " " + name);
            }
            foreach (var canary in canaries)
            {
                Assert.False(string.Join("\n", a.Headers).Contains(canary) || a.Path.Contains(canary),
                    a.Method + " carries " + canary);
            }
        }
    }

    [Fact]
    public void ACredentialTheLinkStatesIsSentAsStatedAndMaskedFromThenOn()
    {
        _at.Clear();
        var ctx = Ctx(Client(Map("auth", Off())), null);
        Assert.False(ctx.Utility!.CleanSecret(ctx, "x-note", "Token " + Stated));

        Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/landed", Map("method", "GET",
            "headers", Map("authorization", "Token " + Stated, "x-amz-meta-note", "kept")))));
        var a = _at.At("other")[0];
        Assert.Equal("Token " + Stated, a.Headers.GetValueOrDefault("authorization"));
        Assert.Equal("kept", a.Headers.GetValueOrDefault("x-amz-meta-note"));

        Assert.True(ctx.Utility.CleanSecret(ctx, "x-note", "Token " + Stated));
        Assert.DoesNotContain(Stated, StructUtils.Jsonify(ctx.Utility.Clean(ctx, Map("note", "the token is " + Stated))));
    }

    [Fact]
    public void ACredentialTheLinkStatesEndsWithItsCall()
    {
        var client = Client(Map("auth", Off()));
        var kept = Kept(client);
        var ctx = Ctx(client, null);
        Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/landed", Map("method", "GET",
            "headers", Map("authorization", "Token " + Stated)))));
        Assert.True(ctx.Utility!.CleanSecret(ctx, "x-note", "Token " + Stated));
        Assert.False(ctx.Utility.CleanSecret(Ctx(client, null), "x-note", "Token " + Stated), "a later call masks it");
        Assert.Equal(kept, Kept(client));
    }

    [Fact]
    public void ARedirectedBareRequestKeepsItsCredentialOnItsOwnOrigin()
    {
        _at.Clear();
        var ctx = Ctx(Client(Map("auth", Off())), null);
        foreach (var path in new[] { "/hop-same", "/hop" })
        {
            Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + path,
                Map("method", "GET", "headers", Map("authorization", "Token " + Stated)))));
        }
        var seen = new List<string>();
        foreach (var a in _at.At("other"))
        {
            seen.Add(a.Host + a.Path + " " + (a.Headers.GetValueOrDefault("authorization") ?? "-"));
            Assert.NotEqual("PROJECTUSERAGENT", a.Headers.GetValueOrDefault("user-agent"));
        }
        var one = _at.Declared.Substring(7);
        var two = _at.OtherHost.Substring(7);
        Assert.Equal(new List<string>
        {
            one + "/hop-same Token " + Stated, one + "/landed Token " + Stated,
            one + "/hop Token " + Stated, two + "/landed -",
        }, seen);
    }

    [Fact]
    public void AStreamBodyReachesAnotherOriginWithItsBytes()
    {
        _at.Clear();
        var ctx = Ctx(Client(Map("auth", Off())), null);
        Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/landed", Map("method", "PUT",
            "headers", Map("content-type", "application/octet-stream"),
            "body", new MemoryStream(Encoding.UTF8.GetBytes("STREAMED-BYTES"))))));
        var landed = Assert.Single(_at.At("other"));
        Assert.NotEqual("PROJECTUSERAGENT", landed.Headers.GetValueOrDefault("user-agent"));
        Assert.Equal("STREAMED-BYTES", landed.Body);
    }

    // A test-only wrapper beneath every feature, through options.utility: it
    // changes what reaches the base transport, which a recording system.fetch
    // stands in for the network beneath.
    private ProjectNameSDK Wrapped(Func<Dictionary<string, object?>, Dictionary<string, object?>> change,
        List<string> sent)
    {
        Func<string, Dictionary<string, object?>, Dictionary<string, object?>> recorder = (url, def) =>
        {
            lock (sent)
            {
                sent.Add(url);
            }
            return Answer();
        };
        var basefetch = new Utility().Fetcher;
        FetcherFunc wrapper = (ctx, url, def) => basefetch(ctx, url, change(def));
        var opts = TestRunner.Credential(Key, Secret);
        opts["base"] = _at.ApiBase;
        opts["auth"] = Off();
        opts["system"] = Map("fetch", recorder);
        opts["utility"] = Map("fetcher", wrapper);
        return new ProjectNameSDK(TestRunner.AtPath(opts));
    }

    private static Dictionary<string, object?> Headed(Dictionary<string, object?> def, object? headers) =>
        new(def) { ["headers"] = headers };

    private static Dictionary<string, object?> Plus(Dictionary<string, object?> def, string name, object? value) =>
        Headed(def, new Dictionary<string, object?>((Dictionary<string, object?>)def["headers"]!) { [name] = value });

    [Fact]
    public void AWrapperThatAddsChangesOrRespellsAHeaderFailsABareRequest()
    {
        var changes = new List<(string, Func<Dictionary<string, object?>, Dictionary<string, object?>>)>
        {
            ("x-added", def => Plus(def, "x-added", "added-value")),
            ("x-added", def =>
            {
                ((Dictionary<string, object?>)def["headers"]!)["X-Added"] = "added-value";
                return def;
            }),
            ("range", def => Plus(def, "range", "bytes=0-99999")),
            ("range", def => Plus(def, "range", null)),
            ("authorization", def => Plus(def, "Authorization", "Bearer " + Bearer)),
        };

        foreach (var (name, change) in changes)
        {
            var sent = new List<string>();
            var client = Wrapped(change, sent);
            var ctx = Ctx(client, null);
            foreach (var method in new[] { "GET", "HEAD", "PUT" })
            {
                var headers = StatedHeaders();
                headers["authorization"] = "Token " + Stated;
                var spec = Map("method", method, "headers", headers);
                if ("PUT" == method)
                {
                    spec["body"] = "BYTES";
                }
                var err = Assert.Throws<ProjectNameError>(() => SdkUtility.BareRequest(ctx, _at.Declared + "/landed", spec));
                Assert.Equal("binary_link_refused", err.Code);
                Assert.Contains(name, err.Message);
                foreach (var value in new[] { "added-value", "99999", Bearer, Stated })
                {
                    Assert.DoesNotContain(value, err.Message);
                }
            }
            Assert.Empty(sent);

            ctx.Utility!.Fetcher(ctx, _at.ApiBase + "/ok", Map("method", "GET", "headers", Map("x-opt", Opt)));
            Assert.Equal(new List<string> { _at.ApiBase + "/ok" }, sent);
        }
    }

    [Fact]
    public void HeadersHandedOnInAnotherCarrierAreReadOrRefused()
    {
        Dictionary<string, object?> With(Dictionary<string, object?> headers) =>
            new(headers) { ["authorization"] = "Bearer " + Bearer };
        var carriers = new List<(string, Func<Dictionary<string, object?>, object?>)>
        {
            ("a dictionary without case", headers =>
                new Dictionary<string, object?>(headers, StringComparer.OrdinalIgnoreCase)
                {
                    ["Authorization"] = "Bearer " + Bearer,
                }),
            ("a sorted dictionary", headers => new SortedDictionary<string, object?>(With(headers))),
            ("a read-only dictionary", headers => new ReadOnlyDictionary<string, object?>(With(headers))),
            ("a dictionary of text", headers => With(headers).ToDictionary(kv => kv.Key, kv => kv.Value?.ToString())),
            ("a list of pairs", headers => new List<object?> { new List<object?> { "authorization", "Bearer " + Bearer } }),
            ("text", headers => "authorization: Bearer " + Bearer),
            ("a value that is not text", headers =>
                new Dictionary<string, object?>(headers) { ["authorization"] = new List<object?> { "Bearer " + Bearer } }),
        };

        foreach (var (carrier, change) in carriers)
        {
            var sent = new List<string>();
            var client = Wrapped(def => Headed(def, change((Dictionary<string, object?>)def["headers"]!)), sent);
            var err = Assert.Throws<ProjectNameError>(() => SdkUtility.BareRequest(Ctx(client, null),
                _at.Declared + "/landed", Map("method", "GET", "headers", StatedHeaders())));
            Assert.Equal("binary_link_refused", err.Code);
            Assert.DoesNotContain(Bearer, err.Message);
            Assert.True(err.Message.Contains("authorization") || err.Message.Contains("cannot be read"),
                carrier + ": " + err.Message);
            Assert.Empty(sent);
        }
    }

    // --- the redirect loop ------------------------------------------------------

    private static Dictionary<string, object?> ApiHeaders() =>
        Map("authorization", "Bearer " + Bearer, "x-api-key", Key, "cookie", Crumb, "x-opt", Opt);

    [Fact]
    public void AHopToTheServerThePointDeclaresKeepsTheCredential()
    {
        _at.Clear();
        var ctx = Ctx(Client(Map("auth", Off())), Servers(_at.Declared + "/api/2.0"));
        Assert.Equal(200, Status(ctx.Utility!.Fetcher(ctx, _at.ApiBase + "/up",
            Map("method", "GET", "headers", ApiHeaders()))));
        var landed = Assert.Single(_at.At("other"));
        Assert.Equal(_at.Declared.Substring(7), landed.Host);
        Assert.Equal("Bearer " + Bearer, landed.Headers.GetValueOrDefault("authorization"));
        Assert.Equal(Key, landed.Headers.GetValueOrDefault("x-api-key"));
        Assert.Equal(Crumb, landed.Headers.GetValueOrDefault("cookie"));
        Assert.Equal(Opt, landed.Headers.GetValueOrDefault("x-opt"));
    }

    [Fact]
    public void TheSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone()
    {
        foreach (var (path, point) in new (string, Dictionary<string, object?>?)[]
        {
            ("/up-other", Servers(_at.Declared + "/api/2.0")),
            ("/up", new Dictionary<string, object?>()),
            ("/up", null),
        })
        {
            _at.Clear();
            var ctx = Ctx(Client(Map("auth", Off())), point);
            Assert.Equal(200, Status(ctx.Utility!.Fetcher(ctx, _at.ApiBase + path,
                Map("method", "GET", "headers", ApiHeaders()))));
            var landed = Assert.Single(_at.At("other"));
            foreach (var name in new[] { "authorization", "x-api-key", "cookie" })
            {
                Assert.True(!landed.Headers.ContainsKey(name), path + ": " + name);
            }
            Assert.Equal(Opt, landed.Headers.GetValueOrDefault("x-opt"));
        }
    }

    [Fact]
    public void WhatARedirectNamesIsMaskedForItsCallAndTheClientKeepsNone()
    {
        _at.Clear();
        var client = Client(null);
        var kept = Kept(client);
        var seen = string.Join(" ", "CAPSIG", CapSig, CapKey, CapToken, _at.OtherHost + Signed);
        var plain = "host 3600 application/octet-stream attachment; filename=talk.wav";

        var download = Ctx(client, null);
        Assert.Equal(200, Status(download.Utility!.Fetcher(download, _at.ApiBase + "/signed", Map("method", "GET",
            "headers", ApiHeaders(), "transfer", Map("slot", "file", "direction", "read")))));
        Assert.Single(_at.At("other"));

        // An answer that names a resource there, as the create of an upload session does.
        var create = Ctx(client, Map());
        create.Spec = new Spec(Map("base", _at.ApiBase, "path", "created", "method", "POST"));
        Assert.Equal(201, create.Utility!.MakeRequest(create).Status);

        foreach (var call in new[] { download, create })
        {
            Assert.Equal("CAPSIG [redacted] [redacted] [redacted] [redacted]", call.Utility!.Clean(call, seen));
            Assert.Equal(plain, call.Utility.Clean(call, plain));
        }
        var later = Ctx(client, null);
        Assert.Equal(seen, later.Utility!.Clean(later, seen));
        Assert.Equal(kept, Kept(client));
    }

    // Uri decodes an escape that a server need not have written.
    [Fact]
    public void AUrlThatAnAnswerNamesIsMaskedAsItCame()
    {
        var ctx = Ctx(Client(null), null);
        var query = "sig=%7E" + CapSig + "%2D1";
        var named = _at.OtherHost + "/file%7E1?" + query;
        SdkUtility.RegisterLocation(ctx, _at.ApiBase, Map("location", named));
        Assert.Equal("[redacted] ?[redacted]", ctx.Utility!.Clean(ctx, named + " ?" + query));
    }

    [Fact]
    public void TheAnswerNamesTheUrlItCameFrom()
    {
        var ctx = Ctx(Client(Map("auth", Off())), Servers(_at.Declared + "/api/2.0"));
        var res = ctx.Utility!.Fetcher(ctx, _at.ApiBase + "/up", Map("method", "GET", "headers", ApiHeaders()));
        Assert.Equal(_at.Declared + "/landed", StructUtils.GetProp(res, "url"));
        var direct = ctx.Utility.Fetcher(ctx, _at.ApiBase + "/ok", Map("method", "GET", "headers", Map()));
        Assert.Equal(_at.ApiBase + "/ok", StructUtils.GetProp(direct, "url"));
    }

    // --- a point carries its servers --------------------------------------------

    [Fact]
    public void APointCarriesTheServersItDeclares()
    {
        var servers = new List<object?>
        {
            Map("url", "https://upload.example.test/api/2.0"),
            Map("url", "https://eu.upload.example.test", "template", "https://{region}.upload.example.test",
                "variables", Map("region", "eu")),
        };
        Assert.Equal(servers, new Point(Map("servers", servers)).Servers);
        Assert.Null(new Point(Map()).Servers);
    }

    // --- apiOrigin without a base -------------------------------------------------

    // A live client of no credential, which a project may require, and of a base
    // where none is given, since the API's own may name a variable.
    private ProjectNameSDK Open(Dictionary<string, object?> opts)
    {
        var out_ = Map("base", _at.ApiBase, "auth", Off());
        foreach (var kv in opts)
        {
            out_[kv.Key] = kv.Value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(out_));
    }

    private Context Live(Dictionary<string, object?>? opts) => Ctx(Open(opts ?? Map()), null);

    [Fact]
    public void WithoutABaseNeitherTheBaseNorARelativeServerNamesAnOrigin()
    {
        var client = Open(Map("base", ""));
        Assert.False(SdkUtility.ApiOrigin(Ctx(client, null), _at.ApiBase + "/x"));
        Assert.False(SdkUtility.ApiOrigin(Ctx(client, Servers("/relative")), _at.ApiBase + "/x"));
    }

    [Fact]
    public void WithoutABaseTheUrlADirectCallWasGivenNamesOne()
    {
        var unbased = Live(Map("base", ""));
        unbased.Out["direct"] = Map("path", _at.OtherHost + "/direct", "query", Map());
        Assert.True(SdkUtility.ApiOrigin(unbased, _at.OtherHost + "/elsewhere"));
        Assert.False(SdkUtility.ApiOrigin(unbased, _at.ApiBase + "/elsewhere"));
        var based = Live(Map("base", _at.ApiBase));
        based.Out["direct"] = Map("path", _at.OtherHost + "/direct", "query", Map());
        Assert.False(SdkUtility.ApiOrigin(based, _at.OtherHost + "/elsewhere"));
    }

    [Fact]
    public void TheTlsTrustHoldsThereAndWhereARequestThatIsNotBareBegan()
    {
        var client = Open(Map("base", "https://api.example.test"));
        const string api = "https://api.example.test/x";
        const string files = "https://files.example.test/f";
        const string moved = "https://eu.example.test/x";
        var bare = SdkUtility.MarkBare(files, Map("headers", Map()));
        foreach (var (url, first, fetchdef, point, held) in
            new (string, string, Dictionary<string, object?>, Dictionary<string, object?>?, bool)[]
            {
                (api, api, Map(), null, true), (files, api, Map(), null, false),
                ("http://api.example.test/x", api, Map(), null, false),
                // A chain that comes back, and a server that the operation declares.
                (api, files, Map(), null, true), (files, api, Map(), Servers("https://files.example.test"), true),
                // A request that a feature sent elsewhere, credentials and all.
                (moved, moved, Map(), null, true), (files, moved, Map(), null, false),
                (files, files, bare, null, false), (api, files, bare, null, true),
            })
        {
            Assert.True(held == SdkUtility.TrustHolds(Ctx(client, point), url, first, fetchdef),
                url + " after " + first);
        }
    }

    // --- a server a point declares, as the client reaches it --------------------

    private static readonly Dictionary<string, object?> ServerDef = Map("url", "https://eu.files.example.test/v1",
        "template", "https://{region}.files.example.test/{version}",
        "variables", Map("region", "eu", "version", "v1"));

    private static void Reached((string Url, List<string> Missing) got, string url, params string[] missing)
    {
        Assert.Equal(url, got.Url);
        Assert.Equal(missing, got.Missing);
    }

    private static Dictionary<string, object?> Variables(params string[] kv)
    {
        var variable = new Dictionary<string, object?>();
        for (var i = 0; i + 1 < kv.Length; i += 2)
        {
            variable[kv[i]] = kv[i + 1];
        }
        return Map("server", Map("variable", variable));
    }

    [Fact]
    public void EachServerVariableTakesTheServerOptionsValueByItsNameElseItsDefault()
    {
        Reached(SdkUtility.ServerUrl(Live(null), ServerDef), "https://eu.files.example.test/v1");
        var given = Live(Variables("region", "us", "other", "x"));
        Reached(SdkUtility.ServerUrl(given, ServerDef), "https://us.files.example.test/v1");
        // Without the template, only a variable the URL still names can be given.
        Reached(SdkUtility.ServerUrl(given, Map("url", ServerDef["url"], "variables", ServerDef["variables"])),
            "https://eu.files.example.test/v1");
    }

    // A dictionary has no inherited entries, so the ts case of a variable on
    // the option's prototype has no counterpart here.
    [Fact]
    public void AServerVariableWithNeitherIsMissingAndAStandInInTestMode()
    {
        var open = Map("url", "https://{tenant}.example.test", "variables", Map());
        Reached(SdkUtility.ServerUrl(Live(null), open), "https://{tenant}.example.test", "tenant");
        var mock = Ctx(ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Map())), null);
        Reached(SdkUtility.ServerUrl(mock, open), "https://test-tenant.example.test");
    }

    [Fact]
    public void ARelativeServerResolvesAgainstTheBase()
    {
        var based = Live(Map("base", "https://api.example.test/v2/"));
        Assert.Equal("https://api.example.test/upload", SdkUtility.ServerUrl(based, Map("url", "/upload")).Url);
        Assert.Equal("https://api.example.test/v2/upload", SdkUtility.ServerUrl(based, Map("url", "upload")).Url);
        Assert.Equal("https://api.example.test/open?next=https://files.example.test/a",
            SdkUtility.ServerUrl(based, Map("url", "/open?next=https://files.example.test/a")).Url);
        Assert.Equal("https://api.example.test/v2?version=2",
            SdkUtility.ServerUrl(Live(Map("base", "https://api.example.test/v2")), Map("url", "?version=2")).Url);
    }

    [Fact]
    public void AVariableThatOpensTheUrlIsItsOriginGivenHttpsWhereItsValueNamesNoScheme()
    {
        var lead = Map("url", "https://files.example.test/files", "template", "{origin}/files",
            "variables", Map("origin", "files.example.test"));
        Reached(SdkUtility.ServerUrl(Live(null), lead), "https://files.example.test/files");
        Assert.Equal("http://localhost:9000/files",
            SdkUtility.ServerUrl(Live(Variables("origin", "http://localhost:9000")), lead).Url);
        var host = Variables("host", "eu.example.test:8443");
        host["base"] = "https://api.example.test/v2/";
        Assert.Equal("https://eu.example.test:8443/v1", SdkUtility.ServerUrl(Live(host), Map("url", "{host}/v1")).Url);
        var path = Variables("host", "/up");
        path["base"] = "https://api.example.test/v2/";
        Assert.Equal("https://api.example.test/up/v1", SdkUtility.ServerUrl(Live(path), Map("url", "{host}/v1")).Url);
        Reached(SdkUtility.ServerUrl(Live(null), Map("url", "{host}/v1")), "{host}/v1", "host");
    }

    [Fact]
    public void AVariableWhoseNameHasAHyphenIsFilledToo()
    {
        var box = Map("url", "https://upload.box.test/api/2.0", "template", "https://{box-upload-server}/api/2.0",
            "variables", Map("box-upload-server", "upload.box.test"));
        Reached(SdkUtility.ServerUrl(Live(null), box), "https://upload.box.test/api/2.0");
        Assert.Equal("https://eu.box.test/api/2.0",
            SdkUtility.ServerUrl(Live(Variables("box-upload-server", "eu.box.test")), box).Url);
        Assert.Equal(new[] { "tenant-id" },
            SdkUtility.ServerUrl(Live(null), Map("url", "https://{tenant-id}.example.test")).Missing);
    }

    [Fact]
    public void AServerIsAnOriginOfTheApiAsFilledAndNoneWhileAVariableIsMissing()
    {
        var opts = Variables("region", "us");
        opts["base"] = "https://api.example.test";
        var given = Open(opts);
        var point = Map("servers", new List<object?> { ServerDef });
        Assert.True(SdkUtility.ApiOrigin(Ctx(given, point), "https://us.files.example.test/f"));
        Assert.False(SdkUtility.ApiOrigin(Ctx(given, point), "https://eu.files.example.test/f"));
        var unset = Open(Map("base", "https://api.example.test"));
        Assert.False(SdkUtility.ApiOrigin(Ctx(unset, Servers("https://{tenant}.example.test")),
            "https://acme.example.test/f"));
    }

    // --- a wrapper that moves or rebuilds a bare request ------------------------

    // A client whose transport, beneath every feature, is the given wrapper of
    // the client's own.
    private ProjectNameSDK Wrapping(Func<FetcherFunc, FetcherFunc> wrap)
    {
        var opts = TestRunner.Credential(Key, Secret);
        opts["base"] = _at.ApiBase;
        opts["auth"] = Off();
        opts["utility"] = Map("fetcher", wrap(new Utility().Fetcher));
        return new ProjectNameSDK(TestRunner.AtPath(opts));
    }

    [Fact]
    public void AWrapperThatMovesABareRequestToAnotherUrlOrMethodFailsIt()
    {
        var wraps = new List<(string, Func<FetcherFunc, FetcherFunc>)>
        {
            ("URL", inner => (ctx, url, def) => inner(ctx, _at.OtherHost + "/moved", def)),
            ("method", inner => (ctx, url, def) => inner(ctx, url,
                new Dictionary<string, object?>(def) { ["method"] = "POST" })),
        };
        foreach (var (name, wrap) in wraps)
        {
            _at.Clear();
            var ctx = Ctx(Wrapping(wrap), null);
            var err = Assert.Throws<ProjectNameError>(() =>
                SdkUtility.BareRequest(ctx, _at.Declared + "/landed", Map("method", "GET")));
            Assert.Equal("binary_link_refused", err.Code);
            Assert.Contains(name, err.Message);
            Assert.Empty(_at.All());
        }
    }

    [Fact]
    public void AWrapperThatRebuildsABareRequestWithoutItsMarkLeavesItBare()
    {
        _at.Clear();
        var ctx = Ctx(Wrapping(inner => (c, url, def) => inner(c, url, Map("method", def["method"],
            "headers", new Dictionary<string, object?>((Dictionary<string, object?>)def["headers"]!)))), null);
        Assert.Equal(403, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/denied",
            Map("method", "GET", "headers", Map("range", "bytes=0-9")))));
        var away = Assert.Single(_at.At("other"));
        Assert.Equal("bytes=0-9", away.Headers.GetValueOrDefault("range"));
        foreach (var name in new[] { "authorization", "cookie", "x-api-key" })
        {
            Assert.False(away.Headers.ContainsKey(name), name);
        }
        Assert.NotEqual("PROJECTUSERAGENT", away.Headers.GetValueOrDefault("user-agent"));
        Assert.Empty(ctx.Out.GetValueOrDefault("bare") as List<object?> ?? new List<object?> { "none kept" });

        _at.Clear();
        var added = Ctx(Wrapping(inner => (c, url, def) =>
        {
            var headers = new Dictionary<string, object?>((Dictionary<string, object?>)def["headers"]!)
            {
                ["authorization"] = "Bearer " + Bearer,
            };
            return inner(c, url, Map("method", def["method"], "headers", headers));
        }), null);
        var err = Assert.Throws<ProjectNameError>(() =>
            SdkUtility.BareRequest(added, _at.Declared + "/landed", Map("method", "GET")));
        Assert.Equal("binary_link_refused", err.Code);
        Assert.True(err.Message.Contains("authorization") && !err.Message.Contains(Bearer), err.Message);
        Assert.Empty(_at.All());
    }

    [Fact]
    public void BareRequestsThatOneCallSendsAtOnceAreAllKept()
    {
        var client = Wrapping(_ => (_, _, _) => Map("status", 200));
        for (var round = 0; round < 100; round++)
        {
            var ctx = Ctx(client, null);
            using var start = new Barrier(8);
            var urls = Enumerable.Range(0, 8).Select(n => _at.Declared + "/" + n).ToList();
            var calls = urls.Select(url => new Thread(() =>
            {
                start.SignalAndWait();
                SdkUtility.BareRequest(ctx, url, Map("method", "GET"));
            })).ToList();
            calls.ForEach(call => call.Start());
            calls.ForEach(call => call.Join());
            foreach (var url in urls)
            {
                Assert.NotNull(SdkUtility.BareOf(ctx, url, Map()));
            }
        }
    }

    // A signer as the hmac feature is one, which not every SDK carries: it
    // leaves a bare request alone.
    private static FetcherFunc Signing(FetcherFunc inner, List<string> signed) => (ctx, url, def) =>
    {
        if (null != SdkUtility.BareOf(ctx, url, def))
        {
            return inner(ctx, url, def);
        }
        signed.Add(url);
        return inner(ctx, url, Plus(def, "x-hmac", "signed"));
    };

    [Fact]
    public void AWrapperThatRebuildsABareRequestAndMovesItFailsIt()
    {
        var moves = new List<Func<string, string>> { url => url + "?added=1", url => _at.OtherHost + "/moved" };
        foreach (var move in moves)
        {
            foreach (var added in new[] { Map(), Map("authorization", "Bearer " + Bearer) })
            {
                _at.Clear();
                var signed = new List<string>();
                var ctx = Ctx(Wrapping(inner => (c, url, def) =>
                {
                    var headers = new Dictionary<string, object?>((Dictionary<string, object?>)def["headers"]!);
                    foreach (var kv in added)
                    {
                        headers[kv.Key] = kv.Value;
                    }
                    return Signing(inner, signed)(c, move(url), Map("method", def["method"], "headers", headers));
                }), null);
                var err = Assert.Throws<ProjectNameError>(() =>
                    SdkUtility.BareRequest(ctx, _at.Declared + "/landed", Map("method", "GET")));
                Assert.Equal("binary_link_refused", err.Code);
                Assert.True(err.Message.Contains("URL") && !err.Message.Contains(Bearer), err.Message);
                Assert.Empty(signed);
                Assert.Empty(_at.All());
            }
        }
    }

    [Fact]
    public void ARequestToTheApiBesideABareOneOfTheSameCallIsTheApis()
    {
        _at.Clear();
        var signed = new List<string>();
        var ctx = Ctx(Wrapping(inner =>
        {
            var signer = Signing(inner, signed);
            return (c, url, def) =>
            {
                Assert.Equal(200, Status(signer(c, _at.ApiBase + "/ok", Map("method", "GET", "headers", Map()))));
                return signer(c, url, def);
            };
        }), null);
        Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/landed", Map("method", "GET"))));
        Assert.Equal(new List<string> { "api /ok signed", "other /landed" }, _at.All().Select(a =>
            a.Where + " " + a.Path + (a.Headers.ContainsKey("x-hmac") ? " signed" : "")).ToList());
    }

    // --- what a client sends to another origin, through its operations ----------

    private sealed record Op(MethodInfo Accessor, MethodInfo Call);

    private static readonly string[] Ops = { "Load", "List", "Create", "Update", "Patch", "Remove" };

    private static Dictionary<string, object?> Answer() => Map("status", 200, "statusText", "OK",
        "headers", Map("content-type", "application/json"),
        "json", (Func<object?>)(() => new Dictionary<string, object?>()));

    private static object? Call(ProjectNameSDK client, Op op)
    {
        try
        {
            var ent = op.Accessor.Invoke(client, new object?[] { null });
            return op.Call.Invoke(ent, new object?[] { new Dictionary<string, object?>(), null });
        }
        catch (TargetInvocationException err) when (null != err.InnerException)
        {
            ExceptionDispatchInfo.Capture(err.InnerException).Throw();
            throw;
        }
    }

    private static readonly Dictionary<bool, Op?> Found = new();

    // An operation of this SDK that the API answers with no arguments, or one
    // that also sends no body, found by driving each in turn, since no case
    // names an entity.
    private Op? Usable(bool bodiless)
    {
        lock (Found)
        {
            if (Found.TryGetValue(bodiless, out var found))
            {
                return found;
            }
            var probe = Client(null);
            var accessors = probe.GetType().GetMethods(BindingFlags.Public | BindingFlags.Instance)
                .Where(m => 1 == m.GetParameters().Length && typeof(ProjectNameEntityBase).IsAssignableFrom(m.ReturnType))
                .OrderBy(m => m.Name, StringComparer.Ordinal).ToList();
            var ops = new List<Op>();
            var args = new[] { typeof(Dictionary<string, object?>), typeof(Dictionary<string, object?>) };
            foreach (var opname in Ops)
            {
                foreach (var accessor in accessors)
                {
                    if (typeof(ProjectNameEntityBase).GetMethod(opname, args) is { } call)
                    {
                        ops.Add(new Op(accessor, call));
                    }
                }
            }
            foreach (var op in ops)
            {
                _at.Clear();
                try
                {
                    Call(Client(null), op);
                }
                catch (Exception)
                {
                    continue;
                }
                var got = _at.All();
                if (1 == got.Count && (!bodiless || 0 == got[0].Body.Length))
                {
                    found = op;
                    break;
                }
            }
            Found[bodiless] = found;
            return found;
        }
    }

    // xunit 2 has no runtime skip: a skipped case passes, having printed why.
    // A redirect to another origin is not followed with a body, which every
    // operation of a GraphQL API sends, so a hop needs a bodiless one.
    private Op? OpOrSkip(string name, bool bodiless = false)
    {
        var op = Usable(bodiless);
        if (null == op)
        {
            Console.WriteLine("SKIP " + name + ": no operation of this SDK completes with no arguments" +
                (bodiless ? " and sends no body" : ""));
        }
        return op;
    }

    // The path an operation adds to its server's own: none for a GraphQL one.
    private string Route(Op op)
    {
        _at.Clear();
        Call(Bearing(_at.ApiBase + "/control", null, null, null), op);
        var path = Assert.Single(_at.At("api")).Path;
        Assert.StartsWith("/control", path);
        return path.Substring("/control".Length);
    }

    // The point each call selects, with the server added, as a model that
    // declares it for the operation would give.
    private static Func<Context, Dictionary<string, object?>?> Serving(Dictionary<string, object?> server)
    {
        var made = new Utility().MakePoint;
        return ctx =>
        {
            var point = new Dictionary<string, object?>(made(ctx) ?? new Dictionary<string, object?>())
            {
                ["servers"] = new List<object?> { server },
            };
            ctx.Point = point;
            return point;
        };
    }

    private static Dictionary<string, object?> Headers(string? route)
    {
        var out_ = Map("x-opt", Opt, "cookie", Crumb);
        if (null != route)
        {
            out_["x-origin-route"] = route;
        }
        return out_;
    }

    // A live client, its credential placed where this SDK places one, beside a
    // header and a cookie set as options. Without a base it has none, whatever
    // the model's default.
    private static ProjectNameSDK Bearing(string? baseUrl, string? route, Dictionary<string, object?>? server,
        Dictionary<string, object?>? extra)
    {
        var opts = TestRunner.Credential(Bearer, Secret);
        opts["headers"] = Headers(route);
        opts["base"] = baseUrl ?? "";
        if (null != server)
        {
            opts["utility"] = Map("makePoint", Serving(server));
        }
        foreach (var kv in extra ?? new Dictionary<string, object?>())
        {
            opts[kv.Key] = kv.Value;
        }
        return Sdk(opts);
    }

    // The headers this client sends the API that carry a credential, and its
    // cookie, which a scheme may place one beside.
    private static Dictionary<string, object?> Credentials(ProjectNameSDK client)
    {
        var ctx = Ctx(client, null);
        var out_ = new Dictionary<string, object?>();
        var prepared = client.Prepare(Map("path", "/ok", "method", "GET"));
        foreach (var kv in (Dictionary<string, object?>)prepared["headers"]!)
        {
            if (kv.Value is string value && (string.Equals("cookie", kv.Key, StringComparison.OrdinalIgnoreCase)
                || ctx.Utility!.CleanSecret(ctx, "x-probe", value)))
            {
                out_[kv.Key.ToLowerInvariant()] = value;
            }
        }
        Assert.Contains(Replaced() ? "" : Crumb, out_.GetValueOrDefault("cookie")?.ToString() ?? "");
        return out_;
    }

    private static void Carries(OriginArrival got, Dictionary<string, object?> credentials)
    {
        foreach (var kv in credentials)
        {
            Assert.Equal(kv.Value, got.Headers.GetValueOrDefault(kv.Key));
        }
        Assert.Equal(Opt, got.Headers.GetValueOrDefault("x-opt"));
    }

    [Fact]
    public void DirectWithAnAbsoluteUrlAndNoBaseSendsTheCredentialToThatOrigin()
    {
        _at.Clear();
        var client = Bearing(null, null, null, null);
        var res = client.Direct(Map("path", _at.OtherHost + "/direct", "method", "GET"));
        Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
        Assert.Empty(_at.At("api"));
        var got = Assert.Single(_at.At("other"));
        Assert.Equal(_at.OtherHost.Substring(7), got.Host);
        Carries(got, Credentials(client));
    }

    [Fact]
    public void DirectWithAnAbsoluteUrlAndABaseStaysOnTheBaseOrigin()
    {
        _at.Clear();
        Bearing(_at.ApiBase, null, null, null).Direct(Map("path", _at.OtherHost + "/direct", "method", "GET"));
        Assert.Empty(_at.At("other"));
        var got = Assert.Single(_at.At("api"));
        Assert.EndsWith("/direct", got.Path);
    }

    [Fact]
    public void AnOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential()
    {
        if (OpOrSkip(nameof(AnOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential), true) is not { } op) return;
        _at.Clear();
        var client = Bearing(_at.ApiBase, "declared", Map("url", _at.Declared), null);
        Call(client, op);
        var got = _at.At("other");
        Assert.Equal(new List<string> { _at.Declared.Substring(7) + "/landed" },
            got.Select(a => a.Host + a.Path).ToList());
        Carries(got[0], Credentials(client));
    }

    [Fact]
    public void AnOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase()
    {
        if (OpOrSkip(nameof(AnOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase)) is not { } op) return;
        _at.Clear();
        var served = Bearing(null, null, Map("url", _at.Declared), null);
        Call(served, op);
        var got = Assert.Single(_at.At("other"));
        Assert.Equal(_at.Declared.Substring(7), got.Host);
        Assert.Empty(_at.At("api"));
        Carries(got, Credentials(served));

        _at.Clear();
        Call(Bearing(_at.ApiBase, null, Map("url", _at.Declared), null), op);
        Assert.Single(_at.At("api"));
        Assert.Empty(_at.At("other"));
    }

    [Fact]
    public void AServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue()
    {
        if (OpOrSkip(nameof(AServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue)) is not { } op) return;
        var route = Route(op);
        _at.Clear();
        Call(Bearing(null, null, Map("url", _at.Declared + "/{ver}"), Variables("ver", "v9")), op);
        var got = Assert.Single(_at.At("other"));
        Assert.Equal("/v9" + route, got.Path);

        _at.Clear();
        var unset = Bearing(null, null, Map("url", _at.Declared + "/{ver}"), null);
        var err = Assert.Throws<ProjectNameError>(() => Call(unset, op));
        Assert.Equal("server_var_required", err.Code);
        Assert.True(err.Message.Contains("'ver'") && err.Message.Contains(TestRunner.PathOf("server.variable")),
            err.Message);
        Assert.Empty(_at.All());
    }

    [Fact]
    public void TheServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption()
    {
        if (SdkOption.OPTION["server.variable"]?.Default is not Dictionary<string, object?> { Count: > 0 } dflt)
        {
            Console.WriteLine("SKIP " + nameof(TheServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption) +
                ": the server.variable option has no default in this SDK's model");
            return;
        }
        var first = dflt.First();
        var server = Map("url", _at.Declared + "/{" + first.Key + "}");
        if (OpOrSkip(nameof(TheServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption)) is not { } op) return;
        var route = Route(op);

        _at.Clear();
        Call(Bearing(null, null, server, null), op);
        Assert.Equal("/" + first.Value + route, Assert.Single(_at.At("other")).Path);

        _at.Clear();
        Call(Bearing(null, null, server, Variables(first.Key, "given-value")), op);
        Assert.Equal("/given-value" + route, Assert.Single(_at.At("other")).Path);

        _at.Clear();
        var other = Bearing(null, null, server, Variables("not-" + first.Key, "v9"));
        var err = Assert.Throws<ProjectNameError>(() => Call(other, op));
        Assert.Equal("server_var_required", err.Code);
        Assert.Contains("'" + first.Key + "'", err.Message);
        Assert.Empty(_at.All());
    }

    private static string HeaderText(object? headers) =>
        headers is IDictionary<string, object?> held
            ? string.Join(",", held.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv => kv.Key + "=" + kv.Value))
            : "";

    [Fact]
    public void TheCheckOfABareRequestSitsInFrontOfACallersTransportAndTheMock()
    {
        var sent = new List<string>();
        FetcherFunc mine = (c, url, def) =>
        {
            lock (sent)
            {
                sent.Add(url + " " + HeaderText(def.GetValueOrDefault("headers")));
            }
            return Answer();
        };
        Dictionary<string, object?> Built() => Map("method", "GET", "headers", Map("range", "bytes=0-9"),
            "bare", new ReadOnlyDictionary<string, object?>(Map("url", _at.Declared + "/file", "method", "GET",
                "headers", new ReadOnlyDictionary<string, object?>(Map("range", "bytes=0-9")))));
        var clients = new List<ProjectNameSDK>
        {
            Bearing(_at.ApiBase, null, null, Map("utility", Map("fetcher", mine))),
            ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Map())),
        };
        foreach (var client in clients)
        {
            var ctx = client.GetUtility().MakeContext(Map("opname", "direct"), client.GetRootCtx());
            var added = Built();
            ((Dictionary<string, object?>)added["headers"]!)["authorization"] = "Bearer " + Bearer;
            foreach (var (url, def) in new[] { (_at.Declared + "/file", added), (_at.OtherHost + "/file", Built()) })
            {
                var err = Assert.Throws<ProjectNameError>(() => client.GetUtility().Fetcher(ctx, url, def));
                Assert.Equal("binary_link_refused", err.Code);
            }
        }
        Assert.Empty(sent);
        var one = clients[0];
        var call = one.GetUtility().MakeContext(Map("opname", "direct"), one.GetRootCtx());
        Assert.Equal(200, Status(one.GetUtility().Fetcher(call, _at.Declared + "/file", Built())));
        Assert.Equal(new List<string> { _at.Declared + "/file range=bytes=0-9" }, sent);
    }

    [Fact]
    public void RedirectedElsewhereOrFromAPointThatDeclaresNoServerAnOperationCarriesNoneButTheHeadersOption()
    {
        if (OpOrSkip(nameof(RedirectedElsewhereOrFromAPointThatDeclaresNoServerAnOperationCarriesNoneButTheHeadersOption),
            true) is not { } op) return;
        var clients = new List<ProjectNameSDK>
        {
            Bearing(_at.ApiBase, "elsewhere", Map("url", _at.Declared), null),
            Bearing(_at.ApiBase, "declared", null, null),
        };
        foreach (var client in clients)
        {
            _at.Clear();
            var credentials = Credentials(client);
            Call(client, op);
            var got = Assert.Single(_at.At("other"));
            foreach (var name in credentials.Keys)
            {
                Assert.False(got.Headers.ContainsKey(name), name);
            }
            Assert.False(got.Headers.ContainsKey("cookie"));
            Assert.Equal(Opt, got.Headers.GetValueOrDefault("x-opt"));
        }
    }
}
