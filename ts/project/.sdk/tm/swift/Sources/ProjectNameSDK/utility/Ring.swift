// ProjectName SDK utility: ring - values that hold themselves. A copy of one ends
// with a mark there, which has no JSON form and no text: a sentinel whose tag is
// "circular".

import Foundation

// A value nested deeper, or of more parts, is read again by a walk that remembers
// where it has been, as one that holds itself has no end.
private let ringDepth = 64
private let ringParts = 1 << 20

private let circular = Sentinel(tag: "circular", marker: "[circular]")

func ringMark(_ val: Value) -> Bool {
  return val.asSentinel === circular
}

// A copy of one's own of what a program gives. It ends where the value meets
// itself, as nothing would ever free a copy that held itself.
func ringCopy(_ val: Value) -> Value {
  var made: [ObjectIdentifier: Value] = [:]
  var marks = 0
  return endedCopy(val, &made, &marks)
}

// The value itself, or such a copy where it holds itself.
func ringCut(_ val: Value) -> Value {
  return nil == ringAt(val) ? val : ringCopy(val)
}

// The dotted place where a value first holds itself or has the mark.
func ringAt(_ val: Value) -> String? {
  var parts = 0
  var within: [ObjectIdentifier: Bool] = [:]
  return suspect(val, 0, &parts) ? placeIn(val, &within) : nil
}

private func suspect(_ val: Value, _ depth: Int, _ parts: inout Int) -> Bool {
  if !val.isNode { return ringMark(val) }
  parts += 1
  if ringDepth < depth || ringParts < parts { return true }
  for item in val.asMap?.entries.values ?? val.asList?.items ?? [] {
    if suspect(item, depth + 1, &parts) { return true }
  }
  return false
}

private func ringId(_ val: Value) -> ObjectIdentifier? {
  return val.asMap.map { ObjectIdentifier($0) } ?? val.asList.map { ObjectIdentifier($0) }
}

// The parts a walk has met: true while it is within one, false from then on.
private func placeIn(_ val: Value, _ within: inout [ObjectIdentifier: Bool]) -> String? {
  guard let id = ringId(val) else { return ringMark(val) ? "" : nil }
  if let open = within[id] { return open ? "" : nil }
  within[id] = true
  for (at, item) in entriesOf(val) {
    if let rest = placeIn(item, &within) { return rest.isEmpty ? at : at + "." + rest }
  }
  within[id] = false
  return nil
}

// The copies made: no value where the walk is within a part, or its copy has a mark.
// Such a copy is given once, so that maps which all hold one another make a small one.
private func endedCopy(_ val: Value, _ made: inout [ObjectIdentifier: Value], _ marks: inout Int) -> Value {
  guard let id = ringId(val) else { return val }
  if let known = made[id] {
    if !known.isNoval { return known }
    marks += 1
    return .sentinel(circular)
  }
  made[id] = Value.noval
  let before = marks
  let out: Value
  if let map = val.asMap {
    let copied = VMap()
    for (key, item) in map.entries { copied.entries[key] = endedCopy(item, &made, &marks) }
    out = .map(copied)
  } else {
    let copied = VList()
    for item in val.asList?.items ?? [] { copied.items.append(endedCopy(item, &made, &marks)) }
    out = .list(copied)
  }
  if before == marks { made[id] = out }
  return out
}
