// Audit trail. Emits a structured record for every operation - who (actor),
// what (entity + op), the outcome, and a correlation id - suitable for
// compliance logging. Records accumulate on the feature (bounded by `max`,
// default 1000) and, when a `sink` callback is supplied, are also pushed to
// it (e.g. to forward to a SIEM). The actor is the per-call ctrl actor,
// falling back to the options `actor`, then "anonymous". Each operation is
// audited exactly once (the per-context marker in ctx.out prevents a
// preDone + preUnexpected double-log). Timestamps use the injectable `now`
// clock so tests stay deterministic.

import Foundation

public final class AuditFeature: BaseFeature {
  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Activity tracking (mirrors the ts client._audit record), changed under
  // the lock.
  private let lock = NSLock()
  private var seq = 0
  public var records: [VMap] = []

  private static let seenKey = "audit_seen"

  public override init() {
    super.init()
    version = "0.0.1"
    name = "audit"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)
    seq = 0
  }

  public override func preDone(_ ctx: Context) {
    // Outcome reflects the actual result; a non-2xx reaches preDone
    // before the pipeline errors.
    var outcome = "error"
    if ctx.result != nil && ctx.result!.ok && ctx.result!.err == nil {
      outcome = "ok"
    }
    emit(ctx, outcome)
  }

  public override func preUnexpected(_ ctx: Context) {
    emit(ctx, "error")
  }

  private func emit(_ ctx: Context, _ outcome: String) {
    if !active {
      return
    }

    // One record per operation (preDone + a following preUnexpected on a
    // failure must not double-log).
    if let seen = ctx.out[AuditFeature.seenKey] as? Bool, seen {
      return
    }
    ctx.out[AuditFeature.seenKey] = true

    var actor = "anonymous"
    let optActor = foptStr(options, "actor", "")
    if optActor != "" {
      actor = optActor
    }
    if ctx.ctrl.actor != "" {
      actor = ctx.ctrl.actor
    }

    let filed = opFiled(ctx)
    let raw = VMap()
    raw.entries["seq"] = .int(0)
    raw.entries["ts"] = .int(foptNow(options)())
    raw.entries["actor"] = .string(actor)
    raw.entries["entity"] = .string(ctx.op?.entity ?? "_")
    raw.entries["op"] = .string(filed.op)
    raw.entries["outcome"] = .string(outcome)
    raw.entries["correlationId"] = .string(ctx.id)
    if let result = ctx.result {
      raw.entries["status"] = .int(Int64(result.status))
    }
    if let action = filed.action {
      raw.entries["action"] = .string(action)
    }
    if let moved = transferMoved(ctx) {
      raw.entries["slot"] = .string(moved.slot)
      if let via = moved.via {
        raw.entries["via"] = .string(via)
      }
      if let count = moved.bytes {
        raw.entries["bytes"] = .int(count)
      }
      if moved.streamed {
        raw.entries["streamed"] = .bool(true)
      }
    }

    // The sequence number is taken with the append, so the records stay in
    // its order when requests run at once.
    let max = Swift.max(0, foptInt(options, "max", 1000))
    lock.lock()
    seq += 1
    raw.entries["seq"] = .int(Int64(seq))
    let record = fclean(ctx, raw)
    records.append(record)
    while records.count > max {
      records.removeFirst()
    }
    lock.unlock()

    // A sink may throw; its failure never changes the operation's outcome.
    if let sink = gp(options, "sink").asNative as? (VMap) throws -> Void {
      try? sink(record)
    }
  }
}
