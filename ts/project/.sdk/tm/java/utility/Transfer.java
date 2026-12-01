package JAVAPACKAGE.utility;

import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import java.util.function.Supplier;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.struct.Struct;

/**
 * What a file transfer adds to the transport: its record on the fetch
 * definition, the rule for a redirect to another origin, the connect and
 * idle limits that replace a deadline, and what a retry may send again.
 */
@SuppressWarnings({"unchecked"})
public final class Transfer {

  private static final long CONNECT = 10000;
  private static final long IDLE = 30000;

  private static final List<String> LOOPBACK = List.of("127.0.0.1", "[::1]", "::1", "localhost");

  private static final List<String> IDEMPOTENT =
      List.of("GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE");

  private static final ScheduledExecutorService WATCH =
      Executors.newSingleThreadScheduledExecutor((run) -> {
        Thread thread = new Thread(run, "sdk-transfer-limits");
        thread.setDaemon(true);
        return thread;
      });

  /** A fetch definition already timed, so a second wrapper leaves it alone. */
  static final class TimedDef extends LinkedHashMap<String, Object> {
    TimedDef(Map<String, Object> def) {
      super(def);
    }
  }

  private Transfer() {}

  // The transfer record a request carries: the fetch definition's mark, else
  // the call's own.
  public static Map<String, Object> transferOf(Context ctx, Map<String, Object> fetchdef) {
    Object mark = fetchdef == null ? null : fetchdef.get("transfer");
    if (mark instanceof Map) {
      return (Map<String, Object>) mark;
    }
    if (ctx == null) {
      return null;
    }
    return ctx.transfer != null ? ctx.transfer : ctx.ctrl == null ? null : ctx.ctrl.transfer;
  }

  private static Map<String, Object> binaryOptions(Context ctx) {
    Map<String, Object> options = ctx == null ? null : ctx.options;
    if (options == null && ctx != null && ctx.client != null) {
      options = ctx.client.optionsMap();
    }
    Object opts = Struct.getpath(options, List.of("feature", "binary"));
    return opts instanceof Map ? (Map<String, Object>) opts : Map.of();
  }

  // A whole number from zero to 2^53 - 1; anything else takes the default,
  // never "no limit".
  public static long numericOption(Object value, long fallback) {
    if (!(value instanceof Number)) {
      return fallback;
    }
    double num = ((Number) value).doubleValue();
    return Double.isFinite(num) && num == Math.rint(num) && 0 <= num && num <= 9007199254740991.0
        ? ((Number) value).longValue() : fallback;
  }

  // Zero switches a limit off.
  public static long[] limits(Context ctx) {
    Map<String, Object> opts = binaryOptions(ctx);
    return new long[] {numericOption(opts.get("connect"), CONNECT),
        numericOption(opts.get("idle"), IDLE)};
  }

  public static List<String> hosts(Context ctx) {
    List<String> out = new ArrayList<>();
    Object hosts = binaryOptions(ctx).get("hosts");
    if (hosts instanceof List) {
      for (Object host : (List<Object>) hosts) {
        if (host instanceof String && !((String) host).isEmpty()) {
          out.add(((String) host).trim().toLowerCase(Locale.ROOT));
        }
      }
    }
    return out;
  }

  static boolean isUpload(Map<String, Object> transfer, Map<String, Object> fetchdef) {
    return "write".equals(transfer.get("direction")) || fetchdef.get("body") != null;
  }

  // The bytes a transfer moved, for a record of it; never the bytes themselves.
  public static Map<String, Object> moved(Context ctx) {
    Map<String, Object> transfer = transferOf(ctx, null);
    if (transfer == null) {
      return null;
    }
    Object count = transfer.get("count");
    long bytes;
    if (count instanceof Number) {
      bytes = ((Number) count).longValue();
    }
    else {
      Object body = "read".equals(transfer.get("direction")) ? transfer.get("bytes")
          : ctx.spec == null ? null : ctx.spec.body;
      bytes = body instanceof byte[] ? ((byte[]) body).length
          : body instanceof String ? ((String) body).getBytes(
              java.nio.charset.StandardCharsets.UTF_8).length : 0;
    }
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("slot", String.valueOf(transfer.getOrDefault("slot", "")));
    out.put("direction", String.valueOf(transfer.getOrDefault("direction", "")));
    out.put("bytes", bytes);
    return out;
  }

