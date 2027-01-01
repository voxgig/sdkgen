package KOTLINPACKAGE.sdktest

// Drives the primary utility functions against the shared test.json spec
// (SDKREL/.sdk/test/test.json, section "primary") through the VENDORED omni
// runner (OmniResolver over test/vendor/omni). Mirrors
// tm/java/test/PrimaryUtilityTest.java and tm/go/test/primary_utility_test.go.
//
// Subjects receive omni's native argument list as plain values: a ctx entry
// arrives as args[0], a MAP - OmniResolver.omniCtx builds the typed Context
// a generated utility takes, and OmniResolver.omniSyncCtx writes the
// observable ctx state back for `match: {ctx: ...}` assertions.

import java.util.function.BiFunction

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.ParamDef
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.feature.BaseFeature
import KOTLINPACKAGE.sdktest.FeatureHarness.fhMap
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.defaultHttpFetch
import KOTLINPACKAGE.utility.resolveLocation

@Suppress("UNCHECKED_CAST")
class PrimaryUtilityTest {

  companion object {
    const val TEST_JSON_FILE = "SDKREL/.sdk/test/test.json"

    // PENDING sections are the ones deliberately left empty in the shared
    // corpus (.sdk/test/primary/<name>.aontu). Everything else MUST
    // contribute cases.
    val PENDING = setOf(
      "fetcher", "makeFetchDef", "makeResult",
      "featureAdd", "featureHook", "featureInit",
    )

    // One client + one corpus runner for the whole suite (the go shape).
    private var CLIENT: ProjectNameSDK? = null
    private var UTILITY: Utility? = null
    private var RUN: OmniResolver.Run? = null

    @Synchronized
    fun run(): OmniResolver.Run {
      var r = RUN
      if (null == r) {
        val client = ProjectNameSDK.testSDK()
        CLIENT = client
        UTILITY = client.getUtility()
        r = OmniResolver.makeRunner(TEST_JSON_FILE, client).runner("primary", null)
        assertNotNull(r.spec, "primary section not found in test.json")
        translatedCorpus(r.spec)
        RUN = r
      }
      return r
    }

    // What a case that gives no option expects: this SDK's own defaults, which
    // its project may set.
    private fun ownDefaults(out: Map<*, *>, spec: Any?): Map<String, Any?> = out.entries.associate { (key, value) ->
      val own = (spec as? Map<*, *>)?.get(key)
      key as String to if (value is Map<*, *>) ownDefaults(value, own) else own
    }

    // The options a case gives, by id or by an earlier path, where this SDK sets
    // them, with what makeOptions returns; an error naming an option by an
    // earlier name names it by today's.
    private fun translatedCorpus(spec: MutableMap<String, Any?>) {
      for ((name, section) in spec) {
        val sect = section as? MutableMap<String, Any?> ?: continue
        val setup = Helpers.toMapAny(sect["DEF"])?.get("setup") as? MutableMap<String, Any?>
        setup?.keys?.toList()?.forEach { key -> setup[key] = RunnerSupport.translated(Helpers.toMapAny(setup[key])) }
        for (group in sect.values) {
          val set = Helpers.toMapAny(group)?.get("set") as? List<*> ?: continue
          for (kase in set.filterIsInstance<MutableMap<String, Any?>>()) {
            for (keys in listOf(listOf("ctx"), listOf("in"), listOf("in", "config"))) {
              val holder = keys.fold(kase as Any?) { node, key -> (node as? Map<*, *>)?.get(key) }
                as? MutableMap<String, Any?>
              val options = holder?.get("options")
              if (options is Map<*, *>) holder["options"] = RunnerSupport.translated(options as Map<String, Any?>)
            }
            val match = kase["match"] as? MutableMap<String, Any?>
            val out = match?.get("out")
            if ("makeOptions" == name && out is Map<*, *>) {
              val expected = RunnerSupport.translated(out as Map<String, Any?>)
              val vin = Helpers.toMapAny(kase["in"])
              val given = listOf(vin?.get("options"), Helpers.toMapAny(vin?.get("config"))?.get("options"))
              match["out"] = if (given.any { it is Map<*, *> && it.isNotEmpty() }) expected
                else ownDefaults(expected, Schema.optspec)
            }
            val err = kase["err"]
            if (err is String) kase["err"] = RunnerSupport.renamedText(err)
          }
        }
      }
    }

    fun client(): ProjectNameSDK {
      run()
      return CLIENT!!
    }

    fun utility(): Utility {
      run()
      return UTILITY!!
    }

    @JvmStatic
    fun main(args: Array<String>) {
      print(getOnlyProbe())
    }

    fun getOnlyProbe(): String {
      val liveClient = ProjectNameSDK(RunnerSupport.atPath(fhMap("base", "http://127.0.0.1:9", "auth", mapOf("active" to false))))
      val liveUtility = liveClient.getUtility()
      val ctx = liveUtility.makeContext(
        fhMap("opname", "create", "client", liveClient, "utility", liveUtility), null)
      val url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01"
      val out = StringBuilder()
      for (method in listOf("POST", "GET")) {
        try {
          liveUtility.fetcher(ctx, url, fhMap("method", method, "headers", linkedMapOf<String, Any?>()))
          out.append("answered\n")
        } catch (e: SdkError) {
          out.append(e.code).append(' ').append(e.msg).append('\n')
        } catch (e: RuntimeException) {
          out.append("sent\n")
        }
      }
      return out.toString()
    }
  }

  // Run one corpus section, failing loudly when it would run ZERO cases.
  // A renamed section, a fixture that failed to compile, or an empty set
  // used to report PASS while running zero assertions - the whole point of
  // a shared oracle lost without a single red test. (The guard lives here
  // rather than in the runner, which is vendored verbatim; the shared
  // corpus is a v0 spec, and v0 tolerates an empty set.)
  private fun runsection(name: String, scheme: Any? = null, subject: OmniResolver.Subject) {
    val run = run()
    val section = Helpers.toMapAny(run.spec[name])
    assertNotNull(
      section,
      "test corpus section \"$name\" missing - check the name against .sdk/test/primary/",
    )
    val basic = Helpers.toMapAny(section!!["basic"])
    val set = basic?.get("set")
    if (set !is List<*>) {
      fail<Any>("test corpus section \"$name\" has no basic.set list - zero cases would run")
      return
    }
    if (set.isEmpty() && !PENDING.contains(name)) {
      fail<Any>(
        "test corpus section \"$name\" is EMPTY - zero cases would run; " +
          "add cases, or mark the fixture PENDING in .sdk/test/primary/",
      )
      return
    }
    if ("prepareAuth" == name) {
      val cred = AuthCredential.discover(scheme)
      assertNotNull(cred, "prepareAuth placed no credential in headers or query")
      run.runset(AuthCredential.retarget(basic, cred!!), subject)
      return
    }
    run.runset(basic, subject)
  }

