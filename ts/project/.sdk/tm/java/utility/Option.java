package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.function.Function;

import JAVAPACKAGE.core.Context;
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
    public final Slot scheme = new Slot(SIZE + 2, null);
    public final Slot allowmethod = new Slot(SIZE + 3,
        (options) -> allowSet(walk(options, path("allow.method"))));
    public final Slot allowop = new Slot(SIZE + 4,
        (options) -> allowSet(walk(options, path("allow.op"))));

    private Derived() {}
  }

  public static final Derived DERIVED = new Derived();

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
        : null == client ? null : client.optionsMap();
    return null != derive ? derive.apply(options) : null == entry ? null
        : !entry.active() ? Struct.clone(entry.dflt()) : walk(options, entry.path());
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
    return Boolean.TRUE.equals(featureOption(ctx, "secrets", "active"));
  }

  /** A feature's options in the shape its own model declares, wherever a project sets them. */
  public static Map<String, Object> featureOptions(Context ctx, String name) {
    Object fmap = option(ctx, OPTION.get("feature"));
    Object given = fmap instanceof Map ? ((Map<String, Object>) fmap).get(name) : null;
    Map<String, Object> out = given instanceof Map
        ? new LinkedHashMap<>((Map<String, Object>) given) : new LinkedHashMap<>();
    Map<String, OptionEntry> own = FEATURE.get(name);
    if (null != own) {
      String prefix = path("feature") + "." + name + ".";
      // Every moved key goes before any is restored, since options may swap paths.
      for (Map.Entry<String, OptionEntry> e : own.entrySet()) {
        String at = e.getValue().path();
        if (at.startsWith(prefix) && !at.equals(prefix + e.getKey())) {
          out.remove(at.substring(prefix.length()).split("\\.")[0]);
        }
      }
      for (Map.Entry<String, OptionEntry> e : own.entrySet()) {
        Object val = option(ctx, e.getValue());
        if (null != val) {
          out.put(e.getKey(), val);
        }
      }
    }
    return out;
  }

  // Each option read once at its path, or its default where it is off, then the derived values.
  static Object[] makeOptionTable(Map<String, Object> opts, List<String> featureorder,
      boolean testmode, Map<String, Object> scheme, Set<String> allowmethod,
      Set<String> allowop) {
    Object[] table = new Object[SIZE + 5];
    for (OptionEntry entry : ENTRIES) {
      table[entry.slot()] = entry.active() ? walk(opts, entry.path()) : Struct.clone(entry.dflt());
    }
    table[DERIVED.featureorder.slot()] = featureorder;
    table[DERIVED.testmode.slot()] = testmode;
    table[DERIVED.scheme.slot()] = scheme;
    table[DERIVED.allowmethod.slot()] = allowmethod;
    table[DERIVED.allowop.slot()] = allowop;
    return table;
  }

  record Refused(OptionEntry entry, String at, boolean moved) {}

  // Where a caller set a moved or retired option: the first, by id.
  static Refused refusedOption(Map<String, Object> opts) {
    for (OptionEntry entry : ENTRIES) {
      for (String at : entry.was()) {
        if (has(opts, at)) {
          return new Refused(entry, at, true);
        }
      }
      if (null != entry.retired() && has(opts, entry.path())) {
        return new Refused(entry, entry.path(), false);
      }
    }
    return null;
  }

  // Whether a path is set, to null as well, which a read alone cannot tell from absent.
  static boolean has(Object map, String path) {
    int dot = path.lastIndexOf('.');
    Object parent = dot < 0 ? map : walk(map, path.substring(0, dot));
    return parent instanceof Map && ((Map<String, Object>) parent).containsKey(path.substring(dot + 1));
  }

  /** The names a comma-separated allow option lists, upper-cased. */
  public static Set<String> allowSet(Object list) {
    Set<String> out = new LinkedHashSet<>();
    if (list instanceof String names) {
      for (String name : names.split(",", -1)) {
        String upper = name.trim().toUpperCase(Locale.ROOT);
        if (!upper.isEmpty()) {
          out.add(upper);
        }
      }
    }
    return out;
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
