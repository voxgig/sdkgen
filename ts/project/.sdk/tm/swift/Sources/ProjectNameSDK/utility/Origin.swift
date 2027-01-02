// ProjectName SDK utility: origin - the API's origins, and the bare request
// sent to any other.

import Foundation

private let defaultPort: [String: Int] = ["ws": 80, "wss": 443, "ftp": 21]

// As a URL's origin is written: the scheme and host in lower case, and the
// port where it is not the scheme's own. A URL that does not parse, or is
// relative, names none; one of a scheme without an origin names "null".
func originOf(_ url: String) -> String {
  guard let read = readUrl(nil, url) else {
    return ""
  }
  if read.scheme == "http" || read.scheme == "https" {
    return read.origin
  }
  guard let parts = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
    let scheme = parts.scheme?.lowercased()
  else {
    return ""
  }
  guard let own = defaultPort[scheme], let host = parts.host, !host.isEmpty else {
    return "null"
  }
  let name = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
  let port = parts.port.map { $0 == own ? "" : ":\($0)" } ?? ""
  return scheme + "://" + name.lowercased() + port
}

// The origins a link declares for itself; the model's bn.link.origins.
func linkOrigins(_ link: Value) -> [Value] {
  gp(link, "origins").asList?.items ?? []
}

private let serverVariable = try! NSRegularExpression(pattern: "\\{([^{}]+)\\}")
// A variable that opens the URL stands for its origin, as apidef reads it.
private let originVariable = try! NSRegularExpression(pattern: "^\\{[^{}]+\\}($|[/?#])")
private let networkPart = try! NSRegularExpression(
  pattern: "^([a-z][a-z0-9+.-]*:)?//", options: [.caseInsensitive])
private let schemePart = try! NSRegularExpression(
  pattern: "^[a-z][a-z0-9+.-]*:", options: [.caseInsensitive])

private func matches(_ re: NSRegularExpression, _ text: String) -> Bool {
  nil != re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
}

private func ownText(_ map: Value, _ name: String) -> String {
  gp(map, name).asString ?? ""
}

// A point's server as the client reaches it: each variable at the caller's
// value by its name, else its default, else, in test mode, a stand-in.
func serverUrl(_ ctx: Context?, _ server: Value) -> (url: String, missing: [String]) {
  let given = gp(option(ctx, DERIVED.server), "variable")
  let testmode = option(ctx, DERIVED.testmode) == .bool(true)
  var missing: [String] = []
  let template = gp(server, "template").asString ?? ""
  let declared = template.isEmpty ? gp(server, "url").asString ?? "" : template
  var url = ""
  var at = declared.startIndex
  for found in serverVariable.matches(in: declared, range: NSRange(declared.startIndex..., in: declared)) {
    guard let whole = Range(found.range, in: declared), let named = Range(found.range(at: 1), in: declared)
    else {
      continue
    }
    let name = String(declared[named])
    var value = ownText(given, name)
    if value.isEmpty {
      value = ownText(gp(server, "variables"), name)
    }
    if value.isEmpty && testmode {
      value = "test-" + name
    }
    if value.isEmpty {
      missing.append(name)
      value = String(declared[whole])
    }
    url += String(declared[at..<whole.lowerBound]) + value
    at = whole.upperBound
  }
  url += String(declared[at...])
  if !missing.isEmpty {
    return (url, missing)
  }
  if matches(originVariable, declared) && !matches(networkPart, url) && !url.hasPrefix("/") {
    url = "https://" + url
  }
  let base = option(ctx, OPTION["base"]).asString ?? ""
  if !url.isEmpty && !matches(schemePart, url) {
    url = resolveLocation(base, url) ?? url
  }
  return (url, missing)
}

// The API's origins: the client's base, a server the point declares, an
// origin the link declares, and, without a base, a direct() call's URL. A
// server with a variable left names none.
func apiOrigin(_ ctx: Context?, _ url: String?, _ link: Value = .noval) -> Bool {
  let origin = url.map { originOf($0) } ?? ""
  if origin.isEmpty || "null" == origin {
    return false
  }
  let base = nil == ctx ? Value.noval : option(ctx, OPTION["base"])
  var declared: [Value] = [base]
  for server in gp(ctx?.point, "servers").asList?.items ?? [] {
    let filled = serverUrl(ctx, server)
    if filled.missing.isEmpty {
      declared.append(.string(filled.url))
    }
  }
  declared += linkOrigins(link)
  if (base.asString ?? "").isEmpty, let held = ctx?.out["direct"], let direct = held as? VMap {
    declared.append(gp(direct, "path"))
  }
  return declared.contains { one in
    guard let given = one.asString, !given.contains("{"), !given.contains("}") else {
      return false
    }
    return origin == originOf(given)
  }
}

// The link whose URL a transfer is at: its definition's, else its call's.
func linkOf(_ ctx: Context?, _ fetchdef: VMap? = nil) -> Value {
  gp(gp(fetchdef, "transfer").asMap ?? callTransfer(ctx), "link")
}

// What a bare request was built with. Its fields cannot change, and a call
// finds its own by identity.
final class BareRecord {
  let url: String
  let method: String
  let headers: [String: String]

