// What a shared case of the binary feature writes as data, and how what is sent
// differs from it.

import Foundation

@testable import ProjectNameSdk

enum CorpusCase {

  // A request as the transport of a case has it.
  struct Got {
    let url: String
    let method: String
    let headers: VMap
    let body: Data
  }

  static let origins = vm(("api", .string("https://api.example.test")),
    ("far", .string("https://files.example.test")), ("other", .string("https://other.example.test")))

  private static let block = Data((0..<65536).map { UInt8(truncatingIfNeeded: $0 * 7 + ($0 >> 8)) })

  private static let word = try! NSRegularExpression(pattern: "#([A-Z]+)([0-9]?)")

  static func merged(_ maps: VMap?...) -> VMap {
    let out = VMap()
    for map in maps {
      for (name, value) in map?.entries ?? [:] {
        out.entries[name] = value
      }
    }
    return out
  }

  static func listOf(_ node: Value) -> [Value] {
    return node.asList?.items ?? []
  }

  static func mapOf(_ node: Value?, _ name: String) -> VMap {
    return gp(node?.asMap, name).asMap ?? VMap()
  }

  static func count(_ said: Value) -> Int64 {
    return said.asInt ?? said.asDouble.map { Int64($0) } ?? 0
  }

  // Each link's own signature, a secret by its length.
  static func signature(_ n: Int) -> String {
    return "Zq8tLmW2xYb4Rk0c\(n)"
  }

  private static func dated(_ pattern: String, _ at: Int64) -> Value {
    let form = DateFormatter()
    form.locale = Locale(identifier: "en_US_POSIX")
    form.timeZone = TimeZone(secondsFromGMT: 0)
    form.dateFormat = pattern
    return .string(form.string(from: Date(timeIntervalSince1970: Double(at) / 1000)))
  }

  private static func timeAs(_ form: String, _ at: Int64) throws -> Value {
    switch form {
    case "iso": return dated("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", at)
    case "seconds": return .int(at / 1000)
    case "millis": return .int(at)
    case "local": return dated("yyyy-MM-dd'T'HH:mm:ss", at)
    case "offset": return dated("yyyy-MM-dd'T'HH:mm:ss'+02:00'", at + 7200000)
    case "http": return dated("EEE, dd MMM yyyy HH:mm:ss 'GMT'", at)
    default: throw BinaryTest.Failed(description: "no such form of a time: " + form)
    }
  }

  private static func worded(_ text: String, _ wordOf: (String) -> String?) -> String {
    var out = ""
    var from = text.startIndex
    for found in text.contains("#") ? word.matches(in: text, range: NSRange(from..., in: text)) : [] {
      guard let whole = Range(found.range, in: text), let name = Range(found.range(at: 1), in: text),
        let digit = Range(found.range(at: 2), in: text)
      else {
        continue
      }
      let said = "SIG" == text[name] ? signature(Int(text[digit]) ?? 0) : wordOf(String(text[name]))
      out += text[from..<whole.lowerBound] + (said ?? String(text[whole]))
      from = whole.upperBound
    }
    return out + text[from...]
  }

  // A case with each word replaced, as `#SIG1` by the signature of the first link, and
  // `{ in: 60 }` by a time so many seconds from `now`.
  static func filledIn(_ node: Value, _ now: Int64, _ wordOf: (String) -> String?) throws -> Value {
    if let text = node.asString {
      return .string(worded(text, wordOf))
    }
    if let list = node.asList {
      return .list(try list.items.map { try filledIn($0, now, wordOf) })
    }
    guard let map = node.asMap else {
      return node
    }
    let span = gp(map, "in")
    if let seconds = span.asDouble ?? span.asInt.map({ Double($0) }) {
      return try timeAs(gp(map, "as").asString ?? "iso", now + Int64((1000 * seconds).rounded()))
    }
    let out = VMap()
    for (name, value) in map.entries {
      out.entries[worded(name, wordOf)] = try filledIn(value, now, wordOf)
    }
    return .map(out)
  }

  // Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
  // `from` where and how many, else to the file's end.
  static func bytesOf(_ kase: VMap, _ body: Value) -> Data {
    guard let said = body.asMap else {
      return Data((isNil(body) ? "" : wireText(body)).utf8)
    }
    if nil != said.entries["json"] {
      return Data((String(repeating: " ", count: Int(count(gp(said, "pad")))) + text(gp(said, "json"))).utf8)
    }
    let from = Int(count(gp(said, "from")))
    let given = gp(said, "size")
    let size = isNil(given) ? Int(count(gpath(kase, "file", "size"))) - from : Int(count(given))
    var out = Data()
    while out.count < size {
      let at = (from + out.count) % block.count
      out.append(block[at..<min(block.count, at + size - out.count)])
    }
    return out
  }

  // A map with what a case states in place of its members, deep within it, where null
  // takes one out.
  static func changed(_ held: Value, _ given: Value) -> Value {
    guard let stated = given.asMap else {
      return given
    }
    let out = VMap(held.asMap?.entries ?? [:])
    for (name, value) in stated.entries {
      let made = changed(gp(out, name), value)
      if isNil(made) {
        _ = out.entries.removeValue(forKey: name)
      } else {
        out.entries[name] = made
      }
    }
    return .map(out)
  }

