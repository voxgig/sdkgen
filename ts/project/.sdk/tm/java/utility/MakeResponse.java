package JAVAPACKAGE.utility;

import java.util.function.Consumer;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;

@SuppressWarnings({"unchecked"})
final class MakeResponse {

  private MakeResponse() {}

  static Response makeResponse(Context ctx) {
    Object outResponse = ctx.out.get("response");
    if (outResponse instanceof Response) {
      return (Response) outResponse;
    }

    Utility utility = ctx.utility;
    Spec spec = ctx.spec;
    Result result = ctx.result;
    Response response = ctx.response;

    if (spec == null) {
      throw ctx.makeError("response_no_spec",
          "Expected context spec property to be defined.");
    }
    if (response == null) {
      throw ctx.makeError("response_no_response",
          "Expected context response property to be defined.");
    }
    if (result == null) {
      throw ctx.makeError("response_no_result",
          "Expected context result property to be defined.");
    }

    spec.step = "response";

    try {
      utility.resultBasic.apply(ctx);
      utility.resultHeaders.apply(ctx);
      utility.resultBody.apply(ctx);

      // GraphQL reports failures as a top-level `errors` array under HTTP 200,
      // so resultBasic's status check never sees them. Lift them here, before
      // the response transform tries to unwrap data that is not there.
      utility.graphqlErrors.apply(ctx);

      utility.transformResponse.apply(ctx);

      // A transfer that goes on from what this answer holds, such as a link.
      Object answered = ctx.ctrl.transfer == null ? null : ctx.ctrl.transfer.get("answered");
      if (result.err == null && answered instanceof Consumer) {
        ((Consumer<Context>) answered).accept(ctx);
      }
    }
    catch (RuntimeException err) {
      throw MakeRequest.abortError(ctx, err);
    }

    if (result.err == null) {
      result.ok = true;
    }

    if (ctx.ctrl.explain != null) {
      ctx.ctrl.explain.put("result", result);
    }

    return response;
  }
}
