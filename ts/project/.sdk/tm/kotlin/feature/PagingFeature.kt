package KOTLINPACKAGE.feature

import java.util.regex.Pattern

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.core.Spec
import KOTLINPACKAGE.utility.apiOrigin
import KOTLINPACKAGE.utility.originOf as urlOrigin
import KOTLINPACKAGE.utility.struct.Struct
import KOTLINPACKAGE.utility.wireText

// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals (camelCase and
// snake_case body forms) and records them on `ctx.result.paging` and the
// caller's `ctrl.paging`.
@Suppress("UNCHECKED_CAST")
class PagingFeature : BaseFeature("paging", "0.0.1", true) {

  private var client: SdkClient? = null
  private var options: MutableMap<String, Any?>? = null

  // Activity tracking (mirrors the ts client._paging record).
  private val lock = Any()
  var last: MutableMap<String, Any?>? = null

  override fun init(ctx: Context, options: MutableMap<String, Any?>) {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
  }

  override fun preRequest(ctx: Context) {
    if (!this.active || !isList(ctx)) {
      return
    }
    val spec = ctx.spec ?: return

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    var paging = ctx.ctrl.paging
    if (paging == null) {
      paging = linkedMapOf()
    }

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if (graphql(ctx.point)) {
      graphqlPreRequest(ctx, paging)
      return
    }

    val linked = (paging["next"] as? String)?.takeIf { !foreign(ctx, it) }
    val part = order(ctx.point).firstOrNull { null != (if ("next" == it) linked else paging[it]) }

    if ("cursor" == part) {
      val name = name(ctx.point, part)
      place(ctx, name)[name] = paging["cursor"]
    } else if ("next" == part) {
      ctx.out["paging"] = linkedMapOf<String, Any?>("origin" to urlOrigin(spec.base))
      follow(spec, linked!!)
    } else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      val pageParam = name(ctx.point, "nextPage")
      fill(ctx, pageParam, paging["nextPage"] ?: paging["page"] ?: first(ctx.point))
    }

