package JAVAPACKAGE.sdktest;

// Behavioural tests for the enterprise features shipped with this SDK
// (retry, cache, rbac, telemetry, ...), driven through the offline
// feature-test harness (FeatureHarness). Each block runs only when its
// feature is present in this SDK (see assumeFeatures). Mirrors
// tm/go/test/feature_test.go.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNotSame;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import static JAVAPACKAGE.sdktest.FeatureHarness.FhClock;
import static JAVAPACKAGE.sdktest.FeatureHarness.FhFeature;
import static JAVAPACKAGE.sdktest.FeatureHarness.FhHarness;
import static JAVAPACKAGE.sdktest.FeatureHarness.FhLetGo;
import static JAVAPACKAGE.sdktest.FeatureHarness.FhOpResult;
import static JAVAPACKAGE.sdktest.FeatureHarness.FhOpSpec;
import static JAVAPACKAGE.sdktest.FeatureHarness.FhRecorder;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhErrCode;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhF;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhHasFeature;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhHeld;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhMake;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhMakeWith;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhOp;
import static JAVAPACKAGE.sdktest.FeatureHarness.fhResponse;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.IntConsumer;
import java.util.function.LongSupplier;
import java.util.function.Supplier;
import java.util.regex.Pattern;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.feature.AuditFeature;
import JAVAPACKAGE.feature.CacheFeature;
import JAVAPACKAGE.feature.ClienttrackFeature;
import JAVAPACKAGE.feature.CostFeature;
import JAVAPACKAGE.feature.DebugFeature;
import JAVAPACKAGE.feature.IdempotencyFeature;
import JAVAPACKAGE.feature.MetricsFeature;
import JAVAPACKAGE.feature.NetsimFeature;
import JAVAPACKAGE.feature.PagingFeature;
import JAVAPACKAGE.feature.ProxyFeature;
import JAVAPACKAGE.feature.RatelimitFeature;
import JAVAPACKAGE.feature.RbacFeature;
import JAVAPACKAGE.feature.RetryFeature;
import JAVAPACKAGE.feature.StreamingFeature;
import JAVAPACKAGE.feature.TelemetryFeature;
import JAVAPACKAGE.feature.TimeoutFeature;
import JAVAPACKAGE.feature.ValidateFeature;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Origin;

@SuppressWarnings({"unchecked"})
public class FeatureTest {

  static void assumeFeatures(String... names) {
    for (String name : names) {
      Assumptions.assumeTrue(fhHasFeature(name),
          "feature not present in this SDK: " + name);
    }
  }

  // --- netsim -----------------------------------------------------------------

