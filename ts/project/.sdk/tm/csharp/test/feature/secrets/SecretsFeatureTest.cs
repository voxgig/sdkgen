// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the csharp port of tm/ts/test/feature/secrets/Secrets.test.ts and
// tm/go/test/feature/secrets/secrets_feature_test.go.
//
// The contract under test: the credential OPTION the client's scheme binds
// keeps its exact meaning and always wins, because SecretsFeature places it
// FIRST in the provider chain (a provider named `options`) -
// explicit-beats-lookup falls out of sekreto's first-hit rule rather than
// from special-case logic.
// With the feature inactive nothing changes at all. With it active and the
// option unset, the chain (env, dotenv, a custom provider, a vault)
// supplies the credential instead.
//
// This file lives in the test `feature/` container on purpose: `target add`
// trims it, along with the feature source and the vendored library, for a
// project whose model does not select `secrets`.
//
// WHAT MAKES THESE TESTS ABLE TO FAIL, which is the whole point of the
// file. Every fail-closed case is driven through a LIVE client with a
// recording `system.fetch`, so the thing being counted IS the transport.
// A previous tranche shipped fail-closed tests built on the offline test
// harness, whose mock transport REPLACES the fetcher - so the counter they
// asserted on was never reached, and "no request went out" was true for a
// healthy SDK carrying no secrets feature at all. Here:
//
//   * the assertion is on a recorder hung off `system.fetch`;
//   * the failure is matched on the PROVIDER'S OWN message, so an
//     unrelated failure (a blocked op, a missing route) cannot stand in
//     for fail-closed;
//   * and every fail-closed case carries a CONTROL leg - the same
//     construction with a WORKING provider, which must reach that same
//     transport exactly once, carrying the credential. Only then does a
//     zero mean REFUSED rather than UNWIRED.
//
// The feature is CONSTRUCTED DIRECTLY and handed in through the `extend`
// option when the generated config did not already install it, so these
// tests hold in any generated tree - whether or not the project's model
// activated the feature.

using System.Net;
using System.Reflection;
using System.Text;
using System.Text.Json;

using Voxgig.Struct;
using Xunit;

using Voxgig.Sekreto;

using ProjectNameSdk;
using ProjectNameSdk.Feature;
using ProjectNameSdk.Util;

namespace ProjectNameSdk.Test.Secrets;

// --- support ---------------------------------------------------------------

// A source of secrets built in code: sekreto's IProvider is two methods,
// and Sekreto's constructor takes a live instance directly.
internal class ProbeProvider : IProvider
{
    public Func<string, string?> Fn = _ => null;
    public List<string> Asked = new();

    public string Lookup(string name)
    {
        lock (Asked)
        {
            Asked.Add(name);
        }
        return Fn(name)!;
    }

    public string Describe() => "probe:test";
}

// One recorded request, as the transport saw it.
internal class WireCall
{
    public string Url = "";
    public string Auth = "";
    public bool HasAuth;
    public string Values = "";
    public string Body = "";
    public object? Redirect;
    public string ContentType = "";
    public string Authorization = "";
    // The headers as sent: a retry rewrites the request's own map.
    public Dictionary<string, object?> Headers = new();
}

// The recording transport: `system.fetch` for a LIVE client. It scripts one
// status per API call (the last repeating) and answers the exchange's token
// endpoint separately, so a case can say "401 then 200" without counting
// calls itself.
internal class Wire
{
    private readonly object _mu = new();

    public List<WireCall> Calls = new();
    public List<int> ApiStatus = new() { 200 };
    public List<string> Tokens = new() { "ACCESS01", "ACCESS02", "ACCESS03" };
    public string TokenPath = "auth/token";
    public string RespField = "access_token";

    // The expires_in each token answer states, when set; and a token
    // endpoint that starts refusing after `TokenOk` successful refreshes.
    public int? Expires;
    public int TokenOk = int.MaxValue;

    // Fields each token answer holds beside the token; and the one refresh
    // token taken, each answer giving the next.
    public Dictionary<string, object?> Beside = new();
    public string? Takes;

    private int _issued;
    private int _apicalls;

    public Dictionary<string, object?> Fetch(string url, Dictionary<string, object?> fetchdef)
    {
        lock (_mu)
        {
            var call = new WireCall { Url = url };

            var auth = SecretsFeatureTest.Placed(url,
                fetchdef.GetValueOrDefault("headers") as Dictionary<string, object?>);
            call.HasAuth = null != auth;
            call.Auth = auth ?? "";

            if (fetchdef.TryGetValue("headers", out var hraw) &&
                hraw is Dictionary<string, object?> headers)
            {
                call.Values = string.Join("\n", headers.Values);
                call.Headers = new Dictionary<string, object?>(headers);
                call.ContentType = headers.GetValueOrDefault("content-type") as string ?? "";
                call.Authorization = headers.GetValueOrDefault("authorization") as string ?? "";
            }
            if (fetchdef.TryGetValue("body", out var braw) && braw is string body)
            {
                call.Body = body;
            }

            call.Redirect = fetchdef.GetValueOrDefault("redirect");

            Calls.Add(call);

            if (url.EndsWith("/" + TokenPath, StringComparison.Ordinal))
            {
                if (_issued >= TokenOk)
                {
                    _issued++;
                    return Response(500, new Dictionary<string, object?>());
                }
                var token = Tokens[Math.Min(_issued, Tokens.Count - 1)];
                _issued++;
                var answer = new Dictionary<string, object?> { [RespField] = token };
                if (null != Expires)
                {
                    answer["expires_in"] = Expires;
                }
                foreach (var kv in Beside)
                {
                    answer[kv.Key] = kv.Value;
                }
                if (null != Takes && Takes != Sent("refresh_token").Last())
                {
                    return Response(401, new Dictionary<string, object?>());
                }
                if (null != Takes)
                {
                    answer["refresh_token"] = Takes = "ROTATED0" + _issued;
                }
                return Response(200, answer);
            }

            var status = ApiStatus[Math.Min(_apicalls, ApiStatus.Count - 1)];
            _apicalls++;
            return Response(status,
                new Dictionary<string, object?> { ["ok"] = status < 400 });
        }
    }

    private static Dictionary<string, object?> Response(int status, object? payload)
    {
        return new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = "X",
            ["headers"] = new Dictionary<string, object?>(),
            ["json"] = (Func<object?>)(() => payload),
        };
    }

    // The calls that did NOT go to the token endpoint.
    public List<WireCall> Api()
    {
        lock (_mu)
        {
            return Calls.FindAll(c => !c.Url.EndsWith("/" + TokenPath, StringComparison.Ordinal));
        }
    }

    public List<WireCall> Token()
    {
        lock (_mu)
        {
            return Calls.FindAll(c => c.Url.EndsWith("/" + TokenPath, StringComparison.Ordinal));
        }
    }

    // What each token request held under a name.
    public List<string?> Sent(string name) => Token().ConvertAll(call =>
        JsonDocument.Parse(call.Body).RootElement.TryGetProperty(name, out var held) ? held.GetString() : null);

    // What went out, for a failure message that names the leak rather than
    // just its count.
    public string Report()
    {
        lock (_mu)
        {
            return string.Join(", ", Calls.ConvertAll(c => c.Url + " auth=" + c.Auth));
        }
    }
}

public class SecretsFeatureTest
{
    private const string EnvPrefix = "PROJECTENV_TEST_SECRETS_";
    private const string SecretsBase = "http://secrets.test/api";

