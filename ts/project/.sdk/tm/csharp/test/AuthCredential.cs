// Where this SDK's PrepareAuth puts the credential. The API's own scheme
// decides the container and the name, so the auth tests read them from a
// probe run instead of assuming the authorization header. `Pair` is the
// `<scheme>=` lead-in of a cookie credential, which rides the header bag
// under "cookie"; it is empty for a header or query credential.

using System.Text.RegularExpressions;
using Xunit;

namespace ProjectNameSdk.Test;

internal record AuthCredential(string Bag, string Name, string Pair)
{
    internal Dictionary<string, object?> Container(Spec spec) => Bag == "query" ? spec.Query : spec.Headers;

    // Null is a public API, a legitimate shape. A `scheme` given is the one
    // the caller's own client was pinned to.
    internal static AuthCredential? Probe(bool both, object? scheme = null)
    {
        var auth = new Dictionary<string, object?> { ["prefix"] = "Bearer" };
        if (scheme != null) auth["scheme"] = scheme;
        var opts = TestRunner.Credential("K", both ? "S" : null, TestRunner.SchemeNamed(scheme));
        opts["auth"] = auth;
        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(opts));
        var utility = client.GetUtility();
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["client"] = client,
            ["utility"] = utility,
        }, client.GetRootCtx());
        ctx.Spec = new Spec(new Dictionary<string, object?>());
        utility.PrepareAuth(ctx);
        foreach (var bag in new[] { "headers", "query" })
        {
            var values = bag == "query" ? ctx.Spec.Query : ctx.Spec.Headers;
            foreach (var entry in values)
            {
                var pair = bag == "headers" && entry.Key == "cookie" && entry.Value is string text
                    && Regex.IsMatch(text, "^[^=;]+=K$") ? text[..^1] : "";
                return new AuthCredential(bag, entry.Key, pair);
            }
        }
        return null;
    }

    // The second probe sets every slot the scheme binds, so something lands
    // unless the API is public, and always where the scheme takes a
    // credential it does not sign with.
    internal static AuthCredential? Discover(object? scheme = null)
    {
        var cred = Probe(false, scheme);
        Assert.True((cred == null) == (Probe(true, scheme) == null), "credential probe missed Basic auth");
        var chosen = TestRunner.SchemeNamed(scheme) ?? TestRunner.SchemeOf();
        var takes = !"hmac".Equals(Voxgig.Struct.StructUtils.GetProp(chosen, "kind"))
            && Voxgig.Struct.StructUtils.GetProp(chosen, "needs") is System.Collections.IList { Count: > 0 };
        Assert.True(cred != null || !takes, "the probe found no credential, where this SDK's scheme takes one");
        return cred;
    }

    internal static object? Expected(AuthCredential? cred, string prefix, string key) => cred == null ? null
        : cred.Pair != "" ? cred.Pair + key
        : cred.Bag == "headers" && prefix != "" ? prefix + " " + key : key;

    internal static object? Actual(Spec spec, AuthCredential? cred)
    {
        if (cred != null) return cred.Container(spec).GetValueOrDefault(cred.Name);
        Assert.Empty(spec.Headers);
        Assert.Empty(spec.Query);
        return null;
    }

    internal static bool Contains(Spec spec, AuthCredential? cred)
    {
        if (cred != null) return cred.Container(spec).ContainsKey(cred.Name);
        Actual(spec, cred);
        return false;
    }

    internal static Spec Seed(AuthCredential? cred)
    {
        var spec = new Spec(new Dictionary<string, object?>());
        if (cred != null) cred.Container(spec)[cred.Name] = Expected(cred, "", "stale");
        return spec;
    }

    // The corpus states the credential as `headers.authorization`, a
    // placeholder for wherever this SDK puts it. Only that entry moves: every
    // other header and query parameter stays where the corpus put it.
    internal static object? Retarget(object? node, AuthCredential cred)
    {
        if (node is List<object?> list) return list.Select(v => Retarget(v, cred)).ToList();
        if (node is not Dictionary<string, object?> fields) return node;
        var output = new Dictionary<string, object?>();
        foreach (var entry in fields)
        {
            if (entry.Key == "headers" && entry.Value is Dictionary<string, object?> headers)
                output["headers"] = headers.Where(e => e.Key != "authorization").ToDictionary(e => e.Key, e => e.Value);
            else output[entry.Key] = Retarget(entry.Value, cred);
        }
        if (fields.GetValueOrDefault("headers") is Dictionary<string, object?> source
            && source.TryGetValue("authorization", out var value))
        {
            if (output.GetValueOrDefault(cred.Bag) is not Dictionary<string, object?> bag)
                output[cred.Bag] = bag = new Dictionary<string, object?>();
            bag[cred.Name] = cred.Pair != "" && value is string text ? Expected(cred, "", text) : value;
        }
        return output;
    }
}
