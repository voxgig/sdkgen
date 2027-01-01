package SCALAPACKAGE.feature

import java.util.{ArrayList, LinkedHashMap, Map => JMap}
import java.util.concurrent.{CompletableFuture, CompletionException, TimeUnit, TimeoutException}
import java.util.concurrent.atomic.AtomicLong
import java.util.function.Supplier
import SCALAPACKAGE.core.{Context, FetcherFn, Helpers, SdkClient}
import SCALAPACKAGE.utility.{Clean, Fetcher, ResultBody, Transfer}

// Per-request timeout: races each attempt, its answer's body included, against
// a deadline. The signal of the inner transport, which works on its own thread,
// is done once the deadline wins, and an answer that it still delivers is let go.
class TimeoutFeature extends BaseFeature("timeout", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  private val lock = new Object()
  var count: Int = 0
  var ms: Int = 0

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
    if (!this.active) return

    val inner: FetcherFn = ctx.utility.fetcher
    ctx.utility.fetcher = (ctx2, url, fetchdef) => withTimeout(ctx2, url, fetchdef, inner)
  }

  private def withTimeout(ctx: Context, url: String, fetchdef: JMap[String, Object], inner: FetcherFn): Object = {
    // A file transfer is bounded by its connect and idle limits instead.
    if (Transfer.transferOf(ctx, fetchdef) != null) {
      return Transfer.timed(ctx, fetchdef, (own, d) => inner(own, url, d))
    }

    val deadline = FeatureOptions.foptInt(this.options, "ms", 30000)
    if (deadline <= 0) return inner(ctx, url, fetchdef)

    // The deadline runs from here, not from the wait below: a caller paused
    // between the two would otherwise find a late response complete and take
    // it. The worker notes when it finished, so a response or a failure after
    // the deadline is a timeout however late the caller looks.
    val now = FeatureOptions.foptNow(this.options)
    val start = now.getAsLong
    val arrived = new AtomicLong(Long.MaxValue)
    val apart = new Apart(ctx, fetchdef)
    val lapse = Transfer.following(FeatureOptions.fsignal(fetchdef))
    apart.fetchdef.put("signal", lapse)
    val sup: Supplier[Object] = () => {
      try ResultBody.readAhead(apart.ctx, inner(apart.ctx, url, apart.fetchdef), lapse)
      finally arrived.set(now.getAsLong)
    }
    val fut = CompletableFuture.supplyAsync(sup)

    try {
      val remaining = Math.max(0L, deadline - (now.getAsLong - start))
      val out = try await(ctx, fut, lapse, remaining, FeatureOptions.fsignal(fetchdef))
      catch {
        case e: java.util.concurrent.ExecutionException =>
          if (deadline < arrived.get - start) throw timeout(ctx, deadline)
          apart.keep()
          throw unwrap(e)
      }
      if (deadline < arrived.get - start) {
        abandon(fut, lapse)
        throw timeout(ctx, deadline)
      }
      apart.keep()
      out
    }
    catch {
      case _: TimeoutException =>
        abandon(fut, lapse)
        throw timeout(ctx, deadline)
      case _: InterruptedException =>
        abandon(fut, lapse)
        Thread.currentThread().interrupt()
        throw new RuntimeException("interrupted")
    }
  }

  // An answer no one waits for any more is let go: now, while its body is
  // read, or when it lands.
  private def abandon(fut: CompletableFuture[Object], lapse: CompletableFuture[Void]): Unit = {
    lapse.complete(null)
    val letGo: java.util.function.Consumer[Object] = (res: Object) => Fetcher.closeBody(res)
    fut.thenAccept(letGo)
  }

  // An attempt's own copy of what a transport writes on a call: past the
  // deadline it goes on writing while the caller reads the call. keep hands
  // those writes back, once the caller has taken the attempt's answer.
  private class Apart(live: Context, sent: JMap[String, Object]) {
    val ctx: Context = live.clone()
    val fetchdef: JMap[String, Object] = new LinkedHashMap[String, Object](sent)
    private val kept = new ArrayList[Runnable]()

    ctx.out = mine(live.out)
    ctx.links = Clean.callLinks(live)
    if (live.ctrl != null) {
      ctx.ctrl = live.ctrl.clone()
      ctx.ctrl.explain = mine(live.ctrl.explain)
    }
    private val headers = Helpers.toMapAny(sent.get("headers"))
    private val own = mine(headers)
    if (own != null) fetchdef.put("headers", own)
    if (live.spec != null) {
      ctx.spec = live.spec.clone()
      if (live.spec.headers eq headers) ctx.spec.headers = own
    }

    // Only what changed goes back: an explain map a caller cannot write to
    // is left alone by a transport that writes none.
    private def mine(map: JMap[String, Object]): JMap[String, Object] = {
      if (map == null) return null
      val copy = new LinkedHashMap[String, Object](map)
      kept.add(() => {
        new ArrayList[String](map.keySet()).forEach((name) => if (!copy.containsKey(name)) map.remove(name))
        copy.forEach((name, value) =>
          if (!map.containsKey(name) || (value ne map.get(name))) map.put(name, value))
      })
      copy
    }

    def keep(): Unit = kept.forEach((hand) => hand.run())
  }

  // The response, or the caller's cancel, whichever comes first.
  private def await(ctx: Context, fut: CompletableFuture[Object], lapse: CompletableFuture[Void],
      ms: Long, signal: java.util.concurrent.Future[_]): Object = {
    if (signal == null) return fut.get(ms, TimeUnit.MILLISECONDS)
    val end = System.nanoTime() + ms * 1000000L
    while (true) {
      if (signal.isDone) {
        abandon(fut, lapse)
        throw ctx.makeError("request_aborted", "request aborted")
      }
      val left = (end - System.nanoTime()) / 1000000L
      if (left <= 0) throw new TimeoutException()
      try return fut.get(Math.min(left, 10L), TimeUnit.MILLISECONDS)
      catch { case _: TimeoutException => }
    }
    null
  }

  private def unwrap(e: java.util.concurrent.ExecutionException): Throwable = {
    var cause = e.getCause
    cause match { case ce: CompletionException if ce.getCause != null => cause = ce.getCause; case _ => }
    cause match {
      case re: RuntimeException => re
      case err: Error => err
      case _ => new RuntimeException(cause)
    }
  }

  private def timeout(ctx: Context, deadline: Int): Throwable = {
    track(deadline)
    ctx.makeError("timeout", "Request exceeded timeout of " + deadline + "ms")
  }

  private def track(deadline: Int): Unit = lock.synchronized {
    this.count += 1
    this.ms = deadline
  }
}
