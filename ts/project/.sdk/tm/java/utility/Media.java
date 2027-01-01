package JAVAPACKAGE.utility;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.time.DateTimeException;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CancellationException;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Future;
import java.util.function.Supplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.utility.struct.Struct;

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.
public final class Media {

  // The data key holding a raw request body. Like `$action`, it can never be
  // a declared argument name.
  public static final String RAW_BODY = "$body";

  private static final String MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec";

  private static final Pattern IMF_FIXDATE = Pattern.compile(
      "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) "
      + "([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT");

  private Media() {}

  // A body's text as the JSON parser takes it, without a byte-order mark at
  // its start.
  public static String jsonText(String text) {
    return text.startsWith("\uFEFF") ? text.substring(1) : text;
  }

  /** The json of an answer whose text its transport has read already. */
  public static final class TextJson implements Supplier<Object> {

    private final String text;
    private final Object value;
    private volatile boolean taken;

    public TextJson(String text, Object value) {
      this.text = text;
      this.value = value;
    }

    @Override
    public Object get() {
      this.taken = true;
      return this.value;
    }

    // Whether a reading of the answer's text would give what its json is to
    // give. One who took that value may have changed it, so not once it is taken.
    public static boolean unread(Map<String, Object> answer) {
      return answer.get("json") instanceof TextJson json && !json.taken
          && json.text.equals(answer.get("body"));
    }
  }

  public static boolean isJsonMedia(Object media) {
    String m = (media instanceof String ? (String) media : "").split(";", 2)[0]
        .trim().toLowerCase(Locale.ROOT);
    return "application/json".equals(m) || "text/json".equals(m) || m.endsWith("+json");
  }

  // A server's event stream: text, and no record. A 204 or a 304 has no body.
  public static boolean isEventStream(int status, Object headers) {
    return status < 400 && 204 != status && 304 != status && "text/event-stream".equals(
        Transfer.essence(JAVAPACKAGE.core.Response.headerValue(headers, "content-type")));
  }

