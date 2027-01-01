// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The csharp port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, C# idiom,
// and structurally go's port (tm/go/feature/secrets_feature.go) rather than
// ts's, for the two reasons spelled out below.
//
// The SDK's `apikey` option keeps exactly its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the apikey is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - one named `options` - so an explicit value always
// wins, by sekreto's own first-hit rule rather than by special-case logic.
// When the option is unset, the remaining providers (env, dotenv, a vault)
// are asked in order, and moving a credential from code to a vault becomes
// a configuration change.
//
// WHY THE CREDENTIAL LIVES IN FEATURE STATE, not in the options.
// PrepareAuth reads the apikey option on every operation, from the table
// MakeOptions builds (SdkOption). Nothing writes that table after
// construction, which is what makes every concurrent read of it safe; a
// feature that wrote the resolved value there would race every operation.
// So the resolved credential is held HERE and injected into each request
// at the transport seam. The credential the wire sees is identical,
// because the wrapper places it exactly where and as PrepareAuth does,
// from the same auth options.
//
// WHY RESOLUTION HAPPENS AT THE TRANSPORT, not in the PreSpec hook.
// `Direct()` and `Graphql()` both funnel through RawRequest, and the
// fragment says it plainly: "like Direct, this bypasses the feature
// pipeline: no feature hook runs on this path". The transport delegate is
// the one seam every wire path crosses, so resolving there is what gives
// the raw paths the same credential - and the same fail-closed refusal -
// as the entity pipeline. The header is rewritten AFTER PrepareAuth built
// it, so the transport is exactly early enough.
//
// ONE VISIBLE CONSEQUENCE, worth knowing before it surprises someone:
// ProjectNameSDK.Prepare() returns the fetchdef WITHOUT crossing the
// transport, so its credential header is the one PrepareAuth built from
// the apikey OPTION - never the chain-resolved credential. Prepare is a
// what-would-I-send inspector; what is actually sent is what Direct,
// Graphql and the entity ops put on the wire, and those all cross the seam.
// (ts can answer differently because its prepare() awaits the feature's own
// resolve; a void C# hook has no equivalent.)
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
// vault never degrades into an unauthenticated request. C# feature hooks
// are void and cannot fail an operation from PreSpec the way ts's awaited
// hook rejection can - so, like go, the transport is wrapped WHENEVER the
// feature is active and the wrapper refuses to send while resolution
// stands failed. An exception out of the transport becomes `response.Err`
// on the entity path (MakeRequest.cs) and `{ ok: false, err }` on the raw
// path (Main.fragment.cs), so both wire paths honour it.
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which refreshes a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when a
// response status in `exchange.statuses` (401) says it is spent the wrapper
// refreshes it and retries the same request once. Concurrent refreshes
// share the one in-flight exchange; test mode refreshes nothing and answers with
// a deterministic fake token.
//
// A NOTE ON THE VENDORED TREES. Upstream sekreto ships its core and its
// plugins as TWO assemblies, and the header of the vendored Sekreto.cs
// still asserts that boundary ("THE CORE REFERENCES NO PLUGIN, IN ANY
// FORM"). Vendoring compiles both into this one SDK assembly, so the
// msbuild reference graph no longer enforces it. Nothing breaks, but the
// model's plugin trim (feature.secrets.plugin.<group>.active) is now the
// only thing keeping a generated SDK lean.

using System.Text.Json;

using Voxgig.Struct;

