package KOTLINPACKAGE.feature

import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicLong

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.utility.ResultBody
import KOTLINPACKAGE.utility.Transfer
import KOTLINPACKAGE.utility.callLinks
import KOTLINPACKAGE.utility.release

// Per-request timeout. Wraps the active transport and races each attempt, its
// answer's body included, against a deadline; if the deadline wins, the
// request resolves to a `timeout` error instead of hanging. The signal of the
// inner transport, which works on its own thread, is done then, and an answer
// that it still delivers is let go.
class TimeoutFeature : BaseFeature("timeout", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null

  // Activity tracking (mirrors the ts client._timeout record).
  private val lock = Any()
  var count = 0
  var ms = 0

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    if (!this.active) {
      return
    }

    val inner: FetcherFn = ctx.utility!!.fetcher

    ctx.utility!!.fetcher = { ctx2, url, fetchdef -> withTimeout(ctx2, url, fetchdef, inner) }
  }

  private fun withTimeout(ctx: Context, url: String, fetchdef: MutableMap<String, Any?>, inner: FetcherFn): Any? {
    // A file transfer is bounded by its connect and idle limits instead.
    if (Transfer.transferOf(ctx, fetchdef) != null) {
      val res = Transfer.timed(ctx, fetchdef) { def -> inner(ctx, url, def) }
      if (res is RuntimeException) {
        throw res
      }
      return res
    }

    val deadline = FeatureOptions.foptInt(this.options, "ms", 30000)
    if (deadline <= 0) {
      return inner(ctx, url, fetchdef)
    }

    // The deadline runs from here, not from the wait below: a caller paused
    // between the two would otherwise find a late response complete and take
    // it. The worker notes when it finished, so a response or a failure after
    // the deadline is a timeout however late the caller looks.
    val now = FeatureOptions.foptNow(this.options)
    val start = now.asLong
    val arrived = AtomicLong(Long.MAX_VALUE)
    val apart = Apart(ctx, fetchdef)
    val lapse = Transfer.following(FeatureOptions.fsignal(fetchdef))
    apart.fetchdef["signal"] = lapse
    val fut: CompletableFuture<Any?> = CompletableFuture.supplyAsync {
      try {
        ResultBody.readAhead(apart.ctx, inner(apart.ctx, url, apart.fetchdef), lapse)
      } finally {
        arrived.set(now.asLong)
      }
    }

    try {
      val remaining = maxOf(0L, deadline - (now.asLong - start))
      val out = try {
        await(ctx, fut, lapse, remaining, FeatureOptions.fsignal(fetchdef))
      } catch (e: ExecutionException) {
        if (deadline < arrived.get() - start) {
          throw timeout(ctx, deadline)
        }
        apart.keep()
        throw unwrap(e)
      }
      if (deadline < arrived.get() - start) {
        abandon(fut, lapse)
        throw timeout(ctx, deadline)
      }
      apart.keep()
      return out
    } catch (e: TimeoutException) {
      abandon(fut, lapse)
      throw timeout(ctx, deadline)
    } catch (e: InterruptedException) {
      abandon(fut, lapse)
      Thread.currentThread().interrupt()
      throw RuntimeException(e)
    }
  }

  // An answer no one waits for any more is let go: now, while its body is
  // read, or when it lands.
  private fun abandon(fut: CompletableFuture<Any?>, lapse: CompletableFuture<Void>) {
    lapse.complete(null)
    fut.thenAccept { res -> release(res) }
  }

  // An attempt's own copy of what a transport writes on a call: past the
  // deadline it goes on writing while the caller reads the call. keep hands
  // those writes back, once the caller has taken the attempt's answer.
  private class Apart(live: Context, fetchdef: MutableMap<String, Any?>) {
    val ctx = live.clone()
    val fetchdef: MutableMap<String, Any?> = LinkedHashMap(fetchdef)
    private val kept = mutableListOf<() -> Unit>()

    init {
      this.ctx.out = mine(live.out)
      this.ctx.links = callLinks(live)
      this.ctx.ctrl = live.ctrl.clone()
      this.ctx.ctrl.explain = live.ctrl.explain?.let { mine(it) }
      val headers = Helpers.toMapAny(fetchdef["headers"])
      val own = headers?.let { mine(it) }
      if (own != null) {
        this.fetchdef["headers"] = own
      }
      val spec = live.spec?.clone()
      if (spec != null && own != null && spec.headers === headers) {
        spec.headers = own
      }
      this.ctx.spec = spec
    }

    // Only what changed goes back: an explain map a caller cannot write to
    // is left alone by a transport that writes none.
    private fun mine(live: MutableMap<String, Any?>): MutableMap<String, Any?> {
      val own = LinkedHashMap(live)
      this.kept.add {
        for (name in live.keys.toList()) {
          if (!own.containsKey(name)) {
            live.remove(name)
          }
        }
        for ((name, value) in own) {
          if (!live.containsKey(name) || value !== live[name]) {
            live[name] = value
          }
        }
      }
      return own
    }

    fun keep() {
      this.kept.forEach { it() }
    }
  }

  // The response, or the caller's cancel, whichever comes first.
  private fun await(ctx: Context, fut: CompletableFuture<Any?>, lapse: CompletableFuture<Void>,
    ms: Long, signal: java.util.concurrent.Future<*>?): Any? {
    if (signal == null) {
      return fut.get(ms, TimeUnit.MILLISECONDS)
    }
    val end = System.nanoTime() + ms * 1_000_000L
    while (true) {
      if (signal.isDone) {
        abandon(fut, lapse)
        throw ctx.makeError("request_aborted", "request aborted")
      }
      val left = (end - System.nanoTime()) / 1_000_000L
      if (left <= 0) {
        throw TimeoutException()
      }
      try {
        return fut.get(minOf(left, 10L), TimeUnit.MILLISECONDS)
      } catch (e: TimeoutException) {
        // Neither yet: look at the signal again.
      }
    }
  }

  private fun unwrap(e: ExecutionException): Throwable {
    var cause: Throwable? = e.cause
    if (cause is CompletionException && cause.cause != null) {
      cause = cause.cause
    }
    val found = cause
    return if (found is RuntimeException || found is Error) found else RuntimeException(found)
  }

  private fun timeout(ctx: Context, deadline: Int): Throwable {
    track(deadline)
    return ctx.makeError("timeout", "Request exceeded timeout of ${deadline}ms")
  }

  private fun track(deadline: Int) {
    synchronized(this.lock) {
      this.count++
      this.ms = deadline
    }
  }
}
