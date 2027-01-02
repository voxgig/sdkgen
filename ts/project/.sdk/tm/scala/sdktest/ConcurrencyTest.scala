// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.
// Those that need an access token share one refresh of it. An application may
// send them from the common pool, or hold every thread of that pool.

import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.util.concurrent.{CompletableFuture, ConcurrentLinkedQueue, CountDownLatch, CyclicBarrier, Executor,
  ForkJoinPool, TimeUnit, TimeoutException}
import java.util.concurrent.atomic.{AtomicInteger, AtomicReference}
import java.util.function.{BiFunction, Supplier}
import java.util.{Base64, LinkedHashMap, Map => JMap}

import com.sun.net.httpserver.HttpServer

import scala.jdk.CollectionConverters.*

import SCALAPACKAGE.core.{Config, Context, Helpers, Operation, ProjectNameSDK, SdkEntity, SdkError, Utility}
import SCALAPACKAGE.feature.BaseFeature
import SCALAPACKAGE.utility.OptionUtility

object SdkConcurrencyTestMain {

  private val Rounds = 200
  private val Width = 8
  private val Ops = 32

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)

  // A project may start these for every client: a cache would answer some of
  // these requests, and a rate limit would hold them.
  private def bare(): JMap[String, Object] =
    om("cache" -> om("active" -> SdkTestSupport.B(false)),
      "ratelimit" -> om("active" -> SdkTestSupport.B(false)))

  // A live client whose transport answers at once.
  private def liveClient(): ProjectNameSDK = {
    val json: Supplier[Object] = () => om("ok" -> SdkTestSupport.B(true))
    val fetch: BiFunction[String, JMap[String, Object], Object] = (_, _) =>
      om("status" -> SdkTestSupport.I(200), "statusText" -> "OK", "headers" -> om(), "json" -> json)
    new ProjectNameSDK(SdkTestSupport.atPath(om(
      "auth" -> om("active" -> SdkTestSupport.B(false)),
      "base" -> "http://concurrency.test/api",
      "allow" -> om("op" -> SdkTestSupport.jl("direct")),
      "feature" -> bare(),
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
    "idempotency" -> ConcurrentFeature(om("methods" -> SdkTestSupport.jl("GET", "POST")), count = "issued"),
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
  private def concurrentList(client: ProjectNameSDK, accessor: String,
      ctrl: JMap[String, Object] = null): RuntimeException =
    try {
      entity(client, accessor).list(null, ctrl)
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
    val features = bare()
    val opts = om(
      "auth" -> om("active" -> SdkTestSupport.B(false)),
      "base" -> "http://concurrency.test/api",
      "system" -> om("fetch" -> concurrentFetch(run.answer)),
      "feature" -> features)
    if (name != null) {
      val options = om("active" -> SdkTestSupport.B(true))
      if (run.options != null) options.putAll(run.options)
      features.put(name, options)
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

  private val AbandonedRounds = 10

  // Sits between timeout and cost, and holds an attempt until the test lets it
  // go: before it is sent where early, else, by the transport, once it is. The
  // attempt then writes on its call, as a wrapper does.
  private class HeldFeature(val early: Boolean) extends BaseFeature("held", "0.0.1", true) {

    val sent = new CountDownLatch(1)
    val released = new CountDownLatch(1)
    private val ended = new CountDownLatch(1)
    // What the call does first, and what the attempt does last.
    var start: Context => Unit = _ => ()
    var late: Context => Unit = _ => ()
    var call: Context = null
    private val mark = "x-held"

    override def init(ctx: Context, options: JMap[String, Object]): Unit = {
      val inner = ctx.utility.fetcher
      ctx.utility.fetcher = (own, url, fetchdef) => {
        if (early) released.await()
        try inner(own, url, fetchdef)
        finally {
          written(own, fetchdef.get("headers")).foreach(_.put(mark, "1"))
          late(own)
          ended.countDown()
        }
      }
    }

    override def prePoint(ctx: Context): Unit = start(ctx)

    // The caller comes here with its own call once it has an answer or has
    // given up, and goes on once the attempt is sent, unless that is held.
    override def preResponse(ctx: Context): Unit = {
      call = ctx
      if (!early) sent.await()
    }

    private def written(ctx: Context, headers: Object): List[JMap[String, Object]] =
      List(ctx.out, ctx.ctrl.explain, Helpers.toMapAny(headers))

    // How much of what the attempt wrote the caller's call holds.
    def marks(): Int = written(call, call.spec.headers).count(_.containsKey(mark))

    // Lets an attempt the deadline gave up on finish, and says what the caller
    // was told.
    def land(): String = {
      released.countDown()
      ended.await()
      call.ctrl.err match {
        case err: SdkError => err.code
        case other => String.valueOf(other)
      }
    }
  }

  // Why this SDK cannot be given these options, where it takes no such one.
  private def lacking(options: String*): Option[String] = options.find { id =>
    val entry = OptionUtility.OPTION.get(id)
    entry == null || entry.retired != null
  }.map("this SDK takes no " + _ + " option")

  // An entity accessor that lists, on an SDK that takes a feature of the test's
  // own and these options, or why there is none.
  private def heldLister(options: String*): Either[String, String] = lister("extend" +: options*)

  private def lister(options: String*): Either[String, String] =
    lacking(options*).toLeft(())
      .flatMap(_ => concurrentLister(concurrentFeatureClient(null, Plain)).toRight("no entity of this SDK lists"))

  // Has a call's entity hand out a link to a file as its url, as a model says it.
  private def linked(ctx: Context): Unit = {
    val name = ctx.entity.getName()
    val entities = new LinkedHashMap[String, Object](Helpers.toMapAny(ctx.config.get("entity")))
    val one = new LinkedHashMap[String, Object](Helpers.toMapAny(entities.get(name)))
    one.put("links", SdkTestSupport.jl("url"))
    entities.put(name, one)
    ctx.config = new LinkedHashMap[String, Object](ctx.config)
    ctx.config.put("entity", entities)
  }

  // What an attempt the deadline gave up on shows of a link its call held when
  // it started, of a value its call was told then, and of one it is told itself;
  // and whether its call masks the last.
  private def abandonedSecrets(round: Int, accessor: String): (Object, Boolean) = {
    val link = "https://files.example.test/e1?sig=" + addedSecret(round, 0, 0)
    val known = addedSecret(round, 1, 0)
    val told = addedSecret(round, 2, 0)
    val shown = new AtomicReference[Object]()
    val held = new HeldFeature(1 == round % 2)
    held.start = ctx => {
      linked(ctx)
      ctx.entity.data(om("url" -> link))
      ctx.utility.cleanAddCall(ctx, known)
    }
    held.late = ctx => {
      ctx.utility.cleanAddCall(ctx, told)
      shown.set(ctx.utility.clean(ctx, link + " " + known + " " + told))
    }
    heldList(held, accessor, 5)
    held.call.entity.data(om("id" -> "e2"))
    held.land()
    (shown.get, held.call.utility.cleanSecret(held.call, "x-note", told))
  }

  // How a file transfer ended for its call at its limit, and whether the call
  // then masks the link that the transfer was sent on to after it.
  private def abandonedTransfer(round: Int): (String, Boolean) = {
    val link = "https://files.example.test/e1?sig=" + addedSecret(round, 0, 0)
    val sent = new CountDownLatch(1)
    val released = new CountDownLatch(1)
    val followed = new CountDownLatch(1)
    val fetch: BiFunction[String, JMap[String, Object], Object] = (url, _) =>
      if (link == url) {
        followed.countDown()
        om("status" -> SdkTestSupport.I(200), "headers" -> om())
      }
      else {
        sent.countDown()
        // As a transport that does not end when its thread is interrupted.
        var waiting = true
        while (waiting) {
          try {
            released.await()
            waiting = false
          }
          catch { case _: InterruptedException => }
        }
        om("status" -> SdkTestSupport.I(302), "headers" -> om("location" -> link))
      }
    val client = new ProjectNameSDK(SdkTestSupport.atPath(om(
      "auth" -> om("active" -> SdkTestSupport.B(false)),
      "base" -> "https://api.example.test",
      // A project may start retry, which would send another.
      "feature" -> om("binary" -> om("connect" -> SdkTestSupport.I(20)),
        "retry" -> om("active" -> SdkTestSupport.B(false))),
      "system" -> om("fetch" -> fetch))))
    val utility = client.getUtility()
    val call = utility.makeContext(om("opname" -> "load", "ctrl" -> om()), client.getRootCtx())
    val ended =
      try {
        utility.fetcher(call, "https://api.example.test/e1", om("method" -> "GET", "headers" -> om(),
          "transfer" -> om("slot" -> "file", "direction" -> "read")))
        "answered"
      }
      catch { case err: SdkError => err.code }
    released.countDown()
    // Given up before its thread started, a transfer is never sent.
    if (!sent.await(1, TimeUnit.SECONDS)) abandonedTransfer(round)
    else if (!followed.await(10, TimeUnit.SECONDS)) ("not sent on", false)
    else (ended, utility.cleanSecret(call, "x-note", link))
  }

  // Lists once on a new client whose attempt held holds, and returns the client.
  // A project may start retry, which would send another.
  private def heldList(held: HeldFeature, accessor: String, ms: Int,
      cost: JMap[String, Object] = null): ProjectNameSDK = {
    val on = SdkTestSupport.B(true)
    val fetch: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
      held.sent.countDown()
      held.released.await()
      concurrentFetch("").apply(url, fetchdef)
    }
    val features = List(cost, om("name" -> "held", "active" -> on),
      om("name" -> "timeout", "active" -> on, "ms" -> SdkTestSupport.I(ms)),
      om("name" -> "retry", "active" -> SdkTestSupport.B(false))).filter(_ != null)
    val client = new ProjectNameSDK(SdkTestSupport.atPath(om(
      "auth" -> om("active" -> SdkTestSupport.B(false)),
      "base" -> "http://concurrency.test/api",
      "system" -> om("fetch" -> fetch),
      "feature" -> SdkTestSupport.jl(features*),
      "extend" -> SdkTestSupport.jl(held))))
    entity(client, accessor).list(null, om("explain" -> om(), "throw" -> SdkTestSupport.B(false)))
    client
  }

  // The attempts the client's cost feature charged, at a price of 1 each: those
  // filed under an operation, and those under _.direct.
  private def chargedAttempts(client: ProjectNameSDK): (Int, Int) = {
    val cost = client.features.asScala.find(f => "cost" == f.getName()).get
    val ops = cost.getClass.getMethod("ops").invoke(cost).asInstanceOf[JMap[String, Object]].asScala
    val (direct, own) = ops.toList.partition("_.direct" == _._1)
    def amount(filed: List[(String, Object)]): Int = filed.map((_, bucket) =>
      bucket.getClass.getMethod("amount").invoke(bucket).asInstanceOf[Number].intValue).sum
    (amount(own), amount(direct))
  }

  // More calls than the common pool has workers.
  private val Crowd = 4 * Math.max(2, Runtime.getRuntime.availableProcessors())

  // Runs each on a thread of its own, off the common pool.
  private val Apart: Executor = (run: Runnable) => new Thread(run).start()

  // A client of this transport, or of the SDK's own where fetch is null, under
  // a deadline where ms is one.
  private def crowdClient(base: String, ms: Int,
      fetch: BiFunction[String, JMap[String, Object], Object] = null): ProjectNameSDK = {
    val features = bare()
    features.put("retry", om("active" -> SdkTestSupport.B(false)))
    features.put("timeout",
      if (0 < ms) om("active" -> SdkTestSupport.B(true), "ms" -> SdkTestSupport.I(ms))
      else om("active" -> SdkTestSupport.B(false)))
    val opts = om("auth" -> om("active" -> SdkTestSupport.B(false)), "base" -> base, "feature" -> features)
    if (fetch != null) opts.put("system", om("fetch" -> fetch))
    new ProjectNameSDK(SdkTestSupport.atPath(opts))
  }

  private def listed(executor: Executor)(list: => RuntimeException): CompletableFuture[RuntimeException] = {
    val out = new CompletableFuture[RuntimeException]()
    CompletableFuture.runAsync(() => out.complete(list), executor)
    out
  }

  // How many of these lists have ended within 20 seconds, with this error's
  // code, or well where that is null.
  private def ended(lists: Seq[CompletableFuture[RuntimeException]], code: String): Int = {
    val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
    lists.count { list =>
      try code == (list.get(Math.max(1L, end - System.nanoTime()), TimeUnit.NANOSECONDS) match {
        case null => null
        case err: SdkError => err.code
        case err => err.toString
      })
      catch { case _: TimeoutException => false }
    }
  }

  // A server that counts each request as it comes, and answers it with a list
  // of one record once it may.
  private def listener(came: CountDownLatch, released: CountDownLatch): HttpServer = {
    val server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0)
    server.setExecutor(Apart)
    server.createContext("/", exchange => {
      came.countDown()
      released.await()
      val body = "[{\"id\":\"c1\"}]".getBytes(StandardCharsets.UTF_8)
      exchange.getResponseHeaders.set("content-type", "application/json")
      exchange.sendResponseHeaders(200, body.length)
      exchange.getResponseBody.write(body)
      exchange.close()
    })
    server.start()
    server
  }

  // Work of the application's own, on so many workers of the common pool until
  // they may go on.
  private def hold(workers: Int, free: CountDownLatch): Unit = {
    val busy = new CountDownLatch(workers)
    for (_ <- 0 until workers) ForkJoinPool.commonPool().execute(() => {
      busy.countDown()
      free.await()
    })
    busy.await()
  }

  private val Stale = "STALE-TOKEN"

  // Whether a request carries the token: in its URL, in a header, or as the
  // key half of a Basic pair.
  private def carries(url: String, fetchdef: JMap[String, Object], token: String): Boolean = {
    val headers = fetchdef.get("headers") match {
      case m: JMap[?, ?] => m.values().asScala.map(String.valueOf).toList
      case _ => Nil
    }
    (url :: headers).exists(text => text.contains(token) || text.split(" ").exists { word =>
      try new String(Base64.getDecoder.decode(word), StandardCharsets.UTF_8).startsWith(token + ":")
      catch { case _: IllegalArgumentException => false }
    })
  }

  // A token endpoint, and an API that refuses Stale except on a path ending in
  // /fine. A refresh takes 10 ms, or waits for release where there is one, and
  // answers the next token, or 300 ms and a 503 while failing is set. A request
  // carrying Stale is refused once `held` such requests have come, the nth of
  // them n times gapms later.
  private final class TokenApi(held: Int = 0, gapms: Long = 0, val release: CountDownLatch = null) {
    val refreshed = new AtomicInteger()
    val refused = new AtomicInteger()
    val entered = new CountDownLatch(1)
    @volatile var running = false
    @volatile var failing = false
    @volatile var expires = 3600
    @volatile var refreshing: () => Unit = () => ()
    private val holding = new CountDownLatch(held)

    val fetch: BiFunction[String, JMap[String, Object], Object] = (url, fetchdef) => {
      val path = url.takeWhile(_ != '?')
      if (path.endsWith("/auth/token")) {
        val n = refreshed.getAndIncrement()
        val refuse = failing
        running = true
        entered.countDown()
        refreshing()
        if (release != null) release.await(5, TimeUnit.SECONDS)
        else Thread.sleep(if (refuse) 300 else 10)
        running = false
        if (refuse) answer(503, om())
        else answer(200, om("access_token" -> ("ACCESS" + n), "expires_in" -> SdkTestSupport.I(expires)))
      }
      else if (carries(url, fetchdef, Stale) && !path.endsWith("/fine")) {
        val n = refused.getAndIncrement()
        holding.countDown()
        holding.await(10, TimeUnit.SECONDS)
        Thread.sleep(n * gapms)
        answer(401, om())
      }
      else answer(200, om("ok" -> SdkTestSupport.B(true)))
    }

    private def answer(status: Int, body: JMap[String, Object]): JMap[String, Object] = {
      val json: Supplier[Object] = () => body
      om("status" -> SdkTestSupport.I(status), "statusText" -> (if (200 == status) "OK" else "Refused"),
        "headers" -> om("content-type" -> "application/json"), "json" -> json)
    }
  }

  // Whether the secrets tests can run on this SDK, having said why after label
  // where they cannot.
  private def secretsRun(label: String): Boolean = {
    val config = Config.sharedConfig()
    val options = SdkTestSupport.atHome(Helpers.toMapAny(config.get("options")))
    val features = Helpers.toMapAny(config.get("feature"))
    val skip =
      if (features == null || !features.containsKey("secrets")) "this SDK lacks the secrets feature"
      else if (options == null || !options.containsKey("auth"))
        "this SDK's config declares no auth, so it places no credential"
      else if (null == SdkTestSupport.keyed(null)) SdkTestSupport.UNKEYED
      else null
    if (skip != null) println(label + ": skipped, " + skip)
    skip == null
  }

  // A live client whose secrets feature refreshes its tokens from api, holding
  // `token` to start with where one is given.
  private def secretsClient(api: TokenApi, token: String): ProjectNameSDK = {
    val on = SdkTestSupport.B(true)
    val features = bare()
    features.put("secrets", om(
      "active" -> on,
      "name" -> "refresh_token",
      "providers" -> SdkTestSupport.jl(om("kind" -> "memory", "values" -> om("REFRESH_TOKEN" -> "REFRESH01"))),
      "exchange" -> om(
        "active" -> on, "grant" -> "refresh_token",
        "url" -> "http://concurrency.test/api/auth/token",
        "request" -> "refresh_token", "response" -> "access_token",
        "statuses" -> SdkTestSupport.jl(SdkTestSupport.I(401)), "retries" -> SdkTestSupport.I(1))))
    val opts = SdkTestSupport.credential(token, null, SdkTestSupport.schemeOf(SdkTestSupport.keyed(null)))
    opts.putAll(om(
      "base" -> "http://concurrency.test/api",
      "allow" -> om("op" -> SdkTestSupport.jl("direct")),
      "system" -> om("fetch" -> api.fetch),
      "feature" -> features))
    new ProjectNameSDK(SdkTestSupport.keyed(SdkTestSupport.atPath(opts)))
  }

  // Requests on Width threads released together, thread n after n times
  // staggerms, and what each answered.
  private def secretsRequests(client: ProjectNameSDK, staggerms: Long): List[JMap[String, Object]] = {
    val answers = new Array[JMap[String, Object]](Width)
    val thrown = atOnce { n =>
      Thread.sleep(n * staggerms)
      answers(n) = client.direct(om("path" -> ("p" + n)))
    }
    if (thrown.nonEmpty) throw new IllegalStateException("threw: " + thrown)
    answers.toList
  }

  private def succeeded(res: JMap[String, Object]): Boolean = java.lang.Boolean.TRUE == res.get("ok")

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
              // list missing a required parameter: list an entity it accepts. The
              // limit of a slow run is left out, as a busy machine passes it.
              val probed = if (run.answer == "slow") Plain else ConcurrentFeature(run.options)
              concurrentLister(concurrentFeatureClient(name, probed)) match {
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
      val client = ProjectNameSDK.testSDK(om("entity" -> seed),
        SdkTestSupport.atPath(om("feature" -> bare())))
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

    // An attempt the deadline gave up on runs on, on a thread of its own, and
    // nothing it writes then reaches the caller. What an attempt taken in time
    // wrote does.
    rep.scope("concurrency.abandoned.call") {
      heldLister("feature.timeout.ms") match {
        case Left(why) => println("timeout: skipped, " + why)
        case Right(accessor) =>
          val told = scala.collection.mutable.Set[String]()
          var seen = 0
          for (round <- 0 until AbandonedRounds) {
            val held = new HeldFeature(1 == round % 2)
            heldList(held, accessor, 5)
            told += held.land()
            seen += held.marks()
          }
          val line = "timeout: " + AbandonedRounds + " abandoned attempt(s), " + seen +
            " write(s) seen by the caller"
          println(line)
          rep.check("concurrency.abandoned.call", 0 == seen && Set("timeout") == told, line + ", told " + told)

          val held = new HeldFeature(false)
          held.released.countDown()
          heldList(held, accessor, 60000)
          rep.check("concurrency.abandoned.intime", 3 == held.marks(),
            "the caller sees " + held.marks() + " of the 3 writes of an attempt taken in time")
      }
    }

    // An attempt the deadline gave up on masks the links its call held when it
    // started, whatever the caller does with its entity since. What the attempt
    // is told for itself stays with it.
    rep.scope("concurrency.abandoned.secrets") {
      heldLister("feature.timeout.ms") match {
        case Left(why) => println("secrets of an attempt: skipped, " + why)
        case Right(accessor) =>
          val wrong = (0 until AbandonedRounds).map(abandonedSecrets(_, accessor))
            .filter(_ != ("[redacted] [redacted] [redacted]", false))
          rep.check("concurrency.abandoned.secrets", wrong.isEmpty,
            "the attempt shows, and its caller masks what it was told: " + wrong.mkString(", "))
      }
    }

    // A file transfer given up at its limit can still be sent on, to a link
    // that its call, ended by then, is not told.
    rep.scope("concurrency.abandoned.transfer") {
      lacking("feature.binary.connect", "system.fetch") match {
        case Some(why) => println("transfer: skipped, " + why)
        case None =>
          val wrong = (0 until AbandonedRounds).map(abandonedTransfer).filter(_ != ("timeout", false))
          rep.check("concurrency.abandoned.transfer", wrong.isEmpty,
            "the transfer ended, and its caller masks the link it was sent on to: " + wrong.mkString(", "))
      }
    }

    // cost files an attempt the deadline gave up on once, under the operation
    // that sent it, whether it was sent before the deadline or after.
    rep.scope("concurrency.abandoned.cost") {
      heldLister("feature.timeout.ms", "feature.cost.unit") match {
        case Left(why) => println("cost: skipped, " + why)
        case Right(accessor) =>
          var (charged, direct, early, calls) = (0, 0, 0, 0)
          for (round <- 0 until AbandonedRounds) {
            val held = new HeldFeature(1 == round % 2)
            val client = heldList(held, accessor, 5, om("name" -> "cost",
              "active" -> SdkTestSupport.B(true), "unit" -> SdkTestSupport.I(1)))
            early += chargedAttempts(client)._1
            held.land()
            calls += concurrentCount(client, "cost", "total.calls")
            val (own, other) = chargedAttempts(client)
            charged += own
            direct += other
          }
          val line = "cost: " + AbandonedRounds + " timed out request(s) charged " + charged +
            " attempt(s) to their operation, " + direct + " to _.direct"
          println(line)
          rep.check("concurrency.abandoned.cost",
            AbandonedRounds == charged && 0 == direct && AbandonedRounds == calls && AbandonedRounds / 2 == early,
            line + "; " + calls + " call(s), " + early + " attempt(s) charged as the caller gave up")
      }
    }

    // Calls from the common pool whose transport answers none: each ends at its
    // own deadline, whatever else waits for a worker.
    rep.scope("concurrency.pool.limits") {
      lister("feature.timeout.ms") match {
        case Left(why) => println("limits: skipped, " + why)
        case Right(accessor) =>
          val released = new CountDownLatch(1)
          val client = crowdClient("http://concurrency.test/api", 50, (url, fetchdef) => {
            released.await()
            concurrentFetch("").apply(url, fetchdef)
          })
          val got = ended(List.fill(Crowd)(listed(ForkJoinPool.commonPool())(concurrentList(client, accessor))),
            "timeout")
          released.countDown()
          val line = "limits: " + got + " of " + Crowd + " calls from a shared pool ended at their deadline"
          println(line)
          rep.check("concurrency.pool.limits", Crowd == got, line)
      }
    }

    // Attempts answered once all of them are sent: no deadline passes while its
    // attempt waits for a thread.
    rep.scope("concurrency.pool.attempts") {
      lister("feature.timeout.ms") match {
        case Left(why) => println("attempts: skipped, " + why)
        case Right(accessor) =>
          val sent = new CountDownLatch(Crowd)
          val client = crowdClient("http://concurrency.test/api", 10000, (url, fetchdef) => {
            sent.countDown()
            sent.await()
            concurrentFetch("").apply(url, fetchdef)
          })
          val answered = ended(List.fill(Crowd)(listed(Apart)(concurrentList(client, accessor))), null)
          val waiting = sent.getCount.toInt
          for (_ <- 0 until waiting) sent.countDown()
          val line = "attempts: " + (Crowd - waiting) + " of " + Crowd + " sent at once"
          println(line)
          rep.check("concurrency.pool.attempts", 0 == waiting && Crowd == answered, line + ", " + answered + " answered")
      }
    }

    // Calls from the common pool whose transport needs a worker of it too: a
    // call that waits for its attempt leaves it one.
    rep.scope("concurrency.pool.workers") {
      lister("feature.timeout.ms") match {
        case Left(why) => println("workers: skipped, " + why)
        case Right(accessor) =>
          val client = crowdClient("http://concurrency.test/api", 5000, (url, fetchdef) =>
            CompletableFuture.supplyAsync(() => concurrentFetch("").apply(url, fetchdef)).join())
          val answered = ended(List.fill(Crowd)(listed(ForkJoinPool.commonPool())(concurrentList(client, accessor))),
            null)
          val line = "workers: " + answered + " of " + Crowd +
            " calls from a shared pool answered by a transport that needs it"
          println(line)
          rep.check("concurrency.pool.workers", Crowd == answered, line)
      }
    }

    // A call that carries a signal, by the SDK's own transport, while the
    // application holds every worker of the common pool.
    rep.scope("concurrency.pool.signal") {
      lister() match {
        case Left(why) => println("signal: skipped, " + why)
        case Right(accessor) =>
          val server = listener(new CountDownLatch(0), new CountDownLatch(0))
          val client = crowdClient("http://127.0.0.1:" + server.getAddress.getPort, 0)
          val free = new CountDownLatch(1)
          val answered =
            try {
              hold(ForkJoinPool.getCommonPoolParallelism, free)
              val ctrl = om("signal" -> new CompletableFuture[Object]())
              ended(List(listed(Apart)(concurrentList(client, accessor, ctrl))), null)
            }
            finally {
              free.countDown()
              server.stop(0)
            }
          val line = "signal: " + answered + " of 1 calls answered while a shared pool was busy"
          println(line)
          rep.check("concurrency.pool.signal", 1 == answered, line)
      }
    }

    // A call on a worker that has queued others, cancelled once one of those is
    // sent too: a wait that ran it on top would end only after it.
    rep.scope("concurrency.pool.cancel") {
      lister() match {
        case Left(why) => println("cancel: skipped, " + why)
        case Right(accessor) =>
          val came = new CountDownLatch(2)
          val released = new CountDownLatch(1)
          val server = listener(came, released)
          val client = crowdClient("http://127.0.0.1:" + server.getAddress.getPort, 0)
          val queued = List.fill(Crowd)(new CompletableFuture[RuntimeException]())
          val signal = new CompletableFuture[Object]()
          val own = new CompletableFuture[RuntimeException]()
          val (cancelled, answered) =
            try {
              hold(Math.max(0, ForkJoinPool.getCommonPoolParallelism - 1), released)
              CompletableFuture.runAsync(() => {
                for (list <- queued)
                  CompletableFuture.runAsync(() => list.complete(concurrentList(client, accessor)))
                Apart.execute(() => {
                  came.await()
                  signal.cancel(true)
                })
                own.complete(concurrentList(client, accessor, om("signal" -> signal)))
              })
              val first = ended(List(own), "request_aborted")
              released.countDown()
              (first, ended(queued, null))
            }
            finally {
              released.countDown()
              server.stop(0)
            }
          val line = "cancel: " + cancelled + " of 1 calls ended at its cancel, and " + answered + " of " +
            Crowd + " it had queued were answered"
          println(line)
          rep.check("concurrency.pool.cancel", 1 == cancelled && Crowd == answered, line)
      }
    }

    // First requests at once on one client while its token endpoint fails:
    // they make one refresh between them and each fails with its error, and
    // the first request after it refreshes again.
    if (secretsRun("refresh")) rep.scope("concurrency.refresh") {
      val api = new TokenApi()
      api.failing = true
      val client = secretsClient(api, null)
      val answers = secretsRequests(client, 0)
      val first = api.refreshed.get
      val shared = answers.count(res => String.valueOf(res.get("err")).contains("token exchange failed: 503"))
      api.failing = false
      val next = client.direct(om("path" -> "next"))
      println("refresh: " + shared + " of " + Width + " first requests shared " + first + " failed refresh(s)")
      rep.check("concurrency.refresh", 1 == first && Width == shared && succeeded(next) && 2 == api.refreshed.get,
        first + " refresh(s) by " + answers + ", then " + next + " after " + api.refreshed.get)
    }

    // Requests at once whose token the API refuses, each refusal answered later
    // than the last: they make one refresh between them.
    if (secretsRun("refusal")) rep.scope("concurrency.refusal") {
      val api = new TokenApi(Width, 5)
      val answers = secretsRequests(secretsClient(api, Stale), 0)
      println("refusal: " + answers.count(succeeded) + " of " + api.refused.get + " refused requests shared " +
        api.refreshed.get + " refresh(s)")
      rep.check("concurrency.refusal", Width == api.refused.get && answers.forall(succeeded) && 1 == api.refreshed.get,
        api.refused.get + " refused, " + api.refreshed.get + " refresh(s): " + answers)
    }

    // Requests begun one after another while a token is refreshed, each carrying
    // the token held when it began: a request refused for its token takes the
    // token refreshed since, rather than refreshing again.
    if (secretsRun("placement")) rep.scope("concurrency.placement") {
      val api = new TokenApi()
      val answers = secretsRequests(secretsClient(api, Stale), 5)
      println("placement: " + answers.count(succeeded) + " of " + Width +
        " requests made while a token was refreshed shared " + api.refreshed.get + " refresh(s)")
      rep.check("concurrency.placement", answers.forall(succeeded) && 1 == api.refreshed.get,
        api.refreshed.get + " refresh(s): " + answers)
    }

    // Requests begun one after another once the token is past its life: they
    // make one renewal between them.
    if (secretsRun("renewal")) rep.scope("concurrency.renewal") {
      val api = new TokenApi()
      api.expires = 1
      val client = secretsClient(api, null)
      val start = client.direct(om("path" -> "start"))
      val before = api.refreshed.get
      api.expires = 3600
      Thread.sleep(1100)
      val answers = secretsRequests(client, 5)
      val renewed = api.refreshed.get - before
      println("renewal: " + answers.count(succeeded) + " of " + Width +
        " requests past their token's life shared " + renewed + " refresh(s)")
      rep.check("concurrency.renewal", succeeded(start) && answers.forall(succeeded) && 1 == renewed,
        "first " + start + ", then " + renewed + " refresh(s): " + answers)
    }

    // A request that needs no refresh is answered while one runs.
    if (secretsRun("waiting")) rep.scope("concurrency.waiting") {
      val api = new TokenApi(release = new CountDownLatch(1))
      val client = secretsClient(api, Stale)
      val refused = new AtomicReference[JMap[String, Object]]()
      val refresher = new Thread(() => refused.set(client.direct(om("path" -> "refused"))))
      refresher.start()
      val entered = api.entered.await(10, TimeUnit.SECONDS)
      val fine = client.direct(om("path" -> "fine"))
      val during = entered && succeeded(fine) && api.running
      api.release.countDown()
      refresher.join()
      println("waiting: " + (if (during) 1 else 0) + " of 1 requests needing no refresh answered while one ran")
      rep.check("concurrency.waiting", during && succeeded(refused.get) && 1 == api.refreshed.get,
        "answered " + fine + ", then " + refused.get + " after " + api.refreshed.get + " refresh(s)")
    }

    // Requests that a worker of the common pool has queued when it refreshes: a
    // transport that waits there for its answer runs them on top of the wait,
    // and each needs the refresh.
    if (secretsRun("queued")) rep.scope("concurrency.queued") {
      val api = new TokenApi()
      val begun = new CountDownLatch(1)
      api.refreshing = () => {
        begun.countDown()
        CompletableFuture.runAsync(() => Thread.sleep(50), Apart).join()
      }
      val client = secretsClient(api, null)
      val answers = List.fill(Crowd)(new CompletableFuture[JMap[String, Object]]())
      CompletableFuture.runAsync(() => {
        for ((answer, n) <- answers.zipWithIndex.tail) CompletableFuture.runAsync(() => {
          begun.await()
          answer.complete(client.direct(om("path" -> ("p" + n))))
        })
        answers.head.complete(client.direct(om("path" -> "p0")))
      })
      val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
      val got = answers.count { answer =>
        try succeeded(answer.get(Math.max(1L, end - System.nanoTime()), TimeUnit.NANOSECONDS))
        catch { case _: TimeoutException => false }
      }
      val line = "queued: " + got + " of " + Crowd + " requests from a shared pool shared " +
        api.refreshed.get + " refresh(s)"
      println(line)
      rep.check("concurrency.queued", Crowd == got && 1 == api.refreshed.get, line)
    }

    rep.finish("CONCURRENCY")
  }
}