  // Helper: create basic test context.
  private fun makeTestCtx(client: ProjectNameSDK, utility: Utility, overrides: MutableMap<String, Any?>?): Context {
    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["opname"] = "load"
    ctxmap["client"] = client
    ctxmap["utility"] = utility
    if (overrides != null) {
      ctxmap.putAll(overrides)
    }
    return utility.makeContext(ctxmap, client.getRootCtx())
  }

  // Helper: create full test context with point and match.
  private fun makeTestFullCtx(client: ProjectNameSDK, utility: Utility): Context {
    val ctx = makeTestCtx(client, utility, null)
    val params = mutableListOf<Any?>()
    params.add(fhMap("name", "id", "reqd", true))
    val paramNames = mutableListOf<Any?>()
    paramNames.add("id")
    val parts = mutableListOf<Any?>()
    parts.add("items")
    parts.add("{id}")
    ctx.point = fhMap(
      "parts", parts,
      "args", fhMap("params", params),
      "params", paramNames,
      "alias", linkedMapOf<String, Any?>(),
      "select", linkedMapOf<String, Any?>(),
      "active", true,
      "transform", linkedMapOf<String, Any?>(),
    )
    ctx.match = fhMap("id", "item01")
    ctx.reqmatch = fhMap("id", "item01")
    return ctx
  }

  @Test
  fun exists() {
    val utility = utility()

    assertNotNull(utility.clean, "clean")
    assertNotNull(utility.done, "done")
    assertNotNull(utility.makeError, "makeError")
    assertNotNull(utility.featureAdd, "featureAdd")
    assertNotNull(utility.featureHook, "featureHook")
    assertNotNull(utility.featureInit, "featureInit")
    assertNotNull(utility.fetcher, "fetcher")
    assertNotNull(utility.makeFetchDef, "makeFetchDef")
    assertNotNull(utility.makeContext, "makeContext")
    assertNotNull(utility.makeOptions, "makeOptions")
    assertNotNull(utility.makeRequest, "makeRequest")
    assertNotNull(utility.makeResponse, "makeResponse")
    assertNotNull(utility.makeResult, "makeResult")
    assertNotNull(utility.makePoint, "makePoint")
    assertNotNull(utility.makeSpec, "makeSpec")
    assertNotNull(utility.makeUrl, "makeUrl")
    assertNotNull(utility.param, "param")
    assertNotNull(utility.prepareAuth, "prepareAuth")
    assertNotNull(utility.prepareBody, "prepareBody")
    assertNotNull(utility.prepareHeaders, "prepareHeaders")
    assertNotNull(utility.prepareMethod, "prepareMethod")
    assertNotNull(utility.prepareParams, "prepareParams")
    assertNotNull(utility.preparePath, "preparePath")
    assertNotNull(utility.prepareQuery, "prepareQuery")
    assertNotNull(utility.resultBasic, "resultBasic")
    assertNotNull(utility.resultBody, "resultBody")
    assertNotNull(utility.resultHeaders, "resultHeaders")
    assertNotNull(utility.transformRequest, "transformRequest")
    assertNotNull(utility.transformResponse, "transformResponse")
  }

  @Test
  fun cleanBasic() {
    val client = client()
    val utility = utility()
    val ctx = makeTestCtx(client, utility, null)
    val cleaned = utility.clean(ctx, fhMap("key", "secret123", "name", "test"))
    assertNotNull(cleaned, "cleaned should not be null")
  }

  @Test
  fun cleanCorpus() {
    runsection("clean") { args ->
      if (2 != args.size) {
        throw RuntimeException("clean: expected 2 args, got ${args.size}")
      }
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      utility().clean(ctx, args[1])
    }
  }

