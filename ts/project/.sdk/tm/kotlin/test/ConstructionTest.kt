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
}
