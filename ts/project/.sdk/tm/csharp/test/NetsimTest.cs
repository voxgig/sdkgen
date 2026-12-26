// Network-behaviour simulation over the offline mock transport. The `test`
// feature accepts an optional `net` config so unit tests can exercise slow,
// failing and offline conditions without a live server. These checks drive
// the transport through Direct(), which needs no entity, so they run for
// every generated SDK regardless of its API shape.
// C# twin of tm/go/test/netsim_test.go.

using System.Diagnostics;

using Xunit;

using ProjectNameSdk;

namespace ProjectNameSdk.Test;

public class NetsimTest
{
    // A project may start retry for every client, whose next attempt would succeed.
    private static Dictionary<string, object?>? Once() => TestRunner.AtPath(new Dictionary<string, object?>
    {
        ["feature"] = new Dictionary<string, object?>
        {
            ["retry"] = new Dictionary<string, object?> { ["active"] = false },
        },
    });

    [Fact]
    public void OfflineSimulationFailsRequest()
    {
        var client = ProjectNameSDK.TestSDK(new Dictionary<string, object?>
        {
            ["net"] = new Dictionary<string, object?> { ["offline"] = true },
        }, null);
        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/ping" });
        Assert.True(Equals(res["ok"], false), $"offline network must fail the call");
    }

    [Fact]
    public void ASimulatedFailureSurfacesItsStatus()
    {
        var client = ProjectNameSDK.TestSDK(new Dictionary<string, object?>
        {
            ["net"] = new Dictionary<string, object?>
            {
                ["fail"] = new Dictionary<string, object?> { ["times"] = 1, ["status"] = 503 },
            },
        }, Once());
        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/ping" });
        Assert.True(Equals(res["ok"], false), "expected failed call");
        Assert.Equal(503, Helpers.ToInt(res["status"]));
    }

    [Fact]
    public void LatencySimulationDelaysRequest()
    {
        var delay = 60;
        var client = ProjectNameSDK.TestSDK(new Dictionary<string, object?>
        {
            ["net"] = new Dictionary<string, object?>
            {
                ["latency"] = new Dictionary<string, object?> { ["min"] = delay, ["max"] = delay },
            },
        }, null);
        var sw = Stopwatch.StartNew();
        client.Direct(new Dictionary<string, object?> { ["path"] = "/ping" });
        sw.Stop();
        // Generous lower bound to stay robust on slow CI.
        Assert.True(sw.ElapsedMilliseconds >= delay - 25,
            $"expected >= {delay - 25}ms latency, got {sw.ElapsedMilliseconds}ms");
    }

    [Fact]
    public void PlainTestSdkWorksWithoutNet()
    {
        var client = ProjectNameSDK.TestSDK(null, null);
        Assert.NotNull(client);
    }

    [Fact]
    public void MockOffersNoText()
    {
        var clients = new[]
        {
            ProjectNameSDK.TestSDK(null, null),
            ProjectNameSDK.TestSDK(new Dictionary<string, object?>
            {
                ["net"] = new Dictionary<string, object?>
                {
                    ["fail"] = new Dictionary<string, object?> { ["times"] = 1, ["status"] = 503 },
                },
            }, Once()),
        };
        foreach (var client in clients)
        {
            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/ping" });
            Assert.False(res.ContainsKey("text"), "a test-mode result has no text");
        }
    }
}