  init(_ url: String, _ method: String, _ headers: [String: String]) {
    self.url = url
    self.method = method
    self.headers = headers
  }
}

// A bare request's "bare" key holds its URL, method and headers as built,
// and bareRequest records the same on its call, so a wrapper that rebuilds
// the definition does not lose it. No wrapper signs it or adds to it, and it
// is refused unless all three still read as built.
@discardableResult
func markBare(_ url: String, _ fetchdef: VMap) -> VMap {
  fetchdef.entries["bare"] = .nat(BareRecord(url, methodOf(fetchdef),
    headerRecord(gp(fetchdef, "headers")) ?? [:]))
  return fetchdef
}

func isBare(_ fetchdef: VMap?) -> Bool {
  gp(fetchdef, "bare").asNative is BareRecord
}

// The client's own tls trust judges the API's origins, and where a request that
// is not bare began, as its credentials went there.
func trustHolds(_ ctx: Context?, _ url: String, _ first: String, _ fetchdef: VMap?) -> Bool {
  (!isBare(fetchdef) && originOf(first) == originOf(url)) || apiOrigin(ctx, url, linkOf(ctx, fetchdef))
}

private func bareCalls(_ ctx: Context?, _ name: String) -> [BareRecord] {
  guard let held = ctx?.out[name], let calls = held as? [BareRecord] else {
    return []
  }
  return calls
}

// The call's bare requests under way, and the last that went to each URL.
func bareSent(_ ctx: Context, _ record: BareRecord, _ over: Bool) {
  let live = bareCalls(ctx, "bare").filter { $0 !== record }
  ctx.out["bare"] = over ? live : live + [record]
  if !over {
    ctx.out["bared"] = bareCalls(ctx, "bared").filter { $0.url != record.url } + [record]
  }
}

// The record of a bare request: its definition's, else its call's latest for
// the URL, an ended one too: an attempt given up on can still come. One to
// neither such a URL nor one of the API's origins is bare with its URL changed.
func bareOf(_ ctx: Context?, _ url: String, _ fetchdef: VMap?) -> BareRecord? {
  if let record = gp(fetchdef, "bare").asNative as? BareRecord {
    return record
  }
  let live = bareCalls(ctx, "bare")
  let calls = bareCalls(ctx, "bared") + live
  if let same = calls.last(where: { url == $0.url }) {
    return same
  }
  let named = !live.isEmpty || !["", "null"].contains(originOf(url))
  return named && !apiOrigin(ctx, url, linkOf(ctx, fetchdef)) ? calls.last : nil
}

private func methodOf(_ fetchdef: VMap) -> String {
  let method = gp(fetchdef, "method").asString ?? ""
  return (method.isEmpty ? "GET" : method).uppercased()
}

// As the transport reads headers: a map, each name in lower case and the
// last of its spellings winning, a null value left unsent, any other as the
// text that goes out. A container that is not a map cannot be read.
func headerRecord(_ headers: Value) -> [String: String]? {
  if isNil(headers) {
    return [:]
  }
  guard let map = headers.asMap else {
    return nil
  }
  var out: [String: String] = [:]
  for (name, value) in map.entries {
    out[name.lowercased()] = isNil(value) ? nil : headerText(name, value)
  }
  return out
}

func bareRefusal(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                 _ built: BareRecord) -> ProjectNameError? {
  let changed = url != built.url ? "URL" : methodOf(fetchdef) != built.method ? "method" : nil
  if let changed = changed {
    return ctx.makeError("binary_link_refused",
      "a request to another origin had its " + changed + " changed after it was built")
  }
  guard let now = headerRecord(gp(fetchdef, "headers")) else {
    return ctx.makeError("binary_link_refused",
      "a request to another origin carries headers that cannot be read")
  }
  let names = Set(built.headers.keys).union(now.keys).filter { built.headers[$0] != now[$0] }.sorted()
  return names.isEmpty ? nil : ctx.makeError("binary_link_refused",
    "a request to another origin had its headers changed after it was built: "
      + names.joined(separator: ", "))
}

// A bare request as sent, with its own headers, else refused; any other
// request as it is. Its session keeps no cookie and reads no stored
// credential, so there is nothing further to leave out.
func bareChecked(_ ctx: Context, _ url: String, _ fetchdef: VMap) throws -> VMap {
  guard let bare = bareOf(ctx, url, fetchdef) else {
    return fetchdef
  }
  if let refused = bareRefusal(ctx, url, fetchdef, bare) {
    throw refused
  }
  let headers = VMap()
  for (name, value) in bare.headers.sorted(by: { $0.key < $1.key }) {
    headers.entries[name] = .string(value)
  }
  let checked = VMap(fetchdef.entries)
  checked.entries["headers"] = .map(headers)
  checked.entries["bare"] = .nat(bare)
  return checked
}

// The check in front of the transport the client installed: its own, the
// test feature's mock or a caller's fetcher.
func bareGuard(_ inner: @escaping FetcherFunc) -> FetcherFunc {
  return { ctx, url, fetchdef in try inner(ctx, url, bareChecked(ctx, url, fetchdef)) }
}
