package SCALAPACKAGE.feature

import java.util.{Map => JMap}
import SCALAPACKAGE.core.{Context, FetcherFn, SdkClient}
import SCALAPACKAGE.utility.Origin

// Client-side rate limiting via a token bucket.
class RatelimitFeature extends BaseFeature("ratelimit", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null
  private var tokens: Double = 0
  private var last: Long = 0

  var throttled: Int = 0
  var waitMs: Int = 0

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
    if (!this.active) return

    val rate = FeatureOptions.foptNum(this.options, "rate", 5)
    val burst = FeatureOptions.foptNum(this.options, "burst", rate)
    this.tokens = burst
    this.last = FeatureOptions.foptNow(this.options).getAsLong()

    val inner: FetcherFn = ctx.utility.fetcher
    // A request to another origin is not the API's to pace.
    ctx.utility.fetcher = (ctx2, url, fetchdef) => {
      if (Origin.bareOf(ctx2, url, fetchdef) == null && FeatureOptions.fwait(this.options, fetchdef, reserve())) {
        throw ctx2.makeError("request_aborted", "request aborted")
      }
      inner(ctx2, url, fetchdef)
    }
  }

  // Refill, then reserve this call's token before any wait, under the lock:
  // a negative count is the calls already queued, so overlapping calls pace
  // in turn.
  private def reserve(): Int = this.synchronized {
    val rate = FeatureOptions.foptNum(this.options, "rate", 5)
    val burst = FeatureOptions.foptNum(this.options, "burst", rate)

    val now = FeatureOptions.foptNow(this.options).getAsLong()
    val elapsed = now - this.last
    this.last = now
    this.tokens = Math.min(burst, this.tokens + (elapsed / 1000.0) * rate) - 1

    if (this.tokens >= 0) 0
    else {
      val wait = Math.ceil((-this.tokens / rate) * 1000).toInt
      track(wait)
      wait
    }
  }

  private def track(wait: Int): Unit = {
    this.throttled += 1
    this.waitMs += wait
  }
}
