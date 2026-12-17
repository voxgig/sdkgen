// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

using System.Collections.ObjectModel;
using System.Net;
using System.Net.Sockets;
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
            if (b < 0 || b == '\n')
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

        var location = "api" == where
            ? ("/up" == path ? Declared + "/landed" : "/up-other" == path ? OtherHost + "/landed" : null)
            : ("/hop" == path ? OtherHost + "/landed" : "/hop-same" == path ? "/landed" : null);
        if (null != location)
        {
            Answer(stream, "api" == where ? 307 : 302, "location: " + location + "\r\n", Array.Empty<byte>());
            return;
        }
        Answer(stream, "/denied" == path ? 403 : 200, "content-type: application/json\r\n",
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

    private readonly OriginListeners _at;

    public OriginTest(OriginListeners at)
    {
        _at = at;
    }

    // A live client of the API listener, its credential placed where this SDK
    // places one, beside a header and a cookie set as options.
    private ProjectNameSDK Client(Dictionary<string, object?>? extra)
    {
        var opts = new Dictionary<string, object?>
        {
            ["base"] = _at.ApiBase,
            ["apikey"] = Key,
            ["headers"] = new Dictionary<string, object?> { ["x-opt"] = Opt, ["cookie"] = "sid=" + Cookie },
        };
        foreach (var kv in extra ?? new Dictionary<string, object?>())
        {
            opts[kv.Key] = kv.Value;
        }
        return new ProjectNameSDK(TestRunner.AtPath(TestRunner.Keyed(opts) ?? TestRunner.Signed(opts)));
    }

    private static Context Ctx(ProjectNameSDK client, Dictionary<string, object?>? point)
    {
        var ctxmap = new Dictionary<string, object?> { ["opname"] = "load" };
        if (null != point)
        {
            ctxmap["point"] = point;
        }
        return client.GetUtility().MakeContext(ctxmap, client.GetRootCtx());
    }

    private static Dictionary<string, object?> Servers(params string[] urls) => new()
    {
        ["servers"] = urls.Select(url => (object?)new Dictionary<string, object?> { ["url"] = url }).ToList(),
    };

    private static int Status(object? res) =>
        StructUtils.GetProp(res, "status") is IConvertible status ? Convert.ToInt32(status) : -1;

    private static Dictionary<string, object?> StatedHeaders() => new()
    {
        ["Content-Type"] = "application/octet-stream",
        ["Range"] = "bytes=0-9",
    };

    // --- apiOrigin -------------------------------------------------------------

    [Fact]
    public void TheBaseAServerThePointDeclaresAndALinksOriginAreTheApis()
    {
        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = "https://api.example.test/v1",
        }));
        var none = Ctx(client, null);
        foreach (var url in new[] { "https://api.example.test/v2/x", "https://API.example.test",
            "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d" })
        {
            Assert.True(SdkUtility.ApiOrigin(none, url), url);
        }

        var pointed = Ctx(client, Servers("https://upload.example.test/api/2.0", "https://{region}.example.test"));
        Assert.True(SdkUtility.ApiOrigin(pointed, "https://upload.example.test/v1/x"));

        var link = new Dictionary<string, object?> { ["origins"] = new List<object?> { "https://files.example.test" } };
        Assert.True(SdkUtility.ApiOrigin(none, "https://files.example.test/a/b", link));
    }

    [Fact]
    public void AnotherPointsServerAnotherHostAndAnUnreadableUrlAreNot()
    {
        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = "https://api.example.test/v1",
        }));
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
            new Dictionary<string, object?> { ["origins"] = new List<object?>() }));
        Assert.False(SdkUtility.ApiOrigin(none, "https://files.example.test:444/a",
            new Dictionary<string, object?> { ["origins"] = new List<object?> { "https://files.example.test" } }));

        var local = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = _at.Declared,
        }));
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
        var prepared = client.Prepare(new Dictionary<string, object?> { ["path"] = "/ok" });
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
        Assert.Contains(Cookie, control.Headers.GetValueOrDefault("cookie") ?? "");
        foreach (var canary in canaries.Skip(3))
        {
            Assert.True(control.Headers.ContainsValue(canary), "the API was not sent " + canary);
        }

        foreach (var method in new[] { "GET", "HEAD", "PUT" })
        {
            var spec = new Dictionary<string, object?> { ["method"] = method, ["headers"] = StatedHeaders() };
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
        var ctx = Ctx(Client(new Dictionary<string, object?> { ["auth"] = null }), null);
        Assert.False(ctx.Utility!.CleanSecret(ctx, "x-note", "Token " + Stated));

        Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/landed", new Dictionary<string, object?>
        {
            ["method"] = "GET",
            ["headers"] = new Dictionary<string, object?>
            {
                ["authorization"] = "Token " + Stated, ["x-amz-meta-note"] = "kept",
            },
        })));
        var a = _at.At("other")[0];
        Assert.Equal("Token " + Stated, a.Headers.GetValueOrDefault("authorization"));
        Assert.Equal("kept", a.Headers.GetValueOrDefault("x-amz-meta-note"));

        Assert.True(ctx.Utility.CleanSecret(ctx, "x-note", "Token " + Stated));
        Assert.DoesNotContain(Stated, StructUtils.Jsonify(ctx.Utility.Clean(ctx,
            new Dictionary<string, object?> { ["note"] = "the token is " + Stated })));
    }

    [Fact]
    public void ARedirectedBareRequestKeepsItsCredentialOnItsOwnOrigin()
    {
        _at.Clear();
        var ctx = Ctx(Client(new Dictionary<string, object?> { ["auth"] = null }), null);
        foreach (var path in new[] { "/hop-same", "/hop" })
        {
            Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + path, new Dictionary<string, object?>
            {
                ["method"] = "GET",
                ["headers"] = new Dictionary<string, object?> { ["authorization"] = "Token " + Stated },
            })));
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
        var ctx = Ctx(Client(new Dictionary<string, object?> { ["auth"] = null }), null);
        Assert.Equal(200, Status(SdkUtility.BareRequest(ctx, _at.Declared + "/landed", new Dictionary<string, object?>
        {
            ["method"] = "PUT",
            ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/octet-stream" },
            ["body"] = new MemoryStream(Encoding.UTF8.GetBytes("STREAMED-BYTES")),
        })));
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
            return new Dictionary<string, object?>
            {
                ["status"] = 200,
                ["statusText"] = "OK",
                ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
                ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
            };
        };
        var basefetch = new Utility().Fetcher;
        FetcherFunc wrapper = (ctx, url, def) => basefetch(ctx, url, change(def));
        return new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = _at.ApiBase,
            ["apikey"] = Key,
            ["auth"] = null,
            ["system"] = new Dictionary<string, object?> { ["fetch"] = recorder },
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = wrapper },
        }));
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
                var spec = new Dictionary<string, object?> { ["method"] = method, ["headers"] = headers };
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

            ctx.Utility!.Fetcher(ctx, _at.ApiBase + "/ok", new Dictionary<string, object?>
            {
                ["method"] = "GET",
                ["headers"] = new Dictionary<string, object?> { ["x-opt"] = Opt },
            });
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
                _at.Declared + "/landed",
                new Dictionary<string, object?> { ["method"] = "GET", ["headers"] = StatedHeaders() }));
            Assert.Equal("binary_link_refused", err.Code);
            Assert.DoesNotContain(Bearer, err.Message);
            Assert.True(err.Message.Contains("authorization") || err.Message.Contains("cannot be read"),
                carrier + ": " + err.Message);
            Assert.Empty(sent);
        }
    }

    // --- the redirect loop ------------------------------------------------------

    private static Dictionary<string, object?> ApiHeaders() => new()
    {
        ["authorization"] = "Bearer " + Bearer,
        ["x-api-key"] = Key,
        ["cookie"] = "sid=" + Cookie,
        ["x-opt"] = Opt,
    };

    [Fact]
    public void AHopToTheServerThePointDeclaresKeepsTheCredential()
    {
        _at.Clear();
        var ctx = Ctx(Client(new Dictionary<string, object?> { ["auth"] = null }), Servers(_at.Declared + "/api/2.0"));
        Assert.Equal(200, Status(ctx.Utility!.Fetcher(ctx, _at.ApiBase + "/up", new Dictionary<string, object?>
        {
            ["method"] = "GET", ["headers"] = ApiHeaders(),
        })));
        var landed = Assert.Single(_at.At("other"));
        Assert.Equal(_at.Declared.Substring(7), landed.Host);
        Assert.Equal("Bearer " + Bearer, landed.Headers.GetValueOrDefault("authorization"));
        Assert.Equal(Key, landed.Headers.GetValueOrDefault("x-api-key"));
        Assert.Equal("sid=" + Cookie, landed.Headers.GetValueOrDefault("cookie"));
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
            var ctx = Ctx(Client(new Dictionary<string, object?> { ["auth"] = null }), point);
            Assert.Equal(200, Status(ctx.Utility!.Fetcher(ctx, _at.ApiBase + path, new Dictionary<string, object?>
            {
                ["method"] = "GET", ["headers"] = ApiHeaders(),
            })));
            var landed = Assert.Single(_at.At("other"));
            foreach (var name in new[] { "authorization", "x-api-key", "cookie" })
            {
                Assert.True(!landed.Headers.ContainsKey(name), path + ": " + name);
            }
            Assert.Equal(Opt, landed.Headers.GetValueOrDefault("x-opt"));
        }
    }
}
