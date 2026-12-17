package KOTLINPACKAGE.sdktest

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import java.lang.reflect.Modifier
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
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

@Suppress("UNCHECKED_CAST")
class ConstructionTest {

  // A base of its own, so the client takes the first scheme, not a server's.
  private val base = "https://keyless.example.test"

  // The config's options where the generator sets them.
  private fun configured(config: Map<String, Any?>): MutableMap<String, Any?> =
    RunnerSupport.atHome(Helpers.toMapAny(config["options"]) ?: linkedMapOf())

  // How a refusal spells passing null at an option's path.
  private fun nullAt(path: String): String {
    val keys = path.split(".")
    var inner = "null"
    for (key in keys.drop(1).asReversed()) {
      inner = "mapOf(\"$key\" to $inner)"
    }
    return "\"" + keys[0] + "\" to " + inner
  }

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
    for (name in listOf("apikey", "secret")) {
      val value = options[name]
      assumeFalse(value is String && "" != value, "keyless: skipped, this SDK's config sets a credential")
    }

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
      assertTrue(err.msg.contains("pass " + nullAt(RunnerSupport.pathOf("auth"))), err.msg)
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
    for (name in listOf("apikey", "secret")) {
      val value = options[name]
      assumeFalse(value is String && "" != value, "keyless: skipped, this SDK's config sets a credential")
    }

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
        assertEquals(bare + unset(needs.take(1)), answer(set.associate { RunnerSupport.homeOf(it) to "k1" }))
        println("keyless: 401 with " + set.joinToString(" and ") + " set names " + needs[0])
      }
    }
    if (needs.isNotEmpty()) {
      assertEquals(bare + ": auth is switched off for this client",
        answer(mapOf("auth" to null)))
      println("keyless: 401 with auth off says so")
    }
    val keyed = answer((if (needs.isEmpty()) listOf("apikey") else needs.map { RunnerSupport.homeOf(it) })
      .associateWith { "k1" })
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
        set["auth"] = null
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

  // The client reads its options once, from a map of its own that optionsMap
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
      "auth" to null, "headers" to linkedMapOf<String, Any?>("x-probe-a" to "1"),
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
    val held = Option.walk(client.optionsMap(), RunnerSupport.pathOf("headers")) as? Map<*, *>
    assertEquals(listOf("x-probe-a"), held?.keys?.map { it.toString() }?.filter { it.startsWith("x-probe-") })
    assertEquals(base, Option.walk(client.optionsMap(), RunnerSupport.pathOf("base")))
  }

  // The client's options are a private field that optionsMap copies, and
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
  // earlier path is refused, naming where to set it now.
  @Test
  fun refusesAMovedOrRetiredOption() {
    val moved = Option.OPTION.values.sortedBy { it.slot }.filter { it.was.isNotEmpty() }
    val retired = Option.OPTION.values.sortedBy { it.slot }.filter { null != it.retired }
    assumeTrue(moved.isNotEmpty() || retired.isNotEmpty(), "this SDK moves and retires no option")
    val name = (Helpers.toMapAny(Config.makeConfig()["main"])?.get("name") as? String)
      ?.takeIf { "" != it } ?: "SDK"
    // A path beneath another earlier path is refused as that one.
    val earlier = moved.flatMap { it.was }
    var refused = 0
    for (entry in moved) {
      for (was in entry.was.filter { was -> earlier.none { was.startsWith("$it.") } }) {
        val err = assertThrows(SdkError::class.java) { ProjectNameSDK(placed(was, "x")) }
        assertEquals("option_moved", err.code, err.msg)
        assertEquals("$name: the $was option has moved: set ${entry.path} instead", err.msg)
        refused++
      }
    }
    for (entry in retired) {
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(placed(entry.path, "x")) }
      assertEquals("option_retired", err.code, err.msg)
      assertEquals("$name: the ${entry.path} option is retired" +
        (if ("" == entry.retired) "" else ": " + entry.retired), err.msg)
    }
    println("construction: refused $refused moved and ${retired.size} retired option(s)")
  }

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