  @Test
  fun doneBasic() {
    runsection("done") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      utility().done(ctx)
    }
  }

  @Test
  fun makeErrorBasic() {
    runsection("makeError") { args ->
      val ctxarg = if (args.isEmpty()) linkedMapOf<String, Any?>() else args[0]

      val ctx = OmniResolver.omniCtx(ctxarg, client(), utility())

      var err: RuntimeException? = null
      if (args.size > 1) {
        err = RunnerSupport.errFromMap(Helpers.toMapAny(args[1]))
      }

      utility().makeError(ctx, err)
    }
  }

  @Test
  fun makeErrorNoThrow() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.ctrl.throwing = false
    val resmap = linkedMapOf<String, Any?>()
    resmap["ok"] = false
    resmap["resdata"] = fhMap("id", "safe01")
    ctx.result = Result(resmap)

    val out = utility.makeError(ctx, ctx.makeError("test_code", "test message"))
    val outMap = Helpers.toMapAny(out)
    assertNotNull(outMap, "expected map result")
    assertEquals("safe01", outMap!!["id"])
  }

  @Test
  fun featureAddBasic() {
    val client = client()
    val utility = utility()
    val ctx = makeTestCtx(client, utility, null)
    val startLen = client.features.size

    utility.featureAdd(ctx, BaseFeature())

    assertEquals(startLen + 1, client.features.size)
  }

  class TestHookFeature : BaseFeature() {
    var hookFn: Runnable? = null

    fun testHook(ctx: Context) {
      hookFn?.run()
    }
  }

  @Test
  fun featureHookBasic() {
    val hookClient = ProjectNameSDK.testSDK()
    val hookUtility = hookClient.getUtility()
    val ctx = makeTestCtx(hookClient, hookUtility, null)

    val called = booleanArrayOf(false)
    val hookFeature = TestHookFeature()
    hookFeature.hookFn = Runnable { called[0] = true }
    hookClient.features = mutableListOf(hookFeature)

    hookUtility.featureHook(ctx, "TestHook")
    assertTrue(called[0], "expected TestHook to be called")
  }

  class TestInitFeature : BaseFeature() {
    var initFn: Runnable? = null

    override fun init(ctx: Context, options: MutableMap<String, Any?>) {
      initFn?.run()
    }
  }

  @Test
  fun featureInitBasic() {
    val initClient = ProjectNameSDK.testSDK()
    val initUtility = initClient.getUtility()
    val ctx = makeTestCtx(initClient, initUtility, null)
    // Options of its own, read as given: a context with no table.
    ctx.optable = null
    ctx.options = RunnerSupport.atPath(fhMap("feature", fhMap("initfeat", fhMap("active", true))))

    val initCalled = booleanArrayOf(false)
    val feature = TestInitFeature()
    feature.name = "initfeat"
    feature.active = true
    feature.initFn = Runnable { initCalled[0] = true }

    initUtility.featureInit(ctx, feature)
    assertTrue(initCalled[0], "expected init to be called")
  }

  @Test
  fun featureInitInactive() {
    val initClient = ProjectNameSDK.testSDK()
    val initUtility = initClient.getUtility()
    val ctx = makeTestCtx(initClient, initUtility, null)
    ctx.optable = null
    ctx.options = RunnerSupport.atPath(fhMap("feature", fhMap("nofeat", fhMap("active", false))))

    val initCalled = booleanArrayOf(false)
    val feature = TestInitFeature()
    feature.name = "nofeat"
    feature.active = false
    feature.initFn = Runnable { initCalled[0] = true }

    initUtility.featureInit(ctx, feature)
    assertFalse(initCalled[0], "expected init NOT to be called for inactive feature")
  }

  @Test
  fun fetcherLive() {
    val calls = mutableListOf<MutableMap<String, Any?>>()
    // Concrete base: a live construction must satisfy any server variables a
    // templated base URL declares; a literal base sidesteps the requirement.
    val liveClient = ProjectNameSDK(
      RunnerSupport.atPath(fhMap(
        "auth", mapOf("active" to false),
        "base", "http://localhost:8080",
        "system",
        fhMap(
          "fetch",
          BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>> { url, fetchdef ->
            calls.add(fhMap("url", url, "init", fetchdef))
            fhMap("status", 200, "statusText", "OK")
          },
        ),
      )),
    )
    val liveUtility = liveClient.getUtility()
    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["opname"] = "load"
    ctxmap["client"] = liveClient
    ctxmap["utility"] = liveUtility
    val ctx = liveUtility.makeContext(ctxmap, null)

    val fetchdef = fhMap("method", "GET", "headers", linkedMapOf<String, Any?>())
    liveUtility.fetcher(ctx, "http://example.com/test", fetchdef)
    assertEquals(1, calls.size, "expected 1 call")
    assertEquals("http://example.com/test", calls[0]["url"])
  }

  @Test
  fun fetcherBlockedTestMode() {
    // Create a live SDK then set mode to test (not using testSDK, which
    // installs the test feature).
    // Concrete base: a live construction must satisfy any server variables a
    // templated base URL declares; a literal base sidesteps the requirement.
    val blockedClient = ProjectNameSDK(
      RunnerSupport.atPath(fhMap(
        "auth", mapOf("active" to false),
        "base", "http://localhost:8080",
        "system",
        fhMap("fetch", BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>> { _, _ -> linkedMapOf() }),
      )),
    )
    blockedClient.mode = "test"

    val blockedUtility = blockedClient.getUtility()
    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["opname"] = "load"
    ctxmap["client"] = blockedClient
    ctxmap["utility"] = blockedUtility
    val ctx = blockedUtility.makeContext(ctxmap, null)

    val fetchdef = fhMap("method", "GET", "headers", linkedMapOf<String, Any?>())
    try {
      blockedUtility.fetcher(ctx, "http://example.com/test", fetchdef)
      throw AssertionError("expected error for test mode fetch")
    } catch (e: RuntimeException) {
      assertTrue(e.message.toString().contains("blocked"), "expected error containing 'blocked', got: ${e.message}")
    }
  }

  // A Django route answers its slashless form with a relative Location. The
  // transport follows each hop, and answers a "manual" fetch with the 3xx.
  @Test
  fun fetcherRedirect() {
    val seen = java.util.Collections.synchronizedList(mutableListOf<String>())
    val moved = mapOf("/redirect/r1" to (301 to "/redirect/r1/"), "/redirect/r1/" to (308 to "done"))
    val server = com.sun.net.httpserver.HttpServer.create(java.net.InetSocketAddress("127.0.0.1", 0), 0)
    server.createContext("/") { exchange ->
      val path = exchange.requestURI.rawPath
      seen.add(path)
      val hop = moved[path]
      val body = if (path == "/redirect/r1/done") "{\"id\":\"r1\"}".toByteArray() else ByteArray(0)
      if (hop != null) exchange.responseHeaders.set("Location", hop.second)
      exchange.responseHeaders.set("Content-Type", "application/json")
      exchange.sendResponseHeaders(hop?.first ?: if (body.isNotEmpty()) 200 else 404,
        if (body.isNotEmpty()) body.size.toLong() else -1L)
      exchange.responseBody.write(body)
      exchange.close()
    }
    server.start()
    val base = "http://127.0.0.1:" + server.address.port
    try {
      // A project may start cache for every client, which would answer the second.
      val liveClient = ProjectNameSDK(RunnerSupport.atPath(fhMap("base", base, "auth", mapOf("active" to false),
        "feature", mapOf("cache" to mapOf("active" to false)))))
      val liveUtility = liveClient.getUtility()
      val ctx = liveUtility.makeContext(
        fhMap("opname", "load", "client", liveClient, "utility", liveUtility), null)

      val res = liveUtility.fetcher(ctx, "$base/redirect/r1",
        fhMap("method", "GET", "headers", linkedMapOf<String, Any?>())) as Map<*, *>
      assertEquals(200, res["status"])
      assertEquals("{\"id\":\"r1\"}", res["body"])
      assertEquals(listOf("/redirect/r1", "/redirect/r1/", "/redirect/r1/done"), seen.toList())

      val manual = liveUtility.fetcher(ctx, "$base/redirect/r1",
        fhMap("method", "GET", "headers", linkedMapOf<String, Any?>(), "redirect", "manual")) as Map<*, *>
      assertEquals(301, manual["status"])
    } finally {
      server.stop(0)
    }
  }

  // A Location of a query alone keeps the path that answered.
  @Test
  fun fetcherRedirectToAQueryKeepsThePath() {
    val seen = java.util.Collections.synchronizedList(mutableListOf<String>())
    val server = com.sun.net.httpserver.HttpServer.create(java.net.InetSocketAddress("127.0.0.1", 0), 0)
    server.createContext("/") { exchange ->
      val query = exchange.requestURI.rawQuery
      seen.add(exchange.requestURI.rawPath + (if (query == null) "" else "?" + query))
      if (query == null) {
        exchange.responseHeaders.set("Location", "?step=2")
        exchange.sendResponseHeaders(302, -1L)
      } else {
        val body = "{\"id\":\"q1\"}".toByteArray()
        exchange.responseHeaders.set("Content-Type", "application/json")
        exchange.sendResponseHeaders(200, body.size.toLong())
        exchange.responseBody.write(body)
      }
      exchange.close()
    }
    server.start()
    val base = "http://127.0.0.1:" + server.address.port
    try {
      val liveClient = ProjectNameSDK(RunnerSupport.atPath(fhMap("base", base, "auth", mapOf("active" to false))))
      val liveUtility = liveClient.getUtility()
      val ctx = liveUtility.makeContext(
        fhMap("opname", "load", "client", liveClient, "utility", liveUtility), null)
      val res = liveUtility.fetcher(ctx, "$base/redirect/q1",
        fhMap("method", "GET", "headers", linkedMapOf<String, Any?>())) as Map<*, *>
      assertEquals(200, res["status"])
      assertEquals(listOf("/redirect/q1", "/redirect/q1?step=2"), seen.toList())
    } finally {
      server.stop(0)
    }
  }

  // What java.net.URI refuses goes out escaped where a browser sends it as it is.
  @Test
  fun aLocationIsReadAsABrowserReadsIt() {
    val from = java.net.URI.create("https://api.example.test/v1/assets/a1?x=1")
    val far = "https://files.example.test"
    for ((given, read) in listOf(
      "HTTPS://Files.Example.Test:443/a b/\u00e9\\take?by='\"\u00e9&sig=Ab%2Bc#f g" to
        "$far/a%20b/%C3%A9/take?by=%27%22%C3%A9&sig=Ab%2Bc#f%20g",
      far to "$far/", "$far?a=1" to "$far/?a=1", "$far:8443/x?" to "$far:8443/x?",
      "http://files.example.test:80/x" to "http://files.example.test/x",
      "http://files.example.test:443/x" to "http://files.example.test:443/x",
      " \u0001$far/a\nb\t/c \n" to "$far/ab/c",
      "$far/a//b/./c/../d/%2E%2e/e/." to "$far/a//b/e/",
      "$far/a|b[1]{2}^`?q={\"a\":[1|2]}^`\\" to
        "$far/a%7Cb%5B1%5D%7B2%7D%5E%60?q=%7B%22a%22:[1%7C2]%7D%5E%60%5C",
      "$far/100%?d=5%&e=%zz" to "$far/100%25?d=5%25&e=%25zz",
      "//files.example.test/x" to "$far/x", "\\\\files.example.test\\x" to "$far/x",
      "/files//1?sig=2" to "https://api.example.test/files//1?sig=2",
      "files//1" to "https://api.example.test/v1/assets/files//1",
      "../../../files/1" to "https://api.example.test/files/1",
      "?sig=2" to "https://api.example.test/v1/assets/a1?sig=2",
      "" to "https://api.example.test/v1/assets/a1?x=1", "mailto:a@b" to "mailto:a@b",
    )) {
      assertEquals(read, resolveLocation(from, given).toString())
    }
    for (none in listOf("https://", "https:/x", "https://h h/x", "https://h:99999/x")) {
      assertThrows(IllegalArgumentException::class.java, { resolveLocation(from, none) }, none)
    }
    assertThrows(IllegalArgumentException::class.java) { resolveLocation(null, "/x") }
  }

  // The API's origin, which redirects, and another origin, which records
  // what reaches it: another port on the same host is another origin.
  class RedirectOrigins : AutoCloseable {
    companion object {
      const val SECRET = "REDIRECT-SECRET-q7w3e9r1"
      val CREDENTIALS = listOf("authorization", "cookie", "x-api-key", "private-token", "x-acme-auth")
    }

    val arrived: MutableList<Map<String, Any?>> =
      java.util.Collections.synchronizedList(mutableListOf<Map<String, Any?>>())
    val api = listen("api")
    val other = listen("other")
    val apibase = "http://127.0.0.1:" + api.address.port
    val otherbase = "http://127.0.0.1:" + other.address.port

    private fun listen(where: String): com.sun.net.httpserver.HttpServer {
      val server = com.sun.net.httpserver.HttpServer.create(java.net.InetSocketAddress("127.0.0.1", 0), 0)
      server.createContext("/") { exchange ->
        val path = exchange.requestURI.rawPath
        val headers = linkedMapOf<String, Any?>()
        for ((name, vals) in exchange.requestHeaders) {
          headers[name.lowercase()] = vals.joinToString(", ")
        }
        val body = exchange.requestBody.readAllBytes().toString(Charsets.UTF_8)
        arrived.add(fhMap("where", where, "method", exchange.requestMethod, "path", path,
          "headers", headers, "body", body))
        val hop = when (path) {
          "/out" -> 302 to otherbase + "/landed"
          "/out307" -> 307 to otherbase + "/landed"
          "/in" -> 302 to "/landed"
          "/in307" -> 307 to "/landed"
          "/in303" -> 303 to "/landed"
          "/round" -> 302 to "/round"
          else -> null
        }
        val out = if (hop == null) "{\"id\":\"r1\"}".toByteArray() else ByteArray(0)
        if (hop != null) exchange.responseHeaders.set("Location", hop.second)
        exchange.responseHeaders.set("Content-Type", "application/json")
        exchange.sendResponseHeaders(hop?.first ?: 200, if (out.isNotEmpty()) out.size.toLong() else -1L)
        exchange.responseBody.write(out)
        exchange.close()
      }
      server.start()
      return server
    }

    // Sent by a live client that holds the secret as a caller's is registered:
    // as its credential, and as a value to clean where this SDK binds none.
    fun send(cleanactive: Boolean, method: String, path: String, body: String?): Map<*, *> {
      val opts = RunnerSupport.credential(SECRET, SECRET)
      opts.putAll(fhMap("base", apibase, "auth", mapOf("active" to false),
        "clean", fhMap("active", cleanactive, "values", listOf(SECRET))))
      val liveClient = ProjectNameSDK(RunnerSupport.atPath(opts))
      val liveUtility = liveClient.getUtility()
      val ctx = liveUtility.makeContext(fhMap("opname", "load"), liveClient.getRootCtx())
      val headers = fhMap(
        "authorization", "Bearer " + SECRET,
        "cookie", "sid=" + SECRET,
        "x-api-key", SECRET,
        "private-token", "pt-12345",
        // Not a sensitive name: a credential by the value it holds.
        "x-acme-auth", "v1 " + SECRET,
        "x-tenant", "acme")
      val fetchdef = fhMap("method", method, "headers", headers)
      if (body != null) {
        headers["content-type"] = "audio/wav"
        fetchdef["body"] = body
      }
      arrived.clear()
      return liveUtility.fetcher(ctx, apibase + path, fetchdef) as Map<*, *>
    }

    fun seen(): List<String> = arrived.toList().map {
      "" + it["where"] + " " + it["method"] + " " + it["path"] +
        (if ("" == it["body"]) "" else " " + it["body"])
    }

    // The names of the given headers the nth request carried.
    fun carried(nth: Int, names: List<String>): List<String> {
      val headers = arrived[nth]["headers"] as Map<*, *>
      return names.filter { headers[it] != null }
    }

    override fun close() {
      api.stop(0)
      other.stop(0)
    }
  }

  @Test
  fun fetcherRedirectToAnotherOriginCarriesNoCredential() {
    for (cleanactive in listOf(true, false)) {
      RedirectOrigins().use { origins ->
        val res = origins.send(cleanactive, "GET", "/out", null)
        assertEquals(200, res["status"])
        assertEquals(listOf("api GET /out", "other GET /landed"), origins.seen())
        assertEquals(RedirectOrigins.CREDENTIALS, origins.carried(0, RedirectOrigins.CREDENTIALS),
          "the API itself was not sent every credential")
        assertEquals(listOf<String>(), origins.carried(1, RedirectOrigins.CREDENTIALS),
          "another origin was sent a credential, clean.active " + cleanactive)
        assertEquals(listOf("x-tenant"), origins.carried(1, listOf("x-tenant")))
        assertFalse(origins.arrived[1]["headers"].toString().contains(RedirectOrigins.SECRET),
          "another origin was sent the secret")
      }
    }
  }

  @Test
  fun fetcherRedirectOnTheSameOriginKeepsEveryHeader() {
    RedirectOrigins().use { origins ->
      val res = origins.send(true, "GET", "/in", null)
      assertEquals(200, res["status"])
      assertEquals(listOf("api GET /in", "api GET /landed"), origins.seen())
      val all = RedirectOrigins.CREDENTIALS + "x-tenant"
      assertEquals(all, origins.carried(1, all), "the same origin lost a header")
    }
  }

  @Test
  fun fetcherRedirectNeverSendsABodyToAnotherOrigin() {
    RedirectOrigins().use { origins ->
      val res = origins.send(true, "PUT", "/out307", "BODY-" + RedirectOrigins.SECRET)
      assertEquals(307, res["status"])
      assertEquals(listOf("api PUT /out307 BODY-" + RedirectOrigins.SECRET), origins.seen())
    }
  }

  @Test
  fun fetcherRedirectRewritesTheMethodByStatus() {
    RedirectOrigins().use { origins ->
      for (path in listOf("/in307", "/in")) {
        val kept = origins.send(true, "PUT", path, "BODY-1")
        assertEquals(200, kept["status"])
        assertEquals(listOf("api PUT $path BODY-1", "api PUT /landed BODY-1"), origins.seen())
        assertEquals(listOf("content-type"), origins.carried(1, listOf("content-type")))
      }

      for ((method, path) in listOf("PUT" to "/in303", "POST" to "/in")) {
        val res = origins.send(true, method, path, "{\"a\":1}")
        assertEquals(200, res["status"])
        assertEquals(listOf("api $method $path {\"a\":1}", "api GET /landed"), origins.seen())
        assertEquals(listOf("x-api-key"), origins.carried(1, listOf("content-type", "x-api-key")))
      }

      origins.send(true, "HEAD", "/in303", null)
      assertEquals(listOf("api HEAD /in303", "api GET /landed"), origins.seen())
    }
  }

  @Test
  fun fetcherRedirectStopsAtTheHopLimit() {
    RedirectOrigins().use { origins ->
      val round = origins.send(true, "GET", "/round", null)
      assertEquals(302, round["status"])
      assertEquals(6, origins.arrived.size, "the first request, then each hop the limit allows")
    }
  }

  // The entry the secrets exchange calls has no context to ask.
  @Test
  fun fetcherRedirectWithoutAContextFollowsTheSameRules() {
    RedirectOrigins().use { origins ->
      fun post(path: String): Map<String, Any?> {
        origins.arrived.clear()
        return defaultHttpFetch(origins.apibase + path, fhMap(
          "method", "POST", "body", "{\"refresh\":\"r1\"}",
          "headers", fhMap("content-type", "application/json", "x-api-key", "k1", "x-tenant", "acme")))
      }

      assertEquals(307, post("/out307")["status"])
      assertEquals(listOf("api POST /out307 {\"refresh\":\"r1\"}"), origins.seen())

      assertEquals(200, post("/out")["status"])
      assertEquals(listOf("api POST /out {\"refresh\":\"r1\"}", "other GET /landed"), origins.seen())
      assertEquals(listOf("x-tenant"), origins.carried(1, listOf("x-api-key", "content-type", "x-tenant")))
    }
  }

  // Nothing listens on port 9: a request the guard let through fails there.
  // A JVM cannot set its own environment, so the probe runs in a child JVM.
  // It gets this JVM's heap ceiling, which a larger test heap raises.
  @Test
  fun fetcherGetOnlyGuard() {
    val out = if ("TRUE" == System.getenv("VOXGIG_GETONLY_GUARD")) {
      getOnlyProbe()
    } else {
      val pb = ProcessBuilder(
        ProcessHandle.current().info().command().orElse("java"),
        "-Xmx${Runtime.getRuntime().maxMemory() / 1048576}m", "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1",
        "-cp", System.getProperty("java.class.path"), PrimaryUtilityTest::class.java.name,
      )
      pb.environment()["VOXGIG_GETONLY_GUARD"] = "TRUE"
      pb.redirectError(ProcessBuilder.Redirect.INHERIT)
      val proc = pb.start()
      val text = proc.inputStream.readAllBytes().toString(Charsets.UTF_8)
      assertEquals(0, proc.waitFor(), text)
      text
    }
    assertTrue(out.startsWith("fetch_getonly_block [GET-ONLY GUARD] blocked POST /planet/p1\n"), out)
    assertTrue(out.trim().endsWith("\nsent"), out)
    assertFalse(out.contains("GUARDKEY01"), out)
  }

  @Test
  fun makeContextBasic() {
    runsection("makeContext") { args ->
      val inm = Helpers.toMapAny(args.getOrNull(0))
      if (inm != null) {
        val ctx = utility().makeContext(inm, null)
        val out = linkedMapOf<String, Any?>()
        out["id"] = ctx.id
        out["op"] = fhMap("name", ctx.op.name, "input", ctx.op.input)
        out
      } else {
        null
      }
    }
  }

  @Test
  fun makeFetchDefBasic() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(
      fhMap(
        "base", "http://localhost:8080",
        "prefix", "/api",
        "path", "items/{id}",
        "suffix", "",
        "params", fhMap("id", "item01"),
        "query", linkedMapOf<String, Any?>(),
        "headers", fhMap("content-type", "application/json"),
        "method", "GET",
        "step", "start",
      ),
    )
    ctx.result = Result(linkedMapOf())

    val fetchdef = utility.makeFetchDef(ctx)
    assertEquals("GET", fetchdef["method"])
    val url = if (fetchdef["url"] is String) fetchdef["url"] as String else ""
    assertTrue(url.contains("/api/items/item01"), "expected url to contain /api/items/item01, got $url")
    assertEquals("application/json", (fetchdef["headers"] as MutableMap<String, Any?>)["content-type"])
    assertNull(fetchdef["body"], "expected null body")
  }

  @Test
  fun makeFetchDefWithBody() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(
      fhMap(
        "base", "http://localhost:8080",
        "prefix", "",
        "path", "items",
        "suffix", "",
        "params", linkedMapOf<String, Any?>(),
        "query", linkedMapOf<String, Any?>(),
        "headers", linkedMapOf<String, Any?>(),
        "method", "POST",
        "step", "start",
        "body", fhMap("name", "test"),
      ),
    )
    ctx.result = Result(linkedMapOf())

    val fetchdef = utility.makeFetchDef(ctx)
    assertEquals("POST", fetchdef["method"])
    assertTrue(fetchdef["body"] is String, "expected body string, got ${fetchdef["body"]}")
    assertTrue((fetchdef["body"] as String).contains("\"name\""), "expected body to contain name")
  }

  @Test
  fun makeFetchDefCompactBody() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(
      fhMap(
        "base", "http://localhost:8080", "prefix", "", "path", "items", "suffix", "",
        "params", linkedMapOf<String, Any?>(), "query", linkedMapOf<String, Any?>(),
        "headers", linkedMapOf<String, Any?>(), "method", "POST", "step", "start",
        "body", fhMap("thing", fhMap("items", listOf(1, true, fhMap("box", "a  b")))),
      ),
    )
    ctx.result = Result(linkedMapOf())

    val fetchdef = utility.makeFetchDef(ctx)
    assertEquals("{\"thing\":{\"items\":[1,true,{\"box\":\"a  b\"}]}}", fetchdef["body"])

    // A string or bytes on a point that declares no JSON body go as given.
    for (given in listOf<Any>("{\n  \"box\": 1\n}", "{\n  }".toByteArray())) {
      ctx.spec!!.body = given
      assertTrue(given === utility.makeFetchDef(ctx)["body"], "expected the body as given")
    }
  }

  @Test
  fun makeFetchDefNumberDigits() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(
      fhMap(
        "base", "http://localhost:8080", "prefix", "", "path", "items", "suffix", "",
        "params", linkedMapOf<String, Any?>(), "query", linkedMapOf<String, Any?>(),
        "headers", linkedMapOf<String, Any?>(), "method", "POST", "step", "start",
        "body", fhMap("n", listOf(1234567.89, 0.1234567890123456, 9007199254740993L)),
      ),
    )
    ctx.result = Result(linkedMapOf())

    val fetchdef = utility.makeFetchDef(ctx)
    assertEquals("{\"n\":[1234567.89,0.1234567890123456,9007199254740993]}", fetchdef["body"])
  }

  @Test
  fun makeOptionsBasic() {
    runsection("makeOptions") { args ->
      val inm = Helpers.toMapAny(args.getOrNull(0))
      val ctxmap = linkedMapOf<String, Any?>()
      if (inm != null) {
        // Test mode, so a case may leave out an option this SDK requires.
        val options = LinkedHashMap(Helpers.toMapAny(inm["options"]) ?: mapOf<String, Any?>())
        RunnerSupport.place(options, RunnerSupport.pathOf("test.active"), true)
        ctxmap["options"] = options
        ctxmap["config"] = inm["config"]
      }
      val ctx = utility().makeContext(ctxmap, null)
      ctx.client = client()
      ctx.utility = utility()
      utility().makeOptions(ctx)
    }
  }

  @Test
  fun makeRequestBasic() {
    runsection("makeRequest") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      ctx.options = client().options()

      utility().makeRequest(ctx)

      // Expose response/result existence for the match assertions.
      OmniResolver.omniSyncCtx(args[0], ctx)

      null
    }
  }

  @Test
  fun makeResponseBasic() {
    runsection("makeResponse") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())

      utility().makeResponse(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)

      null
    }
  }

  @Test
  fun makeResultBasic() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(
      fhMap(
        "base", "http://localhost:8080",
        "prefix", "/api",
        "path", "items/{id}",
        "suffix", "",
        "params", fhMap("id", "item01"),
        "query", linkedMapOf<String, Any?>(),
        "headers", linkedMapOf<String, Any?>(),
        "method", "GET",
        "step", "start",
      ),
    )
    ctx.result = Result(
      fhMap(
        "ok", true,
        "status", 200,
        "statusText", "OK",
        "headers", linkedMapOf<String, Any?>(),
        "resdata", fhMap("id", "item01", "name", "Test"),
      ),
    )

    val result = utility.makeResult(ctx)
    assertEquals(200, result.status)
  }

  @Test
  fun makeResultNoSpec() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.spec = null
    ctx.result = Result(fhMap("ok", true, "status", 200, "statusText", "OK", "headers", linkedMapOf<String, Any?>()))

    try {
      utility.makeResult(ctx)
      throw AssertionError("expected error for null spec")
    } catch (e: RuntimeException) {
      // expected
    }
  }

  @Test
  fun makeResultNoResult() {
    val client = client()
    val utility = utility()
    val ctx = makeTestFullCtx(client, utility)
    ctx.spec = Spec(fhMap("step", "start"))
    ctx.result = null

    try {
      utility.makeResult(ctx)
      throw AssertionError("expected error for null result")
    } catch (e: RuntimeException) {
      // expected
    }
  }

  @Test
  fun makeSpecBasic() {
    val setupOpts = RunnerSupport.getSpec(run().spec, "makeSpec", "DEF", "setup", "a")
    val specClient = ProjectNameSDK.testSDK(null, setupOpts?.let { RunnerSupport.atPath(it) })
    val specUtility = specClient.getUtility()

    runsection("makeSpec") { args ->
      val ctx = OmniResolver.omniCtx(args[0], specClient, specUtility)
      ctx.options = specClient.options()

      specUtility.makeSpec(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)

      null
    }
  }

  // A minimal Entity: Context resolves the op through the Entity interface,
  // and a literal {name: ...} map from the fixture is not one - entname
  // would be "" and every lookup would miss, reporting point_no_points for
  // all seven cases. TS reads the same field with getprop and accepts the
  // plain map. (The java peer is PlEntity; the go peer is plEntity.)
  private class PuEntity(override val name: String, private val held: Any? = null) : Entity {
    override fun make(): Entity = PuEntity(name)

    override fun data(vararg args: Any?): Any? = null

    override fun match(vararg args: Any?): Any? = null

    override fun heldData(): Any? = held
  }

  // Corpus-driven, like go/java: TS returns the error AS the value; kotlin
  // throws SdkError. The corpus says `match: out: code` for both, so the
  // error is normalised to a map carrying its code here rather than forking
  // the fixture per language.
  @Test
  fun makePointBasic() {
    runsection("makePoint") { args ->
      var ctxmap = Helpers.toMapAny(args.getOrNull(0))
      if (ctxmap == null) {
        ctxmap = linkedMapOf()
      }

      val em = Helpers.toMapAny(ctxmap["entity"])
      if (em != null) {
        val name = if (em["name"] is String) em["name"] as String else ""
        val swapped = LinkedHashMap<String, Any?>(ctxmap)
        swapped["entity"] = PuEntity(name)
        ctxmap = swapped
      }

      val ctx = OmniResolver.omniCtx(ctxmap, client(), utility())
      ctx.options = ctx.options?.let { RunnerSupport.atPath(it) }
      try {
        utility().makePoint(ctx)
      } catch (e: SdkError) {
        fhMap("code", e.code)
      }
    }
  }

  @Test
  fun makeUrlBasic() {
    runsection("makeUrl") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      if (ctx.result == null) {
        ctx.result = Result(linkedMapOf())
      }
      utility().makeUrl(ctx)
    }
  }

  @Test
  fun operatorBasic() {
    runsection("operator") { args ->
      val inm = Helpers.toMapAny(args.getOrNull(0))
      val op = Operation(inm ?: linkedMapOf())
      fhMap("entity", op.entity, "name", op.name, "input", op.input, "points", op.points)
    }
  }

  @Test
  fun paramBasic() {
    runsection("param") { args ->
      if (args.size < 2) {
        return@runsection null
      }

      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      // The corpus names the parameter; param takes its record.
      val paramdef = (args[1] as? String)?.let { ParamDef(it) } ?: ParamDef.of(args[1]) ?: ParamDef(null)

      val result = utility().param(ctx, paramdef)

      // The spec alias mutation is what the match assertion reads.
      OmniResolver.omniSyncCtx(args[0], ctx)

      result
    }
  }

  // Read from the config, never from a probe: a probe that finds no
  // credential is the regression this section exists to catch.
  @Test
  fun prepareAuthBasic() {
    Assumptions.assumeTrue(
      RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig()["options"]) ?: linkedMapOf())
        .containsKey("auth"),
      "this SDK's config declares no auth, so it places no credential",
    )

    // The case sends its key as given: a scheme that encodes or signs it cannot.
    val setup = RunnerSupport.getSpec(run().spec, "prepareAuth", "DEF", "setup", "a")
    val setupOpts = RunnerSupport.keyed(setup, RunnerSupport.RAW)
    Assumptions.assumeTrue(null != setupOpts,
      if (null == RunnerSupport.keyed(setup)) RunnerSupport.UNKEYED else RunnerSupport.UNRAW)
    val authClient = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(setupOpts!!))
    val authUtility = authClient.getUtility()

    // The probe asks prepareAuth under the scheme this client chose.
    val scheme = Option.walk(authClient.options(), RunnerSupport.pathOf("auth.scheme"))
    runsection("prepareAuth", scheme) { args ->
      val ctx = OmniResolver.omniCtx(args[0], authClient, authUtility)
      // The client's own option table, scheme and all.
      ctx.optable = authClient.getRootCtx().optable

      authUtility.prepareAuth(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)

      null
    }
  }

  @Test
  fun prepareBodyBasic() {
    runsection("prepareBody") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      utility().prepareBody(ctx)
    }
  }

  @Test
  fun prepareHeadersBasic() {
    runsection("prepareHeaders") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      utility().prepareHeaders(ctx)
    }
  }

  @Test
  fun prepareMethodBasic() {
    runsection("prepareMethod") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      // An op the API does not define resolves NO method; ts answers
      // undefined there and kotlin answers null - both are "no value" to
      // the corpus.
      val method = utility().prepareMethod(ctx)
      if (method.isNullOrEmpty()) null else method
    }
  }

  @Test
  fun prepareParamsBasic() {
    runsection("prepareParams") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      utility().prepareParams(ctx)
    }
  }

  // Was two hand-written cases that had drifted out of the shared corpus
  // (the preparePath fixture shipped as an empty `set: []`). Now driven by
  // the corpus like every other section, so all ports assert the same
  // separator/blank-segment behaviour.
  @Test
  fun preparePathBasic() {
    runsection("preparePath") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      utility().preparePath(ctx)
    }
  }

  @Test
  fun prepareQueryBasic() {
    runsection("prepareQuery") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      utility().prepareQuery(ctx)
    }
  }

  @Test
  fun resultBasicBasic() {
    runsection("resultBasic") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())

      val result = utility().resultBasic(ctx)

      val out = fhMap("status", result.status, "statusText", result.statusText)
      if (result.err != null) {
        out["err"] = fhMap("message", result.err!!.message)
      }

      out
    }
  }

  @Test
  fun resultBodyBasic() {
    runsection("resultBody") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())

      utility().resultBody(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)

      null
    }
  }

  // A codec section a project's corpus has not pulled yet is skipped, as is one
  // for a codec this SDK was generated without: its model has no such point.
  private fun runcodec(name: String, kind: String, codec: String?, subject: OmniResolver.Subject) {
    val run = run()
    val section = Helpers.toMapAny(Helpers.toMapAny(run.spec[name])?.get(kind))
    Assumptions.assumeTrue(section != null,
      "this project's test.json has no $name.$kind section")
    Assumptions.assumeTrue(codec == null || utility().codec[codec] != null,
      "this SDK was generated without a $codec codec")
    val set = section!!["set"]
    assertTrue(set is List<*> && set.isNotEmpty(), "test corpus section '$name.$kind' is EMPTY")
    run.runset(section, subject)
  }

  // `source$` is a source built by binary.bytes, `bytes$` bytes; both latin1.
  private fun sourced(v: Any?): Any? {
    if (v is List<*>) return v.mapTo(mutableListOf()) { sourced(it) }
    if (v !is Map<*, *>) return v
    val source = v["source\$"]
    if (source is String) {
      return client().binary.bytes(source.toByteArray(Charsets.ISO_8859_1),
        v["name"] as? String, v["type"] as? String)
    }
    val bytes = v["bytes\$"]
    if (bytes is String) return bytes.toByteArray(Charsets.ISO_8859_1)
    return v.entries.associateTo(linkedMapOf<String, Any?>()) { it.key.toString() to sourced(it.value) }
  }

  private fun latin1(body: Any?): Any? =
    if (body is ByteArray) String(body, Charsets.ISO_8859_1) else body

  @Test
  fun bodyForm() = runbody("form", "form")

  @Test
  fun bodyMultipart() = runbody("multipart", "multipart")

  @Test
  fun bodyRaw() = runbody("raw", null)

  private fun runbody(kind: String, codec: String?) {
    val boundary = utility().multipartBoundary
    utility().multipartBoundary = { _ -> "BOUNDARY" }
    try {
      runcodec("prepareBody", kind, codec) { args ->
        val ctx = OmniResolver.omniCtx(args[0], client(), utility())
        ctx.reqdata = Helpers.toMapAny(sourced(ctx.reqdata)) ?: linkedMapOf()
        ctx.reqmatch = Helpers.toMapAny(sourced(ctx.reqmatch)) ?: linkedMapOf()
        ctx.spec = Spec()
        val body = latin1(utility().prepareBody(ctx))
        val type = ctx.spec!!.headers["content-type"]
        if (null == type) fhMap("body", body) else fhMap("type", type, "body", body)
      }
    } finally {
      utility().multipartBoundary = boundary
    }
  }

  @Test
  fun resbodyRaw() {
    runcodec("resultBody", "raw", "raw") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      ctx.options = ctx.options?.let { RunnerSupport.atPath(it) }
      ctx.response!!.body = sourced(ctx.response!!.body)
      utility().resultBody(ctx)
      val transfer = ctx.ctrl.transfer
      if (transfer?.get("bytes") != null) transfer["bytes"] = latin1(transfer["bytes"])
      OmniResolver.omniSyncCtx(args[0], ctx)
      null
    }
  }

  @Test
  fun fetchdefEncoded() {
    runcodec("makeFetchDef", "encoded", null) { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())
      ctx.spec!!.body = sourced(ctx.spec!!.body)
      val own = utility().copy()
      own.makeUrl = { c -> c.spec!!.url }
      ctx.utility = own
      val fetchdef = LinkedHashMap(own.makeFetchDef(ctx))
      fetchdef["body"] = latin1(fetchdef["body"])
      fetchdef
    }
  }

  // `spec$` is the context's own spec, read from the same map the context was built from.
  @Test
  fun cleanBinary() {
    runcodec("clean", "binary", null) { args ->
      val cmap = Helpers.toMapAny(sourced(args[0]))
      val ctx = OmniResolver.omniCtx(cmap, client(), utility())
      utility().clean(ctx, if ("spec\$" == args[1]) cmap!!["spec"] else sourced(args[1]))
    }
  }

  // The clean settings a case is written for, whatever this project sets.
  private val cleaning = mapOf<String, Any?>(
    "active" to true,
    "hint" to 0,
    "keys" to listOf("key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie",
      "credential", "signature"),
    "mask" to "[redacted]",
    "min" to 4,
  )

  // A call that holds what a case says it does: its client's clean settings,
  // the places of its entity's links, the entity's data, and the answer.
  private fun holding(held: Map<String, Any?>): Context {
    val clean = cleaning + (Helpers.toMapAny(held["clean"]) ?: mapOf())
    val ctxmap = LinkedHashMap(held)
    ctxmap["cleancfg"] = ProjectNameSDK.testSDK(null,
      RunnerSupport.translated(mapOf("clean" to clean))).getRootCtx().cleancfg
    ctxmap["config"] = fhMap("entity", fhMap("file", fhMap("links", held["links"])))
    ctxmap["entity"] = PuEntity("file", held["data"])
    return OmniResolver.omniCtx(ctxmap, client(), utility())
  }

  private fun runclean(kind: String) {
    runcodec("clean", kind, null) { args ->
      val held = Helpers.toMapAny(args[0])!!
      utility().clean(holding(held), held["value"])
    }
  }

  @Test
  fun cleanText() = runclean("text")

  @Test
  fun cleanLink() = runclean("link")

  @Test
  fun resultHeadersBasic() {
    runsection("resultHeaders") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())

      utility().resultHeaders(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)

      null
    }
  }

  @Test
  fun transformRequestBasic() {
    runsection("transformRequest") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())

      val result = utility().transformRequest(ctx)

      // The step advance is what the match assertion reads.
      OmniResolver.omniSyncCtx(args[0], ctx)

      result
    }
  }

  @Test
  fun transformResponseBasic() {
    runsection("transformResponse") { args ->
      val ctx = OmniResolver.omniCtx(args[0], client(), utility())

      val result = utility().transformResponse(ctx)

      OmniResolver.omniSyncCtx(args[0], ctx)

      result
    }
  }
}
