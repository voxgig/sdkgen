package SCALAPACKAGE.feature

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.concurrent.ThreadLocalRandom
import SCALAPACKAGE.core.{Context, FetcherFn, SdkClient, SdkError}
import SCALAPACKAGE.utility.{Fetcher, Transfer}

// Automatic retry of transient failures with exponential backoff and jitter.
class RetryFeature extends BaseFeature("retry", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  private val lock = new Object()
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

      if (FeatureOptions.fcancelled(fetchdef) || !retryable(res, err) || attempt >= max) {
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
        Fetcher.closeBody(res)
        throw spent(ctx, res, err)
      }
      if (streamed) {
        def0 = new LinkedHashMap[String, Object](def0)
        def0.put("body", Transfer.resendBody(fetchdef)._1)
      }

      val wait = backoff(res, attempt, minDelay, maxDelay, factor)
      track(ctx, attempt + 1, res, err, wait)
      Fetcher.closeBody(res)
      sleep(ctx, fetchdef, wait)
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
    err match {
      case null =>
      case own: SdkError => return !RetryFeature.Refused.contains(own.code)
      case _ => return true
    }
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

  private def retryAfter(res: Object): Int =
    RetryFeature.retryAfterMs(FeatureOptions.fresHeader(res, "retry-after"), System.currentTimeMillis())

  private def sleep(ctx: Context, fetchdef: JMap[String, Object], ms: Int): Unit = {
    if (FeatureOptions.fwait(this.options, fetchdef, ms)) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
  }

  private def track(ctx: Context, attempt: Int, res: Object, err: RuntimeException, wait: Int): Unit = {
    val entry = new LinkedHashMap[String, Object]()
    entry.put("attempt", java.lang.Integer.valueOf(attempt))
    entry.put("wait", java.lang.Integer.valueOf(wait))
    val status = FeatureOptions.fresStatus(res)
    if (status >= 0) entry.put("status", java.lang.Integer.valueOf(status))
    if (err != null) entry.put("error", ctx.utility.clean(ctx, err.getMessage))
    lock.synchronized {
      this.attempts += 1
      this.retries.add(entry)
      val max = Math.max(0, FeatureOptions.foptInt(this.options, "max", 1000))
      while (this.retries.size() > max) {
        this.retries.remove(0)
      }
    }
  }
}


object RetryFeature {
  // The SDK's own refusals: another attempt would be refused the same way.
  private val Refused = Set(
    "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
    "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_test_block", "fetch_tls",
    "hmac_body", "hmac_credential", "hmac_secret", "request_aborted", "request_body_encode")

  private val Months = "JanFebMarAprMayJunJulAugSepOctNovDec"

  private val ImfFixdate =
    "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT".r

  // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else -1.
  def retryAfterMs(value: String, now: Long): Int = {
    val s = value.replaceAll("^[ \\t]+|[ \\t]+$", "")
    if (s.nonEmpty && s.forall(c => c >= '0' && c <= '9')) {
      if (s.length > 6) Int.MaxValue else s.toInt * 1000
    }
    else s match {
      case ImfFixdate(day, mon, year, hour, min, sec) if Months.indexOf(mon) % 3 == 0 =>
        try {
          val at = java.time.LocalDateTime.of(year.toInt, Months.indexOf(mon) / 3 + 1, day.toInt,
            hour.toInt, min.toInt, Math.min(sec.toInt, 59))
            .toEpochSecond(java.time.ZoneOffset.UTC) * 1000 + (if (sec.toInt > 59) 1000 else 0)
          Math.min(Int.MaxValue.toLong, Math.max(0L, at - now)).toInt
        }
        catch { case _: java.time.DateTimeException => -1 }
      case _ => -1
    }
  }
}
