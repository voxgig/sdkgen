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
}
