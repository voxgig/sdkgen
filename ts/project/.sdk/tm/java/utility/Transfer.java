package JAVAPACKAGE.utility;

import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.URLDecoder;
import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.CancellationException;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import java.util.function.IntConsumer;
import java.util.function.Supplier;
import java.util.function.UnaryOperator;
import java.util.regex.Pattern;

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

  // The shortest text in a URL's query that is taken for a secret by its length.
  private static final int SECRET_LENGTH = 16;
  private static final int STATED_LENGTH = 8;
  private static final Pattern NUMBER = Pattern.compile("^\\d+(\\.\\d+)?$");

  private static final Pattern MEDIA_TYPE = Pattern.compile(
      "^(application|audio|font|image|message|model|multipart|text|video)/");
  private static final Pattern SPACE = Pattern.compile("\\s", Pattern.UNICODE_CHARACTER_CLASS);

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
    private final Clock clock;

    TimedDef(Map<String, Object> def, Clock clock) {
      super(def);
      this.clock = clock;
    }
  }

  /** What the SDK's own transport is given to tell as each piece goes of a body in memory. */
  static final class TransferClock {
    volatile UnaryOperator<InputStream> ticking;
  }

  // The bytes that such a body counts as one piece by.
  private static final int PIECE = 1 << 16;

  private static long unseenPieces(Object body) {
    long size = body instanceof byte[] ? ((byte[]) body).length
        : body instanceof String ? ((String) body).getBytes(StandardCharsets.UTF_8).length : 0;
    return (size + PIECE - 1) / PIECE;
  }

  private Transfer() {}

  // The transfer record a request carries: the fetch definition's mark, else
  // the call's own. A call by a link also sends the request that asks for the
  // link, which carries none: its record is the leg's, while one is on its way.
  public static Map<String, Object> transferOf(Context ctx, Map<String, Object> fetchdef) {
    Object mark = fetchdef == null ? null : fetchdef.get("transfer");
    if (mark instanceof Map) {
      return (Map<String, Object>) mark;
    }
    Map<String, Object> own = callTransfer(ctx);
    return own != null && "link".equals(own.get("via")) && !Boolean.TRUE.equals(own.get("leg"))
        ? null : own;
  }

  /**
   * A call's own way of sending its request again while the answer says that the
   * file is not ready: the call, the request's method, and what sends it.
   */
  @FunctionalInterface
  public interface Ready {
    Object ask(Context ctx, String method, Supplier<Object> ask);
  }

  public static Map<String, Object> callTransfer(Context ctx) {
    if (ctx == null) {
      return null;
    }
    return ctx.transfer != null ? ctx.transfer : ctx.ctrl == null ? null : ctx.ctrl.transfer;
  }

  private static Map<String, Object> binaryOptions(Context ctx) {
    return Option.featureOptions(ctx, "binary");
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
  // A stream handed to the caller is recorded as handed over, with no count.
  public static Map<String, Object> moved(Context ctx) {
    Map<String, Object> transfer = callTransfer(ctx);
    if (transfer == null) {
      return null;
    }
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("slot", String.valueOf(transfer.getOrDefault("slot", "")));
    out.put("direction", String.valueOf(transfer.getOrDefault("direction", "")));
    if ("link".equals(transfer.get("via"))) {
      out.put("via", "link");
    }
    if (Boolean.TRUE.equals(transfer.get("streamed"))) {
      out.put("streamed", true);
      return out;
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
    out.put("bytes", bytes);
    return out;
  }

  /** The body that a mock answers beside a record: neither a text nor a file. */
  public static final byte[] STAND_IN = "not-used".getBytes(StandardCharsets.UTF_8);

  /** Digits that do not fit a safe integer, from {@link #headerInteger}. */
  public static final long UNFIT = -2;

  private static final long SAFE = 9007199254740991L;

  // A numeric header: its value; -1 when absent or not all digits; UNFIT
  // when its digits do not fit a safe integer.
  public static long headerInteger(Object headers, String name) {
    String text = JAVAPACKAGE.core.Response.headerValue(headers, name).trim();
    if (!text.matches("\\d+")) {
      return -1;
    }
    String digits = text.replaceFirst("^0+(?=.)", "");
    if (16 < digits.length() || SAFE < Long.parseLong(digits)) {
      return UNFIT;
    }
    return Long.parseLong(digits);
  }

  // `bytes <first>-<last>/<total or *>`, digits only and within a safe
  // integer, first <= last < total: { first, last, total or -1 }, else null.
  public static long[] contentRange(Object header) {
    java.util.regex.Matcher m = java.util.regex.Pattern.compile("^bytes (\\d+)-(\\d+)/(\\d+|\\*)$")
        .matcher(String.valueOf(header == null ? "" : header).trim());
    if (!m.matches()) {
      return null;
    }
    long first = safeDigits(m.group(1));
    long last = safeDigits(m.group(2));
    long total = "*".equals(m.group(3)) ? -1 : safeDigits(m.group(3));
    if (first < 0 || last < 0 || last < first || total == UNFIT || (0 <= total && total <= last)) {
      return null;
    }
    return new long[] {first, last, total};
  }

  private static long safeDigits(String digits) {
    String trimmed = digits.replaceFirst("^0+(?=.)", "");
    return 16 < trimmed.length() || SAFE < Long.parseLong(trimmed) ? UNFIT
        : Long.parseLong(trimmed);
  }

  // A 206's range is the one asked for: { start, length } from its start to
  // its end, or the file's end; { last } the file's last bytes, all of them.
  public static boolean rangeAnswered(Map<String, Object> asked, long[] answered) {
    if (asked == null || answered == null) {
      return false;
    }
    long first = answered[0];
    long last = answered[1];
    long total = answered[2];
    if (asked.get("last") != null) {
      long n = ((Number) asked.get("last")).longValue();
      return 0 <= total && last == total - 1 && first == Math.max(0, total - n);
    }
    long start = ((Number) asked.get("start")).longValue();
    long end = start + ((Number) asked.get("length")).longValue() - 1;
    return first == start && last == (total < 0 ? end : Math.min(end, total - 1));
  }

  // A failure while a body was read, as the SDK's own: one it already coded
  // stands; anything else is a truncated transfer. A cause is printed with
  // every stack trace, and a platform message can hold a path, so none is kept.
  public static RuntimeException bodyFailure(Context ctx, Throwable err, long count, Long total) {
    if (err instanceof SdkError) {
      String code = ((SdkError) err).code;
      if (code != null && (code.startsWith("binary_") || "timeout".equals(code)
          || "request_aborted".equals(code))) {
        return (SdkError) err;
      }
    }
    return ctx.makeError("binary_truncated", "The transfer stopped after " + count
        + (total == null ? "" : " of " + total) + " bytes.");
  }

  public static String essence(Object type) {
    return String.valueOf(type == null ? "" : type).split(";", 2)[0].trim()
        .toLowerCase(Locale.ROOT);
  }

  // The codings an answer lists, "" where it lists none but identity.
  public static String contentCoding(Object headers) {
    List<String> out = new ArrayList<>();
    for (String coding : JAVAPACKAGE.core.Response.headerValue(headers, "content-encoding")
        .split(",")) {
      String c = coding.trim().toLowerCase(Locale.ROOT);
      if (!c.isEmpty() && !"identity".equals(c)) {
        out.add(c);
      }
    }
    return String.join(", ", out);
  }

  // A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
  public static boolean declaredType(Map<String, Object> point, String answered) {
    Object res = point == null ? null : point.get("response");
    List<String> declared = new ArrayList<>();
    if (res instanceof Map) {
      declared.add(essence(((Map<String, Object>) res).get("media")));
      Object alts = ((Map<String, Object>) res).get("alternatives");
      if (alts instanceof List) {
        for (Object alt : (List<Object>) alts) {
          if (alt instanceof Map) {
            declared.add(essence(((Map<String, Object>) alt).get("media")));
          }
        }
      }
    }
    if (answered.isEmpty()) {
      return false;
    }
    for (String media : declared) {
      if (!media.isEmpty() && (media.equals(answered) || "*/*".equals(media)
          || (media.endsWith("/*") && answered.startsWith(media.substring(0, media.length() - 1))))) {
        return true;
      }
    }
    return false;
  }

  public static String answeredFile(Context ctx, Object headers, boolean identity) {
    return answeredFile(ctx, headers, identity, null);
  }

  // What a file answer must be before a byte of it is taken: uncoded where
  // identity holds, and of a type the operation, or its link, declares. A link
  // that takes any type takes a file whose server states none. Its essence.
  public static String answeredFile(Context ctx, Object headers, boolean identity,
      String linked) {
    String coding = contentCoding(headers);
    if (!coding.isEmpty() && identity) {
      throw ctx.makeError("binary_type_unexpected", "The server answered a file compressed ("
          + "content-encoding " + coding + "), which a file transfer never decodes.");
    }
    String type = essence(JAVAPACKAGE.core.Response.headerValue(headers, "content-type"));
    Map<String, Object> point = linked == null ? ctx.point
        : Map.of("response", Map.of("media", linked));
    if (!"*/*".equals(linked) && !declaredType(point, type)) {
      Object res = point == null ? null : point.get("response");
      throw ctx.makeError("binary_type_unexpected", "The server answered "
          + (type.isEmpty() ? "no media type" : type) + " where the "
          + (linked == null ? "operation" : "link") + " declares "
          + essence(res instanceof Map ? ((Map<String, Object>) res).get("media") : null) + ".");
    }
    return type;
  }

  // A body's count against its declared length: past it as it arrives, short
  // of it at the end.
  public static SdkError lengthFailure(Context ctx, long count, Long length, boolean ended) {
    if (length == null) {
      return null;
    }
    if (length < count) {
      return ctx.makeError("binary_truncated", "The server sent more than the " + length
          + " bytes it declared.");
    }
    if (ended && count != length) {
      return ctx.makeError("binary_truncated", "The server sent " + count + " of the " + length
          + " bytes it declared.");
    }
    return null;
  }

  // A transfer, or a request whose body was built from a binary source.
  public static boolean governed(Context ctx, Map<String, Object> fetchdef) {
    return transferOf(ctx, fetchdef) != null || carriesFile(ctx);
  }

  public static boolean carriesFile(Context ctx) {
    return ctx != null && ctx.sources != null && !ctx.sources.isEmpty();
  }

  // What a capability URL holds that is a secret: the whole of it, its query,
  // and each value there that may be one.
  public static List<String> capabilityForms(Context ctx, URI url) {
    List<String> forms = new ArrayList<>(List.of(url.toString(),
        url.getRawSchemeSpecificPart().replaceFirst("^//([^/?]*@)?", "")));
    String query = url.getRawQuery();
    if (query != null && !query.isEmpty()) {
      forms.add(query);
      for (String pair : query.split("&")) {
        String[] field = pair.split("=", 2);
        String value = field.length < 2 ? "" : decoded(field[1]);
        if (secretValue(ctx, decoded(field[0]), value, SECRET_LENGTH)) {
          forms.add(value);
        }
      }
    }
    return forms;
  }

  private static String decoded(String text) {
    return URLDecoder.decode(text, StandardCharsets.UTF_8);
  }

  // A capability URL on another origin is a secret of this call from the
  // moment it is seen.
  public static void registerCapability(Context ctx, URI url) {
    if (ctx == null || ctx.utility == null || ctx.utility.cleanAddCall == null) {
      return;
    }
    for (String form : capabilityForms(ctx, url)) {
      ctx.utility.cleanAddCall.apply(ctx, form);
    }
  }

  // What a link states as a header or a form field is a secret of its call too,
  // but for a media type, a short word, or a number whose name does not say so.
  public static void registerStated(Context ctx, Map<String, Object> stated) {
    if (stated == null || ctx == null || ctx.utility == null || ctx.utility.cleanAddCall == null) {
      return;
    }
    for (Map.Entry<String, Object> e : stated.entrySet()) {
      String value = Plain.wireText(e.getValue());
      List<String> held = new ArrayList<>();
      for (String part : SPACE.split(value)) {
        if (!part.isEmpty() && secretValue(ctx, e.getKey(), part,
            NUMBER.matcher(part).matches() ? Integer.MAX_VALUE : STATED_LENGTH)) {
          held.add(part);
        }
      }
      if (!held.isEmpty()) {
        held.add(0, value);
        held.forEach((form) -> ctx.utility.cleanAddCall.apply(ctx, form));
      }
    }
  }

  // By its name, or as text too long for a word. A signed URL states plain
  // values too, such as `host` and `3600`, which a mask would hide wherever
  // they occur.
  private static boolean secretValue(Context ctx, String name, String value, int length) {
    return (ctx.utility.cleanSecret != null && ctx.utility.cleanSecret.apply(ctx, name, ""))
        || (length <= value.length() && !SPACE.matcher(value).find()
            && !MEDIA_TYPE.matcher(value).find());
  }

  // A Location an answer gives on another origin than the request's names a
  // resource there, such as an upload session: a capability from the moment
  // the answer arrives.
  public static void registerLocation(Context ctx, Object requested, Object response) {
    Object headers = response instanceof Map ? ((Map<String, Object>) response).get("headers")
        : null;
    String location = JAVAPACKAGE.core.Response.headerValue(headers, "location");
    if (location.isEmpty()) {
      return;
    }
    try {
      URI from = URI.create(String.valueOf(requested));
      URI to = Fetcher.resolveLocation(from, location);
      if (!origin(to).equals(origin(from))) {
        registerCapability(ctx, to);
      }
    }
    catch (IllegalArgumentException err) {
      // Not a URL: nothing to register.
    }
  }

  private static boolean loopback(URI url) {
    String host = url.getHost();
    return host != null && LOOPBACK.contains(host.toLowerCase(Locale.ROOT));
  }

  /** Scheme, host and port, the scheme's own port made explicit. */
  public static String origin(URI uri) {
    String scheme = String.valueOf(uri.getScheme()).toLowerCase(Locale.ROOT);
    int port = uri.getPort() < 0 ? ("https".equals(scheme) ? 443 : 80) : uri.getPort();
    String host = uri.getHost() == null ? String.valueOf(uri.getRawAuthority()) : uri.getHost();
    return scheme + "://" + host.toLowerCase(Locale.ROOT) + ":" + port;
  }

  public static boolean hostListed(Context ctx, URI url) {
    if (url.getHost() == null) {
      return false;
    }
    List<String> hosts = hosts(ctx);
    String host = url.getHost().toLowerCase(Locale.ROOT);
    return hosts.contains(host) || (0 <= url.getPort() && hosts.contains(host + ":"
        + url.getPort()));
  }

  // Why a file transfer may not go from one URL to another, whatever their hosts.
  // The JDK client reaches none that java.net.URI cannot read, as with an underscore.
  private static String urlRefusal(URI from, URI to) {
    String scheme = String.valueOf(to.getScheme()).toLowerCase(Locale.ROOT);
    if (!"http".equals(scheme) && !"https".equals(scheme)) {
      return "it leaves http and https";
    }
    if (from != null && "https".equalsIgnoreCase(from.getScheme()) && "http".equals(scheme)) {
      return "it leaves https for http";
    }
    return to.getHost() == null ? "its host is one that Java's HTTP client does not reach" : null;
  }

  // Why a file transfer may not reach a URL on another origin.
  private static String hostRefusal(Context ctx, URI from, URI to) {
    boolean listed = hostListed(ctx, to);
    if (!hosts(ctx).isEmpty() && !listed) {
      return "its host is not one the binary feature's hosts option names";
    }
    if ("http".equalsIgnoreCase(to.getScheme()) && !listed
        && !(from != null && loopback(from) && loopback(to))) {
      return "another origin is reached only over https";
    }
    return null;
  }

  /** Why a file transfer may not take a redirect hop, or null. */
  public static String hopRefusal(Context ctx, Map<String, Object> transfer,
      Map<String, Object> fetchdef, URI from, URI to) {
    String why = urlRefusal(from, to);
    if (why != null || origin(from).equals(origin(to))) {
      return why;
    }
    return isUpload(transfer, fetchdef) && !hostListed(ctx, to)
        ? "an upload never follows a redirect to another origin" : hostRefusal(ctx, from, to);
  }

  /**
   * Why a file transfer may not go to the URL a link states, or null. `from` is
   * the request that answered the link, where its URL can be read. An upload
   * may go to another origin: the API's own answer names it.
   */
  public static String linkRefusal(Context ctx, URI from, URI to) {
    String why = urlRefusal(from, to);
    if (why != null) {
      return why;
    }
    if (to.getRawUserInfo() != null) {
      return "it holds a user name or a password";
    }
    return from != null && origin(from).equals(origin(to)) ? null : hostRefusal(ctx, from, to);
  }

  // A match whatever its keys' order and its numbers' types.
  private static Object sorted(Object val) {
    if (val instanceof Map) {
      Map<String, Object> out = new TreeMap<>();
      ((Map<?, ?>) val).forEach((key, item) -> out.put(String.valueOf(key), sorted(item)));
      return out;
    }
    if (val instanceof List) {
      List<Object> out = new ArrayList<>();
      ((List<?>) val).forEach((item) -> out.add(sorted(item)));
      return out;
    }
    if (!(val instanceof Number)) {
      return val;
    }
    try {
      return new BigDecimal(val.toString()).stripTrailingZeros();
    }
    catch (NumberFormatException err) {
      return val;
    }
  }

  /**
   * Whether a token's match is the call's. The token that an error carries is a
   * cleaned copy, its match too.
   */
  public static boolean sameMatch(Context ctx, Object held, Object match) {
    Object theirs = sorted(held instanceof Map ? held : Map.of());
    Object mine = match instanceof Map ? match : Map.of();
    return theirs.equals(sorted(mine)) || theirs.equals(sorted(ctx.utility.clean.apply(ctx, mine)));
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
    Object header = Option.featureOption(ctx, "idempotency", "header");
    String name = (header instanceof String && !"".equals(header) ? (String) header
        : "idempotency-key").toLowerCase(Locale.ROOT);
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

  /** A request that failed and cannot go again, with its failure as the cause. */
  public static SdkError bodySpent(Context ctx, Object res, RuntimeException err, String again) {
    int status = Fetcher.statusOf(Struct.getprop(res, "status", null));
    SdkError out = ctx.makeError("binary_source_spent", "The request failed ("
        + (err != null ? String.valueOf(err.getMessage()) : "status " + status) + ") and is not "
        + again + ": its body is a stream, which cannot be sent again.");
    if (err != null) {
      out.initCause(err);
      return out;
    }
    SdkError cause = new SdkError("request_status", "status " + status, null);
    cause.status = status;
    out.initCause(cause);
    return out;
  }

  /**
   * A request that states no bytes is whole with its headers, so what its
   * body gives is read before they go.
   */
  public static void checkEmpty(Context ctx, Map<String, Object> fetchdef) {
    Object body = fetchdef.get("body");
    if (body instanceof InputStream
        && "0".equals(Struct.getprop(fetchdef.get("headers"), "content-length", null))) {
      Object signal = fetchdef.get("signal");
      readOut(ctx, (InputStream) body, signal instanceof Future ? (Future<?>) signal : null);
    }
  }

  /** Reads a body that should hold nothing, until the caller's signal is done. */
  public static void readOut(Context ctx, InputStream body, Future<?> signal) {
    CompletableFuture<Integer> seen = new CompletableFuture<>();
    Thread reading = new Thread(() -> {
      try {
        seen.complete(body.read());
      }
      catch (Throwable err) {
        seen.completeExceptionally(err);
      }
    });
    reading.setDaemon(true);
    reading.start();
    try {
      Fetcher.awaitUntil(seen, signal);
    }
    catch (CancellationException err) {
      throw ctx == null ? err : ctx.makeError("request_aborted", "request aborted");
    }
    catch (IOException err) {
      throw err.getCause() instanceof RuntimeException ? (RuntimeException) err.getCause()
          : new java.io.UncheckedIOException(err.getMessage(), err);
    }
    catch (Exception err) {
      throw new RuntimeException(err.getMessage(), err);
    }
  }

  /** An answer passed through a simulated network's body faults. */
  @FunctionalInterface
  public interface Faults {
    Object apply(Context ctx, Object res, Map<String, Object> fetchdef);
  }

  // Faults inside an answer's body, for a simulated network: the body fails
  // after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
  // applies to the next `times` answers (default 1) to a file transfer that
  // have a 2xx status and a body of bytes or a stream; any other answer passes
  // untouched and leaves the count as it was.
  public static Faults bodyFaults(Object spec, java.util.function.IntConsumer sleep) {
    Map<String, Object> faults = spec instanceof Map ? (Map<String, Object>) spec : null;
    Map<String, Long> left = new LinkedHashMap<>();
    for (String kind : List.of("cut", "stall", "corrupt")) {
      Object fault = faults == null ? null : faults.get(kind);
      left.put(kind, fault instanceof Map
          ? numericOption(((Map<String, Object>) fault).get("times"), 1) : 0L);
    }

    return (ctx, res, fetchdef) -> {
      if (faults == null || transferOf(ctx, fetchdef) == null || !(res instanceof Map)) {
        return res;
      }
      Map<String, Object> answer = (Map<String, Object>) res;
      Object raw = answer.get("stream") != null ? answer.get("stream") : answer.get("body");
      Object status = answer.get("status");
      int code = status instanceof Number ? ((Number) status).intValue() : -1;
      if (!(raw instanceof InputStream || raw instanceof byte[]) || STAND_IN == raw || code < 200
          || 300 <= code) {
        return res;
      }
      Map<String, Map<String, Object>> apply = new LinkedHashMap<>();
      synchronized (left) {
        for (Map.Entry<String, Long> e : left.entrySet()) {
          if (0 < e.getValue()) {
            e.setValue(e.getValue() - 1);
            apply.put(e.getKey(), (Map<String, Object>) faults.get(e.getKey()));
          }
        }
      }
      if (apply.isEmpty()) {
        return res;
      }
      InputStream body = new FaultyBody(ctx, raw instanceof byte[]
          ? new java.io.ByteArrayInputStream((byte[]) raw) : (InputStream) raw, apply, sleep);
      Map<String, Object> out = new LinkedHashMap<>(answer);
      out.put("body", body);
      if (answer.get("stream") != null) {
        out.put("stream", body);
      }
      return out;
    };
  }

  // A body read up to each mark and no further in one read, so a cut or a
  // stall falls on its byte whatever the chunking.
  private static final class FaultyBody extends InputStream {
    private final Context ctx;
    private final InputStream source;
    private final IntConsumer sleep;
    private final Long cut;
    private final Long stall;
    private final long stallMs;
    private final Long corrupt;
    private boolean stalled = false;
    private long at = 0;

    FaultyBody(Context ctx, InputStream source, Map<String, Map<String, Object>> apply,
        IntConsumer sleep) {
      this.ctx = ctx;
      this.source = source;
      this.sleep = sleep;
      this.cut = mark(apply.get("cut"), "after");
      this.stall = mark(apply.get("stall"), "after");
      this.stallMs = apply.get("stall") == null ? 0
          : numericOption(apply.get("stall").get("ms"), 0);
      this.corrupt = mark(apply.get("corrupt"), "at");
    }

    private static Long mark(Map<String, Object> fault, String key) {
      return fault == null ? null : Long.valueOf(numericOption(fault.get(key), 0));
    }

    private SdkError cutError() {
      String msg = "Simulated connection cut after " + this.cut + " bytes";
      return this.ctx == null ? new SdkError("netsim_cut", msg, null)
          : this.ctx.makeError("netsim_cut", msg);
    }

    @Override
    public int read() throws IOException {
      byte[] one = new byte[1];
      int n = read(one, 0, 1);
      return n < 0 ? -1 : one[0] & 0xff;
    }

    @Override
    public int read(byte[] buf, int off, int len) throws IOException {
      if (0 == len) {
        return 0;
      }
      if (this.cut != null && this.cut <= this.at) {
        throw cutError();
      }
      if (this.stall != null && !this.stalled && this.stall <= this.at) {
        this.stalled = true;
        this.sleep.accept((int) Math.min(Integer.MAX_VALUE, this.stallMs));
      }
      int limit = len;
      for (Long m : new Long[] {this.cut, this.stall}) {
        if (m != null && this.at < m) {
          limit = (int) Math.min(limit, m - this.at);
        }
      }
      int n = this.source.read(buf, off, limit);
      if (n < 0) {
        if (this.cut != null && this.cut <= this.at) {
          throw cutError();
        }
        return -1;
      }
      if (this.corrupt != null && this.at <= this.corrupt && this.corrupt < this.at + n) {
        buf[off + (int) (this.corrupt - this.at)] ^= (byte) 0xff;
      }
      this.at += n;
      return n;
    }

    @Override
    public void close() throws IOException {
      this.source.close();
    }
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
   * polls the caller's signal, and the definition's own is done with either, so
   * that a retry beneath ends as well. Where no `told` is given, nothing tells
   * how far a body held in memory has got, so its answer has the time that its
   * bytes may take.
   */
  public static Object timed(Context ctx, Map<String, Object> fetchdef,
      Function<Map<String, Object>, Object> send) {
    return timed(ctx, fetchdef, send, null);
  }

  static Object timed(Context ctx, Map<String, Object> fetchdef,
      Function<Map<String, Object>, Object> send, TransferClock told) {
    if (told != null && fetchdef instanceof TimedDef) {
      ((TimedDef) fetchdef).clock.toldBy(told);
    }
    long[] limits = limits(ctx);
    Object given = fetchdef.get("signal");
    Future<?> signal = given instanceof Future ? (Future<?>) given
        : ctx == null || ctx.ctrl == null ? null : ctx.ctrl.signal;
    if (fetchdef instanceof TimedDef || (limits[0] <= 0 && limits[1] <= 0 && signal == null)) {
      return send.apply(fetchdef);
    }
    Clock clock = new Clock(ctx, limits[0], limits[1], signal);

    TimedDef def = new TimedDef(fetchdef, clock);
    def.put("signal", clock.over);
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

    clock.start(unseenPieces(body));
    if (told != null) {
      clock.toldBy(told);
    }
    Object res;
    try {
      res = send.apply(def);
    }
    catch (RuntimeException err) {
      clock.cancelled();
      SdkError expired = clock.sent();
      if (expired != null) {
        return expired;
      }
      clock.stop();
      throw err;
    }
    SdkError expired = clock.sent();
    if (expired != null) {
      Fetcher.release(res);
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

  /** A signal of an exchange's own, which is done with the caller's as well. */
  public static CompletableFuture<Void> following(Future<?> caller) {
    return new CompletableFuture<>() {
      @Override
      public boolean isDone() {
        return super.isDone() || (caller != null && caller.isDone());
      }
    };
  }

  // The watchdog of one exchange.
  private static final class Clock {
    private final Context ctx;
    private final long connect;
    private final long idle;
    private final Future<?> signal;
    final CompletableFuture<Void> over;
    private ScheduledFuture<?> timer;
    private ScheduledFuture<?> poll;
    private volatile SdkError expired;
    private Thread sender;
    private Thread reader;
    private InputStream response;
    private boolean released;
    private boolean done;

    Clock(Context ctx, long connect, long idle, Future<?> signal) {
      this.ctx = ctx;
      this.connect = connect;
      this.idle = idle;
      this.signal = signal;
      this.over = following(signal);
    }

    synchronized void start(long unseen) {
      this.sender = Thread.currentThread();
      if (0 < unseen) {
        arm("idle", unseen, this.connect);
      }
      else {
        arm("connect");
      }
      if (this.signal != null) {
        this.poll = WATCH.scheduleWithFixedDelay(this::cancelled, 0, 20, TimeUnit.MILLISECONDS);
      }
    }

    // Looked at by the watchdog, and once more where the send failed: it can see the
    // caller's signal first.
    void cancelled() {
      if (this.signal != null && this.signal.isDone()) {
        fire(this.ctx == null ? new SdkError("request_aborted", "The request was cancelled.", null)
            : this.ctx.makeError("request_aborted", "The request was cancelled."));
      }
    }

    // The transport is there, which begins its connection now.
    synchronized void toldBy(TransferClock told) {
      told.ticking = this::ticking;
      arm("connect");
    }

    private void arm(String kind) {
      arm(kind, 1, 0);
    }

    private synchronized void arm(String kind, long times, long more) {
      if (this.timer != null) {
        this.timer.cancel(false);
      }
      long ms = "connect".equals(kind) ? this.connect : this.idle;
      if (this.expired == null && !this.done && 0 < ms) {
        this.timer = WATCH.schedule(() -> expire(kind, ms), (long) ((double) ms * times + more),
            TimeUnit.MILLISECONDS);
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
      this.over.complete(null);
      if (this.poll != null) {
        this.poll.cancel(false);
      }
      if (this.sender != null) {
        this.sender.interrupt();
      }
      if (this.reader != null) {
        this.reader.interrupt();
      }
      release();
    }

    // The response is let go once, by the expiry or by its reader's close.
    private synchronized void release() {
      if (this.response != null && !this.released) {
        this.released = true;
        try {
          this.response.close();
        }
        catch (IOException e) {
          // The read waiting on it fails either way.
        }
      }
    }

    // A piece of the request's body went. One can go after its answer has come, which
    // begins no limit.
    private synchronized void moved() {
      if (this.sender != null) {
        arm("idle");
      }
    }

    // The send returned or threw: the expiry, if one came, with the
    // interrupt it raised cleared. From the headers on, the idle limit runs
    // only while a read waits on the network.
    synchronized SdkError sent() {
      this.sender = null;
      if (this.expired != null) {
        Thread.interrupted();
        stop();
        return this.expired;
      }
      disarm();
      return null;
    }

    private synchronized void disarm() {
      if (this.timer != null) {
        this.timer.cancel(false);
        this.timer = null;
      }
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
          clock.arm("idle");
          int n;
          try {
            n = source.read(buf, off, len);
          }
          catch (IOException err) {
            clock.disarm();
            clock.holdReader(null);
            if (clock.expired != null) {
              Thread.interrupted();
              throw clock.expired;
            }
            throw err;
          }
          clock.disarm();
          clock.holdReader(null);
          if (clock.expired != null) {
            Thread.interrupted();
            throw clock.expired;
          }
          if (n < 0) {
            clock.stop();
          }
          return n;
        }

        @Override
        public void close() {
          clock.stop();
          clock.release();
        }
      };
    }
  }
}
