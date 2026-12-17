// ProjectName SDK utility: origin - the API's origins, and the bare request
// sent to any other.

import Foundation

private let defaultPort: [String: Int] = ["http": 80, "https": 443, "ws": 80, "wss": 443, "ftp": 21]

// As a URL's origin is written: the scheme and host in lower case, and the
// port where it is not the scheme's own. A URL that does not parse, and one
// of a scheme that has no origin, name none.
func originOf(_ url: String) -> String {
  guard let parts = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
    let scheme = parts.scheme?.lowercased(), let own = defaultPort[scheme],
    let host = parts.host, !host.isEmpty
  else {
    return ""
  }
  let name = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
  let port = parts.port.map { $0 == own ? "" : ":\($0)" } ?? ""
  return scheme + "://" + name.lowercased() + port
}

// The origins a link declares for itself; the model's bn.link.origins.
func linkOrigins(_ link: Value) -> [Value] {
  gp(link, "origins").asList?.items ?? []
}

// The API's origins: the client's base, a server the context's point
// declares, and an origin the link declares, compared by exact origin. A URL
// that does not parse, and a server still naming a variable, name none.
func apiOrigin(_ ctx: Context?, _ url: String?, _ link: Value = .noval) -> Bool {
  let origin = url.map { originOf($0) } ?? ""
  if origin.isEmpty {
    return false
  }
  var declared: [Value] = [nil == ctx ? .noval : option(ctx, OPTION["base"])]
  declared += (gp(ctx?.point, "servers").asList?.items ?? []).map { gp($0, "url") }
  declared += linkOrigins(link)
  return declared.contains { one in
    guard let given = one.asString, !given.contains("{"), !given.contains("}") else {
      return false
    }
    return origin == originOf(given)
  }
}

// A bare request is a fetch definition whose "bare" key holds its headers as
// the transport reads them. No wrapper adds to it, signs it or answers its
// refusal with a credential; the base transport refuses it unless its
// headers still read the same, and sends that record.
@discardableResult
func markBare(_ fetchdef: VMap) -> VMap {
  fetchdef.entries["bare"] = .nat(headerRecord(gp(fetchdef, "headers")) ?? [String: String]())
  return fetchdef
}

func isBare(_ fetchdef: VMap?) -> Bool {
  gp(fetchdef, "bare").asNative is [String: String]
}

func bareHeaders(_ fetchdef: VMap?) -> [String: String] {
  gp(fetchdef, "bare").asNative as? [String: String] ?? [:]
}

// As the transport reads headers: a map, each name in lower case and the
// last of its spellings winning, a null value left unsent. A value that is
// not text, or a container that is not a map, cannot be read.
func headerRecord(_ headers: Value) -> [String: String]? {
  if isNil(headers) {
    return [:]
  }
  guard let map = headers.asMap else {
    return nil
  }
  var out: [String: String] = [:]
  for (name, value) in map.entries where !isNil(value) {
    guard let text = value.asString else {
      return nil
    }
    out[name.lowercased()] = text
  }
  return out
}

func bareRefusal(_ ctx: Context, _ fetchdef: VMap) -> ProjectNameError? {
  let built = bareHeaders(fetchdef)
  guard let now = headerRecord(gp(fetchdef, "headers")) else {
    return ctx.makeError("binary_link_refused",
      "a request to another origin carries headers that cannot be read")
  }
  let names = Set(built.keys).union(now.keys).filter { built[$0] != now[$0] }.sorted()
  return names.isEmpty ? nil : ctx.makeError("binary_link_refused",
    "a request to another origin had its headers changed after it was built: "
      + names.joined(separator: ", "))
}
