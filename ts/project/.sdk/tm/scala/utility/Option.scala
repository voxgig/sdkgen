package SCALAPACKAGE.utility

import java.util.{LinkedHashMap, LinkedHashSet, List => JList, Map => JMap, Set => JSet}
import SCALAPACKAGE.core.{Context, OptionEntry, Schema}
import SCALAPACKAGE.utility.struct.Struct

// A client's options, read through the table makeOptions builds. Named as ts
// names it: an object called Option would hide Scala's own in this package.
object OptionUtility {

  val OPTION: JMap[String, OptionEntry] = Schema.option

  // Each option in slot order, then what makeOptions derives, in the slots after.
  private[utility] val ENTRIES: List[OptionEntry] =
    OPTION.values().toArray(new Array[OptionEntry](0)).toList.sortBy(_.slot)
  private val SIZE = ENTRIES.size

  // A value makeOptions derives, in a slot after the options.
  final case class Slot(slot: Int, derive: Object => Object)

  object DERIVED {
    val featureorder: Slot = Slot(SIZE, null)
    val testmode: Slot = Slot(SIZE + 1, null)
    val set: Slot = Slot(SIZE + 2, null)
    val allowmethod: Slot = Slot(SIZE + 3, options => allowSet(givenOption(options, OPTION.get("allow.method"))))
    val allowop: Slot = Slot(SIZE + 4, options => allowSet(givenOption(options, OPTION.get("allow.op"))))
    // A base the caller gave wins over a point's servers; its variables fill theirs.
    val server: Slot = Slot(SIZE + 5, options => {
      val derived = new LinkedHashMap[String, Object]()
      derived.put("base", java.lang.Boolean.TRUE)
      derived.put("variable", givenOption(options, OPTION.get("server.variable")))
      derived
    })
  }

  // The slot of a scheme's kind that carries its credential. Basic's password
  // is its `pass` slot, and a signing key's secret its `secret` slot.
  private val CREDENTIAL_SLOT = Map("apikey" -> "key", "bearer" -> "token", "basic" -> "user", "hmac" -> "id",
    "client" -> "token", "refresh" -> "token")

  // Each feature's options by the key its source reads.
  private val FEATURE: JMap[String, JMap[String, OptionEntry]] = {
    val out = new LinkedHashMap[String, JMap[String, OptionEntry]]()
    for (entry <- ENTRIES if entry.feature != null && entry.key != null) {
      out.computeIfAbsent(entry.feature, _ => new LinkedHashMap[String, OptionEntry]())
        .put(entry.key, entry)
    }
    out
  }

  // The active options by the path a caller sets them at.
  private val AT: JMap[String, OptionEntry] = {
    val out = new LinkedHashMap[String, OptionEntry]()
    for (entry <- ENTRIES if entry.active) out.put(entry.path, entry)
    out
  }

  // The path a caller sets an option at, by its id.
  def path(id: String): String = OPTION.get(id) match {
    case null => id
    case entry => entry.path
  }

  // An option's value, from the table the client's context carries.
  def option(ctx: Context, entry: OptionEntry): Object =
    if (entry == null) null
    else if (ctx != null && ctx.optable != null) ctx.optable(entry.slot)
    else untabled(ctx, entry.slot, entry, null)

  def option(ctx: Context, slot: Slot): Object =
    if (ctx != null && ctx.optable != null) ctx.optable(slot.slot)
    else untabled(ctx, slot.slot, null, slot.derive)

  // A context built by hand has no table: its options map is read as
  // makeOptions would read it, else its client's table, else its client's options.
  private def untabled(ctx: Context, slot: Int, entry: OptionEntry,
      derive: Object => Object): Object = {
    val client = if (ctx == null) null else ctx.client
    val root = if (client == null) null else client.getRootCtx()
    if ((ctx == null || ctx.options == null) && root != null && root.optable != null) {
      return root.optable(slot)
    }
    val options: Object =
      if (ctx != null && ctx.options != null) ctx.options
      else if (client == null) null
      else client.options()
    if (derive != null) derive(options)
    else if (entry == null) null
    else if (!entry.active) Struct.clone(entry.default)
    else givenOption(options, entry)
  }

