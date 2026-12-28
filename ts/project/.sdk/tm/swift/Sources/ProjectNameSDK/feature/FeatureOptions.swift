// ProjectName SDK - shared option readers for the feature implementations.
// Feature options arrive as a loose Value map; these helpers normalise access
// and supply defaults, mirroring the C# donor's FeatureOptions.

import Foundation

func fopt(_ options: VMap?, _ key: String) -> Value { gp(options, key) }

func foptBool(_ options: VMap?, _ key: String, _ def: Bool) -> Bool {
  gp(options, key).asBool ?? def
}

func foptInt(_ options: VMap?, _ key: String, _ def: Int) -> Int {
  switch gp(options, key) {
  case .int(let n): return Int(n)
  case .double(let d): return Int(d)
  default: return def
  }
}

func foptNum(_ options: VMap?, _ key: String, _ def: Double) -> Double {
  switch gp(options, key) {
  case .int(let n): return Double(n)
  case .double(let d): return d
  default: return def
  }
}

func foptStr(_ options: VMap?, _ key: String, _ def: String) -> String {
  if let s = gp(options, key).asString, s != "" { return s }
  return def
}

func foptMap(_ options: VMap?, _ key: String) -> VMap? { gp(options, key).asMap }

func foptList(_ options: VMap?, _ key: String) -> VList? { gp(options, key).asList }

func foptStrList(_ options: VMap?, _ key: String) -> [String]? {
  guard let l = gp(options, key).asList else { return nil }
  return l.items.compactMap { $0.asString }
}

// FoptSleep returns the injectable sleep (option "sleep": (Int) -> Void),
// defaulting to a real Thread.sleep.
func foptSleep(_ options: VMap?) -> (Int) -> Void {
  if let fn = gp(options, "sleep").asNative as? (Int) -> Void { return fn }
  return { ms in if ms > 0 { Thread.sleep(forTimeInterval: Double(ms) / 1000.0) } }
}

// fsignal is the caller's cancellation, carried to the transport as
// fetchdef "signal".
func fsignal(_ fetchdef: VMap?) -> (() -> Bool)? {
  return gp(fetchdef, "signal").asNative as? () -> Bool
}

func fcancelled(_ fetchdef: VMap?) -> Bool {
  return fsignal(fetchdef)?() == true
}

// fwait sleeps as foptSleep does, polling the signal; true once it is
// cancelled. An injected sleep is checked before and after.
func fwait(_ options: VMap?, _ fetchdef: VMap?, _ ms: Int) -> Bool {
  guard let signal = fsignal(fetchdef) else {
    foptSleep(options)(ms)
    return false
  }
  if signal() { return true }
  if ms <= 0 { return false }
  if let fn = gp(options, "sleep").asNative as? (Int) -> Void {
    fn(ms)
  } else {
    let end = Date().addingTimeInterval(Double(ms) / 1000.0)
    while !signal() {
      let left = end.timeIntervalSinceNow
      if left <= 0 { break }
      Thread.sleep(forTimeInterval: Swift.min(left, 0.01))
    }
  }
  return signal()
}

// FoptNow returns the injectable clock (option "now": () -> Int64, ms),
// defaulting to the wall clock.
func foptNow(_ options: VMap?) -> () -> Int64 {
  if let fn = gp(options, "now").asNative as? () -> Int64 { return fn }
  return { Int64(Date().timeIntervalSince1970 * 1000) }
}

// FheaderGet reads a header value case-insensitively.
func fheaderGet(_ headers: VMap?, _ name: String) -> (Value, Bool) {
  guard let headers = headers else { return (.noval, false) }
  for (k, v) in headers.entries {
    if k.caseInsensitiveCompare(name) == .orderedSame { return (v, true) }
  }
  return (.noval, false)
}

// FheaderSetDefault sets a header only when no case-insensitive variant exists.
func fheaderSetDefault(_ headers: VMap?, _ name: String, _ value: String) {
  guard let headers = headers else { return }
  let (_, has) = fheaderGet(headers, name)
  if has { return }
  headers.entries[name] = .string(value)
}

// Names headers a feature wrote anew for this call: the cache leaves them out
// of its key.
func fpercall(_ ctx: Context, _ names: String...) {
  let had = ctx.out["percall"] as? [String] ?? []
  ctx.out["percall"] = had + names
}

// FresStatus extracts the numeric status from a transport-shaped response.
func fresStatus(_ res: Value) -> (Int, Bool) {
  guard let rm = res.asMap, let raw = rm.entries["status"] else { return (0, false) }
  switch raw {
  case .int(let n): return (Int(n), true)
  case .double(let d): return (Int(d), true)
  default: return (0, false)
  }
}

// FresHeader reads a header from a transport-shaped response.
func fresHeader(_ res: Value, _ name: String) -> (String, Bool) {
  guard let rm = res.asMap, let headers = rm.entries["headers"]?.asMap else { return ("", false) }
  let (v, has) = fheaderGet(headers, name)
  if !has { return ("", false) }
  guard let str = v.asString else { return ("", false) }
  return (str, true)
}

// FparseInt parses a decimal string; def when unparseable.
func fparseInt(_ s: String, _ def: Int) -> Int {
  Int(s.trimmingCharacters(in: .whitespaces)) ?? def
}

// fclean passes a record a feature is about to emit through the SDK's clean
// utility: every sink, buffer and logger receives the masked copy.
func fclean(_ ctx: Context, _ record: VMap) -> VMap {
  guard let clean = ctx.utility?.clean, let out = clean(ctx, .map(record)).asMap else {
    return record
  }
  return out
}

func fcleanStr(_ ctx: Context, _ text: String) -> String {
  guard let clean = ctx.utility?.clean, let out = clean(ctx, .string(text)).asString else {
    return text
  }
  return out
}
