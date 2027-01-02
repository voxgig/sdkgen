package KOTLINPACKAGE.sdktest

// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.
// Those that need an access token share one refresh of it. An application may
// send them from the common pool, or hold every thread of that pool.

import java.net.InetSocketAddress
import java.util.Base64
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.Executor
import java.util.concurrent.ForkJoinPool
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger
import java.util.function.BiFunction
import java.util.function.Supplier

import com.sun.net.httpserver.HttpServer

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.Test

import KOTLINPACKAGE.core.Config
import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Operation
import KOTLINPACKAGE.core.ProjectNameSDK
import KOTLINPACKAGE.core.SdkEntity
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.feature.BaseFeature
import KOTLINPACKAGE.utility.Option

// Work of the application's own, on so many workers of the common pool until
// they may go on.
internal fun holdWorkers(workers: Int, free: CountDownLatch) {
  val busy = CountDownLatch(workers)
  repeat(workers) {
    ForkJoinPool.commonPool().execute {
      busy.countDown()
      free.await()
    }
  }
  busy.await()
}

class ConcurrencyTest {

  private val rounds = 200
  private val width = 8
  private val ops = 32

  // A project may start these for every client: a cache would answer some of
  // these requests, and a rate limit would hold them.
  private fun bare(): MutableMap<String, Any?> =
    linkedMapOf<String, Any?>(
      "cache" to linkedMapOf<String, Any?>("active" to false),
      "ratelimit" to linkedMapOf<String, Any?>("active" to false),
    )