  // A capability URL on another origin is a secret from the moment it is
  // seen: the whole of it, and what its query carries.
  static void registerCapability(Context ctx, URI url) {
    if (ctx == null || ctx.utility == null || ctx.utility.cleanAdd == null) {
      return;
    }
    ctx.utility.cleanAdd.apply(ctx, url.toString());
    String path = url.getRawPath() == null ? "" : url.getRawPath();
    String query = url.getRawQuery();
    ctx.utility.cleanAdd.apply(ctx, url.getRawAuthority() + path
        + (query == null ? "" : "?" + query));
    if (query != null && !query.isEmpty()) {
      ctx.utility.cleanAdd.apply(ctx, query);
      for (String pair : query.split("&")) {
        int eq = pair.indexOf('=');
        String value = eq < 0 ? "" : pair.substring(eq + 1);
        if (!value.isEmpty()) {
          ctx.utility.cleanAdd.apply(ctx, value);
          ctx.utility.cleanAdd.apply(ctx,
              java.net.URLDecoder.decode(value, java.nio.charset.StandardCharsets.UTF_8));
        }
      }
    }
  }

  private static boolean loopback(URI url) {
    String host = url.getHost();
    return host != null && LOOPBACK.contains(host.toLowerCase(Locale.ROOT));
  }

  private static String origin(URI uri) {
    String scheme = String.valueOf(uri.getScheme()).toLowerCase(Locale.ROOT);
    int port = uri.getPort() < 0 ? ("https".equals(scheme) ? 443 : 80) : uri.getPort();
    return scheme + "://" + String.valueOf(uri.getHost()).toLowerCase(Locale.ROOT) + ":" + port;
  }

  /** Why a file transfer may not take a redirect hop, or null. */
  public static String hopRefusal(Context ctx, Map<String, Object> transfer,
      Map<String, Object> fetchdef, URI from, URI to) {
    String scheme = String.valueOf(to.getScheme()).toLowerCase(Locale.ROOT);
    if (!"http".equals(scheme) && !"https".equals(scheme)) {
      return "it leaves http and https";
    }
    if ("https".equalsIgnoreCase(from.getScheme()) && "http".equals(scheme)) {
      return "it leaves https for http";
    }
    if (origin(from).equals(origin(to))) {
      return null;
    }
    List<String> hosts = hosts(ctx);
    String host = String.valueOf(to.getHost()).toLowerCase(Locale.ROOT);
    String hostport = to.getPort() < 0 ? host : host + ":" + to.getPort();
    boolean listed = hosts.contains(host) || hosts.contains(hostport);
    if (isUpload(transfer, fetchdef) && !listed) {
      return "an upload never follows a redirect to another origin";
    }
    if (!hosts.isEmpty() && !listed) {
      return "its host is not one the binary feature's hosts option names";
    }
    if ("http".equals(scheme) && !listed && !(loopback(from) && loopback(to))) {
      return "another origin is reached only over https";
    }
    return null;
  }

  static SdkError redirectRefused(Context ctx, int status, String why) {
    String msg = "The file transfer was answered by a redirect (" + status
        + ") that it does not follow: " + why + ".";
    return ctx == null ? new SdkError("binary_redirect_refused", msg, null)
        : ctx.makeError("binary_redirect_refused", msg);
  }

  // A method whose request may be sent again with the same effect, or one
  // the idempotency feature keyed.
  public static boolean idempotent(Context ctx, Map<String, Object> fetchdef) {
    Object given = fetchdef == null ? null : fetchdef.get("method");
    String method = given instanceof String && !"".equals(given)
        ? ((String) given).toUpperCase(Locale.ROOT) : "GET";
    if (IDEMPOTENT.contains(method)) {
      return true;
    }
    Object header = Struct.getpath(ctx == null ? null : ctx.options,
        List.of("feature", "idempotency", "header"));
    String name = (header instanceof String ? (String) header : "idempotency-key")
        .toLowerCase(Locale.ROOT);
    Object headers = fetchdef == null ? null : fetchdef.get("headers");
    if (headers instanceof Map) {
      for (Object key : ((Map<Object, Object>) headers).keySet()) {
        if (name.equals(String.valueOf(key).toLowerCase(Locale.ROOT))) {
          return true;
        }
      }
    }
    return false;
  }

