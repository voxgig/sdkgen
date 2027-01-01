package JAVAPACKAGE.utility;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.Reader;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Supplier;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.struct.Struct;

/** The reader of a response's body, whole within a bound. */
public final class ResultBody {

  static final int ERROR_BODY_MAX = 65536;

  private ResultBody() {}

  // A body's first `max` bytes as text; the rest is never read.
  public static String boundedText(Response response, int max) {
    Object body = response.stream != null ? response.stream : response.body;
    return new String(head(body, max), body instanceof InputStream
        ? Fetcher.charsetOf(Response.headerValue(response.headers, "content-type"))
        : StandardCharsets.UTF_8);
  }

  // A body's first `max` bytes, or those that came before it failed. Nothing is
  // read past them: a server that has sent them may send no more.
  static byte[] head(Object body, int max) {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    if (body instanceof InputStream || body instanceof Reader) {
      byte[] chunk = new byte[8192];
      try {
        for (int n = 0; 0 <= n && out.size() < max; ) {
          n = next(body, chunk, max - out.size());
          out.write(chunk, 0, Math.max(0, n));
        }
      }
      catch (IOException | RuntimeException e) {
        // What came before the failure stands.
      }
      finally {
        cancel(body);
      }
    }
    else if (body != null) {
      out.writeBytes(Binary.isBytes(body) ? Binary.toBytes(body)
          : String.valueOf(body).getBytes(StandardCharsets.UTF_8));
    }
    return Arrays.copyOf(out.toByteArray(), Math.min(max, out.size()));
  }

  /** What an answer that carries no file says of it: the start of a text body, and none of any other. */
  public static String answerDetail(Context ctx, Response response) {
    String type = Response.headerValue(response.headers, "content-type");
    String text = "";
    if (Response.isBinaryResponse(null, type)) {
      Fetcher.release(response);
    }
    else {
      text = boundedText(response, ERROR_BODY_MAX);
    }
    return "HTTP " + response.status + ", content-type " + (type.isEmpty() ? "none" : type)
        + (text.isBlank() ? "" : ", body: " + Response.preview(ctx, text));
  }

  // An error answer's body, given as a stream, read to a bound: the rest is let go.
  // The status has come, so what ends the reading, a limit as well, ends the text alone.
  private static void boundedError(Response response) {
    Object stream = response.stream != null ? response.stream : response.body;
    if (!(stream instanceof InputStream)) {
      return;
    }
    String text = boundedText(response, ERROR_BODY_MAX);
    response.stream = null;
    response.body = text;
    Object parsed = null;
    if (!text.isBlank()) {
      try {
        parsed = Json.parse(Media.jsonText(text));
      }
      catch (RuntimeException e) {
        response.unreadable = true;
      }
    }
    Object json = parsed;
    response.jsonFunc = () -> json;
  }

  static Result resultBody(Context ctx) {
    Response response = ctx.response;
    Result result = ctx.result;

    if (result != null) {
      Object raw = ctx.utility.codec == null ? null : ctx.utility.codec.get("raw");
      String reader = response == null ? ""
          : answerReader(ctx, result.status, response.headers).reader();
      if (("text".equals(reader) || "file".equals(reader)) && raw instanceof Utility.RawFn
          && result.err == null && response.err == null) {
        ((Utility.RawFn) raw).read(ctx);
        return result;
      }
      if ("failed".equals(reader)) {
        boundedError(response);
      }
      if ("events".equals(reader) && response.body != null && result.err == null) {
        readEvents(ctx, response, result);
        return result;
      }
      Object sent = ctx.spec == null ? null : ctx.spec.headers;
      boolean read = true;
      if (response != null && response.jsonFunc != null
          && (response.body != null || response.jsonOnly)) {
        try {
          result.body = response.jsonFunc.get();
        }
        catch (RuntimeException e) {
          read = false;
          result.err = Response.bodyError(ctx, result.status, result.headers, sent, result.err, e);
        }
      }
      else if (response != null && result.err != null) {
        Fetcher.release(response);
      }
      if (response != null && response.body instanceof String) {
        result.text = (String) response.body;
      }
      if (response != null && response.unreadable && read) {
        result.err = Response.unreadableBody(ctx, result.status, result.headers, response.body,
            sent, result.err);
      }
    }

    return result;
  }

  record Reading(String reader, long takes) {}

  // Which reader takes an answer's body, and the most bytes it takes: none of
  // a text whose stated length is past the bound, and of a longer one the byte
  // that refuses it. A raw request reads every answer whole.
  static Reading answerReader(Context ctx, int status, Object headers) {
    Object response = Struct.getprop(ctx.point, "response");
    boolean raw = "raw".equals(Struct.getprop(response, "kind"));
    boolean file = Boolean.TRUE.equals(Struct.getprop(response, "binary"));
    if (file && 400 <= status) {
      return new Reading("failed", ERROR_BODY_MAX);
    }
    if (file && raw) {
      return new Reading("file", 0);
    }
    boolean text = raw && status < 400;
    if (!text && (ctx.out != null && ctx.out.get("direct") != null
        || !isEventAnswer(ctx, status, headers))) {
      return new Reading("json", Long.MAX_VALUE);
    }
    long max = Media.maxBuffer(ctx);
    long stated = Transfer.headerInteger(headers, "content-length");
    return new Reading(text ? "text" : "events",
        Transfer.UNFIT == stated || max < stated ? 0 : max + 1);
  }

