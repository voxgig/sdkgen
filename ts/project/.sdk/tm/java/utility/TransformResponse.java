package JAVAPACKAGE.utility;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.utility.struct.Struct;

final class TransformResponse {

  private TransformResponse() {}

  private static final Pattern FORM_PATH = Pattern.compile("`([^`$.]+(?:\\.[^`$.]+)*)`");

  // The path of a transform that is one plain path, else null: it reads a value
  // and shapes none, so its reader takes the value as it stands.
  static String formPath(Object form) {
    Matcher ref = form instanceof String text ? FORM_PATH.matcher(text) : null;
    return ref != null && ref.matches() ? ref.group(1) : null;
  }

  static Object transformResponse(Context ctx) {
    Result result = ctx.result;

    if (ctx.spec != null) {
      ctx.spec.step = "resform";
    }

    if (result == null || !result.ok) {
      return null;
    }

    if (ResultBody.isEventRecord(ctx)) {
      result.resdata = result.body;
      return result.resdata;
    }

    Map<String, Object> transform =
        Helpers.toMapAny(Struct.getprop(ctx.point, "transform"));
    if (transform == null) {
      return null;
    }

    Object resform = Struct.getprop(transform, "res", null);
    if (resform == null) {
      return null;
    }

    Map<String, Object> data = new LinkedHashMap<>();
    data.put("ok", result.ok);
    data.put("status", result.status);
    data.put("statusText", result.statusText);
    data.put("headers", result.headers);
    data.put("body", result.body);
    data.put("err", result.err);
    data.put("resdata", result.resdata);
    data.put("resmatch", result.resmatch);

    String path = formPath(resform);
    Object resdata = path == null ? Struct.transform(data, resform) : Struct.getpath(data, path);
    // A reference that resolves to nothing gives struct's UNDEF, which is
    // not null: an update would take it for data.
    if (resdata == Struct.UNDEF) {
      resdata = null;
    }

    result.resdata = resdata;
    return resdata;
  }
}
