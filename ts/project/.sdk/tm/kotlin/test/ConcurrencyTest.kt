package KOTLINPACKAGE.sdktest

// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.

import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.ForkJoinPool
import java.util.concurrent.TimeUnit
import java.util.function.BiFunction
import java.util.function.Supplier

import org.junit.jupiter.api.Assertions.assertEquals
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
import KOTLINPACKAGE.core.Utility

class ConcurrencyTest {

  private val rounds = 200
  private val width = 8
  private val ops = 32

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
      linkedMapOf("methods" to mutableListOf<Any?>("GET")), count = "issued"),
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
  private fun concurrentList(client: ProjectNameSDK, accessor: String): RuntimeException? =
    try {
      entity(client, accessor).list(null, null)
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
    val opts = linkedMapOf<String, Any?>(
      "auth" to mapOf("active" to false),
      "base" to "http://concurrency.test/api",
      "system" to linkedMapOf<String, Any?>("fetch" to concurrentFetch(run.answer)),
    )
    if (null != name) {
      val options = linkedMapOf<String, Any?>("active" to true)
      run.options?.let { options.putAll(it) }
      opts["feature"] = linkedMapOf<String, Any?>(name to options)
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
    // A request its deadline cut short leaves the transport's answer running
    // in the common pool, where a later deadline would wait behind it.
    ForkJoinPool.commonPool().awaitQuiescence(30, TimeUnit.SECONDS)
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
      // list missing a required parameter: list an entity it accepts.
      val probe = concurrentFeatureClient(name, ConcurrentFeature(run.options))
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
    val client = ProjectNameSDK.testSDK(linkedMapOf<String, Any?>("entity" to seed), null)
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
}