  // An answer whose body is read now, as far as its reader takes it, and read
  // again by whoever comes next, the failure of this read included. The body
  // is let go once: with the answer, or when lapse completes.
  @SuppressWarnings("unchecked")
  public static Object readAhead(Context ctx, Object res, CompletableFuture<Void> lapse) {
    Map<String, Object> answer = Helpers.toMapAny(res);
    if (answer == null || lapse.isDone() || Media.TextJson.unread(answer)) {
      return res;
    }
    int status = Helpers.toInt(answer.get("status"));
    Object headers = answer.get("headers");
    Reading reading = answerReader(ctx, status, headers);
    boolean json = "json".equals(reading.reader());
    Object source = "failed".equals(reading.reader()) && answer.get("stream") != null
        ? answer.get("stream") : answer.get("body");
    boolean streamed = source instanceof InputStream || source instanceof Reader;
    if (204 == status || 304 == status || 0 == Transfer.headerInteger(headers, "content-length")
        || "file".equals(reading.reader()) || (streamed && 0 == reading.takes())) {
      return res;
    }

    Map<String, Object> again = new LinkedHashMap<>(answer);
    if (streamed) {
      HeldBody held = new HeldBody(source);
      lapse.thenRun(held::abandon);
      for (String name : new String[] {"stream", "body"}) {
        if (source == answer.get(name)) {
          again.put(name, held);
        }
      }
      if (!json) {
        held.fill(reading.takes());
        return again;
      }
    }
    if (answer.get("json") instanceof Supplier && Response.hasBody(answer)
        && !"text".equals(reading.reader())) {
      try {
        Object value = ((Supplier<Object>) answer.get("json")).get();
        again.put("json", (Supplier<Object>) () -> value);
      }
      catch (RuntimeException err) {
        again.put("json", (Supplier<Object>) () -> {
          throw err;
        });
      }
    }
    return again;
  }

  // What was read of a body, then the failure that came or what is still
  // unread. Its source is closed once.
  private static final class HeldBody extends InputStream {
    private final Object source;
    private final AtomicBoolean closed = new AtomicBoolean();
    private InputStream ahead = InputStream.nullInputStream();
    private Exception failed;
    private boolean ended;

    HeldBody(Object source) {
      this.source = source;
    }

    void fill(long max) {
      ByteArrayOutputStream out = new ByteArrayOutputStream();
      byte[] chunk = new byte[8192];
      try {
        while (!this.ended && out.size() < max) {
          int n = next(this.source, chunk, chunk.length);
          this.ended = n < 0;
          out.write(chunk, 0, Math.max(0, n));
        }
      }
      catch (IOException | RuntimeException err) {
        this.failed = err;
      }
      this.ahead = new ByteArrayInputStream(out.toByteArray());
    }

    // On its own thread: a reader's close waits for the read it would end.
    void abandon() {
      Thread closing = new Thread(this::close);
      closing.setDaemon(true);
      closing.start();
    }

    @Override
    public int read() throws IOException {
      byte[] one = new byte[1];
      return read(one, 0, 1) < 0 ? -1 : one[0] & 0xff;
    }

    @Override
    public int read(byte[] into, int off, int len) throws IOException {
      int n = this.ahead.read(into, off, len);
      while (n < 0 && !this.ended) {
        if (this.failed instanceof IOException) {
          throw (IOException) this.failed;
        }
        if (this.failed != null) {
          throw (RuntimeException) this.failed;
        }
        fill(1);
        n = this.ahead.read(into, off, len);
      }
      return n;
    }

    @Override
    public void close() {
      if (this.closed.compareAndSet(false, true)) {
        cancel(this.source);
      }
    }
  }

  // An event stream where the model gives JSON. A list keeps its error: a
  // stream is no list of records.
  static boolean isEventAnswer(Context ctx, int status, Object headers) {
    return (ctx.op == null || !"list".equals(ctx.op.name))
        && !"raw".equals(Struct.getprop(Struct.getprop(ctx.point, "response"), "kind"))
        && Media.isEventStream(status, headers);
  }

