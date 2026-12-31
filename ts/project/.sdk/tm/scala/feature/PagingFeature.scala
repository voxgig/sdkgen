package SCALAPACKAGE.feature

import java.util.{LinkedHashMap, List => JList, Map => JMap}
import java.util.regex.{Matcher, Pattern}
import SCALAPACKAGE.core.{Context, Result, SdkClient, Spec}
import SCALAPACKAGE.utility.{Origin, Plain}
import SCALAPACKAGE.utility.struct.Struct

// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals — a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) — and records them on `ctx.result.paging` and `ctrl.paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`) and the start page (`startPage`) are the
// model's where no option sets them.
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

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    var paging: JMap[String, Object] = if (ctx.ctrl == null) null else ctx.ctrl.paging
    if (paging == null) {
      paging = new LinkedHashMap[String, Object]()
    }

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if (PagingFeature.graphql(ctx.point)) {
      graphqlPreRequest(ctx, paging)
      return
    }

    val linked: String = paging.get("next") match {
      case link: String if !PagingFeature.foreign(ctx, link) => link
      case _ => null
    }
    val part = order(ctx.point).find(one => (if (one == "next") linked else paging.get(one)) != null).orNull

    if (part == "cursor") {
      val name = paramOf(ctx.point, part)
      PagingFeature.place(ctx, name).put(name, paging.get("cursor"))
    } else if (part == "next") {
      val followed = new LinkedHashMap[String, Object]()
      followed.put("origin", Origin.originOf(if (spec.base == null) "" else spec.base))
      ctx.out.put("paging", followed)
      PagingFeature.follow(spec, linked)
    } else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      val pageParam = paramOf(ctx.point, "nextPage")
      var page = paging.get("nextPage")
      if (page == null) page = paging.get("page")
      if (page == null) page = first(ctx.point)
      PagingFeature.fill(ctx, pageParam, page)
    }

    if (this.options.get("limit") != null) {
      PagingFeature.fill(ctx, paramOf(ctx.point, "limit"),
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

  override def preResult(ctx: Context): Unit = read(ctx, false)

  // Only now are the records of a page unwrapped, and one without any ends a
  // scroll.
  override def preDone(ctx: Context): Unit =
    if (ctx.result != null && ctx.result.paging != null) {
      ctx.result.resdata match {
        case list: JList[_] if list.isEmpty => read(ctx, true)
        case _ =>
      }
    }

  private def read(ctx: Context, empty: Boolean): Unit = {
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
    PagingFeature.set(paging, "nextPage", PagingFeature.next(paging.get("nextPage")))

    // Link: <...>; rel="next"
    FeatureOptions.fheaderGet(headers, "link") match {
      case s: String =>
        val m = LINK_NEXT_RE.matcher(s)
        if (m.find() && !PagingFeature.none(m.group(1))) {
          paging.put("next", m.group(1))
        }
      case _ =>
    }

    // Whether another page follows, where the answer states it.
    var explicitMore: java.lang.Boolean = null

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    (Struct.getpath(ctx.point, java.util.List.of("graphql", "page")), body) match {
      case (pg: JMap[_, _], _: JMap[_, _]) =>
        val places = pg.asInstanceOf[JMap[String, Object]]
        // `connpath` locates the connection object inside the response
        // envelope (data.<field>); the cursor/more paths are relative to it.
        val sub = PagingFeature.held(body, places.get("connpath"))
        val conn: Object = if (sub == null) body else sub
        if (places.get("cursor") != null) {
          PagingFeature.set(paging, "cursor",
            PagingFeature.mark(PagingFeature.held(conn, places.get("cursor"))))
        }
        explicitMore = PagingFeature.flag(PagingFeature.held(conn, places.get("more")), explicitMore)
      case _ =>
    }

    // A `next` is a link, the number of a page, a cursor, or whether one follows.
    val mode = FeatureOptions.foptStr(this.options, "next", "auto")
    val bm: JMap[String, Object] = body match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => java.util.Map.of()
    }
    val nextHeld: Object =
      if (form.get("next") == null) bm.get("next") else PagingFeature.at(result, form.get("next"))
    val nextCursor = cursor(ctx.point, nextHeld)
    val href = PagingFeature.link(nextHeld, mode)
    if (href != null) {
      if (form.get("next") != null || paging.get("next") == null) {
        paging.put("next", href)
      }
    } else if (PagingFeature.whole(nextCursor) != null && byNumber(ctx.point)) {
      paging.putIfAbsent("nextPage", PagingFeature.whole(nextCursor))
    } else if (nextCursor != null) {
      paging.put("cursor", nextCursor)
    }
    if (form.get("cursor") != null) {
      PagingFeature.set(paging, "cursor",
        cursor(ctx.point, PagingFeature.at(result, form.get("cursor"))))
    }
    explicitMore = PagingFeature.flag(
      if (form.get("more") == null) nextHeld else PagingFeature.at(result, form.get("more")), explicitMore)

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if (form.get("cursor") == null) {
      // Beside a next cursor, even an empty one, `cursor` names the page at hand.
      val names =
        if (bm.containsKey("nextCursor") || bm.containsKey("next_cursor")) Seq("next_cursor", "nextCursor")
        else Seq("cursor")
      for (name <- names) {
        val one = cursor(ctx.point, bm.get(name))
        if (one != null) paging.put("cursor", one)
      }
    }
    var number = PagingFeature.next(bm.get("nextPage"))
    if (number == null) number = PagingFeature.next(bm.get("next_page"))
    val digits = PagingFeature.whole(number)
    val along = if (digits != null) null
      else Seq("nextPage", "next_page").map(name => PagingFeature.link(bm.get(name), mode)).find(_ != null).orNull
    if (along == null) {
      if (digits != null && number.isInstanceOf[java.lang.Number]) number = digits
      if (paging.get("nextPage") == null) PagingFeature.set(paging, "nextPage", number)
    } else if (form.get("next") == null) {
      paging.putIfAbsent("next", along)
    }
    if (form.get("more") == null) {
      explicitMore = PagingFeature.flag(bm.get("hasMore"), PagingFeature.flag(bm.get("has_more"), explicitMore))
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    paging.get("next") match {
      case link: String if ctx.spec != null =>
        paging.put("next", PagingFeature.resolve(link, ctx.spec.url, home(ctx)))
      case _ =>
    }
    paging.get("next") match {
      case link: String if PagingFeature.foreign(ctx, link) =>
        paging.put("foreign", link)
        paging.remove("next")
      case _ =>
    }

    // An unchanged cursor is no next one where no record came with it, or where
    // the link that was followed held it.
    if ((empty || (ctx.spec != null && ctx.spec.followed)) && same(ctx, "cursor", paging.get("cursor"))) {
      paging.remove("cursor")
    }

    // What the server states wins over what a cursor implies: a last page
    // normally carries both an end cursor and `hasNextPage: false`.
    val found = paging.get("foreign") != null || PagingFeature.Parts.exists(one => paging.get(one) != null)
    val more =
      if (explicitMore != null) explicitMore.booleanValue else found || (!empty && counts(ctx, paging))
    if (more) {
      if (!found) PagingFeature.set(paging, "nextPage", pageAfter(ctx))
      advance(ctx, paging)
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

  // The walk goes on with the first part that asks for something new, else with
  // the cursor of a scroll. A part that comes before it leaves the record.
  private def advance(ctx: Context, paging: JMap[String, Object]): Unit = {
    val parts = order(ctx.point)
    var at = parts.indexWhere(one => paging.get(one) != null && !same(ctx, one, paging.get(one)))
    if (at < 0 && paging.get("cursor") != null
        && PagingFeature.declares(ctx.point, paramOf(ctx.point, "cursor"))) {
      at = parts.indexOf("cursor")
    }
    paging.put("hasMore", java.lang.Boolean.valueOf(0 <= at))
    if (at < 0) {
      paging.put("unreachable", java.lang.Boolean.TRUE)
      return
    }
    parts.take(at).foreach(one => paging.remove(one))
  }

  // The parts a route can be asked with, best first. A link holds its own
  // request, and a server may ignore a name that its route does not declare.
  private def order(point: Object): Seq[String] = {
    val (declared, loose) = PagingFeature.Parts.partition(one =>
      one == "next" || PagingFeature.declares(point, paramOf(point, one)))
    if (PagingFeature.graphql(point)) declared.filter(one => one == "cursor") else declared ++ loose
  }

  // What a route calls a part: an option's name for it, else the model's.
  private def paramOf(point: Object, part: String): String =
    if (part == "cursor" && PagingFeature.graphql(point)) {
      FeatureOptions.foptStr(this.options, "afterVar", "after")
    } else {
      val kind = if (part == "nextPage") "page" else part
      val param = FeatureOptions.foptMap(PagingFeature.form(point), "param")
      FeatureOptions.foptStr(this.options, kind + "Param", FeatureOptions.foptStr(param, kind, kind))
    }

  private def start(point: Object): Int =
    FeatureOptions.foptInt(this.options, "startPage",
      FeatureOptions.foptInt(PagingFeature.form(point), "start", 1))

  // The number that asks for the first page, where the route declares one or an
  // option does. Else none, as a server may refuse what it does not declare.
  private def first(point: Object): java.lang.Integer = {
    val cursor = PagingFeature.form(point).get("cursor") != null ||
      PagingFeature.declares(point, paramOf(point, "cursor"))
    val set = this.options.get("pageParam") != null || this.options.get("startPage") != null
    val asks = PagingFeature.declares(point, paramOf(point, "nextPage")) || (set && !cursor)
    if (asks) java.lang.Integer.valueOf(start(point)) else null
  }

  // Whether a part holds what the request just answered was asked for with.
  private def same(ctx: Context, part: String, value: Object): Boolean = value match {
    case link: String if part == "next" => repeats(ctx, link)
    case _ =>
      val sent = asked(ctx, part)
      sent != null && value != null && text(sent) == text(value)
  }

  // A cursor's text, whatever the order of the names in one that is a map.
  private def text(value: Object): String =
    if (Struct.isnode(value)) Struct.stringify(value) else Plain.wireText(value)

  private def asked(ctx: Context, part: String): Object = {
    val spec = ctx.spec
    if (spec == null) return null
    val param = paramOf(ctx.point, part)
    if (PagingFeature.graphql(ctx.point)) {
      return PagingFeature.held(spec.body, "variables") match {
        case vars: JMap[_, _] => vars.asInstanceOf[JMap[String, Object]].get(param)
        case _ => null
      }
    }
    spec.body match {
      case body: JMap[_, _] if PagingFeature.inBody(ctx.point, param) =>
        body.asInstanceOf[JMap[String, Object]].get(param)
      case _ => if (spec.query == null) null else spec.query.get(param)
    }
  }

  // The page after the one asked for, on a route that takes a page number.
  private def pageAfter(ctx: Context): java.lang.Integer = {
    if (PagingFeature.graphql(ctx.point)
        || !PagingFeature.declares(ctx.point, paramOf(ctx.point, "nextPage"))) {
      return null
    }
    val sent = new LinkedHashMap[String, Object]()
    num(asked(ctx, "nextPage"), sent, "page")
    sent.get("page") match {
      case page: java.lang.Integer => java.lang.Integer.valueOf(page.intValue + 1)
      case _ => null
    }
  }

  // Whether the counts in an answer leave a page after this one: the number of
  // pages, else a page's size and the total.
  private def counts(ctx: Context, paging: JMap[String, Object]): Boolean = {
    val form = PagingFeature.form(ctx.point)
    val headers = ctx.result.headers
    val placed = ctx.result.body match {
      case body: JMap[_, _] => PagingFeature.Places.exists(name => body.containsKey(name))
      case _ => false
    }
    val after = pageAfter(ctx)
    if (after == null || placed || Seq("cursor", "next", "more").exists(one => form.get(one) != null)
        || FeatureOptions.fheaderHas(headers, "link") || FeatureOptions.fheaderHas(headers, "x-next-page")) {
      return false
    }
    val sent = after.longValue - start(ctx.point)
    val pages = count(ctx, "pages", PagingFeature.Pages)
    if (pages != null) return sent < pages.longValue
    val size = count(ctx, "size", PagingFeature.Sizes)
    paging.get("totalCount") match {
      case total: java.lang.Number if size != null && 0 < size.longValue =>
        sent * size.longValue < total.longValue
      case _ => false
    }
  }

  private def count(ctx: Context, part: String, names: Seq[String]): java.lang.Number = {
    val path = PagingFeature.form(ctx.point).get(part)
    if (path != null) return PagingFeature.whole(PagingFeature.at(ctx.result, path))
    names.map(name => PagingFeature.whole(Struct.getprop(ctx.result.body, name, null)))
      .find(one => one != null).orNull
  }

  // Text or a number, and an object or a list too where the body carries it.
  private def cursor(point: Object, value: Object): Object =
    if (Struct.isnode(value) && !Struct.isempty(value)
        && PagingFeature.inBody(point, paramOf(point, "cursor"))) value
    else PagingFeature.next(value)

  // Whether a number in `next` is that of a page: the route takes one, and no
  // cursor.
  private def byNumber(point: Object): Boolean =
    FeatureOptions.foptStr(this.options, "next", "auto") != "cursor" &&
      PagingFeature.declares(point, paramOf(point, "nextPage")) &&
      !PagingFeature.declares(point, paramOf(point, "cursor"))

  // The operation's own origin, on a request that followed a link.
  private def home(ctx: Context): String = ctx.out.get("paging") match {
    case followed: JMap[_, _] => followed.get("origin") match {
      case origin: String => origin
      case _ => ""
    }
    case _ => ""
  }

  // Whether following a link would send the request just answered once more,
  // with the credential and the page size a followed link is given. One that
  // names no origin is on the base's own.
  private def repeats(ctx: Context, link: String): Boolean =
    ctx.spec != null && ctx.spec.url != null && ctx.spec.url.nonEmpty && {
      val origin = if (home(ctx).isEmpty) Origin.originOf(ctx.spec.url) else home(ctx)
      own(ctx, link, origin) == own(ctx, ctx.spec.url, origin)
    }

  private def own(ctx: Context, text: String, home: String): Seq[String] = {
    val auth = ctx.spec.authquery
    val origin = Origin.originOf(text)
    val (path, pairs) = PagingFeature.split(text)
    val limitParam = paramOf(ctx.point, "limit")
    val sized = this.options.get("limit") != null && !pairs.exists(pair => pair._1 == limitParam)
    val limit = Seq((limitParam, "" + FeatureOptions.foptInt(this.options, "limit", 0)))
    (if (sized) pairs ++ limit else pairs)
      .filterNot(pair => auth != null && auth.contains(pair._1))
      .map(pair => pair._1 + "=" + pair._2).sorted :+ path.dropWhile(c => c == '/') :+ (if (origin.isEmpty) home else origin)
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
  // What the next page can be asked for with, best first.
  private val Parts = Seq("cursor", "next", "nextPage")

  // The places of a next page in a body. A body with one of them, even an
  // empty one, says there whether a page follows, and its counts are not read.
  private val Places = Seq("next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page",
    "hasMore", "has_more")

  private val Pages = Seq("totalPages", "total_pages", "pageCount", "page_count", "lastPage",
    "last_page", "numPages", "num_pages", "pages")

  private val Sizes = Seq("pageSize", "page_size", "perPage", "per_page", "itemsPerPage",
    "items_per_page", "limit")

  def graphql(point: Object): Boolean = "graphql" == Struct.getprop(point, "kind", null)

  // Where the model says a list on this point puts the parts of a page.
  def form(point: Object): JMap[String, Object] =
    Struct.getpath(point, java.util.List.of("transform", "page")) match {
      case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
      case _ => java.util.Map.of()
    }

  // What the answer holds at a path the model writes between backticks. The last
  // name can hold dots, as `@odata.nextLink` does.
  def at(result: Result, path: Object): Object = path match {
    case s: String =>
      val answer = new LinkedHashMap[String, Object]()
      answer.put("headers", result.headers)
      answer.put("body", result.body)
      var one: Object = answer
      var rest = s.replace("`", "")
      while (Struct.getprop(one, rest, null) == null && rest.contains(".")) {
        val dot = rest.indexOf('.')
        one = Struct.getprop(one, rest.substring(0, dot), null)
        rest = rest.substring(dot + 1)
      }
      Struct.getprop(one, rest, null)
    case _ => null
  }

  // What a value holds at a path. The struct library answers a stored null
  // with a marker of its own.
  def held(value: Object, path: Object): Object = path match {
    case s: String if s.nonEmpty =>
      val one = Struct.getpath(value, s)
      if (one eq Struct.UNDEF) null else one
    case _ => null
  }

  // A last page often holds blank text where the others hold a cursor.
  def none(value: Object): Boolean = value match {
    case null => true
    case s: String => s.isBlank
    case _ => false
  }

  // A link, a page number or a count is text or a number.
  def mark(value: Object): Object = value match {
    case n: java.lang.Number => n
    case s: String if !none(s) => s
    case _ => null
  }

  // What stands for a next page. A scan that is over holds 0 there.
  def next(value: Object): Object = {
    val one = mark(value)
    if (one == null || Plain.wireText(one) == "0") null else one
  }

  // A whole number, or text of digits alone.
  def whole(value: Object): java.lang.Number = {
    val text = if (mark(value) == null) "" else Plain.wireText(value)
    if (!text.matches("[0-9]{1,18}")) return null
    val num = java.lang.Long.parseLong(text)
    if (num > Int.MaxValue) java.lang.Long.valueOf(num) else java.lang.Integer.valueOf(num.toInt)
  }

  // The link a value holds. HAL writes one as an object.
  def link(value: Object, mode: String): String = value match {
    case m: JMap[_, _] =>
      val holder = m.asInstanceOf[JMap[String, Object]]
      Seq(holder.get("href"), holder.get("url"), holder.get("uri")).collectFirst { case s: String if !none(s) => s }.orNull
    case _ => next(value) match {
      case s: String if isLink(s, mode) => s
      case _ => null
    }
  }

  def flag(value: Object, before: java.lang.Boolean): java.lang.Boolean = value match {
    case more: java.lang.Boolean => more
    case _ => before
  }

  // A part that is none is not in the record.
  def set(paging: JMap[String, Object], part: String, value: Object): Unit =
    if (value == null) paging.remove(part) else paging.put(part, value)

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
    inBody(point, name) || Seq("args.query", "graphql.vars").exists(path => Struct.getpath(point, path) match {
      case args: JList[_] => args.toArray().exists(arg =>
        name == Struct.getprop(arg, "name", null) || name == Struct.getprop(arg, "orig", null))
      case _ => false
    })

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
    if (origin.isEmpty || own.isEmpty || own == Origin.originOf(url)) out else origin + out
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

  // A URL's path as it is written, and the pairs of its query decoded.
  private def split(text: String): (String, Seq[(String, String)]) = {
    val link = text.substring(originOf(text).length).split("#", 2)(0)
    val mark = link.indexOf('?')
    val rawquery = if (mark < 0) "" else link.substring(mark + 1)
    val pairs = rawquery.split("&").toSeq.filter(pair => pair.nonEmpty).map { pair =>
      val eq = pair.indexOf('=')
      if (eq < 0) (unescape(pair), "")
      else (unescape(pair.substring(0, eq)), unescape(pair.substring(eq + 1)))
    }
    (if (mark < 0) link else link.substring(0, mark), pairs)
  }

  // The request goes to the link's path and query, on its base's origin
  // unless the link names another of the API's. A name that the link repeats
  // holds a list.
  def follow(spec: Spec, next: String): Unit = {
    val (path, pairs) = split(next)

    val named = new LinkedHashMap[String, JList[Object]]()
    pairs.foreach { case (key, value) =>
      named.computeIfAbsent(key, _ => new java.util.ArrayList[Object]()).add(value)
    }
    val query = new LinkedHashMap[String, Object]()
    named.forEach((key, vals) => query.put(key, if (vals.size == 1) vals.get(0) else vals))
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