using Voxgig.Sekreto;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class SecretsFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Context? _rootctx;

    // What PrepareAuth places: the config declares auth only where it places
    // a credential, and the client's set gives each scheme's kind and placement.
    private bool _declared;
    private Dictionary<string, object?>? _target;
    private bool _lone = true;
    private string? _tokenid;

    // Each record the chain is asked for, by its option's id, in the set's
    // order; the records a scheme sends with; and what the chain held for each.
    private readonly List<(string Id, string Name)> _names = new();
    private readonly HashSet<string> _sends = new();
    private readonly Dictionary<string, string?> _held = new();

    private string _secretname = "";
    private string _refreshname = "";
    private (string Id, string Secret) _clientnames = (ClientIdName, ClientSecretName);
    private bool _cache = true;
    private Sekreto? _sek;

    // A chain this feature could not even BUILD (an unknown provider kind,
    // a provider that refused its own configuration). Init cannot throw -
    // it runs inside the SDK constructor - so the failure is held and the
    // transport gate refuses with it, which keeps a misconfigured chain
    // fail-closed rather than silently unauthenticated.
    private Exception? _initerr;

    private SecretsExchange? _exchange;
    // The refresh token held, and the one the chain last gave.
    private string _refresh = "";
    private string _stored = "";
    private string _clientid = "";
    private string _clientsecret = "";
    private long? _renewat;

    private const string GrantClient = "client_credentials";

    // An env store holds these as CLIENT_ID and CLIENT_SECRET.
    private const string ClientIdName = "client.id";
    private const string ClientSecretName = "client.secret";

    // The state lock, held for short reads and writes of this state and never
    // across the chain or an exchange. Sekreto is not internally thread-safe
    // (Resolve() appends to plain List<T> caches with no lock of its own), and
    // only the owner of an in-flight resolution runs ResolveOnce, so at most
    // one thread is ever inside the chain.
    private readonly object _mu = new();
    private SecretsCall? _resolving;
    private SecretsRefresh? _refreshing;

    // The refreshes ended, and the last of them.
    private int _refreshed;
    private SecretsRefresh? _last;

    // The RESOLVED credential - what the transport injects.
    private string _cred = "";

    public SecretsFeature()
    {
        Version = "0.1.0";
        Name = "secrets";
        Active = true;
    }

    // Init is sync by feature contract: build the chain, never look
    // anything up here.
    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _rootctx = ctx;
        Active = FoptBool(options, "active", false);

        // A refreshed token goes to the scheme that refreshes its token, else to the set's
        // first that sends a credential, with auth on or off.
        var schemes = SdkOption.SetSchemes(SdkOption.DeclaredSet(ctx));
        _target = schemes.FirstOrDefault(s => Name.Equals(StructUtils.GetProp(s, "feature")))
            ?? schemes.FirstOrDefault(s => !"hmac".Equals(StructUtils.GetProp(s, "kind")));
        _lone = 1 == schemes.Count;
        _declared = SdkOption.ConfigOption(ctx, SdkOption.OPTION["auth"]) is Dictionary<string, object?>;
        _tokenid = SdkOption.SlotId(_target);

        if (!Active)
        {
            return;
        }

        // WRAP FIRST, BUILD SECOND. Everything below can fail, and a
        // failure has to be reported by the gate - which does not exist
        // until the wrap is installed. Installing it afterwards (as the go
        // port does) means a chain that failed to BUILD leaves no gate at
        // all, and every request goes out unauthenticated: fail-open in the
        // one place this feature exists to close.
        var inner = ctx.Utility!.Fetcher;
        ctx.Utility.Fetcher = (ctx2, url, fetchdef) => Transport(ctx2, url, fetchdef, inner);
        if (null != _client)
        {
            _client._secrets = id => Credential(id);
        }

        // The provider chain is asked for each credential by its option's id, or
        // for the one of a set of one scheme by the name the caller gives.
        var named = FoptStr(options, "name", "");
        string NameOf(Dictionary<string, object?> scheme, string id) =>
            _lone && "" != named && id == SdkOption.SlotId(scheme) ? named : id;
        _secretname = null == _target || null == _tokenid ? named : NameOf(_target, _tokenid);
        // A refresh token is asked for by its record's id, else the credential's name.
        var refreshid = Name.Equals(StructUtils.GetProp(_target, "feature"))
            ? StructUtils.GetPath(_target, StructUtils.Jt("slot", "refresh")) as string : null;
        _refreshname = null == refreshid ? _secretname : _lone && "" != named ? named : refreshid;
        _cache = FoptBool(options, "cache", true);

        // Exchange config, normalised once. Null when off, so every later
        // decision is a null check. A set with no scheme to place a refreshed
        // token refreshes none.
        var xopts = FoptMap(options, "exchange");
        if (null != _target && FoptBool(xopts, "active", false))
        {
            var statuses = new List<int>();
            foreach (var s in FoptList(xopts, "statuses") ?? new List<object?>())
            {
                statuses.Add(Helpers.ToInt(s));
            }
            if (0 == statuses.Count)
            {
                statuses.Add(401);
            }
            _exchange = new SecretsExchange
            {
                Client = GrantClient == FoptStr(xopts, "grant", "refresh_token"),
                Path = FoptStr(xopts, "path", "auth/token"),
                Url = FoptStr(xopts, "url", ""),
                Method = FoptStr(xopts, "method", "POST"),
                Request = FoptStr(xopts, "request", "refresh_token"),
                Response = FoptStr(xopts, "response", "access_token"),
                Scope = FoptStr(xopts, "scope", ""),
                Statuses = statuses,
                Retries = FoptInt(xopts, "retries", 1),
                SameOrigin = "same-origin" == FoptStr(xopts, "redirect", "refuse"),
            };
        }

        // The explicit credentials, where set, are the first store in the chain.
        //
        // A scheme that refreshes its token is asked for that token alone, and with
        // the exchange on, the chain holds what refreshes it instead: a REFRESH
        // token, or the client's own id and secret. The credential option then
        // means the opposite thing - an access token the caller already holds -
        // and is left alone to serve as the starting access token (see Hold).
        var seated = new Dictionary<string, string>();
        bool Give(string name, object? value)
        {
            if (value is not string seat || "" == seat)
            {
                return true;
            }
            Register(seat);
            if ("" == name)
            {
                return true;
            }
            try
            {
                seated[Names.CheckName(name)] = seat;
                return true;
            }
            catch (Exception ex)
            {
                // An invalid secret name. TryGet would refuse it too, so
                // holding the error here only makes the refusal EARLY and
                // specific instead of arriving on the first request.
                _initerr = ex;
                return false;
            }
        }
        object? Value(string? id) => null == id ? null : SdkOption.Option(ctx, SdkOption.OPTION[id]);

        foreach (var scheme in schemes)
        {
            if (null != _exchange && ReferenceEquals(scheme, _target))
            {
                continue;
            }
            var ids = Name.Equals(StructUtils.GetProp(scheme, "feature"))
                ? new List<string?> { SdkOption.SlotId(scheme) }
                : (StructUtils.GetProp(scheme, "slot") as Dictionary<string, object?>)?.Values
                    .Select(id => id as string).ToList() ?? new List<string?>();
            foreach (var id in ids)
            {
                if (null == id || _names.Any(n => id == n.Id))
                {
                    continue;
                }
                _names.Add((id, NameOf(scheme, id)));
                if (!Give(NameOf(scheme, id), Value(id)))
                {
                    return;
                }
                if (id == SdkOption.SlotId(scheme))
                {
                    _sends.Add(id);
                }
            }
        }

        // The exchange reads the records of the scheme it refreshes for, where the
        // set has one, else the feature's own options.
        var slot = Name.Equals(StructUtils.GetProp(_target, "feature"))
            ? StructUtils.GetProp(_target, "slot") as Dictionary<string, object?> : null;
        string? SlotOf(string key) => slot?.GetValueOrDefault(key) as string;
        if (null != _exchange && _exchange.Client)
        {
            _clientnames = (SlotOf("id") ?? ClientIdName, SlotOf("secret") ?? ClientSecretName);
            if (!Give(_clientnames.Id, null != SlotOf("id") ? Value(SlotOf("id")) : FoptStr(xopts, "clientid", "")) ||
                !Give(_clientnames.Secret,
                    null != SlotOf("secret") ? Value(SlotOf("secret")) : FoptStr(xopts, "clientsecret", "")))
            {
                return;
            }
            if (null != SlotOf("scope"))
            {
                _exchange.Scope = Value(SlotOf("scope")) as string ?? "";
            }
        }
        else if (null != _exchange)
        {
            if (!Give(_refreshname, null != SlotOf("refresh") ? Value(SlotOf("refresh")) : FoptStr(xopts, "refresh", "")))
            {
                return;
            }
        }

        var specs = new List<object>();

        if (0 < seated.Count)
        {
            specs.Add(new SecretsGiven(seated));
        }

        foreach (var p in FoptList(options, "providers") ?? new List<object?>())
        {
            if (p is IProvider live)
            {
                // A provider already built joins the chain as it is -
                // Sekreto's constructor takes a live IProvider directly.
                specs.Add(live);
                continue;
            }
            // ANYTHING ELSE GOES THROUGH AS IT IS, converted but not
            // filtered. A malformed entry is a configuration mistake, and
            // sekreto already refuses one by name ("sekreto: unknown
            // provider kind: ..."), which lands in `_initerr` and closes
            // the gate. Dropping it here instead would leave a client whose
            // chain is quietly one provider shorter than its options say -
            // the silent half of a fail-open.
            specs.Add(SpecValue(p)!);
        }

        // The plugin DEFINITIONS the model selected for this feature,
        // emitted by Config_csharp from the catalogue's active `plugin.def`
        // entries. Upstream sekreto's contract since the registry was
        // retired: a kind not passed in Plugins is unknown to this Sekreto,
        // so the model's choice of plugin groups IS the SDK's provider
        // vocabulary.
        var plugs = new List<Voxgig.Plugin.Definition>();
        foreach (var d in SdkConfig.FeaturePlugins(Name))
        {
            if (d is Voxgig.Plugin.Definition def)
            {
                plugs.Add(def);
            }
        }

        try
        {
            _sek = new Sekreto(new SekretoOptions
            {
                Providers = specs,
                Plugins = plugs,
                Cache = _cache,
                // A vault provider's own requests meet the GET-only guard too.
                Refuse = (method, url) => SdkUtility.GetOnlyRefusal(url, method),
            });
        }
        catch (Exception ex)
        {
            _initerr = ex;
        }
    }

    // The LIVE Sekreto instance, for callers who want arbitrary secrets or
    // redaction. There is no client-side accessor (ts has `sdk.secrets()`;
    // this target's client class emits none), so a caller reaches it the
    // way the tests do - through the feature list:
    //
    //   var sf = client.Features.OfType<SecretsFeature>().FirstOrDefault();
    //   sf?.GetSekreto()?.Get("db.password");
    //   sf?.GetSekreto()?.Redact(logline);
    //
    // Never a clone: sekreto holds provider state (caches, vault leases)
    // that has to stay live to be worth anything.
    //
    // NAMED `GetSekreto`, not `Sekreto`, for the reason the client class
    // documents at its head: a member whose simple name is also a TYPE name
    // shadows that type in expression position, and `Sekreto` is the return
    // type here. Same rule as GetUtility()/GetRootCtx().
    //
    // NOT THREAD-SAFE for the caller. Sekreto mutates its own caches on
    // every lookup with no lock; this feature serialises its own calls
    // (see `_mu`), but a caller holding the instance is on their own.
    public Sekreto? GetSekreto()
    {
        return _sek;
    }

    // Every value this feature resolves or refreshes is a secret the SDK handles,
    // and none arrives under an option key the intake registration saw.
    private void Register(string? value)
    {
        var ctx = _client?.GetRootCtx();
        if (null != value && null != ctx && null != ctx.Utility?.CleanAdd)
        {
            ctx.Utility.CleanAdd(ctx, value);
        }
    }

    // What the chain resolved for a record, or the token the exchange holds
    // (empty when none) - the state the transport injects. Tests and callers
    // read it here rather than from the options map, which this feature never
    // mutates.
    public string Credential(string? id = null)
    {
        lock (_mu)
        {
            return null == id || id == _tokenid ? _cred : _held.GetValueOrDefault(id) ?? "";
        }
    }

    // NO PreSpec OVERRIDE, deliberately, though the model declares the hook.
    //
    // The hook is where ts and js resolve, because there the awaited value
    // reaches the feature before their synchronous prepareAuth reads it.
    // csharp's PrepareAuth reads only the options (see the header), so a
    // PreSpec resolution would refresh nothing the transport does not already
    // do - and it would COST. A C# hook is `void` and cannot fail an
    // operation, so its failure would have to be swallowed; the transport
    // then resolves again, and since a FAILED resolution is deliberately
    // never cached, one flaky provider gets asked TWICE per operation and
    // an outage that should refuse the request instead recovers inside it.
    // (Found by the transient-failure test below, which went green on a
    // request that should never have gone out.) It would also make `cache:
    // false` mean two chain reads per request rather than one. The
    // transport is the only seam this feature needs, and it is the only one
    // that covers Direct and Graphql.

    // ---------------------------------------------------------------
    // Resolution.

    // One resolution, shared by every concurrent caller. A settled HIT is
    // kept only when caching is on (`cache: false` means every resolve
    // asks the chain again); a FAILURE is always cleared, so a transient
    // vault outage never poisons the client permanently - the next
    // operation asks the chain again.
    //
    // A MISS is cleared too, however caching is set. That rule is
    // sekreto's, not this feature's: `A miss is never cached: the next read
    // asks again`, in sekreto's own source. Keeping a settled miss here
    // would override that from the layer above, and a secret provisioned
    // after startup - a mounted file, a policy granted a minute late -
    // would never be picked up for the life of the client. `cache` is about
    // caching a HIT; it was never a promise to keep saying no.
    private void Resolve()
    {
        if (null != _initerr)
        {
            throw _initerr;
        }

        SecretsCall call;
        var owner = false;

        lock (_mu)
        {
            if (null != _resolving)
            {
                call = _resolving;
            }
            else
            {
                call = new SecretsCall();
                _resolving = call;
                owner = true;
            }
        }

        if (!owner)
        {
            call.Done.Wait();
            if (null != call.Err)
            {
                throw call.Err;
            }
            return;
        }

        Exception? err = null;
        var hit = false;
        try
        {
            hit = ResolveOnce();
        }
        catch (Exception ex)
        {
            err = ex;
        }

        lock (_mu)
        {
            call.Err = err;
            if (null != err || !_cache || !hit)
            {
                _resolving = null;
            }
        }
        call.Done.Set();

        if (null != err)
        {
            throw err;
        }
    }

    // Resolve once, reporting whether a credential came out of it. That
    // bool is the whole of what Resolve() needs to tell a cacheable HIT
    // from a miss it must not keep.
    private bool ResolveOnce()
    {
        if (null == _sek || !AuthOn())
        {
            return false;
        }

        // A miss after a hit, with caching off, withdraws the credential. A
        // credential each scheme sends decides the hit. TryGet returns null on a
        // MISS and THROWS on a provider error - sekreto's invariant, and the
        // whole of this feature's fail-closed behaviour rides on the difference.
        var hit = true;
        var held = new List<(string Id, string? Value)>();
        foreach (var (id, name) in _names)
        {
            var found = _sek.TryGet(name);
            Register(found);
            held.Add((id, found));
            if (_sends.Contains(id) && null == found)
            {
                hit = false;
            }
        }
        lock (_mu)
        {
            foreach (var (id, value) in held)
            {
                _held[id] = value;
            }
        }

        if (null != _exchange && _exchange.Client)
        {
            var id = Secret(_clientnames.Id);
            var secret = Secret(_clientnames.Secret);
            lock (_mu)
            {
                _clientid = id;
                _clientsecret = secret;
            }
            return Hold() && hit;
        }

        if (null == _exchange)
        {
            lock (_mu)
            {
                // An UNCACHED miss after an earlier hit is a revocation:
                // the chain now says no provider has the secret, so the
                // resolved value must not keep going out on the wire. (An
                // explicit credential OPTION is never lost here - it seats
                // FIRST in the chain as the `options` provider, so the chain
                // HITS while one is set.)
                _cred = null == _tokenid ? "" : _held.GetValueOrDefault(_tokenid) ?? "";
            }
            return hit;
        }

        // Exchanging: what the chain resolved is the REFRESH token, kept for
        // every later refresh, asked for by its record's id and then by the
        // credential's name. A miss is not fatal here - the credential the
        // caller set may already be a usable access token, and the API is what
        // gets to say whether it does. A chain that answers as before leaves
        // the token an exchange gave in place of it.
        var refresh = _sek.TryGet(_refreshname);
        if (null == refresh && "" != _secretname && _secretname != _refreshname)
        {
            refresh = _sek.TryGet(_secretname);
        }
        Register(refresh);
        lock (_mu)
        {
            if (_stored != (refresh ?? ""))
            {
                _refresh = _stored = refresh ?? "";
            }
        }

        return Hold() && hit;
    }

    private string Secret(string name)
    {
        var found = _sek!.TryGet(name);
        Register(found);
        return found ?? "";
    }

    private bool Hold()
    {
        // A starting access token supplied as the OPTION: read from the
        // option table (nothing writes it).
        var given = (null == _tokenid ? null : SdkOption.Option(_rootctx, SdkOption.OPTION[_tokenid])) as string ?? "";
        int seen;
        lock (_mu)
        {
            if ("" == _cred)
            {
                _cred = given;
            }
            if ("" != _cred)
            {
                // Spend it: if it is stale the API answers with an expiry
                // status and the transport wrapper refreshes it, which is the
                // same path expiry takes anyway.
                return true;
            }
            seen = _refreshed;
        }

        RefreshNow(seen);

        return true;
    }

    // ---------------------------------------------------------------
    // The transport seam.

    private object? Transport(Context ctx, string url,
        Dictionary<string, object?> fetchdef, FetcherFunc inner)
    {
        // A bare request carries nothing of the client's: no credential is
        // resolved, placed or refreshed for it.
        if (null != SdkUtility.BareOf(ctx, url, fetchdef))
        {
            return inner(ctx, url, fetchdef);
        }

        // A call that passes the client's one credential itself needs nothing
        // resolved or refreshed for it.
        var own = SdkUtility.TransferOf(ctx, fetchdef)?.GetValueOrDefault("names") as List<string> ??
            SdkUtility.OwnNames(ctx);
        var owned = Owns(own, _target);
        if (_lone && owned && null == _initerr)
        {
            SdkUtility.RegisterQuery(_rootctx!, url);
            return inner(ctx, url, fetchdef);
        }

        // Fail-closed, at the ONE seam every wire path crosses. Entity ops,
        // Direct, Graphql and the exchange retries all come through this
        // wrapper. Resolve() is shared and cached: concurrent callers join
        // the in-flight attempt, a cached success is free, and with `cache:
        // false` the chain is asked once per REQUEST, which is that
        // option's meaning. A provider ERROR refuses the request with the
        // PROVIDER'S OWN error - never an unauthenticated send.
        Resolve();
        Renew();

        // Inject the resolved credential into THIS request, where
        // PrepareAuth placed the options apikey; the chain-resolved value
        // lives in feature state instead, so the wrapper writes it here -
        // same construction, same suppression rules - and the shared options
        // map stays untouched. The token placed is the one a refusal is about.
        var token = Credential();
        url = Place(own, url, fetchdef, token);
        SdkUtility.RegisterQuery(_rootctx!, url);

        // A refusal of the call's own credential is not one of an expired token.
        if (null == _exchange || owned)
        {
            return inner(ctx, url, fetchdef);
        }

        return WithRefresh(ctx, url, fetchdef, inner, token);
    }

    // Replaces a token past the life its refresh stated. A failed refresh
    // leaves the token held for the API to judge, as a failed refresh on a
    // refusal does.
    private void Renew()
    {
        int seen;
        lock (_mu)
        {
            if (null == _renewat || DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() < _renewat)
            {
                return;
            }
            seen = _refreshed;
        }

        try
        {
            RefreshNow(seen);
        }
        catch (Exception)
        {
        }
    }

    // Refresh the token and try the request again when the API says the current
    // one is spent.
    //
    // The retry rewrites the credential where the synchronous PrepareAuth
    // placed it before this request left, holding the token that just
    // failed: a header or the cookie IN PLACE on the fetchdef, or the query
    // of the URL sent again. Rebuilt the way PrepareAuth builds it, from the
    // same options auth name and prefix, so the two cannot drift. `used` is the
    // token the request carries: it tells a stale refusal from a fresh one.
    private object? WithRefresh(Context ctx, string url,
        Dictionary<string, object?> fetchdef, FetcherFunc inner, string used)
    {
        // A refusal of an unauthenticated request is not an expired token,
        // and retrying would transmit the credential that auth off withholds.
        if (!AuthOn())
        {
            return inner(ctx, url, fetchdef);
        }

        var max = _exchange!.Retries;
        var attempt = 0;

        while (true)
        {
            var res = inner(ctx, url, fetchdef);

            if (attempt >= max || !Spent(res))
            {
                return res;
            }

            // Another request may have refreshed a token while this one was in
            // flight. Concurrent expiries share the in-flight refresh, but
            // STAGGERED ones do not - so use what is current before
            // refreshing: a second exchange for a token that is already fresh
            // is wasted, and on a provider that invalidates the previous
            // credential on issuance it breaks the first request's own
            // retry.
            string token;
            int seen;
            lock (_mu)
            {
                token = _cred;
                seen = _refreshed;
            }

            if ("" == token || token == used)
            {
                try
                {
                    token = RefreshNow(seen);
                }
                catch (Exception)
                {
                    // The refresh failed: answer with the API's own
                    // refusal rather than this one. The caller asked for
                    // data, and the refusal is the more useful of the two -
                    // the exchange error is a symptom.
                    return res;
                }
            }

            SdkUtility.Release(res);
            // The token is renewed for the calls after this one even where its stream is spent.
            var (body, gone) = SdkUtility.ResendBody(fetchdef);
            if (gone)
            {
                throw SdkUtility.BodySpent(ctx, res, null, "repeated with the new token");
            }
            if (body != null)
            {
                fetchdef = new Dictionary<string, object?>(fetchdef) { ["body"] = body };
            }
            url = Reauth(url, fetchdef, _target, token);
            used = token;

            attempt++;
        }
    }

    private bool Spent(object? res)
    {
        var (status, has) = FresStatus(res);
        if (!has)
        {
            return false;
        }
        foreach (var s in _exchange!.Statuses)
        {
            if (s == status)
            {
                return true;
            }
        }
        return false;
    }

    // PrepareAuth's decision: auth the config declares, not switched off by the caller.
    private bool AuthOn()
    {
        return _declared && SdkOption.Option(_rootctx, SdkOption.OPTION["auth.active"]) is not false;
    }

    // Puts what the chain resolved, and the exchange refreshed, where PrepareAuth
    // placed each scheme's credential, over what the caller set under a scheme's
    // name and beside what the call passes: the token (`cred`) for the scheme it
    // goes to, each other scheme's record. The hmac feature reads a signing
    // scheme's records itself, beneath this wrapper.
    private string Place(List<string> own, string url, Dictionary<string, object?>? fetchdef, string cred)
    {
        var signing = SdkOption.FeatureOption(_rootctx, "hmac", "active") is true;
        var tokens = new List<(Dictionary<string, object?> Scheme, string Token)>();
        var lacking = new List<Dictionary<string, object?>>();
        foreach (var scheme in SdkOption.SetSchemes(SdkOption.DeclaredSet(_rootctx)))
        {
            var signs = "hmac".Equals(StructUtils.GetProp(scheme, "kind"));
            if ((signs && signing) || Owns(own, scheme))
            {
                continue;
            }
            var token = Equals(StructUtils.GetProp(scheme, "name"), StructUtils.GetProp(_target, "name"))
                ? cred : signs ? "" : Held(SdkOption.SlotId(scheme));
            if ("" == token)
            {
                lacking.Add(scheme);
            }
            else
            {
                tokens.Add((scheme, token));
            }
        }

        if (0 == tokens.Count || !AuthOn())
        {
            return url;
        }
        var headers = fetchdef?.GetValueOrDefault("headers") as Dictionary<string, object?>;
        foreach (var name in SdkUtility.DropCaller(_rootctx, headers ?? new Dictionary<string, object?>(), own, lacking))
        {
            url = Requery(url, name, null);
        }
        foreach (var (scheme, token) in tokens)
        {
            url = Reauth(url, fetchdef, scheme, token);
        }
        return url;
    }

    // Whether a call passes a scheme's credential itself.
    private bool Owns(List<string> own, Dictionary<string, object?>? scheme) =>
        null != scheme && SdkUtility.SchemeNames(_rootctx, new[] { scheme }, _lone).Any(own.Contains);

    // A scheme's credential where PrepareAuth places it: a header, the query of
    // the URL sent, or the cookie. A set of one scheme takes the client's
    // auth.name and auth.prefix options; several, the scheme's own.
    private string Reauth(string url, Dictionary<string, object?>? fetchdef, Dictionary<string, object?>? scheme,
        string token)
    {
        var auth = StructUtils.GetProp(scheme, "auth");
        var name = _lone ? SdkOption.Option(_rootctx, SdkOption.OPTION["auth.name"]) as string : null;
        if (string.IsNullOrEmpty(name))
        {
            name = StructUtils.GetProp(auth, "name") as string;
        }
        if (string.IsNullOrEmpty(name))
        {
            name = "Authorization";
        }
        var prefix = (_lone ? SdkOption.Option(_rootctx, SdkOption.OPTION["auth.prefix"])
            : StructUtils.GetProp(auth, "prefix")) as string ?? "";
        var value = "basic".Equals(StructUtils.GetProp(scheme, "kind")) ? Pair(scheme, token) : token;

        var where = StructUtils.GetProp(auth, "in") as string;
        if ("query" == where)
        {
            return Requery(url, name, value);
        }
        if (fetchdef?.GetValueOrDefault("headers") is not Dictionary<string, object?> headers)
        {
            return url;
        }
        if ("cookie" == where)
        {
            SdkUtility.SetCookies(headers, SdkUtility.SentCookies(headers, new List<string> { name })
                .Append(name + "=" + value).ToList());
        }
        else
        {
            // The header PrepareAuth wrote, lower-cased.
            SdkUtility.DropHeaders(headers, new[] { name });
            headers[name.ToLowerInvariant()] = "" == prefix ? value : prefix + " " + value;
        }
        return url;
    }

    private string Held(string? id)
    {
        lock (_mu)
        {
            return null == id ? "" : _held.GetValueOrDefault(id) ?? "";
        }
    }

    // The URL with the credential's pair in its query, as MakeUrl writes one,
    // holding the token in place of the one the API refused; without a
    // token, the URL with no such pair.
    private static string Requery(string url, string name, string? token)
    {
        var key = StructUtils.EscUrl(name);
        var (bare, query, fragment) = SdkUtility.PartUrl(url);
        var pairs = query.Length < 2 ? new List<string>() : query.Substring(1).Split('&').ToList();
        var first = pairs.FindIndex(pair => key == pair.Split('=')[0]);
        var kept = pairs.FindAll(pair => key != pair.Split('=')[0]);
        if (null != token)
        {
            kept.Insert(first < 0 ? kept.Count : first, key + "=" + StructUtils.EscUrl(token));
        }
        return bare + (0 == kept.Count ? "" : "?" + string.Join("&", kept)) + fragment;
    }

    // Under Basic the token is the user half: PrepareAuth's pair.
    private string Pair(Dictionary<string, object?>? scheme, string token)
    {
        var pass = SdkOption.HeldOption(_rootctx, SdkOption.SlotId(scheme, "pass")) as string ?? "";
        var pair = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(token + ":" + pass));
        Register(pair);
        return pair;
    }

    // ---------------------------------------------------------------
    // The access-token exchange.

    // Refresh an access token by the exchange's grant, and publish it. A request
    // that needs one while a refresh runs takes that refresh, and so does one
    // that found it needed one (`seen` refreshes had ended) before it ended.
    private string RefreshNow(int seen)
    {
        // TEST MODE REFRESHES NOTHING. The test feature replaces the transport
        // so no request leaves the process; an exchange here would be the
        // one HTTP call it could not stop, and it would need a live token
        // endpoint for a suite whose whole point is not needing one. A
        // deterministic, obviously-fake token instead - the same answer
        // MakeOptions gives a required server variable, for the same
        // reason.
        if ("live" != _client!.Mode)
        {
            var faketoken = "test-" + _exchange!.Response;
            lock (_mu)
            {
                _cred = faketoken;
            }
            return faketoken;
        }

        SecretsRefresh refreshing;
        var owner = false;

        lock (_mu)
        {
            if (null != _refreshing)
            {
                refreshing = _refreshing;
            }
            else if (seen < _refreshed)
            {
                refreshing = _last!;
            }
            else
            {
                refreshing = _refreshing = new SecretsRefresh();
                owner = true;
            }
        }

        if (owner)
        {
            try
            {
                RefreshOnce(refreshing);
            }
            catch (Exception ex)
            {
                refreshing.Err = ex;
            }

            lock (_mu)
            {
                if (null == refreshing.Err)
                {
                    _cred = refreshing.Token;
                    _renewat = refreshing.Renewat;
                    if ("" != refreshing.Next && refreshing.Refresh == _refresh)
                    {
                        _refresh = refreshing.Next;
                    }
                }
                _refreshing = null;
                _last = refreshing;
                _refreshed++;
            }
            refreshing.Done.Set();
        }

        refreshing.Done.Wait();
        if (null != refreshing.Err)
        {
            throw refreshing.Err;
        }
        return refreshing.Token;
    }

    // One exchange, what it sent and what it was given written to `refreshing`.
    private void RefreshOnce(SecretsRefresh refreshing)
    {
        var x = _exchange!;

        string refresh;
        string clientid;
        string clientsecret;
        lock (_mu)
        {
            refresh = refreshing.Refresh = _refresh;
            clientid = _clientid;
            clientsecret = _clientsecret;
        }

        // Each named by the option the caller sets it with.
        var slot = Name.Equals(StructUtils.GetProp(_target, "feature"))
            ? StructUtils.GetProp(_target, "slot") as Dictionary<string, object?> : null;
        string PathOf(string key, string fallback) =>
            slot?.GetValueOrDefault(key) is string id && null != SdkOption.OPTION[id]
                ? SdkOption.OPTION[id]!.Path : SdkOption.FeaturePath("secrets", fallback);
        if (x.Client)
        {
            foreach (var (held, name, at) in new[]
            {
                (clientid, _clientnames.Id, PathOf("id", "exchange.clientid")),
                (clientsecret, _clientnames.Secret, PathOf("secret", "exchange.clientsecret")),
            })
            {
                if ("" == held)
                {
                    throw new SekretoError(
                        "secrets: no client credentials: the provider chain has no '" + name +
                        "', and " + at + " is unset");
                }
            }
        }
        else if ("" == refresh)
        {
            throw new SekretoError(
                "secrets: no refresh token: the provider chain has no '" + _refreshname +
                ("" != _secretname && _secretname != _refreshname ? "' or '" + _secretname : "") +
                "', and " + PathOf("refresh", "exchange.refresh") + " is unset");
        }

        // Without exchange.url the token endpoint is RELATIVE to the base, which
        // already carries whatever account or tenant segment the server URL declares.
        var basev = (SdkOption.Option(_rootctx, SdkOption.OPTION["base"]) as string ?? "").TrimEnd('/');
        var url = "" != x.Url ? x.Url : basev + "/" + x.Path.TrimStart('/');

        // The body is SERIALISED, never concatenated: a refresh token (or a
        // configured request-field name) carrying a quote, backslash or
        // newline must arrive as that literal value, not as malformed JSON.
        var body = x.Client
            ? GrantBody(x)
            : JsonSerializer.Serialize(new Dictionary<string, string> { [x.Request] = refresh });

        var fetchdef = new Dictionary<string, object?>
        {
            ["method"] = x.Method,
            ["headers"] = x.Client
                ? new Dictionary<string, object?>
                {
                    ["content-type"] = "application/x-www-form-urlencoded",
                    ["authorization"] = "Basic " + ClientPair(clientid, clientsecret),
                }
                : new Dictionary<string, object?>
                {
                    ["content-type"] = "application/json",
                },
            ["body"] = body,
            // Never followed by the client: a redirect would carry the refresh token on.
            ["redirect"] = "manual",
            // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
            ["timeout"] = 30000,
        };

        // The SDK's own transport, beneath every feature's wrapper: it holds
        // the test feature's block and the GET-only guard, and the wrapped
        // one would recurse on the first expiry.
        var rootctx = _rootctx!;
        object? Fetch(string at) => SdkUtility.FetcherUtil(rootctx, at, fetchdef);

        var res = Fetch(url);

        // By option alone, and only while the exchange stays on its own origin.
        var here = url;
        for (var hops = 0; x.SameOrigin && hops < RedirectMax; hops++)
        {
            var next = Moved(url, here, res);
            if (null == next)
            {
                break;
            }
            here = next;
            SdkUtility.Release(res);
            res = Fetch(here);
        }

        var status = Helpers.ToInt(StructUtils.GetProp(res, "status"));

        if (200 > status || 300 <= status)
        {
            SdkUtility.Release(res);
            throw new SekretoError(
                "secrets: token exchange failed: " + status + " from " + url);
        }

        object? payload;
        var jf = StructUtils.GetProp(res, "json") as Func<object?>;
        if (null != jf)
        {
            payload = jf();
        }
        else
        {
            payload = StructUtils.GetProp(res, "body");
        }

        var token = BodyField(payload, x.Response) as string ?? "";

        if (null == jf)
        {
            SdkUtility.Release(res);
        }

        if ("" == token)
        {
            throw new SekretoError(
                "secrets: token exchange returned no '" + x.Response +
                "' field from " + url);
        }

        Register(token);
        refreshing.Token = token;
        refreshing.Renewat = Expiry(BodyField(payload, "expires_in"));

        // The endpoint may refuse the token sent from now on, or revoke both.
        refreshing.Next = x.Client ? "" : Reissued(x, payload);
        if ("" != refreshing.Next)
        {
            Register(refreshing.Next);
        }
    }

    // The refresh token an answer gives in place of the one sent, by the name
    // that one had, else `refresh_token`; "" for none. An exchange can also send
    // a key or a password, which it is asked with again whatever the answer holds.
    private static string Reissued(SecretsExchange x, object? payload)
    {
        if (!x.Request.Contains("refresh", StringComparison.OrdinalIgnoreCase))
        {
            return "";
        }
        foreach (var name in new[] { x.Request, "refresh_token" })
        {
            if (name != x.Response && BodyField(payload, name) is string next && "" != next)
            {
                return next;
            }
        }
        return "";
    }

    // Read BOTH closed generics. The SDK's own fetchers hand back the loose
    // model, but a caller-supplied system.fetch is free to build its body
    // with Dictionary<string, object> - and StructUtils.GetProp matches only
    // Dictionary<string, object?>, so it would answer "no token" for a
    // perfectly good response.
    private static object? BodyField(object? payload, string name)
    {
        object? raw = null;
        if (payload is Dictionary<string, object?> loosebody)
        {
            loosebody.TryGetValue(name, out raw);
        }
        else if (payload is Dictionary<string, object> tightbody)
        {
            tightbody.TryGetValue(name, out raw);
        }
        return raw;
    }

    // RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
    private string ClientPair(string clientid, string clientsecret)
    {
        var pair = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(
            FormPart(clientid) + ":" + FormPart(clientsecret)));
        Register(pair);
        return pair;
    }

    private static string GrantBody(SecretsExchange x)
    {
        return "grant_type=" + GrantClient + ("" == x.Scope ? "" : "&scope=" + FormPart(x.Scope));
    }

    // The form codec ships only with a model whose points send a form body,
    // and the grant is chosen at run time, so its serialisation is repeated
    // here.
    private static string FormPart(string value)
    {
        var sb = new System.Text.StringBuilder();
        foreach (var b in System.Text.Encoding.UTF8.GetBytes(value))
        {
            if (('0' <= b && b <= '9') || ('A' <= b && b <= 'Z') || ('a' <= b && b <= 'z') ||
                '*' == b || '-' == b || '.' == b || '_' == b)
            {
                sb.Append((char)b);
            }
            else if (' ' == b)
            {
                sb.Append('+');
            }
            else
            {
                sb.Append('%').Append(b.ToString("X2"));
            }
        }
        return sb.ToString();
    }

    // Renewed a minute early, as sekreto renews its own tokens, and never
    // within a second of the refresh. A response without expires_in sets
    // no expiry.
    private static long? Expiry(object? expires)
    {
        double seconds = expires switch
        {
            int n => n,
            long n => n,
            double n => n,
            float n => n,
            decimal n => (double)n,
            string text => double.TryParse(text.Trim(), System.Globalization.NumberStyles.Float,
                System.Globalization.CultureInfo.InvariantCulture, out var parsed) ? parsed : 0,
            _ => 0,
        };
        return 0 < seconds
            ? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + (long)(Math.Max(seconds - 60, 1) * 1000)
            : null;
    }

    private const int RedirectMax = 5;

    // Where a redirect that keeps method and body points, when that is on the
    // exchange's own origin. Any other would drop the body or leave the origin.
    private static string? Moved(string url, string at, object? res)
    {
        var status = Helpers.ToInt(StructUtils.GetProp(res, "status"));
        if ((307 != status && 308 != status) ||
            StructUtils.GetProp(StructUtils.GetProp(res, "headers"), "location") is not string location ||
            "" == location ||
            !Uri.TryCreate(at, UriKind.Absolute, out var here) ||
            !Uri.TryCreate(here, location, out var next) ||
            !Uri.TryCreate(url, UriKind.Absolute, out var own))
        {
            return null;
        }
        var same = own.Scheme == next.Scheme && own.Port == next.Port &&
            string.Equals(own.Host, next.Host, StringComparison.OrdinalIgnoreCase);
        return same ? next.AbsoluteUri : null;
    }

    // ---------------------------------------------------------------
    // The type-model seam.

    // A provider spec arrives in the SDK's loose object model
    // (Dictionary<string, object?>), and sekreto reads its specs as
    // Dictionary<string, object> - `spec.GetValueOrDefault("values") as
    // Dictionary<string, object>` in Providers.Builtins, and the same cast
    // for every plugin's own nested config. A map of the wrong closed
    // generic type casts to NULL rather than failing loudly, so a chain
    // built from unconverted options would silently lose every nested
    // block: a `memory` store with no values, a `hashicorp` store with no
    // auth. Converted here, recursively, and a null VALUE inside a spec
    // survives (the annotation is compile-time; the Dictionary holds it).
    private static object? SpecValue(object? val)
    {
        if (val is Dictionary<string, object?> loose)
        {
            var map = new Dictionary<string, object>();
            foreach (var kv in loose)
            {
                // The `!` is the whole point of the comment above: the
                // VALUE may be null and must stay null. Nullable
                // annotations are compile-time only, and a
                // Dictionary<string, object> holds a null value at runtime
                // exactly as the loose map did - so a spec key given as
                // null reaches the provider as null rather than as a
                // missing key, which is a different thing.
                map[kv.Key] = SpecValue(kv.Value)!;
            }
            return map;
        }

        if (val is List<object?> list)
        {
            var items = new List<object>();
            foreach (var item in list)
            {
                items.Add(SpecValue(item)!);
            }
            return items;
        }

        // Scalars (and anything already closed over the non-nullable
        // generic) pass through untouched.
        return val;
    }
}

