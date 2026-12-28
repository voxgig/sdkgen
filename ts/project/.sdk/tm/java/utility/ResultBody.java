package JAVAPACKAGE.utility;

import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.Reader;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.struct.Struct;

/** The reader of a response's body, whole within a bound. */
public final class ResultBody {

  static final int ERROR_BODY_MAX = 65536;

  private ResultBody() {}

  // An error answer's body, given as a stream, read to a bound: the rest is let go.
  private static void boundedError(Response response) {
    Object stream = response.stream != null ? response.stream : response.body;
    if (!(stream instanceof java.io.InputStream)) {
      return;
    }
    String text;
    try (java.io.InputStream in = (java.io.InputStream) stream) {
      text = new String(in.readNBytes(ERROR_BODY_MAX), java.nio.charset.StandardCharsets.UTF_8);
    }
    catch (java.io.IOException e) {
      text = "";
    }
    response.stream = null;
    response.body = text;
    Object parsed = null;
    if (!text.isBlank()) {
      try {
        parsed = Json.parse(Media.jsonText(text));
      }
      catch (RuntimeException e) {
        parsed = null;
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
      if (response != null && raw instanceof Utility.RawFn
          && "raw".equals(Struct.getprop(Struct.getprop(ctx.point, "response"), "kind"))
          && result.err == null && response.err == null && result.status < 400) {
        ((Utility.RawFn) raw).read(ctx);
        return result;
      }
      if (response != null && 400 <= result.status
          && Boolean.TRUE.equals(Struct.getprop(Struct.getprop(ctx.point, "response"), "binary"))) {
        boundedError(response);
      }
      if (response != null && response.body != null && result.err == null
          && isEventAnswer(ctx, result.status, response.headers)) {
        readEvents(ctx, response, result);
        return result;
      }
      if (response != null && response.jsonFunc != null
          && (response.body != null || response.jsonOnly)) {
        result.body = response.jsonFunc.get();
      }
      else if (response != null && result.err != null) {
        Fetcher.release(response);
      }
      if (response != null && response.body instanceof String) {
        result.text = (String) response.body;
      }
      if (response != null && response.unreadable) {
        Object sent = ctx.spec == null ? null : ctx.spec.headers;
        result.err = Response.unreadableBody(ctx, result.status, result.headers, response.body,
            sent, result.err);
      }
    }

    return result;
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
        result.body = null;
      }
    }
    if (result.body != null) {
      result.text = response.body instanceof String ? (String) response.body : null;
      return;
    }
    try {
      result.text = readText(ctx, response);
    }
    catch (SdkError refused) {
      result.err = refused;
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
    return new String(readBounded(ctx, response, Media.maxBuffer(ctx), "response_too_large", false),
        StandardCharsets.UTF_8);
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
      InputStream in = body instanceof InputStream ? (InputStream) body : null;
      try {
        if (in != null) {
          byte[] chunk = new byte[8192];
          for (int n = read(ctx, in, chunk, file, out.size(), declared); 0 <= n;
              n = read(ctx, in, chunk, file, out.size(), declared)) {
            take(ctx, code, max, out, chunk, n);
            SdkError over = file ? Transfer.lengthFailure(ctx, out.size(), declared, false) : null;
            if (over != null) {
              throw over;
            }
          }
        }
        else {
          char[] chunk = new char[8192];
          Reader reader = (Reader) body;
          for (int n = reader.read(chunk); 0 <= n; n = reader.read(chunk)) {
            byte[] bytes = new String(chunk, 0, n).getBytes(StandardCharsets.UTF_8);
            take(ctx, code, max, out, bytes, bytes.length);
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

  private static int read(Context ctx, InputStream in, byte[] chunk, boolean file, long count,
      Long declared) throws IOException {
    if (!file) {
      return in.read(chunk);
    }
    try {
      return in.read(chunk);
    }
    catch (IOException | RuntimeException err) {
      throw Transfer.bodyFailure(ctx, err, count, declared);
    }
  }

  private static void take(Context ctx, String code, long max, ByteArrayOutputStream out,
      byte[] chunk, int n) {
    if (max < (long) out.size() + n) {
      throw tooLarge(ctx, code, max, null);
    }
    out.write(chunk, 0, n);
  }
}
