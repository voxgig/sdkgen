# ProjectName SDK test feature

require_relative '../utility/struct/voxgig_struct'
require_relative 'base_feature'
require 'digest'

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
    field = VoxgigStruct.getpath(config, ["entity", entity_name, "id", "field"])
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
    @bytes = {}
    seed_slots(VoxgigStruct.getprop(options, "binary"))

    entity = VoxgigStruct.getprop(options, "entity")
    entity = {} unless entity.is_a?(Hash)

    @client.mode = "test"

    # Ensure entity ids are correct.
    VoxgigStruct.walk(entity, ->(key, val, _parent, path) {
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
          "body" => "not-used",
        }
        extra&.each { |k, v| out[k] = v }
        return out, nil
      }

      op = fctx.op
      # A record created for an entity nothing seeded is kept for the next call.
      entmap = VoxgigStruct.getprop(entity, op.entity)
      unless entmap.is_a?(Hash)
        entmap = {}
        entity[op.entity] = entmap
      end

      slotkind = ProjectNameTestFeature.slot_kind(fctx.point, op.name)
      if slotkind == "read" || slotkind == "write"
        return test_self.slot_answer(fctx, op, entmap, _fetchdef, slotkind, respond)
      end

      # For single-entity ops (load, remove) with an empty explicit match, fall
      # back to the id the entity client already knows from a prior create/load
      # (in fctx.match / fctx.data). Mirrors the TS mock where param() resolves
      # the id from that accumulated state.
      resolve_match = lambda do |explicit|
        return explicit if explicit.is_a?(Hash) && !explicit.empty?
        [fctx.match, fctx.data].each do |src|
          next if src.nil?
          v = VoxgigStruct.getprop(src, "id")
          return { "id" => v } if !v.nil? && v != "__UNDEFINED__"
        end
        {}
      end

      if op.name == "load"
        args = test_self.build_args(fctx, op, resolve_match.call(fctx.reqmatch))
        found = VoxgigStruct.select(entmap, args)
        ent = VoxgigStruct.getelem(found, 0)
        return respond.call(404, nil, { "statusText" => "Not found" }) unless ent
        VoxgigStruct.delprop(ent, "$KEY")
        out = VoxgigStruct.clone(ent)
        respond.call(200, out, nil)

      elsif op.name == "list"
        args = test_self.build_args(fctx, op, fctx.reqmatch)
        found = VoxgigStruct.select(entmap, args)
        return respond.call(404, nil, { "statusText" => "Not found" }) unless found
        if found.is_a?(Array)
          found.each { |item| VoxgigStruct.delprop(item, "$KEY") }
        end
        out = VoxgigStruct.clone(found)
        respond.call(200, out, nil)

      elsif op.name == "update" || op.name == "patch"
        # Match the existing entity by id only (or its alias). reqdata also
        # contains the new field values, which would otherwise cause select
        # to filter out the entity we want to update. When reqdata has no id,
        # fall back to the id the entity client carries from a prior
        # create/load (in fctx.match / fctx.data), mirroring the TS mock
        # where param(ctx,'id') resolves from accumulated state.
        update_match = {}
        if fctx.reqdata.is_a?(Hash)
          update_match["id"] = fctx.reqdata["id"] if fctx.reqdata.key?("id")
          if op.alias_map
            alias_id = VoxgigStruct.getprop(op.alias_map, "id")
            if alias_id && fctx.reqdata.key?(alias_id)
              update_match[alias_id] = fctx.reqdata[alias_id]
            end
          end
        end
        update_match = resolve_match.call({}) if update_match.empty?
        args = test_self.build_args(fctx, op, update_match)
        found = VoxgigStruct.select(entmap, args)
        ent = VoxgigStruct.getelem(found, 0)
        # update miss: 404, never another record
        return respond.call(404, nil, { "statusText" => "Not found" }) unless ent
        if ent.is_a?(Hash) && fctx.reqdata.is_a?(Hash)
          VoxgigStruct.merge([ent, ProjectNameTestFeature.record(fctx.reqdata)])
        end
        VoxgigStruct.delprop(ent, "$KEY")
        out = VoxgigStruct.clone(ent)
        test_self.parts_answer(fctx, op.entity, VoxgigStruct.getprop(ent, "id"), _fetchdef) if slotkind == "parts"
        respond.call(200, out, nil)

      elsif op.name == "remove"
        args = test_self.build_args(fctx, op, resolve_match.call(fctx.reqmatch))
        found = VoxgigStruct.select(entmap, args)
        ent = VoxgigStruct.getelem(found, 0)
        # Remove only the first matched entity. If nothing matches,
        # succeed as a no-op rather than erroring.
        if ent.is_a?(Hash)
          id = VoxgigStruct.getprop(ent, "id")
          VoxgigStruct.delprop(entmap, id)
        end
        respond.call(200, nil, nil)

      elsif op.name == "create"
        test_self.build_args(fctx, op, fctx.reqdata)
        id = fctx.utility.param.call(fctx, "id")
        id ||= "%04x%04x%04x%04x" % [rand(0x10000), rand(0x10000), rand(0x10000), rand(0x10000)]

        ent = VoxgigStruct.clone(ProjectNameTestFeature.record(fctx.reqdata))
        if ent.is_a?(Hash)
          ent["id"] = id
          id_field = ProjectNameTestFeature.declared_id_field(fctx.config, op.entity)
          ent[id_field] = id if !id_field.nil? && ent[id_field].nil?
          entmap[id.to_s] = ent if id.is_a?(String)
          VoxgigStruct.delprop(ent, "$KEY")
          out = VoxgigStruct.clone(ent)
          test_self.parts_answer(fctx, op.entity, id, _fetchdef) if slotkind == "parts"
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
    net = VoxgigStruct.getprop(options, "net")
    net = nil unless net.is_a?(Hash)
    ctx.utility.fetcher = net.nil? ? test_fetcher : make_netsim(net, test_fetcher)
  end

  SLOT_CHUNK = 65536
  OCTET = "application/octet-stream"

  # What a point moves: bytes out of a slot, bytes into one, or a multipart
  # body whose binary fields each fill a slot.
  def self.slot_kind(point, opname)
    return nil unless point.is_a?(Hash)
    writes = ["create", "update", "patch"].include?(opname)
    res = point["response"].is_a?(Hash) ? point["response"] : {}
    body = point["body"].is_a?(Hash) ? point["body"] : {}
    return "read" if opname == "load" && res["kind"] == "raw" && res["binary"] == true
    return "write" if writes && body["kind"] == "raw" && body["binary"] == true
    if writes && body["kind"] == "multipart" && (body["fields"] || []).any? { |f| f.is_a?(Hash) && f["binary"] == true }
      return "parts"
    end
    nil
  end

  def self.seed_bytes(value)
    return value.b if value.is_a?(String) && value.encoding == Encoding::BINARY
    return value.dup.force_encoding(Encoding::UTF_8).b if value.is_a?(String)
    return value.pack("C*") if value.is_a?(Array)
    "".b
  end

  # Slots described, never their bytes: `{ entity => { id => { slot => { size, type, etag } } } }`.
  def slots
    out = {}
    @bytes.each do |(entity, id, slot), stored|
      tagged(stored)
      ((out[entity] ||= {})[id] ||= {})[slot] = describe_slot(stored)
    end
    out
  end

  def describe_slot(stored)
    { "size" => stored["data"].bytesize, "type" => stored["type"], "etag" => stored["etag"] }
  end

  # `binary => { entity => { id => { slot => content | { data, type, digest } } } }`,
  # content a String, or a list of byte values. The unnamed slot is seeded as
  # `$body`. A seeded digest is answered as given.
  def seed_slots(seeds)
    return unless seeds.is_a?(Hash)
    seeds.each do |entity, ids|
      next unless ids.is_a?(Hash)
      ids.each do |id, slots|
        next unless slots.is_a?(Hash)
        slots.each do |slot, seed|
          plain = seed.is_a?(Hash)
          stored = {
            "data" => ProjectNameTestFeature.seed_bytes(plain ? seed["data"] : seed),
            "type" => plain && seed["type"].is_a?(String) ? seed["type"] : OCTET,
          }
          stored["digest"] = seed["digest"] if plain && seed["digest"].is_a?(String)
          @bytes[[entity.to_s, id.to_s, slot == "$body" ? "" : slot.to_s]] = stored
        end
      end
    end
  end

  def tagged(stored)
    if stored["etag"].nil?
      sum = Digest::SHA256.digest(stored["data"])
      stored["digest"] ||= "sha-256=:#{[sum].pack('m0')}:"
      stored["etag"] = "\"#{sum.byteslice(0, 16).unpack1('H*')}\""
    end
    stored
  end

  def self.body_bytes(body)
    return "".b if body.nil?
    return body.b if body.is_a?(String)
    return body.read.to_s.b if body.respond_to?(:read)
    return body.map(&:to_s).join.b if body.respond_to?(:each)
    body.to_s.b
  end

  def self.header(headers, name)
    pair = (headers || {}).find { |k, _| k.to_s.downcase == name }
    pair.nil? ? "" : pair[1].to_s.strip
  end

  def self.etag_list(header)
    header.split(",").map(&:strip).reject(&:empty?)
  end

  # The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
  def self.precondition(stored, headers, read)
    if_match = header(headers, "if-match")
    unless if_match.empty?
      return 412 if stored.nil? || (if_match != "*" && !etag_list(if_match).include?(stored["etag"]))
    end
    if_none = header(headers, "if-none-match")
    if !if_none.empty? && !stored.nil? &&
        (if_none == "*" || etag_list(if_none).any? { |t| t.sub(/\AW\//, "") == stored["etag"] })
      return read ? 304 : 412
    end
    nil
  end

  # One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`; anything else is
  # ignored, as a server may: the whole answers.
  def self.range_of(header, size)
    m = header.match(/\A\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*\z/i)
    return nil if m.nil? || (m[1].empty? && m[2].empty?)
    if m[1].empty?
      last = m[2].to_i
      return last == 0 || size == 0 ? "none" : [[0, size - last].max, size - 1]
    end
    start = m[1].to_i
    stop = m[2].empty? ? size - 1 : m[2].to_i
    return "none" if size <= start
    stop < start ? nil : [start, [stop, size - 1].min]
  end

  def self.digest_holds?(header, data)
    [["sha-256", Digest::SHA256], ["sha-512", Digest::SHA512]].each do |label, algo|
      m = header.match(/(?:\A|,)\s*#{label}\s*=\s*:([^:]*):/i)
      return m[1] == [algo.digest(data)].pack("m0") unless m.nil?
    end
    true
  end

  # An answer of bytes: a stream in chunks, as a transport that streams gives one.
  def self.bytes_answer(status, status_text, headers, data = nil)
    stream = data.nil? ? nil : (0...data.bytesize).step(SLOT_CHUNK).map { |at| data.byteslice(at, SLOT_CHUNK) }
    stream = [] if !data.nil? && data.empty?
    return {
      "status" => status, "statusText" => status_text, "headers" => headers,
      "json" => -> { nil }, "stream" => stream,
    }, nil
  end

  def explain_slot(ctx, stored)
    return unless ctx.ctrl.explain.is_a?(Hash)
    test = ctx.ctrl.explain["test"].is_a?(Hash) ? ctx.ctrl.explain["test"] : {}
    ctx.ctrl.explain["test"] = test.merge("slot" => describe_slot(stored))
  end

  # The record a slot point names by its path parameters.
  def slot_record(ctx, op, entmap)
    parts = VoxgigStruct.getprop(ctx.point, "parts")
    names = (parts.is_a?(Array) ? parts : []).map { |p| p.to_s[/\A\{([^{}\/]+)\}\z/, 1] }.compact
    return nil if names.empty?
    args = names.to_h { |name| [name, ctx.utility.param.call(ctx, name)] }
    found = VoxgigStruct.select(entmap, build_args(ctx, op, args))
    ent = VoxgigStruct.getelem(found, 0)
    VoxgigStruct.delprop(ent, "$KEY") if ent.is_a?(Hash)
    ent
  end

  def slot_answer(ctx, op, entmap, fetchdef, way, respond)
    ent = slot_record(ctx, op, entmap)
    return respond.call(404, nil, { "statusText" => "Not found" }) unless ent.is_a?(Hash)
    slot = (VoxgigStruct.getpath(ctx.point, "select.$action") || "").to_s
    key = [op.entity.to_s, VoxgigStruct.getprop(ent, "id").to_s, slot]
    headers = fetchdef.is_a?(Hash) ? fetchdef["headers"] : {}
    stored = @bytes[key]
    tagged(stored) unless stored.nil?

    if way == "write"
      data = ProjectNameTestFeature.body_bytes(fetchdef.is_a?(Hash) ? fetchdef["body"] : nil)
      unless ProjectNameTestFeature.precondition(stored, headers, false).nil?
        return respond.call(412, nil, { "statusText" => "Precondition Failed" })
      end
      unless ProjectNameTestFeature.digest_holds?(ProjectNameTestFeature.header(headers, "repr-digest"), data)
        return respond.call(400, nil, { "statusText" => "Digest Mismatch" })
      end
      type = ProjectNameTestFeature.header(headers, "content-type")
      stored = tagged({ "data" => data, "type" => type.empty? ? OCTET : type })
      @bytes[key] = stored
      explain_slot(ctx, stored)
      return respond.call(200, VoxgigStruct.clone(ent), { "headers" => { "etag" => stored["etag"] } })
    end

    return respond.call(404, nil, { "statusText" => "Not found" }) if stored.nil?
    explain_slot(ctx, stored)

    size = stored["data"].bytesize
    tags = { "etag" => stored["etag"], "accept-ranges" => "bytes", "repr-digest" => stored["digest"] }
    failed = ProjectNameTestFeature.precondition(stored, headers, true)
    return ProjectNameTestFeature.bytes_answer(412, "Precondition Failed", {}) if failed == 412
    return ProjectNameTestFeature.bytes_answer(304, "Not Modified", { "etag" => tags["etag"] }) if failed == 304

    if_range = ProjectNameTestFeature.header(headers, "if-range")
    range = if_range.empty? || if_range == stored["etag"] ?
      ProjectNameTestFeature.range_of(ProjectNameTestFeature.header(headers, "range"), size) : nil
    if range == "none"
      return ProjectNameTestFeature.bytes_answer(416, "Range Not Satisfiable", { "content-range" => "bytes */#{size}" })
    end
    unless range.nil?
      first, last = range
      return ProjectNameTestFeature.bytes_answer(206, "Partial Content", tags.merge(
        "content-type" => stored["type"], "content-length" => (last - first + 1).to_s,
        "content-range" => "bytes #{first}-#{last}/#{size}"), stored["data"].byteslice(first, last - first + 1))
    end
    ProjectNameTestFeature.bytes_answer(200, "OK", tags.merge("content-type" => stored["type"],
      "content-length" => size.to_s), stored["data"])
  end

  # A multipart write fills a slot per binary field, named for the field; a
  # list field keeps its last part.
  def parts_answer(ctx, entity, id, fetchdef)
    fields = VoxgigStruct.getpath(ctx.point, "body.fields")
    binary = (fields.is_a?(Array) ? fields : []).select { |f| f.is_a?(Hash) && f["binary"] == true }.map { |f| f["name"] }
    headers = fetchdef.is_a?(Hash) ? fetchdef["headers"] : {}
    type = ProjectNameTestFeature.header(headers, "content-type")
    boundary = type[/boundary=(?:"([^"]+)"|([^;\s]+))/i, 1] || type[/boundary=(?:"([^"]+)"|([^;\s]+))/i, 2]
    return if boundary.nil?
    data = ProjectNameTestFeature.body_bytes(fetchdef["body"])
    delim = "--#{boundary}".b
    data.split(delim)[1..].to_a.each do |chunk|
      break if chunk.start_with?("--")
      head, part = chunk.byteslice(2..).split("\r\n\r\n".b, 2)
      next if part.nil?
      name = head[/content-disposition:[^\r\n]*;\s*name="([^"]*)"/i, 1]
      next unless binary.include?(name)
      ctype = head[/^content-type:\s*([^\r\n]*)$/i, 1]
      @bytes[[entity.to_s, id.to_s, name]] = { "data" => part.byteslice(0, part.bytesize - 2),
        "type" => ctype.nil? || ctype.empty? ? OCTET : ctype }
    end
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

    do_sleep = ->(ms) {
      next if ms.nil? || ms <= 0
      if net["sleep"].is_a?(Proc)
        net["sleep"].call(ms)
      else
        sleep(ms / 1000.0)
      end
    }

    ->(fctx, fullurl, fetchdef) {
      @netcalls += 1
      call = @netcalls

      if net["offline"] == true
        do_sleep.call(pick_latency.call)
        return nil, fctx.make_error("netsim_offline",
          "Simulated network offline (URL was: \"#{fullurl}\")")
      end

      if call <= (net["errorTimes"] || 0).to_i
        do_sleep.call(pick_latency.call)
        return nil, fctx.make_error("netsim_conn",
          "Simulated connection error (call #{call})")
      end

      if call <= (net["failTimes"] || 0).to_i
        do_sleep.call(pick_latency.call)
        status = net["failStatus"].nil? ? 503 : net["failStatus"]
        return {
          "status" => status,
          "statusText" => "Simulated Failure",
          "body" => "not-used",
          "json" => -> { nil },
          "headers" => {},
        }, nil
      end

      do_sleep.call(pick_latency.call)
      inner.call(fctx, fullurl, fetchdef)
    }
  end

  # The entity's own endpoint: a terminal `{param}` marks a record route,
  # and among equals the shallower path wins (the same rule as make_point).
  def pick_point(points)
    return nil unless points.is_a?(Array) && !points.empty?
    terminal = ->(p) {
      parts = VoxgigStruct.getprop(p, "parts")
      parts.is_a?(Array) && !parts.empty? && parts[-1].is_a?(String) && parts[-1].start_with?("{")
    }
    depth = ->(p) {
      parts = VoxgigStruct.getprop(p, "parts")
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
    points = VoxgigStruct.getpath(ctx.config, "entity.#{ctx.entity.get_name}.op.#{opname}.points")
    point = pick_point(points)

    # Path AND query: a path-only read misses a query-addressed record
    # (e.g. GET /result?trace_id=), which has no path param at all.
    params_path = VoxgigStruct.getpath(point, "args.params")
    reqd_params = VoxgigStruct.select(params_path, { "reqd" => true })
    query_path = VoxgigStruct.getpath(point, "args.query")
    reqd_query = VoxgigStruct.select(query_path, { "reqd" => true })
    reqd = (VoxgigStruct.transform(reqd_params, ["`$EACH`", "", "`$KEY.name`"]) || []) +
      (VoxgigStruct.transform(reqd_query, ["`$EACH`", "", "`$KEY.name`"]) || [])

    qand = []
    q = { "`$AND`" => qand }

    if args
      keys = VoxgigStruct.keysof(args)
      if keys
        keys.each do |key|
          is_id = (key == "id")
          selected = VoxgigStruct.select(reqd, key)
          is_reqd = !VoxgigStruct.isempty(selected)

          if is_id || is_reqd
            v = ctx.utility.param.call(ctx, key)
            ka = op.alias_map ? VoxgigStruct.getprop(op.alias_map, key) : nil

            qor = [{ key => v }]
            qor << { ka => v } if ka.is_a?(String)

            qand << { "`$OR`" => qor }
          end
        end
      end
    end

    q["`$AND`"] = qand
    ctx.ctrl.explain["test"] = { "query" => q } if ctx.ctrl.explain

    q
  end
end
