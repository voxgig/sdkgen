package KOTLINPACKAGE.sdktest

// Shared test-runner SUPPORT (vendor-tag rollout): env overrides, the
// sdk-test-control.json skip machinery, live pacing, the
// SDKREL/.sdk/test/test.json spec loader, ctx/entity conversion helpers, and
// the canon comparison helper the feature tests use. The corpus ENGINE
// that used to live beside them (runset/matchDeep/matchString) is
// retired: both corpora now run on the vendored omni runner through
// OmniResolver.kt. The object name is unchanged so the emitted
// TestEntity/TestDirect call sites (RunnerSupport.skipReason,
// RunnerSupport.envOverride, ...) need no churn.

import java.lang.reflect.Method
import java.nio.file.Files
import java.nio.file.Paths
import java.util.TreeMap
import java.util.function.Supplier

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.core.Feature
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.OptionEntry
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.utility.Json
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
object RunnerSupport {

  private var envLocalLoaded = false
  private val envLocal = linkedMapOf<String, String>()

  private var cachedTestControl: Map<String, Any?>? = null
  private var cachedTestSpec: Map<String, Any?>? = null

  // loadEnvLocal reads SDKREL/.env.local (if present) into an overlay map.
  // A file flow's content: k = (seed + 7 * floor(i / 2)) mod n; bytes take
  // k (n = 256), text takes the character 32 + k, or a line feed at k = 95 (n = 96).
  fun fileContent(content: String, size: Int, seed: Int): Any {
    val text = "text" == content
    val n = if (text) 96 else 256
    val ks = IntArray(size) { i -> (seed + 7 * (i / 2)) % n }
    return if (text) String(CharArray(size) { i -> if (95 == ks[i]) '\n' else (32 + ks[i]).toChar() })
    else ByteArray(size) { i -> ks[i].toByte() }
  }

  @Synchronized
  fun loadEnvLocal() {
    if (envLocalLoaded) {
      return
    }
    envLocalLoaded = true
    try {
      val data = Files.readString(Paths.get("SDKREL", ".env.local"))
      for (lineRaw in data.split("\n")) {
        val line = lineRaw.trim()
        if (line.isEmpty() || line.startsWith("#")) {
          continue
        }
        val eq = line.indexOf('=')
        if (eq > 0) {
          envLocal[line.substring(0, eq).trim()] = line.substring(eq + 1).trim()
        }
      }
    } catch (e: Exception) {
      // absent .env.local is fine
    }
  }

  fun getenv(key: String): String? {
    val v = System.getenv(key)
    if (v != null && v.isNotEmpty()) {
      return v
    }
    return envLocal[key]
  }

  fun envOverride(m: MutableMap<String, Any?>): MutableMap<String, Any?> {
    if ("TRUE" == getenv("PROJECTENV_TEST_LIVE") || "TRUE" == getenv("PROJECTENV_TEST_OVERRIDE")) {
      for (key in ArrayList(m.keys)) {
        var envval = getenv(key)
        if (envval != null && envval.isNotEmpty()) {
          envval = envval.trim()
          if (envval.startsWith("{")) {
            val parsed = Json.parseOrNull(envval)
            if (parsed != null) {
              m[key] = parsed
              continue
            }
          }
          m[key] = envval
        }
      }
    }

    val explain = getenv("PROJECTENV_TEST_EXPLAIN")
    if (explain != null && explain.isNotEmpty()) {
      m["PROJECTENV_TEST_EXPLAIN"] = explain
    }

    return m
  }

  class EntityTestSetup {
    lateinit var client: ProjectNameSDK
    var data: MutableMap<String, Any?>? = null
    var idmap: MutableMap<String, Any?>? = null
    var env: MutableMap<String, Any?>? = null
    var explain: Boolean = false
    var live: Boolean = false
    var syntheticOnly: Boolean = false
    var now: Long = 0
  }

  @Synchronized
  fun loadTestControl(): Map<String, Any?> {
    val cached = cachedTestControl
    if (cached != null) {
      return cached
    }
    val def = Json.parse(
      "{\"version\":1,\"test\":{\"skip\":{" +
        "\"live\":{\"direct\":[],\"entityOp\":[]}," +
        "\"unit\":{\"direct\":[],\"entityOp\":[]}}}}",
    ) as Map<String, Any?>
    val result = try {
      val data = Files.readString(Paths.get("test", "sdk-test-control.json"))
      val parsed = Json.parseOrNull(data)
      if (parsed is Map<*, *>) parsed as Map<String, Any?> else def
    } catch (e: Exception) {
      def
    }
    cachedTestControl = result
    return result
  }

