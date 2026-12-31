package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Predicate;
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

  // The auth options a scheme sets, by the key after `auth.` in each option's id.
  private static final List<String> SCHEME_AUTH = List.of("prefix", "name");

  // A credential is one by its record, wherever the model moves it.
  private static final List<OptionEntry> SECRETS = Option.ENTRIES.stream()
      .filter((entry) -> entry.active() && entry.secret()).toList();

  // The options whose type the spec cannot default: lists and integers.
  private static final List<OptionEntry> TYPED = Option.ENTRIES.stream()
      .filter((entry) -> entry.active() && null != entry.dflt()).toList();

  // The options that hold the caller's own names.
  private static final List<String> NAMED = List.of("headers", "params", "server.variable");

  private static final Map<String, Object> CLEAN_DEFAULTS = Clean.cleanDefaults();

  private MakeOptions() {}

  // The secrets and station features supply the credential at the transport,
  // after the construction check and the auth step.
  static boolean secretsActive(Map<String, Object> options) {
    return Option.secretsActive(untabled(options));
  }

  // Whether the constructor turns a feature on, asked before there is a table.
  private static boolean featureActive(Map<String, Object> options, String name) {
    return Boolean.TRUE.equals(Option.featureOption(untabled(options), name, "active"));
  }

  private static Context untabled(Map<String, Object> options) {
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("options", options);
    return new Context(ctxmap, null);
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

  // The set the caller names, else the server in use's, else the first whose
  // every credential has a value, else the first.
  private record Chosen(Map<String, Object> set, String by) {}

  private static Chosen authSet(Context ctx, Map<String, Object> cleancfg,
      Map<String, Object> config, Map<String, Object> given, Map<String, Object> opts,
      Map<String, Object> cfgopts, String sdkname) {
    List<Map<String, Object>> sets = maps(config.get("sets"));
    if (Boolean.FALSE.equals(read(given, "auth.active")) || sets.isEmpty()) {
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
    Object name = filled(asked) ? asked : null == server ? null
        : null != server.get("set") ? server.get("set") : server.get("scheme");
    if (filled(name)) {
      return new Chosen(namedSet(ctx, cleancfg, sets, (String) name, sdkname), "name");
    }

    Predicate<Object> value = (id) -> {
      if (!(id instanceof String text)) {
        return false;
      }
      Object val = Option.walk(opts, Option.path(text));
      return filled(null != val ? val : Option.walk(cfgopts, Option.path(text)));
    };
    for (Map<String, Object> set : sets) {
      boolean met = true;
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        met = met && schemeMet(scheme, value);
      }
      if (met) {
        return new Chosen(set, "met");
      }
    }
    return new Chosen(sets.get(0), "first");
  }

  // A scheme has what it sends with: every slot's credential, or for a kind
  // that refreshes its token, the token or what refreshes it.
  private static boolean schemeMet(Map<String, Object> scheme, Predicate<Object> value) {
    Map<String, Object> slot = Helpers.toMapAny(scheme.get("slot"));
    if (null == slot) {
      slot = Map.of();
    }
    if ("client".equals(scheme.get("kind"))) {
      return value.test(slot.get("token"))
          || (value.test(slot.get("id")) && value.test(slot.get("secret")));
    }
    if ("refresh".equals(scheme.get("kind"))) {
      return value.test(slot.get("token")) || value.test(slot.get("refresh"));
    }
    for (Object id : slot.values()) {
      if (!value.test(id)) {
        return false;
      }
    }
    return true;
  }

  // A set by its name, its schemes' names joined by + in any order, else the
  // set a declared scheme, or a kind only one scheme has, is sent alone in.
  private static Map<String, Object> namedSet(Context ctx, Map<String, Object> cleancfg,
      List<Map<String, Object>> sets, String name, String sdkname) {
    for (Map<String, Object> set : sets) {
      if (setKey(name).equals(setKey(String.valueOf(set.get("name"))))) {
        return set;
      }
    }

    boolean declared = false;
    List<String> kinded = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        String sname = String.valueOf(scheme.get("name"));
        declared = declared || name.equals(sname);
        if (name.equals(scheme.get("kind")) && !kinded.contains(sname)) {
          kinded.add(sname);
        }
      }
    }
    String scheme = declared ? name : 1 == kinded.size() ? kinded.get(0) : null;

    if (null != scheme) {
      for (Map<String, Object> set : sets) {
        List<Map<String, Object>> schemes = Option.setSchemes(set);
        if (1 == schemes.size() && scheme.equals(schemes.get(0).get("name"))) {
          return set;
        }
      }
      List<String> sending = holding(sets, List.of(scheme));
      List<String> quoted = new ArrayList<>();
      for (String n : sending) {
        quoted.add("'" + n + "'");
      }
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("scheme_unknown",
          sdkname + ": no set sends the auth scheme '" + scheme + "' alone: name "
          + (1 == sending.size() ? "the set " : "one of the sets ") + String.join(", ", quoted)));
    }

    if (1 < kinded.size()) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("scheme_ambiguous",
          sdkname + ": the API declares " + kinded.size() + " '" + name
          + "' schemes: name one of " + String.join(", ", holding(sets, kinded))));
    }

    List<String> names = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      if (filled(set.get("name"))) {
        names.add((String) set.get("name"));
      }
    }
    throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("scheme_unknown",
        sdkname + ": no auth scheme is named '" + name + "': the API declares "
        + (names.isEmpty() ? "none" : String.join(", ", names))));
  }

  private static String setKey(String name) {
    List<String> parts = new ArrayList<>(List.of(name.split("\\+", -1)));
    parts.sort(null);
    return String.join("+", parts);
  }

  // The names of the sets holding any of the schemes named.
  private static List<String> holding(List<Map<String, Object>> sets, List<String> names) {
    List<String> out = new ArrayList<>();
    for (Map<String, Object> set : sets) {
      for (Map<String, Object> scheme : Option.setSchemes(set)) {
        if (names.contains(String.valueOf(scheme.get("name")))) {
          out.add(String.valueOf(set.get("name")));
          break;
        }
      }
    }
    return out;
  }

  private record Exchanged(Map<String, Object> config, Map<String, Object> cfgopts) {}

  // The chosen set's exchange in the feature's options, where the model's hold
  // the primary's. A key bound to an option of its own goes to that option. The
  // config is shared by every client, so the maps on the way are copied.
  private static Exchanged setExchange(Map<String, Object> config, Map<String, Object> cfgopts,
      Map<String, Object> set) {
    Map<String, Object> scheme = null;
    Map<String, Object> exchange = null;
    for (Map<String, Object> one : Option.setSchemes(set)) {
      if (one.get("exchange") instanceof Map) {
        scheme = one;
        exchange = (Map<String, Object>) one.get("exchange");
        break;
      }
    }
    Map<String, Object> feature = Helpers.toMapAny(config.get("feature"));
    Map<String, Object> secrets = null == feature ? null : Helpers.toMapAny(feature.get("secrets"));
    Map<String, Object> fopts = null == secrets ? null : Helpers.toMapAny(secrets.get("options"));
    if (null == exchange || null == fopts) {
      return new Exchanged(config, cfgopts);
    }
    String block = Option.featurePath("secrets", "exchange");
    Map<String, Object> own = new LinkedHashMap<>();
    Map<String, Object> placed = cfgopts;
    for (Map.Entry<String, Object> e : exchange.entrySet()) {
      String bound = "scope".equals(e.getKey()) ? Option.slotId(scheme, "scope") : null;
      String at = null != bound ? Option.path(bound)
          : Option.featurePath("secrets", "exchange." + e.getKey());
      if ((block + "." + e.getKey()).equals(at)) {
        own.put(e.getKey(), Struct.clone(e.getValue()));
      }
      else {
        if (placed == cfgopts) {
          placed = (Map<String, Object>) Struct.clone(cfgopts);
        }
        place(placed, at, Struct.clone(e.getValue()));
      }
    }
    Object beneath = Struct.clone(fopts.get("exchange"));
    Map<String, Object> options = new LinkedHashMap<>(fopts);
    options.put("exchange",
        overlay(beneath instanceof Map ? beneath : new LinkedHashMap<String, Object>(), own));
    Map<String, Object> nsecrets = new LinkedHashMap<>(secrets);
    nsecrets.put("options", options);
    Map<String, Object> nfeature = new LinkedHashMap<>(feature);
    nfeature.put("secrets", nsecrets);
    Map<String, Object> nconfig = new LinkedHashMap<>(config);
    nconfig.put("feature", nfeature);
    return new Exchanged(nconfig, placed);
  }

  // The strings a list holds.
  private static List<String> strings(Object list) {
    List<String> out = new ArrayList<>();
    if (list instanceof List<?> items) {
      for (Object item : items) {
        if (item instanceof String text) {
          out.add(text);
        }
      }
    }
    return out;
  }

  private static void refuseCircular(Context ctx, String sdkname, Object opts) {
    String at = Ring.at(opts);
    if (at != null) {
      throw ctx.makeError("options_invalid", sdkname + ": the " + at + " option is a circular reference");
    }
  }

  static Map<String, Object> makeOptions(Context ctx) {
    Map<String, Object> options = ctx.options;
    if (options == null) {
      options = new LinkedHashMap<>();
    }
    Map<String, Object> given = options;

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

    refuseCircular(ctx, sdkname, options);
    Map<String, Object> opts = (Map<String, Object>) Struct.clone(options);
    for (String id : NAMED) {
      Map<String, Object> names = Helpers.toMapAny(Plain.sentForm(Plain.nameMap(read(opts, id))));
      if (names != null) {
        place(opts, Option.path(id), names);
      }
    }
    refuseCircular(ctx, sdkname, opts);

    // Registered BEFORE validation, so refusing a mistyped credential is clean too.
    Map<String, Object> cleanopts = new LinkedHashMap<>(CLEAN_DEFAULTS);
    for (Map<String, Object> layer : List.of(cfgopts, opts)) {
      for (String key : Clean.SETTINGS) {
        Object val = read(layer, "clean." + key);
        if (null != val && Option.kindOf(val).equals(Option.kindOf(CLEAN_DEFAULTS.get(key)))) {
          cleanopts.put(key, val);
        }
      }
    }
    final Map<String, Object> cleancfg = Clean.makeCleanConfig(cleanopts);
    Clean.addSensitiveOptions(cleancfg, withoutClean(opts));
    for (Object values : Arrays.asList(read(cfgopts, "clean.values"), read(opts, "clean.values"))) {
      for (String raw : Clean.cleanValues(values)) {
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

    // Refused before validation: an option in a former form, at a former path,
    // or retired, naming what to set now.
    Option.Refusal refused = Option.refusedOption(opts);
    if (refused != null) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError(refused.code(),
          sdkname + ": the " + refused.at() + " option " + refused.text()));
    }

    // Either switch puts the client in test mode; the mock transport is on
    // unless the caller switched the feature off itself.
    Map<String, Object> cfgfeatures = Helpers.toMapAny(config.get("feature"));
    if (Boolean.TRUE.equals(read(opts, "test.active")) && cfgfeatures != null
        && cfgfeatures.get("test") != null
        && !Option.has(opts, Option.featurePath("test", "active"))) {
      place(opts, Option.featurePath("test", "active"), true);
    }

    // The chosen set's auth options and exchange sit beneath the caller's, as
    // the primary's do. A set of several schemes places each where the API
    // declares it.
    Chosen chosen = authSet(ctx, cleancfg, config, given, opts, cfgopts, sdkname);
    Map<String, Object> set = null == chosen ? null : chosen.set();
    if (null != set) {
      List<Map<String, Object>> schemes = Option.setSchemes(set);
      Map<String, Object> lone = 1 == schemes.size() ? schemes.get(0) : null;
      for (String key : null == lone ? SCHEME_AUTH : List.<String>of()) {
        Object val = read(given, "auth." + key);
        if (null != val && !"".equals(val)) {
          throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("set_placement",
              sdkname + ": the auth set '" + set.get("name") + "' places each of its schemes "
              + "where the API declares it, so it takes no " + Option.path("auth." + key) + " option"));
        }
      }
      Map<String, Object> declared = Helpers.toMapAny(config.get("feature"));
      if (null == lone && null != declared && null != declared.get("secrets")
          && filled(Option.walk(opts, Option.featurePath("secrets", "name")))) {
        throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("secrets_name",
            sdkname + ": the auth set '" + set.get("name") + "' asks the secrets feature for each "
            + "of its credentials by its option's id, so it takes no "
            + Option.featurePath("secrets", "name") + " option"));
      }
      if (null == lone || null != Helpers.toMapAny(lone.get("auth"))) {
        cfgopts = schemeAuth(cfgopts,
            null == lone ? new LinkedHashMap<>() : Helpers.toMapAny(lone.get("auth")));
      }
      Exchanged exchanged = setExchange(config, cfgopts, set);
      config = exchanged.config();
      cfgopts = exchanged.cfgopts();
    }

    Map<String, Object> fdefaults = featureDefaults(config.get("feature"), opts, cfgopts);
    if (fdefaults != null) {
      opts.put("feature", fdefaults);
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

    // Kept aside from validation; null is the SDK's own transport.
    Object sysFetch = read(opts, "system.fetch");

    // CLONE the config side: `config` is a process-wide singleton
    // (Config.sharedConfig), and the overlay writes into its base, so without
    // this one client's options would be inherited by every client after it.
    Object beneath = Struct.clone(cfgopts);
    // A header of the caller's replaces the default of its name in any case.
    if (read(beneath, "headers") instanceof Map<?, ?> defaults
        && read(opts, "headers") instanceof Map<?, ?> own) {
      PrepareHeaders.dropHeaders((Map<String, Object>) defaults,
          ((Map<String, Object>) own).entrySet().stream()
              .filter(e -> null != e.getValue()).map(Map.Entry::getKey).toList());
    }
    Map<String, Object> merged = (Map<String, Object>) overlay(beneath, opts);
    for (OptionEntry entry : TYPED) {
      if (!Option.has(merged, entry.path())) {
        place(merged, entry.path(), Struct.clone(entry.dflt()));
      }
    }
    addSecrets(cleancfg, merged);

    Object validated;
    try {
      validated = Struct.validate(merged, givenOptspec(optspec, merged));
    }
    catch (IllegalArgumentException err) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("options_invalid",
          String.valueOf(err.getMessage())));
    }
    opts = (Map<String, Object>) validated;

    if (sysFetch != null) {
      place(opts, Option.path("system.fetch"), sysFetch);
    }

    boolean authoff = Boolean.FALSE.equals(read(opts, "auth.active"));

    boolean testmode = Boolean.TRUE.equals(read(opts, "test.active"))
        || Boolean.TRUE.equals(read(opts, "feature.test.active"));

    OptionEntry unset = null;
    for (OptionEntry entry : testmode ? List.<OptionEntry>of() : Option.ENTRIES) {
      Object val = Option.walk(opts, entry.path());
      // A feature's option is required only where that feature is active.
      if (entry.required() && (null == val || "".equals(val))
          && (null == entry.feature() || featureActive(opts, entry.feature()))) {
        unset = entry;
        break;
      }
    }
    if (unset != null) {
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("option_required",
          sdkname + ": the " + unset.path() + " option is required"));
    }

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its variables' defaults, beneath the caller's.
    Object variables = read(opts, "server.variable");
    Object named = read(given, "server.name");
    if (named instanceof String) {
      Map<String, Object> found = null;
      List<String> names = new ArrayList<>();
      for (Map<String, Object> sm : maps(config.get("servers"))) {
        names.add(String.valueOf(sm.get("name")));
        if (found == null && named.equals(sm.get("name"))) {
          found = sm;
        }
      }
      if (found == null) {
        throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("server_unknown",
            sdkname + ": no server is named '" + named + "': the API declares "
            + (names.isEmpty() ? "none" : String.join(", ", names))));
      }
      if (!filled(read(given, "base"))) {
        place(opts, Option.path("base"), found.get("url"));
      }
      Object own = found.get("variables") instanceof Map
          ? Struct.clone(found.get("variables")) : new LinkedHashMap<String, Object>();
      variables = overlay(own, Struct.clone(Plain.sentForm(Plain.nameMap(read(given, "server.variable")))));
      place(opts, Option.path("server.variable"), variables);
    }

    // Every placeholder of a templated base URL must resolve to a non-empty
    // value, from the server's variables. In test mode a missing one is
    // `test-<name>`, so offline tests need no configuration.
    Object baseObj = read(opts, "base");
    if (baseObj instanceof String && ((String) baseObj).indexOf('{') >= 0) {
      String base = (String) baseObj;
      Map<String, Object> vars = Helpers.toMapAny(variables);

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
            throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("server_var_required",
                sdkname + ": the server variable '" + name + "' is required: "
                + "the API base URL is '" + base + "' \u2014 pass "
                + passed(Option.path("server.variable"), "{ " + name + ": '...' }")
                + " in the SDK options"));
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

    // Where the project requires its credential, a client is refused without
    // the chosen set's, unless auth is off, the client is in test mode, or the
    // secrets or station feature supplies it later. With none chosen, every set
    // is named.
    List<Map<String, Object>> required = new ArrayList<>();
    for (Map<String, Object> s : maps(config.get("sets"))) {
      if (!strings(s.get("credential")).isEmpty()) {
        required.add(s);
      }
    }
    List<String> credential = new ArrayList<>();
    if (null != set) {
      for (String id : strings(set.get("credential"))) {
        credential.add(Option.path(id));
      }
    }
    else {
      credential.addAll(strings(config.get("credential")));
    }
    List<String> missing = new ArrayList<>();
    for (String path : credential) {
      if (!filled(Option.walk(opts, path))) {
        missing.add(path);
      }
    }
    if (!missing.isEmpty() && !authoff && !testmode && !secretsActive(opts)) {
      String words;
      if (null != chosen && "first".equals(chosen.by()) && 1 < required.size()) {
        List<String> each = new ArrayList<>();
        for (Map<String, Object> s : required) {
          List<String> ids = new ArrayList<>();
          for (String id : strings(s.get("credential"))) {
            ids.add("`" + Option.path(id) + "`");
          }
          each.add(String.join(" and ", ids));
        }
        words = "set " + String.join(", or ", each);
      }
      else {
        words = "set the " + String.join(" and ", missing) + " option" + (1 < missing.size() ? "s" : "");
      }
      throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("auth_required",
          sdkname + ": the API requires a credential: " + words + ", or, for a client that calls "
          + "only endpoints needing no credential, set " + Option.path("auth.active") + " to false"));
    }

    if (null != set && !authoff) {
      place(opts, Option.path("auth.scheme"), set.get("name"));
      Map<String, Object> signs = null;
      for (Map<String, Object> s : Option.setSchemes(set)) {
        if ("hmac".equals(s.get("kind"))) {
          signs = s;
          break;
        }
      }
      if (!strings(set.get("credential")).isEmpty() && null != signs && !testmode
          && !Boolean.TRUE.equals(read(opts, "feature.hmac.active"))) {
        String which = generated.contains("hmac")
            ? "is not active: set " + Option.featurePath("hmac", "active") + ", or"
            : "is not in this SDK:";
        throw (SdkError) Clean.cleanWith(cleancfg, ctx.makeError("hmac_inactive",
            sdkname + ": the auth scheme '" + signs.get("name") + "' signs every request, "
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

    // Beside the options, not in them: options() hands them to callers.
    ctx.cleancfg = cleancfg;

    // Again over the merged result: the config's own defaults can carry one.
    Clean.addSensitiveOptions(cleancfg, withoutClean(opts));

    // Last, once the options are final: each is read here, once, by its path.
    Map<String, Object> server = new LinkedHashMap<>();
    server.put("base", filled(read(given, "base")));
    server.put("variable", Struct.clone(ownVariables(given)));
    ctx.optable = Option.makeOptionTable(opts, featureorder, testmode,
        set == null || authoff ? null : (Map<String, Object>) Struct.clone(set),
        Option.allowSet(read(opts, "allow.method")), Option.allowSet(read(opts, "allow.op")),
        server);

    return opts;
  }

  // A copy of the config's options with the primary's auth options replaced by
  // the scheme's, each at its option's path.
  private static Map<String, Object> schemeAuth(Map<String, Object> cfgopts,
      Map<String, Object> auth) {
    Map<String, Object> out = (Map<String, Object>) Struct.clone(cfgopts);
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

  // The caller's own variables, else the option's own default; never the base URL's.
  private static Object ownVariables(Map<String, Object> given) {
    Object own = read(given, "server.variable");
    OptionEntry entry = Option.OPTION.get("server.variable");
    return null == own && null != entry && entry.active() ? entry.dflt() : own;
  }

  // An option's value at its path in a map, by its id.
  private static Object read(Object map, String id) {
    return Option.walk(map, Option.path(id));
  }

  private static void addSecrets(Map<String, Object> cleancfg, Map<String, Object> opts) {
    for (OptionEntry entry : SECRETS) {
      Clean.addSecret(cleancfg, Option.walk(opts, entry.path()));
    }
  }

  // A value as a caller passes it at a path: `{ a: { b: value } }`.
  private static String passed(String path, String value) {
    String[] keys = path.split("\\.", -1);
    String out = value;
    for (int i = keys.length - 1; 0 <= i; i--) {
      out = "{ " + keys[i] + ": " + out + " }";
    }
    return out;
  }

  // The over values on base, which it changes: maps merge at every depth, and
  // anything else, a list among them, replaces what is beneath it.
  private static Object overlay(Object base, Object over) {
    if (!(base instanceof Map) || !(over instanceof Map)) {
      return null == over ? base : over;
    }
    Map<String, Object> bmap = (Map<String, Object>) base;
    for (Map.Entry<String, Object> e : ((Map<String, Object>) over).entrySet()) {
      bmap.put(e.getKey(), overlay(bmap.get(e.getKey()), e.getValue()));
    }
    return bmap;
  }

  // Sets a value at a path, making the maps absent on the way. A value on the
  // way that is not a map is left for validation to refuse.
  private static void place(Map<String, Object> map, String path, Object value) {
    String[] keys = path.split("\\.", -1);
    Map<String, Object> node = map;
    for (int i = 0; i < keys.length - 1; i++) {
      Object next = node.get(keys[i]);
      if (next == null) {
        next = new LinkedHashMap<String, Object>();
        node.put(keys[i], next);
      }
      else if (!(next instanceof Map)) {
        return;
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

  // Whether a feature starts: its switch may sit outside the feature map.
  private static boolean starts(String name, Map<String, Object> dflt,
      Map<String, Object> opts, Map<String, Object> cfgopts) {
    String path = Option.featurePath(name, "active");
    Object given = Option.walk(opts, path);
    if (given == null) {
      given = Option.walk(cfgopts, path);
    }
    return Boolean.TRUE.equals(given == null ? dflt.get("active") : given);
  }

  // The model's options for a feature sit beneath the caller's.
  @SuppressWarnings("unchecked")
  private static Map<String, Object> featureDefaults(Object cfgfeature,
      Map<String, Object> opts, Map<String, Object> cfgopts) {
    Object feature = opts.get("feature");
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
      if (dflt == null || (given == null && !starts(e.getKey(), dflt, opts, cfgopts))
          || (given != null && !(given instanceof Map))) {
        continue;
      }
      out.put(e.getKey(), overlay(Struct.clone(dflt), given));
    }
    return out;
  }

  // The options without the clean settings, wherever the model places them.
  private static Map<String, Object> withoutClean(Map<String, Object> map) {
    Map<String, Object> out = without(map, "clean");
    for (String key : Clean.SETTINGS) {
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
