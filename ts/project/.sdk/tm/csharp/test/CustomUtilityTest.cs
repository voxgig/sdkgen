// Custom utility overrides supplied via options.utility land on the client
// utility's Custom map. C# twin of tm/go/test/custom_utility_test.go.

using Xunit;

using ProjectNameSdk;

namespace ProjectNameSdk.Test;

public class CustomUtilityTest
{
    private static Func<Dictionary<string, object?>> Util(string tag)
    {
        return () => new Dictionary<string, object?> { ["util"] = tag };
    }

    // The plain constructor, not TestSDK, in test mode: a required OpenAPI
    // server variable resolves to test-<name>. The test feature is switched
    // off, as it REPLACES the transport by design and would shadow a scripted
    // fetcher.
    private static ProjectNameSDK Offline(Dictionary<string, object?> utility)
    {
        var opts = new Dictionary<string, object?>
        {
            ["test"] = new Dictionary<string, object?> { ["active"] = true },
            ["utility"] = utility,
        };
        if (Fh.HasFeature("test"))
        {
            opts["feature"] = new Dictionary<string, object?>
            {
                ["test"] = new Dictionary<string, object?> { ["active"] = false },
            };
        }
        return new ProjectNameSDK(TestRunner.AtPath(opts));
    }

    [Fact]
    public void Basic()
    {
        var names = new[]
        {
            "auth", "body", "contextify", "done", "error", "findparam",
            "fullurl", "headers", "method", "operator", "params", "query",
            "reqform", "request", "resbasic", "resbody", "resform",
            "resheaders", "response", "result", "spec",
        };

        var utilityOpt = new Dictionary<string, object?>();
        foreach (var name in names)
        {
            utilityOpt[name] = Util(name.ToUpperInvariant());
        }

        var opts = TestRunner.Credential("APIKEY01");
        opts["utility"] = utilityOpt;
        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(opts));

        var u = client.GetUtility();

        foreach (var name in names)
        {
            Assert.True(u.Custom.ContainsKey(name),
                $"expected custom utility \"{name}\" to exist");
            var fn = Assert.IsType<Func<Dictionary<string, object?>>>(u.Custom[name]);
            var result = fn();
            Assert.Equal(name.ToUpperInvariant(), result["util"]);
        }
    }

    // The half the test above cannot see. Those keys are ALIASES - `auth`,
    // `body`, `spec` - and no utility member has those names, so landing in
    // Custom is the right outcome for them and the assertion passes whether or
    // not overriding works at all.
    //
    // A key that DOES name a member must replace it. That is the documented
    // contract, it is what ts does, and it was silently absent here: every
    // entry went to Custom, which nothing reads, so `utility: { fetcher = ... }`
    // did nothing while ts honoured it.
    [Fact]
    public void ARealUtilityMemberIsReplacedNotShelved()
    {
        var reached = 0;

        // A NATURAL lambda, as a caller writes it - NOT declared as
        // FetcherFunc. C# delegate types are nominal, so this is a `Func`4`
        // and not an instance of FetcherFunc at all; declaring it as the named
        // type here would test only the one form that already worked and hide
        // every ordinary caller. It captures `reached`, so the conversion has
        // to carry the closure target too.
        var scripted = (Context ctx, string fullurl, Dictionary<string, object?> fetchdef) =>
        {
            reached++;
            return (object?)new Dictionary<string, object?>
            {
                ["status"] = 200,
                ["statusText"] = "OK",
                ["headers"] = new Dictionary<string, object?>(),
                ["body"] = "{}",
            };
        };

        var client = Offline(new Dictionary<string, object?> { ["fetcher"] = scripted });

        var u = client.GetUtility();

        Assert.NotNull(u.Fetcher);
        Assert.False(u.Custom.ContainsKey("fetcher"),
            "fetcher was shelved in Custom instead of replacing the member");

        // Behaviour, not identity: drive it.
        var ctx = u.MakeContext(new Dictionary<string, object?>(), client.GetRootCtx());
        u.Fetcher(ctx, "http://example.test/probe", new Dictionary<string, object?>());
        Assert.Equal(1, reached);
    }

    // The other spelling of the same value. A caller who names the exported
    // delegate gets a FetcherFunc, which IS an instance of the field type and
    // needs no conversion - the mirror image of the test above, and broken by
    // any fix that swaps one path for the other.
    [Fact]
    public void ANamedDelegateIsAcceptedToo()
    {
        var reached = 0;
        FetcherFunc scripted = (ctx, fullurl, fetchdef) =>
        {
            reached++;
            return new Dictionary<string, object?>
            {
                ["status"] = 200,
                ["statusText"] = "OK",
                ["headers"] = new Dictionary<string, object?>(),
                ["body"] = "{}",
            };
        };

        var client = Offline(new Dictionary<string, object?> { ["fetcher"] = scripted });

        var u = client.GetUtility();
        Assert.False(u.Custom.ContainsKey("fetcher"),
            "a named-delegate fetcher was shelved in Custom");

        var ctx = u.MakeContext(new Dictionary<string, object?>(), client.GetRootCtx());
        u.Fetcher(ctx, "http://example.test/probe", new Dictionary<string, object?>());
        Assert.Equal(1, reached);
    }

    // An unknown key must still be attached rather than dropped, so the two
    // halves cannot be satisfied by a rule that also swallows extras.
    [Fact]
    public void AnUnknownKeyIsStillAttached()
    {
        var client = Offline(new Dictionary<string, object?>
        {
            ["notAUtilityMember"] = Util("EXTRA"),
        });

        Assert.True(client.GetUtility().Custom.ContainsKey("notAUtilityMember"),
            "an unknown utility key was dropped instead of kept in Custom");
    }
}
