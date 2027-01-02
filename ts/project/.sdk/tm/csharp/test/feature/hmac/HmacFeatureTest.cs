// The csharp port of tm/ts/test/feature/hmac/Hmac.test.ts. xunit 2 has no
// runtime skip, so a skip is a printed reason.

using System.Collections;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

using Voxgig.Struct;
using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test.Hmac;

internal record Sent(string Url, string Method, Dictionary<string, object?> Headers, object? Body);

internal record Target(MethodInfo Accessor, string Op, Dictionary<string, object?> Match);

public class HmacFeatureTest
{
    // The vendor's published example request, and the same request as a POST.
    private const string Apikey = "api_0c169931aa624727a6d7202ab1e9d320";
    private const string Secret = "6bf6b48e1794489598bbef89aab69948";
    private const string Nonce = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67";
    private const long Now = 1664932648L;
    private const string Base = "https://api.payconex.net";
    private const string ReqPath = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1";
    private const string Header = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " +
        "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " +
        "timestamp=\"1664932648\", " +
        "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\"";

    private const string PostedBody = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}";
    private const string PostedHeader = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " +
        "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " +
        "timestamp=\"1664932648\", " +
        "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\"";

    private static readonly string VendorFormat = Canon(VendorFormatMap());

    private const string Rfc4231Key = "Jefe";
    private const string Rfc4231Data = "what do ya want for nothing?";
    private static readonly Dictionary<string, string> Rfc4231 = new()
    {
        ["sha256"] = "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
        ["sha512"] = "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99" +
            "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
    };

    private static readonly Dictionary<string, object?>? Scheme =
        (SdkConfig.SharedConfig().GetValueOrDefault("schemes") as IList)?.OfType<Dictionary<string, object?>>()
            .FirstOrDefault(s => "hmac".Equals(s.GetValueOrDefault("kind")));

    private static readonly Dictionary<string, object?> Format =
        Scheme?.GetValueOrDefault("hmac") as Dictionary<string, object?> ?? new();

    private static readonly string SignHeader = Format.GetValueOrDefault("header") as string ?? "authorization";

    private static readonly bool Vendor = null != Scheme && Canon(Format) == VendorFormat;

    private static readonly bool Hashes =
        ((Format.GetValueOrDefault("sign") as IList)?.Contains("bodyhash") ?? false) ||
        ((Format.GetValueOrDefault("value") as IList)?.Contains("bodyhash") ?? false);

    // Whether the project requires the credential of the set the scheme is sent alone in.
    private static readonly bool Required = TestRunner.Sets()
        .FirstOrDefault(s => SdkOption.SetSchemes(s) is { Count: 1 } one && null != Scheme &&
            Equals(Scheme.GetValueOrDefault("name"), one[0].GetValueOrDefault("name"))) is { } set &&
        StructUtils.GetProp(set, "credential") is IList { Count: > 0 };

    // Numbers parse from the config as whichever type the JSON reader picks.
    private static string Canon(object? v) => StructUtils.Jsonify(v, 0);

    private static bool HasFeature(string name) =>
        StructUtils.GetProp(SdkConfig.SharedConfig().GetValueOrDefault("feature"), name) != null;

    private static string Hex(byte[] bytes) => Convert.ToHexString(bytes).ToLowerInvariant();

    private static bool Skip(string why, [System.Runtime.CompilerServices.CallerMemberName] string test = "")
    {
        Console.WriteLine("SKIP " + test + ": " + why);
        return true;
    }

    private static bool NoScheme([System.Runtime.CompilerServices.CallerMemberName] string test = "") =>
        null == Scheme && Skip("this SDK's API declares no hmac scheme", test);

    private static bool NoVendor([System.Runtime.CompilerServices.CallerMemberName] string test = "") =>
        NoScheme(test) || (!Vendor && Skip("this SDK's hmac scheme does not sign as the vendor example does", test));

    private static bool Without(string name, [System.Runtime.CompilerServices.CallerMemberName] string test = "") =>
        !HasFeature(name) && Skip("this SDK was generated without the " + name + " feature", test);

    private static Dictionary<string, object?> HmacOn() =>
        new() { ["hmac"] = new Dictionary<string, object?> { ["active"] = true } };

    private static Dictionary<string, object?> Named(string name, Dictionary<string, object?>? extra = null)
    {
        var f = new Dictionary<string, object?> { ["name"] = name, ["active"] = true };
        foreach (var kv in extra ?? new())
        {
            f[kv.Key] = kv.Value;
        }
        return f;
    }

    // A client of the hmac scheme, in test mode unless told otherwise, whose
    // transport records what it is sent and answers with the statuses given.
    private static (ProjectNameSDK, List<Sent>) Client(object? feature = null, List<int>? statuses = null,
        Dictionary<string, object?>? seam = null, bool test = true, string apikey = Apikey, string secret = Secret)
    {
        var sent = new List<Sent>();
        var answers = statuses ?? new List<int> { 200 };
        Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch = (url, fetchdef) =>
        {
            lock (sent)
            {
                sent.Add(new Sent(url, fetchdef.GetValueOrDefault("method")?.ToString() ?? "",
                    new Dictionary<string, object?>(
                        fetchdef.GetValueOrDefault("headers") as Dictionary<string, object?> ?? new()),
                    fetchdef.GetValueOrDefault("body")));
                var status = answers[Math.Min(sent.Count, answers.Count) - 1];
                return new Dictionary<string, object?>
                {
                    ["status"] = status,
                    ["statusText"] = status < 400 ? "OK" : "ERR",
                    ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
                    ["json"] = (Func<object?>)(() => new Dictionary<string, object?> { ["id"] = "i1" }),
                };
            }
        };
        var system = new Dictionary<string, object?> { ["fetch"] = fetch };
        foreach (var kv in seam ?? new Dictionary<string, object?> { ["now"] = Now, ["nonce"] = Nonce })
        {
            system[kv.Key] = kv.Value;
        }
        var opts = TestRunner.Credential(apikey, secret, Scheme);
        opts["test"] = new Dictionary<string, object?> { ["active"] = test };
        opts["base"] = Base;
        opts["path"] = new Dictionary<string, object?> { ["prefix"] = "", ["suffix"] = "" };
        opts["auth"] = new Dictionary<string, object?> { ["scheme"] = Scheme?.GetValueOrDefault("name") };
        opts["system"] = system;
        opts["feature"] = Unmocked(feature ?? HmacOn());
        var sdk = new ProjectNameSDK(TestRunner.AtPath(opts));
        return (sdk, sent);
    }

    // Test mode answers from the mock unless the test feature is switched off,
    // as these clients' own transport must answer.
    private static object? Unmocked(object? feature)
    {
        if (!HasFeature("test"))
        {
            return feature;
        }
        var off = new Dictionary<string, object?> { ["active"] = false };
        if (feature is List<object?> list)
        {
            return new List<object?>(list) { new Dictionary<string, object?>(off) { ["name"] = "test" } };
        }
        var map = new Dictionary<string, object?> { ["test"] = off };
        foreach (var kv in feature as Dictionary<string, object?> ?? new())
        {
            map[kv.Key] = kv.Value;
        }
        return map;
    }

    private static HmacFeature HmacOf(ProjectNameSDK sdk) => sdk.Features.OfType<HmacFeature>().First();

    private static (int, int) Counts(ProjectNameSDK sdk) => (HmacOf(sdk).Signed, HmacOf(sdk).Refused);

    private static Dictionary<string, object?> Direct(ProjectNameSDK sdk, string method, object? body = null)
    {
        var args = new Dictionary<string, object?> { ["method"] = method, ["path"] = ReqPath };
        if (null != body)
        {
            args["body"] = body;
        }
        return sdk.Direct(args);
    }

    private static string Signature(Sent req) => req.Headers.GetValueOrDefault(SignHeader)?.ToString() ?? "";

    // The client signing with the format given in place of its API's.
    private static ProjectNameSDK SigningAs(ProjectNameSDK sdk, Dictionary<string, object?> format)
    {
        HmacOf(sdk).Format = format;
        return sdk;
    }

    // The vendor's format, with the entries given in place of its own.
    private static Dictionary<string, object?> VendorWith(string key, object? value)
    {
        var format = VendorFormatMap();
        format[key] = value;
        return format;
    }

    // The vendor's format as the generator compiles it.
    private static Dictionary<string, object?> VendorFormatMap() => new()
    {
        ["header"] = "authorization",
        ["value"] = new List<object?> { "Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"",
            "timestamp", "\", response=\"", "signature", "\"" },
        ["sign"] = new List<object?> { "", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n",
            "bodyhash", "" },
        ["digest"] = "sha256", ["decode"] = "utf8", ["output"] = "hex",
        ["body"] = new Dictionary<string, object?> { ["digest"] = "sha256", ["output"] = "hex" },
        ["nonce"] = new Dictionary<string, object?> { ["bytes"] = 32, ["output"] = "hex" },
        ["time"] = "unix", ["path"] = "path",
    };

    // A local server recording each request, answering each through the handler given.
    private sealed class Server : IDisposable
    {
        public readonly List<Sent> Seen = new();
        public readonly string Base;
        private readonly HttpListener _http = new();

        public Server(Action<HttpListenerContext> answer)
        {
            var probe = new TcpListener(IPAddress.Loopback, 0);
            probe.Start();
            var port = ((IPEndPoint)probe.LocalEndpoint).Port;
            probe.Stop();
            Base = "http://127.0.0.1:" + port;
            _http.Prefixes.Add(Base + "/");
            _http.Start();
            _ = Task.Run(() =>
            {
                while (_http.IsListening)
                {
                    HttpListenerContext ex;
                    try
                    {
                        ex = _http.GetContext();
                    }
                    catch (Exception)
                    {
                        return;
                    }
                    var headers = new Dictionary<string, object?>();
                    foreach (var name in ex.Request.Headers.AllKeys)
                    {
                        if (null != name)
                        {
                            headers[name.ToLowerInvariant()] = ex.Request.Headers[name];
                        }
                    }
                    using var reader = new StreamReader(ex.Request.InputStream, Encoding.UTF8);
                    lock (Seen)
                    {
                        Seen.Add(new Sent(Base + ex.Request.RawUrl, ex.Request.HttpMethod, headers,
                            reader.ReadToEnd()));
                    }
                    answer(ex);
                    ex.Response.Close();
                }
            });
        }

        // A live client of this server, signing in the vendor's format.
        public ProjectNameSDK Client()
        {
            var opts = TestRunner.Credential(Apikey, Secret, Scheme);
            opts["test"] = new Dictionary<string, object?> { ["active"] = false };
            opts["base"] = Base;
            opts["path"] = new Dictionary<string, object?> { ["prefix"] = "", ["suffix"] = "" };
            opts["auth"] = new Dictionary<string, object?> { ["scheme"] = Scheme?.GetValueOrDefault("name") };
            opts["feature"] = HmacOn();
            return SigningAs(new ProjectNameSDK(TestRunner.AtPath(opts)), VendorFormatMap());
        }

        public static void Ok(HttpListenerContext ex)
        {
            var body = Encoding.UTF8.GetBytes("{\"id\":\"i1\"}");
            ex.Response.StatusCode = 200;
            ex.Response.ContentType = "application/json";
            ex.Response.OutputStream.Write(body, 0, body.Length);
        }

        public void Dispose()
        {
            _http.Stop();
            _http.Close();
        }
    }

    private static string Verify(Sent req) => Verify(req, Secret);

    // What System.Security.Cryptography signs for a request the transport received, in the vendor's format.
    private static string Verify(Sent req, string secret)
    {
        var m = Regex.Match(req.Headers["authorization"]?.ToString() ?? "",
            "nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"");
        var body = Encoding.UTF8.GetBytes(req.Body as string ?? "");
        var signed = req.Method + " " + new Uri(req.Url).AbsolutePath + "\n" + m.Groups[1].Value + "\n" +
            m.Groups[2].Value + "\n\n" + Hex(SHA256.HashData(body));
        Assert.Equal(Hex(HMACSHA256.HashData(Encoding.UTF8.GetBytes(secret), Encoding.UTF8.GetBytes(signed))),
            m.Groups[3].Value);
        return m.Groups[1].Value;
    }

    private static List<MethodInfo> Accessors() =>
        typeof(ProjectNameSDK).GetMethods(BindingFlags.Public | BindingFlags.Instance)
            .Where(m => typeof(IEntity).IsAssignableFrom(m.ReturnType) && 1 == m.GetParameters().Length)
            .OrderBy(m => m.Name, StringComparer.Ordinal).ToList();

    private static ProjectNameEntityBase? EntityOf(ProjectNameSDK sdk, MethodInfo m)
    {
        try
        {
            return m.Invoke(sdk, new object?[] { null }) as ProjectNameEntityBase;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static object? Call(ProjectNameSDK sdk, Target target)
    {
        var ent = EntityOf(sdk, target.Accessor)!;
        var arg = new Dictionary<string, object?>(target.Match);
        return target.Op switch
        {
            "list" => ent.List(arg),
            "load" => ent.Load(arg),
            "create" => ent.Create(arg),
            "update" => ent.Update(arg),
            "patch" => ent.Patch(arg),
            "remove" => ent.Remove(arg),
            _ => throw new ArgumentException("no such op: " + target.Op),
        };
    }

    private static readonly List<string> Ops = new() { "create", "list", "load", "patch", "remove", "update" };

    // The first operation, of those named, that completes against a plain 200:
    // with no arguments, else with every path parameter its points declare. Where
    // none does, an error not the SDK's own, or nothing tried, fails the search.
    private static Target? UsableOp(List<string>? named = null)
    {
        var only = named ?? Ops;
        var failures = new List<Exception>();
        var entities = SdkConfig.SharedConfig().GetValueOrDefault("entity");
        foreach (var m in Accessors())
        {
            var inst = EntityOf(Client(new Dictionary<string, object?>()).Item1, m);
            if (null == inst || StructUtils.GetPath(entities, StructUtils.Jt(inst.GetName(), "op"))
                is not Dictionary<string, object?> opdefs)
            {
                continue;
            }
            foreach (var op in only.Where(k => null != opdefs.GetValueOrDefault(k)))
            {
                var filled = new Dictionary<string, object?>();
                foreach (var point in StructUtils.GetProp(opdefs[op], "points") as IList ?? new List<object?>())
                {
                    foreach (var p in StructUtils.GetPath(point, StructUtils.Jt("args", "params")) as IList ??
                        new List<object?>())
                    {
                        if (StructUtils.GetProp(p, "name") is string name)
                        {
                            filled[name] = "p1";
                        }
                    }
                }
                foreach (var match in new[] { new Dictionary<string, object?>(), filled })
                {
                    var target = new Target(m, op, match);
                    try
                    {
                        Call(Client(new Dictionary<string, object?>()).Item1, target);
                        return target;
                    }
                    catch (Exception e)
                    {
                        failures.Add(e);
                    }
                }
            }
        }
        var broken = failures.FirstOrDefault(e => e is not ProjectNameError);
        if (null != broken)
        {
            throw new InvalidOperationException("the search for an operation is broken", broken);
        }
        var declared = (entities as IDictionary)?.Values.Cast<object?>()
            .Any(ent => only.Any(op => null != StructUtils.GetProp(StructUtils.GetProp(ent, "op"), op)));
        Assert.True(0 < failures.Count || true != declared,
            "the search tried none of the operations this SDK declares");
        return null;
    }

    [Fact]
    public void AGetIsSignedAsTheVendorExampleIs()
    {
        if (NoVendor()) return;
        var (sdk, sent) = Client();
        var res = Direct(sdk, "GET");
        Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
        Assert.Equal(Header, sent[0].Headers["authorization"]);
        Assert.Equal((1, 0), Counts(sdk));
    }

    [Fact]
    public void APostHashesItsBodyExactlyAsSent()
    {
        if (NoVendor()) return;
        var (sdk, sent) = Client();
        var res = Direct(sdk, "POST", PostedBody);
        Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
        Assert.Equal(PostedBody, sent[0].Body);
        Assert.Equal(PostedHeader, sent[0].Headers["authorization"]);

        foreach (var (body, text) in new (object, string)[] { (42, "42"), (2.5, "2.5"), (true, "true"), (false, "false") })
        {
            (sdk, sent) = Client();
            res = Direct(sdk, "POST", body);
            Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
            Assert.Equal(text, sent[0].Body);
            Verify(sent[0]);
        }
    }

    [Fact]
    public void TheSigningPrimitiveMeetsRfc4231TestCase2()
    {
        foreach (var (digest, expected) in Rfc4231)
        {
            Assert.Equal(expected, Hex(HmacFeature.Hmac(digest, Encoding.UTF8.GetBytes(Rfc4231Key),
                Encoding.UTF8.GetBytes(Rfc4231Data))));
        }
    }

    [Fact]
    public void ARedirectOnTheSameOriginIsSignedAfreshForItsOwnPath()
    {
        if (NoScheme()) return;
        using var server = new Server(ex =>
        {
            if ("/first" == ex.Request.Url!.AbsolutePath)
            {
                ex.Response.StatusCode = 307;
                ex.Response.RedirectLocation = "/second";
            }
            else
            {
                Server.Ok(ex);
            }
        });
        var sdk = server.Client();
        var res = sdk.Direct(new Dictionary<string, object?> { ["method"] = "GET", ["path"] = "/first" });
        Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
        Assert.Equal(new[] { "/first", "/second" }, server.Seen.Select(r => new Uri(r.Url).AbsolutePath).ToArray());
        Assert.NotEqual(Verify(server.Seen[0]), Verify(server.Seen[1]));
        Assert.Equal((2, 0), Counts(sdk));
    }

    // A plain request is followed by the transport's own loop, a file
    // transfer by the hop loop around it, so the chain is asked of both.
    [Fact]
    public void ARedirectChainThatHasLeftItsFirstOriginIsNeverSignedAgain()
    {
        if (NoScheme()) return;
        var transfer = new Dictionary<string, object?> { ["direction"] = "read" };
        foreach (var (pass, ctrl) in new[]
        {
            ("plain", new Dictionary<string, object?>()),
            ("transfer", new Dictionary<string, object?> { ["transfer"] = transfer }),
        })
        {
            var trail = new List<string>();
            var back = "";
            using var away = new Server(ex =>
            {
                lock (trail)
                {
                    trail.Add("away " + ex.Request.Url!.AbsolutePath);
                }
                ex.Response.StatusCode = 307;
                ex.Response.RedirectLocation = "/second" == ex.Request.Url!.AbsolutePath ? "/third" : back;
            });
            using var home = new Server(ex =>
            {
                lock (trail)
                {
                    trail.Add("home " + ex.Request.Url!.AbsolutePath);
                }
                if ("/first" == ex.Request.Url!.AbsolutePath)
                {
                    ex.Response.StatusCode = 307;
                    ex.Response.RedirectLocation = away.Base + "/second";
                }
                else
                {
                    Server.Ok(ex);
                }
            });
            back = home.Base + "/fourth";
            var sdk = home.Client();
            var res = sdk.Direct(new Dictionary<string, object?>
            {
                ["method"] = "GET", ["path"] = "/first", ["ctrl"] = ctrl,
            });
            Assert.True(true.Equals(res.GetValueOrDefault("ok")), pass + ": " + res.GetValueOrDefault("err"));
            Assert.Equal(new[] { "home /first", "away /second", "away /third", "home /fourth" }, trail.ToArray());
            Verify(home.Seen[0]);
            foreach (var req in new[] { away.Seen[0], away.Seen[1], home.Seen[1] })
            {
                Assert.False(req.Headers.ContainsKey("authorization"), pass + ": " + req.Url + " carries a signature");
            }
            Assert.Equal((1, 0), Counts(sdk));
        }
    }

    // A bare request is never signed, nor is a hop of it, by either loop.
    [Fact]
    public void ABareRequestIsNeverSignedNorIsAHopOfIt()
    {
        if (NoScheme()) return;
        var transfer = new Dictionary<string, object?> { ["direction"] = "read" };
        foreach (var (pass, extra) in new[]
        {
            ("plain", new Dictionary<string, object?>()),
            ("transfer", new Dictionary<string, object?> { ["transfer"] = transfer }),
        })
        {
            using var away = new Server(ex =>
            {
                if ("/hop" == ex.Request.Url!.AbsolutePath)
                {
                    ex.Response.StatusCode = 302;
                    ex.Response.RedirectLocation = "/landed";
                }
                else
                {
                    Server.Ok(ex);
                }
            });
            using var home = new Server(Server.Ok);
            var sdk = home.Client();
            var ctx = sdk.GetUtility().MakeContext(new Dictionary<string, object?> { ["opname"] = "load" },
                sdk.GetRootCtx());
            var res = SdkUtility.BareRequest(ctx, away.Base + "/hop", new Dictionary<string, object?>(extra)
            {
                ["headers"] = new Dictionary<string, object?> { ["Authorization"] = "Token STATED" },
            });
            Assert.Equal(200, StructUtils.GetProp(res, "status"));
            Assert.Equal(2, away.Seen.Count);
            foreach (var req in away.Seen)
            {
                Assert.True("Token STATED".Equals(req.Headers.GetValueOrDefault("authorization")),
                    pass + ": " + req.Url + " was signed");
            }
            Assert.Equal((0, 0), Counts(sdk));

            var own = sdk.Direct(new Dictionary<string, object?> { ["method"] = "GET", ["path"] = "/own" });
            Assert.True(true.Equals(own.GetValueOrDefault("ok")), pass + ": " + own.GetValueOrDefault("err"));
            Verify(home.Seen[0]);
            Assert.Equal((1, 0), Counts(sdk));
        }
    }

    // A hop to a server the request's point declares stays on the API's
    // origins, so it is signed again, by either loop.
    [Fact]
    public void AHopToAServerThePointDeclaresIsSignedAgain()
    {
        if (NoScheme()) return;
        var transfer = new Dictionary<string, object?> { ["direction"] = "read" };
        foreach (var (pass, extra) in new[]
        {
            ("plain", new Dictionary<string, object?>()),
            ("transfer", new Dictionary<string, object?> { ["transfer"] = transfer }),
        })
        {
            using var away = new Server(Server.Ok);
            using var home = new Server(ex =>
            {
                ex.Response.StatusCode = 307;
                ex.Response.RedirectLocation = away.Base + "/landed";
            });
            var sdk = home.Client();
            var ctx = sdk.GetUtility().MakeContext(new Dictionary<string, object?>
            {
                ["opname"] = "load",
                ["point"] = new Dictionary<string, object?>
                {
                    ["servers"] = new List<object?>
                    {
                        new Dictionary<string, object?> { ["url"] = away.Base + "/api/2.0" },
                    },
                },
            }, sdk.GetRootCtx());
            var res = ctx.Utility!.Fetcher(ctx, home.Base + "/up", new Dictionary<string, object?>(extra)
            {
                ["method"] = "GET",
                ["headers"] = new Dictionary<string, object?>(),
            });
            Assert.Equal(200, StructUtils.GetProp(res, "status"));
            Assert.Single(away.Seen);
            var first = Verify(home.Seen[0]);
            var again = Verify(away.Seen[0]);
            Assert.True(first != again, pass + ": the hop to a declared server kept the first signature");
            Assert.Equal((2, 0), Counts(sdk));
        }
    }

    // Once a chain leaves the API's origins no later hop is signed, one back on
    // the API included. The point declares the away listener by another name,
    // which is another origin.
    [Fact]
    public void AHopAfterTheChainLeftTheApiIsNeverSigned()
    {
        if (NoScheme()) return;
        var transfer = new Dictionary<string, object?> { ["direction"] = "read" };
        foreach (var (pass, extra) in new[]
        {
            ("plain", new Dictionary<string, object?>()),
            ("transfer", new Dictionary<string, object?> { ["transfer"] = transfer }),
        })
        {
            var homebase = "";
            using var away = new Server(ex =>
            {
                ex.Response.StatusCode = 307;
                ex.Response.RedirectLocation = homebase + "/home";
            });
            using var home = new Server(ex =>
            {
                if ("/away-back" == ex.Request.Url!.AbsolutePath)
                {
                    ex.Response.StatusCode = 307;
                    ex.Response.RedirectLocation = away.Base + "/back";
                }
                else
                {
                    Server.Ok(ex);
                }
            });
            homebase = home.Base;
            var sdk = home.Client();
            var ctx = sdk.GetUtility().MakeContext(new Dictionary<string, object?>
            {
                ["opname"] = "load",
                ["point"] = new Dictionary<string, object?>
                {
                    ["servers"] = new List<object?>
                    {
                        new Dictionary<string, object?>
                        {
                            ["url"] = away.Base.Replace("127.0.0.1", "localhost") + "/api/2.0",
                        },
                    },
                },
            }, sdk.GetRootCtx());
            var res = ctx.Utility!.Fetcher(ctx, home.Base + "/away-back", new Dictionary<string, object?>(extra)
            {
                ["method"] = "GET",
                ["headers"] = new Dictionary<string, object?>(),
            });
            Assert.Equal(200, StructUtils.GetProp(res, "status"));
            Assert.Equal((1, 0), Counts(sdk));
            var seen = new List<string>();
            foreach (var (name, server) in new[] { ("home", home), ("away", away) })
            {
                foreach (var req in server.Seen)
                {
                    seen.Add(name + " " + new Uri(req.Url).AbsolutePath +
                        (req.Headers.ContainsKey("authorization") ? " signed" : " -"));
                }
            }
            Assert.True(new[] { "home /away-back signed", "home /home -", "away /back -" }.SequenceEqual(seen),
                pass + ": " + string.Join(", ", seen));
        }
    }

    // The transport sends a string as StringContent typed application/json in
    // UTF-8, so that is the type signed.
    [Fact]
    public void AnUntypedBodyIsSignedWithTheTypeItIsSentWith()
    {
        if (NoScheme()) return;
        using var server = new Server(Server.Ok);
        var sdk = SigningAs(server.Client(), VendorWith("sign", new List<object?>
            { "", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", "" }));
        // The request reaches the signer untyped, whatever this SDK's default headers say.
        var utility = sdk.GetRootCtx().Utility!;
        var signing = utility.Fetcher;
        utility.Fetcher = (ctx, url, fetchdef) =>
        {
            var headers = new Dictionary<string, object?>(
                fetchdef.GetValueOrDefault("headers") as Dictionary<string, object?> ?? new());
            foreach (var key in headers.Keys.Where(k => "content-type" == k.ToLowerInvariant()).ToList())
            {
                headers.Remove(key);
            }
            return signing(ctx, url, new Dictionary<string, object?>(fetchdef) { ["headers"] = headers });
        };
        var res = sdk.Direct(new Dictionary<string, object?>
            { ["method"] = "POST", ["path"] = ReqPath, ["body"] = PostedBody });
        Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
        var sent = server.Seen[0];
        Assert.Equal(PostedBody, sent.Body);
        var type = sent.Headers.GetValueOrDefault("content-type")?.ToString();
        Assert.Equal("application/json; charset=utf-8", type);
        var m = Regex.Match(sent.Headers["authorization"]?.ToString() ?? "",
            "nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"");
        var signed = "POST " + ReqPath + "\n" + type + "\n" + m.Groups[1].Value + "\n" + m.Groups[2].Value;
        Assert.Equal(Hex(HMACSHA256.HashData(Encoding.UTF8.GetBytes(Secret), Encoding.UTF8.GetBytes(signed))),
            m.Groups[3].Value);
    }

    [Fact]
    public void AHexKeySignsAsTheBytesItSpells()
    {
        if (NoScheme()) return;
        var headers = new List<string?>();
        foreach (var (secret, decode) in new[] { (Rfc4231Key, "utf8"), ("4a656665", "hex") })
        {
            var (sdk, sent) = Client(secret: secret);
            SigningAs(sdk, VendorWith("decode", decode));
            var res = Direct(sdk, "GET");
            Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
            Assert.Equal((1, 0), Counts(sdk));
            Verify(sent[0], Rfc4231Key);
            headers.Add(sent[0].Headers["authorization"]?.ToString());
        }
        Assert.Equal(headers[0], headers[1]);
        Assert.Null(HmacFeature.KeyBytes("4a656665\n", "hex"));
    }

    [Fact]
    public void ARetryIsSignedAfreshWhereverHmacIsActivated()
    {
        if (NoScheme() || Without("retry")) return;
        var retry = Named("retry", new()
        {
            ["delay"] = new Dictionary<string, object?> { ["min"] = 1 }, ["jitter"] = false,
        });
        var hmac = Named("hmac");
        foreach (var feature in new[] { new List<object?> { hmac, retry }, new List<object?> { retry, hmac } })
        {
            var (sdk, sent) = Client(feature, new List<int> { 503, 200 },
                new Dictionary<string, object?> { ["now"] = Now });
            var res = Direct(sdk, "GET");
            Assert.True(true.Equals(res.GetValueOrDefault("ok")), res.GetValueOrDefault("err")?.ToString());
            Assert.Equal(2, sent.Count);
            Assert.NotEqual(Signature(sent[0]), Signature(sent[1]));
            if (Vendor)
            {
                Assert.NotEqual(Verify(sent[0]), Verify(sent[1]));
            }
            Assert.Equal((2, 0), Counts(sdk));
        }
    }

    [Fact]
    public void ARetriedWriteKeepsItsIdempotencyKeyAndIsSignedAfresh()
    {
        if (NoScheme() || Without("retry") || Without("idempotency")) return;
        var write = UsableOp(new List<string> { "create", "update", "remove" });
        if (null == write && Skip("no write of this SDK completes against a plain 200")) return;
        var (sdk, sent) = Client(new List<object?>
        {
            Named("idempotency"),
            Named("retry", new()
            {
                ["delay"] = new Dictionary<string, object?> { ["min"] = 1 }, ["jitter"] = false,
            }),
            Named("hmac"),
        }, new List<int> { 503, 200 }, new Dictionary<string, object?> { ["now"] = Now });
        Call(sdk, write!);
        Assert.Equal(2, sent.Count);
        var key = sent[0].Headers.GetValueOrDefault("Idempotency-Key");
        Assert.True(key is string && key.Equals(sent[1].Headers.GetValueOrDefault("Idempotency-Key")));
        Assert.NotEqual(Signature(sent[0]), Signature(sent[1]));
    }

    [Fact]
    public void AResponseServedFromTheCacheIsNeverSigned()
    {
        if (NoScheme() || Without("cache")) return;
        var (sdk, sent) = Client(new List<object?> { Named("cache", new() { ["ttl"] = 10000 }), Named("hmac") });
        Direct(sdk, "GET");
        Direct(sdk, "GET");
        Assert.Single(sent);
        Assert.Equal((1, 0), Counts(sdk));
    }

    [Fact]
    public void AStreamBodyIsRefusedNamingItBeforeItIsSent()
    {
        if (NoScheme() || (!Hashes && Skip("this SDK's hmac scheme does not hash the body"))) return;
        var (sdk, sent) = Client();
        var res = Direct(sdk, "POST", new MemoryStream(new byte[] { 1, 2, 3 }));
        Assert.False(true.Equals(res.GetValueOrDefault("ok")));
        var err = Assert.IsType<ProjectNameError>(res["err"]);
        Assert.Equal("hmac_body", err.Code);
        Assert.Contains("a stream body", err.Message);
        Assert.Empty(sent);
        Assert.Equal((0, 1), Counts(sdk));
    }

    [Fact]
    public void TheTimeAndNonceOptionsAreReadInTestModeOnly()
    {
        if (NoScheme()) return;
        var first = Client();
        var second = Client();
        Direct(first.Item1, "GET");
        Direct(second.Item1, "GET");
        Assert.Equal(Signature(first.Item2[0]), Signature(second.Item2[0]));

        var live = Client(test: false);
        Direct(live.Item1, "GET");
        Assert.NotEqual(Signature(first.Item2[0]), Signature(live.Item2[0]));
        Assert.DoesNotContain(Nonce, Signature(live.Item2[0]));
    }

    [Fact]
    public void ATestClientWithoutItsCredentialsIsSentUnsigned()
    {
        if (NoScheme()) return;
        var (sdk, sent) = Client(apikey: "", secret: "");
        Assert.True(true.Equals(Direct(sdk, "GET").GetValueOrDefault("ok")));
        Assert.Null(sent[0].Headers.GetValueOrDefault(SignHeader));
        Assert.Equal((0, 0), Counts(sdk));
    }

    // Switched off by name: an empty map keeps a model default that turns it on.
    // Where the project requires the credential the client is refused; else it
    // sends the request unsigned, and the refusal names the feature.
    [Fact]
    public void ALiveClientOfTheSchemeWithoutTheFeatureIsRefusedOnlyWhereItsCredentialIsRequired()
    {
        if (NoScheme()) return;
        var off = new Dictionary<string, object?>
        {
            ["hmac"] = new Dictionary<string, object?> { ["active"] = false },
        };
        if (Required)
        {
            var err = Assert.Throws<ProjectNameError>(() => Client(off, test: false));
            Assert.Matches("hmac_inactive|signs every request", err.Code + " " + err.Message);
            return;
        }
        var (sdk, sent) = Client(off, new List<int> { 401 }, test: false);
        var utility = sdk.GetUtility();
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "list",
            ["point"] = new Dictionary<string, object?>
            {
                ["parts"] = new List<object?>(),
                ["args"] = new Dictionary<string, object?> { ["params"] = new List<object?>() },
                ["params"] = new List<object?>(),
                ["alias"] = new Dictionary<string, object?>(),
                ["transform"] = new Dictionary<string, object?>(),
            },
        }, sdk.GetRootCtx());
        utility.MakeSpec(ctx);
        utility.MakeRequest(ctx);
        utility.MakeResponse(ctx);
        Assert.Single(sent);
        Assert.Null(sent[0].Headers.GetValueOrDefault(SignHeader));
        Assert.Equal(401, ctx.Result?.Status);
        Assert.Matches(": the hmac feature is not active$", ctx.Result?.Err?.Message ?? "");
        Console.WriteLine("hmac: a client without the feature constructed and its 401 named the feature");
    }

    [Fact]
    public void NeitherACredentialNorASignatureReachesADiagnostic()
    {
        if (NoScheme()) return;
        var canary = new[] { "CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4" };
        var forms = canary.SelectMany(v => new[]
        {
            v, Convert.ToBase64String(Encoding.UTF8.GetBytes(v)), Uri.EscapeDataString(v),
        }).ToList();
        var records = new List<object?>();
        Action<object?> sink = rec => { lock (records) { records.Add(rec); } };
        var feature = HmacOn();
        if (HasFeature("log"))
        {
            var logger = new Dictionary<string, object?>();
            foreach (var level in new[] { "trace", "debug", "info", "warn", "error", "fatal" })
            {
                logger[level] = sink;
            }
            feature["log"] = new Dictionary<string, object?> { ["active"] = true, ["logger"] = logger };
        }
        if (HasFeature("debug"))
        {
            feature["debug"] = new Dictionary<string, object?>
            {
                ["active"] = true, ["trace"] = true, ["sink"] = sink,
            };
        }
        if (HasFeature("audit"))
        {
            feature["audit"] = new Dictionary<string, object?> { ["active"] = true, ["sink"] = sink };
        }
        if (HasFeature("telemetry"))
        {
            feature["telemetry"] = new Dictionary<string, object?> { ["active"] = true, ["exporter"] = sink };
        }

        // Each call is answered once with success and once with a failure.
        var op = UsableOp();
        var (sdk, sent) = Client(feature, new List<int> { 200, 401, 200, 401 }, apikey: canary[0],
            secret: canary[1]);
        var results = new List<object?>();
        foreach (var target in null == op ? new List<Target>() : new List<Target> { op, op })
        {
            try
            {
                results.Add(Call(sdk, target));
            }
            catch (Exception e)
            {
                results.Add(e);
            }
        }
        foreach (var body in new[] { null, PostedBody })
        {
            var res = Direct(sdk, null == body ? "GET" : "POST", body);
            results.Add(res);
            results.Add(res.GetValueOrDefault("err"));
        }
        Console.WriteLine("hmac: swept " + (null == op ? 0 : 2) + " operation call(s), 2 direct call(s)");

        Assert.True(sent.Count > 0 && sent.All(s => s.Headers.GetValueOrDefault(SignHeader) is string));
        if (null != op && 1 < feature.Count)
        {
            Assert.True(records.Count > 0, "the diagnostics recorded the calls they are swept for");
        }

        // The context an error carries stays out of every serialiser, so it is not read here.
        string Text(object? v) => v switch
        {
            ProjectNameError e => e + " " + StructUtils.Jsonify(e.ToRecord(), 0),
            Exception e => e.ToString(),
            IDictionary d => SafeJson(v) + " " +
                string.Join(" ", d.Values.Cast<object?>().Select(Text)),
            _ => v + " " + SafeJson(v),
        };
        var swept = string.Join("\n", records.Concat(results).Append(sdk).Select(Text));
        foreach (var value in forms.Concat(sent.Select(Signature)))
        {
            Assert.False(swept.Contains(value), "emitted: " + value);
        }
    }

    private static string SafeJson(object? v)
    {
        try
        {
            return StructUtils.Jsonify(v, 0);
        }
        catch (Exception)
        {
            return "";
        }
    }
}
