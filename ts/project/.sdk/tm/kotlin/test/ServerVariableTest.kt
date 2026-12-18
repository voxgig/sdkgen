package KOTLINPACKAGE.sdktest

// A templated base URL takes each {name} from the server.variable option. A
// missing or empty value fails construction; test mode fills in test-<name>.

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkError

class ServerVariableTest {

  // A variable no API declares, so the API's own server defaults cannot fill it.
  private val base = "https://api.example.test/bot{zzvar}"

  private fun build(vararg kv: Pair<String, Any?>): ProjectNameSDK =
    ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to base, "auth" to mapOf("active" to false), *kv)))

  private fun variable(value: Map<String, Any?>): Pair<String, Any?> =
    "server" to linkedMapOf<String, Any?>("variable" to value)

  @Test
  fun aMissingOrEmptyValueFailsConstruction() {
    for (given in listOf(linkedMapOf<String, Any?>(), linkedMapOf<String, Any?>("zzvar" to ""))) {
      try {
        build(variable(given))
        fail<Unit>("construction should fail without a value for zzvar: $given")
      } catch (e: SdkError) {
        assertEquals("server_var_required", e.code)
        assertTrue(e.message.contains("the server variable 'zzvar' is required"), e.message)
        assertTrue(e.message.contains(base), e.message)
        val passed = RunnerSupport.pathOf("server.variable").split(".")
          .foldRight("{ zzvar: '...' }") { key, inner -> "{ $key: $inner }" }
        assertTrue(e.message.contains("pass $passed in the SDK options"), e.message)
      }
    }
  }

  // The refusal quotes the base URL, which can carry a credential.
  @Test
  fun aCredentialInTheBaseIsCleanedFromTheRefusal() {
    val secret = "ZZSECRET9"
    try {
      build("base" to "https://zzuser:$secret@api.example.test/bot{zzvar}",
        "clean" to linkedMapOf<String, Any?>("values" to listOf(secret)))
      fail<Unit>("construction should fail without a value for zzvar")
    } catch (e: SdkError) {
      assertEquals("server_var_required", e.code)
      assertTrue(e.message.contains("the server variable 'zzvar' is required"), e.message)
      assertFalse(e.message.contains(secret), e.message)
    }
  }

  @Test
  fun aServerValueFillsTheBase() {
    val client = build(variable(linkedMapOf<String, Any?>("zzvar" to "T1")))
    assertEquals("https://api.example.test/botT1", RunnerSupport.atHome(client.optionsMap())["base"])
  }

  @Test
  fun testModeFillsTheBase() {
    val client = build("test" to linkedMapOf<String, Any?>("active" to true))
    assertEquals("https://api.example.test/bottest-zzvar", RunnerSupport.atHome(client.optionsMap())["base"])

    val mock = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(linkedMapOf<String, Any?>("base" to base)))
    assertEquals("https://api.example.test/bottest-zzvar", RunnerSupport.atHome(mock.optionsMap())["base"])
  }
}
