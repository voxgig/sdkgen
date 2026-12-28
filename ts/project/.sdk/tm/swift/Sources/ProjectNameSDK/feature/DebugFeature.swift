// Request/response capture for debugging: a bounded ring buffer (`max`) of
// per-operation traces on entries, cleaned whole, with header names in
// `redact` masked on top. With `trace` on, each entry also holds the context,
// the spec and the fetch definition, by step. `onEntry` receives each entry.

import Foundation

public final class DebugFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._debug record).
  private let lock = NSLock()
  public var entries: [VMap] = []

  private static let entryKey = "debug_entry"

  public override init() {
    super.init()
    version = "0.0.1"
    name = "debug"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)
  }

  // A trace opens the entry with the call, so a call that stops before its
  // request is recorded too.
  public override func prePoint(_ ctx: Context) {
    if !active || !tracing() {
      return
    }
    if case .map(let trace) = gp(openEntry(ctx), "trace") {
      trace.entries["context"] = .map(contextSummary(ctx))
    }
  }

  public override func preRequest(_ ctx: Context) {
    if !active {
      return
    }

    let entry = openEntry(ctx)
    if let spec = ctx.spec {
      entry.entries["method"] = .string(spec.method)
      entry.entries["url"] = .string(spec.url != "" ? spec.url : spec.path)
      let headers = redact(ctx, spec.headers)
      entry.entries["headers"] = .map(headers)

      // Copied now: a later hook adds to the live spec.
      if case .map(let trace) = gp(entry, "trace") {
        let snap = VMap()
        snap.entries["method"] = .string(spec.method)
        if spec.url != "" {
          snap.entries["url"] = .string(spec.url)
        }
        snap.entries["path"] = .string(spec.path)
        snap.entries["params"] = .map(VMap(spec.params.entries))
        snap.entries["query"] = .map(VMap(spec.query.entries))
        snap.entries["headers"] = .map(headers)
        if !spec.body.isNoval {
          snap.entries["body"] = spec.body
        }
        trace.entries["spec"] = .map(snap)
      }
    }
  }

  public override func preResponse(_ ctx: Context) {
    if !active {
      return
    }

    guard let entry = ctx.out[DebugFeature.entryKey] as? VMap else {
      return
    }
    if let response = ctx.response {
      entry.entries["status"] = .int(Int64(response.status))
      let curUrl = gp(entry, "url").asString ?? ""
      if curUrl == "", let spec = ctx.spec {
        entry.entries["url"] = .string(spec.url)
      }
    }

    // The body is serialised here, where clean cannot mask a field by its
    // name, so only its size is kept; trace.spec.body holds the payload.
    if case .map(let trace) = gp(entry, "trace"), let fetchdef = ctx.out["fetchdef"] as? VMap {
      let sent = VMap()
      sent.entries["url"] = gp(fetchdef, "url")
      sent.entries["method"] = gp(fetchdef, "method")
      var headers: VMap? = nil
      if case .map(let h) = gp(fetchdef, "headers") {
        headers = h
      }
      sent.entries["headers"] = .map(redact(ctx, headers))
      switch gp(fetchdef, "body") {
      case .string(let text):
        sent.entries["bodySize"] = .int(Int64(text.count))
      case .native(let ref):
        if let data = ref.value as? Data {
          sent.entries["bodySize"] = .int(Int64(data.count))
        } else if let bytes = ref.value as? [UInt8] {
          sent.entries["bodySize"] = .int(Int64(bytes.count))
        }
      default:
        break
      }
      trace.entries["fetchdef"] = .map(sent)
    }
  }

  private func tracing() -> Bool {
    return foptBool(options, "trace", false)
  }

  private func openEntry(_ ctx: Context) -> VMap {
    if let prior = ctx.out[DebugFeature.entryKey] as? VMap {
      return prior
    }

    let entity = ctx.op?.entity ?? "_"
    let opname = ctx.op?.name ?? "_"

    let entry = VMap()
    entry.entries["op"] = .string(entity + "." + opname)
    entry.entries["correlationId"] = .string(ctx.id)
    entry.entries["start"] = .int(foptNow(options)())
    if tracing() {
      entry.entries["trace"] = .map(VMap())
    }
    ctx.out[DebugFeature.entryKey] = entry
    return entry
  }

  // Names, never values: bounded whatever the call carries.
  private func contextSummary(_ ctx: Context) -> VMap {
    let keys: (VMap) -> Value = { m in .list(VList(m.entries.keys.sorted().map { Value.string($0) })) }
    let out = VMap()
    if let op = ctx.op {
      out.entries["op"] = .string(op.name)
      out.entries["entity"] = .string(op.entity)
    }
    out.entries["match"] = keys(ctx.match)
    out.entries["data"] = keys(ctx.data)
    out.entries["reqmatch"] = keys(ctx.reqmatch)
    out.entries["reqdata"] = keys(ctx.reqdata)
    return out
  }

  public override func preDone(_ ctx: Context) {
    finish(ctx, true)
  }

  public override func preUnexpected(_ ctx: Context) {
    if let entry = ctx.out[DebugFeature.entryKey] as? VMap, let err = ctx.ctrl.err {
      entry.entries["error"] = .string(errMessage(err))
    }
    finish(ctx, false)
  }

  private func finish(_ ctx: Context, _ ok: Bool) {
    // Finish once per operation: the marker in ctx.out is consumed here.
    guard let raw = ctx.out[DebugFeature.entryKey] as? VMap else {
      return
    }
    ctx.out.removeValue(forKey: DebugFeature.entryKey)
    var entry = raw

    entry.entries["ok"] = .bool(ok && (ctx.result == nil || ctx.result!.ok))
    let sv = gp(entry, "start")
    let start: Int64 = isNil(sv) ? 0 : toLong(sv)
    var dur = foptNow(options)() - start
    if dur < 0 {
      dur = 0
    }
    entry.entries["durationMs"] = .int(dur)
    if isNil(gp(entry, "status")), let result = ctx.result {
      entry.entries["status"] = .int(Int64(result.status))
    }

    // The whole entry leaves through the buffer and the callback: the url
    // and the error message can carry a query credential the header mask
    // above never saw.
    entry = fclean(ctx, entry)

    let max = Swift.max(0, foptInt(options, "max", 100))
    lock.lock()
    entries.append(entry)
    while entries.count > max {
      entries.removeFirst()
    }
    lock.unlock()

    if let onEntry = gp(options, "onEntry").asNative as? (VMap) -> Void {
      onEntry(entry)
    }
  }

  // The core clean rules apply (clean.keys, every registered value); the
  // feature's own `redact` list ADDS header names on top of them.
  private func redact(_ ctx: Context, _ headers: VMap?) -> VMap {
    let redacted = VMap()
    guard let headers = headers else {
      return redacted
    }
    let patterns = (foptStrList(options, "redact") ?? []).map { $0.lowercased() }
    for (k, v) in headers.entries {
      let masked = patterns.contains(k.lowercased())
      redacted.entries[k] = masked ? .string("[redacted]") : v
    }
    return fclean(ctx, redacted)
  }
}
