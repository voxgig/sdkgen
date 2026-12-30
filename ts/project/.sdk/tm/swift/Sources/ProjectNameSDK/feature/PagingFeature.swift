// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals - a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) - and records them on `ctx.result.paging` and `ctrl.paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`), the page size (`limit`) and the start page
// (`startPage`, default 1) are configurable.

import Foundation

public final class PagingFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._paging record).
  private let lock = NSLock()
  public var last: VMap?

  private static let linkNextRe = try! NSRegularExpression(
    pattern: "<([^>]+)>\\s*;\\s*rel=\"?next\"?", options: [.caseInsensitive])

  public override init() {
    super.init()
    version = "0.0.1"
    name = "paging"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)
  }

  public override func preRequest(_ ctx: Context) {
    if !active || !isList(ctx) {
      return
    }
    guard let spec = ctx.spec else {
      return
    }

    let pageParam = foptStr(options, "pageParam", "page")
    let limitParam = foptStr(options, "limitParam", "limit")
    let cursorParam = foptStr(options, "cursorParam", "cursor")

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    let paging = ctx.ctrl.paging

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if "graphql" == gp(ctx.point, "kind").asString {
      graphqlPreRequest(ctx, paging)
      return
    }

    var cursor: Value = .noval
    var hasCursor = false
    if let paging = paging {
      let c = gp(paging, "cursor")
      if !isNil(c) { cursor = c; hasCursor = true }
    }

    if hasCursor {
      spec.query.entries[cursorParam] = cursor
    } else if let paging = paging, let link = gp(paging, "next").asString,
      !PagingFeature.foreign(ctx, link) {
      ctx.out["paging"] = vm(("origin", .string(originOf(spec.base))))
      PagingFeature.follow(spec, link)
    } else if isNil(gp(spec.query, pageParam)) {
      var page: Value? = nil
      if let paging = paging {
        // A record written back by preResult holds the page just fetched as
        // "page" and the one to fetch as "nextPage", so nextPage wins.
        let np = gp(paging, "nextPage")
        let p = gp(paging, "page")
        if !isNil(np) { page = np } else if !isNil(p) { page = p }
      }
      spec.query.entries[pageParam] = page ?? .int(Int64(foptInt(options, "startPage", 1)))
    }

    if !isNil(fopt(options, "limit")) && isNil(gp(spec.query, limitParam)) {
      spec.query.entries[limitParam] = .int(Int64(foptInt(options, "limit", 0)))
    }
  }

  // Relay pagination: the cursor is the `after` variable (or whatever the
  // model named it), and the page size is `first`.
  private func graphqlPreRequest(_ ctx: Context, _ paging: VMap?) {
    guard let spec = ctx.spec, let body = spec.body.asMap else {
      return
    }

    let variables: VMap
    if let v = body.entries["variables"]?.asMap {
      variables = v
    }
    else {
      variables = VMap()
      body.entries["variables"] = .map(variables)
    }

    let afterVar = foptStr(options, "afterVar", "after")
    let firstVar = foptStr(options, "firstVar", "first")

    // Only bind variables the operation actually declares, or the server
    // rejects the document.
    var declared: Set<String> = []
    if let varlist = gpath(ctx.point, "graphql", "vars").asList {
      for v in varlist.items {
        if let name = gp(v, "name").asString {
          declared.insert(name)
        }
      }
    }

    if let paging = paging {
      let cursor = gp(paging, "cursor")
      if !isNil(cursor) && declared.contains(afterVar) {
        variables.entries[afterVar] = cursor
      }
    }

    if !isNil(fopt(options, "limit")) && isNil(gp(variables, firstVar))
      && declared.contains(firstVar) {
      variables.entries[firstVar] = .int(Int64(foptInt(options, "limit", 0)))
    }
  }

  public override func preResult(_ ctx: Context) {
    if !active || !isList(ctx) {
      return
    }
    guard let result = ctx.result else {
      return
    }

    let headers = result.headers
    let body = result.body

    let paging = VMap()
    paging.entries["hasMore"] = .bool(false)
    headerNum(headers, "x-page", paging, "page")
    headerNum(headers, "x-total-count", paging, "totalCount")
    headerNum(headers, "x-next-page", paging, "nextPage")

    // Link: <...>; rel="next"
    let (link, hasLink) = fheaderGet(headers, "link")
    if hasLink, let ls = link.asString {
      let range = NSRange(ls.startIndex..., in: ls)
      if let m = PagingFeature.linkNextRe.firstMatch(in: ls, options: [], range: range),
        m.numberOfRanges > 1, let g = Range(m.range(at: 1), in: ls) {
        paging.entries["next"] = .string(String(ls[g]))
      }
    }

    // Set when the response states hasMore outright, rather than leaving it
    // to be inferred from the presence of a cursor.
    var explicitMore = false

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    if let page = gpath(ctx.point, "graphql", "page").asMap, nil != body.asMap {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      var conn = body
      if let connpath = gp(page, "connpath").asString, !connpath.isEmpty {
        let sub = getpath(body, jtpv(connpath.split(separator: ".").map(String.init)))
        if !isNil(sub) { conn = sub }
      }

      if let cursorpath = gp(page, "cursor").asString, !cursorpath.isEmpty {
        let c = getpath(conn, jtpv(cursorpath.split(separator: ".").map(String.init)))
        if !isNil(c) { paging.entries["cursor"] = c }
      }

      if let morepath = gp(page, "more").asString, !morepath.isEmpty {
        if let more = getpath(conn, jtpv(morepath.split(separator: ".").map(String.init))).asBool {
          paging.entries["hasMore"] = .bool(more)
          explicitMore = true
        }
      }
    }

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if let bm = body.asMap {
      let next = gp(bm, "next")
      if !isNil(next) {
        if !PagingFeature.isLink(next.asString, foptStr(options, "next", "auto")) {
          paging.entries["cursor"] = next
        } else if isNil(gp(paging, "next")) {
          paging.entries["next"] = next
        }
      }
      let snakeCursor = gp(bm, "next_cursor")
      if !isNil(snakeCursor) {
        paging.entries["cursor"] = snakeCursor
      }
      let cursor = gp(bm, "cursor")
      if !isNil(cursor) {
        paging.entries["cursor"] = cursor
      }
      let nextCursor = gp(bm, "nextCursor")
      if !isNil(nextCursor) {
        paging.entries["cursor"] = nextCursor
      }
      if isNil(gp(paging, "nextPage")) {
        var np = gp(bm, "nextPage")
        if isNil(np) { np = gp(bm, "next_page") }
        switch np {
        case .int, .double, .string: paging.entries["nextPage"] = np
        default: break
        }
      }
      if let smb = gp(bm, "has_more").asBool {
        paging.entries["hasMore"] = .bool(smb)
        explicitMore = true
      }
      if let hmb = gp(bm, "hasMore").asBool {
        paging.entries["hasMore"] = .bool(hmb)
        explicitMore = true
      }
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    if let link = gp(paging, "next").asString, let spec = ctx.spec {
      let followed = ctx.out["paging"].flatMap { $0 as? VMap }
      paging.entries["next"] = .string(PagingFeature.resolve(link, spec.url,
        gp(followed, "origin").asString))
    }
    if let link = gp(paging, "next").asString, PagingFeature.foreign(ctx, link) {
      paging.entries["foreign"] = .string(link)
      _ = paging.entries.removeValue(forKey: "next")
    }

    // Cursor presence only INFERS another page. When the server stated the
    // answer outright - relay's `hasNextPage: false`, or a body `hasMore` -
    // that wins: a final page normally carries both an end cursor and
    // hasNextPage false, and inferring from the cursor there would send the
    // caller back for a page that does not exist, forever.
    let hasMoreNow = gp(paging, "hasMore").asBool ?? false
    if !explicitMore && !hasMoreNow &&
      (!isNil(gp(paging, "next")) || !isNil(gp(paging, "cursor")) || !isNil(gp(paging, "nextPage"))) {
      paging.entries["hasMore"] = .bool(true)
    }

    if !isNil(gp(paging, "foreign")) && isNil(gp(paging, "cursor")) && isNil(gp(paging, "nextPage")) {
      paging.entries["hasMore"] = .bool(false)
    }

    result.paging = paging
    lock.lock()
    last = paging
    lock.unlock()

    // VMap is a class, so the caller's map is refilled in place; a fresh map
    // on ctrl never reaches the caller.
    if let shared = ctx.ctrl.paging {
      shared.entries = paging.entries
    } else {
      ctx.ctrl.paging = paging
    }
  }

  private static let originPrefix = try! NSRegularExpression(
    pattern: "^[a-z][a-z0-9+.-]*://[^/?#]*", options: [.caseInsensitive])

  private static func origin(_ text: String) -> String {
    let range = NSRange(text.startIndex..., in: text)
    guard let m = originPrefix.firstMatch(in: text, options: [], range: range),
          let r = Range(m.range, in: text) else {
      return ""
    }
    return String(text[r])
  }

  // Under the `next` option's default, a URL or an absolute path is a link and
  // anything else a cursor; `cursor` and `url` pin the reading.
  static func isLink(_ next: String?, _ mode: String) -> Bool {
    guard let next = next else { return false }
    return mode == "url" || (mode != "cursor" && (origin(next) != "" || next.hasPrefix("/")))
  }

  static func foreign(_ ctx: Context, _ link: String) -> Bool {
    origin(link) != "" && !apiOrigin(ctx, link)
  }

  private static let scheme = try! NSRegularExpression(
    pattern: "^[a-z][a-z0-9+.-]*:", options: [.caseInsensitive])

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link. A link on the operation's own origin, which a followed
  // request passes as own, comes back as its path and query, any other whole;
  // an absolute link is left as the server wrote it.
  static func resolve(_ link: String, _ url: String, _ own: String? = nil) -> String {
    if url.isEmpty || nil != scheme.firstMatch(in: link, options: [], range: NSRange(link.startIndex..., in: link)) {
      return link
    }
    let bare = origin(url).isEmpty
    let holder = "http://placeholder.invalid" + (url.hasPrefix("/") ? "" : "/")
    guard let from = URL(string: bare ? holder + url : url),
          let to = URL(string: link, relativeTo: from)?.absoluteURL,
          var parts = URLComponents(url: to, resolvingAgainstBaseURL: false) else {
      return link
    }
    parts.fragment = nil
    let mine = bare || (own ?? "").isEmpty ? nil : own
    if nil == mine && (to.scheme != from.scheme || to.host != from.host || to.port != from.port)
      || nil != mine && originOf(to.absoluteString) != mine {
      return parts.string ?? link
    }
    return parts.percentEncodedPath + (nil == parts.percentEncodedQuery ? "" : "?" + parts.percentEncodedQuery!)
  }

  // The request goes to the link's path and query, on its base's origin
  // unless the link names another of the API's.
  static func follow(_ spec: Spec, _ next: String) {
    var rest = String(next.dropFirst(origin(next).count))
    if let hash = rest.firstIndex(of: "#") {
      rest = String(rest[..<hash])
    }
    let parts = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    let path = parts.isEmpty ? "" : String(parts[0])
    let rawquery = parts.count > 1 ? String(parts[1]) : ""

    let query = VMap()
    for pair in rawquery.split(separator: "&") {
      let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let key = unescape(String(kv[0]))
      query.entries[key] = .string(unescape(kv.count > 1 ? String(kv[1]) : ""))
    }
    for key in spec.authquery {
      query.entries[key] = gp(spec.query, key)
    }

    let other = originOf(next)
    spec.base = !other.isEmpty && other != originOf(spec.base) ? other : origin(spec.base)
    spec.prefix = ""
    spec.path = path
    spec.suffix = ""
    spec.followed = true
    spec.query = query
  }

  private static func unescape(_ text: String) -> String {
    let spaced = text.replacingOccurrences(of: "+", with: " ")
    return spaced.removingPercentEncoding ?? spaced
  }

  private func isList(_ ctx: Context) -> Bool {
    let opname = ctx.op?.name ?? ""
    let ops = foptStrList(options, "ops") ?? ["list"]
    return ops.contains(opname)
  }

  private func headerNum(_ headers: VMap?, _ name: String, _ paging: VMap, _ key: String) {
    let (v, has) = fheaderGet(headers, name)
    if !has {
      return
    }
    if let s = v.asString {
      let n = fparseInt(s, -1)
      if n >= 0 {
        paging.entries[key] = .int(Int64(n))
      }
      return
    }
    switch v {
    case .int(let n): paging.entries[key] = .int(n)
    case .double(let d): paging.entries[key] = .int(Int64(d))
    default: break
    }
  }
}
