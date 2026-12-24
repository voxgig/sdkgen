package KOTLINPACKAGE.sdktest

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import java.lang.reflect.Modifier
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.Base64
import java.util.function.Supplier

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeFalse
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
class ConstructionTest {

  // A base of its own, so the client takes the first scheme, not a server's.
  private val base = "https://keyless.example.test"

  // The config's options where the generator sets them.
  private fun configured(config: Map<String, Any?>): MutableMap<String, Any?> =
    RunnerSupport.atHome(Helpers.toMapAny(config["options"]) ?: linkedMapOf())

  // Whether the config itself sets a credential the first scheme reads.
  private fun keyed(options: Map<String, Any?>): Boolean = RunnerSupport.credential("").keys.any { id ->
    val value = Option.walk(options, id)
    value is String && "" != value
  }

  // Options holding a value at each of these paths.
  private fun holding(paths: List<String>, value: Any?): MutableMap<String, Any?> {
    val opts = linkedMapOf<String, Any?>()
    for (path in paths) RunnerSupport.place(opts, path, value)
    return opts
  }

  private val off: Map<String, Any?> = mapOf("active" to false)

  // Options for a client of its own base with auth switched off.
  private fun quiet(opts: Map<String, Any?>): MutableMap<String, Any?> =
    LinkedHashMap(opts).apply { put("base", base); put("auth", off) }

