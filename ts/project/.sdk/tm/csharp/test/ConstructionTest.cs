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

    // The active feature that resolves the credential, in these options.
    private static string? Resolver(Dictionary<string, object?>? options) =>
        new[] { "secrets", "station" }.FirstOrDefault(name =>
            Equals(true, SdkOption.Walk(options, SdkOption.FeaturePath(name, "active"))));

    // Why a config that starts such a feature leaves the keyless tests nothing to prove.
    private static string? Resolved()
    {
        var client = new ProjectNameSDK(TestRunner.AtPath(Quiet(new Dictionary<string, object?>())));
        var name = Resolver(client.Options());
        return null == name ? null : "keyless: skipped, the " + name + " feature resolves the credential";
    }

    [Fact]
    public void AnActiveStationResolvesTheCredential()
    {
        static Dictionary<string, object?>? Station(bool active) => TestRunner.AtPath(new()
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["station"] = new Dictionary<string, object?> { ["active"] = active },
            },
        });
        Assert.Equal("station", Resolver(Station(true)));
        Assert.Null(Resolver(Station(false)));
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

    // The sets of schemes a client chooses between, and the first.
    private static readonly List<Dictionary<string, object?>> Sets =
        TestRunner.Sets().OfType<Dictionary<string, object?>>().ToList();
    private static readonly Dictionary<string, object?>? First = Sets.FirstOrDefault();

    private static List<string> Strings(object? list) =>
        (list as IList)?.Cast<object?>().Select(one => Convert.ToString(one) ?? "").ToList() ?? new List<string>();

    private static string IdPath(string id) => SdkOption.OPTION[id]?.Path ?? id;

    private static List<Dictionary<string, object?>> SchemesOf(Dictionary<string, object?>? set) =>
        SdkOption.SetSchemes(set);

    private static string NameOf(Dictionary<string, object?>? node) => node?.GetValueOrDefault("name") as string ?? "";

    private static string KindOf(Dictionary<string, object?>? node) => node?.GetValueOrDefault("kind") as string ?? "";

    private static Dictionary<string, object?>? FirstScheme(Dictionary<string, object?> config) =>
        config.GetValueOrDefault("schemes") is IList schemes && 0 < schemes.Count
            ? schemes[0] as Dictionary<string, object?> : null;

    // What the first set is refused without, the options that set it, and
    // whether it signs, by path.
    private static List<string> FirstRequired(Dictionary<string, object?> config) => null != First
        ? Strings(First.GetValueOrDefault("credential")).Select(IdPath).ToList()
        : Strings(FirstScheme(config)?.GetValueOrDefault("credential") ?? config.GetValueOrDefault("credential"));

    private static List<string> FirstNeeds(Dictionary<string, object?> config) => null != First
        ? Strings(First.GetValueOrDefault("option")).Select(IdPath).ToList()
        : Strings(FirstScheme(config)?.GetValueOrDefault("needs") ?? config.GetValueOrDefault("needs"));

    private static bool FirstSigns(Dictionary<string, object?> config) =>
        (null != First ? SchemesOf(First) : new List<Dictionary<string, object?>>
            { FirstScheme(config) ?? new Dictionary<string, object?>() }).Any(s => "hmac" == KindOf(s));

    // A header name in lower case, and with its first letter upper case.
    private static string[] Spellings(string name)
    {
        var lower = name.ToLowerInvariant();
        return new[] { lower, lower.Substring(0, 1).ToUpperInvariant() + lower.Substring(1) };
    }

    private static Dictionary<string, object?> HeadersIn(Dictionary<string, object?> fetchdef) =>
        fetchdef.GetValueOrDefault("headers") is Dictionary<string, object?> headers
            ? new Dictionary<string, object?>(headers) : new Dictionary<string, object?>();

    // The values a request carries under a header name, however it is spelled.
    private static List<string> ValuesOf(Dictionary<string, object?> headers, string name) =>
        headers.Where(header => name.Equals(header.Key, StringComparison.OrdinalIgnoreCase))
            .Select(header => Convert.ToString(header.Value) ?? "").ToList();

    private static string Shown(Dictionary<string, object?> headers) =>
        string.Join(", ", headers.Select(header => header.Key + "=" + header.Value));

    // xunit 2 has no runtime skip, so a skip is a printed reason.
    [Fact]
    public void Keyless()
    {
        var config = SdkConfig.MakeConfig();
        var options = Configured(config);
        var credential = FirstRequired(config);
        var placing = (null != First ? SchemesOf(First) : new List<Dictionary<string, object?>>
            {
                new() { ["auth"] = options.GetValueOrDefault("auth") as Dictionary<string, object?> ?? new() },
            }).Where(s => "hmac" != KindOf(s)).ToList();
        if (FirstSigns(config))
        {
            Console.WriteLine("keyless: skipped, the first scheme signs, which the hmac feature does");
            return;
        }
        if (Resolved() is string why)
        {
            Console.WriteLine(why);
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
        foreach (var scheme in placing)
        {
            var auth = scheme.GetValueOrDefault("auth") as Dictionary<string, object?> ?? new Dictionary<string, object?>();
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
            if ("query" == where && "" != authName)
            {
                var query = new Uri(urls[0]).Query.TrimStart('?');
                foreach (var pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
                {
                    var key = Uri.UnescapeDataString(pair.Split('=', 2)[0]);
                    Assert.False(authName == key, "the credential parameter was sent: " + seen);
                }
            }
        }
        var prefixed = new Regex(@"^(basic|bearer)\b", RegexOptions.IgnoreCase);
        foreach (var value in sentHeaders.Values)
        {
            Assert.False(prefixed.IsMatch(value), "a credential header was sent: " + seen);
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
        var credential = FirstRequired(config);
        var needs = FirstNeeds(config);
        if (FirstSigns(config))
        {
            Console.WriteLine("keyless: skipped, the first scheme signs, which the hmac feature does");
            return;
        }
        if (Resolved() is string why)
        {
            Console.WriteLine(why);
            return;
        }
        if (Keyed(options))
        {
            Console.WriteLine("keyless: skipped, this SDK's config sets a credential");
            return;
        }

        // The headers the transport was given last, as spelled.
        var given = new Dictionary<string, object?>();
        var fetcher = (Context _, string _, Dictionary<string, object?> fetchdef) =>
        {
            given = HeadersIn(fetchdef);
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
        var keys = 0 < needs.Count ? Holding(needs, "k1") : TestRunner.Credential("k1");
        var keyed = Answer(keys);
        Assert.Equal(bare, keyed);
        Console.WriteLine("keyless: 401 with a credential reads " + keyed);
        if (0 < credential.Count)
        {
            return;
        }

        // The caller's own header under the scheme's name, in lower case and with its
        // first letter upper case: it goes out where the client places no credential
        // and gives way to the one it places, one header either way, and the refusal
        // names no option. A set of several schemes has no one name.
        var lone = null == First || 1 == SchemesOf(First).Count;
        var auth = (null == First ? null : SchemesOf(First).FirstOrDefault()?.GetValueOrDefault("auth")
                as Dictionary<string, object?>)
            ?? options.GetValueOrDefault("auth") as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
        // The config omits the name where it is the default.
        var lower = (auth.GetValueOrDefault("name") as string ?? (0 < needs.Count ? "authorization" : "")).ToLowerInvariant();
        var where = auth.GetValueOrDefault("in") as string ?? "";
        if (!lone || !("" == where || "header" == where) || "" == lower)
        {
            Console.WriteLine("keyless: 401 with the caller's own header: none, the scheme places no header");
            return;
        }
        int sent = 0, replaced = 0, read = 0;
        foreach (var own in Spellings(lower))
        {
            foreach (var set in new[]
            {
                new Dictionary<string, object?>(),
                new Dictionary<string, object?> { ["auth"] = Off() },
                keys,
            })
            {
                var said = Answer(With(set, ("headers", new Dictionary<string, object?> { [own] = "OWN01" })));
                var values = ValuesOf(given, lower);
                var went = own + " with " + string.Join(", ", set.Keys) + ": " + Shown(given);
                Assert.True(1 == values.Count, went);
                Assert.True(ReferenceEquals(keys, set) != ("OWN01" == values[0]), went);
                Assert.True(bare == said, went + ": " + said);
                if (ReferenceEquals(keys, set))
                {
                    replaced++;
                }
                else
                {
                    sent++;
                }
                read++;
            }
        }
        Console.WriteLine("keyless: 401 with the caller's own header: sent " + sent + ", replaced " + replaced
            + ", bare " + read);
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

    private static string ActivePath(string name) => TestRunner.PathOf("feature." + name + ".active");

    // Options for a live client that turns each of these features on.
    private static Dictionary<string, object?> TurningOn(IEnumerable<string> names, bool testmode = false)
    {
        var opts = TestRunner.AtPath(Quiet(new Dictionary<string, object?>()))!;
        foreach (var name in names)
        {
            TestRunner.Place(opts, ActivePath(name), true);
        }
        if (testmode)
        {
            TestRunner.Place(opts, TestRunner.PathOf("test.active"), true);
        }
        return opts;
    }

    // The config as a model that turns the feature on leaves it.
    private static Dictionary<string, object?> SwitchedOn(string name)
    {
        var config = SdkConfig.MakeConfig();
        var inside = TestRunner.PathOf("feature") + "." + name + ".";
        var path = ActivePath(name);
        TestRunner.Place(config, path.StartsWith(inside, StringComparison.Ordinal)
            ? "feature." + name + ".options." + path.Substring(inside.Length) : "options." + path, true);
        return config;
    }

    // The options a client makes of these, each at its path, under a config.
    private static Dictionary<string, object?> MadeUnder(Dictionary<string, object?> options,
        Dictionary<string, object?> config)
    {
        var client = ProjectNameSDK.TestSDK(null, null);
        var utility = client.GetUtility();
        return utility.MakeOptions(utility.MakeContext(new Dictionary<string, object?>
        {
            ["client"] = client,
            ["utility"] = utility,
            ["options"] = options,
            ["config"] = config,
        }, client.GetRootCtx()));
    }

    // A client outside test mode has to set a required option, and one of a
    // feature's only where it turns the feature on, however it does.
    [Fact]
    public void ARequiredOption()
    {
        var required = SdkOption.ENTRIES.Where(entry => entry.Required).ToList();
        if (0 == required.Count)
        {
            Console.WriteLine("required: skipped, this SDK requires no option");
            return;
        }

        // A test client is refused for none, and shows which start with no value.
        var names = required.Select(entry => entry.Feature).OfType<string>()
            .Where(name => "test" != name).Distinct().ToList();
        var held = MadeUnder(TurningOn(names, true), SdkConfig.MakeConfig());
        var unset = required.Where(entry => SdkOption.Walk(held, entry.Path) is null or "").ToList();
        var starts = MadeUnder(TurningOn(Array.Empty<string>(), true), SdkConfig.MakeConfig());
        var own = names.Where(name => Equals(true, SdkOption.Walk(starts, ActivePath(name)))).ToList();

        var refused = 0;
        var created = 0;
        void Judge(Dictionary<string, object?> options, Dictionary<string, object?> config, List<string> on)
        {
            var want = unset.FirstOrDefault(entry => null == entry.Feature || on.Contains(entry.Feature));
            if (null == want)
            {
                MadeUnder(options, config);
                created++;
                return;
            }
            var err = Assert.Throws<ProjectNameError>(() => MadeUnder(options, config));
            Assert.True("option_required" == err.Code, err.Message);
            Assert.EndsWith(": the " + want.Path + " option is required", err.Message);
            refused++;
        }

        Judge(TurningOn(Array.Empty<string>()), SdkConfig.MakeConfig(), own);
        foreach (var name in names)
        {
            var others = own.Where(one => one != name).ToList();
            var turned = others.Append(name).ToList();
            var off = TurningOn(Array.Empty<string>());
            TestRunner.Place(off, ActivePath(name), false);
            Judge(TurningOn(new[] { name }), SdkConfig.MakeConfig(), turned);
            Judge(TurningOn(Array.Empty<string>()), SwitchedOn(name), turned);
            Judge(off, SdkConfig.MakeConfig(), others);
            Judge(off, SwitchedOn(name), others);
            if (ActivePath(name) == TestRunner.PathOf("feature") + "." + name + ".active")
            {
                var listed = TurningOn(Array.Empty<string>());
                TestRunner.Place(listed, TestRunner.PathOf("feature"), new List<object?>
                {
                    new Dictionary<string, object?> { ["name"] = name, ["active"] = true },
                }, true);
                Judge(listed, SdkConfig.MakeConfig(), turned);
            }
        }
        Console.WriteLine("required: refused " + refused + " client(s), created " + created +
            " with its feature off");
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
            TestRunner.Place(opts, SdkOption.FeaturePath("retry", "jitter"), false);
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

    // Each scheme a set sends alone, placing a credential.
    private static List<Dictionary<string, object?>> Schemes() =>
        Sets.Select(SchemesOf).Where(schemes => 1 == schemes.Count).Select(schemes => schemes[0])
            .Where(scheme => new[] { "apikey", "bearer", "basic" }.Contains(KindOf(scheme))).ToList();

    private static string Where(Dictionary<string, object?> scheme) =>
        StructUtils.GetProp(scheme.GetValueOrDefault("auth"), "in") as string ?? "header";

    // xunit 2 skips a test only by the attribute it reads when it finds the
    // test, so the binding test's reason to skip is decided there.
    private sealed class BindingFactAttribute : FactAttribute
    {
        public BindingFactAttribute()
        {
            if (0 == Schemes().Count)
            {
                Skip = "this SDK declares no scheme placing a credential that a set sends alone";
            }
        }
    }

    // The credential a caller sets at the options a scheme binds goes out as the
    // scheme places it, for each scheme a set sends alone that places one, where
    // that scheme declares it; with auth switched off, none goes out.
    [BindingFact]
    public void TheCredentialGoesWhereTheSchemeBindsIt()
    {
        var schemes = Schemes();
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
        foreach (var scheme in schemes)
        {
            var kind = KindOf(scheme);
            var primary = Where(scheme);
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
            if ("" != NameOf(scheme))
            {
                TestRunner.Place(opts, "auth.scheme", NameOf(scheme));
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
        var scheme = FirstScheme(config);
        var auth = scheme?.GetValueOrDefault("auth") as Dictionary<string, object?>
            ?? Configured(config).GetValueOrDefault("auth") as Dictionary<string, object?>;
        var where = auth?.GetValueOrDefault("in") as string ?? "";
        var key = SdkOption.OPTION[TestRunner.SlotIds(scheme).FirstOrDefault() ?? ""];
        // A first set of several schemes takes no auth.name.
        if (null == auth || Equals("hmac", scheme?.GetValueOrDefault("kind")) || 1 < SchemesOf(First).Count ||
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

    // The options a client of this SDK's own config makes, at their paths. A
    // base of its own leaves the set to the caller and the values.
    private static Dictionary<string, object?> Chose(Dictionary<string, object?> options)
    {
        var client = ProjectNameSDK.TestSDK(null, null);
        var utility = client.GetUtility();
        var given = new Dictionary<string, object?> { ["base"] = KeylessBase };
        foreach (var kv in options)
        {
            given[kv.Key] = kv.Value;
        }
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["client"] = client,
            ["utility"] = utility,
            ["options"] = TestRunner.AtPath(given),
            ["config"] = SdkConfig.MakeConfig(),
        }, client.GetRootCtx());
        return utility.MakeOptions(ctx);
    }

    private static object? ChosenSet(Dictionary<string, object?> options) =>
        SdkOption.Walk(Chose(options), TestRunner.PathOf("auth.scheme"));

    private static void RefusedBy(Dictionary<string, object?> options, string code, params string[] words)
    {
        var err = Assert.Throws<ProjectNameError>(() => Chose(options));
        Assert.True(code == err.Code, err.Code + ": " + err.Message);
        foreach (var word in words)
        {
            Assert.True(err.Message.Contains(word), word + ": " + err.Message);
        }
    }

    // These options with each key of the others set over them, a key at a time.
    private static Dictionary<string, object?> With(Dictionary<string, object?> options,
        params (string Key, object? Value)[] keys)
    {
        var out_ = new Dictionary<string, object?>(options);
        foreach (var (key, value) in keys)
        {
            out_[key] = value;
        }
        return out_;
    }

    private static Dictionary<string, object?> SchemeNamed(object? name, params (string Key, object? Value)[] more)
    {
        var auth = new Dictionary<string, object?> { ["scheme"] = name };
        foreach (var (key, value) in more)
        {
            auth[key] = value;
        }
        return auth;
    }

    private static bool HasFeature(string name) =>
        null != StructUtils.GetProp(SdkConfig.MakeConfig().GetValueOrDefault("feature"), name);

    private static bool SetSigns(Dictionary<string, object?> set) => SchemesOf(set).Any(s => "hmac" == KindOf(s));

    // A value for each option a set's schemes read, and the signer on where the
    // set signs and this SDK carries it.
    private static Dictionary<string, object?> KeysOf(Dictionary<string, object?> set)
    {
        var keys = Holding(TestRunner.SetIds(set).Select(IdPath), "v1");
        if (SetSigns(set) && HasFeature("hmac"))
        {
            TestRunner.Place(keys, TestRunner.PathOf("feature.hmac.active"), true);
        }
        return keys;
    }

    // The options with the secrets and station features off, where this SDK carries
    // them: a model that switches one on exempts every client from the refusal.
    private static Dictionary<string, object?> Quietly(Dictionary<string, object?> options)
    {
        foreach (var name in new[] { "secrets", "station" }.Where(HasFeature))
        {
            TestRunner.Place(options, TestRunner.PathOf("feature." + name + ".active"), false);
        }
        return options;
    }

    // Whether a client of a set can be built outside test mode.
    private static bool Buildable(Dictionary<string, object?> set) =>
        !SetSigns(set) || HasFeature("hmac") || 0 == Strings(set.GetValueOrDefault("credential")).Count;

    // The message of a request the server refused as unauthorized, and the headers
    // it carried as spelled, for a client of these options.
    private static (string Said, Dictionary<string, object?> Headers) Answer401(Dictionary<string, object?> options)
    {
        var headers = new Dictionary<string, object?>();
        var fetcher = (Context _, string _, Dictionary<string, object?> fetchdef) =>
        {
            headers = HeadersIn(fetchdef);
            return (object?)new Dictionary<string, object?>
            {
                ["status"] = 401,
                ["statusText"] = "Unauthorized",
                ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
                ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
                ["body"] = "{}",
            };
        };
        var opts = new Dictionary<string, object?>
        {
            ["base"] = KeylessBase,
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        };
        foreach (var kv in options)
        {
            opts[kv.Key] = kv.Value;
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
        Assert.True(401 == ctx.Result?.Status, ctx.Result?.Err?.Message);
        return (ctx.Result!.Err?.Message ?? "", headers);
    }

    // A set is named by its schemes' declared names joined by +, in any order; a
    // set of one scheme by that name, or by a kind no other scheme has. A name no
    // set sends alone, an unknown name and a shared kind are refused, listing the sets.
    [Fact]
    public void AuthSchemeNamesASet()
    {
        var named = Sets.Where(s => "" != NameOf(s) && Buildable(s)).ToList();
        if (0 == named.Count)
        {
            Console.WriteLine("SKIP AuthSchemeNamesASet: this SDK declares no named set");
            return;
        }
        var schemes = Sets.SelectMany(SchemesOf).GroupBy(NameOf).Select(g => g.First()).ToList();
        var kinds = schemes.Select(KindOf).ToList();
        var bykind = 0;
        foreach (var set in named)
        {
            var names = SchemesOf(set).Select(NameOf).ToList();
            foreach (var name in new[] { NameOf(set), string.Join("+", Enumerable.Reverse(names)) })
            {
                Assert.True(NameOf(set) == ChosenSet(With(KeysOf(set), ("auth", SchemeNamed(name)))) as string, name);
            }
            var kind = KindOf(SchemesOf(set)[0]);
            if (1 == names.Count && 1 == kinds.Count(k => kind == k) && !schemes.Any(s => kind == NameOf(s)))
            {
                Assert.True(NameOf(set) == ChosenSet(With(KeysOf(set), ("auth", SchemeNamed(kind)))) as string, kind);
                bykind++;
            }
        }
        RefusedBy(new Dictionary<string, object?> { ["auth"] = SchemeNamed("zznoset") }, "scheme_unknown",
            "'zznoset'", string.Join(", ", Sets.Select(NameOf)));
        var alone = Sets.Select(SchemesOf).Where(set => 1 == set.Count).Select(set => NameOf(set[0])).ToHashSet();
        var inner = schemes.FirstOrDefault(s => !alone.Contains(NameOf(s)));
        if (null != inner)
        {
            RefusedBy(new Dictionary<string, object?> { ["auth"] = SchemeNamed(NameOf(inner)) }, "scheme_unknown",
                "'" + NameOf(inner) + "'", NameOf(Sets.First(set => SchemesOf(set).Any(x => NameOf(inner) == NameOf(x)))));
        }
        var shared = kinds.FirstOrDefault(k => 1 < kinds.Count(x => k == x) && !schemes.Any(s => k == NameOf(s)));
        if (null != shared)
        {
            RefusedBy(new Dictionary<string, object?> { ["auth"] = SchemeNamed(shared) }, "scheme_ambiguous",
                "'" + shared + "'");
        }
        Console.WriteLine("sets: named " + named.Count + " set(s), " + bykind + " by kind, refused " +
            (1 + (null == inner ? 0 : 1) + (null == shared ? 0 : 1)) + " name(s)");
    }

    // With none named, the server in use names the set; else the first set whose
    // every option has a value; else the first, sent with what it has.
    [Fact]
    public void WithNoSetNamedTheFirstWhoseEveryOptionHasAValue()
    {
        var usable = Sets.Where(Buildable).ToList();
        if (Sets.Count < 2 || usable.Count < 2)
        {
            Console.WriteLine("SKIP WithNoSetNamedTheFirstWhoseEveryOptionHasAValue: this SDK declares one set");
            return;
        }
        var met = 0;
        foreach (var set in usable)
        {
            var given = TestRunner.SetIds(set);
            var expected = Sets.First(s => TestRunner.SetIds(s).All(id => given.Contains(id)));
            Assert.True(NameOf(expected) == ChosenSet(KeysOf(set)) as string, NameOf(set));
            if (ReferenceEquals(expected, set)) met++;
        }
        Assert.Equal(NameOf(First), ChosenSet(new Dictionary<string, object?>
        {
            ["test"] = new Dictionary<string, object?> { ["active"] = true },
        }) as string);
        var byserver = 0;
        var servers = (SdkConfig.MakeConfig().GetValueOrDefault("servers") as IList)?.Cast<object?>()
            .OfType<Dictionary<string, object?>>().Where(s => null != s.GetValueOrDefault("set")).ToList()
            ?? new List<Dictionary<string, object?>>();
        foreach (var server in servers)
        {
            var set = Sets.FirstOrDefault(s => Equals(server.GetValueOrDefault("set"), NameOf(s)));
            if (null == set || !Buildable(set)) continue;
            Assert.Equal(NameOf(set), ChosenSet(With(KeysOf(set),
                ("server", new Dictionary<string, object?> { ["name"] = server.GetValueOrDefault("name") }))) as string);
            byserver++;
        }
        Console.WriteLine("sets: chose " + met + " of " + usable.Count + " set(s) by their values, " +
            byserver + " by the server");
    }

    // Where the project requires its credential, a client no set of which it can
    // send is refused, naming every set that needs one, sets by or and options by
    // and; a set the caller names is refused without its own options, by path.
    [Fact]
    public void RefusesAClientThatCanSendNoSetNamingEach()
    {
        var required = Sets.Where(s => 0 < Strings(s.GetValueOrDefault("credential")).Count).ToList();
        var first = Strings(First?.GetValueOrDefault("credential"));
        if (0 == required.Count || 0 == first.Count)
        {
            Console.WriteLine("SKIP RefusesAClientThatCanSendNoSetNamingEach: " +
                "this SDK's project requires no credential of its first set");
            return;
        }
        var words = 1 < required.Count
            ? "set " + string.Join(", or ", required.Select(s => string.Join(" and ",
                Strings(s.GetValueOrDefault("credential")).Select(id => "`" + IdPath(id) + "`"))))
            : "set the " + string.Join(" and ", first.Select(IdPath)) + " option";
        RefusedBy(Quietly(new Dictionary<string, object?>()), "auth_required", words,
            "set " + TestRunner.PathOf("auth.active") + " to false");
        var named = 0;
        foreach (var set in required.Where(s => "" != NameOf(s) && Buildable(s)))
        {
            RefusedBy(With(Quietly(new Dictionary<string, object?>()), ("auth", SchemeNamed(NameOf(set)))),
                "auth_required", "set the " + string.Join(" and ",
                    Strings(set.GetValueOrDefault("credential")).Select(IdPath)) + " option");
            Chose(With(Quietly(KeysOf(set)), ("auth", SchemeNamed(NameOf(set)))));
            named++;
        }
        Console.WriteLine("sets: refused naming " + required.Count + " set(s), and " + named +
            " named set(s) without their own options");
    }

    // auth.name and auth.prefix place the credential of a set of one scheme; a
    // set of several places each where the API declares it, and refuses either.
    [Fact]
    public void ASetOfSeveralSchemesTakesNoAuthNameOrAuthPrefix()
    {
        var several = Sets.Where(s => 1 < SchemesOf(s).Count && Buildable(s)).ToList();
        if (0 == several.Count)
        {
            Console.WriteLine("SKIP ASetOfSeveralSchemesTakesNoAuthNameOrAuthPrefix: every set of this SDK holds one scheme");
            return;
        }
        foreach (var set in several)
        {
            foreach (var key in new[] { "name", "prefix" })
            {
                RefusedBy(With(KeysOf(set), ("auth", SchemeNamed(NameOf(set), (key, "zz")))), "set_placement",
                    "'" + NameOf(set) + "'", TestRunner.PathOf("auth." + key));
            }
        }
        Console.WriteLine("sets: refused auth.name and auth.prefix for " + several.Count +
            " set(s) of several schemes");
    }

    // What one request of a client of these options carried.
    private static (string Url, Dictionary<string, string> Headers) SentWith(Dictionary<string, object?> options)
    {
        var seen = new List<(string Url, Dictionary<string, string> Headers)>();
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
            seen.Add((fullurl, headers));
            return (object?)Answered();
        };
        var opts = new Dictionary<string, object?>(options)
        {
            ["base"] = KeylessBase,
            ["utility"] = new Dictionary<string, object?> { ["fetcher"] = fetcher },
        };
        var res = new ProjectNameSDK(TestRunner.AtPath(opts))
            .Direct(new Dictionary<string, object?> { ["path"] = "/probe", ["method"] = "GET" });
        Assert.True(Equals(res.GetValueOrDefault("ok"), true), "the request failed: " + res.GetValueOrDefault("err"));
        return seen[0];
    }

    // What one request carries under a scheme, where that scheme places it.
    private static string? Carried((string Url, Dictionary<string, string> Headers) wire,
        Dictionary<string, object?> scheme)
    {
        var name = StructUtils.GetProp(scheme.GetValueOrDefault("auth"), "name") as string ?? "Authorization";
        var found = new List<string>();
        if ("query" == Where(scheme))
        {
            var at = wire.Url.IndexOf('?');
            foreach (var pair in at < 0 ? Array.Empty<string>() : wire.Url.Substring(at + 1).Split('&'))
            {
                var parts = pair.Split('=', 2);
                if (name == Uri.UnescapeDataString(parts[0]))
                {
                    found.Add(Uri.UnescapeDataString(1 < parts.Length ? parts[1] : ""));
                }
            }
        }
        else if ("cookie" == Where(scheme))
        {
            foreach (var piece in (wire.Headers.GetValueOrDefault("cookie") ?? "").Split(';'))
            {
                var parts = piece.Trim().Split('=', 2);
                if (name == parts[0])
                {
                    found.Add(1 < parts.Length ? parts[1] : "");
                }
            }
        }
        else if (wire.Headers.TryGetValue(name.ToLowerInvariant(), out var value))
        {
            found.Add(value);
        }
        return 0 == found.Count ? null : string.Join(", ", found);
    }

    private static string Formed(Dictionary<string, object?> scheme, string value)
    {
        var prefix = "header" == Where(scheme) &&
            StructUtils.GetProp(scheme.GetValueOrDefault("auth"), "prefix") is string given ? given : "";
        return "" == prefix ? value : prefix + " " + value;
    }

    // With no feature placing it, each scheme of a set of several sends its own
    // options where the API declares it, whether the set is named or chosen by
    // its values.
    [Fact]
    public void ASetOfSeveralSchemesPlacesEachCredentialWhereItsSchemeDeclaresIt()
    {
        var several = Sets.Where(s => 1 < SchemesOf(s).Count &&
            SchemesOf(s).All(x => new[] { "apikey", "bearer", "basic" }.Contains(KindOf(x)))).ToList();
        if (0 == several.Count)
        {
            Console.WriteLine("SKIP ASetOfSeveralSchemesPlacesEachCredentialWhereItsSchemeDeclaresIt: " +
                "this SDK declares no set of several schemes that each place a credential");
            return;
        }
        var count = 0;
        foreach (var set in several)
        {
            var schemes = SchemesOf(set);
            var own = schemes.Select((_, i) => new[] { "ZZSET" + i + "A", "ZZSET" + i + "B" }).ToList();
            var keys = new Dictionary<string, object?>();
            for (var i = 0; i < schemes.Count; i++)
            {
                var second = "basic" == KindOf(schemes[i]) ? own[i][1] : null;
                foreach (var kv in TestRunner.Credential(own[i][0], second, schemes[i]))
                {
                    keys[kv.Key] = kv.Value;
                }
            }
            var ways = new List<Dictionary<string, object?>> { With(keys, ("auth", SchemeNamed(NameOf(set)))) };
            if (NameOf(set) == ChosenSet(keys) as string) ways.Add(keys);
            foreach (var options in ways)
            {
                var wire = SentWith(Quietly(options));
                var seen = wire.Url + " " + string.Join(", ", wire.Headers.Select(h => h.Key + "=" + h.Value));
                for (var i = 0; i < schemes.Count; i++)
                {
                    var value = "basic" == KindOf(schemes[i])
                        ? Convert.ToBase64String(Encoding.UTF8.GetBytes(own[i][0] + ":" + own[i][1])) : own[i][0];
                    var got = Carried(wire, schemes[i]);
                    Assert.True(Formed(schemes[i], value) == got,
                        NameOf(set) + ": " + NameOf(schemes[i]) + ": sent " + (got ?? "none") + ": " + seen);
                    count++;
                }
            }
        }
        Console.WriteLine("sets: placed " + count + " credential(s) of " + several.Count +
            " set(s) of several schemes, each where its scheme declares it");
    }

    // The headers of one request by a client of these options, as spelled.
    private static (ProjectNameSDK Client, Dictionary<string, object?> Headers) HeadersOf(
        Dictionary<string, object?> options, Dictionary<string, object?>? args = null)
    {
        var seen = new List<Dictionary<string, object?>>();
        var fetcher = (Context _, string _, Dictionary<string, object?> fetchdef) =>
        {
            seen.Add(HeadersIn(fetchdef));
            return (object?)Answered();
        };
        var client = new ProjectNameSDK(TestRunner.AtPath(With(options, ("base", KeylessBase),
            ("utility", new Dictionary<string, object?> { ["fetcher"] = fetcher }))));
        var res = client.Direct(With(args ?? new Dictionary<string, object?>(), ("path", "/probe"), ("method", "GET")));
        Assert.True(Equals(res.GetValueOrDefault("ok"), true) && 1 == seen.Count,
            "the request failed: " + res.GetValueOrDefault("err") + ", " + seen.Count + " sent");
        return (client, seen[0]);
    }

    private static string DeclaredHeader(Dictionary<string, object?> scheme) =>
        "hmac" == KindOf(scheme) || "header" != Where(scheme) ? ""
            : StructUtils.GetProp(scheme.GetValueOrDefault("auth"), "name") is string name && "" != name
                ? name : "Authorization";

    // auth.name moves the credential of a set of one scheme. The caller's header
    // under either name goes out where the client places none, and is a value to
    // clean; both names give way to a credential the client places.
    [Fact]
    public void ACallersHeaderUnderARenamedCredential()
    {
        var config = SdkConfig.MakeConfig();
        var first = SchemesOf(First);
        var declared = 1 == first.Count ? DeclaredHeader(first[0]) : "";
        if ("" == declared || Keyed(Configured(config)))
        {
            Console.WriteLine("renamed: skipped, the first set of this SDK places no one header a client could rename");
            return;
        }
        if (Resolved() is string why)
        {
            Console.WriteLine(why);
            return;
        }
        const string renamed = "X-App-Id";
        var without = new List<Dictionary<string, object?>>
        {
            new() { ["auth"] = new Dictionary<string, object?> { ["name"] = renamed, ["active"] = false } },
        };
        if (0 == FirstRequired(config).Count)
        {
            without.Add(new() { ["auth"] = new Dictionary<string, object?> { ["name"] = renamed } });
        }
        int sent = 0, replaced = 0;
        foreach (var own in Spellings(declared).Concat(Spellings(renamed)))
        {
            var headers = new Dictionary<string, object?> { [own] = "RENAMED01" };
            foreach (var options in without)
            {
                var (client, went) = HeadersOf(With(options, ("headers", headers)));
                Assert.True("RENAMED01" == went.GetValueOrDefault(own) as string,
                    own + " did not go out: " + Shown(went));
                Assert.True(2 == Shown(went).Split("RENAMED01").Length, own + " went out twice: " + Shown(went));
                var cleaned = Convert.ToString(client.GetUtility().Clean(client.GetRootCtx(), "sent RENAMED01")) ?? "";
                Assert.True(!cleaned.Contains("RENAMED01"), own + " went out unregistered: " + cleaned);
                sent++;
            }
            var keyed = With(Holding(FirstNeeds(config), "KEYED01"), ("headers", headers));
            TestRunner.Place(keyed, "auth.name", renamed);
            var given = HeadersOf(keyed).Headers;
            Assert.True(!Shown(given).Contains("RENAMED01"), own + " went out beside the credential: " + Shown(given));
            Assert.True(1 == ValuesOf(given, renamed).Count, own + ": " + Shown(given));
            replaced++;
        }
        Console.WriteLine("renamed: the caller's header went out " + sent + " time(s) and gave way " +
            replaced + " time(s)");
    }

    // A client's header replaces the default of the same name, so one goes out.
    [Fact]
    public void AClientsHeaderReplacesADefaultWhateverItsCase()
    {
        var defaults = Configured(SdkConfig.SharedConfig()).GetValueOrDefault("headers") as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
        foreach (var name in defaults.Keys)
        {
            foreach (var own in Spellings(name))
            {
                var given = HeadersOf(
                    new Dictionary<string, object?>
                    {
                        ["auth"] = Off(),
                        ["headers"] = new Dictionary<string, object?> { [own] = "CLIENT01" },
                    }).Headers;
                Assert.True("CLIENT01" == string.Join(", ", ValuesOf(given, name)), own + ": " + Shown(given));
            }
        }
    }

    // A direct call's headers replace the client's of the same name, and the credential
    // it would send there, so one goes out.
    [Fact]
    public void ADirectCallsHeaderReplacesTheClientsWhateverItsCase()
    {
        var switchedOff = new Dictionary<string, object?> { ["auth"] = Off() };
        var cases = new List<(string Name, Dictionary<string, object?> Options)> { ("x-probe-a", switchedOff) };
        foreach (var declared in SchemesOf(First).Take(1).Select(DeclaredHeader).Where(name => "" != name))
        {
            cases.Add((declared, switchedOff));
            if (1 == SchemesOf(First).Count)
            {
                cases.Add((declared, Holding(FirstNeeds(SdkConfig.MakeConfig()), "KEYED01")));
            }
        }
        foreach (var (name, options) in cases)
        {
            var both = Spellings(name);
            for (var i = 0; i < both.Length; i++)
            {
                var given = HeadersOf(
                    With(options, ("headers", new Dictionary<string, object?> { [both[i]] = "CLIENT01" })),
                    new Dictionary<string, object?>
                    {
                        ["headers"] = new Dictionary<string, object?> { [both[1 - i]] = "CALL01" },
                    }).Headers;
                Assert.True("CALL01" == string.Join(", ", ValuesOf(given, name)),
                    both[1 - i] + " over " + both[i] + ": " + Shown(given));
            }
        }
    }

    // In a set of several, the caller's header stands in for the scheme it names
    // and goes out beside the credentials of the others. Under the first set's
    // name it gives way to another set, and goes out where that one sends nothing.
    [Fact]
    public void ACallersHeaderBesideASet()
    {
        var first = SchemesOf(First).Select(DeclaredHeader).Where(name => "" != name).ToList();
        var placing = Sets.Where(set => 0 == Strings(set.GetValueOrDefault("credential")).Count &&
            SchemesOf(set).All(scheme => TestRunner.Placing.Contains(KindOf(scheme)))).ToList();
        var several = placing.Where(set => 1 < SchemesOf(set).Count).ToList();
        var others = placing.Where(set => !ReferenceEquals(First, set) && 0 < first.Count && !SchemesOf(set)
            .Select(DeclaredHeader).Intersect(first, StringComparer.OrdinalIgnoreCase).Any()).ToList();
        if (0 == several.Count + others.Count)
        {
            Console.WriteLine("sets: skipped, no set of this SDK leaves a header for the caller to set");
            return;
        }
        if (Resolved() is string why)
        {
            Console.WriteLine(why);
            return;
        }
        int beside = 0, dropped = 0, kept = 0;
        foreach (var set in several)
        {
            var schemes = SchemesOf(set);
            foreach (var scheme in schemes.Where(each => "" != DeclaredHeader(each)))
            {
                var rest = schemes.Where(other => !ReferenceEquals(scheme, other)).ToList();
                var keys = new Dictionary<string, object?>();
                foreach (var kv in rest.SelectMany(other => TestRunner.Credential("SETKEY01", null, other)))
                {
                    TestRunner.Place(keys, kv.Key, kv.Value);
                }
                foreach (var own in Spellings(DeclaredHeader(scheme)))
                {
                    var (said, headers) = Answer401(Calling(set, own, keys));
                    var seen = NameOf(set) + ": " + own + ": " + Shown(headers);
                    Assert.True("CALLER01" == string.Join(", ", ValuesOf(headers, own)), seen);
                    Assert.True(rest.Select(DeclaredHeader).Where(name => "" != name)
                        .All(name => 1 == ValuesOf(headers, name).Count), seen);
                    Assert.True("request: 401: Unauthorized" == said, seen + ": " + said);
                    beside++;
                }
            }
        }
        foreach (var set in others)
        {
            foreach (var own in first.SelectMany(Spellings))
            {
                var beneath = Answer401(Calling(set, own, KeysOf(set))).Headers;
                Assert.True(0 == ValuesOf(beneath, own).Count, NameOf(set) + ": beside the set: " + Shown(beneath));
                dropped++;
                var alone = Answer401(Calling(set, own, new Dictionary<string, object?>())).Headers;
                Assert.True("CALLER01" == string.Join(", ", ValuesOf(alone, own)), NameOf(set) + ": " + Shown(alone));
                kept++;
            }
        }
        Console.WriteLine("sets: the caller's header went out beside " + beside + " credential(s), gave way to " +
            dropped + " other set(s), and went out for " + kept + " that sent none");
    }

    // The options of a client naming a set, with the caller's header beside its keys.
    private static Dictionary<string, object?> Calling(Dictionary<string, object?> set, string own,
        Dictionary<string, object?> keys) =>
        With(keys, ("headers", new Dictionary<string, object?> { [own] = "CALLER01" }),
            ("auth", SchemeNamed(NameOf(set))));

    // A set whose scheme needs a feature that is off, the signer or the secrets
    // feature that buys a token the caller does not hold, constructs where the
    // project does not require its credential, and an unauthorized answer names it.
    // The caller's own header under the scheme's name goes out in its place.
    [Fact]
    public void A401NamesTheFeatureASetNeedsThatIsOff()
    {
        var needing = Sets.Where(s => SchemesOf(s).Any(x => null != x.GetValueOrDefault("feature")) &&
            "" != NameOf(s)).ToList();
        if (0 == needing.Count)
        {
            Console.WriteLine("SKIP A401NamesTheFeatureASetNeedsThatIsOff: no set of this SDK needs a feature");
            return;
        }
        int named = 0, refused = 0, stood = 0;
        foreach (var set in needing)
        {
            var signs = SetSigns(set);
            var options = signs ? Holding(TestRunner.SetIds(set).Select(IdPath), "v1") : new Dictionary<string, object?>();
            foreach (var scheme in SchemesOf(set).Where(x => x.GetValueOrDefault("feature") is string f && HasFeature(f)))
            {
                TestRunner.Place(options, TestRunner.PathOf("feature." + scheme["feature"] + ".active"), false);
            }
            options["auth"] = SchemeNamed(NameOf(set));
            if (0 < Strings(set.GetValueOrDefault("credential")).Count)
            {
                RefusedBy(options, signs ? "hmac_inactive" : "auth_required");
                refused++;
                continue;
            }
            var said = Answer401(options).Said;
            foreach (var scheme in SchemesOf(set).Where(x => null != x.GetValueOrDefault("feature")))
            {
                Assert.True(said.Contains("the " + scheme["feature"] + " feature is not active"), said);
            }
            named++;
            var only = SchemesOf(set)[0];
            var header = signs ? SdkOption.Walk(only, "hmac.header") as string ?? "" : DeclaredHeader(only);
            if (1 != SchemesOf(set).Count || "" == header)
            {
                continue;
            }
            foreach (var own in Spellings(header))
            {
                var (bare, headers) = Answer401(With(options,
                    ("headers", new Dictionary<string, object?> { [own] = "CALLER01" })));
                var seen = NameOf(set) + ": " + own + ": " + Shown(headers);
                Assert.True("request: 401: Unauthorized" == bare, seen + ": " + bare);
                Assert.True("CALLER01" == string.Join(", ", ValuesOf(headers, own)), seen);
                stood++;
            }
        }
        Console.WriteLine("features: " + named + " set(s) constructed with a feature off and a 401 named it, " +
            refused + " refused, the caller's header sent for one on " + stood + " request(s)");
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
