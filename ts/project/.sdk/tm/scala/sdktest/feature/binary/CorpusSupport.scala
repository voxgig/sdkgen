// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.
// What one kind of case says for itself is abstract.

import java.util.{LinkedHashMap, Map => JMap}
import java.util.concurrent.{Callable, ExecutionException, Executors, TimeUnit}
import java.util.function.BiFunction
import java.util.logging.{Handler, Level, LogRecord, Logger}

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, ProjectNameSDK, SdkEntity, SdkError}
import SCALAPACKAGE.utility.OptionUtility

abstract class CorpusSupport(kase0: JMap[String, Object]) extends CorpusWire(kase0) {

  import CorpusCase.{UNSAID, count, differs, list, mapOf, member, merged, misses, sub, text}
  import CorpusSupport.featured
  import CorpusWire.*
  import SdkTestSupport.{B, jl, om}

  var client: ProjectNameSDK = null
  var ent: SdkEntity = null
  var last: JMap[String, Object] = null

  // A client of this case holds no credential.
  def open: Boolean = false

  // The entity that a new client's calls are made on, and what a mock holds in test mode.
  def begin(): Unit

  def mocked(options: JMap[String, Object]): JMap[String, Object]

  // Makes a step's call. The token that this leaves, and how its outcome differs.
  def call(step: JMap[String, Object], ctrl: JMap[String, Object]): Object

  def token(): JMap[String, Object]

  def outcome(out: JMap[String, Object], got: Object, token: JMap[String, Object]): Seq[String]

  private def openClient(how: JMap[String, Object]): Unit = {
    def stated(name: String): Object = if (how.get(name) != null) how.get(name) else kase.get(name)
    val features = new LinkedHashMap[String, Object]()
    for (one <- list(stated("feature")).map(mapOf)) {
      val name = String.valueOf(one.get("name"))
      features.put(name, if ("test" == name) mocked(one) else one)
    }
    if (featured("log")) features.put("log", om("name" -> "log", "active" -> B(true), "logger" -> logger()))
    // What the project starts for every client would add to the requests of a case.
    for (name <- sub(Config.sharedConfig(), "feature").keySet.asScala if SdkTestSupport.turnedOn(om(), name)) {
      features.putIfAbsent(name, om("name" -> name, "active" -> B(false)))
    }
    val fetch: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => answer(url, fetchdef)
    val options = om("base" -> member(kase.get("origin"), "api"), "path" -> om("prefix" -> "", "suffix" -> ""),
      "system" -> om("fetch" -> fetch), "headers" -> om("x-canary" -> CANARY, "cookie" -> ("sid=" + COOKIE)))
    if (!open && SdkTestSupport.atHome(sub(Config.sharedConfig(), "options")).get("auth") != null) {
      options.putAll(SdkTestSupport.credential(KEY, SECRET))
      SdkTestSupport.place(options, "auth.active", B(true))
    }
    options.putAll(mapOf(stated("options")))
    options.put("feature", jl(features.values.asScala.toSeq*))
    client = new ProjectNameSDK(SdkTestSupport.filled(SdkTestSupport.translated(options)))
    begin()
  }

  private def logger(): Logger = {
    val out = Logger.getAnonymousLogger
    out.setUseParentHandlers(false)
    out.setLevel(Level.ALL)
    out.addHandler(new Handler() {
      override def publish(line: LogRecord): Unit = lines.append(line.getMessage).append('\n')
      override def flush(): Unit = ()
      override def close(): Unit = ()
    })
    out
  }

