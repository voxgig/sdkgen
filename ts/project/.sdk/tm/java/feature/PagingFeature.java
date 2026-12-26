package JAVAPACKAGE.feature;

import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.struct.Struct;

// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals — a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) — and records them on `ctx.result.paging` and `ctrl.paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`), the page size (`limit`) and the start page
// (`startPage`, default 1) are configurable.
@SuppressWarnings({"unchecked"})
public class PagingFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Activity tracking (mirrors the ts client._paging record).
  private final Object lock = new Object();
  public Map<String, Object> last;

  private static final Pattern LINK_NEXT_RE =
      Pattern.compile("<([^>]+)>\\s*;\\s*rel=\"?next\"?", Pattern.CASE_INSENSITIVE);

  public PagingFeature() {
    super("paging", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.active = FeatureOptions.foptBool(options, "active", false);
  }

  @Override
  public void preRequest(Context ctx) {
    if (!this.active || !isList(ctx)) {
      return;
    }
    Spec spec = ctx.spec;
    if (spec == null) {
      return;
    }
    if (spec.query == null) {
      spec.query = new LinkedHashMap<>();
    }

    String pageParam = FeatureOptions.foptStr(this.options, "pageParam", "page");
    String limitParam = FeatureOptions.foptStr(this.options, "limitParam", "limit");
    String cursorParam = FeatureOptions.foptStr(this.options, "cursorParam", "cursor");

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    Map<String, Object> paging = ctx.ctrl == null ? null : ctx.ctrl.paging;
    if (paging == null) {
      paging = new LinkedHashMap<>();
    }

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if ("graphql".equals(Struct.getprop(ctx.point, "kind", null))) {
      graphqlPreRequest(ctx, paging);
      return;
    }

    Object cursor = paging.get("cursor");
    if (cursor != null) {
      place(ctx, cursorParam).put(cursorParam, cursor);
    }
    else if (paging.get("next") instanceof String
        && !foreign((String) paging.get("next"), spec.base)) {
      follow(spec, (String) paging.get("next"));
    }
    else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      Object page = paging.get("nextPage");
      if (page == null) {
        page = paging.get("page");
      }
      if (page == null && !byCursor(ctx.point, cursorParam, pageParam)) {
        page = FeatureOptions.foptInt(this.options, "startPage", 1);
      }
      fill(ctx, pageParam, page);
    }

    if (this.options.get("limit") != null) {
      fill(ctx, limitParam, FeatureOptions.foptInt(this.options, "limit", 0));
    }
  }

  // Relay pagination: the cursor is the `after` variable (or whatever the
  // model named it), and the page size is `first`.
  @SuppressWarnings("unchecked")
  private void graphqlPreRequest(Context ctx, Map<String, Object> paging) {
    if (!(ctx.spec.body instanceof Map)) {
      return;
    }
    Map<String, Object> body = (Map<String, Object>) ctx.spec.body;

    Object varsval = body.get("variables");
    Map<String, Object> variables;
    if (varsval instanceof Map) {
      variables = (Map<String, Object>) varsval;
    }
    else {
      variables = new LinkedHashMap<>();
      body.put("variables", variables);
    }

    String afterVar = FeatureOptions.foptStr(this.options, "afterVar", "after");
    String firstVar = FeatureOptions.foptStr(this.options, "firstVar", "first");

    // Only bind variables the operation actually declares, or the server
    // rejects the document.
    Set<String> declared = new LinkedHashSet<>();
    Object varlist = Struct.getpath(ctx.point, List.of("graphql", "vars"));
    if (varlist instanceof List) {
      for (Object v : (List<Object>) varlist) {
        Object name = Struct.getprop(v, "name", null);
        if (name instanceof String) {
          declared.add((String) name);
        }
      }
    }

    if (paging.get("cursor") != null && declared.contains(afterVar)) {
      variables.put(afterVar, paging.get("cursor"));
    }

    if (this.options.get("limit") != null && variables.get(firstVar) == null
        && declared.contains(firstVar)) {
      variables.put(firstVar, FeatureOptions.foptInt(this.options, "limit", 0));
    }
  }

  @Override
  public void preResult(Context ctx) {
    if (!this.active || !isList(ctx)) {
      return;
    }
    Result result = ctx.result;
    if (result == null) {
      return;
    }

    Map<String, Object> headers = result.headers;
    Object body = result.body;

    // The parts of a page the model finds in the answer. Each is read at its
    // path alone, and the others under their usual names in the body.
    Map<String, Object> form = form(ctx.point);

    Map<String, Object> paging = new LinkedHashMap<>();
    paging.put("hasMore", false);
    headerNum(headers, "x-page", paging, "page");
    num(at(result, form.get("total")), paging, "totalCount");
    headerNum(headers, "x-total-count", paging, "totalCount");
    headerNum(headers, "x-next-page", paging, "nextPage");

    // Link: <...>; rel="next"
    Object link = FeatureOptions.fheaderGet(headers, "link");
    if (link instanceof String) {
      Matcher m = LINK_NEXT_RE.matcher((String) link);
      if (m.find()) {
        paging.put("next", m.group(1));
      }
    }

    // Set when the response states hasMore outright, rather than leaving it
    // to be inferred from the presence of a cursor.
    boolean explicitMore = false;

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    Object page = Struct.getpath(ctx.point, List.of("graphql", "page"));
    if (page instanceof Map && body instanceof Map) {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      Object connpath = Struct.getprop(page, "connpath", null);
      Object conn = body;
      if (connpath instanceof String && !"".equals(connpath)) {
        Object sub = Struct.getpath(body, connpath);
        if (sub != null) {
          conn = sub;
        }
      }

      Object cursorpath = Struct.getprop(page, "cursor", null);
      if (cursorpath instanceof String && !"".equals(cursorpath)) {
        Object cursor = Struct.getpath(conn, cursorpath);
        if (cursor != null) {
          paging.put("cursor", cursor);
        }
      }

      Object morepath = Struct.getprop(page, "more", null);
      if (morepath instanceof String && !"".equals(morepath)) {
        Object more = Struct.getpath(conn, morepath);
        if (more instanceof Boolean) {
          paging.put("hasMore", more);
          explicitMore = true;
        }
      }
    }

    String mode = FeatureOptions.foptStr(this.options, "next", "auto");
    Object next = mark(at(result, form.get("next")));
    if (next != null) {
      paging.put(isLink(next, mode) ? "next" : "cursor", next);
    }
    if (form.get("cursor") != null) {
      paging.remove("cursor");
      Object cursor = mark(at(result, form.get("cursor")));
      if (cursor != null) {
        paging.put("cursor", cursor);
      }
    }
    if (at(result, form.get("more")) instanceof Boolean more) {
      paging.put("hasMore", more);
      explicitMore = true;
    }

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if (body instanceof Map) {
      Map<String, Object> bm = (Map<String, Object>) body;
      if (form.get("next") == null && bm.get("next") != null) {
        if (isLink(bm.get("next"), mode)) {
          paging.putIfAbsent("next", bm.get("next"));
        }
        else if (form.get("cursor") == null) {
          paging.put("cursor", bm.get("next"));
        }
      }
      if (form.get("cursor") == null) {
        for (String name : List.of("next_cursor", "cursor", "nextCursor")) {
          if (bm.get(name) != null) {
            paging.put("cursor", bm.get(name));
          }
        }
      }
      if (paging.get("nextPage") == null) {
        Object np = bm.get("nextPage");
        if (np == null) {
          np = bm.get("next_page");
        }
        if (np instanceof Number) {
          paging.put("nextPage", ((Number) np).intValue());
        }
        else if (np instanceof String) {
          paging.put("nextPage", np);
        }
      }
      for (String name : List.of("has_more", "hasMore")) {
        if (form.get("more") == null && bm.get(name) instanceof Boolean) {
          paging.put("hasMore", bm.get(name));
          explicitMore = true;
        }
      }
    }

    // A link to another origin is recorded, never followed, and ends the walk.
    Object given = ctx.spec != null ? ctx.spec.base : Option.option(ctx, Option.OPTION.get("base"));
    String base = given instanceof String ? (String) given : "";
    if (paging.get("next") instanceof String && ctx.spec != null) {
      paging.put("next", resolve((String) paging.get("next"), ctx.spec.url));
    }
    if (paging.get("next") instanceof String && foreign((String) paging.get("next"), base)) {
      paging.put("foreign", paging.remove("next"));
    }

    // Cursor presence only INFERS another page. When the server stated the
    // answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
    // that wins: a final page normally carries both an end cursor and
    // hasNextPage false, and inferring from the cursor there would send the
    // caller back for a page that does not exist, forever.
    if (!explicitMore && !Boolean.TRUE.equals(paging.get("hasMore"))
        && (paging.get("next") != null || paging.get("cursor") != null
            || paging.get("nextPage") != null)) {
      paging.put("hasMore", true);
    }

    if (paging.get("foreign") != null && paging.get("cursor") == null
        && paging.get("nextPage") == null) {
      paging.put("hasMore", false);
    }

    result.paging = paging;
    synchronized (this.lock) {
      this.last = paging;
    }

    if (ctx.ctrl != null) {
      // The Context shares the caller's paging map by reference, so refill
      // it in place; an immutable map falls back to replacing the reference.
      Map<String, Object> shared = ctx.ctrl.paging;
      if (shared == null) {
        ctx.ctrl.paging = paging;
      }
      else {
        try {
          shared.clear();
          shared.putAll(paging);
        }
        catch (UnsupportedOperationException e) {
          ctx.ctrl.paging = paging;
        }
      }
    }
  }

  // Where the model says a list on this point puts the parts of a page.
  static Map<String, Object> form(Map<String, Object> point) {
    Object form = Struct.getpath(point, List.of("transform", "page"));
    return form instanceof Map ? (Map<String, Object>) form : Map.of();
  }

  // What the answer holds at a path the model writes between backticks.
  static Object at(Result result, Object path) {
    if (!(path instanceof String)) {
      return null;
    }
    Map<String, Object> answer = new LinkedHashMap<>();
    answer.put("headers", result.headers);
    answer.put("body", result.body);
    return Struct.getpath(answer, ((String) path).replace("`", ""));
  }

  // A cursor or a link is text or a number. An empty text is none, as a last
  // page's cursor often is.
  static Object mark(Object val) {
    return val instanceof Number || (val instanceof String && !"".equals(val)) ? val : null;
  }

  // Where a name travels: in the body where the route's body declares it,
  // else in the query.
  static Map<String, Object> place(Context ctx, String name) {
    Spec spec = ctx.spec;
    if (!inBody(ctx.point, name)) {
      return spec.query;
    }
    if (spec.body == null) {
      spec.body = new LinkedHashMap<String, Object>();
    }
    return spec.body instanceof Map ? (Map<String, Object>) spec.body : spec.query;
  }

  static void fill(Context ctx, String name, Object val) {
    Map<String, Object> place = place(ctx, name);
    if (val != null && place.get(name) == null) {
      place.put(name, val);
    }
  }

  static boolean inBody(Map<String, Object> point, String name) {
    return Struct.getprop(point, "fields", null) instanceof List<?> fields && fields.contains(name);
  }

  static boolean declares(Map<String, Object> point, String name) {
    if (Struct.getpath(point, List.of("args", "query")) instanceof List<?> query) {
      for (Object arg : query) {
        if (name.equals(Struct.getprop(arg, "name", null))
            || name.equals(Struct.getprop(arg, "orig", null))) {
          return true;
        }
      }
    }
    return inBody(point, name);
  }

  // A route that takes or answers a cursor and declares no page number starts
  // without one, since its server may refuse a parameter it does not declare.
  static boolean byCursor(Map<String, Object> point, String cursorParam, String pageParam) {
    return !declares(point, pageParam)
        && (form(point).get("cursor") != null || declares(point, cursorParam));
  }

  private static final Pattern ORIGIN =
      Pattern.compile("^[a-z][a-z0-9+.-]*://[^/?#]*", Pattern.CASE_INSENSITIVE);

  // Under the `next` option's default, a URL or an absolute path is a link
  // and anything else a cursor; `cursor` and `url` pin the reading.
  static boolean isLink(Object next, String mode) {
    if (!(next instanceof String)) {
      return false;
    }
    return "url".equals(mode) || (!"cursor".equals(mode)
        && (ORIGIN.matcher((String) next).find() || ((String) next).startsWith("/")));
  }

  static String origin(String text) {
    Matcher m = ORIGIN.matcher(text == null ? "" : text);
    return m.find() ? m.group().toLowerCase(java.util.Locale.ROOT) : "";
  }

  static boolean foreign(String link, String base) {
    String origin = origin(link);
    return !origin.isEmpty() && !origin.equals(origin(base));
  }

  private static final Pattern SCHEME =
      Pattern.compile("^[a-z][a-z0-9+.-]*:", Pattern.CASE_INSENSITIVE);

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link, by hand: java.net.URI resolves a query-only reference
  // by RFC 2396 and drops the last path segment. A link on that URL's origin
  // comes back as its path and query; an absolute link is left as it is.
  static String resolve(String link, String url) {
    if (url == null || url.isEmpty() || SCHEME.matcher(link).find()) {
      return link;
    }
    link = link.split("#", 2)[0];
    Matcher om = ORIGIN.matcher(url);
    String origin = om.find() ? om.group() : "";
    if (link.startsWith("//")) {
      return origin.isEmpty() ? link : origin.split(":", 2)[0] + ":" + link;
    }
    String[] from = url.substring(origin.length()).split("#", 2)[0].split("\\?", 2);
    String[] ref = link.split("\\?", 2);
    String path;
    String query;
    if (ref[0].isEmpty()) {
      path = from[0];
      query = link.contains("?") ? (ref.length > 1 ? ref[1] : "") : (from.length > 1 ? from[1] : null);
    } else {
      query = link.contains("?") ? (ref.length > 1 ? ref[1] : "") : null;
      String merged = ref[0];
      if (!merged.startsWith("/")) {
        int k = from[0].lastIndexOf('/');
        merged = (k < 0 ? "" : from[0].substring(0, k + 1)) + merged;
      }
      path = removeDots(merged);
    }
    if (!path.startsWith("/")) {
      path = "/" + path;
    }
    return query == null ? path : path + "?" + query;
  }

  // RFC 3986 section 5.2.4.
  static String removeDots(String path) {
    boolean abs = path.startsWith("/");
    String[] segs = path.split("/", -1);
    java.util.ArrayList<String> out = new java.util.ArrayList<>();
    for (int i = abs ? 1 : 0; i < segs.length; i++) {
      String seg = segs[i];
      if (".".equals(seg) || "..".equals(seg)) {
        if ("..".equals(seg) && !out.isEmpty()) {
          out.remove(out.size() - 1);
        }
        if (i == segs.length - 1) {
          out.add("");
        }
      } else {
        out.add(seg);
      }
    }
    return (abs ? "/" : "") + String.join("/", out);
  }

  // The request goes to the link's path and query, on the SDK's own origin.
  static void follow(Spec spec, String next) {
    String rest = ORIGIN.matcher(next).replaceFirst("");
    int hash = rest.indexOf('#');
    if (hash >= 0) {
      rest = rest.substring(0, hash);
    }
    int mark = rest.indexOf('?');
    String path = mark < 0 ? rest : rest.substring(0, mark);
    String rawquery = mark < 0 ? "" : rest.substring(mark + 1);

    Map<String, Object> query = new LinkedHashMap<>();
    for (String pair : rawquery.split("&")) {
      if (pair.isEmpty()) {
        continue;
      }
      int eq = pair.indexOf('=');
      String key = eq < 0 ? pair : pair.substring(0, eq);
      String val = eq < 0 ? "" : pair.substring(eq + 1);
      query.put(unescape(key), unescape(val));
    }
    if (spec.authquery != null) {
      for (String key : spec.authquery) {
        query.put(key, spec.query.get(key));
      }
    }

    Matcher origin = ORIGIN.matcher(spec.base == null ? "" : spec.base);
    spec.base = origin.find() ? origin.group() : "";
    spec.prefix = "";
    spec.path = path;
    spec.suffix = "";
    spec.followed = true;
    spec.query = query;
  }

  private static String unescape(String text) {
    try {
      return URLDecoder.decode(text, StandardCharsets.UTF_8);
    }
    catch (IllegalArgumentException e) {
      return text;
    }
  }

  private boolean isList(Context ctx) {
    String opname = "";
    if (ctx.op != null) {
      opname = ctx.op.name;
    }
    List<String> ops = FeatureOptions.foptStrList(this.options, "ops");
    if (ops == null) {
      ops = List.of("list");
    }
    for (String o : ops) {
      if (o.equals(opname)) {
        return true;
      }
    }
    return false;
  }

  private void headerNum(Map<String, Object> headers, String name,
      Map<String, Object> paging, String key) {

    num(FeatureOptions.fheaderGet(headers, name), paging, key);
  }

  private static void num(Object v, Map<String, Object> paging, String key) {
    if (v instanceof String) {
      int n = FeatureOptions.fparseInt((String) v, -1);
      if (n >= 0) {
        paging.put(key, n);
      }
      return;
    }
    if (v instanceof Number) {
      paging.put(key, ((Number) v).intValue());
    }
  }
}