  // A live client whose transport answers at once.
  private fun liveClient(): ProjectNameSDK {
    val fetch = BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>> { _, _ ->
      linkedMapOf<String, Any?>(
        "status" to 200,
        "statusText" to "OK",
        "headers" to linkedMapOf<String, Any?>(),
        "json" to Supplier<Any?> { linkedMapOf<String, Any?>("ok" to true) },
      )
    }
    return ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>(
      "auth" to mapOf("active" to false),
      "base" to "http://concurrency.test/api",
      "allow" to linkedMapOf<String, Any?>("op" to listOf("direct")),
      "feature" to bare(),
      "system" to linkedMapOf<String, Any?>("fetch" to fetch),
    )))
  }

  // Runs body on `width` threads released together, and returns what they threw.
  private fun atOnce(body: (Int) -> Unit): List<Throwable> {
    val start = CyclicBarrier(width)
    val thrown = ConcurrentLinkedQueue<Throwable>()
    val threads = (0 until width).map { n ->
      Thread {
        try {
          start.await()
          body(n)
        } catch (t: Throwable) {
          thrown.add(t)
        }
      }.also { it.start() }
    }
    threads.forEach { it.join() }
    return thrown.toList()
  }

  @Test
  fun concurrentFirstRequestsSucceed() {
    repeat(rounds) { round ->
      // A fresh client each round, so every request in it is a first request.
      val client = liveClient()
      val results = arrayOfNulls<MutableMap<String, Any?>>(width)
      val thrown = atOnce { n -> results[n] = client.direct(linkedMapOf<String, Any?>("path" to "p$n")) }

      assertTrue(thrown.isEmpty(), "round $round threw: $thrown")
      results.forEachIndexed { n, res ->
        assertEquals(true, res?.get("ok"), "round $round, request $n failed: $res")
      }
    }
  }

  @Test
  fun concurrentResolutionsShareOneCachedOperation() {
    repeat(rounds) { round ->
      val client = liveClient()
      val utility = client.getUtility()
      val root = client.getRootCtx()
      val got = Array(width) { arrayOfNulls<Operation>(ops) }
      val thrown = atOnce { n ->
        for (k in 0 until ops) {
          got[n][k] = utility.makeContext(linkedMapOf<String, Any?>("opname" to "op$k"), root).op
        }
      }

      assertTrue(thrown.isEmpty(), "round $round threw: $thrown")
      for (k in 0 until ops) {
        val cached = utility.makeContext(linkedMapOf<String, Any?>("opname" to "op$k"), root).op
        for (n in 0 until width) {
          assertSame(cached, got[n][k], "round $round: op$k resolved to more than one Operation")
        }
      }
    }
  }

  private fun addedSecret(round: Int, n: Int, k: Int) = "ADDED-SECRET-$round-$n-$k"

  // Registers thread n's secrets, then counts the thread out of registering.
  private fun registerSecrets(
    utility: Utility, root: Context, round: Int, n: Int, registering: CountDownLatch,
  ) {
    try {
      for (k in 0 until ops) {
        utility.cleanAdd(root, addedSecret(round, n, k))
      }
    } finally {
      registering.countDown()
    }
  }

  private fun assertEverySecretMasked(utility: Utility, root: Context, round: Int) {
    for (n in 0 until width / 2) {
      for (k in 0 until ops) {
        val added = addedSecret(round, n, k)
        assertEquals("[redacted]", utility.clean(root, added),
          "round $round: $added was registered but not masked")
      }
    }
  }

  // Secrets registered on some threads while others clean: every clean masks
  // what was registered before it, the longer secret whole, and no
  // registration is lost.
  @Test
  fun concurrentRegistrationKeepsEverySecretMasked() {
    repeat(rounds / 4) { round ->
      val client = liveClient()
      val utility = client.getUtility()
      val root = client.getRootCtx()
      val inner = "INNER-SECRET-$round"
      utility.cleanAdd(root, inner)
      utility.cleanAdd(root, "OUTER-$inner-TAIL")
      val text = "a $inner b OUTER-$inner-TAIL c"
      val masked = "a [redacted] b [redacted] c"
      assertEquals(masked, utility.clean(root, text))

      val registering = CountDownLatch(width / 2)
      val wrong = ConcurrentLinkedQueue<Any?>()
      val thrown = atOnce { n ->
        if (n < width / 2) {
          registerSecrets(utility, root, round, n, registering)
        } else {
          while (0L < registering.count) {
            val cleaned = utility.clean(root, text)
            if (masked != cleaned) {
              wrong.add(cleaned)
            }
          }
        }
      }

      assertTrue(thrown.isEmpty(), "round $round threw: $thrown")
      assertTrue(wrong.isEmpty(), "round $round cleaned to: $wrong")
      assertEverySecretMasked(utility, root, round)
    }
  }

  // Requests on one client while secrets register on it: each request copies
  // the client's options, the registry among them.
  @Test
  fun concurrentRequestsSurviveRegistration() {
    repeat(rounds / 4) { round ->
      val client = liveClient()
      val utility = client.getUtility()
      val root = client.getRootCtx()
      val registering = CountDownLatch(width / 2)
      val failed = ConcurrentLinkedQueue<Any?>()
      val thrown = atOnce { n ->
        if (n < width / 2) {
          registerSecrets(utility, root, round, n, registering)
        } else {
          while (0L < registering.count) {
            val res = client.direct(linkedMapOf<String, Any?>("path" to "p$n"))
            if (true != res["ok"]) {
              failed.add(res)
              break
            }
          }
        }
      }

      assertTrue(thrown.isEmpty(), "round $round threw: $thrown")
      assertTrue(failed.isEmpty(), "round $round, a request failed: $failed")
      assertEverySecretMasked(utility, root, round)
    }
  }

  // A feature's requests and what it keeps for the client: options set beside
  // active, the transport's answer ("fail" with a 503, "slow" after the
  // deadline) and the field that counts each request once.
  private data class ConcurrentFeature(
    val options: MutableMap<String, Any?>? = null,
    val answer: String = "",
    val count: String? = null,
  )

  private val concurrentFeatures = mapOf(
    "audit" to ConcurrentFeature(count = "records"),
    "clienttrack" to ConcurrentFeature(count = "requests"),
    "cost" to ConcurrentFeature(count = "total.calls"),
    "idempotency" to ConcurrentFeature(
      linkedMapOf("methods" to mutableListOf<Any?>("GET", "POST")), count = "issued"),
    "metrics" to ConcurrentFeature(count = "total.count"),
    "netsim" to ConcurrentFeature(count = "calls"),
    "proxy" to ConcurrentFeature(
      linkedMapOf("url" to "http://proxy.concurrency.test:3128"), count = "routed"),
    "ratelimit" to ConcurrentFeature(linkedMapOf("rate" to 1000000)),
    "rbac" to ConcurrentFeature(
      linkedMapOf("rules" to linkedMapOf<String, Any?>("*" to "read"),
        "permissions" to mutableListOf<Any?>("read")), count = "allowed"),
    "retry" to ConcurrentFeature(
      linkedMapOf("count" to 1, "delay" to linkedMapOf("min" to 0, "max" to 0)), "fail", "attempts"),
    "streaming" to ConcurrentFeature(count = "opened"),
    "telemetry" to ConcurrentFeature(count = "spans"),
    "timeout" to ConcurrentFeature(linkedMapOf("ms" to 1), "slow", "count"),
  )

  // Answers each request with a list of one record, or as answer says.
  private fun concurrentFetch(answer: String) =
    BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>> { _, _ ->
      if ("slow" == answer) {
        Thread.sleep(10)
      }
      val fail = "fail" == answer
      linkedMapOf<String, Any?>(
        "status" to if (fail) 503 else 200,
        "statusText" to if (fail) "Service Unavailable" else "OK",
        "headers" to linkedMapOf<String, Any?>("content-type" to "application/json"),
        "json" to Supplier<Any?> { mutableListOf<Any?>(linkedMapOf<String, Any?>("id" to "c1")) },
      )
    }

  // The client's entity accessors, by name.
  private fun accessors(): List<String> =
    ProjectNameSDK::class.java.methods
      .filter {
        SdkEntity::class.java == it.returnType && 1 == it.parameterCount &&
          Map::class.java == it.parameterTypes[0]
      }
      .map { it.name }
      .sorted()

  private fun entity(client: ProjectNameSDK, accessor: String): SdkEntity =
    ProjectNameSDK::class.java.getMethod(accessor, Map::class.java)
      .invoke(client, *arrayOf<Any?>(null)) as SdkEntity

  // Lists the entity the client's named accessor makes, and returns what the
  // list threw.
  private fun concurrentList(
    client: ProjectNameSDK, accessor: String, ctrl: MutableMap<String, Any?>? = null,
  ): RuntimeException? =
    try {
      entity(client, accessor).list(null, ctrl)
      null
    } catch (err: RuntimeException) {
      err
    }

  // The field of the client's feature that path names: an int, or the size of
  // a list.
  private fun concurrentCount(client: ProjectNameSDK, name: String, path: String): Int {
    var v: Any? = client.features.firstOrNull { name == it.name } ?: return -1
    for (field in path.split(".")) {
      v = v!!.javaClass.getMethod("get" + field.replaceFirstChar { it.uppercase() }).invoke(v)
    }
    return if (v is List<*>) v.size else (v as Number).toInt()
  }

  // A live client with the named feature active, or with none where name is
  // null.
  private fun concurrentFeatureClient(name: String?, run: ConcurrentFeature): ProjectNameSDK {
    val features = bare()
    val opts = linkedMapOf<String, Any?>(
      "auth" to mapOf("active" to false),
      "base" to "http://concurrency.test/api",
      "system" to linkedMapOf<String, Any?>("fetch" to concurrentFetch(run.answer)),
      "feature" to features,
    )
    if (null != name) {
      val options = linkedMapOf<String, Any?>("active" to true)
      run.options?.let { options.putAll(it) }
      features[name] = options
    }
    return ProjectNameSDK(RunnerSupport.atPath(opts))
  }

  // Rounds of lists at once on the client, and what went wrong, or null.
  private fun concurrentRequests(
    client: ProjectNameSDK, name: String, run: ConcurrentFeature, accessor: String,
  ): String? {
    val failed = arrayOfNulls<RuntimeException>(rounds / 10 * width)
    for (round in 0 until rounds / 10) {
      val thrown = atOnce { n -> failed[round * width + n] = concurrentList(client, accessor) }
      if (thrown.isNotEmpty()) {
        return "round $round threw: $thrown"
      }
    }
    failed.forEachIndexed { i, err ->
      if ("" == run.answer && null != err) {
        return "request $i failed: $err"
      }
      if ("" != run.answer && null == err) {
        return "request $i succeeded against a ${run.answer} transport"
      }
    }
    val count = run.count ?: return null
    val got = concurrentCount(client, name, count)
    return if (failed.size == got) null else "$count is $got after ${failed.size} requests"
  }

  // Requests at once on one client with each of the SDK's features active:
  // what a feature keeps for the client is shared by every request, and
  // counts each request once.
  @Test
  fun concurrentFeaturesCountEachRequestOnce() {
    val plain = concurrentFeatureClient(null, ConcurrentFeature())
    val accessor = accessors().firstOrNull { null == concurrentList(plain, it) }
    assumeTrue(null != accessor, "no entity of this SDK lists")

    // The test feature answers in place of the transport.
    val names = (Helpers.toMapAny(Config.sharedConfig()["feature"])?.keys ?: emptySet())
      .filter { "test" != it }
      .sorted()

    var ran = 0
    val failures = mutableListOf<String>()
    for (name in names) {
      val run = concurrentFeatures[name] ?: ConcurrentFeature()
      val client = try {
        concurrentFeatureClient(name, run)
      } catch (err: RuntimeException) {
        println("features: the client refuses $name: ${err.message}")
        continue
      }
      // A feature can refuse a request by its shape, as validate refuses a
      // list missing a required parameter: list an entity it accepts. The limit
      // of a slow run is left out, as a busy machine passes it.
      val probed = if ("slow" == run.answer) ConcurrentFeature() else ConcurrentFeature(run.options)
      val probe = concurrentFeatureClient(name, probed)
      val lister = accessors().firstOrNull { null == concurrentList(probe, it) }
      if (null == lister) {
        println("features: no entity lists with $name active")
        continue
      }
      val failure = concurrentRequests(client, name, run, lister)
      if (null == failure) {
        ran++
      } else {
        failures.add("$name: $failure")
      }
    }
    println("features: ran $ran of ${names.size}")
    assertTrue(failures.isEmpty(), failures.joinToString("\n"))
  }

  // Loads at once on one test-mode client, whose mock keeps the records every
  // request of the client reads and writes.
  @Test
  fun concurrentTestModeRequestsSucceed() {
    val plain = ProjectNameSDK.testSDK()
    val seed = linkedMapOf<String, Any?>()
    for (accessor in accessors()) {
      seed[entity(plain, accessor).name] =
        linkedMapOf<String, Any?>("c1" to linkedMapOf<String, Any?>("id" to "c1"))
    }
    val client = ProjectNameSDK.testSDK(linkedMapOf<String, Any?>("entity" to seed),
      RunnerSupport.atPath(linkedMapOf<String, Any?>("feature" to bare())))
    val accessor = accessors().firstOrNull { null == concurrentLoad(client, it) }
    assumeTrue(null != accessor, "no entity of this SDK loads a seeded record")

    val failed = ConcurrentLinkedQueue<String>()
    val thrown = atOnce { _ ->
      for (i in 0 until rounds) {
        val err = concurrentLoad(client, accessor!!)
        if (null != err) {
          failed.add("load $i: $err")
          return@atOnce
        }
      }
    }

    assertTrue(thrown.isEmpty(), "threw: $thrown")
    assertTrue(failed.isEmpty(), "failed: $failed")
  }

  private fun concurrentLoad(client: ProjectNameSDK, accessor: String): RuntimeException? =
    try {
      entity(client, accessor).load(linkedMapOf<String, Any?>("id" to "c1"), null)
      null
    } catch (err: RuntimeException) {
      err
    }

  private val abandonedRounds = 10

  // Sits between timeout and cost, and holds an attempt until the test lets it
  // go: before it is sent where early, else, by the transport, once it is. The
  // attempt then writes on its call, as a wrapper does.
  class HeldFeature(val early: Boolean) : BaseFeature("held", "0.0.1", true) {

    val sent = CountDownLatch(1)
    val released = CountDownLatch(1)
    private val ended = CountDownLatch(1)
    // What the call does first, and what the attempt does last.
    var start: (Context) -> Unit = {}
    var late: (Context) -> Unit = {}
    var call: Context? = null
    private val mark = "x-held"

    override fun init(ctx: Context, options: MutableMap<String, Any?>) {
      val inner = ctx.utility!!.fetcher
      ctx.utility!!.fetcher = { own, url, fetchdef ->
        if (early) {
          released.await()
        }
        try {
          inner(own, url, fetchdef)
        } finally {
          written(own, fetchdef["headers"]).forEach { it!![mark] = "1" }
          late(own)
          ended.countDown()
        }
      }
    }

    override fun prePoint(ctx: Context) = start(ctx)

    // The caller comes here with its own call once it has an answer or has
    // given up, and goes on once the attempt is sent, unless that is held.
    override fun preResponse(ctx: Context) {
      call = ctx
      if (!early) {
        sent.await()
      }
    }

    private fun written(ctx: Context, headers: Any?) =
      listOf(ctx.out, ctx.ctrl.explain, Helpers.toMapAny(headers))

    // How much of what the attempt wrote the caller's call holds.
    fun marks() = written(call!!, call!!.spec!!.headers).count { it!!.containsKey(mark) }

    // Lets an attempt the deadline gave up on finish.
    fun land() {
      released.countDown()
      ended.await()
      assertEquals("timeout", (call!!.ctrl.err as SdkError).code)
    }
  }

  // An entity accessor that lists, on an SDK that takes a feature of the test's
  // own and these options.
  private fun heldLister(vararg options: String): String = lister("extend", *options)

  private fun lister(vararg options: String): String {
    for (id in options) {
      val entry = Option.OPTION[id]
      assumeTrue(null != entry && null == entry.retired, "this SDK takes no $id option")
    }
    val plain = concurrentFeatureClient(null, ConcurrentFeature())
    val accessor = accessors().firstOrNull { null == concurrentList(plain, it) }
    assumeTrue(null != accessor, "no entity of this SDK lists")
    return accessor!!
  }

  // Lists once on a new client whose attempt held holds, and returns the client.
  // A project may start retry, which would send another.
  private fun heldList(
    held: HeldFeature, accessor: String, ms: Int, cost: Map<String, Any?>? = null,
  ): ProjectNameSDK {
    val fetch = BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>> { url, def ->
      held.sent.countDown()
      held.released.await()
      concurrentFetch("").apply(url, def)
    }
    val client = ProjectNameSDK(RunnerSupport.atPath(linkedMapOf<String, Any?>(
      "auth" to mapOf("active" to false),
      "base" to "http://concurrency.test/api",
      "system" to linkedMapOf<String, Any?>("fetch" to fetch),
      "feature" to listOfNotNull(
        cost,
        linkedMapOf<String, Any?>("name" to "held", "active" to true),
        linkedMapOf<String, Any?>("name" to "timeout", "active" to true, "ms" to ms),
        linkedMapOf<String, Any?>("name" to "retry", "active" to false),
      ),
      "extend" to listOf(held),
    )))
    entity(client, accessor).list(
      null, linkedMapOf("explain" to linkedMapOf<String, Any?>(), "throw" to false))
    return client
  }

  // An attempt the deadline gave up on runs on, on a thread of its own, and
  // nothing it writes then reaches the caller. What an attempt taken in time
  // wrote does.
  @Test
  fun concurrentAbandonedAttemptLeavesItsCallAlone() {
    val accessor = heldLister("feature.timeout.ms")
    var seen = 0
    repeat(abandonedRounds) { round ->
      val held = HeldFeature(1 == round % 2)
      heldList(held, accessor, 5)
      held.land()
      seen += held.marks()
    }
    println("timeout: $abandonedRounds abandoned attempt(s), $seen write(s) seen by the caller")
    assertEquals(0, seen, "write(s) of an abandoned attempt on its caller's call")

    val held = HeldFeature(false)
    held.released.countDown()
    heldList(held, accessor, 60000)
    assertEquals(3, held.marks(), "of the 3 writes of an attempt taken in time")
  }

  // Has a call's entity hand out a link to a file as its url, as a model says it.
  private fun linked(ctx: Context) {
    val name = ctx.entity!!.name
    val entities = LinkedHashMap(Helpers.toMapAny(ctx.config!!["entity"])!!)
    entities[name] = Helpers.toMapAny(entities[name])!! + ("links" to listOf("url"))
    ctx.config = LinkedHashMap(ctx.config!!).also { it["entity"] = entities }
  }

  // An attempt the deadline gave up on masks the links its call held when it
  // started, whatever the caller does with its entity since. What the attempt
  // is told for itself stays with it.
  @Test
  fun concurrentAbandonedAttemptKeepsItsSecretsToItself() {
    val accessor = heldLister("feature.timeout.ms")
    repeat(abandonedRounds) { round ->
      val link = "https://files.example.test/e1?sig=" + addedSecret(round, 0, 0)
      val known = addedSecret(round, 1, 0)
      val told = addedSecret(round, 2, 0)
      val shown = mutableListOf<Any?>()
      val held = HeldFeature(1 == round % 2)
      held.start = { ctx ->
        linked(ctx)
        ctx.entity!!.data(linkedMapOf<String, Any?>("url" to link))
        ctx.utility!!.cleanAddCall(ctx, known)
      }
      held.late = { ctx ->
        ctx.utility!!.cleanAddCall(ctx, told)
        shown.add(ctx.utility!!.clean(ctx, "$known $told $link"))
      }
      heldList(held, accessor, 5)
      val call = held.call!!
      call.entity!!.data(linkedMapOf<String, Any?>("id" to "e2"))
      held.land()
      assertEquals(listOf<Any?>("[redacted] [redacted] [redacted]"), shown, "the attempt shows")
      assertFalse(call.utility!!.cleanSecret(call, "x-note", told), "the caller masks what the attempt was told")
    }
  }

  // The attempts the client's cost feature charged, at a price of 1 each: those
  // filed under an operation, then those under _.direct.
  private fun chargedAttempts(client: ProjectNameSDK): Pair<Int, Int> {
    val cost = client.features.first { "cost" == it.name }
    val ops = cost.javaClass.getMethod("getOps").invoke(cost) as Map<*, *>
    val (direct, own) = ops.entries.partition { "_.direct" == it.key }
    fun amount(filed: List<Map.Entry<*, *>>) = filed.sumOf { (_, bucket) ->
      (bucket!!.javaClass.getMethod("getAmount").invoke(bucket) as Number).toInt()
    }
    return amount(own) to amount(direct)
  }

  // cost files an attempt the deadline gave up on once, under the operation
  // that sent it, whether it was sent before the deadline or after.
  @Test
  fun concurrentAbandonedAttemptIsChargedToItsOperation() {
    val accessor = heldLister("feature.timeout.ms", "feature.cost.unit")
    var charged = 0
    var direct = 0
    repeat(abandonedRounds) { round ->
      val held = HeldFeature(1 == round % 2)
      val client = heldList(held, accessor, 5, linkedMapOf("name" to "cost", "active" to true, "unit" to 1))
      val early = chargedAttempts(client).first
      held.land()
      assertEquals(if (held.early) 0 else 1, early, "attempt(s) charged as the caller gave up on one")
      assertEquals(1, concurrentCount(client, "cost", "total.calls"), "call(s) for one request")
      val (own, other) = chargedAttempts(client)
      charged += own
      direct += other
    }
    println("cost: $abandonedRounds timed out request(s) charged $charged attempt(s) " +
      "to their operation, $direct to _.direct")
    assertEquals(abandonedRounds, charged, "attempt(s) charged to their operation")
    assertEquals(0, direct, "attempt(s) filed under _.direct")
  }

  // More calls than the common pool has workers.
  private val crowd = 4 * maxOf(2, Runtime.getRuntime().availableProcessors())

  // Runs each on a thread of its own, off the common pool.
  private val apart = Executor { run -> Thread(run).start() }

  // A client of this transport, or of the SDK's own where fetch is null, under
  // a deadline where ms is one.
  private fun crowdClient(
    base: String, ms: Int,
    fetch: BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>>? = null,
  ): ProjectNameSDK {
    val features = bare()
    features["retry"] = linkedMapOf<String, Any?>("active" to false)
    features["timeout"] =
      if (0 < ms) linkedMapOf<String, Any?>("active" to true, "ms" to ms)
      else linkedMapOf<String, Any?>("active" to false)
    val opts = linkedMapOf<String, Any?>(
      "auth" to mapOf("active" to false), "base" to base, "feature" to features)
    if (null != fetch) {
      opts["system"] = linkedMapOf<String, Any?>("fetch" to fetch)
    }
    return ProjectNameSDK(RunnerSupport.atPath(opts))
  }

  // How many of these lists have ended within 20 seconds, with this error's
  // code, or well where that is null.
  private fun ended(lists: List<CompletableFuture<RuntimeException?>>, code: String?): Int {
    val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
    return lists.count { list ->
      try {
        val err = list.get(maxOf(1L, end - System.nanoTime()), TimeUnit.NANOSECONDS)
        code == if (err is SdkError) err.code else err?.toString()
      } catch (e: TimeoutException) {
        false
      }
    }
  }

  // Calls from the common pool whose transport answers none: each ends at its
  // own deadline, whatever else waits for a worker.
  @Test
  fun concurrentDeadlinesHoldInTheCommonPool() {
    val accessor = lister("feature.timeout.ms")
    val released = CountDownLatch(1)
    val client = crowdClient("http://concurrency.test/api", 50, BiFunction { url, fetchdef ->
      released.await()
      concurrentFetch("").apply(url, fetchdef)
    })
    val lists = List(crowd) {
      CompletableFuture.supplyAsync<RuntimeException?> { concurrentList(client, accessor) }
    }
    val ended = ended(lists, "timeout")
    released.countDown()

    println("limits: $ended of $crowd calls from a shared pool ended at their deadline")
    assertEquals(crowd, ended, "calls ended at their deadline")
  }

  // Attempts answered once all of them are sent: no deadline passes while its
  // attempt waits for a thread.
  @Test
  fun concurrentAttemptsAreSentAtOnce() {
    val accessor = lister("feature.timeout.ms")
    val sent = CountDownLatch(crowd)
    val client = crowdClient("http://concurrency.test/api", 10000, BiFunction { url, fetchdef ->
      sent.countDown()
      sent.await()
      concurrentFetch("").apply(url, fetchdef)
    })
    val lists = List(crowd) {
      CompletableFuture.supplyAsync<RuntimeException?>({ concurrentList(client, accessor) }, apart)
    }
    val answered = ended(lists, null)
    val waiting = sent.count.toInt()
    repeat(waiting) { sent.countDown() }

    println("attempts: ${crowd - waiting} of $crowd sent at once")
    assertEquals(0, waiting, "attempts that waited for a thread")
    assertEquals(crowd, answered, "calls answered")
  }

  // Calls from the common pool whose transport needs a worker of it too: a call
  // that waits for its attempt leaves it one.
  @Test
  fun concurrentCallsLeaveTheCommonPoolAWorker() {
    val accessor = lister("feature.timeout.ms")
    val client = crowdClient("http://concurrency.test/api", 5000, BiFunction { url, fetchdef ->
      CompletableFuture.supplyAsync { concurrentFetch("").apply(url, fetchdef) }.join()
    })
    val lists = List(crowd) {
      CompletableFuture.supplyAsync<RuntimeException?> { concurrentList(client, accessor) }
    }
    val answered = ended(lists, null)

    println("workers: $answered of $crowd calls from a shared pool answered by a transport that needs it")
    assertEquals(crowd, answered, "calls answered")
  }

  // A server that counts each request as it comes, and answers it with a list
  // of one record once it may.
  private fun listener(came: CountDownLatch, released: CountDownLatch): HttpServer {
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.executor = apart
    server.createContext("/") { exchange ->
      came.countDown()
      released.await()
      val body = "[{\"id\":\"c1\"}]".toByteArray()
      exchange.responseHeaders.set("content-type", "application/json")
      exchange.sendResponseHeaders(200, body.size.toLong())
      exchange.responseBody.write(body)
      exchange.close()
    }
    server.start()
    return server
  }

  // A call that carries a signal, by the SDK's own transport, while the
  // application holds every worker of the common pool.
  @Test
  fun concurrentSignalNeedsNoWorkerOfTheCommonPool() {
    val accessor = lister()
    val server = listener(CountDownLatch(0), CountDownLatch(0))
    val client = crowdClient("http://127.0.0.1:${server.address.port}", 0)
    val free = CountDownLatch(1)
    val answered: Int
    try {
      holdWorkers(ForkJoinPool.getCommonPoolParallelism(), free)
      val ctrl = linkedMapOf<String, Any?>("signal" to CompletableFuture<Any?>())
      answered = ended(listOf(CompletableFuture.supplyAsync<RuntimeException?>(
        { concurrentList(client, accessor, ctrl) }, apart)), null)
    } finally {
      free.countDown()
      server.stop(0)
    }

    println("signal: $answered of 1 calls answered while a shared pool was busy")
    assertEquals(1, answered, "calls answered")
  }

  // A call on a worker that has queued others, cancelled once one of those is
  // sent too: a wait that ran it on top would end only after it.
  @Test
  fun concurrentCancelEndsACallBeforeThoseItQueued() {
    val accessor = lister()
    val came = CountDownLatch(2)
    val released = CountDownLatch(1)
    val server = listener(came, released)
    val client = crowdClient("http://127.0.0.1:${server.address.port}", 0)
    val queued = List(crowd) { CompletableFuture<RuntimeException?>() }
    val signal = CompletableFuture<Any?>()
    val own = CompletableFuture<RuntimeException?>()
    val cancelled: Int
    val answered: Int
    try {
      holdWorkers(maxOf(0, ForkJoinPool.getCommonPoolParallelism() - 1), released)
      ForkJoinPool.commonPool().execute {
        for (list in queued) {
          CompletableFuture.runAsync { list.complete(concurrentList(client, accessor)) }
        }
        Thread {
          came.await()
          signal.cancel(true)
        }.start()
        own.complete(concurrentList(client, accessor, linkedMapOf("signal" to signal)))
      }
      cancelled = ended(listOf(own), "request_aborted")
      released.countDown()
      answered = ended(queued, null)
    } finally {
      released.countDown()
      server.stop(0)
    }

    println("cancel: $cancelled of 1 calls ended at its cancel, and $answered of $crowd " +
      "it had queued were answered")
    assertEquals(1, cancelled, "calls ended at their cancel")
    assertEquals(crowd, answered, "queued calls answered")
  }

  // Whether a request carries the token: in its URL, in a header, or as the
  // key half of a Basic pair.
  private fun carries(url: String, fetchdef: Map<String, Any?>, token: String): Boolean {
    val headers = (fetchdef["headers"] as? Map<*, *>)?.values ?: listOf<Any?>()
    return (listOf<Any?>(url) + headers).any { place ->
      val text = place.toString()
      text.contains(token) || (text.startsWith("Basic ", ignoreCase = true) &&
        true == runCatching { String(Base64.getDecoder().decode(text.substring(6).trim()), Charsets.UTF_8) }
          .getOrNull()?.startsWith("$token:"))
    }
  }

  private val stale = "STALE-TOKEN"

  // A token endpoint, and an API that refuses the stale token. A refresh takes
  // 10 ms and answers the next token, or 300 ms and a 503 while failing is set.
  // A request carrying the stale token is refused once `held` such requests
  // have come, the nth of them n times gapms later.
  private inner class TokenApi(held: Int = 0, val gapms: Long = 0) :
    BiFunction<String, MutableMap<String, Any?>, MutableMap<String, Any?>> {

    val refreshed = AtomicInteger()
    val refused = AtomicInteger()
    val held = CountDownLatch(held)
    @Volatile var failing = false
    @Volatile var expires = 3600
    @Volatile var refreshing = {}

    override fun apply(url: String, fetchdef: MutableMap<String, Any?>): MutableMap<String, Any?> {
      if (url.endsWith("/auth/token")) {
        val n = refreshed.getAndIncrement()
        refreshing()
        if (failing) {
          Thread.sleep(300)
          return answer(503, linkedMapOf<String, Any?>())
        }
        Thread.sleep(10)
        return answer(200, linkedMapOf<String, Any?>("access_token" to "ACCESS$n", "expires_in" to expires))
      }
      if (carries(url, fetchdef, stale)) {
        val n = refused.getAndIncrement()
        held.countDown()
        held.await(10, TimeUnit.SECONDS)
        Thread.sleep(n * gapms)
        return answer(401, linkedMapOf<String, Any?>())
      }
      return answer(200, mutableListOf<Any?>(linkedMapOf<String, Any?>("id" to "c1")))
    }

    private fun answer(status: Int, body: Any?) = linkedMapOf<String, Any?>(
      "status" to status,
      "statusText" to if (200 == status) "OK" else "Refused",
      "headers" to linkedMapOf<String, Any?>("content-type" to "application/json"),
      "json" to Supplier<Any?> { body },
    )
  }

  // The accessor the secrets tests list with, or null where they cannot run
  // on this SDK, having said why after label.
  private fun secretsAccessor(label: String): String? {
    val features = Helpers.toMapAny(Config.sharedConfig()["feature"])
    val options = RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig()["options"]) ?: linkedMapOf())
    var skip = when {
      true != features?.containsKey("secrets") -> "this SDK lacks the secrets feature"
      !options.containsKey("auth") -> "this SDK's config declares no auth, so it places no credential"
      null == RunnerSupport.keyed(null) -> RunnerSupport.UNKEYED
      else -> null
    }
    val accessor = if (null != skip) null else concurrentFeatureClient(null, ConcurrentFeature()).let { plain ->
      accessors().firstOrNull { null == concurrentList(plain, it) }
    }
    if (null == skip && null == accessor) {
      skip = "no entity of this SDK lists"
    }
    if (null != skip) {
      println("$label: skipped, $skip")
    }
    return accessor
  }

  // A live client whose secrets feature refreshes its tokens from api, holding
  // `token` to start with where one is given.
  private fun secretsClient(api: TokenApi, token: String?): ProjectNameSDK {
    val features = bare()
    features["secrets"] = linkedMapOf<String, Any?>(
      "active" to true,
      "name" to "refresh_token",
      "providers" to mutableListOf<Any?>(linkedMapOf<String, Any?>(
        "kind" to "memory", "values" to linkedMapOf<String, Any?>("REFRESH_TOKEN" to "REFRESH01"))),
      "exchange" to linkedMapOf<String, Any?>(
        "active" to true, "grant" to "refresh_token",
        "url" to "http://concurrency.test/api/auth/token",
        "request" to "refresh_token", "response" to "access_token",
        "statuses" to mutableListOf<Any?>(401), "retries" to 1),
    )
    val opts = RunnerSupport.credential(token, null, RunnerSupport.schemeOf(RunnerSupport.keyed(null)))
    opts["base"] = "http://concurrency.test/api"
    opts["system"] = linkedMapOf<String, Any?>("fetch" to api)
    opts["feature"] = features
    return ProjectNameSDK(RunnerSupport.keyed(RunnerSupport.atPath(opts))!!)
  }

  // Lists on `width` threads released together, thread n after n times
  // staggerms, and returns what each list threw.
  private fun secretsLists(client: ProjectNameSDK, accessor: String, staggerms: Long): List<RuntimeException?> {
    val failed = arrayOfNulls<RuntimeException>(width)
    val thrown = atOnce { n ->
      Thread.sleep(n * staggerms)
      failed[n] = concurrentList(client, accessor)
    }
    assertTrue(thrown.isEmpty(), "threw: $thrown")
    return failed.toList()
  }

  // First requests at once on one client while its token endpoint fails:
  // they make one refresh between them and each fails with its error, and
  // the first request after it refreshes again.
  @Test
  fun concurrentFirstRequestsShareOneFailedRefresh() {
    val accessor = secretsAccessor("refresh") ?: return

    val api = TokenApi()
    api.failing = true
    val client = secretsClient(api, null)
    val failed = secretsLists(client, accessor, 0)
    val first = api.refreshed.get()
    val shared = failed.count { true == it?.message?.contains("token exchange failed: 503") }
    api.failing = false
    val next = concurrentList(client, accessor)

    println("refresh: $shared of $width first requests shared $first failed refresh(s)")
    assertEquals(1, first, "refreshes by the first requests")
    assertEquals(width, shared, "first requests failed with the refresh's error: $failed")
    assertEquals(null, next, "the request after the failure failed")
    assertEquals(2, api.refreshed.get(), "refreshes")
  }

  // Requests at once whose token the API refuses, each refusal answered later
  // than the last: they make one refresh between them.
  @Test
  fun concurrentRefusedRequestsShareOneRefresh() {
    val accessor = secretsAccessor("refusal") ?: return

    val api = TokenApi(width, 5)
    val failed = secretsLists(secretsClient(api, stale), accessor, 0)
    val succeeded = failed.count { null == it }

    println("refusal: $succeeded of ${api.refused.get()} refused requests shared " +
      "${api.refreshed.get()} refresh(s)")
    assertEquals(width, api.refused.get(), "requests refused")
    assertEquals(width, succeeded, "requests succeeded: $failed")
    assertEquals(1, api.refreshed.get(), "refreshes")
  }

  // Requests begun one after another while a token is refreshed, each carrying
  // the token held when it began: a request refused for its token takes the
  // token refreshed since, rather than refreshing again.
  @Test
  fun concurrentRequestsCompareTheTokenTheySent() {
    val accessor = secretsAccessor("placement") ?: return

    val api = TokenApi()
    val failed = secretsLists(secretsClient(api, stale), accessor, 5)
    val succeeded = failed.count { null == it }

    println("placement: $succeeded of $width requests made while a token was refreshed shared " +
      "${api.refreshed.get()} refresh(s)")
    assertEquals(width, succeeded, "requests succeeded: $failed")
    assertEquals(1, api.refreshed.get(), "refreshes")
  }

  // Requests begun one after another once the token is past its life: they
  // make one renewal between them.
  @Test
  fun concurrentRenewalsShareOneRefresh() {
    val accessor = secretsAccessor("renewal") ?: return

    val api = TokenApi()
    api.expires = 1
    val client = secretsClient(api, null)
    assertEquals(null, concurrentList(client, accessor), "the first request failed")
    val before = api.refreshed.get()
    api.expires = 3600
    Thread.sleep(1100)
    val failed = secretsLists(client, accessor, 5)
    val renewed = api.refreshed.get() - before
    val succeeded = failed.count { null == it }

    println("renewal: $succeeded of $width requests past their token's life shared $renewed refresh(s)")
    assertEquals(width, succeeded, "requests succeeded: $failed")
    assertEquals(1, renewed, "renewals")
  }

  // Requests that a worker of the common pool has queued when it refreshes: a
  // transport that waits there for its answer runs them on top of the wait,
  // and each needs the refresh.
  @Test
  fun concurrentQueuedRequestsShareOneRefresh() {
    val accessor = secretsAccessor("queued") ?: return

    val api = TokenApi()
    val begun = CountDownLatch(1)
    api.refreshing = {
      begun.countDown()
      CompletableFuture.runAsync({ Thread.sleep(50) }, apart).join()
    }
    val client = secretsClient(api, null)
    val lists = List(crowd) { CompletableFuture<RuntimeException?>() }
    CompletableFuture.runAsync {
      for (list in lists.drop(1)) {
        CompletableFuture.runAsync {
          begun.await()
          list.complete(concurrentList(client, accessor))
        }
      }
      lists[0].complete(concurrentList(client, accessor))
    }
    val succeeded = ended(lists, null)

    println("queued: $succeeded of $crowd requests from a shared pool shared " +
      "${api.refreshed.get()} refresh(s)")
    assertEquals(crowd, succeeded, "requests succeeded")
    assertEquals(1, api.refreshed.get(), "refreshes")
  }
}