  /** A time in UTC to the millisecond, as an answer states one. */
  public static String timeText(long at) {
    return DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT)
        .withZone(ZoneOffset.UTC).format(Instant.ofEpochMilli(at));
  }

  /** RFC 9110 Retry-After in milliseconds: delay-seconds or an IMF-fixdate, else -1. */
  public static long retryAfterMs(String value, long now) {
    String s = value.replaceAll("^[ \\t]+|[ \\t]+$", "");
    if (s.matches("[0-9]+")) {
      String digits = s.replaceFirst("^0+", "");
      return digits.length() > 12 ? Long.MAX_VALUE
          : digits.isEmpty() ? 0 : Long.parseLong(digits) * 1000;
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
      return Math.max(0, at - now);
    }
    catch (DateTimeException e) {
      return -1;
    }
  }

  // Every response type a point declares, in model order.
  static List<String> declaredMedia(Object point) {
    Object res = Struct.getprop(point, "response");
    List<String> types = new ArrayList<>();
    Object media = Struct.getprop(res, "media");
    if (media instanceof String && !((String) media).isEmpty()) {
      types.add((String) media);
    }
    Object alts = Struct.getprop(res, "alternatives");
    if (alts instanceof List) {
      for (Object alt : (List<?>) alts) {
        Object m = Struct.getprop(alt, "media");
        if (m instanceof String && !((String) m).isEmpty()) {
          types.add((String) m);
        }
      }
    }
    return types;
  }

  // The declared type a call names with ctrl.accept, in its declared spelling.
  static String chosenMedia(Object point, String accept) {
    String want = accept.trim().toLowerCase(java.util.Locale.ROOT);
    for (String media : declaredMedia(point)) {
      if (want.equals(media.toLowerCase(java.util.Locale.ROOT))) {
        return media;
      }
    }
    return null;
  }

  // The declared JSON type alone, else every declared type in the model's
  // order; null when no success response declares a body.
  static String acceptOf(Object point) {
    Object res = Struct.getprop(point, "response");
    Object media = Struct.getprop(res, "media");
    if (!(media instanceof String) || ((String) media).isEmpty()) {
      return null;
    }
    if ("json".equals(Struct.getprop(res, "kind"))) {
      return (String) media;
    }
    List<String> types = new ArrayList<>();
    types.add((String) media);
    Object alts = Struct.getprop(res, "alternatives");
    if (alts instanceof List) {
      for (Object alt : (List<?>) alts) {
        Object m = Struct.getprop(alt, "media");
        if (m instanceof String && !((String) m).isEmpty()) {
          types.add((String) m);
        }
      }
    }
    return String.join(", ", types);
  }

  static boolean isRawRequest(Object point) {
    return "raw".equals(Struct.getprop(Struct.getprop(point, "body"), "kind"));
  }

  static boolean isJsonRequest(Object point) {
    return "json".equals(Struct.getprop(Struct.getprop(point, "body"), "kind"));
  }

  // Bytes, a stream and a text go as given, but a text on a point that declares
  // a JSON body is JSON, as every other value is. Where it declares none, a body
  // JSON has no form for is the transport's to send, but not a file source.
  static Object requestBody(Object point, Object body) {
    if (body instanceof byte[] || body instanceof InputStream) {
      return body;
    }
    boolean json = isJsonRequest(point);
    return body instanceof CharSequence && !json ? body.toString() : Plain.jsonBody(body, json);
  }

  private static boolean hasHeader(Map<String, Object> headers, String name) {
    return headers.keySet().stream()
        .anyMatch(k -> k != null && k.toLowerCase(Locale.ROOT).equals(name));
  }

  // A caller's accept wins. A declared request type replaces each JSON
  // content-type, the SDK default, and leaves any other the caller set.
  static Map<String, Object> headers(Object point, Map<String, Object> headers) {
    String accept = acceptOf(point);
    if (accept != null && !hasHeader(headers, "accept")) {
      headers.put("accept", accept);
    }

    Object body = Struct.getprop(point, "body");
    Object kind = Struct.getprop(body, "kind");
    Object media = Struct.getprop(body, "media");
    if (("raw".equals(kind) || "json".equals(kind)) &&
        media instanceof String && !((String) media).isEmpty()) {
      headers.entrySet().removeIf(e -> e.getKey() != null &&
          "content-type".equals(e.getKey().toLowerCase(Locale.ROOT)) && isJsonMedia(e.getValue()));
      if (!hasHeader(headers, "content-type")) {
        headers.put("content-type", media);
      }
    }

    return headers;
  }

  // A caller's bare InputStream is read once, so it is read before the first
  // attempt, within maxBuffer, and a retry sends the same bytes again. Past the
  // bound the read stops and the call fails before any request.
  public static Object rawBody(Context ctx, Object body, Future<?> signal) {
    if (!(body instanceof InputStream)) {
      return body;
    }
    long max = maxBuffer(ctx);
    byte[] bytes;
    try {
      bytes = readStreamWithin((InputStream) body, max, signal);
    }
    catch (CancellationException e) {
      throw ctx.makeError("request_aborted", "request aborted");
    }
    catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    if (bytes == null) {
      throw ctx.makeError("binary_too_large", "A stream given as the body is read into "
          + "memory before it is sent, and this one is longer than "
          + Option.path("limit.buffer") + " (" + max + " bytes): send it as "
          + "client.binary.stream(...), which the binary feature streams.");
    }
    return bytes;
  }

  private static byte[] readWithin(InputStream in, long max) throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    byte[] buf = new byte[8192];
    for (int n = in.read(buf); 0 <= n; n = in.read(buf)) {
      if (max < (long) out.size() + n) {
        in.close();
        return null;
      }
      out.write(buf, 0, n);
    }
    return out.toByteArray();
  }

  // A stream's bytes, or null once past `max` of them, read no further. Once
  // the signal is done it fails, however long the stream stalls: the reading
  // and the closing each have a thread that nothing waits for.
  static byte[] readStreamWithin(InputStream in, long max, Future<?> signal) throws IOException {
    if (signal == null) {
      return readWithin(in, max);
    }
    CompletableFuture<byte[]> seen = new CompletableFuture<>();
    Thread reading = new Thread(() -> {
      try {
        seen.complete(readWithin(in, max));
      }
      catch (Throwable err) {
        seen.completeExceptionally(err);
      }
    });
    reading.setDaemon(true);
    reading.start();
    try {
      return Fetcher.awaitUntil(seen, signal);
    }
    catch (CancellationException err) {
      reading.interrupt();
      Thread closing = new Thread(() -> ResultBody.cancel(in));
      closing.setDaemon(true);
      closing.start();
      throw err;
    }
    catch (IOException | RuntimeException err) {
      throw err;
    }
    catch (Exception err) {
      throw new RuntimeException(err.getMessage(), err);
    }
  }

  public static long maxBuffer(Context ctx) {
    long fallback = Transfer.numericOption(
        Option.walk(JAVAPACKAGE.core.Schema.optspec(), Option.path("limit.buffer")), 16777216L);
    return Transfer.numericOption(Option.option(ctx, Option.OPTION.get("limit.buffer")), fallback);
  }

}
