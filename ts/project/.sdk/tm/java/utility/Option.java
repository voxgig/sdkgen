package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.function.Function;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.Schema;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.utility.struct.Struct;

/** A client's options, read through the table make-options builds. */
@SuppressWarnings({"unchecked"})
public final class Option {

  private Option() {}

  public static final Map<String, OptionEntry> OPTION = Schema.option();

  // Each option in slot order, then what make-options derives, in the slots after.
  static final List<OptionEntry> ENTRIES = sorted();
  private static final int SIZE = ENTRIES.size();

  /** A value make-options derives, in a slot after the options. */
  public record Slot(int slot, Function<Object, Object> derive) {}

  /** What make-options derives, each in its own slot. */
  public static final class Derived {
    public final Slot featureorder = new Slot(SIZE, null);
    public final Slot testmode = new Slot(SIZE + 1, null);
    public final Slot set = new Slot(SIZE + 2, null);
    public final Slot allowmethod = new Slot(SIZE + 3,
        (options) -> allowSet(given(options, OPTION.get("allow.method"))));
    public final Slot allowop = new Slot(SIZE + 4,
        (options) -> allowSet(given(options, OPTION.get("allow.op"))));
    // A base the caller gave wins over a point's servers; its variables fill theirs.
    public final Slot server = new Slot(SIZE + 5, (options) -> {
      Map<String, Object> derived = new LinkedHashMap<>();
      derived.put("base", true);
      derived.put("variable", given(options, OPTION.get("server.variable")));
      return derived;
    });

    private Derived() {}
  }

  public static final Derived DERIVED = new Derived();

  // The slot carrying a kind's credential: Basic's `user`, a signing key's `id`,
  // the token of a kind that refreshes its token.
  private static final Map<String, String> CREDENTIAL_SLOT = Map.of("apikey", "key",
      "bearer", "token", "basic", "user", "hmac", "id", "client", "token", "refresh", "token");

  // Each feature's options by the key its source reads.
  private static final Map<String, Map<String, OptionEntry>> FEATURE = new LinkedHashMap<>();

  // The active options by the path a caller sets them at.
  private static final Map<String, OptionEntry> AT = new LinkedHashMap<>();

  static {
    for (OptionEntry entry : ENTRIES) {
      if (null != entry.feature() && null != entry.key()) {
        FEATURE.computeIfAbsent(entry.feature(), (name) -> new LinkedHashMap<>())
            .put(entry.key(), entry);
      }
      if (entry.active()) {
        AT.put(entry.path(), entry);
      }
    }
  }

  private static List<OptionEntry> sorted() {
    List<OptionEntry> out = new ArrayList<>(OPTION.values());
    out.sort(Comparator.comparingInt(OptionEntry::slot));
    return List.copyOf(out);
  }

  /** The path a caller sets an option at, by its id. */
  public static String path(String id) {
    OptionEntry entry = OPTION.get(id);
    return null == entry ? id : entry.path();
  }

  /** An option's value, from the table the client's context carries. */
  public static Object option(Context ctx, OptionEntry entry) {
    if (null == entry) {
      return null;
    }
    return null != ctx && null != ctx.optable ? ctx.optable[entry.slot()]
        : untabled(ctx, entry.slot(), entry, null);
  }

  /** A value make-options derives, from the same table. */
  public static Object option(Context ctx, Slot slot) {
    return null != ctx && null != ctx.optable ? ctx.optable[slot.slot()]
        : untabled(ctx, slot.slot(), null, slot.derive());
  }

  // A context built by hand has no table: its options map is read as
  // make-options would read it, else its client's table, else its client's options.
  private static Object untabled(Context ctx, int slot, OptionEntry entry,
      Function<Object, Object> derive) {
    SdkClient client = null == ctx ? null : ctx.client;
    Context root = null == client ? null : client.getRootCtx();
    if ((null == ctx || null == ctx.options) && null != root && null != root.optable) {
      return root.optable[slot];
    }
    Object options = null != ctx && null != ctx.options ? ctx.options
        : null == client ? null : client.options();
    return null != derive ? derive.apply(options) : null == entry ? null
        : !entry.active() ? Struct.clone(entry.dflt()) : given(options, entry);
  }

  // The value at an option's path, else the default make-options fills there.
  private static Object given(Object options, OptionEntry entry) {
    if (null == entry || null == entry.path()) {
      return null;
    }
    return !has(options, entry.path()) && entry.active() ? Struct.clone(entry.dflt())
        : walk(options, entry.path());
  }

