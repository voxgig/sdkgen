// ProjectName SDK utility: makeOptions - merge, validate and derive the
// client options.

using System.Collections;
using System.Collections.Concurrent;
using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // The secrets feature supplies the credential at the transport, after the
    // construction check and the auth step.
    internal static bool SecretsActive(Dictionary<string, object?> options) =>
        StructUtils.GetPath(options, StructUtils.Jt("feature", "secrets", "active")) is bool active && active;

    // {name} placeholders in a templated server URL (OpenAPI server
    // variables). Compiled once: MakeOptions runs per client construction.
    private static readonly Regex ServerVarRe =
        new(@"\{([A-Za-z0-9_]+)\}", RegexOptions.Compiled);


    /// <summary>
    /// Replaces one utility member from <c>options.utility</c>, matching the
    /// ts reference: a key naming a real member REPLACES it, and any other
    /// key is attached as a custom extra. Returns false when the key names no
    /// member or the value is not that member's delegate type, so the caller
    /// keeps it in Custom.
    /// </summary>
    /// <remarks>
    /// REFLECTION, NOT A KEYED SWITCH. The go and java ports list every member
    /// by hand and carry a "keep this in step with registerAll" warning,
    /// because a utility added to one list and not the other is overridable
    /// there and not here. C# can read the field set off the type itself, so
    /// the list cannot drift, and FieldType.IsInstanceOfType is a real check
    /// rather than an unchecked cast - a wrongly-shaped value falls through to
    /// Custom instead of throwing later in the pipeline.
    ///
    /// Only a PUBLIC name may replace a member. Option keys are camelCase, as
    /// ts spells them, and fields here are PascalCase; public names carry no
    /// underscore, so an underscore means the caller named something of their
    /// own rather than a member.
    /// </remarks>
    // An exception the caller's own fetcher threw, which the SDK error keeps
    // as its inner exception: the caller wrote that code, so it is not cleaned.
    internal sealed class CallerFetchException : Exception
    {
        internal CallerFetchException(Exception inner) : base(inner.Message, inner) { }
    }

    private static void OwnFetcher(Utility utility, string name)
    {
        if ("Fetcher" != name)
        {
            return;
        }
        var fn = utility.Fetcher;
        utility.Fetcher = (ctx, fullurl, fetchdef) =>
        {
            try
            {
                return fn(ctx, fullurl, fetchdef);
            }
            catch (Exception ex) when (ex is not ProjectNameError)
            {
                throw new CallerFetchException(ex);
            }
        };
    }

    // The caller's exception, wherever the chain holds it, kept only when its
    // printed form holds nothing clean would mask: an inner exception reaches every log.
    internal static Exception? CallerCause(Context ctx, Exception? err)
    {
        for (var at = err; null != at; at = at.InnerException)
        {
            if (at is CallerFetchException && at.InnerException is Exception inner)
            {
                var text = inner.ToString();
                return text == CleanUtil(ctx, text) as string ? inner : null;
            }
        }
        return null;
    }

    internal static bool OverrideUtil(Utility utility, string key, object? val)
    {
        if (string.IsNullOrEmpty(key) || key.Contains('_'))
        {
            return false;
        }

        var name = char.ToUpperInvariant(key[0]) + key.Substring(1);
        if ("Custom" == name)
        {
            return false;
        }

        var field = typeof(Utility).GetField(name);
        if (null == field || null == val)
        {
            return false;
        }

        if (field.FieldType.IsInstanceOfType(val))
        {
            field.SetValue(utility, val);
            OwnFetcher(utility, name);
            return true;
        }

        // SAME SHAPE, DIFFERENT NAMED TYPE. Every member is a NAMED delegate
        // (FetcherFunc) or a constructed Func/Action, and C# delegate types are
        // nominal: a naturally-typed lambda gets Func`4, and
        // `Func<Context, string, Dictionary<string, object?>, object?>` written
        // out longhand is a third type again. None is an instance of
        // FetcherFunc despite an identical signature, so IsInstanceOfType alone
        // honoured only a caller who knew to declare the named type - which is
        // to say, almost nobody.
        //
        // CreateDelegate rebinds the same target and method onto the field's
        // type, and with throwOnBindFailure: false it returns null rather than
        // throwing when the signature genuinely does not match - so a wrongly
        // shaped delegate still falls through to `custom`.
        if (val is Delegate d && typeof(Delegate).IsAssignableFrom(field.FieldType))
        {
            var converted = Delegate.CreateDelegate(field.FieldType, d.Target, d.Method, false);
            if (null != converted)
            {
                field.SetValue(utility, converted);
                OwnFetcher(utility, name);
                return true;
            }
        }

        return false;
    }

    internal static Dictionary<string, object?> MakeOptionsUtil(Context ctx)
    {
        var options = ctx.Options ?? new Dictionary<string, object?>();

        // Merge utility overrides from options onto the utility object.
        // Read from original options before clone for safety.
        //
        // A key naming a real utility member REPLACES it; anything else is
        // attached as a custom extra. Shelving everything in Custom - a map
        // nothing reads - made `utility: { fetcher = ... }`, the documented
        // transport seam, a silent no-op here while ts honoured it.
        if (Helpers.ToMapAny(options.TryGetValue("utility", out var cu) ? cu : null)
            is Dictionary<string, object?> customUtils)
        {
            var utility = ctx.Utility;
            if (utility != null)
            {
                foreach (var kv in customUtils)
                {
                    if (!OverrideUtil(utility, kv.Key, kv.Value))
                    {
                        utility.Custom[kv.Key] = kv.Value;
                    }
                }
            }
        }

        // `auth: null` is the documented way to disable auth outright, and
        // PrepareAuth honours it before it ever reads the apikey. It cannot
        // survive validate: depending on the struct port a stored null is
        // either REPLACED by the optspec default - transmitting the credential
        // the caller withheld - or REJECTED outright. Withhold the key for
        // validate, then put the null back. Same fix as ts/js/go makeOptions.
        //
        // Suppliedness cannot be recovered after validate, hence here, and it
        // must tell an ABSENT auth from a present null: TryGetValue rather
        // than an indexer null check, which cannot distinguish them.
        var authSuppressed = options.TryGetValue("auth", out var authval) && null == authval;

        var opts = StructUtils.Clone(options) as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();

        if (authSuppressed)
        {
            opts.Remove("auth");
        }

        var config = ctx.Config ?? new Dictionary<string, object?>();
        var cfgopts = config.TryGetValue("options", out var co) &&
            co is Dictionary<string, object?> cm
            ? cm : new Dictionary<string, object?>();

        // The secret registry exists BEFORE validation, fed from the raw
        // input, so the constructor's own rejection of a mistyped credential
        // is clean too.
        var cleanlayers = new List<object?>
        {
            new Dictionary<string, object?>(),
            StructUtils.Clone(StructUtils.GetProp(SdkSchema.Optspec, "clean")),
            StructUtils.Clone(StructUtils.GetProp(cfgopts, "clean")) ?? new Dictionary<string, object?>(),
        };
        if (opts.TryGetValue("clean", out var cleanraw) && cleanraw != null)
        {
            cleanlayers.Add(cleanraw);
        }
        var cleancfg = MakeCleanConfig(StructUtils.Merge(cleanlayers));
        var cleanctx = new Context(new Dictionary<string, object?> { ["cleancfg"] = cleancfg }, null);
        CleanAddOptions(cleanctx, opts, "clean");
        foreach (var raw in CleanSplitValues(
                StructUtils.GetPath(cfgopts, StructUtils.Jt("clean", "values")))
            .Concat(CleanSplitValues(StructUtils.GetPath(opts, StructUtils.Jt("clean", "values")))))
        {
            CleanAddUtil(cleanctx, raw);
        }

        var sdkname = StructUtils.GetPath(config, StructUtils.Jt("main", "name"))
            is string sdkn && sdkn != "" ? sdkn : "SDK";

        // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
        var scheme = AuthScheme(ctx, cleanctx, config, options, sdkname);
        if (Helpers.ToMapAny(StructUtils.GetProp(scheme, "auth")) is { } schemeAuth)
        {
            cfgopts = new Dictionary<string, object?>(cfgopts) { ["auth"] = schemeAuth };
        }

        // Feature add-order. options.feature may be given as an ordered LIST of
        // { name, active, ...opts } entries (the list position IS the order in
        // which features are added), or as a { name: {opts} } map. Normalize a
        // list to a map (so merge/validate/init are unchanged) and remember the
        // explicit order; a map defaults to test-first so the `test` mock
        // transport is installed as the base of the transport wrapper chain.
        var featureorder = new List<object?>();
        if (opts.TryGetValue("feature", out var frawInit) &&
            frawInit is List<object?> flist)
        {
            var fmap = new Dictionary<string, object?>();
            foreach (var entry in flist)
            {
                if (entry is Dictionary<string, object?> em &&
                    StructUtils.GetProp(em, "name") is string fname && fname != "")
                {
                    var fopts = new Dictionary<string, object?>(em);
                    fopts.Remove("name");
                    fmap[fname] = fopts;
                    featureorder.Add(fname);
                }
            }
            opts["feature"] = fmap;
        }

        var fdefaults = FeatureDefaults(StructUtils.GetProp(config, "feature"),
            StructUtils.GetProp(opts, "feature"));
        if (fdefaults != null)
        {
            opts["feature"] = fdefaults;
        }

        // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
        //
        // Built from the model: `main.kit.optspec` for the standard options,
        // plus one entry per feature this target carries, from that feature's
        // own `config.options` / `config.optspec`. Editing this file to add an
        // option would put it back where it was - one of twenty
        // hand-maintained copies of a schema nothing cross-checked - so add it
        // to the model instead and every ported target validates it.
        //
        // Shared, not copied: MakeOptions validates AGAINST the spec and
        // writes into the options, never into the spec.
        var optspec = SdkSchema.Optspec;

        // Preserve system.fetch across merge/validate (delegates survive
        // Clone, but validation may reshape the system block).
        var sysFetch = StructUtils.GetPath(opts, StructUtils.Jt("system", "fetch"));

        var merged = StructUtils.Merge(new List<object?>
        {
            new Dictionary<string, object?>(),
            // CLONE the config side. `config` is a process-wide singleton
            // (SdkConfig.SharedConfig), and Merge uses its nested maps as
            // merge TARGETS - without this, one client's options (headers,
            // server, ...) are written into the shared config and inherited by
            // every client constructed afterwards.
            StructUtils.Clone(cfgopts),
            opts,
        });
        object? validated;
        try
        {
            validated = StructUtils.Validate(merged, GivenOptspec(optspec, merged));
        }
        catch (Exception verr)
        {
            // The struct port's message quotes the offending value, which is
            // the credential when that is what was mistyped. Exception's
            // message is read-only, so a changed message travels as the SDK's
            // own error; an unchanged one is the original, rethrown.
            var cleaned = CleanUtil(cleanctx, verr.Message) as string ?? verr.Message;
            if (cleaned == verr.Message)
            {
                throw;
            }
            throw new ProjectNameError("options_invalid", cleaned, null);
        }
        opts = validated as Dictionary<string, object?> ?? new Dictionary<string, object?>();

        // Restore the suppression the optspec default would otherwise erase.
        if (authSuppressed)
        {
            opts["auth"] = null;
        }

        var testmode =
            StructUtils.GetPath(opts, StructUtils.Jt("test", "active")) is bool tmo && tmo ||
            StructUtils.GetPath(opts, StructUtils.Jt("feature", "test", "active"))
                is bool tmf && tmf;

        // A server named by the caller gives the base URL, unless the caller
        // gave one, and its own variables' defaults.
        var server = opts.TryGetValue("server", out var sv) &&
            sv is Dictionary<string, object?> svm
            ? svm : new Dictionary<string, object?>();
        if (options.TryGetValue("server", out var wanted) && wanted is string wantedName)
        {
            Dictionary<string, object?>? named = null;
            var declared = new List<string>();
            if (config.TryGetValue("servers", out var serversRaw) && serversRaw is IList serverList)
            {
                foreach (var entry in serverList)
                {
                    var entryMap = Helpers.ToMapAny(entry);
                    if (entryMap != null && entryMap.TryGetValue("name", out var en) &&
                        en is string entryName)
                    {
                        declared.Add(entryName);
                        if (named == null && entryName == wantedName)
                        {
                            named = entryMap;
                        }
                    }
                }
            }
            if (named == null)
            {
                throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("server_unknown",
                    sdkname + ": no server is named '" + wantedName + "': the API declares " +
                    (declared.Count == 0 ? "none" : string.Join(", ", declared)), ctx))!;
            }
            if (!(options.TryGetValue("base", out var givenBase) && givenBase is string gb && gb != ""))
            {
                opts["base"] = named.TryGetValue("url", out var url) ? url : null;
            }
            server = named.TryGetValue("variables", out var nv) && nv is Dictionary<string, object?> nvm
                ? nvm : new Dictionary<string, object?>();
        }

        // Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
        // Every placeholder must resolve to a non-empty value: from the server
        // variables. A placeholder that resolves to "" is a construction ERROR
        // in live mode - the URL cannot work - but in test mode substitutes the
        // deterministic value "test-<name>" so offline tests need no
        // configuration. The SDK constructor has no error return, so a missing
        // required variable THROWS: this is construction-time misconfiguration.
        if (opts.TryGetValue("base", out var baseRaw) && baseRaw is string baseUrl &&
            baseUrl.Contains('{'))
        {
            opts["base"] = ServerVarRe.Replace(baseUrl, m =>
            {
                var name = m.Groups[1].Value;
                var val = server.TryGetValue(name, out var v) && v is string s ? s : "";
                if (val == "")
                {
                    if (testmode)
                    {
                        return "test-" + name;
                    }
                    throw new ProjectNameError("server_var_required",
                        sdkname + ": the server variable '" + name + "' is required: " +
                        "the API base URL is '" + baseUrl + "' - pass " +
                        "new Dictionary<string, object?> { [\"server\"] = new " +
                        "Dictionary<string, object?> { [\"" + name + "\"] = \"...\" } } " +
                        "in the SDK options",
                        ctx);
                }
                return val;
            });
        }

        // An active feature is one this SDK generates, or one an extend
        // instance carries (station's adopt path): the constructor can add no
        // other.
        {
            var generated = (Helpers.ToMapAny(StructUtils.GetProp(config, "feature"))?.Keys
                ?? Enumerable.Empty<string>()).OrderBy(k => k, StringComparer.Ordinal).ToList();
            var known = new HashSet<string>(generated);
            if (StructUtils.GetProp(opts, "extend") is IList extendList)
            {
                foreach (var ef in extendList)
                {
                    if (ef is global::ProjectNameSdk.Feature.BaseFeature bf)
                    {
                        known.Add(bf.GetName());
                    }
                }
            }
            var featureOptions = Helpers.ToMapAny(StructUtils.GetProp(opts, "feature"))
                ?? new Dictionary<string, object?>();
            foreach (var fname in featureOptions.Keys.OrderBy(k => k, StringComparer.Ordinal))
            {
                if (!known.Contains(fname) && Helpers.ToMapAny(featureOptions[fname]) is { } fo &&
                    fo.TryGetValue("active", out var fa) && fa is bool fab && fab)
                {
                    throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("feature_unknown",
                        sdkname + ": no feature is named '" + fname + "': the SDK generates " +
                        (generated.Count == 0 ? "none" : string.Join(", ", generated)), ctx))!;
                }
            }
        }

        // Refused without the credential the scheme needs, unless auth is
        // off, the client is in test mode, or the secrets feature supplies it
        // later.
        var missing = new List<string>();
        if ((StructUtils.GetProp(scheme, "credential") ??
            (config.TryGetValue("credential", out var credRaw) ? credRaw : null)) is IList credList)
        {
            foreach (var cred in credList)
            {
                if (cred is string credName &&
                    !(opts.TryGetValue(credName, out var credVal) && credVal is string cv && cv != ""))
                {
                    missing.Add(credName);
                }
            }
        }
        if (missing.Count > 0 && !authSuppressed && !testmode && !SecretsActive(opts))
        {
            throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("auth_required",
                sdkname + ": the API requires a credential: set the " + string.Join(" and ", missing) +
                " option" + (missing.Count > 1 ? "s" : "") + ", or, for a client that calls only " +
                "endpoints needing no credential, pass [\"auth\"] = null", ctx))!;
        }

        if (scheme != null && !authSuppressed)
        {
            var schemeName = StructUtils.GetProp(scheme, "name") as string;
            if (Helpers.ToMapAny(StructUtils.GetProp(opts, "auth")) is { } optauth)
            {
                optauth["scheme"] = schemeName;
            }
            if ("hmac".Equals(StructUtils.GetProp(scheme, "kind")) && !testmode &&
                !(StructUtils.GetPath(opts, StructUtils.Jt("feature", "hmac", "active")) is bool ha && ha))
            {
                var carried = Helpers.ToMapAny(StructUtils.GetProp(config, "feature"))?.ContainsKey("hmac") ?? false;
                throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("hmac_inactive",
                    sdkname + ": the auth scheme '" + schemeName + "' signs every request, and the " +
                    "hmac feature that signs " + (carried ? "is not active: set feature.hmac.active, or"
                    : "is not in this SDK:") + " choose another scheme with auth.scheme", ctx))!;
            }
        }

        // Restore system.fetch.
        if (sysFetch != null)
        {
            if (opts.TryGetValue("system", out var sys) &&
                sys is Dictionary<string, object?> sm)
            {
                sm["fetch"] = sysFetch;
            }
            else
            {
                opts["system"] = new Dictionary<string, object?>
                {
                    ["fetch"] = sysFetch,
                };
            }
        }

        // Resolve the feature add-order: an explicit list order (above) wins, and
        // the names it leaves out follow it test-first, then sorted, so the
        // outcome is deterministic and `test` is the base transport of a map.
        {
            var fmap = Helpers.ToMapAny(StructUtils.GetProp(opts, "feature"))
                ?? new Dictionary<string, object?>();
            var names = fmap.Keys.Where(k => !featureorder.Contains(k))
                .OrderBy(k => k, StringComparer.Ordinal).ToList();
            var rest = new List<object?>();
            if (names.Contains("test"))
            {
                rest.Add("test");
                foreach (var n in names)
                {
                    if (n != "test")
                    {
                        rest.Add(n);
                    }
                }
            }
            else
            {
                foreach (var n in names)
                {
                    rest.Add(n);
                }
            }

            // Station special case, mirroring test's: its transport wrap must
            // sit immediately outside the base transport (inside every other
            // transport wrap), so map-form activation hoists it to just after
            // test - or first, when no test entry exists. Without this the
            // sorted default would init station last and wrap OUTSIDE the
            // recording features, turning its wire-truth events into fiction.
            var si = rest.IndexOf("station");
            if (si >= 0)
            {
                rest.RemoveAt(si);
                rest.Insert(rest.IndexOf("test") + 1, "station");
            }
            featureorder.AddRange(rest);
        }

        opts["__derived__"] = new Dictionary<string, object?>
        {
            ["featureorder"] = featureorder,
            ["testmode"] = testmode,
            ["scheme"] = null == scheme || authSuppressed ? null : StructUtils.Clone(scheme),
        };

        // Beside the options, not in them: OptionsMap hands them to callers.
        ctx.CleanCfg = cleancfg;

        // Again over the merged result: the config's own defaults can carry one.
        CleanAddOptions(cleanctx, opts, "clean", "__derived__");

        return opts;
    }

    // The caller's scheme, else the named server's, else the default server's
    // where the caller gave no base, else the primary.
    private static Dictionary<string, object?>? AuthScheme(Context ctx, Context cleanctx,
        Dictionary<string, object?> config, Dictionary<string, object?> given, string sdkname)
    {
        var schemes = (StructUtils.GetProp(config, "schemes") as IList)?.Cast<object?>()
            .Select(Helpers.ToMapAny).OfType<Dictionary<string, object?>>().ToList()
            ?? new List<Dictionary<string, object?>>();
        if ((given.TryGetValue("auth", out var ga) && null == ga) || 0 == schemes.Count)
        {
            return null;
        }

        var servers = (StructUtils.GetProp(config, "servers") as IList)?.Cast<object?>()
            .Select(Helpers.ToMapAny).OfType<Dictionary<string, object?>>().ToList()
            ?? new List<Dictionary<string, object?>>();
        var givenServer = StructUtils.GetProp(given, "server");
        Dictionary<string, object?>? server =
            givenServer is string gs ? servers.FirstOrDefault(s => gs.Equals(StructUtils.GetProp(s, "name"))) :
            !(StructUtils.GetProp(given, "base") is string gb && "" != gb) ? servers.FirstOrDefault() : null;
        var asked = StructUtils.GetProp(StructUtils.GetProp(given, "auth"), "scheme");
        var name = asked is string a && "" != a ? a : StructUtils.GetProp(server, "scheme") as string;
        if (string.IsNullOrEmpty(name))
        {
            return schemes[0];
        }

        // A declared name, else a kind exactly one scheme has.
        var kinded = schemes.Where(s => name.Equals(StructUtils.GetProp(s, "kind"))).ToList();
        var found = schemes.FirstOrDefault(s => name.Equals(StructUtils.GetProp(s, "name"))) ??
            (1 == kinded.Count ? kinded[0] : null);
        var names = schemes.Select(s => StructUtils.GetProp(s, "name") as string)
            .Where(n => !string.IsNullOrEmpty(n)).ToList();
        if (null == found && 1 < kinded.Count)
        {
            throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("scheme_ambiguous",
                sdkname + ": the API declares " + kinded.Count + " '" + name + "' schemes: name one of " +
                string.Join(", ", kinded.Select(s => StructUtils.GetProp(s, "name"))), ctx))!;
        }
        if (null == found)
        {
            throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("scheme_unknown",
                sdkname + ": no auth scheme is named '" + name + "': the API declares " +
                (0 == names.Count ? "none" : string.Join(", ", names)), ctx))!;
        }

        // PrepareAuth places a credential where the primary scheme does, and nowhere else.
        static string Where(object? auth) =>
            StructUtils.GetProp(auth, "in") is string w && "" != w ? w : "header";
        var primary = Where(StructUtils.GetPath(config, StructUtils.Jt("options", "auth")));
        if (!"hmac".Equals(StructUtils.GetProp(found, "kind")) &&
            Where(StructUtils.GetProp(found, "auth")) != primary)
        {
            throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("scheme_placement",
                sdkname + ": the auth scheme '" + name + "' sends its credential in the " +
                Where(StructUtils.GetProp(found, "auth")) + ", and this client places one in the " +
                primary, ctx))!;
        }

        return found;
    }

    // The spec less the optional entries the options leave out, one per set:
    // validating their alternatives is the bulk of a client's construction.
    private static readonly ConcurrentDictionary<string, Dictionary<string, object?>> GivenOptspecs = new();

    private static Dictionary<string, object?> GivenOptspec(Dictionary<string, object?> optspec, object? opts)
    {
        var top = UnusedOptional(optspec, opts);
        var named = UnusedOptional(StructUtils.GetProp(optspec, "feature"), StructUtils.GetProp(opts, "feature"));
        if (top.Count == 0 && named.Count == 0)
        {
            return optspec;
        }
        var key = string.Join("\0", top) + "\u0001" + string.Join("\0", named);
        return GivenOptspecs.GetOrAdd(key, _ =>
        {
            var spec = (Dictionary<string, object?>)StructUtils.Clone(optspec)!;
            foreach (var name in top)
            {
                spec.Remove(name);
            }
            if (spec.TryGetValue("feature", out var fspec) && fspec is Dictionary<string, object?> feature)
            {
                foreach (var name in named)
                {
                    feature.Remove(name);
                }
            }
            return spec;
        });
    }

    // An absent value gives no keys. A map spec left with no named key validates
    // as open, unless its `$CHILD` names every given key anyway.
    private static List<string> UnusedOptional(object? spec, object? given)
    {
        given ??= new Dictionary<string, object?>();
        if (spec is not Dictionary<string, object?> smap || given is not Dictionary<string, object?> gmap)
        {
            return new List<string>();
        }
        var drop = new List<string>();
        var named = false;
        foreach (var key in StructUtils.KeysOf(smap))
        {
            if (key.Contains('$'))
            {
                continue;
            }
            if (!gmap.ContainsKey(key) && OptionalEntry(smap[key]))
            {
                drop.Add(key);
            }
            else
            {
                named = true;
            }
        }
        return named || StructUtils.HasKey(smap, "`$CHILD`") ? drop : new List<string>();
    }

    // [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
    private static bool OptionalEntry(object? spec)
    {
        var count = StructUtils.GetElem(spec, 1) as Dictionary<string, object?>;
        var least = StructUtils.GetProp(count, "min");
        return StructUtils.IsList(spec) && "`$NOF`".Equals(StructUtils.GetElem(spec, 0))
            && "`$NIL`".Equals(StructUtils.GetElem(spec, -1)) && count is { Count: 1 }
            && least is 1 or 1L or 1.0 or 1.0f;
    }

    // A feature's name is not a field name: a feature called `secrets` does
    // not make every one of its options a secret. Entity blocks (entity
    // settings, seeded records) hold no credential, and nor do rbac's rules,
    // keyed by entity and operation names.
    // The model's options for a feature sit beneath the caller's, key by key: a
    // key the caller sets replaces the default whole, so a list is never merged.
    private static Dictionary<string, object?>? FeatureDefaults(object? cfgfeature, object? feature)
    {
        if (feature != null && feature is not Dictionary<string, object?>)
        {
            return null;
        }
        var output = feature is Dictionary<string, object?> fm
            ? new Dictionary<string, object?>(fm) : new Dictionary<string, object?>();
        foreach (var kv in Helpers.ToMapAny(cfgfeature) ?? new Dictionary<string, object?>())
        {
            var dflt = Helpers.ToMapAny(StructUtils.GetProp(Helpers.ToMapAny(kv.Value), "options"));
            output.TryGetValue(kv.Key, out var given);
            if (dflt == null || (given == null && !true.Equals(StructUtils.GetProp(dflt, "active"))) ||
                (given != null && given is not Dictionary<string, object?>))
            {
                continue;
            }
            var merged = new Dictionary<string, object?>(
                Helpers.ToMapAny(StructUtils.Clone(dflt)) ?? new Dictionary<string, object?>());
            if (given is Dictionary<string, object?> gm)
            {
                foreach (var g in gm)
                {
                    merged[g.Key] = g.Value;
                }
            }
            output[kv.Key] = merged;
        }
        return output;
    }

    private static void CleanAddOptions(Context cleanctx, Dictionary<string, object?> opts,
        params string[] omit)
    {
        var top = CleanOmit(opts, omit.Append("feature").Append("entity").ToArray());
        if (top.ContainsKey("test"))
        {
            top["test"] = CleanPlain(top["test"], null);
        }
        CleanAddSensitive(cleanctx, top);
        var feature = opts.GetValueOrDefault("feature");
        if (feature is IDictionary fmap)
        {
            foreach (DictionaryEntry kv in fmap)
            {
                CleanAddSensitive(cleanctx, CleanPlain(kv.Value, Convert.ToString(kv.Key)));
            }
        }
        else if (feature is IList flist)
        {
            foreach (var entry in flist)
            {
                var name = entry is IDictionary e && e.Contains("name") ? e["name"] as string : null;
                CleanAddSensitive(cleanctx, CleanPlain(entry, name));
            }
        }
        else
        {
            CleanAddSensitive(cleanctx, feature);
        }
    }

    private static object? CleanPlain(object? block, string? name)
    {
        if (block is not IDictionary dict)
        {
            return block;
        }
        var out_ = new Dictionary<string, object?>();
        foreach (DictionaryEntry kv in dict)
        {
            var key = Convert.ToString(kv.Key) ?? "";
            if (key != "entity" && !("rbac" == name && key == "rules"))
            {
                out_[key] = kv.Value;
            }
        }
        return out_;
    }

    private static Dictionary<string, object?> CleanOmit(Dictionary<string, object?> opts,
        params string[] keys)
    {
        var out_ = new Dictionary<string, object?>(opts);
        foreach (var key in keys)
        {
            out_.Remove(key);
        }
        return out_;
    }
}
