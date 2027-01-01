package JAVAPACKAGE.feature;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ThreadLocalRandom;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Media;
import JAVAPACKAGE.utility.Transfer;

// Automatic retry of transient failures with exponential backoff and
// jitter. Wraps the active transport so a single operation call may make
// several HTTP attempts. A failure is retryable when the transport throws,
// returns nothing, or responds with a status in `statuses`
// (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503 with a
// `Retry-After` header overrides the computed backoff.
public class RetryFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Activity tracking (mirrors the ts client._retry record).
  private final Object lock = new Object();
  public int attempts = 0;
  public List<Map<String, Object>> retries = new ArrayList<>();

  public RetryFeature() {
    super("retry", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.active = FeatureOptions.foptBool(options, "active", false);

    if (!this.active) {
      return;
    }

    final Utility.FetcherFn inner = ctx.utility.fetcher;

    ctx.utility.fetcher = (ctx2, url, fetchdef) ->
        withRetry(ctx2, url, fetchdef, inner);
  }

  private Object withRetry(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner) {

    int max = FeatureOptions.foptInt(this.options, "retries", 2);
    int minDelay = FeatureOptions.foptInt(this.options, "minDelay", 50);
    int maxDelay = FeatureOptions.foptInt(this.options, "maxDelay", 2000);
    double factor = FeatureOptions.foptNum(this.options, "factor", 2);

    int attempt = 0;

    while (true) {
      Object res = null;
      RuntimeException err = null;
      try {
        res = inner.fetch(ctx, url, fetchdef);
      }
      catch (RuntimeException e) {
        err = e;
      }

      if (FeatureOptions.fcancelled(fetchdef) || !retryable(res, err) || attempt >= max) {
        // Out of attempts (or not retryable): return the last
        // response/error as-is to preserve pipeline semantics.
        if (err != null) {
          throw err;
        }
        return res;
      }

      // A stream body is sent again only from its reopen, and only where the
      // method may be repeated; nothing buffers it to make it so. A file sent
      // to a link by a POST or a PATCH could be there twice, and an append to
      // an upload session is sent again from the offset that the session reads.
      boolean streamed = fetchdef.get("body") instanceof java.io.InputStream;
      Map<String, Object> moved = Transfer.transferOf(ctx, fetchdef);
      boolean once = moved != null && "link".equals(moved.get("via"))
          && (Boolean.TRUE.equals(moved.get("append")) || List.of("PATCH", "POST")
              .contains(String.valueOf(fetchdef.get("method")).toUpperCase(Locale.ROOT)));
      if (once || (streamed && !Transfer.idempotent(ctx, fetchdef))) {
        if (err != null) {
          throw err;
        }
        return res;
      }
      if (streamed && !(fetchdef.get("reopen") instanceof java.util.function.Supplier)) {
        Fetcher.release(res);
        throw Transfer.bodySpent(ctx, res, err, "retried");
      }

      int wait = backoff(res, attempt, minDelay, maxDelay, factor);
      track(ctx, attempt + 1, res, err, wait);
      Fetcher.release(res);
      sleep(ctx, fetchdef, wait);
      attempt++;

      if (streamed) {
        Map<String, Object> next = new LinkedHashMap<>(fetchdef);
        next.put("body", Transfer.resendBody(fetchdef)[0]);
        fetchdef = next;
      }
    }
  }

  // The SDK's own refusals: another attempt would be refused the same way.
  private static final List<String> REFUSED = Arrays.asList(
      "binary_link_refused", "binary_redirect_refused", "binary_source_refused",
      "binary_source_spent", "fetch_getonly_block", "fetch_invalid", "fetch_mode_block",
      "fetch_test_block", "fetch_tls", "hmac_body", "hmac_credential", "hmac_secret",
      "request_aborted", "request_body_encode");

  private boolean retryable(Object res, RuntimeException err) {
    if (err != null) {
      return !(err instanceof SdkError && REFUSED.contains(((SdkError) err).code));
    }
    if (res == null) {
      return true;
    }
    int status = FeatureOptions.fresStatus(res);
    if (status < 0) {
      return false;
    }
    List<Object> statuses = FeatureOptions.foptList(this.options, "statuses");
    if (statuses == null) {
      statuses = List.of(408, 425, 429, 500, 502, 503, 504);
    }
    for (Object s : statuses) {
      if (s instanceof Number && ((Number) s).intValue() == status) {
        return true;
      }
    }
    return false;
  }

  private int backoff(Object res, int attempt, int minDelay, int maxDelay, double factor) {
    // A server-provided Retry-After wins over the computed backoff.
    long ra = Media.retryAfterMs(FeatureOptions.fresHeader(res, "retry-after"),
        System.currentTimeMillis());
    if (ra >= 0) {
      return (int) Math.min(ra, maxDelay);
    }
    double base = minDelay * Math.pow(factor, attempt);
    int jitter = 0;
    if (FeatureOptions.foptBool(this.options, "jitter", true) && minDelay > 0) {
      jitter = ThreadLocalRandom.current().nextInt(minDelay);
    }
    int wait = (int) base + jitter;
    return Math.min(wait, maxDelay);
  }

  private void sleep(Context ctx, Map<String, Object> fetchdef, int ms) {
    if (FeatureOptions.fwait(this.options, fetchdef, ms)) {
      throw ctx.makeError("request_aborted", "request aborted");
    }
  }

  private void track(Context ctx, int attempt, Object res, RuntimeException err, int wait) {
    Map<String, Object> entry = new LinkedHashMap<>();
    entry.put("attempt", attempt);
    entry.put("wait", wait);
    int status = FeatureOptions.fresStatus(res);
    if (status >= 0) {
      entry.put("status", status);
    }
    if (err != null) {
      entry.put("error", ctx.utility.clean.apply(ctx, err.getMessage()));
    }

    synchronized (this.lock) {
      this.attempts++;
      this.retries.add(entry);
      int max = Math.max(0, FeatureOptions.foptInt(this.options, "max", 1000));
      while (this.retries.size() > max) {
        this.retries.remove(0);
      }
    }
  }
}
