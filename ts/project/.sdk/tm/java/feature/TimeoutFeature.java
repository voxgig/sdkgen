package JAVAPACKAGE.feature;

import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.LongSupplier;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;

// Per-request timeout. Wraps the active transport and races each attempt
// against a deadline; if the deadline wins, the request resolves to a
// `timeout` error instead of hanging. The inner transport is left to finish
// on its own thread and its answer is let go, as the ts feature lets go of
// the losing racer's.
public class TimeoutFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Activity tracking (mirrors the ts client._timeout record).
  public int count = 0;
  public int ms = 0;

  public TimeoutFeature() {
    super("timeout", "0.0.1", true);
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
        withTimeout(ctx2, url, fetchdef, inner);
  }

  private Object withTimeout(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner) {

    // A file transfer is bounded by its connect and idle limits instead.
    if (JAVAPACKAGE.utility.Transfer.transferOf(ctx, fetchdef) != null) {
      Object res = JAVAPACKAGE.utility.Transfer.timed(ctx, fetchdef,
          (def) -> inner.fetch(ctx, url, def));
      if (res instanceof RuntimeException) {
        throw (RuntimeException) res;
      }
      return res;
    }

    int deadline = FeatureOptions.foptInt(this.options, "ms", 30000);
    if (deadline <= 0) {
      return inner.fetch(ctx, url, fetchdef);
    }

    // The deadline runs from here, not from the wait below: a caller paused
    // between the two would otherwise find a late response complete and take
    // it. The worker notes when it finished, so a response or a failure after
    // the deadline is a timeout however late the caller looks.
    final LongSupplier now = FeatureOptions.foptNow(this.options);
    final long start = now.getAsLong();
    final AtomicLong arrived = new AtomicLong(Long.MAX_VALUE);
    CompletableFuture<Object> fut = CompletableFuture.supplyAsync(() -> {
      try {
        return inner.fetch(ctx, url, fetchdef);
      }
      finally {
        arrived.set(now.getAsLong());
      }
    });

    try {
      long remaining = Math.max(0L, deadline - (now.getAsLong() - start));
      Object out;
      try {
        out = await(ctx, fut, remaining, FeatureOptions.fsignal(fetchdef));
      }
      catch (java.util.concurrent.ExecutionException e) {
        if (deadline < arrived.get() - start) {
          throw timeout(ctx, deadline);
        }
        throw unwrap(e);
      }
      if (deadline < arrived.get() - start) {
        abandon(fut);
        throw timeout(ctx, deadline);
      }
      return out;
    }
    catch (TimeoutException e) {
      abandon(fut);
      throw timeout(ctx, deadline);
    }
    catch (InterruptedException e) {
      abandon(fut);
      Thread.currentThread().interrupt();
      throw new RuntimeException(e);
    }
  }

  // An answer no one waits for any more is let go, now or when it lands.
  private static void abandon(CompletableFuture<Object> fut) {
    fut.thenAccept(Fetcher::release);
  }

  // The response, or the caller's cancel, whichever comes first.
  private static Object await(Context ctx, CompletableFuture<Object> fut, long ms,
      java.util.concurrent.Future<?> signal)
      throws InterruptedException, java.util.concurrent.ExecutionException, TimeoutException {
    if (signal == null) {
      return fut.get(ms, TimeUnit.MILLISECONDS);
    }
    long end = System.nanoTime() + ms * 1_000_000L;
    while (true) {
      if (signal.isDone()) {
        abandon(fut);
        throw ctx.makeError("request_aborted", "request aborted");
      }
      long left = (end - System.nanoTime()) / 1_000_000L;
      if (left <= 0) {
        throw new TimeoutException();
      }
      try {
        return fut.get(Math.min(left, 10L), TimeUnit.MILLISECONDS);
      }
      catch (TimeoutException e) {
        // Neither yet: look at the signal again.
      }
    }
  }

  private static RuntimeException unwrap(java.util.concurrent.ExecutionException e) {
    Throwable cause = e.getCause();
    if (cause instanceof CompletionException && cause.getCause() != null) {
      cause = cause.getCause();
    }
    if (cause instanceof RuntimeException) {
      return (RuntimeException) cause;
    }
    if (cause instanceof Error) {
      throw (Error) cause;
    }
    return new RuntimeException(cause);
  }

  private RuntimeException timeout(Context ctx, int deadline) {
    track(deadline);
    return ctx.makeError("timeout", "Request exceeded timeout of " + deadline + "ms");
  }

  private void track(int deadline) {
    this.count++;
    this.ms = deadline;
  }
}
