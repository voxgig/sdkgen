package KOTLINPACKAGE.sdktest

// Behavioural tests for the enterprise features shipped with this SDK (retry,
// cache, rbac, telemetry, ...), driven through the offline feature-test
// harness (FeatureHarness). Each block runs only when its feature is present.

import java.io.InputStream
import java.util.Collections
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.BiFunction
import java.util.function.Consumer
import java.util.function.Function
import java.util.function.IntConsumer
import java.util.function.LongSupplier
import java.util.function.Supplier

import com.sun.net.httpserver.HttpHandler

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNotSame
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.feature.AuditFeature
import KOTLINPACKAGE.feature.CacheFeature
import KOTLINPACKAGE.feature.ClienttrackFeature
import KOTLINPACKAGE.feature.CostFeature
import KOTLINPACKAGE.feature.DebugFeature
import KOTLINPACKAGE.feature.IdempotencyFeature
import KOTLINPACKAGE.feature.MetricsFeature
import KOTLINPACKAGE.feature.NetsimFeature
import KOTLINPACKAGE.feature.PagingFeature
import KOTLINPACKAGE.feature.ProxyFeature
import KOTLINPACKAGE.feature.RatelimitFeature
import KOTLINPACKAGE.feature.RbacFeature
import KOTLINPACKAGE.feature.RetryFeature
import KOTLINPACKAGE.feature.StreamingFeature
import KOTLINPACKAGE.feature.TelemetryFeature
import KOTLINPACKAGE.feature.TimeoutFeature
import KOTLINPACKAGE.feature.ValidateFeature
import KOTLINPACKAGE.sdktest.FeatureHarness.FhClock
import KOTLINPACKAGE.sdktest.FeatureHarness.FhHarness
import KOTLINPACKAGE.sdktest.FeatureHarness.FhLetGo
import KOTLINPACKAGE.sdktest.FeatureHarness.FhOpResult
import KOTLINPACKAGE.sdktest.FeatureHarness.FhOpSpec
import KOTLINPACKAGE.sdktest.FeatureHarness.FhRecorder
import KOTLINPACKAGE.sdktest.FeatureHarness.fhErrCode
import KOTLINPACKAGE.sdktest.FeatureHarness.fhF
import KOTLINPACKAGE.sdktest.FeatureHarness.fhHasFeature
import KOTLINPACKAGE.sdktest.FeatureHarness.fhHeld
import KOTLINPACKAGE.sdktest.FeatureHarness.fhMake
import KOTLINPACKAGE.sdktest.FeatureHarness.fhMakeWith
import KOTLINPACKAGE.sdktest.FeatureHarness.fhMap
import KOTLINPACKAGE.sdktest.FeatureHarness.fhOp
import KOTLINPACKAGE.sdktest.FeatureHarness.fhResponse
import KOTLINPACKAGE.sdktest.FeatureHarness.fhTexted
import KOTLINPACKAGE.utility.Json
import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.bareRequest
import KOTLINPACKAGE.utility.isBare
import KOTLINPACKAGE.utility.struct.Struct

@Suppress("UNCHECKED_CAST")
class FeatureTest {

  private fun assumeFeatures(vararg names: String) {
    for (name in names) {
      Assumptions.assumeTrue(fhHasFeature(name), "feature not present in this SDK: $name")
    }
  }

  private fun sleepFn(clock: FhClock): IntConsumer = IntConsumer { clock.sleep(it) }
  private fun nowFn(clock: FhClock): LongSupplier = LongSupplier { clock.now() }

  // What a feature that lists its records on the client keeps of them. The
  // default keeps a thousand.
  private val maxCases: List<Triple<Int, Int, Map<String, Any?>>> = listOf(
    Triple(3, 2, mapOf("max" to 2)), Triple(3, 0, mapOf("max" to 0)), Triple(1001, 1000, mapOf()))

  // A private field of a feature, or of what one holds.
  private fun held(of: Any, name: String): Any? {
    val field = of.javaClass.getDeclaredField(name)
    field.isAccessible = true
    return field.get(of)
  }

  private fun dataOf(res: FhOpResult): MutableMap<String, Any?> = res.data as MutableMap<String, Any?>

  // --- netsim -----------------------------------------------------------------

