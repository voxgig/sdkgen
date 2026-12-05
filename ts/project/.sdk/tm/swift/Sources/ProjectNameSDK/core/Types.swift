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
