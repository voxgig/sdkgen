// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused. An option set
// where it was is refused, a built client's options are fixed, and a call's
// own headers reach that call alone.

using System.Collections;
using System.Text.RegularExpressions;

using Voxgig.Struct;

using Xunit;

using ProjectNameSdk;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test;

public class ConstructionTest
{
    // A base of its own, so the client takes the first scheme, not a server's.
    private const string KeylessBase = "https://keyless.example.test";

    // The config's options where the generator sets them.
    private static Dictionary<string, object?> Configured(Dictionary<string, object?> config)
    {
        return TestRunner.AtHome(config.GetValueOrDefault("options") as Dictionary<string, object?>)
            ?? new Dictionary<string, object?>();
    }

    // How a refusal spells passing null at an option's path.
    private static string NullAt(string path)
    {
        var keys = path.Split('.');
        var inner = "null";
        for (var i = keys.Length - 1; 0 < i; i--)
        {
            inner = "new Dictionary<string, object?> { [\"" + keys[i] + "\"] = " + inner + " }";
        }
        return "[\"" + keys[0] + "\"] = " + inner;
    }

    private static Dictionary<string, object?> Answered()
    {
        return new Dictionary<string, object?>
        {
            ["status"] = 200,
            ["ok"] = true,
            ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
            ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
            ["body"] = "{}",
        };
    }

    // An operation's point with no path parameters, for driving its steps by hand.
    private static Dictionary<string, object?> Point() => new()
    {
        ["parts"] = new List<object?>(),
        ["args"] = new Dictionary<string, object?> { ["params"] = new List<object?>() },
        ["params"] = new List<object?>(),
        ["alias"] = new Dictionary<string, object?>(),
        ["transform"] = new Dictionary<string, object?>(),
    };

    // xunit 2 has no runtime skip, so a skip is a printed reason.
    [Fact]
    public void Keyless()
    {
        var config = SdkConfig.MakeConfig();
        var options = Configured(config);
        var scheme = config.TryGetValue("schemes", out var sraw) && sraw is IList schemes && 0 < schemes.Count
            ? schemes[0] as Dictionary<string, object?> : null;
        var list = (scheme != null && scheme.TryGetValue("credential", out var craw) && craw is IList c ? c : null)
            ?? (config.TryGetValue("credential", out var ccraw) && ccraw is IList cc ? cc : null);
        var credential = new List<string>();
        foreach (var one in list ?? new List<object?>())
        {
            credential.Add(Convert.ToString(one) ?? "");
        }
        var auth = (scheme != null && scheme.TryGetValue("auth", out var araw) &&
                araw is Dictionary<string, object?> a ? a : null)
            ?? (options.TryGetValue("auth", out var oaraw) && oaraw is Dictionary<string, object?> oa ? oa : null)
            ?? new Dictionary<string, object?>();
        if (scheme != null && Equals("hmac", scheme.GetValueOrDefault("kind")))
        {
            Console.WriteLine("keyless: skipped, the first scheme signs, which the hmac feature does");
            return;
        }
        foreach (var name in new[] { "apikey", "secret" })
        {
            if (options.GetValueOrDefault(name) is string value && "" != value)
            {
                Console.WriteLine("keyless: skipped, this SDK's config sets a credential");
                return;
            }
        }

        var urls = new List<string>();
        var sent = new List<Dictionary<string, string>>();
        var fetcher = (Context ctx, string fullurl, Dictionary<string, object?> fetchdef) =>
        {
            var headers = new Dictionary<string, string>();
            if (fetchdef.TryGetValue("headers", out var hraw) && hraw is Dictionary<string, object?> given)
            {
                foreach (var header in given)
                {
                    headers[header.Key.ToLowerInvariant()] = Convert.ToString(header.Value) ?? "";
                }
            }
            urls.Add(fullurl);
            sent.Add(headers);
            return (object?)new Dictionary<string, object?>
            {
                ["status"] = 200,
                ["ok"] = true,
                ["headers"] = new Dictionary<string, object?>(),
                ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
                ["body"] = "{}",
            };
        };
        Dictionary<string, object?> Opts() => new()
        {
            ["base"] = KeylessBase,
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        };

        if (0 < credential.Count)
        {
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(TestRunner.AtPath(Opts())));
            Assert.True("auth_required" == err.Code, err.Message);
            foreach (var name in credential)
            {
                Assert.True(err.Message.Contains(name), name + ": " + err.Message);
            }
            Assert.True(err.Message.Contains(NullAt(TestRunner.PathOf("auth"))), err.Message);
            Assert.True(0 == sent.Count, "a refused client sent a request");
            Console.WriteLine("keyless: refused without " + string.Join(", ", credential));
            return;
        }

