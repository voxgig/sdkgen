package JAVAPACKAGE.feature;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ThreadLocalRandom;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.time.DateTimeException;
import java.time.LocalDateTime;
import java.time.ZoneOffset;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;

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
      // method may be repeated; nothing buffers it to make it so.
      boolean streamed = fetchdef.get("body") instanceof java.io.InputStream;
      if (streamed && !JAVAPACKAGE.utility.Transfer.idempotent(ctx, fetchdef)) {
        if (err != null) {
          throw err;
        }
        return res;
      }
      if (streamed && !(fetchdef.get("reopen") instanceof java.util.function.Supplier)) {
        Fetcher.release(res);
        throw spent(ctx, res, err);
      }

      int wait = backoff(res, attempt, minDelay, maxDelay, factor);
      track(ctx, attempt + 1, res, err, wait);
      Fetcher.release(res);
      sleep(ctx, fetchdef, wait);
      attempt++;

      if (streamed) {
        Map<String, Object> next = new LinkedHashMap<>(fetchdef);
        next.put("body", JAVAPACKAGE.utility.Transfer.resendBody(fetchdef)[0]);
        fetchdef = next;
      }
    }
  }

  private static RuntimeException spent(Context ctx, Object res, RuntimeException err) {
    int status = FeatureOptions.fresStatus(res);
    String failed = err != null ? String.valueOf(err.getMessage()) : "status " + status;
    JAVAPACKAGE.core.SdkError out = ctx.makeError("binary_source_spent", "The request failed ("
        + failed + ") and is not retried: its body is a stream, which cannot be sent again.");
    if (err != null) {
      out.initCause(err);
    }
    else {
      JAVAPACKAGE.core.SdkError cause =
          new JAVAPACKAGE.core.SdkError("request_status", "status " + status, null);
      cause.status = status;
      out.initCause(cause);
    }
    return out;
  }

  // The SDK's own refusals: another attempt would be refused the same way.
  private static final List<String> REFUSED = Arrays.asList(
      "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
      "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_test_block", "fetch_tls",
      "hmac_body", "hmac_credential", "hmac_secret", "request_aborted", "request_body_encode");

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
    int ra = retryAfter(res);
    if (ra >= 0) {
      return Math.min(ra, maxDelay);
    }
    double base = minDelay * Math.pow(factor, attempt);
    int jitter = 0;
    if (FeatureOptions.foptBool(this.options, "jitter", true) && minDelay > 0) {
      jitter = ThreadLocalRandom.current().nextInt(minDelay);
    }
    int wait = (int) base + jitter;
    return Math.min(wait, maxDelay);
  }

  private int retryAfter(Object res) {
    return retryAfterMs(FeatureOptions.fresHeader(res, "retry-after"), System.currentTimeMillis());
  }

  private static final String MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec";

  private static final Pattern IMF_FIXDATE = Pattern.compile(
    "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) "
    + "([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT");

  // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else -1.
  static int retryAfterMs(String value, long now) {
    String s = value.replaceAll("^[ \\t]+|[ \\t]+$", "");
    if (s.matches("[0-9]+")) {
      return s.length() > 6 ? Integer.MAX_VALUE : Integer.parseInt(s) * 1000;
    }
    Matcher m = IMF_FIXDATE.matcher(s);
    int month = m.matches() ? MONTHS.indexOf(m.group(2)) : -1;
    if (month < 0 || month % 3 != 0) {
      return -1;
    }
    int sec = Integer.parseInt(m.group(6));
    try {
      long at = LocalDateTime.of(Integer.parseInt(m.group(3)), month / 3 + 1,
        Integer.parseInt(m.group(1)), Integer.parseInt(m.group(4)),
        Integer.parseInt(m.group(5)), Math.min(sec, 59))
        .toEpochSecond(ZoneOffset.UTC) * 1000 + (sec > 59 ? 1000 : 0);
      return (int) Math.min(Integer.MAX_VALUE, Math.max(0, at - now));
    }
    catch (DateTimeException e) {
      return -1;
    }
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
