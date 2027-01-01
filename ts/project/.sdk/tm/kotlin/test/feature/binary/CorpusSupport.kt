package KOTLINPACKAGE.sdktest

// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.
// What one kind of case says for itself is abstract.

import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.function.BiFunction
import java.util.logging.Handler
import java.util.logging.Level
import java.util.logging.LogRecord
import java.util.logging.Logger

import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.Assumptions

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.sdktest.CorpusCase.count
import KOTLINPACKAGE.sdktest.CorpusCase.differs
import KOTLINPACKAGE.sdktest.CorpusCase.list
import KOTLINPACKAGE.sdktest.CorpusCase.member
import KOTLINPACKAGE.sdktest.CorpusCase.merged
import KOTLINPACKAGE.sdktest.CorpusCase.misses
import KOTLINPACKAGE.sdktest.CorpusCase.suite
import KOTLINPACKAGE.sdktest.CorpusCase.text
import KOTLINPACKAGE.utility.Option

private val CALLS = Executors.newCachedThreadPool { run -> Thread(run, "corpus").apply { isDaemon = true } }

@Suppress("UNCHECKED_CAST")
internal abstract class CorpusSupport(kase: Map<String, Any?>) : CorpusWire(kase) {

  lateinit var client: ProjectNameSDK
  lateinit var ent: SdkEntity
  var last: Map<String, Any?>? = null

  // A client of this case holds no credential.
  var open = false

  // The entity that a new client's calls are made on, and what a mock holds in test mode.
  abstract fun begin()

  abstract fun mocked(options: Map<String, Any?>): Map<String, Any?>

  // Makes a step's call. The token that this leaves, and how its outcome differs.
  abstract fun call(step: Map<String, Any?>, ctrl: MutableMap<String, Any?>): Any?

  abstract fun token(): Map<String, Any?>?

  abstract fun outcome(out: Map<String, Any?>, got: Any?, token: Map<String, Any?>?): List<String>