  // skipReason checks sdk-test-control.json for a skip entry. Returns the
  // reason ("" when none given) or null when not skipped.
  fun skipReason(kind: String, name: String, mode: String): String? {
    val ctrl = loadTestControl()
    val test = Helpers.toMapAny(ctrl["test"]) ?: return null
    val skip = Helpers.toMapAny(test["skip"]) ?: return null
    val modeMap = Helpers.toMapAny(skip[mode]) ?: return null
    val itemsRaw = modeMap[kind]
    if (itemsRaw !is List<*>) {
      return null
    }
    for (raw in itemsRaw) {
      val item = Helpers.toMapAny(raw) ?: continue
      val reason = if (item["reason"] is String) item["reason"] as String else ""
      if ("direct" == kind && name == item["test"]) {
        return reason
      }
      if ("entityOp" == kind) {
        val ent = item["entity"]
        val op = item["op"]
        if (name == "$ent.$op") {
          return reason
        }
      }
    }
    return null
  }

  // The extra options every live client is built with, from
  // sdk-test-control.json `test.client.options`. A reserved name is dropped:
  // merged under fields the model does not ask for, a `base` would redirect
  // the whole suite, credential included. An earlier name among them stays
  // out as it did before the option moved.
  private val LIVE_RESERVED = listOf("base", "path", "server", "apikey", "token", "username", "password",
    "key", "prefix", "suffix", "secret")