  public static Object configOption(Context ctx, OptionEntry entry) {
    return null == ctx || null == ctx.config || null == entry ? null
        : walk(ctx.config.get("options"), entry.path());
  }

  /** The option a caller sets at a path, as the config's {@code needs} names it. */
  public static Object optionAt(Context ctx, String path) {
    return option(ctx, AT.get(path));
  }

  /**
   * A feature's option by the key its source reads. The feature need not be
   * in this SDK: one supplied by {@code extend} has only its place in the
   * feature map.
   */
  public static Object featureOption(Context ctx, String name, String key) {
    Map<String, OptionEntry> own = FEATURE.get(name);
    OptionEntry entry = null == own ? null : own.get(key);
    if (null != entry) {
      return option(ctx, entry);
    }
    Object fmap = option(ctx, OPTION.get("feature"));
    Object fopts = fmap instanceof Map ? ((Map<String, Object>) fmap).get(name) : null;
    return fopts instanceof Map ? ((Map<String, Object>) fopts).get(key) : null;
  }

  public static String featurePath(String name, String key) {
    Map<String, OptionEntry> own = FEATURE.get(name);
    OptionEntry entry = null == own ? null : own.get(key);
    return null != entry ? entry.path() : path("feature") + "." + name + "." + key;
  }

  /** One predicate for the constructor's credential check and the mark a call carries. */
  public static boolean secretsActive(Context ctx) {
    return Boolean.TRUE.equals(featureOption(ctx, "secrets", "active"))
        || Boolean.TRUE.equals(featureOption(ctx, "station", "active"));
  }

  /** A feature's options by the keys its source reads, a dotted key as a member. */
  public static Map<String, Object> featureOptions(Context ctx, String name) {
    Object fmap = option(ctx, OPTION.get("feature"));
    Object set = fmap instanceof Map ? ((Map<String, Object>) fmap).get(name) : null;
    Map<String, Object> out = set instanceof Map
        ? new LinkedHashMap<>((Map<String, Object>) set) : new LinkedHashMap<>();
    Map<String, OptionEntry> own = FEATURE.get(name);
    if (null != own) {
      String prefix = path("feature") + "." + name + ".";
      // Every path a key replaces goes before any key is placed: a key may be another's path.
      for (Map.Entry<String, OptionEntry> e : own.entrySet()) {
        String at = e.getValue().path();
        if (at.startsWith(prefix) && !at.equals(prefix + e.getKey())) {
          out = without(out, List.of(at.substring(prefix.length()).split("\\.", -1)));
        }
      }
      for (Map.Entry<String, OptionEntry> e : own.entrySet()) {
        Object val = option(ctx, e.getValue());
        if (null != val) {
          out = within(out, List.of(e.getKey().split("\\.", -1)), val);
        }
      }
    }
    return out;
  }

  // A copy of a map without the value at a path, and without a map that held only it.
  private static Map<String, Object> without(Map<String, Object> map, List<String> keys) {
    String key = keys.get(0);
    if (!map.containsKey(key)) {
      return map;
    }
    Map<String, Object> out = new LinkedHashMap<>(map);
    if (1 == keys.size()) {
      out.remove(key);
      return out;
    }
    if (!(map.get(key) instanceof Map)) {
      return map;
    }
    Map<String, Object> rest = without((Map<String, Object>) map.get(key), keys.subList(1, keys.size()));
    if (rest.isEmpty()) {
      out.remove(key);
    }
    else {
      out.put(key, rest);
    }
    return out;
  }

  // A copy of a map with a value at a path, making the maps on the way.
  private static Map<String, Object> within(Map<String, Object> map, List<String> keys, Object val) {
    Map<String, Object> out = new LinkedHashMap<>(map);
    String key = keys.get(0);
    if (1 == keys.size()) {
      out.put(key, val);
    }
    else {
      Object inner = out.get(key);
      out.put(key, within(inner instanceof Map ? (Map<String, Object>) inner : new LinkedHashMap<>(),
          keys.subList(1, keys.size()), val));
    }
    return out;
  }

