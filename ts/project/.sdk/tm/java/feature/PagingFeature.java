package JAVAPACKAGE.feature;

import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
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
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.struct.Struct;

// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals — a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) — and records them on `ctx.result.paging` and `ctrl.paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`) and the start page (`startPage`) are the
// model's where no option sets them.
@SuppressWarnings({"unchecked"})
public class PagingFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Activity tracking (mirrors the ts client._paging record).
  private final Object lock = new Object();
  public Map<String, Object> last;

  private static final Pattern LINK_NEXT_RE =
      Pattern.compile("<([^>]+)>\\s*;\\s*rel=\"?next\"?", Pattern.CASE_INSENSITIVE);

  // What the next page can be asked for with, best first.
  private static final List<String> PARTS = List.of("cursor", "next", "nextPage");

  // The places of a next page in a body. A body with one of them, even an
  // empty one, says there whether a page follows, and its counts are not read.
  private static final List<String> PLACES = List.of("next", "cursor", "nextCursor", "next_cursor",
      "nextPage", "next_page", "hasMore", "has_more");

  private static final List<String> PAGES = List.of("totalPages", "total_pages", "pageCount",
      "page_count", "lastPage", "last_page", "numPages", "num_pages", "pages");

  private static final List<String> SIZES = List.of("pageSize", "page_size", "perPage", "per_page",
      "itemsPerPage", "items_per_page", "limit");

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

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    Map<String, Object> paging = ctx.ctrl == null ? null : ctx.ctrl.paging;
    if (paging == null) {
      paging = new LinkedHashMap<>();
    }

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if (graphql(ctx.point)) {
      graphqlPreRequest(ctx, paging);
      return;
    }

    String linked = paging.get("next") instanceof String link && !foreign(ctx, link) ? link : null;
    String part = "";
    for (String each : order(ctx.point)) {
      if (part.isEmpty() && ("next".equals(each) ? linked : paging.get(each)) != null) {
        part = each;
      }
    }

    if ("cursor".equals(part)) {
      String name = name(ctx.point, part);
      place(ctx, name).put(name, paging.get("cursor"));
    }
    else if ("next".equals(part)) {
      Map<String, Object> followed = new LinkedHashMap<>();
      followed.put("origin", Origin.originOf(spec.base == null ? "" : spec.base));
      ctx.out.put("paging", followed);
      follow(spec, linked);
    }
    else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      String pageParam = name(ctx.point, "nextPage");
      Object page = paging.get("nextPage");
      if (page == null) {
        page = paging.get("page");
      }
      if (page == null) {
        page = first(ctx.point);
      }
      fill(ctx, pageParam, page);
    }

    if (this.options.get("limit") != null) {
      fill(ctx, name(ctx.point, "limit"), FeatureOptions.foptInt(this.options, "limit", 0));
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
    read(ctx, false);
  }

  // Only now are the records of a page unwrapped, and one without any ends a
  // scroll.
  @Override
  public void preDone(Context ctx) {
    if (ctx.result != null && ctx.result.paging != null
        && ctx.result.resdata instanceof List<?> list && list.isEmpty()) {
      read(ctx, true);
    }
  }

  private void read(Context ctx, boolean empty) {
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
    set(paging, "nextPage", next(paging.get("nextPage")));

    // Link: <...>; rel="next"
    Object link = FeatureOptions.fheaderGet(headers, "link");
    if (link instanceof String) {
      Matcher m = LINK_NEXT_RE.matcher((String) link);
      if (m.find() && !none(m.group(1))) {
        paging.put("next", m.group(1));
      }
    }

    // Whether another page follows, where the answer states it.
    Boolean explicitMore = null;

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    Object page = Struct.getpath(ctx.point, List.of("graphql", "page"));
    if (page instanceof Map<?, ?> places && body instanceof Map) {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      Object conn = held(body, places.get("connpath"));
      conn = conn == null ? body : conn;
      if (places.get("cursor") != null) {
        set(paging, "cursor", mark(held(conn, places.get("cursor"))));
      }
      explicitMore = flag(held(conn, places.get("more")), explicitMore);
    }

    // A `next` is a link, the number of a page, a cursor, or whether one follows.
    String mode = FeatureOptions.foptStr(this.options, "next", "auto");
    Map<String, Object> bm = body instanceof Map ? (Map<String, Object>) body : Map.of();
    Object held = form.get("next") == null ? bm.get("next") : at(result, form.get("next"));
    Object next = cursor(ctx.point, held);
    String href = link(held, mode);
    if (href != null) {
      if (form.get("next") != null || paging.get("next") == null) {
        paging.put("next", href);
      }
    }
    else if (whole(next) != null && byNumber(ctx.point)) {
      paging.putIfAbsent("nextPage", whole(next));
    }
    else if (next != null) {
      paging.put("cursor", next);
    }
    if (form.get("cursor") != null) {
      set(paging, "cursor", cursor(ctx.point, at(result, form.get("cursor"))));
    }
    explicitMore = flag(form.get("more") == null ? held : at(result, form.get("more")), explicitMore);

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if (form.get("cursor") == null) {
      // Beside a next cursor, even an empty one, `cursor` names the page at hand.
      List<String> names = bm.containsKey("nextCursor") || bm.containsKey("next_cursor")
          ? List.of("next_cursor", "nextCursor") : List.of("cursor");
      for (String name : names) {
        Object cursor = cursor(ctx.point, bm.get(name));
        set(paging, "cursor", cursor == null ? paging.get("cursor") : cursor);
      }
    }
    Object number = next(bm.get("nextPage"));
    number = number == null ? next(bm.get("next_page")) : number;
    String along = whole(number) != null ? null : link(bm.get("nextPage"), mode);
    along = along == null && whole(number) == null ? link(bm.get("next_page"), mode) : along;
    if (along == null) {
      number = number instanceof Number && whole(number) != null ? whole(number) : number;
      set(paging, "nextPage", paging.get("nextPage") == null ? number : paging.get("nextPage"));
    }
    else if (form.get("next") == null) {
      paging.putIfAbsent("next", along);
    }
    if (form.get("more") == null) {
      explicitMore = flag(bm.get("hasMore"), flag(bm.get("has_more"), explicitMore));
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    if (paging.get("next") instanceof String && ctx.spec != null) {
      paging.put("next", resolve((String) paging.get("next"), ctx.spec.url, home(ctx)));
    }
    if (paging.get("next") instanceof String && foreign(ctx, (String) paging.get("next"))) {
      paging.put("foreign", paging.remove("next"));
    }

    // An unchanged cursor is no next one where no record came with it, or where
    // the link that was followed held it.
    if ((empty || (ctx.spec != null && ctx.spec.followed))
        && same(ctx, "cursor", paging.get("cursor"))) {
      paging.remove("cursor");
    }

    // What the server states wins over what a cursor implies: a last page
    // normally carries both an end cursor and `hasNextPage: false`.
    boolean given = paging.get("foreign") != null
        || PARTS.stream().anyMatch((part) -> paging.get(part) != null);
    if (explicitMore != null ? explicitMore : given || (!empty && counts(ctx, paging))) {
      if (!given) {
        set(paging, "nextPage", pageAfter(ctx));
      }
      advance(ctx, paging);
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

  // The walk goes on with the first part that asks for something new, else with
  // the cursor of a scroll. A part that comes before it leaves the record.
  private void advance(Context ctx, Map<String, Object> paging) {
    List<String> order = order(ctx.point);
    int at = 0;
    while (at < order.size() && (paging.get(order.get(at)) == null
        || same(ctx, order.get(at), paging.get(order.get(at))))) {
      at++;
    }
    if (at == order.size() && paging.get("cursor") != null
        && declares(ctx.point, name(ctx.point, "cursor"))) {
      at = order.indexOf("cursor");
    }
    paging.put("hasMore", at < order.size());
    if (at == order.size()) {
      paging.put("unreachable", true);
      return;
    }
    order.subList(0, at).forEach(paging::remove);
  }

  static boolean graphql(Map<String, Object> point) {
    return "graphql".equals(Struct.getprop(point, "kind", null));
  }

  // The parts a route can be asked with, best first. A link holds its own
  // request, and a server may ignore a name that its route does not declare.
  private List<String> order(Map<String, Object> point) {
    List<String> declared = new ArrayList<>();
    List<String> loose = new ArrayList<>();
    for (String part : PARTS) {
      ("next".equals(part) || declares(point, name(point, part)) ? declared : loose).add(part);
    }
    if (graphql(point)) {
      declared.retainAll(List.of("cursor"));
      return declared;
    }
    declared.addAll(loose);
    return declared;
  }

  // What a route calls a part: an option's name for it, else the model's.
  private String name(Map<String, Object> point, String part) {
    if ("cursor".equals(part) && graphql(point)) {
      return FeatureOptions.foptStr(this.options, "afterVar", "after");
    }
    String kind = "nextPage".equals(part) ? "page" : part;
    Map<String, Object> param = FeatureOptions.foptMap(form(point), "param");
    return FeatureOptions.foptStr(this.options, kind + "Param",
        FeatureOptions.foptStr(param, kind, kind));
  }

  private int start(Map<String, Object> point) {
    return FeatureOptions.foptInt(this.options, "startPage",
        FeatureOptions.foptInt(form(point), "start", 1));
  }

  // The number that asks for the first page, where the route declares one or an
  // option does. Else none, as a server may refuse what it does not declare.
  private Integer first(Map<String, Object> point) {
    boolean cursor = form(point).get("cursor") != null || declares(point, name(point, "cursor"));
    boolean set = this.options.get("pageParam") != null || this.options.get("startPage") != null;
    return declares(point, name(point, "nextPage")) || (set && !cursor) ? start(point) : null;
  }

  // Whether a part holds what the request just answered was asked for with.
  private boolean same(Context ctx, String part, Object val) {
    if ("next".equals(part) && val instanceof String link) {
      return repeats(ctx, link);
    }
    Object asked = asked(ctx, part);
    return asked != null && val != null && text(asked).equals(text(val));
  }

  // A cursor's text, whatever the order of the names in one that is a map.
  private static String text(Object val) {
    return Struct.isnode(val) ? Struct.stringify(val) : Plain.wireText(val);
  }

  private Object asked(Context ctx, String part) {
    if (ctx.spec == null) {
      return null;
    }
    String name = name(ctx.point, part);
    if (graphql(ctx.point)) {
      return held(ctx.spec.body, "variables") instanceof Map<?, ?> vars ? vars.get(name) : null;
    }
    if (ctx.spec.body instanceof Map<?, ?> body && inBody(ctx.point, name)) {
      return body.get(name);
    }
    return ctx.spec.query == null ? null : ctx.spec.query.get(name);
  }

  // The page after the one asked for, on a route that takes a page number.
  private Integer pageAfter(Context ctx) {
    if (graphql(ctx.point) || !declares(ctx.point, name(ctx.point, "nextPage"))) {
      return null;
    }
    Map<String, Object> asked = new LinkedHashMap<>();
    num(asked(ctx, "nextPage"), asked, "page");
    return asked.get("page") instanceof Integer page ? page + 1 : null;
  }

  // Whether the counts in an answer leave a page after this one: the number of
  // pages, else a page's size and the total.
  private boolean counts(Context ctx, Map<String, Object> paging) {
    Map<String, Object> form = form(ctx.point);
    Map<?, ?> body = ctx.result.body instanceof Map<?, ?> map ? map : Map.of();
    Integer after = pageAfter(ctx);
    if (after == null || form.get("cursor") != null || form.get("next") != null
        || form.get("more") != null || PLACES.stream().anyMatch(body::containsKey)
        || FeatureOptions.fheaderHas(ctx.result.headers, "link")
        || FeatureOptions.fheaderHas(ctx.result.headers, "x-next-page")) {
      return false;
    }
    long asked = after - start(ctx.point);
    Number pages = count(ctx, "pages", PAGES);
    if (pages != null) {
      return asked < pages.longValue();
    }
    Number size = count(ctx, "size", SIZES);
    return size != null && 0 < size.longValue()
        && paging.get("totalCount") instanceof Number total
        && asked * size.longValue() < total.longValue();
  }

  private static Number count(Context ctx, String part, List<String> names) {
    Object path = form(ctx.point).get(part);
    if (path != null) {
      return whole(at(ctx.result, path));
    }
    for (String name : names) {
      Number count = whole(Struct.getprop(ctx.result.body, name, null));
      if (count != null) {
        return count;
      }
    }
    return null;
  }

  // Text or a number, and an object or a list too where the body carries it.
  private Object cursor(Map<String, Object> point, Object val) {
    return Struct.isnode(val) && !Struct.isempty(val) && inBody(point, name(point, "cursor"))
        ? val : next(val);
  }

  // Whether a number in `next` is that of a page: the route takes one, and no
  // cursor.
  private boolean byNumber(Map<String, Object> point) {
    return !"cursor".equals(FeatureOptions.foptStr(this.options, "next", "auto"))
        && declares(point, name(point, "nextPage")) && !declares(point, name(point, "cursor"));
  }

  // The operation's own origin, on a request that followed a link.
  private static String home(Context ctx) {
    return ctx.out.get("paging") instanceof Map<?, ?> followed
        && followed.get("origin") instanceof String origin ? origin : "";
  }

  // Whether following a link would send the request just answered once more,
  // with the credential and the page size a followed link is given. One that
  // names no origin is on the base's own.
  private boolean repeats(Context ctx, String link) {
    if (ctx.spec == null || ctx.spec.url == null || ctx.spec.url.isEmpty()) {
      return false;
    }
    String home = home(ctx).isEmpty() ? Origin.originOf(ctx.spec.url) : home(ctx);
    return own(ctx, link, home).equals(own(ctx, ctx.spec.url, home));
  }

  private List<String> own(Context ctx, String text, String home) {
    Spec spec = ctx.spec;
    Split split = split(text);
    List<String[]> query = split.query();
    String limitParam = name(ctx.point, "limit");
    if (this.options.get("limit") != null
        && query.stream().noneMatch((pair) -> limitParam.equals(pair[0]))) {
      query.add(new String[] {limitParam, "" + FeatureOptions.foptInt(this.options, "limit", 0)});
    }
    List<String> out = new ArrayList<>();
    for (String[] pair : query) {
      if (spec.authquery == null || !spec.authquery.contains(pair[0])) {
        out.add(pair[0] + "=" + pair[1]);
      }
    }
    out.sort(null);
    out.add(split.path().replaceFirst("^/+", ""));
    String origin = Origin.originOf(text);
    out.add(origin.isEmpty() ? home : origin);
    return out;
  }

  // Where the model says a list on this point puts the parts of a page.
  static Map<String, Object> form(Map<String, Object> point) {
    Object form = Struct.getpath(point, List.of("transform", "page"));
    return form instanceof Map ? (Map<String, Object>) form : Map.of();
  }

  // What the answer holds at a path the model writes between backticks. The
  // last name can hold dots, as `@odata.nextLink` does.
  static Object at(Result result, Object path) {
    if (!(path instanceof String)) {
      return null;
    }
    Map<String, Object> answer = new LinkedHashMap<>();
    answer.put("headers", result.headers);
    answer.put("body", result.body);
    Object held = answer;
    String rest = ((String) path).replace("`", "");
    while (Struct.getprop(held, rest, null) == null && rest.contains(".")) {
      int dot = rest.indexOf('.');
      held = Struct.getprop(held, rest.substring(0, dot), null);
      rest = rest.substring(dot + 1);
    }
    return Struct.getprop(held, rest, null);
  }

  // What a value holds at a path. The struct library answers a stored null
  // with a marker of its own.
  static Object held(Object val, Object path) {
    Object found = path instanceof String text && !text.isEmpty() ? Struct.getpath(val, text) : null;
    return Struct.UNDEF == found ? null : found;
  }

  // A last page often holds blank text where the others hold a cursor.
  static boolean none(Object val) {
    return val == null || (val instanceof String text && text.isBlank());
  }

  // A link, a page number or a count is text or a number.
  static Object mark(Object val) {
    return !none(val) && (val instanceof Number || val instanceof String) ? val : null;
  }

  // What stands for a next page. A scan that is over holds 0 there.
  static Object next(Object val) {
    Object mark = mark(val);
    return mark == null || "0".equals(Plain.wireText(mark)) ? null : mark;
  }

  // A whole number, or text of digits alone.
  static Number whole(Object val) {
    String text = mark(val) == null ? "" : Plain.wireText(val);
    if (!text.matches("[0-9]{1,18}")) {
      return null;
    }
    long num = Long.parseLong(text);
    if (num > Integer.MAX_VALUE) {
      return num;
    }
    return (int) num;
  }

  // The link a value holds. HAL writes one as an object.
  static String link(Object val, String mode) {
    if (val instanceof Map<?, ?> held) {
      return held.get("href") instanceof String href && !none(href) ? href
          : held.get("url") instanceof String url && !none(url) ? url
          : held.get("uri") instanceof String uri && !none(uri) ? uri : null;
    }
    return next(val) instanceof String text && isLink(text, mode) ? text : null;
  }

  static Boolean flag(Object val, Boolean held) {
    return val instanceof Boolean more ? more : held;
  }

  // A part that is none is not in the record.
  static void set(Map<String, Object> paging, String part, Object val) {
    if (val == null) {
      paging.remove(part);
    }
    else {
      paging.put(part, val);
    }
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
    for (String path : List.of("args.query", "graphql.vars")) {
      if (Struct.getpath(point, path) instanceof List<?> args) {
        for (Object arg : args) {
          if (name.equals(Struct.getprop(arg, "name", null))
              || name.equals(Struct.getprop(arg, "orig", null))) {
            return true;
          }
        }
      }
    }
    return inBody(point, name);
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

  static boolean foreign(Context ctx, String link) {
    return !origin(link).isEmpty() && !Origin.apiOrigin(ctx, link);
  }

  private static final Pattern SCHEME =
      Pattern.compile("^[a-z][a-z0-9+.-]*:", Pattern.CASE_INSENSITIVE);

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link, by hand: java.net.URI resolves a query-only reference
  // by RFC 2396 and drops the last path segment. A link on the operation's
  // own origin, which a followed request passes as own, comes back as its
  // path and query, any other whole; an absolute link is left as it is.
  static String resolve(String link, String url, String own) {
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
    String out = query == null ? path : path + "?" + query;
    return origin.isEmpty() || own.isEmpty() || own.equals(Origin.originOf(url)) ? out : origin + out;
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

  // A URL's path as it is written, and the pairs of its query decoded.
  private record Split(String path, List<String[]> query) {}

  private static Split split(String text) {
    String rest = ORIGIN.matcher(text).replaceFirst("");
    int hash = rest.indexOf('#');
    if (hash >= 0) {
      rest = rest.substring(0, hash);
    }
    int mark = rest.indexOf('?');
    List<String[]> query = new ArrayList<>();
    for (String pair : (mark < 0 ? "" : rest.substring(mark + 1)).split("&")) {
      if (pair.isEmpty()) {
        continue;
      }
      int eq = pair.indexOf('=');
      String key = eq < 0 ? pair : pair.substring(0, eq);
      String val = eq < 0 ? "" : pair.substring(eq + 1);
      query.add(new String[] {unescape(key), unescape(val)});
    }
    return new Split(mark < 0 ? rest : rest.substring(0, mark), query);
  }

  // The request goes to the link's path and query, on its base's origin
  // unless the link names another of the API's. A name that the link repeats
  // holds a list.
  static void follow(Spec spec, String next) {
    Split split = split(next);
    Map<String, List<Object>> named = new LinkedHashMap<>();
    for (String[] pair : split.query()) {
      named.computeIfAbsent(pair[0], (key) -> new ArrayList<>()).add(pair[1]);
    }
    Map<String, Object> query = new LinkedHashMap<>();
    named.forEach((key, vals) -> query.put(key, vals.size() == 1 ? vals.get(0) : vals));
    if (spec.authquery != null) {
      for (String key : spec.authquery) {
        query.put(key, spec.query.get(key));
      }
    }

    String base = spec.base == null ? "" : spec.base;
    String other = Origin.originOf(next);
    Matcher origin = ORIGIN.matcher(base);
    spec.base = !other.isEmpty() && !other.equals(Origin.originOf(base)) ? other
        : origin.find() ? origin.group() : "";
    spec.prefix = "";
    spec.path = split.path();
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
