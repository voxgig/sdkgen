package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;

final class ResultBasic {

  private ResultBasic() {}

  static Result resultBasic(Context ctx) {
    Response response = ctx.response;
    Result result = ctx.result;

    if (result != null && response != null) {
      result.status = response.status;
      result.statusText = response.statusText;

      if (result.status >= 400) {
        String msg = "request: " + result.status + ": " + result.statusText
            + credentialHint(ctx, result.status);
        if (result.err != null) {
          String prevmsg = result.err.getMessage();
          result.err = ctx.makeError("request_status", prevmsg + ": " + msg);
        }
        else {
          result.err = ctx.makeError("request_status", msg);
        }
      }
      else if (response.err != null) {
        result.err = response.err;
      }
    }

    return result;
  }

  // A 401 or 403 to a request the auth step marked as sent without a
  // credential says so, and names the options that set one. No mark, no hint.
  static String credentialHint(Context ctx, int status) {
    Object marked = null == ctx.out ? null : ctx.out.get("credential");
    Map<?, ?> mark = marked instanceof Map ? (Map<?, ?>) marked : Map.of();
    List<?> needs = mark.get("needs") instanceof List ? (List<?>) mark.get("needs") : List.of();
    if ((401 != status && 403 != status) || !Boolean.FALSE.equals(mark.get("sent")) || needs.isEmpty()) {
      return "";
    }
    List<String> names = new ArrayList<>();
    for (Object name : needs) {
      names.add(String.valueOf(name));
    }
    return ": no credential was sent: " + (Boolean.TRUE.equals(mark.get("off"))
        ? "auth is switched off for this client"
        : "set the " + String.join(" and ", names) + " option" + (1 < needs.size() ? "s" : "") + " to send one");
  }
}
