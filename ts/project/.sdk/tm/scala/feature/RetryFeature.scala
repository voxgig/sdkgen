package SCALAPACKAGE.feature

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.ThreadLocalRandom
import SCALAPACKAGE.core.{Context, FetcherFn, SdkClient}
import SCALAPACKAGE.utility.Transfer

// Automatic retry of transient failures with exponential backoff and jitter.
class RetryFeature extends BaseFeature("retry", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  var attempts: Int = 0
  var retries: JList[JMap[String, Object]] = new ArrayList[JMap[String, Object]]()

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
    if (!this.active) return

    val inner: FetcherFn = ctx.utility.fetcher
    ctx.utility.fetcher = (ctx2, url, fetchdef) => withRetry(ctx2, url, fetchdef, inner)
  }

  private def withRetry(ctx: Context, url: String, fetchdef: JMap[String, Object], inner: FetcherFn): Object = {
    val max = FeatureOptions.foptInt(this.options, "retries", 2)
    val minDelay = FeatureOptions.foptInt(this.options, "minDelay", 50)
    val maxDelay = FeatureOptions.foptInt(this.options, "maxDelay", 2000)
    val factor = FeatureOptions.foptNum(this.options, "factor", 2)

    var attempt = 0
    var def0 = fetchdef
    while (true) {
      var res: Object = null
      var err: RuntimeException = null
      try res = inner(ctx, url, def0)
      catch { case e: RuntimeException => err = e }

      if (!retryable(res, err) || attempt >= max) {
        if (err != null) throw err
        return res
      }

      // A stream body is sent again only from its reopen, and only where the
      // method may be repeated; nothing buffers it to make it so.
      val streamed = def0.get("body").isInstanceOf[java.io.InputStream]
      if (streamed && !Transfer.idempotent(ctx, def0)) {
        if (err != null) throw err
        return res
      }
      if (streamed && !def0.get("reopen").isInstanceOf[java.util.function.Supplier[_]]) {
        throw spent(ctx, res, err)
      }
      if (streamed) {
        def0 = new LinkedHashMap[String, Object](def0)
        def0.put("body", Transfer.resendBody(fetchdef)._1)
      }

      val wait = backoff(res, attempt, minDelay, maxDelay, factor)
      track(attempt + 1, res, err, wait)
      sleep(wait)
      attempt += 1
    }
    null
  }

  private def spent(ctx: Context, res: Object, err: RuntimeException): RuntimeException = {
    val failed = if (err != null) String.valueOf(err.getMessage) else "status " + FeatureOptions.fresStatus(res)
    val out = ctx.makeError("binary_source_spent", "The request failed (" + failed +
      ") and is not retried: its body is a stream, which cannot be sent again.")
    if (err != null) out.initCause(err)
    else out.initCause(new RuntimeException("status " + FeatureOptions.fresStatus(res)))
    out
  }

  private def retryable(res: Object, err: RuntimeException): Boolean = {
    if (err != null) return true
    if (res == null) return true
    val status = FeatureOptions.fresStatus(res)
    if (status < 0) return false
    var statuses = FeatureOptions.foptList(this.options, "statuses")
    if (statuses == null) statuses = java.util.List.of(
      java.lang.Integer.valueOf(408), java.lang.Integer.valueOf(425), java.lang.Integer.valueOf(429),
      java.lang.Integer.valueOf(500), java.lang.Integer.valueOf(502), java.lang.Integer.valueOf(503),
      java.lang.Integer.valueOf(504))
    val it = statuses.iterator()
    while (it.hasNext) {
      it.next() match { case n: java.lang.Number if n.intValue() == status => return true; case _ => }
    }
    false
  }

  private def backoff(res: Object, attempt: Int, minDelay: Int, maxDelay: Int, factor: Double): Int = {
    val ra = retryAfter(res)
    if (ra >= 0) return Math.min(ra, maxDelay)
    val base = minDelay * Math.pow(factor, attempt.toDouble)
    var jitter = 0
    if (FeatureOptions.foptBool(this.options, "jitter", true) && minDelay > 0) {
      jitter = ThreadLocalRandom.current().nextInt(minDelay)
    }
    val wait = base.toInt + jitter
    Math.min(wait, maxDelay)
  }

  private def retryAfter(res: Object): Int = {
    val v = FeatureOptions.fresHeader(res, "retry-after")
    if ("" == v) return -1
    val seconds = FeatureOptions.fparseInt(v, -1)
    if (seconds < 0) return -1
    seconds * 1000
  }

  private def sleep(ms: Int): Unit = {
    if (ms <= 0) return
    FeatureOptions.foptSleep(this.options).accept(ms)
  }

  private def track(attempt: Int, res: Object, err: RuntimeException, wait: Int): Unit = {
    this.attempts += 1
    val entry = new LinkedHashMap[String, Object]()
    entry.put("attempt", java.lang.Integer.valueOf(attempt))
    entry.put("wait", java.lang.Integer.valueOf(wait))
    val status = FeatureOptions.fresStatus(res)
    if (status >= 0) entry.put("status", java.lang.Integer.valueOf(status))
    if (err != null) entry.put("error", err.getMessage)
    this.retries.add(entry)
  }
}
