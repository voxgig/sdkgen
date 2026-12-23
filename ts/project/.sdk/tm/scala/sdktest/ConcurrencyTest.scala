// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.

import java.util.concurrent.{ConcurrentLinkedQueue, CountDownLatch, CyclicBarrier, ForkJoinPool, TimeUnit}
import java.util.function.{BiFunction, Supplier}
import java.util.{Map => JMap}

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, Context, Operation, ProjectNameSDK, SdkEntity, Utility}

object SdkConcurrencyTestMain {

  private val Rounds = 200
  private val Width = 8
  private val Ops = 32

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)

  // A live client whose transport answers at once.
  private def liveClient(): ProjectNameSDK = {
    val json: Supplier[Object] = () => om("ok" -> SdkTestSupport.B(true))
    val fetch: BiFunction[String, JMap[String, Object], Object] = (_, _) =>
      om("status" -> SdkTestSupport.I(200), "statusText" -> "OK", "headers" -> om(), "json" -> json)
    new ProjectNameSDK(SdkTestSupport.atPath(om(
      "auth" -> om("active" -> SdkTestSupport.B(false)),
      "base" -> "http://concurrency.test/api",
      "allow" -> om("op" -> SdkTestSupport.jl("direct")),
      "system" -> om("fetch" -> fetch))))
  }

  // Runs body on Width threads released together, and returns what they threw.
  private def atOnce(body: Int => Unit): List[Throwable] = {
    val start = new CyclicBarrier(Width)
    val thrown = new ConcurrentLinkedQueue[Throwable]()
    val threads = (0 until Width).map { n =>
      val runner: Runnable = () =>
        try {
          start.await()
          body(n)
        }
        catch { case e: Throwable => thrown.add(e); () }
      val thread = new Thread(runner)
      thread.start()
      thread
    }
    threads.foreach(_.join())
    thrown.toArray(new Array[Throwable](0)).toList
  }

  private def addedSecret(round: Int, n: Int, k: Int): String =
    "ADDED-SECRET-" + round + "-" + n + "-" + k

  // Registers thread n's secrets, then counts the thread out of registering.
  private def registerSecrets(utility: Utility, root: Context, round: Int, n: Int,
      registering: CountDownLatch): Unit =
    try {
      for (k <- 0 until Ops) utility.cleanAdd(root, addedSecret(round, n, k))
    }
    finally registering.countDown()

  // The first secret registered in the round that a clean leaves raw.
  private def unmasked(utility: Utility, root: Context, round: Int): Option[String] =
    (for (n <- 0 until Width / 2; k <- 0 until Ops) yield addedSecret(round, n, k))
      .find(added => "[redacted]" != utility.clean(root, added))

  // The first failure across the rounds, or null.
  private def firstFailure(round: Int => String): String = {
    var failure: String = null
    var n = 0
    while (failure == null && n < Rounds) {
      failure = round(n)
      n += 1
    }
    failure
  }

  // A feature's requests and what it keeps for the client: options set beside
  // active, the transport's answer ("fail" with a 503, "slow" after the
  // deadline) and the field that counts each request once.
  private case class ConcurrentFeature(options: JMap[String, Object] = null, answer: String = "",
      count: String = null)

  private val Plain = ConcurrentFeature()

  private val Features: Map[String, ConcurrentFeature] = Map(
    "audit" -> ConcurrentFeature(count = "records"),
    "clienttrack" -> ConcurrentFeature(count = "requests"),
    "cost" -> ConcurrentFeature(count = "total.calls"),
    "idempotency" -> ConcurrentFeature(om("methods" -> SdkTestSupport.jl("GET")), count = "issued"),
    "metrics" -> ConcurrentFeature(count = "total.count"),
    "netsim" -> ConcurrentFeature(count = "calls"),
    "proxy" -> ConcurrentFeature(om("url" -> "http://proxy.concurrency.test:3128"), count = "routed"),
    "ratelimit" -> ConcurrentFeature(om("rate" -> SdkTestSupport.I(1000000))),
    "rbac" -> ConcurrentFeature(
      om("rules" -> om("*" -> "read"), "permissions" -> SdkTestSupport.jl("read")), count = "allowed"),
    "retry" -> ConcurrentFeature(om("count" -> SdkTestSupport.I(1),
      "delay" -> om("min" -> SdkTestSupport.I(0), "max" -> SdkTestSupport.I(0))), "fail", "attempts"),
    "streaming" -> ConcurrentFeature(count = "opened"),
    "telemetry" -> ConcurrentFeature(count = "spans"),
    "timeout" -> ConcurrentFeature(om("ms" -> SdkTestSupport.I(1)), "slow", "count"))

  // Answers each request with a list of one record, or as answer says.
  private def concurrentFetch(answer: String): BiFunction[String, JMap[String, Object], Object] =
    (_, _) => {
      if ("slow" == answer) Thread.sleep(10)
      val fail = "fail" == answer
      val json: Supplier[Object] = () => SdkTestSupport.jl(om("id" -> "c1"))
      om("status" -> SdkTestSupport.I(if (fail) 503 else 200),
        "statusText" -> (if (fail) "Service Unavailable" else "OK"),
        "headers" -> om("content-type" -> "application/json"),
        "json" -> json)
    }

  // The client's entity accessors, by name.
  private def accessors(): List[String] =
    classOf[ProjectNameSDK].getMethods.toList
      .filter(m => classOf[SdkEntity] == m.getReturnType && 1 == m.getParameterCount
        && classOf[JMap[?, ?]] == m.getParameterTypes()(0))
      .map(_.getName).distinct.sorted

  private def entity(client: ProjectNameSDK, accessor: String): SdkEntity =
    classOf[ProjectNameSDK].getMethod(accessor, classOf[JMap[?, ?]])
      .invoke(client, null.asInstanceOf[Object]).asInstanceOf[SdkEntity]

  // Lists the entity the client's named accessor makes, and returns what the
  // list threw.
  private def concurrentList(client: ProjectNameSDK, accessor: String): RuntimeException =
    try {
      entity(client, accessor).list(null, null)
      null
    }
    catch { case err: RuntimeException => err }

  // The first of the client's entity accessors whose list succeeds.
  private def concurrentLister(client: ProjectNameSDK): Option[String] =
    accessors().find(accessor => null == concurrentList(client, accessor))

  private def concurrentLoad(client: ProjectNameSDK, accessor: String): RuntimeException =
    try {
      entity(client, accessor).load(om("id" -> "c1"), null)
      null
    }
    catch { case err: RuntimeException => err }

  // The field of the client's feature that path names: an int, or the size of
  // a list. Each field is read through the getter scala makes for it.
  private def concurrentCount(client: ProjectNameSDK, name: String, path: String): Int =
    client.features.asScala.find(f => name == f.getName()).map { f =>
      path.split("\\.").foldLeft(f: Object)((v, field) => v.getClass.getMethod(field).invoke(v)) match {
        case list: java.util.List[?] => list.size()
        case n: Number => n.intValue()
        case other => throw new IllegalStateException(path + " is not a count: " + other)
      }
    }.getOrElse(-1)

  // A live client with the named feature active, or with none where name is
  // null.
  private def concurrentFeatureClient(name: String, run: ConcurrentFeature): ProjectNameSDK = {
    val opts = om(
      "auth" -> om("active" -> SdkTestSupport.B(false)),
      "base" -> "http://concurrency.test/api",
      "system" -> om("fetch" -> concurrentFetch(run.answer)))
    if (name != null) {
      val options = om("active" -> SdkTestSupport.B(true))
      if (run.options != null) options.putAll(run.options)
      opts.put("feature", om(name -> options))
    }
    new ProjectNameSDK(SdkTestSupport.atPath(opts))
  }

  // Rounds of lists at once on the client, and what went wrong, or null.
  private def concurrentRequests(client: ProjectNameSDK, name: String, run: ConcurrentFeature,
      accessor: String): String = {
    val rounds = Rounds / 10
    val failed = new Array[RuntimeException](rounds * Width)
    val threw = (0 until rounds).iterator
      .map(round => (round, atOnce(n => failed(round * Width + n) = concurrentList(client, accessor))))
      .find(_._2.nonEmpty)
    // A request its deadline cut short leaves the transport's answer running
    // in the common pool, where a later deadline would wait behind it.
    ForkJoinPool.commonPool().awaitQuiescence(30, TimeUnit.SECONDS)
    val wrong = failed.indices.find(i => if ("" == run.answer) null != failed(i) else null == failed(i))
    if (threw.nonEmpty) "round " + threw.get._1 + " threw: " + threw.get._2
    else if (wrong.nonEmpty && "" == run.answer) "request " + wrong.get + " failed: " + failed(wrong.get)
    else if (wrong.nonEmpty) "request " + wrong.get + " succeeded against a " + run.answer + " transport"
    else if (null == run.count) null
    else {
      val got = concurrentCount(client, name, run.count)
      if (failed.length == got) null
      else run.count + " is " + got + " after " + failed.length + " requests"
    }
  }

  def main(args: Array[String]): Unit = {
    val rep = new SdkTestReport()

    rep.scope("concurrency.requests") {
      val failure = firstFailure { round =>
        // A fresh client each round, so every request in it is a first request.
        val client = liveClient()
        val results = new Array[JMap[String, Object]](Width)
        val thrown = atOnce(n => results(n) = client.direct(om("path" -> ("p" + n))))
        val failed = (0 until Width).find(n =>
          results(n) == null || java.lang.Boolean.TRUE != results(n).get("ok"))
        if (thrown.nonEmpty) "round " + round + " threw: " + thrown
        else failed.map(n => "round " + round + ", request " + n + " failed: " + results(n)).orNull
      }
      rep.check("concurrency.requests", failure == null, failure)
    }

    rep.scope("concurrency.operations") {
      val failure = firstFailure { round =>
        val client = liveClient()
        val utility = client.getUtility()
        val root = client.getRootCtx()
        val got = Array.ofDim[Operation](Width, Ops)
        val thrown = atOnce { n =>
          for (k <- 0 until Ops) {
            got(n)(k) = utility.makeContext(om("opname" -> ("op" + k)), root).op
          }
        }
        val split = (0 until Ops).find { k =>
          val cached = utility.makeContext(om("opname" -> ("op" + k)), root).op
          (0 until Width).exists(n => !(got(n)(k) eq cached))
        }
        if (thrown.nonEmpty) "round " + round + " threw: " + thrown
        else split.map(k => "round " + round + ": op" + k + " resolved to more than one Operation").orNull
      }
      rep.check("concurrency.operations", failure == null, failure)
    }

    // Secrets registered on some threads while others clean: every clean
    // masks what was registered before it, the longer secret whole, and no
    // registration is lost.
    rep.scope("concurrency.registry") {
      val masked = "a [redacted] b [redacted] c"
      val failure = firstFailure { round =>
        if (round >= Rounds / 4) null
        else {
          val client = liveClient()
          val utility = client.getUtility()
          val root = client.getRootCtx()
          val inner = "INNER-SECRET-" + round
          utility.cleanAdd(root, inner)
          utility.cleanAdd(root, "OUTER-" + inner + "-TAIL")
          val text = "a " + inner + " b OUTER-" + inner + "-TAIL c"
          val before = utility.clean(root, text)
          val registering = new CountDownLatch(Width / 2)
          val wrong = new ConcurrentLinkedQueue[Object]()
          val thrown = atOnce { n =>
            if (n < Width / 2) registerSecrets(utility, root, round, n, registering)
            else {
              while (0L < registering.getCount) {
                val got = utility.clean(root, text)
                if (masked != got) wrong.add(got)
              }
            }
          }
          if (masked != before) "round " + round + " cleaned to: " + before
          else if (thrown.nonEmpty) "round " + round + " threw: " + thrown
          else if (!wrong.isEmpty) "round " + round + " cleaned to: " + wrong
          else unmasked(utility, root, round)
            .map(added => "round " + round + ": " + added + " was registered but not masked").orNull
        }
      }
      rep.check("concurrency.registry", failure == null, failure)
    }

    // Requests on one client while secrets register on it: each request
    // copies the client's options, the registry among them.
    rep.scope("concurrency.registry.requests") {
      val failure = firstFailure { round =>
        if (round >= Rounds / 4) null
        else {
          val client = liveClient()
          val utility = client.getUtility()
          val root = client.getRootCtx()
          val registering = new CountDownLatch(Width / 2)
          val failed = new ConcurrentLinkedQueue[Object]()
          val thrown = atOnce { n =>
            if (n < Width / 2) registerSecrets(utility, root, round, n, registering)
            else {
              var going = true
              while (going && 0L < registering.getCount) {
                val res = client.direct(om("path" -> ("p" + n)))
                if (java.lang.Boolean.TRUE != res.get("ok")) {
                  failed.add(res)
                  going = false
                }
              }
            }
          }
          if (thrown.nonEmpty) "round " + round + " threw: " + thrown
          else if (!failed.isEmpty) "round " + round + ", a request failed: " + failed
          else unmasked(utility, root, round)
            .map(added => "round " + round + ": " + added + " was registered but not masked").orNull
        }
      }
      rep.check("concurrency.registry.requests", failure == null, failure)
    }

    // Requests at once on one client with each of the SDK's features active:
    // what a feature keeps for the client is shared by every request, and
    // counts each request once.
    rep.scope("concurrency.features") {
      concurrentLister(concurrentFeatureClient(null, Plain)) match {
        case None => println("features: skipped, no entity of this SDK lists")
        case Some(_) =>
          val names = Config.sharedConfig().get("feature").asInstanceOf[JMap[String, Object]]
            .keySet.asScala.toList
            // The test feature answers in place of the transport.
            .filter(_ != "test").sorted
          var ran = 0
          val failures = scala.collection.mutable.ListBuffer[String]()
          for (name <- names) {
            val run = Features.getOrElse(name, Plain)
            val client =
              try concurrentFeatureClient(name, run)
              catch {
                case err: RuntimeException =>
                  println("features: the client refuses " + name + ": " + err.getMessage)
                  null
              }
            if (client != null) {
              // A feature can refuse a request by its shape, as validate refuses a
              // list missing a required parameter: list an entity it accepts.
              concurrentLister(concurrentFeatureClient(name, ConcurrentFeature(run.options))) match {
                case None => println("features: no entity lists with " + name + " active")
                case Some(lister) =>
                  val failure = concurrentRequests(client, name, run, lister)
                  if (failure == null) ran += 1 else failures += name + ": " + failure
              }
            }
          }
          println("features: ran " + ran + " of " + names.size)
          rep.check("concurrency.features", failures.isEmpty, failures.mkString("\n"))
      }
    }

    // Loads at once on one test-mode client, whose mock keeps the records every
    // request of the client reads and writes.
    rep.scope("concurrency.testmode") {
      val plain = ProjectNameSDK.testSDK()
      val seed = om(accessors().map(a => entity(plain, a).getName() -> om("c1" -> om("id" -> "c1")))*)
      val client = ProjectNameSDK.testSDK(om("entity" -> seed), null)
      accessors().find(a => null == concurrentLoad(client, a)) match {
        case None => println("testmode: skipped, no entity of this SDK loads a seeded record")
        case Some(accessor) =>
          val failed = new ConcurrentLinkedQueue[String]()
          val thrown = atOnce { _ =>
            var i = 0
            while (i < Rounds) {
              val err = concurrentLoad(client, accessor)
              if (err == null) i += 1
              else {
                failed.add("load " + i + ": " + err)
                i = Rounds
              }
            }
          }
          rep.check("concurrency.testmode", thrown.isEmpty && failed.isEmpty,
            if (thrown.nonEmpty) "threw: " + thrown else "failed: " + failed)
      }
    }

    rep.finish("CONCURRENCY")
  }
}
