// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by `<entity>.<op>`, or
// `<entity>.<op>:<action>` for a custom action. Timing starts at
// endpoint resolution (prePoint) and stops when the call returns (preDone)
// or fails (preUnexpected); each operation is recorded exactly once (the
// per-context start marker in ctx.out is consumed on record). The clock is
// injectable (`now`) for deterministic tests.

import Foundation

public final class MetricsBucket {
  public var count = 0
  public var ok = 0
  public var err = 0
  public var totalMs: Int64 = 0
  public var maxMs: Int64 = 0

  // Bytes the file transfers recorded here moved; nil until one is.
  public var bytes: Bytes? = nil

  // How many of them a link moved; nil until one did.
  public var via: Via? = nil

  public final class Bytes {
    public var read: Int64 = 0
    public var written: Int64 = 0
    public init() {}
  }

  public final class Via {
    public var link = 0
    public init() {}
  }

  public init() {}

  func record() -> VMap {
    let out = VMap()
    out.entries["count"] = .int(Int64(count))
    out.entries["ok"] = .int(Int64(ok))
    out.entries["err"] = .int(Int64(err))
    out.entries["totalMs"] = .int(totalMs)
    out.entries["maxMs"] = .int(maxMs)
    if let bytes = bytes {
      let moved = VMap()
      moved.entries["read"] = .int(bytes.read)
      moved.entries["written"] = .int(bytes.written)
      out.entries["bytes"] = .map(moved)
    }
    if let via = via {
      out.entries["via"] = mapv(("link", .int(Int64(via.link))))
    }
    return out
  }
}

public final class MetricsFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Aggregates (mirrors the ts client._metrics record), changed under the
  // lock.
  private let lock = NSLock()
  public var total = MetricsBucket()
  public var ops: [String: MetricsBucket] = [:]

  private static let startKey = "metrics_start"

  public override init() {
    super.init()
    version = "0.0.1"
    name = "metrics"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)

    total = MetricsBucket()
    ops = [:]
  }

  public override func prePoint(_ ctx: Context) {
    if !active {
      return
    }
    ctx.out[MetricsFeature.startKey] = foptNow(options)()
  }

  public override func preDone(_ ctx: Context) {
    // Classify by the actual result: a 4xx/5xx that flows through still
    // reaches preDone before the pipeline errors.
    record(ctx, ctx.result != nil && ctx.result!.ok && ctx.result!.err == nil)
  }

  public override func preUnexpected(_ ctx: Context) {
    record(ctx, false)
  }

  private func record(_ ctx: Context, _ ok: Bool) {
    // Record once per operation: the missing start marker makes a second
    // call (preDone followed by preUnexpected on failure) a no-op.
    guard let start = ctx.out[MetricsFeature.startKey] as? Int64 else {
      return
    }
    ctx.out.removeValue(forKey: MetricsFeature.startKey)

    var dur = foptNow(options)() - start
    if dur < 0 {
      dur = 0
    }

    let key = opFileKey(ctx)
    let moved = transferMoved(ctx)
    let sink = gp(options, "sink").asNative as? (VMap) throws -> Void

    lock.lock()
    let op: MetricsBucket
    if let existing = ops[key] {
      op = existing
    } else {
      op = MetricsBucket()
      ops[key] = op
    }

    bump(total, ok, dur)
    bump(op, ok, dur)

    // Bytes a file transfer moved, beside the counts; never the bytes.
    if let moved = moved, let count = moved.bytes {
      for bucket in [total, op] {
        let bytes = bucket.bytes ?? MetricsBucket.Bytes()
        if moved.direction == "read" {
          bytes.read += count
        } else {
          bytes.written += count
        }
        bucket.bytes = bytes
      }
    }
    if "link" == moved?.via {
      for bucket in [total, op] {
        let via = bucket.via ?? MetricsBucket.Via()
        via.link += 1
        bucket.via = via
      }
    }

    // The sink reads copies taken under the lock.
    let copies = sink == nil ? nil : (total: total.record(), ops: ops.mapValues { $0.record() })
    lock.unlock()

    // A sink may throw; its failure never changes the operation's outcome.
    if let sink = sink, let copies = copies {
      try? sink(counters(ctx, copies.total, copies.ops))
    }
  }

  // Each bucket is cleaned on its own, so a sensitive word in an operation
  // name cannot mask the counters filed under it.
  private func counters(_ ctx: Context, _ totalRecord: VMap, _ opRecords: [String: VMap]) -> VMap {
    let opsOut = VMap()
    for (k, record) in opRecords { opsOut.entries[k] = .map(fclean(ctx, record)) }
    let out = VMap()
    out.entries["total"] = .map(fclean(ctx, totalRecord))
    out.entries["ops"] = .map(opsOut)
    return out
  }

  private func bump(_ bucket: MetricsBucket, _ ok: Bool, _ dur: Int64) {
    bucket.count += 1
    if ok {
      bucket.ok += 1
    } else {
      bucket.err += 1
    }
    bucket.totalMs += dur
    if dur > bucket.maxMs {
      bucket.maxMs = dur
    }
  }
}
