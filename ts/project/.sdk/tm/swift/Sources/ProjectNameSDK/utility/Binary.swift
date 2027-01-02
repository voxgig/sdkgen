// ProjectName SDK utility: binary - the sources a request's binary fields
// carry, lifted out of its data, and the items a form or multipart body sends.

import Foundation

private let binaryMaxDepth = 32

// Bytes the data carries as a native value. The array is matched by its
// exact type: an empty array of any element casts to an empty [UInt8].
func bytesOf(_ value: Value) -> Data? {
  guard let any = value.asNative else { return nil }
  if let data = any as? Data { return data }
  if type(of: any) == [UInt8].self, let bytes = any as? [UInt8] { return Data(bytes) }
  return nil
}

// What a write takes as a source: a value read piece by piece is none.
func asSource(_ value: Any) -> BinarySourceBase? {
  if let source = value as? BinarySourceBase { return source }
  if let value = value as? Value {
    return value.asString.map { BinarySource.bytes($0) } ?? value.asNative.flatMap { asSource($0) }
  }
  if let text = value as? String { return BinarySource.bytes(text) }
  return bytesOf(.nat(value)).map { BinarySource.bytes($0) }
}

func toBytes(_ value: Value) -> Data {
  if let source = value.asNative as? BinarySource { return source.data }
  if let data = bytesOf(value) { return data }
  return Data(itemText(value).utf8)
}

// A plain value as the text of a form pair or a multipart part.
func itemText(_ value: Value) -> String {
  switch value {
  case .string(let text): return text
  case .bool(let flag): return flag ? "true" : "false"
  case .int(let n): return String(n)
  case .double(let d): return JSON.formatDouble(d)
  case .native(let ref):
    if let source = ref.value as? BinarySourceBase { return source.description }
    return jsonText(value)
  default: return jsonText(value)
  }
}

// The text a value goes out as in a URL, a header or a cookie: its own, or the
// JSON text of a list or a map.
func wireText(_ value: Value) -> String {
  return value.isNode ? jsonText(value) : numberText(value) ?? stringify(value)
}

// JSON's text of a value, where a native number is its digits.
func jsonText(_ value: Value) -> String {
  var out = ""
  putJson(value, &out)
  return out
}

private func putJson(_ value: Value, _ out: inout String) {
  switch value {
  case .list(let list):
    out += "["
    for (i, item) in list.items.enumerated() {
      if 0 < i { out += "," }
      putJson(item, &out)
    }
    out += "]"
  case .map(let map):
    out += "{"
    for (i, entry) in map.entries.enumerated() {
      if 0 < i { out += "," }
      out += JSON.quoted(entry.key) + ":"
      putJson(entry.value, &out)
    }
    out += "}"
  default:
    out += numberText(value) ?? JSON.stringify(value, indent: 0)
  }
}

// The digits of a native number, or nil for any other value. On Apple's
// systems a Bool casts to an NSNumber.
func numberText(_ value: Value) -> String? {
  guard let held = value.asNative else { return nil }
  if let whole = held as? any BinaryInteger { return whole.description }
  if held is any BinaryFloatingPoint { return JSON.formatDouble(Double("\(held)") ?? .nan) }
  if let decimal = held as? Decimal ?? (held as? NSDecimalNumber)?.decimalValue {
    return decimal.isNaN ? "null" : decimal.description
  }
  guard type(of: held) != Bool.self, let number = held as? NSNumber else { return nil }
  return Int64(exactly: number)?.description ?? UInt64(exactly: number)?.description
    ?? JSON.formatDouble(number.doubleValue)
}

// A native number as one a Value has a case for, which may round it.
func knownNumber(_ value: Value) -> Value {
  guard let text = numberText(value) else { return value }
  return Int64(text).map { Value.int($0) } ?? Value.double(Double(text) ?? .nan)
}