  // Each option read once at its path, or its default where it is off, then the derived values.
  static Object[] makeOptionTable(Map<String, Object> opts, List<String> featureorder,
      boolean testmode, Map<String, Object> set, Set<String> allowmethod,
      Set<String> allowop, Map<String, Object> server) {
    Object[] table = new Object[SIZE + 6];
    for (OptionEntry entry : ENTRIES) {
      table[entry.slot()] = entry.active() ? walk(opts, entry.path()) : Struct.clone(entry.dflt());
    }
    table[DERIVED.featureorder.slot()] = featureorder;
    table[DERIVED.testmode.slot()] = testmode;
    table[DERIVED.set.slot()] = set;
    table[DERIVED.allowmethod.slot()] = allowmethod;
    table[DERIVED.allowop.slot()] = allowop;
    table[DERIVED.server.slot()] = server;
    return table;
  }

  /** A refusal's code, the path, and the words that follow it. */
  record Refusal(String code, String at, String text) {}

  // The refusal for the deepest path a caller set in a former form or path, or
  // at all where retired or unused, the first in slot order of paths as deep.
  // A former path an active option lists has moved, whoever else lists it.
  static Refusal refusedOption(Map<String, Object> opts) {
    Refusal refused = null;
    for (OptionEntry entry : ENTRIES) {
      OptionEntry.Earlier earlier = entry.earlier();
      if (null != earlier && deeper(refused, earlier.at()) && has(opts, earlier.at())
          && former(walk(opts, earlier.at()), earlier.at(), earlier.from())) {
        refused = new Refusal(earlier.code(), earlier.at(), earlier.text());
      }
      for (String at : entry.active() ? entry.was() : List.<String>of()) {
        if (deeper(refused, at) && has(opts, at)) {
          refused = new Refusal("option_moved", at, "has moved: set " + movedTo(at) + " instead");
        }
      }
      if (null != entry.retired() && deeper(refused, entry.path()) && has(opts, entry.path())) {
        refused = new Refusal("option_retired", entry.path(), "is retired: " + entry.retired());
      }
      if (null != entry.unused()) {
        List<String> paths = new ArrayList<>(List.of(entry.path()));
        paths.addAll(entry.was());
        for (String at : paths) {
          if (deeper(refused, at) && has(opts, at) && "".equals(movedTo(at))) {
            refused = new Refusal("option_unused", at, "is not used: " + entry.unused());
          }
        }
      }
    }
    return refused;
  }

  private static boolean deeper(Refusal refused, String at) {
    return null == refused || depth(refused.at()) < depth(at);
  }

  private static int depth(String path) {
    return path.split("\\.", -1).length;
  }

  // A value of the kind an option's former form took. A map where the options
  // now sit beneath the same path is the former form only with a key of its own.
  private static boolean former(Object val, String at, String from) {
    if (!kindOf(val).equals(from)) {
      return false;
    }
    if (!"map".equals(from)) {
      return true;
    }
    Set<String> keys = new LinkedHashSet<>();
    for (OptionEntry entry : ENTRIES) {
      if (entry.active() && entry.path().startsWith(at + ".")) {
        keys.add(entry.path().substring(at.length() + 1).split("\\.", -1)[0]);
      }
    }
    if (keys.isEmpty()) {
      return true;
    }
    for (Object key : ((Map<?, ?>) val).keySet()) {
      if (!keys.contains(String.valueOf(key))) {
        return true;
      }
    }
    return false;
  }

  // Where an option set at a former path is set now: each option that names it.
  private static String movedTo(String at) {
    List<String> paths = new ArrayList<>();
    for (OptionEntry entry : ENTRIES) {
      if (entry.active() && entry.was().contains(at)) {
        paths.add(entry.path());
      }
    }
    paths.sort(null);
    return String.join(" or ", paths);
  }

  /** A value's kind as the table's former forms name it. */
  public static String kindOf(Object val) {
    return null == val ? "null" : val instanceof List ? "list" : val instanceof Map ? "map"
        : val instanceof String ? "string" : val instanceof Number ? "number"
        : val instanceof Boolean ? "boolean" : "other";
  }

  /** The client's set of schemes, none where auth is off; {@code declaredSet} either way. */
  public static Map<String, Object> authSet(Context ctx) {
    if (Boolean.FALSE.equals(option(ctx, OPTION.get("auth.active")))) {
      return null;
    }
    return declaredSet(ctx);
  }

  public static Map<String, Object> declaredSet(Context ctx) {
    Object set = option(ctx, DERIVED.set);
    if (set instanceof Map) {
      return (Map<String, Object>) set;
    }
    Object sets = null == ctx || null == ctx.config ? null : ctx.config.get("sets");
    return sets instanceof List<?> list && !list.isEmpty() && list.get(0) instanceof Map
        ? (Map<String, Object>) list.get(0) : null;
  }

