package KOTLINPACKAGE.sdktest

// Direct unit tests for the operation-pipeline utilities. These drive the
// error and edge branches (missing spec/response/result, 4xx handling,
// transport failures, feature add semantics, auth placement).

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.UncheckedIOException
import java.lang.management.ManagementFactory
import java.lang.reflect.Modifier
import java.math.BigDecimal
import java.math.BigInteger
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.http.HttpHeaders
import java.net.http.HttpRequest
import java.nio.ByteBuffer
import java.nio.file.Path
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.Year
import java.time.ZoneId
import java.util.Base64
import java.util.Date
import java.util.Optional
import java.util.OptionalInt
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.LockSupport
import java.util.function.BiFunction
import java.util.function.IntConsumer
import java.util.function.Supplier
import java.util.zip.DeflaterOutputStream
import java.util.zip.GZIPOutputStream
import kotlin.concurrent.thread
import kotlin.time.Duration.Companion.seconds

import com.sun.net.httpserver.HttpHandler
import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Entity
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.Response
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.feature.BaseFeature
import KOTLINPACKAGE.utility.Json
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.Sources
import KOTLINPACKAGE.utility.plain
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.sdktest.FeatureHarness.FhLetGo
import KOTLINPACKAGE.sdktest.FeatureHarness.fhErrCode
import KOTLINPACKAGE.sdktest.FeatureHarness.fhHasFeature
import KOTLINPACKAGE.sdktest.FeatureHarness.fhHeld
import KOTLINPACKAGE.sdktest.FeatureHarness.fhMap
import KOTLINPACKAGE.sdktest.FeatureHarness.fhResponse

@Suppress("UNCHECKED_CAST")
class PipelineTest {

  private fun plClient(sdkopts: MutableMap<String, Any?>?): ProjectNameSDK {
    return ProjectNameSDK.testSDK(null, sdkopts?.let { RunnerSupport.atPath(it) })
  }

  internal fun plCtx(client: ProjectNameSDK, utility: Utility, ctrl: MutableMap<String, Any?>?): Context {
    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["opname"] = "load"
    ctxmap["client"] = client
    ctxmap["utility"] = utility
    if (ctrl != null) {
      ctxmap["ctrl"] = ctrl
    }
    return utility.makeContext(ctxmap, client.getRootCtx())
  }

  // --- feature order ------------------------------------------------------

  // The options makeOptions resolves, and the context whose table holds the
  // order it derives.
  private data class Resolved(val opts: MutableMap<String, Any?>, val ctx: Context)

  // resolveOpts runs makeOptions over an options.feature value (map or list).
  // The config declares each feature named here, and the server the options
  // name: makeOptions refuses any other.
  private fun resolveOpts(feature: Any?): Resolved {
    val client = plClient(null)
    val utility = client.getUtility()
    val options = RunnerSupport.atPath(linkedMapOf("feature" to feature))
    val server = linkedMapOf<String, Any?>(
      "name" to Option.walk(options, RunnerSupport.pathOf("server.name")),
      "url" to "https://order.example.test",
    )
    val generated = linkedMapOf<String, Any?>()
    for (name in listOf("cache", "metrics", "retry", "test")) generated[name] = linkedMapOf<String, Any?>()
    val cfg = linkedMapOf<String, Any?>("options" to linkedMapOf<String, Any?>(),
      "servers" to listOf(server), "feature" to generated)
    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["client"] = client
    ctxmap["utility"] = utility
    ctxmap["options"] = options
    ctxmap["config"] = cfg
    val ctx = utility.makeContext(ctxmap, client.getRootCtx())
    return Resolved(utility.makeOptions(ctx), ctx)
  }

  // Of the active ones, as the constructor reads it: an option filled in names
  // its feature too.
  private fun featureOrder(resolved: Resolved): String {
    val raw = Option.option(resolved.ctx, Option.DERIVED.featureorder)
    val names = mutableListOf<String>()
    if (raw is List<*>) {
      for (o in raw) {
        val name = o as? String ?: ""
        if (true == Option.featureOption(resolved.ctx, name, "active")) names.add(name)
      }
    }
    return names.joinToString(",")
  }

  @Test
  fun featureOrderMapIsTestFirst() {
    val feature = linkedMapOf<String, Any?>(
      "metrics" to linkedMapOf<String, Any?>("active" to true),
      "test" to linkedMapOf<String, Any?>("active" to true),
    )
    assertEquals("test,metrics", featureOrder(resolveOpts(feature)))
  }

  @Test
  fun featureOrderArrayPreservesExplicitOrder() {
    val feature = mutableListOf<Any?>(
      linkedMapOf<String, Any?>("name" to "metrics", "active" to true),
      linkedMapOf<String, Any?>("name" to "test", "active" to true),
    )
    val o = resolveOpts(feature)
    assertEquals("metrics,test", featureOrder(o))
    // The list is normalized to a map for merge/init; opts are preserved.
    assertEquals(true, Struct.getpath(RunnerSupport.atHome(o.opts), listOf("feature", "metrics", "active")))
    assertEquals(true, Struct.getpath(RunnerSupport.atHome(o.opts), listOf("feature", "test", "active")))
  }

  @Test
  fun featureOrderMapNoTestIsSorted() {
    val feature = linkedMapOf<String, Any?>(
      "retry" to linkedMapOf<String, Any?>("active" to true),
      "cache" to linkedMapOf<String, Any?>("active" to true),
    )
    assertEquals("cache,retry", featureOrder(resolveOpts(feature)))
  }

  // plEntity is a minimal fake entity for the list-wrap test.
  private class PlEntity(override val name: String, val made: MutableList<Any?>) : Entity {
    override fun make(): Entity = PlEntity(name, made)

    override fun data(vararg args: Any?): Any? {
      if (args.isNotEmpty() && args[0] != null) {
        made.add(args[0])
      }
      return made.lastOrNull()
    }

    override fun match(vararg args: Any?): Any? = null
  }

  private fun errCodeOf(r: () -> Unit): String? {
    return try {
      r()
      null
    } catch (e: SdkError) {
      e.code
    }
  }

  private fun stepSpecMap(): MutableMap<String, Any?> {
    val m = linkedMapOf<String, Any?>()
    m["step"] = "s"
    return m
  }

  // --- makeResponse ---------------------------------------------------------

  @Test
  fun makeResponse_guardsMissingSpecResponseResult() {
    val client = plClient(null)
    val utility = client.getUtility()

    var ctx = plCtx(client, utility, null)
    ctx.spec = null
    ctx.response = Response(linkedMapOf())
    ctx.result = Result(linkedMapOf())
    val c1 = ctx
    assertEquals("response_no_spec", errCodeOf { utility.makeResponse(c1) })

    ctx = plCtx(client, utility, null)
    ctx.spec = Spec(stepSpecMap())
    ctx.response = null
    ctx.result = Result(linkedMapOf())
    val c2 = ctx
    assertEquals("response_no_response", errCodeOf { utility.makeResponse(c2) })

    ctx = plCtx(client, utility, null)
    ctx.spec = Spec(stepSpecMap())
    ctx.response = Response(linkedMapOf())
    ctx.result = null
    val c3 = ctx
    assertEquals("response_no_result", errCodeOf { utility.makeResponse(c3) })
  }

  @Test
  fun makeResponse_4xxSetsResultErrAndCopiesHeaders() {
    val client = plClient(null)
    val utility = client.getUtility()

    val ctx = plCtx(client, utility, null)
    ctx.spec = Spec(stepSpecMap())
    ctx.response = Response(fhResponse(404, null, fhMap("x-a", "1")))
    ctx.result = Result(linkedMapOf())
    utility.makeResponse(ctx)
    assertNotNull(ctx.result!!.err, "expected result.err set on 4xx")
    assertEquals(404, ctx.result!!.status)
    assertEquals("1", ctx.result!!.headers["x-a"])
  }

  @Test
  fun makeResponse_2xxParsesBodyAndMarksOk() {
    val client = plClient(null)
    val utility = client.getUtility()

    val ctx = plCtx(client, utility, null)
    ctx.spec = Spec(stepSpecMap())
    ctx.response = Response(fhResponse(200, fhMap("v", 1), null))
    ctx.result = Result(linkedMapOf())
    utility.makeResponse(ctx)
    assertTrue(ctx.result!!.ok, "expected ok result")
    val body = ctx.result!!.body as MutableMap<String, Any?>
    assertNotNull(body, "expected parsed body")
    assertEquals(1, body["v"])
  }

  // A failed call's answer that offers no json(): no step reads its body.
  @Test
  fun makeResponse_anUnreadAnswerToAFailedCallIsLetGoOnce() {
    val shapes = linkedMapOf<String, Int>()
    for (shape in listOf("its own error", "a failed status", "read by its json")) {
      val client = plClient(null)
      val utility = client.getUtility()
      val ctx = plCtx(client, utility, null)
      val body = FhLetGo()
      val answer = fhHeld(if ("its own error" == shape) 200 else 503, body)
      if ("read by its json" != shape) {
        answer.remove("json")
      }
      if ("its own error" == shape) {
        answer["err"] = ctx.makeError("own", "own")
      }
      utility.fetcher = { _, _, _ -> answer }
      ctx.spec = reqSpec()
      ctx.point = fhMap("response", fhMap("kind", if ("its own error" == shape) "raw" else "json"))
      utility.makeRequest(ctx)
      utility.makeResponse(ctx)
      assertNotNull(ctx.result!!.err, "$shape: the call did not fail")
      shapes[shape] = body.count()
    }
    assertEquals(mapOf("its own error" to 1, "a failed status" to 1, "read by its json" to 0), shapes,
      "the answers were let go $shapes time(s)")
  }

  @Test
  fun makeResponse_recordsToCtrlExplain() {
    val client = plClient(null)
    val utility = client.getUtility()

    val ctx = plCtx(client, utility, fhMap("explain", linkedMapOf<String, Any?>()))
    ctx.spec = Spec(stepSpecMap())
    ctx.response = Response(fhResponse(200, fhMap("v", 2), null))
    ctx.result = Result(linkedMapOf())
    utility.makeResponse(ctx)
    assertNotNull(ctx.ctrl.explain!!["result"], "expected explain.result recorded")
  }

  // --- makeResult -----------------------------------------------------------

  @Test
  fun makeResult_guardsMissingSpecResult() {
    val client = plClient(null)
    val utility = client.getUtility()

    var ctx = plCtx(client, utility, null)
    ctx.spec = null
    ctx.result = Result(linkedMapOf())
    val c1 = ctx
    assertEquals("result_no_spec", errCodeOf { utility.makeResult(c1) })

    ctx = plCtx(client, utility, null)
    ctx.spec = Spec(stepSpecMap())
    ctx.result = null
    val c2 = ctx
    assertEquals("result_no_result", errCodeOf { utility.makeResult(c2) })
  }

  @Test
  fun makeResult_listOpWrapsResdataIntoEntities() {
    val client = plClient(null)
    val utility = client.getUtility()

    val made = mutableListOf<Any?>()
    val ctx = plCtx(client, utility, null)
    val opdef = linkedMapOf<String, Any?>()
    opdef["entity"] = "x"
    opdef["name"] = "list"
    ctx.op = Operation(opdef)
    ctx.entity = PlEntity("x", made)
    ctx.spec = Spec(stepSpecMap())
    val resmap = linkedMapOf<String, Any?>()
    val resdata = mutableListOf<Any?>()
    resdata.add(fhMap("a", 1))
    resdata.add(fhMap("a", 2))
    resmap["resdata"] = resdata
    ctx.result = Result(resmap)

    val result = utility.makeResult(ctx)
    val wrapped = result.resdata as List<Any?>
    assertEquals(2, wrapped.size, "expected 2 wrapped entities")
    assertEquals(2, made.size, "expected 2 data() calls")
  }

  @Test
  fun makeResult_emptyListYieldsEmptyResdata() {
    val client = plClient(null)
    val utility = client.getUtility()

    val made = mutableListOf<Any?>()
    val ctx = plCtx(client, utility, null)
    val opdef = linkedMapOf<String, Any?>()
    opdef["entity"] = "x"
    opdef["name"] = "list"
    ctx.op = Operation(opdef)
    ctx.entity = PlEntity("x", made)
    ctx.spec = Spec(stepSpecMap())
    val resmap = linkedMapOf<String, Any?>()
    resmap["resdata"] = mutableListOf<Any?>()
    ctx.result = Result(resmap)

    val result = utility.makeResult(ctx)
    assertTrue(result.resdata is List<*>, "expected list resdata")
    assertEquals(0, (result.resdata as List<Any?>).size)
  }

  // --- listed records -------------------------------------------------------

  // The entities the client makes, whatever this API names them.
  private fun plEntities(client: ProjectNameSDK, arg: Map<String, Any?>? = null): List<Entity> =
    ProjectNameSDK::class.java.methods.sortedBy { it.name }.filter {
      !Modifier.isStatic(it.modifiers) && it.parameterTypes.contentEquals(arrayOf(Map::class.java)) &&
        Entity::class.java.isAssignableFrom(it.returnType)
    }.mapNotNull { it.invoke(client, arg) as? Entity }

  private fun plAnEntity(client: ProjectNameSDK): Entity? = plEntities(client).firstOrNull()

  // A hook that records each name it fires, in front of the utility's own.
  private fun plRecording(utility: Utility): MutableList<String> {
    val fired = mutableListOf<String>()
    val hook = utility.featureHook
    utility.featureHook = { ctx, name ->
      fired.add(name)
      hook(ctx, name)
    }
    return fired
  }

  // These records as a list operation's result, shaped by makeResult.
  private fun plListed(client: ProjectNameSDK, ent: Entity, records: MutableList<Any?>): List<Any?> {
    val utility = client.getRootCtx().utility!!
    val ctx = utility.makeContext(fhMap("opname", "list", "entity", ent), client.getRootCtx())
    ctx.spec = Spec(stepSpecMap())
    ctx.result = Result(fhMap("resdata", records))
    return utility.makeResult(ctx).resdata as? List<Any?> ?: listOf()
  }

  // What an entity holds in a field of its own.
  private fun plHeld(ent: Any, name: String): Any? {
    var c: Class<*>? = ent.javaClass
    while (c != null) {
      try {
        val held = c.getDeclaredField(name)
        held.isAccessible = true
        return held.get(ent)
      } catch (e: NoSuchFieldException) {
        c = c.superclass
      }
    }
    throw AssertionError(ent.javaClass.name + " holds no " + name)
  }

  private fun plItems(): MutableList<Any?> =
    mutableListOf(fhMap("id", "item0"), fhMap("id", "item1"), fhMap("id", "item2"))

