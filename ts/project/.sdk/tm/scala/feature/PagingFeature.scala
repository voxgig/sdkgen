package SCALAPACKAGE.feature

import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.regex.{Matcher, Pattern}
import SCALAPACKAGE.core.{Context, SdkClient}
import SCALAPACKAGE.utility.Origin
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
      spec.query.put(cursorParam, cursor)
    } else if (paging.get("next").isInstanceOf[String]
        && !PagingFeature.foreign(ctx, paging.get("next").asInstanceOf[String])) {
      val followed = new LinkedHashMap[String, Object]()
      followed.put("origin", Origin.originOf(if (spec.base == null) "" else spec.base))
      ctx.out.put("paging", followed)
      PagingFeature.follow(spec, paging.get("next").asInstanceOf[String])
    } else if (spec.query.get(pageParam) == null) {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      var page = paging.get("nextPage")
      if (page == null) page = paging.get("page")
      if (page != null) {
        spec.query.put(pageParam, page)
      } else {
        spec.query.put(pageParam, java.lang.Integer.valueOf(FeatureOptions.foptInt(this.options, "startPage", 1)))
      }
    }

    if (this.options.get("limit") != null && spec.query.get(limitParam) == null) {
      spec.query.put(limitParam, java.lang.Integer.valueOf(FeatureOptions.foptInt(this.options, "limit", 0)))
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

    val paging = new LinkedHashMap[String, Object]()
    paging.put("hasMore", java.lang.Boolean.FALSE)
    headerNum(headers, "x-page", paging, "page")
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

    // Body-level signals; snake_case forms are read first so camelCase wins.
    body match {
      case bm0: JMap[_, _] =>
        val bm = bm0.asInstanceOf[JMap[String, Object]]
        if (bm.get("next") != null) {
          if (!PagingFeature.isLink(bm.get("next"), FeatureOptions.foptStr(this.options, "next", "auto"))) {
            paging.put("cursor", bm.get("next"))
          } else if (paging.get("next") == null) {
            paging.put("next", bm.get("next"))
          }
        }
        if (bm.get("next_cursor") != null) {
          paging.put("cursor", bm.get("next_cursor"))
        }
        if (bm.get("cursor") != null) {
          paging.put("cursor", bm.get("cursor"))
        }
        if (bm.get("nextCursor") != null) {
          paging.put("cursor", bm.get("nextCursor"))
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
        bm.get("has_more") match {
          case b: java.lang.Boolean =>
            paging.put("hasMore", b)
            explicitMore = true
          case _ =>
        }
        bm.get("hasMore") match {
          case b: java.lang.Boolean =>
            paging.put("hasMore", b)
            explicitMore = true
          case _ =>
        }
      case _ =>
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    paging.get("next") match {
      case link: String if ctx.spec != null =>
        val own = ctx.out.get("paging") match {
          case followed: JMap[_, _] => followed.get("origin") match {
            case s: String => s
            case _ => null
          }
          case _ => null
        }
        paging.put("next", PagingFeature.resolve(link, ctx.spec.url, own))
      case _ =>
    }
    paging.get("next") match {
      case link: String if PagingFeature.foreign(ctx, link) =>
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
      paging: JMap[String, Object], key: String): Unit = {

    val v = FeatureOptions.fheaderGet(headers, name)
    if (v == null) {
      return
    }
    v match {
      case s: String =>
        val n = FeatureOptions.fparseInt(s, -1)
        if (n >= 0) {
          paging.put(key, java.lang.Integer.valueOf(n))
        }
        return
      case _ =>
    }
    v match {
      case num: java.lang.Number => paging.put(key, java.lang.Integer.valueOf(num.intValue()))
      case _ =>
    }
  }
}


object PagingFeature {
  private val OriginPrefix = Pattern.compile("^[a-z][a-z0-9+.-]*://[^/?#]*", Pattern.CASE_INSENSITIVE)

  private def originOf(text: String): String = {
    val m = OriginPrefix.matcher(text)
    if (m.find()) m.group() else ""
  }

  // Under the `next` option's default, a URL or an absolute path is a link and
  // anything else a cursor; `cursor` and `url` pin the reading.
  def isLink(next: Object, mode: String): Boolean = next match {
    case s: String => mode == "url" || (mode != "cursor" && (originOf(s).nonEmpty || s.startsWith("/")))
    case _ => false
  }

  def foreign(ctx: Context, link: String): Boolean =
    originOf(link).nonEmpty && !Origin.apiOrigin(ctx, link)

  private val Scheme = Pattern.compile("^[a-z][a-z0-9+.-]*:", Pattern.CASE_INSENSITIVE)

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link, by hand: java.net.URI resolves a query-only reference
  // by RFC 2396 and drops the last path segment. A link on the operation's
  // own origin, which a followed request passes as own, comes back as its
  // path and query, any other whole; an absolute link is left as it is.
  def resolve(link0: String, url: String, own: String): String = {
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
    val out = query.fold(rooted)(q => rooted + "?" + q)
    if (origin.isEmpty || own == null || own.isEmpty || own == Origin.originOf(url)) out else origin + out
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

  // The request goes to the link's path and query, on its base's origin
  // unless the link names another of the API's.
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

    val base = if (spec.base == null) "" else spec.base
    val other = Origin.originOf(next)
    spec.base = if (other.nonEmpty && other != Origin.originOf(base)) other else originOf(base)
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