  /**
   * The body for another attempt: a stream only from its reopen, never a
   * stream read twice and never one buffered to make it re-sendable. Null
   * when the body is a stream that cannot be sent again.
   */
  public static Object[] resendBody(Map<String, Object> fetchdef) {
    Object body = fetchdef == null ? null : fetchdef.get("body");
    if (!(body instanceof InputStream)) {
      return new Object[] {body};
    }
    Object reopen = fetchdef.get("reopen");
    if (reopen instanceof Supplier) {
      return new Object[] {((Supplier<Object>) reopen).get()};
    }
    return null;
  }

  static SdkError timeoutError(Context ctx, String kind, long ms) {
    String msg = "File transfer " + ("connect".equals(kind)
        ? "did not start within its connect timeout" : "moved no byte within its idle timeout")
        + " of " + ms + "ms";
    SdkError err = ctx == null ? new SdkError("timeout", msg, null) : ctx.makeError("timeout", msg);
    Map<String, Object> timeout = new LinkedHashMap<>();
    timeout.put("kind", kind);
    timeout.put("ms", ms);
    err.timeout = timeout;
    return err;
  }

  /**
   * One exchange of a file transfer under its connect and idle limits:
   * connect until the first byte moves either way (a request body chunk
   * pulled, or the response headers), then idle between bytes, the response
   * body included. java.net.http does not report its connect phase, so
   * connect ends there, as on a platform fetch. A blocking call cannot be
   * timed from inside: a watchdog thread interrupts the thread it holds and
   * closes the body, and the wrapper answers the expiry. The same watchdog
   * polls the caller's signal, so a cancellation stops a body the server is
   * not reading.
   */
  public static Object timed(Context ctx, Map<String, Object> fetchdef,
      Function<Map<String, Object>, Object> send) {
    long[] limits = limits(ctx);
    java.util.concurrent.Future<?> signal = ctx == null || ctx.ctrl == null ? null
        : ctx.ctrl.signal;
    if (fetchdef instanceof TimedDef || (limits[0] <= 0 && limits[1] <= 0 && signal == null)) {
      return send.apply(fetchdef);
    }
    Clock clock = new Clock(ctx, limits[0], limits[1], signal);

    TimedDef def = new TimedDef(fetchdef);
    Object body = def.get("body");
    if (body instanceof InputStream) {
      def.put("body", clock.ticking((InputStream) body));
    }
    Object reopen = fetchdef.get("reopen");
    if (reopen instanceof Supplier) {
      def.put("reopen", (Supplier<Object>) () -> {
        Object fresh = ((Supplier<Object>) reopen).get();
        return fresh instanceof InputStream ? clock.ticking((InputStream) fresh) : fresh;
      });
    }

    clock.start();
    Object res;
    try {
      res = send.apply(def);
    }
    catch (RuntimeException err) {
      SdkError expired = clock.sent();
      if (expired != null) {
        return expired;
      }
      clock.stop();
      throw err;
    }
    SdkError expired = clock.sent();
    if (expired != null) {
      return expired;
    }
    if (!(res instanceof Map)) {
      clock.stop();
      return res;
    }
    Map<String, Object> out = new LinkedHashMap<>((Map<String, Object>) res);
    Object raw = out.get("stream") != null ? out.get("stream") : out.get("body");
    if (!(raw instanceof InputStream)) {
      clock.stop();
      return out;
    }
    InputStream wrapped = clock.reading((InputStream) raw);
    if (out.get("stream") != null) {
      out.put("stream", wrapped);
    }
    if (out.get("body") instanceof InputStream) {
      out.put("body", wrapped);
    }
    return out;
  }

  // The watchdog of one exchange.
  private static final class Clock {
    private final Context ctx;
    private final long connect;
    private final long idle;
    private final java.util.concurrent.Future<?> signal;
    private ScheduledFuture<?> timer;
    private ScheduledFuture<?> poll;
    private volatile SdkError expired;
    private Thread sender;
    private Thread reader;
    private InputStream response;
    private boolean done;