  @Test
  fun listedRecordIsOneEntityOnTheClientUtilityWithEachHookOnce() {
    val client = plClient(null)
    val ent = plAnEntity(client)
    Assumptions.assumeTrue(ent != null, "this SDK has no entity")
    val utility = client.getRootCtx().utility!!
    val fired = plRecording(utility)
    val listed = plListed(client, ent!!, plItems())
    val counts = listOf("PostConstructEntity", "SetData", "GetData").map { name -> fired.count { it == name } }
    assertEquals(listOf(3, 3, 3), counts,
      "PostConstructEntity, SetData and GetData fired " + counts + " times for 3 records")
    assertEquals(3, listed.size)
    for (i in listed.indices) {
      assertTrue(utility === plHeld(listed[i]!!, "utility"),
        "listed record " + i + " holds a utility of its own, not the client's")
      assertEquals(Struct.jsonify(plItems()[i]), Struct.jsonify((listed[i] as Entity).data()))
    }
  }

  @Test
  fun entitySeesAUtilityMemberTheClientSetsAfterTheEntityWasMade() {
    val client = plClient(null)
    val ent = plAnEntity(client)
    Assumptions.assumeTrue(ent != null, "this SDK has no entity")
    val fired = plRecording(client.getRootCtx().utility!!)
    ent!!.data(fhMap("id", "item0"))
    assertEquals(listOf("SetData", "GetData"), fired,
      "expected SetData and GetData through the client's hook, got " + fired)
  }

  // A context's control and meta are never null, so each is made here by
  // the context that cannot take it: one given a ctrl map, and one given
  // every value of the base but its meta, with no base. The rounds
  // alternate, so that only what differs is compared, however far the JIT
  // has compiled the context.
  @Test
  fun contextMakesNoControlOrMetaItTakesFromItsBase() {
    val bean = ManagementFactory.getThreadMXBean()
    Assumptions.assumeTrue(bean is com.sun.management.ThreadMXBean && bean.isThreadAllocatedMemoryEnabled,
      "this JVM counts no allocation per thread")
    val counter = bean as com.sun.management.ThreadMXBean
    val client = plClient(null)
    val ent = plAnEntity(client)
    Assumptions.assumeTrue(ent != null, "this SDK has no entity")
    val base = client.getRootCtx()
    val utility = base.utility!!
    val taking = fhMap("entity", ent)
    val ctrlmap = fhMap("entity", ent, "ctrl", linkedMapOf<String, Any?>())
    val nobase = fhMap("entity", ent, "client", base.client, "utility", base.utility, "ctrl", base.ctrl,
      "config", base.config, "entopts", base.entopts, "options", base.options, "cleancfg", base.cleancfg,
      "shared", base.shared, "opmap", base.opmap, "point", base.point, "spec", base.spec,
      "result", base.result, "response", base.response)
    fun made(ctxmap: MutableMap<String, Any?>, from: Context?): Long {
      val before = counter.currentThreadAllocatedBytes
      for (i in 0 until 100) {
        utility.makeContext(ctxmap, from)
      }
      return counter.currentThreadAllocatedBytes - before
    }
    var taken = Long.MAX_VALUE
    var ctrl = Long.MAX_VALUE
    var meta = Long.MAX_VALUE
    for (round in 0 until 5) {
      taken = minOf(taken, made(taking, base))
      ctrl = minOf(ctrl, made(ctrlmap, base))
      meta = minOf(meta, made(nobase, null))
    }
    assertTrue(taken < ctrl && taken < meta, "a context taking its base's control and meta allocated " +
      taken + " bytes, one making its control " + ctrl + ", one making its meta " + meta)
  }

  // --- makeRequest ----------------------------------------------------------

  private fun reqSpec(): Spec {
    val m = linkedMapOf<String, Any?>()
    m["base"] = "http://h"
    m["path"] = "a"
    m["method"] = "GET"
    m["headers"] = linkedMapOf<String, Any?>()
    m["step"] = "s"
    return Spec(m)
  }

  @Test
  fun makeRequest_guardsMissingSpec() {
    val client = plClient(null)
    val utility = client.getUtility()
    utility.fetcher = { _, _, _ -> fhResponse(200, null, null) }

    val ctx = plCtx(client, utility, null)
    ctx.spec = null
    assertEquals("request_no_spec", errCodeOf { utility.makeRequest(ctx) })
  }

  @Test
  fun makeRequest_transportErrorCarriedOnResponse() {
    val client = plClient(null)
    val utility = client.getUtility()
    utility.fetcher = { ctx, _, _ -> throw ctx.makeError("boom", "boom") }

    val ctx = plCtx(client, utility, null)
    ctx.spec = reqSpec()
    val resp = utility.makeRequest(ctx)
    assertNotNull(resp.err, "expected transport error carried")
    assertEquals("boom", fhErrCode(resp.err))
  }

  @Test
  fun makeRequest_nilTransportResultBecomesResponseError() {
    val client = plClient(null)
    val utility = client.getUtility()
    utility.fetcher = { _, _, _ -> null }

    val ctx = plCtx(client, utility, null)
    ctx.spec = reqSpec()
    val resp = utility.makeRequest(ctx)
    assertNotNull(resp.err, "expected response error for nil transport result")
  }

  @Test
  fun makeRequest_normalTransportResponseWrapped() {
    val client = plClient(null)
    val utility = client.getUtility()
    utility.fetcher = { _, _, _ -> fhResponse(200, fhMap("a", 1), null) }

    val ctx = plCtx(client, utility, null)
    ctx.spec = reqSpec()
    val resp = utility.makeRequest(ctx)
    assertEquals(200, resp.status)
  }

  @Test
  fun makeRequest_recordsFetchdefToCtrlExplain() {
    val client = plClient(null)
    val utility = client.getUtility()
    utility.fetcher = { _, _, _ -> fhResponse(200, null, null) }

    val ctx = plCtx(client, utility, fhMap("explain", linkedMapOf<String, Any?>()))
    ctx.spec = reqSpec()
    utility.makeRequest(ctx)
    assertNotNull(ctx.ctrl.explain!!["fetchdef"], "expected explain.fetchdef recorded")
  }

