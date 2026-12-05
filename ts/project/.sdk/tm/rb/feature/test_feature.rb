# ProjectName SDK test feature

require_relative '../utility/struct/voxgig_struct'
require_relative 'base_feature'
require_relative '../utility/param'

class ProjectNameTestFeature < ProjectNameBaseFeature
  # The `body.<path>` form of an op's response transform: the mock rebuilds
  # whatever nesting the transform unwraps. Multi-segment on purpose: GraphQL
  # ops unwrap body.data.<field>, not just one level.
  ENVELOPE_RES_RE = /\A`body\.(.+)`\z/

  # The key a list's response transform
  # ["`$EACH`", "body", { "`$MERGE`" => "`.<key>`" }] reads each item's record under.
  ITEM_ENVELOPE_RE = /\A`\.([^.`$]+)`\z/

  def self.item_envelope_key(restf)
    return nil unless restf.is_a?(Array) && 3 == restf.length &&
      '`$EACH`' == restf[0] && 'body' == restf[1] && restf[2].is_a?(Hash)
    merge = restf[2]['`$MERGE`']
    m = merge.is_a?(String) ? ITEM_ENVELOPE_RE.match(merge) : nil
    m.nil? ? nil : m[1]
  end

  # The record the mock keeps: the request data without `$body`, which only the
  # wire carries.
  def self.record(reqdata)
    return reqdata unless reqdata.is_a?(Hash)
    reqdata.reject { |k, _v| k == "$body" }
  end

  # The entity's declared identity field (`entity.id.field`), where it names
  # one other than the `id` every record already carries.
  def self.declared_id_field(config, entity_name)
    field = ProjectNameStruct.getpath(config, ["entity", entity_name, "id", "field"])
    field.is_a?(String) && !["", "id"].include?(field) ? field : nil
  end

  def initialize
    super
    @version = "0.0.1"
    @name = "test"
    @active = true
    @client = nil
    @options = nil
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options

    entity = ProjectNameStruct.getprop(options, "entity")
    entity = {} unless entity.is_a?(Hash)

    @client.mode = "test"

    # Ensure entity ids are correct.
    ProjectNameStruct.walk(entity, ->(key, val, _parent, path) {
      if path.length == 2 && val.is_a?(Hash) && key
        val["id"] = key
        id_field = ProjectNameTestFeature.declared_id_field(ctx.config, path[0])
        val[id_field] = key unless id_field.nil?
      end
      val
    })

    test_self = self

    test_fetcher = ->(fctx, _fullurl, _fetchdef) {
      # Shape the mock payload the way the real API would, so the op's
      # response transform recovers the entity from it. A point carrying
      # transform.res of `body.item` describes an API that answers
      # {"item" => {...}}; handing back the bare entity means the transform
      # unwraps a property that is not there and the caller gets nil. The mock
      # has to agree with the model, or it only ever simulates APIs whose
      # responses happen to be unwrapped. Mirrors the ts mock.
      envelope = ->(data) {
        point = fctx.point
        next data if data.nil? || !point.is_a?(Hash)
        transform = point["transform"]
        next data unless transform.is_a?(Hash)
        restf = transform["res"]
        key = ProjectNameTestFeature.item_envelope_key(restf)
        next data.map { |item| { key => item } } if !key.nil? && data.is_a?(Array)
        next data unless restf.is_a?(String)
        m = ENVELOPE_RES_RE.match(restf)
        next data if m.nil?
        m[1].split('.', -1).reverse.reduce(data) { |out, seg| { seg => out } }
      }

      respond = ->(status, data, extra) {
        payload = envelope.call(data)
        out = {
          "status" => status,
          "statusText" => "OK",
          "json" => -> { payload },
          # Chunks, not text: the mock offers no text.
          "body" => ["not-used"],
        }
        extra&.each { |k, v| out[k] = v }
        return out, nil
      }

      op = fctx.op
      entmap = ProjectNameStruct.getprop(entity, op.entity)
      entmap = {} unless entmap.is_a?(Hash)

      if op.name == "load"
        args = test_self.build_args(fctx, op, fctx.reqmatch)
        found = ProjectNameStruct.select(entmap, args)
        ent = ProjectNameStruct.getelem(found, 0)
        return respond.call(404, nil, { "statusText" => "Not found" }) unless ent
        ProjectNameStruct.delprop(ent, "$KEY")
        out = ProjectNameStruct.clone(ent)
        respond.call(200, out, nil)

      elsif op.name == "list"
        args = test_self.build_args(fctx, op, fctx.reqmatch)
        found = ProjectNameStruct.select(entmap, args)
        return respond.call(404, nil, { "statusText" => "Not found" }) unless found
        if found.is_a?(Array)
          found.each { |item| ProjectNameStruct.delprop(item, "$KEY") }
        end
        out = ProjectNameStruct.clone(found)
        respond.call(200, out, nil)

      elsif op.name == "update" || op.name == "patch"
        args = test_self.build_args(fctx, op, ProjectNameTestFeature.record(fctx.reqdata))
        found = ProjectNameStruct.select(entmap, args)
        ent = ProjectNameStruct.getelem(found, 0)
        # update miss: 404, never another record
        return respond.call(404, nil, { "statusText" => "Not found" }) unless ent
        if ent.is_a?(Hash) && fctx.reqdata.is_a?(Hash)
          ProjectNameStruct.merge([ent, ProjectNameTestFeature.record(fctx.reqdata)])
        end
        ProjectNameStruct.delprop(ent, "$KEY")
        out = ProjectNameStruct.clone(ent)
        respond.call(200, out, nil)

      elsif op.name == "remove"
        args = test_self.build_args(fctx, op, fctx.reqmatch)
        found = ProjectNameStruct.select(entmap, args)
        ent = ProjectNameStruct.getelem(found, 0)
        # Remove only the first matched entity. If nothing matches,
        # succeed as a no-op rather than erroring.
        if ent.is_a?(Hash)
          id = ProjectNameStruct.getprop(ent, "id")
          ProjectNameStruct.delprop(entmap, id)
        end
        respond.call(200, nil, nil)

      elsif op.name == "create"
        test_self.build_args(fctx, op, fctx.reqdata)
        id = ProjectNameUtilities.param_value(fctx, fctx.point, "id")
        id ||= "%04x%04x%04x%04x" % [rand(0x10000), rand(0x10000), rand(0x10000), rand(0x10000)]

        ent = ProjectNameStruct.clone(ProjectNameTestFeature.record(fctx.reqdata))
        if ent.is_a?(Hash)
          ent["id"] = id
          id_field = ProjectNameTestFeature.declared_id_field(fctx.config, op.entity)
          ent[id_field] = id if !id_field.nil? && ent[id_field].nil?
          entmap[id.to_s] = ent if id.is_a?(String)
          ProjectNameStruct.delprop(ent, "$KEY")
          out = ProjectNameStruct.clone(ent)
          return respond.call(200, out, nil)
        end
        respond.call(200, ent, nil)

      else
        respond.call(404, nil, { "statusText" => "Unknown operation" })
      end
    }

    # Optional network behaviour simulation over the mock transport. Enable
    # per test via `SDK.test({ "net" => { "latency" => ..., ... } })`. When
    # "net" is absent the mock behaves exactly as before (no wrapping), so
    # existing generated tests are unaffected.
    net = ProjectNameStruct.getprop(options, "net")
    net = nil unless net.is_a?(Hash)
    ctx.utility.fetcher = net.nil? ? test_fetcher : make_netsim(net, test_fetcher)
  end

  # Wrap a transport with simulated network conditions: latency (fixed or
  # {min,max}), a budget of first-N failures ("failTimes" -> "failStatus"),
  # first-N connection errors ("errorTimes"), or a hard "offline" outage.
  # Counter-driven, so simulations are deterministic across a test.
  def make_netsim(net, inner)
    @netcalls = 0

    pick_latency = -> {
      l = net["latency"]
      next 0 if l.nil?
      next (l < 0 ? 0 : l) if l.is_a?(Numeric)
      min = (l["min"] || 0).to_i
      max = l["max"].nil? ? min : l["max"].to_i
      max <= min ? min : min + ((max - min) >> 1)
    }

    do_sleep = ->(ms, fetchdef) { _wait(ms, net["sleep"], fetchdef) }

    ->(fctx, fullurl, fetchdef) {
      @netcalls += 1
      call = @netcalls

      if net["offline"] == true
        return nil, _aborted(fctx) if do_sleep.call(pick_latency.call, fetchdef)
        return nil, fctx.make_error("netsim_offline",
          "Simulated network offline (URL was: \"#{fullurl}\")")
      end

      if call <= (net["errorTimes"] || 0).to_i
        return nil, _aborted(fctx) if do_sleep.call(pick_latency.call, fetchdef)
        return nil, fctx.make_error("netsim_conn",
          "Simulated connection error (call #{call})")
      end

      if call <= (net["failTimes"] || 0).to_i
        return nil, _aborted(fctx) if do_sleep.call(pick_latency.call, fetchdef)
        status = net["failStatus"].nil? ? 503 : net["failStatus"]
        return {
          "status" => status,
          "statusText" => "Simulated Failure",
          "body" => ["not-used"],
          "json" => -> { nil },
          "headers" => {},
        }, nil
      end

      return nil, _aborted(fctx) if do_sleep.call(pick_latency.call, fetchdef)
      inner.call(fctx, fullurl, fetchdef)
    }
  end

  # The entity's own endpoint: a terminal `{param}` marks a record route,
  # and among equals the shallower path wins (the same rule as make_point).
  def pick_point(points)
    return nil unless points.is_a?(Array) && !points.empty?
    terminal = ->(p) {
      parts = ProjectNameStruct.getprop(p, "parts")
      parts.is_a?(Array) && !parts.empty? && parts[-1].is_a?(String) && parts[-1].start_with?("{")
    }
    depth = ->(p) {
      parts = ProjectNameStruct.getprop(p, "parts")
      parts.is_a?(Array) ? parts.length : 0
    }
    point = points[0]
    points[1..].each do |cand|
      if terminal.call(cand) != terminal.call(point)
        point = cand if terminal.call(cand)
      elsif depth.call(cand) < depth.call(point)
        point = cand
      end
    end
    point
  end

  def build_args(ctx, op, args)
    opname = op.name
    points = ProjectNameStruct.getpath(ctx.config, "entity.#{ctx.entity.get_name}.op.#{opname}.points")
    point = pick_point(points)

    # Path AND query: a path-only read misses a query-addressed record
    # (e.g. GET /result?trace_id=), which has no path param at all.
    params_path = ProjectNameStruct.getpath(point, "args.params")
    reqd_params = ProjectNameStruct.select(params_path, { "reqd" => true })
    query_path = ProjectNameStruct.getpath(point, "args.query")
    reqd_query = ProjectNameStruct.select(query_path, { "reqd" => true })
    reqd = (ProjectNameStruct.transform(reqd_params, ["`$EACH`", "", "`$KEY.name`"]) || []) +
      (ProjectNameStruct.transform(reqd_query, ["`$EACH`", "", "`$KEY.name`"]) || [])

    qand = []
    q = { "`$AND`" => qand }

    ename = ctx.entity.get_name
    idfrom = ProjectNameStruct.getpath(ctx.config, "entity.#{ename}.id.from")
    idfrom = {} unless idfrom.is_a?(Hash)

    names = args ? (ProjectNameStruct.keysof(args) || []).dup : []

    # With no id in the call, the entity's held id (or composite parts) stands in.
    if ProjectNameStruct.getprop(args, "id").nil?
      parts = ProjectNameStruct.getpath(ctx.config, "entity.#{ename}.id.parts")
      parts = (opname == "list" ? [] : ["id"]) unless parts.is_a?(Array)
      parts.each do |part|
        pname = part.to_s
        if !names.include?(pname) && (held?(ctx.match, pname) || held?(ctx.data, pname))
          names << pname
        end
      end
    end

    names.each do |key|
      is_id = (key == "id")
      selected = ProjectNameStruct.select(reqd, key)
      is_reqd = !ProjectNameStruct.isempty(selected)

      if is_id || is_reqd
        v = ProjectNameUtilities.param_value(ctx, ctx.point, key)
        ka = op.alias_map ? ProjectNameStruct.getprop(op.alias_map, key) : nil

        qor = [{ key => v }]
        qor << { ka => v } if ka.is_a?(String)

        # An alternative, never a replacement: a seed keeping the parameter
        # flat is still found.
        kf = idfrom[key]
        qor << kf.split(".").reverse.reduce(v) { |acc, k| { k => acc } } if kf.is_a?(String) && kf != key

        qand << { "`$OR`" => qor }
      end
    end

    q["`$AND`"] = qand
    ctx.ctrl.explain["test"] = { "query" => q } if ctx.ctrl.explain

    q
  end

  def held?(src, key)
    return false if src.nil?
    v = ProjectNameStruct.getprop(src, key)
    !v.nil? && v != "__UNDEFINED__"
  end
end
