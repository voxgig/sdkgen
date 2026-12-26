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
      PagingFeature.place(ctx, cursorParam).entries[cursorParam] = cursor
    } else if let paging = paging, let link = gp(paging, "next").asString,
      !PagingFeature.foreign(link, spec.base) {
      PagingFeature.follow(spec, link)
    } else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      var page = gp(paging, "nextPage")
      if isNil(page) { page = gp(paging, "page") }
      if isNil(page) && !PagingFeature.byCursor(ctx.point, cursorParam, pageParam) {
        page = .int(Int64(foptInt(options, "startPage", 1)))
      }
      PagingFeature.fill(ctx, pageParam, page)
    }

    if !isNil(fopt(options, "limit")) {
      PagingFeature.fill(ctx, limitParam, .int(Int64(foptInt(options, "limit", 0))))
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

    // The parts of a page the model finds in the answer. Each is read at its
    // path alone, and the others under their usual names in the body.
    let form = PagingFeature.form(ctx.point)

    let paging = VMap()
    paging.entries["hasMore"] = .bool(false)
    headerNum(headers, "x-page", paging, "page")
    num(PagingFeature.at(result, gp(form, "total")), paging, "totalCount")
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

    let mode = foptStr(options, "next", "auto")
    let next = PagingFeature.mark(PagingFeature.at(result, gp(form, "next")))
    if !isNil(next) {
      paging.entries[PagingFeature.isLink(next.asString, mode) ? "next" : "cursor"] = next
    }
    if !isNil(gp(form, "cursor")) {
      _ = paging.entries.removeValue(forKey: "cursor")
      let cursor = PagingFeature.mark(PagingFeature.at(result, gp(form, "cursor")))
      if !isNil(cursor) {
        paging.entries["cursor"] = cursor
      }
    }
    if let more = PagingFeature.at(result, gp(form, "more")).asBool {
      paging.entries["hasMore"] = .bool(more)
      explicitMore = true
    }

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if let bm = body.asMap {
      let next = gp(bm, "next")
      if isNil(gp(form, "next")) && !isNil(next) {
        if !PagingFeature.isLink(next.asString, mode) {
          if isNil(gp(form, "cursor")) { paging.entries["cursor"] = next }
        } else if isNil(gp(paging, "next")) {
          paging.entries["next"] = next
        }
      }
      if isNil(gp(form, "cursor")) {
        for name in ["next_cursor", "cursor", "nextCursor"] where !isNil(gp(bm, name)) {
          paging.entries["cursor"] = gp(bm, name)
        }
      }
      if isNil(gp(paging, "nextPage")) {
        var np = gp(bm, "nextPage")
        if isNil(np) { np = gp(bm, "next_page") }
        switch np {
        case .int, .double, .string: paging.entries["nextPage"] = np
        default: break
        }
      }
      for name in ["has_more", "hasMore"] where isNil(gp(form, "more")) {
        if let more = gp(bm, name).asBool {
          paging.entries["hasMore"] = .bool(more)
          explicitMore = true
        }
      }
    }

    // A link to another origin is recorded, never followed, and ends the walk.
    let base = ctx.spec?.base ?? option(ctx, OPTION["base"]).asString ?? ""
    if let link = gp(paging, "next").asString, let spec = ctx.spec {
      paging.entries["next"] = .string(PagingFeature.resolve(link, spec.url))
    }
    if let link = gp(paging, "next").asString, PagingFeature.foreign(link, base) {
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

  // Where the model says a list on this point puts the parts of a page.
  static func form(_ point: VMap?) -> VMap? { gpath(point, "transform", "page").asMap }

  // What the answer holds at a path the model writes between backticks.
  static func at(_ result: Result, _ path: Value) -> Value {
    guard let path = path.asString else { return .noval }
    let answer = mapv(("headers", .map(result.headers)), ("body", result.body))
    return getpath(answer, .string(path.replacingOccurrences(of: "`", with: "")))
  }

  // A cursor or a link is text or a number. An empty text is none, as a last
  // page's cursor often is.
  static func mark(_ val: Value) -> Value {
    val.isNumber || !(val.asString ?? "").isEmpty ? val : .noval
  }

  // Where a name travels: in the body where the route's body declares it,
  // else in the query.
  static func place(_ ctx: Context, _ name: String) -> VMap {
    let spec = ctx.spec!
    if !inBody(ctx.point, name) {
      return spec.query
    }
    if isNil(spec.body) {
      spec.body = .map(VMap())
    }
    return spec.body.asMap ?? spec.query
  }

  static func fill(_ ctx: Context, _ name: String, _ val: Value) {
    let to = place(ctx, name)
    if !isNil(val) && isNil(gp(to, name)) {
      to.entries[name] = val
    }
  }

  static func inBody(_ point: VMap?, _ name: String) -> Bool {
    (gp(point, "fields").asList?.items ?? []).contains { name == $0.asString }
  }

  static func declares(_ point: VMap?, _ name: String) -> Bool {
    let query = gpath(point, "args", "query").asList?.items ?? []
    return inBody(point, name)
      || query.contains { name == gp($0, "name").asString || name == gp($0, "orig").asString }
  }

  // A route that takes or answers a cursor and declares no page number starts
  // without one, since its server may refuse a parameter it does not declare.
  static func byCursor(_ point: VMap?, _ cursorParam: String, _ pageParam: String) -> Bool {
    !declares(point, pageParam)
      && (!isNil(gp(form(point), "cursor")) || declares(point, cursorParam))
  }

  private static let origin = try! NSRegularExpression(
    pattern: "^[a-z][a-z0-9+.-]*://[^/?#]*", options: [.caseInsensitive])

  private static func originOf(_ text: String) -> String {
    let range = NSRange(text.startIndex..., in: text)
    guard let m = origin.firstMatch(in: text, options: [], range: range),
          let r = Range(m.range, in: text) else {
      return ""
    }
    return String(text[r])
  }

  // Under the `next` option's default, a URL or an absolute path is a link and
  // anything else a cursor; `cursor` and `url` pin the reading.
  static func isLink(_ next: String?, _ mode: String) -> Bool {
    guard let next = next else { return false }
    return mode == "url" || (mode != "cursor" && (originOf(next) != "" || next.hasPrefix("/")))
  }

  static func foreign(_ link: String, _ base: String) -> Bool {
    let origin = originOf(link).lowercased()
    return origin != "" && origin != originOf(base).lowercased()
  }

  private static let scheme = try! NSRegularExpression(
    pattern: "^[a-z][a-z0-9+.-]*:", options: [.caseInsensitive])

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link. A link on that URL's origin comes back as its path and
  // query; an absolute link is left as the server wrote it.
  static func resolve(_ link: String, _ url: String) -> String {
    if url.isEmpty || nil != scheme.firstMatch(in: link, options: [], range: NSRange(link.startIndex..., in: link)) {
      return link
    }
    let holder = "http://placeholder.invalid" + (url.hasPrefix("/") ? "" : "/")
    guard let from = URL(string: originOf(url).isEmpty ? holder + url : url),
          let to = URL(string: link, relativeTo: from)?.absoluteURL,
          var parts = URLComponents(url: to, resolvingAgainstBaseURL: false) else {
      return link
    }
    parts.fragment = nil
    if to.scheme != from.scheme || to.host != from.host || to.port != from.port {
      return parts.string ?? link
    }
    return parts.percentEncodedPath + (nil == parts.percentEncodedQuery ? "" : "?" + parts.percentEncodedQuery!)
  }

  // The request goes to the link's path and query, on the SDK's own origin.
  static func follow(_ spec: Spec, _ next: String) {
    var rest = String(next.dropFirst(originOf(next).count))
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

    spec.base = originOf(spec.base)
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
    num(fheaderGet(headers, name).0, paging, key)
  }

  private func num(_ v: Value, _ paging: VMap, _ key: String) {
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
