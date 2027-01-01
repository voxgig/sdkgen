# ProjectName SDK audit feature
#
# Audit trail. Emits a structured record for every operation - who (actor),
# what (entity + op), the outcome, and a correlation id - suitable for
# compliance logging. Records accumulate on the client (bounded by "max",
# default 1000) and, when a "sink" callback is supplied, are also pushed to
# it (e.g. to forward to a SIEM). The actor is taken from a per-call
# ctrl actor, then options "actor", then "anonymous". Timestamps use the
# injectable "now" clock (ms) so tests stay deterministic. One record per
# operation (emit-once).

require_relative 'base_feature'
require_relative '../utility/transfer'
require_relative '../utility/op_key'

class ProjectNameAuditFeature < ProjectNameBaseFeature
  AUDIT_SEEN_KEY = "audit_seen"

  def initialize
    super
    @version = "0.0.1"
    @name = "audit"
    # Inactive until init (feature_init only fires init when active).
    @active = false
    @client = nil
    @options = {}
    @seq = 0
    @lock = Mutex.new
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true
    @seq = 0

    return unless @active

    if @client.instance_variable_get(:@_audit).nil?
      @client.instance_variable_set(:@_audit, { "records" => [] })
    end
  end

  def PreDone(ctx)
    return unless @active
    # Outcome reflects the actual result: a non-2xx reaches PreDone before
    # the pipeline raises.
    ok = !ctx.result.nil? && ctx.result.ok == true && ctx.result.err.nil?
    _emit(ctx, ok ? "ok" : "error")
  end

  def PreUnexpected(ctx)
    return unless @active
    _emit(ctx, "error")
  end

  def _emit(ctx, outcome)
    # One record per operation (PreDone + a following PreUnexpected on a
    # non-2xx must not double-log). The marker lives on the context, so it
    # goes when the call does.
    return if ctx.out[AUDIT_SEEN_KEY] == true
    ctx.out[AUDIT_SEEN_KEY] = true

    op, action = ProjectNameUtilities.op_filed(ctx).values_at("op", "action")
    entry = {
      "seq" => nil,
      "ts" => _now,
      "actor" => _actor(ctx),
      "entity" => ctx.op ? ctx.op.entity : "_",
      "op" => op,
      "outcome" => outcome,
      "status" => ctx.result ? ctx.result.status : nil,
      "correlationId" => ctx.id,
    }
    entry["action"] = action unless action.nil?
    moved = ProjectNameUtilities.transfer_moved(ctx)
    unless moved.nil?
      entry["slot"] = moved["slot"]
      entry["via"] = moved["via"] unless moved["via"].nil?
      entry["bytes"] = moved["bytes"] if moved["bytes"].is_a?(Numeric)
      entry["streamed"] = true if moved["streamed"] == true
    end

    # The sequence number is taken with the append, so the records stay in
    # its order when requests run at once.
    max = @options["max"].nil? ? 1000 : @options["max"]
    record = @lock.synchronize do
      @seq += 1
      entry["seq"] = @seq
      cleaned = ctx.utility.clean.call(ctx, entry)
      track = @client.instance_variable_get(:@_audit)
      if track.nil?
        track = { "records" => [] }
        @client.instance_variable_set(:@_audit, track)
      end
      recs = track["records"]
      recs << cleaned
      recs.shift while !recs.empty? && recs.length > max
      cleaned
    end

    sink = @options["sink"]
    if sink.is_a?(Proc)
      begin
        sink.call(record)
      rescue StandardError
      end
    end
  end

  def _actor(ctx)
    if ctx.ctrl && ctx.ctrl.respond_to?(:actor) && !ctx.ctrl.actor.nil?
      return ctx.ctrl.actor
    end
    @options["actor"] || "anonymous"
  end

  def _now
    now = @options["now"]
    return now.call if now.is_a?(Proc)
    (Time.now.to_f * 1000).to_i
  end
end