  private def runStep(step: JMap[String, Object]): Unit = {
    next(list(step.get("wire")))
    if (client == null || step.get("client") != null) openClient(sub(step, "client"))
    val explain = new LinkedHashMap[String, Object]()
    val ctrl = merged(om("explain" -> explain), step.get("ctrl"))
    val began = System.nanoTime()
    val made: Callable[Object] = () => call(step, ctrl)
    val running = CorpusSupport.CALLS.submit(made)
    val (got, err): (Object, Throwable) =
      try (running.get(20, TimeUnit.SECONDS), null)
      catch { case failure: ExecutionException => (null, failure.getCause) }
    val took = (System.nanoTime() - began) / 1000000

    val out = sub(step, "out")
    val want = sub(out, "err")
    val kept = token()
    if (kept != null) last = kept
    if (0 < left()) note("wire", Seq(left() + " more were to follow"))
    if (took < count(out.get("took"))) note("out", Seq("it took no more than " + took + " ms"))
    if (out.get("err") != null && err == null) note("out", Seq("the call was to fail"))
    if (out.get("err") == null && err != null) note("out", Seq("the call failed: " + CorpusCase.quoted(err)))
    val said = err match {
      case told: SdkError => om("code" -> told.code, "status" -> SdkTestSupport.I(told.status))
      case _ => om()
    }
    for (name <- Seq("code", "status")) {
      note("out", differs(said.get(name), want.getOrDefault(name, UNSAID), "the error." + name))
    }
    val message = if (err == null) "" else String.valueOf(err.getMessage)
    note("out", misses(message, want.get("has"), want.get("lacks"), "the message " + message))
    val features = client.features.asScala.toSeq
    for ((name, held) <- sub(out, "kept").asScala) {
      note("out", differs(features.find(_.getName() == name).orNull, held, name))
    }
    note("out", outcome(out, got, kept))

    // A token's own URL is all that shows a link.
    val lacks = jl((OWN ++ Seq(STEM) ++ list(kase.get("secret")))*)
    val shown = Seq("error" -> (if (err == null) "" else CorpusCase.quoted(err)), "explain" -> text(explain),
      "log" -> lines.toString, "token" -> text(merged(kept, om("url" -> "")))) ++
      features.map(one => "feature " + one.getName() -> text(one))
    for ((name, words) <- shown) note("secret", misses(words, null, lacks, "its " + name))
  }

  // Runs the steps of a case. What is wrong with it: a control must have a finding of
  // its own, and no other case has any.
  def runSteps(): Seq[String] = {
    try list(kase.get("steps")).foreach(step => runStep(mapOf(step)))
    catch { case err: Exception => return Seq("threw: " + CorpusCase.quoted(err)) }
    val control = kase.get("control")
    val (own, other) = found().partition(_.startsWith(s"$control: "))
    if (control != null && own.isEmpty) Seq("the check that it is a control of found nothing") else other
  }
}

object CorpusSupport {

  import CorpusCase.{list, mapOf, member, sub}

  private val CALLS = Executors.newCachedThreadPool { (run: Runnable) =>
    val one = new Thread(run, "corpus")
    one.setDaemon(true)
    one
  }

  def featured(name: String): Boolean = sub(Config.sharedConfig(), "feature").containsKey(name)

  // The first plugin, feature or option of a case that this SDK does not have, or null.
  def lacksOf(kase: JMap[String, Object], plugins: Seq[String]): String = {
    def retired(name: String): Boolean = {
      val entry = OptionUtility.OPTION.get(name)
      entry != null && entry.retired != null
    }
    val clients = kase +: list(kase.get("steps")).map(sub(_, "client"))
    val lacking = (plugins ++ list(kase.get("plugin")).map(String.valueOf)).filter(!SdkBinaryTestMain.has(_)) ++
      clients.flatMap(client => list(client.get("feature")).map(one => String.valueOf(member(one, "name")))
        .filter(!featured(_)) ++ sub(client, "options").keySet.asScala.filter(retired))
    lacking.headOption.orNull
  }

  // Runs each case of a section that this SDK can drive, says how many that were, and
  // answers whether all is well.
  def runSection(spec: Object, name: String, missing: JMap[String, Object] => String,
      runCase: JMap[String, Object] => Seq[String]): Boolean = {
    val section = "feature.binary." + name
    val held = sub(sub(sub(spec, "feature"), "binary"), name)
    if (held.isEmpty) {
      println(section + ": no such section in this project's corpus")
      return true
    }
    val cases = list(held.get("set")).map(mapOf)
    var ran = 0
    val failed = cases.flatMap { kase =>
      val lacking = missing(kase)
      if (lacking != null) {
        println("skip \"" + kase.get("name") + "\": needs " + lacking + ", which this SDK does not have")
        Nil
      }
      else {
        ran += 1
        runCase(kase).map(what => s"${kase.get("name")}: $what")
      }
    }
    failed.foreach(one => println("FAILED " + one))
    println(section + ": ran " + ran + " of " + cases.size + " case(s)")
    if (cases.isEmpty) println("FAILED corpus section " + section + " holds ZERO cases")
    else if (0 == ran) println(section + ": inert (this SDK can drive none of its cases)")
    failed.isEmpty && cases.nonEmpty
  }
}
