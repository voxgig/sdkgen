package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Schema;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
final class MakeOptions {

  // {name} placeholders in a templated server URL (OpenAPI server variables).
  private static final Pattern SERVER_VAR = Pattern.compile("\\{([A-Za-z0-9_]+)\\}");

  private MakeOptions() {}

  // The secrets feature supplies the credential at the transport, after the
  // construction check and the auth step.
  static boolean secretsActive(Map<String, Object> options) {
    return Boolean.TRUE.equals(Struct.getpath(options, List.of("feature", "secrets", "active")));
  }

  private static List<Map<String, Object>> maps(Object list) {
    List<Map<String, Object>> out = new ArrayList<>();
    if (list instanceof List) {
      for (Object item : (List<Object>) list) {
        Map<String, Object> m = Helpers.toMapAny(item);
        if (m != null) {
          out.add(m);
        }
      }
    }
    return out;
  }

  private static boolean filled(Object value) {
    return value instanceof String && !"".equals(value);
  }

  // prepareAuth places a credential where the primary scheme does, and nowhere else.
  private static String where(Object auth) {
    Map<String, Object> m = Helpers.toMapAny(auth);
    Object in = m == null ? null : m.get("in");
    return filled(in) ? (String) in : "header";
  }

  // The caller's scheme, else the named server's, else the default server's
  // where the caller gave no base, else the primary.
  private static Map<String, Object> authScheme(Context ctx, Map<String, Object> cleancfg,
      Map<String, Object> config, Map<String, Object> given, boolean authSuppressed,
      String sdkname) {
    List<Map<String, Object>> schemes = maps(config.get("schemes"));
    if (authSuppressed || schemes.isEmpty()) {
      return null;
    }

    List<Map<String, Object>> servers = maps(config.get("servers"));
    Map<String, Object> server = null;
    if (given.get("server") instanceof String) {
      for (Map<String, Object> s : servers) {
        if (given.get("server").equals(s.get("name"))) {
          server = s;
          break;
        }
      }
    }
    else if (!filled(given.get("base")) && !servers.isEmpty()) {
      server = servers.get(0);
    }
    Object asked = Struct.getpath(given, List.of("auth", "scheme"));
    Object name = filled(asked) ? asked : (server == null ? null : server.get("scheme"));
    if (!filled(name)) {
      return schemes.get(0);
    }

    // A declared name, else a kind exactly one scheme has.
    Map<String, Object> found = null;
    List<Map<String, Object>> kinded = new ArrayList<>();
    List<String> names = new ArrayList<>();
    for (Map<String, Object> s : schemes) {
      if (found == null && name.equals(s.get("name"))) {
        found = s;
      }
      if (name.equals(s.get("kind"))) {
        kinded.add(s);
      }
      if (filled(s.get("name"))) {
        names.add((String) s.get("name"));
      }
    }
    if (found == null && 1 == kinded.size()) {
      found = kinded.get(0);
    }
    if (found == null && 1 < kinded.size()) {
      List<String> kindnames = new ArrayList<>();
      for (Map<String, Object> s : kinded) {
        kindnames.add(String.valueOf(s.get("name")));
      }
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("scheme_ambiguous",
          sdkname + ": the API declares " + kinded.size() + " '" + name
          + "' schemes: name one of " + String.join(", ", kindnames)));
    }
    if (found == null) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("scheme_unknown",
          sdkname + ": no auth scheme is named '" + name + "': the API declares "
          + (names.isEmpty() ? "none" : String.join(", ", names))));
    }

    Object cfgauth = Struct.getpath(config, List.of("options", "auth"));
    if (!"hmac".equals(found.get("kind")) && !where(found.get("auth")).equals(where(cfgauth))) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("scheme_placement",
          sdkname + ": the auth scheme '" + name + "' sends its credential in the "
          + where(found.get("auth")) + ", and this client places one in the " + where(cfgauth)));
    }

    return found;
  }

  static Map<String, Object> makeOptions(Context ctx) {
    Map<String, Object> options = ctx.options;
    if (options == null) {
      options = new LinkedHashMap<>();
    }

    // Merge utility overrides from options onto the utility object.
    // Read from original options before clone for parity with the donors.
    //
    // A key naming a real utility member REPLACES it (Register.overrideUtil);
    // anything else is attached as a custom extra. Shelving everything in
    // `custom` - a map nothing reads - made `utility: {"fetcher": ...}`, the
    // documented transport seam, a silent no-op here while ts honoured it.
    Map<String, Object> customUtils = Helpers.toMapAny(options.get("utility"));
    if (customUtils != null && ctx.utility != null) {
      for (Map.Entry<String, Object> cu : customUtils.entrySet()) {
        if (!Register.overrideUtil(ctx.utility, cu.getKey(), cu.getValue())) {
          ctx.utility.custom.put(cu.getKey(), cu.getValue());
        }
      }
    }

    // `auth: null` is the documented way to disable auth outright, and
    // PrepareAuth honours it before it ever reads the apikey. It cannot
    // survive validate: depending on the struct port a stored null is either
    // REPLACED by the optspec default - transmitting the credential the
    // caller withheld - or REJECTED outright. Withhold the key for validate,
    // then put the null back. Same fix as ts/js/go makeOptions.
    //
    // Suppliedness cannot be recovered after validate, hence here, and it
    // must tell an ABSENT auth from a present null: containsKey rather than
    // a get() null check, which cannot distinguish them.
    boolean authSuppressed = options.containsKey("auth") && null == options.get("auth");

    Map<String, Object> opts = (Map<String, Object>) Struct.clone(options);

    if (authSuppressed) {
      opts.remove("auth");
    }

    Map<String, Object> config = ctx.config;
    if (config == null) {
      config = new LinkedHashMap<>();
    }
    Map<String, Object> cfgopts = Helpers.toMapAny(config.get("options"));
    if (cfgopts == null) {
      cfgopts = new LinkedHashMap<>();
    }

    // The secret registry exists BEFORE validation, fed from the raw input, so
    // the constructor's own rejection of a mistyped credential is clean too.
    // Both clean blocks are cloned for the reason the options merge below is,
    // and an absent one is left out: merge lets a null replace everything.
    List<Map<String, Object>> cleanblocks = Arrays.asList(
        Helpers.toMapAny(cfgopts.get("clean")), Helpers.toMapAny(options.get("clean")));
    List<Object> cleanmerge = new ArrayList<>();
    cleanmerge.add(new LinkedHashMap<String, Object>());
    cleanmerge.add(Struct.clone(Schema.optspec().get("clean")));
    for (Map<String, Object> block : cleanblocks) {
      if (block != null) {
        cleanmerge.add(Struct.clone(block));
      }
    }
    final Map<String, Object> cleancfg =
        Clean.makeCleanConfig(Helpers.toMapAny(Struct.merge(cleanmerge)));
    Clean.addSensitiveOptions(cleancfg, without(options, "clean"));
    for (Map<String, Object> block : cleanblocks) {
      for (String raw : Clean.splitvalues(block == null ? null : block.get("values"))) {
        Clean.add(cleancfg, raw);
      }
    }

    // Feature add-order. options.feature may be given as an ordered LIST of
    // { name, active, ...opts } entries (the list position IS the order in
    // which features are added), or as a { name: {opts} } map. Normalize a
    // list to a map (so merge/validate/init are unchanged) and remember the
    // explicit order; a map defaults to test-first so the `test` mock
    // transport is installed as the base of the transport wrapper chain.
    List<Object> featureorder = new ArrayList<>();
    Object frawInit = opts.get("feature");
    if (frawInit instanceof List) {
      Map<String, Object> fmap = new LinkedHashMap<>();
      for (Object entry : (List<Object>) frawInit) {
        Map<String, Object> em = Helpers.toMapAny(entry);
        if (em != null && em.get("name") instanceof String) {
          String fname = (String) em.get("name");
          if (!"".equals(fname)) {
            Map<String, Object> fopts = new LinkedHashMap<>(em);
            fopts.remove("name");
            fmap.put(fname, fopts);
            featureorder.add(fname);
          }
        }
      }
      opts.put("feature", fmap);
    }

    Map<String, Object> fdefaults = featureDefaults(config.get("feature"), opts.get("feature"));
    if (fdefaults != null) {
      opts.put("feature", fdefaults);
    }

    String sdkname = "SDK";
    Object mainName = Struct.getpath(config, List.of("main", "name"));
    if (mainName instanceof String && !"".equals(mainName)) {
      sdkname = (String) mainName;
    }

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    Map<String, Object> scheme =
        authScheme(ctx, cleancfg, config, options, authSuppressed, sdkname);
    if (scheme != null && Helpers.toMapAny(scheme.get("auth")) != null) {
      cfgopts = new LinkedHashMap<>(cfgopts);
      cfgopts.put("auth", scheme.get("auth"));
    }

    // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
    //
    // Built from the model: `main.kit.optspec` for the standard options,
    // plus one entry per feature this target carries, from that feature's
    // own `config.options` / `config.optspec`. Editing this file to add an
    // option would put it back where it was — one of twenty hand-maintained
    // copies of a schema nothing cross-checked — so add it to the model
    // instead and every ported target validates it.
    //
    // Already parsed, and shared: MakeOptions validates AGAINST the spec and
    // writes into the options, never into the spec.
    Map<String, Object> optspec = Schema.optspec();

    // Preserve system.fetch before merge/validate.
    Object sysFetch = Struct.getpath(opts, List.of("system", "fetch"));
    if (sysFetch == Struct.UNDEF) {
      sysFetch = null;
    }

    List<Object> mergeList = new ArrayList<>();
    mergeList.add(new LinkedHashMap<String, Object>());
    // CLONE the config side: `config` is a process-wide singleton
    // (Config.sharedConfig) and merge uses its nested maps as merge TARGETS, so
    // without this one client's options (headers, server, ...) are written into
    // the shared config and inherited by every client constructed afterwards.
    mergeList.add(Struct.clone(cfgopts));
    mergeList.add(opts);
    Object merged = Struct.merge(mergeList);

    Object validated;
    try {
      validated = Struct.validate(merged, givenOptspec(optspec, merged));
    }
    catch (IllegalArgumentException err) {
      // The message quotes the offending value; a rewrite is the only way to
      // clean a JDK exception, so the type is kept and the text replaced.
      throw new IllegalArgumentException(
          (String) Clean.cleanWith(cleancfg, String.valueOf(err.getMessage())), err.getCause());
    }
    opts = (Map<String, Object>) validated;

    // Restore the suppression the optspec default would otherwise erase.
    if (authSuppressed) {
      opts.put("auth", null);
    }

    // Restore system.fetch.
    if (sysFetch != null) {
      Map<String, Object> sys = Helpers.toMapAny(opts.get("system"));
      if (sys != null) {
        sys.put("fetch", sysFetch);
      }
      else {
        Map<String, Object> sm = new LinkedHashMap<>();
        sm.put("fetch", sysFetch);
        opts.put("system", sm);
      }
    }

    // Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
    //
    // Every placeholder must resolve to a non-empty value: from
    // options["server"] (user), else the Config default. A placeholder that
    // resolves to "" is a construction ERROR in live mode - the URL cannot
    // work - but in test mode substitutes the deterministic value
    // `test-<name>` so offline tests need no configuration.
    boolean testmode =
        Boolean.TRUE.equals(Struct.getpath(opts, List.of("test", "active")))
        || Boolean.TRUE.equals(
            Struct.getpath(opts, List.of("feature", "test", "active")));

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its own variables' defaults.
    Map<String, Object> server = Helpers.toMapAny(opts.get("server"));
    Object given = options.get("server");
    if (given instanceof String) {
      Map<String, Object> named = null;
      List<String> names = new ArrayList<>();
      Object servers = config.get("servers");
      if (servers instanceof List) {
        for (Object s : (List<Object>) servers) {
          Map<String, Object> sm = Helpers.toMapAny(s);
          if (sm != null && sm.get("name") instanceof String) {
            names.add((String) sm.get("name"));
            if (named == null && given.equals(sm.get("name"))) {
              named = sm;
            }
          }
        }
      }
      if (named == null) {
        throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("server_unknown",
            sdkname + ": no server is named '" + given + "': the API declares "
            + (names.isEmpty() ? "none" : String.join(", ", names))));
      }
      Object givenBase = options.get("base");
      if (!(givenBase instanceof String) || "".equals(givenBase)) {
        opts.put("base", named.get("url"));
      }
      server = Helpers.toMapAny(named.get("variables"));
    }

    Object baseObj = opts.get("base");
    if (baseObj instanceof String && ((String) baseObj).indexOf('{') >= 0) {
      String base = (String) baseObj;

      Matcher m = SERVER_VAR.matcher(base);
      StringBuilder resolved = new StringBuilder();
      int at = 0;
      while (m.find()) {
        String name = m.group(1);
        Object raw = server == null ? null : server.get(name);
        String val = raw instanceof String ? (String) raw : "";

        if ("".equals(val)) {
          if (testmode) {
            val = "test-" + name;
          }
          else {
            throw new IllegalArgumentException(
                sdkname + ": the server variable '" + name + "' is required: "
                + "the API base URL is '" + base + "' - pass "
                + "options.put(\"server\", Map.of(\"" + name + "\", \"...\")) "
                + "in the SDK options");
          }
        }

        resolved.append(base, at, m.start()).append(val);
        at = m.end();
      }
      resolved.append(base.substring(at));

      opts.put("base", resolved.toString());
    }

    // An active feature is one this SDK generates, or one an extend instance
    // carries (station's adopt path): the constructor can add no other.
    Map<String, Object> cfgFeature = Helpers.toMapAny(config.get("feature"));
    List<String> generated = new ArrayList<>();
    if (cfgFeature != null) {
      generated.addAll(cfgFeature.keySet());
    }
    {
      Collections.sort(generated);
      List<String> known = new ArrayList<>(generated);
      if (opts.get("extend") instanceof List) {
        for (Object f : (List<Object>) opts.get("extend")) {
          if (f instanceof Feature) {
            known.add(((Feature) f).getName());
          }
        }
      }
      Map<String, Object> fmap = Helpers.toMapAny(opts.get("feature"));
      List<String> fnames = new ArrayList<>(fmap == null ? List.of() : fmap.keySet());
      Collections.sort(fnames);
      for (String fname : fnames) {
        Map<String, Object> fopts = Helpers.toMapAny(fmap.get(fname));
        if (fopts != null && Boolean.TRUE.equals(fopts.get("active")) && !known.contains(fname)) {
          throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("feature_unknown",
              sdkname + ": no feature is named '" + fname + "': the SDK generates "
              + (generated.isEmpty() ? "none" : String.join(", ", generated))));
        }
      }
    }

    // Refused without the credential the scheme needs, unless auth is off,
    // the client is in test mode, or the secrets feature supplies it later.
    List<String> missing = new ArrayList<>();
    Object credential = scheme != null && scheme.get("credential") instanceof List
        ? scheme.get("credential") : config.get("credential");
    if (credential instanceof List) {
      for (Object n : (List<Object>) credential) {
        Object val = opts.get(String.valueOf(n));
        if (!(val instanceof String) || "".equals(val)) {
          missing.add(String.valueOf(n));
        }
      }
    }
    if (!missing.isEmpty() && !authSuppressed && !testmode && !secretsActive(opts)) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("auth_required",
          sdkname + ": the API requires a credential: set the " + String.join(" and ", missing)
          + " option" + (1 < missing.size() ? "s" : "") + ", or, for a client that calls only "
          + "endpoints needing no credential, pass options.put(\"auth\", null)"));
    }

    if (scheme != null) {
      Map<String, Object> auth = Helpers.toMapAny(opts.get("auth"));
      if (auth != null) {
        auth.put("scheme", scheme.get("name"));
      }
      if ("hmac".equals(scheme.get("kind")) && !testmode
          && !Boolean.TRUE.equals(Struct.getpath(opts, List.of("feature", "hmac", "active")))) {
        String which = generated.contains("hmac")
            ? "is not active: set feature.hmac.active, or" : "is not in this SDK:";
        throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("hmac_inactive",
            sdkname + ": the auth scheme '" + scheme.get("name") + "' signs every request, "
            + "and the hmac feature that signs " + which + " choose another scheme with "
            + "auth.scheme"));
      }
    }

    // Resolve the feature add-order: an explicit list order (above) wins, and
    // the names it leaves out follow it test-first, then sorted, so the outcome
    // is deterministic and `test` is the base transport of a map.
    {
      Map<String, Object> fmap = Helpers.toMapAny(opts.get("feature"));
      List<String> names = new ArrayList<>();
      if (fmap != null) {
        for (String n : fmap.keySet()) {
          if (!featureorder.contains(n)) {
            names.add(n);
          }
        }
      }
      names.sort(null);
      List<Object> rest = new ArrayList<>();
      if (names.contains("test")) {
        rest.add("test");
        for (String n : names) {
          if (!"test".equals(n)) {
            rest.add(n);
          }
        }
      }
      else {
        rest.addAll(names);
      }
      // Station special case, mirroring test's: its transport wrap must
      // sit immediately outside the base transport (inside every other
      // transport wrap), so map-form activation hoists it to just after
      // test - or first, when no test entry exists. Without this the
      // sorted default would init station last and wrap OUTSIDE the
      // recording features, turning its wire-truth events into fiction.
      int si = rest.indexOf("station");
      if (0 <= si) {
        rest.remove(si);
        rest.add(rest.indexOf("test") + 1, "station");
      }
      featureorder.addAll(rest);
    }

    Map<String, Object> derived = new LinkedHashMap<>();
    derived.put("featureorder", featureorder);
    derived.put("testmode", testmode);
    derived.put("scheme", scheme == null ? null : Struct.clone(scheme));
    opts.put("__derived__", derived);

    // Beside the options, not in them: optionsMap hands them to callers.
    ctx.cleancfg = cleancfg;

    // Again over the merged result: the config's own defaults can carry one.
    Clean.addSensitiveOptions(cleancfg, without(opts, "clean", "__derived__"));

    return opts;
  }

  // The spec less the optional entries the options leave out, one per set:
  // validating their alternatives is the bulk of a client's construction.
  private static final Map<List<List<String>>, Map<String, Object>> GIVEN_OPTSPEC =
      new ConcurrentHashMap<>();

  private static Map<String, Object> givenOptspec(Map<String, Object> optspec, Object opts) {
    List<String> top = unusedOptional(optspec, opts);
    List<String> named = unusedOptional(optspec.get("feature"), Struct.getprop(opts, "feature", null));
    if (top.isEmpty() && named.isEmpty()) {
      return optspec;
    }
    return GIVEN_OPTSPEC.computeIfAbsent(List.of(top, named), key -> {
      Map<String, Object> spec = (Map<String, Object>) Struct.clone(optspec);
      top.forEach(spec::remove);
      if (spec.get("feature") instanceof Map<?, ?> feature) {
        named.forEach(feature::remove);
      }
      return spec;
    });
  }

  // An absent value gives no keys. A map spec left with no named key validates
  // as open, unless its `$CHILD` names every given key anyway.
  private static List<String> unusedOptional(Object spec, Object given) {
    if (null == given) {
      given = new LinkedHashMap<String, Object>();
    }
    if (!(spec instanceof Map<?, ?> smap) || !(given instanceof Map<?, ?> gmap)) {
      return List.of();
    }
    List<String> drop = new ArrayList<>();
    boolean named = false;
    for (String key : Struct.keysof(smap)) {
      if (key.contains("$")) {
        continue;
      }
      if (!gmap.containsKey(key) && optionalEntry(smap.get(key))) {
        drop.add(key);
      }
      else {
        named = true;
      }
    }
    return named || Struct.haskey(smap, "`$CHILD`") ? drop : List.of();
  }

  // [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
  private static boolean optionalEntry(Object spec) {
    Object count = Struct.getelem(spec, 1, null);
    Object least = Struct.getprop(count, "min", null);
    return Struct.islist(spec) && "`$NOF`".equals(Struct.getelem(spec, 0, null))
        && "`$NIL`".equals(Struct.getelem(spec, -1, null)) && count instanceof Map<?, ?> cmap
        && 1 == cmap.size() && least instanceof Number n && 1 == n.doubleValue();
  }

  // The model's options for a feature sit beneath the caller's, key by key: a
  // key the caller sets replaces the default whole, so a list is never merged.
  @SuppressWarnings("unchecked")
  private static Map<String, Object> featureDefaults(Object cfgfeature, Object feature) {
    if (feature != null && !(feature instanceof Map)) {
      return null;
    }
    Map<String, Object> out = feature == null
        ? new LinkedHashMap<>() : new LinkedHashMap<>((Map<String, Object>) feature);
    Map<String, Object> cfg = Helpers.toMapAny(cfgfeature);
    if (cfg == null) {
      return out;
    }
    for (Map.Entry<String, Object> e : cfg.entrySet()) {
      Map<String, Object> fdef = Helpers.toMapAny(e.getValue());
      Map<String, Object> dflt = fdef == null ? null : Helpers.toMapAny(fdef.get("options"));
      Object given = out.get(e.getKey());
      if (dflt == null || (given == null && !Boolean.TRUE.equals(dflt.get("active")))
          || (given != null && !(given instanceof Map))) {
        continue;
      }
      Map<String, Object> merged =
          new LinkedHashMap<>(Helpers.toMapAny(Struct.clone(dflt)));
      if (given != null) {
        merged.putAll((Map<String, Object>) given);
      }
      out.put(e.getKey(), merged);
    }
    return out;
  }

  private static Map<String, Object> without(Map<String, Object> map, String... keys) {
    Map<String, Object> out = new LinkedHashMap<>(map);
    for (String key : keys) {
      out.remove(key);
    }
    return out;
  }
}
