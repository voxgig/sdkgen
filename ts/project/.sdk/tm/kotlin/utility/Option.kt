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
    val set = Slot(size + 2)
    val allowmethod = Slot(size + 3) { options -> allowSet(given(options, OPTION["allow.method"])) }
    val allowop = Slot(size + 4) { options -> allowSet(given(options, OPTION["allow.op"])) }
    // A base the caller gave wins over a point's servers; its variables fill theirs.
    val server = Slot(size + 5) { options ->
      linkedMapOf<String, Any?>("base" to true, "variable" to given(options, OPTION["server.variable"]))
    }
  }

  val DERIVED = Derived(SIZE)

  // The slot of a scheme's kind that carries its credential. Basic's password
  // is its `pass` slot, and a signing key's secret its `secret` slot.
  private val CREDENTIAL_SLOT = mapOf(
    "apikey" to "key", "bearer" to "token", "basic" to "user", "hmac" to "id",
    "client" to "token", "refresh" to "token",
  )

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
    val options: Any? = ctx?.options ?: client?.options()
    return when {
      derive != null -> derive(options)
      entry == null -> null
      !entry.active -> Struct.clone(entry.default)
      else -> given(options, entry)
    }
  }

  // The value at an option's path, else the default make-options fills there.
  private fun given(options: Any?, entry: OptionEntry?): Any? {
    if (entry == null) {
      return null
    }
    val value = walk(options, entry.path)
    return if (value == null && entry.active) Struct.clone(entry.default) else value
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
  fun secretsActive(ctx: Context?): Boolean =
    true == featureOption(ctx, "secrets", "active") || true == featureOption(ctx, "station", "active")

  /**
   * A feature's options by the keys its source reads, a dotted key as a map
   * member, wherever the records place them.
   */
  fun featureOptions(ctx: Context?, name: String): MutableMap<String, Any?> {
    val set = (option(ctx, OPTION["feature"]) as? Map<*, *>)?.get(name)
    var out: Map<String, Any?> = if (set is Map<*, *>) set as Map<String, Any?> else linkedMapOf()
    val own = FEATURE[name]
    if (own != null) {
      val prefix = path("feature") + "." + name + "."
      // Every path a key replaces goes before any key is placed: a key may be another's path.
      for ((key, entry) in own) {
        val at = entry.path
        if (at.startsWith(prefix) && at != prefix + key) {
          out = without(out, at.substring(prefix.length).split("."))
        }
      }
      for ((key, entry) in own) {
        val value = option(ctx, entry)
        if (value != null) {
          out = within(out, key.split("."), value)
        }
      }
    }
    return LinkedHashMap(out)
  }

  // A copy of a map without the value at a path, and without a map that held only it.
  private fun without(map: Map<String, Any?>, keys: List<String>): Map<String, Any?> {
    val key = keys[0]
    if (!map.containsKey(key)) {
      return map
    }
    val out = LinkedHashMap(map)
    val inner = map[key]
    if (1 == keys.size) {
      out.remove(key)
    } else if (inner is Map<*, *>) {
      val rest = without(inner as Map<String, Any?>, keys.drop(1))
      if (rest.isEmpty()) out.remove(key) else out[key] = rest
    } else {
      return map
    }
    return out
  }

  // A copy of a map with a value at a path, making the maps on the way.
  private fun within(map: Any?, keys: List<String>, value: Any?): Map<String, Any?> {
    val out: MutableMap<String, Any?> =
      if (map is Map<*, *>) LinkedHashMap(map as Map<String, Any?>) else linkedMapOf()
    val key = keys[0]
    out[key] = if (1 == keys.size) value else within(out[key], keys.drop(1), value)
    return out
  }

  // Each option read once at its path, or its default where it is off, then the derived values.
  internal fun makeOptionTable(
    opts: Map<String, Any?>,
    featureorder: List<String>,
    testmode: Boolean,
    set: Map<String, Any?>?,
    allowmethod: Set<String>,
    allowop: Set<String>,
    server: Map<String, Any?>,
  ): Array<Any?> {
    val table = arrayOfNulls<Any?>(SIZE + 6)
    for (entry in ENTRIES) {
      table[entry.slot] = if (entry.active) walk(opts, entry.path) else Struct.clone(entry.default)
    }
    table[DERIVED.featureorder.slot] = featureorder
    table[DERIVED.testmode.slot] = testmode
    table[DERIVED.set.slot] = set
    table[DERIVED.allowmethod.slot] = allowmethod
    table[DERIVED.allowop.slot] = allowop
    table[DERIVED.server.slot] = server
    return table
  }

  /** A refusal before validation: its code, the path, and the words that follow it. */
  internal class Refused(val code: String, val at: String, val text: String)

  // The refusal for the deepest path a caller set in a former form or path, or
  // at all where retired or unused, the first by id of paths as deep. A path an
  // active option lists as its former one stays moved.
  internal fun refusedOption(opts: Map<String, Any?>): Refused? {
    var refused: Refused? = null
    fun deeper(at: String): Boolean = refused?.let { depth(it.at) < depth(at) } ?: true
    for (entry in ENTRIES) {
      val earlier = entry.earlier
      if (earlier != null && deeper(earlier.at) && has(opts, earlier.at) &&
        former(walk(opts, earlier.at), earlier.at, earlier.from)) {
        refused = Refused(earlier.code, earlier.at, earlier.text)
      }
      for (at in entry.was) {
        if (entry.active && deeper(at) && has(opts, at)) {
          refused = Refused("option_moved", at, "has moved: set " + movedTo(at) + " instead")
        }
      }
      if (entry.retired != null && deeper(entry.path) && has(opts, entry.path)) {
        refused = Refused("option_retired", entry.path, "is retired: " + entry.retired)
      }
      val unused = entry.unused ?: continue
      for (at in listOf(entry.path) + entry.was) {
        if (deeper(at) && has(opts, at) && ENTRIES.none { it.active && it.was.contains(at) }) {
          refused = Refused("option_unused", at, "is not used: " + unused)
        }
      }
    }
    return refused
  }

  private fun depth(path: String): Int = path.split(".").size

  // A value of the kind an option's former form took. A map where the options
  // now sit beneath the same path is the former form only with a key of its own.
  private fun former(value: Any?, at: String, from: String): Boolean {
    if (kindOf(value) != from) {
      return false
    }
    if ("map" != from) {
      return true
    }
    val keys = ENTRIES.filter { it.active && it.path.startsWith("$at.") }
      .map { it.path.substring(at.length + 1).split(".")[0] }
    return keys.isEmpty() || (value as Map<*, *>).keys.any { it !in keys }
  }

  // Where an option set at a former path is set now: each option that names it.
  private fun movedTo(at: String): String =
    ENTRIES.filter { it.active && it.was.contains(at) }.map { it.path }.sorted().joinToString(" or ")

  /** A value's kind as the table's former forms name it. */
  fun kindOf(value: Any?): String = when (value) {
    null -> "null"
    is List<*> -> "list"
    is Map<*, *> -> "map"
    is String -> "string"
    is Number -> "number"
    is Boolean -> "boolean"
    else -> "other"
  }

  // Whether a path is set, to null as well, which a read alone cannot tell from absent.
  internal fun has(map: Any?, path: String): Boolean {
    val dot = path.lastIndexOf('.')
    val parent = if (dot < 0) map else walk(map, path.substring(0, dot))
    return parent is Map<*, *> && parent.containsKey(path.substring(dot + 1))
  }

  /** The client's set of schemes: none where auth is off, and the first for a context built by hand. */
  fun authSet(ctx: Context?): Map<String, Any?>? =
    if (false == option(ctx, OPTION["auth.active"])) null else declaredSet(ctx)

  /** The client's set whether or not auth is off: the first where it is. */
  fun declaredSet(ctx: Context?): Map<String, Any?>? =
    (option(ctx, DERIVED.set) as? Map<String, Any?>)
      ?: ((ctx?.config?.get("sets") as? List<*>)?.firstOrNull() as? Map<String, Any?>)

  /** A set's schemes. */
  fun setSchemes(set: Any?): List<Map<String, Any?>> =
    ((set as? Map<*, *>)?.get("scheme") as? List<*>)?.mapNotNull { it as? Map<String, Any?> } ?: listOf()

  /** A credential's value: what the secrets feature resolved for its record, else the option's. */
  fun heldOption(ctx: Context?, id: String?): Any? {
    if (id == null) {
      return null
    }
    val held = ctx?.client?.secrets?.invoke(id)
    return if (held is String && "" != held) held else option(ctx, OPTION[id])
  }

  /** The id of the option a slot of a scheme reads; the credential's slot by default. */
  fun slotId(scheme: Map<String, Any?>?, slot: String? = null): String? {
    val name = slot ?: (scheme?.get("kind") as? String)?.let { CREDENTIAL_SLOT[it] } ?: return null
    return (scheme?.get("slot") as? Map<*, *>)?.get(name) as? String
  }

  /** Unused here, kept for a project's own code: the set's first scheme, from the API's schemes. */
  fun authScheme(ctx: Context?): Map<String, Any?>? =
    if (false == option(ctx, OPTION["auth.active"])) null else declaredScheme(ctx)

  fun declaredScheme(ctx: Context?): Map<String, Any?>? {
    val first = setSchemes(declaredSet(ctx)).firstOrNull()
    return (ctx?.config?.get("schemes") as? List<*>)?.mapNotNull { it as? Map<String, Any?> }
      ?.firstOrNull { first != null && first["name"] == it["name"] } ?: first
  }

  fun slotOption(ctx: Context?, scheme: Map<String, Any?>?, slot: String? = null): Any? {
    val id = slotId(scheme, slot) ?: return null
    return option(ctx, OPTION[id])
  }

  /** The names an allow option lists, upper-cased. */
  fun allowSet(list: Any?): Set<String> {
    val out = linkedSetOf<String>()
    if (list is List<*>) {
      for (name in list) {
        val upper = (name as? String)?.trim()?.uppercase(Locale.ROOT) ?: continue
        if (upper.isNotEmpty()) {
          out.add(upper)
        }
      }
    }
    return out
  }

  fun allows(set: Any?, item: Any?): Boolean =
    item is String && set is Set<*> && set.contains(item.uppercase(Locale.ROOT))

  /** An allow list as a refusal names it: its entries joined by commas. */
  fun listText(value: Any?): String =
    if (value is List<*>) value.joinToString(",") { it?.toString() ?: "" } else value?.toString() ?: ""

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