  // The value at an option's path, else the default make-options fills there.
  private def givenOption(options: Object, entry: OptionEntry): Object =
    if (entry == null) null
    else walk(options, entry.path) match {
      case null if entry.active => Struct.clone(entry.default)
      case value => value
    }

  def configOption(ctx: Context, entry: OptionEntry): Object =
    if (ctx == null || ctx.config == null || entry == null) null
    else walk(ctx.config.get("options"), entry.path)

  // The option a caller sets at a path, as the config's `needs` names it.
  def optionAt(ctx: Context, path: String): Object = option(ctx, AT.get(path))

  // A feature's option by the key its source reads. The feature need not be in
  // this SDK: one supplied by `extend` has only its place in the feature map.
  def featureOption(ctx: Context, name: String, key: String): Object = {
    val own = FEATURE.get(name)
    val entry = if (own == null) null else own.get(key)
    if (entry != null) option(ctx, entry)
    else option(ctx, OPTION.get("feature")) match {
      case fmap: JMap[_, _] => fmap.get(name) match {
        case fopts: JMap[_, _] => fopts.asInstanceOf[JMap[String, Object]].get(key)
        case _ => null
      }
      case _ => null
    }
  }

  def featurePath(name: String, key: String): String = {
    val own = FEATURE.get(name)
    val entry = if (own == null) null else own.get(key)
    if (entry != null) entry.path else path("feature") + "." + name + "." + key
  }

  // One predicate for the constructor's credential check and the mark a call carries.
  def secretsActive(ctx: Context): Boolean =
    java.lang.Boolean.TRUE == featureOption(ctx, "secrets", "active") ||
      java.lang.Boolean.TRUE == featureOption(ctx, "station", "active")

  // A feature's options by the keys its source reads, a dotted key as a map
  // member, wherever the records place them.
  def featureOptions(ctx: Context, name: String): JMap[String, Object] = {
    var out: JMap[String, Object] = option(ctx, OPTION.get("feature")) match {
      case fmap: JMap[_, _] => fmap.get(name) match {
        case set: JMap[_, _] => set.asInstanceOf[JMap[String, Object]]
        case _ => new LinkedHashMap[String, Object]()
      }
      case _ => new LinkedHashMap[String, Object]()
    }
    val own = FEATURE.get(name)
    if (own != null) {
      val prefix = path("feature") + "." + name + "."
      // Every path a key replaces goes before any key is placed: a key may be another's path.
      own.forEach((key, entry) =>
        if (entry.path.startsWith(prefix) && entry.path != prefix + key) {
          out = without(out, entry.path.substring(prefix.length).split("\\.", -1).toList)
        })
      own.forEach((key, entry) => {
        val value = option(ctx, entry)
        if (value != null) out = within(out, key.split("\\.", -1).toList, value)
      })
    }
    new LinkedHashMap[String, Object](out)
  }

  // A copy of a map without the value at a path, and without a map that held only it.
  private def without(map: JMap[String, Object], keys: List[String]): JMap[String, Object] = {
    val key = keys.head
    if (!map.containsKey(key)) return map
    val out = new LinkedHashMap[String, Object](map)
    map.get(key) match {
      case _ if keys.tail.isEmpty => out.remove(key)
      case inner: JMap[_, _] =>
        val rest = without(inner.asInstanceOf[JMap[String, Object]], keys.tail)
        if (rest.isEmpty) out.remove(key) else out.put(key, rest)
      case _ => return map
    }
    out
  }

  // A copy of a map with a value at a path, making the maps on the way.
  private def within(map: Object, keys: List[String], value: Object): JMap[String, Object] = {
    val out = map match {
      case m: JMap[_, _] => new LinkedHashMap[String, Object](m.asInstanceOf[JMap[String, Object]])
      case _ => new LinkedHashMap[String, Object]()
    }
    val key = keys.head
    out.put(key, if (keys.tail.isEmpty) value else within(out.get(key), keys.tail, value))
    out
  }