  static func member(_ node: Value, _ name: String) -> Value {
    if let list = node.asList {
      return Int(name).flatMap { list.items.indices.contains($0) ? list.items[$0] : nil } ?? .noval
    }
    return gp(node.asMap, name)
  }

  // A value as data: of an object of this SDK what it stores, less the client that it
  // belongs to.
  static func plain(_ node: Any?, _ within: Set<ObjectIdentifier> = []) -> Value {
    switch node {
    case let value as Value:
      if let held = value.asNative {
        return plain(held, within)
      }
      if let list = value.asList {
        return .list(list.items.map { plain($0, within) })
      }
      return value.asMap.map { plain($0, within) } ?? value
    case let map as VMap:
      if within.contains(ObjectIdentifier(map)) {
        return .noval
      }
      let inner = within.union([ObjectIdentifier(map)])
      let out = VMap()
      for (name, value) in map.entries {
        out.entries[name] = plain(value, inner)
      }
      return .map(out)
    case let text as String: return .string(text)
    case let flag as Bool: return .bool(flag)
    case let number as Int: return .int(Int64(number))
    case let number as Int64: return .int(number)
    case let number as Double: return .double(number)
    case let data as Data: return .string(String(data: data, encoding: .isoLatin1) ?? "")
    case is ProjectNameSDK, is Utility, is Context, nil: return .noval
    case .some(let held): return stored(held, within)
    }
  }

  private static func stored(_ node: Any, _ within: Set<ObjectIdentifier>) -> Value {
    let mirror = Mirror(reflecting: node)
    var inner = within
    switch mirror.displayStyle {
    case .optional:
      return plain(mirror.children.first?.value, within)
    case .collection, .set:
      return .list(mirror.children.map { plain($0.value, within) })
    case .dictionary:
      let out = VMap()
      for pair in mirror.children.map({ Mirror(reflecting: $0.value).children.map { $0.value } }) where 2 == pair.count {
        out.entries[String(describing: pair[0])] = plain(pair[1], within)
      }
      return .map(out)
    case .class:
      if !inner.insert(ObjectIdentifier(node as AnyObject)).inserted {
        return .noval
      }
      fallthrough
    case .struct, .tuple:
      let out = VMap()
      var part: Mirror? = mirror
      while let one = part {
        for child in one.children {
          out.entries[child.label ?? ""] = plain(child.value, inner)
        }
        part = one.superclassMirror
      }
      return .map(out)
    default:
      return .string(String(describing: node))
    }
  }

  static func text(_ node: Any?) -> String {
    return jsonText(plain(node))
  }

  static func quoted(_ err: Error) -> String {
    return errMessage(err) + "\n" + String(describing: err) +
      ((err as? ProjectNameError).map { "\n" + text($0.record()) } ?? "")
  }

  // How a value differs from what a case says of it, if anything: nil says nothing, a map
  // names only what the case is about, null is nothing, and `#ANY` is anything else.
  static func differs(_ got: Value, _ want: Value?, _ at: String) -> [String] {
    guard let want = want else {
      return []
    }
    if let named = want.asMap {
      return named.entries.flatMap { differs(member(got, $0.key), $0.value, at + "." + $0.key) }
    }
    if let listed = want.asList {
      return listed.items.indices.flatMap { differs(member(got, String($0)), listed.items[$0], at + "." + String($0)) }
    }
    let same = "#ANY" == want.asString ? !isNil(got) : got == want || (isNil(got) && isNil(want))
    return same ? [] : [at + " is " + text(got) + ", not " + text(want)]
  }

  // The words that a text does not have in their order, and those it is to lack.
  static func misses(_ said: Data, _ has: Value, _ lacks: Value, _ at: String) -> [String] {
    var out: [String] = []
    var from = said.startIndex
    for word in listOf(has).compactMap({ $0.asString }) {
      // What an error says of the client's own functions it says of their class here.
      let word = word.replacingOccurrences(of: "client.binary.", with: "BinarySource.")
      if let found = said.range(of: Data(word.utf8), in: from..<said.endIndex) {
        from = found.upperBound
      } else {
        out.append(at + " lacks " + word)
      }
    }
    return out + listOf(lacks).compactMap { $0.asString }.filter { nil != said.range(of: Data($0.utf8)) }
      .map { at + " has " + $0 }
  }

  static func misses(_ said: String, _ has: Value, _ lacks: Value, _ at: String) -> [String] {
    return misses(Data(said.utf8), has, lacks, at)
  }

  // The answer of an endpoint that has this for its record, where the model takes it from.
  static func recorded(_ point: VMap, _ record: Value, _ headers: VMap) -> VMap {
    let res = gpath(point, "transform", "res").asString ?? ""
    let json = VMap()
    SdkRunner.place(json, res.hasPrefix("`body") && res.hasSuffix("`") ? String(res.dropFirst().dropLast()) : "body",
      record, true)
    return vm(("headers", .map(merged(vm(("content-type", .string("application/json"))), headers))),
      ("body", mapv(("json", gp(json, "body")))))
  }
}
