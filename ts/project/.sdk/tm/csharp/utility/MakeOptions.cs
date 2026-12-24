// ProjectName SDK utility: makeOptions - merge, validate and derive the
// client options.

using System.Collections;
using System.Collections.Concurrent;
using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // The secrets and station features supply the credential at the transport,
    // after the construction check and the auth step.
    internal static bool SecretsActive(Dictionary<string, object?> options) =>
        SdkOption.SecretsActive(new Context(new Dictionary<string, object?> { ["options"] = options }, null));

    // The auth options a scheme sets, by the key after `auth.` in each option's id.
    private static readonly string[] SchemeAuthKeys = { "prefix", "name" };

    // A credential is one by its record, wherever the model moves it.
    private static readonly List<OptionEntry> SecretOptions =
        SdkOption.ENTRIES.Where(entry => entry.Active && entry.Secret).ToList();

    // The options whose type the spec cannot default: lists and integers.
    private static readonly List<OptionEntry> TypedOptions =
        SdkOption.ENTRIES.Where(entry => entry.Active && null != entry.Default).ToList();

    private static readonly Dictionary<string, object?> CleanDefaultValues = CleanDefaults();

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

        var opts = StructUtils.Clone(options) as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();

        var config = ctx.Config ?? new Dictionary<string, object?>();
        var cfgopts = config.TryGetValue("options", out var co) &&
            co is Dictionary<string, object?> cm
            ? cm : new Dictionary<string, object?>();

        var sdkname = StructUtils.GetPath(config, StructUtils.Jt("main", "name"))
            is string sdkn && sdkn != "" ? sdkn : "SDK";

        // The registry exists BEFORE validation, so rejecting a mistyped credential
        // is clean too. A setting of another type than its default's is refused
        // below, and masks nothing meanwhile.
        var cleanopts = new Dictionary<string, object?>(CleanDefaultValues);
        foreach (var layer in new[] { cfgopts, opts })
        {
            foreach (var kv in CleanDefaultValues)
            {
                var val = OptionRead(layer, "clean." + kv.Key);
                if (null != val && SdkOption.KindOf(val) == SdkOption.KindOf(kv.Value))
                {
                    cleanopts[kv.Key] = val;
                }
            }
        }
        var cleancfg = MakeCleanConfig(cleanopts);
        var cleanctx = new Context(new Dictionary<string, object?> { ["cleancfg"] = cleancfg }, null);
        CleanAddOptions(cleanctx, opts);
        foreach (var raw in CleanValues(OptionRead(cfgopts, "clean.values"))
            .Concat(CleanValues(OptionRead(opts, "clean.values"))))
        {
            CleanAddUtil(cleanctx, raw);
        }

        // Feature add-order. options.feature may be given as an ordered LIST of
        // { name, active, ...opts } entries (the list position IS the order in
        // which features are added), or as a { name: {opts} } map. Normalize a
        // list to a map (so merge/validate/init are unchanged) and remember the
        // explicit order; a map defaults to test-first so the `test` mock
        // transport is installed as the base of the transport wrapper chain.
        var featureorder = new List<string>();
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
        CleanAddSecrets(cleanctx, opts);

        // Refused before validation: an option in a former form, at a former path,
        // retired, or one no scheme of the SDK reads, naming what to set now.
        var refused = SdkOption.RefusedOption(opts);
        if (refused != null)
        {
            throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError(refused.Code,
                sdkname + ": the " + refused.At + " option " + refused.Text, ctx))!;
        }

        // Either switch puts the client in test mode; the mock transport is on
        // unless the caller switched the feature off itself.
        if (OptionRead(opts, "test.active") is true &&
            null != StructUtils.GetProp(StructUtils.GetProp(config, "feature"), "test") &&
            !SdkOption.Has(opts, SdkOption.FeaturePath("test", "active")))
        {
            OptionPlace(opts, SdkOption.FeaturePath("test", "active"), true);
        }

        var fdefaults = FeatureDefaults(StructUtils.GetProp(config, "feature"),
            StructUtils.GetProp(opts, "feature"));
        if (fdefaults != null)
        {
            opts["feature"] = fdefaults;
        }

        // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
        var scheme = AuthScheme(ctx, cleanctx, config, options, sdkname);
        if (Helpers.ToMapAny(StructUtils.GetProp(scheme, "auth")) is { } authOfScheme)
        {
            cfgopts = OptionSchemeAuth(cfgopts, authOfScheme);
        }

        // A key naming a real utility member REPLACES it; anything else is
        // attached as a custom extra. Shelving everything in Custom - a map
        // nothing reads - made `utility: { fetcher = ... }`, the documented
        // transport seam, a silent no-op here while ts honoured it.
        if (Helpers.ToMapAny(OptionRead(opts, "utility")) is Dictionary<string, object?> customUtils &&
            ctx.Utility is Utility utility)
        {
            foreach (var kv in customUtils)
            {
                if (!OverrideUtil(utility, kv.Key, kv.Value))
                {
                    utility.Custom[kv.Key] = kv.Value;
                }
            }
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
        var sysFetch = OptionRead(opts, "system.fetch");

        // CLONE the config side: `config` is a process-wide singleton
        // (SdkConfig.SharedConfig), and the overlay keeps a map it does not
        // replace, so without this one client's options (headers, server, ...)
        // are written into the shared config and inherited by every client
        // constructed afterwards.
        opts = Overlay(StructUtils.Clone(cfgopts), opts) as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
        foreach (var entry in TypedOptions)
        {
            if (!SdkOption.Has(opts, entry.Path))
            {
                OptionPlace(opts, entry.Path, StructUtils.Clone(entry.Default));
            }
        }
        CleanAddSecrets(cleanctx, opts);

        object? validated;
        try
        {
            validated = StructUtils.Validate(opts, GivenOptspec(optspec, opts));
        }
        catch (Exception verr)
        {
            // The struct port's message quotes the offending value, which is
            // the credential when that is what was mistyped.
            var cleaned = CleanUtil(cleanctx, verr.Message) as string ?? verr.Message;
            throw new ProjectNameError("options_invalid", cleaned, null);
        }
        opts = validated as Dictionary<string, object?> ?? new Dictionary<string, object?>();

        // No default transport is placed where ts places the runtime's fetch:
        // the fetcher uses its own HttpClient where the option is unset.
        if (sysFetch != null)
        {
            OptionPlace(opts, OptionPath("system.fetch"), sysFetch);
        }

        var authoff = OptionRead(opts, "auth.active") is false;

        var testmode = OptionRead(opts, "test.active") is true || OptionRead(opts, "feature.test.active") is true;

        var unset = testmode ? null : SdkOption.ENTRIES.FirstOrDefault(entry =>
            entry.Required && SdkOption.Walk(opts, entry.Path) is null or "");
        if (unset != null)
        {
            throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("option_required",
                sdkname + ": the " + unset.Path + " option is required", ctx))!;
        }

        // A server named by the caller gives the base URL, unless the caller
        // gave one, and its variables' defaults, beneath the caller's.
        var variables = OptionRead(opts, "server.variable");
        if (OptionRead(options, "server.name") is string wantedName)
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
            if (!(OptionRead(options, "base") is string gb && gb != ""))
            {
                OptionPlace(opts, OptionPath("base"), named.TryGetValue("url", out var url) ? url : null);
            }
            variables = Overlay(StructUtils.Clone(named.GetValueOrDefault("variables") ??
                new Dictionary<string, object?>()), OptionRead(options, "server.variable"));
            OptionPlace(opts, OptionPath("server.variable"), variables);
        }

        // A templated base URL takes each {name} from the server variables. An
        // empty value cannot make a working URL, so it fails construction,
        // except in test mode, where it becomes test-<name>.
        if (OptionRead(opts, "base") is string baseUrl && baseUrl.Contains('{'))
        {
            var vars = variables as IDictionary;
            OptionPlace(opts, OptionPath("base"), ServerVarRe.Replace(baseUrl, m =>
            {
                var name = m.Groups[1].Value;
                var val = vars?.Contains(name) == true && vars[name] is string s ? s : "";
                if (val == "")
                {
                    if (testmode)
                    {
                        return "test-" + name;
                    }
                    throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("server_var_required",
                        sdkname + ": the server variable '" + name + "' is required: " +
                        "the API base URL is '" + baseUrl + "' — pass " +
                        OptionPassed(OptionPath("server.variable"), "{ " + name + ": '...' }") +
                        " in the SDK options", ctx))!;
                }
                return val;
            }));
        }

        // An active feature is one this SDK generates, or one an extend
        // instance carries (station's adopt path): the constructor can add no
        // other.
        var generated = (Helpers.ToMapAny(StructUtils.GetProp(config, "feature"))?.Keys
            ?? Enumerable.Empty<string>()).OrderBy(k => k, StringComparer.Ordinal).ToList();
        {
            var known = new HashSet<string>(generated);
            if (OptionRead(opts, "extend") is IList extendList)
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
        // off, the client is in test mode, or the secrets or station feature supplies it
        // later.
        var missing = new List<string>();
        if ((StructUtils.GetProp(scheme, "credential") ??
            (config.TryGetValue("credential", out var credRaw) ? credRaw : null)) is IList credList)
        {
            foreach (var cred in credList)
            {
                if (cred is string credPath &&
                    !(SdkOption.Walk(opts, credPath) is string cv && cv != ""))
                {
                    missing.Add(credPath);
                }
            }
        }
        if (missing.Count > 0 && !authoff && !testmode && !SecretsActive(opts))
        {
            throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("auth_required",
                sdkname + ": the API requires a credential: set the " + string.Join(" and ", missing) +
                " option" + (missing.Count > 1 ? "s" : "") + ", or, for a client that calls only " +
                "endpoints needing no credential, set " + OptionPath("auth.active") + " to false", ctx))!;
        }

        if (scheme != null && !authoff)
        {
            var schemeName = StructUtils.GetProp(scheme, "name") as string;
            OptionPlace(opts, OptionPath("auth.scheme"), schemeName);
            if ("hmac".Equals(StructUtils.GetProp(scheme, "kind")) && !testmode &&
                OptionRead(opts, "feature.hmac.active") is not true)
            {
                throw (ProjectNameError)CleanUtil(cleanctx, new ProjectNameError("hmac_inactive",
                    sdkname + ": the auth scheme '" + schemeName + "' signs every request, and the " +
                    "hmac feature that signs " + (generated.Contains("hmac")
                        ? "is not active: set " + SdkOption.FeaturePath("hmac", "active") + ", or"
                        : "is not in this SDK:") + " choose another scheme with " + OptionPath("auth.scheme"),
                    ctx))!;
            }
        }

        // Resolve the feature add-order: an explicit list order (above) wins, and
        // the names it leaves out follow it test-first, then sorted, so the
        // outcome is deterministic and `test` is the base transport of a map.
        // A feature this SDK generates is placed too where its switch sits
        // outside the map.
        {
            var listed = (Helpers.ToMapAny(StructUtils.GetProp(opts, "feature"))?.Keys
                ?? Enumerable.Empty<string>()).ToList();
            var names = listed.Concat(generated.Where(n => !listed.Contains(n) &&
                    OptionRead(opts, "feature." + n + ".active") is true))
                .Where(n => !featureorder.Contains(n))
                .OrderBy(n => n, StringComparer.Ordinal).ToList();
            if (names.Contains("test"))
            {
                names.Remove("test");
                names.Insert(0, "test");
            }

            // Station special case, mirroring test's: its transport wrap must
            // sit immediately outside the base transport (inside every other
            // transport wrap), so map-form activation hoists it to just after
            // test - or first, when no test entry exists. Without this the
            // sorted default would init station last and wrap OUTSIDE the
            // recording features, turning its wire-truth events into fiction.
            var si = names.IndexOf("station");
            if (si >= 0)
            {
                names.RemoveAt(si);
                names.Insert(names.IndexOf("test") + 1, "station");
            }
            featureorder.AddRange(names);
        }

        // Beside the options, not in them: Options() hands them to callers.
        ctx.CleanCfg = cleancfg;

        // Again over the merged result: the config's own defaults can carry one.
        CleanAddOptions(cleanctx, opts);

        // Last, once the options are final: each is read here, once, by its path.
        ctx.Optable = SdkOption.MakeOptionTable(opts, featureorder, testmode,
            null == scheme || authoff ? null : StructUtils.Clone(scheme),
            SdkOption.AllowSet(OptionRead(opts, "allow.method")), SdkOption.AllowSet(OptionRead(opts, "allow.op")));

        return opts;
    }

    // The over values on base, which it changes: maps merge at every depth, and
    // anything else, a list among them, replaces what is beneath it.
    internal static object? Overlay(object? baseValue, object? over)
    {
        if (null == over)
        {
            return baseValue;
        }
        if (baseValue is not IDictionary || over is not IDictionary overMap)
        {
            return over;
        }
        var out_ = baseValue as Dictionary<string, object?>
            ?? Helpers.ToMapAny(baseValue) ?? new Dictionary<string, object?>();
        foreach (DictionaryEntry kv in overMap)
        {
            var key = Convert.ToString(kv.Key) ?? "";
            out_[key] = null == kv.Value ? null : Overlay(out_.GetValueOrDefault(key), kv.Value);
        }
        return out_;
    }

    // A copy of the config's options with the primary's auth options replaced by
    // the scheme's, each at its option's path.
    private static Dictionary<string, object?> OptionSchemeAuth(Dictionary<string, object?> cfgopts,
        Dictionary<string, object?> auth)
    {
        var out_ = StructUtils.Clone(cfgopts) as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
        foreach (var key in SchemeAuthKeys)
        {
            if (auth.TryGetValue(key, out var val) && null != val)
            {
                OptionPlace(out_, OptionPath("auth." + key), val);
            }
            else
            {
                OptionRemove(out_, OptionPath("auth." + key));
            }
        }
        return out_;
    }

    private static string OptionPath(string id) => SdkOption.Path(id);

    // An option's value at its path in a map, by its id.
    private static object? OptionRead(object? map, string id) => SdkOption.Walk(map, OptionPath(id));

    private static void CleanAddSecrets(Context cleanctx, Dictionary<string, object?> opts)
    {
        foreach (var entry in SecretOptions)
        {
            CleanAddSensitive(cleanctx, SdkOption.Walk(opts, entry.Path), true);
        }
    }

    // A value as a caller passes it at a path, in the words of ts: `{ a: { b: value } }`.
    private static string OptionPassed(string path, string value) =>
        path.Split('.').Reverse().Aggregate(value, (inner, key) => "{ " + key + ": " + inner + " }");

    // Sets a value at a path, making the maps absent on the way. A value on the
    // way that is not a map is left for validation to refuse.
    private static void OptionPlace(Dictionary<string, object?> map, string path, object? value)
    {
        var keys = path.Split('.');
        var node = map;
        for (var i = 0; i < keys.Length - 1; i++)
        {
            node.TryGetValue(keys[i], out var next);
            if (next == null)
            {
                next = new Dictionary<string, object?>();
                node[keys[i]] = next;
            }
            if (next is not Dictionary<string, object?> nm)
            {
                return;
            }
            node = nm;
        }
        node[keys[^1]] = value;
    }

    private static void OptionRemove(Dictionary<string, object?> map, string path)
    {
        var dot = path.LastIndexOf('.');
        if ((dot < 0 ? map : SdkOption.Walk(map, path.Substring(0, dot))) is Dictionary<string, object?> parent)
        {
            parent.Remove(path.Substring(dot + 1));
        }
    }

    // The caller's scheme, else the named server's, else the default server's
    // where the caller gave no base, else the primary.
    private static Dictionary<string, object?>? AuthScheme(Context ctx, Context cleanctx,
        Dictionary<string, object?> config, Dictionary<string, object?> given, string sdkname)
    {
        var schemes = (StructUtils.GetProp(config, "schemes") as IList)?.Cast<object?>()
            .Select(Helpers.ToMapAny).OfType<Dictionary<string, object?>>().ToList()
            ?? new List<Dictionary<string, object?>>();
        if (OptionRead(given, "auth.active") is false || 0 == schemes.Count)
        {
            return null;
        }

        var servers = (StructUtils.GetProp(config, "servers") as IList)?.Cast<object?>()
            .Select(Helpers.ToMapAny).OfType<Dictionary<string, object?>>().ToList()
            ?? new List<Dictionary<string, object?>>();
        var givenServer = OptionRead(given, "server.name");
        Dictionary<string, object?>? server =
            givenServer is string gs ? servers.FirstOrDefault(s => gs.Equals(StructUtils.GetProp(s, "name"))) :
            !(OptionRead(given, "base") is string gb && "" != gb) ? servers.FirstOrDefault() : null;
        var asked = OptionRead(given, "auth.scheme");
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
        var primary = Where(StructUtils.GetProp(schemes[0], "auth"));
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

    // The model's options for a feature sit beneath the caller's.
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
            output[kv.Key] = Overlay(StructUtils.Clone(dflt), given);
        }
        return output;
    }

    // A feature's name is not a field name: a feature called `secrets` does
    // not make every one of its options a secret. The test feature's entity
    // data holds no credential, and nor do rbac's rules, keyed by entity and
    // operation names, or the clean settings, wherever the model places them.
    private static void CleanAddOptions(Context cleanctx, Dictionary<string, object?> opts)
    {
        var top = CleanOmit(opts, "clean", "feature");
        foreach (var key in CleanDefaultValues.Keys)
        {
            top = CleanWithout(top, OptionPath("clean." + key));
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

    // A copy without the value at a path, copying each map on the way.
    private static Dictionary<string, object?> CleanWithout(Dictionary<string, object?> map, string path)
    {
        var dot = path.IndexOf('.');
        var key = dot < 0 ? path : path.Substring(0, dot);
        if (!map.TryGetValue(key, out var val) || (dot >= 0 && val is not Dictionary<string, object?>))
        {
            return map;
        }
        var out_ = new Dictionary<string, object?>(map);
        if (dot < 0)
        {
            out_.Remove(key);
        }
        else
        {
            out_[key] = CleanWithout((Dictionary<string, object?>)val!, path.Substring(dot + 1));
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
