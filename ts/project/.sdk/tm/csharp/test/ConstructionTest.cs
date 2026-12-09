// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

using System.Collections;
using System.Text.RegularExpressions;

using Xunit;

using ProjectNameSdk;

namespace ProjectNameSdk.Test;

public class ConstructionTest
{
    // A base of its own, so the client takes the first scheme, not a server's.
    private const string KeylessBase = "https://keyless.example.test";

    // xunit 2 has no runtime skip, so a skip is a printed reason.
    [Fact]
    public void Keyless()
    {
        var config = SdkConfig.MakeConfig();
        var options = config.TryGetValue("options", out var oraw) && oraw is Dictionary<string, object?> o
            ? o : new Dictionary<string, object?>();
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
            var err = Assert.Throws<ProjectNameError>(() => new ProjectNameSDK(Opts()));
            Assert.True("auth_required" == err.Code, err.Message);
            foreach (var name in credential)
            {
                Assert.True(err.Message.Contains(name), name + ": " + err.Message);
            }
            Assert.True(err.Message.Contains("[\"auth\"] = null"), err.Message);
            Assert.True(0 == sent.Count, "a refused client sent a request");
            Console.WriteLine("keyless: refused without " + string.Join(", ", credential));
            return;
        }

        var res = new ProjectNameSDK(Opts()).Direct(new Dictionary<string, object?>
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
        var options = config.TryGetValue("options", out var oraw) && oraw is Dictionary<string, object?> o
            ? o : new Dictionary<string, object?>();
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
        Dictionary<string, object?> Point() => new()
        {
            ["parts"] = new List<object?>(),
            ["args"] = new Dictionary<string, object?> { ["params"] = new List<object?>() },
            ["params"] = new List<object?>(),
            ["alias"] = new Dictionary<string, object?>(),
            ["transform"] = new Dictionary<string, object?>(),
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
            var client = new ProjectNameSDK(opts);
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
                    Answer(others.ToDictionary(name => name, name => (object?)"k1")));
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
            .ToDictionary(name => name, name => (object?)"k1"));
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
}
