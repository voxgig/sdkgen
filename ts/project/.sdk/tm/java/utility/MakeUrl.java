package JAVAPACKAGE.utility;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.utility.struct.Struct;

public final class MakeUrl {

  private MakeUrl() {}

  private static final java.util.regex.Pattern PLACEHOLDER =
      java.util.regex.Pattern.compile("\\{[^{}/]+\\}");

  static String makeUrl(Context ctx) {
    Spec spec = ctx.spec;
    Result result = ctx.result;

    if (spec == null) {
      throw ctx.makeError("url_no_spec",
          "Expected context spec property to be defined.");
    }
    if (result == null) {
      throw ctx.makeError("url_no_result",
          "Expected context result property to be defined.");
    }

    // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
    String path = spec.path == null ? "" : spec.path;
    String route = partUrl(path)[0];
    String tail = path.substring(route.length());
    List<Object> joinParts = new ArrayList<>();
    joinParts.add(spec.base);
    joinParts.add(spec.prefix);
    joinParts.add(route);
    joinParts.add(spec.suffix);
    String url = Struct.join(joinParts, "/", true);
    if (spec.followed) {
      url = spec.base + "/" + route.replaceFirst(spec.base.isEmpty() ? "^/+" : "^/", "");
    }

    // A route ending in a slash keeps it, as defined or as passed to direct(), for
    // Django, and a host with no path takes /, or luasocket reads a query as the host.
    // A followed link keeps its own ending, whatever the route's.
    Object orig = spec.followed || ctx.point == null ? null : Struct.getprop(ctx.point, "orig", null);
    boolean slashed = (orig instanceof String && partUrl((String) orig)[0].endsWith("/")) ||
        route.endsWith("/");
    if (slashed && (spec.suffix == null || spec.suffix.isEmpty()) && !url.endsWith("/")) {
      url = url + "/";
    }
    int authority = url.indexOf("://");
    if (0 < authority && url.substring(authority + 3).chars().noneMatch(c -> 0 <= "/?#".indexOf(c))) {
      url = url + "/";
    }

    boolean handled = Param.throughHandle(ctx);
    Map<String, Object> resmatch = handled && ctx.match != null
        ? new LinkedHashMap<>(ctx.match) : new LinkedHashMap<>();

    // Sent with the request, never recorded as the entity's match.
    List<String> authquery = spec.authquery == null ? List.of() : spec.authquery;

    Map<String, Object> params = spec.params;
    for (List<Object> item : Struct.items(params)) {
      String key = item.get(0) instanceof String ? (String) item.get(0) : "";
      Object val = item.get(1);
      List<Object> sent = simpleItems(val);
      if (!sent.isEmpty()) {
        // A whole . or .. in the route is a dot segment, which moves the request to another one.
        String text = sent.stream().map(MakeUrl::escText).collect(Collectors.joining(","));
        if (url.contains("{" + key + "}") && (".".equals(text) || "..".equals(text))) {
          throw ctx.makeError("url_param_invalid",
              "URL path parameter " + key + " cannot be \"" + text + "\".");
        }
        String placeholder = "\\{" + Struct.escre(key) + "\\}";
        String fill = java.util.regex.Matcher.quoteReplacement(text);
        url = url.replaceAll(placeholder, fill);
        tail = tail.replaceAll(placeholder, fill);
        resmatch.put(key, val);
      }
    }

    // A placeholder left in the route would send the request to the wrong route.
    // The base's own placeholders are server variables, resolved with the options.
    String base = null == spec.base ? "" : spec.base.replaceAll("/+$", "");
    String filled = (url.startsWith(base) ? url.substring(base.length()) : url) + tail;
    List<String> unfilled = new ArrayList<>();
    java.util.regex.Matcher found = PLACEHOLDER.matcher(filled);
    while (found.find()) {
      unfilled.add(found.group());
    }
    if (!unfilled.isEmpty()) {
      throw ctx.makeError("url_param_missing",
          "URL path has no value for " + String.join(", ", unfilled) + ".");
    }

    // Append query string from spec.query.
    String[] parts = partUrl(tail);
    String own = parts[1];
    url += own;
    String qsep = own.isEmpty() ? "?" : own.endsWith("?") || own.endsWith("&") ? "" : "&";
    for (List<Object> item : Struct.items(spec.query)) {
      String key = item.get(0) instanceof String ? (String) item.get(0) : "";
      Object val = item.get(1);
      if (val != null) {
        for (String pair : queryPairs(ctx, key, val)) {
          url += qsep + pair;
          qsep = "&";
        }
        if (!handled && !authquery.contains(key)) {
          resmatch.put(key, val);
        }
      }
    }

    result.resmatch = resmatch;

    return url + parts[2];
  }