  // Each option read once at its path, or its default where it is off, then the derived values.
  private[utility] def makeOptionTable(opts: JMap[String, Object], featureorder: JList[String],
      testmode: Boolean, set: JMap[String, Object], allowmethod: JSet[String],
      allowop: JSet[String], server: JMap[String, Object]): Array[Object] = {
    val table = new Array[Object](SIZE + 6)
    for (entry <- ENTRIES) {
      table(entry.slot) = if (entry.active) walk(opts, entry.path) else Struct.clone(entry.default)
    }
    table(DERIVED.featureorder.slot) = featureorder
    table(DERIVED.testmode.slot) = java.lang.Boolean.valueOf(testmode)
    table(DERIVED.set.slot) = set
    table(DERIVED.allowmethod.slot) = allowmethod
    table(DERIVED.allowop.slot) = allowop
    table(DERIVED.server.slot) = server
    table
  }

  // A refusal before validation: its code, the path, and the words that follow it.
  private[utility] final case class Refused(code: String, at: String, text: String)

  // The refusal for the deepest path a caller set in a former form or path, or
  // at all where retired or unused, the first by id of paths as deep. A path an
  // active option lists as its former one stays moved.
  private[utility] def refusedOption(opts: JMap[String, Object]): Refused = {
    var refused: Refused = null
    def deeper(at: String): Boolean = refused == null || depth(refused.at) < depth(at)
    for (entry <- ENTRIES) {
      val earlier = entry.earlier
      if (earlier != null && deeper(earlier.at) && has(opts, earlier.at) &&
          former(walk(opts, earlier.at), earlier.at, earlier.from)) {
        refused = Refused(earlier.code, earlier.at, earlier.text)
      }
      for (at <- entry.was) {
        if (entry.active && deeper(at) && has(opts, at)) {
          refused = Refused("option_moved", at, "has moved: set " + movedTo(at) + " instead")
        }
      }
      if (entry.retired != null && deeper(entry.path) && has(opts, entry.path)) {
        refused = Refused("option_retired", entry.path, "is retired: " + entry.retired)
      }
      if (entry.unused != null) {
        for (at <- entry.path :: entry.was) {
          if (deeper(at) && has(opts, at) && !ENTRIES.exists(e => e.active && e.was.contains(at))) {
            refused = Refused("option_unused", at, "is not used: " + entry.unused)
          }
        }
      }
    }
    refused
  }

  private def depth(path: String): Int = path.split("\\.", -1).length

  // A value of the kind an option's former form took. A map where the options
  // now sit beneath the same path is the former form only with a key of its own.
  private def former(value: Object, at: String, from: String): Boolean =
    if (kindOf(value) != from) false
    else if ("map" != from) true
    else {
      val keys = ENTRIES.filter(e => e.active && e.path.startsWith(at + "."))
        .map(_.path.substring(at.length + 1).split("\\.", -1)(0))
      keys.isEmpty || value.asInstanceOf[JMap[String, Object]].keySet().stream()
        .anyMatch(k => !keys.contains(k))
    }

  // Where an option set at a former path is set now: each option that names it.
  private def movedTo(at: String): String =
    ENTRIES.filter(e => e.active && e.was.contains(at)).map(_.path).sorted.mkString(" or ")

  // A value's kind as the table's former forms name it.
  def kindOf(value: Object): String = value match {
    case null => "null"
    case _: JList[_] => "list"
    case _: JMap[_, _] => "map"
    case _: String => "string"
    case _: java.lang.Number => "number"
    case _: java.lang.Boolean => "boolean"
    case _ => "other"
  }

  // Whether a path is set, to null as well, which a read alone cannot tell from absent.
  private[utility] def has(map: Object, path: String): Boolean = {
    val dot = path.lastIndexOf('.')
    (if (dot < 0) map else walk(map, path.substring(0, dot))) match {
      case parent: JMap[_, _] => parent.containsKey(path.substring(dot + 1))
      case _ => false
    }
  }

  // The client's set of schemes: none where auth is off, and the first for a
  // context built by hand.
  def authSet(ctx: Context): JMap[String, Object] =
    if (java.lang.Boolean.FALSE == option(ctx, OPTION.get("auth.active"))) null
    else declaredSet(ctx)