  @Test
  public void netsim_fixedLatencyThenDelegate() {
    assumeFeatures("netsim");
    FhClock clock = new FhClock();
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "latency", 250, "sleep", (IntConsumer) clock::sleep)));
    FhOpResult res = h.op(fhOp("load").ctrl(fhMap("explain", new LinkedHashMap<>())));
    assertTrue(res.ok, "expected ok, got err: " + res.err);
    assertEquals(250, clock.t, "expected 250ms latency");
    assertEquals(1, f.calls, "expected 1 call");
  }

  @Test
  public void netsim_rangedLatencyInMinMax() {
    assumeFeatures("netsim");
    FhClock clock = new FhClock();
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "latency", fhMap("min", 100, "max", 300),
        "seed", 7,
        "sleep", (IntConsumer) clock::sleep)));
    h.op(fhOp("load"));
    assertTrue(clock.t >= 100 && clock.t < 300,
        "expected latency in [100,300), got " + clock.t);
  }

  @Test
  public void netsim_equalMinMaxLatencyExact() {
    assumeFeatures("netsim");
    FhClock clock = new FhClock();
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "latency", fhMap("min", 50, "max", 50),
        "sleep", (IntConsumer) clock::sleep)));
    h.op(fhOp("load"));
    assertEquals(50, clock.t, "expected exactly 50ms");
  }

  @Test
  public void netsim_bodyFaultsApplyToATransferAndNothingElse() throws IOException {
    assumeFeatures("netsim");
    java.util.function.BiFunction<String, Map<String, Object>, Object> fetch = (url, def) ->
        fhMap("status", 200, "statusText", "OK", "headers", fhMap(),
            "body", new ByteArrayInputStream("abcdefghij".getBytes()));
    JAVAPACKAGE.core.ProjectNameSDK client =
        new JAVAPACKAGE.core.ProjectNameSDK(RunnerSupport.atPath(fhMap(
        "base", "http://api.test", "auth", fhMap("active", false), "system", fhMap("fetch", fetch),
        "feature", fhMap("netsim", fhMap("active", true,
            "body", fhMap("cut", fhMap("after", 4)))))));
    Context ctx = client.getUtility().makeContext.apply(fhMap("opname", "load"),
        client.getRootCtx());
    Map<String, Object> plain = (Map<String, Object>) ctx.utility.fetcher.fetch(ctx,
        "http://api.test/j", fhMap("method", "GET", "headers", fhMap()));
    assertEquals("abcdefghij", new String(((InputStream) plain.get("body")).readAllBytes()));
    Map<String, Object> cut = (Map<String, Object>) ctx.utility.fetcher.fetch(ctx,
        "http://api.test/f", fhMap("method", "GET", "headers", fhMap(),
            "transfer", fhMap("direction", "read", "slot", "f")));
    InputStream body = (InputStream) cut.get("body");
    byte[] buf = new byte[64];
    int got = 0;
    String code = null;
    try {
      for (int n = body.read(buf, got, 64 - got); 0 <= n; n = body.read(buf, got, 64 - got)) {
        got += n;
      }
    }
    catch (RuntimeException err) {
      code = fhErrCode(err);
    }
    assertEquals("abcd", new String(buf, 0, got));
    assertEquals("netsim_cut", code);
    Map<String, Object> whole = (Map<String, Object>) ctx.utility.fetcher.fetch(ctx,
        "http://api.test/f", fhMap("method", "GET", "headers", fhMap(),
            "transfer", fhMap("direction", "read", "slot", "f")));
    assertEquals("abcdefghij", new String(((InputStream) whole.get("body")).readAllBytes()));
  }

  @Test
  public void netsim_failTimesReturnsRetryableStatus() {
    assumeFeatures("netsim");
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("failTimes", 2, "failStatus", 503)));
    assertEquals(503, h.op(fhOp("load")).result.status);
    assertEquals(503, h.op(fhOp("load")).result.status);
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected third call to succeed, got err: " + res.err);
  }

  @Test
  public void netsim_failEveryFailsEveryNth() {
    assumeFeatures("netsim");
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("failEvery", 2)));
    assertTrue(h.op(fhOp("load")).ok, "call 1 should succeed");
    assertFalse(h.op(fhOp("load")).ok, "call 2 should fail");
    assertTrue(h.op(fhOp("load")).ok, "call 3 should succeed");
  }

  @Test
  public void netsim_failRateWithSeedDeterministic() {
    assumeFeatures("netsim");
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("failRate", 1, "seed", 5)));
    assertFalse(h.op(fhOp("load")).ok, "expected deterministic failure");
  }

  @Test
  public void netsim_errorTimesConnectionError() {
    assumeFeatures("netsim");
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("errorTimes", 1)));
    FhOpResult res = h.op(fhOp("load"));
    assertEquals("netsim_conn", fhErrCode(res.err));
  }

  @Test
  public void netsim_offlineFailsEveryCall() {
    assumeFeatures("netsim");
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("offline", true)));
    FhOpResult res = h.op(fhOp("load"));
    assertEquals("netsim_offline", fhErrCode(res.err));
  }

  @Test
  public void netsim_rateLimitTimes429RetryAfter() {
    assumeFeatures("netsim");
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("rateLimitTimes", 1, "retryAfter", 3)));
    FhOpResult res = h.op(fhOp("load"));
    assertEquals(429, res.result.status);
    assertEquals("3", res.result.headers.get("retry-after"));
  }

  @Test
  public void netsim_inactiveDoesNotWrap() {
    assumeFeatures("netsim");
    NetsimFeature f = new NetsimFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("active", false, "offline", true)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "inactive netsim must not simulate: " + res.err);
    assertEquals(0, f.calls, "expected 0 simulated calls");
  }

  // --- retry ------------------------------------------------------------------

  @Test
  public void retry_retriesTransientThenSucceeds() {
    assumeFeatures("retry", "netsim");
    FhClock clock = new FhClock();
    RetryFeature rf = new RetryFeature();
    FhHarness h = fhMake(null,
        fhF(new NetsimFeature(), fhMap("failTimes", 2, "failStatus", 503)),
        fhF(rf, fhMap("retries", 3, "minDelay", 10, "jitter", false,
            "sleep", (IntConsumer) clock::sleep)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success after retries: " + res.err);
    assertEquals(2, rf.attempts, "expected 2 retries");
  }

  @Test
  public void retry_givesUpAfterBudget() {
    assumeFeatures("retry", "netsim");
    FhClock clock = new FhClock();
    RetryFeature rf = new RetryFeature();
    FhHarness h = fhMake(null,
        fhF(new NetsimFeature(), fhMap("failTimes", 9, "failStatus", 500)),
        fhF(rf, fhMap("retries", 2, "minDelay", 1, "jitter", false,
            "sleep", (IntConsumer) clock::sleep)));
    FhOpResult res = h.op(fhOp("load"));
    assertEquals(500, res.result.status, "expected final 500");
  }

  @Test
  public void retry_doesNotRetryNonRetryableStatus() {
    assumeFeatures("retry");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> fhResponse(404, null, null);
    FhHarness h = fhMake(rec::fetch,
        fhF(new RetryFeature(), fhMap("retries", 3, "minDelay", 0)));
    h.op(fhOp("load"));
    assertEquals(1, rec.calls.size(), "expected 1 call");
  }

  @Test
  public void retry_retriesTransportErrorThenReturnsIt() {
    assumeFeatures("retry");
    FhClock clock = new FhClock();
    final int[] n = { 0 };
    FhHarness h = fhMake(
        (ctx, url, fetchdef) -> {
          n[0]++;
          throw ctx.makeError("boom", "boom");
        },
        fhF(new RetryFeature(), fhMap("retries", 2, "minDelay", 1, "jitter", false,
            "sleep", (IntConsumer) clock::sleep)));
    FhOpResult res = h.op(fhOp("load"));
    assertFalse(res.ok, "expected failure");
    assertEquals(3, n[0], "expected 3 attempts");
  }

  @Test
  public void retry_retriesNilTransportResult() {
    assumeFeatures("retry");
    final int[] n = { 0 };
    FhHarness h = fhMake(
        (ctx, url, fetchdef) -> {
          n[0]++;
          if (n[0] < 2) {
            return null;
          }
          return fhResponse(200, fhMap("ok", true), null);
        },
        fhF(new RetryFeature(), fhMap("retries", 3, "minDelay", 0)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success, got " + res.err);
    assertEquals(2, n[0], "expected 2 attempts");
  }

  @Test
  public void retry_theRecordMasksASecretItsErrorQuotes() {
    assumeFeatures("retry");
    RetryFeature rf = new RetryFeature();
    FhHarness h = fhMakeWith(akSecretOpts(),
        (ctx, url, fetchdef) -> {
          throw new IllegalStateException("no answer from " + url + "?key=" + AK_SECRET);
        },
        fhF(rf, fhMap("retries", 1, "minDelay", 0)));
    h.op(fhOp("load"));
    assertTrue(String.valueOf(rf.retries.get(0).get("error")).endsWith("?key=[redacted]"),
        "the record quotes the secret: " + rf.retries);
  }

  @Test
  public void retry_honoursServerRetryAfter() {
    assumeFeatures("retry", "netsim");
    FhClock clock = new FhClock();
    FhHarness h = fhMake(null,
        fhF(new NetsimFeature(), fhMap("rateLimitTimes", 1, "retryAfter", 2)),
        fhF(new RetryFeature(), fhMap(
            "retries", 2, "minDelay", 10, "maxDelay", 60000,
            "jitter", false, "sleep", (IntConsumer) clock::sleep)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success: " + res.err);
    assertEquals(2000, clock.t, "expected 2000ms Retry-After wait");
  }

  @Test
  public void retry_inactiveDoesNotWrap() {
    assumeFeatures("retry");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> fhResponse(503, null, null);
    FhHarness h = fhMake(rec::fetch, fhF(new RetryFeature(), fhMap("active", false)));
    h.op(fhOp("load"));
    assertEquals(1, rec.calls.size(), "expected 1 call");
  }

  // --- timeout ----------------------------------------------------------------

  @Test
  public void timeout_slowRequestTimesOut() {
    assumeFeatures("timeout");
    TimeoutFeature f = new TimeoutFeature();
    FhHarness h = fhMake(
        (ctx, url, fetchdef) -> {
          try {
            Thread.sleep(60);
          }
          catch (InterruptedException e) {
            Thread.currentThread().interrupt();
          }
          return fhResponse(200, fhMap("ok", true), null);
        },
        fhF(f, fhMap("ms", 10)));
    FhOpResult res = h.op(fhOp("load"));
    assertEquals("timeout", fhErrCode(res.err), "expected timeout error, got " + res.err);
    assertEquals(1, f.count, "expected 1 timeout");
  }

  // The deadline runs from the request's start, not from the wait: a response
  // that arrives after it is a timeout even when the caller only looks once it
  // is complete, as a paused thread did on a loaded runner. The clock stands
  // at the start for the caller and 300 ms later for the worker, so the
  // response is instant in real time and late by the clock.
  @Test
  public void timeout_lateResponseTimesOutHoweverLateTheCallerLooks() {
    assumeFeatures("timeout");
    TimeoutFeature f = new TimeoutFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("ms", 20, "now", workerClock(300L))));
    FhOpResult res = h.op(fhOp("load"));
    assertEquals("timeout", fhErrCode(res.err), "expected timeout error, got " + res.err);
    assertEquals(1, f.count, "expected 1 timeout");
  }

  // A transport failure after the deadline is a timeout too, not the failure.
  @Test
  public void timeout_lateFailureTimesOut() {
    assumeFeatures("timeout");
    TimeoutFeature f = new TimeoutFeature();
    FhHarness h = fhMake((ctx, url, fetchdef) -> { throw new IllegalStateException("socket closed"); },
        fhF(f, fhMap("ms", 20, "now", workerClock(300L))));
    FhOpResult res = h.op(fhOp("load"));
    assertEquals("timeout", fhErrCode(res.err), "expected timeout error, got " + res.err);
    assertEquals(1, f.count, "expected 1 timeout");
  }

  // An answer no one waits for any more is let go, now or when it lands: one
  // late by the clock, one after the deadline, one after the caller's cancel,
  // each from a transport that does not heed the cancel.
  @Test
  public void timeout_anAnswerThatComesTooLateIsLetGoOnce() throws InterruptedException {
    assumeFeatures("timeout");
    Map<String, Integer> shapes = new LinkedHashMap<>();
    for (String shape : List.of("late by the clock", "after the deadline", "after the cancel")) {
      FhLetGo body = new FhLetGo();
      CompletableFuture<Object> caller = new CompletableFuture<>();
      CountDownLatch returned = new CountDownLatch(1);
      Map<String, Object> opts = "late by the clock".equals(shape)
          ? fhMap("ms", 20, "now", workerClock(300L))
          : fhMap("ms", "after the deadline".equals(shape) ? 10 : 2000);
      FhHarness h = fhMake((ctx, url, fetchdef) -> {
        if ("after the cancel".equals(shape)) {
          caller.complete(null);
        }
        if (!"late by the clock".equals(shape)) {
          try {
            returned.await(5, TimeUnit.SECONDS);
          }
          catch (InterruptedException e) {
            Thread.currentThread().interrupt();
          }
        }
        return fhHeld(200, body);
      }, fhF(new TimeoutFeature(), opts));
      RuntimeException err = null;
      try {
        h.utility.fetcher.fetch(h.rootctx, "http://api.test/widget",
            fhMap("method", "GET", "signal", caller));
      }
      catch (RuntimeException e) {
        err = e;
      }
      returned.countDown();
      assertEquals("after the cancel".equals(shape) ? "request_aborted" : "timeout",
          fhErrCode(err), shape + ": " + err);
      for (int i = 0; i < 200 && 0 == body.count(); i++) {
        Thread.sleep(5);
      }
      shapes.put(shape, body.count());
    }
    assertEquals(Map.of("late by the clock", 1, "after the deadline", 1, "after the cancel", 1),
        shapes, "the answers were let go " + shapes + " time(s)");
  }

  // A clock standing at 0 for the calling thread and at `later` for any other.
  private static LongSupplier workerClock(long later) {
    Thread caller = Thread.currentThread();
    return () -> Thread.currentThread() == caller ? 0L : later;
  }

  @Test
  public void timeout_fastRequestPasses() {
    assumeFeatures("timeout");
    FhHarness h = fhMake(null, fhF(new TimeoutFeature(), fhMap("ms", 1000)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success: " + res.err);
  }

  @Test
  public void timeout_msZeroDisables() {
    assumeFeatures("timeout");
    FhHarness h = fhMake(null, fhF(new TimeoutFeature(), fhMap("ms", 0)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success: " + res.err);
  }

  // Many locales write 1.25 as 1,25.
  @Test
  public void cost_fractionsHaveAPoint() {
    assumeFeatures("cost");
    FhHarness h = fhMake((ctx, url, fetchdef) -> fhResponse(200, fhMap("ok", true), fhMap("x-cost", "1.25")),
        fhF(new CostFeature(), fhMap("header", "x-cost", "perUnit", 1, "budget", 2.5, "onBudget", "deny")));
    Locale was = Locale.getDefault();
    try {
      Locale.setDefault(Locale.GERMANY);
      h.op(fhOp("load"));
      h.op(fhOp("load"));
      FhOpResult res = h.op(fhOp("load"));
      assertEquals("cost_budget", fhErrCode(res.err));
      assertTrue(res.err.getMessage().contains("Cost budget of 2.5 USD is spent (2.5 USD used)"),
          res.err.getMessage());
    }
    finally {
      Locale.setDefault(was);
    }
  }

  // The attempt the deadline gave up on is priced with no answer to read.
  @Test
  public void timeout_costNamesTheSourceOfAnAnsweredAttempt() {
    assumeFeatures("timeout", "cost", "retry");
    CountDownLatch release = new CountDownLatch(1);
    AtomicInteger sent = new AtomicInteger();
    CostFeature f = new CostFeature();
    FhHarness h = fhMake(
        (ctx, url, fetchdef) -> {
          if (1 == sent.incrementAndGet()) {
            try {
              release.await();
            }
            catch (InterruptedException e) {
              Thread.currentThread().interrupt();
            }
          }
          return fhResponse(200, fhMap("ok", true), fhMap("x-cost", "2"));
        },
        fhF(f, fhMap("header", "x-cost", "perUnit", 1, "unit", 5)),
        fhF(new TimeoutFeature(), fhMap("ms", 250)),
        fhF(new RetryFeature(), fhMap("retries", 1, "minDelay", 0)));
    try {
      FhOpResult res = h.op(fhOp("load"));
      assertTrue(res.ok, "expected the second attempt to answer: " + res.err);
      assertEquals("header 7.0 2",
          f.last.get("source") + " " + f.last.get("amount") + " " + f.last.get("attempts"));
    }
    finally {
      release.countDown();
    }
  }

  @Test
  public void timeout_leavesAnExplainMapNoTransportWrote() {
    assumeFeatures("timeout");
    FhHarness h = fhMake(null, fhF(new TimeoutFeature(), fhMap("ms", 1000)));
    FhOpResult res = h.op(fhOp("load").ctrl(
        fhMap("explain", Collections.unmodifiableMap(fhMap("mark", 1)))));
    assertTrue(res.ok, "expected success: " + res.err);
  }

  @Test
  public void timeout_inactiveDoesNotWrap() {
    assumeFeatures("timeout");
    FhHarness h = fhMake(null, fhF(new TimeoutFeature(), fhMap("active", false)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success: " + res.err);
  }

  // --- ratelimit ----------------------------------------------------------------

  @Test
  public void ratelimit_throttlesOnceBurstSpent() {
    assumeFeatures("ratelimit");
    FhClock clock = new FhClock();
    RatelimitFeature f = new RatelimitFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "rate", 1, "burst", 2,
        "now", (LongSupplier) clock::now,
        "sleep", (IntConsumer) clock::sleep)));
    h.op(fhOp("load"));
    h.op(fhOp("load"));
    h.op(fhOp("load"));
    assertEquals(1, f.throttled, "expected 1 throttle");
    assertTrue(clock.t > 0, "expected the clock to advance while throttled");
  }

  @Test
  public void ratelimit_burstDefaultsToRateAndRefills() {
    assumeFeatures("ratelimit");
    FhClock clock = new FhClock();
    RatelimitFeature f = new RatelimitFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "rate", 2,
        "now", (LongSupplier) clock::now,
        "sleep", (IntConsumer) clock::sleep)));
    h.op(fhOp("load"));
    h.op(fhOp("load"));
    clock.advance(1000); // refill
    h.op(fhOp("load"));
    assertEquals(0, f.throttled, "expected no throttling after refill");
  }

  @Test
  public void ratelimit_inactiveDoesNotWrap() {
    assumeFeatures("ratelimit");
    RatelimitFeature f = new RatelimitFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("active", false)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success: " + res.err);
    assertEquals(0, f.throttled, "expected no throttling");
  }

  // --- cache --------------------------------------------------------------------

  @Test
  public void cache_servesRepeatedReadFromCache() {
    assumeFeatures("cache");
    FhRecorder rec = new FhRecorder();
    CacheFeature f = new CacheFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)));
    FhOpResult a = h.op(fhOp("load").path("/w/1"));
    FhOpResult b = h.op(fhOp("load").path("/w/1"));
    assertEquals(1, rec.calls.size(), "expected 1 network call");
    assertEquals(RunnerSupport.canon(a.data), RunnerSupport.canon(b.data),
        "expected identical cached data");
    assertEquals(1, f.hit, "expected 1 hit");
  }

  @Test
  public void cache_doesNotCacheNonGet() {
    assumeFeatures("cache");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(), null));
    h.op(fhOp("create").path("/w"));
    h.op(fhOp("create").path("/w"));
    assertEquals(2, rec.calls.size(), "expected 2 calls");
  }

  @Test
  public void cache_doesNotCacheNon2xx() {
    assumeFeatures("cache");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> fhResponse(500, null, null);
    CacheFeature f = new CacheFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, null));
    h.op(fhOp("load").path("/w"));
    h.op(fhOp("load").path("/w"));
    assertEquals(2, rec.calls.size(), "expected 2 calls");
    assertEquals(2, f.bypass, "expected 2 bypasses");
  }

  @Test
  public void cache_aBodyThatDeclaresAnotherTypeThanJsonPassesByUnread() {
    assumeFeatures("cache");
    List<Map<String, Object>> sent = new ArrayList<>();
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> {
      Map<String, Object> res = fhResponse(200, null, fhMap("content-type", "audio/wav"));
      res.put("body", new byte[] {'R', 'I', 'F', 'F'});
      sent.add(res);
      return res;
    };
    CacheFeature f = new CacheFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)));
    FhOpResult a = h.op(fhOp("load").path("/w/1/audio"));
    FhOpResult b = h.op(fhOp("load").path("/w/1/audio"));
    assertEquals(2, rec.calls.size(), "the body was stored");
    assertSame(sent.get(0).get("body"), a.ctx.response.body,
        "the cache handed on a copy it had read");
    assertSame(sent.get(0).get("headers"), a.ctx.response.headers);
    assertSame(sent.get(1).get("body"), b.ctx.response.body);
    assertSame(sent.get(1).get("headers"), b.ctx.response.headers);
    assertEquals(2, f.bypass, "expected 2 bypasses");
  }

  // The answer a replay stands in for, its body unread, is let go once; one
  // read by its json, or passed by unread for another type, is not.
  @Test
  public void cache_anAnswerTheReplayStandsInForItsBodyUnreadIsLetGoOnce() {
    assumeFeatures("cache");
    Map<String, Integer> shapes = new LinkedHashMap<>();
    for (String shape : List.of("no reader", "read by its json", "another type than JSON")) {
      FhLetGo body = new FhLetGo();
      FhRecorder rec = new FhRecorder();
      rec.reply = (n, fetchdef) -> {
        Map<String, Object> res = fhHeld(200, body);
        if (!"read by its json".equals(shape)) {
          res.remove("json");
        }
        if ("another type than JSON".equals(shape)) {
          res.put("headers", fhMap("content-type", "audio/wav"));
        }
        return res;
      };
      FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(), fhMap("ttl", 10000)));
      h.op(fhOp("load").path("/w/1"));
      shapes.put(shape, body.count());
    }
    assertEquals(Map.of("no reader", 1, "read by its json", 0, "another type than JSON", 0),
        shapes, "the answers were let go " + shapes + " time(s)");
  }

  @Test
  public void cache_refetchesAfterTtl() {
    assumeFeatures("cache");
    FhClock clock = new FhClock();
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(),
        fhMap("ttl", 1000, "now", (LongSupplier) clock::now)));
    h.op(fhOp("load").path("/w"));
    clock.advance(1500);
    h.op(fhOp("load").path("/w"));
    assertEquals(2, rec.calls.size(), "expected 2 calls after ttl expiry");
  }

  @Test
  public void cache_evictsOldestPastMax() {
    assumeFeatures("cache");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(),
        fhMap("ttl", 10000, "max", 1)));
    h.op(fhOp("load").path("/a"));
    h.op(fhOp("load").path("/b")); // evicts /a
    h.op(fhOp("load").path("/a")); // miss again
    assertEquals(3, rec.calls.size(), "expected 3 calls");
  }

  @Test
  public void cache_keysOnRequestHeaders() {
    assumeFeatures("cache");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(), fhMap("ttl", 10000)));
    h.op(fhOp("load").path("/w/1").headers(fhMap("x-tenant", "tenant-a")));
    h.op(fhOp("load").path("/w/1").headers(fhMap("X-Tenant", "tenant-b")));
    assertEquals(2, rec.calls.size(), "a second tenant was served the first tenant's entry");
    h.op(fhOp("load").path("/w/1").headers(fhMap("x-tenant", "tenant-b")));
    assertEquals(2, rec.calls.size(), "the same headers did not share an entry");
  }

  @Test
  public void cache_aWriteDropsItsCollection() {
    assumeFeatures("cache");
    FhRecorder rec = new FhRecorder();
    CacheFeature f = new CacheFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap("ttl", 10000)));
    String[] paths = {"/w/1", "/w", "/w/1/part", "/other/1", "/w/2"};
    for (String p : paths) {
      h.op(fhOp("load").path(p));
    }
    h.op(fhOp("update").method("PUT").path("/w/1"));
    for (String p : paths) {
      h.op(fhOp("load").path(p));
    }
    assertEquals(9, rec.calls.size(), "expected the collection refetched and /other cached");
    assertEquals(2, f.hit, "expected /other served from cache");
  }

  @Test
  public void cache_cacheControlPreventsStoring() {
    assumeFeatures("cache");
    for (String control : new String[] {"no-store", "private", "No-Cache", "max-age=60, private"}) {
      FhRecorder rec = new FhRecorder();
      rec.reply = (n, fetchdef) -> fhResponse(200, fhMap("ok", true), fhMap("Cache-Control", control));
      FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(), fhMap("ttl", 10000)));
      h.op(fhOp("load").path("/w"));
      h.op(fhOp("load").path("/w"));
      assertEquals(2, rec.calls.size(), control + " was stored");
    }
  }

  @Test
  public void cache_maxAgeCapsTheTtl() {
    assumeFeatures("cache");
    FhClock clock = new FhClock();
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> fhResponse(200, fhMap("ok", true), fhMap("cache-control", "max-age=1"));
    FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(),
        fhMap("ttl", 10000, "now", (LongSupplier) clock::now)));
    h.op(fhOp("load").path("/w"));
    clock.advance(500);
    h.op(fhOp("load").path("/w"));
    assertEquals(1, rec.calls.size(), "expected a hit inside max-age");
    clock.advance(600);
    h.op(fhOp("load").path("/w"));
    assertEquals(2, rec.calls.size(), "expected max-age=1 to expire the entry before the ttl");
  }

  @Test
  public void cache_inactiveDoesNotWrap() {
    assumeFeatures("cache");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new CacheFeature(), fhMap("active", false)));
    h.op(fhOp("load").path("/x"));
    h.op(fhOp("load").path("/x"));
    assertEquals(2, rec.calls.size(), "expected 2 calls");
  }

  // --- idempotency ----------------------------------------------------------------

  @Test
  public void idempotency_addsKeyToMutatingOps() {
    assumeFeatures("idempotency");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new IdempotencyFeature(), null));
    h.op(fhOp("create").path("/w"));
    assertNotNull(rec.headers(0).get("Idempotency-Key"),
        "expected Idempotency-Key header on create");
  }

  @Test
  public void idempotency_addsKeyByHttpMethod() {
    assumeFeatures("idempotency");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new IdempotencyFeature(), null));
    h.op(fhOp("act").method("PUT").path("/w"));
    assertNotNull(rec.headers(0).get("Idempotency-Key"),
        "expected Idempotency-Key header on PUT");
  }

  @Test
  public void idempotency_leavesReadsUntouched() {
    assumeFeatures("idempotency");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new IdempotencyFeature(), null));
    h.op(fhOp("load").path("/w/1"));
    assertNull(rec.headers(0).get("Idempotency-Key"),
        "expected no Idempotency-Key header on load");
  }

  @Test
  public void idempotency_preservesCallerKeyCustomHeader() {
    assumeFeatures("idempotency");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new IdempotencyFeature(),
        fhMap("header", "X-Idem")));
    h.op(fhOp("create").path("/w").headers(fhMap("X-Idem", "caller-1")));
    assertEquals("caller-1", rec.headers(0).get("X-Idem"),
        "expected caller key preserved");
  }

  @Test
  public void idempotency_injectedKeygen() {
    assumeFeatures("idempotency");
    FhRecorder rec = new FhRecorder();
    IdempotencyFeature f = new IdempotencyFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap(
        "keygen", (Supplier<Object>) () -> "K1")));
    h.op(fhOp("create").path("/w"));
    assertEquals("K1", rec.headers(0).get("Idempotency-Key"), "expected injected key");
    assertEquals(1, f.issued, "expected 1 issued");
    assertEquals("K1", f.last, "expected last K1");
  }

  @Test
  public void idempotency_inactiveIsNoop() {
    assumeFeatures("idempotency");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new IdempotencyFeature(), fhMap("active", false)));
    h.op(fhOp("create").path("/w"));
    assertNull(rec.headers(0).get("Idempotency-Key"),
        "inactive idempotency must not add a key");
  }

  // --- rbac -----------------------------------------------------------------------

  @Test
  public void rbac_deniesBeforeAnyCall() {
    assumeFeatures("rbac");
    FhRecorder rec = new FhRecorder();
    RbacFeature f = new RbacFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap(
        "rules", fhMap("widget.remove", "admin"),
        "permissions", new ArrayList<>())));
    FhOpResult res = h.op(fhOp("remove").path("/w/1"));
    assertEquals("rbac_denied", fhErrCode(res.err));
    assertEquals(0, rec.calls.size(), "expected no network calls");
    assertEquals(1, f.denied, "expected 1 denial");
  }

  @Test
  public void rbac_allowsHeldPermission() {
    assumeFeatures("rbac");
    List<Object> perms = new ArrayList<>();
    perms.add("admin");
    FhHarness h = fhMake(null, fhF(new RbacFeature(), fhMap(
        "rules", fhMap("widget.remove", "admin"),
        "permissions", perms)));
    FhOpResult res = h.op(fhOp("remove").path("/w/1"));
    assertTrue(res.ok, "expected allow: " + res.err);
  }

  @Test
  public void rbac_opRuleAndWildcardGrant() {
    assumeFeatures("rbac");
    List<Object> perms = new ArrayList<>();
    perms.add("*");
    FhHarness h = fhMake(null, fhF(new RbacFeature(), fhMap(
        "rules", fhMap("load", "read"),
        "permissions", perms)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected wildcard grant: " + res.err);
  }

  @Test
  public void rbac_defaultAllowAndDenyTrue() {
    assumeFeatures("rbac");
    FhHarness allow = fhMake(null, fhF(new RbacFeature(), fhMap(
        "permissions", new ArrayList<>())));
    FhOpResult allowRes = allow.op(fhOp("load"));
    assertTrue(allowRes.ok, "expected default allow: " + allowRes.err);

    FhHarness deny = fhMake(null, fhF(new RbacFeature(), fhMap(
        "deny", true,
        "permissions", new ArrayList<>())));
    FhOpResult denyRes = deny.op(fhOp("load"));
    assertEquals("rbac_denied", fhErrCode(denyRes.err), "expected default deny");
  }

  @Test
  public void rbac_inactiveIsNoop() {
    assumeFeatures("rbac");
    FhHarness h = fhMake(null, fhF(new RbacFeature(), fhMap(
        "active", false, "deny", true)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "inactive rbac must not deny: " + res.err);
  }

  // --- action keys ----------------------------------------------------------------
  // A custom action is `$action` in the request argument, and its keys name
  // it: `<entity>.<op>:<action>`, most specific first.

  static Map<String, Object> akAudio() {
    return fhMap("$action", "audio", "id", "e1");
  }

  static Map<String, Object> akRecord() {
    return fhMap("id", "e1");
  }

  static List<Object> akList(Object... items) {
    List<Object> out = new ArrayList<>();
    for (Object item : items) {
      out.add(item);
    }
    return out;
  }

  @Test
  public void actionKeys_rbacGrantsRecordRefusesAction() {
    assumeFeatures("rbac");
    FhRecorder rec = new FhRecorder();
    RbacFeature f = new RbacFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap(
        "rules", fhMap("episode.load", "read", "episode.load:audio", "audio"),
        "permissions", akList("read"))));
    FhOpResult plain = h.op(fhOp("load").entity("episode").reqmatch(akRecord()));
    assertTrue(plain.ok, "expected the record granted: " + plain.err);
    FhOpResult res = h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertEquals("rbac_denied", fhErrCode(res.err));
    assertTrue(res.err.getMessage().contains("operation \"load:audio\""),
        "expected the action named: " + res.err.getMessage());
    assertEquals(1, rec.calls.size(), "expected one network call");
    assertEquals("audio", f.last.get("action"));
  }

  @Test
  public void actionKeys_rbacGrantsActionRefusesRecord() {
    assumeFeatures("rbac");
    FhHarness h = fhMake(null, fhF(new RbacFeature(), fhMap(
        "rules", fhMap("episode.load", "read", "episode.load:audio", "audio"),
        "permissions", akList("audio"))));
    assertEquals("rbac_denied",
        fhErrCode(h.op(fhOp("load").entity("episode").reqmatch(akRecord())).err));
    FhOpResult res = h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertTrue(res.ok, "expected the action granted: " + res.err);
  }

  @Test
  public void actionKeys_rbacActionFallsBackToOperation() {
    assumeFeatures("rbac");
    FhHarness h = fhMake(null, fhF(new RbacFeature(), fhMap(
        "rules", fhMap("episode.load", "read"),
        "permissions", akList())));
    assertEquals("rbac_denied",
        fhErrCode(h.op(fhOp("load").entity("episode").reqmatch(akAudio())).err));
  }

  @Test
  public void actionKeys_rbacDataOpReadsReqdataOnly() {
    assumeFeatures("rbac");
    FhHarness h = fhMake(null, fhF(new RbacFeature(), fhMap(
        "rules", fhMap("episode.create:upload", "write"),
        "permissions", akList())));
    assertEquals("rbac_denied", fhErrCode(h.op(fhOp("create").entity("episode")
        .reqdata(fhMap("$action", "upload"))).err));
    FhOpResult res = h.op(fhOp("create").entity("episode")
        .reqmatch(fhMap("$action", "upload")));
    assertTrue(res.ok, "expected reqmatch ignored on a data op: " + res.err);
  }

  @Test
  public void actionKeys_metricsCountsActionApart() {
    assumeFeatures("metrics");
    MetricsFeature f = new MetricsFeature();
    FhHarness h = fhMake(null, fhF(f, null));
    h.op(fhOp("load").entity("episode").reqmatch(akRecord()));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertEquals(3, f.total.count);
    assertEquals(1, f.ops.get("episode.load").count);
    assertEquals(2, f.ops.get("episode.load:audio").count);
  }

  @Test
  public void actionKeys_auditRecordNamesAction() {
    assumeFeatures("audit");
    AuditFeature f = new AuditFeature();
    FhHarness h = fhMake(null, fhF(f, null));
    h.op(fhOp("load").entity("episode").reqmatch(akRecord()));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertFalse(f.records.get(0).containsKey("action"), "a plain record has no action");
    assertEquals("load", f.records.get(0).get("op"));
    assertEquals("audio", f.records.get(1).get("action"));
    assertEquals("load", f.records.get(1).get("op"));
  }

  @Test
  public void actionKeys_costPricesActionApart() {
    assumeFeatures("cost");
    List<Map<String, Object>> sunk = new ArrayList<>();
    CostFeature f = new CostFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "rates", fhMap("episode.load", 1, "episode.load:audio", 5),
        "sink", (Consumer<Map<String, Object>>) sunk::add)));
    h.op(fhOp("load").entity("episode").reqmatch(akRecord()));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertEquals(6.0, f.total.amount);
    assertEquals(1, f.ops.get("episode.load").calls);
    assertEquals(1.0, f.ops.get("episode.load").amount);
    assertEquals(1, f.ops.get("episode.load:audio").calls);
    assertEquals(5.0, f.ops.get("episode.load:audio").amount);
    assertFalse(sunk.get(0).containsKey("action"), "a plain record has no action");
    assertEquals("audio", sunk.get(1).get("action"));
    assertEquals("audio", f.last.get("action"));
  }

  @Test
  public void actionKeys_costActionFallsBackToOperationRate() {
    assumeFeatures("cost");
    CostFeature f = new CostFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "rates", fhMap("episode.load", 2, "*", 9))));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertEquals(1, f.ops.get("episode.load:audio").calls);
    assertEquals(2.0, f.ops.get("episode.load:audio").amount);
  }

  // The caller's action can carry a registered secret; what a consumer reads
  // is cleaned, while a rule or rate still names the raw action.
  static final String AK_SECRET = "SECRETACTION9";

  static Map<String, Object> akSecret() {
    return fhMap("$action", AK_SECRET, "id", "e1");
  }

  // The secret is registered as a caller's is: a clean value, which every SDK takes.
  static Map<String, Object> akSecretOpts() {
    return fhMap("clean", fhMap("values", List.of(AK_SECRET)));
  }

  static void akNoSecret(String what, Iterable<String> keys) {
    for (String key : keys) {
      assertFalse(key.contains(AK_SECRET), what + " names the secret: " + key);
    }
  }

  @Test
  public void actionKeys_rbacCleansTheRecordedAction() {
    assumeFeatures("rbac");
    RbacFeature f = new RbacFeature();
    FhHarness h = fhMakeWith(akSecretOpts(), null, fhF(f, fhMap(
        "rules", fhMap("episode.load:" + AK_SECRET, "audio"),
        "permissions", akList())));
    assertEquals("rbac_denied",
        fhErrCode(h.op(fhOp("load").entity("episode").reqmatch(akSecret())).err));
    assertFalse(String.valueOf(f.last.get("action")).contains(AK_SECRET),
        "the recorded action is the secret: " + f.last.get("action"));
    assertEquals("[redacted]", f.last.get("action"));
  }

  @Test
  public void actionKeys_metricsCleansTheBucketName() {
    assumeFeatures("metrics");
    MetricsFeature f = new MetricsFeature();
    FhHarness h = fhMakeWith(akSecretOpts(), null, fhF(f, null));
    h.op(fhOp("load").entity("episode").reqmatch(akSecret()));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    akNoSecret("metrics.ops", f.ops.keySet());
    assertEquals(1, f.ops.get("episode.load:[redacted]").count);
    assertEquals(1, f.ops.get("episode.load:audio").count);
  }

  @Test
  public void actionKeys_costCleansTheBucketName() {
    assumeFeatures("cost");
    CostFeature f = new CostFeature();
    FhHarness h = fhMakeWith(akSecretOpts(), null, fhF(f, fhMap(
        "rates", fhMap("episode.load:" + AK_SECRET, 7, "episode.load", 1))));
    h.op(fhOp("load").entity("episode").reqmatch(akSecret()));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    akNoSecret("cost.ops", f.ops.keySet());
    assertEquals(7.0, f.ops.get("episode.load:[redacted]").amount);
    assertEquals(1.0, f.ops.get("episode.load:audio").amount);
  }

  @Test
  public void actionKeys_actionAsSensitiveKeyIsMasked() {
    assumeFeatures("rbac", "metrics", "cost");
    RbacFeature rbac = new RbacFeature();
    MetricsFeature metrics = new MetricsFeature();
    CostFeature cost = new CostFeature();
    FhHarness h = fhMakeWith(fhMap("clean", fhMap("keys", List.of("action"))), null,
        fhF(rbac, fhMap("rules", fhMap("episode.load:audio", "audio"),
            "permissions", akList("audio"))),
        fhF(metrics, null),
        fhF(cost, fhMap("rates", fhMap("episode.load:audio", 5))));
    FhOpResult res = h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertTrue(res.ok, "expected the raw action's rule to grant: " + res.err);
    assertEquals("[redacted]", rbac.last.get("action"));
    assertEquals(1, metrics.ops.get("episode.load:[redacted]").count);
    assertEquals(5.0, cost.ops.get("episode.load:[redacted]").amount);
  }

  // The sequence number is cleaned with the record it numbers.
  @Test
  public void actionKeys_auditSequenceUnderSensitiveKeyIsMasked() {
    assumeFeatures("audit");
    AuditFeature f = new AuditFeature();
    FhHarness h = fhMakeWith(fhMap("clean", fhMap("keys", List.of("seq"))), null, fhF(f, null));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertEquals(1, f.records.size(), "expected one record");
    assertEquals("[redacted]", f.records.get(0).get("seq"));
  }

  @Test
  public void actionKeys_costSequenceUnderSensitiveKeyIsMasked() {
    assumeFeatures("cost");
    CostFeature f = new CostFeature();
    FhHarness h = fhMakeWith(fhMap("clean", fhMap("keys", List.of("seq"))), null,
        fhF(f, fhMap("rates", fhMap("*", 1))));
    h.op(fhOp("load").entity("episode").reqmatch(akAudio()));
    assertEquals("[redacted]", f.last.get("seq"));
  }

  // --- metrics --------------------------------------------------------------------

  @Test
  public void metrics_countsOkAndErrPerOp() {
    assumeFeatures("metrics", "netsim");
    MetricsFeature f = new MetricsFeature();
    FhHarness h = fhMake(null,
        fhF(new NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
        fhF(f, null));
    h.op(fhOp("load"));
    h.op(fhOp("load"));
    h.op(fhOp("list"));
    assertEquals(3, f.total.count, "expected total 3");
    assertEquals(2, f.total.ok, "expected 2 ok");
    assertEquals(1, f.total.err, "expected 1 err");
    assertNotNull(f.ops.get("widget.load"), "expected widget.load bucket");
    assertEquals(2, f.ops.get("widget.load").count, "expected widget.load count 2");
  }

  @Test
  public void metrics_injectedClock() {
    assumeFeatures("metrics");
    FhClock clock = new FhClock();
    MetricsFeature f = new MetricsFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("now", (LongSupplier) clock::now)));
    h.op(fhOp("load"));
    assertEquals(1, f.total.count, "expected 1 recorded op");
    assertEquals(0, f.total.totalMs, "expected 0ms with frozen clock");
  }

  @Test
  public void metrics_inactiveRecordsNothing() {
    assumeFeatures("metrics");
    MetricsFeature f = new MetricsFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("active", false)));
    h.op(fhOp("load"));
    assertEquals(0, f.total.count, "expected no records");
  }

  // --- sensitive names ------------------------------------------------------------
  // clean masks a value by the name of its field, and an operation or an actor is
  // no field: a name holding a sensitive word reaches the sink in full.

  @Test
  @SuppressWarnings("unchecked")
  public void sensitiveNames_metricsSinkGetsTheCountersOfEachSuchOperation() {
    assumeFeatures("metrics");
    List<Map<String, Object>> seen = new ArrayList<>();
    MetricsFeature f = new MetricsFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("sink", (Consumer<Map<String, Object>>) seen::add)));
    h.op(fhOp("list").entity("api_key_scope"));
    h.op(fhOp("load").entity("token"));
    assertEquals(2, seen.size());
    Map<String, Object> ops = (Map<String, Object>) seen.get(1).get("ops");
    assertEquals(1, ((Map<String, Object>) ops.get("api_key_scope.list")).get("count"));
    assertEquals(1, ((Map<String, Object>) ops.get("token.load")).get("count"));
    assertEquals(2, ((Map<String, Object>) seen.get(1).get("total")).get("count"));
  }

  @Test
  public void sensitiveNames_costSinkGetsEachSuchActorAndOperation() {
    assumeFeatures("cost");
    List<Map<String, Object>> sunk = new ArrayList<>();
    CostFeature f = new CostFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "unit", 1,
        "sink", (Consumer<Map<String, Object>>) sunk::add)));
    h.op(fhOp("list").entity("api_key_scope").ctrl(fhMap("actor", "token-bot")));
    assertEquals("api_key_scope", sunk.get(0).get("entity"));
    assertEquals("token-bot", sunk.get(0).get("actor"));
    assertEquals(1, f.ops.get("api_key_scope.list").calls);
    assertEquals(1.0, f.ops.get("api_key_scope.list").amount);
    assertEquals(1, f.actors.get("token-bot").calls);
    assertEquals(1.0, f.actors.get("token-bot").amount);
  }


  // --- telemetry ------------------------------------------------------------------

  @Test
  public void telemetry_opensSpansAndPropagatesHeaders() {
    assumeFeatures("telemetry");
    FhRecorder rec = new FhRecorder();
    List<Map<String, Object>> exported = new ArrayList<>();
    TelemetryFeature f = new TelemetryFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap(
        "exporter", (Consumer<Map<String, Object>>) exported::add)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success: " + res.err);
    assertEquals(1, f.spans.size(), "expected 1 span");
    assertEquals(1, exported.size(), "expected 1 export");
    Map<String, Object> sent = rec.headers(0);
    assertEquals(f.spans.get(0).get("traceId"), sent.get("X-Trace-Id"),
        "expected propagated trace id");
    String traceparent = sent.get("traceparent") instanceof String
        ? (String) sent.get("traceparent") : "";
    assertTrue(Pattern.compile("^00-.+-.+-01$").matcher(traceparent).find(),
        "expected W3C traceparent, got " + traceparent);
  }

  @Test
  public void telemetry_recordsFailedSpan() {
    assumeFeatures("telemetry", "netsim");
    TelemetryFeature f = new TelemetryFeature();
    FhHarness h = fhMake(null,
        fhF(new NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
        fhF(f, null));
    h.op(fhOp("load"));
    assertEquals(1, f.spans.size(), "expected 1 span");
    assertEquals(false, f.spans.get(0).get("ok"), "expected failed span");
  }

  @Test
  public void telemetry_injectedIdgenAndClock() {
    assumeFeatures("telemetry");
    FhClock clock = new FhClock();
    TelemetryFeature f = new TelemetryFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "idgen", (Function<String, String>) (kind) -> kind + "-X",
        "now", (LongSupplier) clock::now)));
    h.op(fhOp("load"));
    assertEquals("trace-X", f.spans.get(0).get("traceId"), "expected injected trace id");
    assertEquals(0L, f.spans.get(0).get("durationMs"),
        "expected 0ms span with frozen clock");
  }

  @Test
  public void telemetry_inactiveRecordsNothing() {
    assumeFeatures("telemetry");
    TelemetryFeature f = new TelemetryFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("active", false)));
    h.op(fhOp("load"));
    assertEquals(0, f.spans.size(), "expected no spans");
  }

  // --- debug ----------------------------------------------------------------------

  @Test
  public void debug_redactsAndHonoursOnEntryMax() {
    assumeFeatures("debug");
    List<Map<String, Object>> seen = new ArrayList<>();
    DebugFeature f = new DebugFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "max", 1,
        "onEntry", (Consumer<Map<String, Object>>) seen::add)));
    h.op(fhOp("load").headers(fhMap("authorization", "Bearer secret")));
    h.op(fhOp("list"));
    assertEquals(1, f.entries.size(), "expected ring buffer capped at 1");
    assertEquals(2, seen.size(), "expected onEntry for both ops");
    Map<String, Object> headers = (Map<String, Object>) seen.get(0).get("headers");
    assertEquals("[redacted]", headers.get("authorization"),
        "expected redacted authorization");
  }

  @Test
  public void debug_capturesFailures() {
    assumeFeatures("debug", "netsim");
    DebugFeature f = new DebugFeature();
    FhHarness h = fhMake(null,
        fhF(new NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
        fhF(f, null));
    h.op(fhOp("load"));
    assertEquals(1, f.entries.size(), "expected 1 entry");
    assertEquals(false, f.entries.get(0).get("ok"), "expected failed entry");
  }

  @Test
  public void debug_injectedClockAndCustomRedact() {
    assumeFeatures("debug");
    FhClock clock = new FhClock();
    DebugFeature f = new DebugFeature();
    List<Object> redact = new ArrayList<>();
    redact.add("x-secret");
    FhHarness h = fhMake(null, fhF(f, fhMap(
        "now", (LongSupplier) clock::now,
        "redact", redact)));
    h.op(fhOp("load").headers(fhMap("x-secret", "hide", "x-ok", "show")));
    Map<String, Object> headers =
        (Map<String, Object>) f.entries.get(0).get("headers");
    assertEquals("[redacted]", headers.get("x-secret"), "expected x-secret redacted");
    assertEquals("show", headers.get("x-ok"), "expected x-ok kept");
  }

  @Test
  public void debug_inactiveRecordsNothing() {
    assumeFeatures("debug");
    DebugFeature f = new DebugFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("active", false)));
    h.op(fhOp("load"));
    assertEquals(0, f.entries.size(), "expected no entries");
  }

  @Test
  public void debug_traceOffByDefaultAndOnRecordsContextSpecFetchdef() {
    assumeFeatures("debug");
    DebugFeature off = new DebugFeature();
    fhMake(null, fhF(off, null)).op(fhOp("load"));
    assertEquals(false, off.entries.get(0).containsKey("trace"), "expected no trace by default");

    DebugFeature f = new DebugFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("trace", true)));
    h.op(fhOp("create").reqdata(fhMap("name", "w1")).query(fhMap("q", "x"))
        .body(fhMap("name", "w1"))
        .headers(fhMap("authorization", "Bearer secret", "x-plain", "kept")));
    Map<String, Object> trace = (Map<String, Object>) f.entries.get(0).get("trace");
    Map<String, Object> context = (Map<String, Object>) trace.get("context");
    Map<String, Object> spec = (Map<String, Object>) trace.get("spec");
    Map<String, Object> fetchdef = (Map<String, Object>) trace.get("fetchdef");
    assertEquals("create", context.get("op"), "expected the context's operation");
    assertEquals(List.of("name"), context.get("reqdata"), "expected the reqdata key names");
    assertEquals("POST", spec.get("method"), "expected the spec's method");
    assertEquals(fhMap("q", "x"), spec.get("query"), "expected the spec's query");
    assertEquals(fhMap("name", "w1"), spec.get("body"), "expected the spec's body");
    assertEquals("[redacted]", ((Map<String, Object>) spec.get("headers")).get("authorization"),
        "expected the spec's authorization redacted");
    assertEquals("POST", fetchdef.get("method"), "expected the fetch definition's method");
    assertEquals(true, String.valueOf(fetchdef.get("url")).contains("q=x"),
        "expected the fetch definition's url");
    assertEquals("kept", ((Map<String, Object>) fetchdef.get("headers")).get("x-plain"),
        "expected the fetch definition's headers");
  }

  @Test
  public void debug_traceKeepsTheBodySizeNeverASensitiveField() {
    assumeFeatures("debug");
    String field = "CANARY-PW-j4k8m2n6p0";
    List<Map<String, Object>> seen = new ArrayList<>();
    FhRecorder rec = new FhRecorder();
    DebugFeature f = new DebugFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap(
        "trace", true,
        "onEntry", (Consumer<Map<String, Object>>) seen::add)));
    Map<String, Object> data = fhMap("name", "w1", "password", field);
    h.op(fhOp("create").reqdata(data).body(data));
    Object sent = ((Map<String, Object>) rec.calls.get(0).get("fetchdef")).get("body");
    assertTrue(sent instanceof String && ((String) sent).contains(field),
        "expected the transport to be handed the field, got " + sent);
    for (Object out : List.of(f.entries, seen)) {
      assertFalse(String.valueOf(out).contains(field), "the field left the trace: " + out);
    }
    Map<String, Object> trace = (Map<String, Object>) f.entries.get(0).get("trace");
    Map<String, Object> fetchdef = (Map<String, Object>) trace.get("fetchdef");
    assertEquals(((String) sent).length(), fetchdef.get("bodySize"), "expected the body's size");
    assertFalse(fetchdef.containsKey("body"), "expected no body, got " + fetchdef);
  }

  // --- audit ----------------------------------------------------------------------

  @Test
  public void audit_oneRecordPerOpSinkActor() {
    assumeFeatures("audit", "netsim");
    List<Map<String, Object>> sunk = new ArrayList<>();
    AuditFeature f = new AuditFeature();
    FhHarness h = fhMake(null,
        fhF(new NetsimFeature(), fhMap("failTimes", 1, "failStatus", 500)),
        fhF(f, fhMap(
            "actor", "svc",
            "max", 5,
            "sink", (Consumer<Map<String, Object>>) sunk::add)));
    h.op(fhOp("remove").path("/w/1"));
    h.op(fhOp("load").ctrl(fhMap("actor", "per-call")));
    assertEquals(2, f.records.size(), "expected 2 records");
    assertEquals("error", f.records.get(0).get("outcome"), "expected error outcome");
    assertEquals("svc", f.records.get(0).get("actor"), "expected svc actor");
    assertEquals("per-call", f.records.get(1).get("actor"), "expected per-call actor");
    assertEquals(2, sunk.size(), "expected 2 sunk records");
  }

  @Test
  public void audit_defaultActorAnonymous() {
    assumeFeatures("audit");
    AuditFeature f = new AuditFeature();
    FhHarness h = fhMake(null, fhF(f, null));
    h.op(fhOp("load"));
    assertEquals("anonymous", f.records.get(0).get("actor"), "expected anonymous actor");
  }

  @Test
  public void audit_injectedClock() {
    assumeFeatures("audit");
    AuditFeature f = new AuditFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("now", (LongSupplier) () -> 42L)));
    h.op(fhOp("load"));
    assertEquals(42L, f.records.get(0).get("ts"), "expected ts 42");
  }

  @Test
  public void audit_inactiveRecordsNothing() {
    assumeFeatures("audit");
    AuditFeature f = new AuditFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("active", false)));
    h.op(fhOp("load"));
    assertEquals(0, f.records.size(), "expected no records");
  }

  // --- one call, one id -----------------------------------------------------------

  @Test
  public void correlation_telemetryDebugAndAuditCarryOneCallsContextId() {
    assumeFeatures("telemetry", "debug", "audit");
    TelemetryFeature telemetry = new TelemetryFeature();
    DebugFeature debug = new DebugFeature();
    AuditFeature audit = new AuditFeature();
    FhHarness h = fhMake(null, fhF(telemetry, null), fhF(debug, null), fhF(audit, null));
    h.op(fhOp("load"));
    h.op(fhOp("list"));
    Function<List<Map<String, Object>>, List<Object>> ids = (recs) -> {
      List<Object> out = new ArrayList<>();
      for (Map<String, Object> rec : recs) {
        out.add(rec.get("correlationId"));
      }
      return out;
    };
    List<Object> calls = ids.apply(audit.records);
    assertEquals(2, calls.size(), "expected one audit record per call");
    for (Object id : calls) {
      assertTrue(id instanceof String && !"".equals(id), "expected a context id, got " + calls);
    }
    assertNotEquals(calls.get(0), calls.get(1), "expected a different id per call");
    assertEquals(calls, ids.apply(telemetry.spans), "expected the spans to carry the audit ids");
    assertEquals(calls, ids.apply(debug.entries), "expected the debug entries to carry the audit ids");
  }

  // --- clienttrack ----------------------------------------------------------------

  @Test
  public void clienttrack_stableClientIdUniqueRequestIdsUa() {
    assumeFeatures("clienttrack");
    FhRecorder rec = new FhRecorder();
    ClienttrackFeature f = new ClienttrackFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap(
        "clientName", "Acme", "clientVersion", "2.0.0")));
    h.op(fhOp("load"));
    h.op(fhOp("load"));
    Map<String, Object> h0 = rec.headers(0);
    Map<String, Object> h1 = rec.headers(1);
    assertEquals("Acme/2.0.0", h0.get("User-Agent"), "expected Acme/2.0.0 UA");
    assertEquals(h0.get("X-Client-Id"), h1.get("X-Client-Id"),
        "expected stable client id");
    assertNotEquals(h0.get("X-Request-Id"), h1.get("X-Request-Id"),
        "expected fresh request ids");
    assertEquals(2, f.requests, "expected 2 tracked requests");
  }

  @Test
  public void clienttrack_doesNotClobberCallerUa() {
    assumeFeatures("clienttrack");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new ClienttrackFeature(), null));
    h.op(fhOp("load").headers(fhMap("User-Agent", "mine")));
    assertEquals("mine", rec.headers(0).get("User-Agent"),
        "expected caller UA preserved");
  }

  @Test
  public void clienttrack_injectedIdgenFixedSession() {
    assumeFeatures("clienttrack");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new ClienttrackFeature(), fhMap(
        "sessionId", "S1",
        "idgen", (Function<String, String>) (kind) -> kind + "-1")));
    h.op(fhOp("load"));
    assertEquals("S1", rec.headers(0).get("X-Client-Id"), "expected fixed session");
    assertEquals("request-1", rec.headers(0).get("X-Request-Id"),
        "expected injected request id");
  }

  @Test
  public void clienttrack_inactiveStampsNothing() {
    assumeFeatures("clienttrack");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new ClienttrackFeature(), fhMap("active", false)));
    h.op(fhOp("load"));
    assertNull(rec.headers(0).get("X-Client-Id"),
        "inactive clienttrack must not stamp headers");
  }

  // --- paging ---------------------------------------------------------------------

  @Test
  public void paging_stampsPageLimitAndReadsHeaders() {
    assumeFeatures("paging");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> {
      List<Object> items = new ArrayList<>();
      items.add(1);
      items.add(2);
      return fhResponse(200, fhMap("items", items), fhMap(
          "x-next-page", "2",
          "x-total-count", "5",
          "link", "</w?page=2>; rel=\"next\""));
    };
    PagingFeature f = new PagingFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap("limit", 2)));
    FhOpResult res = h.op(fhOp("list").path("/w"));
    assertTrue(rec.url(0).contains("page=1"), "expected page=1 stamped: " + rec.url(0));
    assertTrue(rec.url(0).contains("limit=2"), "expected limit=2 stamped: " + rec.url(0));
    Map<String, Object> paging = res.result.paging;
    assertEquals(2, paging.get("nextPage"), "expected nextPage 2");
    assertEquals(5, paging.get("totalCount"), "expected totalCount 5");
    assertEquals("/w?page=2", paging.get("next"), "expected link next");
  }

  @Test
  public void paging_bodyCursorAndExplicitCursor() {
    assumeFeatures("paging");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) ->
        fhResponse(200, fhMap("nextCursor", "abc", "hasMore", true), null);
    FhHarness h = fhMake(rec::fetch, fhF(new PagingFeature(), null));
    FhOpResult res = h.op(fhOp("list").path("/w")
        .ctrl(fhMap("paging", fhMap("cursor", "xyz"))));
    assertTrue(rec.url(0).contains("cursor=xyz"),
        "expected cursor=xyz stamped: " + rec.url(0));
    assertEquals("abc", res.result.paging.get("cursor"), "expected body cursor");
    assertEquals(true, res.result.paging.get("hasMore"), "expected hasMore");
  }

  @Test
  public void paging_snakeCaseSignalsAndCtrlWriteBack() {
    assumeFeatures("paging");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> 1 == n
        ? fhResponse(200, fhMap("has_more", true, "next_cursor", "c2"), null)
        : fhResponse(200, fhMap("has_more", false), null);
    FhHarness h = fhMake(rec::fetch, fhF(new PagingFeature(), null));
    Map<String, Object> pg = new LinkedHashMap<>();
    Map<String, Object> ctrl = fhMap("paging", pg);
    FhOpResult res = h.op(fhOp("list").path("/w").ctrl(ctrl));
    assertEquals(true, res.result.paging.get("hasMore"), "expected has_more read");
    assertEquals("c2", res.result.paging.get("cursor"), "expected next_cursor read");
    assertEquals("c2", pg.get("cursor"), "expected record written back into ctrl");
    assertEquals(true, pg.get("hasMore"), "expected record written back into ctrl");
    h.op(fhOp("list").path("/w").ctrl(ctrl));
    assertTrue(rec.url(1).contains("cursor=c2"),
        "expected written-back cursor sent: " + rec.url(1));
    assertEquals(false, pg.get("hasMore"), "expected ctrl to carry the last record");
    assertNull(pg.get("cursor"), "expected ctrl to carry the last record");
  }

  @Test
  public void paging_continuesFromWrittenBackNextPage() {
    assumeFeatures("paging");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> fhResponse(200,
        1 == n ? fhMap("next_page", 2) : fhMap(),
        fhMap("x-page", String.valueOf(n)));
    FhHarness h = fhMake(rec::fetch, fhF(new PagingFeature(), null));
    Map<String, Object> pg = new LinkedHashMap<>();
    Map<String, Object> ctrl = fhMap("paging", pg);
    h.op(fhOp("list").path("/w").ctrl(ctrl));
    assertEquals(1, pg.get("page"), "expected x-page written back");
    assertEquals(2, pg.get("nextPage"), "expected next_page written back");
    assertEquals(true, pg.get("hasMore"), "expected hasMore inferred from next_page");
    h.op(fhOp("list").path("/w").ctrl(ctrl));
    assertTrue(rec.url(1).contains("page=2"),
        "expected written-back next page sent: " + rec.url(1));
    assertEquals(false, pg.get("hasMore"), "expected no more pages");
  }

  @Test
  public void paging_nonListNotPaged() {
    assumeFeatures("paging");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new PagingFeature(), null));
    h.op(fhOp("load").path("/w/1"));
    assertFalse(rec.url(0).contains("page="), "expected no page param: " + rec.url(0));
  }

  @Test
  public void paging_inactiveStampsNothing() {
    assumeFeatures("paging");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new PagingFeature(), fhMap("active", false)));
    h.op(fhOp("list").path("/w"));
    assertFalse(rec.url(0).contains("page="),
        "inactive paging must not stamp: " + rec.url(0));
  }

  @Test
  public void paging_aLinkToAServerTheOperationDeclaresIsFollowedThere() {
    assumeFeatures("paging");
    Map<String, Object> point = fhMap("servers", List.of(fhMap("url", "https://files.api.test/v1")));
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> 1 == n
        ? fhResponse(200, List.of(1),
            fhMap("link", "<https://files.api.test/v1/widget?after=b3>; rel=\"next\""))
        : fhResponse(200, List.of(2), null);
    FhHarness h = fhMake(rec::fetch, fhF(new PagingFeature(), null));
    Map<String, Object> pg = new LinkedHashMap<>();
    Map<String, Object> ctrl = fhMap("paging", pg);
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point));
    assertNull(pg.get("foreign"), "a declared server's link was not followed");
    assertEquals(true, pg.get("hasMore"));
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point));
    assertEquals(List.of("http://api.test/widget?page=1", "https://files.api.test/v1/widget?after=b3"),
        List.of(rec.url(0), rec.url(1)));
    assertEquals(false, pg.get("hasMore"));

    FhRecorder other = new FhRecorder();
    other.reply = (n, fetchdef) -> fhResponse(200, List.of(1),
        fhMap("link", "<https://files.api.test/v1/widget?after=b3>; rel=\"next\""));
    FhHarness without = fhMake(other::fetch, fhF(new PagingFeature(), null));
    Map<String, Object> alone = new LinkedHashMap<>();
    without.op(fhOp("list").path("/widget").ctrl(fhMap("paging", alone)));
    assertEquals("https://files.api.test/v1/widget?after=b3", alone.get("foreign"));
    assertEquals(false, alone.get("hasMore"));
  }

  @Test
  public void paging_aPathInALinkFromADeclaredServerItFollowedStaysOnThatServer() {
    assumeFeatures("paging");
    Map<String, Object> point = fhMap("servers", List.of(fhMap("url", "https://files.api.test/v1")));
    List<String> links = List.of("<https://files.api.test/v1/widget?after=b3>; rel=\"next\"",
        "</v1/widget?after=c4>; rel=\"next\"");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> fhResponse(200, List.of(n),
        n <= links.size() ? fhMap("link", links.get(n - 1)) : null);
    FhHarness h = fhMake(rec::fetch, fhF(new PagingFeature(), null));
    Map<String, Object> pg = new LinkedHashMap<>();
    Map<String, Object> ctrl = fhMap("paging", pg);
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point));
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point));
    assertEquals("https://files.api.test/v1/widget?after=c4", pg.get("next"));
    h.op(fhOp("list").path("/widget").ctrl(ctrl).point(point));
    assertEquals(List.of("http://api.test/widget?page=1", "https://files.api.test/v1/widget?after=b3",
        "https://files.api.test/v1/widget?after=c4"), List.of(rec.url(0), rec.url(1), rec.url(2)));
    assertEquals(false, pg.get("hasMore"));
  }

  // --- requests to other origins -----------------------------------------------

  static Context call(FhHarness h, Map<String, Object> point) {
    Context ctx = h.utility.makeContext.apply(fhMap("opname", "load"), h.rootctx);
    ctx.point = point;
    return ctx;
  }

  // As a transport that followed a redirect reports the answer: with the URL
  // it came from.
  static Map<String, Object> landed(String url, Object cost) {
    Map<String, Object> res = fhResponse(200, fhMap("ok", true), fhMap("x-cost", String.valueOf(cost)));
    if (null != url) {
      res.put("url", url);
    }
    return res;
  }

  @Test
  public void origin_costRatelimitAndCacheLeaveABareRequestOutOfWhatTheyCount() {
    assumeFeatures("cost", "ratelimit", "cache");
    List<String> sent = Collections.synchronizedList(new ArrayList<>());
    FhClock clock = new FhClock();
    CostFeature cost = new CostFeature();
    RatelimitFeature ratelimit = new RatelimitFeature();
    CacheFeature cache = new CacheFeature();
    FhHarness h = fhMake((ctx, url, fetchdef) -> {
      sent.add((Origin.isBare(fetchdef) ? "bare " : "api ") + url);
      return landed(null, 5);
    },
        fhF(cost, fhMap("header", "x-cost")),
        fhF(ratelimit, fhMap("rate", 1, "burst", 3,
            "now", (LongSupplier) clock::now, "sleep", (IntConsumer) clock::sleep)),
        fhF(cache, fhMap("ttl", 10000)));

    for (int i = 0; i < 4; i++) {
      Object res = Fetcher.bareRequest(call(h, null), "http://files.elsewhere.test/file",
          fhMap("method", "GET"));
      assertEquals(200, ((Map<String, Object>) res).get("status"));
    }
    assertEquals(Collections.nCopies(4, "bare http://files.elsewhere.test/file"), List.copyOf(sent));
    assertEquals(0, cost.total.attempts);
    assertNull(cost.last);
    assertEquals(0, ratelimit.throttled);
    assertEquals(0, cache.hit + cache.miss);

    for (int i = 0; i < 4; i++) {
      h.utility.fetcher.fetch(call(h, null), "http://api.test/ok",
          fhMap("method", "GET", "headers", fhMap()));
    }
    assertEquals(List.of("api http://api.test/ok"), List.copyOf(sent).subList(4, sent.size()));
    assertEquals(1, cost.total.attempts);
    assertEquals("header", cost.last.get("source"));
    assertEquals(3, cache.hit);
    assertEquals(1, cache.miss);
  }

  @Test
  public void origin_ratelimitPacesTheApisRequestsAlone() {
    assumeFeatures("ratelimit");
    FhClock clock = new FhClock();
    RatelimitFeature ratelimit = new RatelimitFeature();
    FhHarness h = fhMake((ctx, url, fetchdef) -> landed(null, 0),
        fhF(ratelimit, fhMap("rate", 1, "burst", 3,
            "now", (LongSupplier) clock::now, "sleep", (IntConsumer) clock::sleep)));
    for (int i = 0; i < 4; i++) {
      Fetcher.bareRequest(call(h, null), "http://files.elsewhere.test/file", fhMap("method", "GET"));
    }
    assertEquals(0, ratelimit.throttled);
    for (int i = 0; i < 4; i++) {
      h.utility.fetcher.fetch(call(h, null), "http://api.test/ok",
          fhMap("method", "GET", "headers", fhMap()));
    }
    assertEquals(1, ratelimit.throttled);
  }

  @Test
  public void origin_everyFeatureThatWrapsTheTransportPassesABareRequestOnUntouched() {
    Map<String, Supplier<FhFeature>> features = new LinkedHashMap<>();
    features.put("cache", () -> fhF(new CacheFeature(), null));
    features.put("cost", () -> fhF(new CostFeature(), fhMap("header", "x-cost")));
    features.put("netsim", () -> fhF(new NetsimFeature(), null));
    features.put("proxy", () -> fhF(new ProxyFeature(), fhMap("url", "http://proxy.example.test:3128")));
    features.put("ratelimit", () -> fhF(new RatelimitFeature(), fhMap("rate", 100)));
    features.put("retry", () -> fhF(new RetryFeature(), null));
    features.put("timeout", () -> fhF(new TimeoutFeature(), fhMap("ms", 5000)));
    for (Map.Entry<String, Supplier<FhFeature>> feature : features.entrySet()) {
      assumeFeatures(feature.getKey());
      List<Map<String, Object>> sent = Collections.synchronizedList(new ArrayList<>());
      FhHarness h = fhMake((ctx, url, fetchdef) -> {
        sent.add(fhMap("url", url, "def", fetchdef));
        return fhResponse(403, fhMap(), null);
      }, feature.getValue().get());
      Map<String, Object> stated = fhMap("content-type", "application/octet-stream", "range", "bytes=0-9");
      Object res = Fetcher.bareRequest(call(h, null), "http://files.elsewhere.test/denied",
          fhMap("method", "GET", "headers", new LinkedHashMap<>(stated)));
      assertEquals(403, ((Map<String, Object>) res).get("status"), feature.getKey());
      assertEquals(1, sent.size(), feature.getKey() + ": sent " + sent.size() + " times");
      Map<String, Object> def = (Map<String, Object>) sent.get(0).get("def");
      assertEquals(stated, def.get("headers"), feature.getKey());
      assertTrue(Origin.isBare(def), feature.getKey());
    }
  }

  @Test
  public void origin_costReadsAPriceOnlyFromAnAnswerOnTheApisOrigins() {
    assumeFeatures("cost");
    Map<String, Object> point = fhMap("servers", List.of(fhMap("url", "https://files.api.test/v1")));
    List<Object[]> cases = List.of(
        new Object[] {"http://api.test/landed", point, "header"},
        new Object[] {"https://files.api.test/landed", point, "header"},
        new Object[] {"https://elsewhere.test/landed", point, "unit"},
        new Object[] {"https://files.api.test/landed", fhMap(), "unit"});
    for (Object[] c : cases) {
      CostFeature cost = new CostFeature();
      FhHarness h = fhMake((ctx, url, fetchdef) -> landed((String) c[0], 5),
          fhF(cost, fhMap("header", "x-cost", "unit", 1)));
      h.utility.fetcher.fetch(call(h, (Map<String, Object>) c[1]), "http://api.test/up",
          fhMap("method", "GET", "headers", fhMap()));
      assertEquals(c[2], cost.last.get("source"), c[0] + " " + c[1]);
    }
  }

  @Test
  public void origin_costReadsAPriceFromAnAnswerThatNamesNoOrigin() {
    assumeFeatures("cost");
    for (String base : List.of("", "http://api.test")) {
      CostFeature cost = new CostFeature();
      FhHarness h = fhMakeWith(fhMap("base", base), (ctx, url, fetchdef) -> landed(null, 5),
          fhF(cost, fhMap("header", "x-cost", "unit", 1)));
      h.utility.fetcher.fetch(call(h, null), "/widget/w1", fhMap("method", "GET", "headers", fhMap()));
      assertEquals("header", cost.last.get("source"), base);
    }
  }

  @Test
  public void origin_behindTheCacheCostStillReadsNoPriceFromAnAnswerAnotherOriginGave() {
    assumeFeatures("cost", "cache");
    CostFeature cost = new CostFeature();
    CacheFeature cache = new CacheFeature();
    FhHarness h = fhMake((ctx, url, fetchdef) -> landed("https://elsewhere.test/landed", 5),
        fhF(cache, fhMap("ttl", 10000)),
        fhF(cost, fhMap("header", "x-cost", "unit", 1)));
    for (String round : List.of("stored", "replayed")) {
      Object res = h.utility.fetcher.fetch(call(h, null), "http://api.test/up-other",
          fhMap("method", "GET", "headers", fhMap()));
      assertEquals(200, ((Map<String, Object>) res).get("status"), round);
      assertEquals("https://elsewhere.test/landed", ((Map<String, Object>) res).get("url"), round);
      assertEquals("unit", cost.last.get("source"), round);
    }
    assertEquals(1, cache.hit);
  }

  // --- streaming ------------------------------------------------------------------

  @Test
  public void streaming_streamsListItems() {
    assumeFeatures("streaming");
    FhClock clock = new FhClock();
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> {
      List<Object> items = new ArrayList<>();
      items.add("a");
      items.add("b");
      items.add("c");
      return fhResponse(200, items, null);
    };
    FhHarness h = fhMake(rec::fetch, fhF(new StreamingFeature(),
        fhMap("chunkDelay", 5, "sleep", (IntConsumer) clock::sleep)));
    FhOpResult res = h.op(fhOp("list").path("/w"));
    assertTrue(res.result.streaming, "expected streaming result");
    List<Object> seen = new ArrayList<>();
    Iterator<Object> it = res.result.stream.get();
    while (it.hasNext()) {
      seen.add(it.next());
    }
    assertEquals(List.of("a", "b", "c"), seen, "expected streamed items");
    assertEquals(15, clock.t, "expected 15ms paced delay");
  }

  @Test
  public void streaming_batchesWithChunkSize() {
    assumeFeatures("streaming");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> {
      List<Object> items = new ArrayList<>();
      for (int i = 1; i <= 5; i++) {
        items.add(i);
      }
      return fhResponse(200, items, null);
    };
    FhHarness h = fhMake(rec::fetch, fhF(new StreamingFeature(), fhMap("chunkSize", 2)));
    FhOpResult res = h.op(fhOp("list").path("/w"));
    List<Object> batches = new ArrayList<>();
    Iterator<Object> it = res.result.stream.get();
    while (it.hasNext()) {
      batches.add(it.next());
    }
    assertEquals(List.of(List.of(1, 2), List.of(3, 4), List.of(5)), batches,
        "expected chunked batches");
  }

  @Test
  public void streaming_nonListNotStreamed() {
    assumeFeatures("streaming");
    FhHarness h = fhMake(null, fhF(new StreamingFeature(), null));
    FhOpResult res = h.op(fhOp("load"));
    assertFalse(res.result.streaming, "expected no stream on a non-list op");
    assertNull(res.result.stream, "expected no stream fn on a non-list op");
  }

  @Test
  public void streaming_inactiveIsNoop() {
    assumeFeatures("streaming");
    StreamingFeature f = new StreamingFeature();
    FhHarness h = fhMake(null, fhF(f, fhMap("active", false)));
    FhOpResult res = h.op(fhOp("list").path("/w"));
    assertFalse(res.result.streaming, "inactive streaming must not attach");
    assertEquals(0, f.opened, "expected no opened streams");
  }

  // --- proxy ----------------------------------------------------------------------

  @Test
  public void proxy_routesThroughProxy() {
    assumeFeatures("proxy");
    FhRecorder rec = new FhRecorder();
    ProxyFeature f = new ProxyFeature();
    FhHarness h = fhMake(rec::fetch, fhF(f, fhMap("url", "http://proxy:8080")));
    h.op(fhOp("load"));
    assertEquals("http://proxy:8080", rec.fetchdef(0).get("proxy"),
        "expected proxy annotation");
    assertEquals(1, f.routed, "expected 1 routed call");
  }

  @Test
  public void proxy_bypassesNoProxyHosts() {
    assumeFeatures("proxy");
    FhRecorder rec = new FhRecorder();
    List<Object> noProxy = new ArrayList<>();
    noProxy.add("api.test");
    FhHarness h = fhMake(rec::fetch, fhF(new ProxyFeature(), fhMap(
        "url", "http://proxy:8080",
        "noProxy", noProxy)));
    h.op(fhOp("load"));
    assertNull(rec.fetchdef(0).get("proxy"), "expected noProxy bypass");
  }

  // A JVM cannot set its own environment, so the probe runs in a child JVM.
  @Test
  public void proxy_fromEnvFillsAnEmptyOption() throws Exception {
    assumeFeatures("proxy");
    ProcessBuilder pb = new ProcessBuilder(
        ProcessHandle.current().info().command().orElse("java"),
        "-Xmx" + Runtime.getRuntime().maxMemory() / 1048576 + "m", "-XX:+UseSerialGC",
        "-XX:TieredStopAtLevel=1",
        "-cp", System.getProperty("java.class.path"), FeatureTest.class.getName());
    pb.environment().put("HTTPS_PROXY", "http://env-proxy:8080");
    pb.environment().put("NO_PROXY", "api.test");
    pb.redirectError(ProcessBuilder.Redirect.INHERIT);
    Process proc = pb.start();
    String out = new String(proc.getInputStream().readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
    assertEquals(0, proc.waitFor(), out);
    assertEquals("[] null\n[other.test] http://env-proxy:8080\n", out);
  }

  public static void main(String[] args) {
    for (List<Object> noProxy : List.of(List.<Object>of(), List.<Object>of("other.test"))) {
      FhRecorder rec = new FhRecorder();
      FhHarness h = fhMake(rec::fetch, fhF(new ProxyFeature(), fhMap(
          "fromEnv", true, "url", "", "noProxy", new ArrayList<>(noProxy))));
      h.op(fhOp("load"));
      System.out.print(noProxy + " " + rec.fetchdef(0).get("proxy") + "\n");
    }
  }

  @Test
  public void proxy_anEmptyUrlIsNoUrl() {
    assumeFeatures("proxy");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new ProxyFeature(), fhMap(
        "url", "", "noProxy", new ArrayList<>())));
    h.op(fhOp("load"));
    assertNull(rec.fetchdef(0).get("proxy"), "an empty url must not route");
  }

  @Test
  public void proxy_noUrlIsNoop() {
    assumeFeatures("proxy");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new ProxyFeature(), null));
    h.op(fhOp("load"));
    assertNull(rec.fetchdef(0).get("proxy"), "expected no proxy annotation");
  }

  @Test
  public void proxy_inactiveDoesNotWrap() {
    assumeFeatures("proxy");
    FhRecorder rec = new FhRecorder();
    FhHarness h = fhMake(rec::fetch, fhF(new ProxyFeature(), fhMap(
        "active", false, "url", "http://proxy:8080")));
    h.op(fhOp("load"));
    assertNull(rec.fetchdef(0).get("proxy"), "inactive proxy must not route");
  }

  // --- composition ----------------------------------------------------------------

  @Test
  public void composition_cacheHitSkipsSimulatedFailure() {
    assumeFeatures("cache", "netsim");
    NetsimFeature nf = new NetsimFeature();
    FhHarness h = fhMake(null,
        fhF(nf, fhMap("failEvery", 2)),
        fhF(new CacheFeature(), fhMap("ttl", 10000)));
    FhOpResult a = h.op(fhOp("load").path("/w"));
    assertTrue(a.ok, "first load should succeed: " + a.err);
    FhOpResult b = h.op(fhOp("load").path("/w"));
    assertTrue(b.ok, "second load should hit the cache: " + b.err);
    assertEquals(1, nf.calls, "expected 1 simulated call");
  }

  // --- file transfers ----------------------------------------------------------

  private static Map<String, Object> transferDef(String method, Object body, String direction) {
    Map<String, Object> def = fhMap("method", method, "headers", new LinkedHashMap<>());
    if (body != null) {
      def.put("body", body);
    }
    def.put("transfer", fhMap("direction", direction, "slot", "audio"));
    return def;
  }

  private static byte[] drain(Object body) {
    try {
      return ((InputStream) body).readAllBytes();
    }
    catch (IOException e) {
      throw new RuntimeException(e);
    }
  }

  private static FhHarness retrying(FhRecorder rec) {
    FhClock clock = new FhClock();
    return fhMake(rec::fetch, fhF(new RetryFeature(), fhMap("retries", 3, "minDelay", 1,
        "jitter", false, "sleep", (IntConsumer) clock::sleep)));
  }

  private static Object send(FhHarness h, Map<String, Object> def) {
    return h.utility.fetcher.fetch(h.rootctx, "http://api.test/episode/e1/audio", def);
  }

  private static Map<String, Object> statuses(FhRecorder rec, int... codes) {
    List<byte[]> bodies = new ArrayList<>();
    rec.reply = (n, fetchdef) -> {
      Object body = fetchdef.get("body");
      bodies.add(body instanceof InputStream ? drain(body) : (byte[]) body);
      return fhResponse(codes[Math.min(n, codes.length) - 1], fhMap("ok", true), null);
    };
    return fhMap("bodies", bodies);
  }

  @Test
  public void retry_aStreamIsSentAgainFromItsReopenEachTime() {
    assumeFeatures("retry");
    FhRecorder rec = new FhRecorder();
    Map<String, Object> seen = statuses(rec, 503, 503, 200);
    List<InputStream> opened = new ArrayList<>();
    Map<String, Object> def = transferDef("PUT", new ByteArrayInputStream(new byte[] {1, 2, 3}),
        "write");
    def.put("reopen", (Supplier<Object>) () -> {
      InputStream fresh = new ByteArrayInputStream(new byte[] {1, 2, 3});
      opened.add(fresh);
      return fresh;
    });
    Map<String, Object> res = (Map<String, Object>) send(retrying(rec), def);
    assertEquals(200, res.get("status"));
    assertEquals(2, opened.size(), "reopen was not called for each retry");
    List<byte[]> bodies = (List<byte[]>) seen.get("bodies");
    assertEquals(3, bodies.size());
    for (byte[] body : bodies) {
      assertEquals(List.of((byte) 1, (byte) 2, (byte) 3),
          List.of(body[0], body[1], body[2]), "a body was not sent whole");
    }
    assertNotSame(rec.fetchdef(1).get("body"), rec.fetchdef(2).get("body"));
  }

  @Test
  public void retry_aStreamWithoutReopenIsSpent() {
    assumeFeatures("retry");
    FhRecorder rec = new FhRecorder();
    statuses(rec, 503);
    RuntimeException err = null;
    try {
      send(retrying(rec), transferDef("PUT", new ByteArrayInputStream(new byte[] {1}), "write"));
    }
    catch (RuntimeException e) {
      err = e;
    }
    assertNotNull(err, "a spent stream was not refused");
    assertEquals("binary_source_spent", fhErrCode(err));
    assertTrue(err.getMessage().contains("status 503"), err.getMessage());
    assertTrue(err.getMessage().contains("cannot be sent again"), err.getMessage());
    assertEquals(503, ((JAVAPACKAGE.core.SdkError) err.getCause()).status);
    assertEquals(1, rec.calls.size());
  }

  @Test
  public void retry_anAnswerRetryTriesAgainAfterIsLetGoOnce() {
    assumeFeatures("retry");
    List<FhLetGo> bodies = new ArrayList<>();
    FhClock clock = new FhClock();
    FhHarness h = fhMake((ctx, url, fetchdef) -> {
          bodies.add(new FhLetGo());
          return fhHeld(bodies.size() < 3 ? 503 : 200, bodies.get(bodies.size() - 1));
        },
        fhF(new RetryFeature(), fhMap("retries", 3, "minDelay", 1, "jitter", false,
            "sleep", (IntConsumer) clock::sleep)));
    FhOpResult res = h.op(fhOp("load"));
    assertTrue(res.ok, "expected success after retries: " + res.err);
    List<Integer> released = new ArrayList<>();
    bodies.forEach((body) -> released.add(body.count()));
    assertEquals(List.of(1, 1, 0), released, "the answers were let go " + released + " time(s)");
  }

  @Test
  public void retry_anAnswerASpentStreamIsNotSentAgainForIsLetGoOnce() {
    assumeFeatures("retry");
    FhLetGo body = new FhLetGo();
    FhHarness h = fhMake((ctx, url, fetchdef) -> fhHeld(503, body),
        fhF(new RetryFeature(), fhMap("retries", 3, "minDelay", 0)));
    RuntimeException err = null;
    try {
      send(h, transferDef("PUT", new ByteArrayInputStream(new byte[] {1}), "write"));
    }
    catch (RuntimeException e) {
      err = e;
    }
    assertEquals("binary_source_spent", fhErrCode(err), String.valueOf(err));
    assertEquals(1, body.count(), "the answer was let go " + body.count() + " time(s)");
  }

  @Test
  public void retry_anAnswerInHandWhenTheWaitIsAbortedIsLetGoOnce() {
    assumeFeatures("retry");
    FhLetGo body = new FhLetGo();
    CompletableFuture<Object> signal = new CompletableFuture<>();
    FhHarness h = fhMake((ctx, url, fetchdef) -> fhHeld(503, body),
        fhF(new RetryFeature(), fhMap("retries", 3, "minDelay", 1, "jitter", false,
            "sleep", (IntConsumer) (ms) -> signal.complete(null))));
    RuntimeException err = null;
    try {
      send(h, fhMap("method", "GET", "signal", signal));
    }
    catch (RuntimeException e) {
      err = e;
    }
    assertEquals("request_aborted", fhErrCode(err), String.valueOf(err));
    assertEquals(1, body.count(), "the answer was let go " + body.count() + " time(s)");
  }

  @Test
  public void retry_aStreamedPostIsRetriedOnlyUnderAKey() {
    assumeFeatures("retry");
    FhRecorder rec = new FhRecorder();
    statuses(rec, 503, 200);
    Map<String, Object> def = transferDef("POST", new ByteArrayInputStream(new byte[] {1}),
        "write");
    def.put("reopen", (Supplier<Object>) () -> new ByteArrayInputStream(new byte[] {1}));
    Map<String, Object> res = (Map<String, Object>) send(retrying(rec), def);
    assertEquals(503, res.get("status"));
    assertEquals(1, rec.calls.size());

    FhRecorder keyed = new FhRecorder();
    statuses(keyed, 503, 200);
    Map<String, Object> again = transferDef("POST", new ByteArrayInputStream(new byte[] {1}),
        "write");
    again.put("reopen", (Supplier<Object>) () -> new ByteArrayInputStream(new byte[] {1}));
    ((Map<String, Object>) again.get("headers")).put("Idempotency-Key", "k1");
    assertEquals(200, ((Map<String, Object>) send(retrying(keyed), again)).get("status"));
    assertEquals(2, keyed.calls.size());
  }

  @Test
  public void retry_bytesAreRetriedAsBefore() {
    assumeFeatures("retry");
    FhRecorder rec = new FhRecorder();
    statuses(rec, 503, 503, 200);
    Map<String, Object> res = (Map<String, Object>) send(retrying(rec),
        transferDef("POST", new byte[] {1, 2}, "write"));
    assertEquals(200, res.get("status"));
    assertEquals(3, rec.calls.size());
  }

  @Test
  public void retry_aBodyThatBreaksAfterTheStatusIsNotRetried() {
    assumeFeatures("retry");
    FhRecorder rec = new FhRecorder();
    rec.reply = (n, fetchdef) -> {
      Map<String, Object> res = fhResponse(200, null, null);
      res.put("body", new InputStream() {
        private int sent = 0;

        public int read() throws IOException {
          if (2 <= this.sent) {
            throw new IOException("half");
          }
          this.sent++;
          return 'h';
        }
      });
      return res;
    };
    Map<String, Object> res = (Map<String, Object>) send(retrying(rec),
        transferDef("GET", null, "read"));
    assertEquals(200, res.get("status"));
    assertEquals(1, rec.calls.size());
    RuntimeException err = null;
    try {
      drain(res.get("body"));
    }
    catch (RuntimeException e) {
      err = e;
    }
    assertNotNull(err, "the broken body read whole");
  }

  private static FhOpSpec transferOp(String op, String action, Map<String, Object> transfer,
      Object body) {
    FhOpSpec spec = fhOp(op).entity("episode");
    if (action != null) {
      if ("load".equals(op)) {
        spec.reqmatch(fhMap("id", "e1", "$action", action));
      }
      else {
        spec.reqdata(fhMap("id", "e1", "$action", action));
      }
    }
    if (transfer != null) {
      spec.ctrl(fhMap("transfer", transfer));
    }
    if (body != null) {
      spec.body(body);
    }
    return spec;
  }

  @Test
  public void metricsAndAudit_countTheBytesATransferMoved() {
    assumeFeatures("metrics", "audit");
    MetricsFeature metrics = new MetricsFeature();
    AuditFeature audit = new AuditFeature();
    FhHarness h = fhMake(null, fhF(metrics, null), fhF(audit, null));
    h.op(transferOp("load", "audio", fhMap("direction", "read", "slot", "audio", "count", 5),
        null));
    h.op(transferOp("load", "audio", fhMap("direction", "read", "slot", "audio",
        "bytes", new byte[] {1, 2, 3}), null));
    h.op(transferOp("update", "audio", fhMap("direction", "write", "slot", "audio"),
        new byte[] {1, 2, 3, 4}));
    h.op(fhOp("list").entity("episode"));

    assertEquals(fhMap("read", 8L, "written", 4L), metrics.total.bytes);
    assertEquals(fhMap("read", 8L, "written", 0L), metrics.ops.get("episode.load:audio").bytes);
    assertNull(metrics.ops.get("episode.list").bytes);

    List<List<Object>> seen = new ArrayList<>();
    for (Map<String, Object> rec : audit.records) {
      List<Object> row = new ArrayList<>();
      row.add(rec.get("op"));
      if (rec.containsKey("slot")) {
        row.add(rec.get("slot"));
        row.add(((Number) rec.get("bytes")).longValue());
      }
      assertEquals(rec.containsKey("slot"), rec.containsKey("bytes"));
      seen.add(row);
    }
    assertEquals(List.of(List.of("load", "audio", 5L), List.of("load", "audio", 3L),
        List.of("update", "audio", 4L), List.of("list")), seen);
    for (Map<String, Object> rec : audit.records) {
      assertFalse(rec.values().stream().anyMatch((v) -> v instanceof byte[]), "a record held bytes");
    }
  }

  // The validate feature's spec for one create, as the model would declare it.
  private static ValidateFeature validating(Map<String, Object> options) throws Exception {
    ValidateFeature f = new ValidateFeature();
    fhMake(null, fhF(f, options));
    Map<String, Object> spec = new LinkedHashMap<>();
    spec.put(((char) 96) + "$OPEN" + ((char) 96), true);
    spec.put("title", "`$STRING`");
    spec.put("audio", "`$STRING`");
    Object espec = fhMap("episode", fhMap("op", fhMap("create", spec)));
    if (Boolean.TRUE.equals(options.get("strict"))) {
      java.lang.reflect.Method close = ValidateFeature.class.getDeclaredMethod("close",
          Object.class);
      close.setAccessible(true);
      espec = close.invoke(null, espec);
    }
    java.lang.reflect.Field field = ValidateFeature.class.getDeclaredField("spec");
    field.setAccessible(true);
    field.set(f, espec);
    return f;
  }

  private static RuntimeException validated(ValidateFeature f, Map<String, Object> sources) {
    return validated(f, sources, fhMap("title", "t"));
  }

  private static RuntimeException validated(ValidateFeature f, Map<String, Object> sources,
      Map<String, Object> reqdata) {
    FhHarness h = fhMake(null);
    Context ctx = h.utility.makeContext.apply(fhMap("opname", "create", "reqdata", reqdata), h.rootctx);
    ctx.op = new JAVAPACKAGE.core.Operation(fhMap("entity", "episode", "name", "create",
        "input", "data"));
    ctx.sources = sources;
    f.preSpec(ctx);
    return (RuntimeException) ctx.out.get("spec");
  }

  @Test
  public void validate_aLiftedFieldIsCheckedAsFileContent() throws Exception {
    assumeFeatures("validate");
    JAVAPACKAGE.core.ProjectNameSDK sdk = JAVAPACKAGE.core.ProjectNameSDK.testSDK(null, null);
    Object source = sdk.binary.bytes(new byte[] {1, 2});
    for (Boolean strict : List.of(false, true)) {
      assertNull(validated(validating(fhMap("active", true, "strict", strict)),
          fhMap("audio", source)), "strict " + strict);
    }
    assertNull(validated(validating(fhMap("active", true)),
        fhMap("audio", List.of(source, new byte[] {1}, "text"))));

    List<Map<String, Object>> reports = new ArrayList<>();
    ValidateFeature f = validating(fhMap("active", true,
        "onInvalid", (Consumer<Map<String, Object>>) reports::add));
    RuntimeException bad = validated(f, fhMap("audio", 7));
    assertEquals("validate_failed", fhErrCode(bad));
    assertTrue(bad.getMessage().contains("audio to be file content"), bad.getMessage());

    for (String mode : List.of("throw", "report")) {
      for (Object title : List.of("t", 5)) {
        reports.clear();
        RuntimeException err = validated(validating(fhMap("active", true, "mode", mode,
            "onInvalid", (Consumer<Map<String, Object>>) reports::add)), fhMap("audio", 7),
            fhMap("title", title, "password", "hunter22"));
        assertEquals("report".equals(mode), err == null);
        assertEquals(1, reports.size(), mode);
        List<?> errs = (List<?>) reports.get(0).get("errs");
        assertEquals("t".equals(title) ? 1 : 2, errs.size(), mode);
        assertTrue(String.valueOf(errs.get(0)).contains("audio to be file content"), String.valueOf(errs));
        assertEquals("[redacted]", ((Map<?, ?>) reports.get(0).get("data")).get("password"));
      }
    }

    RuntimeException none = validated(validating(fhMap("active", true)), fhMap());
    assertNotNull(none, "a missing field passed");
    assertTrue(none.getMessage().contains("audio"), none.getMessage());

    reports.clear();
    validated(f, fhMap("audio", sdk.binary.bytes("SECRET-CONTENT")), fhMap("title", 7));
    assertFalse(reports.isEmpty(), "onInvalid was not called");
    assertFalse(String.valueOf(reports).contains("SECRET-CONTENT"), String.valueOf(reports));
  }
}