    Clock(Context ctx, long connect, long idle, java.util.concurrent.Future<?> signal) {
      this.ctx = ctx;
      this.connect = connect;
      this.idle = idle;
      this.signal = signal;
    }

    synchronized void start() {
      this.sender = Thread.currentThread();
      arm("connect");
      if (this.signal != null) {
        this.poll = WATCH.scheduleWithFixedDelay(this::cancelled, 0, 20, TimeUnit.MILLISECONDS);
      }
    }

    private void cancelled() {
      if (this.signal.isDone()) {
        fire(this.ctx == null ? new SdkError("request_aborted", "The request was cancelled.", null)
            : this.ctx.makeError("request_aborted", "The request was cancelled."));
      }
    }

    private synchronized void arm(String kind) {
      if (this.timer != null) {
        this.timer.cancel(false);
      }
      long ms = "connect".equals(kind) ? this.connect : this.idle;
      if (this.expired == null && !this.done && 0 < ms) {
        this.timer = WATCH.schedule(() -> expire(kind, ms), ms, TimeUnit.MILLISECONDS);
      }
    }

    private void expire(String kind, long ms) {
      fire(timeoutError(this.ctx, kind, ms));
    }

    private synchronized void fire(SdkError err) {
      if (this.done || this.expired != null) {
        return;
      }
      this.expired = err;
      if (this.poll != null) {
        this.poll.cancel(false);
      }
      if (this.sender != null) {
        this.sender.interrupt();
      }
      if (this.reader != null) {
        this.reader.interrupt();
      }
      if (this.response != null) {
        try {
          this.response.close();
        }
        catch (IOException e) {
          // The read waiting on it fails either way.
        }
      }
    }

    void moved() {
      arm("idle");
    }

    // The send returned or threw: the expiry, if one came, with the
    // interrupt it raised cleared.
    synchronized SdkError sent() {
      this.sender = null;
      if (this.expired != null) {
        Thread.interrupted();
        stop();
        return this.expired;
      }
      moved();
      return null;
    }

    synchronized void stop() {
      this.done = true;
      if (this.timer != null) {
        this.timer.cancel(false);
      }
      if (this.poll != null) {
        this.poll.cancel(false);
      }
    }

    private synchronized void holdReader(Thread thread) {
      this.reader = thread;
    }

    InputStream ticking(InputStream source) {
      Clock clock = this;
      return new InputStream() {
        @Override
        public int read() throws IOException {
          byte[] one = new byte[1];
          int n = read(one, 0, 1);
          return n < 0 ? -1 : one[0] & 0xff;
        }

        @Override
        public int read(byte[] buf, int off, int len) throws IOException {
          if (clock.expired != null) {
            throw new IOException(clock.expired.getMessage());
          }
          int n = source.read(buf, off, len);
          if (0 < n) {
            clock.moved();
          }
          return n;
        }

        @Override
        public void close() throws IOException {
          source.close();
        }
      };
    }

    InputStream reading(InputStream source) {
      Clock clock = this;
      synchronized (this) {
        this.response = source;
      }
      return new InputStream() {
        @Override
        public int read() throws IOException {
          byte[] one = new byte[1];
          int n = read(one, 0, 1);
          return n < 0 ? -1 : one[0] & 0xff;
        }

        @Override
        public int read(byte[] buf, int off, int len) throws IOException {
          if (clock.expired != null) {
            throw clock.expired;
          }
          clock.holdReader(Thread.currentThread());
          int n;
          try {
            n = source.read(buf, off, len);
          }
          catch (IOException err) {
            clock.holdReader(null);
            if (clock.expired != null) {
              Thread.interrupted();
              throw clock.expired;
            }
            throw err;
          }
          clock.holdReader(null);
          if (clock.expired != null) {
            Thread.interrupted();
            throw clock.expired;
          }
          if (n < 0) {
            clock.stop();
          }
          else if (0 < n) {
            clock.moved();
          }
          return n;
        }

        @Override
        public void close() throws IOException {
          clock.stop();
          source.close();
        }
      };
    }
  }
}