// Refuses what neither a file nor a whole body can hold, by the name of its
// type, and a file inside a list or a map as well.
func refuseFormless(_ ctx: Context, _ value: Value, _ name: String? = nil, inner: Bool = false) throws {
  var kind = "function"
  if let held = value.asNative {
    let file = held is BinarySourceBase || isStream(value)
    if (file && !inner) || nil != bytesOf(value) || nil != numberText(value) { return }
    kind = String(describing: type(of: held))
  } else if nil == value.asFunction {
    return
  }
  let place = name.map { " of \"" + $0 + "\"" } ?? ""
  throw ctx.makeError("request_body_encode",
    "request body: the value" + place + " has no JSON form (" + kind + ")")
}

// The same for each value inside a list or a map, by its place.
func refuseInner(_ ctx: Context, _ value: Value, _ name: String) throws {
  for (at, item) in entriesOf(value) {
    try refuseFormless(ctx, item, name + "." + at, inner: true)
    try refuseInner(ctx, item, name + "." + at)
  }
}

// The path of the first source anywhere in a value, or nil.
func sourceIn(_ value: Value) -> String? {
  var seen: Set<ObjectIdentifier> = []
  return sourceAt(value, "", 0, &seen)
}

private func sourceAt(_ value: Value, _ path: String, _ depth: Int, _ seen: inout Set<ObjectIdentifier>)
  -> String?
{
  if binaryMaxDepth <= depth { return nil }
  switch value {
  case .native(let ref):
    return ref.value is BinarySourceBase ? path : nil
  case .map(let m):
    if !seen.insert(ObjectIdentifier(m)).inserted { return nil }
    for (key, item) in m.entries {
      if let found = sourceAt(item, path.isEmpty ? key : path + "." + key, depth + 1, &seen) {
        return found
      }
    }
    return nil
  case .list(let l):
    if !seen.insert(ObjectIdentifier(l)).inserted { return nil }
    for (i, item) in l.items.enumerated() {
      let key = String(i)
      if let found = sourceAt(item, path.isEmpty ? key : path + "." + key, depth + 1, &seen) {
        return found
      }
    }
    return nil
  default:
    return nil
  }
}

// The data keys whose values are file content: a multipart or form body's
// binary fields, and the whole of a raw body.
func binaryNames(_ point: VMap?) -> [String] {
  let body = gp(point, "body")
  let kind = gp(body, "kind").asString
  if kind == "raw" {
    return [rawBodyKey]
  }
  guard kind == "multipart" || kind == "form", let fields = gp(body, "fields").asList else {
    return []
  }
  return fields.items.compactMap { field in
    gp(field, "binary").asBool == true ? gp(field, "name").asString : nil
  }
}

// Moves the values of binary fields out of the request data, before a hook,
// a transform, validation or clean reads it. A source anywhere else is refused.
func liftSources(_ ctx: Context) throws {
  if ctx.sources != nil { return }

  let names = binaryNames(ctx.point)
  let lifted = VMap()
  var reqdata = ctx.reqdata

  if names.contains(where: { reqdata.entries[$0] != nil }) {
    reqdata = VMap(reqdata.entries)
    for name in names {
      if let value = reqdata.entries.removeValue(forKey: name) {
        lifted.entries[name] = value
      }
    }
  }

  if let stray = sourceIn(.map(reqdata)) ?? sourceIn(.map(ctx.reqmatch)) {
    throw ctx.makeError("binary_source_refused", "A binary source was passed in \"" + stray +
      "\", which is not a field the operation declares binary.")
  }

  ctx.reqdata = reqdata
  ctx.sources = lifted
}

