package JAVAPACKAGE.utility;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Spec;

final class MakeFetchDef {

  private MakeFetchDef() {}

  static Map<String, Object> makeFetchDef(Context ctx) {
    Spec spec = ctx.spec;
    if (spec == null) {
      throw ctx.makeError("fetchdef_no_spec",
          "Expected context spec property to be defined.");
    }

    if (ctx.result == null) {
      ctx.result = new Result(new LinkedHashMap<>());
    }

    spec.step = "prepare";

    // A hook may have set these.
    spec.params = Helpers.toMapAny(Plain.plain(spec.params));
    spec.query = Helpers.toMapAny(Plain.plain(spec.query));

    String url = ctx.utility.makeUrl.apply(ctx);

    spec.url = url;
    dropUnusedType(ctx, spec);

    Map<String, Object> fetchdef = new LinkedHashMap<>();
    fetchdef.put("url", url);
    fetchdef.put("method", spec.method);
    fetchdef.put("headers", spec.headers);
    if (ctx.ctrl != null && ctx.ctrl.signal != null) {
      fetchdef.put("signal", ctx.ctrl.signal);
    }

    if (ctx.transfer != null) {
      fetchdef.put("transfer", ctx.transfer);
    }

    // The core read, without the binary feature, asks for the bytes as stored.
    if (ctx.transfer != null && "read".equals(ctx.transfer.get("direction"))
        && !(ctx.transfer.get("receive") instanceof java.util.function.BiConsumer)) {
      Map<String, Object> headers = new LinkedHashMap<>();
      if (fetchdef.get("headers") instanceof Map) {
        for (Map.Entry<?, ?> h : ((Map<?, ?>) fetchdef.get("headers")).entrySet()) {
          if (!"accept-encoding".equalsIgnoreCase(String.valueOf(h.getKey()))) {
            headers.put(String.valueOf(h.getKey()), h.getValue());
          }
        }
      }
      headers.put("accept-encoding", "identity");
      fetchdef.put("headers", headers);
    }

    if (spec.body instanceof BodyPlan) {
      BodyPlan plan = (BodyPlan) spec.body;
      if (plan.spent()) {
        throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one "
            + "has been: build a new one to send it again.");
      }
      planBody(ctx, plan, fetchdef);
    }
    else if (spec.body != null) {
      try {
        fetchdef.put("body", Media.requestBody(ctx.point, spec.body));
      }
      catch (IllegalArgumentException err) {
        // The error holds a copy of the body, which one that holds itself would never end.
        spec.body = Plain.bodyForm(spec.body);
        throw ctx.makeError("request_body_encode", err.getMessage());
      }
    }

    return fetchdef;
  }

  // A server may refuse a content type without a body. None does for a GET or a
  // HEAD, which keep the client's, and a call that passes a type itself keeps it.
  private static void dropUnusedType(Context ctx, Spec spec) {
    boolean bare = spec.body == null && !"GET".equals(spec.method) && !"HEAD".equals(spec.method);
    if (bare && spec.headers != null
        && !PrepareHeaders.ownNames(ctx).contains(PrepareHeaders.placed("header", "content-type"))) {
      PrepareHeaders.dropHeaders(spec.headers, List.of("content-type"));
    }
  }

  // A body streamed from its sources: sized where every part is, and opened
  // again for another attempt only where every source can be read again.
  private static void planBody(Context ctx, BodyPlan plan, Map<String, Object> fetchdef) {
    fetchdef.put("body", plan.open(ctx));
    Map<String, Object> headers = new LinkedHashMap<>();
    if (fetchdef.get("headers") instanceof Map) {
      for (Map.Entry<?, ?> h : ((Map<?, ?>) fetchdef.get("headers")).entrySet()) {
        if (!"content-length".equalsIgnoreCase(String.valueOf(h.getKey()))) {
          headers.put(String.valueOf(h.getKey()), h.getValue());
        }
      }
    }
    long size = plan.size();
    if (0 <= size) {
      headers.put("content-length", String.valueOf(size));
    }
    fetchdef.put("headers", headers);
    if (plan.replayable()) {
      fetchdef.put("reopen", (java.util.function.Supplier<java.io.InputStream>) () -> plan.open(ctx));
    }
  }
}
