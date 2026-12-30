package JAVAPACKAGE.feature;

import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Origin;

// Client-side rate limiting via a token bucket. Each request consumes a
// token; when the bucket is empty the request waits until the bucket
// refills at `rate` tokens per second (with capacity `burst`, default:
// rate). This keeps the client under a server's published quota rather
// than discovering it via 429s. The clock (`now`) and the wait (`sleep`)
// are injectable so the accounting can be tested deterministically.
public class RatelimitFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;
  private double tokens = 0;
  private long last = 0;

  // Activity tracking (mirrors the ts client._ratelimit record).
  public int throttled = 0;
  public int waitMs = 0;

  public RatelimitFeature() {
    super("ratelimit", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.active = FeatureOptions.foptBool(options, "active", false);

    if (!this.active) {
      return;
    }

    double rate = FeatureOptions.foptNum(this.options, "rate", 5);
    double burst = FeatureOptions.foptNum(this.options, "burst", rate);
    this.tokens = burst;
    this.last = FeatureOptions.foptNow(this.options).getAsLong();

    final Utility.FetcherFn inner = ctx.utility.fetcher;

    // A request to another origin is not the API's to pace.
    ctx.utility.fetcher = (ctx2, url, fetchdef) -> {
      if (null == Origin.bareOf(ctx2, url, fetchdef)
          && FeatureOptions.fwait(this.options, fetchdef, reserve())) {
        throw ctx2.makeError("request_aborted", "request aborted");
      }
      return inner.fetch(ctx2, url, fetchdef);
    };
  }

  // Refill, then reserve this call's token before any wait, under the lock:
  // a negative count is the calls already queued, so overlapping calls pace
  // in turn.
  private synchronized int reserve() {
    double rate = FeatureOptions.foptNum(this.options, "rate", 5);
    double burst = FeatureOptions.foptNum(this.options, "burst", rate);

    long now = FeatureOptions.foptNow(this.options).getAsLong();
    long elapsed = now - this.last;
    this.last = now;
    this.tokens = Math.min(burst, this.tokens + (elapsed / 1000.0) * rate) - 1;

    if (this.tokens >= 0) {
      return 0;
    }

    int wait = (int) Math.ceil((-this.tokens / rate) * 1000);
    track(wait);
    return wait;
  }

  private void track(int wait) {
    this.throttled++;
    this.waitMs += wait;
  }
}
