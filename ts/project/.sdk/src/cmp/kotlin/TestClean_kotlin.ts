
import {
  Content,
  File,
  cleanSkips,
  cmp,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


import type { Model } from '@voxgig/apidef'


// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.
const TestClean = cmp(function TestClean(props: any) {
  const model: Model = props.ctx$.model
  const authFact = fact(model.main[KIT], 'auth')
  const target = props.target
  const kotlinpackage: string = props.kotlinpackage

  const SDK = model.const.Name + 'SDK'

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'CleanTest.' + target.ext }, () =>
    Content(render(kotlinpackage, SDK, auth, cleanSkips(model))))
})


type AuthSpec = { suppressed: boolean, where: string, name: string, basic: boolean }


function render(kotlinpackage: string, SDK: string, auth: AuthSpec,
  skips: { body: string, raw: string[], answer: string }): string {
  return `package ${kotlinpackage}.sdktest

// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.io.PrintWriter
import java.io.StringWriter
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.lang.reflect.Modifier
import java.net.Authenticator
import java.net.CookieHandler
import java.net.ProxySelector
import java.net.URI
import java.net.URLEncoder
import java.net.http.HttpClient
import java.net.http.HttpHeaders
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.time.Duration
import java.util.Optional
import java.util.TreeMap
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executor
import java.util.concurrent.Flow
import java.util.Base64
import java.util.function.Consumer
import java.util.function.Supplier
import java.util.logging.Handler
import java.util.logging.Level
import java.util.logging.LogRecord
import java.util.logging.Logger

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.Test

import javax.net.ssl.SSLContext
import javax.net.ssl.SSLParameters
import javax.net.ssl.SSLSession

import ${kotlinpackage}.core.Config
import ${kotlinpackage}.core.Context
import ${kotlinpackage}.core.Helpers
import ${kotlinpackage}.core.${SDK}
import ${kotlinpackage}.core.Response
import ${kotlinpackage}.core.Result
import ${kotlinpackage}.core.SdkEntity
import ${kotlinpackage}.core.SdkError
import ${kotlinpackage}.core.Spec
import ${kotlinpackage}.core.Utility
import ${kotlinpackage}.feature.BaseFeature
import ${kotlinpackage}.sdktest.FeatureHarness.fhHasFeature
import ${kotlinpackage}.utility.CleanConfig
import ${kotlinpackage}.utility.Json
import ${kotlinpackage}.utility.Option
import ${kotlinpackage}.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
class CleanTest {

  companion object {
    private var slotSkipSaid = false
  }

  // Generated: the credential's wire placement is fixed when the SDK is built.
  private val authSuppressed = ${auth.suppressed}
  private val authWhere = "${ktstr(auth.where)}"
  private val authName = "${ktstr(auth.name)}"

  private val canaryCredential = "CANARY-APIKEY-k9x2m7q4p1"
  private val canarySecret = "CANARY-SECRET-w3e8r5t2y6"
  private val canaryHeader = "CANARY-HEADER-z1x4c7v0b3"
  private val canaryValue = "CANARY-VALUE-n5m8b2v9c4"

  // The options the client's set binds, its credential's first.
  private val keys: List<String> = RunnerSupport.setIds(RunnerSupport.setOf())

  // The values a sweep's client registers. Where the client takes no
  // credential, nothing else registers the credential canary the scenarios quote.
  private val values: List<String> = listOf(canaryValue) + (if (keys.isEmpty()) listOf(canaryCredential) else listOf())

  private val mask = "[redacted]"

  private val noOp = "no operation of this SDK completes against a plain 200; nothing to sweep"

  // Generated: why no body of bytes is swept, "" where a write sends one, and
  // why no answer is.
  private val noBody = "${ktstr(skips.body)}"
  private val noAnswer = "${ktstr(skips.answer)}"

  // Generated: the operations that answer a plain call with text or bytes.
  private val rawAnswers = setOf<String>(${skips.raw.map((name) => '"' + ktstr(name) + '"').join(', ')})

  private val noLink = "no answer of this SDK hands out a link to a file; nothing to sweep"

  private fun b64(s: String): String =
    Base64.getEncoder().encodeToString(s.toByteArray(StandardCharsets.UTF_8))

  // Every other credential record holds a canary of its own, which the client
  // registers by the record's secret flag, wherever the model moves it.
  private val filled: List<String> = Option.OPTION.keys
    .filter { null != Option.walk(RunnerSupport.credential(canaryCredential, canarySecret),
      RunnerSupport.settingPath(it)) }

  private val records: List<Pair<String, String>> = Option.OPTION.entries
    .filter { it.value.active && it.value.secret && it.key !in filled }
    .mapIndexed { i, e -> e.key to "CANARY-RECORD$i-" + e.key.replace(Regex("[^A-Za-z0-9]"), "") + "-q7w3e1" }

  // Every form a canary can travel in.
  private val forms: List<String> = run {
    val out = mutableListOf<String>()
    for (v in listOf(canaryCredential, canarySecret, canaryHeader, canaryValue) + records.map { it.second }) {
      out.add(v)
      out.add(b64(v))
      out.add(URLEncoder.encode(v, StandardCharsets.UTF_8))
    }
    out.add(b64(canaryCredential + ":" + canarySecret))
    out
  }

  // The marker a body of bytes carries.
  private val content = "CANARY-CONTENT-b7n3v9x1c5"
  private val contentBytes = content.toByteArray(StandardCharsets.UTF_8)

  // The marker a response of bytes carries, as the default transport hands
  // on a body it read into text.
  private val answered = "CANARY-RESPONSE-k2m8q4w6z0"

  // A secret that the SDK is never told of, which only its field's name gives away.
  private val field = "CANARY-FIELD-h4g7j2k9l1"

  // Every value this SDK accepts as a raw body.
  private val carriers = linkedMapOf<String, () -> Any>(
    "ByteArray" to { contentBytes.copyOf() },
    "InputStream" to { ByteArrayInputStream(contentBytes) },
    "String" to { content },
  )

  class Sink(val name: String, val text: String)

  // Header maps keep the caller's spelling; the assertion should not care.
  private fun header(map: Any?, name: String): Any? {
    val m = Helpers.toMapAny(map) ?: return null
    for ((k, v) in m) {
      if (k.lowercase() == name.lowercase()) {
        return v
      }
    }
    return null
  }

  private fun leaks(text: String): List<String> = forms.filter { text.contains(it) }

  // The forms bytes travel in once copied: text, a list of byte values, hex,
  // base64 with or without its padding.
  private fun contentLeaks(text: String, marker: String = content): List<String> {
    val bytes = marker.toByteArray(StandardCharsets.UTF_8)
    val flat = text.replace(Regex("\\\\s+"), "")
    val found = mutableListOf<String>()
    if (text.contains(marker)) {
      found.add("text")
    }
    if (flat.contains(bytes.joinToString(","))) {
      found.add("byte values")
    }
    if (flat.lowercase().contains(bytes.joinToString("") { "%02x".format(it) })) {
      found.add("hex")
    }
    if (flat.contains(b64(marker).replace("=", ""))) {
      found.add("base64")
    }
    return found
  }

  // The SDK's own objects print their data, not a class name, so a raw spec
  // handed back with clean off shows what it holds. Bytes print as their
  // values wherever they sit, which is how a serialiser shows them.
  private fun plain(v: Any?): Any? = when (v) {
    is Spec -> linkedMapOf<String, Any?>(
      "method" to v.method, "url" to v.url, "path" to v.path,
      "headers" to v.headers, "query" to v.query, "body" to plain(v.body))
    is Result -> linkedMapOf<String, Any?>(
      "status" to v.status, "headers" to v.headers, "body" to v.body, "resdata" to v.resdata)
    is Response -> linkedMapOf<String, Any?>(
      "status" to v.status, "headers" to v.headers, "body" to plain(v.body))
    is SdkEntity -> v.data()
    is ByteArray -> v.map { it.toInt() }
    is Map<*, *> -> v.mapValues { plain(it.value) }
    is List<*> -> v.map { plain(it) }
    else -> v
  }

  // Every string a value holds, private fields included, as a debugger shows them.
  private fun dump(v: Any?, depth: Int = 0): String = when {
    v == null || 12 < depth -> ""
    v is String -> v
    v is Map<*, *> -> v.entries.joinToString(" ", "{", "}") {
      dump(it.key, depth + 1) + "=" + dump(it.value, depth + 1)
    }
    v is Iterable<*> -> v.joinToString(" ", "[", "]") { dump(it, depth + 1) }
    v.javaClass.name.startsWith("java.") || v.javaClass.name.startsWith("kotlin.") -> v.toString()
    else -> v.javaClass.declaredFields.filter { !Modifier.isStatic(it.modifiers) }
      .joinToString(" ", "{", "}") { f ->
        runCatching { f.trySetAccessible(); dump(f.get(v), depth + 1) }.getOrDefault("")
      }
  }

  private fun stack(err: Throwable): String {
    val sw = StringWriter()
    err.printStackTrace(PrintWriter(sw))
    return sw.toString()
  }

  private fun surfaces(name: String, v: Any?): List<Sink> {
    val out = mutableListOf<Sink>()
    val push = { kind: String, fn: () -> String ->
      try {
        out.add(Sink(name + ":" + kind, fn()))
      } catch (e: Throwable) {
      }
    }
    push("json") { Struct.jsonify(plain(v)) }
    push("string") { v.toString() }
    if (v is Throwable) {
      push("message") { v.message ?: "" }
      push("stack") { stack(v) }
    }
    if (v is SdkError) {
      push("map") { Struct.jsonify(plain(v.toMap())) }
      push("spec") { Struct.jsonify(plain(v.spec)) }
      push("result") { Struct.jsonify(plain(v.result)) }
    }
    if (v is Context) {
      push("record") { Struct.jsonify(plain(v.toMap())) }
    }
    return out
  }

  // Captures the serialised context from inside the pipeline: what a hook
  // author would hand to a logger.
  inner class CaptureFeature(private val sinks: MutableList<Sink>) :
    BaseFeature("capture", "0.0.1", true) {
    override fun preRequest(ctx: Context) { sinks.addAll(surfaces("ctx@PreRequest", ctx)) }
    override fun preResponse(ctx: Context) { sinks.addAll(surfaces("ctx@PreResponse", ctx)) }
    override fun preUnexpected(ctx: Context) { sinks.addAll(surfaces("ctx@PreUnexpected", ctx)) }
  }

  // A feature that fails from inside the pipeline, quoting the request it
  // saw in the code and the message. makeError cleans a failed stage, but
  // PreUnexpected fires inside makeError: what a hook throws there does not
  // pass through it.
  inner class ThrowFeature(private val unexpected: Boolean) :
    BaseFeature("throwhook", "0.0.1", true) {
    private fun saw(ctx: Context): RuntimeException {
      val saw = "hook saw " + Struct.jsonify(plain(ctx.spec))
      return ctx.makeError(saw, saw)
    }
    override fun preResponse(ctx: Context) { throw saw(ctx) }
    override fun preUnexpected(ctx: Context) {
      if (unexpected) {
        throw saw(ctx)
      }
    }
  }

  // A stream that fails while the caller iterates it, quoting a credential.
  inner class StreamThrowFeature : BaseFeature("streamthrow", "0.0.1", true) {
    override fun preDone(ctx: Context) {
      ctx.result?.stream = Supplier<Iterator<Any?>> {
        object : Iterator<Any?> {
          override fun hasNext(): Boolean = throw RuntimeException("stream saw " + canaryCredential)
          override fun next(): Any? = throw NoSuchElementException()
        }
      }
    }
  }

  // A stream that succeeds, yielding the result's items.
  inner class StreamOkFeature : BaseFeature("streamok", "0.0.1", true) {
    override fun preDone(ctx: Context) {
      val resdata = ctx.result?.resdata
      val items: List<Any?> = when (resdata) {
        is List<*> -> resdata.toList()
        null -> emptyList()
        else -> listOf(resdata)
      }
      ctx.result?.stream = Supplier<Iterator<Any?>> { items.iterator() }
    }
  }

  class Scenario(val name: String, val respond: (String, MutableMap<String, Any?>) -> Any?)

  private fun response(status: Int, data: Any?, headers: Map<String, String>?): MutableMap<String, Any?> {
    val h = linkedMapOf<String, Any?>("content-type" to "application/json")
    headers?.forEach { (k, v) -> h[k] = v }
    val out = linkedMapOf<String, Any?>()
    out["status"] = status
    out["statusText"] = if (status < 400) "OK" else "ERR"
    out["headers"] = h
    out["json"] = Supplier<Any?> { data }
    out["body"] = Struct.jsonify(data)
    return out
  }

  private val scenarios: List<Scenario> = listOf(
    Scenario("ok") { _, _ ->
      response(200, linkedMapOf<String, Any?>("id" to "i1", "name" to "n1"),
        mapOf("x-session-token" to "RESP-TOKEN-a1b2c3d4e5"))
    },
    Scenario("notfound") { _, _ ->
      response(404, linkedMapOf<String, Any?>("error" to "no such record"), null)
    },
    Scenario("server") { _, _ ->
      response(500, linkedMapOf<String, Any?>("error" to "boom"), null)
    },
    Scenario("transport") { url, _ ->
      throw RuntimeException("socket hang up (URL was: \\"" + url + "\\")")
    },
    Scenario("notjson") { _, _ ->
      val out = linkedMapOf<String, Any?>()
      out["status"] = 200
      out["statusText"] = "OK"
      out["headers"] = linkedMapOf<String, Any?>()
      out["json"] = Supplier<Any?> { null }
      out["body"] = "<html>"
      out
    },
  )

  // A response under the type it declares, as the default transport hands one
  // on: read into text, and marked where that did not parse.
  private fun textScenario(name: String, status: Int, type: String, text: String): Scenario {
    val parsed = Json.parseOrNull(text)
    return Scenario(name) { _, _ ->
      linkedMapOf<String, Any?>(
        "status" to status,
        "statusText" to (if (status < 400) "OK" else "ERR"),
        "headers" to linkedMapOf<String, Any?>("content-type" to type),
        "json" to Supplier<Any?> { parsed },
        "body" to text,
        "unreadable" to (parsed == null))
    }
  }

  private fun bytesScenario(status: Int, type: String) = textScenario("bytes", status, type, answered)

  // Offline, as every generated suite is: test mode resolves a required
  // server variable to test-<name>, and with the test feature off the
  // scenario's own transport answers.
  private fun offline(opts: Map<String, Any?>): MutableMap<String, Any?> {
    val out = LinkedHashMap<String, Any?>(opts)
    if (fhHasFeature("test")) {
      val feature = LinkedHashMap<String, Any?>(Helpers.toMapAny(opts["feature"]) ?: mapOf())
      val test = linkedMapOf<String, Any?>("active" to false)
      Helpers.toMapAny(feature["test"])?.let { test.putAll(it) }
      feature["test"] = test
      out["feature"] = feature
    }
    out["test"] = linkedMapOf<String, Any?>("active" to true)
    return out
  }

  // A client the sweep cannot build leaves nothing swept: a harness error, not
  // a leak.
  private fun construct(opts: Map<String, Any?>): ${SDK} =
    try {
      RunnerSupport.extendedClient(offline(opts))
    } catch (e: RuntimeException) {
      throw IllegalStateException(
        "clean harness: the client could not be constructed, so nothing was swept: " + e.message, e)
    }

  // A signing scheme places no credential in the request: its signature is
  // written on the transport's own copy, which no diagnostic reads.
  private val signs: Boolean by lazy {
    val sdk = construct(RunnerSupport.credential(canaryCredential, canarySecret))
    val name = Option.walk(RunnerSupport.atHome(sdk.options()), "auth.scheme")
    val set = RunnerSupport.sets().firstOrNull { null != name && name == it["name"] }
    null != set && Option.setSchemes(set).all { "hmac" == it["kind"] }
  }

  // Every diagnostic feature this SDK ships, each with a capturing sink.
  private fun diagnostics(sinks: MutableList<Sink>): MutableMap<String, Any?> {
    val capture = { name: String -> Consumer<Any?> { rec -> sinks.addAll(surfaces(name, rec)) } }

    val feature = linkedMapOf<String, Any?>()
    if (fhHasFeature("log")) {
      val logger = Logger.getLogger("clean-sweep-" + System.nanoTime())
      logger.useParentHandlers = false
      logger.level = Level.ALL
      logger.addHandler(object : Handler() {
        override fun publish(record: LogRecord) { sinks.addAll(surfaces("log", record.message)) }
        override fun flush() {}
        override fun close() {}
      })
      feature["log"] = linkedMapOf<String, Any?>("active" to true, "logger" to logger)
    }
    if (fhHasFeature("debug")) {
      val sink = capture("debug")
      feature["debug"] = linkedMapOf<String, Any?>("active" to true, "trace" to true, "sink" to sink)
    }
    if (fhHasFeature("audit")) {
      feature["audit"] = linkedMapOf<String, Any?>("active" to true, "sink" to capture("audit"))
    }
    if (fhHasFeature("telemetry")) {
      feature["telemetry"] = linkedMapOf<String, Any?>("active" to true, "exporter" to capture("telemetry"))
    }
    if (fhHasFeature("cost")) {
      feature["cost"] = linkedMapOf<String, Any?>("active" to true, "sink" to capture("cost"))
    }
    if (fhHasFeature("metrics")) {
      feature["metrics"] = linkedMapOf<String, Any?>("active" to true)
    }
    if (fhHasFeature("clienttrack")) {
      feature["clienttrack"] = linkedMapOf<String, Any?>("active" to true)
    }
    return feature
  }

  private fun makeSdk(scenario: Scenario, sinks: MutableList<Sink>, cleanopts: Map<String, Any?>?,
    vararg extra: BaseFeature, auth: MutableMap<String, Any?>? = null): ${SDK} {
    val feature = diagnostics(sinks)

    val clean = linkedMapOf<String, Any?>("values" to values)
    cleanopts?.forEach { (k, v) -> clean[k] = v }

    val fetcher: (Context, String, MutableMap<String, Any?>) -> Any? =
      { _, url, fetchdef -> scenario.respond(url, fetchdef) }

    val opts = RunnerSupport.credential(canaryCredential, canarySecret)
    for ((id, value) in records) RunnerSupport.place(opts, RunnerSupport.settingPath(id), value)
    opts["headers"] = linkedMapOf<String, Any?>("X-Custom-Token" to canaryHeader)
    opts["clean"] = clean
    opts["feature"] = feature
    opts["extend"] = mutableListOf<Any?>(CaptureFeature(sinks), *extra)
    opts["utility"] = linkedMapOf<String, Any?>("fetcher" to fetcher)
    if (auth != null) {
      opts["auth"] = auth
    }
    return construct(opts)
  }

  class Target(val accessor: Method, val op: String, val match: Map<String, Any?>,
    val point: Any? = null) {
    // The type the point it was found by declares for a raw body.
    val media: Any? = Struct.getpath(point, listOf("body", "media"))

    // The same operation passing more data, as an upload passes its body.
    fun with(data: Map<String, Any?>): Target = Target(accessor, op, match + data, point)
  }

  private fun accessors(): List<Method> =
    ${SDK}::class.java.methods
      .filter {
        SdkEntity::class.java.isAssignableFrom(it.returnType) &&
          it.parameterCount == 1 && Modifier.isPublic(it.modifiers)
      }
      .sortedBy { it.name }

  private fun entityOf(sdk: ${SDK}, m: Method): SdkEntity? =
    try {
      m.invoke(sdk, *arrayOf<Any?>(null)) as? SdkEntity
    } catch (e: Throwable) {
      null
    }

  private fun call(ent: SdkEntity, op: String, match: Map<String, Any?>,
    ctrl: MutableMap<String, Any?>?): Any? {
    val arg = LinkedHashMap<String, Any?>(match)
    return when (op) {
      "list" -> ent.list(arg, ctrl)
      "load" -> ent.load(arg, ctrl)
      "create" -> ent.create(arg, ctrl)
      "update" -> ent.update(arg, ctrl)
      "patch" -> ent.patch(arg, ctrl)
      "remove" -> ent.remove(arg, ctrl)
      else -> throw IllegalArgumentException("no such op: " + op)
    }
  }

  // Every path parameter an operation's points declare, filled in.
  private fun filled(entname: String, opname: String): Map<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    val points = Struct.getpath(Config.sharedConfig(), listOf("entity", entname, "op", opname, "points"))
    if (points !is List<*>) {
      return out
    }
    for (point in points) {
      val params = Struct.getpath(point, listOf("args", "params"))
      if (params is List<*>) {
        for (param in params) {
          val name = Struct.getprop(param, "name")
          if (name is String) {
            out[name] = "p1"
          }
        }
      }
    }
    return out
  }

  // The first operation that completes against a plain 200: with no
  // arguments, else with every path parameter its points declare filled in.
  // With data asked for, the first whose answer the SDK reads.
  private fun usableOp(data: Boolean): Target? {
    val plainFetch: (Context, String, MutableMap<String, Any?>) -> Any? =
      { _, _, _ -> response(200, linkedMapOf<String, Any?>("id" to "i1"), null) }
    val plain = construct(RunnerSupport.credential(canaryCredential).apply {
      put("utility", linkedMapOf<String, Any?>("fetcher" to plainFetch))
    })
    val entities = Helpers.toMapAny(Config.sharedConfig()["entity"]) ?: linkedMapOf()
    val rank = mapOf("list" to 0, "load" to 1)
    for (m in accessors()) {
      val inst = entityOf(plain, m) ?: continue
      val ecfg = Helpers.toMapAny(entities[inst.name]) ?: continue
      val ops = (Helpers.toMapAny(ecfg["op"]) ?: linkedMapOf()).keys.sortedBy { rank[it] ?: 2 }
      for (op in ops) {
        if (data && rawAnswers.contains(inst.name + "." + op)) {
          continue
        }
        for (match in listOf(linkedMapOf<String, Any?>(), filled(inst.name, op))) {
          try {
            call(entityOf(plain, m)!!, op, match, null)
            return Target(m, op, match)
          } catch (e: Throwable) {
            continue
          }
        }
      }
    }
    return null
  }

  // Nothing usable is a visible skip; the lane then misses the swept line.
  private fun usableOrSkip(): Target {
    val target = usableOp(false)
    assumeTrue(target != null, noOp)
    return target!!
  }

  private fun answeringOrSkip(): Target {
    val target = usableOp(true)
    assumeTrue(target != null, noAnswer)
    return target!!
  }

  // The first operation with a point that is wanted, with every path
  // parameter of that point filled in.
  private fun pointOp(wanted: (Any?, String) -> Boolean): Target? {
    val plain = construct(RunnerSupport.credential(canaryCredential))
    val entities = Helpers.toMapAny(Config.sharedConfig()["entity"]) ?: linkedMapOf()
    for (m in accessors()) {
      val inst = entityOf(plain, m) ?: continue
      val ecfg = Helpers.toMapAny(entities[inst.name]) ?: continue
      val opdefs = Helpers.toMapAny(ecfg["op"]) ?: continue
      for (op in opdefs.keys.sorted()) {
        val points = Struct.getprop(opdefs[op], "points", null) as? List<*> ?: continue
        for (point in points) {
          if (!wanted(point, op)) {
            continue
          }
          val match = linkedMapOf<String, Any?>()
          val params = Struct.getpath(point, listOf("args", "params"))
          if (params is List<*>) {
            for (param in params) {
              val name = Struct.getprop(param, "name", null)
              if (name is String) {
                match[name] = "p1"
              }
            }
          }
          val exist = Struct.getprop(Struct.getprop(point, "select", null), "exist", null)
          if (exist is List<*>) {
            for (key in exist) {
              match.putIfAbsent(key.toString(), "p1")
            }
          }
          val action = Struct.getprop(Struct.getprop(point, "select", null), "\\$action", null)
          if (action != null) {
            match["\\$action"] = action
          }
          return Target(m, op, match, point)
        }
      }
    }
    return null
  }

  // A write that sends a raw body the model marks binary.
  private fun binaryOp(): Target? = pointOp { point, op ->
    op in listOf("create", "patch", "update") && "raw" == Struct.getpath(point, listOf("body", "kind")) &&
      true == Struct.getpath(point, listOf("body", "binary"))
  }

  // An SDK without such a write is a visible skip, which prints no content line.
  private fun binaryOrSkip(): Target {
    val target = binaryOp()
    assertTrue(target != null || noBody.isNotEmpty(),
      "a write of this SDK sends a binary body, and no accessor reaches it")
    assumeTrue(target != null, noBody)
    return target!!
  }

  // One whose answer hands out a link to a file.
  private fun linkOp(): Target? = pointOp { point, _ -> Struct.getprop(point, "links", null) is List<*> }

  // The entity that a call resolves to is the caller's data, not a diagnostic.
  private fun withoutResult(sinks: List<Sink>): List<Sink> = sinks.filter { !it.name.startsWith("result:") }

  // What the transport was handed, as text.
  private fun sentText(body: Any?): String = when (body) {
    is ByteArray -> String(body, StandardCharsets.UTF_8)
    is InputStream -> String(body.readBytes(), StandardCharsets.UTF_8)
    else -> body.toString()
  }

  private fun body(record: Any?): Any? = Helpers.toMapAny(record)?.get("body")

  private fun drive(sdk: ${SDK}, target: Target, ctrl: MutableMap<String, Any?>?, sinks: MutableList<Sink>): Throwable? {
    // A caller may keep the record it passed rather than read ctrl's entry.
    val held = ctrl?.get("explain")
    val entity = entityOf(sdk, target.accessor)!!
    var out: Any? = null
    var err: Throwable? = null
    try {
      out = call(entity, target.op, target.match, ctrl)
    } catch (e: Throwable) {
      err = e
    }
    if (err != null) {
      sinks.addAll(surfaces("error", err))
    }
    if (out != null) {
      sinks.addAll(surfaces("result", out))
    }
    // Raw, as a caller copying the match into another query reads it.
    sinks.addAll(surfaces("match", entity.match()))
    val explain = ctrl?.get("explain")
    if (explain != null) {
      sinks.addAll(surfaces("explain", explain))
    }
    if (held != null && held !== explain) {
      sinks.addAll(surfaces("explain:held", held))
    }
    return err
  }

  // A capability URL: another origin's presigned address, with a marker in
  // its path and in a query value.
  private val capHost = "files.example.net"
  private val capPath = "CANARY-CAPPATH-r6t1y8u3i5"
  private val capSig = "CANARY-CAPSIG-o2p7a4s9d3"
  // What a signed URL states beside its signature, which no mask may hide.
  private val plainWords =
    listOf("host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin")
  private val capability = "https://" + capHost + "/" + capPath + "/object.bin?sig=" + capSig +
    plainWords.withIndex().joinToString("") { (i, word) ->
      "&x" + i + "=" + URLEncoder.encode(word, StandardCharsets.UTF_8).replace("+", "%20")
    }

  private val noSlot = "this SDK declares no binary slot"

  private val capForms: List<String> = listOf(capPath, capSig).flatMap {
    listOf(it, b64(it), URLEncoder.encode(it, StandardCharsets.UTF_8))
  }

  private fun capabilityLeaks(text: String): List<String> = capForms.filter { text.contains(it) }

  // The texts a client masks that are ones the capability URL holds.
  private fun kept(sdk: ${SDK}): List<String> =
    (sdk.getRootCtx().cleancfg as CleanConfig).values.filter { text ->
      capability.contains(text) || plainWords.any { it.contains(text) }
    }

  // A response transform that takes a part of the body.
  private val bodyPart = Regex("\`body\\\\.(.+)\`")

  // An answer that holds the link wherever the point says one stands, in the
  // record its response transform takes.
  private fun linkScenario(target: Target, status: Int): Scenario {
    val record = linkedMapOf<String, Any?>("id" to "i1")
    val headers = linkedMapOf<String, String>()
    for (link in Struct.getprop(target.point, "links", null) as List<*>) {
      val at = Struct.getprop(link, "url", null).toString()
      if (at.startsWith("header:")) {
        // Another URL than the record's, which its mask would hide.
        headers[at.substring(7).lowercase()] = capability.replace(capHost, "other.example.net")
      } else {
        RunnerSupport.place(record, at, capability)
      }
    }
    val answer: Any = if ("list" == target.op) listOf(record) else record
    val part = bodyPart.matchEntire(Struct.getpath(target.point, listOf("transform", "res")).toString())
    val whole = linkedMapOf<String, Any?>()
    part?.let { RunnerSupport.place(whole, it.groupValues[1], answer) }
    return Scenario("link") { _, _ -> response(status, if (part == null) answer else whole, headers) }
  }

  // One transfer this SDK can make: a slot's read or a slot's write.
  class Slot(val accessor: Method, val slot: String, val way: String,
    val match: Map<String, Any?>, val media: String?)

  private fun binarySlots(): List<Slot> {
    val probe = construct(RunnerSupport.credential(canaryCredential))
    val entities = Helpers.toMapAny(Config.sharedConfig()["entity"]) ?: linkedMapOf()
    val out = mutableListOf<Slot>()
    for (m in accessors()) {
      val inst = entityOf(probe, m) ?: continue
      if (inst.javaClass.methods.none { "binary" == it.name }) {
        continue
      }
      val opdefs = Helpers.toMapAny(Struct.getprop(entities[inst.name], "op", null)) ?: continue
      // As the generator defines a slot: an unnamed write is one only beside an
      // unnamed read, and a slot is written by its first writer.
      val reads = mutableListOf<String>()
      val written = mutableListOf<String>()
      for (opname in listOf("load", "update", "patch", "create")) {
        val points = Struct.getprop(opdefs[opname], "points", null) as? List<*> ?: continue
        for (point in points) {
          val res = Struct.getprop(point, "response", null)
          val body = Struct.getprop(point, "body", null)
          val action = Struct.getprop(Struct.getprop(point, "select", null), "\\$action", null)
          val slotname = action as? String ?: ""
          val read = "load" == opname && "raw" == Struct.getprop(res, "kind", null) &&
            true == Struct.getprop(res, "binary", null)
          val write = "load" != opname && "raw" == Struct.getprop(body, "kind", null) &&
            true == Struct.getprop(body, "binary", null) && slotname !in written &&
            ("" != slotname || "" in reads)
          if (read) {
            reads.add(slotname)
          }
          if (write) {
            written.add(slotname)
          }
          if (!read && !write) {
            continue
          }
          val match = linkedMapOf<String, Any?>()
          val params = Struct.getpath(point, listOf("args", "params"))
          if (params is List<*>) {
            for (param in params) {
              val name = Struct.getprop(param, "name", null)
              if (name is String) {
                match[name] = "p1"
              }
            }
          }
          val exist = Struct.getprop(Struct.getprop(point, "select", null), "exist", null)
          if (exist is List<*>) {
            for (key in exist) {
              match.putIfAbsent(key.toString(), "p1")
            }
          }
          val media = Struct.getprop(if (read) res else body, "media", null)
          out.add(Slot(m, slotname, if (read) "read" else "write", match, media as? String))
        }
      }
    }
    return out
  }

  // What the other origin answers once the redirect is followed.
  class Far(val name: String, val status: Int)

  private val far = listOf(Far("ok", 200), Far("denied", 403), Far("transport", 0))

  // The JDK client, scripted: the API redirects every transfer to the
  // capability URL, and that origin answers as far does. The redirect is
  // followed only by the SDK's own transport, which reaches the network
  // through this client, so it stands in for it.
  inner class StubClient(private val far: Far, private val slot: Slot,
    private val hops: MutableList<String>) : HttpClient() {

    override fun <T> send(req: HttpRequest, handler: HttpResponse.BodyHandler<T>): HttpResponse<T> {
      val href = req.uri().toString()
      hops.add(href)
      val status: Int
      val headers = TreeMap<String, List<String>>()
      var body = ByteArray(0)
      if (!href.startsWith("https://" + capHost + "/")) {
        status = if ("GET" == req.method()) 302 else 307
        headers["location"] = listOf(capability)
      } else if (0 == far.status) {
        throw IOException("fetch failed (URL was: " + href + ")")
      } else {
        status = far.status
        val bytes = 200 == status && "read" == slot.way
        headers["content-type"] = listOf(if (bytes && slot.media != null) slot.media else "application/json")
        headers["content-location"] = listOf(href)
        // Written unescaped, so the URL appears in the body as it is.
        body = (if (bytes) content
          else if (200 == status) "{\\"id\\":\\"p1\\"}"
          else "{\\"error\\":\\"signature expired\\",\\"url\\":\\"" + href + "\\"}")
          .toByteArray(StandardCharsets.UTF_8)
      }
      val hh = HttpHeaders.of(headers) { _, _ -> true }
      val code = status
      val sub = handler.apply(object : HttpResponse.ResponseInfo {
        override fun statusCode(): Int = code
        override fun headers(): HttpHeaders = hh
        override fun version(): HttpClient.Version = HttpClient.Version.HTTP_1_1
      })
      val sent = body
      sub.onSubscribe(object : Flow.Subscription {
        private var done = false
        override fun request(n: Long) {
          if (done) {
            return
          }
          done = true
          if (sent.isNotEmpty()) {
            sub.onNext(listOf(ByteBuffer.wrap(sent)))
          }
          sub.onComplete()
        }
        override fun cancel() { done = true }
      })
      val value = sub.body.toCompletableFuture().join()
      return object : HttpResponse<T> {
        override fun statusCode(): Int = code
        override fun request(): HttpRequest = req
        override fun previousResponse(): Optional<HttpResponse<T>> = Optional.empty()
        override fun headers(): HttpHeaders = hh
        override fun body(): T = value
        override fun sslSession(): Optional<SSLSession> = Optional.empty()
        override fun uri(): URI = req.uri()
        override fun version(): HttpClient.Version = HttpClient.Version.HTTP_1_1
      }
    }

    override fun <T> sendAsync(req: HttpRequest, handler: HttpResponse.BodyHandler<T>):
      CompletableFuture<HttpResponse<T>> =
      try {
        CompletableFuture.completedFuture(send(req, handler))
      } catch (e: Exception) {
        CompletableFuture.failedFuture(e)
      }

    override fun <T> sendAsync(req: HttpRequest, handler: HttpResponse.BodyHandler<T>,
      push: HttpResponse.PushPromiseHandler<T>?): CompletableFuture<HttpResponse<T>> =
      sendAsync(req, handler)

    override fun cookieHandler(): Optional<CookieHandler> = Optional.empty()
    override fun connectTimeout(): Optional<Duration> = Optional.empty()
    override fun followRedirects(): HttpClient.Redirect = HttpClient.Redirect.NEVER
    override fun proxy(): Optional<ProxySelector> = Optional.empty()
    override fun sslContext(): SSLContext? = null
    override fun sslParameters(): SSLParameters = SSLParameters()
    override fun authenticator(): Optional<Authenticator> = Optional.empty()
    override fun version(): HttpClient.Version = HttpClient.Version.HTTP_1_1
    override fun executor(): Optional<Executor> = Optional.empty()
  }

  // The transport's client for a request with no proxy and no TLS trust.
  private val directClient = "\\n\\n"

  private fun <R> withClient(client: HttpClient, fn: () -> R): R {
    val field = Class.forName("${kotlinpackage}.utility.FetcherKt").getDeclaredField("clients")
    field.isAccessible = true
    val clients = field.get(null) as MutableMap<String, HttpClient>
    val was = clients.put(directClient, client)
    try {
      return fn()
    } finally {
      if (was == null) {
        clients.remove(directClient)
      } else {
        clients[directClient] = was
      }
    }
  }

  // Asks each call, once it has its answer, whether it hides the plain words.
  inner class PlainFeature(private val seen: MutableList<String>) :
    BaseFeature("plain", "0.0.1", true) {
    override fun preResponse(ctx: Context) {
      seen.add(ctx.utility!!.clean(ctx, plainWords.joinToString(" ")).toString())
    }
  }

  // A live client, as a transfer's redirect is followed only live; the other
  // origin is one a write may follow to when listed.
  private fun capabilitySdk(sinks: MutableList<Sink>, listed: Boolean,
    cleanopts: Map<String, Any?>?, vararg extra: BaseFeature): ${SDK} {
    val feature = diagnostics(sinks)
    feature["binary"] = linkedMapOf<String, Any?>("active" to false,
      "hosts" to (if (listed) mutableListOf<Any?>(capHost) else mutableListOf<Any?>()))
    // Live, a signing scheme is refused without its feature.
    if (signs) {
      feature["hmac"] = linkedMapOf<String, Any?>("active" to true)
    }
    val clean = linkedMapOf<String, Any?>("values" to values)
    cleanopts?.forEach { (k, v) -> clean[k] = v }
    return RunnerSupport.extendedClient(RunnerSupport.credential(canaryCredential, canarySecret).apply {
      put("base", "https://api.example.test")
      put("feature", feature)
      put("extend", mutableListOf<Any?>(CaptureFeature(sinks), *extra))
      put("clean", clean)
    })
  }

  private fun transfer(sdk: ${SDK}, slot: Slot, ctrl: MutableMap<String, Any?>,
    sinks: MutableList<Sink>): Throwable? {
    val held = ctrl["explain"]
    var ent: SdkEntity? = null
    var out: Any? = null
    var err: Throwable? = null
    try {
      val made = entityOf(sdk, slot.accessor)!!
      ent = made
      made.data(LinkedHashMap(slot.match))
      made.match(LinkedHashMap(slot.match))
      // Reached by reflection: an SDK with no slot has no handle class.
      val handle = if ("" == slot.slot) made.javaClass.getMethod("binary").invoke(made)
        else made.javaClass.getMethod("binary", String::class.java).invoke(made, slot.slot)
      out = if ("read" == slot.way)
        handle.javaClass.getMethod("bytes", Map::class.java, Map::class.java)
          .invoke(handle, null, ctrl)
      else handle.javaClass.getMethod("put", Any::class.java, Map::class.java, Map::class.java)
        .invoke(handle, contentBytes.copyOf(), null, ctrl)
    } catch (e: InvocationTargetException) {
      err = e.cause ?: e
    } catch (e: Throwable) {
      err = e
    }
    if (err != null) {
      sinks.addAll(surfaces("error", err))
    }
    if (out != null) {
      sinks.addAll(surfaces("result", out))
    }
    if (ent != null) {
      sinks.addAll(surfaces("match", ent.match()))
    }
    val explain = ctrl["explain"]
    if (explain != null) {
      sinks.addAll(surfaces("explain", explain))
    }
    if (held != null && held !== explain) {
      sinks.addAll(surfaces("explain:held", held))
    }
    sinks.addAll(surfaces("sdk", sdk))
    return err
  }

  // No slot is a visible skip, said once, with the capability line at zero.
  private fun slotsOrSkip(): List<Slot> {
    val slots = binarySlots()
    if (slots.isEmpty() && !slotSkipSaid) {
      slotSkipSaid = true
      println("clean: capability skipped, " + noSlot)
      println("clean: capability swept 0 surface(s), 0 leak(s)")
    }
    assumeTrue(slots.isNotEmpty(), noSlot)
    return slots
  }

  @Test
  fun noCredentialLeavesTheSdkInAnyForm() {
    val target = usableOrSkip()

    val sinks = mutableListOf<Sink>()
    val errors = linkedMapOf<String, Throwable>()
    val explains = linkedMapOf<String, MutableMap<String, Any?>>()

    for (scenario in scenarios) {
      for (variant in listOf("throw", "explain", "nothrow")) {
        val sdk = makeSdk(scenario, sinks, null)
        val ctrl: MutableMap<String, Any?>? = when (variant) {
          "throw" -> null
          "explain" -> linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>())
          else -> linkedMapOf<String, Any?>("throw" to false, "explain" to linkedMapOf<String, Any?>())
        }
        val err = drive(sdk, target, ctrl, sinks)
        val key = scenario.name + "/" + variant
        if (err != null) {
          errors[key] = err
        }
        val explain = Helpers.toMapAny(ctrl?.get("explain"))
        if (explain != null) {
          explains[key] = explain
        }
        sinks.addAll(surfaces("sdk", sdk))
      }
    }

    // A name given at run time replaces the declared one: the match leaves
    // out whichever name prepareAuth placed. A set of several schemes takes
    // no name.
    if (Option.setSchemes(RunnerSupport.setOf()).size < 2) {
      drive(makeSdk(scenarios[0], sinks, null, auth = linkedMapOf<String, Any?>("name" to "zzcred")),
        target, null, sinks)
    }

    // No clean option at all: the schema defaults still apply.
    val bareFetch: (Context, String, MutableMap<String, Any?>) -> Any? =
      { _, url, fetchdef -> scenarios[1].respond(url, fetchdef) }
    val bare = construct(RunnerSupport.credential(canaryCredential, canarySecret).apply {
      put("headers", linkedMapOf<String, Any?>("X-Custom-Token" to canaryHeader))
      put("utility", linkedMapOf<String, Any?>("fetcher" to bareFetch))
    })
    assertNotNull(drive(bare, target, null, sinks), "the 404 should fail")

    // A credential mistyped as a map, where a scheme binds one. The kotlin
    // validator collects its errors and substitutes the default rather than
    // rejecting, so there is no rejection to sweep: sweep the client, and
    // what clean makes of the value should anything quote it.
    if (keys.isNotEmpty()) try {
      val mistyped = ${SDK}(RunnerSupport.atPath(offline(RunnerSupport.credential(
        linkedMapOf<String, Any?>("value" to canaryCredential)).apply {
        put("clean", linkedMapOf<String, Any?>("values" to listOf(canaryValue)))
      })))
      sinks.addAll(surfaces("mistyped", mistyped))
      sinks.addAll(surfaces("mistyped:quoted",
        mistyped.getUtility().clean(mistyped.getRootCtx(), "found map: " + canaryCredential)))
    } catch (e: RuntimeException) {
      sinks.addAll(surfaces("mistyped:rejected", e))
    }

    // A number is registered as the text the refusal quotes it in.
    val numbered = (if (keys.isEmpty()) listOf() else listOf<Any>(918273645, 0.00005)).map { number ->
      try {
        ${SDK}(RunnerSupport.atPath(offline(RunnerSupport.credential(number))))
        ""
      } catch (e: RuntimeException) {
        e.message ?: ""
      }
    }

    for (unexpected in listOf(false, true)) {
      val hooked = makeSdk(scenarios[0], sinks, null, ThrowFeature(unexpected))
      assertNotNull(drive(hooked, target, linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>()), sinks),
        "the throwing hook should fail the operation")
    }

    // Iterating a stream runs inside the same catch path as the operation,
    // and the explain record the caller passed is cleaned however it ends.
    for ((name, extra) in listOf<Pair<String, Array<BaseFeature>>>(
      Pair("stream", arrayOf(StreamThrowFeature())),
      Pair("stream-ok", arrayOf(StreamOkFeature())),
      Pair("stream-plain", arrayOf()))) {
      val streaming = entityOf(makeSdk(scenarios[0], sinks, null, *extra), target.accessor)!!
      val explain = linkedMapOf<String, Any?>()
      var streamerr: Throwable? = null
      try {
        streaming.stream(target.op, linkedMapOf<String, Any?>("reqmatch" to LinkedHashMap(target.match)),
          linkedMapOf<String, Any?>("ctrl" to linkedMapOf<String, Any?>("explain" to explain)))
          .forEach { }
      } catch (e: Throwable) {
        streamerr = e
      }
      assertEquals("stream" == name, streamerr != null, name + ": only the failing stream throws")
      if (streamerr != null) {
        sinks.addAll(surfaces(name, streamerr))
      }
      assertTrue(explain.isNotEmpty(), name + ": the explain record was not filled")
      sinks.addAll(surfaces(name + ":explain", explain))
    }

    // The raw path returns its failure rather than throwing it.
    val raw = makeSdk(scenarios[3], sinks, null).direct(linkedMapOf<String, Any?>("path" to "raw"))
    assertTrue(false == raw["ok"] && raw["err"] is Throwable,
      "a transport failure should fail direct() with an error")
    sinks.addAll(surfaces("direct", raw["err"]))

    // A registered value used as a property name is masked; names that mask
    // alike are kept apart.
    val probe = makeSdk(scenarios[0], sinks, null)
    val named = probe.getUtility().clean(probe.getRootCtx(),
      linkedMapOf<String, Any?>(canaryValue to 1, canaryHeader to 2, "plain" to 3))
    sinks.addAll(surfaces("named", named))

    // The clean registry holds every credential in plain form, and is no option.
    val held = RunnerSupport.atHome(construct(RunnerSupport.credential(canaryCredential)).options())
    val helddump = dump(held)
    assertEquals(if (keys.isEmpty()) null else canaryCredential, keys.firstOrNull()?.let { Option.walk(held, it) })
    assertEquals(listOf<String>(), leaks(helddump.replaceFirst(canaryCredential, "")),
      "options() carries a credential beyond the option the caller set: " + helddump)

    val leaked = sinks
      .map { Pair(it.name, leaks(it.text)) }
      .filter { it.second.isNotEmpty() }

    println("clean: swept " + sinks.size + " surface(s), " + leaked.size + " leak(s)")
    println("clean: " + records.size + " other credential record(s) carried a canary" +
      (if (records.isEmpty()) "" else ": " + records.joinToString(", ") { RunnerSupport.pathOf(it.first) }))

    assertEquals(0, leaked.size, "credential leaked through: " +
      leaked.joinToString("; ") { it.first + " [" + it.second.joinToString(", ") + "]" })

    for (text in numbered) {
      assertTrue(text.contains(mask) && !text.contains(Regex("(?i)918273645|5.0e-5|0.00005")),
        "a numeric credential: " + text)
    }
    assertEquals(linkedMapOf<String, Any?>(mask to 1, mask + "#1" to 2, "plain" to 3), named)

    // The positive half: the slot the credential travelled in is masked,
    // and an unregistered token in a response header is masked by name.
    val notfound = errors["notfound/throw"]
    assertNotNull(notfound, "the 404 scenario must throw")
    assertTrue(notfound is SdkError, "the 404 scenario should throw an SdkError, got " + notfound)
    val nf = notfound as SdkError
    assertEquals(404, nf.status)
    val spec = Helpers.toMapAny(nf.spec) ?: linkedMapOf()
    if (!authSuppressed && !signs) {
      if ("query" == authWhere) {
        assertEquals(mask, header(spec["query"], authName))
      } else if ("cookie" == authWhere) {
        assertTrue(header(spec["headers"], "cookie").toString().contains(mask),
          "cookie: " + header(spec["headers"], "cookie"))
      } else {
        assertTrue(header(spec["headers"], authName).toString().endsWith(mask),
          authName + ": " + header(spec["headers"], authName))
      }
    }
    assertEquals(mask, header(spec["headers"], "x-custom-token"))

    val explained = explains["ok/explain"] ?: linkedMapOf()
    val result = Helpers.toMapAny(explained["result"])
    assertNotNull(result, "the explain record should carry the result")
    assertEquals(mask, header(result!!["headers"], "x-session-token"))
  }

  @Test
  fun theSweepCanSeeALeakCleanSwitchedOffShowsTheCredential() {
    val target = usableOrSkip()

    val sinks = mutableListOf<Sink>()
    val sdk = makeSdk(scenarios[1], sinks, mapOf("active" to false))
    val err = drive(sdk, target, null, sinks)
    assertNotNull(err)

    // Explaining a failure must not cost it its error.
    val explained = drive(makeSdk(scenarios[1], mutableListOf(), mapOf("active" to false)), target,
      linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>()), mutableListOf())
    assertEquals(err?.message, explained?.message, "with clean off, explain lost the error")

    val leaked = sinks.filter { leaks(it.text).isNotEmpty() }
    assertTrue(leaked.isNotEmpty(), "with clean off, nothing showed the canary: the sweep is blind")

    if (!authSuppressed && !signs) {
      val text = Struct.jsonify(plain((err as? SdkError)?.spec))
      // Of two schemes that share a name, only the later one's value goes out.
      val given = listOf(canaryCredential, canarySecret, b64(canaryCredential + ":" + canarySecret)) +
        records.map { it.second }
      assertTrue(given.any { text.contains(it) }, "the raw spec should carry the credential when clean is off")
    }
  }

  @Test
  fun noBodyOfBytesLeavesTheSdkInAnyForm() {
    val target = binaryOrSkip()

    val sinks = mutableListOf<Sink>()
    val sent = linkedMapOf<String, Any?>()
    val errors = linkedMapOf<String, Throwable>()
    val explains = linkedMapOf<String, MutableMap<String, Any?>>()

    for ((carrier, make) in carriers) {
      for (scenario in scenarios.subList(0, 4)) {
        for (variant in listOf("throw", "explain", "nothrow")) {
          val key = carrier + "/" + scenario.name + "/" + variant
          // The transport is where the bytes are meant to arrive, whole.
          val seen = Scenario(scenario.name) { url, fetchdef ->
            sent[key] = fetchdef["body"]
            scenario.respond(url, fetchdef)
          }
          val sdk = makeSdk(seen, sinks, null)
          val ctrl: MutableMap<String, Any?>? = when (variant) {
            "throw" -> null
            "explain" -> linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>())
            else -> linkedMapOf<String, Any?>("throw" to false, "explain" to linkedMapOf<String, Any?>())
          }
          val err = drive(sdk, target.with(mapOf("\\$body" to make())), ctrl, sinks)
          if (err != null) {
            errors[key] = err
          }
          val explain = Helpers.toMapAny(ctrl?.get("explain"))
          if (explain != null) {
            explains[key] = explain
          }
          sinks.addAll(surfaces("sdk", sdk))
        }
      }
    }

    val leaked = sinks
      .map { Pair(it.name, contentLeaks(it.text)) }
      .filter { it.second.isNotEmpty() }

    println("clean: content swept " + sinks.size + " surface(s), " + leaked.size + " leak(s)")

    assertEquals(0, leaked.size, "a body of bytes leaked through: " +
      leaked.joinToString("; ") { it.first + " [" + it.second.joinToString(", ") + "]" })

    // The positive half: where the body was, what describes it now is, and
    // the request is untouched. A stream is read into bytes before the
    // request is built, so its body is described as bytes too.
    val desc = linkedMapOf<String, Any?>(
      "binary\\$" to "bytes", "size" to contentBytes.size, "type" to target.media)
    for (carrier in carriers.keys) {
      assertEquals(content, sentText(sent[carrier + "/notfound/throw"]),
        carrier + ": the transport was handed something else")
      val failed = errors[carrier + "/notfound/throw"] as? SdkError
      assertNotNull(failed, carrier + ": the 404 scenario must throw the SDK error")
      assertEquals(desc, body(failed!!.spec), carrier + ": the thrown spec")
      assertEquals(content, sentText(failed.ctx?.spec?.body),
        carrier + ": the live request was changed")
      val explained = explains[carrier + "/ok/explain"]
      assertNotNull(explained, carrier + ": the explain record")
      assertEquals(desc, body(explained!!["spec"]), carrier + ": the explain record")
      // The explained fetch keeps the size of what was sent, never the body.
      val fetched = Helpers.toMapAny(explained["fetchdef"])
      assertNotNull(fetched, carrier + ": the explained fetch")
      assertTrue(!fetched!!.containsKey("body"), carrier + ": the explained fetch keeps the body")
      assertEquals(contentBytes.size, fetched["bodySize"], carrier + ": the explained fetch")
    }

    // By type, wherever it sits and whatever the operation: a stream is
    // described without being read, and a sensitive name still masks.
    val bytes = linkedMapOf<String, Any?>("binary\\$" to "bytes", "size" to contentBytes.size)
    val probe = makeSdk(scenarios[0], mutableListOf(), null)
    val unread = ByteArrayInputStream(contentBytes)
    assertEquals(
      linkedMapOf<String, Any?>(
        "upload" to linkedMapOf<String, Any?>("binary\\$" to "stream"),
        "parts" to listOf(bytes), "token" to mask),
      probe.getUtility().clean(probe.getRootCtx(), linkedMapOf<String, Any?>(
        "upload" to unread, "parts" to listOf(contentBytes.copyOf()),
        "token" to contentBytes.copyOf())))
    assertEquals(contentBytes.size, unread.available(), "clean read from the stream")

    // An error is cleaned in place, and what it holds is described.
    val held = SdkError("held", "upload failed", null)
    held.spec = linkedMapOf<String, Any?>("body" to contentBytes.copyOf())
    held.result = contentBytes.copyOf()
    assertTrue(held === probe.getUtility().clean(probe.getRootCtx(), held))
    assertEquals(linkedMapOf<String, Any?>("body" to bytes), held.spec)
    assertEquals(bytes, held.result)

    // By the model: the body is described wherever it sits in what is
    // cleaned, other text stays, and a string cleaned alone stays a string.
    val opctx = (errors["String/notfound/throw"] as SdkError).ctx!!
    assertEquals(linkedMapOf<String, Any?>("held" to listOf(desc), "note" to "kept"),
      opctx.utility!!.clean(opctx,
        linkedMapOf<String, Any?>("held" to listOf(content), "note" to "kept")))
    assertEquals(content, opctx.utility!!.clean(opctx, content))
    assertEquals(linkedMapOf<String, Any?>("held" to content),
      probe.getUtility().clean(probe.getRootCtx(), linkedMapOf<String, Any?>("held" to content)))
  }

  @Test
  fun theSweepCanSeeABodyCleanSwitchedOffShowsTheBytes() {
    val target = binaryOrSkip()

    for ((carrier, make) in carriers) {
      val sinks = mutableListOf<Sink>()
      val sdk = makeSdk(scenarios[1], sinks, mapOf("active" to false))
      val err = drive(sdk, target.with(mapOf("\\$body" to make())), null, sinks)
      assertNotNull(err, carrier + ": the 404 scenario must throw")
      val leaked = sinks.filter { contentLeaks(it.text).isNotEmpty() }
      assertTrue(leaked.isNotEmpty(),
        carrier + ": with clean off, nothing showed the bytes: the sweep is blind")
    }
  }

  @Test
  fun noResponseOfBytesLeavesTheSdkInAnyForm() {
    val target = answeringOrSkip()

    val sinks = mutableListOf<Sink>()
    val errors = linkedMapOf<String, Throwable>()

    for (status in listOf(200, 404, 500)) {
      for (variant in listOf("throw", "explain", "nothrow")) {
        val sdk = makeSdk(bytesScenario(status, "audio/wav"), sinks, null)
        val ctrl: MutableMap<String, Any?>? = when (variant) {
          "throw" -> null
          "explain" -> linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>())
          else -> linkedMapOf<String, Any?>("throw" to false, "explain" to linkedMapOf<String, Any?>())
        }
        val err = drive(sdk, target, ctrl, sinks)
        if (err != null) {
          errors[status.toString() + "/" + variant] = err
        }
        sinks.addAll(surfaces("sdk", sdk))
      }
    }

    val leaked = sinks
      .map { Pair(it.name, contentLeaks(it.text, answered)) }
      .filter { it.second.isNotEmpty() }

    println("clean: response swept " + sinks.size + " surface(s), " + leaked.size + " leak(s)")

    assertEquals(0, leaked.size, "a response of bytes leaked through: " +
      leaked.joinToString("; ") { it.first + " [" + it.second.joinToString(", ") + "]" })

    // The failure still names what it could not read.
    val failed = errors["200/throw"] as? SdkError
    assertNotNull(failed, "a response of bytes must fail the operation")
    assertEquals("response_content_type", failed!!.code)
    assertTrue((failed.message ?: "").contains("audio/wav"),
      "the error does not name the type: " + failed.message)
  }

  @Test
  fun theSweepCanSeeAResponseCleanSwitchedOffShowsTheBytes() {
    val target = answeringOrSkip()

    val sinks = mutableListOf<Sink>()
    val sdk = makeSdk(bytesScenario(200, "audio/wav"), sinks, mapOf("active" to false))
    val err = drive(sdk, target, null, sinks)
    assertNotNull(err, "a response of bytes must fail the operation")
    val leaked = sinks.filter { contentLeaks(it.text, answered).isNotEmpty() }
    assertTrue(leaked.isNotEmpty(), "with clean off, nothing showed the response: the sweep is blind")
  }

  // Each text states the canary in a field that a cleaned structure masks by name.
  private val answers = linkedMapOf(
    "json" to ("application/json" to
      """{ "id":"i1", "access_token" : "$field", "size": 12345678901234567890 }"""),
    "nested" to ("application/json" to
      Struct.jsonify(mapOf("id" to "i1", "note" to Struct.jsonify(mapOf("password" to field))))),
    "events" to ("text/event-stream" to
      "data: {\\"token\\":\\"$field\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n"),
    "lines" to ("application/json" to "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"$field\\"}\\n"),
    "cut" to ("application/json" to """{"id":"i1","access_token":"$field"""),
  )

  @Test
  fun noFieldOfAnAnswerLeavesTheSdkInItsText() {
    val target = answeringOrSkip()

    val sinks = mutableListOf<Sink>()
    val texts = linkedMapOf<String, Any?>()

    for ((name, answer) in answers) {
      for (status in listOf(200, 404)) {
        for (variant in listOf("throw", "explain", "nothrow")) {
          val ctrl = linkedMapOf<String, Any?>()
          if ("throw" != variant) {
            ctrl["explain"] = linkedMapOf<String, Any?>()
          }
          if ("nothrow" == variant) {
            ctrl["throw"] = false
          }
          val sdk = makeSdk(textScenario(name, status, answer.first, answer.second), sinks, null)
          drive(sdk, target, ctrl, sinks)
          Struct.getpath(ctrl, listOf("explain", "result", "text"))?.let { texts[name + "/" + status] = it }
        }
      }
    }

    val left = withoutResult(sinks)
    val leaked = left
      .map { Pair(it.name, contentLeaks(it.text, field)) }
      .filter { it.second.isNotEmpty() }

    println("clean: answer swept " + left.size + " surface(s), " + leaked.size + " leak(s)")

    assertEquals(0, leaked.size, "a field of an answer leaked through: " +
      leaked.joinToString("; ") { it.first + " [" + it.second.joinToString(", ") + "]" })

    // The rest of the text is kept as the server wrote it.
    for (status in listOf(200, 404)) {
      assertEquals(answers.getValue("json").second.replace(field, mask), texts["json/" + status])
    }
  }

  @Test
  fun theSweepCanSeeAFieldCleanSwitchedOffShowsIt() {
    val target = answeringOrSkip()

    for ((name, answer) in answers) {
      val sinks = mutableListOf<Sink>()
      val sdk = makeSdk(textScenario(name, 404, answer.first, answer.second), sinks, mapOf("active" to false))
      drive(sdk, target, linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>()), sinks)
      assertTrue(sinks.any { contentLeaks(it.text, field).isNotEmpty() },
        name + ": with clean off, nothing showed the field: the sweep is blind")
    }
  }

  @Test
  fun noLinkToAFileLeavesTheSdkInAnyForm() {
    val target = linkOp()
    if (target == null) {
      println("clean: link skipped, no answer of this SDK hands out a link to a file")
      println("clean: link swept 0 surface(s), 0 leak(s)")
    }
    assumeTrue(target != null, noLink)

    val sinks = mutableListOf<Sink>()
    val kept = mutableListOf<String>()

    for (status in listOf(200, 404)) {
      for (variant in listOf("throw", "explain", "nothrow")) {
        val ctrl = linkedMapOf<String, Any?>()
        if ("throw" != variant) {
          ctrl["explain"] = linkedMapOf<String, Any?>()
        }
        if ("nothrow" == variant) {
          ctrl["throw"] = false
        }
        val sdk = makeSdk(linkScenario(target!!, status), sinks, null)
        drive(sdk, target, ctrl, sinks)
        sinks.addAll(surfaces("sdk", sdk))
        kept.addAll(kept(sdk))
      }
    }

    val left = withoutResult(sinks)
    val leaked = left
      .map { Pair(it.name, capabilityLeaks(it.text)) }
      .filter { it.second.isNotEmpty() }

    println("clean: link swept " + left.size + " surface(s), " + leaked.size + " leak(s)")

    assertEquals(0, leaked.size, "a link to a file leaked through: " +
      leaked.joinToString("; ") { it.first + " [" + it.second.joinToString(", ") + "]" })
    assertEquals(listOf<String>(), kept, "a client kept what a link holds after its call")
  }

  @Test
  fun theSweepCanSeeALinkCleanSwitchedOffShowsIt() {
    val target = linkOp()
    assumeTrue(target != null, noLink)

    val sinks = mutableListOf<Sink>()
    drive(makeSdk(linkScenario(target!!, 200), sinks, mapOf("active" to false)), target,
      linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>()), sinks)
    assertTrue(withoutResult(sinks).any { capabilityLeaks(it.text).isNotEmpty() },
      "with clean off, nothing showed the link: the sweep is blind")
  }

  // The test feature's entity block, of seeded records keyed by entity name
  // and id, is not read at all, and nor are rbac's rules, keyed by entity and
  // operation names.
  @Test
  fun aFeatureNameDoesNotMakeItsSettingsSecret() {
    val sdk = construct(RunnerSupport.credential(canaryCredential).apply { put(
      "feature", linkedMapOf<String, Any?>(
        "zzsecrets" to linkedMapOf<String, Any?>(
          "active" to false, "kind" to "SETTING-KIND-4829", "token" to canarySecret),
        "rbac" to linkedMapOf<String, Any?>(
          "active" to false, "rules" to linkedMapOf<String, Any?>("zztoken.load" to "PLAINRULE-k7j5h3g1")),
        "test" to linkedMapOf<String, Any?>("active" to false, "entity" to linkedMapOf<String, Any?>(
          "zztoken" to linkedMapOf<String, Any?>(
            "ZZTOKEN01" to linkedMapOf<String, Any?>("note" to "PLAINRECORD-t5r3e1w9"))))))
    })
    val root = sdk.getRootCtx()
    assertEquals("SETTING-KIND-4829 " + mask,
      sdk.getUtility().clean(root, "SETTING-KIND-4829 " + canarySecret))
    assertEquals("record PLAINRECORD-t5r3e1w9",
      sdk.getUtility().clean(root, "record PLAINRECORD-t5r3e1w9"))
    assertEquals("rule PLAINRULE-k7j5h3g1",
      sdk.getUtility().clean(root, "rule PLAINRULE-k7j5h3g1"))
  }

  // In test mode, where a required option is not asked for.
  @Test
  fun theGeneratedConfigsOwnCleanBlockIsHonoured() {
    val cfgclean = linkedMapOf<String, Any?>("keys" to listOf("zzsens"), "values" to listOf("CONFIG-SEEDED-1"))
    val utility = Utility()
    val ctx = utility.makeContext(linkedMapOf<String, Any?>(
      "utility" to utility,
      "config" to linkedMapOf<String, Any?>(
        "options" to RunnerSupport.atPath(linkedMapOf<String, Any?>("clean" to cfgclean))),
      "options" to RunnerSupport.atPath(linkedMapOf<String, Any?>(
        "clean" to linkedMapOf<String, Any?>("values" to listOf("CALLER-SEEDED-2")),
        "test" to linkedMapOf<String, Any?>("active" to true)))), null)
    ctx.options = utility.makeOptions(ctx)

    assertEquals("a " + mask + " b " + mask,
      utility.clean(ctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"))
    assertEquals(linkedMapOf<String, Any?>("my_zzsens" to mask, "other" to "y"),
      utility.clean(ctx, linkedMapOf<String, Any?>("my_zzsens" to "x", "other" to "y")))
    assertEquals(listOf("CONFIG-SEEDED-1"), cfgclean["values"])
  }

  @Test
  fun aCleanSettingRegistersNothingWhereTheModelPlacesIt() {
    val utility = Utility()
    val ctx = utility.makeContext(linkedMapOf<String, Any?>(
      "utility" to utility,
      "config" to linkedMapOf<String, Any?>("options" to linkedMapOf<String, Any?>()),
      "options" to RunnerSupport.atPath(linkedMapOf<String, Any?>(
        "clean" to linkedMapOf<String, Any?>("keys" to listOf("key", "pass"))))), null)
    ctx.options = utility.makeOptions(ctx)

    assertEquals("a key pass b", utility.clean(ctx, "a key pass b"))
    assertEquals(linkedMapOf<String, Any?>("pass" to mask),
      utility.clean(ctx, linkedMapOf<String, Any?>("pass" to "v")))
  }

  @Test
  fun noCapabilityUrlLeavesTheSdkInAnyForm() {
    val slots = slotsOrSkip()

    val sinks = mutableListOf<Sink>()
    val hops = mutableListOf<String>()
    val errors = linkedMapOf<String, Throwable>()
    val seen = mutableListOf<String>()
    val kept = mutableListOf<String>()

    for (slot in slots) {
      // A write follows to another origin only where its host is listed.
      for (listed in if ("write" == slot.way) listOf(true, false) else listOf(false)) {
        for (answer in far) {
          for (variant in listOf("throw", "explain", "nothrow")) {
            val ctrl = linkedMapOf<String, Any?>()
            if ("throw" != variant) {
              ctrl["explain"] = linkedMapOf<String, Any?>()
            }
            if ("nothrow" == variant) {
              ctrl["throw"] = false
            }
            val key = slot.way + "/" + slot.slot + "/" + (if (listed) "listed" else "unlisted") +
              "/" + answer.name + "/" + variant
            val sdk = capabilitySdk(sinks, listed, null, PlainFeature(seen))
            val err = withClient(StubClient(answer, slot, hops)) { transfer(sdk, slot, ctrl, sinks) }
            kept.addAll(kept(sdk))
            if (err != null) {
              errors[key] = err
            }
          }
        }
      }
    }

    val leaked = sinks
      .map { Pair(it.name, capabilityLeaks(it.text)) }
      .filter { it.second.isNotEmpty() }

    println("clean: capability swept " + sinks.size + " surface(s), " + leaked.size + " leak(s)")

    assertEquals(0, leaked.size, "a capability URL leaked through: " +
      leaked.joinToString("; ") { it.first + " [" + it.second.joinToString(", ") + "]" })

    // The URL is a secret of its call: the client keeps none of it, and the
    // plain words beside its signature stay readable.
    val hid = seen.filter { plainWords.joinToString(" ") != it }
    println("clean: capability left " + kept.size + " value(s) with the client, hid plain words in " +
      hid.size + " call(s)")
    assertEquals(listOf<String>(), kept, "a client kept what a capability URL holds after its call")
    assertFalse(seen.isEmpty(), "no call was asked what it hides")
    assertEquals(listOf<String>(), hid, "a call hides plain words")

    // The positive half: the redirect was followed, and what was refused says so.
    assertTrue(hops.contains(capability),
      "no transfer reached the other origin: the sweep followed nothing")
    for (slot in slots.filter { "write" == it.way }) {
      val refused = errors["write/" + slot.slot + "/unlisted/ok/throw"]
      assertTrue(refused is SdkError && "binary_redirect_refused" == refused.code,
        "an unlisted write must refuse the redirect: " + refused)
    }
  }

  @Test
  fun theSweepCanSeeACapabilityUrlCleanSwitchedOffShowsIt() {
    val slot = slotsOrSkip()[0]

    val sinks = mutableListOf<Sink>()
    val err = withClient(StubClient(far[2], slot, mutableListOf())) {
      transfer(capabilitySdk(sinks, true, mapOf("active" to false)), slot,
        linkedMapOf<String, Any?>("explain" to linkedMapOf<String, Any?>()), sinks)
    }
    assertNotNull(err, "a transport failure at the other origin must fail the transfer")
    val leaked = sinks.filter { capabilityLeaks(it.text).isNotEmpty() }
    assertTrue(leaked.isNotEmpty(),
      "with clean off, nothing showed the capability URL: the sweep is blind")
  }
}
`
}


// A Kotlin double-quoted string literal body: the auth name comes from the
// API's own securityScheme.
function ktstr(s: string): string {
  return String(s)
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/\$/g, '\\$')
}


export {
  TestClean
}
