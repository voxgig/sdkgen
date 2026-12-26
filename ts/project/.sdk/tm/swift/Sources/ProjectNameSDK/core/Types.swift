// ProjectName SDK - core contracts.

import Foundation

// The minimal entity contract the pipeline depends on (list-wrapping in
// MakeResult, feature hooks). Concrete entity classes derive from
// ProjectNameEntityBase which implements this.
public protocol Entity: AnyObject {
  func getName() -> String
  func make() -> Entity
  @discardableResult func data(_ newdata: Value?) -> Value
  @discardableResult func matchv(_ newmatch: Value?) -> Value
}

public extension Entity {
  @discardableResult func data() -> Value { data(nil) }
  @discardableResult func matchv() -> Value { matchv(nil) }
}

// One entry of a point's `args.params`, as the model declares it.
public struct ParamDef {
  public var name: String
  public var orig: String
  public var type: String
  public var kind: String
  public var reqd: Bool
  public var example: Value?

  public init(name: String, orig: String = "", type: String = "", kind: String = "",
              reqd: Bool = false, example: Value? = nil) {
    self.name = name
    self.orig = orig
    self.type = type
    self.kind = kind
    self.reqd = reqd
    self.example = example
  }

  public init(_ pd: VMap) {
    let example = gp(pd, "example")
    self.init(
      name: gp(pd, "name").asString ?? "",
      orig: gp(pd, "orig").asString ?? "",
      type: gp(pd, "type").asString ?? "",
      kind: gp(pd, "kind").asString ?? "",
      reqd: gp(pd, "reqd").asBool ?? false,
      example: isNil(example) ? nil : example)
  }
}

// Transport function: performs the HTTP (or mock) request. Returns a
// transport-shaped response map (Value.map):
//   { status, statusText, headers, json: .nat(()->Value), body }
// Throws (typically ProjectNameError) on transport-level failure. A returned
// `.noval` mirrors the go pipeline's (nil, nil) "no response".
public typealias FetcherFunc = (Context, String, VMap) throws -> Value

// One option of the table make-options builds: its slot, the path a caller
// sets it at, the earlier paths a caller is refused at, its flags, and why no
// scheme of the SDK reads it, where none does.
public struct OptionEntry {
  public let id: String
  public let slot: Int
  public let path: String
  public let home: String?
  public let was: [String]
  public let active: Bool
  public let required: Bool
  public let secret: Bool
  public let retired: String?
  public let earlier: OptionEarlier?
  // `default` is a Swift keyword, so the default is dflt.
  public let dflt: Value
  public let example: Value
  public let feature: String?
  public let key: String?
  public let unused: String?

  // An entry as the generated schema carries it.
  init(_ id: String, _ entry: Value) {
    self.id = id
    slot = Int(gp(entry, "slot").asDouble ?? -1)
    path = gp(entry, "path").asString ?? id
    home = gp(entry, "home").asString
    was = (gp(entry, "was").asList?.items ?? []).compactMap { $0.asString }
    active = gp(entry, "active") == .bool(true)
    required = gp(entry, "required") == .bool(true)
    secret = gp(entry, "secret") == .bool(true)
    retired = gp(entry, "retired").asString
    earlier = OptionEarlier(gp(entry, "earlier"))
    dflt = entry.asMap?.entries["default"] ?? .noval
    example = entry.asMap?.entries["example"] ?? .noval
    feature = gp(entry, "feature").asString
    key = gp(entry, "key").asString
    unused = gp(entry, "unused").asString
  }
}

// A value of kind `from` at `at`, refused with `code` and `text`.
public struct OptionEarlier {
  public let at: String
  public let from: String
  public let code: String
  public let text: String

  init?(_ earlier: Value) {
    guard earlier.isMap else { return nil }
    at = gp(earlier, "at").asString ?? ""
    from = gp(earlier, "from").asString ?? ""
    code = gp(earlier, "code").asString ?? ""
    text = gp(earlier, "text").asString ?? ""
  }
}
