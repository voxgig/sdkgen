// Shared support for the generated per-entity SDK tests — a dependency-free
// scala-cli harness that mirrors the java RunnerSupport. Lives in the default
// package alongside SdkTestMain / Runner so the generated *EntityTest and
// *DirectTest objects (also default package) can use it. The aggregating
// SdkEntityTestMain drives every generated test object through one shared
// SdkTestReport and exits non-zero on any failure.

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}

import scala.collection.mutable.{LinkedHashMap => MLinkedHashMap}
import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, Entity, Feature, Helpers, OptionEntry, ProjectNameSDK, SdkEntity}
import SCALAPACKAGE.utility.{Json, OptionUtility}

// Pass/fail accumulator shared by all generated entity/direct test objects.
class SdkTestReport {
  var npass: Int = 0
  val failures = new ArrayList[String]()

  def pass(): Unit = { npass += 1 }
  def fail(name: String, msg: String): Unit = failures.add(name + ": " + msg)
  def check(name: String, cond: Boolean, msg: String): Unit =
    if (cond) pass() else fail(name, msg)

  def eq(name: String, exp: Object, act: Object): Unit =
    check(name, SdkTestSupport.jeq(exp, act), "expected " + exp + ", got " + act)
  def eqI(name: String, exp: Int, act: Int): Unit =
    check(name, exp == act, "expected " + exp + ", got " + act)

  // Run one logical test; a thrown exception is recorded as a single failure
  // so a crash in one test never aborts the whole suite.
  def scope(name: String)(body: => Unit): Unit =
    try body
    catch { case e: Throwable => fail(name, "THREW: " + e) }

  def finish(label: String): Unit = {
    // Every client reads one config, so a test that wrote into it changed
    // what each client after it read.
    check("sharedConfig", Config.sharedConfig().equals(Config.makeConfig()),
      "a test changed the config every client shares")
    val it = failures.iterator()
    while (it.hasNext) println("FAIL " + it.next())
    println("\n" + label + " PASS " + npass + "  FAIL " + failures.size())
    if (failures.size() > 0) System.exit(1)
  }
}

// A body that counts the times it is let go.
final class FhLetGo extends java.io.InputStream {
  private val released = new java.util.concurrent.atomic.AtomicInteger()
  override def read(): Int = -1
  override def close(): Unit = released.incrementAndGet()
  def count: Int = released.get
}

object SdkTestSupport {

