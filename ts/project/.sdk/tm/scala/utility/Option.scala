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
    val scheme: Slot = Slot(SIZE + 2, null)
    val allowmethod: Slot = Slot(SIZE + 3, options => allowSet(walk(options, path("allow.method"))))
    val allowop: Slot = Slot(SIZE + 4, options => allowSet(walk(options, path("allow.op"))))
  }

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
      else client.optionsMap()
    if (derive != null) derive(options)
    else if (entry == null) null
    else if (!entry.active) Struct.clone(entry.default)
    else walk(options, entry.path)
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
    java.lang.Boolean.TRUE == featureOption(ctx, "secrets", "active")

  // A feature's options in the shape its own model declares, wherever a project sets them.
  def featureOptions(ctx: Context, name: String): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    option(ctx, OPTION.get("feature")) match {
      case fmap: JMap[_, _] => fmap.get(name) match {
        case set: JMap[_, _] => out.putAll(set.asInstanceOf[JMap[String, Object]])
        case _ =>
      }
      case _ =>
    }
    val own = FEATURE.get(name)
    if (own != null) {
      val prefix = path("feature") + "." + name + "."
      // Every moved key goes before any is restored, since options may swap paths.
      own.forEach((key, entry) =>
        if (entry.path.startsWith(prefix) && entry.path != prefix + key) {
          out.remove(entry.path.substring(prefix.length).split("\\.")(0))
        })
      own.forEach((key, entry) => {
        val value = option(ctx, entry)
        if (value != null) out.put(key, value)
      })
    }
    out
  }

  // Each option read once at its path, or its default where it is off, then the derived values.
  private[utility] def makeOptionTable(opts: JMap[String, Object], featureorder: JList[String],
      testmode: Boolean, scheme: JMap[String, Object], allowmethod: JSet[String],
      allowop: JSet[String]): Array[Object] = {
    val table = new Array[Object](SIZE + 5)
    for (entry <- ENTRIES) {
      table(entry.slot) = if (entry.active) walk(opts, entry.path) else Struct.clone(entry.default)
    }
    table(DERIVED.featureorder.slot) = featureorder
    table(DERIVED.testmode.slot) = java.lang.Boolean.valueOf(testmode)
    table(DERIVED.scheme.slot) = scheme
    table(DERIVED.allowmethod.slot) = allowmethod
    table(DERIVED.allowop.slot) = allowop
    table
  }

  private[utility] final case class Refused(entry: OptionEntry, at: String, moved: Boolean)

  // Where a caller set a moved or retired option: the first, by id.
  private[utility] def refusedOption(opts: JMap[String, Object]): Refused =
    ENTRIES.iterator.map(entry => entry.was.find(at => has(opts, at)) match {
      case Some(at) => Refused(entry, at, true)
      case None if entry.retired != null && has(opts, entry.path) => Refused(entry, entry.path, false)
      case None => null
    }).find(_ != null).orNull

  // Whether a path is set, to null as well, which a read alone cannot tell from absent.
  private[utility] def has(map: Object, path: String): Boolean = {
    val dot = path.lastIndexOf('.')
    (if (dot < 0) map else walk(map, path.substring(0, dot))) match {
      case parent: JMap[_, _] => parent.containsKey(path.substring(dot + 1))
      case _ => false
    }
  }

  // The names a comma-separated allow option lists, upper-cased.
  def allowSet(list: Object): JSet[String] = {
    val out = new LinkedHashSet[String]()
    list match {
      case names: String =>
        for (name <- names.split(",", -1)) {
          val upper = name.trim.toUpperCase(java.util.Locale.ROOT)
          if (upper.nonEmpty) out.add(upper)
        }
      case _ =>
    }
    out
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
