package KOTLINPACKAGE.utility

import java.util.Locale

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.OptionEntry
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.utility.struct.Struct

/** A client's options, read through the table make-options builds. */
@Suppress("UNCHECKED_CAST")
object Option {

  val OPTION: Map<String, OptionEntry> = Schema.option

  // Each option in slot order, then what make-options derives, in the slots after.
  internal val ENTRIES: List<OptionEntry> = OPTION.values.sortedBy { it.slot }
  private val SIZE = ENTRIES.size

  /** A value make-options derives, in a slot after the options. */
  class Slot(val slot: Int, val derive: ((Any?) -> Any?)? = null)

  /** What make-options derives, each in its own slot. */
  class Derived internal constructor(size: Int) {
    val featureorder = Slot(size)
    val testmode = Slot(size + 1)
    val scheme = Slot(size + 2)
    val allowmethod = Slot(size + 3) { options -> allowSet(walk(options, path("allow.method"))) }
    val allowop = Slot(size + 4) { options -> allowSet(walk(options, path("allow.op"))) }
  }

  val DERIVED = Derived(SIZE)

  // Each feature's options by the key its source reads.
  private val FEATURE: Map<String, Map<String, OptionEntry>> =
    linkedMapOf<String, MutableMap<String, OptionEntry>>().also { out ->
      for (entry in ENTRIES) {
        if (entry.feature != null && entry.key != null) {
          out.getOrPut(entry.feature) { linkedMapOf() }[entry.key] = entry
        }
      }
    }

  // The active options by the path a caller sets them at.
  private val AT: Map<String, OptionEntry> = ENTRIES.filter { it.active }.associateBy { it.path }

  /** The path a caller sets an option at, by its id. */
  fun path(id: String): String = OPTION[id]?.path ?: id

  /** An option's value, from the table the client's context carries. */
  fun option(ctx: Context?, entry: OptionEntry?): Any? {
    if (entry == null) {
      return null
    }
    val table = ctx?.optable
    return if (table != null) table[entry.slot] else untabled(ctx, entry.slot, entry, null)
  }

  /** A value make-options derives, from the same table. */
  fun option(ctx: Context?, slot: Slot): Any? {
    val table = ctx?.optable
    return if (table != null) table[slot.slot] else untabled(ctx, slot.slot, null, slot.derive)
  }

  // A context built by hand has no table: its options map is read as
  // make-options would read it, else its client's table, else its client's options.
  private fun untabled(ctx: Context?, slot: Int, entry: OptionEntry?, derive: ((Any?) -> Any?)?): Any? {
    val client = ctx?.client
    val roottable = client?.getRootCtx()?.optable
    if (ctx?.options == null && roottable != null) {
      return roottable[slot]
    }
    val options: Any? = ctx?.options ?: client?.optionsMap()
    return when {
      derive != null -> derive(options)
      entry == null -> null
      !entry.active -> Struct.clone(entry.default)
      else -> walk(options, entry.path)
    }
  }

  fun configOption(ctx: Context?, entry: OptionEntry?): Any? =
    if (entry == null) null else walk(ctx?.config?.get("options"), entry.path)

  /** The option a caller sets at a path, as the config's `needs` names it. */
  fun optionAt(ctx: Context?, path: String): Any? = option(ctx, AT[path])

  /**
   * A feature's option by the key its source reads. The feature need not be
   * in this SDK: one supplied by `extend` has only its place in the feature map.
   */
  fun featureOption(ctx: Context?, name: String, key: String): Any? {
    val entry = FEATURE[name]?.get(key)
    if (entry != null) {
      return option(ctx, entry)
    }
    val fopts = (option(ctx, OPTION["feature"]) as? Map<*, *>)?.get(name)
    return (fopts as? Map<*, *>)?.get(key)
  }

  fun featurePath(name: String, key: String): String =
    FEATURE[name]?.get(key)?.path ?: (path("feature") + "." + name + "." + key)

  /** One predicate for the constructor's credential check and the mark a call carries. */
  fun secretsActive(ctx: Context?): Boolean = true == featureOption(ctx, "secrets", "active")

  /** A feature's options in the shape its own model declares, wherever a project sets them. */
  fun featureOptions(ctx: Context?, name: String): MutableMap<String, Any?> {
    val given = (option(ctx, OPTION["feature"]) as? Map<*, *>)?.get(name)
    val out: MutableMap<String, Any?> =
      if (given is Map<*, *>) LinkedHashMap(given as Map<String, Any?>) else linkedMapOf()
    val own = FEATURE[name]
    if (own != null) {
      val prefix = path("feature") + "." + name + "."
      // Every moved key goes before any is restored, since options may swap paths.
      for ((key, entry) in own) {
        val at = entry.path
        if (at.startsWith(prefix) && at != prefix + key) {
          out.remove(at.substring(prefix.length).split(".")[0])
        }
      }
      for ((key, entry) in own) {
        val value = option(ctx, entry)
        if (value != null) {
          out[key] = value
        }
      }
    }
    return out
  }

  // Each option read once at its path, or its default where it is off, then the derived values.
  internal fun makeOptionTable(
    opts: Map<String, Any?>,
    featureorder: List<String>,
    testmode: Boolean,
    scheme: Map<String, Any?>?,
    allowmethod: Set<String>,
    allowop: Set<String>,
  ): Array<Any?> {
    val table = arrayOfNulls<Any?>(SIZE + 5)
    for (entry in ENTRIES) {
      table[entry.slot] = if (entry.active) walk(opts, entry.path) else Struct.clone(entry.default)
    }
    table[DERIVED.featureorder.slot] = featureorder
    table[DERIVED.testmode.slot] = testmode
    table[DERIVED.scheme.slot] = scheme
    table[DERIVED.allowmethod.slot] = allowmethod
    table[DERIVED.allowop.slot] = allowop
    return table
  }

  internal class Refused(val entry: OptionEntry, val at: String, val moved: Boolean)

  // Where a caller set a moved or retired option: the first, by id.
  internal fun refusedOption(opts: Map<String, Any?>): Refused? {
    for (entry in ENTRIES) {
      for (at in entry.was) {
        if (has(opts, at)) {
          return Refused(entry, at, true)
        }
      }
      if (entry.retired != null && has(opts, entry.path)) {
        return Refused(entry, entry.path, false)
      }
    }
    return null
  }

  // Whether a path is set, to null as well, which a read alone cannot tell from absent.
  internal fun has(map: Any?, path: String): Boolean {
    val dot = path.lastIndexOf('.')
    val parent = if (dot < 0) map else walk(map, path.substring(0, dot))
    return parent is Map<*, *> && parent.containsKey(path.substring(dot + 1))
  }

  /** The names a comma-separated allow option lists, upper-cased. */
  fun allowSet(list: Any?): Set<String> {
    val out = linkedSetOf<String>()
    if (list is String) {
      for (name in list.split(",")) {
        val upper = name.trim().uppercase(Locale.ROOT)
        if (upper.isNotEmpty()) {
          out.add(upper)
        }
      }
    }
    return out
  }

  fun allows(set: Any?, item: Any?): Boolean =
    item is String && set is Set<*> && set.contains(item.uppercase(Locale.ROOT))

  /** A value at a dotted path through nested maps; null where any step is not a map. */
  fun walk(map: Any?, path: String): Any? {
    var node = map
    for (key in path.split(".")) {
      if (node !is Map<*, *>) {
        return null
      }
      node = node[key]
    }
    return node
  }
}
