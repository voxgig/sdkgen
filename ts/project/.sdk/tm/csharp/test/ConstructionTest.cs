// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused. An option set
// where it was, or in a form it no longer takes, is refused, a built client's
// options are fixed, and a call's own headers reach that call alone.

using System.Collections;
using System.Text;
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

    // Whether the config itself sets a credential the first scheme reads.
    private static bool Keyed(Dictionary<string, object?> options)
    {
        return TestRunner.Credential("").Keys.Any(id => SdkOption.Walk(options, id) is string value && "" != value);
    }

    // Options holding a value at each of these paths.
    private static Dictionary<string, object?> Holding(IEnumerable<string> paths, object? value)
    {
        var opts = new Dictionary<string, object?>();
        foreach (var path in paths)
        {
            TestRunner.Place(opts, path, value);
        }
        return opts;
    }

    private static Dictionary<string, object?> Off() => new() { ["active"] = false };

    // Options for a client of its own base with auth switched off.
    private static Dictionary<string, object?> Quiet(Dictionary<string, object?> opts)
    {
        return new Dictionary<string, object?>(opts) { ["base"] = KeylessBase, ["auth"] = Off() };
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
        if (Keyed(options))
        {
            Console.WriteLine("keyless: skipped, this SDK's config sets a credential");
            return;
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
            Assert.True(err.Message.Contains("set " + TestRunner.PathOf("auth.active") + " to false"), err.Message);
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
        if (Keyed(options))
        {
            Console.WriteLine("keyless: skipped, this SDK's config sets a credential");
            return;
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
                Assert.Equal(bare + Unset(needs.Take(1).ToList()), Answer(Holding(others, "k1")));
                Console.WriteLine("keyless: 401 with " + string.Join(" and ", others) + " set names " + needs[0]);
            }
        }
        if (0 < needs.Count)
        {
            Assert.Equal(bare + ": auth is switched off for this client",
                Answer(new Dictionary<string, object?> { ["auth"] = Off() }));
            Console.WriteLine("keyless: 401 with auth off says so");
        }
        var keyed = Answer(0 < needs.Count ? Holding(needs, "k1") : TestRunner.Credential("k1"));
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
                set["auth"] = Off();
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

    // Where the model moves or retires an option, a caller setting it at its
    // earlier path is refused, naming where to set it now: every option that
    // path moved to.
    [Fact]
    public void RefusesAMovedOrRetiredOption()
    {
        var name = SdkName();
        var retired = SdkOption.ENTRIES.Where(entry => null != entry.Retired).ToList();
        var paths = SdkOption.ENTRIES.Where(entry => entry.Active).SelectMany(entry => entry.Was).Distinct().ToList();
        foreach (var was in paths)
        {
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(Placed(was, "x")));
            Assert.True("option_moved" == err.Code, err.Message);
            Assert.Equal(name + ": the " + was + " option has moved: set " + MovedTo(was) + " instead",
                err.Message);
        }
        foreach (var entry in retired)
        {
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(Placed(entry.Path, "x")));
            Assert.True("option_retired" == err.Code, err.Message);
            Assert.Equal(name + ": the " + entry.Path + " option is retired: " + entry.Retired, err.Message);
        }
        Console.WriteLine("construction: refused " + paths.Count + " moved and " + retired.Count +
            " retired option(s)");
    }

    // An option set in a form it no longer takes is refused, naming the form now:
    // null for a map, a string for a list, an integer or a map, a number for a map.
    [Fact]
    public void RefusesAnOptionInAnEarlierForm()
    {
        var name = SdkName();
        var seen = new HashSet<string>();
        foreach (var entry in SdkOption.ENTRIES)
        {
            var earlier = entry.Earlier;
            if (null == earlier || !seen.Add(earlier.At + " " + earlier.From))
            {
                continue;
            }
            var err = Assert.Throws<ProjectNameError>(() =>
                new ProjectNameSDK(Placed(earlier.At, Former(earlier.From))));
            Assert.True(earlier.Code == err.Code, err.Message);
            Assert.Equal(name + ": the " + earlier.At + " option " + earlier.Text, err.Message);
        }
        var auth = TestRunner.PathOf("auth");
        var nulled = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(Placed(auth, null)));
        Assert.True("option_retyped" == nulled.Code, nulled.Message);
        Assert.Equal(name + ": the " + auth + " option is a map now: pass { active: false } in place of null",
            nulled.Message);
        Console.WriteLine("construction: refused " + seen.Count + " option(s) in an earlier form");
    }

    // Given several keys it refuses, a client names the deepest, and of keys as
    // deep, the first in its option table.
    [Fact]
    public void RefusesTheDeepestKeyItIsGiven()
    {
        var refusals = Refusals();
        if (0 == refusals.Count)
        {
            Console.WriteLine("construction: this SDK refuses no option");
            return;
        }
        var first = refusals[0];
        bool Apart(Refusal other) => other.At != first.At &&
            !other.At.StartsWith(first.At + ".", StringComparison.Ordinal) &&
            !first.At.StartsWith(other.At + ".", StringComparison.Ordinal);
        var deeper = refusals.FirstOrDefault(other => Apart(other) && Depth(other.At) > Depth(first.At));
        var level = refusals.FirstOrDefault(other => Apart(other) && Depth(other.At) == Depth(first.At));
        var name = SdkName();
        foreach (var (refused, other) in new[] { (deeper, deeper), (first, level) })
        {
            if (null == refused || null == other)
            {
                continue;
            }
            // The later key first, so the order a caller writes them in decides nothing.
            var opts = new Dictionary<string, object?>();
            TestRunner.Place(opts, other.At, other.Value);
            TestRunner.Place(opts, first.At, first.Value);
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(opts));
            Assert.True(refused.Code == err.Code, err.Message);
            Assert.Equal(name + ": the " + refused.At + " option " + refused.Text, err.Message);
        }
    }

    private sealed record Refusal(string At, object? Value, string Code, string Text);

    // Each key the option table refuses alone, in the order a client looks for them.
    private static List<Refusal> Refusals() => SdkOption.ENTRIES.SelectMany(entry =>
        (null == entry.Earlier ? new List<Refusal>() :
            new List<Refusal> { new(entry.Earlier.At, Former(entry.Earlier.From), entry.Earlier.Code, entry.Earlier.Text) })
        .Concat((entry.Active ? entry.Was : Array.Empty<string>())
            .Select(was => new Refusal(was, "x", "option_moved", "has moved: set " + MovedTo(was) + " instead")))
        .Concat(null == entry.Retired ? new List<Refusal>() :
            new List<Refusal> { new(entry.Path, "x", "option_retired", "is retired: " + entry.Retired) })
        .Concat(null == entry.Unused ? new List<Refusal>() : entry.Was.Prepend(entry.Path).Where(Unmoved)
            .Select(at => new Refusal(at, "x", "option_unused", "is not used: " + entry.Unused))))
        .ToList();

    private static bool Unmoved(string at) => !SdkOption.ENTRIES.Any(entry => entry.Active && entry.Was.Contains(at));

    // A credential option no scheme of the SDK reads is refused, naming why: at
    // its own path, and at a former path no active option lists, with the reason
    // of the first option by id that lists it.
    [Fact]
    public void RefusesAnOptionNoSchemeReads()
    {
        var cases = new List<(string At, string Why)>();
        foreach (var entry in SdkOption.ENTRIES.Where(entry => null != entry.Unused))
        {
            foreach (var at in entry.Was.Prepend(entry.Path).Where(Unmoved))
            {
                if (!cases.Any(c => c.At == at)) cases.Add((at, entry.Unused!));
            }
        }
        if (0 == cases.Count)
        {
            Console.WriteLine("SKIP RefusesAnOptionNoSchemeReads: a scheme of this SDK reads each credential option");
            return;
        }
        var name = SdkName();
        foreach (var (at, why) in cases)
        {
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(Placed(at, "x")));
            Assert.True("option_unused" == err.Code, err.Message);
            Assert.Equal(name + ": the " + at + " option is not used: " + why, err.Message);
        }
        Console.WriteLine("construction: refused " + cases.Count + " option(s) no scheme reads");
    }

    // Where an option set at a former path is set now: each option that names it.
    private static string MovedTo(string was) => string.Join(" or ", SdkOption.ENTRIES
        .Where(entry => entry.Active && entry.Was.Contains(was)).Select(entry => entry.Path)
        .OrderBy(path => path, StringComparer.Ordinal));

    private static int Depth(string path) => path.Split('.').Length;

    // A value of the kind an earlier form took.
    private static object? Former(string from) => from switch
    {
        "null" => null,
        "string" => "x",
        "number" => 20,
        "map" => new Dictionary<string, object?> { ["former"] = "x" },
        "list" => new List<object?> { "x" },
        "boolean" => true,
        _ => new object(),
    };

    // A base URL variable left unset is refused, and the refusal, which quotes
    // the base URL, is cleaned of a credential that URL carries.
    [Fact]
    public void AServerVariableRefusalIsCleaned()
    {
        const string secret = "ZZSECRET9";
        var opts = Quiet(new Dictionary<string, object?>
        {
            ["clean"] = new Dictionary<string, object?> { ["values"] = new List<object?> { secret } },
        });
        opts["base"] = "https://zzuser:" + secret + "@api.example.test/bot{zzvar}";
        var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(TestRunner.AtPath(opts)));
        Assert.True("server_var_required" == err.Code, err.Message);
        Assert.Contains("the server variable 'zzvar' is required", err.Message);
        Assert.DoesNotContain(secret, err.Message);
    }

    // The first required option, unset, is refused outside test mode.
    [Fact]
    public void RefusesARequiredOptionUnset()
    {
        var entry = SdkOption.ENTRIES.FirstOrDefault(entry => entry.Required);
        if (null == entry)
        {
            Console.WriteLine("construction: this SDK requires no option");
            return;
        }
        var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(TestRunner.AtPath(
            new Dictionary<string, object?> { ["auth"] = Off() })));
        Assert.True("option_required" == err.Code, err.Message);
        Assert.True(err.Message.Contains("the " + entry.Path + " option is required"), err.Message);
        // A required option unset refuses no test client.
        ProjectNameSDK.TestSDK(null, null);
    }

    // The test option alone puts the client in test mode, its feature on.
    [Fact]
    public void TheTestOptionSwitchesTheTestFeatureOn()
    {
        if (null == StructUtils.GetProp(SdkConfig.MakeConfig().GetValueOrDefault("feature"), "test"))
        {
            Console.WriteLine("construction: this SDK does not generate the test feature");
            return;
        }
        var client = new ProjectNameSDK(Placed(TestRunner.PathOf("test.active"), true));
        var root = client.GetRootCtx();
        Assert.True(Equals(true, SdkOption.Option(root, SdkOption.DERIVED.TestMode)), "not in test mode");
        Assert.True(Equals(true, SdkOption.FeatureOption(root, "test", "active")), "the test feature is off");
        Assert.True(Equals(true, SdkOption.Walk(client.Options(), SdkOption.FeaturePath("test", "active"))),
            "the resolved options leave the test feature off");
    }

    // A list replaces the default whole, where a merge by index would keep the
    // default's tail: the client's own, the project config's and a feature's.
    [Fact]
    public void AListReplacesItsDefault()
    {
        var entry = SdkOption.OPTION["allow.method"];
        if (entry?.Default is not IList dflt)
        {
            Console.WriteLine("construction: this SDK has no allow.method list");
            return;
        }
        var path = entry.Path;
        static List<string>? Listed(object? value) =>
            (value as IList)?.Cast<object?>().Select(item => Convert.ToString(item) ?? "").ToList();
        object? Made(Dictionary<string, object?> opts, string at) =>
            SdkOption.Walk(new ProjectNameSDK(TestRunner.AtPath(Quiet(opts))).Options(), at);
        Assert.Equal(new List<string> { "DELETE" }, Listed(Made(Placed(path, new List<object?> { "DELETE" }), path)));
        Assert.Equal(Listed(dflt), Listed(Made(new Dictionary<string, object?>(), path)));

        var client = new ProjectNameSDK(TestRunner.AtPath(Quiet(new Dictionary<string, object?>())));
        var utility = client.GetUtility();
        var config = new Dictionary<string, object?>(SdkConfig.SharedConfig());
        var cfgopts = StructUtils.Clone(config.GetValueOrDefault("options") ?? new Dictionary<string, object?>())
            as Dictionary<string, object?> ?? new Dictionary<string, object?>();
        TestRunner.Place(cfgopts, path, new List<object?> { "GET", "POST", "PUT" });
        config["options"] = cfgopts;
        object? FromConfig(Dictionary<string, object?> opts)
        {
            var ctx = utility.MakeContext(new Dictionary<string, object?>
            {
                ["client"] = client,
                ["utility"] = utility,
                ["options"] = TestRunner.AtPath(Quiet(opts)),
                ["config"] = config,
            }, client.GetRootCtx());
            return SdkOption.Walk(utility.MakeOptions(ctx), path);
        }
        Assert.Equal(new List<string> { "DELETE" }, Listed(FromConfig(Placed(path, new List<object?> { "DELETE" }))));
        Assert.Equal(new List<string> { "GET", "POST", "PUT" }, Listed(FromConfig(new Dictionary<string, object?>())));

        if (null != StructUtils.GetProp(config.GetValueOrDefault("feature"), "retry"))
        {
            var statuses = SdkOption.FeaturePath("retry", "statuses");
            var opts = Placed(SdkOption.FeaturePath("retry", "active"), true);
            TestRunner.Place(opts, statuses, new List<object?> { 503 });
            Assert.Equal(new List<string> { "503" }, Listed(Made(opts, statuses)));
        }
    }

    // Each map an option with a default sits in: an empty one is filled, and a
    // value of another kind is refused, never replaced by the defaults. So is one
    // in place of the feature map that test mode switches the mock on in.
    [Fact]
    public void RefusesAValueGivenWhereAnOptionTakesAMap()
    {
        var typed = SdkOption.ENTRIES.Where(entry => entry.Active && null != entry.Default).ToList();
        var maps = typed.SelectMany(entry =>
        {
            var keys = entry.Path.Split('.');
            return Enumerable.Range(1, keys.Length - 1).Select(n => string.Join(".", keys.Take(n)));
        }).Distinct().OrderBy(path => path, StringComparer.Ordinal).ToList();
        Assert.True(0 < maps.Count, "this SDK's table has no option with a default inside a map");

        foreach (var path in maps)
        {
            var empty = Placed(TestRunner.PathOf("base"), KeylessBase);
            TestRunner.Place(empty, path, new Dictionary<string, object?>());
            TestRunner.Place(empty, TestRunner.PathOf("auth.active"), false);
            var resolved = new ProjectNameSDK(empty).Options();
            foreach (var entry in typed.Where(entry => entry.Path.StartsWith(path + ".")))
            {
                Assert.Equal(StructUtils.Jsonify(entry.Default, 0),
                    StructUtils.Jsonify(SdkOption.Walk(resolved, entry.Path), 0));
            }
        }

        var cases = maps.SelectMany(path => new object?[] { 123, "x" }.Select(value => Placed(path, value)))
            .Concat(new[] { SdkOption.OPTION["feature"]!.Path, TestRunner.PathOf("feature.test") }.Select(path =>
            {
                var opts = Placed(path, 5);
                TestRunner.Place(opts, SdkOption.OPTION["test.active"]!.Path, true);
                return opts;
            })).ToList();
        foreach (var opts in cases)
        {
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(opts));
            Assert.True("options_invalid" == err.Code, err.Code + ": " + err.Message);
        }
        Console.WriteLine("construction: refused " + cases.Count + " value(s) given where a map is expected");
    }

    private static List<Dictionary<string, object?>> Schemes() =>
        (SdkConfig.MakeConfig().GetValueOrDefault("schemes") as IList)?.Cast<object?>()
            .OfType<Dictionary<string, object?>>().ToList() ?? new List<Dictionary<string, object?>>();

    private static string Where(Dictionary<string, object?> scheme) =>
        StructUtils.GetProp(scheme.GetValueOrDefault("auth"), "in") as string ?? "header";

    // Whether the binding test sends through a scheme: it places a credential
    // where the primary scheme does.
    private static bool Places(List<Dictionary<string, object?>> schemes, Dictionary<string, object?> scheme) =>
        "hmac" != (scheme.GetValueOrDefault("kind") as string ?? "") && Where(schemes[0]) == Where(scheme);

    // xunit 2 skips a test only by the attribute it reads when it finds the
    // test, so the binding test's reason to skip is decided there.
    private sealed class BindingFactAttribute : FactAttribute
    {
        public BindingFactAttribute()
        {
            var schemes = Schemes();
            if (0 == schemes.Count)
            {
                Skip = "this SDK declares no scheme";
            }
            else if (!schemes.Any(scheme => Places(schemes, scheme)))
            {
                Skip = "no scheme of this SDK places a credential where its primary does";
            }
        }
    }

    // The credential a caller sets at the options a scheme binds goes out as the
    // scheme places it, for each scheme that places one where the primary does;
    // with auth switched off, none goes out.
    [BindingFact]
    public void TheCredentialGoesWhereTheSchemeBindsIt()
    {
        var schemes = Schemes();
        var primary = Where(schemes[0]);
        var urls = new List<string>();
        var sent = new List<Dictionary<string, string>>();
        var fetcher = (Context _, string fullurl, Dictionary<string, object?> fetchdef) =>
        {
            var headers = new Dictionary<string, string>();
            if (fetchdef.GetValueOrDefault("headers") is Dictionary<string, object?> given)
            {
                foreach (var header in given)
                {
                    headers[header.Key.ToLowerInvariant()] = Convert.ToString(header.Value) ?? "";
                }
            }
            urls.Add(fullurl);
            sent.Add(headers);
            return (object?)Answered();
        };
        var kinds = new List<string>();
        for (var i = 0; i < schemes.Count; i++)
        {
            var scheme = schemes[i];
            var kind = scheme.GetValueOrDefault("kind") as string ?? "";
            if (!Places(schemes, scheme))
            {
                continue;
            }
            var opts = new Dictionary<string, object?>
            {
                ["base"] = KeylessBase,
                ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
            };
            var slots = TestRunner.SlotIds(scheme);
            for (var at = 0; at < slots.Count; at++)
            {
                TestRunner.Place(opts, slots[at], 0 == at ? "k1" : "p1");
            }
            if (0 < i)
            {
                TestRunner.Place(opts, "auth.scheme", scheme.GetValueOrDefault("name"));
            }
            var auth = scheme.GetValueOrDefault("auth") as Dictionary<string, object?> ?? new Dictionary<string, object?>();
            var authName = auth.GetValueOrDefault("name") as string ?? "";
            var header = ("" == authName ? "authorization" : authName).ToLowerInvariant();
            var prefix = auth.GetValueOrDefault("prefix") as string ?? "";
            var value = "basic" == kind ? Convert.ToBase64String(Encoding.UTF8.GetBytes("k1:p1")) : "k1";
            foreach (var on in new[] { true, false })
            {
                var given = new Dictionary<string, object?>(opts);
                if (!on)
                {
                    var authopts = given.GetValueOrDefault("auth") is Dictionary<string, object?> held
                        ? new Dictionary<string, object?>(held) : new Dictionary<string, object?>();
                    authopts["active"] = false;
                    given["auth"] = authopts;
                }
                var res = new ProjectNameSDK(TestRunner.AtPath(given))
                    .Direct(new Dictionary<string, object?> { ["path"] = "/bound", ["method"] = "GET" });
                Assert.True(Equals(res.GetValueOrDefault("ok"), true), "the request failed: " + res.GetValueOrDefault("err"));
                var headers = sent[^1];
                var query = new Dictionary<string, string>();
                foreach (var pair in new Uri(urls[^1]).Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
                {
                    var parts = pair.Split('=', 2);
                    query[Uri.UnescapeDataString(parts[0])] = Uri.UnescapeDataString(1 < parts.Length ? parts[1] : "");
                }
                var seen = urls[^1] + " " + string.Join(", ", headers.Select(h => h.Key + "=" + h.Value));
                var got = primary switch
                {
                    "query" => query.GetValueOrDefault(authName),
                    "cookie" => (headers.GetValueOrDefault("cookie") ?? "").Split(';').Select(part => part.Trim())
                        .Where(part => part.StartsWith(authName + "=", StringComparison.Ordinal))
                        .Select(part => part.Substring(authName.Length + 1)).FirstOrDefault(),
                    _ => headers.GetValueOrDefault(header),
                };
                if (on)
                {
                    Assert.True(("header" == primary && "" != prefix ? prefix + " " + value : value) == got,
                        "the credential went out as " + got + ": " + seen);
                }
                else
                {
                    Assert.True(null == got, "auth is off, yet the credential went out: " + seen);
                }
            }
            kinds.Add(kind);
        }
        Console.WriteLine("construction: a credential bound by " + string.Join(", ", kinds) +
            " goes where its scheme places it, and none with auth off");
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
            ["auth"] = Off(),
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
        var held = TestRunner.AtHome(client.Options());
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
        foreach (var (given, keyed) in new (string, bool)[] { (plain, false), (secret, true) })
        {
            var opts = new Dictionary<string, object?> { ["base"] = KeylessBase, ["headers"] = given };
            var credential = keyed ? TestRunner.Credential(secret) : new Dictionary<string, object?>();
            foreach (var kv in credential)
            {
                TestRunner.Place(opts, kv.Key, kv.Value);
            }
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(TestRunner.AtPath(opts)));
            Assert.True("options_invalid" == err.Code, err.Message);
            Assert.True(err.Message.Contains(TestRunner.PathOf("headers")), err.Message);
            Assert.True((0 == credential.Count) == err.Message.Contains(given), err.Message);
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
            ["auth"] = Off(),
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
        var key = SdkOption.OPTION[TestRunner.SlotIds(scheme).FirstOrDefault() ?? ""];
        if (null == auth || Equals("hmac", scheme?.GetValueOrDefault("kind")) ||
            !("" == where || "header" == where) || null == key || !key.Active)
        {
            Console.WriteLine("construction: no scheme sends a credential header, so a call's own goes unpinned");
            return;
        }
        var keyed = new Dictionary<string, object?>
        {
            ["base"] = KeylessBase,
            ["auth"] = new Dictionary<string, object?> { ["name"] = "x-probe-key" },
            ["feature"] = new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?> { ["active"] = false },
            },
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        };
        var credential = (scheme?.GetValueOrDefault("credential") as IList)?.Cast<object?>()
            ?? (config.GetValueOrDefault("credential") as IList)?.Cast<object?>() ?? new List<object?>();
        foreach (var name in TestRunner.SlotIds(scheme).Concat(credential.Select(name => Convert.ToString(name) ?? "")))
        {
            TestRunner.Place(keyed, name, "client-key-q7");
        }
        sent.Clear();
        client = new ProjectNameSDK(TestRunner.AtPath(keyed));
        Call(new Dictionary<string, object?> { ["X-Probe-Key"] = "call-key-w2" });
        Assert.Equal(new List<string> { "x-probe-key=call-key-w2" }, sent);
    }

    // The SDK's name, as its errors begin.
    private static string SdkName()
    {
        return StructUtils.GetProp(SdkConfig.MakeConfig().GetValueOrDefault("main"), "name") is string name
            && "" != name ? name : "SDK";
    }

    // Options holding one value, at a dotted path.
    private static Dictionary<string, object?> Placed(string path, object? value)
    {
        var opts = new Dictionary<string, object?>();
        TestRunner.Place(opts, path, value);
        return opts;
    }
}