    if (this.options?.get("limit") != null) {
      fill(ctx, name(ctx.point, "limit"), FeatureOptions.foptInt(this.options, "limit", 0))
    }
  }

  // Relay pagination: the cursor is the `after` variable (or whatever the
  // model named it), and the page size is `first`.
  private fun graphqlPreRequest(ctx: Context, paging: MutableMap<String, Any?>) {
    val body = ctx.spec?.body as? MutableMap<String, Any?> ?: return

    var variables = body["variables"] as? MutableMap<String, Any?>
    if (variables == null) {
      variables = linkedMapOf()
      body["variables"] = variables
    }

    val afterVar = FeatureOptions.foptStr(this.options, "afterVar", "after")
    val firstVar = FeatureOptions.foptStr(this.options, "firstVar", "first")

    // Only bind variables the operation actually declares, or the server
    // rejects the document.
    val declared = mutableSetOf<String>()
    val varlist = Struct.getpath(ctx.point, listOf("graphql", "vars")) as? List<Any?>
    if (varlist != null) {
      for (v in varlist) {
        val name = Struct.getprop(v, "name") as? String
        if (name != null) {
          declared.add(name)
        }
      }
    }

    val cursor = paging["cursor"]
    if (cursor != null && declared.contains(afterVar)) {
      variables[afterVar] = cursor
    }

    if (this.options?.get("limit") != null && variables[firstVar] == null &&
      declared.contains(firstVar)
    ) {
      variables[firstVar] = FeatureOptions.foptInt(this.options, "limit", 0)
    }
  }

  override fun preResult(ctx: Context) {
    read(ctx, false)
  }

  // Only now are the records of a page unwrapped, and one without any ends a
  // scroll.
  override fun preDone(ctx: Context) {
    val result = ctx.result
    if (result?.paging != null && (result.resdata as? List<*>)?.isEmpty() == true) {
      read(ctx, true)
    }
  }

  private fun read(ctx: Context, empty: Boolean) {
    if (!this.active || !isList(ctx)) {
      return
    }
    val result = ctx.result ?: return

    val headers = result.headers
    val body = result.body

    // The parts of a page the model finds in the answer. Each is read at its
    // path alone, and the others under their usual names in the body.
    val form = form(ctx.point)

    val paging = linkedMapOf<String, Any?>()
    paging["hasMore"] = false
    headerNum(headers, "x-page", paging, "page")
    num(at(result, form["total"]), paging, "totalCount")
    headerNum(headers, "x-total-count", paging, "totalCount")
    headerNum(headers, "x-next-page", paging, "nextPage")
    set(paging, "nextPage", next(paging["nextPage"]))

    // Link: <...>; rel="next"
    val header = FeatureOptions.fheaderGet(headers, "link")
    if (header is String) {
      val mm = LINK_NEXT_RE.matcher(header)
      if (mm.find() && !none(mm.group(1))) {
        paging["next"] = mm.group(1)
      }
    }

    // Whether another page follows, where the answer states it.
    var explicitMore: Boolean? = null

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    val places = Struct.getpath(ctx.point, listOf("graphql", "page")) as? Map<*, *>
    if (places != null && body is Map<*, *>) {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      val conn = held(body, places["connpath"]) ?: body
      if (places["cursor"] != null) {
        set(paging, "cursor", mark(held(conn, places["cursor"])))
      }
      explicitMore = held(conn, places["more"]) as? Boolean
    }

    // A `next` is a link, the number of a page, a cursor, or whether one follows.
    val mode = FeatureOptions.foptStr(this.options, "next", "auto")
    val bm = body as? Map<*, *> ?: emptyMap<String, Any?>()
    val nextHeld = if (form["next"] == null) bm["next"] else at(result, form["next"])
    val nextCursor = cursor(ctx.point, nextHeld)
    val href = link(nextHeld, mode)
    if (href != null) {
      if (form["next"] != null || paging["next"] == null) {
        paging["next"] = href
      }
    } else if (whole(nextCursor) != null && byNumber(ctx.point)) {
      paging.putIfAbsent("nextPage", whole(nextCursor))
    } else if (nextCursor != null) {
      paging["cursor"] = nextCursor
    }
    if (form["cursor"] != null) {
      set(paging, "cursor", cursor(ctx.point, at(result, form["cursor"])))
    }
    val flag = if (form["more"] == null) nextHeld else at(result, form["more"])
    explicitMore = flag as? Boolean ?: explicitMore

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if (form["cursor"] == null) {
      // Beside a next cursor, even an empty one, `cursor` names the page at hand.
      val names = if (bm.containsKey("nextCursor") || bm.containsKey("next_cursor"))
        listOf("next_cursor", "nextCursor") else listOf("cursor")
      for (name in names) {
        set(paging, "cursor", cursor(ctx.point, bm[name]) ?: paging["cursor"])
      }
    }
    val number = next(bm["nextPage"]) ?: next(bm["next_page"])
    val along = if (whole(number) != null) null else link(bm["nextPage"], mode) ?: link(bm["next_page"], mode)
    if (along == null) {
      val page = if (number is Number) whole(number) ?: number else number
      set(paging, "nextPage", paging["nextPage"] ?: page)
    } else if (form["next"] == null) {
      paging.putIfAbsent("next", along)
    }
    if (form["more"] == null) {
      explicitMore = bm["hasMore"] as? Boolean ?: bm["has_more"] as? Boolean ?: explicitMore
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    val spec = ctx.spec
    var nextLink = paging["next"]
    if (nextLink is String && spec != null) {
      nextLink = resolve(nextLink, spec.url, home(ctx))
      paging["next"] = nextLink
    }
    if (nextLink is String && foreign(ctx, nextLink)) {
      paging["foreign"] = nextLink
      paging.remove("next")
    }

    // An unchanged cursor is no next one where no record came with it, or where
    // the link that was followed held it.
    if ((empty || spec?.followed == true) && same(ctx, "cursor", paging["cursor"])) {
      paging.remove("cursor")
    }

    // What the server states wins over what a cursor implies: a last page
    // normally carries both an end cursor and `hasNextPage: false`.
    val given = paging["foreign"] != null || PARTS.any { paging[it] != null }
    if (explicitMore ?: (given || (!empty && counts(ctx, paging)))) {
      if (!given) {
        set(paging, "nextPage", pageAfter(ctx))
      }
      advance(ctx, paging)
    }

    result.paging = paging
    synchronized(this.lock) {
      this.last = paging
    }

    // The Context shares the caller's paging map by reference, so refill it
    // in place; an immutable map falls back to replacing the reference.
    val shared = ctx.ctrl.paging
    if (shared == null) {
      ctx.ctrl.paging = paging
    } else {
      try {
        shared.clear()
        shared.putAll(paging)
      } catch (e: UnsupportedOperationException) {
        ctx.ctrl.paging = paging
      }
    }
  }

  // The walk goes on with the first part that asks for something new, else with
  // the cursor of a scroll. A part that comes before it leaves the record.
  private fun advance(ctx: Context, paging: MutableMap<String, Any?>) {
    val order = order(ctx.point)
    var at = order.indexOfFirst { paging[it] != null && !same(ctx, it, paging[it]) }
    if (at < 0 && paging["cursor"] != null && declares(ctx.point, name(ctx.point, "cursor"))) {
      at = order.indexOf("cursor")
    }
    paging["hasMore"] = 0 <= at
    if (at < 0) {
      paging["unreachable"] = true
      return
    }
    order.take(at).forEach { paging.remove(it) }
  }

  // The parts a route can be asked with, best first. A link holds its own
  // request, and a server may ignore a name that its route does not declare.
  private fun order(point: Any?): List<String> {
    val (declared, loose) = PARTS.partition { "next" == it || declares(point, name(point, it)) }
    return if (graphql(point)) declared.filter { "cursor" == it } else declared + loose
  }

  // What a route calls a part: an option's name for it, else the model's.
  private fun name(point: Any?, part: String): String {
    if ("cursor" == part && graphql(point)) {
      return FeatureOptions.foptStr(this.options, "afterVar", "after")
    }
    val kind = if ("nextPage" == part) "page" else part
    val param = FeatureOptions.foptMap(form(point), "param")
    return FeatureOptions.foptStr(this.options, kind + "Param", FeatureOptions.foptStr(param, kind, kind))
  }

  private fun start(point: Any?): Int =
    FeatureOptions.foptInt(this.options, "startPage", FeatureOptions.foptInt(form(point), "start", 1))

  // The number that asks for the first page, where the route declares one or an
  // option does. Else none, as a server may refuse what it does not declare.
  private fun first(point: Any?): Int? {
    val cursor = form(point)["cursor"] != null || declares(point, name(point, "cursor"))
    val set = this.options?.get("pageParam") != null || this.options?.get("startPage") != null
    return if (declares(point, name(point, "nextPage")) || (set && !cursor)) start(point) else null
  }

  // Whether a part holds what the request just answered was asked for with.
  private fun same(ctx: Context, part: String, value: Any?): Boolean {
    if ("next" == part && value is String) {
      return repeats(ctx, value)
    }
    val sent = asked(ctx, part)
    return sent != null && value != null && text(sent) == text(value)
  }

  // A cursor's text, whatever the order of the names in one that is a map.
  private fun text(value: Any?): String = if (Struct.isnode(value)) Struct.stringify(value) else wireText(value)

  private fun asked(ctx: Context, part: String): Any? {
    val spec = ctx.spec ?: return null
    val name = name(ctx.point, part)
    if (graphql(ctx.point)) {
      return (held(spec.body, "variables") as? Map<*, *>)?.get(name)
    }
    val body = spec.body
    return if (body is Map<*, *> && inBody(ctx.point, name)) body[name] else spec.query[name]
  }

  // The page after the one asked for, on a route that takes a page number.
  private fun pageAfter(ctx: Context): Int? {
    if (graphql(ctx.point) || !declares(ctx.point, name(ctx.point, "nextPage"))) {
      return null
    }
    val sent = linkedMapOf<String, Any?>()
    num(asked(ctx, "nextPage"), sent, "page")
    return (sent["page"] as? Int)?.plus(1)
  }

  // Whether the counts in an answer leave a page after this one: the number of
  // pages, else a page's size and the total.
  private fun counts(ctx: Context, paging: Map<String, Any?>): Boolean {
    val form = form(ctx.point)
    val body = ctx.result?.body as? Map<*, *> ?: emptyMap<String, Any?>()
    val headers = ctx.result?.headers
    val after = pageAfter(ctx)
    if (after == null || listOf("cursor", "next", "more").any { form[it] != null } ||
      PLACES.any { body.containsKey(it) } ||
      FeatureOptions.fheaderHas(headers, "link") || FeatureOptions.fheaderHas(headers, "x-next-page")
    ) {
      return false
    }
    val sent = (after - start(ctx.point)).toLong()
    val pages = count(ctx, "pages", PAGES)
    if (pages != null) {
      return sent < pages.toLong()
    }
    val size = count(ctx, "size", SIZES)?.toLong() ?: 0L
    val total = (paging["totalCount"] as? Number)?.toLong() ?: 0L
    return 0 < size && sent * size < total
  }

  private fun count(ctx: Context, part: String, names: List<String>): Number? {
    val result = ctx.result ?: return null
    val path = form(ctx.point)[part]
    if (path != null) {
      return whole(at(result, path))
    }
    return names.firstNotNullOfOrNull { whole(Struct.getprop(result.body, it, null)) }
  }

  // Text or a number, and an object or a list too where the body carries it.
  private fun cursor(point: Any?, value: Any?): Any? =
    if (Struct.isnode(value) && !Struct.isempty(value) && inBody(point, name(point, "cursor"))) value
    else next(value)

  // Whether a number in `next` is that of a page: the route takes one, and no
  // cursor.
  private fun byNumber(point: Any?): Boolean =
    "cursor" != FeatureOptions.foptStr(this.options, "next", "auto") &&
      declares(point, name(point, "nextPage")) && !declares(point, name(point, "cursor"))

  // The operation's own origin, on a request that followed a link.
  private fun home(ctx: Context): String = (ctx.out["paging"] as? Map<*, *>)?.get("origin") as? String ?: ""

  // Whether following a link would send the request just answered once more,
  // with the credential and the page size a followed link is given. One that
  // names no origin is on the base's own.
  private fun repeats(ctx: Context, link: String): Boolean {
    val spec = ctx.spec
    if (spec == null || spec.url.isEmpty()) return false
    val home = home(ctx).ifEmpty { urlOrigin(spec.url) }
    return own(ctx, spec, link, home) == own(ctx, spec, spec.url, home)
  }

  private fun own(ctx: Context, spec: Spec, text: String, home: String): List<String> {
    val (path, pairs) = split(text)
    val limitParam = name(ctx.point, "limit")
    val query = pairs.toMutableList()
    if (this.options?.get("limit") != null && query.none { limitParam == it.first }) {
      query.add(Pair(limitParam, "" + FeatureOptions.foptInt(this.options, "limit", 0)))
    }
    return query.filter { it.first !in spec.authquery }.map { it.first + "=" + it.second }.sorted() +
      path.trimStart('/') + urlOrigin(text).ifEmpty { home }
  }

  private fun isList(ctx: Context): Boolean {
    val opname = ctx.op.name
    var ops: List<String>? = FeatureOptions.foptStrList(this.options, "ops")
    if (ops == null) {
      ops = listOf("list")
    }
    for (o in ops) {
      if (o == opname) {
        return true
      }
    }
    return false
  }

  private fun headerNum(headers: MutableMap<String, Any?>, name: String, paging: MutableMap<String, Any?>, key: String) {
    num(FeatureOptions.fheaderGet(headers, name), paging, key)
  }

  private fun num(v: Any?, paging: MutableMap<String, Any?>, key: String) {
    if (v is String) {
      val n = FeatureOptions.fparseInt(v, -1)
      if (n >= 0) {
        paging[key] = n
      }
      return
    }
    if (v is Number) {
      paging[key] = v.toInt()
    }
  }

  companion object {
    private val LINK_NEXT_RE: Pattern =
      Pattern.compile("<([^>]+)>\\s*;\\s*rel=\"?next\"?", Pattern.CASE_INSENSITIVE)

    // What the next page can be asked for with, best first.
    private val PARTS = listOf("cursor", "next", "nextPage")

    // The places of a next page in a body. A body with one of them, even an
    // empty one, says there whether a page follows, and its counts are not read.
    private val PLACES = listOf("next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page",
      "hasMore", "has_more")

    private val PAGES = listOf("totalPages", "total_pages", "pageCount", "page_count", "lastPage",
      "last_page", "numPages", "num_pages", "pages")

    private val SIZES = listOf("pageSize", "page_size", "perPage", "per_page", "itemsPerPage",
      "items_per_page", "limit")

    fun graphql(point: Any?): Boolean = "graphql" == Struct.getprop(point, "kind")

    // Where the model says a list on this point puts the parts of a page.
    fun form(point: Any?): Map<String, Any?> =
      Struct.getpath(point, listOf("transform", "page")) as? Map<String, Any?> ?: emptyMap()

    // What the answer holds at a path the model writes between backticks. The
    // last name can hold dots, as `@odata.nextLink` does.
    fun at(result: Result, path: Any?): Any? {
      if (path !is String) return null
      var held: Any? = linkedMapOf("headers" to result.headers, "body" to result.body)
      var rest: String = path.replace("`", "")
      while (Struct.getprop(held, rest, null) == null && rest.contains('.')) {
        held = Struct.getprop(held, rest.substringBefore('.'), null)
        rest = rest.substringAfter('.')
      }
      return Struct.getprop(held, rest, null)
    }

    // What a value holds at a path. The struct library answers a stored null
    // with a marker of its own.
    fun held(value: Any?, path: Any?): Any? =
      if (path !is String || path.isEmpty()) null
      else Struct.getpath(value, path).takeIf { it !== Struct.UNDEF }

    // A last page often holds blank text where the others hold a cursor.
    fun none(value: Any?): Boolean = value == null || (value is String && value.isBlank())

    // A link, a page number or a count is text or a number.
    fun mark(value: Any?): Any? =
      if (!none(value) && (value is Number || value is String)) value else null

    // What stands for a next page. A scan that is over holds 0 there.
    fun next(value: Any?): Any? = mark(value)?.takeIf { "0" != wireText(it) }

    private val DIGITS_RE = Regex("[0-9]{1,18}")

    // A whole number, or text of digits alone.
    fun whole(value: Any?): Number? {
      val text = mark(value)?.let { wireText(it) } ?: return null
      if (!DIGITS_RE.matches(text)) return null
      val num = text.toLong()
      return if (num > Int.MAX_VALUE) num else num.toInt()
    }

    // The link a value holds. HAL writes one as an object.
    fun link(value: Any?, mode: String): String? =
      if (value is Map<*, *>) listOf(value["href"], value["url"], value["uri"]).firstOrNull { it is String && !none(it) } as String?
      else next(value)?.takeIf { isLink(it, mode) } as String?

    // A part that is none is not in the record.
    fun set(paging: MutableMap<String, Any?>, part: String, value: Any?) {
      if (value == null) paging.remove(part) else paging[part] = value
    }

    // Where a name travels: in the body where the route's body declares it,
    // else in the query.
    fun place(ctx: Context, name: String): MutableMap<String, Any?> {
      val spec = ctx.spec!!
      if (!inBody(ctx.point, name)) {
        return spec.query
      }
      if (spec.body == null) {
        spec.body = linkedMapOf<String, Any?>()
      }
      return spec.body as? MutableMap<String, Any?> ?: spec.query
    }

    fun fill(ctx: Context, name: String, value: Any?) {
      val place = place(ctx, name)
      if (value != null && place[name] == null) {
        place[name] = value
      }
    }

    fun inBody(point: Any?, name: String): Boolean =
      (Struct.getprop(point, "fields") as? List<*>)?.contains(name) == true

    fun declares(point: Any?, name: String): Boolean =
      inBody(point, name) || listOf("args.query", "graphql.vars").any { path ->
        (Struct.getpath(point, path) as? List<*>)?.any {
          name == Struct.getprop(it, "name") || name == Struct.getprop(it, "orig")
        } == true
      }

    private val ORIGIN_RE: Pattern =
      Pattern.compile("^[a-z][a-z0-9+.-]*://[^/?#]*", Pattern.CASE_INSENSITIVE)

    private fun originOf(text: String): String {
      val m = ORIGIN_RE.matcher(text)
      return if (m.find()) m.group() else ""
    }

    // Under the `next` option's default, a URL or an absolute path is a link
    // and anything else a cursor; `cursor` and `url` pin the reading.
    fun isLink(next: Any?, mode: String): Boolean =
      next is String && (mode == "url" ||
        (mode != "cursor" && (originOf(next).isNotEmpty() || next.startsWith("/"))))

    fun foreign(ctx: Context, link: String): Boolean =
      originOf(link).isNotEmpty() && !apiOrigin(ctx, link)

    private val SCHEME_RE: Pattern = Pattern.compile("^[a-z][a-z0-9+.-]*:", Pattern.CASE_INSENSITIVE)

    // RFC 3986 reference resolution against the URL of the request that
    // returned the link, by hand: java.net.URI resolves a query-only reference
    // by RFC 2396 and drops the last path segment. A link on the operation's
    // own origin, which a followed request passes as own, comes back as its
    // path and query, any other whole; an absolute link is left as it is.
    fun resolve(link0: String, url: String?, own: String): String {
      if (url.isNullOrEmpty() || SCHEME_RE.matcher(link0).find()) return link0
      val link = link0.substringBefore('#')
      val origin = originOf(url)
      if (link.startsWith("//")) {
        return if (origin.isEmpty()) link else origin.substringBefore(':') + ":" + link
      }
      val from = url.substring(origin.length).substringBefore('#')
      val bpath = from.substringBefore('?')
      val rpath = link.substringBefore('?')
      val query: String?
      val path: String
      if (rpath.isEmpty()) {
        path = bpath
        query = if (link.contains('?')) link.substringAfter('?')
          else if (from.contains('?')) from.substringAfter('?') else null
      } else {
        query = if (link.contains('?')) link.substringAfter('?') else null
        val merged = if (rpath.startsWith("/")) rpath
          else bpath.substring(0, bpath.lastIndexOf('/') + 1) + rpath
        path = removeDots(merged)
      }
      val rooted = if (path.startsWith("/")) path else "/$path"
      val out = if (query == null) rooted else "$rooted?$query"
      return if (origin.isEmpty() || own.isEmpty() || own == urlOrigin(url)) out else origin + out
    }

    // RFC 3986 section 5.2.4.
    fun removeDots(path: String): String {
      val abs = path.startsWith("/")
      val segs = path.split("/")
      val out = mutableListOf<String>()
      for (i in (if (abs) 1 else 0) until segs.size) {
        val seg = segs[i]
        if (seg == "." || seg == "..") {
          if (seg == ".." && out.isNotEmpty()) out.removeAt(out.size - 1)
          if (i == segs.size - 1) out.add("")
        } else {
          out.add(seg)
        }
      }
      return (if (abs) "/" else "") + out.joinToString("/")
    }

    // A URL's path as it is written, and the pairs of its query decoded.
    private fun split(text: String): Pair<String, List<Pair<String, String>>> {
      val link = text.substring(originOf(text).length).substringBefore('#')
      val query = link.substringAfter('?', "").split('&').filter { it.isNotEmpty() }
      return Pair(link.substringBefore('?'),
        query.map { Pair(unescape(it.substringBefore('=')), unescape(it.substringAfter('=', ""))) })
    }

    // The request goes to the link's path and query, on its base's origin
    // unless the link names another of the API's. A name that the link repeats
    // holds a list.
    fun follow(spec: Spec, next: String) {
      val (path, pairs) = split(next)

      val query: MutableMap<String, Any?> = linkedMapOf()
      for ((key, named) in pairs.groupBy({ it.first }, { it.second })) {
        query[key] = named.singleOrNull() ?: named
      }
      for (key in spec.authquery) {
        query[key] = spec.query[key]
      }

      val other = urlOrigin(next)
      spec.base = if (other.isNotEmpty() && other != urlOrigin(spec.base)) other else originOf(spec.base)
      spec.prefix = ""
      spec.path = path
      spec.suffix = ""
      spec.followed = true
      spec.query = query
    }

    private fun unescape(text: String): String =
      try {
        java.net.URLDecoder.decode(text, Charsets.UTF_8)
      } catch (e: IllegalArgumentException) {
        text
      }
  }
}