        var res = new ProjectNameSDK(TestRunner.AtPath(Opts())).Direct(new Dictionary<string, object?>
        {
            ["path"] = "/keyless",
            ["method"] = "GET",
        });
        Assert.True(Equals(res.GetValueOrDefault("ok"), true), "the request failed: " + res.GetValueOrDefault("err"));
        Assert.True(1 == sent.Count, "one request, not " + sent.Count);

        var sentHeaders = sent[0];
        var seen = urls[0] + " " + string.Join(", ", sentHeaders.Select(h => h.Key + "=" + h.Value));
        var authName = auth.GetValueOrDefault("name") as string ?? "";
        var where = auth.GetValueOrDefault("in") as string ?? "";
        var absent = new List<string> { "authorization", "cookie" };
        if (("" == where || "header" == where) && "" != authName)
        {
            absent.Add(authName.ToLowerInvariant());
        }
        foreach (var header in absent)
        {
            Assert.False(sentHeaders.ContainsKey(header), header + " was sent: " + seen);
        }
        var prefixed = new Regex(@"^(basic|bearer)\b", RegexOptions.IgnoreCase);
        foreach (var value in sentHeaders.Values)
        {
            Assert.False(prefixed.IsMatch(value), "a credential header was sent: " + seen);
        }
        if ("query" == where && "" != authName)
        {
            var query = new Uri(urls[0]).Query.TrimStart('?');
            foreach (var pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                var key = Uri.UnescapeDataString(pair.Split('=', 2)[0]);
                Assert.False(authName == key, "the credential parameter was sent: " + seen);
            }
        }
        Console.WriteLine("keyless: sent 1 request, no credential");
    }

    // The keyless client's request answered 401, through the steps an operation
    // takes from its point to its response: the error names the options the
    // scheme takes that the client has not set, and only those. With auth
    // switched off it says that, and with a credential it reads as it always has.
    [Fact]
    public void Keyless401()
    {
        var config = SdkConfig.MakeConfig();
        var options = Configured(config);
        var scheme = config.TryGetValue("schemes", out var sraw) && sraw is IList schemes && 0 < schemes.Count
            ? schemes[0] as Dictionary<string, object?> : null;
        List<string> Names(string key) =>
            ((scheme?.GetValueOrDefault(key) as IList) ?? (config.GetValueOrDefault(key) as IList) ?? new List<object?>())
            .Cast<object?>().Select(one => Convert.ToString(one) ?? "").ToList();
        var credential = Names("credential");
        var needs = Names("needs");
        if (scheme != null && Equals("hmac", scheme.GetValueOrDefault("kind")))
        {
            Console.WriteLine("keyless: skipped, the first scheme signs, which the hmac feature does");
            return;
        }
        foreach (var name in new[] { "apikey", "secret" })
        {
            if (options.GetValueOrDefault(name) is string value && "" != value)
            {
                Console.WriteLine("keyless: skipped, this SDK's config sets a credential");
                return;
            }
        }

        // What the transport was given last, by lower-cased name.
        var given = new Dictionary<string, string>();
        var fetcher = (Context _, string _, Dictionary<string, object?> fetchdef) =>
        {
            given.Clear();
            if (fetchdef.TryGetValue("headers", out var hraw) && hraw is Dictionary<string, object?> headers)
            {
                foreach (var header in headers)
                {
                    given[header.Key.ToLowerInvariant()] = Convert.ToString(header.Value) ?? "";
                }
            }
            return (object?)new Dictionary<string, object?>
            {
                ["status"] = 401,
                ["statusText"] = "Unauthorized",
                ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
                ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
                ["body"] = "{}",
            };
        };
        string Answer(Dictionary<string, object?> set)
        {
            var opts = new Dictionary<string, object?>
            {
                ["base"] = KeylessBase,
                ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
            };
            foreach (var entry in set)
            {
                opts[entry.Key] = entry.Value;
            }
            var client = new ProjectNameSDK(TestRunner.AtPath(opts));
            var utility = client.GetUtility();
            var ctx = utility.MakeContext(new Dictionary<string, object?>
            {
                ["opname"] = "list",
                ["point"] = Point(),
            }, client.GetRootCtx());
            utility.MakeSpec(ctx);
            utility.MakeRequest(ctx);
            utility.MakeResponse(ctx);
            var err = Assert.IsType<ProjectNameError>(ctx.Result?.Err);
            Assert.True("request_status" == err.Code, err.Message);
            Assert.Equal(401, ctx.Result!.Status);
            return err.Message;
        }

        var bare = "request: 401: Unauthorized";
        var named = string.Join(" and ", needs);
        string Unset(List<string> names) => ": the " + string.Join(" and ", names) +
            (1 < names.Count ? " options are" : " option is") + " not set";
        if (0 == credential.Count)
        {
            Assert.Equal(0 == needs.Count ? bare : bare + Unset(needs), Answer(new Dictionary<string, object?>()));
            Console.WriteLine("keyless: 401 names " + (0 == needs.Count ? "no option" : named));
            if (1 < needs.Count)
            {
                var others = needs.Skip(1).ToList();
                Assert.Equal(bare + Unset(needs.Take(1).ToList()),
                    Answer(others.ToDictionary(name => TestRunner.HomeOf(name), name => (object?)"k1")));
                Console.WriteLine("keyless: 401 with " + string.Join(" and ", others) + " set names " + needs[0]);
            }
        }
        if (0 < needs.Count)
        {
            Assert.Equal(bare + ": auth is switched off for this client",
                Answer(new Dictionary<string, object?> { ["auth"] = null }));
            Console.WriteLine("keyless: 401 with auth off says so");
        }
        var keyed = Answer((0 < needs.Count ? needs : new List<string> { "apikey" })
            .ToDictionary(name => TestRunner.HomeOf(name), name => (object?)"k1"));
        Assert.Equal(bare, keyed);
        Console.WriteLine("keyless: 401 with a credential reads " + keyed);
        if (0 < credential.Count)
        {
            return;
        }

        // The caller's own header under the scheme's name, its first letter upper
        // case: where it went out, the refusal names no option.
        var auth = (scheme != null && scheme.TryGetValue("auth", out var araw) &&
                araw is Dictionary<string, object?> a ? a : null)
            ?? (options.TryGetValue("auth", out var oaraw) && oaraw is Dictionary<string, object?> oa ? oa : null)
            ?? new Dictionary<string, object?>();
        // The config omits the name where it is the default.
        var lower = (auth.GetValueOrDefault("name") as string ?? (0 < needs.Count ? "authorization" : "")).ToLowerInvariant();
        var where = auth.GetValueOrDefault("in") as string ?? "";
        if (!("" == where || "header" == where) || "" == lower)
        {
            Console.WriteLine("keyless: 401 with the caller's own header: none, the scheme places no header");
            return;
        }
        var own = lower.Substring(0, 1).ToUpperInvariant() + lower.Substring(1);
        int sent = 0, read = 0, removed = 0;
        foreach (var off in new[] { false, true })
        {
            var set = new Dictionary<string, object?>
            {
                ["headers"] = new Dictionary<string, object?> { [own] = "OWN01" },
            };
            if (off)
            {
                set["auth"] = null;
            }
            var said = Answer(set);
            if ("OWN01" == given.GetValueOrDefault(lower))
            {
                sent++;
                Assert.True(bare == said, own + " went out, yet the refusal reads: " + said);
                read++;
            }
            else
            {
                removed++;
                Assert.True(0 == needs.Count || said.StartsWith(bare + ": "), said);
            }
        }
        Console.WriteLine("keyless: 401 with the caller's own header: sent " + sent + ", bare " + read
            + (0 < removed ? ", removed " + removed : ""));
    }

    // A path inside another option's earlier or retired path is refused as that one.
    private static bool Covered(string path)
    {
        return SdkOption.ENTRIES.Any(entry =>
            entry.Was.Any(was => path.StartsWith(was + ".", StringComparison.Ordinal))
            || (null != entry.Retired && path.StartsWith(entry.Path + ".", StringComparison.Ordinal)));
    }

    private static void RefusedWith(Dictionary<string, object?> options, string code, string words)
    {
        var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(options));
        Assert.True(code == err.Code, err.Message);
        Assert.True(err.Message.Contains(words), words + ": " + err.Message);
    }

    // Where the model moves an option, its earlier path is refused, naming where
    // it is set now; a retired option is refused; the first required one, unset,
    // is refused outside test mode.
    [Fact]
    public void RefusesAnOptionWhereItWas()
    {
        int moved = 0, retired = 0, required = 0;
        Dictionary<string, object?> Off() =>
            TestRunner.AtPath(new Dictionary<string, object?> { ["auth"] = null });
        const string given = "probe-was-q9";
        foreach (var entry in SdkOption.ENTRIES)
        {
            foreach (var was in entry.Was)
            {
                if (Covered(was))
                {
                    continue;
                }
                var opts = Off();
                StructUtils.SetPath(opts, was, given);
                RefusedWith(opts, "option_moved", "the " + was + " option has moved: set " + entry.Path + " instead");
                moved++;
            }
            if (null != entry.Retired && !Covered(entry.Path))
            {
                var opts = Off();
                StructUtils.SetPath(opts, entry.Path, given);
                RefusedWith(opts, "option_retired", "the " + entry.Path + " option is retired" +
                    ("" == entry.Retired ? "" : ": " + entry.Retired));
                retired++;
            }
            if (entry.Required && 0 == required)
            {
                RefusedWith(Off(), "option_required", "the " + entry.Path + " option is required");
                // A required option unset refuses no test client.
                ProjectNameSDK.TestSDK(null, null);
                required++;
            }
        }
        Console.WriteLine("refusals: " + moved + " moved, " + retired + " retired, " + required + " required");
    }

    // A built client's options are fixed: a header written into its options, a
    // base replaced there and a new map in their place each reach no request,
    // whether sent directly or by an operation's steps.
    [Fact]
    public void AWriteIntoTheOptionsChangesNoRequest()
    {
        var sent = new List<string>();
        var fetcher = (Context _, string fullurl, Dictionary<string, object?> fetchdef) =>
        {
            var line = new List<string> { fullurl.StartsWith(KeylessBase, StringComparison.Ordinal) ? "base" : fullurl };
            if (fetchdef.GetValueOrDefault("headers") is Dictionary<string, object?> headers)
            {
                line.AddRange(headers.Keys.Select(name => name.ToLowerInvariant())
                    .Where(name => name.StartsWith("x-probe-", StringComparison.Ordinal))
                    .OrderBy(name => name, StringComparer.Ordinal));
            }
            sent.Add(string.Join(" ", line));
            return (object?)Answered();
        };
        var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = KeylessBase,
            ["auth"] = null,
            ["headers"] = new Dictionary<string, object?> { ["x-probe-a"] = "1" },
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        }));
        void Call()
        {
            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/probe", ["method"] = "GET" });
            Assert.True(Equals(res.GetValueOrDefault("ok"), true), "the probe request failed: " + res.GetValueOrDefault("err"));
            var utility = client.GetUtility();
            var ctx = utility.MakeContext(new Dictionary<string, object?>
            {
                ["opname"] = "list",
                ["point"] = Point(),
            }, client.GetRootCtx());
            utility.MakeSpec(ctx);
            utility.MakeRequest(ctx);
            utility.MakeResponse(ctx);
            Assert.True(null == ctx.Result?.Err, ctx.Result?.Err?.Message);
        }

        Call();
        var root = client.GetRootCtx();
        var headers = Assert.IsType<Dictionary<string, object?>>(SdkOption.Walk(root.Options, TestRunner.PathOf("headers")));
        headers["x-probe-b"] = "2";
        Call();
        const string written = "https://written.example.test";
        StructUtils.SetPath(root.Options, TestRunner.PathOf("base"), written);
        Call();
        root.Options = TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = written,
            ["headers"] = new Dictionary<string, object?> { ["x-probe-c"] = "3" },
        });
        Call();

        Assert.Equal(Enumerable.Repeat("base x-probe-a", 8).ToList(), sent);
        var held = TestRunner.AtHome(client.OptionsMap());
        var heldHeaders = Assert.IsType<Dictionary<string, object?>>(held.GetValueOrDefault("headers"));
        Assert.Equal(new List<string> { "x-probe-a" },
            heldHeaders.Keys.Where(name => name.StartsWith("x-probe-", StringComparison.Ordinal)).ToList());
        Assert.Equal(KeylessBase, held.GetValueOrDefault("base"));
    }

    // Outside this SDK the root context's options take no assignment, and the
    // client's own are fixed when it is built.
    [Fact]
    public void TheOptionsTakeNoAssignment()
    {
        var setter = typeof(Context).GetProperty("Options")?.SetMethod;
        Assert.True(null != setter && setter.IsAssembly, "the context's options are assigned through " +
            (setter?.ToString() ?? "a public field"));
        var held = typeof(ProjectNameSDK).GetField("_options",
            System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance);
        Assert.True(null != held && held.IsPrivate && held.IsInitOnly, "the client's options are " + held);
    }

    // An invalid option is refused as the SDK's own error, its message the
    // struct port's: as it is, or cleaned of the credential it quotes.
    [Fact]
    public void RefusesAnInvalidOption()
    {
        const string plain = "INVALID-p4q5r6";
        const string secret = "INVALID-k1j2h3";
        foreach (var (given, apikey) in new (string, string?)[] { (plain, null), (secret, secret) })
        {
            var opts = new Dictionary<string, object?> { ["base"] = KeylessBase, ["headers"] = given };
            if (null != apikey)
            {
                opts["apikey"] = apikey;
            }
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(TestRunner.AtPath(opts)));
            Assert.True("options_invalid" == err.Code, err.Message);
            Assert.True(err.Message.Contains(TestRunner.PathOf("headers")), err.Message);
            Assert.True((null == apikey) == err.Message.Contains(given), err.Message);
        }
    }

    // A call's own headers, in its control, reach that call alone: a name in any
    // case replaces the client's, null removes one, and a credential is masked.
    [Fact]
    public void HeadersInACallsControlReachThatCallAlone()
    {
        var sent = new List<string>();
        var fetcher = (Context _, string _, Dictionary<string, object?> fetchdef) =>
        {
            var probes = new List<string>();
            if (fetchdef.GetValueOrDefault("headers") is Dictionary<string, object?> headers)
            {
                foreach (var header in headers)
                {
                    var name = header.Key.ToLowerInvariant();
                    if (name.StartsWith("x-probe-", StringComparison.Ordinal))
                    {
                        probes.Add(name + "=" + Convert.ToString(header.Value));
                    }
                }
            }
            sent.Add(string.Join(" ", probes.OrderBy(probe => probe, StringComparer.Ordinal)));
            return (object?)Answered();
        };
        var client = new ProjectNameSDK(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = KeylessBase,
            ["auth"] = null,
            ["headers"] = new Dictionary<string, object?> { ["x-probe-a"] = "1", ["x-probe-b"] = "2" },
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        }));
        void Call(Dictionary<string, object?>? headers)
        {
            var args = new Dictionary<string, object?> { ["path"] = "/probe", ["method"] = "GET" };
            if (null != headers)
            {
                args["ctrl"] = new Dictionary<string, object?> { ["headers"] = headers };
            }
            var res = client.Direct(args);
            Assert.True(Equals(res.GetValueOrDefault("ok"), true), "the probe request failed: " + res.GetValueOrDefault("err"));
        }

        const string token = "call-token-k3v8";
        Call(new Dictionary<string, object?> { ["X-Probe-A"] = "9", ["x-probe-b"] = null, ["x-probe-c"] = "3" });
        Call(null);
        Call(new Dictionary<string, object?> { ["Authorization"] = "Bearer " + token });

        Assert.Equal(3, sent.Count);
        Assert.Equal("x-probe-a=9 x-probe-c=3", sent[0]);
        Assert.Equal("x-probe-a=1 x-probe-b=2", sent[1]);
        var seen = Convert.ToString(client.GetUtility().Clean(client.GetRootCtx(), "sent Bearer " + token)) ?? "";
        Assert.True(!seen.Contains(token), "a call's credential header is masked: " + seen);

        // Where the scheme places its credential in a header, a call's own goes in its place.
        var config = SdkConfig.MakeConfig();
        var scheme = config.GetValueOrDefault("schemes") is IList schemes && 0 < schemes.Count
            ? schemes[0] as Dictionary<string, object?> : null;
        var auth = scheme?.GetValueOrDefault("auth") as Dictionary<string, object?>
            ?? Configured(config).GetValueOrDefault("auth") as Dictionary<string, object?>;
        var where = auth?.GetValueOrDefault("in") as string ?? "";
        var key = SdkOption.OPTION["apikey"];
        if (null == auth || Equals("hmac", scheme?.GetValueOrDefault("kind")) ||
            !("" == where || "header" == where) || null == key || !key.Active)
        {
            Console.WriteLine("construction: no scheme sends a credential header, so a call's own goes unpinned");
            return;
        }
        var keyed = TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["base"] = KeylessBase,
            ["apikey"] = "client-key-q7",
            ["auth"] = new Dictionary<string, object?> { ["name"] = "x-probe-key" },
            ["feature"] = new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?> { ["active"] = false },
            },
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        });
        var credential = (scheme?.GetValueOrDefault("credential") as IList)
            ?? (config.GetValueOrDefault("credential") as IList) ?? new List<object?>();
        foreach (var name in credential)
        {
            StructUtils.SetPath(keyed, Convert.ToString(name), "client-key-q7");
        }
        sent.Clear();
        client = new ProjectNameSDK(keyed);
        Call(new Dictionary<string, object?> { ["X-Probe-Key"] = "call-key-w2" });
        Assert.Equal(new List<string> { "x-probe-key=call-key-w2" }, sent);
    }
}
