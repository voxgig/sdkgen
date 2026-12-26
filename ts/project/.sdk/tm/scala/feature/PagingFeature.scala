package SCALAPACKAGE.feature

import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.regex.{Matcher, Pattern}
import SCALAPACKAGE.core.{Context, Result, SdkClient}
import SCALAPACKAGE.utility.OptionUtility
import SCALAPACKAGE.utility.struct.Struct

// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals — a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) — and records them on `ctx.result.paging` and `ctrl.paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`), the page size (`limit`) and the start page
// (`startPage`, default 1) are configurable.
class PagingFeature extends BaseFeature("paging", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  // Activity tracking (mirrors the ts client._paging record).
  private val lock = new Object()
  var last: JMap[String, Object] = null

  private val LINK_NEXT_RE: Pattern =
    Pattern.compile("<([^>]+)>\\s*;\\s*rel=\"?next\"?", Pattern.CASE_INSENSITIVE)

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
  }

  override def preRequest(ctx: Context): Unit = {
    if (!this.active || !isList(ctx)) {
      return
    }
    val spec = ctx.spec
    if (spec == null) {
      return
    }
    if (spec.query == null) {
      spec.query = new LinkedHashMap[String, Object]()
    }

    val pageParam = FeatureOptions.foptStr(this.options, "pageParam", "page")
    val limitParam = FeatureOptions.foptStr(this.options, "limitParam", "limit")
    val cursorParam = FeatureOptions.foptStr(this.options, "cursorParam", "cursor")

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    var paging: JMap[String, Object] = if (ctx.ctrl == null) null else ctx.ctrl.paging
    if (paging == null) {
      paging = new LinkedHashMap[String, Object]()
    }

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if ("graphql" == Struct.getprop(ctx.point, "kind")) {
      graphqlPreRequest(ctx, paging)
      return
    }

    val cursor = paging.get("cursor")
    if (cursor != null) {
      PagingFeature.place(ctx, cursorParam).put(cursorParam, cursor)
    } else if (paging.get("next").isInstanceOf[String]
        && !PagingFeature.foreign(paging.get("next").asInstanceOf[String], spec.base)) {
      PagingFeature.follow(spec, paging.get("next").asInstanceOf[String])
    } else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      var page = paging.get("nextPage")
      if (page == null) page = paging.get("page")
      if (page == null && !PagingFeature.byCursor(ctx.point, cursorParam, pageParam)) {
        page = java.lang.Integer.valueOf(FeatureOptions.foptInt(this.options, "startPage", 1))
      }
      PagingFeature.fill(ctx, pageParam, page)
    }

    if (this.options.get("limit") != null) {
      PagingFeature.fill(ctx, limitParam,
        java.lang.Integer.valueOf(FeatureOptions.foptInt(this.options, "limit", 0)))
    }
  }

  // Relay pagination: the cursor is the `after` variable (or whatever the
  // model named it), and the page size is `first`.
  private def graphqlPreRequest(ctx: Context, paging: JMap[String, Object]): Unit = {
    val body = ctx.spec.body match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => return
    }

    val variables = body.get("variables") match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ =>
        val nv = new LinkedHashMap[String, Object]()
        body.put("variables", nv)
        nv
    }

    val afterVar = FeatureOptions.foptStr(this.options, "afterVar", "after")
    val firstVar = FeatureOptions.foptStr(this.options, "firstVar", "first")

    // Only bind variables the operation actually declares, or the server
    // rejects the document.
    val declared = new java.util.HashSet[String]()
    Struct.getpath(ctx.point, java.util.List.of("graphql", "vars")) match {
      case vl: JList[_] =>
        val it = vl.iterator()
        while (it.hasNext) {
          Struct.getprop(it.next(), "name") match {
            case n: String => declared.add(n)
            case _ =>
          }
        }
      case _ =>
    }

    val cursor = paging.get("cursor")
    if (cursor != null && declared.contains(afterVar)) {
      variables.put(afterVar, cursor)
    }

    if (this.options.get("limit") != null && variables.get(firstVar) == null &&
      declared.contains(firstVar)) {
      variables.put(firstVar,
        java.lang.Integer.valueOf(FeatureOptions.foptInt(this.options, "limit", 0)))
    }
  }

  override def preResult(ctx: Context): Unit = {
    if (!this.active || !isList(ctx)) {
      return
    }
    val result = ctx.result
    if (result == null) {
      return
    }

    val headers = result.headers
    val body = result.body

    // The parts of a page the model finds in the answer. Each is read at its
    // path alone, and the others under their usual names in the body.
    val form = PagingFeature.form(ctx.point)

    val paging = new LinkedHashMap[String, Object]()
    paging.put("hasMore", java.lang.Boolean.FALSE)
    headerNum(headers, "x-page", paging, "page")
    num(PagingFeature.at(result, form.get("total")), paging, "totalCount")
    headerNum(headers, "x-total-count", paging, "totalCount")
    headerNum(headers, "x-next-page", paging, "nextPage")

    // Link: <...>; rel="next"
    val link = FeatureOptions.fheaderGet(headers, "link")
    link match {
      case s: String =>
        val m = LINK_NEXT_RE.matcher(s)
        if (m.find()) {
          paging.put("next", m.group(1))
        }
      case _ =>
    }

    // Set when the response states hasMore outright, rather than leaving it
    // to be inferred from the presence of a cursor.
    var explicitMore = false

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    (Struct.getpath(ctx.point, java.util.List.of("graphql", "page")), body) match {
      case (pg: JMap[_, _], _: JMap[_, _]) =>
        val page = pg.asInstanceOf[JMap[String, Object]]
        // `connpath` locates the connection object inside the response
        // envelope (data.<field>); the cursor/more paths are relative to it.
        var conn: Object = body
        page.get("connpath") match {
          case cp: String if cp.nonEmpty =>
            val sub = Struct.getpath(body, cp)
            if (sub != null) conn = sub
          case _ =>
        }

        page.get("cursor") match {
          case cur: String if cur.nonEmpty =>
            val c = Struct.getpath(conn, cur)
            if (c != null) paging.put("cursor", c)
          case _ =>
        }

        page.get("more") match {
          case mp: String if mp.nonEmpty =>
            Struct.getpath(conn, mp) match {
              case b: java.lang.Boolean =>
                paging.put("hasMore", b)
                explicitMore = true
              case _ =>
            }
          case _ =>
        }
      case _ =>
    }

    val mode = FeatureOptions.foptStr(this.options, "next", "auto")
    val next = PagingFeature.mark(PagingFeature.at(result, form.get("next")))
    if (next != null) {
      paging.put(if (PagingFeature.isLink(next, mode)) "next" else "cursor", next)
    }
    if (form.get("cursor") != null) {
      paging.remove("cursor")
      val cursor = PagingFeature.mark(PagingFeature.at(result, form.get("cursor")))
      if (cursor != null) paging.put("cursor", cursor)
    }
    PagingFeature.at(result, form.get("more")) match {
      case more: java.lang.Boolean =>
        paging.put("hasMore", more)
        explicitMore = true
      case _ =>
    }

    // Body-level signals; snake_case forms are read first so camelCase wins.
    body match {
      case bm0: JMap[_, _] =>
        val bm = bm0.asInstanceOf[JMap[String, Object]]
        if (form.get("next") == null && bm.get("next") != null) {
          if (PagingFeature.isLink(bm.get("next"), mode)) {
            paging.putIfAbsent("next", bm.get("next"))
          } else if (form.get("cursor") == null) {
            paging.put("cursor", bm.get("next"))
          }
        }
        if (form.get("cursor") == null) {
          for (name <- Seq("next_cursor", "cursor", "nextCursor") if bm.get(name) != null) {
            paging.put("cursor", bm.get(name))
          }
        }
        if (paging.get("nextPage") == null) {
          var np = bm.get("nextPage")
          if (np == null) np = bm.get("next_page")
          np match {
            case n: java.lang.Number => paging.put("nextPage", java.lang.Integer.valueOf(n.intValue()))
            case s: String => paging.put("nextPage", s)
            case _ =>
          }
        }
        for (name <- Seq("has_more", "hasMore") if form.get("more") == null) {
          bm.get(name) match {
            case b: java.lang.Boolean =>
              paging.put("hasMore", b)
              explicitMore = true
            case _ =>
          }
        }
      case _ =>
    }

    // A link to another origin is recorded, never followed, and ends the walk.
    val base: String =
      (if (ctx.spec != null) ctx.spec.base
      else OptionUtility.option(ctx, OptionUtility.OPTION.get("base"))) match {
        case s: String => s
        case _ => ""
      }
    paging.get("next") match {
      case link: String if ctx.spec != null => paging.put("next", PagingFeature.resolve(link, ctx.spec.url))
      case _ =>
    }
    paging.get("next") match {
      case link: String if PagingFeature.foreign(link, base) =>
        paging.put("foreign", link)
        paging.remove("next")
      case _ =>
    }

    // Cursor presence only INFERS another page. When the server stated the
    // answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
    // that wins: a final page normally carries both an end cursor and
    // hasNextPage false, and inferring from the cursor there would send the
    // caller back for a page that does not exist, forever.
    if (!explicitMore && !(java.lang.Boolean.TRUE == paging.get("hasMore"))
        && (paging.get("next") != null || paging.get("cursor") != null
            || paging.get("nextPage") != null)) {
      paging.put("hasMore", java.lang.Boolean.TRUE)
    }

    if (paging.get("foreign") != null && paging.get("cursor") == null && paging.get("nextPage") == null) {
      paging.put("hasMore", java.lang.Boolean.FALSE)
    }

    result.paging = paging
    lock.synchronized {
      this.last = paging
    }

    if (ctx.ctrl != null) {
      // The Context shares the caller's paging map by reference, so refill
      // it in place; an immutable map falls back to replacing the reference.
      val shared = ctx.ctrl.paging
      if (shared == null) {
        ctx.ctrl.paging = paging
      } else {
        try {
          shared.clear()
          shared.putAll(paging)
        } catch {
          case _: UnsupportedOperationException => ctx.ctrl.paging = paging
        }
      }
    }
  }

  private def isList(ctx: Context): Boolean = {
    var opname = ""
    if (ctx.op != null) {
      opname = ctx.op.name
    }
    var ops = FeatureOptions.foptStrList(this.options, "ops")
    if (ops == null) {
      ops = java.util.List.of("list")
    }
    val it = ops.iterator()
    while (it.hasNext) {
      if (it.next().equals(opname)) {
        return true
      }
    }
    false
  }

  private def headerNum(headers: JMap[String, Object], name: String,
      paging: JMap[String, Object], key: String): Unit =
    num(FeatureOptions.fheaderGet(headers, name), paging, key)

  private def num(v: Object, paging: JMap[String, Object], key: String): Unit = v match {
    case s: String =>
      val n = FeatureOptions.fparseInt(s, -1)
      if (n >= 0) {
        paging.put(key, java.lang.Integer.valueOf(n))
      }
    case n: java.lang.Number => paging.put(key, java.lang.Integer.valueOf(n.intValue()))
    case _ =>
  }
}