  /** A URL's or a path's route, its query with the ?, and its fragment with the #. */
  public static String[] partUrl(String url) {
    int hash = (url + "#").indexOf('#');
    int query = (url.substring(0, hash) + "?").indexOf('?');
    return new String[] { url.substring(0, query), url.substring(query, hash), url.substring(hash) };
  }

  private static final Map<String, String> QUERY_DELIMITER =
      Map.of("spaceDelimited", "%20", "pipeDelimited", "%7C", "tabDelimited", "%09");

  // The simple style of a path or a header: a list's items, or a map's names and values in turn.
  static List<Object> simpleItems(Object val) {
    List<Object> items = new ArrayList<>();
    if (val instanceof Map<?, ?>) {
      Struct.items(val).stream().filter((pair) -> pair.get(1) != null).forEach(items::addAll);
    }
    else {
      items.addAll(val instanceof List<?> list ? list : Arrays.asList(val));
    }
    items.removeIf((item) -> item == null);
    return items;
  }

  private static String escText(Object val) {
    return val == null ? "" : Struct.escurl(Plain.wireText(val));
  }

  // A query value as its parameter's style and explode send it, where OpenAPI's
  // default is form and exploded. An empty list or map sends nothing.
  private static List<String> queryPairs(Context ctx, String key, Object val) {
    boolean isList = Struct.islist(val);
    boolean isMap = Struct.ismap(val);
    List<String> pairs = new ArrayList<>();
    if (!isList && !isMap) {
      pairs.add(escText(key) + "=" + escText(val));
      return pairs;
    }
    // A name that a followed link repeats goes out as the link has it.
    Object arg = ctx.spec.followed ? null : Param.queryArg(ctx.point, key);
    Object style = Struct.getprop(arg, "style");
    String styleName = style instanceof String ? (String) style : "form";
    Object flag = Struct.getprop(arg, "explode");
    boolean explode = flag instanceof Boolean ? (Boolean) flag : "form".equals(styleName);
    if ("deepObject".equals(styleName)) {
      List<Map.Entry<String, Object>> held = new ArrayList<>();
      if (isList) {
        held.addAll(Binary.deepPairs(key, val));
      } else {
        Struct.items(val).forEach((item) ->
            held.addAll(Binary.deepPairs(key + "[" + item.get(0) + "]", deepHeld(item.get(1)))));
      }
      held.forEach((pair) -> pairs.add(escText(pair.getKey()) + "=" + escText(pair.getValue())));
      return pairs;
    }
    List<String> parts = new ArrayList<>();
    for (List<Object> item : Struct.items(val)) {
      String k = item.get(0) instanceof String ? (String) item.get(0) : "";
      Object v = item.get(1);
      if (explode) {
        pairs.add(escText(isList ? key : k) + "=" + escText(v));
      } else if (isList) {
        parts.add(escText(v));
      } else {
        parts.add(escText(k));
        parts.add(escText(v));
      }
    }
    if (!parts.isEmpty()) {
      pairs.add(escText(key) + "=" + String.join(QUERY_DELIMITER.getOrDefault(styleName, ","), parts));
    }
    return pairs;
  }

  // What a name of a deepObject's map holds: a list of plain values is one text,
  // with commas, and a null an empty one.
  private static Object deepHeld(Object val) {
    if (val == null || !Plain.isFlat(val)) {
      return val == null ? "" : val;
    }
    List<Object> items = simpleItems(val);
    return items.isEmpty() ? null : items.stream().map(Plain::wireText).collect(Collectors.joining(","));
  }
}
