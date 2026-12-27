package JAVAPACKAGE.utility;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.struct.Struct;

final class ResultBody {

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
        parsed = Json.parse(text);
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
      if (response != null && response.jsonFunc != null && response.body != null) {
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
}