  private fun openClient(how: Map<String, Any?>) {
    val stated = { name: String -> how[name] ?: this.kase[name] }
    val features = linkedMapOf<String, Any?>()
    for (one in list(stated("feature")).map { it as Map<String, Any?> }) {
      val name = one["name"].toString()
      features[name] = if ("test" == name) mocked(one) else one
    }
    if (featured("log")) features["log"] = linkedMapOf("name" to "log", "active" to true, "logger" to logger())
    // What the project starts for every client would add to the requests of a case.
    for (name in suite.sub(suite.config(), "feature").keys) {
      if (RunnerSupport.turnedOn(mapOf(), name)) {
        features.putIfAbsent(name, linkedMapOf("name" to name, "active" to false))
      }
    }
    val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, def -> answer(url, def) }
    val options = linkedMapOf<String, Any?>("base" to member(this.kase["origin"], "api"),
      "path" to linkedMapOf("prefix" to "", "suffix" to ""), "system" to linkedMapOf("fetch" to fetch),
      "headers" to linkedMapOf("x-canary" to CANARY, "cookie" to "sid=$COOKIE"))
    if (!this.open && RunnerSupport.atHome(suite.sub(suite.config(), "options"))["auth"] != null) {
      options.putAll(RunnerSupport.credential(KEY, SECRET))
      RunnerSupport.place(options, "auth.active", true)
    }
    options.putAll(merged(stated("options")))
    options["feature"] = features.values.toMutableList()
    this.client = ProjectNameSDK(RunnerSupport.filled(RunnerSupport.translated(options)))
    begin()
  }

  private fun logger(): Logger = Logger.getAnonymousLogger().apply {
    useParentHandlers = false
    level = Level.ALL
    addHandler(object : Handler() {
      override fun publish(line: LogRecord) {
        lines.append(line.message).append('\n')
      }

      override fun flush() {}

      override fun close() {}
    })
  }

  private fun runStep(step: Map<String, Any?>) {
    next(list(step["wire"]))
    if (!this::client.isInitialized || step["client"] != null) openClient(suite.sub(step, "client"))
    val explain = linkedMapOf<String, Any?>()
    val ctrl = merged(mapOf("explain" to explain), step["ctrl"])
    val began = System.nanoTime()
    var got: Any? = null
    var err: Throwable? = null
    val running = CALLS.submit(Callable { call(step, ctrl) })
    try {
      got = running.get(20, TimeUnit.SECONDS)
    } catch (failure: ExecutionException) {
      err = failure.cause
    }
    val took = (System.nanoTime() - began) / 1_000_000

    val out = suite.sub(step, "out")
    val want = suite.sub(out, "err")
    val token = token()
    this.last = token ?: this.last
    if (0 < left()) note("wire", listOf(left().toString() + " more were to follow"))
    if (took < count(out["took"])) note("out", listOf("it took no more than $took ms"))
    if (out["err"] != null && err == null) note("out", listOf("the call was to fail"))
    if (out["err"] == null && err != null) note("out", listOf("the call failed: " + CorpusCase.quoted(err)))
    val told = err as? SdkError
    for ((name, value) in mapOf("code" to told?.code, "status" to told?.status)) {
      note("out", differs(value, want.getOrDefault(name, CorpusCase.UNSAID), "the error.$name"))
    }
    val message = err?.message ?: ""
    note("out", misses(message, want["has"], want["lacks"], "the message $message"))
    for ((name, kept) in suite.sub(out, "kept")) {
      note("out", differs(this.client.features.firstOrNull { name == it.name }, kept, name))
    }
    note("out", outcome(out, got, token))

    // A token's own URL is all that shows a link.
    val lacks = OWN + STEM + list(this.kase["secret"])
    val shown = mapOf("error" to (err?.let { CorpusCase.quoted(it) } ?: ""), "explain" to text(explain),
      "log" to this.lines.toString(), "token" to text(merged(token, mapOf("url" to "")))) +
      this.client.features.associate { "feature " + it.name to text(it) }
    for ((name, text) in shown) note("secret", misses(text, null, lacks, "its $name"))
  }

  // Runs the steps of a case. What is wrong with it: a control must have a finding of
  // its own, and no other case has any.
  fun runSteps(): List<String> {
    try {
      for (step in list(this.kase["steps"])) runStep(step as Map<String, Any?>)
    } catch (err: Exception) {
      return listOf("threw: " + CorpusCase.quoted(err))
    }
    val control = this.kase["control"]
    val found = found()
    val other = found.filter { !it.startsWith("$control: ") }
    return if (control == null || other.size < found.size) other
    else listOf("the check that it is a control of found nothing")
  }

  companion object {
    fun featured(name: String): Boolean = suite.sub(suite.config(), "feature").containsKey(name)

    // The first plugin, feature or option of a case that this SDK does not have.
    fun lacksOf(kase: Map<String, Any?>, plugins: List<String>): String? {
      (plugins + list(kase["plugin"])).firstOrNull { !suite.has(it.toString()) }?.let { return it.toString() }
      for (client in listOf(kase) + list(kase["steps"]).map { suite.sub(it, "client") }) {
        list(client["feature"]).map { member(it, "name").toString() }.firstOrNull { !featured(it) }?.let { return it }
        suite.sub(client, "options").keys.firstOrNull { Option.OPTION[it]?.retired != null }?.let { return it }
      }
      return null
    }

    // Runs each case of a section that this SDK can drive, and says how many that were.
    fun runSection(name: String, missing: (Map<String, Any?>) -> String?,
      runCase: (Map<String, Any?>) -> List<String>) {
      val section = "feature.binary.$name"
      val held = suite.sub(suite.sub(suite.sub(RunnerSupport.loadTestSpec(), "feature"), "binary"), name)
      if (held.isEmpty()) {
        println("$section: no such section in this project's corpus")
        Assumptions.abort<Unit>("$section: no such section in this project's corpus")
      }
      val cases = list(held["set"]).map { it as Map<String, Any?> }
      assertFalse(cases.isEmpty(), "corpus section $section holds ZERO cases")

      val failed = mutableListOf<String>()
      var ran = 0
      for (kase in cases) {
        val lacking = missing(kase)
        if (lacking != null) {
          println("skip \"" + kase["name"] + "\": needs " + lacking + ", which this SDK does not have")
          continue
        }
        ran++
        runCase(kase).forEach { failed.add(kase["name"].toString() + ": " + it) }
      }
      println("$section: ran $ran of " + cases.size + " case(s)")
      if (failed.isNotEmpty()) fail<Unit>("$section: " + failed.size + " finding(s)\n" + failed.joinToString("\n"))
      Assumptions.assumeTrue(0 < ran, "$section: inert (this SDK can drive none of its cases)")
    }
  }
}