  // The client's set whether or not auth is off: the first where it is.
  def declaredSet(ctx: Context): JMap[String, Object] =
    option(ctx, DERIVED.set) match {
      case set: JMap[_, _] => set.asInstanceOf[JMap[String, Object]]
      case _ =>
        (if (ctx == null || ctx.config == null) null else ctx.config.get("sets")) match {
          case sets: JList[_] if !sets.isEmpty => sets.get(0) match {
            case first: JMap[_, _] => first.asInstanceOf[JMap[String, Object]]
            case _ => null
          }
          case _ => null
        }
    }

  // A set's schemes.
  def setSchemes(set: Object): List[JMap[String, Object]] = set match {
    case m: JMap[_, _] => m.get("scheme") match {
      case list: JList[_] => list.toArray.toList.collect {
        case scheme: JMap[_, _] => scheme.asInstanceOf[JMap[String, Object]]
      }
      case _ => Nil
    }
    case _ => Nil
  }

  // A credential's value: what the secrets feature resolved for its record,
  // else the option's.
  def heldOption(ctx: Context, id: String): Object =
    if (id == null) null
    else {
      val client = if (ctx == null) null else ctx.client
      val held = if (client == null || client.secrets == null) null else client.secrets(id)
      if (held != null && held.nonEmpty) held else option(ctx, OPTION.get(id))
    }

  // Unused here, kept for a project's own code: the set's first scheme, from
  // the API's schemes.
  def authScheme(ctx: Context): JMap[String, Object] =
    if (java.lang.Boolean.FALSE == option(ctx, OPTION.get("auth.active"))) null
    else declaredScheme(ctx)

  def declaredScheme(ctx: Context): JMap[String, Object] = {
    val first = setSchemes(declaredSet(ctx)).headOption.orNull
    val named = (if (ctx == null || ctx.config == null) null else ctx.config.get("schemes")) match {
      case schemes: JList[_] if first != null => schemes.toArray.collectFirst {
        case scheme: JMap[_, _] if first.get("name") == scheme.get("name") =>
          scheme.asInstanceOf[JMap[String, Object]]
      }.orNull
      case _ => null
    }
    if (named != null) named else first
  }

  // The id of the option a slot of a scheme reads; the credential's slot by default.
  def slotId(scheme: JMap[String, Object], slot: String = null): String =
    if (scheme == null) null
    else {
      val name = if (slot != null) slot else scheme.get("kind") match {
        case kind: String => CREDENTIAL_SLOT.getOrElse(kind, null)
        case _ => null
      }
      scheme.get("slot") match {
        case slots: JMap[_, _] if name != null => slots.get(name) match {
          case id: String => id
          case _ => null
        }
        case _ => null
      }
    }

  def slotOption(ctx: Context, scheme: JMap[String, Object], slot: String = null): Object = {
    val id = slotId(scheme, slot)
    if (id == null) null else option(ctx, OPTION.get(id))
  }

  // The names an allow option lists, upper-cased.
  def allowSet(list: Object): JSet[String] = {
    val out = new LinkedHashSet[String]()
    list match {
      case names: JList[_] =>
        names.forEach {
          case name: String =>
            val upper = name.trim.toUpperCase(java.util.Locale.ROOT)
            if (upper.nonEmpty) out.add(upper)
          case _ =>
        }
      case _ =>
    }
    out
  }

  // An allow list as a refusal names it: its entries joined by commas.
  def listText(value: Object): String = value match {
    case list: JList[_] => list.toArray.map(v => if (v == null) "" else String.valueOf(v)).mkString(",")
    case null => ""
    case other => String.valueOf(other)
  }

  def allows(set: Object, item: Object): Boolean = (set, item) match {
    case (s: JSet[_], i: String) => s.contains(i.toUpperCase(java.util.Locale.ROOT))
    case _ => false
  }

  // A value at a dotted path through nested maps; null where any step is not a map.
  def walk(map: Object, path: String): Object =
    path.split("\\.", -1).foldLeft(map)((node, key) => node match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]].get(key)
      case _ => null
    })
}
