package JAVAPACKAGE.utility.codec;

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
import JAVAPACKAGE.core.Schema;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.Binary;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Transfer;
import JAVAPACKAGE.utility.struct.Struct;

/** The bounded reader of a raw response body. */
@SuppressWarnings({"unchecked"})
public final class RawCodec {

  private static final long DEFAULT_MAX = 16777216L;

  private static final String RAW_BODY = "$body";

  private RawCodec() {}

  public static long maxBuffer(Context ctx) {
    Object[] given = {
        Option.option(ctx, Option.OPTION.get("limit.buffer")),
        Option.walk(Schema.optspec(), Option.path("limit.buffer")),
    };
    for (Object val : given) {
      if (val instanceof Number) {
        double n = ((Number) val).doubleValue();
        if (Double.isFinite(n) && 0 <= n) {
          return (long) n;
        }
      }
    }
    return DEFAULT_MAX;
  }

  private static void cancel(Object body) {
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
  // byte is read, else by the count as it arrives.
  public static byte[] readBounded(Context ctx, Response response, long max, String code) {
    return readBounded(ctx, response, max, code, false);
  }

  // A file's body (`file`) is held to its declared length too, and a read
  // that fails is a truncated transfer.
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

  // A raw success body: text into the record under `$body`, and as the result's
  // text; bytes only into a binary handle's read, never into the record.
  public static void readRaw(Context ctx) {
    Response response = ctx.response;
    Result result = ctx.result;
    Map<String, Object> transfer = ctx.ctrl == null ? null : ctx.ctrl.transfer;
    long max = maxBuffer(ctx);

    if (Boolean.TRUE.equals(Struct.getprop(Struct.getprop(ctx.point, "response"), "binary"))) {
      result.body = null;
      Object receive = transfer == null ? null : transfer.get("receive");
      if (receive instanceof java.util.function.BiConsumer) {
        ((java.util.function.BiConsumer<Context, Response>) receive).accept(ctx, response);
      }
      else if (transfer != null && "read".equals(transfer.get("direction"))) {
        // A file is a 200's body; any other answer is its status's error.
        int status = response == null ? -1 : response.status;
        if (200 != status) {
          cancel(response == null ? null : response.body);
          SdkError failed = ctx.makeError("request_status", "request: " + status + ": "
              + (response == null || response.statusText == null ? "" : response.statusText));
          failed.status = status;
          throw failed;
        }
        try {
          Transfer.answeredFile(ctx, response.headers, true);
        }
        catch (RuntimeException err) {
          cancel(response.body);
          throw err;
        }
        transfer.put("bytes", readBounded(ctx, response, max, "binary_too_large", true));
      }
      else {
        cancel(response == null ? null : response.body);
      }
      return;
    }

    byte[] bytes = readBounded(ctx, response, max, "response_too_large");
    String text = new String(bytes, StandardCharsets.UTF_8);
    Map<String, Object> body = new LinkedHashMap<>();
    body.put(RAW_BODY, text);
    result.body = body;
    result.text = text;
  }
}