  /** A set's schemes, in order. */
  public static List<Map<String, Object>> setSchemes(Map<String, Object> set) {
    List<Map<String, Object>> out = new ArrayList<>();
    Object list = null == set ? null : set.get("scheme");
    if (list instanceof List<?> items) {
      for (Object item : items) {
        if (item instanceof Map) {
          out.add((Map<String, Object>) item);
        }
      }
    }
    return out;
  }

  /** A credential's value: what the secrets feature resolved, else the option's. */
  public static Object heldOption(Context ctx, String id) {
    if (null == id) {
      return null;
    }
    SdkClient client = null == ctx ? null : ctx.client;
    // Read by name: the secrets feature is trimmed from an SDK without it.
    for (Feature f : null == client || null == client.features ? List.<Feature>of() : client.features) {
      if ("secrets".equals(f.getName())) {
        try {
          Object held = f.getClass().getMethod("credential", String.class).invoke(f, id);
          if (held instanceof String text && !text.isEmpty()) {
            return text;
          }
        }
        catch (ReflectiveOperationException e) {
          // A secrets feature of the project's own, with no such reader, holds none.
        }
      }
    }
    return option(ctx, OPTION.get(id));
  }

  // Unused here, kept for a project's own code: the set's first scheme, a slot's option.
  public static Map<String, Object> authScheme(Context ctx) {
    if (Boolean.FALSE.equals(option(ctx, OPTION.get("auth.active")))) {
      return null;
    }
    return declaredScheme(ctx);
  }

  public static Map<String, Object> declaredScheme(Context ctx) {
    List<Map<String, Object>> schemes = setSchemes(declaredSet(ctx));
    if (schemes.isEmpty()) {
      return null;
    }
    Object declared = null == ctx || null == ctx.config ? null : ctx.config.get("schemes");
    if (declared instanceof List<?> list) {
      for (Object item : list) {
        if (item instanceof Map<?, ?> scheme && Objects.equals(schemes.get(0).get("name"), scheme.get("name"))) {
          return (Map<String, Object>) scheme;
        }
      }
    }
    return schemes.get(0);
  }

  /** The id of the option a slot of a scheme reads; the credential's slot where slot is null. */
  public static String slotId(Map<String, Object> scheme, String slot) {
    if (null == scheme) {
      return null;
    }
    String key = null != slot ? slot : CREDENTIAL_SLOT.get(String.valueOf(scheme.get("kind")));
    Object slots = scheme.get("slot");
    Object id = null == key || !(slots instanceof Map) ? null : ((Map<String, Object>) slots).get(key);
    return id instanceof String s ? s : null;
  }

  public static Object slotOption(Context ctx, Map<String, Object> scheme, String slot) {
    String id = slotId(scheme, slot);
    return null == id ? null : option(ctx, OPTION.get(id));
  }

  // Whether a path is set, to null as well, which a read alone cannot tell from absent.
  static boolean has(Object map, String path) {
    int dot = path.lastIndexOf('.');
    Object parent = dot < 0 ? map : walk(map, path.substring(0, dot));
    return parent instanceof Map && ((Map<String, Object>) parent).containsKey(path.substring(dot + 1));
  }

  /** The names an allow option lists, upper-cased. */
  public static Set<String> allowSet(Object list) {
    Set<String> out = new LinkedHashSet<>();
    if (list instanceof List<?> names) {
      for (Object name : names) {
        String upper = name instanceof String s ? s.trim().toUpperCase(Locale.ROOT) : "";
        if (!upper.isEmpty()) {
          out.add(upper);
        }
      }
    }
    return out;
  }

  /** An allow option as a message quotes it: the names, comma-joined. */
  public static String allowText(Object list) {
    if (!(list instanceof List<?> names)) {
      return String.valueOf(list);
    }
    List<String> out = new ArrayList<>();
    for (Object name : names) {
      out.add(String.valueOf(name));
    }
    return String.join(",", out);
  }

  public static boolean allows(Object set, Object item) {
    return item instanceof String s && set instanceof Set
        && ((Set<String>) set).contains(s.toUpperCase(Locale.ROOT));
  }

  /** A value at a dotted path through nested maps; null where any step is not a map. */
  public static Object walk(Object map, String path) {
    Object node = map;
    for (String key : path.split("\\.", -1)) {
      if (!(node instanceof Map)) {
        return null;
      }
      node = ((Map<String, Object>) node).get(key);
    }
    return node;
  }
}
