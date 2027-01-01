package JAVAPACKAGE.utility;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.UnaryOperator;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.utility.struct.Struct;

public final class MakeFetchDef {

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
    refuseTextless(ctx, spec);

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

    Map<String, Object> transfer = Transfer.transferOf(ctx, null);
    if (transfer != null) {
      fetchdef.put("transfer", transfer);
    }

    // The core read, without the binary feature, asks for the bytes as stored.
    if (transfer != null && "read".equals(transfer.get("direction"))
        && !(transfer.get("receive") instanceof java.util.function.BiConsumer)) {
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

  // A value that the URL or a header has no text for is refused by the name its
  // call gives it. A GraphQL operation's parameters travel in its body.
  private static void refuseTextless(Context ctx, Spec spec) {
    if (!"graphql".equals(Struct.getprop(ctx.point, "kind"))) {
      refuse(ctx, spec.params, (name) -> Param.givenName(ctx, name, Param.alias(ctx.point, name)));
    }
    if (spec.query != null) {
      spec.query.forEach((wire, val) -> {
        Object arg = Param.queryArg(ctx.point, wire);
        String name = Struct.getprop(arg, "name") instanceof String text ? text : wire;
        refuse(ctx, Param.givenName(ctx, name, wire), val, "deepObject".equals(Struct.getprop(arg, "style")));
      });
    }
    for (String kind : List.of("header", "cookie")) {
      for (Param.CallArg arg : PrepareHeaders.carriedArgs(ctx, kind)) {
        refuse(ctx, arg.name(), arg.val(), false);
      }
    }
    refuse(ctx, PrepareHeaders.ownHeaders(ctx), UnaryOperator.identity());
    refuse(ctx, spec.headers, UnaryOperator.identity());
  }

  private static void refuse(Context ctx, Map<String, Object> held, UnaryOperator<String> given) {
    if (held != null) {
      held.forEach((name, val) -> refuse(ctx, given.apply(name), val, false));
    }
  }

  private static void refuse(Context ctx, String name, Object val, boolean deep) {
    String refusal = Plain.textless(val, name, deep);
    if (refusal != null) {
      // The error holds a copy of the headers, which one that holds itself would
      // never end.
      ctx.spec.headers = Helpers.toMapAny(Plain.plain(ctx.spec.headers));
      throw ctx.makeError("request_param_encode", refusal);
    }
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
  public static void planBody(Context ctx, BodyPlan plan, Map<String, Object> fetchdef) {
    planBody(ctx, plan, fetchdef, ctx.transfer);
  }

  public static void planBody(Context ctx, BodyPlan plan, Map<String, Object> fetchdef,
      Map<String, Object> transfer) {
    fetchdef.put("body", plan.open(ctx, transfer));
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
      fetchdef.put("reopen", (java.util.function.Supplier<java.io.InputStream>) () ->
          plan.open(ctx, transfer));
    }
  }
}