  @Test
  fun keyless() {
    val config = Config.makeConfig()
    val options = configured(config)
    val scheme = (config["schemes"] as? List<*>)?.firstOrNull()?.let { Helpers.toMapAny(it) }
    val credential = ((scheme?.get("credential") as? List<*>) ?: (config["credential"] as? List<*>)
      ?: listOf<Any?>()).map { it.toString() }
    val auth = Helpers.toMapAny(scheme?.get("auth")) ?: Helpers.toMapAny(options["auth"]) ?: linkedMapOf()
    assumeFalse("hmac" == scheme?.get("kind"),
      "keyless: skipped, the first scheme signs, which the hmac feature does")
    assumeFalse(keyed(options), "keyless: skipped, this SDK's config sets a credential")

    val urls = mutableListOf<String>()
    val sent = mutableListOf<Map<String, String>>()
    val fetcher: FetcherFn = { _, fullurl, fetchdef ->
      val headers = linkedMapOf<String, String>()
      for ((name, value) in (fetchdef["headers"] as? Map<*, *>) ?: mapOf<Any?, Any?>()) {
        headers[name.toString().lowercase()] = value.toString()
      }
      urls.add(fullurl)
      sent.add(headers)
      linkedMapOf<String, Any?>("status" to 200, "ok" to true,
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
    }
    val opts = linkedMapOf<String, Any?>("base" to base,
      "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))

    if (credential.isNotEmpty()) {
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(RunnerSupport.atPath(opts)) }
      assertEquals("auth_required", err.code, err.msg)
      for (name in credential) {
        assertTrue(err.msg.contains(name), "$name: ${err.msg}")
      }
      assertTrue(err.msg.contains("set " + RunnerSupport.pathOf("auth.active") + " to false"), err.msg)
      assertEquals(0, sent.size, "a refused client sent a request")
      println("keyless: refused without " + credential.joinToString(", "))
      return
    }

    val res = ProjectNameSDK(RunnerSupport.atPath(opts))
      .direct(linkedMapOf<String, Any?>("path" to "/keyless", "method" to "GET"))
    assertTrue(true == res["ok"], "the request failed: ${res["err"]}")
    assertEquals(1, sent.size, "one request")

    val headers = sent[0]
    val seen = "${urls[0]} $headers"
    val name = auth["name"] as? String ?: ""
    val where = auth["in"] as? String ?: ""
    val absent = mutableListOf("authorization", "cookie")
    if (("" == where || "header" == where) && "" != name) {
      absent.add(name.lowercase())
    }
    for (header in absent) {
      assertFalse(headers.containsKey(header), "$header was sent: $seen")
    }
    val prefixed = Regex("^(basic|bearer)\\b", RegexOption.IGNORE_CASE)
    for (value in headers.values) {
      assertFalse(prefixed.containsMatchIn(value), "a credential header was sent: $seen")
    }
    if ("query" == where && "" != name) {
      for (pair in (URI.create(urls[0]).rawQuery ?: "").split("&").filter { "" != it }) {
        val key = URLDecoder.decode(pair.split("=", limit = 2)[0], StandardCharsets.UTF_8)
        assertFalse(name == key, "the credential parameter was sent: $seen")
      }
    }
    println("keyless: sent 1 request, no credential")
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  @Test
  fun keyless401() {
    val config = Config.makeConfig()
    val options = configured(config)
    val scheme = (config["schemes"] as? List<*>)?.firstOrNull()?.let { Helpers.toMapAny(it) }
    val credential = ((scheme?.get("credential") as? List<*>) ?: (config["credential"] as? List<*>)
      ?: listOf<Any?>()).map { it.toString() }
    val needs = ((scheme?.get("needs") as? List<*>) ?: (config["needs"] as? List<*>)
      ?: listOf<Any?>()).map { it.toString() }
    assumeFalse("hmac" == scheme?.get("kind"),
      "keyless: skipped, the first scheme signs, which the hmac feature does")
    assumeFalse(keyed(options), "keyless: skipped, this SDK's config sets a credential")

    // What the transport was given last, by lower-cased name.
    val given = linkedMapOf<String, String>()
    val fetcher: FetcherFn = { _, _, fetchdef ->
      given.clear()
      for ((name, value) in (fetchdef["headers"] as? Map<*, *>) ?: mapOf<Any?, Any?>()) {
        given[name.toString().lowercase()] = value.toString()
      }
      linkedMapOf<String, Any?>("status" to 401, "statusText" to "Unauthorized",
        "headers" to linkedMapOf<String, Any?>("content-type" to "application/json"),
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
    }
    val point = linkedMapOf<String, Any?>("parts" to mutableListOf<Any?>(),
      "args" to linkedMapOf<String, Any?>("params" to mutableListOf<Any?>()), "params" to mutableListOf<Any?>(),
      "alias" to linkedMapOf<String, Any?>(), "transform" to linkedMapOf<String, Any?>())

    val answer = { set: Map<String, Any?> ->
      val opts = linkedMapOf<String, Any?>("base" to base,
        "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))
      opts.putAll(set)
      val client = ProjectNameSDK(RunnerSupport.atPath(opts))
      val utility = client.getUtility()
      val ctx = utility.makeContext(linkedMapOf<String, Any?>("opname" to "list", "point" to point),
        client.getRootCtx())
      utility.makeSpec(ctx)
      utility.makeRequest(ctx)
      utility.makeResponse(ctx)
      val err = ctx.result?.err
      assertTrue(err is SdkError, err.toString())
      assertEquals("request_status", (err as SdkError).code, err.msg)
      assertEquals(401, ctx.result?.status)
      err.msg
    }

    val bare = "request: 401: Unauthorized"
    val named = needs.joinToString(" and ")
    val unset = { names: List<String> ->
      ": the " + names.joinToString(" and ") + (if (1 < names.size) " options are" else " option is") + " not set"
    }
    if (credential.isEmpty()) {
      assertEquals(if (needs.isEmpty()) bare else bare + unset(needs), answer(mapOf()))
      println("keyless: 401 names " + (if (needs.isEmpty()) "no option" else named))
      if (1 < needs.size) {
        val set = needs.drop(1)
        assertEquals(bare + unset(needs.take(1)), answer(holding(set, "k1")))
        println("keyless: 401 with " + set.joinToString(" and ") + " set names " + needs[0])
      }
    }
    if (needs.isNotEmpty()) {
      assertEquals(bare + ": auth is switched off for this client",
        answer(mapOf("auth" to off)))
      println("keyless: 401 with auth off says so")
    }
    val keyed = answer(if (needs.isEmpty()) RunnerSupport.credential("k1") else holding(needs, "k1"))
    assertEquals(bare, keyed)
    println("keyless: 401 with a credential reads " + keyed)
    if (credential.isNotEmpty()) {
      return
    }

    // The caller's own header under the scheme's name, its first letter upper
    // case: where it went out, the refusal names no option.
    val auth = Helpers.toMapAny(scheme?.get("auth")) ?: Helpers.toMapAny(options["auth"]) ?: linkedMapOf()
    // The config omits the name where it is the default.
    val lower = (auth["name"] as? String ?: if (needs.isEmpty()) "" else "authorization").lowercase()
    val where = (auth["in"] as? String).let { if (it.isNullOrEmpty()) "header" else it }
    if ("header" != where || lower.isEmpty()) {
      println("keyless: 401 with the caller's own header: none, the scheme places no header")
      return
    }
    val own = lower.substring(0, 1).uppercase() + lower.substring(1)
    var sent = 0
    var read = 0
    var removed = 0
    for (off in listOf(false, true)) {
      val set = linkedMapOf<String, Any?>("headers" to linkedMapOf<String, Any?>(own to "OWN01"))
      if (off) {
        set["auth"] = this.off
      }
      val said = answer(set)
      if ("OWN01" == given[lower]) {
        sent++
        assertEquals(bare, said, "$own went out, yet the refusal reads: $said")
        read++
      } else {
        removed++
        assertTrue(needs.isEmpty() || said.startsWith("$bare: "), said)
      }
    }
    println("keyless: 401 with the caller's own header: sent $sent, bare $read" +
      (if (0 < removed) ", removed $removed" else ""))
  }

  // The client reads its options once, from a map of its own that options()
  // copies: a write into its options, at any depth, or a new map assigned
  // there, changes no request.
  @Test
  fun aWriteIntoTheOptionsChangesNoRequest() {
    val sent = mutableListOf<Pair<Boolean, List<String>>>()
    val fetcher: FetcherFn = { _, fullurl, fetchdef ->
      val given = (fetchdef["headers"] as? Map<*, *>) ?: mapOf<Any?, Any?>()
      sent.add(fullurl.startsWith(base) to
        given.keys.map { it.toString().lowercase() }.filter { it.startsWith("x-probe-") }.sorted())
      linkedMapOf<String, Any?>("status" to 200, "ok" to true,
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
    }
    val client = ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to base,
      "auth" to off, "headers" to linkedMapOf<String, Any?>("x-probe-a" to "1"),
      "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))))
    val call = {
      val res = client.direct(linkedMapOf<String, Any?>("path" to "/probe", "method" to "GET"))
      assertTrue(true == res["ok"], "the request failed: ${res["err"]}")
    }
    val root = client.getRootCtx()

    call()
    (Option.walk(root.options, RunnerSupport.pathOf("headers")) as MutableMap<String, Any?>)["x-probe-b"] = "2"
    call()
    val written = "https://written.example.test"
    val at = RunnerSupport.pathOf("base").split(".")
    val up = if (1 == at.size) root.options else Option.walk(root.options, at.dropLast(1).joinToString("."))
    (up as MutableMap<String, Any?>)[at.last()] = written
    call()
    root.options = RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to written,
      "headers" to linkedMapOf<String, Any?>("x-probe-c" to "3")))
    call()
    assertEquals(List(4) { true to listOf("x-probe-a") }, sent)
    val held = Option.walk(client.options(), RunnerSupport.pathOf("headers")) as? Map<*, *>
    assertEquals(listOf("x-probe-a"), held?.keys?.map { it.toString() }?.filter { it.startsWith("x-probe-") })
    assertEquals(base, Option.walk(client.options(), RunnerSupport.pathOf("base")))
  }

  // The client's options are a private field that options() copies, and
  // outside this SDK the root context's take no assignment: Kotlin names an
  // internal setter for its module.
  @Test
  fun theOptionsTakeNoAssignment() {
    val held = SdkClient::class.java.getDeclaredField("options")
    assertTrue(Modifier.isPrivate(held.modifiers) && Modifier.isFinal(held.modifiers),
      "the client's options are " + Modifier.toString(held.modifiers))
    assertEquals(listOf<String>(), Context::class.java.methods.map { it.name }.filter { "setOptions" == it })
  }

  // Where the model moves or retires an option, a caller setting it at its
  // earlier path is refused, naming where to set it now: every option that
  // path moved to.
  @Test
  fun refusesAMovedOrRetiredOption() {
    val moved = Option.OPTION.values.sortedBy { it.slot }.filter { it.active && it.was.isNotEmpty() }
    val retired = Option.OPTION.values.sortedBy { it.slot }.filter { null != it.retired }
    assumeTrue(moved.isNotEmpty() || retired.isNotEmpty(), "this SDK moves and retires no option")
    val name = sdkName()
    val paths = moved.flatMap { it.was }.distinct()
    for (was in paths) {
      val to = Option.OPTION.values.filter { it.active && was in it.was }.map { it.path }.sorted()
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(placed(was, "x")) }
      assertEquals("option_moved", err.code, err.msg)
      assertEquals("$name: the $was option has moved: set ${to.joinToString(" or ")} instead", err.msg)
    }
    for (entry in retired) {
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(placed(entry.path, "x")) }
      assertEquals("option_retired", err.code, err.msg)
      assertEquals("$name: the ${entry.path} option is retired: ${entry.retired}", err.msg)
    }
    println("construction: refused ${paths.size} moved and ${retired.size} retired option(s)")
  }

  // A credential option no scheme of the SDK reads is refused, naming why: at
  // its own path, and at a former path no active option lists, with the reason
  // of the first option by id that lists it.
  @Test
  fun refusesAnOptionNoSchemeReads() {
    val entries = Option.OPTION.values.sortedBy { it.slot }
    val cases = linkedMapOf<String, String>()
    for (entry in entries) {
      val why = entry.unused ?: continue
      for (at in listOf(entry.path) + entry.was) {
        if (entries.none { it.active && at in it.was }) cases.putIfAbsent(at, why)
      }
    }
    assumeTrue(cases.isNotEmpty(), "a scheme of this SDK reads each credential option")
    val name = sdkName()
    for ((at, why) in cases) {
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(placed(at, "x")) }
      assertEquals("option_unused", err.code, err.msg)
      assertEquals("$name: the $at option is not used: $why", err.msg)
    }
    println("construction: refused ${cases.size} option(s) no scheme reads")
  }