    // The scheme a default client places its credential with. Its credential
    // slot names the option, and the secret the chain is asked for.
    internal static readonly Dictionary<string, object?>? Scheme =
        SdkOption.AuthScheme(ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Keyed(null))).GetRootCtx());

    internal static readonly string Key = SdkOption.SlotId(Scheme) ?? "apikey";

    // The variable an env provider finds the credential in.
    internal static readonly string CredEnv = Names.EnvKey(Key, EnvPrefix);

    // The options giving the scheme its credential, and Basic its password.
    private static Dictionary<string, object?> Cred(object? value, object? pass = null) =>
        TestRunner.Credential(value, pass, Scheme);

    // Where the credential travels, as the scheme places it, and under the
    // DEFAULT client's auth.name, a header's lower-cased. Read from a default
    // client because a test switching auth off leaves no name to read.
    internal static readonly string CredIn =
        StructUtils.GetPath(Scheme, StructUtils.Jt("auth", "in")) as string ?? "header";

    internal static readonly string CredName = DefaultCredName();

    private static string DefaultCredName()
    {
        var auth = StructUtils.GetProp(TestRunner.AtHome(
            ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Keyed(null))).Options()), "auth");
        return StructUtils.GetProp(auth, "name") is not string name || "" == name ? "authorization"
            : "header" == CredIn ? name.ToLowerInvariant() : name;
    }

    // The credential a request carries where the scheme places it. A request
    // carrying it more than once reads as every copy, joined, so one still
    // holding the refused credential fails.
    internal static string? Placed(string? url, Dictionary<string, object?>? headers)
    {
        var found = new List<string>();
        if ("query" == CredIn)
        {
            var at = null == url ? -1 : url.IndexOf('?');
            foreach (var pair in at < 0 ? Array.Empty<string>() : url!.Substring(at + 1).Split('&'))
            {
                var kv = pair.Split('=', 2);
                if (CredName == Uri.UnescapeDataString(kv[0]))
                {
                    found.Add(Uri.UnescapeDataString(1 < kv.Length ? kv[1] : ""));
                }
            }
        }
        else if ("cookie" == CredIn)
        {
            foreach (var piece in (headers?.GetValueOrDefault("cookie") as string ?? "").Split(';'))
            {
                var kv = piece.Trim().Split('=', 2);
                if (CredName == kv[0])
                {
                    found.Add(1 < kv.Length ? kv[1] : "");
                }
            }
        }
        else if (null != headers && headers.TryGetValue(CredName, out var value))
        {
            found.Add(value as string ?? "");
        }
        return 0 == found.Count ? null : string.Join(", ", found);
    }

    private static string? CredentialOf(Dictionary<string, object?> fetchdef) =>
        Placed(fetchdef.GetValueOrDefault("url") as string,
            fetchdef.GetValueOrDefault("headers") as Dictionary<string, object?>);

    // Read from the config, never from a probe: an SDK whose config declares no
    // auth places no credential, and these tests assert on the one it places.
    // xunit 2 has no runtime skip, so the skip is a printed reason.
    private static bool SkippedWithoutAuth(
        [System.Runtime.CompilerServices.CallerMemberName] string test = "")
    {
        if (DeclaresAuth() && null == TestRunner.Keyed(null))
        {
            Console.WriteLine("SKIP " + test + ": " + TestRunner.Unkeyed);
            return true;
        }
        if (DeclaresAuth())
        {
            return false;
        }
        Console.WriteLine("SKIP " + test + ": this SDK's config declares no auth, so it places no credential");
        return true;
    }

    private static bool DeclaresAuth() =>
        SdkConfig.SharedConfig()["options"] is Dictionary<string, object?> options &&
        TestRunner.AtHome(options).ContainsKey("auth");

    // Where the API's scheme signs, each client is pinned to one placing a key.
    private static Dictionary<string, object?>? Keyed(Dictionary<string, object?>? opts) =>
        TestRunner.Keyed(opts) ?? opts;

    // Options with the feature off, whatever the project's model says.
    private static Dictionary<string, object?> Inactive(Dictionary<string, object?>? opts = null) =>
        new Dictionary<string, object?>(opts ?? new Dictionary<string, object?>())
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?> { ["active"] = false },
            },
        };

    // The value PrepareAuth writes for a token, in the form the DEFAULT
    // client's auth gives: under Basic the token is the user half of the
    // encoded pair, and a prefix is space-joined. The query and the cookie
    // take the key as it is.
    private static string Credential(string token, string secret)
    {
        var auth = "header" == CredIn
            ? StructUtils.GetProp(TestRunner.AtHome(
                ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Keyed(null))).Options()), "auth")
            : null;
        var prefix = StructUtils.GetProp(auth, "prefix") as string ?? "";
        var value = "basic" == Scheme?.GetValueOrDefault("kind") as string
            ? Convert.ToBase64String(Encoding.UTF8.GetBytes(token + ":" + secret)) : token;
        return "" == prefix ? value : prefix + " " + value;
    }

    private static void CredentialIs(string header, string token, string secret = "")
    {
        Assert.Equal(Credential(token, secret), header);
    }

    // Construct the client and ADOPT the feature via `extend` ONLY when the
    // generated config did not already install it. When this SDK was
    // generated with `secrets` model-active the ordinary factory path builds
    // the instance, and adding a second via extend would DOUBLE the feature:
    // two transport wraps, two resolutions, and a token refresh the
    // assertions cannot account for.
    private static ProjectNameSDK WithSecrets(Func<bool, ProjectNameSDK> build)
    {
        var client = build(false);
        if (null == SecretsOf(client))
        {
            client = build(true);
        }
        return client;
    }

    private static SecretsFeature? SecretsOf(ProjectNameSDK client)
    {
        foreach (var f in client.Features)
        {
            if (f is SecretsFeature sf)
            {
                return sf;
            }
        }
        return null;
    }

    // A LIVE client carrying the secrets feature, wired to the recording
    // transport. `allow.op` is named explicitly: a project that narrows the
    // default set would otherwise turn the raw-path cases into a false RED
    // (the control leg refused before it reached the transport), and the
    // rule under test lives at the transport, downstream of the allow gate
    // either way.
    private static ProjectNameSDK SecretsClient(Wire w, Dictionary<string, object?> extra, bool keyed = true)
    {
        return WithSecrets(extend =>
        {
            var opts = new Dictionary<string, object?>
            {
                ["base"] = SecretsBase,
                ["allow"] = new Dictionary<string, object?>
                {
                    ["op"] = new List<object?>
                    {
                        "create", "update", "patch", "load", "list", "remove", "command", "direct", "graphql",
                    },
                },
                ["system"] = new Dictionary<string, object?>
                {
                    ["fetch"] = (Func<string, Dictionary<string, object?>,
                        Dictionary<string, object?>>)w.Fetch,
                },
            };
            foreach (var kv in extra)
            {
                opts[kv.Key] = kv.Value;
            }
            if (extend)
            {
                opts["extend"] = new List<object?> { new SecretsFeature() };
            }
            return TestRunner.ExtendedClient(keyed ? Keyed(opts) : opts);
        });
    }

    // The env chain, the shape most of these tests use.
    private static Dictionary<string, object?> SecretsOpts(Dictionary<string, object?>? extra)
    {
        var fopts = new Dictionary<string, object?>
        {
            ["active"] = true,
            ["providers"] = new List<object?>
            {
                new Dictionary<string, object?>
                {
                    ["kind"] = "env",
                    ["prefix"] = EnvPrefix,
                },
            },
        };
        foreach (var kv in extra ?? new Dictionary<string, object?>())
        {
            fopts[kv.Key] = kv.Value;
        }
        return new Dictionary<string, object?> { ["secrets"] = fopts };
    }

    private static Dictionary<string, object?> ProviderOpts(object provider,
        Dictionary<string, object?>? extra)
    {
        var fopts = new Dictionary<string, object?>
        {
            ["active"] = true,
            ["providers"] = new List<object?> { provider },
        };
        foreach (var kv in extra ?? new Dictionary<string, object?>())
        {
            fopts[kv.Key] = kv.Value;
        }
        return new Dictionary<string, object?> { ["secrets"] = fopts };
    }

    // Perform real entity operations - which is what runs the PreSpec hook
    // and the ordinary request pipeline - until `stop` reports the
    // observable state a test is waiting for. Each op's own outcome is
    // irrelevant (no seeded data, a scripted response); an op may fail
    // BEFORE the transport, which is why several may need driving. The calls
    // are read off the SDK's own config, because this file is a TEMPLATE and
    // no project's entity names are known here.
    private static void DriveEntityOpUntil(ProjectNameSDK client, string what, Func<bool> stop)
    {
        foreach (var call in TestRunner.Calls(client))
        {
            try
            {
                call();
            }
            catch (Exception ex)
            {
                // The operation's own outcome is not what is under test,
                // but the fail-closed cases assert on the PROVIDER'S OWN
                // message, so the last failure is kept.
                _lasterr = ex;
            }

            if (stop())
            {
                return;
            }
        }

        Assert.Fail("no entity operation " + what + " - nothing to assert on");
    }

    // The last error an entity op raised, for the fail-closed cases that
    // assert on the PROVIDER'S OWN message. Per thread: xunit runs test
    // classes in parallel.
    [ThreadStatic]
    private static Exception? _lasterr;

    // Drive ops until one request reached the recorder.
    private static void DriveEntityOp(ProjectNameSDK client, Wire w)
    {
        var before = w.Api().Count;
        DriveEntityOpUntil(client, "reached the transport", () => before < w.Api().Count);
    }


    // --- the feature-inactive baseline: bit-identical behaviour ------------

    [Fact]
    public void InactiveCredentialOptionBehavesExactlyAsBefore()
    {
        if (SkippedWithoutAuth()) return;

        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Keyed(Inactive(Cred("OPTKEY01")))));

        var fetchdef = client.Prepare(new Dictionary<string, object?> { ["path"] = "/" });

        CredentialIs(CredentialOf(fetchdef) ?? "", "OPTKEY01");

        Assert.True(null == SecretsOf(client),
            "the feature is switched off: it must not be installed");
    }

    [Fact]
    public void InactiveNoCredentialMeansNoCredentialHeader()
    {
        if (SkippedWithoutAuth()) return;

        var client = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Keyed(Inactive())));

        var fetchdef = client.Prepare(new Dictionary<string, object?> { ["path"] = "/" });
        var found = CredentialOf(fetchdef);

        Assert.True(null == found,
            "an SDK with no credential must send no " + CredIn + " " + CredName + ": " + found);
    }


    // --- active: the provider chain, on the wire ---------------------------

    [CallingFact]
    public void TheCredentialOptionStillWinsOverTheChain()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(CredEnv, "ENVKEY01");
        try
        {
            var w = new Wire();
            var opts = Cred("OPTKEY01");
            opts["feature"] = SecretsOpts(null);
            var client = SecretsClient(w, opts);

            DriveEntityOp(client, w);
            CredentialIs(w.Api()[0].Auth, "OPTKEY01");

            // The explicit option is a real store, not a special case: a
            // directed read names it like any other.
            var sf = SecretsOf(client);
            Assert.True(null != sf, "the extend seam did not install the feature");
            Assert.Equal("OPTKEY01", sf!.GetSekreto()!.GetFrom("options", Key));
        }
        finally
        {
            Environment.SetEnvironmentVariable(CredEnv, null);
        }
    }

    [CallingFact]
    public void AnOmittedCredentialDefersToTheChainAtTheTransportSeam()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(CredEnv, "ENVKEY02");
        try
        {
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = SecretsOpts(null),
            });

            // Before any op, nothing has been resolved.
            Assert.Equal("", SecretsOf(client)!.Credential());

            DriveEntityOp(client, w);

            // Resolution happens AT THE TRANSPORT - the one seam every wire
            // path crosses - so the credential is ON THE WIRE, not merely
            // resolved.
            CredentialIs(w.Api()[0].Auth, "ENVKEY02");
            Assert.Equal("ENVKEY02", SecretsOf(client)!.Credential());

            // csharp holds the credential in FEATURE STATE and injects it at
            // the transport; the shared options map is never written, which
            // is what keeps every concurrent operation's raw read safe.
            Assert.Equal("", SdkOption.Walk(TestRunner.AtHome(client.Options()), Key) as string ?? "");
        }
        finally
        {
            Environment.SetEnvironmentVariable(CredEnv, null);
        }
    }

    [CallingFact]
    public void AResolvedKeyIsPlacedAsPrepareAuthPlacesItThePasswordKept()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(CredEnv, "ENVKEY04");
        try
        {
            var w = new Wire();
            var opts = Cred(null, "PASS01");
            opts["feature"] = SecretsOpts(null);
            var client = SecretsClient(w, opts);

            DriveEntityOp(client, w);
            CredentialIs(w.Api()[0].Auth, "ENVKEY04", "PASS01");
        }
        finally
        {
            Environment.SetEnvironmentVariable(CredEnv, null);
        }
    }

    [CallingFact]
    public void CustomProviderObjectsAreAcceptedVerbatim()
    {
        if (SkippedWithoutAuth()) return;

        var probe = new ProbeProvider { Fn = name => Key == name ? "CUSTOM01" : null };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(probe, null),
        });

        DriveEntityOp(client, w);

        CredentialIs(w.Api()[0].Auth, "CUSTOM01");
        Assert.Equal(TestRunner.SlotIds(Scheme), probe.Asked);
    }

    [CallingFact]
    public void AMissEverywhereLeavesTheHeaderOff()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(CredEnv, null);

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = SecretsOpts(null),
        });

        DriveEntityOp(client, w);

        Assert.False(w.Api()[0].HasAuth,
            "a chain MISS must fall through to an unauthenticated request, got header " +
            w.Api()[0].Auth);
    }

    // sekreto's miss-vs-error invariant: a MISS falls through to the next
    // provider, an ERROR does not. A broken vault must never degrade into an
    // unauthenticated request.
    [CallingFact]
    public void AProviderErrorFailsTheEntityOpAndNothingReachesTheWire()
    {
        if (SkippedWithoutAuth()) return;

        var broken = new ProbeProvider
        {
            Fn = _ => throw new SekretoError("vault unreachable"),
        };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(broken, null),
        });

        DriveEntityOpUntil(client, "consulted the chain", () => 0 < broken.Asked.Count);

        Assert.True(0 == w.Api().Count,
            "a broken vault must never yield a request, but the transport saw: " +
            w.Report());

        // CONTROL, which makes that zero mean REFUSED rather than UNWIRED:
        // the same construction with a WORKING provider must reach the same
        // transport, once, carrying the credential.
        var control = new Wire();
        var ok = SecretsClient(control, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(
                new ProbeProvider { Fn = name => Key == name ? "CONTROL01" : null }, null),
        });

        DriveEntityOp(ok, control);

        Assert.True(1 == control.Api().Count,
            "the control request did not reach system.fetch exactly once, so this " +
            "test cannot observe a request going out at all: " + control.Report());
        CredentialIs(control.Api()[0].Auth, "CONTROL01");
    }

    // A settled failure must not latch. Holding one meant a transient vault
    // outage poisoned the client permanently: every later operation kept
    // failing long after the vault recovered.
    [CallingFact]
    public void AProviderRecoversAfterATransientFailure()
    {
        if (SkippedWithoutAuth()) return;

        var calls = 0;
        var flaky = new ProbeProvider
        {
            Fn = name =>
            {
                calls++;
                if (1 == calls)
                {
                    throw new SekretoError("vault unreachable");
                }
                return Key == name ? "RECOVERED01" : null;
            },
        };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(flaky, null),
        });

        DriveEntityOpUntil(client, "consulted the chain", () => 0 < calls);
        Assert.True(0 == w.Api().Count, "the first op must not reach the wire");

        DriveEntityOp(client, w);
        CredentialIs(w.Api()[0].Auth, "RECOVERED01");
    }

    // `auth.active: false` is the documented way to disable auth outright,
    // and PrepareAuth honours it before it ever reads the credential. Getting
    // this wrong re-transmits exactly the credential the caller suppressed.
    [CallingFact]
    public void AuthSwitchedOffSuppressesTheCredentialChainOrNoChain()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(CredEnv, "ENVKEY03");
        try
        {
            var w = new Wire();
            var given = Cred("OPTKEY01");
            given["auth"] = new Dictionary<string, object?> { ["active"] = false };
            given["feature"] = SecretsOpts(null);
            var client = SecretsClient(w, given);

            DriveEntityOp(client, w);

            Assert.False(w.Api()[0].HasAuth,
                "auth switched off must suppress the credential, got header " + w.Api()[0].Auth);

            // The switch survives option validation rather than being
            // replaced by the spec's default.
            Assert.Equal(false, SdkOption.Walk(TestRunner.AtHome(client.Options()), "auth.active"));
        }
        finally
        {
            Environment.SetEnvironmentVariable(CredEnv, null);
        }
    }

    // With `cache: false`, a provider that answered once and then reports a
    // MISS (a revoked secret) must RETRACT the credential: the next request
    // must go out with no credential header.
    [CallingFact]
    public void UncachedMissRetractsTheCredential()
    {
        if (SkippedWithoutAuth()) return;

        var have = true;
        var revocable = new ProbeProvider { Fn = name => have && Key == name ? "REVOCABLE01" : null };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(revocable,
                new Dictionary<string, object?> { ["cache"] = false }),
        });

        DriveEntityOp(client, w);
        CredentialIs(w.Api()[0].Auth, "REVOCABLE01");

        have = false;

        DriveEntityOp(client, w);
        var last = w.Api()[w.Api().Count - 1];
        Assert.True(!last.HasAuth || "" == last.Auth,
            "after the chain reports a miss, the retracted credential must not go " +
            "out; the wire saw " + last.Auth);
    }

    // A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
    // feature used to override from the layer above.
    //
    // DEFAULT caching here, which is the whole point: `cache: true` is
    // about holding a HIT, and keeping the settled resolution after a miss
    // meant the chain was never asked again for the life of the client. A
    // secret provisioned after startup (a mounted file, a vault policy
    // granted a minute late) was invisible forever, and the only workaround
    // was giving up hit caching entirely.
    [CallingFact]
    public void CachedMissIsReasked()
    {
        if (SkippedWithoutAuth()) return;

        var present = false;
        var calls = 0;
        var late = new ProbeProvider
        {
            Fn = name =>
            {
                if (Key != name) return null;
                calls++;
                return present ? "LATEKEY01" : null;
            },
        };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(late, null),
        });

        DriveEntityOp(client, w);
        var first = w.Api()[0];
        Assert.True(!first.HasAuth || "" == first.Auth,
            "the chain has nothing yet, so no credential should go out");

        var asked = calls;
        Assert.True(0 < asked);

        // The secret is provisioned while the client is live.
        present = true;

        DriveEntityOp(client, w);
        CredentialIs(w.Api()[w.Api().Count - 1].Auth, "LATEKEY01");

        Assert.True(asked < calls,
            "the MISS was cached: a secret that appears later can never be picked up");
    }

    // The other half of the same rule: a HIT is still cached by default, so
    // the fix above must not turn every request into a chain walk.
    [CallingFact]
    public void CachedHitIsKept()
    {
        if (SkippedWithoutAuth()) return;

        var calls = 0;
        var counting = new ProbeProvider
        {
            Fn = name =>
            {
                if (Key != name) return null;
                calls++;
                return "STABLEKEY01";
            },
        };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(counting, null),
        });

        DriveEntityOp(client, w);
        DriveEntityOp(client, w);

        Assert.True(1 == calls,
            "a hit must be cached under the default cache: true, chain asked " +
            calls + " times");
    }

    [CallingFact]
    public void CacheFalseAsksTheChainOnEveryResolve()
    {
        if (SkippedWithoutAuth()) return;

        var calls = 0;
        var counting = new ProbeProvider
        {
            Fn = name =>
            {
                if (Key != name) return null;
                calls++;
                return "KEY" + calls;
            },
        };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(counting,
                new Dictionary<string, object?> { ["cache"] = false }),
        });

        DriveEntityOp(client, w);
        DriveEntityOp(client, w);

        Assert.True(1 < calls,
            "the chain was asked once and cached, despite cache: false");
    }

    [CallingFact]
    public void SecretNameIsConfigurable()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "API_TOKEN", "TOKKEY01");
        try
        {
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = SecretsOpts(
                    new Dictionary<string, object?> { ["name"] = "api.token" }),
            });

            DriveEntityOp(client, w);
            CredentialIs(w.Api()[0].Auth, "TOKKEY01");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "API_TOKEN", null);
        }
    }

    // The Sekreto instance is LIVE, for callers who want arbitrary secrets
    // or redaction. Never a clone: sekreto holds provider state that has to
    // stay live to be worth anything.
    [Fact]
    public void SekretoIsLiveForArbitrarySecretsAndRedaction()
    {
        if (SkippedWithoutAuth()) return;

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?>
                {
                    ["active"] = true,
                    ["providers"] = new List<object?>
                    {
                        new Dictionary<string, object?>
                        {
                            ["kind"] = "memory",
                            ["values"] = new Dictionary<string, object?>
                            {
                                ["DB_PASSWORD"] = "dbpass01",
                            },
                        },
                    },
                },
            },
        });

        var secrets = SecretsOf(client)!.GetSekreto()!;

        // The nested `values` map arrives in the SDK's loose object model
        // and sekreto reads it as Dictionary<string, object>: a converter
        // that dropped the nested block would leave the store EMPTY and this
        // read would miss.
        Assert.Equal("dbpass01", secrets.Get("db.password"));
        Assert.Equal("the password is [redacted], keep it safe",
            secrets.Redact("the password is dbpass01, keep it safe"));
    }

    // THE PROVIDER VOCABULARY IS NON-EMPTY, and it matches what the SDK
    // actually carries.
    //
    // A provider kind the model did NOT select is unknown to this Sekreto -
    // upstream's contract since the registry was retired, and the reason
    // Config emits the plugin definitions at all. The failure this exists to
    // catch is the SILENT one: a Config that emits an EMPTY vocabulary while
    // the SDK still ships every plugin file its model selected. Every
    // builtin-only test above stays green through that, and the SDK then
    // refuses each of those kinds at runtime as "unknown provider kind".
    //
    // So the expected set is read off the ASSEMBLY, not off the config: the
    // vendored plugin classes compile into this SDK exactly when the model
    // selected their group, so what they export is an independent witness of
    // what the model asked for. Conditioning on the config instead would let
    // an empty vocabulary make this test pass by returning early - which is
    // the whole defect.
    [CallingFact]
    public void ASelectedPluginKindIsInTheSdkVocabulary()
    {
        if (SkippedWithoutAuth()) return;

        // Every Definition the generated tree carries, discovered rather
        // than listed: this file ships to projects with any subset of the
        // plugin groups, and upstream is free to add a kind.
        var carried = new List<string>();
        foreach (var t in typeof(SecretsFeature).Assembly.GetTypes())
        {
            if ("Voxgig.Sekreto.Plugins" != t.Namespace)
            {
                continue;
            }
            foreach (var f in t.GetFields(BindingFlags.Public | BindingFlags.Static))
            {
                if (typeof(Voxgig.Plugin.Definition) == f.FieldType)
                {
                    carried.Add(t.Name + "." + f.Name);
                }
            }
        }

        if (0 == carried.Count)
        {
            // No plugin groups in this project's model: nothing to assert.
            return;
        }

        var vocabulary = SdkConfig.FeaturePlugins("secrets");

        var kinds = new List<string>();
        foreach (var d in vocabulary)
        {
            if (d is Voxgig.Plugin.Definition def)
            {
                kinds.Add(def.Name);
            }
        }

        Assert.True(carried.Count == kinds.Count,
            "the SDK carries " + carried.Count + " plugin definitions (" +
            string.Join(", ", carried) + ") but the config's vocabulary holds " +
            kinds.Count + " (" + string.Join(", ", kinds) + ") - every kind the " +
            "model selected must be passed to Sekreto, or the SDK refuses it at " +
            "runtime as an unknown provider kind");

        // Construction is where an unknown kind is refused, so the Sekreto
        // being built at all IS the second half of the check. The memory
        // store comes FIRST and holds every record the set asks for, so
        // sekreto's first-hit rule answers from it and the vault is never
        // contacted - the kind has to be DECLARABLE, not reachable.
        var ids = TestRunner.SlotIds(Scheme);
        var held = new Dictionary<string, object?> { [Names.EnvKey(Key)] = "VOCAB01" };
        for (var i = 1; i < ids.Count; i++)
        {
            held[Names.EnvKey(ids[i])] = "VOCAB0" + (i + 1);
        }

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?>
                {
                    ["active"] = true,
                    ["providers"] = new List<object?>
                    {
                        new Dictionary<string, object?>
                        {
                            ["kind"] = "memory",
                            ["values"] = held,
                        },
                        new Dictionary<string, object?>
                        {
                            ["kind"] = kinds[0],
                            ["addr"] = "https://vault.test",
                            ["token"] = "x",
                            ["command"] = "true",
                            ["project"] = "p",
                            ["region"] = "eu-west-1",
                            ["vault"] = "v",
                            ["account"] = "a",
                        },
                    },
                },
            },
        });

        DriveEntityOp(client, w);
        CredentialIs(w.Api()[0].Auth, "VOCAB01", 1 < ids.Count ? "VOCAB02" : "");
    }


    // --- THE RAW PATHS ----------------------------------------------------
    //
    // Direct and Graphql run NO feature hooks at all - the client fragment
    // says so itself ("like Direct, this bypasses the feature pipeline") -
    // so for them the transport seam is the ONLY place resolution can
    // happen. These are the cases that would pass vacuously against a
    // PreSpec-only implementation, and the ones that pin the seam choice.

    [Fact]
    public void DirectCarriesTheChainCredential()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(CredEnv, "DIRECTKEY01");
        try
        {
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = SecretsOpts(null),
            });

            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

            Assert.True(Equals(res["ok"], true), "direct refused: " + res.GetValueOrDefault("err"));
            Assert.True(1 == w.Api().Count,
                "expected one direct call on the wire, got " + w.Api().Count);
            CredentialIs(w.Api()[0].Auth, "DIRECTKEY01");
        }
        finally
        {
            Environment.SetEnvironmentVariable(CredEnv, null);
        }
    }

    [Fact]
    public void AProviderErrorFailsDirectRatherThanSending()
    {
        if (SkippedWithoutAuth()) return;

        var w = new Wire();
        var broken = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(
                new ProbeProvider { Fn = _ => throw new SekretoError("vault unreachable") },
                null),
        });

        var res = broken.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

        Assert.True(0 == w.Calls.Count,
            "a request must not go out unauthenticated because a provider broke, " +
            "but one reached the transport: " + w.Report());
        Assert.True(Equals(res["ok"], false), "a broken chain must refuse the raw path");

        // The PROVIDER'S OWN message, so an unrelated failure cannot stand
        // in for fail-closed.
        var err = res.GetValueOrDefault("err") as Exception;
        Assert.True(null != err, "expected the provider error in-band, got: " +
            res.GetValueOrDefault("err"));
        Assert.Contains("vault unreachable", err!.Message);

        // CONTROL: the same construction with a WORKING provider must reach
        // the same transport exactly once, carrying the credential.
        var control = new Wire();
        var ok = SecretsClient(control, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(new ProbeProvider { Fn = name => Key == name ? "RAWKEY01" : null }, null),
        });

        var good = ok.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

        Assert.True(Equals(good["ok"], true),
            "the control request failed: " + good.GetValueOrDefault("err"));
        Assert.True(1 == control.Calls.Count,
            "the control request never reached system.fetch, so this test cannot " +
            "observe a request going out at all");
        CredentialIs(control.Calls[0].Auth, "RAWKEY01");
    }

    [Fact]
    public void AProviderErrorFailsGraphqlRatherThanSending()
    {
        if (SkippedWithoutAuth()) return;

        var w = new Wire();
        var broken = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(
                new ProbeProvider { Fn = _ => throw new SekretoError("vault unreachable") },
                null),
        });

        var res = broken.Graphql("{ thing }", null);

        Assert.True(0 == w.Calls.Count,
            "a graphql request must not go out unauthenticated, but one reached " +
            "the transport: " + w.Report());
        Assert.True(Equals(res["ok"], false), "a broken chain must refuse graphql");

        var err = res.GetValueOrDefault("err") as Exception;
        Assert.True(null != err, "expected the provider error in-band, got: " +
            res.GetValueOrDefault("err"));
        Assert.Contains("vault unreachable", err!.Message);

        var control = new Wire();
        var ok = SecretsClient(control, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(new ProbeProvider { Fn = name => Key == name ? "RAWKEY01" : null }, null),
        });

        var good = ok.Graphql("{ thing }", null);

        Assert.True(Equals(good["ok"], true),
            "the control request failed: " + good.GetValueOrDefault("err"));
        Assert.True(1 == control.Calls.Count,
            "the control graphql request never reached system.fetch, so this test " +
            "cannot observe a request going out at all");
        CredentialIs(control.Calls[0].Auth, "RAWKEY01");
    }


    // --- FAIL CLOSED ON A CONSTRUCTION FAILURE ----------------------------
    //
    // The chain a project configures can be wrong before a single lookup
    // happens: a provider kind that does not exist (or one whose plugin
    // group the model did not select), and sekreto's constructor refuses
    // it; or a secret name Names.EnvKey rejects. Init is void and cannot
    // fail the client construction the way ts's throwing init does, so it
    // HOLDS that error in `_initerr` and the transport gate refuses to send.
    //
    // That gate is worth exactly as much as the seam it lives behind, which
    // is why Init wraps FIRST and builds SECOND: an Init that returns early
    // on the construction failure before installing the wrapper leaves no
    // gate at all, and a misconfigured chain then sends ordinary
    // UNAUTHENTICATED requests - or, with an explicit apikey and a bad
    // secret name, the credential itself - while the held error is read by
    // nothing. Every other case in this file passes with the gate deleted
    // and with the wrap moved last; these four are the ones that go RED.
    // The three wire paths - the entity pipeline, Direct and Graphql - each
    // carry their own CONTROL leg, so a zero means REFUSED and not UNWIRED.

    // A provider kind sekreto has never heard of: its constructor throws
    // before this feature has a Sekreto at all. Matched on sekreto's OWN
    // message, so an unrelated failure cannot stand in for fail-closed.
    private const string UnknownKind = "unknown provider kind: nosuchkind";

    private static Dictionary<string, object?> MisconfiguredChain()
    {
        return ProviderOpts(new Dictionary<string, object?>
        {
            ["kind"] = "nosuchkind",
            ["name"] = "broken",
        }, null);
    }

    private static bool SaysUnknownKind(object? err)
    {
        var msg = err is Exception ex ? ex.Message : (err?.ToString() ?? "");
        return msg.Contains(UnknownKind);
    }

    private static string ErrMessage(Dictionary<string, object?> res)
    {
        var err = res.GetValueOrDefault("err");
        return err is Exception ex ? ex.Message : (err?.ToString() ?? "");
    }

    [CallingFact]
    public void AConstructionFailureFailsTheEntityOpAndNothingReachesTheWire()
    {
        if (SkippedWithoutAuth()) return;

        // THE RULE.
        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = MisconfiguredChain(),
        });

        // The feature must still be INSTALLED: a construction failure that
        // silently uninstalls the feature is the same fail-open by another
        // route, and nothing downstream would be gating anything.
        Assert.True(null != SecretsOf(client),
            "a chain that failed to build must leave the feature installed and gating");

        _lasterr = null;
        // Stop on EITHER outcome - the refusal we want, or a request going
        // out, which is the failure this test exists to catch. Stopping only
        // on the refusal would report "nothing to assert on" for the leak.
        DriveEntityOpUntil(client, "refused the operation or sent one",
            () => 0 < w.Api().Count || SaysUnknownKind(_lasterr));

        Assert.True(0 == w.Api().Count,
            "a chain that failed to BUILD sent an UNAUTHENTICATED request: " + w.Report());

        Assert.True(null != _lasterr, "the entity op must fail when the chain cannot be built");
        Assert.True(SaysUnknownKind(_lasterr),
            "the refusal must carry sekreto's own message (" + UnknownKind + "), got: " +
            _lasterr!.Message);

        // CONTROL, which makes that zero mean REFUSED rather than UNWIRED:
        // the same construction with a WORKING provider must reach the same
        // transport, once, carrying the credential.
        var control = new Wire();
        var ok = SecretsClient(control, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(new ProbeProvider { Fn = name => Key == name ? "INITKEY01" : null }, null),
        });

        DriveEntityOp(ok, control);

        Assert.True(1 == control.Api().Count,
            "the control request did not reach system.fetch exactly once, so this " +
            "test cannot observe a request going out at all: " + control.Report());
        CredentialIs(control.Api()[0].Auth, "INITKEY01");
    }

    [Fact]
    public void AConstructionFailureFailsDirectRatherThanSending()
    {
        if (SkippedWithoutAuth()) return;

        // THE RULE. Direct runs no feature hook at all, so the ONLY thing
        // that can refuse it is the transport wrapper - the one a
        // build-first Init never installs on a construction failure.
        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = MisconfiguredChain(),
        });

        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

        Assert.True(0 == w.Calls.Count,
            "a chain that failed to BUILD sent an UNAUTHENTICATED direct request: " +
            w.Report());
        Assert.True(Equals(res["ok"], false),
            "a chain that could not be built must refuse the raw path fail-closed");
        Assert.True(SaysUnknownKind(res.GetValueOrDefault("err")),
            "the refusal must carry sekreto's own message (" + UnknownKind + "), got: " +
            ErrMessage(res));

        // CONTROL.
        var control = new Wire();
        var ok = SecretsClient(control, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(new ProbeProvider { Fn = name => Key == name ? "INITKEY01" : null }, null),
        });

        var good = ok.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

        Assert.True(Equals(good["ok"], true),
            "the control request failed: " + good.GetValueOrDefault("err"));
        Assert.True(1 == control.Calls.Count,
            "the control request never reached system.fetch, so this test cannot " +
            "observe a request going out at all");
        CredentialIs(control.Calls[0].Auth, "INITKEY01");
    }

    [Fact]
    public void AConstructionFailureFailsGraphqlRatherThanSending()
    {
        if (SkippedWithoutAuth()) return;

        // THE RULE.
        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = MisconfiguredChain(),
        });

        var res = client.Graphql("{ thing }", null);

        Assert.True(0 == w.Calls.Count,
            "a chain that failed to BUILD sent an UNAUTHENTICATED graphql request: " +
            w.Report());
        Assert.True(Equals(res["ok"], false),
            "a chain that could not be built must refuse graphql fail-closed");
        Assert.True(SaysUnknownKind(res.GetValueOrDefault("err")),
            "the refusal must carry sekreto's own message (" + UnknownKind + "), got: " +
            ErrMessage(res));

        // CONTROL.
        var control = new Wire();
        var ok = SecretsClient(control, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(new ProbeProvider { Fn = name => Key == name ? "INITKEY01" : null }, null),
        });

        var good = ok.Graphql("{ thing }", null);

        Assert.True(Equals(good["ok"], true),
            "the control request failed: " + good.GetValueOrDefault("err"));
        Assert.True(1 == control.Calls.Count,
            "the control graphql request never reached system.fetch, so this test " +
            "cannot observe a request going out at all");
        CredentialIs(control.Calls[0].Auth, "INITKEY01");
    }

    // The OTHER construction failure, and the one that tells wrap-first
    // from wrap-last: an explicit credential with a secret name Names.EnvKey
    // refuses. Init holds that error and returns before it ever builds a
    // Sekreto, so an Init that wraps at the END has installed nothing -
    // and the credential goes out on the wire through the ordinary
    // PrepareAuth path, EXPLICIT and unresolved, exactly as if the feature
    // had never been configured. The unknown-kind cases above cannot see
    // this: their failure lands in a catch that falls through to the wrap.
    private const string InvalidName = "sekreto: invalid name: Not Valid!";

    [Fact]
    public void AnInvalidSecretNameFailsDirectRatherThanSending()
    {
        if (SkippedWithoutAuth()) return;

        // THE RULE.
        var w = new Wire();
        var given = Cred("EXPLICIT01");
        given["feature"] = new Dictionary<string, object?>
        {
            ["secrets"] = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["name"] = "Not Valid!",
            },
        };
        var client = SecretsClient(w, given);

        Assert.True(null != SecretsOf(client),
            "an invalid secret name must leave the feature installed and gating");

        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

        Assert.True(0 == w.Calls.Count,
            "an invalid secret name still let a request out, carrying the explicit " +
            "credential: " + w.Report());
        Assert.True(Equals(res["ok"], false),
            "an invalid secret name must refuse the raw path fail-closed");
        Assert.Contains(InvalidName, ErrMessage(res));

        // CONTROL: the same construction with a VALID name must reach the
        // transport once, carrying that same explicit credential.
        var control = new Wire();
        var valid = Cred("EXPLICIT01");
        valid["feature"] = new Dictionary<string, object?>
        {
            ["secrets"] = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["name"] = Key,
            },
        };
        var ok = SecretsClient(control, valid);

        var good = ok.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

        Assert.True(Equals(good["ok"], true),
            "the control request failed: " + good.GetValueOrDefault("err"));
        Assert.True(1 == control.Calls.Count,
            "the control request never reached system.fetch, so this test cannot " +
            "observe a request going out at all");
        CredentialIs(control.Calls[0].Auth, "EXPLICIT01");
    }


    // --- the access-token exchange ----------------------------------------

    private static Dictionary<string, object?> ExchangeOpts(Dictionary<string, object?>? xextra)
    {
        var x = new Dictionary<string, object?> { ["active"] = true };
        foreach (var kv in xextra ?? new Dictionary<string, object?>())
        {
            x[kv.Key] = kv.Value;
        }
        return SecretsOpts(new Dictionary<string, object?>
        {
            ["name"] = "refresh_token",
            ["exchange"] = x,
        });
    }

    [Fact]
    public void TheRefreshTokenRefreshesAnAccessTokenAndASpentOneIsRefreshedOnce()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            // First API call is refused, the retry succeeds.
            var w = new Wire { ApiStatus = new List<int> { 401, 200 } };
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = ExchangeOpts(null),
            });

            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(2 == w.Token().Count,
                "expected the first refresh plus one more, got " + w.Token().Count);
            Assert.Contains("REFRESH01", w.Token()[0].Body);
            Assert.Equal("manual", w.Token()[0].Redirect);

            Assert.True(2 == w.Api().Count,
                "expected the request to be retried exactly once, got " + w.Api().Count);
            CredentialIs(w.Api()[0].Auth, "ACCESS01");
            // The retry must carry the NEW token, not the spent one.
            CredentialIs(w.Api()[1].Auth, "ACCESS02");

            Assert.True(Equals(res["ok"], true), "the caller sees the successful retry");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // A PUT with the keys given, refused once.
    private static (ProjectNameSDK Client, Wire Wire, string Came, ProjectNameError? Err) SentAgain(
        Dictionary<string, object?> given)
    {
        var w = new Wire { ApiStatus = new List<int> { 401, 200 } };
        var bodies = new List<string>();
        Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch = (url, sent) =>
        {
            if (!url.EndsWith("/" + w.TokenPath, StringComparison.Ordinal))
            {
                var body = sent.TryGetValue("body", out var held) ? held : "none";
                bodies.Add(body is Stream read ? new StreamReader(read).ReadToEnd() : body?.ToString() ?? "null");
            }
            return w.Fetch(url, sent);
        };
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ExchangeOpts(null),
            ["system"] = new Dictionary<string, object?> { ["fetch"] = fetch },
        });
        var utility = client.GetUtility();
        var ctx = utility.MakeContext(new Dictionary<string, object?> { ["opname"] = "direct" }, client.GetRootCtx());
        var fetchdef = client.Prepare(new Dictionary<string, object?> { ["path"] = "/thing" });
        fetchdef.Remove("body");
        fetchdef["method"] = "PUT";
        foreach (var kv in given)
        {
            fetchdef[kv.Key] = kv.Value;
        }
        object? status;
        ProjectNameError? err = null;
        try
        {
            status = ((Dictionary<string, object?>)utility.Fetcher(ctx, (string)fetchdef["url"]!, fetchdef)!)["status"];
        }
        catch (ProjectNameError caught)
        {
            (status, err) = (caught.Code, caught);
        }
        return (client, w, status + " " + string.Join(",", bodies) + " " + w.Token().Count, err);
    }

    // A body that is read once goes out again only from a fresh copy; the calls
    // after it carry the renewed token either way.
    [Fact]
    public void ARefusedStreamGoesOutAgainFromAFreshCopyOrNotAtAll()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            Func<Stream> stream = () => new MemoryStream(Encoding.UTF8.GetBytes("FILE"));

            var whole = SentAgain(new Dictionary<string, object?> { ["body"] = stream(), ["reopen"] = stream });
            Assert.Equal("200 FILE,FILE 2", whole.Came);
            CredentialIs(whole.Wire.Api()[1].Auth, "ACCESS02");

            var once = SentAgain(new Dictionary<string, object?> { ["body"] = stream() });
            Assert.Equal("binary_source_spent FILE 2", once.Came);
            Assert.Contains("(status 401)", once.Err!.Message);
            once.Client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
            Assert.Equal(2, once.Wire.Token().Count);
            CredentialIs(once.Wire.Api()[1].Auth, "ACCESS02");

            Assert.Equal("200 none,none 2", SentAgain(new Dictionary<string, object?>()).Came);
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // A bare request to another origin carries nothing the feature resolves or
    // refreshes, and a refusal from there refreshes nothing.
    [Fact]
    public void ARefusalFromAnotherOriginRefreshesNoTokenAndCarriesNone()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire { ApiStatus = new List<int> { 403, 200, 403 } };
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = ExchangeOpts(new Dictionary<string, object?>
                {
                    ["statuses"] = new List<object?> { 401, 403 },
                }),
            });

            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
            Assert.True(2 == w.Token().Count, "the API's own refusal refreshes a token");
            CredentialIs(w.Api()[1].Auth, "ACCESS02");

            var ctx = client.GetUtility().MakeContext(new Dictionary<string, object?> { ["opname"] = "load" },
                client.GetRootCtx());
            var res = SdkUtility.BareRequest(ctx, "http://elsewhere.test/denied", new Dictionary<string, object?>
            {
                ["headers"] = new Dictionary<string, object?> { ["Range"] = "bytes=0-9" },
            });

            Assert.Equal(403, StructUtils.GetProp(res, "status"));
            Assert.True(2 == w.Token().Count, "another origin's refusal refreshed a token");
            Assert.True(3 == w.Api().Count, "another origin's refusal was sent again");
            var bare = w.Api()[2];
            Assert.False(bare.HasAuth, "a credential went to another origin: " + w.Report());
            Assert.Equal("bytes=0-9", bare.Values);
            foreach (var secret in new[] { "REFRESH01", "ACCESS01", "ACCESS02" })
            {
                Assert.DoesNotContain(secret, bare.Url);
            }
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void ATokenRefreshedOnARefusalIsPlacedAsPrepareAuthPlacesIt()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire { ApiStatus = new List<int> { 401, 200 } };
            var opts = Cred(null, "PASS01");
            opts["feature"] = ExchangeOpts(null);
            var client = SecretsClient(w, opts);

            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(2 == w.Api().Count,
                "expected the request to be retried exactly once, got " + w.Api().Count);
            CredentialIs(w.Api()[0].Auth, "ACCESS01", "PASS01");
            CredentialIs(w.Api()[1].Auth, "ACCESS02", "PASS01");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // A new refresh token an answer gives is the one sent next, until the store
    // changes its own.
    [Fact]
    public void ANewRefreshTokenAnAnswerGivesIsTheOneSentNextUntilTheStoreChangesItsOwn()
    {
        if (SkippedWithoutAuth()) return;

        var (held, uncached, changed, kept) = (0, 0, 0, 0);
        try
        {
            foreach (var cache in new[] { true, false })
            {
                Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
                var w = new Wire { ApiStatus = new List<int> { 401, 200, 401, 200, 401, 200 }, Takes = "REFRESH01" };
                var feature = ExchangeOpts(null);
                (feature["secrets"] as Dictionary<string, object?>)!["cache"] = cache;
                var client = SecretsClient(w, new Dictionary<string, object?> { ["feature"] = feature });

                foreach (var path in new[] { "/one", "/two" })
                {
                    var res = client.Direct(new Dictionary<string, object?> { ["path"] = path });
                    Assert.True(Equals(true, res["ok"]),
                        path + ", cache " + cache + ": sent " + string.Join(", ", w.Sent("refresh_token")));
                }
                Assert.Equal(new[] { "REFRESH01", "ROTATED01", "ROTATED02" }, w.Sent("refresh_token"));
                (held, uncached) = cache ? (held + 2, uncached) : (held, uncached + 2);

                Assert.DoesNotContain("ROTATED0",
                    client.GetUtility().Clean(client.GetRootCtx(), "sent ROTATED01, then ROTATED02") as string);

                if (!cache)
                {
                    w.Takes = "REFRESH02";
                    Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH02");
                    var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/three" });
                    Assert.True(Equals(true, res["ok"]),
                        "a changed store: sent " + string.Join(", ", w.Sent("refresh_token")));
                    Assert.Equal("REFRESH02", w.Sent("refresh_token")[3]);
                    changed++;
                }
            }

            // What each kind of request sends next, by what the answer holds.
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
            foreach (var (request, beside, next) in new (string, Dictionary<string, object?>, string)[]
            {
                ("refresh", new() { ["refresh"] = "NEXT01" }, "NEXT01"),
                ("refreshToken", new() { ["refreshToken"] = "NEXT01", ["refresh_token"] = "OTHER01" }, "NEXT01"),
                ("refreshToken", new() { ["refresh_token"] = "NEXT01" }, "NEXT01"),
                ("refresh_token", new() { ["refresh_token"] = "" }, "REFRESH01"),
                ("api_key", new() { ["api_key"] = "OTHER01", ["refresh_token"] = "OTHER01" }, "REFRESH01"),
            })
            {
                var w = new Wire { ApiStatus = new List<int> { 401, 200 }, Beside = beside };
                SecretsClient(w, new Dictionary<string, object?>
                {
                    ["feature"] = ExchangeOpts(new Dictionary<string, object?> { ["request"] = request }),
                }).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
                Assert.Equal(new[] { "REFRESH01", next }, w.Sent(request));
                kept += "REFRESH01" == next ? 1 : 0;
            }
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
        Console.WriteLine("secrets: rotated refresh tokens: sent next " + held + " of 2, with cache off " +
            uncached + " of 2, a changed store's " + changed + " of 1, another kind's kept " + kept + " of 2");
    }

    // Whichever scheme the client chose, the re-placed token is what
    // PrepareAuth places with it as the credential.
    [Fact]
    public void ATokenRefreshedOnARefusalIsRePlacedAsPrepareAuthPlacesItForTheSameOptions()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            static string Placement(Dictionary<string, object?>? s) =>
                StructUtils.GetPath(s, StructUtils.Jt("auth", "in")) as string ?? "header";
            var schemes = (SdkConfig.SharedConfig().GetValueOrDefault("schemes") as List<object?> ?? new())
                .OfType<Dictionary<string, object?>>().ToList();
            var auths = new List<Dictionary<string, object?>> { new() };
            auths.AddRange(schemes
                .Where(s => s.GetValueOrDefault("name") is string name && "" != name &&
                    !Equals(Scheme?.GetValueOrDefault("name"), name) &&
                    TestRunner.Placing.Contains(s.GetValueOrDefault("kind") as string) &&
                    Placement(s) == Placement(schemes.FirstOrDefault()))
                .Select(s => new Dictionary<string, object?> { ["scheme"] = s["name"] }));
            foreach (var auth in auths)
            {
                var chosen = schemes.FirstOrDefault(s => Equals(auth.GetValueOrDefault("scheme"),
                    s.GetValueOrDefault("name"))) ?? Scheme;
                var sdkopts = TestRunner.Credential(null, "PASS01", chosen);
                sdkopts["auth"] = auth;
                var w = new Wire { ApiStatus = new List<int> { 401, 200 } };
                var given = new Dictionary<string, object?>(sdkopts) { ["feature"] = ExchangeOpts(null) };
                SecretsClient(w, given).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

                var held = new Dictionary<string, object?>(sdkopts);
                foreach (var kv in TestRunner.Credential("ACCESS02", "PASS01", chosen))
                {
                    held[kv.Key] = kv.Value;
                }
                var fetchdef = ProjectNameSDK.TestSDK(null, TestRunner.AtPath(Keyed(held)))
                    .Prepare(new Dictionary<string, object?> { ["path"] = "/" });
                // The wire records a request that carries no credential as "".
                var placed = CredentialOf(fetchdef) ?? "";

                Assert.True(2 == w.Api().Count,
                    "expected the request to be retried exactly once, got " + w.Api().Count);
                Assert.True(Equals(placed, w.Api()[1].Auth), "auth " + Flat(auth) +
                    ": the re-placed token " + w.Api()[1].Auth + " differs from PrepareAuth's " + placed);
            }
            Console.WriteLine("secrets: re-placed " + auths.Count + " refreshed token(s) in the " + CredIn +
                " as prepareAuth places one");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // The refresh grant renews a token past its expires_in before it is sent,
    // as the client grant does, and keeps one still in its life.
    [Fact]
    public void ATokenPastItsExpiresInIsRenewedBeforeItIsSent()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire { Expires = 3600 };
            var client = SecretsClient(w, new Dictionary<string, object?> { ["feature"] = ExchangeOpts(null) });
            client.Direct(new Dictionary<string, object?> { ["path"] = "/one" });
            client.Direct(new Dictionary<string, object?> { ["path"] = "/two" });
            Assert.True(1 == w.Token().Count, "a token still in its life was refreshed");

            w = new Wire { Expires = 1 };
            client = SecretsClient(w, new Dictionary<string, object?> { ["feature"] = ExchangeOpts(null) });
            client.Direct(new Dictionary<string, object?> { ["path"] = "/one" });
            var before = w.Token().Count;
            Thread.Sleep(1100);
            client.Direct(new Dictionary<string, object?> { ["path"] = "/two" });
            var renewed = w.Token().Count - before;
            Assert.True(0 < renewed, "an expired token went out instead of a new one");
            foreach (var call in w.Token())
            {
                Assert.Contains("REFRESH01", call.Body);
            }
            Assert.True(2 == w.Api().Count, "the renewal waited for a refusal");
            CredentialIs(w.Api()[1].Auth, "ACCESS0" + w.Token().Count);
            Console.WriteLine("secrets: refresh grant renewed " + renewed + " token(s) on expiry");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // exchange.url is the token endpoint and path is not read, and a client
    // cannot be built with a url that is not absolute http(s).
    [Fact]
    public void TheExchangeUrlIsTheTokenEndpointAndOneNotAbsoluteHttpIsRefused()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var url = "https://auth.example.com/auth/token";
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = ExchangeOpts(new Dictionary<string, object?>
                {
                    ["url"] = url,
                    ["path"] = "not/here",
                }),
            });
            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.Equal(new List<string> { url }, w.Token().Select(c => c.Url).ToList());
            Assert.True(1 == w.Api().Count, "expected one API call, got " + w.Api().Count);
            Assert.StartsWith(SecretsBase + "/", w.Api()[0].Url);
            CredentialIs(w.Api()[0].Auth, "ACCESS01");

            var refused = 0;
            foreach (var bad in new[] { "auth/token", "/auth/token", "ftp://auth.example.com/token",
                "https://", "auth.example.com/token", "http://?x" })
            {
                var message = "";
                try
                {
                    SecretsClient(new Wire(), new Dictionary<string, object?>
                    {
                        ["feature"] = ExchangeOpts(new Dictionary<string, object?> { ["url"] = bad }),
                    });
                }
                catch (Exception err)
                {
                    message = err.Message;
                }
                Assert.True(message.Contains("feature.secrets") && message.Contains("url:" + bad),
                    "exchange.url " + bad + " was not refused at construction: " + message);
                refused++;
            }
            Console.WriteLine("secrets: exchange.url refreshed " + w.Token().Count +
                " token(s) at its endpoint, and construction refused " + refused + " url(s)");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void AnExplicitRefreshWinsOverTheChain()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "FROMCHAIN");
        try
        {
            var w = new Wire();
            // Pinned, since a scheme holding refresh is exchanged where its definition says.
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["refresh"] = "EXPLICIT01",
                ["feature"] = ExchangeOpts(new Dictionary<string, object?> { ["url"] = SecretsBase + "/auth/token" }),
            });

            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.Contains("EXPLICIT01", w.Token()[0].Body);
            Assert.DoesNotContain("FROMCHAIN", w.Token()[0].Body);
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void OneRefreshServesManyRequests()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = ExchangeOpts(null),
            });

            client.Direct(new Dictionary<string, object?> { ["path"] = "/one" });
            client.Direct(new Dictionary<string, object?> { ["path"] = "/two" });
            client.Direct(new Dictionary<string, object?> { ["path"] = "/three" });

            Assert.True(1 == w.Token().Count,
                "a token still working must not be refreshed, saw " + w.Token().Count);
            Assert.True(3 == w.Api().Count);
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void ConcurrentFirstRequestsShareOneRefresh()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = ExchangeOpts(null),
            });

            var results = new Dictionary<string, object?>[4];
            Parallel.For(0, 4, i =>
                results[i] = client.Direct(new Dictionary<string, object?> { ["path"] = "/p" + i }));

            // REPORTS WHAT WENT OUT, not just how many. This assertion failed
            // once in CI and passed on re-run, and the count alone could not
            // say which of two very different faults it was: several
            // refreshes (the coalescing missed) or none (the exchange never
            // ran). By the time anyone looked, the re-run had replaced the
            // job log and the number was gone. Report() exists for exactly
            // this, and the sibling assertions already use it. The results
            // ride along because Direct returns its error: a refresh that
            // never ran leaves nothing on the wire, and only they say why.
            Assert.True(1 == w.Token().Count,
                "four operations at once must open exactly ONE token request, saw " +
                w.Token().Count + " — calls: " + w.Report() + " — results: " +
                string.Join(", ", Array.ConvertAll(results,
                    r => "ok=" + r["ok"] + " err=" + ErrMessage(r))));
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void AStatusOutsideExchangeStatusesIsNotAnExpiry()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire { ApiStatus = new List<int> { 403 } };
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = ExchangeOpts(null),
            });

            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(1 == w.Api().Count, "403 is not in the default statuses");
            Assert.True(1 == w.Token().Count);
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void ExchangeStatusesAndFieldNamesAreConfigurable()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire
            {
                ApiStatus = new List<int> { 403, 200 },
                TokenPath = "oauth/grant",
                RespField = "token",
            };
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["feature"] = ExchangeOpts(new Dictionary<string, object?>
                {
                    ["path"] = "oauth/grant",
                    ["request"] = "grant",
                    ["response"] = "token",
                    ["statuses"] = new List<object?> { 403 },
                }),
            });

            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(2 == w.Api().Count, "403 was declared an expiry");
            Assert.True(w.Token()[0].Url.EndsWith("/oauth/grant", StringComparison.Ordinal),
                "the token endpoint is relative to base: " + w.Token()[0].Url);
            Assert.Contains("\"grant\"", w.Token()[0].Body);
            CredentialIs(w.Api()[1].Auth, "ACCESS02");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void AnExplicitCredentialIsSpentBeforeAnythingIsRefreshed()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire();
            var opts = Cred("HELDTOKEN01");
            opts["feature"] = ExchangeOpts(null);
            var client = SecretsClient(w, opts);

            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(0 == w.Token().Count, "nothing needed refreshing");
            CredentialIs(w.Api()[0].Auth, "HELDTOKEN01");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    [Fact]
    public void NoRefreshTokenAnywhereIsAnErrorNotAnUnauthenticatedCall()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ExchangeOpts(null),
        });

        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

        Assert.True(Equals(res["ok"], false),
            "expected a failure, got: " + res.GetValueOrDefault("ok"));
        Assert.True(0 == w.Api().Count,
            "a request must not go out unauthenticated because the chain was empty: " +
            w.Report());
    }

    [Fact]
    public void ExchangeAuthSwitchedOffSuppressesTheCredentialRefusalOrNot()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            // `auth.active: false` is the documented way to send no
            // credential at all. A refusal of a deliberately unauthenticated request is
            // not an expired token: refreshing it and retrying would transmit
            // exactly the credential the caller suppressed.
            var w = new Wire { ApiStatus = new List<int> { 401 } };
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["auth"] = new Dictionary<string, object?> { ["active"] = false },
                ["feature"] = ExchangeOpts(null),
            });

            client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(1 == w.Api().Count, "a suppressed request must not be retried");
            Assert.False(w.Api()[0].HasAuth,
                "no credential may be sent when auth is suppressed, got " +
                w.Api()[0].Auth);

            // AND NO REFRESH. Resolve() runs before WithRefresh's
            // suppression check, so the refresh token used to go to the
            // token endpoint in a request body even here. Stopping the
            // retry does not unsend it, and only the token endpoint can
            // see this.
            Assert.True(0 == w.Token().Count,
                "auth switched off suppressed the credential but the refresh token " +
                "was still POSTed to the exchange endpoint");
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // Test mode refreshes nothing and needs no token endpoint: the test feature
    // replaces the transport so no request leaves the process, and an
    // exchange would be the one HTTP call it could not stop.
    [CallingFact]
    public void TestModeRefreshesNothingAndNeedsNoTokenEndpoint()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var w = new Wire();
            var client = WithSecrets(extend =>
            {
                var opts = new Dictionary<string, object?>
                {
                    ["base"] = SecretsBase,
                    ["system"] = new Dictionary<string, object?>
                    {
                        ["fetch"] = (Func<string, Dictionary<string, object?>,
                            Dictionary<string, object?>>)w.Fetch,
                    },
                    ["feature"] = ExchangeOpts(null),
                };
                if (extend)
                {
                    opts["extend"] = new List<object?> { new SecretsFeature() };
                }
                return TestRunner.ExtendedClient(Keyed(opts), given => ProjectNameSDK.TestSDK(null, given));
            });

            DriveEntityOpUntil(client, "resolved the fake token",
                () => "" != SecretsOf(client)!.Credential());

            Assert.True(0 == w.Calls.Count,
                "test mode must not do IO, saw " + w.Calls.Count + " calls");
            // A deterministic placeholder, so offline suites need no
            // configuration.
            Assert.Equal("test-access_token", SecretsOf(client)!.Credential());
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // THE EXCHANGE WITH NO system.fetch, end to end over a real socket.
    //
    // The ordinary case: MakeOptions leaves system.fetch unset, so the API
    // call takes the SDK's default HttpClient transport and the token
    // refresh takes SdkUtility.DefaultHttpFetch. The refresh token is full
    // of JSON-hostile characters, which proves the body is SERIALISED and
    // not concatenated - a token carrying a quote, a backslash or a newline
    // must arrive as that literal value.
    [Fact]
    public void ExchangeOverARealSocketWithNoSystemFetch()
    {
        if (SkippedWithoutAuth()) return;

        const string tricky = "re\"fresh\\to\nken";

        var listener = new HttpListener();
        var port = FreePort();
        var prefix = "http://127.0.0.1:" + port + "/";
        listener.Prefixes.Add(prefix);
        listener.Start();

        var gotrefresh = "";
        var gotauth = "";
        var served = new ManualResetEventSlim(false);

        // A THREAD, not Task.Run: a test method that blocks on a Task is
        // xUnit1031, and the listener loop is not async work anyway.
        var serving = new Thread(() =>
        {
            try
            {
                while (listener.IsListening)
                {
                    var ctx = listener.GetContext();
                    var body = new StreamReader(ctx.Request.InputStream, Encoding.UTF8)
                        .ReadToEnd();

                    string payload;
                    if (ctx.Request.Url!.AbsolutePath.EndsWith("/auth/token", StringComparison.Ordinal))
                    {
                        var parsed = JsonSerializer.Deserialize<Dictionary<string, string>>(body);
                        gotrefresh = parsed != null && parsed.TryGetValue("refresh_token", out var r)
                            ? r : "";
                        payload = "{\"access_token\": \"RAWTOK01\"}";
                    }
                    else
                    {
                        var heard = ctx.Request.Headers.AllKeys.OfType<string>().ToDictionary(
                            k => k.ToLowerInvariant(), k => (object?)ctx.Request.Headers[k]);
                        gotauth = Placed(ctx.Request.RawUrl, heard) ?? "";
                        payload = "{}";
                        served.Set();
                    }

                    var bytes = Encoding.UTF8.GetBytes(payload);
                    ctx.Response.ContentType = "application/json";
                    ctx.Response.ContentLength64 = bytes.Length;
                    ctx.Response.OutputStream.Write(bytes, 0, bytes.Length);
                    ctx.Response.OutputStream.Close();
                }
            }
            catch (Exception)
            {
                // Teardown closes the listener out from under GetContext.
            }
        })
        { IsBackground = true };
        serving.Start();

        try
        {
            // No system.fetch ANYWHERE.
            var client = WithSecrets(extend =>
            {
                var opts = new Dictionary<string, object?>
                {
                    ["base"] = "http://127.0.0.1:" + port + "/api",
                    ["refresh"] = tricky,
                    ["allow"] = new Dictionary<string, object?>
                    {
                        ["op"] = new List<object?>
                        {
                            "create", "update", "patch", "load", "list", "remove", "command", "direct", "graphql",
                        },
                    },
                    ["feature"] = new Dictionary<string, object?>
                    {
                        ["secrets"] = new Dictionary<string, object?>
                        {
                            ["active"] = true,
                            ["name"] = "refresh_token",
                            // Pinned, since a scheme holding refresh is exchanged where its definition says.
                            ["exchange"] = new Dictionary<string, object?>
                            {
                                ["active"] = true,
                                ["url"] = "http://127.0.0.1:" + port + "/api/auth/token",
                            },
                        },
                    },
                };
                // The suite's scheme, which `refresh` would otherwise move the client off
                // where a set holding it comes first.
                if (Scheme?.GetValueOrDefault("name") is string name && "" != name)
                {
                    opts["auth"] = new Dictionary<string, object?> { ["scheme"] = name };
                }
                if (extend)
                {
                    opts["extend"] = new List<object?> { new SecretsFeature() };
                }
                return TestRunner.ExtendedClient(Keyed(opts));
            });

            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(Equals(res["ok"], true),
                "the raw exchange call failed: " + res.GetValueOrDefault("err"));
            Assert.True(served.Wait(TimeSpan.FromSeconds(5)),
                "the API request never reached the socket");

            Assert.Equal(tricky, gotrefresh);
            CredentialIs(gotauth, "RAWTOK01");
        }
        finally
        {
            listener.Stop();
            listener.Close();
            serving.Join(TimeSpan.FromSeconds(5));
        }
    }

    // An origin on a loopback port of its own: each request is handed to
    // `answer` as (method, path, body), which returns the status line, a
    // Location (or null) and the body to send back.
    private sealed class ExchangeOrigin : IDisposable
    {
        private readonly System.Net.Sockets.TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly Func<string, string, string, (string Status, string? Location, string Body)> _answer;

        public readonly string Base;

        public ExchangeOrigin(
            Func<string, string, string, (string Status, string? Location, string Body)> answer)
        {
            _answer = answer;
            _listener.Start();
            Base = "http://127.0.0.1:" + ((IPEndPoint)_listener.LocalEndpoint).Port;
            new Thread(Serve) { IsBackground = true }.Start();
        }

        public void Dispose() => _listener.Stop();

        private void Serve()
        {
            while (true)
            {
                System.Net.Sockets.TcpClient conn;
                try
                {
                    conn = _listener.AcceptTcpClient();
                }
                catch (Exception)
                {
                    return;
                }
                using (conn)
                {
                    try
                    {
                        Answer(conn.GetStream());
                    }
                    catch (IOException)
                    {
                    }
                }
            }
        }

        private void Answer(System.Net.Sockets.NetworkStream stream)
        {
            var reader = new StreamReader(stream);
            var first = (reader.ReadLine() ?? "").Split(' ');
            var length = 0;
            for (var line = reader.ReadLine(); "" != line; line = reader.ReadLine())
            {
                if (line == null)
                {
                    return;
                }
                var colon = line.IndexOf(':');
                if (0 < colon && "content-length" == line.Substring(0, colon).Trim().ToLowerInvariant())
                {
                    int.TryParse(line.Substring(colon + 1).Trim(), out length);
                }
            }
            var sent = new char[length];
            for (var got = 0; got < sent.Length;)
            {
                var read = reader.Read(sent, got, sent.Length - got);
                if (read <= 0)
                {
                    break;
                }
                got += read;
            }
            var (status, location, body) = _answer(first[0],
                1 < first.Length ? first[1] : "", new string(sent));
            var reply = Encoding.UTF8.GetBytes(
                "HTTP/1.1 " + status + "\r\nContent-Type: application/json\r\n" +
                (null == location ? "" : "Location: " + location + "\r\n") +
                "Content-Length: " + Encoding.UTF8.GetByteCount(body) +
                "\r\nConnection: close\r\n\r\n" + body);
            stream.Write(reply, 0, reply.Length);
        }
    }

    // Real origins: this one answers the exchange as Answer says and
    // records whatever else it gets; the other records everything.
    private sealed class RedirectOrigins : IDisposable
    {
        public readonly List<string> Elsewhere = new();
        public readonly List<string> Followed = new();
        public int Exchanged;
        public (int Status, string Location) Answer = (307, "");
        public readonly ExchangeOrigin Origin;
        public readonly ExchangeOrigin Other;

        public RedirectOrigins()
        {
            Other = new ExchangeOrigin((method, path, body) =>
            {
                lock (Elsewhere)
                {
                    Elsewhere.Add(method + " " + path + " " + body);
                }
                return ("200 OK", null, "{\"access_token\":\"ELSEWHERE01\"}");
            });
            Origin = new ExchangeOrigin((method, path, body) =>
            {
                lock (Followed)
                {
                    if ("/api/auth/token" == path)
                    {
                        Exchanged++;
                        return (Answer.Status + " X", Answer.Location, "");
                    }
                    Followed.Add((method + " " + path + " " + body).Trim());
                }
                return ("200 OK", null, "{\"access_token\":\"MOVED01\"}");
            });
        }

        public string Base => Origin.Base + "/api";
        public string Away => Other.Base + "/api/auth/token";

        public void Dispose()
        {
            Origin.Dispose();
            Other.Dispose();
        }
    }

    private static ProjectNameSDK RedirectClient(RedirectOrigins o, string? redirect = null)
    {
        return WithSecrets(extend =>
        {
            // Pinned, since a scheme holding refresh is exchanged where its definition says.
            var exchange = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["url"] = o.Base + "/auth/token",
            };
            if (null != redirect)
            {
                exchange["redirect"] = redirect;
            }
            var opts = new Dictionary<string, object?>
            {
                ["base"] = o.Base,
                ["refresh"] = "REFRESH01",
                ["allow"] = new Dictionary<string, object?>
                {
                    ["op"] = new List<object?>
                    {
                        "create", "update", "patch", "load", "list", "remove", "command", "direct", "graphql",
                    },
                },
                ["feature"] = new Dictionary<string, object?>
                {
                    ["secrets"] = new Dictionary<string, object?>
                    {
                        ["active"] = true,
                        ["name"] = "refresh_token",
                        ["exchange"] = exchange,
                    },
                },
            };
            if (extend)
            {
                opts["extend"] = new List<object?> { new SecretsFeature() };
            }
            return TestRunner.ExtendedClient(Keyed(opts));
        });
    }

    // Real listeners and the SDK's own raw fetch: a stub follows nothing.
    [Fact]
    public void ARedirectAnsweringTheExchangeIsAFailureAndNothingFollowsIt()
    {
        if (SkippedWithoutAuth()) return;

        using var o = new RedirectOrigins();
        var elsewhere = o.Elsewhere;
        var followed = o.Followed;

        var basev = o.Base;
        var away = o.Away;
        var answers = new[] { (307, away), (308, away), (302, away), (307, "/api/moved/token") };

        var allowed = new List<string>();
        var refused = 0;

        foreach (var next in answers)
        {
            o.Answer = next;
            var client = RedirectClient(o);

            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
            var message = ErrMessage(res);

            if (message.Contains(
                "token exchange failed: " + next.Item1 + " from " + basev + "/auth/token"))
            {
                refused++;
            }
            else
            {
                allowed.Add(next.Item1 + " to " + next.Item2 + ": ok=" + res["ok"] + " " + message);
            }
        }

        Console.WriteLine("secrets: exchange refused " + refused + " redirect(s), " +
            (elsewhere.Count + followed.Count) + " followed");

        Assert.True(0 == elsewhere.Count,
            "the exchange reached another origin: " + string.Join(" | ", elsewhere));
        Assert.True(0 == followed.Count,
            "a request followed a refused exchange: " + string.Join(" | ", followed));
        Assert.True(0 == allowed.Count,
            "a redirect was not a failed exchange: " + string.Join(" | ", allowed));
        Assert.Equal(answers.Length, refused);
    }

    [Fact]
    public void WithTheOptionARedirectOnTheExchangesOwnOriginIsFollowedAndNoOther()
    {
        if (SkippedWithoutAuth()) return;

        using var o = new RedirectOrigins();
        var sent = " {\"refresh_token\":\"REFRESH01\"}";
        // Each case: the status, the Location, and the path the exchange is
        // asked again at, or null where the redirect is refused.
        var cases = new (int, string, string?)[]
        {
            (307, "/api/moved/token", "/api/moved/token"),
            (308, o.Origin.Base + "/api/moved/token", "/api/moved/token"),
            // A Location of a query alone keeps the path that answered.
            (307, "?step=2", "/api/auth/token?step=2"),
            (307, o.Away, null),
            (302, "/api/moved/token", null),
            (307, "/api/auth/token", null),
        };

        var wrong = new List<string>();
        var followed = 0;
        var refused = 0;
        var looped = 0;

        foreach (var (status, location, path) in cases)
        {
            lock (o.Followed)
            {
                o.Answer = (status, location);
                o.Followed.Clear();
                o.Exchanged = 0;
            }

            var res = RedirectClient(o, "same-origin")
                .Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
            var message = ErrMessage(res);

            List<string> seen;
            lock (o.Followed)
            {
                seen = new List<string>(o.Followed);
                if ("/api/auth/token" == location)
                {
                    looped = o.Exchanged;
                }
            }
            var report = status + " to " + location + ": ok=" + res["ok"] + " " + message +
                " [" + string.Join(" | ", seen) + "]";

            if (null != path)
            {
                if (Equals(res["ok"], true) && 2 == seen.Count && "POST " + path + sent == seen[0])
                {
                    followed++;
                }
                else
                {
                    wrong.Add(report);
                }
            }
            else if (0 == seen.Count && message.Contains(
                "token exchange failed: " + status + " from " + o.Base + "/auth/token"))
            {
                refused++;
            }
            else
            {
                wrong.Add(report);
            }
        }

        Console.WriteLine("secrets: exchange opt-in followed " + followed +
            " redirect(s) on its own origin, refused " + refused + ", " +
            o.Elsewhere.Count + " elsewhere");

        Assert.True(0 == o.Elsewhere.Count,
            "the exchange reached another origin: " + string.Join(" | ", o.Elsewhere));
        Assert.True(0 == wrong.Count, string.Join(" || ", wrong));
        Assert.Equal(3, followed);
        Assert.Equal(3, refused);
        // A redirect to itself stops at the hop limit.
        Assert.Equal(6, looped);
    }

    // The answers the exchange and its retry came by, each let go once unless
    // it was read for its token. The direct() answer is let go too: direct()
    // hands on no reader.
    [Fact]
    public void AnAnswerTheExchangeOrItsRetryDoesNotHandOnIsLetGoOnce()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var retried = new Wire { ApiStatus = new List<int> { 401, 200 } };
            var refused = new Wire { ApiStatus = new List<int> { 401 }, TokenOk = 1 };
            var moved = new Wire();
            Func<string, Dictionary<string, object?>, Dictionary<string, object?>> movedfetch =
                (url, fetchdef) => url.EndsWith("/auth/token", StringComparison.Ordinal)
                    ? new Dictionary<string, object?>
                    {
                        ["status"] = 307,
                        ["statusText"] = "Temporary Redirect",
                        ["headers"] = new Dictionary<string, object?> { ["location"] = "/api/moved/token" },
                    }
                    : moved.Fetch(url.Replace("/moved/token", "/auth/token"), fetchdef);

            var got = new Dictionary<string, string>
            {
                ["retried"] = HeldBy(retried.Fetch, ExchangeOpts(null)),
                ["refused"] = HeldBy(refused.Fetch, ExchangeOpts(null)),
                ["moved"] = HeldBy(movedfetch,
                    ExchangeOpts(new Dictionary<string, object?> { ["redirect"] = "same-origin" })),
            };
            Assert.Equal(new Dictionary<string, string>
            {
                ["retried"] = "200 /auth/token: 0, 401 /thing: 1, 200 /auth/token: 0, 200 /thing: 1",
                ["refused"] = "200 /auth/token: 0, 401 /thing: 1, 500 /auth/token: 1",
                ["moved"] = "307 /auth/token: 1, 200 /moved/token: 0, 200 /thing: 1",
            }, got);
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    // Each answer a direct call came by, with the times it was let go. It is
    // named by its path alone, since a query may carry the credential.
    private static string HeldBy(Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch,
        Dictionary<string, object?> feature)
    {
        var seen = new List<(string Name, FhLetGo Body)>();
        Func<string, Dictionary<string, object?>, Dictionary<string, object?>> counting = (url, fetchdef) =>
        {
            var res = fetch(url, fetchdef);
            var body = new FhLetGo();
            res["body"] = body;
            var path = url.Substring(SecretsBase.Length).Split('?')[0];
            seen.Add((res["status"] + " " + path, body));
            return res;
        };
        ExchangeClient(counting, feature).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
        return string.Join(", ", seen.Select(held => held.Name + ": " + held.Body.Count));
    }

    // A client with the secrets feature that `feature` sets, through `fetch`.
    private static ProjectNameSDK ExchangeClient(
        Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch,
        Dictionary<string, object?> feature)
    {
        return WithSecrets(extend =>
        {
            var opts = new Dictionary<string, object?>
            {
                ["base"] = SecretsBase,
                ["allow"] = new Dictionary<string, object?> { ["op"] = new List<object?> { "direct" } },
                // The project may give every client a prefix, which the paths a test names leave out.
                ["path"] = new Dictionary<string, object?> { ["prefix"] = "" },
                ["system"] = new Dictionary<string, object?> { ["fetch"] = fetch },
                ["feature"] = feature,
            };
            if (extend)
            {
                opts["extend"] = new List<object?> { new SecretsFeature() };
            }
            return TestRunner.ExtendedClient(Keyed(opts));
        });
    }

    // A token answer's body that is already data, counting the times it is let go.
    private sealed class HeldData : Dictionary<string, object?>, IDisposable
    {
        public int Released;

        public void Dispose() => Released++;
    }

    // An exchange answer without json() is let go once its token is taken or
    // found missing; one read by its json is not.
    [Fact]
    public void AnExchangeAnswerItsJsonDoesNotReadIsLetGoOnceItsTokenTakenOrNot()
    {
        if (SkippedWithoutAuth()) return;

        Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", "REFRESH01");
        try
        {
            var got = new Dictionary<string, string>();
            Wire? data = null;
            foreach (var shape in new[] { "a reader", "data", "read by its json" })
            {
                var wire = new Wire();
                var bodies = new List<object>();
                Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch = (url, fetchdef) =>
                {
                    var res = wire.Fetch(url, fetchdef);
                    if (url.EndsWith("/auth/token", StringComparison.Ordinal))
                    {
                        object body = new FhLetGo();
                        if ("data" == shape)
                        {
                            var held = new HeldData();
                            foreach (var kv in (Dictionary<string, object?>)((Func<object?>)res["json"]!)()!)
                            {
                                held[kv.Key] = kv.Value;
                            }
                            body = held;
                        }
                        if ("read by its json" != shape)
                        {
                            res.Remove("json");
                        }
                        res["body"] = body;
                        bodies.Add(body);
                    }
                    return res;
                };
                ExchangeClient(fetch, ExchangeOpts(null)).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
                got[shape] = string.Join(" ", bodies.Select(b => b is HeldData held ? held.Released : ((FhLetGo)b).Count));
                if ("data" == shape)
                {
                    data = wire;
                }
            }
            CredentialIs(data!.Api()[0].Auth, "ACCESS01");
            Assert.Equal(new Dictionary<string, string>
            {
                ["a reader"] = "1",
                ["data"] = "1",
                ["read by its json"] = "0",
            }, got);
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvPrefix + "REFRESH_TOKEN", null);
        }
    }

    private static int FreePort()
    {
        var probe = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        probe.Start();
        var port = ((IPEndPoint)probe.LocalEndpoint).Port;
        probe.Stop();
        return port;
    }


    // --- concurrency -------------------------------------------------------

    // A provider failure closes the transport gate; a later retry that
    // SUCCEEDS reopens it and every waiting operation goes out with the
    // FRESH credential - never the stale pre-failure header, and never
    // nothing. This is also the lane that would expose an unlocked Sekreto
    // cache (a concurrently-mutated List<T> corrupts silently) or a mutated
    // shared options map.
    [Fact]
    public void TheGateRecoversUnderConcurrency()
    {
        if (SkippedWithoutAuth()) return;

        var mode = "fail";
        var release = new ManualResetEventSlim(false);

        var flaky = new ProbeProvider
        {
            Fn = name =>
            {
                var m = Volatile.Read(ref mode);
                if ("fail" == m)
                {
                    throw new SekretoError("vault unreachable");
                }
                if ("slow" == m)
                {
                    release.Wait(TimeSpan.FromSeconds(5));
                }
                return Key == name ? "FRESH01" : null;
            },
        };

        var w = new Wire();
        var client = SecretsClient(w, new Dictionary<string, object?>
        {
            ["feature"] = ProviderOpts(flaky,
                new Dictionary<string, object?> { ["cache"] = false }),
        });

        // 1. The failure closes the gate: nothing reaches the wire.
        var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/gated" });
        Assert.True(Equals(res["ok"], false), "a failed resolution must refuse the request");
        Assert.True(0 == w.Calls.Count,
            "a failed resolution must keep the wire silent, saw " + w.Report());

        // 2. Recovery under concurrency: eight operations race the slow
        // retry; all of them must come out carrying the fresh credential.
        Volatile.Write(ref mode, "slow");

        var opening = new Thread(() =>
        {
            Thread.Sleep(20);
            release.Set();
        })
        { IsBackground = true };
        opening.Start();

        Parallel.For(0, 8, i =>
            client.Direct(new Dictionary<string, object?> { ["path"] = "/c" + i }));

        opening.Join(TimeSpan.FromSeconds(5));

        Assert.True(0 < w.Api().Count, "recovery must let the operations out");
        foreach (var call in w.Api())
        {
            CredentialIs(call.Auth, "FRESH01");
        }
    }

    // --- the client-credentials grant ------------------------------------
    //
    // A form body, the client's own Basic credentials, and the token renewed
    // on a refusal or once its life is spent.

    private const string ClientId = "CLIENT01";
    // Each half is form-encoded before the pair is joined: the colon, the
    // slash and the space must not reach the Basic value as they are.
    private const string ClientSecret = "S3CR:ET/01 x";
    private const string ClientPair = "CLIENT01:S3CR%3AET%2F01+x";
    private const string GrantForm = "grant_type=client_credentials";

    // A value as a form encodes it: letters, digits and *-._ as they are, a space as +.
    private static string FormValue(string value) => string.Concat(Encoding.UTF8.GetBytes(value).Select(b =>
        char.IsAsciiLetterOrDigit((char)b) || "*-._".Contains((char)b) ? ((char)b).ToString()
            : ' ' == b ? "+" : "%" + b.ToString("X2")));

    // A store of its own, so the options the caller set do not carry the pair.
    private static ProbeProvider ClientStore() => new()
    {
        Fn = name => "client.id" == name ? ClientId : "client.secret" == name ? ClientSecret : null,
    };

    private static Dictionary<string, object?> GrantOpts(Dictionary<string, object?>? xextra,
        object? provider = null)
    {
        var x = new Dictionary<string, object?> { ["active"] = true, ["grant"] = "client_credentials" };
        foreach (var kv in xextra ?? new Dictionary<string, object?>())
        {
            x[kv.Key] = kv.Value;
        }
        return ProviderOpts(provider ?? ClientStore(), new Dictionary<string, object?> { ["exchange"] = x });
    }

    // The client option's own entries, beside the grant: an id, a secret, a scope.
    private static ProjectNameSDK GrantClient(Wire w, Dictionary<string, object?>? client = null,
        object? provider = null)
    {
        var opts = new Dictionary<string, object?> { ["feature"] = GrantOpts(null, provider) };
        if (null != client)
        {
            opts["client"] = client;
        }
        return SecretsClient(w, opts);
    }

    // Every string a value holds, wherever it sits: the options carry a
    // provider and a transport, which no serialiser takes.
    private static string Flat(object? val) => val switch
    {
        string text => text,
        IDictionary<string, object?> map => string.Join(",", map.Select(kv => kv.Key + ":" + Flat(kv.Value))),
        IEnumerable<object?> list => string.Join(",", list.Select(Flat)),
        _ => val?.ToString() ?? "",
    };

    // Every refresh was the grant: this form body, and the client's own
    // Basic credentials. Answers how many there were.
    private static int Granted(Wire w, string body, string pair)
    {
        foreach (var t in w.Token())
        {
            Assert.Equal("application/x-www-form-urlencoded", t.ContentType);
            Assert.Equal("Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes(pair)), t.Authorization);
            Assert.Equal(body, t.Body);
            Assert.Equal("manual", t.Redirect);
        }
        return w.Token().Count;
    }

    [Fact]
    public void TheClientCredentialsGrant()
    {
        if (SkippedWithoutAuth()) return;

        var probe = new Dictionary<string, object?> { ["path"] = "/thing" };

        var w = new Wire();
        var res = GrantClient(w, new Dictionary<string, object?> { ["scope"] = "payments:read accounts" })
            .Direct(probe);
        Assert.True(Equals(res["ok"], true), ErrMessage(res));
        Assert.Single(w.Token());
        var refreshed = Granted(w, GrantForm + "&scope=payments%3Aread+accounts", ClientPair);
        CredentialIs(w.Api()[0].Auth, "ACCESS01");

        w = new Wire { Expires = 3600 };
        var client = GrantClient(w);
        client.Direct(probe);
        client.Direct(new Dictionary<string, object?> { ["path"] = "/next" });
        Assert.Single(w.Token());
        refreshed += Granted(w, GrantForm, ClientPair);
        CredentialIs(w.Api()[1].Auth, "ACCESS01");

        var explicitPair = new Dictionary<string, object?>
        {
            ["id"] = "EXPLICITID01",
            ["secret"] = "EXPLICITSECRET01",
        };
        // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
        var exchange = SdkOption.SetSchemes(TestRunner.SetOf(TestRunner.AtPath(new Dictionary<string, object?>
        {
            ["client"] = explicitPair,
            ["base"] = SecretsBase,
        }))).Select(s => s.GetValueOrDefault("exchange") as Dictionary<string, object?>)
            .FirstOrDefault(x => null != x);
        var exchangeUrl = exchange?.GetValueOrDefault("url") as string;
        var exchangeScope = exchange?.GetValueOrDefault("scope") as string;
        w = new Wire { TokenPath = null == exchange ? "auth/token" : TokenPathOf(exchange) };
        client = GrantClient(w, explicitPair);
        res = client.Direct(probe);
        Assert.True(Equals(res["ok"], true), ErrMessage(res));
        Assert.Single(w.Token());
        if (null != exchangeUrl)
        {
            Assert.Equal(exchangeUrl, w.Token()[0].Url);
        }
        refreshed += Granted(w, GrantForm + (null == exchangeScope ? "" : "&scope=" + FormValue(exchangeScope)),
            "EXPLICITID01:EXPLICITSECRET01");
        Assert.Equal("EXPLICITID01", SecretsOf(client)!.GetSekreto()!.GetFrom("options", "client.id"));

        w = new Wire { ApiStatus = new List<int> { 401, 200 } };
        res = GrantClient(w).Direct(probe);
        Assert.True(Equals(res["ok"], true), ErrMessage(res));
        Assert.Equal(2, w.Token().Count);
        Assert.Equal(2, w.Api().Count);
        CredentialIs(w.Api()[1].Auth, "ACCESS02");
        refreshed += Granted(w, GrantForm, ClientPair);
        var refusal = w.Token().Count - 1;

        w = new Wire { Expires = 1 };
        client = GrantClient(w);
        client.Direct(probe);
        Thread.Sleep(1100);
        client.Direct(probe);
        Assert.Equal(2, w.Token().Count);
        Assert.Equal(2, w.Api().Count);
        CredentialIs(w.Api()[1].Auth, "ACCESS02");
        refreshed += Granted(w, GrantForm, ClientPair);
        var expiry = w.Token().Count - 1;

        w = new Wire();
        res = GrantClient(w, null, new ProbeProvider()).Direct(probe);
        Assert.False(Equals(res["ok"], true));
        Assert.Contains("no client credentials: the provider chain has no 'client.id', " +
            "and " + SdkOption.Path("client.id") + " is unset", ErrMessage(res));
        Assert.Empty(w.Calls);

        // No system.fetch: a supplied one is the caller's, and is not guarded.
        // Nothing listens on port 9, so a refresh the guard let through fails
        // there.
        var prior = Environment.GetEnvironmentVariable("VOXGIG_GETONLY_GUARD");
        Environment.SetEnvironmentVariable("VOXGIG_GETONLY_GUARD", "TRUE");
        try
        {
            var guarded = WithSecrets(extend =>
            {
                var opts = new Dictionary<string, object?>
                {
                    ["base"] = "http://127.0.0.1:9/api",
                    ["feature"] = GrantOpts(null),
                };
                if (extend)
                {
                    opts["extend"] = new List<object?> { new SecretsFeature() };
                }
                return TestRunner.ExtendedClient(Keyed(opts));
            });
            res = guarded.Direct(probe);
        }
        finally
        {
            Environment.SetEnvironmentVariable("VOXGIG_GETONLY_GUARD", prior);
        }
        Assert.False(Equals(res["ok"], true));
        Assert.Contains("[GET-ONLY GUARD] blocked POST /api/auth/token", ErrMessage(res));
        var getonly = 1;

        // Refreshed, refused, and the second refresh fails: the refusal is the
        // answer. Then the first refresh fails.
        w = new Wire { ApiStatus = new List<int> { 401 }, TokenOk = 1 };
        client = GrantClient(w);
        var failed = client.Direct(probe);
        Assert.Equal(2, w.Token().Count);
        Assert.False(Equals(failed["ok"], true));
        var broken = GrantClient(new Wire { TokenOk = 0 }).Direct(probe);
        Assert.Contains("token exchange failed: 500", ErrMessage(broken));

        var basic = Convert.ToBase64String(Encoding.UTF8.GetBytes(ClientPair));
        var rootctx = client.GetRootCtx();
        var cleaned = rootctx.Utility!.Clean(rootctx,
            "id " + ClientId + ", secret " + ClientSecret + ", basic " + basic);
        var surfaces = new[]
        {
            Flat(client.Options()),
            ErrMessage(failed),
            ErrMessage(broken),
            cleaned as string ?? "",
        };
        var leaks = surfaces.Count(text => new[] { ClientId, ClientSecret, basic }.Any(text.Contains));
        Assert.True(0 == leaks, "a client credential was carried out: " + string.Join(" | ", surfaces));

        Console.WriteLine("secrets: client credentials grant refreshed " + refreshed + " token(s), renewed " +
            refusal + " on a refusal and " + expiry + " on expiry, refused " + getonly +
            " under GET-only, " + leaks + " leak(s)");
    }

    // --- auth off -------------------------------------------------------
    //
    // Off by the config where it declares no auth, else by
    // `auth.active: false`: either way the feature places no credential, refreshes
    // no token and retries nothing.

    [Fact]
    public void AuthOffPlacesNoCredentialAndRefreshesNoToken()
    {
        var declared = DeclaresAuth();
        var secrets = new[] { "OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01" };
        bool Carries(WireCall call) =>
            call.HasAuth || secrets.Any(s => call.Values.Contains(s) || call.Url.Contains(s));
        var sent = new List<WireCall>();
        var refreshed = 0;
        var unnamed = 0;

        // An unnamed exchange names its secret as with auth on, by the scheme's
        // credential option, or not at all where the API declares no scheme.
        var scenarios = new (string What, string Env, string Value, Dictionary<string, object?> Opts, int Status)[]
        {
            ("a key the chain resolves", CredEnv, "OFFKEY01",
                new Dictionary<string, object?> { ["feature"] = SecretsOpts(null) }, 200),
            ("an explicit credential", "", "",
                new Dictionary<string, object?>(Cred("OFFKEY02")) { ["feature"] = SecretsOpts(null) }, 200),
            ("a refusal", EnvPrefix + "REFRESH_TOKEN", "OFFREFRESH01",
                new Dictionary<string, object?> { ["feature"] = ExchangeOpts(null) }, 401),
            ("an unnamed refresh exchange", "", "", new Dictionary<string, object?>
            {
                ["refresh"] = "OFFREFRESH01",
                ["feature"] = SecretsOpts(new Dictionary<string, object?>
                {
                    ["exchange"] = new Dictionary<string, object?> { ["active"] = true },
                }),
            }, 401),
            ("an unnamed client credentials exchange", "", "", new Dictionary<string, object?>
            {
                ["client"] = new Dictionary<string, object?> { ["id"] = "OFFKEY01", ["secret"] = "OFFKEY02" },
                ["feature"] = SecretsOpts(new Dictionary<string, object?>
                {
                    ["exchange"] = new Dictionary<string, object?>
                    {
                        ["active"] = true,
                        ["grant"] = "client_credentials",
                    },
                }),
            }, 401),
        };

        foreach (var (what, env, value, opts, status) in scenarios)
        {
            if ("" != env)
            {
                Environment.SetEnvironmentVariable(env, value);
            }
            try
            {
                var w = new Wire { ApiStatus = new List<int> { status } };
                if (declared)
                {
                    opts["auth"] = new Dictionary<string, object?> { ["active"] = false };
                }
                var client = SecretsClient(w, opts);

                client.Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

                Assert.True(1 == w.Api().Count, what + ": a request was retried with auth off");
                Assert.True(0 == w.Token().Count, what + ": a token was refreshed with auth off");
                Assert.False(Carries(w.Api()[0]), what + ": a credential was sent with auth off: " + w.Report());
                Assert.Equal("", SecretsOf(client)!.Credential());

                sent.AddRange(w.Api());
                refreshed += w.Token().Count;
                if (what.StartsWith("an unnamed", StringComparison.Ordinal))
                {
                    unnamed++;
                }
            }
            finally
            {
                if ("" != env)
                {
                    Environment.SetEnvironmentVariable(env, null);
                }
            }
        }

        Console.WriteLine("secrets: auth off by " + (declared ? "option" : "config") + ": " +
            sent.Count + " request(s), " + sent.Count(Carries) + " credential(s), " +
            refreshed + " token(s)");
        Console.WriteLine("secrets: auth off with an unnamed exchange: " + unnamed + " client(s) built");
    }

    // With the feature active the auth step leaves no mark, since the
    // credential is placed later, at the transport: a refusal reads as the
    // server sent it.
    [CallingFact]
    public void ARefusalReadsBareWithTheFeatureActive()
    {
        if (SkippedWithoutAuth()) return;

        var bare = new System.Text.RegularExpressions.Regex("request: 401: [^:]*$");
        Dictionary<string, object?> Memory(string key, string value) => ProviderOpts(
            new Dictionary<string, object?>
            {
                ["kind"] = "memory",
                ["values"] = new Dictionary<string, object?> { [key] = value },
            },
            null);
        void Refused(Wire wire, Dictionary<string, object?> feature)
        {
            _lasterr = null;
            DriveEntityOp(SecretsClient(wire, new Dictionary<string, object?> { ["feature"] = feature }), wire);
            Assert.True(null != _lasterr, "a 401 did not fail the operation");
            Assert.True(bare.IsMatch(_lasterr!.Message), "expected a bare message, got: " + _lasterr.Message);
        }
        var seen = new int[3];

        var w = new Wire { ApiStatus = new List<int> { 401 } };
        Refused(w, Memory(Names.EnvKey(Key), "BAREKEY01"));
        CredentialIs(w.Api()[0].Auth, "BAREKEY01");
        seen[0]++;

        w = new Wire { ApiStatus = new List<int> { 401, 401 } };
        var exchange = Memory("REFRESH_TOKEN", "BAREREFRESH01");
        var fopts = (Dictionary<string, object?>)exchange["secrets"]!;
        fopts["name"] = "refresh_token";
        fopts["exchange"] = new Dictionary<string, object?> { ["active"] = true };
        Refused(w, exchange);
        Assert.True(2 == w.Token().Count, "expected the first refresh and one on the refusal");
        Assert.True(2 == w.Api().Count, "expected the request to be retried once");
        CredentialIs(w.Api()[1].Auth, "ACCESS02");
        seen[1]++;

        w = new Wire { ApiStatus = new List<int> { 401 } };
        Refused(w, Memory("OTHER", "x"));
        Assert.False(w.Api()[0].HasAuth, "nothing resolved, yet a credential went out");
        seen[2]++;

        Console.WriteLine("secrets: 401 bare with a resolved credential: " + seen[0] +
            ", after a refresh: " + seen[1] + ", with none: " + seen[2]);
    }


    // --- beside a credential the caller set --------------------------------

    private static readonly string[] States = { "option", "empty", "key", "token" };

    // A header name in lower case, and with its first letter upper case.
    private static string[] Spellings(string name)
    {
        var lower = name.ToLowerInvariant();
        return new[] { lower, lower.Substring(0, 1).ToUpperInvariant() + lower.Substring(1) };
    }

    private static string Where(Dictionary<string, object?> scheme) =>
        StructUtils.GetPath(scheme, StructUtils.Jt("auth", "in")) as string ?? "header";

    // The name a scheme sends under, which the config omits where it is the default.
    private static string SentAs(Dictionary<string, object?> scheme) =>
        StructUtils.GetPath(scheme, StructUtils.Jt("auth", "name")) is string name && "" != name ? name : "Authorization";

    // The options that set a value under a scheme's name for every call: a header
    // or a cookie, in each spelling of the header, or a parameter's default.
    private static List<(string Key, object? Value)> Ways(Dictionary<string, object?> scheme, string value)
    {
        var name = SentAs(scheme);
        if ("query" == Where(scheme))
        {
            return new() { ("params", new Dictionary<string, object?> { [name] = value }) };
        }
        var cookie = "cookie" == Where(scheme);
        return Spellings(cookie ? "cookie" : name).Select(header => ("headers", (object?)new Dictionary<string, object?>
        {
            [header] = cookie ? "theme=dark; " + name + "=" + value : value,
        })).ToList();
    }

    // An operation that declares the scheme's name as an argument, which its match
    // gives or not, through the steps it takes to its response.
    private static void Operate(ProjectNameSDK client, Dictionary<string, object?> scheme,
        Dictionary<string, object?> match)
    {
        var utility = client.GetUtility();
        var ctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "load",
            ["point"] = new Dictionary<string, object?>
            {
                ["parts"] = new List<object?> { "thing" },
                ["args"] = new Dictionary<string, object?>
                {
                    ["params"] = new List<object?>(),
                    [Where(scheme)] = new List<object?>
                    {
                        new Dictionary<string, object?>
                        {
                            ["name"] = SentAs(scheme),
                            ["orig"] = SentAs(scheme),
                            ["kind"] = Where(scheme),
                        },
                    },
                },
                ["params"] = new List<object?>(),
                ["alias"] = new Dictionary<string, object?>(),
                ["transform"] = new Dictionary<string, object?>(),
            },
            ["reqmatch"] = match,
        }, client.GetRootCtx());
        utility.MakeSpec(ctx);
        utility.MakeRequest(ctx);
    }

    // The placement of the credential this SDK sends first.
    private static readonly Dictionary<string, object?> Owned = new()
    {
        ["auth"] = new Dictionary<string, object?> { ["in"] = CredIn, ["name"] = CredName },
    };

    // A value that went out as a credential is one the cleaned copies mask.
    private static bool Registered(ProjectNameSDK client, string value) =>
        !(Convert.ToString(client.GetUtility().Clean(client.GetRootCtx(), "sent " + value), System.Globalization.CultureInfo.InvariantCulture) ?? "").Contains(value);

    // The values a request carries under a header name, however it is spelled.
    private static List<string> ValuesOf(WireCall call, string name) =>
        call.Headers.Where(h => name.Equals(h.Key, StringComparison.OrdinalIgnoreCase))
            .Select(h => Convert.ToString(h.Value, System.Globalization.CultureInfo.InvariantCulture) ?? "").ToList();

    private static string Shown(WireCall call) =>
        call.Url + " " + string.Join(", ", call.Headers.Select(h => h.Key + "=" + h.Value));

    private static Dictionary<string, object?> Holding(Dictionary<string, object?> values,
        Dictionary<string, object?>? extra = null) =>
        ProviderOpts(new Dictionary<string, object?> { ["kind"] = "memory", ["values"] = values }, extra);

    // The options of a client: the key as its option with the feature off, or the
    // feature on with a chain that resolves nothing, the key, or a refresh token
    // that gets one.
    private static Dictionary<string, object?> Chained(string state)
    {
        var opts = "option" == state ? Cred("HELDKEY01", "PASS01") : new Dictionary<string, object?>();
        opts["feature"] = state switch
        {
            "option" => new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?> { ["active"] = false },
            },
            "key" => Holding(new Dictionary<string, object?> { [Names.EnvKey(Key)] = "HELDKEY01" }),
            "token" => Holding(new Dictionary<string, object?> { ["REFRESH_TOKEN"] = "REFRESH01" },
                new Dictionary<string, object?>
                {
                    ["name"] = "refresh_token",
                    ["exchange"] = new Dictionary<string, object?> { ["active"] = true },
                }),
            _ => Holding(new Dictionary<string, object?> { ["OTHER"] = "x" }),
        };
        return opts;
    }

    [Fact]
    public void WhatACallPassesItselfGoesOutAsPassedAndItsRefusalRefreshesNothing()
    {
        if (SkippedWithoutAuth()) return;

        int own = 0, kept = 0;
        foreach (var state in States)
        {
            foreach (var way in Ways(Owned, "OWN01"))
            {
                var w = new Wire { ApiStatus = new List<int> { 401 } };
                var client = SecretsClient(w, Chained(state));
                var calls = "query" == CredIn
                    ? new List<(string Key, object? Value)>
                    {
                        ("query", new Dictionary<string, object?> { [CredName] = "OWN01" }),
                        ("path", "/thing?" + CredName + "=OWN01"),
                    }
                    : new List<(string Key, object? Value)>
                    {
                        ("ctrl", new Dictionary<string, object?> { [way.Key] = way.Value }), way,
                    };
                foreach (var (key, value) in calls)
                {
                    client.Direct(new Dictionary<string, object?> { ["path"] = "/thing", [key] = value });
                }
                // A query argument is not the call's own.
                var argued = "query" != CredIn;
                if (argued)
                {
                    Operate(client, Owned, new Dictionary<string, object?> { [CredName] = "OWN01" });
                }

                var which = state + ": ";
                Assert.True(0 == w.Token().Count, which + "a token was refreshed");
                Assert.True((argued ? 3 : 2) == w.Api().Count, which + "a refusal was retried: " + w.Report());
                own += w.Api().Count;
                foreach (var call in w.Api())
                {
                    Assert.True("OWN01" == Carried(call, Owned), which + Shown(call));
                    kept++;
                }
            }
        }
        Console.WriteLine("secrets: the call's own " + CredIn + " kept on " + kept + " of " + own + " request(s)");
    }

    [Fact]
    public void WhatTheClientSetsGivesWayToACredentialTheClientHoldsAndToNothingElse()
    {
        if (SkippedWithoutAuth()) return;

        var cases = Ways(Owned, "OWN01").Select(way => (Way: way, Match: new Dictionary<string, object?>())).ToList();
        // A query argument does as the client's own parameter.
        if ("query" == CredIn)
        {
            cases.Add((("params", null), new Dictionary<string, object?> { [CredName] = "OWN01" }));
        }

        int sent = 0, replaced = 0;
        foreach (var on in new[] { true, false })
        {
            foreach (var state in States)
            {
                foreach (var (way, match) in cases)
                {
                    var w = new Wire { ApiStatus = new List<int> { 401 } };
                    var opts = Chained(state);
                    if (null != way.Value)
                    {
                        opts[way.Key] = way.Value;
                    }
                    if (!on)
                    {
                        opts["auth"] = new Dictionary<string, object?> { ["active"] = false };
                    }
                    var client = SecretsClient(w, opts);
                    Operate(client, Owned, match);

                    var refreshed = on && "token" == state;
                    var held = on && "empty" != state;
                    var which = (on ? "" : "auth off, ") + state + ": ";
                    Assert.True((refreshed ? 2 : 0) == w.Token().Count, which + w.Report());
                    Assert.True((refreshed ? 2 : 1) == w.Api().Count, which + w.Report());
                    for (var i = 0; i < w.Api().Count; i++)
                    {
                        var call = w.Api()[i];
                        var value = Carried(call, Owned) ?? "";
                        if (held)
                        {
                            CredentialIs(value, refreshed ? "ACCESS0" + (1 + i) : "HELDKEY01",
                                "option" == state ? "PASS01" : "");
                            replaced++;
                        }
                        else
                        {
                            Assert.True("OWN01" == value, which + Shown(call));
                            sent++;
                        }
                    }
                    Assert.True(0 == match.Count || held != Registered(client, "OWN01"), which + "registered");
                }
            }
        }
        Console.WriteLine("secrets: the client's " + CredIn + " sent on " + sent + " request(s), replaced on " +
            replaced);
    }


    // --- sets of schemes ---------------------------------------------------

    // The sets of schemes this SDK chooses between.
    private static readonly List<Dictionary<string, object?>> Sets =
        TestRunner.Sets().OfType<Dictionary<string, object?>>().ToList();

    private static List<Dictionary<string, object?>> SchemesOf(Dictionary<string, object?>? set) =>
        SdkOption.SetSchemes(set);

    private static string KindOf(Dictionary<string, object?>? node) => node?.GetValueOrDefault("kind") as string ?? "";

    private static string NameOf(Dictionary<string, object?>? node) => node?.GetValueOrDefault("name") as string ?? "";

    private static string? SlotOf(Dictionary<string, object?> scheme, string slot) =>
        StructUtils.GetPath(scheme, StructUtils.Jt("slot", slot)) as string;

    // What a request carries under one scheme of a set, where that scheme places it.
    private static string? Carried(WireCall call, Dictionary<string, object?> scheme)
    {
        var where = Where(scheme);
        var name = SentAs(scheme);
        var found = new List<string>();
        if ("query" == where)
        {
            var at = call.Url.IndexOf('?');
            foreach (var pair in at < 0 ? Array.Empty<string>() : call.Url.Substring(at + 1).Split('&'))
            {
                var kv = pair.Split('=', 2);
                if (name == Uri.UnescapeDataString(kv[0]))
                {
                    found.Add(Uri.UnescapeDataString(1 < kv.Length ? kv[1] : ""));
                }
            }
        }
        else if ("cookie" == where)
        {
            foreach (var piece in string.Join(", ", ValuesOf(call, "cookie")).Split(';'))
            {
                var kv = piece.Trim().Split('=', 2);
                if (name == kv[0])
                {
                    found.Add(1 < kv.Length ? kv[1] : "");
                }
            }
        }
        else
        {
            found.AddRange(ValuesOf(call, name));
        }
        return 0 == found.Count ? null : string.Join(", ", found);
    }

    private static string Formed(Dictionary<string, object?> scheme, string value)
    {
        var prefix = "header" == Where(scheme)
            ? StructUtils.GetPath(scheme, StructUtils.Jt("auth", "prefix")) as string ?? "" : "";
        return "" == prefix ? value : prefix + " " + value;
    }

    private static string EnvOf(string id) => Names.EnvKey(id, EnvPrefix);

    private static Dictionary<string, object?> HoldingIds(params (string? Id, string Value)[] entries)
    {
        var opts = new Dictionary<string, object?>();
        foreach (var (id, value) in entries)
        {
            TestRunner.Place(opts, SdkOption.Path(id!), value);
        }
        return opts;
    }

    // The kinds of scheme that send a key as given, and those that refresh a token.
    private static readonly string[] RawKinds = { "apikey", "bearer" };
    private static readonly string[] Refreshing = { "client", "refresh" };

    // A field of a form-encoded body.
    private static string? FormField(string body, string field) =>
        body.Split('&').Select(pair => pair.Split('=', 2))
            .Where(kv => field == Uri.UnescapeDataString(kv[0].Replace('+', ' ')))
            .Select(kv => Uri.UnescapeDataString((1 < kv.Length ? kv[1] : "").Replace('+', ' ')))
            .FirstOrDefault();

    // What the set cases saw, for the lines the lanes read.
    private sealed class SetsSeen
    {
        public int Records, Several, Basic, Signing, First, Refresh, Credname, Given, Scope, Again,
            Beside, Gave, Alone;
    }

    // xunit 2 has neither a runtime skip nor an after-all hook whose output the
    // console logger shows, so the set cases run as steps of one test, each
    // printing why it skips, and the counts print once every case has run.
    [Fact]
    public void TheSetsOfThisSdk()
    {
        if (SkippedWithoutAuth()) return;
        var seen = new SetsSeen();
        EachRecordOfASetOfSeveralSchemesIsAskedOfTheChainByItsOwnId(seen);
        FeatureSecretsNameIsRefusedWhereTheChosenSetAsksForSeveralRecords();
        ABasicSetAsksTheChainForItsUserAndItsPasswordByTheirIds(seen);
        TheSignerAsksTheChainForItsKeyByEachRecordsId(seen);
        WhatTheCallerSetsGoesOutBesideASetTheChainResolvesInPartAndNotBesideAnother(seen);
        AClientSchemeSpendsTheCallersTokenFirstThenRefreshesWithItsDeclaredExchange(seen);
        ARefreshSchemeAsksTheChainForItsRefreshTokenByThatRecordsId(seen);
        EachValueGivenInCodeReachesItsOwnSchemeWhereTwoRecordsMeetAsEnvironmentNames(seen);
        EachClientSchemeAsksForItsTokenWithTheScopeItsOwnExchangeDeclares(seen);
        ASetTheChainResolvesInPartIsAskedAgainOnTheNextRequest(seen);
        Console.WriteLine("secrets: sets asked the chain for " + seen.Records + " record(s) of " + seen.Several +
            " set(s) of several schemes, " + seen.Basic + " Basic set(s) and " + seen.Signing +
            " signing set(s), and spent the caller's token first in " + seen.First + " client set(s)");
        Console.WriteLine("secrets: refresh sets asked the chain for the refresh token by its own id in " +
            seen.Refresh + " set(s), and by the credential's name where that held none in " + seen.Credname);
        Console.WriteLine("secrets: " + seen.Given + " value(s) given in code reached their own scheme, " +
            seen.Scope + " token request(s) carried their scheme's scope, and " + seen.Again +
            " set(s) resolved in part were asked again");
        Console.WriteLine("secrets: the caller's credential went out beside " + seen.Beside +
            " set(s) resolved in part, gave way to " + seen.Gave + " other set(s), and went out for " +
            seen.Alone + " that resolved none");
    }

    private static void SetSkip(string why, [System.Runtime.CompilerServices.CallerMemberName] string test = "")
    {
        Console.WriteLine("SKIP " + test + ": " + why);
    }

    private static void EachRecordOfASetOfSeveralSchemesIsAskedOfTheChainByItsOwnId(SetsSeen seen)
    {
        // Records that meet as environment names are one variable there.
        var set = Sets.FirstOrDefault(s => 1 < SchemesOf(s).Count &&
            SchemesOf(s).All(x => RawKinds.Contains(KindOf(x))) &&
            TestRunner.SetIds(s).Select(EnvOf).Distinct().Count() == TestRunner.SetIds(s).Count);
        if (null == set)
        {
            SetSkip("no set of this SDK sends several schemes that each place a key");
            return;
        }
        var ids = TestRunner.SetIds(set);
        for (var i = 0; i < ids.Count; i++)
        {
            Environment.SetEnvironmentVariable(EnvOf(ids[i]), "CHAINED0" + i);
        }
        try
        {
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) },
                ["feature"] = SecretsOpts(null),
            }, false);
            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });
            Assert.True(Equals(res["ok"], true), ErrMessage(res));
            foreach (var scheme in SchemesOf(set))
            {
                var id = TestRunner.SlotIds(scheme)[0];
                Assert.True(Formed(scheme, "CHAINED0" + ids.IndexOf(id)) == Carried(w.Api()[0], scheme), NameOf(scheme));
            }
            seen.Records += ids.Count;
            seen.Several++;
        }
        finally
        {
            foreach (var id in ids)
            {
                Environment.SetEnvironmentVariable(EnvOf(id), null);
            }
        }
    }

    private static void FeatureSecretsNameIsRefusedWhereTheChosenSetAsksForSeveralRecords()
    {
        var set = Sets.FirstOrDefault(s => 1 < SchemesOf(s).Count);
        if (null == set)
        {
            SetSkip("every set of this SDK holds one scheme");
            return;
        }
        var err = Assert.Throws<ProjectNameError>(() => SecretsClient(new Wire(), new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) },
            ["feature"] = SecretsOpts(new Dictionary<string, object?> { ["name"] = "zzname" }),
        }, false));
        Assert.True("secrets_name" == err.Code, err.Message);
        Assert.Contains("'" + NameOf(set) + "'", err.Message);
    }

    private static void ABasicSetAsksTheChainForItsUserAndItsPasswordByTheirIds(SetsSeen seen)
    {
        var set = Sets.FirstOrDefault(s => SchemesOf(s) is { Count: 1 } one && "basic" == KindOf(one[0]));
        if (null == set)
        {
            SetSkip("no set of this SDK sends HTTP Basic alone");
            return;
        }
        var scheme = SchemesOf(set)[0];
        var slots = TestRunner.SlotIds(scheme);
        Environment.SetEnvironmentVariable(EnvOf(slots[0]), "CHAINUSER01");
        Environment.SetEnvironmentVariable(EnvOf(slots[1]), "CHAINPASS01");
        try
        {
            var w = new Wire();
            var client = SecretsClient(w, new Dictionary<string, object?>
            {
                ["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) },
                ["feature"] = SecretsOpts(null),
            }, false);
            var res = client.Direct(new Dictionary<string, object?> { ["path"] = "/probe" });
            Assert.True(Equals(res["ok"], true), ErrMessage(res));
            Assert.Equal(Formed(scheme, Convert.ToBase64String(Encoding.UTF8.GetBytes("CHAINUSER01:CHAINPASS01"))),
                Carried(w.Api()[0], scheme));
            seen.Records += 2;
            seen.Basic++;
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvOf(slots[0]), null);
            Environment.SetEnvironmentVariable(EnvOf(slots[1]), null);
        }
    }

    private static void TheSignerAsksTheChainForItsKeyByEachRecordsId(SetsSeen seen)
    {
        var set = Sets.FirstOrDefault(s => SchemesOf(s) is { Count: 1 } one && "hmac" == KindOf(one[0]));
        if (null == set || null == StructUtils.GetProp(SdkConfig.SharedConfig().GetValueOrDefault("feature"), "hmac"))
        {
            SetSkip("no set of this SDK signs alone with the hmac feature generated");
            return;
        }
        var scheme = SchemesOf(set)[0];
        var slots = TestRunner.SlotIds(scheme);
        var header = (StructUtils.GetPath(scheme, StructUtils.Jt("hmac", "header")) as string ?? "authorization")
            .ToLowerInvariant();
        var signed = new List<Dictionary<string, object?>>();
        string? SignedBy(Dictionary<string, object?> opts)
        {
            var sent = new List<Dictionary<string, object?>>();
            Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetch = (_, fetchdef) =>
            {
                lock (sent)
                {
                    sent.Add(new Dictionary<string, object?>(
                        fetchdef.GetValueOrDefault("headers") as Dictionary<string, object?> ?? new()));
                }
                return new Dictionary<string, object?>
                {
                    ["status"] = 200,
                    ["statusText"] = "OK",
                    ["headers"] = new Dictionary<string, object?> { ["content-type"] = "application/json" },
                    ["json"] = (Func<object?>)(() => new Dictionary<string, object?>()),
                };
            };
            var feature = opts.GetValueOrDefault("feature") is Dictionary<string, object?> given
                ? new Dictionary<string, object?>(given) : new Dictionary<string, object?>();
            feature["hmac"] = new Dictionary<string, object?> { ["active"] = true };
            if (null != StructUtils.GetProp(SdkConfig.SharedConfig().GetValueOrDefault("feature"), "test"))
            {
                feature["test"] = new Dictionary<string, object?> { ["active"] = false };
            }
            var client = WithSecrets(extend =>
            {
                var all = new Dictionary<string, object?>(opts)
                {
                    ["test"] = new Dictionary<string, object?> { ["active"] = true },
                    ["base"] = "http://sign.test",
                    ["path"] = new Dictionary<string, object?> { ["prefix"] = "", ["suffix"] = "" },
                    ["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) },
                    ["system"] = new Dictionary<string, object?>
                    {
                        ["fetch"] = fetch, ["now"] = 1664932648L, ["nonce"] = "n0",
                    },
                    ["feature"] = feature,
                };
                if (extend)
                {
                    all["extend"] = new List<object?> { new SecretsFeature() };
                }
                return TestRunner.ExtendedClient(all);
            });
            client.Direct(new Dictionary<string, object?> { ["method"] = "GET", ["path"] = "/thing" });
            signed.AddRange(sent);
            return 0 == sent.Count ? null : sent[0].Where(h => string.Equals(h.Key, header,
                StringComparison.OrdinalIgnoreCase)).Select(h => h.Value as string).FirstOrDefault();
        }

        var givenSig = SignedBy(HoldingIds((slots[0], "SIGNID01"), (slots[1], "SIGNSECRET01")));
        Environment.SetEnvironmentVariable(EnvOf(slots[0]), "SIGNID01");
        Environment.SetEnvironmentVariable(EnvOf(slots[1]), "SIGNSECRET01");
        try
        {
            var chained = SignedBy(new Dictionary<string, object?> { ["feature"] = SecretsOpts(null) });
            // With the exchange on, the set has no scheme to place a refreshed
            // token: it refreshes none, and its request goes out signed as before.
            var exchanging = HoldingIds((slots[0], "SIGNID01"), (slots[1], "SIGNSECRET01"));
            exchanging["refresh"] = "REFRESH01";
            exchanging["feature"] = new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?>
                {
                    ["active"] = true,
                    ["exchange"] = new Dictionary<string, object?> { ["active"] = true },
                },
            };
            var exchanged = SignedBy(exchanging);
            Assert.True(!string.IsNullOrEmpty(givenSig), "the signer signed nothing with its key given");
            Assert.Equal(givenSig, chained);
            Assert.True(givenSig == exchanged, "with the exchange on, the signing set did not sign as without it");
            var beside = signed.SelectMany(headers => headers.Where(h => header != h.Key.ToLowerInvariant() &&
                ("authorization" == h.Key.ToLowerInvariant() || new[] { "SIGNID01", "SIGNSECRET01", "ACCESS" }
                    .Any(part => (Convert.ToString(h.Value, System.Globalization.CultureInfo.InvariantCulture) ?? "").Contains(part))))).Select(h => h.Key).ToList();
            Assert.True(3 == signed.Count, "expected one request of each client, got " + signed.Count);
            Assert.True(0 == beside.Count,
                "a header beside the signature carried a credential: " + string.Join(", ", beside));
            Console.WriteLine("secrets: signed " + signed.Count + " request(s) in " + header + ", " +
                beside.Count + " credential header(s) beside it");
            seen.Records += 2;
            seen.Signing++;
        }
        finally
        {
            Environment.SetEnvironmentVariable(EnvOf(slots[0]), null);
            Environment.SetEnvironmentVariable(EnvOf(slots[1]), null);
        }
    }

    // Where a scheme sends, and under what name, whatever a header's case.
    private static string SentAt(Dictionary<string, object?> scheme) => Where(scheme) + " " +
        ("header" == Where(scheme) ? SentAs(scheme).ToLowerInvariant() : SentAs(scheme));

    // As the auth step has it for the options' own credentials: what the caller
    // sets stands in for the scheme it names, and under the first set's name
    // gives way to another set the chain resolves.
    private static void WhatTheCallerSetsGoesOutBesideASetTheChainResolvesInPartAndNotBesideAnother(SetsSeen seen)
    {
        var first = SchemesOf(Sets.FirstOrDefault()).Where(x => "hmac" != KindOf(x)).ToList();
        var raw = Sets.Where(s => SchemesOf(s).All(x => RawKinds.Contains(KindOf(x))) &&
            TestRunner.SetIds(s).Select(EnvOf).Distinct().Count() == TestRunner.SetIds(s).Count).ToList();
        var several = raw.Where(s => 1 < SchemesOf(s).Count).ToList();
        var others = raw.Where(s => !ReferenceEquals(Sets[0], s) && 0 < first.Count &&
            !SchemesOf(s).Select(SentAt).Intersect(first.Select(SentAt)).Any()).ToList();
        if (0 == several.Count + others.Count)
        {
            SetSkip("no set of this SDK leaves a name for the caller to set");
            return;
        }
        foreach (var set in several)
        {
            var schemes = SchemesOf(set);
            foreach (var scheme in schemes)
            {
                var rest = schemes.Where(x => !ReferenceEquals(scheme, x)).ToList();
                foreach (var way in Ways(scheme, "CALLER01"))
                {
                    var call = CalledWith(set, scheme, way, rest.SelectMany(x => TestRunner.SlotIds(x)));
                    var which = NameOf(set) + ": " + Shown(call);
                    Assert.True("CALLER01" == Carried(call, scheme), which);
                    Assert.True(rest.All(x => Formed(x, "CHAINED01") == Carried(call, x)), which);
                    seen.Beside++;
                }
            }
        }
        foreach (var set in others)
        {
            foreach (var scheme in first)
            {
                foreach (var way in Ways(scheme, "CALLER01"))
                {
                    var call = CalledWith(set, scheme, way, TestRunner.SetIds(set));
                    Assert.True(null == Carried(call, scheme), NameOf(set) + ": beside the set: " + Shown(call));
                    seen.Gave++;
                    call = CalledWith(set, scheme, way, Array.Empty<string>());
                    Assert.True("CALLER01" == Carried(call, scheme), NameOf(set) + ": " + Shown(call));
                    seen.Alone++;
                }
            }
        }
    }

    // The one request of a client of a set, with what the caller set and a chain
    // that holds these options.
    private static WireCall CalledWith(Dictionary<string, object?> set, Dictionary<string, object?> scheme,
        (string Key, object? Value) way, IEnumerable<string> ids)
    {
        var w = new Wire();
        Operate(SecretsClient(w, new Dictionary<string, object?>
        {
            ["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) },
            [way.Key] = way.Value,
            ["feature"] = Holding(ids.ToDictionary(id => Names.EnvKey(id), _ => (object?)"CHAINED01")),
        }, false), scheme, new Dictionary<string, object?>());
        Assert.True(1 == w.Api().Count, NameOf(set) + ": " + w.Report());
        return w.Api()[0];
    }

    // The path of the token endpoint a scheme's exchange declares, as the wire matches it.
    private static string TokenPathOf(Dictionary<string, object?> exchange) =>
        exchange.GetValueOrDefault("url") is string url ? new Uri(url).AbsolutePath.TrimStart('/') : "auth/token";

    private static void AClientSchemeSpendsTheCallersTokenFirstThenRefreshesWithItsDeclaredExchange(SetsSeen seen)
    {
        var set = Sets.FirstOrDefault(s => SchemesOf(s) is { Count: 1 } one && "client" == KindOf(one[0]) &&
            one[0].GetValueOrDefault("exchange") is Dictionary<string, object?>);
        if (null == set)
        {
            SetSkip("no set of this SDK sends a client credentials scheme with a declared exchange");
            return;
        }
        var scheme = SchemesOf(set)[0];
        var exchange = (Dictionary<string, object?>)scheme["exchange"]!;
        var w = new Wire { ApiStatus = new List<int> { 401, 200 }, TokenPath = TokenPathOf(exchange) };
        var opts = HoldingIds((SlotOf(scheme, "token"), "CALLER01"), (SlotOf(scheme, "id"), "CLIENT01"),
            (SlotOf(scheme, "secret"), "SECRET01"));
        opts["base"] = "http://grant.test/api";
        opts["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) };
        opts["feature"] = new Dictionary<string, object?>
        {
            ["secrets"] = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["providers"] = new List<object?>(),
                ["exchange"] = new Dictionary<string, object?> { ["active"] = true },
            },
        };
        var res = SecretsClient(w, opts, false).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

        Assert.True(Equals(res["ok"], true), ErrMessage(res));
        var api = w.Api();
        Assert.True(2 == api.Count, "expected the refused request and its retry: " + w.Report());
        Assert.Equal(Formed(scheme, "CALLER01"), Carried(api[0], scheme));
        Assert.Equal(Formed(scheme, "ACCESS01"), Carried(api[1], scheme));
        var refreshed = w.Token();
        Assert.True(1 == refreshed.Count, "expected one refresh, on the refusal: " + w.Report());
        if (exchange.GetValueOrDefault("url") is string url)
        {
            Assert.Equal(url, refreshed[0].Url);
        }
        Assert.StartsWith("grant_type=client_credentials", refreshed[0].Body);
        Assert.Equal("Basic " + Convert.ToBase64String(Encoding.UTF8.GetBytes("CLIENT01:SECRET01")),
            refreshed[0].Authorization);
        seen.First++;
    }

    private static void ARefreshSchemeAsksTheChainForItsRefreshTokenByThatRecordsId(SetsSeen seen)
    {
        var set = Sets.FirstOrDefault(s => SchemesOf(s) is { Count: 1 } one && "refresh" == KindOf(one[0]) &&
            one[0].GetValueOrDefault("exchange") is Dictionary<string, object?> && null != SlotOf(one[0], "refresh"));
        if (null == set)
        {
            SetSkip("no set of this SDK sends a refresh scheme with a declared exchange");
            return;
        }
        var scheme = SchemesOf(set)[0];
        var exchange = (Dictionary<string, object?>)scheme["exchange"]!;
        var field = exchange.GetValueOrDefault("request") as string ?? "refresh_token";
        var refreshname = EnvOf(SlotOf(scheme, "refresh")!);
        var tokenname = EnvOf(SlotOf(scheme, "token")!);
        string Refreshed(Wire w)
        {
            var opts = HoldingIds((SlotOf(scheme, "token"), "CALLER01"));
            opts["base"] = "http://grant.test/api";
            opts["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) };
            opts["feature"] = SecretsOpts(new Dictionary<string, object?>
            {
                ["exchange"] = new Dictionary<string, object?> { ["active"] = true },
            });
            var res = SecretsClient(w, opts, false).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });
            Assert.True(Equals(res["ok"], true), ErrMessage(res));
            Assert.True(1 == w.Token().Count, "expected one refresh, on the refusal: " + w.Report());
            var body = JsonSerializer.Deserialize<Dictionary<string, JsonElement>>(w.Token()[0].Body);
            return null != body && body.TryGetValue(field, out var value) ? value.GetString() ?? "" : "";
        }

        Environment.SetEnvironmentVariable(refreshname, "CHAINREFRESH01");
        Environment.SetEnvironmentVariable(tokenname, "WRONGREFRESH01");
        try
        {
            var w = new Wire { ApiStatus = new List<int> { 401, 200 }, TokenPath = TokenPathOf(exchange) };
            Assert.Equal("CHAINREFRESH01", Refreshed(w));
            var api = w.Api();
            Assert.True(2 == api.Count, "expected the refused request and its retry: " + w.Report());
            Assert.Equal(Formed(scheme, "CALLER01"), Carried(api[0], scheme));
            Assert.Equal(Formed(scheme, "ACCESS01"), Carried(api[1], scheme));
            seen.Refresh++;

            // Where the chain holds it under the credential's name alone, as 5.1.0
            // asked for it, the exchange still finds it.
            Environment.SetEnvironmentVariable(refreshname, null);
            Environment.SetEnvironmentVariable(tokenname, "OLDREFRESH01");
            Assert.Equal("OLDREFRESH01", Refreshed(new Wire
            {
                ApiStatus = new List<int> { 401, 200 }, TokenPath = TokenPathOf(exchange),
            }));
            seen.Credname++;
        }
        finally
        {
            Environment.SetEnvironmentVariable(refreshname, null);
            Environment.SetEnvironmentVariable(tokenname, null);
        }
    }

    // The values reach the wire through what the chain resolved, which the
    // transport places; prepare shows the options as given.
    private static void EachValueGivenInCodeReachesItsOwnSchemeWhereTwoRecordsMeetAsEnvironmentNames(SetsSeen seen)
    {
        var set = Sets.FirstOrDefault(s => 1 < SchemesOf(s).Count &&
            SchemesOf(s).All(x => RawKinds.Contains(KindOf(x))) &&
            TestRunner.SetIds(s).Select(EnvOf).Distinct().Count() < TestRunner.SetIds(s).Count);
        if (null == set)
        {
            SetSkip("no set of this SDK sends two keys whose records meet as environment names");
            return;
        }
        var ids = TestRunner.SetIds(set);
        var opts = HoldingIds(ids.Select((id, i) => ((string?)id, "GIVEN0" + i)).ToArray());
        opts["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) };
        opts["feature"] = new Dictionary<string, object?>
        {
            ["secrets"] = new Dictionary<string, object?>
            {
                ["active"] = true,
                ["providers"] = new List<object?>(),
            },
        };
        var w = new Wire();
        var res = SecretsClient(w, opts, false).Direct(new Dictionary<string, object?> { ["path"] = "/probe" });

        Assert.True(Equals(res["ok"], true), ErrMessage(res));
        foreach (var scheme in SchemesOf(set))
        {
            Assert.True(Formed(scheme, "GIVEN0" + ids.IndexOf(TestRunner.SlotIds(scheme)[0])) ==
                Carried(w.Api()[0], scheme), NameOf(scheme) + ": " + w.Report());
        }
        seen.Given += ids.Count;
    }

    private static void EachClientSchemeAsksForItsTokenWithTheScopeItsOwnExchangeDeclares(SetsSeen seen)
    {
        var sets = Sets.Where(s => SchemesOf(s) is { Count: 1 } one && "client" == KindOf(one[0]) &&
            StructUtils.GetPath(one[0], StructUtils.Jt("exchange", "scope")) is string scope && "" != scope).ToList();
        if (0 == sets.Count)
        {
            SetSkip("no set of this SDK sends a client scheme whose exchange declares a scope");
            return;
        }
        foreach (var set in sets)
        {
            var scheme = SchemesOf(set)[0];
            var exchange = (Dictionary<string, object?>)scheme["exchange"]!;
            var w = new Wire { TokenPath = TokenPathOf(exchange) };
            var opts = HoldingIds((SlotOf(scheme, "id"), "CLIENT01"), (SlotOf(scheme, "secret"), "SECRET01"));
            opts["base"] = "http://grant.test/api";
            opts["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) };
            opts["feature"] = new Dictionary<string, object?>
            {
                ["secrets"] = new Dictionary<string, object?>
                {
                    ["active"] = true,
                    ["providers"] = new List<object?>(),
                    ["exchange"] = new Dictionary<string, object?> { ["active"] = true },
                },
            };
            var res = SecretsClient(w, opts, false).Direct(new Dictionary<string, object?> { ["path"] = "/thing" });

            Assert.True(Equals(res["ok"], true), NameOf(set) + ": " + ErrMessage(res));
            var refreshed = w.Token();
            Assert.True(1 == refreshed.Count, NameOf(set) + ": expected one refresh: " + w.Report());
            Assert.True(exchange["scope"] as string == FormField(refreshed[0].Body, "scope"),
                NameOf(set) + ": " + refreshed[0].Body);
            seen.Scope++;
        }
    }

    private static void ASetTheChainResolvesInPartIsAskedAgainOnTheNextRequest(SetsSeen seen)
    {
        var sets = Sets.Where(s => 2 == SchemesOf(s).Count &&
            SchemesOf(s).Any(x => Refreshing.Contains(KindOf(x)) &&
                x.GetValueOrDefault("exchange") is Dictionary<string, object?>) &&
            SchemesOf(s).Any(x => RawKinds.Contains(KindOf(x)))).ToList();
        if (0 == sets.Count)
        {
            SetSkip("no set of this SDK sends a key beside a scheme that refreshes its token");
            return;
        }
        foreach (var set in sets)
        {
            var refresher = SchemesOf(set).First(x => Refreshing.Contains(KindOf(x)));
            var key = SchemesOf(set).First(x => RawKinds.Contains(KindOf(x)));
            var keyenv = EnvOf(TestRunner.SlotIds(key)[0]);
            var opts = "client" == KindOf(refresher)
                ? HoldingIds((SlotOf(refresher, "id"), "CLIENT01"), (SlotOf(refresher, "secret"), "SECRET01"))
                : HoldingIds((SlotOf(refresher, "refresh"), "REFRESH01"));
            opts["base"] = "http://grant.test/api";
            opts["auth"] = new Dictionary<string, object?> { ["scheme"] = NameOf(set) };
            opts["feature"] = SecretsOpts(new Dictionary<string, object?>
            {
                ["exchange"] = new Dictionary<string, object?> { ["active"] = true },
            });
            var w = new Wire { TokenPath = TokenPathOf((Dictionary<string, object?>)refresher["exchange"]!) };
            Environment.SetEnvironmentVariable(keyenv, null);
            try
            {
                var client = SecretsClient(w, opts, false);
                var first = client.Direct(new Dictionary<string, object?> { ["path"] = "/one" });
                Environment.SetEnvironmentVariable(keyenv, "LATEKEY01");
                var second = client.Direct(new Dictionary<string, object?> { ["path"] = "/two" });

                Assert.True(Equals(first["ok"], true), NameOf(set) + ": " + ErrMessage(first));
                Assert.True(Equals(second["ok"], true), NameOf(set) + ": " + ErrMessage(second));
                var api = w.Api();
                Assert.True(2 == api.Count, NameOf(set) + ": expected two requests: " + w.Report());
                Assert.True(null == Carried(api[0], key), NameOf(set) + ": " + w.Report());
                Assert.True(Formed(key, "LATEKEY01") == Carried(api[1], key),
                    NameOf(set) + ": the second request: " + w.Report());
                Assert.True(Formed(refresher, "ACCESS01") == Carried(api[1], refresher), NameOf(set) + ": " + w.Report());
                seen.Again++;
            }
            finally
            {
                Environment.SetEnvironmentVariable(keyenv, null);
            }
        }
    }
}