  @Test
  fun netsim_fixedLatencyThenDelegate() {
    assumeFeatures("netsim")
    val clock = FhClock()
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("latency", 250, "sleep", sleepFn(clock))))
    val res = h.op(fhOp("load").ctrl(fhMap("explain", linkedMapOf<String, Any?>())))
    assertTrue(res.ok, "expected ok, got err: ${res.err}")
    assertEquals(250L, clock.t, "expected 250ms latency")
    assertEquals(1, f.calls, "expected 1 call")
  }

  @Test
  fun netsim_rangedLatencyInMinMax() {
    assumeFeatures("netsim")
    val clock = FhClock()
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("latency", fhMap("min", 100, "max", 300), "seed", 7, "sleep", sleepFn(clock))))
    h.op(fhOp("load"))
    assertTrue(clock.t in 100L until 300L, "expected latency in [100,300), got ${clock.t}")
  }

  @Test
  fun netsim_equalMinMaxLatencyExact() {
    assumeFeatures("netsim")
    val clock = FhClock()
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("latency", fhMap("min", 50, "max", 50), "sleep", sleepFn(clock))))
    h.op(fhOp("load"))
    assertEquals(50L, clock.t, "expected exactly 50ms")
  }

  @Test
  fun netsim_bodyFaultsApplyToATransferAndNothingElse() {
    assumeFeatures("netsim")
    val fetch = java.util.function.BiFunction<String, MutableMap<String, Any?>, Any?> { _, _ ->
      fhMap("status", 200, "statusText", "OK", "headers", fhMap(),
        "body", java.io.ByteArrayInputStream("abcdefghij".toByteArray()))
    }
    val client = KOTLINPACKAGE.core.ProjectNameSDK(RunnerSupport.atPath(fhMap("base", "http://api.test", "auth", mapOf("active" to false),
      "system", fhMap("fetch", fetch),
      // With cache off: it would read a body that declares no type.
      "feature", fhMap("cache", fhMap("active", false),
        "netsim", fhMap("active", true, "body", fhMap("cut", fhMap("after", 4)))))))
    val ctx = client.getUtility().makeContext(fhMap("opname", "load"), client.getRootCtx())
    val read = { url: String, def: MutableMap<String, Any?> ->
      val body = (ctx.utility!!.fetcher(ctx, url, def) as Map<String, Any?>)["body"] as java.io.InputStream
      val got = java.io.ByteArrayOutputStream()
      var code: String? = null
      try {
        val buf = ByteArray(64)
        var n = body.read(buf)
        while (0 <= n) {
          got.write(buf, 0, n)
          n = body.read(buf)
        }
      } catch (e: KOTLINPACKAGE.core.SdkError) {
        code = e.code
      }
      got.toString(Charsets.UTF_8) to code
    }
    assertEquals("abcdefghij" to null, read("http://api.test/j", fhMap("method", "GET", "headers", fhMap())))
    val transfer = { fhMap("method", "GET", "headers", fhMap(),
      "transfer", fhMap("direction", "read", "slot", "f")) }
    assertEquals("abcd" to "netsim_cut", read("http://api.test/f", transfer()))
    assertEquals("abcdefghij" to null, read("http://api.test/f", transfer()))
  }

  @Test
  fun netsim_failTimesReturnsRetryableStatus() {
    assumeFeatures("netsim")
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("failTimes", 2, "failStatus", 503)))
    assertEquals(503, h.op(fhOp("load")).result!!.status)
    assertEquals(503, h.op(fhOp("load")).result!!.status)
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected third call to succeed, got err: ${res.err}")
  }

  @Test
  fun netsim_failEveryFailsEveryNth() {
    assumeFeatures("netsim")
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("failEvery", 2)))
    assertTrue(h.op(fhOp("load")).ok, "call 1 should succeed")
    assertFalse(h.op(fhOp("load")).ok, "call 2 should fail")
    assertTrue(h.op(fhOp("load")).ok, "call 3 should succeed")
  }

  @Test
  fun netsim_failRateWithSeedDeterministic() {
    assumeFeatures("netsim")
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("failRate", 1, "seed", 5)))
    assertFalse(h.op(fhOp("load")).ok, "expected deterministic failure")
  }

  @Test
  fun netsim_errorTimesConnectionError() {
    assumeFeatures("netsim")
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("errorTimes", 1)))
    val res = h.op(fhOp("load"))
    assertEquals("netsim_conn", fhErrCode(res.err))
  }

  @Test
  fun netsim_offlineFailsEveryCall() {
    assumeFeatures("netsim")
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("offline", true)))
    val res = h.op(fhOp("load"))
    assertEquals("netsim_offline", fhErrCode(res.err))
  }

  @Test
  fun netsim_rateLimitTimes429RetryAfter() {
    assumeFeatures("netsim")
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("rateLimitTimes", 1, "retryAfter", 3)))
    val res = h.op(fhOp("load"))
    assertEquals(429, res.result!!.status)
    assertEquals("3", res.result!!.headers["retry-after"])
  }

  @Test
  fun netsim_keepsTheLastMaxRecords() {
    assumeFeatures("netsim")
    for ((records, kept, options) in maxCases) {
      val f = NetsimFeature()
      val given = fhMap("errorTimes", 1, "failTimes", 2)
      given.putAll(options)
      val h = fhMake(null, fhF(f, given))
      repeat(records) { h.op(fhOp("load")) }
      assertEquals(listOf(records, kept), listOf(f.calls, f.applied.size))
      assertEquals(if (0 < kept) 503 else null, f.applied.firstOrNull()?.get("failStatus"), "the oldest record went first")
    }
  }

  @Test
  fun netsim_inactiveDoesNotWrap() {
    assumeFeatures("netsim")
    val f = NetsimFeature()
    val h = fhMake(null, fhF(f, fhMap("active", false, "offline", true)))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "inactive netsim must not simulate: ${res.err}")
    assertEquals(0, f.calls, "expected 0 simulated calls")
  }

  // --- retry ------------------------------------------------------------------

  @Test
  fun retry_retriesTransientThenSucceeds() {
    assumeFeatures("retry", "netsim")
    val clock = FhClock()
    val rf = RetryFeature()
    val h = fhMake(
      null,
      fhF(NetsimFeature(), fhMap("failTimes", 2, "failStatus", 503)),
      fhF(rf, fhMap("retries", 3, "minDelay", 10, "jitter", false, "sleep", sleepFn(clock))),
    )
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success after retries: ${res.err}")
    assertEquals(2, rf.attempts, "expected 2 retries")
  }

  @Test
  fun retry_givesUpAfterBudget() {
    assumeFeatures("retry", "netsim")
    val clock = FhClock()
    val rf = RetryFeature()
    val h = fhMake(
      null,
      fhF(NetsimFeature(), fhMap("failTimes", 9, "failStatus", 500)),
      fhF(rf, fhMap("retries", 2, "minDelay", 1, "jitter", false, "sleep", sleepFn(clock))),
    )
    val res = h.op(fhOp("load"))
    assertEquals(500, res.result!!.status, "expected final 500")
  }

  @Test
  fun retry_keepsTheLastMaxRecords() {
    assumeFeatures("retry")
    for ((records, kept, options) in maxCases) {
      val rec = FhRecorder()
      rec.reply = { n, _ -> fhResponse(if (n <= records) 503 else 200, fhMap(), null) }
      val f = RetryFeature()
      val given = fhMap("retries", records, "minDelay", 1, "factor", 1, "jitter", false, "sleep", sleepFn(FhClock()))
      given.putAll(options)
      val h = fhMake(rec::fetch, fhF(f, given))
      assertTrue(h.op(fhOp("load")).ok, "expected success after $records retries")
      assertEquals(listOf(records, kept), listOf(f.attempts, f.retries.size))
      assertEquals(if (0 < kept) 2 else null, f.retries.firstOrNull()?.get("attempt"), "the oldest record went first")
    }
  }

  @Test
  fun retry_doesNotRetryNonRetryableStatus() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(404, null, null) }
    val h = fhMake(rec::fetch, fhF(RetryFeature(), fhMap("retries", 3, "minDelay", 0)))
    h.op(fhOp("load"))
    assertEquals(1, rec.calls.size, "expected 1 call")
  }

  @Test
  fun retry_retriesTransportErrorThenReturnsIt() {
    assumeFeatures("retry")
    val clock = FhClock()
    val n = intArrayOf(0)
    val h = fhMake(
      { ctx, _, _ -> n[0]++; throw ctx.makeError("boom", "boom") },
      fhF(RetryFeature(), fhMap("retries", 2, "minDelay", 1, "jitter", false, "sleep", sleepFn(clock))),
    )
    val res = h.op(fhOp("load"))
    assertFalse(res.ok, "expected failure")
    assertEquals(3, n[0], "expected 3 attempts")
  }

  @Test
  fun retry_aRefusalOfTheSdksOwnIsNotRepeatedAFailureIs() {
    assumeFeatures("retry")
    for (code in listOf("fetch_getonly_block", "fetch_tls", "hmac_secret", "request_aborted")) {
      assertEquals("$code: 1 sent, 0 records, 0 ms", retried(code))
    }
    for (code in listOf("timeout", "netsim_conn", null)) {
      assertEquals("$code: 3 sent, 2 records, 3 ms", retried(code))
    }
  }

  // What a call with retry on does where the transport fails with `code`.
  private fun retried(code: String?): String {
    val clock = FhClock()
    val rf = RetryFeature()
    val n = intArrayOf(0)
    val h = fhMake(
      { ctx, _, _ ->
        n[0]++
        throw if (null == code) IllegalStateException("no answer") else ctx.makeError(code, "no answer")
      },
      fhF(rf, fhMap("retries", 2, "minDelay", 1, "jitter", false, "sleep", sleepFn(clock))),
    )
    assertFalse(h.op(fhOp("load")).ok, "expected failure")
    return "$code: ${n[0]} sent, ${rf.retries.size} records, ${clock.t} ms"
  }

  @Test
  fun retry_aFingerprintThatIsNoneIsRefusedOnce() {
    assumeFeatures("retry")
    val clock = FhClock()
    val client = KOTLINPACKAGE.core.ProjectNameSDK(RunnerSupport.atPath(fhMap("base", "https://127.0.0.1:1",
      "auth", mapOf("active" to false), "tls", fhMap("fingerprint", "none"),
      "feature", fhMap("retry", fhMap("active", true, "sleep", sleepFn(clock))))))
    val ctx = client.getUtility().makeContext(fhMap("opname", "load"), client.getRootCtx())
    val err = org.junit.jupiter.api.Assertions.assertThrows(KOTLINPACKAGE.core.SdkError::class.java) {
      ctx.utility!!.fetcher(ctx, "https://127.0.0.1:1/w", fhMap("method", "GET", "headers", fhMap()))
    }
    assertEquals("fetch_tls after 0 ms", err.code + " after " + clock.t + " ms")
  }

  @Test
  fun retry_theRecordMasksASecretItsErrorQuotes() {
    assumeFeatures("retry")
    val rf = RetryFeature()
    val h = akWithSecret(fhMake(
      { _, url, _ -> throw IllegalStateException("no answer from $url?key=$akSecretValue") },
      fhF(rf, fhMap("retries", 1, "minDelay", 0)),
    ))
    h.op(fhOp("load"))
    assertTrue(rf.retries[0]["error"].toString().endsWith("?key=[redacted]"),
      "the record quotes the secret: " + rf.retries)
  }

  @Test
  fun retry_retriesNilTransportResult() {
    assumeFeatures("retry")
    val n = intArrayOf(0)
    val h = fhMake(
      { _, _, _ ->
        n[0]++
        if (n[0] < 2) null else fhResponse(200, fhMap("ok", true), null)
      },
      fhF(RetryFeature(), fhMap("retries", 3, "minDelay", 0)),
    )
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success, got ${res.err}")
    assertEquals(2, n[0], "expected 2 attempts")
  }

  @Test
  fun retry_honoursServerRetryAfter() {
    assumeFeatures("retry", "netsim")
    val clock = FhClock()
    val h = fhMake(
      null,
      fhF(NetsimFeature(), fhMap("rateLimitTimes", 1, "retryAfter", 2)),
      fhF(RetryFeature(), fhMap("retries", 2, "minDelay", 10, "maxDelay", 60000, "jitter", false, "sleep", sleepFn(clock))),
    )
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success: ${res.err}")
    assertEquals(2000L, clock.t, "expected 2000ms Retry-After wait")
  }

  @Test
  fun retry_inactiveDoesNotWrap() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(503, null, null) }
    val h = fhMake(rec::fetch, fhF(RetryFeature(), fhMap("active", false)))
    h.op(fhOp("load"))
    assertEquals(1, rec.calls.size, "expected 1 call")
  }

  // --- timeout ----------------------------------------------------------------

  @Test
  fun timeout_slowRequestTimesOut() {
    assumeFeatures("timeout")
    val f = TimeoutFeature()
    val h = fhMake(
      { _, _, _ ->
        try {
          Thread.sleep(60)
        } catch (e: InterruptedException) {
          Thread.currentThread().interrupt()
        }
        fhResponse(200, fhMap("ok", true), null)
      },
      fhF(f, fhMap("ms", 10)),
    )
    val res = h.op(fhOp("load"))
    assertEquals("timeout", fhErrCode(res.err), "expected timeout error, got ${res.err}")
    assertEquals(1, f.count, "expected 1 timeout")
  }

  // The deadline runs from the request's start, not from the wait: a response
  // that arrives after it is a timeout even when the caller only looks once it
  // is complete. The clock stands at the start for the caller and 300 ms
  // later for the worker.
  @Test
  fun timeout_lateResponseTimesOutHoweverLateTheCallerLooks() {
    assumeFeatures("timeout")
    val f = TimeoutFeature()
    val h = fhMake(null, fhF(f, fhMap("ms", 20, "now", workerClock(300L))))
    val res = h.op(fhOp("load"))
    assertEquals("timeout", fhErrCode(res.err), "expected timeout error, got ${res.err}")
    assertEquals(1, f.count, "expected 1 timeout")
  }

  // A transport failure after the deadline is a timeout too, not the failure.
  @Test
  fun timeout_lateFailureTimesOut() {
    assumeFeatures("timeout")
    val f = TimeoutFeature()
    val h = fhMake({ _, _, _ -> throw IllegalStateException("socket closed") },
      fhF(f, fhMap("ms", 20, "now", workerClock(300L))))
    val res = h.op(fhOp("load"))
    assertEquals("timeout", fhErrCode(res.err), "expected timeout error, got ${res.err}")
    assertEquals(1, f.count, "expected 1 timeout")
  }

  // An answer no one waits for any more is let go, now or when it lands: one
  // late by the clock, one after the deadline, one after the caller's cancel,
  // each from a transport that does not heed the cancel.
  @Test
  fun timeout_anAnswerThatComesTooLateIsLetGoOnce() {
    assumeFeatures("timeout")
    val shapes = linkedMapOf<String, Int>()
    for (shape in listOf("late by the clock", "after the deadline", "after the cancel")) {
      val body = FhLetGo()
      val caller = CompletableFuture<Any?>()
      val returned = CountDownLatch(1)
      val opts = if ("late by the clock" == shape) {
        fhMap("ms", 20, "now", workerClock(300L))
      } else {
        fhMap("ms", if ("after the deadline" == shape) 10 else 2000)
      }
      val h = fhMake({ _, _, _ ->
        if ("after the cancel" == shape) {
          caller.complete(null)
        }
        if ("late by the clock" != shape) {
          try {
            returned.await(5, TimeUnit.SECONDS)
          } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
          }
        }
        fhHeld(200, body)
      }, fhF(TimeoutFeature(), opts))
      var err: RuntimeException? = null
      try {
        h.utility.fetcher(h.rootctx, "http://api.test/widget",
          fhMap("method", "GET", "signal", caller))
      } catch (e: RuntimeException) {
        err = e
      }
      returned.countDown()
      assertEquals(if ("after the cancel" == shape) "request_aborted" else "timeout",
        fhErrCode(err), "$shape: $err")
      var i = 0
      while (i < 200 && 0 == body.count()) {
        Thread.sleep(5)
        i++
      }
      shapes[shape] = body.count()
    }
    assertEquals(mapOf("late by the clock" to 1, "after the deadline" to 1, "after the cancel" to 1),
      shapes, "the answers were let go $shapes time(s)")
  }

  private val pipeline = PipelineTest()
  private val fill = "x".repeat(20)

  // An answer, what its point declares, and the body the pipeline gives.
  private inner class Kind(val name: String, val status: Int, val type: String, val text: String,
    val response: MutableMap<String, Any?>, val body: Any?) {

    // The text in parts, one at once and one every ms.
    fun slow(parts: Int, ms: Long) = HttpHandler { exchange ->
      exchange.responseHeaders["content-type"] = type
      exchange.sendResponseHeaders(status, 0)
      try {
        text.chunked((text.length + parts - 1) / parts).forEachIndexed { at, part ->
          Thread.sleep(if (0 == at) 0 else ms)
          exchange.responseBody.write(part.toByteArray())
          exchange.responseBody.flush()
        }
        exchange.close()
      } catch (e: InterruptedException) {
        Thread.currentThread().interrupt()
      }
    }

    // A transport of the caller's that answers so.
    fun answers(vararg more: Any?): BiFunction<String, Map<String, Any?>, Any?> {
      val res = fhMap("status", status, "statusText", "OK", "headers", fhMap("content-type", type))
      res.putAll(fhMap(*more))
      return BiFunction { _, _ -> res }
    }

    // One request through the pipeline's own steps, under a deadline of ms.
    fun read(ms: Int, base: String, vararg more: Any?, signal: Any? = null): Result {
      val opts = fhMap("feature",
        fhMap("timeout", fhMap("active", true, "ms", ms), "retry", fhMap("active", false)))
      opts.putAll(fhMap(*more))
      val client = pipeline.live(opts)
      val utility = client.getUtility()
      val ctx = pipeline.plCtx(client, utility, fhMap("signal", signal))
      ctx.op = Operation(fhMap("name", "load"))
      ctx.point = fhMap("response", response, "transform", fhMap("res", "`body`"))
      ctx.spec = Spec(fhMap("base", base, "path", "thing", "method", "GET",
        "headers", fhMap(), "step", "s"))
      utility.makeRequest(ctx)
      try {
        utility.makeResponse(ctx)
      } catch (err: RuntimeException) {
        ctx.result!!.err = err
      }
      return ctx.result!!
    }
  }

  private val aJson = Kind("a JSON body", 200, "application/json", "{\"id\":\"$fill\"}",
    fhMap("kind", "json"), fhMap("id", fill))
  private val aText = Kind("a declared text", 200, "text/csv", fill,
    fhMap("kind", "raw", "media", "text/csv"), fhMap("\$body", fill))
  private val aStream = Kind("an event stream", 200, "text/event-stream", fill,
    fhMap("kind", "json"), fhMap("\$body", fill))
  private val aFailure = Kind("a file point's error", 500, "application/json", "{\"why\":\"$fill\"}",
    fhMap("kind", "raw", "media", "image/png", "binary", true), fhMap("why", fill))

  // The kinds this SDK reads: a declared text only where an operation answers
  // one. The request made first loads the client, which outlasts a deadline.
  private fun kinds(): List<Kind> {
    pipeline.served(aJson.slow(1, 0)) { base -> aJson.read(20000, base) }
    val raw = pipeline.live(fhMap()).getUtility().codec["raw"]
    return listOfNotNull(aJson, aText.takeIf { raw != null }, aStream, aFailure)
  }

  // The declared text, or the event stream where this SDK reads no other.
  private fun text(): Kind = if (aText in kinds()) aText else aStream

  // Gives its bytes, then ends, fails, or blocks until it is closed.
  private class Source(text: String, private val after: RuntimeException? = null,
    blocks: Boolean = false) : InputStream() {
    private val bytes = text.toByteArray()
    private val shut = if (blocks) CountDownLatch(1) else null
    val released = AtomicInteger()
    var sent = 0

    override fun read(): Int {
      val one = ByteArray(1)
      return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xff
    }

    override fun read(into: ByteArray, off: Int, len: Int): Int {
      val n = minOf(len, bytes.size - sent)
      if (0 < n) {
        bytes.copyInto(into, off, sent, sent + n)
        sent += n
        return n
      }
      shut?.await(3, TimeUnit.SECONDS)
      after?.let { throw it }
      return -1
    }

    override fun close() {
      released.incrementAndGet()
      shut?.countDown()
    }
  }

  private fun codeOf(result: Result): String = result.err?.let { fhErrCode(it) } ?: ""

  // The headers of an answer come at once and its body later: the deadline and
  // the caller's cancel hold until the body has been read.
  @Test
  fun timeout_aBodyThatComesBeforeTheDeadlineIsReadAsEver() {
    assumeFeatures("timeout")
    for (kind in kinds()) {
      val result = pipeline.served(kind.slow(5, 5)) { base -> kind.read(20000, base) }
      assertEquals(400 <= kind.status, result.err != null, "${kind.name}: ${result.err}")
      assertEquals(kind.body, result.body, kind.name)
    }
  }

  @Test
  fun timeout_aBodyThatStallsOrTricklesFailsAtTheDeadline() {
    assumeFeatures("timeout")
    for (kind in kinds()) {
      for ((parts, ms) in listOf(2 to 3000L, 20 to 20L)) {
        val began = System.nanoTime()
        val result = pipeline.served(kind.slow(parts, ms)) { base -> kind.read(100, base) }
        val took = (System.nanoTime() - began) / 1_000_000L
        assertEquals("timeout", codeOf(result), "${kind.name} in $parts parts")
        assertTrue(took < 2000, "${kind.name} in $parts parts took $took ms")
      }
    }
  }

  @Test
  fun timeout_aBodyUnderWayEndsAtTheCallersCancel() {
    assumeFeatures("timeout")
    for (kind in kinds()) {
      val caller = CompletableFuture<Any?>().completeOnTimeout(null, 150, TimeUnit.MILLISECONDS)
      val result = pipeline.served(kind.slow(2, 3000)) { base -> kind.read(20000, base, signal = caller) }
      assertEquals("request_aborted", codeOf(result), "${kind.name}: ${result.err}")
    }
  }

  @Test
  fun timeout_aTransportWhoseAnswerReadsItsBodyLateIsHeldToTheDeadline() {
    assumeFeatures("timeout")
    for (kind in listOf(aJson, aFailure)) {
      // Let go after the call: a worker that waits holds a thread of the common pool.
      val body = CompletableFuture<Any?>().completeOnTimeout(null, 3, TimeUnit.SECONDS)
      val late = Supplier<Any?> { body.join() }
      val result = kind.read(20, "http://h",
        "system", fhMap("fetch", kind.answers("body", "late", "json", late)))
      body.complete(null)
      assertEquals("timeout", codeOf(result), "${kind.name}: ${result.err}")
    }
  }

  @Test
  fun timeout_anAnswerIsLetGoOnceWhetherTheDeadlineGivesItUpOrItIsRead() {
    assumeFeatures("timeout")
    for (kind in kinds() - aJson) {
      for (late in listOf(true, false)) {
        val body = Source(if (late) kind.text.take(5) else kind.text, blocks = late)
        val result = kind.read(if (late) 20 else 20000, "http://h",
          "system", fhMap("fetch", kind.answers("body", body, "stream", body)))
        var i = 0
        while (i++ < 200 && 0 == body.released.get()) {
          Thread.sleep(5)
        }
        Thread.sleep(10)
        assertEquals(if (late) "timeout" else if (400 <= kind.status) "request_status" else "",
          codeOf(result), "${kind.name}, late $late")
        assertEquals(1, body.released.get(), "${kind.name}, late $late")
      }
    }
  }

  // A body given as text is read by its reader, whose close waits for the read.
  @Test
  fun timeout_aTextReaderThatStallsFailsAtTheDeadline() {
    assumeFeatures("timeout")
    val kind = text()
    // Long enough that a chunk ends within a pair of surrogates.
    val text = "x" + "\uD83D\uDE00".repeat(10000)
    for (late in listOf(true, false)) {
      val body = Source(text, blocks = late)
      val began = System.nanoTime()
      val result = kind.read(if (late) 20 else 20000, "http://h",
        "system", fhMap("fetch", kind.answers("body", body.bufferedReader())))
      val took = (System.nanoTime() - began) / 1_000_000L
      assertEquals(if (late) "timeout" else "", codeOf(result))
      assertTrue(took < 2000, "it took $took ms")
      assertEquals(if (late) null else text, result.text)
    }
  }

  @Test
  fun timeout_aBodyThatBreaksOffKeepsItsError() {
    assumeFeatures("timeout")
    val text = text()
    val cut = IllegalStateException("cut")
    val result = text.read(20000, "http://h",
      "system", fhMap("fetch", text.answers("body", Source("x", cut))))
    assertEquals("response_body_read", codeOf(result))
    assertSame(cut, result.err!!.cause)
  }

  // A long text stops at the bound, and a file is not the pipeline's to read.
  @Test
  fun timeout_aBodyIsReadNoFurtherThanThePipelineReadsIt() {
    assumeFeatures("timeout")
    val text = text()
    val file = Kind("a file", 200, "image/png", "", aFailure.response, null)
    for ((kind, length, most, code) in listOfNotNull(
      Quad(text, "", 8192, "response_too_large"),
      Quad(text, "100000", 0, "response_too_large"),
      Quad(file, "", 0, "").takeIf { aText === text })) {
      val body = Source("x".repeat(100000))
      val result = kind.read(20000, "http://h", "limit", fhMap("buffer", 64),
        "system", fhMap("fetch", kind.answers("body", body,
          "headers", fhMap("content-type", kind.type, "content-length", length))))
      assertEquals(code, codeOf(result), kind.name)
      assertTrue(body.sent <= most, "${kind.name}: read ${body.sent} byte(s)")
      assertEquals(1, body.released.get(), kind.name)
    }
  }

  private data class Quad(val kind: Kind, val length: String, val most: Int, val code: String)

  @Test
  fun timeout_retryTriesAnAttemptAgainWhoseBodyStalls() {
    assumeFeatures("timeout", "retry")
    val text = text()
    val sent = AtomicInteger()
    val answer = HttpHandler { exchange ->
      text.slow(if (1 == sent.incrementAndGet()) 2 else 1, 3000).handle(exchange)
    }
    val result = pipeline.served(answer) { base ->
      text.read(0, base, "feature", mutableListOf<Any?>(
        fhMap("name", "timeout", "active", true, "ms", 200),
        fhMap("name", "retry", "active", true, "count", 1, "delay", fhMap("min", 0))))
    }
    assertNull(result.err, "got ${result.err}")
    assertEquals(fill, result.text)
    assertEquals(2, sent.get())
  }

  // What runs beneath a deadline ends with it: its request, and a retry, which
  // would ask again for a call that has its answer.
  @Test
  fun timeout_aDeadlineEndsTheRequestAndTheRetryItHolds() {
    assumeFeatures("timeout", "retry")
    val asked = AtomicInteger()
    val ended = CompletableFuture<Any?>()
    val h = fhMake({ _, _, fetchdef ->
      asked.incrementAndGet()
      try {
        (fetchdef["signal"] as java.util.concurrent.Future<*>).get(20, TimeUnit.SECONDS)
        ended.complete("its signal was done")
      } catch (e: Exception) {
        ended.complete(e)
      }
      throw RuntimeException("the request was ended")
    }, fhF(RetryFeature(), fhMap("minDelay", 1, "jitter", false)), fhF(TimeoutFeature(), fhMap("ms", 30)))
    val res = h.op(fhOp("load"))
    assertEquals("timeout", fhErrCode(res.err), "expected timeout error, got ${res.err}")
    assertEquals("its signal was done", ended.get(20, TimeUnit.SECONDS))
    Thread.sleep(200)
    assertEquals(1, asked.get(), "attempts")
  }

  // A clock standing at 0 for the calling thread and at `later` for any other.
  private fun workerClock(later: Long): LongSupplier {
    val caller = Thread.currentThread()
    return LongSupplier { if (Thread.currentThread() === caller) 0L else later }
  }

  @Test
  fun timeout_fastRequestPasses() {
    assumeFeatures("timeout")
    val h = fhMake(null, fhF(TimeoutFeature(), fhMap("ms", 1000)))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success: ${res.err}")
  }

  @Test
  fun timeout_msZeroDisables() {
    assumeFeatures("timeout")
    val h = fhMake(null, fhF(TimeoutFeature(), fhMap("ms", 0)))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success: ${res.err}")
  }

  // The attempt the deadline gave up on is priced with no answer to read.
  @Test
  fun timeout_costNamesTheSourceOfAnAnsweredAttempt() {
    assumeFeatures("timeout", "cost", "retry")
    val release = CountDownLatch(1)
    val sent = AtomicInteger()
    val f = CostFeature()
    val h = fhMake(
      { _, _, _ ->
        if (1 == sent.incrementAndGet()) {
          release.await()
        }
        fhResponse(200, fhMap("ok", true), fhMap("x-cost", "2"))
      },
      fhF(f, fhMap("header", "x-cost", "perUnit", 1, "unit", 5)),
      fhF(TimeoutFeature(), fhMap("ms", 250)),
      fhF(RetryFeature(), fhMap("retries", 1, "minDelay", 0)),
    )
    try {
      val res = h.op(fhOp("load"))
      assertTrue(res.ok, "expected the second attempt to answer: ${res.err}")
      assertEquals("header 7.0 2", "${f.last!!.source} ${f.last!!.amount} ${f.last!!.attempts}")
    } finally {
      release.countDown()
    }
  }

  @Test
  fun timeout_leavesAnExplainMapNoTransportWrote() {
    assumeFeatures("timeout")
    val h = fhMake(null, fhF(TimeoutFeature(), fhMap("ms", 1000)))
    val res = h.op(fhOp("load").ctrl(
      fhMap("explain", Collections.unmodifiableMap(fhMap("mark", 1)))))
    assertTrue(res.ok, "expected success: ${res.err}")
  }

  @Test
  fun timeout_inactiveDoesNotWrap() {
    assumeFeatures("timeout")
    val h = fhMake(null, fhF(TimeoutFeature(), fhMap("active", false)))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success: ${res.err}")
  }

  // --- ratelimit ----------------------------------------------------------------

  @Test
  fun ratelimit_throttlesOnceBurstSpent() {
    assumeFeatures("ratelimit")
    val clock = FhClock()
    val f = RatelimitFeature()
    val h = fhMake(null, fhF(f, fhMap("rate", 1, "burst", 2, "now", nowFn(clock), "sleep", sleepFn(clock))))
    h.op(fhOp("load"))
    h.op(fhOp("load"))
    h.op(fhOp("load"))
    assertEquals(1, f.throttled, "expected 1 throttle")
    assertTrue(clock.t > 0, "expected the clock to advance while throttled")
  }

  @Test
  fun ratelimit_burstDefaultsToRateAndRefills() {
    assumeFeatures("ratelimit")
    val clock = FhClock()
    val f = RatelimitFeature()
    val h = fhMake(null, fhF(f, fhMap("rate", 2, "now", nowFn(clock), "sleep", sleepFn(clock))))
    h.op(fhOp("load"))
    h.op(fhOp("load"))
    clock.advance(1000)
    h.op(fhOp("load"))
    assertEquals(0, f.throttled, "expected no throttling after refill")
  }

  @Test
  fun ratelimit_inactiveDoesNotWrap() {
    assumeFeatures("ratelimit")
    val f = RatelimitFeature()
    val h = fhMake(null, fhF(f, fhMap("active", false)))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success: ${res.err}")
    assertEquals(0, f.throttled, "expected no throttling")
  }

  // --- cancel ----------------------------------------------------------------

  // A signal done soon after the call starts ends each wait at once, and the
  // call fails as request_aborted.
  private fun cancelling(ms: Long): MutableMap<String, Any?> {
    val signal = java.util.concurrent.CompletableFuture<Any?>()
    java.util.concurrent.CompletableFuture.delayedExecutor(ms, java.util.concurrent.TimeUnit.MILLISECONDS)
      .execute { signal.cancel(true) }
    return fhMap("signal", signal)
  }

  private fun assertAborted(res: FeatureHarness.FhOpResult, started: Long) {
    assertFalse(res.ok, "a cancelled call succeeded")
    assertEquals("request_aborted", fhErrCode(res.err))
    val took = (System.nanoTime() - started) / 1_000_000L
    assertTrue(took < 5000, "settled after $took ms")
  }

  @Test
  fun cancel_endsTheRetryBackoff() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(503, null, null) }
    val h = fhMake(rec::fetch, fhF(RetryFeature(),
      fhMap("retries", 3, "minDelay", 20000, "maxDelay", 20000, "jitter", false)))
    val started = System.nanoTime()
    assertAborted(h.op(fhOp("load").ctrl(cancelling(50))), started)
    assertEquals(1, rec.calls.size, "expected 1 call")
  }

  @Test
  fun cancel_endsTheNetsimLatency() {
    assumeFeatures("netsim")
    val h = fhMake(null, fhF(NetsimFeature(), fhMap("latency", 20000)))
    val started = System.nanoTime()
    assertAborted(h.op(fhOp("load").ctrl(cancelling(50))), started)
  }

  @Test
  fun cancel_endsTheRatelimitWait() {
    assumeFeatures("ratelimit")
    val h = fhMake(null, fhF(RatelimitFeature(), fhMap("rate", 0.05, "burst", 1)))
    assertTrue(h.op(fhOp("load")).ok, "the first call has a token")
    val started = System.nanoTime()
    assertAborted(h.op(fhOp("load").ctrl(cancelling(50))), started)
  }

  @Test
  fun cancel_endsTheTimeoutWait() {
    assumeFeatures("timeout")
    val rec = FhRecorder()
    rec.reply = { _, _ -> Thread.sleep(3000); fhResponse(200, null, null) }
    val h = fhMake(rec::fetch, fhF(TimeoutFeature(), fhMap("ms", 20000)))
    val started = System.nanoTime()
    assertAborted(h.op(fhOp("load").ctrl(cancelling(50))), started)
    assertTrue((System.nanoTime() - started) / 1_000_000L < 2000, "the timeout wait did not end")
  }

  // --- cache --------------------------------------------------------------------

  @Test
  fun cache_servesRepeatedReadFromCache() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)))
    val a = h.op(fhOp("load").path("/w/1"))
    val b = h.op(fhOp("load").path("/w/1"))
    assertEquals(1, rec.calls.size, "expected 1 network call")
    assertEquals(RunnerSupport.canon(a.data), RunnerSupport.canon(b.data), "expected identical cached data")
    assertEquals(1, f.hit, "expected 1 hit")
  }

  @Test
  fun cache_doesNotCacheNonGet() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(CacheFeature(), null))
    h.op(fhOp("create").path("/w"))
    h.op(fhOp("create").path("/w"))
    assertEquals(2, rec.calls.size, "expected 2 calls")
  }

  @Test
  fun cache_doesNotCacheNon2xx() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(500, null, null) }
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, null))
    h.op(fhOp("load").path("/w"))
    h.op(fhOp("load").path("/w"))
    assertEquals(2, rec.calls.size, "expected 2 calls")
    assertEquals(2, f.bypass, "expected 2 bypasses")
  }

  @Test
  fun cache_eachAnswerHasABodyOfItsOwn() {
    assumeFeatures("cache")
    val text = "{\"id\":\"w1\",\"list\":[1,{\"deep\":true}],\"whole\":3,\"part\":1.5," +
      "\"none\":null,\"empty\":[],\"bare\":{}}"
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhTexted(text) }
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)))
    val miss = h.op(fhOp("load").path("/w/1"))
    val hit = h.op(fhOp("load").path("/w/1"))
    for (answer in listOf(miss, hit)) {
      val seen = dataOf(answer)
      assertEquals(Json.parse(text), seen)
      ((seen["list"] as List<Any?>)[1] as MutableMap<String, Any?>)["deep"] = "changed"
      seen["id"] = "changed"
      assertEquals(text, Struct.jsonify(h.op(fhOp("load").path("/w/1")).data, fhMap("indent", 0)),
        "a change to one answer reached a later one")
    }
    assertEquals(1, rec.calls.size)
    assertEquals(text, hit.ctx?.response?.body)
    for (entry in (held(f, "store") as Map<String, Any>).values) {
      assertNull(held(held(entry, "snapshot")!!, "data"), "the entry holds a parsed body beside the text")
      assertEquals(text.length.toLong(), held(entry, "size"))
    }
  }

  @Test
  fun cache_aByteOrderMarkStaysInTheTextAlone() {
    assumeFeatures("cache")
    val text = "\uFEFF{\"id\":\"w1\"}"
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhTexted("{\"id\":\"w1\"}").also { it["body"] = text } }
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)))
    repeat(2) {
      val answer = h.op(fhOp("load").path("/w/1"))
      assertEquals(fhMap("id", "w1"), answer.data)
      assertEquals(text, answer.ctx?.response?.body)
    }
    assertEquals(1, rec.calls.size)
    for (entry in (held(f, "store") as Map<String, Any>).values) {
      assertEquals(text.length.toLong(), held(entry, "size"))
    }
  }

  // Read from its text, each number would be a Long.
  @Test
  fun cache_valuesComeBackAsTheTransportGaveThem() {
    assumeFeatures("cache")
    val made = { fhMap("id", "w1", "moons", 3, "list", mutableListOf<Any?>(1, fhMap("deep", true))) }
    for (text in listOf("not-used", "{\"id\":\"w1\",\"moons\":3,\"list\":[1,{\"deep\":true}]}")) {
      val seed = made()
      val rec = FhRecorder()
      rec.reply = { _, _ ->
        val res = fhResponse(200, seed, null)
        res["body"] = text
        res
      }
      val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000)))
      for (n in 0..1) {
        val seen = dataOf(h.op(fhOp("load").path("/w/1")))
        assertEquals(made(), seen, "answer $n")
        ((seen["list"] as List<Any?>)[1] as MutableMap<String, Any?>)["deep"] = "changed"
        seen["id"] = "changed"
        assertEquals(made(), seed, "a change reached the transport's own value")
      }
      seed["id"] = "theirs"
      assertEquals(made(), h.op(fhOp("load").path("/w/1")).data)
      assertEquals(1, rec.calls.size)
    }
  }

  @Test
  fun cache_keepsWhatAWrapperBeneathItChanged() {
    assumeFeatures("cache")
    val changes = mapOf<String, (MutableMap<String, Any?>) -> Unit>(
      "in place" to { res -> ((res["json"] as Supplier<*>).get() as MutableMap<String, Any?>)["name"] = "ours" },
      "its own json" to { res -> res["json"] = Supplier<Any?> { fhMap("id", "w1", "name", "ours") } },
      "in place, once read" to { res ->
        val read = res["json"] as Supplier<*>
        res["json"] = Supplier<Any?> { (read.get() as MutableMap<String, Any?>).also { it["name"] = "ours" } }
      },
    )
    for ((how, change) in changes) {
      val rec = FhRecorder()
      rec.reply = { _, _ ->
        val res = fhTexted("{\"id\":\"w1\",\"name\":\"theirs\"}")
        change(res)
        res
      }
      val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000)))
      for (n in 0..1) {
        assertEquals(fhMap("id", "w1", "name", "ours"), h.op(fhOp("load").path("/w/1")).data, "$how: answer $n")
      }
      assertEquals(1, rec.calls.size, how)
    }
  }

  // The text is no JSON, so that a reading of it shows.
  @Test
  fun cache_aMissTakesTheValueTheTransportReadAndReadsNoText() {
    assumeFeatures("cache")
    for (timed in listOf(false, true)) {
      if (timed && !fhHasFeature("timeout")) continue
      val value = fhMap("id", "w1")
      val f = CacheFeature()
      val beneath = if (timed) arrayOf(fhF(TimeoutFeature(), fhMap("ms", 10000))) else arrayOf()
      val h = fhMake({ _, _, _ ->
        val res = fhResponse(200, null, null)
        res["body"] = "unread"
        res["json"] = Media.TextJson("unread", value)
        res
      }, *beneath, fhF(f, fhMap("ttl", 10000)))
      assertSame(value, h.op(fhOp("load").path("/w/1")).data)
      for (entry in (held(f, "store") as Map<*, *>).values) {
        assertEquals(6L, held(entry!!, "size"), "the entry counts more than its text")
      }
    }
  }

  @Test
  fun cache_handsOnUnreadWhatItWillNotStore() {
    assumeFeatures("cache")
    val over = "x".repeat(99)
    val cases = listOf(
      Triple("a text over the bound", fhTexted("\"$over\""), 0),
      Triple("no lifetime", fhTexted("\"x\"", mapOf("cache-control" to "no-store")), 0),
      // How long values are shows only once they are read.
      Triple("values over the bound", fhResponse(200, over, null), 1),
    )
    for ((what, res, reads) in cases) {
      val want = (res["json"] as Supplier<*>).get()
      var seen = 0
      res["json"] = Supplier<Any?> { seen++; want }
      val f = CacheFeature()
      val h = fhMake({ _, _, _ -> res }, fhF(f, fhMap("ttl", 10000, "size", fhMap("max", 100))))
      val out = h.utility.fetcher(h.rootctx, "http://api.test/w/1", fhMap("method", "GET")) as Map<String, Any?>
      assertEquals(reads, seen, "times the json was read: $what")
      assertEquals(want, (out["json"] as Supplier<*>).get(), what)
      assertEquals(1, f.bypass, what)
      assertEquals(0, (held(f, "store") as Map<*, *>).size, what)
    }
  }

  @Test
  fun cache_aMaxOfZeroOrBelowStoresNothing() {
    assumeFeatures("cache")
    for (max in listOf(0, -1)) {
      var calls = 0
      val f = CacheFeature()
      val h = fhMake({ _, _, _ -> fhTexted("\"" + ++calls + "\"") }, fhF(f, fhMap("max", max)))
      assertEquals(listOf<Any?>("1", "2"), List(2) { h.op(fhOp("load")).data }, "max $max")
      assertEquals(listOf(0, 0, 2), listOf(f.hit, f.miss, f.bypass), "max $max")
      assertEquals(0L, held(f, "size"), "max $max")
    }
  }

  @Test
  fun cache_boundsTheTextOfTheStore() {
    assumeFeatures("cache")
    val sizes = mapOf("/a" to 40, "/b" to 40, "/c" to 40, "/large" to 90, "/over" to 101)
    var calls = 0
    val f = CacheFeature()
    val h = fhMake({ _, url, _ ->
      calls++
      fhTexted("\"" + "x".repeat(sizes[url.replace("http://api.test", "")]!! - 2) + "\"")
    }, fhF(f, fhMap("ttl", 10000, "size", fhMap("max", 100))))
    val steps = listOf(
      Triple("/a", 1, 40L), Triple("/b", 2, 80L),
      // The oldest goes, and the two newest stay.
      Triple("/c", 3, 80L), Triple("/b", 3, 80L), Triple("/c", 3, 80L),
      // Longer than the bound by itself: handed on whole, and nothing goes.
      Triple("/over", 4, 80L), Triple("/b", 4, 80L),
      Triple("/large", 5, 90L), Triple("/large", 5, 90L), Triple("/b", 6, 40L),
    )
    for ((n, step) in steps.withIndex()) {
      val (path, wanted, total) = step
      val data = h.op(fhOp("load").path(path)).data as String
      assertEquals(sizes[path]!! - 2, data.length, "read $n")
      assertEquals(listOf<Any?>(wanted, total), listOf(calls, held(f, "size")), "calls and total after read $n, $path")
    }
    assertEquals(1, f.bypass)
  }

  @Test
  fun cache_anEntryGivesItsTextBack() {
    assumeFeatures("cache")
    val clock = FhClock()
    val rec = FhRecorder()
    rec.reply = { n, _ -> if (9 == n) fhResponse(500, null, null) else fhTexted("\"$n\"") }
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000, "max", 2, "now", nowFn(clock))))
    fun step(op: String, path: String, wait: Int, total: Long) {
      clock.advance(wait)
      h.op(fhOp(op).path(path))
      assertEquals(total, held(f, "size"), "$op $path")
    }
    step("load", "/a", 0, 3)
    step("load", "/a", 20000, 3) // replaces the expired one
    step("load", "/b", 0, 6)
    step("load", "/c", 0, 6) // evicts /a
    step("update", "/b", 0, 3)
    step("update", "/c", 0, 0)
    step("load", "/d", 0, 3)
    step("load", "/e", 20000, 6)
    step("load", "/d", 0, 3) // expired, and the read then failed
  }

  @Test
  fun cache_aBodyThatDeclaresAnotherTypeThanJsonPassesByUnread() {
    assumeFeatures("cache")
    val sent = mutableListOf<MutableMap<String, Any?>>()
    val rec = FhRecorder()
    rec.reply = { _, _ ->
      val res = fhResponse(200, null, mapOf("content-type" to "audio/wav"))
      res["body"] = "RIFF".toByteArray()
      sent.add(res)
      res
    }
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)))
    val a = h.op(fhOp("load").path("/w/1/audio"))
    val b = h.op(fhOp("load").path("/w/1/audio"))
    assertEquals(2, rec.calls.size, "the body was stored")
    assertSame(sent[0]["body"], a.ctx?.response?.body, "the cache handed on a copy it had read")
    assertSame(sent[0]["headers"], a.ctx?.response?.headers)
    assertSame(sent[1]["body"], b.ctx?.response?.body)
    assertSame(sent[1]["headers"], b.ctx?.response?.headers)
    assertEquals(2, f.bypass, "expected 2 bypasses")
  }

  @Test
  fun cache_theAnswerOfAPointThatHandsOutALinkToAFileIsAskedForEachTime() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    rec.reply = { n, _ -> fhTexted("""{"url":"https://files.example.test/e1?sig=$n"}""") }
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, null))
    val linked = fhMap("links", listOf(fhMap("url", "url", "slot", "audio", "dir", "read")))
    for (n in 1..2) {
      assertEquals(fhMap("url", "https://files.example.test/e1?sig=$n"),
        h.op(fhOp("load").path("/episode/e1/audio-link").point(linked)).data)
    }
    assertEquals(mapOf<String, Any?>(), held(f, "store"), "a link was stored")
    assertEquals(2, f.bypass)

    // Another point's answer is stored as before.
    h.op(fhOp("load").path("/episode/e1/audio-link").point(fhMap()))
    h.op(fhOp("load").path("/episode/e1/audio-link").point(fhMap()))
    assertEquals(3, rec.calls.size)
  }

  // The answer a replay stands in for, its body unread, is let go once; one
  // read by its json, or passed by unread for another type, is not.
  @Test
  fun cache_anAnswerTheReplayStandsInForItsBodyUnreadIsLetGoOnce() {
    assumeFeatures("cache")
    val shapes = linkedMapOf<String, Int>()
    for (shape in listOf("no reader", "a null body", "read by its json", "another type than JSON")) {
      val body = FhLetGo()
      val rec = FhRecorder()
      rec.reply = { _, _ ->
        val res = fhHeld(200, body)
        if ("a null body" == shape) {
          res["stream"] = body
          res["body"] = null
        } else if ("read by its json" != shape) {
          res.remove("json")
        }
        if ("another type than JSON" == shape) {
          res["headers"] = fhMap("content-type", "audio/wav")
        }
        res
      }
      val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000)))
      h.op(fhOp("load").path("/w/1"))
      shapes[shape] = body.count()
    }
    assertEquals(
      mapOf("no reader" to 1, "a null body" to 1, "read by its json" to 0, "another type than JSON" to 0),
      shapes, "the answers were let go $shapes time(s)")
  }

  @Test
  fun cache_refetchesAfterTtl() {
    assumeFeatures("cache")
    val clock = FhClock()
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 1000, "now", nowFn(clock))))
    h.op(fhOp("load").path("/w"))
    clock.advance(1500)
    h.op(fhOp("load").path("/w"))
    assertEquals(2, rec.calls.size, "expected 2 calls after ttl expiry")
  }

  @Test
  fun cache_evictsOldestPastMax() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000, "max", 1)))
    h.op(fhOp("load").path("/a"))
    h.op(fhOp("load").path("/b"))
    h.op(fhOp("load").path("/a"))
    assertEquals(3, rec.calls.size, "expected 3 calls")
  }

  @Test
  fun cache_keysOnRequestHeaders() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000)))
    h.op(fhOp("load").path("/w/1").headers(fhMap("x-tenant", "tenant-a")))
    h.op(fhOp("load").path("/w/1").headers(fhMap("X-Tenant", "tenant-b")))
    assertEquals(2, rec.calls.size, "a second tenant was served the first tenant's entry")
    h.op(fhOp("load").path("/w/1").headers(fhMap("x-tenant", "tenant-b")))
    assertEquals(2, rec.calls.size, "the same headers did not share an entry")
  }

  @Test
  fun cache_aHeaderWrittenAnewForEachCallStaysOutOfTheKey() {
    assumeFeatures("cache", "clienttrack", "telemetry")
    // Each writer, under names of its own as well, and a header of the caller's.
    val cases = listOf(
      fhF(ClienttrackFeature(), fhMap()) to "X-Client-Id",
      fhF(ClienttrackFeature(), fhMap("headers", fhMap("request", "X-Call"))) to "X-Request-Id",
      fhF(TelemetryFeature(), fhMap()) to "X-Mine",
      fhF(TelemetryFeature(),
        fhMap("headers", fhMap("trace", "X-A", "span", "X-B", "parent", "X-C"))) to "traceparent",
    )
    for ((i, case) in cases.withIndex()) {
      val (writer, own) = case
      val rec = FhRecorder()
      val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000)), writer)
      val sent = listOf(null, null, "a", "b", "b").map { mine ->
        h.op(fhOp("load").path("/w/1").headers(if (mine == null) fhMap() else fhMap(own, mine)))
        rec.calls.size
      }
      assertEquals(listOf(1, 1, 2, 3, 3), sent, "case $i, beside $own")
    }
  }

  @Test
  fun cache_idempotencyKeysKeepTwoEqualWritesApart() {
    assumeFeatures("cache", "idempotency")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch,
      fhF(CacheFeature(), fhMap("methods", listOf("GET", "POST"))),
      fhF(IdempotencyFeature(), null))
    h.op(fhOp("create").path("/w"))
    h.op(fhOp("create").path("/w"))
    assertEquals(2, rec.calls.size, "the second write was served from the cache")
  }

  @Test
  fun cache_aWriteDropsItsCollection() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    val f = CacheFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)))
    val paths = listOf("/w/1", "/w", "/w/1/part", "/other/1", "/w/2")
    for (p in paths) {
      h.op(fhOp("load").path(p))
    }
    h.op(fhOp("update").method("PUT").path("/w/1"))
    for (p in paths) {
      h.op(fhOp("load").path(p))
    }
    assertEquals(9, rec.calls.size, "expected the collection refetched and /other cached")
    assertEquals(2, f.hit, "expected /other served from cache")
  }

  @Test
  fun cache_cacheControlPreventsStoring() {
    assumeFeatures("cache")
    for (control in listOf("no-store", "private", "No-Cache", "max-age=60, private")) {
      val rec = FhRecorder()
      rec.reply = { _, _ -> fhResponse(200, fhMap("ok", true), fhMap("Cache-Control", control)) }
      val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000)))
      h.op(fhOp("load").path("/w"))
      h.op(fhOp("load").path("/w"))
      assertEquals(2, rec.calls.size, "$control was stored")
    }
  }

  @Test
  fun cache_maxAgeCapsTheTtl() {
    assumeFeatures("cache")
    val clock = FhClock()
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(200, fhMap("ok", true), fhMap("cache-control", "max-age=1")) }
    val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("ttl", 10000, "now", nowFn(clock))))
    h.op(fhOp("load").path("/w"))
    clock.advance(500)
    h.op(fhOp("load").path("/w"))
    assertEquals(1, rec.calls.size, "expected a hit inside max-age")
    clock.advance(600)
    h.op(fhOp("load").path("/w"))
    assertEquals(2, rec.calls.size, "expected max-age=1 to expire the entry before the ttl")
  }

  @Test
  fun cache_inactiveDoesNotWrap() {
    assumeFeatures("cache")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(CacheFeature(), fhMap("active", false)))
    h.op(fhOp("load").path("/x"))
    h.op(fhOp("load").path("/x"))
    assertEquals(2, rec.calls.size, "expected 2 calls")
  }

  // --- idempotency ----------------------------------------------------------------

  @Test
  fun idempotency_addsKeyToMutatingOps() {
    assumeFeatures("idempotency")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(IdempotencyFeature(), null))
    h.op(fhOp("create").path("/w"))
    assertNotNull(rec.headers(0)["Idempotency-Key"], "expected Idempotency-Key header on create")
  }

  @Test
  fun idempotency_addsKeyByHttpMethod() {
    assumeFeatures("idempotency")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(IdempotencyFeature(), null))
    h.op(fhOp("act").method("PUT").path("/w"))
    assertNotNull(rec.headers(0)["Idempotency-Key"], "expected Idempotency-Key header on PUT")
  }

  @Test
  fun idempotency_leavesReadsUntouched() {
    assumeFeatures("idempotency")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(IdempotencyFeature(), null))
    h.op(fhOp("load").path("/w/1"))
    assertNull(rec.headers(0)["Idempotency-Key"], "expected no Idempotency-Key header on load")
  }

  @Test
  fun idempotency_preservesCallerKeyCustomHeader() {
    assumeFeatures("idempotency")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(IdempotencyFeature(), fhMap("header", "X-Idem")))
    h.op(fhOp("create").path("/w").headers(fhMap("X-Idem", "caller-1")))
    assertEquals("caller-1", rec.headers(0)["X-Idem"], "expected caller key preserved")
  }

  @Test
  fun idempotency_injectedKeygen() {
    assumeFeatures("idempotency")
    val rec = FhRecorder()
    val f = IdempotencyFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("keygen", Supplier<Any?> { "K1" })))
    h.op(fhOp("create").path("/w"))
    assertEquals("K1", rec.headers(0)["Idempotency-Key"], "expected injected key")
    assertEquals(1, f.issued, "expected 1 issued")
    assertEquals("K1", f.last, "expected last K1")
  }

  @Test
  fun idempotency_inactiveIsNoop() {
    assumeFeatures("idempotency")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(IdempotencyFeature(), fhMap("active", false)))
    h.op(fhOp("create").path("/w"))
    assertNull(rec.headers(0)["Idempotency-Key"], "inactive idempotency must not add a key")
  }

  // --- rbac -----------------------------------------------------------------------

  @Test
  fun rbac_deniesBeforeAnyCall() {
    assumeFeatures("rbac")
    val rec = FhRecorder()
    val f = RbacFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("rules", fhMap("widget.remove", "admin"), "permissions", mutableListOf<Any?>())))
    val res = h.op(fhOp("remove").path("/w/1"))
    assertEquals("rbac_denied", fhErrCode(res.err))
    assertEquals(0, rec.calls.size, "expected no network calls")
    assertEquals(1, f.denied, "expected 1 denial")
  }

  @Test
  fun rbac_allowsHeldPermission() {
    assumeFeatures("rbac")
    val perms = mutableListOf<Any?>("admin")
    val h = fhMake(null, fhF(RbacFeature(), fhMap("rules", fhMap("widget.remove", "admin"), "permissions", perms)))
    val res = h.op(fhOp("remove").path("/w/1"))
    assertTrue(res.ok, "expected allow: ${res.err}")
  }

  @Test
  fun rbac_opRuleAndWildcardGrant() {
    assumeFeatures("rbac")
    val perms = mutableListOf<Any?>("*")
    val h = fhMake(null, fhF(RbacFeature(), fhMap("rules", fhMap("load", "read"), "permissions", perms)))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected wildcard grant: ${res.err}")
  }

  @Test
  fun rbac_defaultAllowAndDenyTrue() {
    assumeFeatures("rbac")
    val allow = fhMake(null, fhF(RbacFeature(), fhMap("permissions", mutableListOf<Any?>())))
    val allowRes = allow.op(fhOp("load"))
    assertTrue(allowRes.ok, "expected default allow: ${allowRes.err}")

    val deny = fhMake(null, fhF(RbacFeature(), fhMap("deny", true, "permissions", mutableListOf<Any?>())))
    val denyRes = deny.op(fhOp("load"))
    assertEquals("rbac_denied", fhErrCode(denyRes.err), "expected default deny")
  }

  @Test
  fun rbac_inactiveIsNoop() {
    assumeFeatures("rbac")
    val h = fhMake(null, fhF(RbacFeature(), fhMap("active", false, "deny", true)))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "inactive rbac must not deny: ${res.err}")
  }

  // --- action keys ----------------------------------------------------------------
  // A custom action is `$action` in the request argument, and its keys name
  // it: `<entity>.<op>:<action>`, most specific first.

  private fun akAudio(): MutableMap<String, Any?> = fhMap("\$action", "audio", "id", "e1")

  private fun akRecord(): MutableMap<String, Any?> = fhMap("id", "e1")

  @Test
  fun actionKeys_rbacGrantsRecordRefusesAction() {
    assumeFeatures("rbac")
    val rec = FhRecorder()
    val f = RbacFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap(
      "rules", fhMap("episode.load", "read", "episode.load:audio", "audio"),
      "permissions", mutableListOf<Any?>("read"))))
    val plain = h.op(fhOp("load").entity("episode").reqmatch(akRecord()))
    assertTrue(plain.ok, "expected the record granted: " + plain.err)
    val res = h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertEquals("rbac_denied", fhErrCode(res.err))
    assertTrue(res.err!!.message!!.contains("operation \"load:audio\""),
      "expected the action named: " + res.err!!.message)
    assertEquals(1, rec.calls.size, "expected one network call")
    assertEquals("audio", f.last!!["action"])
  }

  @Test
  fun actionKeys_rbacGrantsActionRefusesRecord() {
    assumeFeatures("rbac")
    val h = fhMake(null, fhF(RbacFeature(), fhMap(
      "rules", fhMap("episode.load", "read", "episode.load:audio", "audio"),
      "permissions", mutableListOf<Any?>("audio"))))
    assertEquals("rbac_denied",
      fhErrCode(h.op(fhOp("load").entity("episode").reqmatch(akRecord())).err))
    val res = h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertTrue(res.ok, "expected the action granted: " + res.err)
  }

  @Test
  fun actionKeys_rbacActionFallsBackToOperation() {
    assumeFeatures("rbac")
    val h = fhMake(null, fhF(RbacFeature(), fhMap(
      "rules", fhMap("episode.load", "read"),
      "permissions", mutableListOf<Any?>())))
    assertEquals("rbac_denied",
      fhErrCode(h.op(fhOp("load").entity("episode").reqmatch(akAudio())).err))
  }

  @Test
  fun actionKeys_rbacDataOpReadsReqdataOnly() {
    assumeFeatures("rbac")
    val h = fhMake(null, fhF(RbacFeature(), fhMap(
      "rules", fhMap("episode.create:upload", "write"),
      "permissions", mutableListOf<Any?>())))
    assertEquals("rbac_denied", fhErrCode(h.op(fhOp("create").entity("episode")
      .reqdata(fhMap("\$action", "upload"))).err))
    val res = h.op(fhOp("create").entity("episode").reqmatch(fhMap("\$action", "upload")))
    assertTrue(res.ok, "expected reqmatch ignored on a data op: " + res.err)
  }

  @Test
  fun actionKeys_metricsCountsActionApart() {
    assumeFeatures("metrics")
    val f = MetricsFeature()
    val h = fhMake(null, fhF(f, null))
    h.op(fhOp("load").entity("episode").reqmatch(akRecord()))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertEquals(3, f.total.count)
    assertEquals(1, f.ops["episode.load"]!!.count)
    assertEquals(2, f.ops["episode.load:audio"]!!.count)
  }

  @Test
  fun actionKeys_auditRecordNamesAction() {
    assumeFeatures("audit")
    val f = AuditFeature()
    val h = fhMake(null, fhF(f, null))
    h.op(fhOp("load").entity("episode").reqmatch(akRecord()))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertFalse(f.records[0].containsKey("action"), "a plain record has no action")
    assertEquals("load", f.records[0]["op"])
    assertEquals("audio", f.records[1]["action"])
    assertEquals("load", f.records[1]["op"])
  }

  @Test
  fun actionKeys_costPricesActionApart() {
    assumeFeatures("cost")
    val sunk = mutableListOf<CostFeature.CostRecord>()
    val f = CostFeature()
    val h = fhMake(null, fhF(f, fhMap(
      "rates", fhMap("episode.load", 1, "episode.load:audio", 5),
      "sink", Consumer<CostFeature.CostRecord> { sunk.add(it) })))
    h.op(fhOp("load").entity("episode").reqmatch(akRecord()))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertEquals(6.0, f.total.amount)
    assertEquals(1, f.ops["episode.load"]!!.calls)
    assertEquals(1.0, f.ops["episode.load"]!!.amount)
    assertEquals(1, f.ops["episode.load:audio"]!!.calls)
    assertEquals(5.0, f.ops["episode.load:audio"]!!.amount)
    assertNull(sunk[0].action, "a plain record has no action")
    assertEquals("audio", sunk[1].action)
    assertEquals("audio", f.last!!.action)
  }

  @Test
  fun actionKeys_costActionFallsBackToOperationRate() {
    assumeFeatures("cost")
    val f = CostFeature()
    val h = fhMake(null, fhF(f, fhMap("rates", fhMap("episode.load", 2, "*", 9))))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertEquals(1, f.ops["episode.load:audio"]!!.calls)
    assertEquals(2.0, f.ops["episode.load:audio"]!!.amount)
  }

  // The caller's action can carry a registered secret; what a consumer reads
  // is cleaned, while a rule or rate still names the raw action.
  private val akSecretValue = "SECRETACTION9"

  private fun akSecret(): MutableMap<String, Any?> = fhMap("\$action", akSecretValue, "id", "e1")

  private fun akWithSecret(h: FhHarness): FhHarness {
    h.utility.cleanAdd(h.rootctx, akSecretValue)
    return h
  }

  private fun akNoSecret(what: String, keys: Iterable<String>) {
    for (key in keys) {
      assertFalse(key.contains(akSecretValue), "$what names the secret: $key")
    }
  }

  @Test
  fun actionKeys_rbacCleansTheRecordedAction() {
    assumeFeatures("rbac")
    val f = RbacFeature()
    val h = akWithSecret(fhMakeWith(null, null, fhF(f, fhMap(
      "rules", fhMap("episode.load:" + akSecretValue, "audio"),
      "permissions", mutableListOf<Any?>()))))
    assertEquals("rbac_denied",
      fhErrCode(h.op(fhOp("load").entity("episode").reqmatch(akSecret())).err))
    assertFalse(f.last!!["action"].toString().contains(akSecretValue),
      "the recorded action is the secret: " + f.last!!["action"])
    assertEquals("[redacted]", f.last!!["action"])
  }

  @Test
  fun actionKeys_metricsCleansTheBucketName() {
    assumeFeatures("metrics")
    val f = MetricsFeature()
    val h = akWithSecret(fhMakeWith(null, null, fhF(f, null)))
    h.op(fhOp("load").entity("episode").reqmatch(akSecret()))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    akNoSecret("metrics.ops", f.ops.keys)
    assertEquals(1, f.ops["episode.load:[redacted]"]!!.count)
    assertEquals(1, f.ops["episode.load:audio"]!!.count)
  }

  @Test
  fun actionKeys_costCleansTheBucketName() {
    assumeFeatures("cost")
    val f = CostFeature()
    val h = akWithSecret(fhMakeWith(null, null, fhF(f, fhMap(
      "rates", fhMap("episode.load:" + akSecretValue, 7, "episode.load", 1)))))
    h.op(fhOp("load").entity("episode").reqmatch(akSecret()))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    akNoSecret("cost.ops", f.ops.keys)
    assertEquals(7.0, f.ops["episode.load:[redacted]"]!!.amount)
    assertEquals(1.0, f.ops["episode.load:audio"]!!.amount)
  }

  @Test
  fun actionKeys_actionAsSensitiveKeyIsMasked() {
    assumeFeatures("rbac", "metrics", "cost")
    val rbac = RbacFeature()
    val metrics = MetricsFeature()
    val cost = CostFeature()
    val h = fhMakeWith(fhMap("clean", fhMap("keys", listOf("action"))), null,
      fhF(rbac, fhMap("rules", fhMap("episode.load:audio", "audio"),
        "permissions", mutableListOf<Any?>("audio"))),
      fhF(metrics, null),
      fhF(cost, fhMap("rates", fhMap("episode.load:audio", 5))))
    val res = h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertTrue(res.ok, "expected the raw action's rule to grant: " + res.err)
    assertEquals("[redacted]", rbac.last!!["action"])
    assertEquals(1, metrics.ops["episode.load:[redacted]"]!!.count)
    assertEquals(5.0, cost.ops["episode.load:[redacted]"]!!.amount)
  }

  // The sequence number is cleaned with the record it numbers.
  @Test
  fun actionKeys_auditSequenceUnderSensitiveKeyIsMasked() {
    assumeFeatures("audit")
    val f = AuditFeature()
    val h = fhMakeWith(fhMap("clean", fhMap("keys", listOf("seq"))), null, fhF(f, null))
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()))
    assertEquals(1, f.records.size, "expected one record")
    assertEquals("[redacted]", f.records[0]["seq"])
  }

  // --- metrics --------------------------------------------------------------------

  @Test
  fun metrics_countsOkAndErrPerOp() {
    assumeFeatures("metrics", "netsim")
    val f = MetricsFeature()
    val h = fhMake(
      null,
      fhF(NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
      fhF(f, null),
    )
    h.op(fhOp("load"))
    h.op(fhOp("load"))
    h.op(fhOp("list"))
    assertEquals(3, f.total.count, "expected total 3")
    assertEquals(2, f.total.ok, "expected 2 ok")
    assertEquals(1, f.total.err, "expected 1 err")
    assertNotNull(f.ops["widget.load"], "expected widget.load bucket")
    assertEquals(2, f.ops["widget.load"]!!.count, "expected widget.load count 2")
  }

  @Test
  fun metrics_injectedClock() {
    assumeFeatures("metrics")
    val clock = FhClock()
    val f = MetricsFeature()
    val h = fhMake(null, fhF(f, fhMap("now", nowFn(clock))))
    h.op(fhOp("load"))
    assertEquals(1, f.total.count, "expected 1 recorded op")
    assertEquals(0L, f.total.totalMs, "expected 0ms with frozen clock")
  }

  @Test
  fun metrics_inactiveRecordsNothing() {
    assumeFeatures("metrics")
    val f = MetricsFeature()
    val h = fhMake(null, fhF(f, fhMap("active", false)))
    h.op(fhOp("load"))
    assertEquals(0, f.total.count, "expected no records")
  }

  // --- sensitive names ------------------------------------------------------------
  // clean masks a value by the name of its field, and an operation or an actor is
  // no field: a name holding a sensitive word reaches the sink in full.

  @Test
  @Suppress("UNCHECKED_CAST")
  fun sensitiveNames_metricsSinkGetsTheCountersOfEachSuchOperation() {
    assumeFeatures("metrics")
    val seen = mutableListOf<MutableMap<String, Any?>>()
    val f = MetricsFeature()
    val h = fhMake(null, fhF(f, fhMap("sink", Consumer<MutableMap<String, Any?>> { seen.add(it) })))
    h.op(fhOp("list").entity("api_key_scope"))
    h.op(fhOp("load").entity("token"))
    assertEquals(2, seen.size)
    val ops = seen[1]["ops"] as Map<String, Any?>
    assertEquals(1, (ops["api_key_scope.list"] as Map<String, Any?>)["count"])
    assertEquals(1, (ops["token.load"] as Map<String, Any?>)["count"])
    assertEquals(2, (seen[1]["total"] as Map<String, Any?>)["count"])
  }

  @Test
  fun sensitiveNames_costSinkGetsEachSuchActorAndOperation() {
    assumeFeatures("cost")
    val sunk = mutableListOf<CostFeature.CostRecord>()
    val f = CostFeature()
    val h = fhMake(null, fhF(f, fhMap(
      "unit", 1,
      "sink", Consumer<CostFeature.CostRecord> { sunk.add(it) })))
    h.op(fhOp("list").entity("api_key_scope").ctrl(fhMap("actor", "token-bot")))
    assertEquals("api_key_scope", sunk[0].entity)
    assertEquals("token-bot", sunk[0].actor)
    assertEquals(1, f.ops["api_key_scope.list"]!!.calls)
    assertEquals(1.0, f.ops["api_key_scope.list"]!!.amount)
    assertEquals(1, f.actors["token-bot"]!!.calls)
    assertEquals(1.0, f.actors["token-bot"]!!.amount)
  }


  // --- telemetry ------------------------------------------------------------------

  @Test
  fun telemetry_opensSpansAndPropagatesHeaders() {
    assumeFeatures("telemetry")
    val rec = FhRecorder()
    val exported = mutableListOf<MutableMap<String, Any?>>()
    val f = TelemetryFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("exporter", Consumer<MutableMap<String, Any?>> { exported.add(it) })))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success: ${res.err}")
    assertEquals(1, f.spans.size, "expected 1 span")
    assertEquals(1, exported.size, "expected 1 export")
    val sent = rec.headers(0)
    assertEquals(f.spans[0]["traceId"], sent["X-Trace-Id"], "expected propagated trace id")
    val traceparent = if (sent["traceparent"] is String) sent["traceparent"] as String else ""
    assertTrue(Regex("^00-.+-.+-01$").containsMatchIn(traceparent), "expected W3C traceparent, got $traceparent")
  }

  @Test
  fun telemetry_recordsFailedSpan() {
    assumeFeatures("telemetry", "netsim")
    val f = TelemetryFeature()
    val h = fhMake(
      null,
      fhF(NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
      fhF(f, null),
    )
    h.op(fhOp("load"))
    assertEquals(1, f.spans.size, "expected 1 span")
    assertEquals(false, f.spans[0]["ok"], "expected failed span")
  }

  @Test
  fun telemetry_injectedIdgenAndClock() {
    assumeFeatures("telemetry")
    val clock = FhClock()
    val f = TelemetryFeature()
    val h = fhMake(null, fhF(f, fhMap("idgen", Function<String, String> { kind -> "$kind-X" }, "now", nowFn(clock))))
    h.op(fhOp("load"))
    assertEquals("trace-X", f.spans[0]["traceId"], "expected injected trace id")
    assertEquals(0L, f.spans[0]["durationMs"], "expected 0ms span with frozen clock")
  }

  @Test
  fun telemetry_keepsTheLastMaxSpans() {
    assumeFeatures("telemetry")
    for ((records, kept, options) in maxCases) {
      var exported = 0
      val f = TelemetryFeature()
      val given = fhMap("exporter", Consumer<MutableMap<String, Any?>> { exported++ })
      given.putAll(options)
      val h = fhMake(null, fhF(f, given))
      for (n in 1..records) {
        h.op(fhOp("load").entity("w$n"))
      }
      assertEquals(listOf(records, kept, 0), listOf(exported, f.spans.size, f.activeSpans))
      assertEquals(if (0 < kept) "w2.load" else null, f.spans.firstOrNull()?.get("name"), "the oldest span went first")
    }
  }

  @Test
  fun telemetry_inactiveRecordsNothing() {
    assumeFeatures("telemetry")
    val f = TelemetryFeature()
    val h = fhMake(null, fhF(f, fhMap("active", false)))
    h.op(fhOp("load"))
    assertEquals(0, f.spans.size, "expected no spans")
  }

  // --- debug ----------------------------------------------------------------------

  @Test
  fun debug_aMaxOfZeroOrBelowKeepsNothing() {
    assumeFeatures("debug")
    for (max in listOf(0, -1)) {
      var seen = 0
      val f = DebugFeature()
      val h = fhMake(null, fhF(f, fhMap("max", max, "onEntry", Consumer<MutableMap<String, Any?>> { seen++ })))
      h.op(fhOp("load"))
      h.op(fhOp("list"))
      assertEquals(listOf(0, 2), listOf(f.entries.size, seen), "max $max")
    }
  }

  @Test
  fun debug_redactsAndHonoursOnEntryMax() {
    assumeFeatures("debug")
    val seen = mutableListOf<MutableMap<String, Any?>>()
    val f = DebugFeature()
    val h = fhMake(null, fhF(f, fhMap("max", 1, "onEntry", Consumer<MutableMap<String, Any?>> { seen.add(it) })))
    h.op(fhOp("load").headers(fhMap("authorization", "Bearer secret")))
    h.op(fhOp("list"))
    assertEquals(1, f.entries.size, "expected ring buffer capped at 1")
    assertEquals(2, seen.size, "expected onEntry for both ops")
    val headers = seen[0]["headers"] as MutableMap<String, Any?>
    assertEquals("[redacted]", headers["authorization"], "expected redacted authorization")
  }

  @Test
  fun debug_capturesFailures() {
    assumeFeatures("debug", "netsim")
    val f = DebugFeature()
    val h = fhMake(
      null,
      fhF(NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
      fhF(f, null),
    )
    h.op(fhOp("load"))
    assertEquals(1, f.entries.size, "expected 1 entry")
    assertEquals(false, f.entries[0]["ok"], "expected failed entry")
  }

  @Test
  fun debug_injectedClockAndCustomRedact() {
    assumeFeatures("debug")
    val clock = FhClock()
    val f = DebugFeature()
    val redact = mutableListOf<Any?>("x-secret")
    val h = fhMake(null, fhF(f, fhMap("now", nowFn(clock), "redact", redact)))
    h.op(fhOp("load").headers(fhMap("x-secret", "hide", "x-ok", "show")))
    val headers = f.entries[0]["headers"] as MutableMap<String, Any?>
    assertEquals("[redacted]", headers["x-secret"], "expected x-secret redacted")
    assertEquals("show", headers["x-ok"], "expected x-ok kept")
  }

  @Test
  fun debug_inactiveRecordsNothing() {
    assumeFeatures("debug")
    val f = DebugFeature()
    val h = fhMake(null, fhF(f, fhMap("active", false)))
    h.op(fhOp("load"))
    assertEquals(0, f.entries.size, "expected no entries")
  }

  @Test
  fun debug_traceOffByDefaultAndOnRecordsContextSpecFetchdef() {
    assumeFeatures("debug")
    val off = DebugFeature()
    fhMake(null, fhF(off, null)).op(fhOp("load"))
    assertEquals(false, off.entries[0].containsKey("trace"), "expected no trace by default")

    val f = DebugFeature()
    val h = fhMake(null, fhF(f, fhMap("trace", true)))
    h.op(fhOp("create").reqdata(fhMap("name", "w1")).query(fhMap("q", "x"))
      .body(fhMap("name", "w1"))
      .headers(fhMap("authorization", "Bearer secret", "x-plain", "kept")))
    val trace = f.entries[0]["trace"] as MutableMap<String, Any?>
    val context = trace["context"] as MutableMap<String, Any?>
    val spec = trace["spec"] as MutableMap<String, Any?>
    val fetchdef = trace["fetchdef"] as MutableMap<String, Any?>
    assertEquals("create", context["op"], "expected the context's operation")
    assertEquals(listOf("name"), context["reqdata"], "expected the reqdata key names")
    assertEquals("POST", spec["method"], "expected the spec's method")
    assertEquals(fhMap("q", "x"), spec["query"], "expected the spec's query")
    assertEquals(fhMap("name", "w1"), spec["body"], "expected the spec's body")
    assertEquals("[redacted]", (spec["headers"] as MutableMap<String, Any?>)["authorization"],
      "expected the spec's authorization redacted")
    assertEquals("POST", fetchdef["method"], "expected the fetch definition's method")
    assertEquals(true, fetchdef["url"].toString().contains("q=x"),
      "expected the fetch definition's url")
    assertEquals("kept", (fetchdef["headers"] as MutableMap<String, Any?>)["x-plain"],
      "expected the fetch definition's headers")
  }

  @Test
  fun debug_traceKeepsTheBodySizeNeverASensitiveField() {
    assumeFeatures("debug")
    val field = "CANARY-PW-j4k8m2n6p0"
    val seen = mutableListOf<MutableMap<String, Any?>>()
    val rec = FhRecorder()
    val f = DebugFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap(
      "trace", true,
      "onEntry", Consumer<MutableMap<String, Any?>> { seen.add(it) })))
    val data = fhMap("name", "w1", "password", field)
    h.op(fhOp("create").reqdata(data).body(data))
    val sent = (rec.calls[0]["fetchdef"] as MutableMap<String, Any?>)["body"]
    assertTrue(sent is String && sent.contains(field), "expected the transport to be handed the field, got $sent")
    for (out in listOf<Any?>(f.entries, seen)) {
      assertFalse(out.toString().contains(field), "the field left the trace: $out")
    }
    val trace = f.entries[0]["trace"] as MutableMap<String, Any?>
    val fetchdef = trace["fetchdef"] as MutableMap<String, Any?>
    assertEquals((sent as String).length, fetchdef["bodySize"], "expected the body's size")
    assertFalse(fetchdef.containsKey("body"), "expected no body, got $fetchdef")
  }

  // --- audit ----------------------------------------------------------------------

  @Test
  fun audit_aMaxOfZeroOrBelowKeepsNothing() {
    assumeFeatures("audit")
    for (max in listOf(0, -1)) {
      var sunk = 0
      val f = AuditFeature()
      val h = fhMake(null, fhF(f, fhMap("max", max, "sink", Consumer<MutableMap<String, Any?>> { sunk++ })))
      h.op(fhOp("load"))
      h.op(fhOp("list"))
      assertEquals(listOf(0, 2), listOf(f.records.size, sunk), "max $max")
    }
  }

  @Test
  fun audit_oneRecordPerOpSinkActor() {
    assumeFeatures("audit", "netsim")
    val sunk = mutableListOf<MutableMap<String, Any?>>()
    val f = AuditFeature()
    val h = fhMake(
      null,
      fhF(NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
      fhF(f, fhMap("actor", "svc", "max", 5, "sink", Consumer<MutableMap<String, Any?>> { sunk.add(it) })),
    )
    h.op(fhOp("remove").path("/w/1"))
    h.op(fhOp("load").ctrl(fhMap("actor", "per-call")))
    assertEquals(2, f.records.size, "expected 2 records")
    assertEquals("error", f.records[0]["outcome"], "expected error outcome")
    assertEquals("svc", f.records[0]["actor"], "expected svc actor")
    assertEquals("per-call", f.records[1]["actor"], "expected per-call actor")
    assertEquals(2, sunk.size, "expected 2 sunk records")
  }

  @Test
  fun audit_defaultActorAnonymous() {
    assumeFeatures("audit")
    val f = AuditFeature()
    val h = fhMake(null, fhF(f, null))
    h.op(fhOp("load"))
    assertEquals("anonymous", f.records[0]["actor"], "expected anonymous actor")
  }

  @Test
  fun audit_injectedClock() {
    assumeFeatures("audit")
    val f = AuditFeature()
    val h = fhMake(null, fhF(f, fhMap("now", LongSupplier { 42L })))
    h.op(fhOp("load"))
    assertEquals(42L, f.records[0]["ts"], "expected ts 42")
  }

  @Test
  fun audit_inactiveRecordsNothing() {
    assumeFeatures("audit")
    val f = AuditFeature()
    val h = fhMake(null, fhF(f, fhMap("active", false)))
    h.op(fhOp("load"))
    assertEquals(0, f.records.size, "expected no records")
  }

  // --- one call, one id -----------------------------------------------------------

  @Test
  fun correlation_telemetryDebugAndAuditCarryOneCallsContextId() {
    assumeFeatures("telemetry", "debug", "audit")
    val telemetry = TelemetryFeature()
    val debug = DebugFeature()
    val audit = AuditFeature()
    val h = fhMake(null, fhF(telemetry, null), fhF(debug, null), fhF(audit, null))
    h.op(fhOp("load"))
    h.op(fhOp("list"))
    val ids = { recs: List<Map<String, Any?>> -> recs.map { it["correlationId"] } }
    val calls = ids(audit.records)
    assertEquals(2, calls.size, "expected one audit record per call")
    assertTrue(calls.all { it is String && "" != it }, "expected a context id per call, got $calls")
    assertNotEquals(calls[0], calls[1], "expected a different id per call")
    assertEquals(calls, ids(telemetry.spans), "expected the spans to carry the audit ids")
    assertEquals(calls, ids(debug.entries), "expected the debug entries to carry the audit ids")
  }

  // --- clienttrack ----------------------------------------------------------------

  @Test
  fun clienttrack_stableClientIdUniqueRequestIdsUa() {
    assumeFeatures("clienttrack")
    val rec = FhRecorder()
    val f = ClienttrackFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("clientName", "Acme", "clientVersion", "2.0.0")))
    h.op(fhOp("load"))
    h.op(fhOp("load"))
    val h0 = rec.headers(0)
    val h1 = rec.headers(1)
    assertEquals("Acme/2.0.0", h0["User-Agent"], "expected Acme/2.0.0 UA")
    assertEquals(h0["X-Client-Id"], h1["X-Client-Id"], "expected stable client id")
    assertNotEquals(h0["X-Request-Id"], h1["X-Request-Id"], "expected fresh request ids")
    assertEquals(2, f.requests, "expected 2 tracked requests")
  }

  @Test
  fun clienttrack_doesNotClobberCallerUa() {
    assumeFeatures("clienttrack")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(ClienttrackFeature(), null))
    h.op(fhOp("load").headers(fhMap("User-Agent", "mine")))
    assertEquals("mine", rec.headers(0)["User-Agent"], "expected caller UA preserved")
  }

  @Test
  fun clienttrack_injectedIdgenFixedSession() {
    assumeFeatures("clienttrack")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(ClienttrackFeature(), fhMap("sessionId", "S1", "idgen", Function<String, String> { kind -> "$kind-1" })))
    h.op(fhOp("load"))
    assertEquals("S1", rec.headers(0)["X-Client-Id"], "expected fixed session")
    assertEquals("request-1", rec.headers(0)["X-Request-Id"], "expected injected request id")
  }

  @Test
  fun clienttrack_inactiveStampsNothing() {
    assumeFeatures("clienttrack")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(ClienttrackFeature(), fhMap("active", false)))
    h.op(fhOp("load"))
    assertNull(rec.headers(0)["X-Client-Id"], "inactive clienttrack must not stamp headers")
  }

  // --- paging ---------------------------------------------------------------------

  // What the config says of a list's paging, the answer the list gets, the
  // requests it sends and the record it leaves. One with `answers` gets them in
  // turn, and its record is that of the last one.
  private val pagingCases = """
    [
      {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
        "res": {"cursor": "c1", "meta": {"after": "c2"}},
        "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
      {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
        "res": {"cursor": "c1", "meta": {"after": ""}},
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
        "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
        "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
        "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
      {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
        "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
        "bodies": [{"page": 1}, {"page": 2}]},
      {"name": "a more flag that wins over a cursor",
        "page": {"cursor": "body.page.end", "more": "body.page.more"},
        "res": {"has_more": true, "page": {"end": "c9", "more": false}},
        "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
      {"name": "a total", "page": {"total": "body.meta.count"},
        "res": {"meta": {"count": 240}},
        "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
      {"name": "a total the header states", "page": {"total": "body.meta.count"},
        "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
        "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
      {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
        "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
        "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
      {"name": "a route that takes a cursor", "query": ["cursor"],
        "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
      {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
        "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
      {"name": "a blank cursor",
        "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
        "urls": ["/w", "/w?cursor=c2"],
        "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
      {"name": "a blank header",
        "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
          {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
        "urls": ["/w", "/w?page=2"],
        "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
      {"name": "a cursor of 0", "query": ["cursor"],
        "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
        "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a next page of 0",
        "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
          {"res": {}, "headers": {"x-next-page": "0"}}],
        "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "a next page of false",
        "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
        "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "more pages by their number", "query": ["page"],
        "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
          {"res": {"has_more": false}}],
        "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "more pages by their number in the body", "fields": ["page"],
        "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
        "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
        "bodies": [{"page": 1}, {"page": 2}]},
      {"name": "more pages and nothing to ask with",
        "answers": [{"res": {"has_more": true}}],
        "urls": ["/w"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
      {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
        "answers": [{"res": {"next": "/w?page=1"}}],
        "urls": ["/w?limit=5&page=1"],
        "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
      {"name": "the page number just asked for", "query": ["page"],
        "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
        "urls": ["/w?page=1", "/w?page=2"],
        "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
      {"name": "a cursor that comes back",
        "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
        "urls": ["/w", "/w?cursor=c2"],
        "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
      {"name": "a scroll until a page is empty", "query": ["cursor"],
        "page": {"cursor": "headers.x-cursor"},
        "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
          {"res": [2], "headers": {"x-cursor": "s1"}},
          {"res": [], "headers": {"x-cursor": "s1"}}],
        "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
        "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
      {"name": "an empty page with a new cursor", "query": ["cursor"],
        "page": {"cursor": "headers.x-cursor"},
        "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
        "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a link beside the cursor just asked for", "query": ["cursor"],
        "answers": [{"res": {"next_cursor": "c2"}},
          {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
        "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
        "paging": {"cursor": null, "hasMore": false}},
      {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
        "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
      {"name": "a cursor beside an empty next cursor",
        "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a link to another origin",
        "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
        "urls": ["/w"],
        "paging": {"next": null, "foreign": "https://other.test/w?page=2",
          "hasMore": false, "unreachable": true}},
      {"name": "a URL for the next page",
        "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
        "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
      {"name": "a path for the next page",
        "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
        "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
      {"name": "a page number where a next is a link", "options": {"next": "url"},
        "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
        "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
      {"name": "a next that is a page number", "query": ["page"],
        "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
        "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
        "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
      {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
        "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
        "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
        "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
        "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
        "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a link inside a next",
        "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
          {"res": {"next": {"page": 4}}}],
        "urls": ["/w", "/w?after=2", "/w?after=3"],
        "paging": {"next": null, "cursor": null, "hasMore": false}},
      {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
        "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
        "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
      {"name": "a next that is a flag", "query": ["page"],
        "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
      {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
        "answers": [{"res": {"meta": {"after": true}}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "an object where a cursor goes in the query", "query": ["cursor"],
        "answers": [{"res": {"next_cursor": {"id": 5}}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
        "body": {"about": "x"},
        "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
          {"res": {"next_cursor": {}}}],
        "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
        "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
      {"name": "a page count", "query": ["page"],
        "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
        "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
        "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
        "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
        "bodies": [{"page": 1}, {"page": 2}]},
      {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
        "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
          {"res": {"pages": [3], "limit": 2, "total": 4}}],
        "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
      {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
        "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
          {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
      {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
        "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
        "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
      {"name": "a page size of 0", "query": ["page"],
        "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
        "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
      {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
        "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
        "urls": ["/w?page=1", "/w?page=2"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a next link whose URL holds a comma", "query": ["page"],
        "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
        "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a next page given as an object", "query": ["page"],
        "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
          {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
        "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
        "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
        "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside a link that is not next", "query": ["page"],
        "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside an empty header", "query": ["page"],
        "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside a next of null", "query": ["page"],
        "answers": [{"res": {"totalPages": 3, "next": null}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
        "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count on a route that takes no page",
        "answers": [{"res": {"totalPages": 3}}],
        "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
        "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
          {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
        "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
        "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
          {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
        "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "a cursor under the name the model records", "query": ["marker"],
        "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
        "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
        "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
        "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
        "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
        "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
        "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
        "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
        "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
        "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a first page an option sets over the one the model records", "query": ["page"],
        "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
        "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
      {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
        "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
        "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
      {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
        "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
        "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
        "answers": [{"res": {"next_page": 2}}, {"res": {}}],
        "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
      {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
        "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
      {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
        "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
          {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
        "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
        "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
      {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
        "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
        "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
      {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
        "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
        "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
    ]
  """

  // A point as the generated config writes it.
  private fun pagingPoint(c: Map<String, Any?>): MutableMap<String, Any?> {
    (c["vars"] as? List<Any?>)?.let { names ->
      return fhMap("kind", "graphql", "method", "POST", "graphql",
        fhMap("vars", names.map { fhMap("name", it) }, "page",
          fhMap("connpath", "data.w", "cursor", "pageInfo.endCursor", "more", "pageInfo.hasNextPage")))
    }
    val transform = fhMap("res", "`body.items`")
    (c["page"] as? Map<String, Any?>)?.let { page ->
      transform["page"] = page.mapValues { if (it.value is String) "`${it.value}`" else it.value }
    }
    val query = (c["query"] as? List<Any?> ?: listOf())
      .map { fhMap("name", it, "orig", it, "kind", "query") }
    val point = fhMap("kind", "http", "method", "GET", "args", fhMap("query", query),
      "transform", transform)
    if (c["fields"] != null) {
      point["method"] = "POST"
      point["fields"] = c["fields"]
    }
    return point
  }

  private fun numbered(): MutableMap<String, Any?> = pagingPoint(fhMap("query", listOf("page")))

  @Test
  fun paging_followsWhatTheConfigSays() {
    assumeFeatures("paging")
    for (c in Json.parse(pagingCases) as List<Map<String, Any?>>) {
      val name = c["name"] as String
      val rec = FhRecorder()
      val answers = c["answers"] as? List<Map<String, Any?>> ?: listOf(c)
      rec.reply = { n, _ ->
        val answer = answers[minOf(n, answers.size) - 1]
        fhResponse(200, answer["res"], answer["headers"] as? Map<String, Any?>)
      }
      val h = fhMake(rec::fetch, fhF(PagingFeature(), c["options"] as? MutableMap<String, Any?>))
      val pg = linkedMapOf<String, Any?>()
      for ((n, url) in (c["urls"] as List<Any?>).withIndex()) {
        val point = pagingPoint(c)
        val body = (c["body"] as? Map<String, Any?>)?.toMutableMap()
        h.op(fhOp("list").method(point["method"] as String).path("/w").point(point)
          .body(body).ctrl(fhMap("paging", pg)))
        assertEquals("http://api.test$url", rec.url(n), name)
        (c["bodies"] as? List<Any?>)?.let {
          assertEquals(it[n], Json.parse(rec.fetchdef(n)["body"] as String), name)
        }
        if (n + 1 < answers.size) {
          assertEquals(true, pg["hasMore"], name)
        } else if (n + 1 == answers.size) {
          for ((part, want) in c["paging"] as Map<String, Any?>) {
            assertEquals(want.toString(), pg[part].toString(), "$name: $part")
          }
        }
      }
    }
  }

  @Test
  fun paging_stampsPageLimitAndReadsHeaders() {
    assumeFeatures("paging")
    val rec = FhRecorder()
    rec.reply = { _, _ ->
      val items = mutableListOf<Any?>(1, 2)
      fhResponse(200, fhMap("items", items), fhMap("x-next-page", "2", "x-total-count", "5", "link", "</w?page=2>; rel=\"next\""))
    }
    val f = PagingFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("limit", 2)))
    val res = h.op(fhOp("list").path("/w").point(numbered()))
    assertTrue(rec.url(0).contains("page=1"), "expected page=1 stamped: ${rec.url(0)}")
    assertTrue(rec.url(0).contains("limit=2"), "expected limit=2 stamped: ${rec.url(0)}")
    val paging = res.result!!.paging!!
    assertEquals(2, paging["nextPage"], "expected nextPage 2")
    assertEquals(5, paging["totalCount"], "expected totalCount 5")
    assertEquals("/w?page=2", paging["next"], "expected link next")
  }

  @Test
  fun paging_bodyCursorAndExplicitCursor() {
    assumeFeatures("paging")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(200, fhMap("nextCursor", "abc", "hasMore", true), null) }
    val h = fhMake(rec::fetch, fhF(PagingFeature(), null))
    val res = h.op(fhOp("list").path("/w").ctrl(fhMap("paging", fhMap("cursor", "xyz"))))
    assertTrue(rec.url(0).contains("cursor=xyz"), "expected cursor=xyz stamped: ${rec.url(0)}")
    assertEquals("abc", res.result!!.paging!!["cursor"], "expected body cursor")
    assertEquals(true, res.result!!.paging!!["hasMore"], "expected hasMore")
  }

  // The documented hasMore loop, one request per page.
  private fun pagingWalk(
    options: MutableMap<String, Any?>? = null,
    reply: (Int) -> Any?,
  ): Pair<List<String>, MutableMap<String, Any?>> {
    val rec = FhRecorder()
    rec.reply = { n, _ -> reply(n) }
    val h = fhMake(rec::fetch, fhF(PagingFeature(), options))
    val paging = linkedMapOf<String, Any?>()
    val ctrl = fhMap("paging", paging)
    h.op(fhOp("list").path("/w").point(numbered()).ctrl(ctrl))
    while (paging["hasMore"] == true && rec.calls.size < 4) {
      h.op(fhOp("list").path("/w").point(numbered()).ctrl(ctrl))
    }
    return Pair(rec.calls.indices.map { rec.url(it) }, paging)
  }

  @Test
  fun paging_bodyNextIsSentAsTheCursor() {
    assumeFeatures("paging")
    val pages = listOf("c3", "c6", null)
    val (urls, paging) = pagingWalk { n -> fhResponse(200, fhMap("next", pages[n - 1]), null) }
    assertEquals(listOf("http://api.test/w?page=1", "http://api.test/w?cursor=c3",
      "http://api.test/w?cursor=c6"), urls)
    assertEquals(false, paging["hasMore"])
  }

  @Test
  fun paging_bodyNextUrlIsTheNextRequest() {
    assumeFeatures("paging")
    val pages = listOf("http://api.test/v2/w?cursor=c%2F3&limit=3", "/v2/w?cursor=c6", null)
    val (urls, paging) = pagingWalk { n -> fhResponse(200, fhMap("next", pages[n - 1]), null) }
    assertEquals(listOf("http://api.test/w?page=1", "http://api.test/v2/w?cursor=c%2F3&limit=3",
      "http://api.test/v2/w?cursor=c6"), urls)
    assertEquals(false, paging["hasMore"])
  }

  @Test
  fun paging_linkNextUrlIsTheNextRequest() {
    assumeFeatures("paging")
    val links = listOf("<http://api.test/w?after=b3>; rel=\"next\"", "</w?after=b6>; rel=\"next\"")
    val (urls, paging) = pagingWalk { n ->
      fhResponse(200, mutableListOf<Any?>(), if (n <= links.size) fhMap("link", links[n - 1]) else null)
    }
    assertEquals(listOf("http://api.test/w?page=1", "http://api.test/w?after=b3",
      "http://api.test/w?after=b6"), urls)
    assertEquals(false, paging["hasMore"])
  }

  @Test
  fun paging_queryOnlyLinkKeepsThePath() {
    assumeFeatures("paging")
    val links = listOf("</v1/items?page=2>; rel=\"next\"", "<?page=3>; rel=\"next\"")
    val (urls, _) = pagingWalk { n ->
      fhResponse(200, mutableListOf<Any?>(), if (n <= links.size) fhMap("link", links[n - 1]) else null)
    }
    assertEquals(listOf("http://api.test/w?page=1", "http://api.test/v1/items?page=2",
      "http://api.test/v1/items?page=3"), urls)
  }

  @Test
  fun paging_pathRelativeLinkResolvesAgainstTheRequest() {
    assumeFeatures("paging")
    val links = listOf("</v1/items?page=2>; rel=\"next\"", "<more?page=3>; rel=\"next\"")
    val (urls, _) = pagingWalk { n ->
      fhResponse(200, mutableListOf<Any?>(), if (n <= links.size) fhMap("link", links[n - 1]) else null)
    }
    assertEquals(listOf("http://api.test/w?page=1", "http://api.test/v1/items?page=2",
      "http://api.test/v1/more?page=3"), urls)
  }

  @Test
  fun paging_foreignLinkEndsTheWalk() {
    assumeFeatures("paging")
    val (urls, paging) = pagingWalk { _ ->
      fhResponse(200, mutableListOf<Any?>(), fhMap("link", "<https://elsewhere.test/w?after=b3>; rel=\"next\""))
    }
    assertEquals(listOf("http://api.test/w?page=1"), urls)
    assertEquals(false, paging["hasMore"])
    assertEquals("https://elsewhere.test/w?after=b3", paging["foreign"])
  }

  @Test
  fun paging_cursorModeSendsASlashCursor() {
    assumeFeatures("paging")
    val pages = listOf("/c3", null)
    val (urls, paging) = pagingWalk(fhMap("next", "cursor")) { n -> fhResponse(200, fhMap("next", pages[n - 1]), null) }
    assertEquals(listOf("http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3"), urls)
    assertEquals(false, paging["hasMore"])
  }

  @Test
  fun paging_nonListNotPaged() {
    assumeFeatures("paging")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(PagingFeature(), null))
    h.op(fhOp("load").path("/w/1").point(numbered()))
    assertFalse(rec.url(0).contains("page="), "expected no page param: ${rec.url(0)}")
  }

  @Test
  fun paging_inactiveStampsNothing() {
    assumeFeatures("paging")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(PagingFeature(), fhMap("active", false)))
    h.op(fhOp("list").path("/w").point(numbered()))
    assertFalse(rec.url(0).contains("page="), "inactive paging must not stamp: ${rec.url(0)}")
  }

  @Test
  fun paging_aLinkToAServerTheOperationDeclaresIsFollowedThere() {
    assumeFeatures("paging")
    val point = fhMap("servers", listOf(fhMap("url", "https://files.api.test/v1")))
    val rec = FhRecorder()
    rec.reply = { n, _ ->
      if (1 == n) fhResponse(200, listOf(1),
        fhMap("link", "<https://files.api.test/v1/widget?after=b3>; rel=\"next\""))
      else fhResponse(200, listOf(2), null)
    }
    val h = fhMake(rec::fetch, fhF(PagingFeature(), null))
    val pg = linkedMapOf<String, Any?>()
    val ctrl = fhMap("paging", pg)
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point))
    assertNull(pg["foreign"], "a declared server's link was not followed")
    assertEquals(true, pg["hasMore"])
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point))
    assertEquals(listOf("http://api.test/widget", "https://files.api.test/v1/widget?after=b3"),
      listOf(rec.url(0), rec.url(1)))
    assertEquals(false, pg["hasMore"])

    val other = FhRecorder()
    other.reply = { _, _ ->
      fhResponse(200, listOf(1), fhMap("link", "<https://files.api.test/v1/widget?after=b3>; rel=\"next\""))
    }
    val without = fhMake(other::fetch, fhF(PagingFeature(), null))
    val alone = linkedMapOf<String, Any?>()
    without.op(fhOp("list").path("/widget").ctrl(fhMap("paging", alone)))
    assertEquals("https://files.api.test/v1/widget?after=b3", alone["foreign"])
    assertEquals(false, alone["hasMore"])
  }

  @Test
  fun paging_aPathInALinkFromADeclaredServerItFollowedStaysOnThatServer() {
    assumeFeatures("paging")
    val point = fhMap("servers", listOf(fhMap("url", "https://files.api.test/v1")))
    val links = listOf("<https://files.api.test/v1/widget?after=b3>; rel=\"next\"",
      "</v1/widget?after=c4>; rel=\"next\"")
    val rec = FhRecorder()
    rec.reply = { n, _ -> fhResponse(200, listOf(n), if (n <= links.size) fhMap("link", links[n - 1]) else null) }
    val h = fhMake(rec::fetch, fhF(PagingFeature(), null))
    val pg = linkedMapOf<String, Any?>()
    val ctrl = fhMap("paging", pg)
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point))
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point))
    assertEquals("https://files.api.test/v1/widget?after=c4", pg["next"])
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point))
    assertEquals(listOf("http://api.test/widget", "https://files.api.test/v1/widget?after=b3",
      "https://files.api.test/v1/widget?after=c4"), listOf(rec.url(0), rec.url(1), rec.url(2)))
    assertEquals(false, pg["hasMore"])
  }

  // --- requests to other origins -----------------------------------------------

  private fun call(h: FhHarness, point: MutableMap<String, Any?>?): Context {
    val ctx = h.utility.makeContext(fhMap("opname", "load"), h.rootctx)
    ctx.point = point
    return ctx
  }

  // As a transport that followed a redirect reports the answer: with the URL
  // it came from.
  private fun landed(url: String?, cost: Any?): MutableMap<String, Any?> {
    val res = fhResponse(200, fhMap("ok", true), fhMap("x-cost", cost.toString()))
    if (null != url) {
      res["url"] = url
    }
    return res
  }

  private fun status(res: Any?): Any? = (res as Map<*, *>)["status"]

  @Test
  fun origin_costRatelimitAndCacheLeaveABareRequestOutOfWhatTheyCount() {
    assumeFeatures("cost", "ratelimit", "cache")
    val sent = Collections.synchronizedList(mutableListOf<String>())
    val clock = FhClock()
    val cost = CostFeature()
    val ratelimit = RatelimitFeature()
    val cache = CacheFeature()
    val h = fhMake({ _, url, fetchdef ->
      sent.add((if (isBare(fetchdef)) "bare " else "api ") + url)
      landed(null, 5)
    },
      fhF(cost, fhMap("header", "x-cost")),
      fhF(ratelimit, fhMap("rate", 1, "burst", 3, "now", nowFn(clock), "sleep", sleepFn(clock))),
      fhF(cache, fhMap("ttl", 10000)))

    repeat(4) {
      assertEquals(200, status(bareRequest(call(h, null), "http://files.elsewhere.test/file", fhMap("method", "GET"))))
    }
    assertEquals(Collections.nCopies(4, "bare http://files.elsewhere.test/file"), sent.toList())
    assertEquals(0, cost.total.attempts)
    assertNull(cost.last)
    assertEquals(0, ratelimit.throttled)
    assertEquals(0, cache.hit + cache.miss)

    repeat(4) {
      h.utility.fetcher(call(h, null), "http://api.test/ok", fhMap("method", "GET", "headers", fhMap()))
    }
    assertEquals(listOf("api http://api.test/ok"), sent.toList().subList(4, sent.size))
    assertEquals(1, cost.total.attempts)
    assertEquals("header", cost.last!!.source)
    assertEquals(3, cache.hit)
    assertEquals(1, cache.miss)
  }

  @Test
  fun origin_ratelimitPacesTheApisRequestsAlone() {
    assumeFeatures("ratelimit")
    val clock = FhClock()
    val ratelimit = RatelimitFeature()
    val h = fhMake({ _, _, _ -> landed(null, 0) },
      fhF(ratelimit, fhMap("rate", 1, "burst", 3, "now", nowFn(clock), "sleep", sleepFn(clock))))
    repeat(4) {
      bareRequest(call(h, null), "http://files.elsewhere.test/file", fhMap("method", "GET"))
    }
    assertEquals(0, ratelimit.throttled)
    repeat(4) {
      h.utility.fetcher(call(h, null), "http://api.test/ok", fhMap("method", "GET", "headers", fhMap()))
    }
    assertEquals(1, ratelimit.throttled)
  }

  @Test
  fun origin_everyFeatureThatWrapsTheTransportPassesABareRequestOnUntouched() {
    val features = linkedMapOf<String, () -> FeatureHarness.FhFeature>(
      "cache" to { fhF(CacheFeature(), null) },
      "cost" to { fhF(CostFeature(), fhMap("header", "x-cost")) },
      "netsim" to { fhF(NetsimFeature(), null) },
      "proxy" to { fhF(ProxyFeature(), fhMap("url", "http://proxy.example.test:3128")) },
      "ratelimit" to { fhF(RatelimitFeature(), fhMap("rate", 100)) },
      "retry" to { fhF(RetryFeature(), null) },
      "timeout" to { fhF(TimeoutFeature(), fhMap("ms", 5000)) },
    )
    for ((name, make) in features) {
      assumeFeatures(name)
      val sent = Collections.synchronizedList(mutableListOf<MutableMap<String, Any?>>())
      val h = fhMake({ _, url, fetchdef ->
        sent.add(fhMap("url", url, "def", fetchdef))
        fhResponse(403, fhMap(), null)
      }, make())
      val stated = fhMap("content-type", "application/octet-stream", "range", "bytes=0-9")
      val res = bareRequest(call(h, null), "http://files.elsewhere.test/denied",
        fhMap("method", "GET", "headers", LinkedHashMap(stated)))
      assertEquals(403, status(res), name)
      assertEquals(1, sent.size, "$name: sent ${sent.size} times")
      val def = sent[0]["def"] as Map<String, Any?>
      assertEquals(stated, def["headers"], name)
      assertTrue(isBare(def), name)
    }
  }

  @Test
  fun origin_costReadsAPriceOnlyFromAnAnswerOnTheApisOrigins() {
    assumeFeatures("cost")
    val point = fhMap("servers", listOf(fhMap("url", "https://files.api.test/v1")))
    val cases = listOf(
      Triple("http://api.test/landed", point, "header"),
      Triple("https://files.api.test/landed", point, "header"),
      Triple("https://elsewhere.test/landed", point, "unit"),
      Triple("https://files.api.test/landed", fhMap(), "unit"),
    )
    for ((url, pointed, source) in cases) {
      val cost = CostFeature()
      val h = fhMake({ _, _, _ -> landed(url, 5) }, fhF(cost, fhMap("header", "x-cost", "unit", 1)))
      h.utility.fetcher(call(h, pointed), "http://api.test/up", fhMap("method", "GET", "headers", fhMap()))
      assertEquals(source, cost.last!!.source, "$url $pointed")
    }
  }

  @Test
  fun origin_costReadsAPriceFromAnAnswerThatNamesNoOrigin() {
    assumeFeatures("cost")
    for (base in listOf("", "http://api.test")) {
      val cost = CostFeature()
      val h = fhMakeWith(fhMap("base", base), { _, _, _ -> landed(null, 5) },
        fhF(cost, fhMap("header", "x-cost", "unit", 1)))
      h.utility.fetcher(call(h, null), "/widget/w1", fhMap("method", "GET", "headers", fhMap()))
      assertEquals("header", cost.last!!.source, base)
    }
  }

  @Test
  fun origin_behindTheCacheCostStillReadsNoPriceFromAnAnswerAnotherOriginGave() {
    assumeFeatures("cost", "cache")
    val cost = CostFeature()
    val cache = CacheFeature()
    val h = fhMake({ _, _, _ -> landed("https://elsewhere.test/landed", 5) },
      fhF(cache, fhMap("ttl", 10000)),
      fhF(cost, fhMap("header", "x-cost", "unit", 1)))
    for (round in listOf("stored", "replayed")) {
      val res = h.utility.fetcher(call(h, null), "http://api.test/up-other", fhMap("method", "GET", "headers", fhMap()))
      assertEquals(200, status(res), round)
      assertEquals("https://elsewhere.test/landed", (res as Map<*, *>)["url"], round)
      assertEquals("unit", cost.last!!.source, round)
    }
    assertEquals(1, cache.hit)
  }

  // --- streaming ------------------------------------------------------------------

  @Test
  fun streaming_streamsListItems() {
    assumeFeatures("streaming")
    val clock = FhClock()
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(200, mutableListOf<Any?>("a", "b", "c"), null) }
    val h = fhMake(rec::fetch, fhF(StreamingFeature(), fhMap("chunkDelay", 5, "sleep", sleepFn(clock))))
    val res = h.op(fhOp("list").path("/w"))
    assertTrue(res.result!!.streaming, "expected streaming result")
    val seen = mutableListOf<Any?>()
    val it = res.result!!.stream!!.get()
    while (it.hasNext()) {
      seen.add(it.next())
    }
    assertEquals(listOf("a", "b", "c"), seen, "expected streamed items")
    assertEquals(15L, clock.t, "expected 15ms paced delay")
  }

  @Test
  fun streaming_batchesWithChunkSize() {
    assumeFeatures("streaming")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(200, mutableListOf<Any?>(1, 2, 3, 4, 5), null) }
    val h = fhMake(rec::fetch, fhF(StreamingFeature(), fhMap("chunkSize", 2)))
    val res = h.op(fhOp("list").path("/w"))
    val batches = mutableListOf<Any?>()
    val it = res.result!!.stream!!.get()
    while (it.hasNext()) {
      batches.add(it.next())
    }
    assertEquals(listOf(listOf(1, 2), listOf(3, 4), listOf(5)), batches, "expected chunked batches")
  }

  @Test
  fun streaming_failedResultIsNotStreamed() {
    assumeFeatures("streaming")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(503, mutableListOf<Any?>(), null) }
    val f = StreamingFeature()
    val h = fhMake(rec::fetch, fhF(f, null))
    val res = h.op(fhOp("list").path("/w"))
    assertFalse(res.result!!.streaming, "a failed result must keep no stream")
    assertNull(res.result!!.stream, "a failed result must keep no stream fn")
    assertEquals(0, f.opened, "expected no opened streams")
  }

  @Test
  fun streaming_emptyListStreamsNothing() {
    assumeFeatures("streaming")
    val rec = FhRecorder()
    rec.reply = { _, _ -> fhResponse(200, mutableListOf<Any?>(), null) }
    val h = fhMake(rec::fetch, fhF(StreamingFeature(), null))
    val res = h.op(fhOp("list").path("/w"))
    assertFalse(res.result!!.stream!!.get().hasNext(), "an empty list streams nothing")
  }

  @Test
  fun streaming_nonListNotStreamed() {
    assumeFeatures("streaming")
    val h = fhMake(null, fhF(StreamingFeature(), null))
    val res = h.op(fhOp("load"))
    assertFalse(res.result!!.streaming, "expected no stream on a non-list op")
    assertNull(res.result!!.stream, "expected no stream fn on a non-list op")
  }

  @Test
  fun streaming_inactiveIsNoop() {
    assumeFeatures("streaming")
    val f = StreamingFeature()
    val h = fhMake(null, fhF(f, fhMap("active", false)))
    val res = h.op(fhOp("list").path("/w"))
    assertFalse(res.result!!.streaming, "inactive streaming must not attach")
    assertEquals(0, f.opened, "expected no opened streams")
  }

  // --- proxy ----------------------------------------------------------------------

  @Test
  fun proxy_routesThroughProxy() {
    assumeFeatures("proxy")
    val rec = FhRecorder()
    val f = ProxyFeature()
    val h = fhMake(rec::fetch, fhF(f, fhMap("url", "http://proxy:8080")))
    h.op(fhOp("load"))
    assertEquals("http://proxy:8080", rec.fetchdef(0)["proxy"], "expected proxy annotation")
    assertEquals(1, f.routed, "expected 1 routed call")
  }

  @Test
  fun proxy_bypassesNoProxyHosts() {
    assumeFeatures("proxy")
    val rec = FhRecorder()
    val noProxy = mutableListOf<Any?>("api.test")
    val h = fhMake(rec::fetch, fhF(ProxyFeature(), fhMap("url", "http://proxy:8080", "noProxy", noProxy)))
    h.op(fhOp("load"))
    assertNull(rec.fetchdef(0)["proxy"], "expected noProxy bypass")
  }

  // A JVM cannot set its own environment, so the probe runs in a child JVM.
  @Test
  fun proxy_fromEnvFillsAnEmptyOption() {
    assumeFeatures("proxy")
    val pb = ProcessBuilder(
      ProcessHandle.current().info().command().orElse("java"),
      "-Xmx${Runtime.getRuntime().maxMemory() / 1048576}m", "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1",
      "-cp", System.getProperty("java.class.path"), ProxyEnvProbe::class.java.name,
    )
    pb.environment()["HTTPS_PROXY"] = "http://env-proxy:8080"
    pb.environment()["NO_PROXY"] = "api.test"
    pb.redirectError(ProcessBuilder.Redirect.INHERIT)
    val proc = pb.start()
    val out = proc.inputStream.readAllBytes().toString(Charsets.UTF_8)
    assertEquals(0, proc.waitFor(), out)
    assertEquals("[] null\n[other.test] http://env-proxy:8080\n", out)
  }

  object ProxyEnvProbe {
    @JvmStatic
    fun main(args: Array<String>) {
      for (noProxy in listOf(mutableListOf<Any?>(), mutableListOf<Any?>("other.test"))) {
        val rec = FhRecorder()
        val h = fhMake(rec::fetch, fhF(ProxyFeature(), fhMap("fromEnv", true, "url", "", "noProxy", noProxy)))
        h.op(fhOp("load"))
        print("$noProxy ${rec.fetchdef(0)["proxy"]}\n")
      }
    }
  }

  @Test
  fun proxy_anEmptyUrlIsNoUrl() {
    assumeFeatures("proxy")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(ProxyFeature(), fhMap("url", "", "noProxy", mutableListOf<Any?>())))
    h.op(fhOp("load"))
    assertNull(rec.fetchdef(0)["proxy"], "an empty url must not route")
  }

  @Test
  fun proxy_noUrlIsNoop() {
    assumeFeatures("proxy")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(ProxyFeature(), null))
    h.op(fhOp("load"))
    assertNull(rec.fetchdef(0)["proxy"], "expected no proxy annotation")
  }

  @Test
  fun proxy_inactiveDoesNotWrap() {
    assumeFeatures("proxy")
    val rec = FhRecorder()
    val h = fhMake(rec::fetch, fhF(ProxyFeature(), fhMap("active", false, "url", "http://proxy:8080")))
    h.op(fhOp("load"))
    assertNull(rec.fetchdef(0)["proxy"], "inactive proxy must not route")
  }

  // --- composition ----------------------------------------------------------------

  @Test
  fun composition_cacheHitSkipsSimulatedFailure() {
    assumeFeatures("cache", "netsim")
    val nf = NetsimFeature()
    val h = fhMake(
      null,
      fhF(nf, fhMap("failEvery", 2)),
      fhF(CacheFeature(), fhMap("ttl", 10000)),
    )
    val a = h.op(fhOp("load").path("/w"))
    assertTrue(a.ok, "first load should succeed: ${a.err}")
    val b = h.op(fhOp("load").path("/w"))
    assertTrue(b.ok, "second load should hit the cache: ${b.err}")
    assertEquals(1, nf.calls, "expected 1 simulated call")
  }

  // --- file transfers ----------------------------------------------------------

  private fun transferDef(method: String, body: Any?, direction: String): MutableMap<String, Any?> {
    val def = fhMap("method", method, "headers", linkedMapOf<String, Any?>())
    if (body != null) {
      def["body"] = body
    }
    def["transfer"] = fhMap("direction", direction, "slot", "audio")
    return def
  }

  private fun retrying(rec: FhRecorder): FhHarness {
    val clock = FhClock()
    return fhMake({ c, u, d -> rec.fetch(c, u, d) }, fhF(RetryFeature(), fhMap("retries", 3,
      "minDelay", 1, "jitter", false, "sleep", sleepFn(clock))))
  }

  private fun send(h: FhHarness, def: MutableMap<String, Any?>): Any? =
    h.utility.fetcher(h.rootctx, "http://api.test/episode/e1/audio", def)

  private fun statuses(rec: FhRecorder, vararg codes: Int): MutableList<ByteArray> {
    val bodies = mutableListOf<ByteArray>()
    rec.reply = { n, fetchdef ->
      val body = fetchdef["body"]
      bodies.add(if (body is java.io.InputStream) body.readAllBytes() else body as ByteArray)
      fhResponse(codes[minOf(n, codes.size) - 1], fhMap("ok", true), null)
    }
    return bodies
  }

  @Test
  fun retry_aStreamIsSentAgainFromItsReopenEachTime() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    val bodies = statuses(rec, 503, 503, 200)
    val opened = mutableListOf<java.io.InputStream>()
    val def = transferDef("PUT", java.io.ByteArrayInputStream(byteArrayOf(1, 2, 3)), "write")
    def["reopen"] = {
      val fresh = java.io.ByteArrayInputStream(byteArrayOf(1, 2, 3))
      opened.add(fresh)
      fresh
    }
    val res = send(retrying(rec), def) as Map<String, Any?>
    assertEquals(200, res["status"])
    assertEquals(2, opened.size, "reopen was not called for each retry")
    assertEquals(3, bodies.size)
    for (body in bodies) {
      assertEquals(listOf<Byte>(1, 2, 3), body.toList(), "a body was not sent whole")
    }
    assertNotSame(rec.fetchdef(1)["body"], rec.fetchdef(2)["body"])
  }

  @Test
  fun retry_aStreamWithoutReopenIsSpent() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    statuses(rec, 503)
    var err: RuntimeException? = null
    try {
      send(retrying(rec), transferDef("PUT", java.io.ByteArrayInputStream(byteArrayOf(1)), "write"))
    } catch (e: RuntimeException) {
      err = e
    }
    assertNotNull(err, "a spent stream was not refused")
    assertEquals("binary_source_spent", fhErrCode(err))
    assertTrue(err!!.message!!.contains("status 503"), err.message)
    assertTrue(err.message!!.contains("cannot be sent again"), err.message)
    assertEquals(503, (err.cause as KOTLINPACKAGE.core.SdkError).status)
    assertEquals(1, rec.calls.size)
  }

  @Test
  fun retry_anAnswerRetryTriesAgainAfterIsLetGoOnce() {
    assumeFeatures("retry")
    val bodies = mutableListOf<FhLetGo>()
    val clock = FhClock()
    val h = fhMake({ _, _, _ ->
      bodies.add(FhLetGo())
      fhHeld(if (bodies.size < 3) 503 else 200, bodies[bodies.size - 1])
    }, fhF(RetryFeature(), fhMap("retries", 3, "minDelay", 1, "jitter", false,
      "sleep", sleepFn(clock))))
    val res = h.op(fhOp("load"))
    assertTrue(res.ok, "expected success after retries: ${res.err}")
    val released = bodies.map { it.count() }
    assertEquals(listOf(1, 1, 0), released, "the answers were let go $released time(s)")
  }

  @Test
  fun retry_anAnswerASpentStreamIsNotSentAgainForIsLetGoOnce() {
    assumeFeatures("retry")
    val body = FhLetGo()
    val h = fhMake({ _, _, _ -> fhHeld(503, body) },
      fhF(RetryFeature(), fhMap("retries", 3, "minDelay", 0)))
    var err: RuntimeException? = null
    try {
      send(h, transferDef("PUT", java.io.ByteArrayInputStream(byteArrayOf(1)), "write"))
    } catch (e: RuntimeException) {
      err = e
    }
    assertEquals("binary_source_spent", fhErrCode(err), err.toString())
    assertEquals(1, body.count(), "the answer was let go ${body.count()} time(s)")
  }

  @Test
  fun retry_anAnswerInHandWhenTheWaitIsAbortedIsLetGoOnce() {
    assumeFeatures("retry")
    val body = FhLetGo()
    val signal = CompletableFuture<Any?>()
    val h = fhMake({ _, _, _ -> fhHeld(503, body) },
      fhF(RetryFeature(), fhMap("retries", 3, "minDelay", 1, "jitter", false,
        "sleep", IntConsumer { signal.complete(null) })))
    var err: RuntimeException? = null
    try {
      send(h, fhMap("method", "GET", "signal", signal))
    } catch (e: RuntimeException) {
      err = e
    }
    assertEquals("request_aborted", fhErrCode(err), err.toString())
    assertEquals(1, body.count(), "the answer was let go ${body.count()} time(s)")
  }

  @Test
  fun retry_aStreamedPostIsRetriedOnlyUnderAKey() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    statuses(rec, 503, 200)
    val def = transferDef("POST", java.io.ByteArrayInputStream(byteArrayOf(1)), "write")
    def["reopen"] = { java.io.ByteArrayInputStream(byteArrayOf(1)) }
    val res = send(retrying(rec), def) as Map<String, Any?>
    assertEquals(503, res["status"])
    assertEquals(1, rec.calls.size)

    val keyed = FhRecorder()
    statuses(keyed, 503, 200)
    val again = transferDef("POST", java.io.ByteArrayInputStream(byteArrayOf(1)), "write")
    again["reopen"] = { java.io.ByteArrayInputStream(byteArrayOf(1)) }
    (again["headers"] as MutableMap<String, Any?>)["Idempotency-Key"] = "k1"
    assertEquals(200, (send(retrying(keyed), again) as Map<String, Any?>)["status"])
    assertEquals(2, keyed.calls.size)
  }

  @Test
  fun retry_bytesAreRetriedAsBefore() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    statuses(rec, 503, 503, 200)
    val res = send(retrying(rec), transferDef("POST", byteArrayOf(1, 2), "write")) as Map<String, Any?>
    assertEquals(200, res["status"])
    assertEquals(3, rec.calls.size)
  }

  @Test
  fun retry_aBodyThatBreaksAfterTheStatusIsNotRetried() {
    assumeFeatures("retry")
    val rec = FhRecorder()
    rec.reply = { _, _ ->
      val res = fhResponse(200, null, null)
      res["body"] = object : java.io.InputStream() {
        private var sent = 0

        override fun read(): Int {
          if (2 <= this.sent) {
            throw java.io.IOException("half")
          }
          this.sent++
          return 'h'.code
        }
      }
      res
    }
    val res = send(retrying(rec), transferDef("GET", null, "read")) as Map<String, Any?>
    assertEquals(200, res["status"])
    assertEquals(1, rec.calls.size)
    var err: Exception? = null
    try {
      (res["body"] as java.io.InputStream).readAllBytes()
    } catch (e: Exception) {
      err = e
    }
    assertNotNull(err, "the broken body read whole")
  }

  private fun transferOp(op: String, action: String?, transfer: MutableMap<String, Any?>?,
    body: Any?): FhOpSpec {
    val spec = fhOp(op).entity("episode")
    if (action != null) {
      if ("load" == op) {
        spec.reqmatch(fhMap("id", "e1", "\$action", action))
      } else {
        spec.reqdata(fhMap("id", "e1", "\$action", action))
      }
    }
    if (transfer != null) {
      spec.ctrl(fhMap("transfer", transfer))
    }
    if (body != null) {
      spec.body(body)
    }
    return spec
  }

  @Test
  fun metricsAndAudit_countTheBytesATransferMoved() {
    assumeFeatures("metrics", "audit")
    val metrics = MetricsFeature()
    val audit = AuditFeature()
    val h = fhMake(null, fhF(metrics, null), fhF(audit, null))
    h.op(transferOp("load", "audio", fhMap("direction", "read", "slot", "audio", "count", 5), null))
    h.op(transferOp("load", "audio", fhMap("direction", "read", "slot", "audio",
      "bytes", byteArrayOf(1, 2, 3)), null))
    h.op(transferOp("update", "audio", fhMap("direction", "write", "slot", "audio"),
      byteArrayOf(1, 2, 3, 4)))
    h.op(fhOp("list").entity("episode"))

    assertEquals(fhMap("read", 8L, "written", 4L), metrics.total.bytes)
    assertEquals(fhMap("read", 8L, "written", 0L), metrics.ops["episode.load:audio"]!!.bytes)
    assertNull(metrics.ops["episode.list"]!!.bytes)

    val seen = mutableListOf<List<Any?>>()
    for (rec in audit.records) {
      val row = mutableListOf<Any?>(rec["op"])
      if (rec.containsKey("slot")) {
        row.add(rec["slot"])
        row.add((rec["bytes"] as Number).toLong())
      }
      assertEquals(rec.containsKey("slot"), rec.containsKey("bytes"))
      seen.add(row)
    }
    assertEquals(listOf(listOf("load", "audio", 5L), listOf("load", "audio", 3L),
      listOf("update", "audio", 4L), listOf("list")), seen)
    for (rec in audit.records) {
      assertFalse(rec.values.any { it is ByteArray }, "a record held bytes")
    }
  }

  // The `$OPEN` markers removed, as strict mode closes the spec.
  private fun closed(node: Any?): Any? = when (node) {
    is Map<*, *> -> linkedMapOf<String, Any?>().also { out ->
      for ((k, v) in node) {
        if (96.toChar() + "\$OPEN" + 96.toChar() != k.toString()) out[k.toString()] = closed(v)
      }
    }
    else -> node
  }

  // The validate feature's spec for one create, as the model would declare it.
  private fun validating(options: MutableMap<String, Any?>): ValidateFeature {
    val f = ValidateFeature()
    fhMake(null, fhF(f, options))
    val spec = linkedMapOf<String, Any?>(96.toChar() + "\$OPEN" + 96.toChar() to true,
      "title" to "`\$STRING`", "audio" to "`\$STRING`")
    var espec: Any? = fhMap("episode", fhMap("op", fhMap("create", spec)))
    if (true == options["strict"]) {
      espec = closed(espec)
    }
    val field = ValidateFeature::class.java.getDeclaredField("spec")
    field.isAccessible = true
    field.set(f, espec)
    return f
  }

  @Test
  fun validate_anActionIsHeldToWhatItsOwnRouteTakes() {
    assumeFeatures("validate")
    val f = ValidateFeature()
    val h = fhMake(null, fhF(f, fhMap("active", true)))
    val field = ValidateFeature::class.java.getDeclaredField("spec")
    field.isAccessible = true
    field.set(f, fhMap("episode", fhMap(
      "op", fhMap("create", fhMap("`\$OPEN`", true, "title", "`\$STRING`")),
      "action", fhMap("create", fhMap("publish", fhMap("title", "`\$ANY`", "shelf", "`\$STRING`"))))))
    for ((action, given, lacks) in listOf(Triple("publish", "shelf", null), Triple("publish", "title", "shelf"),
      Triple(null, "shelf", "title"), Triple("copy", "title", null))) {
      val ctx = h.utility.makeContext(fhMap("opname", "create", "reqdata", fhMap(given, "a")), h.rootctx)
      ctx.op = KOTLINPACKAGE.core.Operation(fhMap("entity", "episode", "name", "create", "input", "data"))
      ctx.point = if (null == action) fhMap() else fhMap("select", fhMap("\$action", action))
      f.preSpec(ctx)
      val err = ctx.out["spec"] as RuntimeException?
      assertEquals(null == lacks, null == err, "$action given $given: $err")
      assertTrue(null == err || err.message!!.contains("field $lacks"), "$action given $given: $err")
    }
  }

  private fun validated(f: ValidateFeature, sources: MutableMap<String, Any?>,
    reqdata: MutableMap<String, Any?> = fhMap("title", "t")): RuntimeException? {
    val h = fhMake(null)
    val ctx = h.utility.makeContext(fhMap("opname", "create", "reqdata", reqdata), h.rootctx)
    ctx.op = KOTLINPACKAGE.core.Operation(fhMap("entity", "episode", "name", "create",
      "input", "data"))
    ctx.sources = sources
    f.preSpec(ctx)
    return ctx.out["spec"] as RuntimeException?
  }

  @Test
  fun validate_aLiftedFieldIsCheckedAsFileContent() {
    assumeFeatures("validate")
    val sdk = KOTLINPACKAGE.core.ProjectNameSDK.testSDK(null, null)
    val source = sdk.binary.bytes(byteArrayOf(1, 2))
    for (strict in listOf(false, true)) {
      assertNull(validated(validating(fhMap("active", true, "strict", strict)),
        fhMap("audio", source)), "strict $strict")
    }
    assertNull(validated(validating(fhMap("active", true)),
      fhMap("audio", listOf(source, byteArrayOf(1), "text"))))

    val reports = mutableListOf<Map<String, Any?>>()
    val f = validating(fhMap("active", true))
    f.onInvalid = { reports.add(it) }
    val bad = validated(f, fhMap("audio", 7))
    assertEquals("validate_failed", fhErrCode(bad))
    assertTrue(bad!!.message!!.contains("audio to be file content"), bad.message)

    for (mode in listOf("throw", "report")) {
      for ((title, count) in listOf<Pair<Any?, Int>>("t" to 1, 5 to 2)) {
        reports.clear()
        val told = validating(fhMap("active", true, "mode", mode))
        told.onInvalid = { reports.add(it) }
        val err = validated(told, fhMap("audio", 7), fhMap("title", title, "password", "hunter22"))
        assertEquals("report" == mode, null == err)
        assertEquals(1, reports.size, mode)
        val errs = reports[0]["errs"] as List<*>
        assertEquals(count, errs.size, mode)
        assertTrue(errs[0].toString().contains("audio to be file content"), errs.toString())
        assertEquals("[redacted]", (reports[0]["data"] as Map<*, *>)["password"])
      }
    }

    val none = validated(validating(fhMap("active", true)), fhMap())
    assertNotNull(none, "a missing field passed")
    assertTrue(none!!.message!!.contains("audio"), none.message)

    reports.clear()
    validated(f, fhMap("audio", sdk.binary.bytes("SECRET-CONTENT")), fhMap("title", 7))
    assertFalse(reports.isEmpty(), "onInvalid was not called")
    assertFalse(reports.toString().contains("SECRET-CONTENT"), reports.toString())
  }
}
