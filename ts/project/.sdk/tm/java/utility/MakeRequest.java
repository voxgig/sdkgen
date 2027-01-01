package JAVAPACKAGE.utility;

import java.util.LinkedHashMap;
import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;

@SuppressWarnings({"unchecked"})
final class MakeRequest {

  private MakeRequest() {}

  static Response makeRequest(Context ctx) {
    Object outRequest = ctx.out.get("request");
    if (outRequest instanceof Response) {
      return (Response) outRequest;
    }

    Spec spec = ctx.spec;
    Utility utility = ctx.utility;

    Response response = new Response(new LinkedHashMap<>());
    Result result = new Result(new LinkedHashMap<>());
    ctx.result = result;

    if (spec == null) {
      throw ctx.makeError("request_no_spec",
          "Expected context spec property to be defined.");
    }

    Map<String, Object> fetchdef;
    try {
      fetchdef = utility.makeFetchDef.apply(ctx);
    }
    catch (RuntimeException err) {
      response.err = err;
      ctx.response = response;
      spec.step = "postrequest";
      return response;
    }

    if (ctx.ctrl.explain != null) {
      // A copy without the transfer record, which holds what the transfer moved.
      Map<String, Object> explained = new LinkedHashMap<>(fetchdef);
      explained.remove("transfer");
      explained.remove("reopen");
      ctx.ctrl.explain.put("fetchdef", explained);
    }

    // What the transport is handed, for the hooks after this step.
    ctx.out.put("fetchdef", fetchdef);

    spec.step = "prerequest";

    Object url = fetchdef.get("url");
    Object fetched = null;
    RuntimeException fetchErr = null;
    try {
      if (ctx.ctrl.cancelled()) {
        throw ctx.makeError("request_aborted", "request aborted");
      }
      if (spec.body instanceof BodyPlan) {
        ((BodyPlan) spec.body).checkEmpty(ctx, (java.io.InputStream) fetchdef.get("body"),
            ctx.ctrl.signal);
      }
      fetched = utility.fetcher.fetch(ctx,
          url instanceof String ? (String) url : "", fetchdef);
    }
    catch (RuntimeException err) {
      fetchErr = err;
    }

    // A request that failed once its signal was done failed because of it,
    // whatever the transport threw for it.
    if (fetchErr != null && ctx.ctrl.cancelled()) {
      response.err = ctx.makeError("request_aborted", "request aborted");
    }
    else if (fetchErr != null) {
      response.err = fetchErr;
    }
    else if (fetched == null) {
      Map<String, Object> resmap = new LinkedHashMap<>();
      resmap.put("err", ctx.makeError("request_no_response", "response: undefined"));
      response = new Response(resmap);
    }
    else if (fetched instanceof Map) {
      Transfer.registerLocation(ctx, url, fetched);
      response = new Response((Map<String, Object>) fetched);
    }
    else {
      response.err = ctx.makeError("request_invalid_response", "response: invalid type");
    }

    // A source that failed while the transport read it says why; the
    // transport's own report names only itself.
    RuntimeException failure = spec.body instanceof BodyPlan ? ((BodyPlan) spec.body).failure : null;
    if (spec.body instanceof BodyPlan) {
      ((BodyPlan) spec.body).release();
    }
    if (failure != null && response.err != null) {
      response.err = failure;
    }

    spec.step = "postrequest";
    ctx.response = response;

    return response;
  }
}
