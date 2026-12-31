// ProjectName SDK - typed view over an endpoint (point) definition.

import Foundation

public final class Point {
  public var args: VMap
  public var rename: VMap
  public var method: String = ""
  public var orig: String = ""
  public var parts: VList = VList()
  public var params: VList? = nil
  public var select: VMap? = nil
  // Absent in config means ACTIVE: emission drops `active: true` as a
  // default (sdkgen L0), so only an explicit `active: false` turns a point off.
  public var active: Bool = true
  public var relations: VList? = nil
  public var alias: VMap = VMap()
  public var transform: VMap = VMap()
  // The fields a list, load or remove sends in a request body.
  public var fields: VList? = nil
  // The operation's declared servers, which the request goes to the first of
  // unless the caller gave a base: origins of the API for this point alone.
  // Each is a map of url, template and variables.
  public var servers: VList? = nil
  public var links: VList? = nil

  public init(_ pointmap: VMap?) {
    args = VMap()
    args.entries["params"] = .list([])
    rename = VMap()
    rename.entries["params"] = .map(VMap())

    let pm: Value = pointmap == nil ? .noval : .map(pointmap!)
    if let am = getprop(pm, .string("args")).asMap { args = am }
    if let rm = getprop(pm, .string("rename")).asMap { rename = rm }
    if let m = getprop(pm, .string("method")).asString { method = m }
    if let o = getprop(pm, .string("orig")).asString { orig = o }
    if let pl = getprop(pm, .string("parts")).asList { parts = pl }
    if let pr = getprop(pm, .string("params")).asList { params = pr }
    if let sm = getprop(pm, .string("select")).asMap { select = sm }
    if let ab = getprop(pm, .string("active")).asBool { active = ab }
    if let rl = getprop(pm, .string("relations")).asList { relations = rl }
    if let al = getprop(pm, .string("alias")).asMap { alias = al }
    if let tf = getprop(pm, .string("transform")).asMap { transform = tf }
    if let fl = getprop(pm, .string("fields")).asList { fields = fl }
    if let sv = getprop(pm, .string("servers")).asList { servers = sv }
    if let lk = getprop(pm, .string("links")).asList { links = lk }
  }
}