  // An event stream's text as the record. JSON sent under this type is read as
  // JSON. A stream is read once, so its text comes first.
  private static void readEvents(Context ctx, Response response, Result result) {
    if (response.stream == null && response.jsonFunc != null) {
      try {
        result.body = response.jsonFunc.get();
      }
      catch (RuntimeException e) {
        if (!Response.isJsonFailure(e)) {
          result.err = Response.readError(ctx, response.status, response.headers, e);
          return;
        }
      }
    }
    if (result.body != null) {
      result.text = response.body instanceof String ? (String) response.body : null;
      return;
    }
    try {
      result.text = readText(ctx, response);
    }
    catch (SdkError e) {
      result.err = e;
      return;
    }
    Object json = Json.parseOrNull(Media.jsonText(result.text));
    result.body = json != null ? json
        : new LinkedHashMap<String, Object>(Map.of(Media.RAW_BODY, result.text));
  }

  // Whether the record is an event stream's text, which no response transform reads.
  static boolean isEventRecord(Context ctx) {
    return ctx.response != null && ctx.result.body instanceof Map
        && ((Map<?, ?>) ctx.result.body).get(Media.RAW_BODY) instanceof String
        && isEventAnswer(ctx, ctx.result.status, ctx.response.headers);
  }

  /** The whole body as text, within the bound. */
  public static String readText(Context ctx, Response response) {
    try {
      return new String(readBounded(ctx, response, Media.maxBuffer(ctx), "response_too_large", false),
          StandardCharsets.UTF_8);
    }
    catch (RuntimeException e) {
      throw Response.readError(ctx, response.status, response.headers, e);
    }
  }

  public static void cancel(Object body) {
    if (body instanceof Closeable) {
      try {
        ((Closeable) body).close();
      }
      catch (IOException e) {
        // Nothing more is read from it either way.
      }
    }
  }

  private static SdkError tooLarge(Context ctx, String code, long max, Long declared) {
    return ctx.makeError(code, "response: body " + (declared == null ? "is longer than"
        : "of " + declared + " bytes exceeds") + " " + Option.path("limit.buffer") + " ("
        + max + " bytes)");
  }

  // The whole body, refused past the bound: by its declared length before a
  // byte is read, else by the count as it arrives. A file's body (`file`) is
  // held to its declared length too, and a read that fails is a truncated
  // transfer.
  public static byte[] readBounded(Context ctx, Response response, long max, String code,
      boolean file) {
    Object body = response == null ? null : response.body;
    long stated = Transfer.headerInteger(response == null ? null : response.headers,
        "content-length");
    Long declared = stated < 0 ? null : Long.valueOf(stated);

    if (Transfer.UNFIT == stated || (declared != null && max < declared)) {
      cancel(body);
      throw tooLarge(ctx, code, max, declared);
    }

    ByteArrayOutputStream out = new ByteArrayOutputStream();
    if (body instanceof InputStream || body instanceof Reader) {
      byte[] chunk = new byte[8192];
      try {
        for (int n = read(ctx, body, chunk, file, out.size(), declared); 0 <= n;
            n = read(ctx, body, chunk, file, out.size(), declared)) {
          take(ctx, code, max, out, chunk, n);
          SdkError over = file ? Transfer.lengthFailure(ctx, out.size(), declared, false) : null;
          if (over != null) {
            throw over;
          }
        }
      }
      catch (IOException e) {
        throw new UncheckedIOException(e);
      }
      finally {
        cancel(body);
      }
    }
    else if (body != null) {
      byte[] bytes = Binary.isBytes(body) ? Binary.toBytes(body)
          : String.valueOf(body).getBytes(StandardCharsets.UTF_8);
      take(ctx, code, max, out, bytes, bytes.length);
    }
    SdkError shortOf = file ? Transfer.lengthFailure(ctx, out.size(), declared, true) : null;
    if (shortOf != null) {
      throw shortOf;
    }
    return out.toByteArray();
  }

  private static int read(Context ctx, Object body, byte[] chunk, boolean file, long count,
      Long declared) throws IOException {
    if (!file) {
      return next(body, chunk, chunk.length);
    }
    try {
      return next(body, chunk, chunk.length);
    }
    catch (IOException | RuntimeException err) {
      throw Transfer.bodyFailure(ctx, err, count, declared);
    }
  }

  // The next bytes of a body, `most` at a time, a text's in UTF-8 with no pair of
  // surrogates apart: -1 at its end.
  private static int next(Object body, byte[] chunk, int most) throws IOException {
    if (body instanceof InputStream) {
      return ((InputStream) body).read(chunk, 0, Math.min(most, chunk.length));
    }
    char[] text = new char[chunk.length / 3];
    int n = ((Reader) body).read(text, 0, text.length - 1);
    if (0 < n && Character.isHighSurrogate(text[n - 1])) {
      n += Math.max(0, ((Reader) body).read(text, n, 1));
    }
    byte[] bytes = new String(text, 0, Math.max(0, n)).getBytes(StandardCharsets.UTF_8);
    System.arraycopy(bytes, 0, chunk, 0, bytes.length);
    return n < 0 ? n : bytes.length;
  }

  private static void take(Context ctx, String code, long max, ByteArrayOutputStream out,
      byte[] chunk, int n) {
    if (max < (long) out.size() + n) {
      throw tooLarge(ctx, code, max, null);
    }
    out.write(chunk, 0, n);
  }
}