// Normalised exchange configuration; null on the feature when the exchange
// is off, so every later decision is a null check.
internal sealed class SecretsExchange
{
    public bool Client;
    public string Path = "auth/token";
    public string Url = "";
    public string Method = "POST";
    public string Request = "refresh_token";
    public string Response = "access_token";
    public string Scope = "";
    public List<int> Statuses = new() { 401 };
    public int Retries = 1;
    public bool SameOrigin;
}

// One shared in-flight resolution: late arrivals wait on Done and read Err.
internal sealed class SecretsCall
{
    public readonly ManualResetEventSlim Done = new(false);
    public Exception? Err;
}

// One token refresh, shared: the token it was given and when to renew it, the
// refresh token it sent, and the one given in its place.
internal sealed class SecretsRefresh
{
    public readonly ManualResetEventSlim Done = new(false);
    public string Token = "";
    public long? Renewat;
    public string Refresh = "";
    public string Next = "";
    public Exception? Err;
}

// The credentials given in code, each under its record's own name: a store
// keyed as the environment would meet two records whose names differ in `.` and `_`.
internal sealed class SecretsGiven : IProvider
{
    private readonly Dictionary<string, string> _given;

    public SecretsGiven(Dictionary<string, string> given)
    {
        _given = given;
    }

    public string Lookup(string name) => _given.GetValueOrDefault(name)!;

    public string Describe() => "options";
}
