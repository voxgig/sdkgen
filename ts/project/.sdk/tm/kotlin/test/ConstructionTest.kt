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

  // The sets of schemes a client chooses between, and the first.
  private val sets: List<Map<String, Any?>> = RunnerSupport.sets()
  private val first: Map<String, Any?>? = sets.firstOrNull()

  private fun strings(list: Any?): List<String> = (list as? List<*>)?.map { it.toString() } ?: listOf()

  private fun idPath(id: String): String = Option.OPTION[id]?.path ?: id

  private fun schemesOf(set: Map<*, *>?): List<Map<String, Any?>> = Option.setSchemes(set)

  private fun nameOf(node: Map<*, *>?): String = node?.get("name") as? String ?: ""

  private fun kindOf(node: Map<*, *>?): String = node?.get("kind") as? String ?: ""

  private fun firstScheme(config: Map<String, Any?>): Map<String, Any?>? =
    (config["schemes"] as? List<*>)?.firstOrNull()?.let { Helpers.toMapAny(it) }

  // What the first set is refused without, the options that set it, and
  // whether it signs, by path.
  private fun firstRequired(config: Map<String, Any?>): List<String> =
    if (null != first) strings(first["credential"]).map { idPath(it) }
    else strings(firstScheme(config)?.get("credential") ?: config["credential"])

  private fun firstNeeds(config: Map<String, Any?>): List<String> =
    if (null != first) strings(first["option"]).map { idPath(it) }
    else strings(firstScheme(config)?.get("needs") ?: config["needs"])

  // A header name in lower case, and with its first letter upper case.
  private fun spellings(name: String): List<String> =
    listOf(name.lowercase(), name.substring(0, 1).uppercase() + name.substring(1).lowercase())

  // Each header of a request, by lower-cased name, a name spelled twice joined.
  private fun lowered(fetchdef: Map<String, Any?>): Map<String, String> =
    Helpers.toMapAny(fetchdef["headers"]).orEmpty().entries.groupBy({ it.key.lowercase() }, { it.value.toString() })
      .mapValues { it.value.joinToString(", ") }

  private fun whereOf(scheme: Map<String, Any?>): String =
    (Option.walk(scheme, "auth.in") as? String)?.takeIf { "" != it } ?: "header"

  // The name a scheme sends under, which the config omits where it is the default.
  private fun sentAs(scheme: Map<String, Any?>): String =
    (Option.walk(scheme, "auth.name") as? String)?.takeIf { "" != it } ?: "Authorization"

  private fun schemeAt(where: String, name: String): Map<String, Any?> =
    mapOf("auth" to mapOf("in" to where, "name" to name))

  // The options that set a value under a scheme's name for every call: a header
  // or a cookie, in each spelling of the header, or a parameter's default.
  private fun ways(scheme: Map<String, Any?>, value: String): List<Map<String, Any?>> {
    val name = sentAs(scheme)
    val (header, text) = when (whereOf(scheme)) {
      "query" -> return listOf(mapOf("params" to linkedMapOf<String, Any?>(name to value)))
      "cookie" -> "cookie" to "theme=dark; $name=$value"
      else -> name to value
    }
    return spellings(header).map { mapOf("headers" to linkedMapOf<String, Any?>(it to text)) }
  }

  // The schemes of a set that place a credential, where a signer signs.
  private fun placers(set: Map<*, *>?): List<Map<String, Any?>> = schemesOf(set).filter { "hmac" != kindOf(it) }

  // Whether both schemes send under one name in one place.
  private fun alike(one: Map<String, Any?>, two: Map<String, Any?>): Boolean =
    whereOf(one) == whereOf(two) && sentAs(one).equals(sentAs(two), ignoreCase = "header" == whereOf(one))

  // The schemes of a set whose credential goes out: of those alike, the last.
  private fun sending(schemes: List<Map<String, Any?>>): List<Map<String, Any?>> =
    schemes.filterIndexed { i, scheme -> schemes.drop(i + 1).none { alike(scheme, it) } }

  // The schemes of a set that no other scheme of it is alike to.
  private fun unshared(schemes: List<Map<String, Any?>>): List<Map<String, Any?>> =
    schemes.filter { scheme -> schemes.none { it !== scheme && alike(scheme, it) } }

  // A value that went out as a credential is one the cleaned copies mask.
  private fun registered(client: ProjectNameSDK, value: String): Boolean =
    value !in client.getUtility().clean(client.getRootCtx(), linkedMapOf<String, Any?>("probe" to value)).toString()

  // A key for the first set, which may need no option.
  private fun firstKeys(value: String): Map<String, Any?> =
    firstNeeds(Config.makeConfig()).let { if (it.isEmpty()) RunnerSupport.credential(value) else holding(it, value) }

  private fun firstSigns(config: Map<String, Any?>): Boolean =
    (if (null != first) schemesOf(first) else listOfNotNull(firstScheme(config))).any { "hmac" == kindOf(it) }

  // The active feature that resolves the credential, in these options.
  private fun resolver(options: Map<String, Any?>): String? =
    listOf("secrets", "station").find { true == Option.walk(options, Option.featurePath(it, "active")) }

  // A config that starts such a feature leaves the keyless tests nothing to prove.
  // gradle names no reason for a skip, so the test prints it.
  private fun skipResolved() {
    val name = resolver(ProjectNameSDK(RunnerSupport.atPath(quiet(mapOf()))).options())
    val why = "keyless: skipped, the $name feature resolves the credential"
    if (null != name) println(why)
    assumeTrue(null == name, why)
  }

  @Test
  fun anActiveStationResolvesTheCredential() {
    fun station(active: Boolean) =
      RunnerSupport.atPath(mapOf("feature" to mapOf("station" to mapOf("active" to active))))
    assertEquals("station", resolver(station(true)))
    assertEquals(null, resolver(station(false)))
  }

  @Test
  fun keyless() {
    val config = Config.makeConfig()
    val options = configured(config)
    val credential = firstRequired(config)
    val placing = (if (null != first) schemesOf(first)
      else listOf(linkedMapOf<String, Any?>("auth" to (Helpers.toMapAny(options["auth"]) ?: linkedMapOf<String, Any?>()))))
      .filter { "hmac" != kindOf(it) }
    assumeFalse(firstSigns(config),
      "keyless: skipped, the first scheme signs, which the hmac feature does")
    skipResolved()
    assumeFalse(keyed(options), "keyless: skipped, this SDK's config sets a credential")

    val urls = mutableListOf<String>()
    val sent = mutableListOf<Map<String, String>>()
    val fetcher: FetcherFn = { _, fullurl, fetchdef ->
      urls.add(fullurl)
      sent.add(lowered(fetchdef))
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
    for (scheme in placing) {
      val auth = Helpers.toMapAny(scheme["auth"]) ?: linkedMapOf()
      val name = auth["name"] as? String ?: ""
      val where = auth["in"] as? String ?: ""
      val absent = mutableListOf("authorization", "cookie")
      if (("" == where || "header" == where) && "" != name) {
        absent.add(name.lowercase())
      }
      for (header in absent) {
        assertFalse(headers.containsKey(header), "$header was sent: $seen")
      }
      if ("query" == where && "" != name) {
        for (pair in (URI.create(urls[0]).rawQuery ?: "").split("&").filter { "" != it }) {
          val key = URLDecoder.decode(pair.split("=", limit = 2)[0], StandardCharsets.UTF_8)
          assertFalse(name == key, "the credential parameter was sent: $seen")
        }
      }
    }
    val prefixed = Regex("^(basic|bearer)\\b", RegexOption.IGNORE_CASE)
    for (value in headers.values) {
      assertFalse(prefixed.containsMatchIn(value), "a credential header was sent: $seen")
    }
    println("keyless: sent 1 request, no credential")
  }

  // What an unauthorized answer says where the first set lacks these options, and
  // the feature that would place a credential for one of its schemes.
  private fun unset(names: List<String>): String {
    val many = 1 < names.size
    val listed = if (many) names.dropLast(1).joinToString(", ") + " and " + names.last() else names[0]
    val feature = schemesOf(first).firstOrNull { scheme ->
      null != scheme["feature"] && RunnerSupport.slotIds(scheme).any { idPath(it) in names }
    }?.get("feature")
    return ": the $listed " + (if (many) "options are" else "option is") + " not set" +
      (if (null == feature) "" else (if (many) ", and" else " and") + " the $feature feature is not active")
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  @Test
  fun keyless401() {
    val config = Config.makeConfig()
    val options = configured(config)
    val credential = firstRequired(config)
    val needs = firstNeeds(config)
    assumeFalse(firstSigns(config),
      "keyless: skipped, the first scheme signs, which the hmac feature does")
    skipResolved()
    assumeFalse(keyed(options), "keyless: skipped, this SDK's config sets a credential")

    val answer = { set: Map<String, Any?> -> answer401(set).said }

    val bare = "request: 401: Unauthorized"
    val named = needs.joinToString(" and ")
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
    val keys = if (needs.isEmpty()) RunnerSupport.credential("k1") else holding(needs, "k1")
    val keyed = answer(keys)
    assertEquals(bare, keyed)
    println("keyless: 401 with a credential reads " + keyed)
    if (credential.isNotEmpty()) {
      return
    }

    // What the caller sets under the scheme's name goes out where the client
    // places no credential and gives way to the one it places, once either way,
    // and the refusal names no option. A set of several schemes has no one name.
    val scheme = schemesOf(first).firstOrNull() ?: mapOf("auth" to options["auth"])
    if (1 < schemesOf(first).size || (null == Option.walk(scheme, "auth.name") && needs.isEmpty())) {
      println("keyless: 401 with the caller's own credential: none, the first set has no one name")
      return
    }
    var sent = 0
    var replaced = 0
    var read = 0
    for (way in ways(scheme, "OWN01")) {
      for (set in listOf(mapOf(), mapOf("auth" to off), keys)) {
        val got = answer401(set + way, scheme)
        val value = carried(got.wire, scheme)
        if (keys === set) {
          assertTrue(null != value && "OWN01" !in value && ", " !in value, "$way with $set: ${got.wire}")
          replaced++
        } else {
          assertEquals("OWN01", value, "$way with $set: ${got.wire}")
          sent++
        }
        assertEquals(bare, got.said, "$way with $set")
        read++
      }
    }
    println("keyless: 401 with the caller's own ${whereOf(scheme)}: sent $sent, replaced $replaced, bare $read")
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
    // A project may start cache for every client, which would answer the repeats.
    val client = ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to base,
      "auth" to off, "headers" to linkedMapOf<String, Any?>("x-probe-a" to "1"),
      "feature" to linkedMapOf<String, Any?>("cache" to off),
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

  private fun activePath(name: String): String = RunnerSupport.pathOf("feature.$name.active")

  // Options for a live client that turns each of these features on.
  private fun turningOn(names: List<String>, testmode: Boolean = false): MutableMap<String, Any?> {
    val opts = RunnerSupport.asGiven(quiet(mapOf()))
    for (name in names) RunnerSupport.place(opts, activePath(name), true)
    if (testmode) RunnerSupport.place(opts, Option.OPTION["test.active"]!!.path, true)
    return opts
  }

  // The config as a model that turns the feature on leaves it.
  private fun switchedOn(name: String): Map<String, Any?> {
    val config = Config.makeConfig()
    val inside = RunnerSupport.pathOf("feature") + ".$name."
    val path = activePath(name)
    RunnerSupport.place(config, if (path.startsWith(inside)) "feature.$name.options." + path.removePrefix(inside)
      else "options.$path", true)
    return config
  }

  // The options a client makes of these, each at its path, under a config.
  private fun madeUnder(options: Map<String, Any?>, config: Map<String, Any?>): MutableMap<String, Any?> {
    val client = ProjectNameSDK.testSDK(null, null)
    val utility = client.getUtility()
    val ctxmap = linkedMapOf<String, Any?>("client" to client, "utility" to utility,
      "options" to options, "config" to config)
    return utility.makeOptions(utility.makeContext(ctxmap, client.getRootCtx()))
  }

  // A client outside test mode has to set a required option, and one of a
  // feature's only where it turns the feature on, however it does.
  @Test
  fun aRequiredOption() {
    val required = Option.OPTION.values.filter { it.required }.sortedBy { it.slot }
    assumeTrue(required.isNotEmpty(), "this SDK requires no option")

    // A test client is refused for none, and shows which start with no value.
    val names = required.mapNotNull { it.feature }.filter { "test" != it }.distinct()
    val held = madeUnder(turningOn(names, true), Config.makeConfig())
    val unset = required.filter { entry -> Option.walk(held, entry.path).let { null == it || "" == it } }
    val starts = madeUnder(turningOn(listOf(), true), Config.makeConfig())
    val own = names.filter { true == Option.walk(starts, activePath(it)) }

    var refused = 0
    var created = 0
    val judge = { options: Map<String, Any?>, config: Map<String, Any?>, on: List<String> ->
      val want = unset.firstOrNull { null == it.feature || it.feature in on }
      if (null == want) {
        madeUnder(options, config)
        created++
      } else {
        val err = assertThrows(SdkError::class.java, { madeUnder(options, config) }, options.toString())
        assertEquals("option_required", err.code, err.msg)
        assertTrue(err.msg.endsWith(": the ${want.path} option is required"), err.msg)
        refused++
      }
    }

    judge(turningOn(listOf()), Config.makeConfig(), own)
    for (name in names) {
      val others = own - name
      val off = turningOn(listOf())
      RunnerSupport.place(off, activePath(name), false)
      judge(turningOn(listOf(name)), Config.makeConfig(), others + name)
      judge(turningOn(listOf()), switchedOn(name), others + name)
      judge(off, Config.makeConfig(), others)
      judge(off, switchedOn(name), others)
      if (activePath(name) == RunnerSupport.pathOf("feature") + ".$name.active") {
        val listed = turningOn(listOf())
        RunnerSupport.place(listed, RunnerSupport.pathOf("feature"),
          listOf(linkedMapOf<String, Any?>("name" to name, "active" to true)), true)
        judge(listed, Config.makeConfig(), others + name)
      }
    }
    println("required: refused $refused client(s), created $created with its feature off")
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

  // A feature that starts has the settings the model gives it, whether its
  // switch alone is given or the model starts it, and wherever this SDK sets
  // the switch.
  @Test
  fun aFeatureThatStartsHasTheModelsSettings() {
    val features = Helpers.toMapAny(Config.makeConfig()["feature"]) ?: linkedMapOf<String, Any?>()
    var held = 0
    for (on in listOf(listOf<String>()) + features.keys.map { listOf(it) }) {
      val options = RunnerSupport.filled(turningOn(on))
      val out = madeUnder(options, Config.makeConfig())
      for (name in features.keys.filter { true == Option.walk(out, activePath(it)) }) {
        val own = Helpers.toMapAny(Helpers.toMapAny(features[name])?.get("options")) ?: linkedMapOf<String, Any?>()
        for (key in own.keys.filter { "active" != it }) {
          val path = RunnerSupport.pathOf("feature") + ".$name.$key"
          if (null != Option.walk(options, path)) continue
          assertEquals(own[key], Option.walk(out, path), path)
          held++
        }
      }
    }
    println("features: a client held $held setting(s) of the model")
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
      val out = ProjectNameSDK(RunnerSupport.filled(given)).options()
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
  // scheme places it, for each scheme a set sends alone that places one, where
  // that scheme declares it; with auth switched off, none goes out.
  @Test
  fun theCredentialGoesWhereTheSchemeBindsIt() {
    val schemes = sets.mapNotNull { schemesOf(it).singleOrNull() }
      .filter { kindOf(it) in listOf("apikey", "bearer", "basic") }
    assumeTrue(schemes.isNotEmpty(), "this SDK declares no scheme placing a credential that a set sends alone")
    val where = { scheme: Map<String, Any?> -> Helpers.toMapAny(scheme["auth"])?.get("in") as? String ?: "header" }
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
    for (scheme in schemes) {
      val kind = kindOf(scheme)
      val primary = where(scheme)
      val slots = (Helpers.toMapAny(scheme["slot"]) ?: linkedMapOf()).entries
        .sortedBy { SLOTS.indexOf(it.key) }.map { it.value.toString() }
      val opts = linkedMapOf<String, Any?>("base" to base,
        "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))
      slots.forEachIndexed { at, id -> RunnerSupport.place(opts, id, if (0 == at) "k1" else "p1") }
      if ("" != nameOf(scheme)) RunnerSupport.place(opts, "auth.scheme", nameOf(scheme))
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
    println("construction: a credential bound by " + kinds.joinToString(", ") +
      " goes where its scheme places it, and none with auth off")
  }

  // The options a client of this SDK's own config makes, at their paths. A
  // base of its own leaves the set to the caller and the values.
  private fun chose(options: Map<String, Any?>): MutableMap<String, Any?> {
    val client = ProjectNameSDK.testSDK(null, null)
    val utility = client.getUtility()
    val given = linkedMapOf<String, Any?>("base" to base)
    given.putAll(options)
    val ctxmap = linkedMapOf<String, Any?>("client" to client, "utility" to utility,
      "options" to RunnerSupport.atPath(given), "config" to Config.makeConfig())
    return utility.makeOptions(utility.makeContext(ctxmap, client.getRootCtx()))
  }

  private fun chosenSet(options: Map<String, Any?>): Any? =
    Option.walk(chose(options), RunnerSupport.pathOf("auth.scheme"))

  private fun refusedBy(options: Map<String, Any?>, code: String, vararg words: String) {
    val err = assertThrows(SdkError::class.java) { chose(options) }
    assertEquals(code, err.code, err.msg)
    for (word in words) {
      assertTrue(err.msg.contains(word), "$word: ${err.msg}")
    }
  }

  // These options with each of these keys set over them.
  private fun over(options: Map<String, Any?>, vararg keys: Pair<String, Any?>): MutableMap<String, Any?> =
    LinkedHashMap(options).apply { putAll(keys) }

  private fun authOf(name: Any?, vararg more: Pair<String, Any?>): MutableMap<String, Any?> =
    linkedMapOf<String, Any?>("scheme" to name).apply { putAll(more) }

  private fun hasFeature(name: String): Boolean =
    null != Helpers.toMapAny(Config.makeConfig()["feature"])?.get(name)

  private fun setSigns(set: Map<String, Any?>): Boolean = schemesOf(set).any { "hmac" == kindOf(it) }

  // A value for each option a set's schemes read, and the signer on where the
  // set signs and this SDK carries it.
  private fun keysOf(set: Map<String, Any?>): MutableMap<String, Any?> {
    val keys = holding(RunnerSupport.setIds(set).map { idPath(it) }, "v1")
    if (setSigns(set) && hasFeature("hmac")) {
      RunnerSupport.place(keys, RunnerSupport.pathOf("feature.hmac.active"), true)
    }
    return keys
  }

  // The options with the secrets and station features off, where this SDK carries
  // them: a model that switches one on exempts every client from the refusal.
  private fun quietly(options: MutableMap<String, Any?>): MutableMap<String, Any?> {
    for (name in listOf("secrets", "station").filter { hasFeature(it) }) {
      RunnerSupport.place(options, RunnerSupport.pathOf("feature.$name.active"), false)
    }
    return options
  }

  // Whether a client of a set can be built outside test mode.
  private fun buildable(set: Map<String, Any?>): Boolean =
    !setSigns(set) || hasFeature("hmac") || strings(set["credential"]).isEmpty()

  private class Refused(val client: ProjectNameSDK, val wire: Map<String, Any?>, val said: String)

  // A request the server refuses as unauthorized, for a client of these options:
  // what it sent, and the message. Its operation declares the scheme's name as an
  // argument, which the match gives or not.
  private fun answer401(options: Map<String, Any?>, scheme: Map<String, Any?>? = null,
    match: Map<String, Any?> = mapOf()): Refused =
    refusedCall(options, scheme, mapOf("reqmatch" to LinkedHashMap(match)))

  private fun refusedCall(options: Map<String, Any?>, scheme: Map<String, Any?>?,
    call: Map<String, Any?>): Refused {
    var wire: Map<String, Any?> = mapOf()
    val fetcher: FetcherFn = { _, fullurl, fetchdef ->
      wire = mapOf("url" to fullurl, "headers" to lowered(fetchdef))
      linkedMapOf<String, Any?>("status" to 401, "statusText" to "Unauthorized",
        "headers" to linkedMapOf<String, Any?>("content-type" to "application/json"),
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
    }
    val opts = linkedMapOf<String, Any?>("base" to base,
      "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))
    opts.putAll(options)
    val client = ProjectNameSDK(RunnerSupport.atPath(opts))
    val utility = client.getUtility()
    val args = linkedMapOf<String, Any?>("params" to mutableListOf<Any?>())
    if (null != scheme) {
      args[whereOf(scheme)] = mutableListOf<Any?>(linkedMapOf<String, Any?>(
        "name" to sentAs(scheme), "orig" to sentAs(scheme), "kind" to whereOf(scheme)))
    }
    val point = linkedMapOf<String, Any?>("parts" to mutableListOf<Any?>(), "args" to args,
      "params" to mutableListOf<Any?>(), "alias" to linkedMapOf<String, Any?>(),
      "transform" to linkedMapOf<String, Any?>())
    val ctx = utility.makeContext(LinkedHashMap(mapOf("opname" to "list", "point" to point) + call),
      client.getRootCtx())
    utility.makeSpec(ctx)
    utility.makeRequest(ctx)
    utility.makeResponse(ctx)
    val err = ctx.result?.err
    assertTrue(err is SdkError, err.toString())
    assertEquals("request_status", (err as SdkError).code, err.msg)
    assertEquals(401, ctx.result?.status, err.msg)
    return Refused(client, wire, err.msg)
  }

  // A set is named by its schemes' declared names joined by +, in any order; a
  // set of one scheme by that name, or by a kind no other scheme has. A name no
  // set sends alone, an unknown name and a shared kind are refused, listing the sets.
  @Test
  fun authSchemeNamesASet() {
    val named = sets.filter { "" != nameOf(it) && buildable(it) }
    assumeTrue(named.isNotEmpty(), "this SDK declares no named set")
    val schemes = sets.flatMap { schemesOf(it) }.distinctBy { nameOf(it) }
    val kinds = schemes.map { kindOf(it) }
    var bykind = 0
    for (set in named) {
      val names = schemesOf(set).map { nameOf(it) }
      for (name in listOf(nameOf(set), names.reversed().joinToString("+"))) {
        assertEquals(nameOf(set), chosenSet(over(keysOf(set), "auth" to authOf(name))), name)
      }
      val kind = kindOf(schemesOf(set)[0])
      if (1 == names.size && 1 == kinds.count { kind == it } && schemes.none { kind == nameOf(it) }) {
        assertEquals(nameOf(set), chosenSet(over(keysOf(set), "auth" to authOf(kind))), kind)
        bykind++
      }
    }
    refusedBy(mapOf("auth" to authOf("zznoset")), "scheme_unknown", "'zznoset'",
      sets.joinToString(", ") { nameOf(it) })
    val alone = sets.mapNotNull { schemesOf(it).singleOrNull() }.map { nameOf(it) }.toSet()
    val inner = schemes.firstOrNull { nameOf(it) !in alone }
    if (null != inner) {
      refusedBy(mapOf("auth" to authOf(nameOf(inner))), "scheme_unknown", "'" + nameOf(inner) + "'",
        nameOf(sets.first { set -> schemesOf(set).any { nameOf(inner) == nameOf(it) } }))
    }
    val shared = kinds.firstOrNull { k -> 1 < kinds.count { k == it } && schemes.none { k == nameOf(it) } }
    if (null != shared) {
      refusedBy(mapOf("auth" to authOf(shared)), "scheme_ambiguous", "'$shared'")
    }
    println("sets: named ${named.size} set(s), $bykind by kind, refused " +
      (1 + (if (null == inner) 0 else 1) + (if (null == shared) 0 else 1)) + " name(s)")
  }

  // With none named, the server in use names the set; else the first set whose
  // every option has a value; else the first, sent with what it has.
  @Test
  fun withNoSetNamedTheFirstWhoseEveryOptionHasAValue() {
    val usable = sets.filter { buildable(it) }
    assumeFalse(sets.size < 2 || usable.size < 2, "this SDK declares one set")
    var met = 0
    for (set in usable) {
      val given = RunnerSupport.setIds(set)
      val expected = sets.first { s -> RunnerSupport.setIds(s).all { it in given } }
      assertEquals(nameOf(expected), chosenSet(keysOf(set)), nameOf(set))
      if (expected === set) met++
    }
    assertEquals(nameOf(first), chosenSet(mapOf("test" to linkedMapOf<String, Any?>("active" to true))))
    var byserver = 0
    val servers = ((Config.makeConfig()["servers"] as? List<*>) ?: listOf<Any?>())
      .mapNotNull { Helpers.toMapAny(it) }.filter { null != it["set"] }
    for (server in servers) {
      val set = sets.firstOrNull { server["set"] == nameOf(it) }
      if (null == set || !buildable(set)) continue
      assertEquals(nameOf(set), chosenSet(over(keysOf(set),
        "server" to linkedMapOf<String, Any?>("name" to server["name"]))))
      byserver++
    }
    println("sets: chose $met of ${usable.size} set(s) by their values, $byserver by the server")
  }

  // Where the project requires its credential, a client no set of which it can
  // send is refused, naming every set that needs one, sets by or and options by
  // and; a set the caller names is refused without its own options, by path.
  @Test
  fun refusesAClientThatCanSendNoSetNamingEach() {
    val required = sets.filter { strings(it["credential"]).isNotEmpty() }
    val firstcred = strings(first?.get("credential"))
    assumeFalse(required.isEmpty() || firstcred.isEmpty(),
      "this SDK's project requires no credential of its first set")
    val words = if (1 < required.size)
      "set " + required.joinToString(", or ") { set ->
        strings(set["credential"]).joinToString(" and ") { "`" + idPath(it) + "`" }
      }
    else "set the " + firstcred.joinToString(" and ") { idPath(it) } + " option"
    refusedBy(quietly(linkedMapOf()), "auth_required", words,
      "set " + RunnerSupport.pathOf("auth.active") + " to false")
    var named = 0
    for (set in required.filter { "" != nameOf(it) && buildable(it) }) {
      refusedBy(over(quietly(linkedMapOf()), "auth" to authOf(nameOf(set))), "auth_required",
        "set the " + strings(set["credential"]).joinToString(" and ") { idPath(it) } + " option")
      chose(over(quietly(keysOf(set)), "auth" to authOf(nameOf(set))))
      named++
    }
    println("sets: refused naming ${required.size} set(s), and $named named set(s) without their own options")
  }

  // auth.name and auth.prefix place the credential of a set of one scheme; a
  // set of several places each where the API declares it, and refuses either.
  @Test
  fun aSetOfSeveralSchemesTakesNoAuthNameOrAuthPrefix() {
    val several = sets.filter { 1 < schemesOf(it).size && buildable(it) }
    assumeTrue(several.isNotEmpty(), "every set of this SDK holds one scheme")
    for (set in several) {
      for (key in listOf("name", "prefix")) {
        refusedBy(over(keysOf(set), "auth" to authOf(nameOf(set), key to "zz")), "set_placement",
          "'" + nameOf(set) + "'", RunnerSupport.pathOf("auth.$key"))
      }
    }
    println("sets: refused auth.name and auth.prefix for ${several.size} set(s) of several schemes")
  }

  // What one request of a client of these options carried.
  private fun sentWith(options: Map<String, Any?>): Map<String, Any?> {
    val seen = mutableListOf<Map<String, Any?>>()
    val fetcher: FetcherFn = { _, fullurl, fetchdef ->
      seen.add(mapOf("url" to fullurl, "headers" to lowered(fetchdef)))
      linkedMapOf<String, Any?>("status" to 200, "ok" to true,
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
    }
    val res = ProjectNameSDK(RunnerSupport.atPath(over(options, "base" to base,
      "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))))
      .direct(linkedMapOf<String, Any?>("path" to "/probe", "method" to "GET"))
    assertTrue(true == res["ok"] && seen.isNotEmpty(), "the request failed: ${res["err"]}")
    return seen[0]
  }

  // What one request carries under a scheme, where that scheme places it.
  private fun carried(wire: Map<String, Any?>, scheme: Map<String, Any?>): String? {
    val name = sentAs(scheme)
    val headers = wire["headers"] as? Map<*, *> ?: mapOf<Any?, Any?>()
    val found = mutableListOf<String>()
    when (whereOf(scheme)) {
      "query" -> {
        for (pair in (URI.create(wire["url"].toString()).rawQuery ?: "").split("&").filter { "" != it }) {
          val kv = pair.split("=", limit = 2)
          if (name == URLDecoder.decode(kv[0], StandardCharsets.UTF_8)) {
            found.add(URLDecoder.decode(kv.getOrElse(1) { "" }, StandardCharsets.UTF_8))
          }
        }
      }
      "cookie" -> {
        for (piece in (headers["cookie"] ?: "").toString().split(";")) {
          val kv = piece.trim().split("=", limit = 2)
          if (name == kv[0]) found.add(kv.getOrElse(1) { "" })
        }
      }
      else -> headers[name.lowercase()]?.let { found.add(it.toString()) }
    }
    return if (found.isEmpty()) null else found.joinToString(", ")
  }

  private fun formed(scheme: Map<String, Any?>, value: String): String {
    val auth = Helpers.toMapAny(scheme["auth"])
    val prefix = if ("header" == (auth?.get("in") ?: "header")) auth?.get("prefix") as? String ?: "" else ""
    return if ("" == prefix) value else "$prefix $value"
  }

  // With no feature placing it, each scheme of a set of several sends its own
  // options where the API declares it, whether the set is named or chosen by
  // its values. Of schemes that share a place the last one's credential is there.
  @Test
  fun aSetOfSeveralSchemesPlacesEachCredentialWhereItsSchemeDeclaresIt() {
    val several = sets.filter { set ->
      1 < schemesOf(set).size && schemesOf(set).all { kindOf(it) in listOf("apikey", "bearer", "basic") }
    }
    assumeTrue(several.isNotEmpty(), "this SDK declares no set of several schemes that each place a credential")
    var count = 0
    for (set in several) {
      val own = schemesOf(set).indices.map { listOf("ZZSET${it}A", "ZZSET${it}B") }
      val keys = linkedMapOf<String, Any?>()
      schemesOf(set).forEachIndexed { i, scheme ->
        keys.putAll(RunnerSupport.credential(own[i][0], if ("basic" == kindOf(scheme)) own[i][1] else null, scheme))
      }
      val ways = mutableListOf(over(keys, "auth" to authOf(nameOf(set))))
      if (nameOf(set) == chosenSet(keys)) ways.add(keys)
      for (options in ways) {
        val wire = sentWith(quietly(options))
        for (scheme in sending(schemesOf(set))) {
          val (key, pass) = own[schemesOf(set).indexOf(scheme)]
          val value = if ("basic" == kindOf(scheme))
            Base64.getEncoder().encodeToString("$key:$pass".toByteArray(Charsets.UTF_8)) else key
          assertEquals(formed(scheme, value), carried(wire, scheme), "${nameOf(set)}: ${nameOf(scheme)}: $wire")
          count++
        }
      }
    }
    println("sets: placed $count credential(s) of ${several.size} set(s) of several schemes, " +
      "each where its scheme declares it")
  }

  // The client of these options, and what one direct call it makes sends.
  private fun directly(options: Map<String, Any?>, args: Map<String, Any?> = mapOf()):
    Pair<ProjectNameSDK, Map<String, Any?>> {
    val seen = mutableListOf<Map<String, Any?>>()
    val fetcher: FetcherFn = { _, fullurl, fetchdef ->
      seen.add(mapOf("url" to fullurl, "headers" to lowered(fetchdef)))
      linkedMapOf<String, Any?>("status" to 200, "ok" to true,
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>() })
    }
    val client = ProjectNameSDK(RunnerSupport.atPath(over(options, "base" to base,
      "utility" to linkedMapOf<String, Any?>("fetcher" to fetcher))))
    val fetchargs = linkedMapOf<String, Any?>("path" to "/probe", "method" to "GET")
    fetchargs.putAll(args)
    val res = client.direct(fetchargs)
    assertTrue(true == res["ok"] && 1 == seen.size, "the request failed: ${res["err"]}, ${seen.size} sent")
    return client to seen[0]
  }

  // auth.name moves the credential of a set of one scheme. What the caller sets
  // under either name goes out where the client places none, and is a value to
  // clean; both names give way to a credential the client places.
  @Test
  fun whatACallerSetsUnderARenamedCredential() {
    val config = Config.makeConfig()
    val declared = placers(first).singleOrNull()
    assumeTrue(null != declared && 1 == schemesOf(first).size && !keyed(configured(config)),
      "the first set of this SDK places no one credential a client could rename")
    skipResolved()
    val renamed = "X-App-Id"
    val without = mutableListOf(mapOf("auth" to mapOf("name" to renamed, "active" to false)))
    if (firstRequired(config).isEmpty()) {
      without.add(mapOf("auth" to mapOf("name" to renamed)))
    }
    val where = whereOf(declared!!)
    val moved = schemeAt(where, renamed)
    var sent = 0
    var replaced = 0
    for (scheme in listOf(declared, moved)) {
      for (way in ways(scheme, "RENAMED01")) {
        for (options in without) {
          val got = answer401(options + way, scheme)
          assertEquals("RENAMED01", carried(got.wire, scheme), "$way with $options: ${got.wire}")
          assertTrue(registered(got.client, "RENAMED01"), "$way went out unregistered")
          sent++
        }
        val options = LinkedHashMap(firstKeys("KEYED01") + way)
        RunnerSupport.place(options, "auth.name", renamed)
        val wire = answer401(options, scheme).wire
        val value = carried(wire, moved)
        assertFalse("RENAMED01" in wire.toString() || null == value || ", " in value,
          "$way went out beside the credential: $wire")
        replaced++
      }
    }
    println("renamed: the caller's $where went out $sent time(s) and gave way $replaced time(s)")
  }

  // A client's header replaces the default of the same name, so one goes out.
  @Test
  fun aClientsHeaderReplacesADefaultWhateverItsCase() {
    val defaults = Helpers.toMapAny(configured(Config.makeConfig())["headers"]).orEmpty()
    assumeTrue(defaults.isNotEmpty(), "this SDK sends no header by default")
    for (name in defaults.keys) {
      for (own in spellings(name)) {
        val wire = directly(mapOf("auth" to off, "headers" to linkedMapOf<String, Any?>(own to "CLIENT01"))).second
        assertEquals("CLIENT01", carried(wire, schemeAt("header", name)), "$own: $wire")
      }
    }
  }

  // What a call passes under a name, itself or as its operation's argument, goes
  // out in place of the client's and of the credential, and the call is not
  // changed. A query argument gives way to the credential, and is then no secret.
  @Test
  fun whatACallPassesReplacesTheClientsWhateverAHeadersCase() {
    val switchedOff = mapOf<String, Any?>("auth" to off)
    val declared = placers(first).firstOrNull()
    val cases = mutableListOf(schemeAt("header", "x-probe-a") to switchedOff)
    if (null != declared) cases.add(declared to switchedOff)
    if (null != declared && 1 == schemesOf(first).size) cases.add(declared to firstKeys("KEYED01"))
    var sent = 0
    for ((i, case) in cases.withIndex()) {
      val (scheme, options) = case
      val name = sentAs(scheme)
      val calls = if ("query" != whereOf(scheme)) ways(scheme, "CALL01").reversed()
        else listOf(mapOf("query" to linkedMapOf<String, Any?>(name to "CALL01")), mapOf("path" to "/probe?$name=CALL01"))
      val clients = ways(scheme, "CLIENT01")
      for ((j, call) in calls.withIndex()) {
        val given = options + clients[j % clients.size]
        val passed = call.toString()
        val (client, wire) = directly(given, call)
        assertEquals("CALL01", carried(wire, scheme), "$passed with $given: $wire")
        assertEquals(passed, call.toString(), "the call was changed")
        assertTrue(0 == i || registered(client, "CALL01"), "$passed went out unregistered")
        val argued = answer401(given, scheme, mapOf(name to "CALL01"))
        val yields = "query" == whereOf(scheme) && 2 == i
        assertEquals(if (yields) "KEYED01" else "CALL01", carried(argued.wire, scheme),
          "an argument with $given: ${argued.wire}")
        assertFalse(yields && registered(argued.client, "CALL01"), "what gave way was registered")
        // Through a binary handle, what the entity's match holds is the call's own.
        val filed = refusedCall(given, scheme, mapOf("match" to linkedMapOf<String, Any?>(name to "HELD01"),
          "ctrl" to mapOf("transfer" to linkedMapOf<String, Any?>("slot" to "", "direction" to "write"))))
        assertEquals(if (yields) "KEYED01" else "HELD01", carried(filed.wire, scheme),
          "a handle with $given: ${filed.wire}")
        sent += if (yields) 1 else 2
      }
    }
    println("call: what a call passed went out $sent time(s)")
  }

  // In a set of several, what the caller sets stands in for the one scheme it names
  // and goes out beside the credentials of the others. Under the first set's
  // name it gives way to another set, and goes out where that one sends nothing.
  @Test
  fun whatACallerSetsBesideASet() {
    val firsts = placers(first)
    val placing = sets.filter { set ->
      strings(set["credential"]).isEmpty() && schemesOf(set).all { kindOf(it) in listOf("apikey", "bearer", "basic") }
    }
    val several = placing.filter { 1 < schemesOf(it).size && unshared(schemesOf(it)).isNotEmpty() }
    val others = placing.filter { set ->
      set !== first && firsts.isNotEmpty() && schemesOf(set).none { scheme -> firsts.any { alike(it, scheme) } }
    }
    assumeTrue(several.isNotEmpty() || others.isNotEmpty(), "no set of this SDK leaves a name for the caller to set")
    skipResolved()

    var beside = 0
    for (set in several) {
      for (scheme in unshared(schemesOf(set))) {
        val rest = schemesOf(set).filter { it !== scheme }
        val keys = linkedMapOf<String, Any?>()
        rest.forEach { keys.putAll(RunnerSupport.credential("SETKEY01", null, it)) }
        for (way in ways(scheme, "CALLER01")) {
          val got = answer401(over(keys + way, "auth" to authOf(nameOf(set))), scheme)
          assertEquals("CALLER01", carried(got.wire, scheme), "${nameOf(set)}: ${got.wire}")
          for (other in rest) {
            val value = carried(got.wire, other)
            assertTrue(null != value && ", " !in value, "${nameOf(set)}: ${nameOf(other)} beside $way: ${got.wire}")
          }
          assertEquals("request: 401: Unauthorized", got.said, "${nameOf(set)}: $way")
          beside++
        }
      }
    }
    var dropped = 0
    var kept = 0
    for (set in others) {
      for (scheme in firsts) {
        for (way in ways(scheme, "CALLER01")) {
          val gave = answer401(over(keysOf(set) + way, "auth" to authOf(nameOf(set))), scheme).wire
          assertEquals(null, carried(gave, scheme), "${nameOf(set)}: beside the set: $gave")
          dropped++
          val wire = answer401(over(way, "auth" to authOf(nameOf(set))), scheme).wire
          assertEquals("CALLER01", carried(wire, scheme), "${nameOf(set)}: $wire")
          kept++
        }
      }
    }
    println("sets: the caller's credential went out beside $beside credential(s), gave way to $dropped other " +
      "set(s), and went out for $kept that sent none")
  }

  // A set whose scheme needs a feature that is off, the signer or the secrets
  // feature that refreshes a token the caller does not hold, constructs where the
  // project does not require its credential, and an unauthorized answer names it.
  // What the caller sets under the scheme's name goes out in its place.
  @Test
  fun a401NamesTheFeatureASetNeedsThatIsOff() {
    val needing = sets.filter { set -> schemesOf(set).any { null != it["feature"] } && "" != nameOf(set) }
    assumeTrue(needing.isNotEmpty(), "no set of this SDK needs a feature")
    var named = 0
    var refused = 0
    var stood = 0
    for (set in needing) {
      val signs = setSigns(set)
      val options = if (signs) holding(RunnerSupport.setIds(set).map { idPath(it) }, "v1") else linkedMapOf<String, Any?>()
      for (scheme in schemesOf(set)) {
        val feature = scheme["feature"] as? String ?: continue
        if (hasFeature(feature)) RunnerSupport.place(options, RunnerSupport.pathOf("feature.$feature.active"), false)
      }
      options["auth"] = authOf(nameOf(set))
      if (strings(set["credential"]).isNotEmpty()) {
        refusedBy(options, if (signs) "hmac_inactive" else "auth_required")
        refused++
        continue
      }
      val said = answer401(options).said
      for (scheme in schemesOf(set).filter { null != it["feature"] }) {
        assertTrue(said.contains("the " + scheme["feature"] + " feature is not active"), said)
      }
      named++
      val one = schemesOf(set).singleOrNull() ?: continue
      val scheme = if (!signs) one
        else schemeAt("header", Option.walk(one, "hmac.header") as? String ?: continue)
      for (way in ways(scheme, "CALLER01")) {
        val got = answer401(options + way, scheme)
        assertEquals("request: 401: Unauthorized", got.said, "${nameOf(set)}: $way")
        assertEquals("CALLER01", carried(got.wire, scheme), "${nameOf(set)}: ${got.wire}")
        stood++
      }
    }
    println("features: $named set(s) constructed with a feature off and a 401 named it, $refused refused, " +
      "the caller's credential sent for one on $stood request(s)")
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
