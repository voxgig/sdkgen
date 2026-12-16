// Shared support for the generated per-entity SDK tests — a dependency-free
// scala-cli harness that mirrors the java RunnerSupport. Lives in the default
// package alongside SdkTestMain / Runner so the generated *EntityTest and
// *DirectTest objects (also default package) can use it. The aggregating
// SdkEntityTestMain drives every generated test object through one shared
// SdkTestReport and exits non-zero on any failure.

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}

import SCALAPACKAGE.core.{Config, Entity, Helpers, ProjectNameSDK}
import SCALAPACKAGE.utility.Json
import SCALAPACKAGE.utility.struct.Struct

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

  // Whether a client of these options would sign: its scheme is one the hmac
  // feature signs with.
  def signs(opts: JMap[String, Object]): Boolean = {
    val scope = new LinkedHashMap[String, Object]()
    for (key <- List("auth", "server", "base")) if (opts != null && opts.containsKey(key)) scope.put(key, opts.get(key))
    val schemes: List[JMap[String, Object]] = Config.sharedConfig().get("schemes") match {
      case l: JList[_] => l.toArray.toList.collect { case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]] }
      case _ => Nil
    }
    val name = Struct.getpath(ProjectNameSDK.testSDK(null, scope).optionsMap(), java.util.List.of("auth", "scheme"))
    schemes.exists(s => name != null && name == s.get("name") && "hmac" == s.get("kind"))
  }

  val UNKEYED: String = "a client of these options signs, and this SDK declares" +
    " no scheme placing a credential where its primary does"

  // A test of where the credential goes needs a scheme that places one. Where
  // a client of these options would sign, they are pinned to the first
  // declared scheme placing a key where the primary does; null where there is
  // none.
  def keyed(opts: JMap[String, Object]): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    if (opts != null) out.putAll(opts)
    if (!signs(out)) out
    else {
      val config = Config.sharedConfig()
      val schemes: List[JMap[String, Object]] = config.get("schemes") match {
        case l: JList[_] => l.toArray.toList.collect { case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]] }
        case _ => Nil
      }
      val primary = placement(Struct.getpath(config, java.util.List.of("options", "auth")))
      schemes.find(s => "hmac" != s.get("kind") && primary == placement(s.get("auth"))) match {
        case Some(scheme) =>
          val auth = new LinkedHashMap[String, Object]()
          out.get("auth") match {
            case m: JMap[_, _] => auth.putAll(m.asInstanceOf[JMap[String, Object]])
            case _ =>
          }
          auth.put("scheme", scheme.get("name"))
          out.put("auth", auth)
          out
        case None => null
      }
    }
  }

  private def placement(auth: Object): Object = auth match {
    case m: JMap[_, _] if m.get("in") != null => m.get("in").asInstanceOf[Object]
    case _ => "header"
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
}