// A response the model declares to be bytes is read only through the entity's
// binary handle, never into its data.
func bytesRefused(_ ctx: Context) throws {
  let response = gp(ctx.point, "response")
  guard gp(response, "kind").asString == "raw", gp(response, "binary").asBool == true,
    ctx.ctrl.transfer == nil
  else {
    return
  }
  let action = gpath(ctx.point, "select", "$action").asString
  let call = action.map { "binary(\"" + $0 + "\")" } ?? "binary()"
  throw ctx.makeError("binary_sink_required", "Operation \"" + (ctx.op?.name ?? "") +
    "\" on entity \"" + (ctx.op?.entity ?? "") + "\" answers bytes, which never enter the " +
    "entity's data: read them with entity." + call + ".bytes().")
}

// Whether a value is a list that holds no list or map.
func isFlat(_ value: Value) -> Bool {
  return value.asList?.items.allSatisfy { !$0.isNode } ?? false
}

// A map's values by their names, in its order, or a list's items by their positions.
func entriesOf(_ value: Value) -> [(at: String, item: Value)] {
  if let map = value.asMap {
    return map.entries.map { (at: $0.key, item: $0.value) }
  }
  return (value.asList?.items ?? []).enumerated().map { (at: String($0.offset), item: $0.element) }
}

// A value as the pairs that brackets send: a map's under each name, a list's
// under [] where every item is plain, else under its position. A null sends
// nothing, nor does a function.
func deepPairs(_ name: String, _ value: Value) -> [(name: String, value: Value)] {
  if isNil(value) || nil != value.asFunction { return [] }
  if !value.isNode { return [(name: name, value: value)] }
  let flat = isFlat(value)
  var pairs: [(name: String, value: Value)] = []
  for (at, item) in entriesOf(value) {
    pairs += deepPairs(name + "[" + (flat ? "" : at) + "]", item)
  }
  return pairs
}

// The values a form or multipart body carries, in wire order: the fields the
// model declares, in its order, then any other key of the data, in code unit
// order. A list repeats its field per item, or is one value joined by the
// field's `join`; an absent or null value sends nothing.
func bodyItems(_ body: Value, _ data: Value, _ lifted: VMap)
  -> [(name: String, field: VMap, value: Value, binary: Bool)]
{
  let fields: [VMap] = (gp(body, "fields").asList?.items ?? [])
    .compactMap { $0.asMap }
    .filter { gp($0, "name").asString != nil }
  let declared = fields.map { gp($0, "name").asString ?? "" }
  let plain = data.asMap ?? VMap()

  let rest = plain.entries.keys.filter { !declared.contains($0) }
    .sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
  let names = declared.filter { plain.entries[$0] != nil || lifted.entries[$0] != nil } + rest

  var items: [(name: String, field: VMap, value: Value, binary: Bool)] = []
  for name in names {
    let field = fields.first { gp($0, "name").asString == name } ?? vm(("name", .string(name)))
    let value = lifted.entries[name] ?? plain.entries[name] ?? Value.noval
    let file = gp(field, "binary").asBool == true
    if isNil(value) {
      continue
    }
    if gp(field, "style").asString == "deepObject" {
      for pair in deepPairs(name, value) {
        items.append((name: pair.name, field: field, value: pair.value, binary: file))
      }
    } else if let list = value.asList {
      let present = list.items.filter { !isNil($0) }
      if !file, let join = gp(field, "join").asString {
        items.append((name: name, field: field, value: .string(present.map(itemText).joined(separator: join)),
          binary: file))
      } else {
        for item in present {
          items.append((name: name, field: field, value: item, binary: file))
        }
      }
    } else {
      items.append((name: name, field: field, value: value, binary: file))
    }
  }
  return items
}

// At most max bytes, cut between scalars, never inside one: each scalar
// counts as size measures it, by default its own UTF-8.
func cutUtf8(_ text: String, _ max: Int, _ size: (Unicode.Scalar) -> Int = { String($0).utf8.count }) -> String {
  var out = String.UnicodeScalarView()
  var used = 0
  for scalar in text.unicodeScalars {
    used += size(scalar)
    if max < used {
      break
    }
    out.append(scalar)
  }
  return String(out)
}
