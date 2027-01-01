package JAVAPACKAGE.feature;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.LongSupplier;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Clean;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.ResultBody;
import JAVAPACKAGE.utility.Transfer;

// Per-request timeout. Wraps the active transport and races each attempt, its
// answer's body included, against a deadline; if the deadline wins, the
// request resolves to a `timeout` error instead of hanging. The inner
// transport works on its own thread and its own copy of the call; past the
// deadline its signal is done, and an answer that still comes is let go, as
// the ts feature lets go of the losing racer's.
public class TimeoutFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Activity tracking (mirrors the ts client._timeout record).
  private final Object lock = new Object();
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
    if (Transfer.transferOf(ctx, fetchdef) != null) {
      Object res = Transfer.timed(ctx, fetchdef, (def) -> inner.fetch(ctx, url, def));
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
    final Apart apart = new Apart(ctx, fetchdef);
    final CompletableFuture<Void> lapse =
        Transfer.following(FeatureOptions.fsignal(fetchdef));
    apart.fetchdef.put("signal", lapse);
    CompletableFuture<Object> fut = CompletableFuture.supplyAsync(() -> {
      try {
        return ResultBody.readAhead(apart.ctx, inner.fetch(apart.ctx, url, apart.fetchdef), lapse);
      }
      finally {
        arrived.set(now.getAsLong());
      }
    });

    try {
      long remaining = Math.max(0L, deadline - (now.getAsLong() - start));
      Object out;
      try {
        out = await(ctx, fut, lapse, remaining, FeatureOptions.fsignal(fetchdef));
      }
      catch (java.util.concurrent.ExecutionException e) {
        if (deadline < arrived.get() - start) {
          throw timeout(ctx, deadline);
        }
        apart.keep();
        throw unwrap(e);
      }
      if (deadline < arrived.get() - start) {
        abandon(fut, lapse);
        throw timeout(ctx, deadline);
      }
      apart.keep();
      return out;
    }
    catch (TimeoutException e) {
      abandon(fut, lapse);
      throw timeout(ctx, deadline);
    }
    catch (InterruptedException e) {
      abandon(fut, lapse);
      Thread.currentThread().interrupt();
      throw new RuntimeException(e);
    }
  }

  // An answer no one waits for any more is let go: now, while its body is
  // read, or when it lands.
  private static void abandon(CompletableFuture<Object> fut, CompletableFuture<Void> lapse) {
    lapse.complete(null);
    fut.thenAccept(Fetcher::release);
  }

  // An attempt's own copy of what a transport writes on a call: past the
  // deadline it goes on writing while the caller reads the call. keep hands
  // those writes back, once the caller has taken the attempt's answer.
  private static final class Apart {
    final Context ctx;
    final Map<String, Object> fetchdef;
    private final List<Runnable> kept = new ArrayList<>();

    Apart(Context live, Map<String, Object> fetchdef) {
      this.ctx = live.clone();
      this.fetchdef = new LinkedHashMap<>(fetchdef);
      this.ctx.out = mine(live.out);
      this.ctx.links = Clean.callLinks(live);
      if (live.ctrl != null) {
        this.ctx.ctrl = live.ctrl.clone();
        this.ctx.ctrl.explain = mine(live.ctrl.explain);
      }
      Map<String, Object> headers = Helpers.toMapAny(fetchdef.get("headers"));
      Map<String, Object> own = mine(headers);
      if (own != null) {
        this.fetchdef.put("headers", own);
      }
      if (live.spec != null) {
        this.ctx.spec = live.spec.clone();
        if (headers == live.spec.headers) {
          this.ctx.spec.headers = own;
        }
      }
    }

    // Only what changed goes back: an explain map a caller cannot write to
    // is left alone by a transport that writes none.
    private Map<String, Object> mine(Map<String, Object> live) {
      if (live == null) {
        return null;
      }
      Map<String, Object> own = new LinkedHashMap<>(live);
      this.kept.add(() -> {
        for (String name : new ArrayList<>(live.keySet())) {
          if (!own.containsKey(name)) {
            live.remove(name);
          }
        }
        own.forEach((name, value) -> {
          if (!live.containsKey(name) || value != live.get(name)) {
            live.put(name, value);
          }
        });
      });
      return own;
    }

    void keep() {
      this.kept.forEach(Runnable::run);
    }
  }

  // The response, or the caller's cancel, whichever comes first.
  private static Object await(Context ctx, CompletableFuture<Object> fut,
      CompletableFuture<Void> lapse, long ms, java.util.concurrent.Future<?> signal)
      throws InterruptedException, java.util.concurrent.ExecutionException, TimeoutException {
    if (signal == null) {
      return fut.get(ms, TimeUnit.MILLISECONDS);
    }
    long end = System.nanoTime() + ms * 1_000_000L;
    while (true) {
      if (signal.isDone()) {
        abandon(fut, lapse);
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
    synchronized (this.lock) {
      this.count++;
      this.ms = deadline;
    }
  }
}
