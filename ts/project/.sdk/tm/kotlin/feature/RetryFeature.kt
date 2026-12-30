package KOTLINPACKAGE.feature

import java.util.concurrent.ThreadLocalRandom

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.FetcherFn
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.utility.release

// Automatic retry of transient failures with exponential backoff and jitter.
// Wraps the active transport so a single operation call may make several HTTP
// attempts. A failure is retryable when the transport throws, returns
// nothing, or responds with a status in `statuses`
// (default: 408, 425, 429, 500, 502, 503, 504).
class RetryFeature : BaseFeature("retry", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null

  // Activity tracking (mirrors the ts client._retry record).
  private val lock = Any()
  var attempts = 0
  var retries: MutableList<MutableMap<String, Any?>> = mutableListOf()

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)

    if (!this.active) {
      return
    }

    val inner: FetcherFn = ctx.utility!!.fetcher

    ctx.utility!!.fetcher = { ctx2, url, fetchdef -> withRetry(ctx2, url, fetchdef, inner) }
  }

  private fun withRetry(ctx: Context, url: String, given: MutableMap<String, Any?>, inner: FetcherFn): Any? {
    var fetchdef = given
    val max = FeatureOptions.foptInt(this.options, "retries", 2)
    val minDelay = FeatureOptions.foptInt(this.options, "minDelay", 50)
    val maxDelay = FeatureOptions.foptInt(this.options, "maxDelay", 2000)
    val factor = FeatureOptions.foptNum(this.options, "factor", 2.0)

    var attempt = 0

    while (true) {
      var res: Any? = null
      var err: RuntimeException? = null
      try {
        res = inner(ctx, url, fetchdef)
      } catch (e: RuntimeException) {
        err = e
      }

      if (FeatureOptions.fcancelled(fetchdef) || !retryable(res, err) || attempt >= max) {
        if (err != null) {
          throw err
        }
        return res
      }

      // A stream body is sent again only from its reopen, and only where the
      // method may be repeated; nothing buffers it to make it so.
      val streamed = fetchdef["body"] is java.io.InputStream
      if (streamed && !KOTLINPACKAGE.utility.Transfer.idempotent(ctx, fetchdef)) {
        if (err != null) {
          throw err
        }
        return res
      }
      if (streamed && fetchdef["reopen"] !is Function0<*>) {
        release(res)
        throw spent(ctx, res, err)
      }

      val wait = backoff(res, attempt, minDelay, maxDelay, factor)
      track(ctx, attempt + 1, res, err, wait)
      release(res)
      sleep(ctx, fetchdef, wait)
      attempt++

      if (streamed) {
        val next = LinkedHashMap(fetchdef)
        next["body"] = KOTLINPACKAGE.utility.Transfer.resendBody(fetchdef)!![0]
        fetchdef = next
      }
    }
  }

  private fun spent(ctx: Context, res: Any?, err: RuntimeException?): RuntimeException {
    val status = FeatureOptions.fresStatus(res)
    val failed = if (err != null) err.message.toString() else "status $status"
    val out = ctx.makeError("binary_source_spent", "The request failed (" + failed +
      ") and is not retried: its body is a stream, which cannot be sent again.")
    if (err != null) {
      out.initCause(err)
    } else {
      val cause = KOTLINPACKAGE.core.SdkError("request_status", "status $status", null)
      cause.status = status
      out.initCause(cause)
    }
    return out
  }

  private fun retryable(res: Any?, err: RuntimeException?): Boolean {
    if (err != null) {
      return !(err is SdkError && err.code in REFUSED)
    }
    if (res == null) {
      return true
    }
    val status = FeatureOptions.fresStatus(res)
    if (status < 0) {
      return false
    }
    // Any list as given, read-only ones included; only absent or null is unset.
    val statuses = this.options?.get("statuses") as? List<*>
      ?: listOf(408, 425, 429, 500, 502, 503, 504)
    for (s in statuses) {
      if (s is Number && s.toInt() == status) {
        return true
      }
    }
    return false
  }

  private fun backoff(res: Any?, attempt: Int, minDelay: Int, maxDelay: Int, factor: Double): Int {
    // A server-provided Retry-After wins over the computed backoff.
    val ra = retryAfter(res)
    if (ra >= 0) {
      return minOf(ra, maxDelay)
    }
    val base = minDelay * Math.pow(factor, attempt.toDouble())
    var jitter = 0
    if (FeatureOptions.foptBool(this.options, "jitter", true) && minDelay > 0) {
      jitter = ThreadLocalRandom.current().nextInt(minDelay)
    }
    val wait = base.toInt() + jitter
    return minOf(wait, maxDelay)
  }

  private fun retryAfter(res: Any?): Int =
    retryAfterMs(FeatureOptions.fresHeader(res, "retry-after"), System.currentTimeMillis())

  companion object {
    // The SDK's own refusals: another attempt would be refused the same way.
    private val REFUSED = setOf(
      "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
      "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_test_block", "fetch_tls",
      "hmac_body", "hmac_credential", "hmac_secret", "request_aborted", "request_body_encode",
    )

    private const val MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec"

    private val IMF_FIXDATE = Regex(
      "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) " +
        "([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT")

    // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else -1.
    fun retryAfterMs(value: String, now: Long): Int {
      val s = value.trim(' ', '\t')
      if (s.isNotEmpty() && s.all { it in '0'..'9' }) {
        return if (s.length > 6) Int.MAX_VALUE else s.toInt() * 1000
      }
      val m = IMF_FIXDATE.matchEntire(s) ?: return -1
      val g = m.groupValues
      val month = MONTHS.indexOf(g[2])
      if (month < 0 || month % 3 != 0) {
        return -1
      }
      val sec = g[6].toInt()
      return try {
        val at = java.time.LocalDateTime.of(g[3].toInt(), month / 3 + 1, g[1].toInt(),
          g[4].toInt(), g[5].toInt(), minOf(sec, 59))
          .toEpochSecond(java.time.ZoneOffset.UTC) * 1000 + (if (sec > 59) 1000 else 0)
        minOf(Int.MAX_VALUE.toLong(), maxOf(0L, at - now)).toInt()
      }
      catch (e: java.time.DateTimeException) {
        -1
      }
    }
  }

  private fun sleep(ctx: Context, fetchdef: MutableMap<String, Any?>, ms: Int) {
    if (FeatureOptions.fwait(this.options, fetchdef, ms)) {
      throw ctx.makeError("request_aborted", "request aborted")
    }
  }

  private fun track(ctx: Context, attempt: Int, res: Any?, err: RuntimeException?, wait: Int) {
    val entry = linkedMapOf<String, Any?>()
    entry["attempt"] = attempt
    entry["wait"] = wait
    val status = FeatureOptions.fresStatus(res)
    if (status >= 0) {
      entry["status"] = status
    }
    if (err != null) {
      entry["error"] = ctx.utility!!.clean(ctx, err.message)
    }

    synchronized(this.lock) {
      this.attempts++
      this.retries.add(entry)
      val max = maxOf(0, FeatureOptions.foptInt(this.options, "max", 1000))
      while (this.retries.size > max) {
        this.retries.removeAt(0)
      }
    }
  }
}
