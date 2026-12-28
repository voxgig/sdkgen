// Distributed-tracing telemetry. Opens a span per operation (prePoint),
// propagates trace context to the server as W3C `traceparent` plus
// `X-Trace-Id` / `X-Span-Id` headers (preRequest), and closes the span on
// completion (preDone) or failure (preUnexpected). Each span closes exactly
// once (the per-context marker in ctx.out is consumed on close). Finished
// spans accumulate on the feature; an `exporter` callback, when provided,
// is invoked with each finished span. Trace/span id generation (`idgen`)
// and the clock (`now`) are injectable for deterministic tests.

import Foundation

public final class TelemetryFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._telemetry record).
  private let lock = NSLock()
  public var spans: [VMap] = []
  public var activeSpans = 0

  private static let spanKey = "telemetry_span"

  public override init() {
    super.init()
    version = "0.0.1"
    name = "telemetry"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)
  }

  public override func prePoint(_ ctx: Context) {
    if !active {
      return
    }

    let entity = ctx.op?.entity ?? "_"
    let opname = ctx.op?.name ?? "_"

    let span = VMap()
    span.entries["traceId"] = .string(id("trace"))
    span.entries["spanId"] = .string(id("span"))
    span.entries["correlationId"] = .string(ctx.id)
    span.entries["name"] = .string(entity + "." + opname)
    span.entries["start"] = .int(foptNow(options)())
    ctx.out[TelemetryFeature.spanKey] = span
    lock.lock()
    activeSpans += 1
    lock.unlock()
  }

  public override func preRequest(_ ctx: Context) {
    if !active {
      return
    }

    let span = ctx.out[TelemetryFeature.spanKey] as? VMap
    guard let span = span, let spec = ctx.spec else {
      return
    }

    let h = foptMap(options, "headers")
    let traceId = gp(span, "traceId").asString ?? ""
    let spanId = gp(span, "spanId").asString ?? ""
    let trace = foptStr(h, "trace", "X-Trace-Id")
    let own = foptStr(h, "span", "X-Span-Id")
    let parent = foptStr(h, "parent", "traceparent")
    spec.headers.entries[trace] = .string(traceId)
    spec.headers.entries[own] = .string(spanId)
    spec.headers.entries[parent] = .string("00-" + traceId + "-" + spanId + "-01")
    fpercall(ctx, trace, own, parent)
  }

  public override func preDone(_ ctx: Context) {
    close(ctx, ctx.result != nil && ctx.result!.ok && ctx.result!.err == nil)
  }

  public override func preUnexpected(_ ctx: Context) {
    close(ctx, false)
  }

  private func close(_ ctx: Context, _ ok: Bool) {
    // Close once per operation; a preDone followed by a pipeline failure
    // (non-2xx) fires preUnexpected too, which then finds no open span.
    guard let span = ctx.out[TelemetryFeature.spanKey] as? VMap else {
      return
    }
    ctx.out.removeValue(forKey: TelemetryFeature.spanKey)

    let end = foptNow(options)()
    let start = toLong(gp(span, "start"))
    var dur = end - start
    if dur < 0 {
      dur = 0
    }
    span.entries["end"] = .int(end)
    span.entries["durationMs"] = .int(dur)
    span.entries["ok"] = .bool(ok)

    let finished = fclean(ctx, span)

    let mx = max(0, foptInt(options, "max", 1000))
    lock.lock()
    activeSpans -= 1
    spans.append(finished)
    while spans.count > mx {
      spans.removeFirst()
    }
    lock.unlock()

    if let exporter = gp(options, "exporter").asNative as? (VMap) -> Void {
      exporter(finished)
    }
  }

  private func id(_ kind: String) -> String {
    if let idgen = gp(options, "idgen").asNative as? (String) -> String {
      return idgen(kind)
    }
    return telemetryRandomHex(kind == "trace" ? 16 : 8)
  }
}

// W3C trace context: lowercase hex from the platform's random source, never all zeros.
func telemetryRandomHex(_ bytes: Int) -> String {
  var rng = SystemRandomNumberGenerator()
  var buf = [UInt8](repeating: 0, count: bytes)
  repeat {
    for i in buf.indices { buf[i] = UInt8.random(in: 0...255, using: &rng) }
  } while buf.allSatisfy { $0 == 0 }
  return buf.map { String(format: "%02x", $0) }.joined()
}