object PagingFeature {
  // Where the model says a list on this point puts the parts of a page.
  def form(point: Object): JMap[String, Object] =
    Struct.getpath(point, java.util.List.of("transform", "page")) match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => java.util.Map.of()
    }

  // What the answer holds at a path the model writes between backticks.
  def at(result: Result, path: Object): Object = path match {
    case s: String =>
      val answer = new LinkedHashMap[String, Object]()
      answer.put("headers", result.headers)
      answer.put("body", result.body)
      Struct.getpath(answer, s.replace("`", ""))
    case _ => null
  }

  // A cursor or a link is text or a number. An empty text is none, as a last
  // page's cursor often is.
  def mark(value: Object): Object = value match {
    case n: java.lang.Number => n
    case s: String if s.nonEmpty => s
    case _ => null
  }

  // Where a name travels: in the body where the route's body declares it,
  // else in the query.
  def place(ctx: Context, name: String): JMap[String, Object] = {
    val spec = ctx.spec
    if (!inBody(ctx.point, name)) return spec.query
    if (spec.body == null) spec.body = new LinkedHashMap[String, Object]()
    spec.body match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => spec.query
    }
  }

  def fill(ctx: Context, name: String, value: Object): Unit = {
    val to = place(ctx, name)
    if (value != null && to.get(name) == null) to.put(name, value)
  }

  def inBody(point: Object, name: String): Boolean =
    Struct.getprop(point, "fields", null) match {
      case fields: JList[_] => fields.contains(name)
      case _ => false
    }

  def declares(point: Object, name: String): Boolean =
    inBody(point, name) || (Struct.getpath(point, java.util.List.of("args", "query")) match {
      case query: JList[_] => query.toArray().exists(arg =>
        name == Struct.getprop(arg, "name", null) || name == Struct.getprop(arg, "orig", null))
      case _ => false
    })

  // A route that takes or answers a cursor and declares no page number starts
  // without one, since its server may refuse a parameter it does not declare.
  def byCursor(point: Object, cursorParam: String, pageParam: String): Boolean =
    !declares(point, pageParam) &&
      (form(point).get("cursor") != null || declares(point, cursorParam))

  private val Origin = Pattern.compile("^[a-z][a-z0-9+.-]*://[^/?#]*", Pattern.CASE_INSENSITIVE)

  private def originOf(text: String): String = {
    val m = Origin.matcher(text)
    if (m.find()) m.group() else ""
  }

  // Under the `next` option's default, a URL or an absolute path is a link and
  // anything else a cursor; `cursor` and `url` pin the reading.
  def isLink(next: Object, mode: String): Boolean = next match {
    case s: String => mode == "url" || (mode != "cursor" && (originOf(s).nonEmpty || s.startsWith("/")))
    case _ => false
  }

  def foreign(link: String, base: String): Boolean = {
    val origin = originOf(link).toLowerCase(java.util.Locale.ROOT)
    origin.nonEmpty && origin != originOf(if (base == null) "" else base).toLowerCase(java.util.Locale.ROOT)
  }

  private val Scheme = Pattern.compile("^[a-z][a-z0-9+.-]*:", Pattern.CASE_INSENSITIVE)

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link, by hand: java.net.URI resolves a query-only reference
  // by RFC 2396 and drops the last path segment. A link on that URL's origin
  // comes back as its path and query; an absolute link is left as it is.
  def resolve(link0: String, url: String): String = {
    if (url == null || url.isEmpty || Scheme.matcher(link0).find()) return link0
    val link = link0.split("#", 2)(0)
    val origin = originOf(url)
    if (link.startsWith("//")) {
      return if (origin.isEmpty) link else origin.split(":", 2)(0) + ":" + link
    }
    val from = url.substring(origin.length).split("#", 2)(0)
    val bpath = from.split("\\?", 2)(0)
    val rpath = link.split("\\?", 2)(0)
    def after(s: String): Option[String] = { val k = s.indexOf('?'); if (k < 0) None else Some(s.substring(k + 1)) }
    val (path, query) =
      if (rpath.isEmpty) (bpath, after(link).orElse(after(from)))
      else (removeDots(if (rpath.startsWith("/")) rpath else bpath.substring(0, bpath.lastIndexOf('/') + 1) + rpath),
        after(link))
    val rooted = if (path.startsWith("/")) path else "/" + path
    query.fold(rooted)(q => rooted + "?" + q)
  }

  // RFC 3986 section 5.2.4.
  def removeDots(path: String): String = {
    val abs = path.startsWith("/")
    val segs = path.split("/", -1)
    val out = scala.collection.mutable.ArrayBuffer[String]()
    for (i <- (if (abs) 1 else 0) until segs.length) {
      val seg = segs(i)
      if (seg == "." || seg == "..") {
        if (seg == ".." && out.nonEmpty) out.remove(out.length - 1)
        if (i == segs.length - 1) out += ""
      } else {
        out += seg
      }
    }
    (if (abs) "/" else "") + out.mkString("/")
  }

  // The request goes to the link's path and query, on the SDK's own origin.
  def follow(spec: SCALAPACKAGE.core.Spec, next: String): Unit = {
    val link = next.substring(originOf(next).length).split("#", 2)(0)
    val mark = link.indexOf('?')
    val path = if (mark < 0) link else link.substring(0, mark)
    val rawquery = if (mark < 0) "" else link.substring(mark + 1)

    val query = new LinkedHashMap[String, Object]()
    for (pair <- rawquery.split("&") if pair.nonEmpty) {
      val eq = pair.indexOf('=')
      val key = if (eq < 0) pair else pair.substring(0, eq)
      val value = if (eq < 0) "" else pair.substring(eq + 1)
      query.put(unescape(key), unescape(value))
    }
    if (spec.authquery != null) {
      spec.authquery.forEach(key => query.put(key, spec.query.get(key)))
    }

    spec.base = originOf(if (spec.base == null) "" else spec.base)
    spec.prefix = ""
    spec.path = path
    spec.suffix = ""
    spec.followed = true
    spec.query = query
  }

  private def unescape(text: String): String =
    try java.net.URLDecoder.decode(text, java.nio.charset.StandardCharsets.UTF_8)
    catch { case _: IllegalArgumentException => text }
}