  def om(kv: (String, Object)*): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    kv.foreach { case (k, v) => m.put(k, v) }
    m
  }

  def jl(xs: Object*): JList[Object] = {
    val l = new ArrayList[Object]()
    xs.foreach(l.add)
    l
  }

  def I(n: Int): java.lang.Integer = java.lang.Integer.valueOf(n)
  def B(b: Boolean): java.lang.Boolean = java.lang.Boolean.valueOf(b)

  def jeq(a: Object, b: Object): Boolean = (a, b) match {
    case (null, null) => true
    case (x: java.lang.Number, y: java.lang.Number) => x.doubleValue() == y.doubleValue()
    case (null, _) => false
    case _ => a.equals(b)
  }

  def merge(a: JMap[String, Object], b: JMap[String, Object]): JMap[String, Object] = {
    val m = new LinkedHashMap[String, Object]()
    if (a != null) m.putAll(a)
    if (b != null) m.putAll(b)
    m
  }

  // The content a file flow moves: k = (seed + 7 * floor(i / 2)) mod n; bytes
  // take byte k of 256, text character 32 + k of 96, with k = 95 a line feed.
  def fileContent(content: String, size: Int, seed: Int): Object =
    if ("text" == content) {
      val out = new StringBuilder()
      for (i <- 0 until size) {
        val k = Math.floorMod(seed + 7 * (i / 2), 96)
        out.append(if (95 == k) '\n' else (32 + k).toChar)
      }
      out.toString
    }
    else Array.tabulate[Byte](size)(i => Math.floorMod(seed + 7 * (i / 2), 256).toByte)

  def sha256(data: Array[Byte]): String =
    java.security.MessageDigest.getInstance("SHA-256").digest(data).map(b => "%02x".format(b & 0xff)).mkString

  // Read a JSON file into the runtime's map/list/scalar shapes.
  def readJson(path: String): Object = {
    val src = new String(
      java.nio.file.Files.readAllBytes(java.nio.file.Paths.get(path)), "UTF-8")
    Json.parse(src)
  }

  // Convert a list of Entity wrappers (or plain maps) to their data maps so
  // Struct.select can query them (mirrors java RunnerSupport.entityListToData).
  def entityListToData(list: Object): JList[Object] = {
    val out = new ArrayList[Object]()
    list match {
      case l: JList[_] =>
        val it = l.asInstanceOf[JList[Object]].iterator()
        while (it.hasNext) {
          it.next() match {
            case e: Entity =>
              val dm = Helpers.toMapAny(e.data())
              if (dm != null) out.add(dm)
            case m: JMap[_, _] => out.add(m)
            case _ =>
          }
        }
      case _ =>
    }
    out
  }

  // Each option the model sets elsewhere than the generator: from where, to where.
  private lazy val TO_PATH: List[(String, String)] = moves(false)
  private lazy val TO_HOME: List[(String, String)] = moves(true)

  private def moves(back: Boolean): List[(String, String)] =
    OptionUtility.OPTION.values().toArray(new Array[OptionEntry](0)).toList.sortBy(_.slot)
      .filter(_.home != null)
      .map(e => if (back) (e.path, e.home) else (e.home, e.path))
      .sortBy(m => -m._1.split("\\.").length)

  // Options a test writes at the generator's paths, at this SDK's model paths,
  // with each one this SDK requires that the test leaves out.
  def atPath(opts: JMap[String, Object]): JMap[String, Object] = filled(cleared(asGiven(opts)))

  // The same with nothing added: for a test whose subject is an option left out.
  def asGiven(opts: JMap[String, Object]): JMap[String, Object] = moved(opts, TO_PATH)

  // Options this SDK hands back, where the generator sets them.
  def atHome(opts: JMap[String, Object]): JMap[String, Object] = moved(opts, TO_HOME)

  // The option ids the first set binds, a key or user slot before a secret.
  private val SLOTS = List("key", "token", "user", "id", "pass", "secret")
  private lazy val BOUND: List[String] = sets().headOption.map(setIds).getOrElse(slotIds(schemes().headOption.orNull))

  private lazy val ENTRIES: List[(String, OptionEntry)] = OptionUtility.OPTION.asScala.toList

  // Each option by its id and by each path it was set at. An earlier path
  // several options list names the one the first scheme binds, else the first.
  private lazy val BYNAME: MLinkedHashMap[String, (String, OptionEntry)] = {
    val out = MLinkedHashMap.empty[String, (String, OptionEntry)]
    ENTRIES.foreach { case (id, entry) => out.put(id, (id, entry)) }
    val claims = (id: String) => if (BOUND.contains(id)) 0 else 1
    ENTRIES.sortBy { case (id, entry) => (claims(id), entry.slot) }.foreach { case (id, entry) =>
      entry.was.foreach(was => if (!out.get(was).exists(_._2.active)) out.put(was, (id, entry)))
    }
    out
  }

  private lazy val NAMES: List[String] = BYNAME.keys.toList

  // The earlier names a message can quote: camel-cased or dotted, never a word.
  private lazy val QUOTED: List[String] = NAMES
    .filter(name => name != BYNAME(name)._1 && "[A-Z.]".r.findFirstIn(name).isDefined)
    .sortBy(-_.length)

  // A feature's option by the key its source reads, where no id or earlier
  // path names it.
  private lazy val BYKEY: Map[String, String] = ENTRIES.collect {
    case (id, entry) if entry.active && entry.feature != null &&
        !BYNAME.contains("feature." + entry.feature + "." + entry.key) =>
      ("feature." + entry.feature + "." + entry.key) -> id
  }.toMap

  // Whether this SDK has an option of that id that a caller can still set.
  def takesOption(id: String): Boolean = {
    val entry = OptionUtility.OPTION.get(id)
    entry != null && entry.active && entry.retired == null
  }

  // Where this SDK sets an option a test names by its id or by a path it was
  // set at, and back. A name no option has, beneath one that has, follows it.
  def pathOf(name: String): String =
    NAMES.filter(n => name == n || name.startsWith(n + ".")).sortBy(-_.length).headOption match {
      case Some(head) => BYNAME(head)._2.path + name.substring(head.length)
      case None => renamed(name, TO_PATH)
    }

  def homeOf(path: String): String = renamed(path, TO_HOME)

  // The options that give a scheme, the first set's by default, a credential,
  // where a test sets them: its first slot takes value, its second second.
  def credential(value: Object, second: Object = null, scheme: JMap[String, Object] = null): JMap[String, Object] = {
    val opts = new LinkedHashMap[String, Object]()
    (if (scheme == null) BOUND else slotIds(scheme)).zipWithIndex.foreach { case (id, i) =>
      val v = if (0 == i) value else if (1 == i) second else null
      if (v != null) place(opts, settingPath(id), v)
    }
    opts
  }

  def settingPath(id: String): String = OptionUtility.OPTION.get(id) match {
    case null => id
    case entry => if (entry.home != null) entry.home else entry.path
  }

  // A value at a dotted path, merged with a map already there unless it replaces it.
  def place(node: JMap[String, Object], path: String, value: Object, replace: Boolean = false): Unit = {
    val keys = path.split("\\.", -1)
    var at = node
    for (key <- keys.init) {
      if (!at.get(key).isInstanceOf[JMap[?, ?]]) at.put(key, new LinkedHashMap[String, Object]())
      at = at.get(key).asInstanceOf[JMap[String, Object]]
    }
    (at.get(keys.last), value) match {
      case (here: JMap[_, _], over: JMap[_, _]) if !replace =>
        val merged = new LinkedHashMap[String, Object](here.asInstanceOf[JMap[String, Object]])
        merged.putAll(over.asInstanceOf[JMap[String, Object]])
        at.put(keys.last, merged)
      case _ => at.put(keys.last, value)
    }
  }

  private def kindOf(value: Object): String = value match {
    case null => "null"
    case _: JList[_] => "list"
    case _: JMap[_, _] => "map"
    case _: String => "string"
    case _: java.lang.Number => "number"
    case _: java.lang.Boolean => "boolean"
    case _ => "object"
  }

  private def number(text: String): Object =
    text.toLongOption.map(n => java.lang.Long.valueOf(n): Object)
      .orElse(text.toDoubleOption.map(n => java.lang.Double.valueOf(n): Object))
      .getOrElse(java.lang.Double.valueOf(Double.NaN))

  // A value a corpus case gives in an earlier form, given to `into` in today's:
  // true where it was one. A map replaced a scalar where it holds keys no option
  // has; a number sets each leaf of the map that replaced it; a string sets a
  // list of its comma-separated parts, or a number; null switches it off.
  private def former(name: String, value: Object, into: (String, Object) => Unit): Boolean = {
    val kind = kindOf(value)
    val map = "map" != kind || value.asInstanceOf[JMap[String, Object]].keySet().asScala.exists(key =>
      !NAMES.exists(n => n == name + "." + key || n.startsWith(name + "." + key + ".")))
    ENTRIES.find { case (_, entry) => entry.earlier != null &&
        (name == entry.earlier.at || pathOf(name) == entry.earlier.at) && kind == entry.earlier.from && map } match {
      case None => false
      case Some((id, entry)) =>
        if ("option_moved" == entry.earlier.code) into(id, value)
        else if ("null" == kind) into(name + ".active", java.lang.Boolean.FALSE)
        else if (id != name) {
          ENTRIES.filter { case (other, e) => e.active && other.startsWith(name + ".") }
            .foreach { case (other, _) => into(other, value) }
        }
        else if (entry.default.isInstanceOf[JList[?]]) {
          val parts = new ArrayList[Object]()
          String.valueOf(value).split(",").map(_.trim).filter(_.nonEmpty).foreach(parts.add)
          into(id, parts)
        }
        else into(id, number(String.valueOf(value).trim))
        true
    }
  }

  // The options a corpus case writes, where this SDK sets them: each named by
  // its id or a path it was set at, in today's form; one this SDK does not
  // take, a retired one among them, is left out. A feature's options in the
  // array form of `feature` stay in its entry.
  def translated(opts: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    def visit(node: JMap[String, Object], prefix: String, into: (String, Object) => Unit): Unit =
      node.forEach { (key, value) =>
        val name = if (prefix.isEmpty) key else prefix + "." + key
        if (!former(name, value, into)) value match {
          case m: JMap[_, _] if !m.isEmpty && NAMES.exists(_.startsWith(name + ".")) =>
            visit(m.asInstanceOf[JMap[String, Object]], name, into)
          case _ =>
            if (!BYNAME.get(name).exists(!_._2.active)) into(name, value)
        }
      }
    val at = (name: String) => pathOf(BYKEY.getOrElse(name, name))
    val top = new LinkedHashMap[String, Object]()
    if (opts != null) top.putAll(opts)
    val feature = top.get("feature") match {
      case list: JList[_] => list.asInstanceOf[JList[Object]]
      case _ => null
    }
    if (feature != null) top.remove("feature")
    visit(top, "", (name, value) => place(out, at(name), value))
    if (feature != null) {
      val own = (name: String) => pathOf("feature") + "." + name + "."
      val items = new ArrayList[Object]()
      feature.forEach {
        case item: JMap[_, _] if item.get("name").isInstanceOf[String] =>
          val name = item.get("name").asInstanceOf[String]
          val entry = new LinkedHashMap[String, Object]()
          entry.put("name", name)
          val rest = new LinkedHashMap[String, Object](item.asInstanceOf[JMap[String, Object]])
          rest.remove("name")
          visit(rest, "feature." + name, (key, value) => {
            val path = at(key)
            if (path.startsWith(own(name))) place(entry, path.substring(own(name).length), value)
            else place(out, path, value)
          })
          items.add(entry)
        case other => items.add(other)
      }
      place(out, pathOf("feature"), items, true)
    }
    out
  }

  // A message naming an option by an earlier name, naming it as this SDK sets it.
  def renamedText(text: String): String = QUOTED.foldLeft(text) { (out, name) =>
    out.replaceAll("(?<![\\w.$])" + java.util.regex.Pattern.quote(name) + "(?![\\w$])",
      java.util.regex.Matcher.quoteReplacement(BYNAME(name)._2.path))
  }

  private def renamed(path: String, moves: List[(String, String)]): String =
    moves.filter(m => path == m._1 || path.startsWith(m._1 + ".")).maxByOption(_._1.length) match {
      case Some((from, to)) => to + path.substring(from.length)
      case None => path
    }

  private val ABSENT = new Object()

  // Deepest first, each value leaves the maps it emptied and merges into a map
  // already at its new path.
  private def moved(opts: JMap[String, Object], moves: List[(String, String)]): JMap[String, Object] =
    if (moves.isEmpty || opts == null) opts
    else changed(opts) { out =>
      for ((from, to) <- moves) {
        val v = take(out, from.split("\\.", -1))
        if (v ne ABSENT) put(out, to.split("\\.", -1), v)
      }
    }

  private lazy val RETIRED: List[String] = ENTRIES.map(_._2).filter(_.retired != null).map(_.path)

  // Options less each retired one they only clear, which this SDK refuses in any form.
  private def cleared(opts: JMap[String, Object]): JMap[String, Object] =
    if (opts == null || RETIRED.isEmpty) opts
    else changed(opts) { out =>
      RETIRED.foreach { path =>
        val held = OptionUtility.walk(out, path)
        if (java.lang.Boolean.FALSE == held || "" == held) take(out, path.split("\\.", -1))
      }
    }

  // The options the model requires, each with the value a test that leaves it out gives.
  private lazy val ASKED: List[(String, OptionEntry)] =
    ENTRIES.filter { case (_, entry) => entry.example != null }.sortBy(_._2.slot)

  // Options at their paths, with the example of each required one a live client
  // lacks: a feature's only where they, or the model, turn the feature on, and
  // for the scheme the set their own credential chooses.
  def filled(opts: JMap[String, Object]): JMap[String, Object] =
    if (ASKED.isEmpty) opts
    else changed(if (opts == null) om() else opts) { out =>
      val mocked = List("test.active", "feature.test.active").exists(id =>
        java.lang.Boolean.TRUE == OptionUtility.walk(out, pathOf(id)))
      if (!mocked) ASKED.foreach { case (id, entry) =>
        if (vacant(out, entry.path.split("\\.", -1).toList) &&
            (entry.feature == null || turnedOn(out, entry.feature))) {
          val set = if ("auth.scheme" == id) setOf(out) else null
          put(out, entry.path.split("\\.", -1), (if (set == null) null else set.get("name")) match {
            case name: String if name.nonEmpty => name
            case _ => copy(entry.example)
          })
        }
      }
    }

  // Whether a value put at these keys would replace none.
  private def vacant(node: Object, keys: List[String]): Boolean = (node, keys) match {
    case (m: JMap[_, _], key :: rest) =>
      !m.containsKey(key) || vacant(m.asInstanceOf[JMap[String, Object]].get(key), rest)
    case _ => false
  }

  // The options of a client that sets none, read once.
  private lazy val STARTED: JMap[String, Object] = ProjectNameSDK.testSDK().options()

  private def turnedOn(opts: JMap[String, Object], name: String): Boolean = {
    val path = pathOf("feature." + name + ".active")
    val own = OptionUtility.walk(opts, path)
    java.lang.Boolean.TRUE == (if (own != null) own else OptionUtility.walk(STARTED, path))
  }

  // A copy of options, changed while a feature list is the map it names.
  private def changed(opts: JMap[String, Object])(change: JMap[String, Object] => Unit): JMap[String, Object] = {
    val out = copy(opts).asInstanceOf[JMap[String, Object]]
    val list = out.get("feature") match {
      case l: JList[_] => l.asInstanceOf[JList[Object]]
      case _ => null
    }
    if (list != null) {
      val fmap = new LinkedHashMap[String, Object]()
      list.forEach(item => if (named(item)) {
        val rest = copy(item).asInstanceOf[JMap[String, Object]]
        rest.remove("name")
        fmap.put(nameOf(item), rest)
      })
      out.put("feature", fmap)
    }
    change(out)
    if (list != null) {
      val fmap = Option(Helpers.toMapAny(out.get("feature"))).getOrElse(new LinkedHashMap[String, Object]())
      val rebuilt = new ArrayList[Object]()
      val listed = new ArrayList[String]()
      list.forEach(item =>
        if (named(item)) {
          listed.add(nameOf(item))
          rebuilt.add(entry(nameOf(item), fmap.get(nameOf(item))))
        }
        else rebuilt.add(item))
      fmap.forEach((name, rest) => if (!listed.contains(name)) rebuilt.add(entry(name, rest)))
      out.put("feature", rebuilt)
    }
    out
  }

  private def named(item: Object): Boolean = item match {
    case m: JMap[_, _] => m.get("name").isInstanceOf[String]
    case _ => false
  }

  private def nameOf(item: Object): String = item.asInstanceOf[JMap[String, Object]].get("name").asInstanceOf[String]

  private def entry(name: String, rest: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    out.put("name", name)
    rest match {
      case m: JMap[_, _] => out.putAll(m.asInstanceOf[JMap[String, Object]])
      case _ =>
    }
    out
  }

  private def copy(v: Object): Object = v match {
    case m: JMap[_, _] =>
      val out = new LinkedHashMap[String, Object]()
      m.asInstanceOf[JMap[String, Object]].forEach((k, x) => out.put(k, copy(x)))
      out
    case _ => v
  }

  private def take(node: JMap[String, Object], keys: Array[String]): Object = {
    val chain = new ArrayList[JMap[String, Object]]()
    chain.add(node)
    var at = node
    var k = 0
    while (at != null && k < keys.length - 1) {
      at = Helpers.toMapAny(at.get(keys(k)))
      if (at != null) chain.add(at)
      k += 1
    }
    if (at == null || !at.containsKey(keys.last)) return ABSENT
    val v = at.remove(keys.last)
    var i = chain.size() - 1
    while (0 < i && chain.get(i).isEmpty()) {
      chain.get(i - 1).remove(keys(i - 1))
      i -= 1
    }
    v
  }

  private def put(node: JMap[String, Object], keys: Array[String], v: Object): Unit = {
    var at = node
    for (key <- keys.init) {
      if (!at.get(key).isInstanceOf[JMap[?, ?]]) at.put(key, new LinkedHashMap[String, Object]())
      at = at.get(key).asInstanceOf[JMap[String, Object]]
    }
    (at.get(keys.last), v) match {
      case (had: JMap[_, _], moving: JMap[_, _]) =>
        val merged = new LinkedHashMap[String, Object](moving.asInstanceOf[JMap[String, Object]])
        merged.putAll(had.asInstanceOf[JMap[String, Object]])
        at.put(keys.last, merged)
      case _ => at.put(keys.last, v)
    }
  }

  // A client with features of a test's own, given as extend. Where this SDK
  // retires that option, each active one joins the client after construction,
  // at the end of its features, as the constructor would have added it.
  def extendedClient(opts: JMap[String, Object]): ProjectNameSDK =
    extendedClient(opts, (o: JMap[String, Object]) => new ProjectNameSDK(o))

  def extendedClient(opts: JMap[String, Object],
      build: JMap[String, Object] => ProjectNameSDK): ProjectNameSDK = {
    val placed = atPath(opts)
    val extend = OptionUtility.OPTION.get("extend")
    if (extend == null || extend.retired == null || placed == null || !placed.get("extend").isInstanceOf[JList[?]]) {
      return build(placed)
    }
    val rest = new LinkedHashMap[String, Object](placed)
    val features = rest.remove("extend").asInstanceOf[JList[Object]]
    val client = build(rest)
    val root = client.getRootCtx()
    val utility = client.getUtility()
    features.forEach {
      case f: Feature =>
        val on = OptionUtility.featureOption(root, f.getName(), "active") match {
          case b: java.lang.Boolean => b.booleanValue
          case _ => f.getActive()
        }
        if (on) {
          utility.featureAdd(root, f)
          utility.featureInit(root, f)
        }
      case _ =>
    }
    client
  }

  private def maps(list: Object): List[JMap[String, Object]] = list match {
    case l: JList[_] => l.toArray.toList.collect { case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]] }
    case _ => Nil
  }

  private def schemes(): List[JMap[String, Object]] = maps(Config.sharedConfig().get("schemes"))

  def schemeNamed(name: Object): JMap[String, Object] =
    if (name == null) null else schemes().find(s => name == s.get("name")).orNull

  // The sets of schemes a client chooses between.
  def sets(): List[JMap[String, Object]] = maps(Config.sharedConfig().get("sets"))

  // A scheme's options by slot, the credential's slot first.
  def slotIds(scheme: JMap[String, Object]): List[String] =
    (if (scheme == null) null else Helpers.toMapAny(scheme.get("slot"))) match {
      case null => Nil
      case slots => slots.asScala.toList.sortBy(slot => SLOTS.indexOf(slot._1)).map(slot => String.valueOf(slot._2))
    }

  // A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
  def setIds(set: JMap[String, Object]): List[String] =
    OptionUtility.setSchemes(set).flatMap { scheme =>
      if ("client" == scheme.get("kind") || "refresh" == scheme.get("kind"))
        (if (Helpers.toMapAny(scheme.get("slot")) == null) null else Helpers.toMapAny(scheme.get("slot")).get("token")) match {
          case id: String => List(id)
          case _ => Nil
        }
      else slotIds(scheme)
    }.filter(_.nonEmpty).distinct

  // The set a client of these options (at their paths) uses, and the scheme of
  // a set of one. A set is chosen by the values its schemes' slots hold too.
  def setOf(opts: JMap[String, Object] = null): JMap[String, Object] = {
    val scope = new LinkedHashMap[String, Object]()
    val slots = sets().flatMap(OptionUtility.setSchemes).flatMap(s => Helpers.toMapAny(s.get("slot")) match {
      case null => Nil
      case slot => slot.values.toArray.toList.collect { case id: String => id }
    })
    for (id <- (List("auth.active", "auth.scheme", "server.name", "base") ++ slots).distinct) {
      val v = OptionUtility.walk(opts, pathOf(id))
      if (v != null) place(scope, pathOf(id), v)
    }
    val name = OptionUtility.walk(ProjectNameSDK.testSDK(null, scope).options(), pathOf("auth.scheme"))
    if (name == null) null else sets().find(s => name == s.get("name")).orNull
  }

  def schemeOf(opts: JMap[String, Object] = null): JMap[String, Object] =
    OptionUtility.setSchemes(setOf(opts)) match {
      case List(one) => schemeNamed(one.get("name"))
      case _ => null
    }

  // Whether a client of these options would sign.
  def signs(opts: JMap[String, Object]): Boolean =
    OptionUtility.setSchemes(setOf(opts)).exists(s => "hmac" == s.get("kind"))

  // The kinds of scheme that place a credential, and those that send it as given.
  val PLACING: List[String] = List("apikey", "bearer", "basic")
  val RAW: List[String] = List("apikey", "bearer")

  // Why a test of where the credential goes skips: no scheme places one alone where
  // the client signs or sends several, or each encodes the key a raw case sends as given.
  val UNKEYED: String = "a client of these options signs or sends several credentials, and this SDK declares" +
    " no scheme placing one alone where its primary does"
  val UNRAW: String = "this SDK declares no scheme sending a key as given where its primary" +
    " places one"

  // A test of where the credential goes needs a scheme of one of `kinds`,
  // sent alone. Options whose client would use another set, or that hold a
  // credential only for a scheme of those kinds the client does not choose,
  // are pinned to the first declared scheme of those kinds placing it where
  // the primary does, each credential moved to the option of the same slot
  // there; null where there is none.
  def keyed(opts: JMap[String, Object], kinds: List[String] = PLACING): JMap[String, Object] = {
    val out = copy(if (opts == null) new LinkedHashMap[String, Object]() else opts).asInstanceOf[JMap[String, Object]]
    val set = setOf(out)
    if (set == null) return out
    val chosen = schemeOf(out)
    def holds(id: String): Boolean = OptionUtility.walk(out, OptionUtility.path(id)) != null
    val own = if (chosen == null) setIds(set) else slotIds(chosen)
    val held = if (own.exists(holds)) None else sets().flatMap(OptionUtility.setSchemes)
      .find(s => kinds.contains(s.get("kind")) && slotIds(s).exists(holds))
    if (chosen != null && kinds.contains(chosen.get("kind")) && held.isEmpty) return out
    val alone = sets().map(OptionUtility.setSchemes).collect { case List(one) => one.get("name") }
    val all = schemes()
    def where(scheme: JMap[String, Object]): Object =
      (if (scheme == null) null else Helpers.toMapAny(scheme.get("auth"))) match {
        case null => "header"
        case auth => Option(auth.get("in")).getOrElse("header")
      }
    all.find(s => alone.contains(s.get("name")) && kinds.contains(s.get("kind")) &&
        where(s) == where(all.headOption.orNull)) match {
      case None => null
      case Some(scheme) =>
        val to = slotIds(scheme)
        val values = held.map(slotIds).getOrElse(own).map(id => take(out, OptionUtility.path(id).split("\\.", -1)))
        place(out, pathOf("auth.scheme"), scheme.get("name"))
        values.zipWithIndex.foreach { case (v, i) =>
          if ((v ne ABSENT) && i < to.size) place(out, OptionUtility.path(to(i)), v)
        }
        out
    }
  }

  // A client that would sign is refused while the signer is off, so where
  // this SDK carries the signer these options switch it on, as a caller would.
  def signed(opts: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    if (opts != null) out.putAll(opts)
    val carried = Helpers.toMapAny(Config.sharedConfig().get("feature"))
    if (carried == null || carried.get("hmac") == null || !signs(out)) out
    else {
      val feature = new LinkedHashMap[String, Object]()
      val was = Helpers.toMapAny(out.get("feature"))
      if (was != null) feature.putAll(was)
      val hmac = new LinkedHashMap[String, Object]()
      val had = Helpers.toMapAny(feature.get("hmac"))
      if (had != null) hmac.putAll(had)
      hmac.put("active", java.lang.Boolean.TRUE)
      feature.put("hmac", hmac)
      out.put("feature", feature)
      out
    }
  }

  private final case class Endpoint(entity: String, op: String, point: JMap[String, Object])

  // Every endpoint of these operations, entity by entity.
  private def endpoints(opnames: String*): List[Endpoint] = {
    val entities = Option(Helpers.toMapAny(Config.sharedConfig().get("entity"))).getOrElse(om())
    for {
      (entity, spec) <- entities.asScala.toList.sortBy(_._1)
      op <- opnames
      point <- maps(OptionUtility.walk(spec, "op." + op + ".points"))
    } yield Endpoint(entity, op, point)
  }

  // What this SDK can be asked: its lists and loads, or its writes where it
  // declares neither.
  private def askable(): List[Endpoint] = endpoints("list", "load") match {
    case Nil => endpoints("remove", "update", "patch", "create")
    case reads => reads
  }

  // Why a test that calls an operation skips.
  val UNCALLED: String = "this SDK declares no operation to call"

  // What a call has to give an endpoint: each argument it requires, by its
  // type, any other name that chooses the endpoint but one the client sends,
  // and its action.
  def neededArgs(point: JMap[String, Object]): JMap[String, Object] = {
    val routed = List("query", "header", "cookie").flatMap(kind => maps(OptionUtility.walk(point, "args." + kind)))
    val out = om()
    OptionUtility.walk(point, "select.exist") match {
      case names: JList[_] =>
        for (name <- names.toArray if !routed.exists(arg => name == arg.get("name"))) {
          out.put(String.valueOf(name), "x01")
        }
      case _ =>
    }
    for (arg <- maps(OptionUtility.walk(point, "args.params")) ++ routed if java.lang.Boolean.TRUE == arg.get("reqd")) {
      out.put(String.valueOf(arg.get("name")), sample(arg.get("type")))
    }
    val action = OptionUtility.walk(point, "select.$action")
    if (action != null) out.put("$action", action)
    out
  }

  private def sample(kind: Object): Object = String.valueOf(kind).filter(c => 'A' <= c && c <= 'Z') match {
    case "INTEGER" | "NUMBER" => I(1)
    case "BOOLEAN" => B(true)
    case _ => "x01"
  }

  // The calls of a client that can reach the API, each to be run with what its
  // endpoint needs. An operation the config declares and no accessor answers
  // is an error.
  def calls(client: ProjectNameSDK): List[() => Object] = {
    val found = client.getClass.getMethods.toList.filter(m => 1 == m.getParameterCount &&
      classOf[JMap[_, _]].isAssignableFrom(m.getParameterTypes()(0)) &&
      classOf[SdkEntity].isAssignableFrom(m.getReturnType)).map(m => entityOf(client, m).getName() -> m).toMap
    for (one <- askable()) yield {
      val accessor = found.getOrElse(one.entity, throw new IllegalStateException(
        "no accessor of this client answers " + one.entity + "." + one.op))
      () => call(entityOf(client, accessor), one.op, neededArgs(one.point))
    }
  }

  private def entityOf(client: ProjectNameSDK, accessor: java.lang.reflect.Method): SdkEntity =
    accessor.invoke(client, Seq[Object](null)*).asInstanceOf[SdkEntity]

  private def call(ent: SdkEntity, op: String, args: JMap[String, Object]): Object = op match {
    case "list" => ent.list(args, null)
    case "load" => ent.load(args, null)
    case "remove" => ent.remove(args, null)
    case "update" => ent.update(args, null)
    case "patch" => ent.patch(args, null)
    case _ => ent.create(args, null)
  }
}
