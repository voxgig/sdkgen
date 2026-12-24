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
  // credential names the options the set takes that the client has not set,
  // and the feature it needed that is off, or says auth is switched off. No
  // mark, no hint.
  static String credentialHint(Context ctx, int status) {
    Object marked = null == ctx.out ? null : ctx.out.get("credential");
    Map<?, ?> mark = marked instanceof Map ? (Map<?, ?>) marked : Map.of();
    List<?> needs = mark.get("needs") instanceof List ? (List<?>) mark.get("needs") : List.of();
    List<?> unset = mark.get("unset") instanceof List ? (List<?>) mark.get("unset") : List.of();
    if ((401 != status && 403 != status) || !Boolean.FALSE.equals(mark.get("sent")) || needs.isEmpty()) {
      return "";
    }
    if (Boolean.TRUE.equals(mark.get("off"))) {
      return ": auth is switched off for this client";
    }
    List<String> names = new ArrayList<>();
    for (Object name : unset) {
      names.add(String.valueOf(name));
    }
    int last = names.size() - 1;
    String named = 1 < last
        ? String.join(", ", names.subList(0, last)) + " and " + names.get(last)
        : String.join(" and ", names);
    List<String> missing = new ArrayList<>();
    if (!names.isEmpty()) {
      missing.add("the " + named + (1 < names.size() ? " options are" : " option is") + " not set");
    }
    if (mark.get("feature") instanceof String feature) {
      missing.add("the " + feature + " feature is not active");
    }
    return missing.isEmpty() ? "" : ": " + String.join(1 < names.size() ? ", and " : " and ", missing);
  }
}
