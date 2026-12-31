// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals - a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) - and records them on `ctx.result.paging` and `ctrl.paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`) and the start page (`startPage`) are the
// model's where no option sets them.

import Foundation

public final class PagingFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._paging record).
  private let lock = NSLock()
  public var last: VMap?

  // What the next page can be asked for with, best first.
  private static let parts = ["cursor", "next", "nextPage"]

  // The places of a next page in a body. A body with one of them, even an empty
  // one, says there whether a page follows, and its counts are not read.
  private static let places = [
    "next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page", "hasMore", "has_more",
  ]

  private static let pages = [
    "totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page",
    "numPages", "num_pages", "pages",
  ]

  private static let sizes = [
    "pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page", "limit",
  ]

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

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    let paging = ctx.ctrl.paging

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec.body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if PagingFeature.graphql(ctx.point) {
      graphqlPreRequest(ctx, paging)
      return
    }

    let link = gp(paging, "next").asString ?? ""
    let linked = !link.isEmpty && !PagingFeature.foreign(ctx, link)
    let part = order(ctx.point).first { "next" == $0 ? linked : !isNil(gp(paging, $0)) }

    if "cursor" == part {
      let name = param(ctx.point, "cursor")
      PagingFeature.place(ctx, name).entries[name] = gp(paging, "cursor")
    } else if "next" == part {
      ctx.out["paging"] = vm(("origin", .string(originOf(spec.base))))
      PagingFeature.follow(spec, link)
    } else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      let pageParam = param(ctx.point, "nextPage")
      var page = gp(paging, "nextPage")
      if isNil(page) { page = gp(paging, "page") }
      if isNil(page), let number = first(ctx.point) { page = .int(number) }
      PagingFeature.fill(ctx, pageParam, page)
    }

    if !isNil(fopt(options, "limit")) {
      PagingFeature.fill(ctx, param(ctx.point, "limit"), .int(Int64(foptInt(options, "limit", 0))))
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
    read(ctx, false)
  }

  // Only now are the records of a page unwrapped, and one without any ends a
  // scroll.
  public override func preDone(_ ctx: Context) {
    guard let result = ctx.result, nil != result.paging, let records = result.resdata.asList else {
      return
    }
    if records.items.isEmpty {
      read(ctx, true)
    }
  }

  private func read(_ ctx: Context, _ empty: Bool) {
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
    let answer = mapv(("headers", .map(headers)), ("body", body))
    let ownCursor = !isNil(gp(form, "cursor"))
    let ownNext = !isNil(gp(form, "next"))
    let ownMore = !isNil(gp(form, "more"))

    let paging = VMap()
    paging.entries["hasMore"] = .bool(false)
    headerNum(headers, "x-page", paging, "page")
    PagingFeature.num(PagingFeature.at(answer, gp(form, "total")), paging, "totalCount")
    headerNum(headers, "x-total-count", paging, "totalCount")
    headerNum(headers, "x-next-page", paging, "nextPage")
    PagingFeature.set(paging, "nextPage", PagingFeature.nextMark(gp(paging, "nextPage")))

    // Link: <...>; rel="next"
    let (link, hasLink) = fheaderGet(headers, "link")
    if hasLink, let ls = link.asString {
      let range = NSRange(ls.startIndex..., in: ls)
      if let m = PagingFeature.linkNextRe.firstMatch(in: ls, options: [], range: range),
        m.numberOfRanges > 1, let g = Range(m.range(at: 1), in: ls) {
        PagingFeature.set(paging, "next", PagingFeature.mark(.string(String(ls[g]))))
      }
    }

    // Whether another page follows, where the answer states it.
    var explicitMore: Bool? = nil

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    if let page = gpath(ctx.point, "graphql", "page").asMap, nil != body.asMap {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      var conn = PagingFeature.at(body, gp(page, "connpath"))
      if isNil(conn) { conn = body }
      PagingFeature.set(paging, "cursor", PagingFeature.mark(PagingFeature.at(conn, gp(page, "cursor"))))
      explicitMore = PagingFeature.at(conn, gp(page, "more")).asBool
    }

    // A `next` is a link, the number of a page, a cursor, or whether one follows.
    let bm = body.asMap
    let mode = foptStr(options, "next", "auto")
    let held = ownNext ? PagingFeature.at(answer, gp(form, "next")) : gp(bm, "next")
    let next = cursorOf(ctx.point, held)
    if let href = PagingFeature.linkOf(held, mode) {
      if ownNext || isNil(gp(paging, "next")) {
        paging.entries["next"] = .string(href)
      }
    } else if nil != PagingFeature.whole(next) && byNumber(ctx.point) {
      if isNil(gp(paging, "nextPage")) { PagingFeature.num(next, paging, "nextPage") }
    } else if !isNil(next) {
      paging.entries["cursor"] = next
    }
    if ownCursor {
      let cursor = PagingFeature.at(answer, gp(form, "cursor"))
      PagingFeature.set(paging, "cursor", cursorOf(ctx.point, cursor))
    }
    explicitMore = (ownMore ? PagingFeature.at(answer, gp(form, "more")) : held).asBool ?? explicitMore

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if !ownCursor {
      // Beside a next cursor, even an empty one, `cursor` names the page at hand.
      let beside = PagingFeature.has(bm, "nextCursor") || PagingFeature.has(bm, "next_cursor")
      for name in beside ? ["next_cursor", "nextCursor"] : ["cursor"] {
        let cursor = cursorOf(ctx.point, gp(bm, name))
        if !isNil(cursor) { paging.entries["cursor"] = cursor }
      }
    }
    var number = PagingFeature.nextMark(gp(bm, "nextPage"))
    if isNil(number) { number = PagingFeature.nextMark(gp(bm, "next_page")) }
    if nil == PagingFeature.whole(number), let along = PagingFeature.linkOf(gp(bm, "nextPage"), mode)
      ?? PagingFeature.linkOf(gp(bm, "next_page"), mode)
    {
      if !ownNext && isNil(gp(paging, "next")) { paging.entries["next"] = .string(along) }
    } else if isNil(gp(paging, "nextPage")) {
      PagingFeature.set(paging, "nextPage", number)
    }
    if !ownMore {
      explicitMore = gp(bm, "hasMore").asBool ?? gp(bm, "has_more").asBool ?? explicitMore
    }

    // A link to an origin that is not the API's is recorded, never followed,
    // and ends the walk.
    if let link = gp(paging, "next").asString, let spec = ctx.spec {
      paging.entries["next"] = .string(PagingFeature.resolve(link, spec.url, home(ctx)))
    }
    if let link = gp(paging, "next").asString, PagingFeature.foreign(ctx, link) {
      paging.entries["foreign"] = .string(link)
      _ = paging.entries.removeValue(forKey: "next")
    }

    // An unchanged cursor is no next one where no record came with it, or where
    // the link that was followed held it.
    let followed = ctx.spec?.followed ?? false
    if (empty || followed) && same(ctx, "cursor", gp(paging, "cursor")) {
      _ = paging.entries.removeValue(forKey: "cursor")
    }

    // What the server states wins over what a cursor implies: a last page
    // normally carries both an end cursor and `hasNextPage: false`.
    let found = PagingFeature.has(paging, "foreign")
      || PagingFeature.parts.contains { !isNil(gp(paging, $0)) }
    if explicitMore ?? (found || (!empty && counts(ctx, answer, paging))) {
      if !found, let after = pageAfter(ctx) {
        paging.entries["nextPage"] = .int(after)
      }
      advance(ctx, paging)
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

  // What a value holds at a path, which the model writes between backticks. The
  // last name can hold dots, as `@odata.nextLink` does.
  static func at(_ val: Value, _ path: Value) -> Value {
    guard let path = path.asString, !path.isEmpty else { return .noval }
    var held = val
    var rest = path.replacingOccurrences(of: "`", with: "")
    while isNil(gp(held, rest)), let dot = rest.firstIndex(of: ".") {
      held = gp(held, String(rest[..<dot]))
      rest = String(rest[rest.index(after: dot)...])
    }
    return gp(held, rest)
  }

  static func graphql(_ point: VMap?) -> Bool { "graphql" == gp(point, "kind").asString }

  static func has(_ map: VMap?, _ name: String) -> Bool { nil != map?.entries[name] }

  // A part of the record that is none leaves it.
  static func set(_ paging: VMap, _ part: String, _ val: Value) {
    if isNil(val) {
      _ = paging.entries.removeValue(forKey: part)
    } else {
      paging.entries[part] = val
    }
  }

  // A link, a page number or a count is text or a number. A last page often
  // holds blank text where the others hold a cursor.
  static func mark(_ val: Value) -> Value {
    let text = (val.asString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return val.isNumber || !text.isEmpty ? val : .noval
  }

  // What stands for a next page. A scan that is over holds 0 there.
  static func nextMark(_ val: Value) -> Value {
    "0" == stringify(val) ? .noval : mark(val)
  }

  // A whole number, or text of digits alone.
  static func whole(_ val: Value) -> Int64? {
    let text = stringify(mark(val))
    let digits = !text.isEmpty && text.utf8.count <= 18 && text.utf8.allSatisfy { 48 <= $0 && $0 <= 57 }
    return digits ? Int64(text) : nil
  }

  // The link a value holds, if any. HAL writes one as an object.
  static func linkOf(_ val: Value, _ mode: String) -> String? {
    if let map = val.asMap {
      return mark(gp(map, "href")).asString ?? mark(gp(map, "url")).asString ?? mark(gp(map, "uri")).asString
    }
    let next = nextMark(val).asString
    return isLink(next, mode) ? next : nil
  }

  // Text or a number, and an object or a list too where the body carries it.
  private func cursorOf(_ point: VMap?, _ val: Value) -> Value {
    if isnode(val) && !isempty(val) && PagingFeature.inBody(point, param(point, "cursor")) {
      return val
    }
    return PagingFeature.nextMark(val)
  }

  // Whether a number in `next` is that of a page: the route takes one, and no
  // cursor.
  private func byNumber(_ point: VMap?) -> Bool {
    "cursor" != foptStr(options, "next", "auto")
      && PagingFeature.declares(point, param(point, "nextPage"))
      && !PagingFeature.declares(point, param(point, "cursor"))
  }

  // What a route calls a part: an option's name for it, else the model's.
  private func param(_ point: VMap?, _ part: String) -> String {
    if "cursor" == part && PagingFeature.graphql(point) {
      return foptStr(options, "afterVar", "after")
    }
    let kind = "nextPage" == part ? "page" : part
    let names = foptMap(PagingFeature.form(point), "param")
    return foptStr(options, kind + "Param", foptStr(names, kind, kind))
  }

  private func start(_ point: VMap?) -> Int64 {
    Int64(foptInt(options, "startPage", foptInt(PagingFeature.form(point), "start", 1)))
  }

  // The number that asks for the first page, where the route declares one or an
  // option does. Else none, as a server may refuse what it does not declare.
  private func first(_ point: VMap?) -> Int64? {
    let cursor = !isNil(gp(PagingFeature.form(point), "cursor"))
      || PagingFeature.declares(point, param(point, "cursor"))
    let set = !isNil(fopt(options, "pageParam")) || !isNil(fopt(options, "startPage"))
    let asks = PagingFeature.declares(point, param(point, "nextPage")) || (set && !cursor)
    return asks ? start(point) : nil
  }

  // The parts a route can be asked with, best first. A link holds its own
  // request, and a server may ignore a name that its route does not declare.
  private func order(_ point: VMap?) -> [String] {
    let known = PagingFeature.parts.filter {
      "next" == $0 || PagingFeature.declares(point, param(point, $0))
    }
    if PagingFeature.graphql(point) { return known.filter { "cursor" == $0 } }
    return known + PagingFeature.parts.filter { !known.contains($0) }
  }

  private func asked(_ ctx: Context, _ part: String) -> Value {
    guard let spec = ctx.spec else { return .noval }
    let name = param(ctx.point, part)
    if PagingFeature.graphql(ctx.point) { return gp(gp(spec.body, "variables"), name) }
    if let body = spec.body.asMap, PagingFeature.inBody(ctx.point, name) { return gp(body, name) }
    return gp(spec.query, name)
  }

  // Whether a part holds what the request just answered was asked for with.
  private func same(_ ctx: Context, _ part: String, _ val: Value) -> Bool {
    if "next" == part, let link = val.asString { return repeats(ctx, link) }
    let was = asked(ctx, part)
    return !isNil(was) && !isNil(val) && stringify(was) == stringify(val)
  }

  // The walk goes on with the first part that asks for something new, else with
  // the cursor of a scroll. A part that comes before it leaves the record.
  private func advance(_ ctx: Context, _ paging: VMap) {
    let given = order(ctx.point).filter { !isNil(gp(paging, $0)) }
    var go = given.first { !same(ctx, $0, gp(paging, $0)) }
    if nil == go && given.contains("cursor")
      && PagingFeature.declares(ctx.point, param(ctx.point, "cursor")) {
      go = "cursor"
    }
    paging.entries["hasMore"] = .bool(nil != go)
    if nil == go {
      paging.entries["unreachable"] = .bool(true)
      return
    }
    for part in given.prefix(while: { $0 != go }) {
      _ = paging.entries.removeValue(forKey: part)
    }
  }

  // The page after the one asked for, on a route that takes a page number.
  private func pageAfter(_ ctx: Context) -> Int64? {
    if PagingFeature.graphql(ctx.point)
      || !PagingFeature.declares(ctx.point, param(ctx.point, "nextPage")) {
      return nil
    }
    guard let page = PagingFeature.numOf(asked(ctx, "nextPage")) else { return nil }
    return page + 1
  }

  // Whether the counts in an answer leave a page after this one: the number of
  // pages, else a page's size and the total.
  private func counts(_ ctx: Context, _ answer: Value, _ paging: VMap) -> Bool {
    let form = PagingFeature.form(ctx.point)
    let headers = gp(answer, "headers").asMap
    let body = gp(answer, "body").asMap
    guard let after = pageAfter(ctx) else { return false }
    for part in ["cursor", "next", "more"] where !isNil(gp(form, part)) { return false }
    for name in ["link", "x-next-page"] where fheaderGet(headers, name).1 { return false }
    for name in PagingFeature.places where PagingFeature.has(body, name) { return false }

    func count(_ part: String, _ names: [String]) -> Int64? {
      let path = gp(form, part)
      if !isNil(path) { return PagingFeature.whole(PagingFeature.at(answer, path)) }
      return names.lazy.compactMap { PagingFeature.whole(gp(body, $0)) }.first
    }
    let asked = after - start(ctx.point)
    if let pages = count("pages", PagingFeature.pages) { return asked < pages }
    let size = count("size", PagingFeature.sizes) ?? 0
    let total = PagingFeature.numOf(gp(paging, "totalCount")) ?? 0
    return 0 < size && Double(asked) * Double(size) < Double(total)
  }

  // The operation's own origin, on a request that followed a link.
  private func home(_ ctx: Context) -> String {
    let followed = ctx.out["paging"].flatMap { $0 as? VMap }
    return gp(followed, "origin").asString ?? ""
  }

  // Whether following a link would send the request just answered once more. One
  // that names no origin is on the base's own.
  private func repeats(_ ctx: Context, _ link: String) -> Bool {
    guard let spec = ctx.spec, !spec.url.isEmpty else { return false }
    let home = self.home(ctx).isEmpty ? originOf(spec.url) : self.home(ctx)
    return own(ctx, spec.url, home) == own(ctx, link, home)
  }

  // A URL's path and its query in order, without the credential and with the
  // page size a followed link is given, and its origin.
  private func own(_ ctx: Context, _ text: String, _ home: String) -> [String] {
    let auth = ctx.spec?.authquery ?? []
    let (path, query) = PagingFeature.split(text)
    let limitParam = param(ctx.point, "limit")
    var pairs = query
    if !isNil(fopt(options, "limit")) && !query.contains(where: { limitParam == $0.0 }) {
      pairs.append((limitParam, String(foptInt(options, "limit", 0))))
    }
    let kept = pairs.filter { !auth.contains($0.0) }.map { $0.0 + "=" + $0.1 }
    let origin = originOf(text)
    return kept.sorted() + [String(path.drop(while: { "/" == $0 })), origin.isEmpty ? home : origin]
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
    let vars = gpath(point, "graphql", "vars").asList?.items ?? []
    return inBody(point, name) || (query + vars).contains {
      name == gp($0, "name").asString || name == gp($0, "orig").asString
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
  static func resolve(_ link: String, _ url: String, _ own: String = "") -> String {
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
    let plain = bare || own.isEmpty
    if plain && (to.scheme != from.scheme || to.host != from.host || to.port != from.port)
      || !plain && originOf(to.absoluteString) != own {
      return parts.string ?? link
    }
    return parts.percentEncodedPath + (nil == parts.percentEncodedQuery ? "" : "?" + parts.percentEncodedQuery!)
  }

  // A URL's path as it is written, and its query decoded.
  private static func split(_ text: String) -> (String, [(String, String)]) {
    var rest = String(text.dropFirst(origin(text).count))
    if let hash = rest.firstIndex(of: "#") {
      rest = String(rest[..<hash])
    }
    let parts = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    let path = parts.isEmpty ? "" : String(parts[0])
    let rawquery = parts.count > 1 ? String(parts[1]) : ""

    var query: [(String, String)] = []
    for pair in rawquery.split(separator: "&") {
      let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      query.append((unescape(String(kv[0])), unescape(kv.count > 1 ? String(kv[1]) : "")))
    }
    return (path, query)
  }

  // The request goes to the link's path and query, on its base's origin
  // unless the link names another of the API's. A name that the link repeats
  // holds a list.
  static func follow(_ spec: Spec, _ next: String) {
    let (path, pairs) = split(next)
    let query = VMap()
    for (key, val) in pairs {
      switch query.entries[key] {
      case .list(let named)?:
        named.items.append(.string(val))
      case let held?:
        query.entries[key] = .list(VList([held, .string(val)]))
      case nil:
        query.entries[key] = .string(val)
      }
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
    PagingFeature.num(fheaderGet(headers, name).0, paging, key)
  }

  private static func numOf(_ v: Value) -> Int64? {
    if let s = v.asString {
      let n = fparseInt(s, -1)
      return n < 0 ? nil : Int64(n)
    }
    switch v {
    case .int(let n): return n
    case .double(let d): return Int64(exactly: d.rounded(.towardZero))
    default: return nil
    }
  }

  private static func num(_ v: Value, _ paging: VMap, _ key: String) {
    if let n = numOf(v) {
      paging.entries[key] = .int(n)
    }
  }
}