  // An option set in a form it no longer takes is refused, naming the form now:
  // null for a map, a string for a list, an integer or a map, a number for a map.
  @Test
  fun refusesAnOptionInAnEarlierForm() {
    val name = sdkName()
    val seen = mutableSetOf<String>()
    for (entry in Option.OPTION.values.sortedBy { it.slot }) {
      val earlier = entry.earlier ?: continue
      if (!seen.add(earlier.at + " " + earlier.from)) continue
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(placed(earlier.at, former(earlier.from))) }
      assertEquals(earlier.code, err.code, err.msg)
      assertEquals("$name: the ${earlier.at} option ${earlier.text}", err.msg)
    }
    val auth = RunnerSupport.pathOf("auth")
    val err = assertThrows(SdkError::class.java) { ProjectNameSDK(placed(auth, null)) }
    assertEquals("option_retyped", err.code, err.msg)
    assertEquals("$name: the $auth option is a map now: pass { active: false } in place of null", err.msg)
    println("construction: refused ${seen.size} option(s) in an earlier form")
  }

  // Given several keys it refuses, a client names the deepest, and of keys as
  // deep, the first in its option table.
  @Test
  fun refusesTheDeepestKeyItIsGiven() {
    val all = refusals()
    assumeTrue(all.isNotEmpty(), "this SDK refuses no option")
    val first = all[0]
    val apart = { other: Refusal ->
      other.at != first.at && !other.at.startsWith(first.at + ".") && !first.at.startsWith(other.at + ".")
    }
    val deeper = all.firstOrNull { apart(it) && depth(it.at) > depth(first.at) }
    val level = all.firstOrNull { apart(it) && depth(it.at) == depth(first.at) }
    val name = sdkName()
    for ((refused, other) in listOf(deeper to deeper, first to level)) {
      if (null == refused || null == other) continue
      // The later key first, so the order a caller writes them in decides nothing.
      val opts = linkedMapOf<String, Any?>()
      RunnerSupport.place(opts, other.at, other.value)
      RunnerSupport.place(opts, first.at, first.value)
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(opts) }
      assertEquals(refused.code, err.code, err.msg)
      assertEquals("$name: the ${refused.at} option ${refused.text}", err.msg)
    }
  }

  private class Refusal(val at: String, val value: Any?, val code: String, val text: String)

  // Each key the option table refuses alone, in the order a client looks for them.
  private fun refusals(): List<Refusal> = Option.OPTION.values.sortedBy { it.slot }.flatMap { entry ->
    listOfNotNull(entry.earlier?.let { Refusal(it.at, former(it.from), it.code, it.text) }) +
      (if (entry.active) entry.was else listOf()).map { was ->
        Refusal(was, "x", "option_moved", "has moved: set " + Option.OPTION.values
          .filter { it.active && was in it.was }.map { it.path }.sorted().joinToString(" or ") + " instead")
      } +
      listOfNotNull(entry.retired?.let { Refusal(entry.path, "x", "option_retired", "is retired: $it") }) +
      (entry.unused?.let { why ->
        (listOf(entry.path) + entry.was).filter { at -> Option.OPTION.values.none { it.active && at in it.was } }
          .map { Refusal(it, "x", "option_unused", "is not used: $why") }
      } ?: listOf())
  }

  private fun depth(path: String): Int = path.split(".").size

  // A value of the kind an earlier form took.
  private fun former(from: String): Any? = when (from) {
    "null" -> null
    "string" -> "x"
    "number" -> 20
    "map" -> linkedMapOf<String, Any?>("former" to "x")
    "list" -> listOf("x")
    "boolean" -> true
    else -> Any()
  }

  // The test option alone puts the client in test mode, its feature on.
  @Test
  fun theTestOptionSwitchesTheTestFeatureOn() {
    assumeTrue(null != Helpers.toMapAny(Config.makeConfig()["feature"])?.get("test"),
      "this SDK does not generate the test feature")
    val client = ProjectNameSDK(placed(RunnerSupport.pathOf("test.active"), true))
    val root = client.getRootCtx()
    assertEquals(true, Option.option(root, Option.DERIVED.testmode))
    assertEquals(true, Option.featureOption(root, "test", "active"))
    assertEquals(true, Option.walk(client.options(), Option.featurePath("test", "active")))
  }

  // A list replaces the default whole, where a merge by index would keep the
  // default's tail: the client's own, the project config's and a feature's.
  @Test
  fun aListReplacesItsDefault() {
    val entry = Option.OPTION["allow.method"]
    assumeTrue(entry?.default is List<*>, "this SDK has no allow.method list")
    val path = entry!!.path
    val made = { opts: Map<String, Any?>, at: String ->
      Option.walk(ProjectNameSDK(RunnerSupport.atPath(quiet(opts))).options(), at)
    }
    assertEquals(listOf("DELETE"), made(placed(path, listOf("DELETE")), path))
    assertEquals(entry.default, made(mapOf(), path))

    val client = ProjectNameSDK(RunnerSupport.atPath(quiet(mapOf())))
    val utility = client.getUtility()
    val config = LinkedHashMap(Config.sharedConfig())
    val cfgopts = Struct.clone(Helpers.toMapAny(config["options"]) ?: linkedMapOf<String, Any?>())
      as MutableMap<String, Any?>
    RunnerSupport.place(cfgopts, path, listOf("GET", "POST", "PUT"))
    config["options"] = cfgopts
    val configured = { opts: Map<String, Any?> ->
      val ctxmap = linkedMapOf<String, Any?>("client" to client, "utility" to utility,
        "options" to RunnerSupport.atPath(quiet(opts)), "config" to config)
      Option.walk(utility.makeOptions(utility.makeContext(ctxmap, client.getRootCtx())), path)
    }
    assertEquals(listOf("DELETE"), configured(placed(path, listOf("DELETE"))))
    assertEquals(listOf("GET", "POST", "PUT"), configured(mapOf()))

    if (null != Helpers.toMapAny(config["feature"])?.get("retry")) {
      val statuses = Option.featurePath("retry", "statuses")
      val opts = placed(Option.featurePath("retry", "active"), true)
      RunnerSupport.place(opts, statuses, listOf(503))
      assertEquals(listOf(503), made(opts, statuses))
    }
  }

  // Each map an option with a default sits in: an empty one is filled, and a
  // value of another kind is refused, never replaced by the defaults. So is one
  // in place of the feature map that test mode switches the mock on in.
  @Test
  fun refusesAValueGivenWhereAnOptionTakesAMap() {
    val typed = Option.OPTION.values.filter { it.active && null != it.default }
    val maps = typed.flatMap { entry ->
      val keys = entry.path.split(".")
      (1 until keys.size).map { keys.take(it).joinToString(".") }
    }.distinct().sorted()
    assertFalse(maps.isEmpty(), "this SDK's table has no option with a default inside a map")

    for (path in maps) {
      val given = placed(RunnerSupport.pathOf("base"), base)
      RunnerSupport.place(given, path, linkedMapOf<String, Any?>())
      RunnerSupport.place(given, RunnerSupport.pathOf("auth.active"), false)
      val out = ProjectNameSDK(given).options()
      for (entry in typed.filter { it.path.startsWith("$path.") }) {
        assertEquals(entry.default, Option.walk(out, entry.path), entry.path)
      }
    }

    val cases = maps.flatMap { path -> listOf<Any>(123, "x").map { placed(path, it) } } +
      listOf(Option.OPTION["feature"]!!.path, RunnerSupport.pathOf("feature.test")).map { path ->
        placed(path, 5).also { RunnerSupport.place(it, Option.OPTION["test.active"]!!.path, true) }
      }
    for (opts in cases) {
      val err = assertThrows(SdkError::class.java, { ProjectNameSDK(opts) }, opts.toString())
      assertEquals("options_invalid", err.code, "$opts: ${err.msg}")
    }
    println("construction: refused ${cases.size} value(s) given where a map is expected")
  }

  // The credential a caller sets at the options a scheme binds goes out as the
  // scheme places it, for each scheme that places one where the primary does;
  // with auth switched off, none goes out.
  @Test
  fun theCredentialGoesWhereTheSchemeBindsIt() {
    val config = Config.makeConfig()
    val schemes = ((config["schemes"] as? List<*>) ?: listOf<Any?>()).mapNotNull { Helpers.toMapAny(it) }
    assumeTrue(schemes.isNotEmpty(), "this SDK declares no scheme")
    val where = { scheme: Map<String, Any?> -> Helpers.toMapAny(scheme["auth"])?.get("in") as? String ?: "header" }
    val primary = where(schemes[0])
    val urls = mutableListOf<String>()
    val sent = mutableListOf<Map<String, String>>()
    val fetcher: FetcherFn = { _, fullurl, fetchdef ->
      val headers = linkedMapOf<String, String>()
      for ((key, value) in (fetchdef["headers"] as? Map<*, *>) ?: mapOf<Any?, Any?>()) {
        headers[key.toString().lowercase()] = value.toString()
      }
      urls.add(fullurl)
      sent.add(headers)
      linkedMapOf<String, Any?>("status" to 200, "ok" to true,
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
    }
    val kinds = mutableListOf<String>()
    for ((i, scheme) in schemes.withIndex()) {
      val kind = scheme["kind"] as? String ?: ""
      if ("hmac" == kind || primary != where(scheme)) continue
      val slots = (Helpers.toMapAny(scheme["slot"]) ?: linkedMapOf()).entries
        .sortedBy { SLOTS.indexOf(it.key) }.map { it.value.toString() }
      val opts = linkedMapOf<String, Any?>("base" to base,
        "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))
      slots.forEachIndexed { at, id -> RunnerSupport.place(opts, id, if (0 == at) "k1" else "p1") }
      if (0 < i) RunnerSupport.place(opts, "auth.scheme", scheme["name"])
      val auth = Helpers.toMapAny(scheme["auth"]) ?: linkedMapOf()
      val header = (auth["name"] as? String ?: "authorization").lowercase()
      val prefix = auth["prefix"] as? String ?: ""
      val value = if ("basic" == kind)
        Base64.getEncoder().encodeToString("k1:p1".toByteArray(Charsets.UTF_8)) else "k1"
      for (on in listOf(true, false)) {
        val given = LinkedHashMap(opts)
        if (!on) given["auth"] = LinkedHashMap(Helpers.toMapAny(given["auth"]) ?: mapOf()).apply { put("active", false) }
        val res = ProjectNameSDK(RunnerSupport.atPath(given))
          .direct(linkedMapOf<String, Any?>("path" to "/bound", "method" to "GET"))
        assertTrue(true == res["ok"], "the request failed: ${res["err"]}")
        val headers = sent.last()
        val query = (URI.create(urls.last()).rawQuery ?: "").split("&").filter { "" != it }
          .map { it.split("=", limit = 2) }
          .associate { URLDecoder.decode(it[0], StandardCharsets.UTF_8) to
            URLDecoder.decode(it.getOrElse(1) { "" }, StandardCharsets.UTF_8) }
        val seen = "${urls.last()} $headers"
        val got = when (primary) {
          "query" -> query[auth["name"] as? String ?: ""]
          "cookie" -> (headers["cookie"] ?: "").split(";").map { it.trim() }
            .firstOrNull { it.startsWith((auth["name"] as? String ?: "") + "=") }?.substringAfter("=")
          else -> headers[header]
        }
        if (on) {
          assertEquals(if ("header" == primary && "" != prefix) "$prefix $value" else value, got, seen)
        } else {
          assertEquals(null, got, "auth is off, yet the credential went out: $seen")
        }
      }
      kinds.add(kind)
    }
    assumeTrue(kinds.isNotEmpty(), "no scheme of this SDK places a credential where its primary does")
    println("construction: a credential bound by " + kinds.joinToString(", ") +
      " goes where its scheme places it, and none with auth off")
  }

  // The SDK's name, as its errors begin.
  private fun sdkName(): String =
    (Helpers.toMapAny(Config.makeConfig()["main"])?.get("name") as? String)?.takeIf { "" != it } ?: "SDK"

  private val SLOTS = listOf("key", "token", "user", "id", "pass", "secret")

  // Options holding one value, at a dotted path.
  private fun placed(path: String, value: Any?): MutableMap<String, Any?> {
    val out = linkedMapOf<String, Any?>()
    val keys = path.split(".")
    var node: MutableMap<String, Any?> = out
    for (key in keys.dropLast(1)) {
      node = node.getOrPut(key) { linkedMapOf<String, Any?>() } as MutableMap<String, Any?>
    }
    node[keys.last()] = value
    return out
  }
}