  fun liveClientOptions(): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    val test = Helpers.toMapAny(loadTestControl()["test"]) ?: return out
    val client = Helpers.toMapAny(test["client"]) ?: return out
    val opts = Helpers.toMapAny(client["options"]) ?: return out
    for ((key, value) in opts) {
      if (key !in LIVE_RESERVED) {
        out[key] = value
      }
    }
    return out
  }

  fun liveDelayMs(): Int {
    val ctrl = loadTestControl()
    val test = Helpers.toMapAny(ctrl["test"]) ?: return 500
    val live = Helpers.toMapAny(test["live"]) ?: return 500
    val v = live["delayMs"]
    if (v is Number && v.toInt() >= 0) {
      return v.toInt()
    }
    return 500
  }

  @Synchronized
  fun loadTestSpec(): Map<String, Any?> {
    val cached = cachedTestSpec
    if (cached != null) {
      return cached
    }
    val result = try {
      val data = Files.readString(Paths.get("SDKREL", ".sdk", "test", "test.json"))
      Json.parse(data) as Map<String, Any?>
    } catch (e: Exception) {
      throw AssertionError("Failed to load test.json: " + e.message, e)
    }
    cachedTestSpec = result
    return result
  }

  fun getSpec(spec: Map<String, Any?>?, vararg keys: String): MutableMap<String, Any?>? {
    var cur: Any? = spec
    for (key in keys) {
      cur = if (cur is Map<*, *>) (cur as Map<String, Any?>)[key] else return null
    }
    return Helpers.toMapAny(cur)
  }

  fun canon(v: Any?): Any? {
    if (v == null) {
      return null
    }
    if (v is Number) {
      val d = v.toDouble()
      if (d.isFinite() && Math.floor(d) == d) {
        return d.toLong()
      }
      return d
    }
    if (v is Boolean || v is String) {
      return v
    }
    if (v is Map<*, *>) {
      val out = TreeMap<String, Any?>()
      for (e in v.entries) {
        out[e.key?.toString() ?: ""] = canon(e.value)
      }
      return out
    }
    if (v is List<*>) {
      val out = mutableListOf<Any?>()
      for (x in v) {
        out.add(canon(x))
      }
      return out
    }
    return v.toString()
  }

  // makeCtxFromMap creates a Context from a JSON test entry's ctx or args map.
  fun makeCtxFromMap(ctxmapIn: MutableMap<String, Any?>?, client: ProjectNameSDK?, utility: Utility?): Context {
    val ctxmap = ctxmapIn ?: linkedMapOf()

    val ctx = Context(ctxmap, null)

    if (client != null) {
      ctx.client = client
      ctx.utility = utility
    }
    if (ctx.options == null && client != null) {
      ctx.options = client.options()
    }

    val specMap = Helpers.toMapAny(ctxmap["spec"])
    if (specMap != null) {
      ctx.spec = Spec(specMap)
    }

    val resMap = Helpers.toMapAny(ctxmap["result"])
    if (resMap != null) {
      ctx.result = Result(resMap)
      val errMap = Helpers.toMapAny(resMap["err"])
      if (errMap != null && errMap["message"] is String) {
        ctx.result!!.err = SdkError("", errMap["message"] as String, null)
      }
    }

    val respMap = Helpers.toMapAny(ctxmap["response"])
    if (respMap != null) {
      ctx.response = Response(respMap)
      val body = respMap["body"]
      if (body != null) {
        ctx.response!!.jsonFunc = Supplier { body }
      }
      val headers = Helpers.toMapAny(respMap["headers"])
      if (headers != null) {
        val lowerHeaders = linkedMapOf<String, Any?>()
        for (h in headers.entries) {
          lowerHeaders[h.key.lowercase()] = h.value
        }
        ctx.response!!.headers = lowerHeaders
      }
    }

    return ctx
  }

  fun fixctx(ctx: Context?, client: ProjectNameSDK?) {
    if (ctx != null && ctx.client != null && ctx.options == null) {
      ctx.options = ctx.client!!.options()
    }
  }

  // errFromMap creates an error from a JSON map {"message": "...", "code": "..."}
  fun errFromMap(m: MutableMap<String, Any?>?): RuntimeException? {
    if (m == null) {
      return null
    }
    val msg = if (m["message"] is String) m["message"] as String else ""
    if ("" == msg) {
      return null
    }
    val code = if (m["code"] is String) m["code"] as String else ""
    return SdkError(code, msg, null)
  }

  // A live check that did not pass, as main.kit.test.live.strict decides:
  // strict fails the test, lenient skips it with the same reason.
  fun liveMiss(strict: Boolean, reason: String) {
    if (strict) {
      org.junit.jupiter.api.Assertions.fail<Unit>(reason)
    }
    org.junit.jupiter.api.Assumptions.abort<Unit>(reason)
  }

  // An account holding no record for the test to read skips either way.
  fun liveEmpty(reason: String) {
    org.junit.jupiter.api.Assumptions.abort<Unit>(reason)
  }

  // A live list response's records: the body, or the first list an
  // envelope holds.
  fun liveList(data: Any?): List<Any?>? {
    if (data is List<*>) {
      return data as List<Any?>
    }
    if (data is Map<*, *>) {
      for (value in TreeMap(data as Map<String, Any?>).values) {
        if (value is List<*>) {
          return value as List<Any?>
        }
      }
    }
    return null
  }

  // A live response for a message: the SDK's error, or else its status and
  // content type, never its body.
  fun liveDescribe(result: Map<String, Any?>?): String {
    if (result == null) {
      return "no response"
    }
    val err = result["err"]
    if (err is Throwable) {
      return err.message ?: err.toString()
    }
    if (err != null) {
      return err.toString()
    }
    var out = "HTTP " + result["status"]
    val headers = result["headers"]
    if (headers is Map<*, *>) {
      for ((k, v) in headers) {
        if ("content-type".equals(k.toString(), ignoreCase = true) && v != null) {
          out += " " + v.toString().split(";")[0].trim()
        }
      }
    }
    return out
  }

  // The record a create-less flow reads live: the first its list returns,
  // put where the flow reads the fixture's existing records. A record with
  // no value in the identity field takes the fallback identity.
  fun liveExisting(data: MutableMap<String, Any?>, strict: Boolean, name: String,
    field: String, fallback: Any?, list: () -> Any?) {
    var found: Any? = null
    try {
      found = list()
    } catch (e: RuntimeException) {
      liveMiss(strict, "Live list discovery failed: " + e.message)
    }
    if (found !is List<*>) {
      liveMiss(strict, "Live list discovery returned no list")
    }
    val items = found as List<Any?>
    if (items.isEmpty()) {
      liveEmpty("The account has no " + name + " record to load")
    }
    val first = items[0]
    var record = if (first is Entity) first.data() else first
    val fields = record as? Map<*, *>
    if (fields == null || fields[field] == null) {
      if (fallback == null) {
        liveMiss(strict, "Live entity test blocked: the listed " + name + " record has no " + field +
          ", and neither *_ENTID nor the load route's example gives one")
      }
      val filled = linkedMapOf<String, Any?>()
      fields?.forEach { (k, v) -> filled[k.toString()] = v }
      filled[field] = fallback
      record = filled
    }
    var existing = data["existing"]
    if (existing !is MutableMap<*, *>) {
      existing = linkedMapOf<String, Any?>()
      data["existing"] = existing
    }
    (existing as MutableMap<String, Any?>)[name] = linkedMapOf<String, Any?>("live01" to record)
  }

  // Identities compared by their string forms: a route parameter's
  // value is a string where the record may hold a number.
  fun liveSameId(a: Any?, b: Any?): Boolean {
    if (a == null || b == null) {
      return a == null && b == null
    }
    return liveIdString(a) == liveIdString(b)
  }

  private fun liveIdString(v: Any): String {
    if (v is Double || v is Float) {
      val d = (v as Number).toDouble()
      if (!d.isInfinite() && d == Math.rint(d) && Math.abs(d) < 9.0e15) {
        return d.toLong().toString()
      }
    }
    return v.toString()
  }

  // Sleeps test.live.delayMs before a live request.
  fun livePace() {
    Thread.sleep(liveDelayMs().toLong())
  }

  // In a lenient live run a failing check skips, observing the live API.
  fun liveObserve(err: Throwable, live: Boolean, strict: Boolean) {
    if (strict || !live || err is org.opentest4j.TestAbortedException) {
      throw err
    }
    org.junit.jupiter.api.Assumptions.abort<Unit>(
      "live run, main.kit.test.live.strict is false: " + err.message)
  }

  // entityListToData extracts data maps from a list of Entity objects.
  fun entityListToData(list: List<Any?>?): MutableList<Any?> {
    val out = mutableListOf<Any?>()
    if (list == null) {
      return out
    }
    for (item in list) {
      if (item is Entity) {
        val dm = Helpers.toMapAny(item.data())
        if (dm != null) {
          out.add(dm)
        }
      } else if (item is Map<*, *>) {
        out.add(item)
      }
    }
    return out
  }

  private fun schemes(): List<Map<*, *>> =
    (Config.sharedConfig()["schemes"] as? List<*> ?: listOf<Any?>()).mapNotNull { it as? Map<*, *> }

  fun schemeNamed(name: Any?): Map<*, *>? = if (null == name) null else schemes().firstOrNull { name == it["name"] }

  // The sets of schemes a client chooses between.
  fun sets(): List<Map<String, Any?>> =
    (Config.sharedConfig()["sets"] as? List<*> ?: listOf<Any?>()).mapNotNull { it as? Map<String, Any?> }

  // The set a client of these options (at their paths) uses, and the scheme of
  // a set of one. A set is chosen by the values its schemes' slots hold too.
  fun setOf(opts: Map<String, Any?>? = null): Map<String, Any?>? {
    val scope = linkedMapOf<String, Any?>()
    val slots = sets().flatMap { Option.setSchemes(it) }
      .flatMap { (it["slot"] as? Map<*, *>)?.values?.filterIsInstance<String>() ?: listOf() }
    for (id in (listOf("auth.active", "auth.scheme", "server.name", "base") + slots).distinct()) {
      val v = Option.walk(opts, pathOf(id))
      if (null != v) place(scope, pathOf(id), v)
    }
    val name = Option.walk(ProjectNameSDK.testSDK(null, scope).options(), pathOf("auth.scheme"))
    return if (null == name) null else sets().firstOrNull { name == it["name"] }
  }

  fun schemeOf(opts: Map<String, Any?>? = null): Map<*, *>? =
    Option.setSchemes(setOf(opts)).singleOrNull()?.let { schemeNamed(it["name"]) }

  // Whether a client of these options would sign.
  fun signs(opts: Map<String, Any?>?): Boolean = Option.setSchemes(setOf(opts)).any { "hmac" == it["kind"] }

  // The kinds of scheme that place a credential, and those that send it as given.
  val PLACING = listOf("apikey", "bearer", "basic")
  val RAW = listOf("apikey", "bearer")

  // Why a test of where the credential goes skips: no scheme places one alone where
  // the client signs or sends several, or each encodes the key a raw case sends as given.
  const val UNKEYED = "a client of these options signs or sends several credentials, and this SDK declares" +
    " no scheme placing one alone where its primary does"
  const val UNRAW = "this SDK declares no scheme sending a key as given where its primary" +
    " places one"

  // A test of where the credential goes needs a scheme of one of `kinds`,
  // sent alone. Options whose client would use another set, or that hold a
  // credential only for a scheme of those kinds the client does not choose,
  // are pinned to the first declared scheme of those kinds placing it where
  // the primary does, each credential moved to the option of the same slot
  // there; null where there is none.
  fun keyed(opts: Map<String, Any?>?, kinds: List<String> = PLACING): MutableMap<String, Any?>? {
    val given = copy(opts ?: mapOf<String, Any?>()) as MutableMap<String, Any?>
    val set = setOf(given) ?: return given
    val chosen = schemeOf(given)
    val holds = { id: String -> null != Option.walk(given, Option.path(id)) }
    val own = if (null == chosen) setIds(set) else slotIds(chosen)
    val held = if (own.any(holds)) null else sets().flatMap { Option.setSchemes(it) }
      .firstOrNull { (it["kind"] as? String ?: "") in kinds && slotIds(it).any(holds) }
    if ((chosen?.get("kind") as? String ?: "") in kinds && null == held) return given
    val alone = sets().mapNotNull { Option.setSchemes(it).singleOrNull()?.get("name") }
    val schemes = schemes()
    val where = { s: Map<*, *>? -> (s?.get("auth") as? Map<*, *>)?.get("in") ?: "header" }
    val scheme = schemes.firstOrNull {
      it["name"] in alone && (it["kind"] as? String ?: "") in kinds && where(it) == where(schemes.firstOrNull())
    } ?: return null
    val to = slotIds(scheme)
    val values = (if (null == held) own else slotIds(held)).map { take(given, Option.path(it).split(".")) }
    place(given, pathOf("auth.scheme"), scheme["name"])
    values.forEachIndexed { i, v ->
      if (ABSENT !== v && i < to.size) place(given, Option.path(to[i]), v)
    }
    return given
  }

  // A client that would sign is refused while the signer is off, so where
  // this SDK carries the signer these options switch it on, as a caller would.
  fun signed(opts: Map<String, Any?>?): MutableMap<String, Any?> {
    val given = LinkedHashMap<String, Any?>(opts ?: mapOf())
    if (null == (Config.sharedConfig()["feature"] as? Map<*, *>)?.get("hmac") || !signs(given)) return given
    val feature = LinkedHashMap<String, Any?>(Helpers.toMapAny(given["feature"]) ?: mapOf())
    val hmac = LinkedHashMap<String, Any?>(Helpers.toMapAny(feature["hmac"]) ?: mapOf())
    hmac["active"] = true
    feature["hmac"] = hmac
    given["feature"] = feature
    return given
  }

  private class Endpoint(val entity: String, val op: String, val point: Map<*, *>)

  private fun maps(list: Any?): List<Map<*, *>> =
    (list as? List<*> ?: listOf<Any?>()).mapNotNull { it as? Map<*, *> }

  // Every endpoint of these operations, entity by entity.
  private fun endpoints(vararg opnames: String): List<Endpoint> =
    (Config.sharedConfig()["entity"] as? Map<String, Any?> ?: mapOf()).toSortedMap().flatMap { (entity, def) ->
      opnames.flatMap { op -> maps(Option.walk(def, "op.$op.points")).map { Endpoint(entity, op, it) } }
    }

  // What this SDK can be asked: its lists and loads, or its writes where it
  // declares neither.
  private fun askable(): List<Endpoint> =
    endpoints("list", "load").ifEmpty { endpoints("remove", "update", "patch", "create") }

  // Why a test that calls an operation skips.
  const val UNCALLED = "this SDK declares no operation to call"

  // What a call has to give an endpoint: each argument it requires, by its
  // type, any other name that chooses the endpoint but one the client sends,
  // and its action.
  fun neededArgs(point: Map<*, *>): MutableMap<String, Any?> {
    val routed = listOf("query", "header", "cookie").flatMap { maps(Option.walk(point, "args.$it")) }
    val out = linkedMapOf<String, Any?>()
    for (name in Option.walk(point, "select.exist") as? List<*> ?: listOf<Any?>()) {
      if (routed.none { name == it["name"] }) out[name as String] = "x01"
    }
    for (arg in maps(Option.walk(point, "args.params")) + routed) {
      if (true != arg["reqd"]) continue
      out[arg["name"] as String] = when (arg["type"].toString().filter { it in 'A'..'Z' }) {
        "INTEGER", "NUMBER" -> 1
        "BOOLEAN" -> true
        else -> "x01"
      }
    }
    Option.walk(point, "select.\$action")?.let { out["\$action"] = it }
    return out
  }

  // The calls of a client that can reach the API, each to be run with what its
  // endpoint needs. An operation the config declares and no accessor answers
  // is an error.
  fun calls(client: ProjectNameSDK): List<() -> Any?> {
    val found = client.javaClass.methods.filter {
      1 == it.parameterCount && java.util.Map::class.java.isAssignableFrom(it.parameterTypes[0]) &&
        SdkEntity::class.java.isAssignableFrom(it.returnType)
    }.associateBy { open(client, it).name }
    return askable().map { one ->
      val accessor = checkNotNull(found[one.entity]) {
        "no accessor of this client answers ${one.entity}.${one.op}"
      };
      { run(open(client, accessor), one.op, neededArgs(one.point)) }
    }
  }

  private fun open(client: ProjectNameSDK, accessor: Method): SdkEntity =
    accessor.invoke(client, null) as SdkEntity

  private fun run(ent: SdkEntity, op: String, args: MutableMap<String, Any?>): Any? = when (op) {
    "list" -> ent.list(args, null)
    "load" -> ent.load(args, null)
    "remove" -> ent.remove(args, null)
    "update" -> ent.update(args, null)
    "patch" -> ent.patch(args, null)
    else -> ent.create(args, null)
  }

  // Each option the model sets elsewhere than the generator: from where, to where.
  private val TO_PATH: List<Pair<String, String>> = moves(false)
  private val TO_HOME: List<Pair<String, String>> = moves(true)

  private fun moves(back: Boolean): List<Pair<String, String>> =
    Option.OPTION.values.sortedBy { it.slot }
      .mapNotNull { entry -> entry.home?.let { home -> if (back) entry.path to home else home to entry.path } }
      .sortedByDescending { it.first.split(".").size }

  // Options a test writes at the generator's paths, at this SDK's model paths,
  // with each one this SDK requires that the test leaves out.
  fun atPath(opts: Map<String, Any?>): MutableMap<String, Any?> = filled(cleared(asGiven(opts)))

  // The same with nothing added: for a test whose subject is an option left out.
  fun asGiven(opts: Map<String, Any?>): MutableMap<String, Any?> = moved(opts, TO_PATH)

  // Options this SDK hands back, where the generator sets them.
  fun atHome(opts: Map<String, Any?>): MutableMap<String, Any?> = moved(opts, TO_HOME)

  // The option ids the first set binds, a key or user slot before a secret.
  private val SLOTS = listOf("key", "token", "user", "id", "pass", "secret")
  private val BOUND: List<String> = sets().firstOrNull()?.let { setIds(it) }
    ?: slotIds((Config.sharedConfig()["schemes"] as? List<*>)?.firstOrNull() as? Map<*, *>)

  // A scheme's options by slot, the credential's slot first.
  fun slotIds(scheme: Map<*, *>?): List<String> =
    (scheme?.get("slot") as? Map<*, *>)?.entries
      ?.sortedBy { SLOTS.indexOf(it.key.toString()) }?.map { it.value.toString() } ?: listOf()

  // A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
  fun setIds(set: Map<*, *>?): List<String> {
    val ids = mutableListOf<String>()
    for (scheme in Option.setSchemes(set)) {
      val each = if ("client" == scheme["kind"] || "refresh" == scheme["kind"])
        listOfNotNull((scheme["slot"] as? Map<*, *>)?.get("token") as? String) else slotIds(scheme)
      for (id in each) {
        if ("" != id && id !in ids) ids.add(id)
      }
    }
    return ids
  }

  // Each option by its id and by each path it was set at. An earlier path
  // several options list names the one the first scheme binds, else the first.
  private val BYNAME: Map<String, OptionEntry> = run {
    val out = LinkedHashMap(Option.OPTION)
    val claims = { id: String -> if (id in BOUND) 0 else 1 }
    for ((id, entry) in Option.OPTION.entries.sortedWith(compareBy({ claims(it.key) }, { it.value.slot }))) {
      for (was in entry.was) {
        if (true != out[was]?.active) out[was] = entry
      }
    }
    out
  }

  private val IDS: java.util.IdentityHashMap<OptionEntry, String> =
    java.util.IdentityHashMap<OptionEntry, String>().apply { Option.OPTION.forEach { (id, e) -> put(e, id) } }

  // The earlier names a message can quote: camel-cased or dotted, never a word.
  private val QUOTED: List<String> = BYNAME.keys
    .filter { it != IDS[BYNAME.getValue(it)] && Regex("[A-Z.]").containsMatchIn(it) }
    .sortedByDescending { it.length }

  // A feature's option by the key its source reads, where no id or earlier
  // path names it.
  private val BYKEY: Map<String, String> = linkedMapOf<String, String>().apply {
    for ((id, entry) in Option.OPTION) {
      if (!entry.active || null == entry.feature) continue
      val key = "feature." + entry.feature + "." + entry.key
      if (!BYNAME.containsKey(key)) put(key, id)
    }
  }

  // Where this SDK sets an option a test names by its id or by a path it was
  // set at, and back. A name no option has, beneath one that has, follows it.
  fun pathOf(name: String): String {
    val head = BYNAME.keys.filter { name == it || name.startsWith("$it.") }.maxByOrNull { it.length }
      ?: return renamed(name, TO_PATH)
    return BYNAME.getValue(head).path + name.substring(head.length)
  }

  fun homeOf(path: String): String = renamed(path, TO_HOME)

  private fun renamed(path: String, moves: List<Pair<String, String>>): String {
    val move = moves.filter { path == it.first || path.startsWith(it.first + ".") }
      .maxByOrNull { it.first.length } ?: return path
    return move.second + path.substring(move.first.length)
  }

  // The options that give a scheme, the first by default, a credential, where
  // a test sets them: its first slot takes value, its second second.
  fun credential(value: Any?, second: Any? = null, scheme: Map<*, *>? = null): MutableMap<String, Any?> {
    val opts = linkedMapOf<String, Any?>()
    (if (null == scheme) BOUND else slotIds(scheme)).forEachIndexed { i, id ->
      val v = if (0 == i) value else if (1 == i) second else null
      if (null != v) place(opts, settingPath(id), v)
    }
    return opts
  }

  fun settingPath(id: String): String = Option.OPTION[id]?.let { it.home ?: it.path } ?: id

  // A value at a dotted path, merged with a map already there unless it replaces it.
  fun place(node: MutableMap<String, Any?>, path: String, value: Any?, replace: Boolean = false) {
    val keys = path.split(".")
    var at = node
    for (key in keys.dropLast(1)) {
      if (at[key] !is MutableMap<*, *>) at[key] = linkedMapOf<String, Any?>()
      at = at[key] as MutableMap<String, Any?>
    }
    val here = at[keys.last()]
    at[keys.last()] = if (!replace && here is Map<*, *> && value is Map<*, *>)
      LinkedHashMap(here as Map<String, Any?>).apply { putAll(value as Map<String, Any?>) } else value
  }

  private fun kindOf(value: Any?): String = when (value) {
    null -> "null"
    is List<*> -> "list"
    is Map<*, *> -> "map"
    is String -> "string"
    is Number -> "number"
    is Boolean -> "boolean"
    else -> "object"
  }

  // A value a corpus case gives in an earlier form, given to `into` in today's:
  // true where it was one. A map replaced a scalar where it holds keys no option
  // has; a number sets each leaf of the map that replaced it; a string sets a
  // list of its comma-separated parts, or a number; null switches it off.
  private fun former(name: String, value: Any?, into: (String, Any?) -> Unit): Boolean {
    val kind = kindOf(value)
    val map = "map" != kind || (value as Map<*, *>).keys.any { key ->
      BYNAME.keys.none { it == "$name.$key" || it.startsWith("$name.$key.") }
    }
    val found = Option.OPTION.entries.firstOrNull {
      (name == it.value.earlier?.at || pathOf(name) == it.value.earlier?.at) &&
        kind == it.value.earlier?.from && map
    } ?: return false
    val id = found.key
    when {
      "option_moved" == found.value.earlier?.code -> into(id, value)
      "null" == kind -> into("$name.active", false)
      id != name -> Option.OPTION.entries.filter { it.value.active && it.key.startsWith("$name.") }
        .forEach { into(it.key, value) }
      found.value.default is List<*> ->
        into(id, value.toString().split(",").map { it.trim() }.filter { "" != it }.toMutableList<Any?>())
      else -> into(id, value.toString().trim().let { it.toLongOrNull() ?: it.toDoubleOrNull() ?: Double.NaN })
    }
    return true
  }

  // The options a corpus case writes, where this SDK sets them: each named by
  // its id or a path it was set at, in today's form; one this SDK does not
  // take, a retired one among them, is left out. A feature's options in the
  // array form of `feature` stay in its entry.
  fun translated(opts: Map<String, Any?>?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    fun visit(node: Map<*, *>, prefix: String, into: (String, Any?) -> Unit) {
      for ((key, value) in node) {
        val name = if ("" == prefix) key.toString() else "$prefix.$key"
        if (former(name, value, into)) continue
        if (value is Map<*, *> && value.isNotEmpty() && BYNAME.keys.any { it.startsWith("$name.") }) {
          visit(value, name, into)
        } else if (false != BYNAME[name]?.active) {
          into(name, value)
        }
      }
    }
    val at = { name: String -> pathOf(BYKEY[name] ?: name) }
    val feature = opts?.get("feature") as? List<*>
    val top = LinkedHashMap(opts ?: mapOf())
    if (null != feature) top.remove("feature")
    visit(top, "") { name, value -> place(out, at(name), value) }
    if (null != feature) {
      val block = pathOf("feature") + "."
      place(out, pathOf("feature"), feature.mapTo(mutableListOf<Any?>()) { item ->
        val itemName = (item as? Map<*, *>)?.get("name") as? String ?: return@mapTo item
        val entry = linkedMapOf<String, Any?>("name" to itemName)
        val own = "$block$itemName."
        val rest = LinkedHashMap(item as Map<*, *>).apply { remove("name") }
        visit(rest, "feature.$itemName") { key, value ->
          val path = at(key)
          if (path.startsWith(own)) place(entry, path.substring(own.length), value) else place(out, path, value)
        }
        entry
      }, true)
    }
    return out
  }

  // A message naming an option by an earlier name, naming it as this SDK sets it.
  fun renamedText(text: String): String = QUOTED.fold(text) { out, name ->
    out.replace(Regex("(?<![\\w.$])" + Regex.escape(name) + "(?![\\w$])"),
      Regex.escapeReplacement(BYNAME.getValue(name).path))
  }

  private val ABSENT = Any()

  private fun mutable(opts: Map<String, Any?>): MutableMap<String, Any?> =
    opts as? MutableMap<String, Any?> ?: LinkedHashMap(opts)

  // Deepest first, each value leaves the maps it emptied and merges into a map
  // already at its new path.
  private fun moved(opts: Map<String, Any?>, moves: List<Pair<String, String>>): MutableMap<String, Any?> =
    if (moves.isEmpty()) mutable(opts) else changed(opts) { out ->
      for ((from, to) in moves) {
        val value = take(out, from.split("."))
        if (ABSENT !== value) {
          put(out, to.split("."), value)
        }
      }
    }

  private val RETIRED: List<String> = Option.OPTION.values.filter { null != it.retired }.map { it.path }

  // Options less each retired one they only clear, which this SDK refuses in any form.
  private fun cleared(opts: Map<String, Any?>): Map<String, Any?> =
    if (RETIRED.isEmpty()) opts else changed(opts) { out ->
      for (path in RETIRED) {
        val value = Option.walk(out, path)
        if (false == value || "" == value) take(out, path.split("."))
      }
    }

  // The options the model requires, each with the value a test that leaves it out gives.
  private val ASKED: List<Pair<String, OptionEntry>> =
    Option.OPTION.toList().filter { null != it.second.example }.sortedBy { it.second.slot }

  // Options at their paths, with the example of each required one a live client
  // lacks: a feature's only where they, or the model, turn the feature on, and
  // for the scheme the set their own credential chooses.
  fun filled(opts: Map<String, Any?>): MutableMap<String, Any?> =
    if (ASKED.isEmpty()) mutable(opts) else changed(opts) { out ->
      val live = listOf("test.active", "feature.test.active").none { true == Option.walk(out, pathOf(it)) }
      for ((id, entry) in ASKED) {
        if (live && vacant(out, entry.path) && (null == entry.feature || turnedOn(out, entry.feature))) {
          val name = if ("auth.scheme" == id) setOf(out)?.get("name") as? String else null
          put(out, entry.path.split("."), copy(if (name.isNullOrEmpty()) entry.example else name))
        }
      }
    }

  // Whether a value put at a path would replace none.
  private fun vacant(opts: Map<String, Any?>, path: String): Boolean {
    var node: Any? = opts
    for (key in path.split(".")) {
      if (node !is Map<*, *>) return false
      if (!node.containsKey(key)) return true
      node = node[key]
    }
    return false
  }

  // The options of a client that sets none, read once.
  private val STARTED: Map<String, Any?> by lazy { ProjectNameSDK.testSDK(null, null).options() }

  private fun turnedOn(opts: Map<String, Any?>, name: String): Boolean {
    val path = pathOf("feature.$name.active")
    return true == (Option.walk(opts, path) ?: Option.walk(STARTED, path))
  }

  // A copy of options, changed while a feature list is the map it names.
  private fun changed(
    opts: Map<String, Any?>,
    change: (MutableMap<String, Any?>) -> Unit,
  ): MutableMap<String, Any?> {
    val out = copy(opts) as MutableMap<String, Any?>
    val list = out["feature"] as? List<*>
    if (list != null) {
      val fmap = linkedMapOf<String, Any?>()
      for (item in list) {
        if (named(item)) {
          val rest = copy(item) as MutableMap<String, Any?>
          rest.remove("name")
          fmap[(item as Map<*, *>)["name"] as String] = rest
        }
      }
      out["feature"] = fmap
    }
    change(out)
    if (list != null) {
      val fmap = out["feature"] as? Map<String, Any?> ?: linkedMapOf()
      val rebuilt = mutableListOf<Any?>()
      val listed = mutableListOf<String>()
      for (item in list) {
        if (named(item)) {
          val name = (item as Map<*, *>)["name"] as String
          listed.add(name)
          rebuilt.add(entry(name, fmap[name]))
        } else {
          rebuilt.add(item)
        }
      }
      for ((name, rest) in fmap) {
        if (name !in listed) {
          rebuilt.add(entry(name, rest))
        }
      }
      out["feature"] = rebuilt
    }
    return out
  }

  private fun named(item: Any?): Boolean = item is Map<*, *> && item["name"] is String

  private fun entry(name: String, rest: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>("name" to name)
    (rest as? Map<String, Any?>)?.let { out.putAll(it) }
    return out
  }

  private fun copy(value: Any?): Any? {
    if (value !is Map<*, *>) {
      return value
    }
    val out = linkedMapOf<String, Any?>()
    for ((key, v) in value) {
      out[key as String] = copy(v)
    }
    return out
  }

  private fun take(node: MutableMap<String, Any?>, keys: List<String>): Any? {
    val chain = mutableListOf(node)
    var at = node
    for (key in keys.dropLast(1)) {
      at = at[key] as? MutableMap<String, Any?> ?: return ABSENT
      chain.add(at)
    }
    val last = keys.last()
    if (!at.containsKey(last)) {
      return ABSENT
    }
    val value = at.remove(last)
    var i = chain.size - 1
    while (0 < i && chain[i].isEmpty()) {
      chain[i - 1].remove(keys[i - 1])
      i--
    }
    return value
  }

  private fun put(node: MutableMap<String, Any?>, keys: List<String>, value: Any?) {
    var at = node
    for (key in keys.dropLast(1)) {
      if (at[key] !is MutableMap<*, *>) {
        at[key] = linkedMapOf<String, Any?>()
      }
      at = at[key] as MutableMap<String, Any?>
    }
    val last = keys.last()
    val there = at[last]
    if (there is Map<*, *> && value is Map<*, *>) {
      val merged = LinkedHashMap(value as Map<String, Any?>)
      merged.putAll(there as Map<String, Any?>)
      at[last] = merged
    } else {
      at[last] = value
    }
  }

  // A client with features of a test's own, given as extend. Where this SDK
  // retires that option, each active one joins the client after construction,
  // at the end of its features, as the constructor would have added it.
  fun extendedClient(
    opts: Map<String, Any?>,
    build: (MutableMap<String, Any?>) -> ProjectNameSDK = { ProjectNameSDK(it) },
  ): ProjectNameSDK {
    val placed = atPath(opts)
    val extend = Option.OPTION["extend"]
    if (extend?.retired == null || placed["extend"] !is List<*>) {
      return build(placed)
    }
    val rest = LinkedHashMap(placed)
    val features = rest.remove("extend") as List<*>
    val client = build(rest)
    val root = client.getRootCtx()
    val utility = client.getUtility()
    for (item in features) {
      val f = item as? Feature ?: continue
      val active = Option.featureOption(root, f.name, "active")
      if (if (active is Boolean) active else f.active) {
        utility.featureAdd(root, f)
        // A kotlin feature does nothing until initialised, as the constructor does.
        utility.featureInit(root, f)
      }
    }
    return client
  }
}
