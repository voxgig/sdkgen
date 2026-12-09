package KOTLINPACKAGE.sdktest

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.function.Supplier

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeFalse
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError

class ConstructionTest {

  // A base of its own, so the client takes the first scheme, not a server's.
  private val base = "https://keyless.example.test"

  @Test
  fun keyless() {
    val config = Config.makeConfig()
    val options = Helpers.toMapAny(config["options"]) ?: linkedMapOf()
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
      val err = assertThrows(SdkError::class.java) { ProjectNameSDK(opts) }
      assertEquals("auth_required", err.code, err.msg)
      for (name in credential) {
        assertTrue(err.msg.contains(name), "$name: ${err.msg}")
      }
      assertTrue(err.msg.contains("pass \"auth\" to null"), err.msg)
      assertEquals(0, sent.size, "a refused client sent a request")
      println("keyless: refused without " + credential.joinToString(", "))
      return
    }

    val res = ProjectNameSDK(opts).direct(linkedMapOf<String, Any?>("path" to "/keyless", "method" to "GET"))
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
    val options = Helpers.toMapAny(config["options"]) ?: linkedMapOf()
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
      val client = ProjectNameSDK(opts)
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
        assertEquals(bare + unset(needs.take(1)), answer(set.associateWith { "k1" }))
        println("keyless: 401 with " + set.joinToString(" and ") + " set names " + needs[0])
      }
    }
    if (needs.isNotEmpty()) {
      assertEquals(bare + ": auth is switched off for this client",
        answer(mapOf("auth" to null)))
      println("keyless: 401 with auth off says so")
    }
    val keyed = answer((if (needs.isEmpty()) listOf("apikey") else needs).associateWith { "k1" })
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
}
