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
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.Schema;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
final class MakeOptions {

  // {name} placeholders in a templated server URL (OpenAPI server variables).
  private static final Pattern SERVER_VAR = Pattern.compile("\\{([A-Za-z0-9_]+)\\}");

  private static final List<String> CLEAN =
      List.of("active", "keys", "values", "mask", "hint", "min");

  // The auth options a scheme sets, by the key after `auth.` in each option's id.
  private static final List<String> SCHEME_AUTH = List.of("prefix", "basic", "in", "name");

  // A credential is one by its record, wherever the model moves it.
  private static final List<OptionEntry> SECRETS = Option.ENTRIES.stream()
      .filter((entry) -> entry.active() && entry.secret()).toList();

  private MakeOptions() {}

  // The secrets feature supplies the credential at the transport, after the
  // construction check and the auth step.
  static boolean secretsActive(Map<String, Object> options) {
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("options", options);
    return Option.secretsActive(new Context(ctxmap, null));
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
      Map<String, Object> config, Map<String, Object> given, String sdkname) {
    List<Map<String, Object>> schemes = maps(config.get("schemes"));
    if (suppressed(given, Option.path("auth")) || schemes.isEmpty()) {
      return null;
    }

    List<Map<String, Object>> servers = maps(config.get("servers"));
    Object named = read(given, "server.name");
    Map<String, Object> server = null;
    if (named instanceof String) {
      for (Map<String, Object> s : servers) {
        if (named.equals(s.get("name"))) {
          server = s;
          break;
        }
      }
    }
    else if (!filled(read(given, "base")) && !servers.isEmpty()) {
      server = servers.get(0);
    }
    Object asked = read(given, "auth.scheme");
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

    Object primary = read(config.get("options"), "auth.in");
    String placed = filled(primary) ? (String) primary : "header";
    if (!"hmac".equals(found.get("kind")) && !where(found.get("auth")).equals(placed)) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("scheme_placement",
          sdkname + ": the auth scheme '" + name + "' sends its credential in the "
          + where(found.get("auth")) + ", and this client places one in the " + placed));
    }

    return found;
  }

  static Map<String, Object> makeOptions(Context ctx) {
    Map<String, Object> options = ctx.options;
    if (options == null) {
      options = new LinkedHashMap<>();
    }

    Map<String, Object> opts = (Map<String, Object>) Struct.clone(options);

    // `auth: null` is the documented way to disable auth outright, and
    // PrepareAuth honours it before it ever reads the apikey. It cannot
    // survive validate: depending on the struct port a stored null is either
    // REPLACED by the optspec default - transmitting the credential the
    // caller withheld - or REJECTED outright. Withhold the key for validate,
    // then put the null back. Same fix as ts/js/go makeOptions.
    boolean authSuppressed = suppressed(options, Option.path("auth"));
    if (authSuppressed) {
      remove(opts, Option.path("auth"));
    }

    Map<String, Object> config = ctx.config;
    if (config == null) {
      config = new LinkedHashMap<>();
    }
    Map<String, Object> cfgopts = Helpers.toMapAny(config.get("options"));
    if (cfgopts == null) {
      cfgopts = new LinkedHashMap<>();
    }

    String sdkname = "SDK";
    Object mainName = Struct.getpath(config, List.of("main", "name"));
    if (mainName instanceof String && !"".equals(mainName)) {
      sdkname = (String) mainName;
    }

    // The registry exists BEFORE validation, so rejecting a mistyped credential
    // is clean too. An absent setting is left out, or merge would erase the defaults.
    List<Object> layers = new ArrayList<>();
    layers.add(new LinkedHashMap<String, Object>());
    layers.add(layer(Schema.optspec()));
    layers.add(Struct.clone(layer(cfgopts)));
    layers.add(layer(opts));
    final Map<String, Object> cleancfg =
        Clean.makeCleanConfig(Helpers.toMapAny(Struct.merge(layers)));
    Clean.addSensitiveOptions(cleancfg, withoutClean(opts));
    for (Object values : Arrays.asList(read(cfgopts, "clean.values"), read(opts, "clean.values"))) {
      for (String raw : Clean.splitvalues(values)) {
        Clean.add(cleancfg, raw);
      }
    }

    // Feature add-order. options.feature may be given as an ordered LIST of
    // { name, active, ...opts } entries (the list position IS the order in
    // which features are added), or as a { name: {opts} } map. Normalize a
    // list to a map (so merge/validate/init are unchanged) and remember the
    // explicit order; a map defaults to test-first so the `test` mock
    // transport is installed as the base of the transport wrapper chain.
    List<String> featureorder = new ArrayList<>();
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
    addSecrets(cleancfg, opts);

    // Refused before validation: a moved or retired option, naming where it is set now.
    Option.Refused refused = Option.refusedOption(opts);
    if (refused != null) {
      OptionEntry entry = refused.entry();
      throw (SdkError) Clean.cleanWith(cleancfg, refused.moved()
          ? ctx.makeError("option_moved", sdkname + ": the " + refused.at()
              + " option has moved: set " + entry.path() + " instead")
          : ctx.makeError("option_retired", sdkname + ": the " + refused.at()
              + " option is retired" + ("".equals(entry.retired()) ? "" : ": " + entry.retired())));
    }

    Map<String, Object> fdefaults = featureDefaults(config.get("feature"), opts.get("feature"));
    if (fdefaults != null) {
      opts.put("feature", fdefaults);
    }

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    Map<String, Object> scheme = authScheme(ctx, cleancfg, config, options, sdkname);
    if (scheme != null && Helpers.toMapAny(scheme.get("auth")) != null) {
      cfgopts = schemeAuth(cfgopts, Helpers.toMapAny(scheme.get("auth")));
    }

    // A key naming a real utility member REPLACES it (Register.overrideUtil);
    // anything else is attached as a custom extra. Shelving everything in
    // `custom` - a map nothing reads - made `utility: {"fetcher": ...}`, the
    // documented transport seam, a silent no-op here while ts honoured it.
    Map<String, Object> customUtils = Helpers.toMapAny(read(opts, "utility"));
    if (customUtils != null && ctx.utility != null) {
      for (Map.Entry<String, Object> cu : customUtils.entrySet()) {
        if (!Register.overrideUtil(ctx.utility, cu.getKey(), cu.getValue())) {
          ctx.utility.custom.put(cu.getKey(), cu.getValue());
        }
      }
    }

    // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: add an option to the
    // model, and every ported target validates it. Already parsed, and
    // shared: MakeOptions validates AGAINST the spec, never writing into it.
    Map<String, Object> optspec = Schema.optspec();

    // Preserve system.fetch before merge/validate.
    Object sysFetch = read(opts, "system.fetch");

    List<Object> mergeList = new ArrayList<>();
    mergeList.add(new LinkedHashMap<String, Object>());
    // CLONE the config side: `config` is a process-wide singleton
    // (Config.sharedConfig) and merge uses its nested maps as merge TARGETS, so
    // without this one client's options (headers, server, ...) are written into
    // the shared config and inherited by every client constructed afterwards.
    mergeList.add(Struct.clone(cfgopts));
    mergeList.add(opts);
    Object merged = Struct.merge(mergeList);
    if (merged instanceof Map) {
      addSecrets(cleancfg, (Map<String, Object>) merged);
    }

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

    if (sysFetch != null) {
      place(opts, Option.path("system.fetch"), sysFetch);
    }

    // Restore the suppression the optspec default would otherwise erase.
    if (authSuppressed) {
      place(opts, Option.path("auth"), null);
    }

    boolean testmode = Boolean.TRUE.equals(read(opts, "test.active"))
        || Boolean.TRUE.equals(read(opts, "feature.test.active"));

    OptionEntry unset = null;
    for (OptionEntry entry : testmode ? List.<OptionEntry>of() : Option.ENTRIES) {
      Object val = Option.walk(opts, entry.path());
      if (entry.required() && (null == val || "".equals(val))) {
        unset = entry;
        break;
      }
    }
    if (unset != null) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("option_required",
          sdkname + ": the " + unset.path() + " option is required"));
    }

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its own variables' defaults.
    Object server = read(opts, "server.name");
    Object named = read(options, "server.name");
    if (named instanceof String) {
      Map<String, Object> found = null;
      List<String> names = new ArrayList<>();
      for (Map<String, Object> sm : maps(config.get("servers"))) {
        if (sm.get("name") instanceof String) {
          names.add((String) sm.get("name"));
          if (found == null && named.equals(sm.get("name"))) {
            found = sm;
          }
        }
      }
      if (found == null) {
        throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("server_unknown",
            sdkname + ": no server is named '" + named + "': the API declares "
            + (names.isEmpty() ? "none" : String.join(", ", names))));
      }
      if (!filled(read(options, "base"))) {
        place(opts, Option.path("base"), found.get("url"));
      }
      server = found.get("variables");
    }

    // Every placeholder of a templated base URL must resolve to a non-empty
    // value, from the server option, else the config default. In test mode a
    // missing one is `test-<name>`, so offline tests need no configuration.
    Object baseObj = read(opts, "base");
    if (baseObj instanceof String && ((String) baseObj).indexOf('{') >= 0) {
      String base = (String) baseObj;
      Map<String, Object> vars = Helpers.toMapAny(server);

      Matcher m = SERVER_VAR.matcher(base);
      StringBuilder resolved = new StringBuilder();
      int at = 0;
      while (m.find()) {
        String name = m.group(1);
        Object raw = vars == null ? null : vars.get(name);
        String val = raw instanceof String ? (String) raw : "";

        if ("".equals(val)) {
          if (testmode) {
            val = "test-" + name;
          }
          else {
            throw new IllegalArgumentException(
                sdkname + ": the server variable '" + name + "' is required: "
                + "the API base URL is '" + base + "' - pass "
                + passed(Option.path("server.name"), "Map.of(\"" + name + "\", \"...\")")
                + " in the SDK options");
          }
        }

        resolved.append(base, at, m.start()).append(val);
        at = m.end();
      }
      resolved.append(base.substring(at));

      place(opts, Option.path("base"), resolved.toString());
    }

    // An active feature is one this SDK generates, or one an extend instance
    // carries (station's adopt path): the constructor can add no other.
    Map<String, Object> cfgFeature = Helpers.toMapAny(config.get("feature"));
    List<String> generated = new ArrayList<>();
    if (cfgFeature != null) {
      generated.addAll(cfgFeature.keySet());
    }
    Collections.sort(generated);
    {
      List<String> known = new ArrayList<>(generated);
      if (read(opts, "extend") instanceof List) {
        for (Object f : (List<Object>) read(opts, "extend")) {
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
        Object val = Option.walk(opts, String.valueOf(n));
        if (!(val instanceof String) || "".equals(val)) {
          missing.add(String.valueOf(n));
        }
      }
    }
    if (!missing.isEmpty() && !authSuppressed && !testmode && !secretsActive(opts)) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("auth_required",
          sdkname + ": the API requires a credential: set the " + String.join(" and ", missing)
          + " option" + (1 < missing.size() ? "s" : "") + ", or, for a client that calls only "
          + "endpoints needing no credential, pass " + passed(Option.path("auth"), "null")));
    }

    if (scheme != null && !authSuppressed) {
      place(opts, Option.path("auth.scheme"), scheme.get("name"));
      if ("hmac".equals(scheme.get("kind")) && !testmode
          && !Boolean.TRUE.equals(read(opts, "feature.hmac.active"))) {
        String which = generated.contains("hmac")
            ? "is not active: set " + Option.featurePath("hmac", "active") + ", or"
            : "is not in this SDK:";
        throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("hmac_inactive",
            sdkname + ": the auth scheme '" + scheme.get("name") + "' signs every request, "
            + "and the hmac feature that signs " + which + " choose another scheme with "
            + Option.path("auth.scheme")));
      }
    }

    // Resolve the feature add-order: an explicit list order (above) wins, and
    // the names it leaves out follow it test-first, then sorted, so the outcome
    // is deterministic and `test` is the base transport of a map. A feature
    // this SDK generates is placed too where its switch sits outside the map.
    {
      Map<String, Object> fmap = Helpers.toMapAny(opts.get("feature"));
      List<String> listed = new ArrayList<>(fmap == null ? List.of() : fmap.keySet());
      List<String> names = new ArrayList<>();
      for (String n : listed) {
        if (!featureorder.contains(n)) {
          names.add(n);
        }
      }
      for (String n : generated) {
        if (!listed.contains(n) && !featureorder.contains(n)
            && Boolean.TRUE.equals(read(opts, "feature." + n + ".active"))) {
          names.add(n);
        }
      }
      names.sort(null);
      List<String> rest = new ArrayList<>();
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
      // Station's transport wrap must sit immediately outside the base
      // transport, inside every other wrap, so map-form activation hoists it
      // to just after test - or first, when no test entry exists - where the
      // recording features see what goes on the wire.
      int si = rest.indexOf("station");
      if (0 <= si) {
        rest.remove(si);
        rest.add(rest.indexOf("test") + 1, "station");
      }
      featureorder.addAll(rest);
    }

    // Beside the options, not in them: optionsMap hands them to callers.
    ctx.cleancfg = cleancfg;

    // Again over the merged result: the config's own defaults can carry one.
    Clean.addSensitiveOptions(cleancfg, withoutClean(opts));

    // Last, once the options are final: each is read here, once, by its path.
    ctx.optable = Option.makeOptionTable(opts, featureorder, testmode,
        scheme == null || authSuppressed ? null : (Map<String, Object>) Struct.clone(scheme),
        Option.allowSet(read(opts, "allow.method")), Option.allowSet(read(opts, "allow.op")));

    return opts;
  }

  // A copy of the config's options with the primary's auth options replaced by
  // the scheme's, each at its option's path.
  private static Map<String, Object> schemeAuth(Map<String, Object> cfgopts,
      Map<String, Object> auth) {
    Map<String, Object> out = (Map<String, Object>) Struct.clone(cfgopts);
    place(out, Option.path("auth"), new LinkedHashMap<String, Object>());
    for (String key : SCHEME_AUTH) {
      Object val = auth.get(key);
      if (null == val) {
        remove(out, Option.path("auth." + key));
      }
      else {
        place(out, Option.path("auth." + key), val);
      }
    }
    return out;
  }

  // An option's value at its path in a map, by its id.
  private static Object read(Object map, String id) {
    return Option.walk(map, Option.path(id));
  }

  // The clean settings a map sets, by key.
  private static Map<String, Object> layer(Object map) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (String key : CLEAN) {
      Object val = read(map, "clean." + key);
      if (null != val) {
        out.put(key, val);
      }
    }
    return out;
  }

  private static void addSecrets(Map<String, Object> cleancfg, Map<String, Object> opts) {
    for (OptionEntry entry : SECRETS) {
      Clean.addSecret(cleancfg, Option.walk(opts, entry.path()));
    }
  }

  private static boolean suppressed(Map<String, Object> map, String path) {
    return Option.has(map, path) && null == Option.walk(map, path);
  }

  // A value as a caller passes it at a path: options.put("a", Map.of("b", value)).
  private static String passed(String path, String value) {
    String[] keys = path.split("\\.", -1);
    String inner = value;
    for (int i = keys.length - 1; 0 < i; i--) {
      inner = ("null".equals(inner) ? "Collections.singletonMap(\"" : "Map.of(\"")
          + keys[i] + "\", " + inner + ")";
    }
    return "options.put(\"" + keys[0] + "\", " + inner + ")";
  }

  // Sets a value at a path, making the maps on the way.
  private static void place(Map<String, Object> map, String path, Object value) {
    String[] keys = path.split("\\.", -1);
    Map<String, Object> node = map;
    for (int i = 0; i < keys.length - 1; i++) {
      Object next = node.get(keys[i]);
      if (!(next instanceof Map)) {
        next = new LinkedHashMap<String, Object>();
        node.put(keys[i], next);
      }
      node = (Map<String, Object>) next;
    }
    node.put(keys[keys.length - 1], value);
  }

  private static void remove(Map<String, Object> map, String path) {
    int dot = path.lastIndexOf('.');
    Object parent = dot < 0 ? map : Option.walk(map, path.substring(0, dot));
    if (parent instanceof Map) {
      ((Map<String, Object>) parent).remove(path.substring(dot + 1));
    }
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

  // The options without the clean settings, wherever the model places them.
  private static Map<String, Object> withoutClean(Map<String, Object> map) {
    Map<String, Object> out = without(map, "clean");
    for (String key : CLEAN) {
      out = withoutPath(out, Option.path("clean." + key));
    }
    return out;
  }

  // A copy without the value at a path, copying each map on the way.
  @SuppressWarnings("unchecked")
  private static Map<String, Object> withoutPath(Map<String, Object> map, String path) {
    int dot = path.indexOf('.');
    String key = dot < 0 ? path : path.substring(0, dot);
    Object val = map.get(key);
    if (!map.containsKey(key) || (dot >= 0 && !(val instanceof Map))) {
      return map;
    }
    Map<String, Object> out = new LinkedHashMap<>(map);
    if (dot < 0) {
      out.remove(key);
    } else {
      out.put(key, withoutPath((Map<String, Object>) val, path.substring(dot + 1)));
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