  // A body direct() does not read is let go once, whether or not it is
  // held as both the answer's stream and its body.
  @Test
  fun direct_anAnswerItDoesNotReadIsLetGoOnce() {
    val shapes = linkedMapOf<String, Int>()
    for (shape in listOf("no content", "a stream", "held as both")) {
      val body = FhLetGo()
      val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
        val res = fhHeld(if ("no content" == shape) 204 else 200, body)
        if ("no content" != shape) {
          res.remove("json")
          res["headers"] = fhMap("content-type", "application/octet-stream")
        }
        if ("held as both" == shape) {
          res["stream"] = body
        }
        res
      }
      // A cache would read the answer itself.
      val res = ProjectNameSDK(RunnerSupport.atPath(fhMap("auth", fhMap("active", false),
        "base", "http://direct.test/api", "allow", fhMap("op", listOf("direct")),
        "feature", fhMap("cache", fhMap("active", false)),
        "system", fhMap("fetch", fetch))))
        .direct(fhMap("path", "/thing"))
      assertEquals(true, res["ok"], "$shape: $res")
      shapes[shape] = body.count()
    }
    assertEquals(mapOf("no content" to 1, "a stream" to 1, "held as both" to 1), shapes,
      "the answers were let go $shapes time(s)")
  }

  // A transport of a program's own may state neither headers nor a status text.
  @Test
  fun direct_anAnswerWithoutHeadersOrAStatusText() {
    val cut = Supplier<Any?> { throw RuntimeException("cut") }
    val whole = Supplier<Any?> { fhMap("id", "a") }
    for (status in listOf(200, 503)) {
      val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
        fhMap("status", status, "json", if (200 == status) whole else cut)
      }
      val res = ProjectNameSDK(RunnerSupport.atPath(fhMap("auth", fhMap("active", false),
        "base", "http://direct.test/api", "allow", fhMap("op", listOf("direct")),
        "feature", fhMap("retry", fhMap("active", false)),
        "system", fhMap("fetch", fetch))))
        .direct(fhMap("path", "/thing"))
      assertEquals(200 == status, res["ok"], "$status: $res")
      assertTrue(res.containsKey("headers") && null == res["headers"], "$status: $res")
      assertFalse(res["err"].toString().contains("java.lang.Object"), "$status: $res")
    }
  }

  // The point is what the generated config holds for an update whose definition
  // declares no body.
  private fun undeclaredBodySpec(data: MutableMap<String, Any?>, call: MutableMap<String, Any?>? = null): Spec {
    val client = plClient(null)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.op = Operation(fhMap("name", "update", "input", "data"))
    ctx.point = fhMap(
      "method", "PUT", "parts", listOf("thing", "{id}", "seen"), "params", listOf("id"),
      "args", fhMap(
        "params", listOf(fhMap("name", "id", "orig", "id", "kind", "param")),
        "header", listOf(fhMap("name", "trace", "orig", "X-Trace", "kind", "header")),
        "query", listOf(fhMap("name", "full", "orig", "full", "kind", "query")),
        "path", listOf(fhMap("name", "id")),
      ),
      "transform", fhMap("req", "`reqdata`", "res", "`body`"),
      "body", fhMap("kind", "none"),
    )
    ctx.reqdata = data
    ctx.ctrl.headers = call
    val spec = Spec(fhMap("base", "http://h", "path", "a", "method", "PUT", "headers", ownHeaders(call)))
    ctx.spec = spec
    spec.params = utility.prepareParams(ctx)
    spec.body = utility.prepareBody(ctx)
    utility.makeFetchDef(ctx)
    return spec
  }

  // The call's own headers, or else the client's.
  private fun ownHeaders(call: MutableMap<String, Any?>? = null): MutableMap<String, Any?> =
    LinkedHashMap(call ?: fhMap("content-type", "application/json"))

  private fun sentHeaders(method: String, body: Any? = null, call: MutableMap<String, Any?>? = null): Any? {
    val client = plClient(null)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.ctrl.headers = call
    val spec = reqSpec()
    spec.method = method
    spec.body = body
    spec.headers = ownHeaders(call)
    ctx.spec = spec
    return utility.makeFetchDef(ctx)["headers"]
  }

  @Test
  fun makeFetchDef_writeOrDeleteWithoutABodyStatesNoContentType() {
    for (method in listOf("POST", "PUT", "PATCH", "DELETE")) assertEquals(fhMap(), sentHeaders(method), method)
  }

  @Test
  fun makeFetchDef_deleteWithoutABodyKeepsTheContentTypeItsCallPasses() {
    val own = fhMap("Content-Type", "text/plain")
    assertEquals(own, sentHeaders("DELETE", null, own))
  }

  @Test
  fun makeFetchDef_deleteWithABodyKeepsThatOfTheClientAsAGetOrAHeadDoesWithoutOne() {
    assertEquals(ownHeaders(), sentHeaders("DELETE", fhMap("x", 1)))
    assertEquals(ownHeaders(), sentHeaders("GET"))
    assertEquals(ownHeaders(), sentHeaders("HEAD"))
  }

  @Test
  fun prepareBody_undeclaredSendsTheArgumentsWithoutOne() {
    val spec = undeclaredBodySpec(fhMap("id", "t1", "trace", "a1", "full", true))
    assertEquals(null, spec.body)
    assertEquals(fhMap(), spec.headers)
    assertEquals(fhMap("id", "t1"), spec.params)
  }

  @Test
  fun prepareBody_withoutOneTheContentTypeACallPassesItselfStays() {
    val spec = undeclaredBodySpec(fhMap("id", "t1"), fhMap("Content-Type", "text/plain"))
    assertEquals(null, spec.body)
    assertEquals(fhMap("Content-Type", "text/plain"), spec.headers)
  }

  @Test
  fun prepareBody_undeclaredIsSentForANameBeyondTheArguments() {
    val spec = undeclaredBodySpec(fhMap("id", "t1", "trace", "a1", "note", "n"))
    assertEquals(fhMap("note", "n"), spec.body)
    assertEquals(fhMap("content-type", "application/json"), spec.headers)
  }

  // With no origin in the base, a path that starts with // names a host.
  @Test
  fun makeUrl_followedLinkIsSentAsWrittenAndNamesNoHost() {
    val client = plClient(null)
    val utility = client.getUtility()
    for ((base, path, url) in listOf(
      Triple("http://h", "/v1//a", "http://h/v1//a"),
      Triple("http://h", "//other.test/a", "http://h//other.test/a"),
      Triple("", "//other.test/a", "/other.test/a"),
    )) {
      val ctx = plCtx(client, utility, null)
      ctx.spec = Spec(fhMap("base", base, "path", path)).also { it.followed = true }
      ctx.result = Result(linkedMapOf())
      assertEquals(url, utility.makeUrl(ctx))
    }
  }

  @Test
  fun makeUrl_theParametersFollowTheQueryAPathHolds() {
    val client = plClient(null)
    val utility = client.getUtility()
    fun asked(path: String, query: MutableMap<String, Any?> = linkedMapOf()): String {
      val ctx = plCtx(client, utility, null)
      ctx.spec = Spec(fhMap("base", "http://h", "path", path, "params", fhMap("id", "u1"), "query", query))
        .also { it.authquery.add("api_key") }
      ctx.result = Result(linkedMapOf())
      val url = utility.makeUrl(ctx)
      assertFalse(ctx.result!!.resmatch!!.containsKey("api_key"))
      return url
    }
    assertEquals("http://h/x?page=2", asked("/x?page=2"))
    assertEquals("http://h/x?page=2&size=5", asked("/x?page=2", fhMap("size", 5)))
    assertEquals("http://h/x?page=2&api_key=KEY01", asked("/x?page=2", fhMap("api_key", "KEY01")))
    assertEquals("http://h/x?page=2&size=5#top", asked("/x?page=2#top", fhMap("size", 5)))
    assertEquals("http://h/x?size=5", asked("/x?", fhMap("size", 5)))
    assertEquals("http://h/x/?next=https://a/b", asked("/x/?next=https://a/b"))
    assertEquals("http://h/x/u1?user=u1", asked("/x/{id}?user={id}"))
    assertEquals("url_param_missing", errCodeOf { asked("/x?user={name}") })
  }

  @Test
  fun done_cleanedExplainKeepsTheBodySizeNeverASensitiveField() {
    val field = "CANARY-PW-j4k8m2n6p0"
    var sent: Any? = null
    val client = plClient(null)
    val utility = client.getUtility()
    utility.fetcher = { _, _, fd ->
      sent = fd["body"]
      fhResponse(200, null, null)
    }

    val ctx = plCtx(client, utility, fhMap("explain", linkedMapOf<String, Any?>()))
    val spec = reqSpec()
    spec.method = "POST"
    spec.body = fhMap("password", field, "title", "t")
    ctx.spec = spec
    utility.makeRequest(ctx)
    val explain = ctx.ctrl.explain!!
    explain["spec"] = spec
    ctx.result = Result(fhMap("ok", true))
    utility.done(ctx)
    val body = sent
    assertTrue(body is String && body.contains(field), "expected the transport to be handed the field, got $body")
    assertFalse(explain.toString().contains(field), "the explain record carries the field: $explain")
    @Suppress("UNCHECKED_CAST")
    val fetchdef = explain["fetchdef"] as MutableMap<String, Any?>
    assertEquals((body as String).length, fetchdef["bodySize"], "expected the body's size")
    assertFalse(fetchdef.containsKey("body"), "expected no body, got $fetchdef")
    assertEquals("POST", fetchdef["method"])
  }

  // --- done / makeError -------------------------------------------------------

  @Test
  fun done_returnsResdataOnSuccess() {
    val client = plClient(null)
    val utility = client.getUtility()

    val ctx = plCtx(client, utility, null)
    val resmap = linkedMapOf<String, Any?>()
    resmap["ok"] = true
    resmap["resdata"] = fhMap("id", "i1")
    ctx.result = Result(resmap)
    val out = utility.done(ctx)
    val om = out as MutableMap<String, Any?>
    assertNotNull(om, "expected resdata")
    assertEquals("i1", om["id"])
  }

  @Test
  fun done_errorsWhenNotOk() {
    val client = plClient(null)
    val utility = client.getUtility()

    val ctx = plCtx(client, utility, null)
    val resmap = linkedMapOf<String, Any?>()
    resmap["ok"] = false
    ctx.result = Result(resmap)
    try {
      utility.done(ctx)
      throw AssertionError("expected an error when result not ok")
    } catch (e: RuntimeException) {
      // expected
    }
  }

  @Test
  fun makeError_returnsResdataWhenThrowFalse() {
    val client = plClient(null)
    val utility = client.getUtility()

    val ctx = plCtx(client, utility, null)
    ctx.ctrl.throwing = false
    val resmap = linkedMapOf<String, Any?>()
    resmap["ok"] = false
    resmap["resdata"] = "fallback"
    ctx.result = Result(resmap)
    val out = utility.makeError(ctx, ctx.makeError("test_code", "test message"))
    assertEquals("fallback", out)
  }

  @Test
  fun makeError_recordsToCtrlExplain() {
    val client = plClient(null)
    val utility = client.getUtility()

    val ctx = plCtx(client, utility, fhMap("explain", linkedMapOf<String, Any?>()))
    ctx.ctrl.throwing = false
    val resmap = linkedMapOf<String, Any?>()
    resmap["ok"] = false
    ctx.result = Result(resmap)
    utility.makeError(ctx, ctx.makeError("x", "x"))
    assertNotNull(ctx.ctrl.explain!!["err"], "expected explain.err recorded")
  }

  // --- featureAdd -------------------------------------------------------------

  @Test
  fun featureAdd_appendsByDefault() {
    val client = plClient(null)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    val start = client.features.size
    val f = BaseFeature()
    utility.featureAdd(ctx, f)
    assertEquals(start + 1, client.features.size)
    assertEquals(f, client.features[client.features.size - 1], "expected the feature appended last")
  }

  @Test
  fun featureAdd_orderingBeforeAfterReplace() {
    val client = plClient(null)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    client.features = mutableListOf()

    utility.featureAdd(ctx, named("a"))
    utility.featureAdd(ctx, named("b"))
    assertEquals("a,b", names(client), "setup")

    val before = named("z1")
    before.addOpts = fhMap("__before__", "b")
    utility.featureAdd(ctx, before)
    assertEquals("a,z1,b", names(client), "__before__")

    val after = named("z2")
    after.addOpts = fhMap("__after__", "a")
    utility.featureAdd(ctx, after)
    assertEquals("a,z2,z1,b", names(client), "__after__")

    val repl = named("z3")
    repl.addOpts = fhMap("__replace__", "z1")
    utility.featureAdd(ctx, repl)
    assertEquals("a,z2,z3,b", names(client), "__replace__")

    // An ordering option naming no existing feature falls back to append.
    val miss = named("z4")
    miss.addOpts = fhMap("__before__", "missing")
    utility.featureAdd(ctx, miss)
    assertEquals("a,z2,z3,b,z4", names(client), "fallback append")
  }

  private fun named(name: String): BaseFeature {
    val f = BaseFeature()
    f.name = name
    return f
  }

  private fun names(client: ProjectNameSDK): String {
    val out = StringBuilder()
    for (i in client.features.indices) {
      if (i > 0) {
        out.append(",")
      }
      out.append(client.features[i].name)
    }
    return out.toString()
  }

  // --- prepareAuth --------------------------------------------------------------

  private fun authSpec(headers: MutableMap<String, Any?>?): Spec {
    val m = linkedMapOf<String, Any?>()
    m["headers"] = headers ?: linkedMapOf<String, Any?>()
    m["step"] = "s"
    return Spec(m)
  }

  // A first set of several schemes places each where the API declares it,
  // and takes no auth.prefix.
  private fun several() = Assumptions.assumeFalse(1 < Option.setSchemes(RunnerSupport.sets().firstOrNull()).size,
    "the first set of this SDK sends several schemes, each placed where the API declares it")

  // A client that signs leaves the credential to the hmac feature, so these
  // cases run on the scheme keyed pins, and skip where the API declares none.
  private fun authKeyed(sdkopts: MutableMap<String, Any?>): MutableMap<String, Any?> {
    val pinned = RunnerSupport.keyed(sdkopts)
    Assumptions.assumeTrue(null != pinned, RunnerSupport.UNKEYED)
    return pinned!!
  }

  private fun authScheme(sdkopts: Map<String, Any?>): Any? = Helpers.toMapAny(sdkopts["auth"])?.get("scheme")

  // The scheme decides what goes out: a key or a token as it is, HTTP Basic
  // the user and password joined and base64-encoded (RFC 7617).
  private fun basic(sdkopts: Map<String, Any?>?): Boolean =
    "basic" == RunnerSupport.schemeOf(RunnerSupport.atPath(sdkopts ?: mapOf()))?.get("kind")

  private fun sent(sdkopts: Map<String, Any?>?, key: String, pass: String? = null): String =
    if (basic(sdkopts)) Base64.getEncoder().encodeToString("$key:${pass ?: ""}".toByteArray(Charsets.UTF_8)) else key

  // The credential the first scheme binds, with auth options of the test's own.
  private fun authOpts(key: Any?, auth: MutableMap<String, Any?>, pass: Any? = null): MutableMap<String, Any?> {
    val opts = RunnerSupport.credential(key, pass)
    opts["auth"] = auth
    return opts
  }

  // The credential on the request after the auth step, over one already there.
  private fun placedOver(sdkopts: MutableMap<String, Any?>, cred: AuthCredential?): Any? {
    val client = plClient(sdkopts)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.spec = AuthCredential.seed(cred)
    utility.prepareAuth(ctx)
    return AuthCredential.actual(ctx.spec!!, cred)
  }

  // Where no credential is placed, what holds the scheme's name is the caller's and goes out.
  private fun left(cred: AuthCredential?): Any? = cred?.let { it.pair + "stale" }

  @Test
  fun prepareAuth_guardsMissingSpec() {
    several()
    val client = plClient(RunnerSupport.credential("K"))
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.spec = null
    assertEquals("auth_no_spec", errCodeOf { utility.prepareAuth(ctx) })
  }

  @Test
  fun prepareAuth_credentialWithPrefixSpaceJoined() {
    several()
    val sdkopts = authKeyed(authOpts("K", fhMap("prefix", "Bearer")))
    val cred = AuthCredential.discover(authScheme(sdkopts))
    val client = plClient(sdkopts)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.spec = authSpec(null)
    utility.prepareAuth(ctx)
    assertEquals(AuthCredential.expected(cred, "Bearer", sent(sdkopts, "K")), AuthCredential.actual(ctx.spec!!, cred))
  }

  @Test
  fun prepareAuth_rawCredentialEmptyPrefixAsIs() {
    several()
    val sdkopts = authKeyed(authOpts("K", fhMap("prefix", "")))
    val cred = AuthCredential.discover(authScheme(sdkopts))
    val client = plClient(sdkopts)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.spec = authSpec(null)
    utility.prepareAuth(ctx)
    assertEquals(AuthCredential.expected(cred, "", sent(sdkopts, "K")), AuthCredential.actual(ctx.spec!!, cred))
  }

  @Test
  fun prepareAuth_emptyCredentialPlacesNone() {
    several()
    val sdkopts = authKeyed(authOpts("", fhMap("prefix", "Bearer")))
    val cred = AuthCredential.discover(authScheme(sdkopts))
    assertEquals(left(cred), placedOver(sdkopts, cred))
  }

  @Test
  fun prepareAuth_missingCredentialPlacesNone() {
    several()
    val sdkopts = authKeyed(fhMap("auth", fhMap("prefix", "Bearer")))
    val cred = AuthCredential.discover(authScheme(sdkopts))
    val client = plClient(sdkopts)
    if (RunnerSupport.slotIds(RunnerSupport.schemeOf(RunnerSupport.atPath(sdkopts)))
        .any { Option.walk(client.options(), Option.OPTION.getValue(it).path).let { v -> v is String && "" != v } }) {
      // SDK options carry a configured credential; case not reproducible here.
      return
    }
    assertEquals(left(cred), placedOver(sdkopts, cred))
  }

  @Test
  fun prepareAuth_authOffPlacesNoCredential() {
    several()
    val sdkopts = authKeyed(authOpts("K", fhMap("active", false)))
    val cred = AuthCredential.discover(authScheme(sdkopts))
    assertEquals(left(cred), placedOver(sdkopts, cred))
  }

  // A header's name has no case, the header that holds the cookies included; a
  // cookie's and a query parameter's name has one. A query argument gives way.
  @Test
  fun prepareAuth_credentialReplacesTheCallersAndWhatACallPassesStays() {
    several()
    val sdkopts = authKeyed(authOpts("K", fhMap("prefix", "")))
    val cred = AuthCredential.discover(authScheme(sdkopts)) ?: return
    val kind = if ("" != cred.pair) "cookie" else if ("query" == cred.bag) "query" else "header"
    val name = if ("cookie" == kind) cred.pair.dropLast(1) else cred.name
    val upper = name.uppercase().let { if (it == name) name.lowercase() else it }
    val (seeded, wanted) = when (kind) {
      "header" -> fhMap("x-other", "1", upper, "stale") to fhMap("x-other", "1", name, sent(sdkopts, "K"))
      "cookie" -> fhMap("Cookie", "other=1; $upper=2; $name=stale") to fhMap("cookie", "other=1; $upper=2; $name=K")
      else -> fhMap("other", "1", upper, "2", name, "stale") to fhMap("other", "1", upper, "2", name, "K")
    }
    val passed = if ("query" == kind) wanted else seeded
    for ((given, want) in listOf(fhMap() to wanted, fhMap("own", "stale") to passed)) {
      val client = plClient(sdkopts)
      val ctx = plCtx(client, client.getUtility(), null)
      ctx.spec = authSpec(null)
      ctx.point = fhMap("args", fhMap(kind, mutableListOf<Any?>(fhMap("name", "own", "orig", name))))
      ctx.reqmatch = given
      cred.container(ctx.spec!!).putAll(seeded)
      client.getUtility().prepareAuth(ctx)
      assertEquals(want, cred.container(ctx.spec!!), "$given")
    }
  }

  // HTTP Basic joins the user with a password, which may be empty (RFC 7617):
  // Lob documents its key as the user with a blank password.
  @Test
  fun prepareAuth_basicSendsTheUserWithABlankPassword() {
    several()
    if (!basic(null)) return
    val cred = AuthCredential.discover(null)
    assertTrue(null != cred && "headers" == cred.bag && "" == cred.pair,
      "the probe found no HTTP Basic credential in a header, where this SDK's first scheme is HTTP Basic: $cred")
    val placed = { key: String, pass: String? -> placedOver(authOpts(key, fhMap("prefix", "Basic"), pass), cred) }
    assertEquals("Basic " + sent(null, "K", "S"), placed("K", "S"))
    assertEquals("Basic " + sent(null, "K"), placed("K", null))
    assertEquals("Basic " + sent(null, "K"), placed("K", ""))
    assertEquals(left(cred), placed("", "S"))
  }

  // --- makePoint: allow.op ---------------------------------------------------

  private fun plPoint(allow: String, reqmatch: MutableMap<String, Any?>, points: MutableList<Any?>): Any? {
    val client = plClient(null)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.op = Operation(fhMap("name", "load", "entity", "episode", "input", "match", "points", points))
    // Options of its own, read as given: a context with no table.
    ctx.optable = null
    ctx.options = RunnerSupport.atPath(fhMap("allow", fhMap("op", mutableListOf<Any?>(allow))))
    ctx.reqmatch = reqmatch
    ctx.match = linkedMapOf()
    return try {
      utility.makePoint(ctx)
    } catch (e: SdkError) {
      e.code
    }
  }

  @Test
  fun makePoint_allowListEntryMayNameAnAction() {
    val plain = fhMap("method", "GET", "parts", mutableListOf<Any?>("episode", "{id}"),
      "select", fhMap("exist", mutableListOf<Any?>("id")))
    val audio = fhMap("method", "GET", "parts", mutableListOf<Any?>("episode", "{id}", "audio"),
      "select", fhMap("exist", mutableListOf<Any?>("id"), "\$action", "audio"))
    val points = mutableListOf<Any?>(plain, audio)
    val record = fhMap("id", "e1")
    val action = fhMap("\$action", "audio", "id", "e1")

    assertTrue(audio === plPoint("episode.load:audio", action, points))
    assertEquals("point_op_allow", plPoint("episode.load:audio", record, points))
    assertTrue(audio === plPoint("Episode.Load:AUDIO", action, points))
    assertEquals("point_op_allow", plPoint("episode.load:video", action, points))
    assertTrue(audio === plPoint("episode.load", action, points))
    assertTrue(audio === plPoint("load", action, points))
    assertTrue(plain === plPoint("load", record, points))
    assertEquals("point_op_allow", plPoint("list", record, points))
  }

  @Test
  fun resultBody_readsAFilePointsJsonErrorPastAByteOrderMark() {
    val client = plClient(null)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.point = fhMap("response", fhMap("kind", "raw", "binary", true))
    ctx.response = Response(fhMap("status", 422, "stream", "\uFEFF{\"id\":\"e1\"}".byteInputStream()))
    ctx.result = Result(fhMap("status", 422))
    utility.resultBody(ctx)
    assertEquals(fhMap("id", "e1"), ctx.result?.body)
  }

  // --- an answer and its body --------------------------------------------------
  // A transport may answer with its json alone, as the README's does.

  // An answer, its json, what an operation and a raw request make of it, and
  // the calls of json in two of each, without the cache and with it.
  private class Answer(val name: String, val more: Map<String, Any?>, val json: () -> Any?,
    val operation: List<Any?>, val direct: List<Any?>, val calls: Int, val cached: Int)

  private fun answers(): List<Answer> {
    val item = { fhMap("id", "mock01") }
    val noJson = { Json.parse("no json") }
    val cut = { throw java.io.UncheckedIOException(java.io.IOException("cut off")) }
    val read = listOf(true, item(), null)
    val none = listOf(true, null, null)
    val unreadable = listOf(false, null, "response_json_invalid")
    val unread = listOf(false, null, "response_body_read")
    val refused = listOf(false, null, "request_status")
    return listOf(
      Answer("one that names no body", fhMap(), item, read, read, 4, 2),
      Answer("a null body", fhMap("body", null), item, none, none, 0, 0),
      Answer("a 204", fhMap("status", 204), item, none, none, 0, 0),
      Answer("no length", fhMap("headers", fhMap("Content-Length", "0")), item, none, none, 0, 0),
      Answer("a json that fails", fhMap(), noJson, unreadable, unreadable, 4, 4),
      Answer("a body that is cut off", fhMap(), cut, unread, unread, 4, 4),
      Answer("an HTTP failure", fhMap("status", 500), noJson, refused, refused, 4, 4),
      Answer("an HTTP failure that is cut off", fhMap("status", 500), cut, refused, refused, 4, 4),
      Answer("an HTTP failure that names a body", fhMap("status", 500, "body", "x"), noJson, refused, refused, 4, 4),
    )
  }

  private fun readAnswer(answer: Answer, feature: MutableMap<String, Any?>): List<Any?> {
    var calls = 0
    val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
      val res = fhMap("status", 200, "statusText", "OK", "headers", fhMap(),
        "json", Supplier<Any?> {
          calls++
          answer.json()
        })
      res.putAll(answer.more)
      res
    }
    // A project may start retry or the cache for every client.
    feature["retry"] = fhMap("active", false)
    feature.putIfAbsent("cache", fhMap("active", false))
    val client = ProjectNameSDK(RunnerSupport.atPath(
      fhMap("base", "http://h", "auth", fhMap("active", false), "feature", feature, "system", fhMap("fetch", fetch))))
    val out = mutableListOf<Any?>()
    repeat(2) {
      out.add(operate(client))
      out.add(ask(client, answer.more["status"] ?: 200))
    }
    out.add(calls)
    return out
  }

  private fun operate(client: ProjectNameSDK): List<Any?> {
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.spec = Spec(fhMap("base", "http://h", "prefix", "", "suffix", "", "path", "a",
      "method", "GET", "headers", fhMap(), "step", "s"))
    utility.makeRequest(ctx)
    utility.makeResponse(ctx)
    val result = ctx.result!!
    return listOf(result.ok, result.body, result.err?.let { fhErrCode(it) })
  }

  private fun ask(client: ProjectNameSDK, status: Any?): List<Any?> {
    val res = client.direct(fhMap("path", "b"))
    assertEquals(status, res["status"])
    return listOf(res["ok"], res["data"], res["err"]?.let { fhErrCode(it as RuntimeException) })
  }

  @Test
  fun anAnswerIsReadByItsJsonUnlessItSaysItHasNoBody() {
    for (answer in answers()) {
      assertEquals(listOf(answer.operation, answer.direct, answer.operation, answer.direct, answer.calls),
        readAnswer(answer, fhMap()), answer.name)
    }
  }

  @Test
  fun anAnswerReadsTheSameThroughTheCache() {
    Assumptions.assumeTrue(fhHasFeature("cache"), "no cache in this SDK")
    for (answer in answers()) {
      assertEquals(listOf(answer.operation, answer.direct, answer.operation, answer.direct, answer.cached),
        readAnswer(answer, fhMap("cache", fhMap("active", true, "ttl", 10000))), answer.name)
    }
  }

  // --- event stream ---------------------------------------------------------

  private val stream = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n"
  private val events = "text/event-stream"

  // --- a transform that is one path -------------------------------------------

  private fun plRecord(): MutableMap<String, Any?> =
    fhMap("id", "item0", "b", mutableListOf<Any?>(1L, fhMap("x", null)), "a", 2.5)

  private fun plChange(record: Any?) {
    val held = record as MutableMap<String, Any?>
    held["id"] = "changed"
    ((held["b"] as List<Any?>)[1] as MutableMap<String, Any?>)["x"] = "changed"
  }

  private val single = mapOf("load" to "GET", "create" to "POST", "update" to "PUT",
    "patch" to "PATCH", "remove" to "DELETE")

  // A client whose every operation takes the test's transform and answer. Its
  // hooks are the test's alone, so that no feature of the project takes a part.
  private inner class Driven(res: Any?, clean: Boolean = true, on: Map<String, Any?> = mapOf(),
    body: () -> Any? = { fhMap("items", plRecord()) }) {
    val sent = mutableListOf<Any?>()
    var asked: Map<String, Any?> = fhMap()
    var ctx: Context? = null
    var hook: (Context, String) -> Unit = { _, _ -> }
    val client: ProjectNameSDK

    init {
      fun off() = fhMap("active", false)
      val fetch = BiFunction<String, Map<String, Any?>, Any?> { _, fetchdef ->
        asked = fetchdef
        sent.add(fetchdef["body"])
        fhMap("status", 200, "statusText", "OK", "headers", fhMap(), "json", Supplier<Any?> { body() })
      }
      client = ProjectNameSDK(RunnerSupport.atPath(fhMap("base", "http://h", "auth", off(),
        "clean", fhMap("active", clean), "feature", fhMap("retry", off(), "cache", off()).apply { putAll(on) },
        "system", fhMap("fetch", fetch))))
      client.getRootCtx().utility!!.featureHook = { hooked, name ->
        if ("PrePoint" == name) {
          ctx = hooked
          hooked.out["point"] = fhMap("method", single[hooked.op.name], "parts", listOf("a"),
            "params", listOf<Any?>(), "args", fhMap(), "transform", fhMap("req", "`reqdata`", "res", res))
        }
        hook(hooked, name)
      }
    }

    // An operation of the first entity that has it, or null.
    fun run(op: String, arg: MutableMap<String, Any?>?, ctrl: MutableMap<String, Any?>? = null): Entity? {
      for (ent in plEntities(client)) {
        ctx = null
        try {
          call(ent, op, arg, ctrl)
        } catch (e: RuntimeException) {
          if (ctx != null) throw e
        }
        if (ctx != null) return ent
      }
      return null
    }

    fun call(ent: Entity, op: String, arg: MutableMap<String, Any?>?, ctrl: MutableMap<String, Any?>? = null) {
      val all = ent as SdkEntity
      when (op) {
        "load" -> all.load(arg, ctrl)
        "create" -> all.create(arg, ctrl)
        "update" -> all.update(arg, ctrl)
        "patch" -> all.patch(arg, ctrl)
        else -> all.remove(arg, ctrl)
      }
    }
  }

  @Test
  fun onePath_anEntityHoldsTheValueItselfAndHandsOutCopies() {
    var ran = 0
    for (op in single.keys) {
      val run = Driven("`body.items`")
      val ent = run.run(op, fhMap()) ?: continue
      ran++
      assertEquals(plRecord(), run.ctx!!.result!!.resdata, op)
      assertSame((run.ctx!!.result!!.body as Map<*, *>)["items"], plHeld(ent, "data"), "$op: the record was copied")
      plChange(ent.data())
      assertEquals(plRecord(), ent.data(), "$op: a change to what data() gave reached the entity")
    }
    Assumptions.assumeTrue(0 < ran, "this SDK has no entity with a single-record operation")
  }

  @Test
  fun onePath_anEntityTakesACopyOfAReadOnlyMap() {
    val record: Map<String, Any?> = plRecord()
    val ent = Driven("`body.items`") { fhMap("items", record.withDefault { null }) }.run("load", null)
    Assumptions.assumeTrue(ent != null, "this SDK has no entity with a load")
    assertEquals(plRecord(), ent!!.data())
  }

  @Test
  fun onePath_oneThatLeadsNowhereGivesNothingAndAMapIsShaped() {
    for ((res, want) in listOf<Pair<Any?, Any?>>("`body.nope`" to null, "`body.items.b.1.x`" to null,
      "`body.items.id`" to "item0",
      fhMap("id", "`body.items.id`", "none", "`body.nope`") to fhMap("id", "item0"))) {
      val run = Driven(res)
      Assumptions.assumeTrue(run.run("load", null) != null, "this SDK has no entity with a load")
      assertEquals(want, run.ctx!!.result!!.resdata, res.toString())
    }
  }

  @Test
  fun onePath_aBodyIsACopyWhichAHookMayWriteInto() {
    fun made() = fhMap("name", "n", "list", mutableListOf<Any?>(fhMap("n", 1.5)), "none", null)
    var ran = 0
    for (op in listOf("create", "update", "patch")) {
      val run = Driven("`body.items`")
      val data = made()
      run.run(op, data) ?: continue
      ran++
      run.hook = { hooked, name ->
        if ("PreRequest" == name) {
          val body = hooked.spec!!.body as MutableMap<String, Any?>
          body["name"] = "hook"
          ((body["list"] as List<Any?>)[0] as MutableMap<String, Any?>)["n"] = "hook"
        }
      }
      run.run(op, data)
      assertEquals(listOf<Any?>("{\"name\":\"n\",\"list\":[{\"n\":1.5}],\"none\":null}",
        "{\"name\":\"hook\",\"list\":[{\"n\":\"hook\"}],\"none\":null}"), run.sent, op)
      assertEquals(made(), data, "$op: a hook changed the data of the caller")
    }
    Assumptions.assumeTrue(0 < ran, "this SDK has no entity with a create, an update or a patch")
  }

  @Test
  fun onePath_anExplainRecordHoldsDataOfItsOwnWithCleanOffToo() {
    for (clean in listOf(true, false)) {
      val explain = fhMap()
      val ent = Driven("`body.items`", clean).run("load", null, fhMap("explain", explain))
      Assumptions.assumeTrue(ent != null, "this SDK has no entity with a load")
      val held = explain["result"]
      val (body, resdata) = if (held is Result) Pair(held.body, held.resdata)
        else (held as Map<*, *>).let { Pair(it["body"], it["resdata"]) }
      for (record in listOf((body as Map<*, *>)["items"], resdata)) {
        assertEquals(plRecord(), record, "clean $clean")
        plChange(record)
      }
      assertEquals(plRecord(), ent!!.data(), "clean $clean: a change to the record reached the entity")
    }
  }

  // --- a value that holds itself ----------------------------------------------

  private val none = "this SDK has no such operation"

  private fun ring(): MutableMap<String, Any?> = fhMap("list", listOf(1)).also { it["self"] = it }

  // A value a number of levels deep, and how deep one is.
  private fun nested(levels: Int): Any = (1..levels).fold("end" as Any) { held, _ -> fhMap("in", held) }

  private fun levels(value: Any?): Int =
    generateSequence(value as? Map<*, *>) { it["in"] as? Map<*, *> }.count()

  private fun noText(at: String) = noText("$at.self", "a circular reference")

  private fun noForm(at: String) =
    "request_body_encode the value of \"$at\" has no JSON form (a circular reference)"

  // What a client says of an option it refuses, less its own name.
  private fun refusedOption(make: () -> Unit): String? = try {
    make()
    null
  } catch (err: SdkError) {
    err.code + " " + err.message!!.substringAfter(": ")
  }

  private fun seeded(record: Any?): String? =
    refusedOption { ProjectNameSDK.testSDK(fhMap("entity", fhMap("thing", fhMap("a", record))), null) }

  private fun circular(path: String) = "options_invalid the $path.self option is a circular reference"

  // Each operation this SDK has, over an id in the path, with the entity that has it.
  private fun eachOperation(look: (Driven, Entity, String) -> Unit) {
    var ran = 0
    for (op in single.keys) {
      val driven = Driven("`body.items`")
      driven.hook = { hooked, name ->
        if ("PrePoint" == name) {
          (hooked.out["point"] as MutableMap<String, Any?>).putAll(fhMap("parts", listOf("a", "{id}"),
            "args", fhMap("params", listOf(fhMap("name", "id", "orig", "id", "reqd", true)))))
        }
      }
      val ent = driven.run(op, fhMap("id", "i1")) ?: continue
      ran++
      driven.sent.clear()
      look(driven, ent, op)
    }
    Assumptions.assumeTrue(0 < ran, none)
  }

  @Test
  fun aValueThatHoldsItself_anEntityKeepsIt() {
    val client = ProjectNameSDK.testSDK()
    val ent = plAnEntity(client)
    Assumptions.assumeTrue(ent != null, "this SDK has no entity")
    val given = ring()
    for (hold in listOf<(Array<Any?>) -> Any?>({ ent!!.data(*it) }, { ent!!.match(*it) })) {
      val handed = hold(arrayOf(given)) as MutableMap<String, Any?>
      given["late"] = true
      handed["mine"] = true
      val again = hold(arrayOf()) as Map<String, Any?>
      given.remove("late")
      assertSame(handed, handed["self"])
      assertSame(again, again["self"])
      assertEquals(setOf("list", "self"), again.keys)
    }
    for (made in plEntities(client, given)) {
      val held = made.match() as Map<*, *>
      assertSame(held, held["self"], made.name)
    }
  }

  @Test
  fun aValueThatHoldsItself_aCallThatWouldSendItIsRefusedByName() = eachOperation { driven, ent, op ->
    val given = if (op in setOf("create", "update", "patch")) noForm("more.self") else noText("more")
    val byData = ent.make().also { it.data(fhMap("id", ring())) }
    val byMatch = ent.make().also { it.match(fhMap("id", ring())) }
    fun refused(want: String, held: Entity, args: MutableMap<String, Any?>, ctrl: MutableMap<String, Any?>? = null) =
      assertEquals(want, refusal(assertThrows(SdkError::class.java, { driven.call(held, op, args, ctrl) }, op)), op)
    refused(given, ent, fhMap("id", "i1", "more", ring()))
    refused(noText("id"), ent, fhMap("id", ring()))
    refused(noText("x-a"), ent, fhMap("id", "i1"), fhMap("headers", fhMap("x-a", ring())))
    refused(noText("id"), byData, fhMap())
    refused(noText("id"), byMatch, fhMap())
    assertEquals(listOf<Any?>(), driven.sent, op)
  }

  @Test
  fun aValueThatHoldsItself_aCallThatDoesNotSendItSucceeds() = eachOperation { driven, ent, op ->
    ent.data(ring())
    ent.match(ring())
    driven.call(ent, op, fhMap("id", "i1"))
    assertEquals(1, driven.sent.size, op)
  }

  @Test
  fun aValueThatHoldsItself_whatIsWrittenOfItEnds() = eachOperation { driven, ent, op ->
    val explain = fhMap("mine", ring(), "all", linked())
    val failed = assertThrows(SdkError::class.java, {
      driven.call(ent, op, fhMap("id", "i1", "more", linked()), fhMap("explain", explain))
    }, op)
    ent.data(ring())
    for (written in listOf(failed.toMap(), explain, driven.ctx!!.toMap())) {
      assertTrue(Struct.jsonify(written).contains("circular"), op)
    }
    assertTrue(failed.toString().contains("circular"), op)
  }

  @Test
  fun aValueThatHoldsItself_aRawRequestThatWouldSendItIsRefusedByName() {
    val driven = Driven("`body.items`")
    for ((want, args) in listOf(
      noForm("self") to fhMap("path", "x", "method", "POST", "body", ring()),
      noText("q") to fhMap("path", "x", "query", fhMap("q", ring())),
      noText("v") to fhMap("path", "x/{v}", "params", fhMap("v", ring())),
      noText("h") to fhMap("path", "x", "headers", fhMap("h", ring())),
      noText("h") to fhMap("path", "x", "ctrl", fhMap("headers", fhMap("h", ring()))))) {
      assertEquals(want, refusal(driven.client.direct(args)["err"]))
      assertEquals(want, refusal(assertThrows(SdkError::class.java) { driven.client.prepare(args) }))
    }
    assertEquals(noForm("variables.v.self"),
      refusal(driven.client.graphql("query(\$v: V) { a(v: \$v) }", fhMap("v", ring()))["err"]))
    assertEquals(listOf<Any?>(), driven.sent)
  }

  @Test
  fun aValueThatHoldsItself_anOptionIsRefusedByName() {
    val feature = Option.path("feature")
    val cases = Option.OPTION.values.map { Triple(it.path, it.path, ring() as Any) } + listOf(
      Triple("$feature.mine.held", feature, fhMap("mine", fhMap("held", ring()))),
      Triple("$feature.0.held", feature, listOf(fhMap("name", "mine", "held", ring()))))
    for ((at, path, value) in cases) {
      val opts = fhMap()
      RunnerSupport.place(opts, path, value)
      assertEquals(circular(at), refusedOption { ProjectNameSDK(opts) })
    }
  }

  @Test
  fun aValueThatHoldsItself_aSeedIsRefusedByName() {
    assertEquals(circular(Option.featurePath("test", "entity") + ".thing.a"), seeded(ring()))
  }

  @Test
  fun aValueThatHoldsItself_200LevelsWorkEverywhere() {
    val given = fhMap("id", "i1", "deep", nested(200))
    assertEquals(null, seeded(given))
    val driven = Driven("`body.items`")
    for (ent in plEntities(driven.client, given)) {
      for (held in listOf(ent.match(), ent.match(given), ent.data(given))) {
        assertEquals(200, levels((held as Map<*, *>)["deep"]), ent.name)
      }
    }
    Assumptions.assumeTrue(driven.run("create", given) != null, none)
    assertEquals(201, driven.sent[0].toString().split("{\"in\":").size)
  }

  // The cache then needs no reading of its own for a miss.
  @Test
  fun anAnswerOfTheSdksOwnTransportHoldsWhatItReadOfItsText() {
    for ((text, want) in listOf("{\"id\":\"item0\"}" to fhMap("id", "item0"), "" to null)) {
      val answer = served(reply(200, "application/json", text)) { base ->
        val client = live(fhMap("feature", fhMap("cache", fhMap("active", false))))
        val utility = client.getUtility()
        utility.fetcher(plCtx(client, utility, null), base, fhMap("method", "GET"))
      } as Map<*, *>
      assertTrue(Media.TextJson.unread(answer), "the text is to be read again")
      assertEquals(want, (answer["json"] as Supplier<*>).get())
      assertFalse(Media.TextJson.unread(answer), "a value that was taken may have changed")
    }
  }

  private fun reply(status: Int, type: String, text: String) = HttpHandler { exchange ->
    val body = text.toByteArray()
    exchange.requestBody.readAllBytes()
    exchange.responseHeaders["content-type"] = type
    exchange.sendResponseHeaders(status, if (body.isEmpty()) -1 else body.size.toLong())
    exchange.responseBody.write(body)
    exchange.close()
  }

  // What the call gives, handed the base URL of a server that answers so.
  internal fun <T> served(answer: HttpHandler, call: (String) -> T): T {
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    val handlers = Executors.newCachedThreadPool()
    server.executor = handlers
    server.createContext("/", answer)
    server.start()
    try {
      return call("http://127.0.0.1:" + server.address.port)
    } finally {
      server.stop(0)
      handlers.shutdownNow()
    }
  }

  internal fun live(sdkopts: Map<String, Any?>): ProjectNameSDK =
    ProjectNameSDK(RunnerSupport.atPath(
      (fhMap("base", "http://h", "auth", fhMap("active", false)) + sdkopts).toMutableMap()))

  // One operation through the pipeline's own steps and the SDK's own transport.
  private fun answered(opname: String, sdkopts: Map<String, Any?>, answer: HttpHandler): Context {
    val client = live(sdkopts)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.op = Operation(fhMap("name", opname))
    ctx.point = fhMap("response", fhMap("kind", "json", "media", "application/json"),
      "transform", fhMap("res", "`body.item`"))
    served(answer) { base ->
      ctx.spec = Spec(fhMap("base", base, "path", "thing", "method", "POST",
        "headers", fhMap(), "step", "s"))
      utility.makeRequest(ctx)
      utility.makeResponse(ctx)
      utility.makeResult(ctx)
    }
    return ctx
  }

  @Test
  fun eventStream_itsTextIsTheRecordWhichNoResponseTransformReads() {
    for (opname in listOf("load", "create", "update", "patch", "remove")) {
      val result = answered(opname, fhMap(), reply(200, events, stream)).result!!
      assertTrue(result.ok, "$opname: ${result.err}")
      assertEquals(stream, result.text, opname)
      assertEquals(fhMap("\$body", stream), result.resdata, opname)
    }
  }

  @Test
  fun eventStream_itsTypeCountsInAnyCaseAndWithParameters() {
    for (type in listOf("$events; charset=utf-8", "TEXT/Event-Stream", "$events;x=y")) {
      assertEquals(fhMap("\$body", stream),
        answered("create", fhMap(), reply(200, type, stream)).result!!.resdata, type)
    }
  }

  @Test
  fun eventStream_anEmptyOneIsAnEmptyTextAndA204HasNone() {
    var result = answered("load", fhMap(), reply(200, events, "")).result!!
    assertTrue(result.ok)
    assertEquals(fhMap("\$body", ""), result.resdata)
    result = answered("load", fhMap(), reply(204, events, "")).result!!
    assertTrue(result.ok)
    assertEquals(null, result.resdata)
  }

  // A server may send plain JSON under this type, which has always given its record.
  @Test
  fun eventStream_aBodyThatIsOneJsonValueIsItsRecordNotAText() {
    assertEquals(fhMap("id", "e1"), answered("load", fhMap(),
      reply(200, events, "{\"item\": {\"id\": \"e1\"}}")).result!!.resdata)
  }

  @Test
  fun eventStream_aStreamATransportOfTheCallersHandsOverIsReadOnce() {
    for ((text, record) in listOf(stream to fhMap("\$body", stream),
      "{\"item\": {\"id\": \"e1\"}}" to fhMap("id", "e1"))) {
      val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
        val body = text.byteInputStream()
        fhMap("status", 200, "headers", fhMap("content-type", events), "body", body,
          "json", Supplier<Any?> { Json.parse(String(body.readAllBytes())) })
      }
      val result = answered("load", fhMap("system", fhMap("fetch", fetch)),
        reply(500, "text/html", "")).result!!
      assertTrue(result.ok, result.err.toString())
      assertEquals(text, result.text)
      assertEquals(record, result.resdata)
    }
  }

  @Test
  fun eventStream_onlyAJsonFailureOfATransportFallsBackToTheText() {
    for ((failure, code) in listOf(IllegalArgumentException("json: unexpected d") to "",
      UncheckedIOException(IOException("reset")) to "response_body_read",
      SdkError("caller_refused", "refused", null) to "caller_refused")) {
      val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
        fhMap("status", 200, "headers", fhMap("content-type", events), "body", stream,
          "json", Supplier<Any?> { throw failure })
      }
      val result = answered("create", fhMap("system", fhMap("fetch", fetch)),
        reply(500, "text/html", "")).result!!
      assertEquals(code, fhErrCode(result.err))
      assertEquals(if ("" == code) fhMap("\$body", stream) else null, result.resdata)
    }
  }

  @Test
  fun eventStream_aListAnotherTypeAndAFailedStatusKeepTheirErrors() {
    val kept = { opname: String, status: Int, type: String, code: String ->
      val result = answered(opname, fhMap(), reply(status, type, stream)).result!!
      assertFalse(result.ok, type)
      assertEquals(code, fhErrCode(result.err))
      assertTrue(result.err!!.toString().contains("body: event: ping"), result.err.toString())
    }
    kept("list", 200, events, "response_content_type")
    kept("load", 200, "text/html", "response_content_type")
    kept("load", 200, "text/plain", "response_content_type")
    kept("load", 401, events, "request_status")
  }

  // The second goes on for seconds, so a client that reads it whole waits for its end.
  @Test
  fun eventStream_itIsHeldToLimitBufferAndOnePastItIsLetGo() {
    val bound = fhMap("limit", fhMap("buffer", 64))
    assertEquals(fhMap("\$body", "x".repeat(64)),
      answered("load", bound, reply(200, events, "x".repeat(64))).result!!.resdata)

    val whole = AtomicBoolean()
    val result = answered("load", bound) { exchange ->
      exchange.responseHeaders["content-type"] = events
      exchange.sendResponseHeaders(200, 0)
      repeat(500) {
        exchange.responseBody.write(stream.toByteArray())
        exchange.responseBody.flush()
        LockSupport.parkNanos(20_000_000)
      }
      whole.set(true)
      exchange.close()
    }.result!!
    assertEquals("response_too_large", fhErrCode(result.err))
    assertFalse(whole.get(), "the stream was read whole")
  }

  @Test
  fun eventStream_aCleanedCopyMasksASecretInItAndCallsItNoFile() {
    val secret = "PIPELINE-STREAM-a1b2c3d4e5f6"
    val ctx = answered("load", fhMap("clean", fhMap("values", listOf(secret), "mask", "[redacted]")),
      reply(200, events, "data: $secret\n\n"))
    assertEquals(fhMap("\$body", "data: [redacted]\n\n"), ctx.utility!!.clean(ctx, ctx.result!!.body))
  }

  @Test
  fun eventStream_directAnswersItsTextAsTheData() {
    val direct = { answer: HttpHandler ->
      served(answer) { base ->
        live(fhMap("base", base)).direct(
          fhMap("method", "POST", "path", "thing", "body", fhMap("stream", true)))
      }
    }
    for (text in listOf(stream, "")) {
      val res = direct(reply(200, "$events; charset=utf-8", text))
      assertEquals(true, res["ok"])
      assertEquals(text, res["data"])
      assertEquals(text, res["text"])
      assertFalse("err" in res)
    }
    assertEquals(fhMap("id", "e1"), direct(reply(200, events, "{\"id\": \"e1\"}"))["data"])
    for ((status, type, code) in listOf(Triple(200, "text/html", "response_content_type"),
      Triple(401, events, "request_status"))) {
      val res = direct(reply(status, type, stream))
      val err = res["err"] as SdkError
      assertEquals(listOf(false, code, status), listOf(res["ok"], err.code, err.status))
    }
  }

  @Test
  fun graphql_aFailedRequestGivesTheCodeOfTheKindItsServerNames() {
    for ((first, code, missing) in listOf(
      Triple(fhMap("type", "NOT_FOUND", "message", "No such thing"), "request_notfound", true),
      Triple(fhMap("extensions", fhMap("code", "THROTTLED"), "message", "Too fast"), "request_ratelimit", false),
      Triple(fhMap("message", "No kind"), "request_graphql", false))) {
      val answer = Struct.jsonify(fhMap("data", null, "errors", listOf(first)))
      val res = served(reply(200, "application/json", answer)) { base ->
        live(fhMap("base", base)).graphql("query { a }", null, null)
      }
      val err = res["err"] as SdkError
      assertEquals(listOf(false, code, 200, missing, "ProjectNameSDK: graphql: " + first["message"]),
        listOf(res["ok"], err.code, err.status, err.notFound, err.message))
    }
  }

  // --- an answer that breaks off --------------------------------------------

  // How a connection ends: the headers that say where the body ends, what is
  // sent of it, and whether that is all.
  private class Ending(val more: String, val sent: ByteArray, val whole: Boolean)

  private fun endings(text: String): Map<String, Ending> {
    val data = text.toByteArray()
    fun half(it: ByteArray) = it.copyOf(it.size / 2)
    val chunk = (data.size.toString(16) + "\r\n").toByteArray() + data + "\r\n".toByteArray()
    fun packed(pack: (ByteArrayOutputStream) -> OutputStream): ByteArray =
      ByteArrayOutputStream().also { out -> pack(out).use { it.write(data) } }.toByteArray()
    val gzip = packed(::GZIPOutputStream)
    val deflate = packed(::DeflaterOutputStream)
    val length = "Content-Length: ${data.size}"
    val chunked = "Transfer-Encoding: chunked"
    return linkedMapOf(
      "at its length" to Ending(length, data, true),
      "at its last chunk" to Ending(chunked, chunk + "0\r\n\r\n".toByteArray(), true),
      "with its gzip data" to Ending("Content-Encoding: gzip", gzip, true),
      "with its deflate data" to Ending("Content-Encoding: deflate", deflate, true),
      "short of its length" to Ending(length, half(data), false),
      "between two chunks" to Ending(chunked, chunk, false),
      "inside a chunk" to Ending(chunked, half(chunk), false),
      "inside its gzip data" to Ending("Content-Encoding: gzip", half(gzip), false),
      "inside its deflate data" to Ending("Content-Encoding: deflate", half(deflate), false),
    )
  }

  // What the call gives, handed the base URL of a server that answers so and
  // closes.
  private fun <T> cutOff(type: String, ending: Ending, call: (String) -> T): T =
    ServerSocket(0, 50, InetAddress.getByName("127.0.0.1")).use { server ->
      thread(isDaemon = true) {
        try {
          while (true) {
            server.accept().use { socket ->
              val head = StringBuilder()
              while (!head.endsWith("\r\n\r\n")) head.append(socket.getInputStream().read().toChar())
              val asked = head.substring(0, head.indexOf(" "))
              socket.getOutputStream().write(("HTTP/1.1 200 OK\r\nContent-Type: $type\r\nX-Asked: $asked\r\n${ending.more}" +
                "\r\nConnection: close\r\n\r\n").toByteArray() + ending.sent)
            }
          }
        } catch (e: IOException) {
          // The server is closed.
        }
      }
      call("http://127.0.0.1:" + server.localPort)
    }

  @Test
  fun anAnswerThatBreaksOffIsAnError() {
    val lines = "data: one\n\n".repeat(40)
    val title = "one ".repeat(100)
    val json = fhMap("kind", "json")
    val kinds = listOf(
      listOf("application/json", """{"id": "mock01", "title": "$title"}""", json, fhMap("id", "mock01", "title", title)),
      listOf(events, lines, json, fhMap("\$body", lines)),
      listOf("text/csv", lines, fhMap("kind", "raw", "media", "text/csv"), fhMap("\$body", lines)),
    )
    for ((type, text, response, body) in kinds) {
      for ((form, ending) in endings(text as String)) {
        val at = "$type that ends $form"
        val client = { base: String ->
          live(fhMap("base", base, "feature",
            fhMap("retry", fhMap("active", false), "cache", fhMap("active", false))))
        }
        val result = cutOff(type as String, ending) { base ->
          val sdk = client(base)
          val utility = sdk.getUtility()
          // Only an SDK with an operation that answers a text carries its reader.
          if ("text/csv" == type && utility.codec["raw"] == null) return@cutOff null
          val ctx = plCtx(sdk, utility, null)
          ctx.point = fhMap("response", response)
          ctx.spec = Spec(fhMap("base", base, "path", "a", "method", "GET", "headers", fhMap(), "step", "s"))
          utility.makeRequest(ctx)
          try {
            utility.makeResponse(ctx)
          } catch (e: SdkError) {
            ctx.result!!.err = e
          }
          ctx.result
        } ?: continue
        assertEquals(ending.whole, result.ok, "$at: ${result.err}")
        assertEquals(ending.whole, result.err == null, at)
        if (ending.whole) {
          assertEquals(body, result.body, at)
          continue
        }
        val res = cutOff(type, ending) { base -> client(base).direct(fhMap("path", "a")) }
        assertEquals(false, res["ok"], at)
        assertNotNull(res["err"], at)
      }
    }
  }

  // A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
  @Test
  fun aDirectRequestGoesOutUnderItsOwnMethod() {
    val methods = listOf("HEAD", "OPTIONS", "PURGE")
    val ask = { base: String, method: String ->
      live(fhMap("base", base, "allow", fhMap("method", methods), "feature",
        fhMap("retry", fhMap("active", false), "cache", fhMap("active", false))))
        .direct(fhMap("path", "a", "method", method))
    }
    for (method in methods) {
      val body = if ("HEAD" == method) "" else """{"id":"e1"}"""
      val res = cutOff("application/json", Ending("Content-Length: 11", body.toByteArray(), true)) { base -> ask(base, method) }
      assertEquals(listOf(true, 200, method, if ("" == body) null else fhMap("id", "e1")),
        listOf(res["ok"], res["status"], Struct.getprop(res["headers"], "x-asked"), res["data"]), "$method: ${res["err"]}")
    }
    val res = ask("http://127.0.0.1", "TRACE")
    val err = res["err"] as SdkError
    assertEquals(listOf(false, "spec_method_allow"), listOf(res["ok"], err.code))
    assertTrue(err.message!!.contains("\"HEAD,OPTIONS,PURGE\""), err.message)
  }

  // As a supplied transport's body may.
  @Test
  fun aTextWhoseReadFailsIsAFailedReadOrACancelledCall() {
    val cut = IOException("the connection is gone")
    for (cancel in listOf(false, true)) {
      val client = live(fhMap())
      val signal = CompletableFuture<Any?>()
      val ctx = plCtx(client, client.getUtility(), fhMap("signal", signal))
      val body = object : InputStream() {
        override fun read(): Int {
          if (cancel) signal.cancel(true)
          throw cut
        }
      }
      val err = assertThrows(SdkError::class.java) {
        KOTLINPACKAGE.utility.ResultBody.readText(ctx,
          Response(fhMap("status", 200, "headers", fhMap(), "body", body)))
      }
      assertEquals(if (cancel) "request_aborted" else "response_body_read", fhErrCode(err))
      assertEquals(if (cancel) null else cut, err.cause)
    }
  }

  // --- what a call passes ---------------------------------------------------

  private enum class Level {
    LOW, HIGH { override fun toString() = "high" }
  }

  private data class Home(val street: String)

  private val day = Instant.parse("2026-01-02T03:04:05Z")

  @Test
  fun passed_aValueIsReadAsTheOneJsonHasForIt() {
    val id = UUID.randomUUID()
    val cases = listOf(day to "2026-01-02T03:04:05Z", Date.from(day) to "2026-01-02T03:04:05Z",
      LocalDate.of(2026, 1, 2) to "2026-01-02", LocalDateTime.of(2026, 1, 2, 3, 0) to "2026-01-02T03:00:00",
      day.atZone(ZoneId.of("Asia/Tokyo")) to "2026-01-02T12:04:05+09:00", Year.of(2026) to 2026,
      90.seconds to "PT1M30S", id to id.toString(), Level.LOW to "LOW", Level.HIGH to "high", 'c' to "c",
      StringBuilder("text") to "text", intArrayOf(1, 2) to listOf(1, 2), arrayOf("a") to listOf("a"),
      setOf(day) to listOf("2026-01-02T03:04:05Z"), sequenceOf(1, 2) to listOf(1, 2), ("a" to 1) to listOf("a", 1),
      Triple("a", 1, null) to listOf("a", 1, null), 5u to 5L, ULong.MAX_VALUE to BigInteger("18446744073709551615"),
      Optional.of(Level.HIGH) to "high", Optional.empty<Any>() to null,
      mapOf(Level.HIGH to OptionalInt.of(1)) to fhMap("high", 1),
      PlEntity("e", mutableListOf(fhMap("at", day))) to fhMap("at", "2026-01-02T03:04:05Z"))
    for ((value, wanted) in cases) {
      assertEquals(wanted, plain(value), value.toString())
      assertEquals(fhMap("deep", listOf(wanted, null)), plain(fhMap("deep", listOf(value, null))),
        "within a list in a map")
    }
  }

  @Test
  fun passed_aValueThatNeedsNoChangeBytesAndAStreamStayTheSameObject() {
    val bytes = byteArrayOf(1)
    val given = fhMap("a", 1, "b", listOf(fhMap("c", 2.5)), "bytes", bytes, "stream", bytes.inputStream(), "none", null)
    assertSame(given, plain(given))
    val changed = plain(fhMap("bytes", bytes, "at", day)) as Map<String, Any?>
    assertSame(bytes, changed["bytes"])
    assertEquals("2026-01-02T03:04:05Z", changed["at"])
  }

  @Test
  fun passed_anOperationReadsItsMatchAndItsDataSo() {
    val client = plClient(null)
    val ctx = client.getUtility().makeContext(fhMap("opname", "update",
      "reqdata", fhMap("due", day), "reqmatch", fhMap("id", Level.HIGH)), client.getRootCtx())
    assertEquals(fhMap("due", "2026-01-02T03:04:05Z"), ctx.reqdata)
    assertEquals(fhMap("id", "high"), ctx.reqmatch)
  }

  // The body a request goes out with, or the error's code and message.
  private fun sentBody(body: Any?, point: MutableMap<String, Any?>? = null): Any? {
    val client = plClient(null)
    val utility = client.getUtility()
    val ctx = plCtx(client, utility, null)
    ctx.point = point ?: ctx.point
    ctx.spec = Spec(fhMap("base", "http://h", "path", "a", "method", "POST",
      "headers", fhMap("content-type", "application/json"), "body", body))
    return try {
      utility.makeFetchDef(ctx)["body"]
    } catch (err: SdkError) {
      err.code + " " + err.message
    }
  }

  @Test
  fun passed_aBodyOfThemIsWrittenAsJsonAndATextGoesAsItIs() {
    for ((body, wanted) in listOf(
      fhMap("at", day, "nums", doubleArrayOf(1.0, 0.5)) to """{"at":"2026-01-02T03:04:05Z","nums":[1,0.5]}""",
      setOf(5) to "[5]", 5 to "5", false to "false", "a=1" to "a=1", StringBuilder("a=1") to "a=1")) {
      assertEquals(wanted, sentBody(body))
    }
  }

  @Test
  fun passed_aBodyWithAValueJsonHasNoFormForIsRefusedAndTheErrorNamesThePlace() {
    val loop = fhMap("n", 1)
    loop["self"] = loop
    for ((body, wanted) in listOf(
      fhMap("items", listOf(fhMap("v", Home("s")))) to "the value of \"items.0.v\" has no JSON form (" + Home::class.java.typeName + ")",
      fhMap("file", byteArrayOf(1)) to "the value of \"file\" has no JSON form (byte[])",
      loop to "the value of \"self\" has no JSON form (a circular reference)")) {
      val said = sentBody(body).toString()
      assertTrue(said.startsWith("request_body_encode ") && said.contains("request body: $wanted"), said)
    }
  }

  // Maps that each hold all of them.
  private fun linked(): MutableMap<String, Any?> {
    val all = List(40) { fhMap() }
    all.forEach { it["near"] = all.toMutableList() }
    return all[0]
  }

  @Test
  fun passed_eachOfManyMapsThatHoldEachOtherIsReadOnce() {
    val wanted = "the value of \"near.0\" has no JSON form (a circular reference)"
    val start = System.nanoTime()
    val said = sentBody(linked()).toString()
    assertTrue(said.contains(wanted), said)
    // The second body of each operation is one that a hook sets.
    for ((op, set) in listOf("create", "update", "patch").flatMap { listOf(it to false, it to true) }) {
      val driven = Driven("`body.items`")
      driven.hook = { hooked, name -> if (set && "PreRequest" == name) hooked.spec!!.body = linked() }
      try {
        assertSame(null, driven.run(op, if (set) fhMap() else linked()), "$op sent it")
      } catch (err: RuntimeException) {
        assertEquals("request_body_encode", fhErrCode(err), op)
        assertTrue(err.message!!.contains(wanted), "$op: ${err.message}")
      }
    }
    assertTrue(System.nanoTime() - start < 5_000_000_000L)
  }

  @Test
  fun passed_whatAHookSetsIsReadAsWhatACallPasses() {
    val at = "2026-01-02T03:04:05Z"
    val text = "2026-01-02T03%3A04%3A05Z"
    for ((place, wanted) in mapOf("reqdata" to "{\"v\":\"$at\",\"w\":[1,2]}", "reqmatch" to "?v=$text&w=1&w=2",
      "query" to "?v=$text&w=1&w=2", "params" to "/$text/1,2", "headers" to " $at 1,2",
      "args" to " $at null w=1; w=2",
      // The SDK's own transport writes the text of these.
      "spec headers" to "")) {
      val op = if ("reqdata" == place) "create" else "load"
      val stage = if (place in listOf("query", "params", "spec headers")) "PreRequest" else "PreSpec"
      val held = fhMap("v", Instant.parse(at), "w", intArrayOf(1, 2))
      val driven = Driven("`body.items`")
      driven.hook = { hooked, name ->
        if (stage == name) {
          when (place) {
            "reqdata" -> hooked.reqdata = held.toMutableMap()
            "reqmatch" -> hooked.reqmatch = held.toMutableMap()
            "headers" -> hooked.ctrl.headers = held.toMutableMap()
            "args" -> {
              hooked.point!!["args"] = fhMap("header", listOf(fhMap("name", "v")), "cookie", listOf(fhMap("name", "w")))
              hooked.reqmatch = held.toMutableMap()
            }
            "query" -> hooked.spec!!.query = held.toMutableMap()
            "spec headers" -> hooked.spec!!.headers = held.toMutableMap()
            else -> {
              hooked.spec!!.params = held.toMutableMap()
              hooked.spec!!.path += "/{v}/{w}"
            }
          }
        }
      }
      if (null == driven.run(op, fhMap())) continue
      val headers = driven.asked["headers"] as Map<*, *>
      val sent = "${driven.asked["url"]} ${driven.asked["body"]} ${headers["v"]} ${headers["w"]} ${headers["cookie"]}"
      assertTrue(sent.contains(wanted), "$place: $sent")

      held["v"] = linked()
      val start = System.nanoTime()
      val said = assertThrows(SdkError::class.java) {
        driven.run(op, fhMap(), fhMap("explain", fhMap("on", true)))
      }.message!!
      val lacks = if ("reqdata" == place) "JSON form" else "text"
      assertTrue(said.contains("\"v.near.0\" has no $lacks (a circular reference)"), "$place: $said")
      assertTrue(System.nanoTime() - start < 5_000_000_000L, place)
    }
  }

  @Test
  fun passed_aWholeBodyJsonHasNoFormForIsTheTransportsToSend() {
    val body = HttpRequest.BodyPublishers.ofString("a=1")
    assertSame(body, sentBody(body))
    val declared = sentBody(body, fhMap("body", fhMap("kind", "json"))).toString()
    assertTrue(declared.startsWith("request_body_encode "), declared)
    val res = live(fhMap("base", "http://127.0.0.1:1")).direct(fhMap("path", "a", "method", "POST", "body", body))
    assertEquals("request_body_encode", fhErrCode(res["err"] as RuntimeException))
  }

  // What a direct call sends, its method, URL and one header, or the error's code.
  private fun asked(args: MutableMap<String, Any?>, sdkopts: Map<String, Any?> = fhMap()): Any? {
    val out = mutableListOf<Any?>()
    val fetch = BiFunction<String, MutableMap<String, Any?>, Any?> { url, fetchdef ->
      out.addAll(listOf(fetchdef["method"], url, Struct.getprop(fetchdef["headers"], "x-a", null)))
      fhResponse(200, fhMap(), null)
    }
    val res = live(fhMap("system", fhMap("fetch", fetch),
      "feature", fhMap("cache", fhMap("active", false))) + sdkopts).direct(args)
    return if (res["err"] == null) out else fhErrCode(res["err"] as RuntimeException)
  }

  @Test
  fun passed_aDirectCallTakesItsArgumentsInAnyFormThatHoldsNames() {
    val wanted = asked(fhMap("path", "x/{id}", "method", "POST", "headers", fhMap("x-a", "one"),
      "query", fhMap("q", listOf(1, 2)), "params", fhMap("id", 7))) as List<Any?>
    assertTrue(wanted[1].toString().endsWith("x/7?q=1&q=2") && "one" == wanted[2], wanted.toString())
    for ((headers, query, params) in listOf(
      Triple(HttpHeaders.of(mapOf("x-a" to listOf("one"))) { _, _ -> true }, listOf("q" to 1, "q" to 2), listOf("id" to 7)),
      Triple(arrayOf("x-a" to "one"), "q=1&q=2", mapOf("id" to 7L)),
      Triple(java.util.Map.of("x-a", "one"), "?q=1&q=2", fhMap("id", "7")))) {
      val args = fhMap("path", "x/{id}", "method", "POST", "query", query, "params", params)
      assertEquals(wanted, asked((args + ("headers" to headers)).toMutableMap()))
      assertEquals(wanted, asked((args + ("ctrl" to fhMap("headers", headers))).toMutableMap()))
    }
    val once = listOf("q" to 1, "q" to 2).iterator().asSequence()
    assertEquals("x?q=1&q=2", (asked(fhMap("path", "x", "query", once)) as List<Any?>)[1].toString().substringAfterLast("/"))
  }

  @Test
  fun passed_aQueryGivenAsTextFollowsTheOneInThePath() {
    val url = (asked(fhMap("path", "x?z=0#end", "query", "q=1")) as List<Any?>)[1].toString()
    assertEquals("?z=0&q=1#end", "?" + url.substringAfter("?"))
  }

  @Test
  fun passed_aDirectCallReadsANullArgumentAsOneNotGiven() {
    val given = asked(fhMap("path", null, "method", null, "headers", null, "query", null, "params", null, "body", null))
    assertEquals(asked(fhMap()), given)
  }

  @Test
  fun passed_aNullInAListOrAMapOfTheQueryGoesOutEmptyAndANullAloneIsNotSent() {
    val query = fhMap("m", fhMap("a", 1, "b", null), "q", listOf("a", null, "b"), "z", null)
    val url = (asked(fhMap("path", "x", "query", query)) as List<Any?>)[1].toString()
    assertTrue(url.endsWith("x?a=1&b=&q=a&q=&q=b"), url)
  }

  @Test
  fun passed_aListOrAMapInAPathGoesOutInTheSimpleStyleAndAnEmptyOneFillsNothing() {
    for ((id, wanted) in listOf(listOf("a", "b c") to "a,b%20c", intArrayOf(1, 2) to "1,2",
      fhMap("r", 1, "g", true, "n", null) to "g,true,r,1", "a,b" to "a%2Cb")) {
      val sent = asked(fhMap("path", "x/{id}", "params", fhMap("id", id))).toString()
      assertTrue(sent.contains("x/$wanted"), sent)
    }
    assertEquals("url_param_missing", asked(fhMap("path", "x/{id}", "params", fhMap("id", listOf<Any?>()))))
  }

  @Test
  fun passed_aHeaderGoesOutAsTextWhateverTheCallGives() {
    for ((value, wanted) in listOf(5 to "5", 2.5 to "2.5", false to "false", listOf("a", 1) to "a,1",
      fhMap("a", 1) to "a,1", day to "2026-01-02T03:04:05Z")) {
      assertEquals(wanted, (asked(fhMap("path", "x", "headers", fhMap("x-a", value))) as List<Any?>)[2])
    }
    val client = plClient(null)
    val ctx = plCtx(client, client.getUtility(), null)
    ctx.ctrl.headers = fhMap("Cookie", listOf("a=1", "b=2"))
    ctx.reqmatch = fhMap("tags", listOf("a", "b"))
    ctx.point = fhMap("args", fhMap("header", listOf(fhMap("name", "tags", "orig", "X-Tags", "kind", "header"))))
    val headers = client.getUtility().prepareHeaders(ctx)
    assertEquals(listOf("a=1; b=2", "a,b"), listOf(headers["Cookie"], headers["x-tags"]))
  }

  // Ids of a program's own types, of which JSON has a form for the first.
  @JvmRecord
  data class Id(val value: String) {
    override fun toString() = value
  }

  private class Key(val value: String) {
    override fun toString() = value
  }

  @Test
  fun passed_aValueWithATextOfItsOwnIsThatTextInAUrlAndAHeaderButNotInABody() {
    for (id in listOf(Id("a 1"), Key("a 1"))) {
      val sent = asked(fhMap("path", "x/{id}", "params", fhMap("id", id), "query", fhMap("q", id),
        "headers", fhMap("x-a", id))) as List<Any?>
      assertTrue(sent[1].toString().endsWith("x/a%201?q=a%201"), sent.toString())
      assertEquals("a 1", sent[2])
    }
    assertEquals("""{"v":{"value":"a 1"}}""", sentBody(fhMap("v", Id("a 1"))))
    assertTrue(sentBody(fhMap("v", Key("a 1"))).toString().contains("the value of \"v\" has no JSON form"))
    assertEquals("q=a%201", cookies(Id("a 1")))
    for (id in listOf(Id("r2"), Key("r2"))) {
      assertEquals(listOf("r2,2?q=r2&q=2", "r2,2", "q=r2; q=2"), sentIn(listOf(id, 2)))
      assertEquals(listOf("a,r2?a=r2", "a,r2", "a=r2"), sentIn(fhMap("a", id)))
    }
  }

  // The cookie header of a call that gives one cookie argument.
  private fun cookies(value: Any?): Any? {
    val client = plClient(null)
    val ctx = plCtx(client, client.getUtility(), null)
    ctx.reqmatch = fhMap("q", value)
    ctx.point = fhMap("args", fhMap("cookie", listOf(fhMap("name", "q", "orig", "q", "kind", "cookie"))))
    return client.getUtility().prepareHeaders(ctx)["cookie"]
  }

  // What a value goes out as: in the path and a query, a header and a cookie.
  private fun sentIn(value: Any?): List<Any?> {
    val sent = asked(fhMap("path", "x/{id}", "params", fhMap("id", value), "query", fhMap("q", value),
      "headers", fhMap("x-a", value))) as List<Any?>
    return listOf(sent[1].toString().substringAfterLast("x/"), sent[2], cookies(value))
  }

  @Test
  fun passed_aListOrAMapInsideAnotherGoesOutAsItsJsonText() {
    val held = """{"t":"a\"b, c","n":null,"d":"2026-01-02T03:04:05Z"}"""
    for ((value, items, named) in listOf(
      Triple(fhMap("a", fhMap("b", 1)), listOf("a", """{"b":1}"""), listOf("a" to """{"b":1}""")),
      Triple(listOf(fhMap("a", 1), 2), listOf("""{"a":1}""", "2"), listOf("q" to """{"a":1}""", "q" to "2")),
      Triple(arrayOf(intArrayOf(1, 2), intArrayOf(3)), listOf("[1,2]", "[3]"), listOf("q" to "[1,2]", "q" to "[3]")),
      Triple(fhMap("a", listOf(1, 2.5)), listOf("a", "[1,2.5]"), listOf("a" to "[1,2.5]")),
      Triple(listOf(listOf<Any?>(), fhMap()), listOf("[]", "{}"), listOf("q" to "[]", "q" to "{}")),
      Triple(listOf(fhMap("t", "a\"b, c", "n", null, "d", day)), listOf(held), listOf("q" to held)),
      Triple(fhMap("a", listOf(1 to 2, Id("r"))), listOf("a", """[[1,2],{"value":"r"}]"""),
        listOf("a" to """[[1,2],{"value":"r"}]""")))) {
      val pairs = named.map { (name, text) -> name + "=" + Struct.escurl(text) }
      assertEquals(listOf(items.joinToString(",") { Struct.escurl(it) } + "?" + pairs.joinToString("&"),
        items.joinToString(","), pairs.joinToString("; ")), sentIn(value))
    }
  }

  // The query of a request whose one argument is declared so, or the refusal.
  private fun queryOf(value: Any?, style: Any?, explode: Any? = null): String {
    val client = plClient(null)
    val ctx = plCtx(client, client.getUtility(), null)
    ctx.point = fhMap("args", fhMap("query",
      listOf(fhMap("name", "q", "orig", "q", "style", style, "explode", explode))))
    ctx.spec = Spec(fhMap("base", "http://h", "path", "a", "query", fhMap("q", value)))
    return try {
      client.getUtility().makeFetchDef(ctx)["url"].toString().substringAfter("?")
    } catch (err: SdkError) {
      refusal(err)
    }
  }

  @Test
  fun passed_aListOrAMapInsideAnotherUnderEachStyleOfAQuery() {
    val one = Struct.escurl("""{"b":1}""")
    val two = Struct.escurl("[1,2]")
    val names = fhMap("a", fhMap("b", 1), "c", listOf(1, 2))
    val list = listOf(fhMap("b", 1), listOf(1, 2), 3)
    for ((query, wanted) in listOf(fhMap("q", names) to "a=$one&c=$two",
      fhMap("q", names, "style", "form", "explode", false) to "q=a,$one,c,$two",
      fhMap("q", list, "style", "form", "explode", false) to "q=$one,$two,3",
      fhMap("q", list, "style", "spaceDelimited", "explode", false) to "q=$one%20$two%203",
      fhMap("q", list, "style", "pipeDelimited", "explode", false) to "q=$one%7C$two%7C3",
      fhMap("q", list, "style", "tabDelimited", "explode", false) to "q=$one%09$two%093")) {
      assertEquals(wanted, queryOf(query["q"], query["style"], query["explode"]), "${query["style"]}")
    }
  }

  @Test
  fun passed_underDeepObjectAListOfPlainValuesInAMapIsItsItems() {
    for ((value, text) in listOf(intArrayOf(500, 1000) to "500,1000", setOf("Brand", "a, b") to "Brand,a, b",
      listOf(1, null, true) to "1,true", listOf(Id("r 1"), day) to "r 1,2026-01-02T03:04:05Z", null to "")) {
      assertEquals("q%5Ba%5D=" + Struct.escurl(text) + "&q%5Bz%5D=1", queryOf(fhMap("a", value, "z", 1), "deepObject"))
    }
    for (none in listOf(listOf<Any?>(), listOf(null))) {
      assertEquals("q%5Bz%5D=1", queryOf(fhMap("a", none, "z", 1), "deepObject"))
    }
    assertEquals(noText("q.a.1", "java.lang.Object"), queryOf(fhMap("a", listOf(1, Any())), "deepObject"))
  }

  // What has no text, with where in it that is and what the error calls it.
  private fun withoutText(client: ProjectNameSDK): List<Triple<Any, String, String>> {
    val loop = fhMap("n", 1)
    loop["self"] = loop
    val ring = mutableListOf<Any?>(1)
    ring.add(ring)
    val call = { 1 }
    val named = String::length
    val stream = byteArrayOf(1).inputStream()
    val source = client.binary.bytes(byteArrayOf(1))
    return listOf(Triple(call, "", call), Triple(named, "", named), Triple(Any(), "", Any()),
      Triple(byteArrayOf(1), "", byteArrayOf()), Triple(stream, "", stream), Triple(source, "", source),
      Triple(loop, ".self", "a circular reference"), Triple(ring, ".1", "a circular reference"),
      Triple(listOf(loop), ".0.self", "a circular reference"), Triple(listOf(1, call), ".1", call),
      Triple(setOf(call), ".0", call), Triple(Optional.of(call), "", call), Triple(fhMap("a", Any()), ".a", Any()),
      Triple(fhMap("a", listOf(fhMap("b", Home("s")))), ".a.0.b", Home("s")),
      Triple(listOf(listOf(Key("a"))), ".0.0", Key("a")), Triple(listOf(fhMap("k", source)), ".0.k", source))
      .map { (value, at, kind) -> Triple(value, at, kind as? String ?: kind.javaClass.typeName) }
  }

  private fun noText(at: String, kind: String) = "request_param_encode the value of \"$at\" has no text ($kind)"

  private fun refusal(err: Any?): String =
    fhErrCode(err as RuntimeException) + " the value of " + err.message!!.substringAfter("the value of ")

  @Test
  fun passed_aRawRequestRefusesAValueWithoutAText() {
    val driven = Driven("`body.items`")
    for ((value, at, kind) in withoutText(driven.client)) {
      for (args in listOf(fhMap("path", "x/{v}", "params", fhMap("v", value)),
        fhMap("path", "x", "query", fhMap("q", 1, "v", value)), fhMap("path", "x", "headers", fhMap("v", value)),
        fhMap("path", "x", "ctrl", fhMap("headers", fhMap("v", value))))) {
        val res = driven.client.direct(args)
        assertEquals(false, res["ok"], "$at $kind")
        assertEquals(noText("v$at", kind), refusal(res["err"]), "${args.keys}")
        assertEquals(noText("v$at", kind), refusal(assertThrows(SdkError::class.java) { driven.client.prepare(args) }))
      }
    }
    assertEquals(listOf<Any?>(), driven.sent)
  }

  @Test
  fun passed_anOperationRefusesAValueWithoutATextByTheNameItsCallGivesIt() {
    for (op in single.keys) {
      val driven = Driven("`body.items`")
      val byId = { hooked: Context, name: String ->
        if ("PrePoint" == name) {
          fun declared(arg: String) = listOf(fhMap("name", arg, "orig", "X-$arg"))
          (hooked.out["point"] as MutableMap<String, Any?>).putAll(fhMap("parts", listOf("a", "{id}"),
            "args", fhMap("params", listOf(fhMap("name", "id", "orig", "id", "reqd", true)),
              "query", declared("filter"), "header", declared("trace"), "cookie", declared("sid"))))
        }
      }
      driven.hook = byId
      val ent = driven.run(op, fhMap("id", "i1")) ?: continue
      driven.sent.clear()
      for ((value, at, kind) in withoutText(driven.client)) {
        fun raised(args: MutableMap<String, Any?>, headers: Any? = null, held: Entity = ent.make()): String =
          refusal(assertThrows(SdkError::class.java, { driven.call(held, op, args, fhMap("headers", headers)) }, op))
        for (name in listOf("id", "filter", "trace", "sid")) {
          // A source given as an argument is refused earlier, as one in any field that is not binary.
          val said = raised(fhMap("id", "i1", name, value))
          assertTrue(said == noText(name + at, kind) || said.startsWith("binary_source_refused "), said)
        }
        assertEquals(noText("x-a$at", kind), raised(fhMap("id", "i1"), fhMap("x-a", value)), op)
        for (place in listOf("params", "query", "headers")) {
          driven.hook = { hooked, name ->
            byId(hooked, name)
            if ("PreRequest" == name) {
              val spec = hooked.spec!!
              mapOf("params" to spec.params, "query" to spec.query, "headers" to spec.headers)[place]!!["v"] = value
            }
          }
          assertEquals(noText("v$at", kind), raised(fhMap("id", "i1")), "$op $place")
          driven.hook = byId
        }
        val held = ent.make()
        held.match(fhMap("id", value))
        assertTrue(held.match() is Map<*, *>, "the match reads back")
        val said = raised(fhMap(), null, held)
        assertTrue(said == noText("id$at", kind) || said.startsWith("binary_source_refused "), said)
      }
      assertEquals(listOf<Any?>(), driven.sent, op)
    }
  }

  @Test
  fun passed_testModeRefusesItTooAndRetryDoesNotRepeatIt() {
    val waits = mutableListOf<Int>()
    val driven = Driven("`body.items`", on = fhMap("test", fhMap("active", true),
      "cache", fhMap("active", fhHasFeature("cache")), "retry", fhMap("active", fhHasFeature("retry"),
        "sleep", IntConsumer { waits.add(it) })))
    for (op in listOf("load", "remove")) {
      try {
        assertSame(null, driven.run(op, fhMap("q", Any())), "$op was answered")
      } catch (err: SdkError) {
        assertEquals(noText("q", "java.lang.Object"), refusal(err), op)
      }
    }
    assertEquals(listOf<Int>(), waits)
  }

  // The record of a form or a multipart body that holds one field, or the
  // error's code and message. The definition declares the field named file binary.
  private fun record(kind: String, name: String, value: Any?, style: String? = null): String {
    val client = plClient(null)
    val ctx = plCtx(client, client.getUtility(), null)
    ctx.op = Operation(fhMap("name", "create", "input", "data"))
    ctx.point = fhMap("transform", fhMap("req", "`reqdata`"), "body", fhMap("kind", kind,
      "fields", listOf(fhMap("name", name, "binary", "file" == name, "style", style))))
    ctx.reqdata = fhMap(name, value)
    ctx.spec = Spec(fhMap("headers", fhMap()))
    return try {
      val body = client.getUtility().prepareBody(ctx)
      if (body is ByteArray) String(body, Charsets.UTF_8) else body.toString()
    } catch (err: SdkError) {
      err.code + " " + err.message
    }
  }

  // Pairs with each name and value escaped.
  private fun escaped(pairs: String, escape: (String) -> String): String =
    pairs.replace(Regex("[^=&]+")) { escape(it.value) }

  @Test
  fun passed_underDeepObjectAListOrAMapGoesOutInBrackets() {
    val client = plClient(null)
    val kinds = listOf("form", "multipart").filter { it in client.getUtility().codec }
    // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
    for ((value, sent, asked) in listOf(Triple("x y", "q=x y", null),
      Triple(fhMap("b", 1, "c d", "x y"), "q[b]=1&q[c d]=x y", null),
      Triple(fhMap("b", fhMap("d", fhMap("e", true), "c", 2)), "q[b][d][e]=true&q[b][c]=2", null),
      Triple(listOf("x y", 2, false), "q[]=x y&q[]=2&q[]=false", null), Triple(1 to 2, "q[]=1&q[]=2", null),
      Triple(listOf(fhMap("b", "p", "c", 2), fhMap("b", "r")), "q[0][b]=p&q[0][c]=2&q[1][b]=r", null),
      Triple(listOf(1, fhMap("b", 2), "c"), "q[0]=1&q[1][b]=2&q[2]=c", null),
      Triple(listOf(listOf(1, 2), listOf(3)), "q[0][]=1&q[0][]=2&q[1][]=3", null),
      Triple(fhMap("b", listOf(1, "x y")), "q[b][]=1&q[b][]=x y", "q[b]=1,x y"),
      Triple(fhMap("b", fhMap("c", listOf(1, 2))), "q[b][c][]=1&q[b][c][]=2", null),
      Triple(fhMap("b", listOf(fhMap("c", 1, "d", listOf(2, 3)), 4)),
        "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4", null),
      Triple(fhMap("b", listOf(listOf(1), 2)), "q[b][0][]=1&q[b][1]=2", null), Triple(listOf(null, 1), "q[]=1", null),
      Triple(listOf(null, fhMap("b", 1, "c", null)), "q[1][b]=1", null),
      Triple(fhMap("b", null, "c", fhMap("d", null), "e", listOf(null)), "", "q[b]="),
      Triple(fhMap(), "", null), Triple(listOf<Any?>(), "", null),
      Triple(fhMap("b", fhMap(), "c", listOf<Any?>(), "d", listOf(fhMap())), "", null),
      Triple(fhMap("b", "", "c", listOf("")), "q[b]=&q[c][]=", "q[b]=&q[c]="),
      Triple(fhMap("b", day, "c", listOf(fhMap("d", 9007199254740993L))), "q[b]=$day&q[c][0][d]=9007199254740993", null),
      Triple(fhMap("b", Id("5"), "c", listOf(Id("6"), fhMap("d", Id("7")))),
        "q[b][value]=5&q[c][0][value]=6&q[c][1][d][value]=7", "q[b]=5&q[c][0]=6&q[c][1][d]=7"))) {
      for (explode in listOf(null, false)) {
        val want = escaped(asked ?: sent) { Struct.escurl(it) }
        assertEquals(want.ifEmpty { "http://h/a" }, queryOf(value, "deepObject", explode), "$value")
      }
      for (kind in kinds) {
        val said = record(kind, "q", value, "deepObject")
        val edge = said.substringBefore("\r\n").removeSuffix("--")
        val want = if ("form" == kind) escaped(sent) { java.net.URLEncoder.encode(it, "UTF-8") }
          else sent.split("&").filter { it.isNotEmpty() }.joinToString("") { pair ->
            edge + "\r\nContent-Disposition: form-data; name=\"" + pair.substringBefore("=") + "\"\r\n\r\n" +
              pair.substringAfter("=") + "\r\n"
          } + edge + "--\r\n"
        assertEquals(want, said, "$value")
      }
    }

    val deep = listOf(fhMap("b", Any()))
    assertEquals(noText("q.a.0.b", "java.lang.Object"), queryOf(fhMap("a", deep), "deepObject"))
    val source = client.binary.bytes(byteArrayOf(1))
    for (kind in kinds) {
      for ((at, value, type) in listOf(Triple("q.0.b", deep, "java.lang.Object"),
        Triple("file.b", fhMap("b", source), source.javaClass.typeName))) {
        val said = record(kind, at.substringBefore("."), value, "deepObject")
        assertTrue(said.startsWith("request_body_encode ") &&
          said.endsWith("request body: the value of \"$at\" has no JSON form ($type)"), said)
      }
    }
  }

  @Test
  fun passed_aFormFieldWithoutAJsonFormIsRefused() {
    Assumptions.assumeTrue("form" in plClient(null).getUtility().codec, "this SDK sends no form")
    assertEquals("v=%7B%22a%22%3A%7B%22value%22%3A%22r%22%7D%7D&v=%5B%22a%22%2C2%5D&v=b&v=5",
      record("form", "v", listOf(fhMap("a", Id("r")), listOf("a", 2), "b", 5)))
    val loop = fhMap("n", 1)
    loop["self"] = loop
    for ((value, at, kind) in listOf(Triple(Any(), "", "java.lang.Object"), Triple(loop, ".self", "a circular reference"),
      Triple(listOf(1, Key("a")), ".1", Key("a").javaClass.typeName), Triple({ 1 }, "", null),
      Triple(fhMap("at", listOf(byteArrayOf(1))), ".at.0", "byte[]"),
      Triple(byteArrayOf(1).inputStream(), "", "java.io.ByteArrayInputStream"))) {
      val said = record("form", "v", value)
      assertTrue(said.startsWith("request_body_encode ") && said.endsWith(
        "request body: the value of \"v$at\" has no JSON form (${kind ?: value.javaClass.typeName})"), said)
    }
  }

  @Test
  fun passed_aFileOfAMultipartIsTakenOrRefusedAsAWholeBodyIs() {
    val client = plClient(null)
    Assumptions.assumeTrue("multipart" in client.getUtility().codec, "this SDK sends no multipart")
    val text = "hi".toByteArray()
    for ((value, wanted) in listOf("hi" to listOf("hi"), StringBuilder("hi") to listOf("hi"), text to listOf("hi"),
      ByteBuffer.wrap(text) to listOf("hi"), client.binary.bytes(text) to listOf("hi"), 7 to listOf("7"),
      2.5 to listOf("2.5"), true to listOf("true"), fhMap("a", listOf(1)) to listOf("""{"a":[1]}"""),
      Id("r") to listOf("""{"value":"r"}"""), day to listOf("2026-01-02T03:04:05Z"),
      listOf("a", null, 2) to listOf("a", "2"))) {
      val parts = record("multipart", "file", value).split("\r\n--").map { it.split("\r\n\r\n", limit = 2) }
      assertEquals(wanted, parts.filter { 2 == it.size }.map { it[1] }, value.javaClass.typeName)
    }
    for (value in listOf("x".reader(), text.inputStream(), listOf("a", "x".reader()))) {
      val said = record("multipart", "file", value)
      assertTrue(said.startsWith("binary_feature_inactive ") && said.endsWith("The multipart field \"file\" holds a " +
        "stream, which needs the binary feature: pass bytes or a source."), said)
    }
    val path = Path.of("a.txt")
    for ((value, at, held) in listOf(Triple(path.toFile(), "", path.toFile()), Triple(path, "", path),
      Triple(Key("a"), "", Key("a")), Triple(Home("s"), "", Home("s")), Triple(listOf("a", Any()), ".1", Any()),
      Triple(fhMap("of", "x".reader()), ".of", "x".reader()))) {
      val said = record("multipart", "file", value)
      assertTrue(said.startsWith("request_body_encode ") && said.endsWith(
        "request body: the value of \"file$at\" has no JSON form (${held.javaClass.typeName})"), said)
    }
  }

  @Test
  fun passed_anOperationPutsThatTextInItsPathAndWhatARecordHoldsInItsBody() {
    for (op in single.keys) {
      val driven = Driven("`body.items`")
      driven.hook = { hooked, name ->
        if ("PrePoint" == name) {
          (hooked.out["point"] as MutableMap<String, Any?>).putAll(fhMap("parts", listOf("a", "{id}"),
            "args", fhMap("params", listOf(fhMap("name", "id", "orig", "id", "reqd", true)))))
        }
      }
      val ent = driven.run(op, fhMap("id", Id("r1"), "n", Id("n1"))) ?: continue
      val writes = op in listOf("create", "update", "patch")
      assertEquals("http://h/a/r1" + (if (writes) "" else "?n=n1"), driven.asked["url"], op)
      assertEquals(if (writes) """{"id":{"value":"r1"},"n":{"value":"n1"}}""" else null, driven.asked["body"], op)
      for (id in listOf(Id("r2"), Key("r3"))) {
        ent.match(fhMap("id", id))
        driven.call(ent, op, fhMap())
        assertEquals("http://h/a/$id", driven.asked["url"], "$op with the entity's own match")
      }
    }
  }

  @Test
  fun passed_aGraphqlArgumentIsThatTextAndAnInputObjectHoldsWhatARecordDoes() {
    val client = plClient(null)
    val ctx = plCtx(client, client.getUtility(), null)
    ctx.op = Operation(fhMap("name", "update", "input", "data"))
    ctx.point = fhMap("args", fhMap("params", listOf(fhMap("name", "id"), fhMap("name", "line"))),
      "graphql", fhMap("doc", "doc", "vars", listOf(fhMap("name", "noteId", "from", "id"),
        fhMap("name", "line", "from", "line", "json", true), fhMap("name", "input", "from", ""))))
    val line = Id("n1")
    for (id in listOf(Id("r2"), Key("r2"))) {
      ctx.reqdata = fhMap("id", id, "line", line, "n", line)
      assertEquals(fhMap("query", "doc", "variables", fhMap("noteId", "r2", "line", line, "input", fhMap("n", line))),
        client.getUtility().graphqlBody(ctx))
    }
  }

  @Test
  fun passed_aGraphqlVariableIsTheCallsElseTheEntitysAndElseLeftOut() {
    val client = plClient(null)
    val ctx = plCtx(client, client.getUtility(), null)
    ctx.op = Operation(fhMap("name", "update", "input", "data"))
    val named = listOf("id", "after").map { fhMap("name", it, "from", it) }
    ctx.point = fhMap("args", fhMap("params", named), "graphql", fhMap("doc", "doc",
      "vars", named + fhMap("name", "input", "from", "")))
    ctx.reqdata = fhMap("title", "T")
    ctx.data = fhMap("id", "i1", "title", "S")
    assertEquals(fhMap("query", "doc", "variables", fhMap("id", "i1", "input", fhMap("title", "T"))),
      client.getUtility().graphqlBody(ctx))
  }

  @Test
  fun passed_testModeFindsTheRecordSuchAnIdNames() {
    val plain = ProjectNameSDK.testSDK(null, null)
    val name = plEntities(plain).map { it.name }.firstOrNull { name ->
      val points = Struct.getpath(plain.getRootCtx().config, listOf("entity", name, "op", "load", "points"))
      val point = Struct.getelem(points, 0, null)
      val args = Struct.getprop(point, "args", null)
      1 == Struct.size(points) && 1 == Struct.size(Struct.getprop(args, "params", null)) &&
        "id" == Struct.getpath(args, "params.0.name") && null == Struct.getprop(args, "query", null) &&
        null == Struct.getprop(Struct.getprop(point, "select", null), "\$action", null) &&
        "raw" != Struct.getpath(point, "response.kind")
    }
    Assumptions.assumeTrue(name != null, "this SDK has no record loaded by its id alone")
    val client = ProjectNameSDK.testSDK(
      fhMap("entity", fhMap(name!!, fhMap("r1", fhMap("id", "r1"), "r2", fhMap("id", "r2")))), null)
    val held = plEntities(client).first { name == it.name } as SdkEntity
    for (id in listOf(Id("r2"), Key("r2"))) {
      val found = (held.load(fhMap("id", id), null) as Entity).data() as Map<String, Any?>
      assertEquals("r2", found["id"])
    }
  }

  // A double holds 2^53 and the number after it as one.
  @Test
  fun passed_aNumberGoesOutAsJavaScriptWritesIt() {
    for ((value, wanted) in listOf(12345678.9 to "12345678.9", 0.0005 to "0.0005", 0.00005 to "0.00005",
      0.000001 to "0.000001", 0.0000005 to "5e-7", -0.0000000015 to "-1.5e-9",
      1767225600.123456 to "1767225600.123456", 0.1 + 0.2 to "0.30000000000000004", 2.0 to "2", -0.0 to "0",
      1e20 to "100000000000000000000", 123456789012345683968.0 to "123456789012345680000", 1e21 to "1e+21",
      1.5e300 to "1.5e+300", 0.1f to "0.1", 9007199254740993L to "9007199254740993",
      -9007199254740993L to "-9007199254740993", BigInteger("18446744073709551615") to "18446744073709551615",
      ULong.MAX_VALUE to "18446744073709551615", BigDecimal("0.00005") to "0.00005", BigDecimal("5E-7") to "5e-7",
      BigDecimal("1E+3") to "1000", BigDecimal("2.50") to "2.50", BigDecimal("1E+30") to "1e+30",
      BigDecimal("12345678901234567890.5") to "12345678901234567890.5",
      Double.NaN to "NaN", Double.POSITIVE_INFINITY to "Infinity", Float.NEGATIVE_INFINITY to "-Infinity")) {
      val text = Struct.escurl(wanted)
      val sent = asked(fhMap("path", "x/{id}", "params", fhMap("id", value),
        "query", fhMap("q", listOf(value, 1)), "headers", fhMap("x-a", value))) as List<Any?>
      assertTrue(sent[1].toString().endsWith("x/$text?q=$text&q=1"), "$sent for $wanted")
      assertEquals(wanted, sent[2])
      val client = plClient(null)
      val ctx = plCtx(client, client.getUtility(), null)
      ctx.reqmatch = fhMap("sid", plain(value))
      ctx.point = fhMap("args", fhMap("cookie", listOf(fhMap("name", "sid", "orig", "sid", "kind", "cookie"))))
      assertTrue("sid=$text" in client.getUtility().prepareHeaders(ctx).values, wanted)
      assertEquals(wanted, Sources.itemText(plain(value)), "a form")
    }
  }

  @Test
  fun passed_aDirectCallRefusesAnArgumentThatHoldsNoNames() {
    for ((name, value) in listOf("headers" to "X-A: 1", "query" to 5, "params" to listOf("id"))) {
      assertEquals("request_args_invalid", asked(fhMap("path", "x", name, value)), name)
    }
  }

  @Test
  fun passed_theHeadersAndParamsOptionsTakeTheSameForms() {
    Assumptions.assumeTrue(listOf("headers", "params").all { Option.OPTION[it]!!.active },
      "this SDK settles one of the options itself")
    val wanted = asked(fhMap("path", "x/{id}"), fhMap("headers", fhMap("x-a", "one"), "params", fhMap("id", 7))) as List<Any?>
    assertTrue(wanted[1].toString().endsWith("x/7") && "one" == wanted[2], wanted.toString())
    for ((headers, params) in listOf(arrayOf("x-a" to "one") to mapOf("id" to 7),
      HttpHeaders.of(mapOf("x-a" to listOf("one"))) { _, _ -> true } to listOf("id" to 7))) {
      assertEquals(wanted, asked(fhMap("path", "x/{id}"), fhMap("headers", headers, "params", params)))
    }
  }
}
