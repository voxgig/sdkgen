package KOTLINPACKAGE.feature

import java.util.regex.Pattern

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.SdkClient
import KOTLINPACKAGE.utility.apiOrigin
import KOTLINPACKAGE.utility.originOf as urlOrigin
import KOTLINPACKAGE.utility.struct.Struct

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

    val pageParam = FeatureOptions.foptStr(this.options, "pageParam", "page")
    val limitParam = FeatureOptions.foptStr(this.options, "limitParam", "limit")
    val cursorParam = FeatureOptions.foptStr(this.options, "cursorParam", "cursor")

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    var paging = ctx.ctrl.paging
    if (paging == null) {
      paging = linkedMapOf()
    }

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if ("graphql" == Struct.getprop(ctx.point, "kind") as? String) {
      graphqlPreRequest(ctx, paging)
      return
    }

    val cursor = paging["cursor"]
    val next = paging["next"]
    if (cursor != null) {
      spec.query[cursorParam] = cursor
    } else if (next is String && !foreign(ctx, next)) {
      ctx.out["paging"] = linkedMapOf<String, Any?>("origin" to urlOrigin(spec.base))
      follow(spec, next)
    } else if (spec.query[pageParam] == null) {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      val page = paging["nextPage"] ?: paging["page"]
      if (page != null) {
        spec.query[pageParam] = page
      } else {
        spec.query[pageParam] = FeatureOptions.foptInt(this.options, "startPage", 1)
      }
    }

    if (this.options?.get("limit") != null && spec.query[limitParam] == null) {
      spec.query[limitParam] = FeatureOptions.foptInt(this.options, "limit", 0)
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
    if (!this.active || !isList(ctx)) {
      return
    }
    val result = ctx.result ?: return

    val headers = result.headers
    val body = result.body

    val paging = linkedMapOf<String, Any?>()
    paging["hasMore"] = false
    headerNum(headers, "x-page", paging, "page")
    headerNum(headers, "x-total-count", paging, "totalCount")
    headerNum(headers, "x-next-page", paging, "nextPage")

    // Link: <...>; rel="next"
    val link = FeatureOptions.fheaderGet(headers, "link")
    if (link is String) {
      val mm = LINK_NEXT_RE.matcher(link)
      if (mm.find()) {
        paging["next"] = mm.group(1)
      }
    }

    // Set when the response states hasMore outright, rather than leaving it
    // to be inferred from the presence of a cursor.
    var explicitMore = false

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    val page = Struct.getpath(ctx.point, listOf("graphql", "page")) as? Map<*, *>
    if (page != null && body is MutableMap<*, *>) {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      var conn: Any? = body
      val connpath = page["connpath"] as? String
      if (!connpath.isNullOrEmpty()) {
        val sub = Struct.getpath(body, connpath)
        if (sub != null) {
          conn = sub
        }
      }

      val cursorpath = page["cursor"] as? String
      if (!cursorpath.isNullOrEmpty()) {
        val c = Struct.getpath(conn, cursorpath)
        if (c != null) {
          paging["cursor"] = c
        }
      }

      val morepath = page["more"] as? String
      if (!morepath.isNullOrEmpty()) {
        val more = Struct.getpath(conn, morepath)
        if (more is Boolean) {
          paging["hasMore"] = more
          explicitMore = true
        }
      }
    }

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if (body is MutableMap<*, *>) {
      val bm = body as MutableMap<String, Any?>
      if (bm["next"] != null) {
        if (!isLink(bm["next"], FeatureOptions.foptStr(this.options, "next", "auto"))) {
          paging["cursor"] = bm["next"]
        } else if (paging["next"] == null) {
          paging["next"] = bm["next"]
        }
      }
      if (bm["next_cursor"] != null) {
        paging["cursor"] = bm["next_cursor"]
      }
      if (bm["cursor"] != null) {
        paging["cursor"] = bm["cursor"]
      }
      if (bm["nextCursor"] != null) {
        paging["cursor"] = bm["nextCursor"]
      }
      if (paging["nextPage"] == null) {
        val np = bm["nextPage"] ?: bm["next_page"]
        if (np is Number) {
          paging["nextPage"] = np.toInt()
        } else if (np is String) {
          paging["nextPage"] = np
        }
      }
      if (bm["has_more"] is Boolean) {
        paging["hasMore"] = bm["has_more"]
        explicitMore = true
      }
      if (bm["hasMore"] is Boolean) {
        paging["hasMore"] = bm["hasMore"]
        explicitMore = true
      }
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    val spec = ctx.spec
    var nextLink = paging["next"]
    if (nextLink is String && spec != null) {
      val own = (ctx.out["paging"] as? Map<*, *>)?.get("origin") as? String
      nextLink = resolve(nextLink, spec.url, own)
      paging["next"] = nextLink
    }
    if (nextLink is String && foreign(ctx, nextLink)) {
      paging["foreign"] = nextLink
      paging.remove("next")
    }

    // Cursor presence only INFERS another page. When the server stated the
    // answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
    // that wins: a final page normally carries both an end cursor and
    // hasNextPage false, and inferring from the cursor there would send the
    // caller back for a page that does not exist, forever.
    if (!explicitMore && paging["hasMore"] != true &&
      (paging["next"] != null || paging["cursor"] != null || paging["nextPage"] != null)
    ) {
      paging["hasMore"] = true
    }

    if (paging["foreign"] != null && paging["cursor"] == null && paging["nextPage"] == null) {
      paging["hasMore"] = false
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
    val v = FeatureOptions.fheaderGet(headers, name) ?: return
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
    fun resolve(link0: String, url: String?, own: String?): String {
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
      return if (origin.isEmpty() || own.isNullOrEmpty() || own == urlOrigin(url)) out else origin + out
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

    // The request goes to the link's path and query, on its base's origin
    // unless the link names another of the API's.
    fun follow(spec: KOTLINPACKAGE.core.Spec, next: String) {
      val link = next.substring(originOf(next).length).substringBefore('#')
      val path = link.substringBefore('?')
      val rawquery = if (link.contains('?')) link.substringAfter('?') else ""

      val query: MutableMap<String, Any?> = linkedMapOf()
      for (pair in rawquery.split('&')) {
        if (pair.isEmpty()) continue
        val key = pair.substringBefore('=')
        val value = if (pair.contains('=')) pair.substringAfter('=') else ""
        query[unescape(key)] = unescape(value)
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
