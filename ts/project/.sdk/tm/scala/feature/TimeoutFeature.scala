package SCALAPACKAGE.feature

import java.util.{Map => JMap}
import java.util.concurrent.{CompletableFuture, CompletionException, TimeUnit, TimeoutException}
import java.util.concurrent.atomic.AtomicLong
import java.util.function.Supplier
import SCALAPACKAGE.core.{Context, FetcherFn, SdkClient}
import SCALAPACKAGE.utility.{Fetcher, Transfer}

// Per-request timeout: races each attempt against a deadline.
class TimeoutFeature extends BaseFeature("timeout", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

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
      return if ("test" == client.mode) inner(ctx, url, fetchdef)
        else Transfer.timed(ctx, fetchdef, (d) => inner(ctx, url, d))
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
    val sup: Supplier[Object] = () => {
      try inner(ctx, url, fetchdef)
      finally arrived.set(now.getAsLong)
    }
    val fut = CompletableFuture.supplyAsync(sup)

    try {
      val remaining = Math.max(0L, deadline - (now.getAsLong - start))
      val out = try await(ctx, fut, remaining, FeatureOptions.fsignal(fetchdef))
      catch {
        case e: java.util.concurrent.ExecutionException =>
          if (deadline < arrived.get - start) throw timeout(ctx, deadline)
          throw unwrap(e)
      }
      if (deadline < arrived.get - start) {
        abandon(fut)
        throw timeout(ctx, deadline)
      }
      out
    }
    catch {
      case _: TimeoutException =>
        abandon(fut)
        throw timeout(ctx, deadline)
      case _: InterruptedException =>
        abandon(fut)
        Thread.currentThread().interrupt()
        throw new RuntimeException("interrupted")
    }
  }

  // An answer no one waits for any more is let go, now or when it lands.
  private def abandon(fut: CompletableFuture[Object]): Unit = {
    val letGo: java.util.function.Consumer[Object] = (res: Object) => Fetcher.closeBody(res)
    fut.thenAccept(letGo)
  }

  // The response, or the caller's cancel, whichever comes first.
  private def await(ctx: Context, fut: CompletableFuture[Object], ms: Long,
      signal: java.util.concurrent.Future[_]): Object = {
    if (signal == null) return fut.get(ms, TimeUnit.MILLISECONDS)
    val end = System.nanoTime() + ms * 1000000L
    while (true) {
      if (signal.isDone) {
        abandon(fut)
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

  private def track(deadline: Int): Unit = {
    this.count += 1
    this.ms = deadline
  }
}
